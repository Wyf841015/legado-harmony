/**
 * 音频书播放页（上游 ui/book/audio/AudioPlayScreen.kt）。
 *
 * UI 对齐朗读页 ReadAloudPage 的沉浸式播放器骨架（封面 → 章节 → 倍速音量 →
 * 进度 → 5 键传输条 → 辅助栏）。播放引擎用 AVPlayer 播网络音频（mp3/m4a/HLS）。
 *
 * 播放器本体在 AudioSession（全局持有，脱离页面存活），页面只是观察者：
 * 进来 attach 绑回调、离开 detach 不 release —— 退出页面声音继续，浮动条可接管。
 */
import { TYPO_BODY_L, TYPO_CAPTION } from '../theme/Typography';
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { WidgetSnapshot } from '../utils/WidgetSnapshot';
import { ToastHelper } from '../ui/ToastHelper';
import { formatClock } from '../viewmodel/VideoPlaybackPrefs';
import { AppPrefs } from '../utils/AppPrefs';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { LoadingView, LoadingState } from '../ui/LoadingView';
import { AppSlider, SliderChangeEvent } from '../ui/AppSlider';
import { AudioSession, AudioSessionHolder, AudioSessionObserver, AudioLoadedInfo } from '../playback/AudioSession';
import { AudioFloatOverlay } from '../ui/AudioFloatOverlay';
import { WindowImmersive } from '../theme/WindowImmersive';
import { AloudSessionHolder } from '../playback/AloudSessionHolder';
import { AloudFloatOverlay } from '../ui/AloudFloatOverlay';
import { HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_SUBTITLE_L, HMOS_GAP_CARD, HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD,
  HMOS_RADIUS_TAG, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_MEDIUM, MD3_TOUCH_TARGET_MIN } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const SLEEP_OPTIONS: number[] = [0, 15, 30, 60];
const SPEEDS: number[] = [0.75, 1, 1.25, 1.5, 2];
const PAGE_PADDING: number = 16;
const SECTION_FONT_SIZE: number = TYPO_BODY_L;
const BODY_FONT_SIZE: number = TYPO_BODY_L;
const META_FONT_SIZE: number = TYPO_CAPTION;
const PARAGRAPH_GAP: number = 8;
const COVER_ASPECT: number = 0.72;
const CONTROL_BUTTON_MAIN_SIZE: number = 64;
const SECONDARY_TEXT_OPACITY: number = 0.62;
const DISABLED_OPACITY: number = 0.38;
const VOLUME_MIN: number = 0;
const VOLUME_MAX: number = 1;
const VOLUME_STEP: number = 0.05;
const SKIP_SECONDS: number = 15;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

function paramText(record: Record<string, ESObject> | null, key: string): string {
  if (record === null) {
    return '';
  }
  const v: ESObject = record[key];
  return (v === undefined || v === null) ? '' : `${v}`;
}

@Entry
@Component
struct AudioPlayPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  @State private bookUrl: string = '';
  @State private chapterIndex: number = 0;
  @State private chapterTitle: string = '';
  @State private bookName: string = '';
  @State private bookAuthor: string = '';
  @State private coverUrl: string = '';
  @State private mediaUrl: string = '';
  @State private loading: boolean = true;
  @State private errorText: string = '';
  @State private playing: boolean = false;
  @State private prepared: boolean = false;
  @State private seconds: number = 0;
  @State private duration: number = 0;
  @State private speed: number = 1;
  @State private volume: number = 1;
  @State private dragging: boolean = false;
  @State private seeking: number = 0;
  @State private sleepPanelVisible: boolean = false;
  @State private sleepMinutes: number = 0;
  @State private sleepRemain: number = 0;

  private sleepTimer: number = -1;
  /** 第五层①：播放页同样进入自动全屏沉浸（与阅读页共用偏好） */
  private immersiveOn: boolean = false;
  /** 偏好已解析完成：避免首次 onPageShow 用初始 false 去恢复系统条 */
  private immersiveLoaded: boolean = false;
  private session: AudioSession | null = null;
  private observer: AudioSessionObserver | null = null;
  /**
   * 本页在会话上的观察者绑定令牌。
   *
   * 浮动条能 push 出第二个播放页实例（2 秒轮询窗口内），后建的会顶掉前一个
   * 的观察者；前一个页面销毁时若无条件 detach，会把后建页面的观察者也清掉。
   * 只有令牌匹配才解绑。
   */
  private observerToken: number = 0;
  /** 路由是否明确传了章节索引（没传 = 从书架进，要续听上次章节） */
  private hasChapterParam: boolean = false;
  /**
   * 目录回跳的待切章节：会话还没建好时先存这里，建好后消费一次。
   *
   * 首屏的建会话是异步的（读 AppPrefs → createSession），onPageShow 会比它先跑；
   * 此时拿到 pending 也没有 session 可切。以前的做法是「条件不满足就不消费也不删除」，
   * 于是键残留到下一次 onPageShow 变成"莫名跳章"。
   * -1 = 没有待处理章节。
   */
  private pendingChapterAfterBoot: number = -1;

  aboutToAppear(): void {
    // 第五层①：播放页进入即自动全屏沉浸，与阅读页同一偏好
    WindowImmersive.loadAndApply(getContext(this) as common.Context).then((on: boolean): void => {
      this.immersiveOn = on;
      this.immersiveLoaded = true;
    });
    const params: ESObject = router.getParams();
    const record: Record<string, ESObject> | null =
      (params === undefined || params === null) ? null : params as Record<string, ESObject>;
    this.bookUrl = paramText(record, 'bookUrl');
    this.chapterTitle = paramText(record, 'chapterTitle');
    const idxText: string = paramText(record, 'chapterIndex');
    this.hasChapterParam = idxText.length > 0;
    this.chapterIndex = this.hasChapterParam ? Number(idxText) : 0;
    // 写入浮动条需要的元数据（浮层拿不到页面态，走 AppStorage）
    AppStorage.setOrCreate<string>('audioFloatBookUrl', this.bookUrl);
    AudioFloatOverlay.setSuppressed(true); // 播放页自己有完整控制，不叠浮层
    if (this.hasChapterParam) {
      this.createSession();
      return;
    }
    // 没明确传章节（从书架进）→ 先读上次听到的章节，把索引定好再建会话。
    // 不能先建再切：那样会先 boot 第 1 章播一下再跳章，白跑一次请求还会闪一下。
    const ctx: common.Context = getContext(this) as common.Context;
    AppPrefs.getNumber(ctx, 'audioLastChapter_' + this.bookUrl, 0).then((last: number): void => {
      if (last > 0) {
        console.info(`[AudioPlay] 续听上次章节 ${last}`);
        this.chapterIndex = last;
      }
      this.createSession();
    }).catch((): void => {
      this.createSession();
    });
  }

  onPageShow(): void {
    // 第五层①：从目录/子页返回时窗口系统条可能被改过，重新落地一次沉浸
    if (this.immersiveLoaded) {
      WindowImmersive.apply(getContext(this) as common.Context, this.immersiveOn);
    }
    // 目录回跳的待切章节：**先取后删**。
    //
    // 不管本次能不能消费都必须清掉：以前把 delete 写在「书号匹配且 session 非空」
    // 的同一个 if 里，不满足就一条都不清 —— 键会留到之后任意一次 onPageShow，
    // 被当成本次用户意图执行（表现是"莫名其妙跳到某章"）。
    // 已确认的残留路径：互斥自愈分支提前 return、消费页已销毁、bookUrl 不匹配。
    const pending: number | undefined = AppStorage.get<number>('playerPendingChapterIndex');
    const pendingBook: string | undefined = AppStorage.get<string>('playerPendingBookUrl');
    const pendingTarget: string | undefined = AppStorage.get<string>('playerPendingTarget');
    const pendingTs: number | undefined = AppStorage.get<number>('playerPendingTs');
    if (pending !== undefined || pendingBook !== undefined) {
      AppStorage.delete('playerPendingChapterIndex');
      AppStorage.delete('playerPendingBookUrl');
      AppStorage.delete('playerPendingTarget');
      AppStorage.delete('playerPendingTs');
    }
    // 只有「本书 + 目标就是本页 + 一分钟内」才认，避免陈年键误触发
    const usable: boolean = pending !== undefined && pending >= 0
      && pendingBook === this.bookUrl
      && (pendingTarget === undefined || pendingTarget === 'pages/AudioPlayPage')
      && (pendingTs === undefined || Date.now() - pendingTs < 60000);
    if (usable) {
      this.pendingChapterAfterBoot = pending as number;
    }

    // 会话被对方（朗读）互斥踢掉时自愈：重建会话，避免卡在失效会话上
    if (this.session !== null && this.session.isReleased()) {
      console.info('[AudioPlay] 会话已被互斥释放，重建');
      this.session = null;
      this.createSession(); // attachSession 会消费 pendingChapterAfterBoot
      return;
    }
    if (this.pendingChapterAfterBoot >= 0) {
      if (this.session === null) {
        // 首屏会话还没建好 → 交给 attachSession 建好后处理
        return;
      }
      const target: number = this.pendingChapterAfterBoot;
      this.pendingChapterAfterBoot = -1;
      console.info(`[AudioPlay] 目录切章 → ${target}`);
      this.errorText = '';
      this.loading = true;
      this.prepared = false;
      this.playing = false;
      this.session.switchToChapter(target).catch((raw: ESObject): void => {
        this.errorText = `切章失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
        this.loading = false;
      });
    }
  }

  /** 跳目录/子页时恢复系统条：onPageHide 不销毁本页，aboutToDisappear 不会执行 */
  onPageHide(): void {
    if (this.immersiveOn) {
      WindowImmersive.apply(getContext(this) as common.Context, false);
    }
  }

  aboutToDisappear(): void {
    // 第五层①：离页恢复系统条，否则回到书架会顶到状态栏底下
    if (this.immersiveOn) {
      WindowImmersive.apply(getContext(this) as common.Context, false);
    }
    this.cancelSleepTimer();
    if (this.session !== null) {
      // 只解绑，不 release —— 声音由 session 继续；带令牌避免删掉别人绑的
      this.session.detach(this.observerToken);
    }
    this.observer = null;
    AudioFloatOverlay.setSuppressed(false); // 离开播放页 → 浮动条接管
  }

  onBackPress(): boolean {
    // 返回 true = 拦截系统默认返回（不销毁页面/会话），音频继续后台播放，
    // 由浮动条/实况窗控制。false 会让系统继续销毁 → 声音断。
    //
    // 但**栈底必须放行**：以前无条件 return true，此时 router.back() 也无效，
    // 用户除了点「停止」没有任何退路（顶栏返回键也是 router.back()）。
    if (Number(router.getLength()) > 1) {
      router.back();
      return true;
    }
    return false;
  }

  private createSession(): void {
    const ctx: common.Context = getContext(this) as common.Context;
    // 朗读与音频播放互斥：朗读还在读就先停掉（否则两路声音共存、浮动条也叠）。
    // ⚠ 必须**等它把实况窗撤干净**再建音频的：两个 AVSession 并存时系统只认
    // 其中一个，老会话的 destroy 迟到会把刚建好的新会话置空 —— 表现就是
    // 「互斥切换后实况窗没及时更新/干脆没了」。
    if (AloudSessionHolder.has()) {
      console.info('[AudioPlay] 检测到朗读在播，先停掉（互斥）');
      AloudFloatOverlay.setSuppressed(true);
      AloudSessionHolder.release().then((): void => {
        this.attachSession(ctx);
      }).catch((): void => {
        this.attachSession(ctx);
      });
      return;
    }
    this.attachSession(ctx);
  }

  private attachSession(ctx: common.Context): void {
    // 目录回跳的待切章节优先级最高（用户刚明确点了某一章），
    // 它会覆盖「续听上次章节」读出来的索引，也覆盖复用会话时的实时进度。
    const wantChapter: number = this.pendingChapterAfterBoot;
    if (wantChapter >= 0) {
      this.pendingChapterAfterBoot = -1;
      this.chapterIndex = wantChapter;
      this.errorText = '';
      this.loading = true;
      this.prepared = false;
      this.playing = false;
    }
    let session: AudioSession | null = AudioSessionHolder.get();
    if (wantChapter >= 0 && (session === null || session.getBookUrl() !== this.bookUrl)) {
      // 会话被互斥释放过/换了书 → 直接按目标章节新建，避免先建第 1 章再切
      AudioSessionHolder.release();
      session = new AudioSession(this.bookUrl, wantChapter, this.chapterTitle, ctx);
      AudioSessionHolder.set(session);
    } else if (session === null || session.getBookUrl() !== this.bookUrl) {
      AudioSessionHolder.release();
      session = new AudioSession(this.bookUrl, this.chapterIndex, this.chapterTitle, ctx);
      AudioSessionHolder.set(session);
    } else {
      // 复用会话：只有「用户明确点了某章」（目录/书签/回跳传了章节）才切章。
      // 没传时以会话实时进度为准 —— 会话可能已经自动跳到下一章，比落盘的
      // AppPrefs 更新；拿旧值去 "切章" 会把正在播的内容拉回去。
      const sessionIndex: number = session.getChapterIndex();
      const explicit: boolean = wantChapter >= 0 || this.hasChapterParam;
      if (explicit && this.chapterIndex !== sessionIndex) {
        console.info(`[AudioPlay] 复用会话切章 ${sessionIndex} → ${this.chapterIndex}`);
        this.errorText = '';
        this.loading = true;
        session.switchToChapter(this.chapterIndex).catch((raw: ESObject): void => {
          this.errorText = `切章失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
          this.loading = false;
        });
      } else {
        this.chapterIndex = sessionIndex;
        this.chapterTitle = session.getChapterTitle();
      }
    }
    this.session = session;

    // ArkTS 不允许裸对象字面量当接口实现，用具名类
    class PageObserver implements AudioSessionObserver {
      private page: AudioPlayPage;
      constructor(page: AudioPlayPage) {
        this.page = page;
      }
      onStateChange(state: string): void {
        this.page.playing = (state === 'playing');
        if (state === 'prepared') {
          this.page.prepared = true;
        }
      }
      onTimeUpdate(seconds: number): void {
        this.page.seconds = seconds;
      }
      onDurationUpdate(seconds: number): void {
        this.page.duration = seconds;
      }
      onError(message: string): void {
        this.page.errorText = `播放器错误：${message}`;
        this.page.playing = false;
      }
      onLoaded(info: AudioLoadedInfo): void {
        this.page.chapterTitle = info.chapterTitle;
        this.page.chapterIndex = info.chapterIndex; // 每次加载后校准，防回跳丢索引
        this.page.bookName = info.bookName;
        this.page.bookAuthor = info.bookAuthor;
        this.page.coverUrl = info.coverUrl;
        this.page.errorText = info.errorText;
        this.page.loading = false;
        // 浮动条元数据（浮层拿不到页面态）
        AppStorage.setOrCreate<string>('audioFloatBook', info.bookName);
        AppStorage.setOrCreate<string>('audioFloatCover', info.coverUrl);
        // 服务卡片：音频也联动（书型全覆盖），每章加载完成同步一次
        WidgetSnapshot.syncFromReader(getContext(this.page) as common.Context,
          info.bookName, info.chapterTitle,
          '第 ' + (info.chapterIndex + 1) + ' 章 · 有声书',
          this.page.bookUrl);
      }
    }
    const observer: AudioSessionObserver = new PageObserver(this);
    this.observer = observer;
    // 先自己绑定拿令牌（start 内部也会 attach 一次，幂等且返回同一槽位）
    this.observerToken = session.attach(observer);
    session.start(observer).catch((raw: ESObject): void => {
      this.errorText = `加载失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      this.loading = false;
    });
    // 没明确传章节（从书架进）→ 读上次听到的章节续播
  }

  private togglePlay(): void {
    if (this.session !== null) {
      this.session.toggle();
      this.playing = this.session.isPlaying();
    }
  }

  private seekTo(seconds: number): void {
    if (this.session !== null) {
      this.session.seekTo(seconds);
      this.seconds = seconds;
    }
  }

  private skipBy(delta: number): void {
    if (this.session !== null && this.prepared) {
      this.session.skipBy(delta);
      this.seconds = Math.max(0, Math.min(this.duration, this.seconds + delta));
    }
  }

  private applySpeed(rate: number): void {
    this.speed = rate;
    if (this.session !== null) {
      this.session.setSpeed(rate);
    }
  }

  private applyVolume(value: number): void {
    this.volume = value;
    if (this.session !== null) {
      this.session.setVolume(value);
    }
  }

  private switchChapter(delta: number, force: boolean = false): void {
    // force：错误态恢复专用。boot 失败（无音频地址等）时 prepared 永远是 false，
    // 若也吃这个守卫，错误页的「下一章」点了就等于只清了错误提示再 return ——
    // 页面变成一屏灰掉的控件，用户被困在失效章节里（fefab9e 想修的就是这个）。
    if (this.session === null || (!this.prepared && !force)) {
      return;
    }
    this.loading = true;
    this.errorText = '';
    this.prepared = false;
    this.playing = false;
    this.session.switchChapter(delta).catch((raw: ESObject): void => {
      this.errorText = `切章失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      this.loading = false;
    });
  }

  private stop(): void {
    AudioSessionHolder.release();
    AudioFloatOverlay.setSuppressed(true); // 停播立即收起浮层
    this.session = null;
    this.playing = false;
    this.prepared = false;
    router.back();
  }

  private setSleepTimer(mins: number): void {
    this.cancelSleepTimer();
    this.sleepMinutes = mins;
    this.sleepPanelVisible = false;
    if (mins === 0) {
      this.sleepRemain = 0;
      return;
    }
    this.sleepRemain = mins * 60;
    this.sleepTimer = setInterval((): void => {
      this.sleepRemain -= 1;
      if (this.sleepRemain <= 0) {
        this.cancelSleepTimer();
        this.sleepMinutes = 0;
        if (this.session !== null && this.session.isPlaying()) {
          this.session.toggle();
        }
        ToastHelper.short('定时关闭已到，播放已暂停');
      }
    }, 1000);
  }

  private cancelSleepTimer(): void {
    if (this.sleepTimer >= 0) {
      clearInterval(this.sleepTimer);
      this.sleepTimer = -1;
    }
  }

  private sleepButtonText(): string {
    if (this.sleepMinutes === 0 || this.sleepRemain <= 0) {
      return '定时';
    }
    const m: number = Math.floor(this.sleepRemain / 60);
    const s: number = this.sleepRemain % 60;
    return `${m}:${s < 10 ? '0' : ''}${s}`;
  }

  /* ═══════════════════ 视图（对齐朗读页）═══════════════════ */

  private topInsetVp(): number {
    const h: number | undefined = AppStorage.get<number>('statusBarHeightVp');
    return h !== undefined && h > 0 ? h : 0;
  }

  private secondaryTextColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, SECONDARY_TEXT_OPACITY);
  }

  private disabledColor(base: number): number {
    return Md3ColorScheme.withAlpha(base, DISABLED_OPACITY);
  }

  private mainButtonLabel(): string {
    return this.playing ? '暂停' : '播放';
  }

  private mainButtonColor(): number {
    return this.playing ? this.colors.primary : this.colors.primaryContainer;
  }

  private mainButtonForeground(): number {
    return this.playing ? this.colors.onPrimary : this.colors.onPrimaryContainer;
  }

  private controlsEnabled(): boolean {
    return this.session !== null && this.prepared && !this.loading && this.errorText.length === 0;
  }

  private coverInitial(): string {
    const text: string = this.bookName.length > 0 ? this.bookName : this.chapterTitle;
    let start: number = 0;
    while (start < text.length) {
      const cp: number = text.charCodeAt(start);
      const isPrefix: boolean = cp === 0x300A || cp === 0x300C || cp === 0x300E
        || cp === 0xFF08 || cp === 0x0028 || cp === 0x3010 || cp === 0x005B
        || cp === 0x0022 || cp === 0x0027 || cp === 0x201C || cp === 0x201D
        || cp <= 0x0020;
      if (!isPrefix) {
        break;
      }
      start++;
    }
    const rest: string = text.substring(start);
    if (rest.length === 0) {
      return '书';
    }
    const first: number = rest.charCodeAt(0);
    if (first >= 0xD800 && first <= 0xDBFF && rest.length > 1) {
      return rest.substring(0, 2);
    }
    return rest.substring(0, 1);
  }

  private bookSubtitle(): string {
    if (this.bookName.length === 0) {
      return this.bookAuthor;
    }
    return this.bookAuthor.length > 0 ? this.bookName + ' · ' + this.bookAuthor : this.bookName;
  }

  private progressText(): string {
    return `${formatClock(this.seconds)} / ${formatClock(this.duration)}`;
  }

  private progressPercent(): number {
    if (this.duration <= 0) {
      return 0;
    }
    return Math.floor(this.seconds / this.duration * 100);
  }

  @Builder
  topBar() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: 'chevron_left', iconSize: 22, color: this.colors.onSurface })
      }
      .width(MD3_TOUCH_TARGET_MIN)
      .height(MD3_TOUCH_TARGET_MIN)
      .backgroundColor(Color.Transparent)
      .accessibilityDescription('返回')
      .stateStyles({ pressed: { opacity: 0.6 } })
      // 第二层③：与详情页/导航同一套点击缩放反馈。
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick((): void => {
        router.back();
      })
      Text((this.bookName.length > 0 ? this.bookName : '音频书') + ' · ' + (this.playing ? '播放中' : '已暂停'))
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height(MD3_TOUCH_TARGET_MIN + 8)
    .padding({ left: 8, right: 8 })
    .margin({ top: this.topInsetVp() })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  coverHero() {
    Column() {
      if (this.coverUrl.length > 0) {
        Image(this.coverUrl)
          .width('56%')
          .aspectRatio(COVER_ASPECT)
          .objectFit(ImageFit.Cover)
          .borderRadius(HMOS_RADIUS_CARD)
          .shadow({ radius: 20, color: Md3ColorScheme.withAlpha(this.colors.scrim, 0.32), offsetX: 0, offsetY: 8 })
      } else {
        Column() {
          Text(this.coverInitial())
            .fontSize(38)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.colors.onPrimaryContainer)
        }
        .width('56%')
        .aspectRatio(COVER_ASPECT)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.colors.primaryContainer)
        .borderRadius(HMOS_RADIUS_CARD)
        .shadow({ radius: 20, color: Md3ColorScheme.withAlpha(this.colors.scrim, 0.32), offsetX: 0, offsetY: 8 })
      }
    }
    .width('100%')
    .padding({ top: HMOS_GAP_CARD, bottom: HMOS_GAP_CARD })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  chapterInfo() {
    Column() {
      Text(this.chapterTitle.length > 0 ? this.chapterTitle : '未命名章节')
        .fontSize(HMOS_FONT_SUBTITLE_L)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
      Text(this.bookSubtitle())
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.secondaryTextColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 6 })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
  }

  @Builder
  speedVolumeSection() {
    Column({ space: 2 }) {
      Row() {
        Text('倍速')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
        Blank()
        ForEach(SPEEDS, (rate: number): void => {
          Text(`${rate}x`)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.speed === rate ? this.colors.onPrimary : this.secondaryTextColor())
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.speed === rate ? this.colors.primary : this.colors.surfaceContainerHigh)
            .margin({ left: 4 })
            .onClick((): void => {
              this.applySpeed(rate);
            })
        }, (rate: number): string => `audio-rate-${rate}`)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      AppSlider({
        value: $volume,
        title: '音量',
        min: VOLUME_MIN,
        max: VOLUME_MAX,
        step: VOLUME_STEP,
        showBubble: false,
        suffix: '',
        colors: this.colors,
        onChange: (e: SliderChangeEvent): void => {
          this.applyVolume(e.value);
        },
      })
        .width('100%')
        .margin({ top: 8 })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
  }

  @Builder
  progressSection() {
    Column() {
      Row() {
        Text(this.progressText())
          .fontSize(META_FONT_SIZE)
          .fontColor(this.colors.onSurface)
        Blank()
        Text(`${this.progressPercent()}` + '%')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
      }
      .width('100%')

      Slider({
        value: this.dragging ? this.seeking : this.seconds,
        min: 0,
        max: this.duration > 0 ? this.duration : 1,
        step: 1,
        style: SliderStyle.OutSet,
      })
        .width('100%')
        .blockColor(this.colors.primary)
        .selectedColor(this.colors.primary)
        .trackColor(this.colors.surfaceContainerHigh)
        .onChange((value: number, mode: SliderChangeMode): void => {
          if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
            this.dragging = true;
            this.seeking = value;
          } else if (mode === SliderChangeMode.End) {
            this.dragging = false;
            this.seekTo(value);
          }
        })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
  }

  // ⚠ 不用 @Builder！真机实测：Builder 参数按值传递（首次 controlsEnabled()
  // 为 false 被固定），播放键因为内联所以正常、4 个 Builder 按钮全失效。
  // 朗读页 AloudFloatBar 也是把依赖状态的播放键内联写 —— 这里 4 个键全部内联。
  @Builder
  transportBar() {
    Row() {
      Column({ space: 2 }) {
        HIcon({ name: 'skip_previous', iconSize: 22,
          color: this.controlsEnabled() ? this.colors.onSurfaceVariant : this.disabledColor(this.colors.onSurfaceVariant) })
        Text('上一章').fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.controlsEnabled() ? this.secondaryTextColor() : this.disabledColor(this.secondaryTextColor()))
          .maxLines(1)
      }
      .width(56).height(MD3_TOUCH_TARGET_MIN + 8).justifyContent(FlexAlign.Center)
      .borderRadius(MD3_RADIUS_MEDIUM).stateStyles({ pressed: { opacity: 0.6 } })
      .accessibilityDescription('上一章')
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick((): void => { this.switchChapter(-1); })

      Column({ space: 2 }) {
        HIcon({ name: 'replay_15', iconSize: 22,
          color: this.controlsEnabled() ? this.colors.onSurfaceVariant : this.disabledColor(this.colors.onSurfaceVariant) })
        Text('退15秒').fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.controlsEnabled() ? this.secondaryTextColor() : this.disabledColor(this.secondaryTextColor()))
          .maxLines(1)
      }
      .width(56).height(MD3_TOUCH_TARGET_MIN + 8).justifyContent(FlexAlign.Center)
      .borderRadius(MD3_RADIUS_MEDIUM).stateStyles({ pressed: { opacity: 0.6 } })
      .accessibilityDescription('退15秒')
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick((): void => { this.skipBy(-SKIP_SECONDS); })

      Text(this.mainButtonLabel())
        .fontSize(SECTION_FONT_SIZE + 1)
        .fontColor(this.mainButtonForeground())
        .width(CONTROL_BUTTON_MAIN_SIZE)
        .height(CONTROL_BUTTON_MAIN_SIZE)
        .textAlign(TextAlign.Center)
        .borderRadius(CONTROL_BUTTON_MAIN_SIZE / 2)
        .backgroundColor(this.mainButtonColor())
        .stateStyles({ pressed: { opacity: 0.6 } })
        .accessibilityDescription(this.mainButtonLabel())
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
        .onClick((): void => {
          this.togglePlay();
        })

      Column({ space: 2 }) {
        HIcon({ name: 'forward_15', iconSize: 22,
          color: this.controlsEnabled() ? this.colors.onSurfaceVariant : this.disabledColor(this.colors.onSurfaceVariant) })
        Text('进15秒').fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.controlsEnabled() ? this.secondaryTextColor() : this.disabledColor(this.secondaryTextColor()))
          .maxLines(1)
      }
      .width(56).height(MD3_TOUCH_TARGET_MIN + 8).justifyContent(FlexAlign.Center)
      .borderRadius(MD3_RADIUS_MEDIUM).stateStyles({ pressed: { opacity: 0.6 } })
      .accessibilityDescription('进15秒')
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick((): void => { this.skipBy(SKIP_SECONDS); })

      Column({ space: 2 }) {
        HIcon({ name: 'skip_next', iconSize: 22,
          color: this.controlsEnabled() ? this.colors.onSurfaceVariant : this.disabledColor(this.colors.onSurfaceVariant) })
        Text('下一章').fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.controlsEnabled() ? this.secondaryTextColor() : this.disabledColor(this.secondaryTextColor()))
          .maxLines(1)
      }
      .width(56).height(MD3_TOUCH_TARGET_MIN + 8).justifyContent(FlexAlign.Center)
      .borderRadius(MD3_RADIUS_MEDIUM).stateStyles({ pressed: { opacity: 0.6 } })
      .accessibilityDescription('下一章')
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick((): void => { this.switchChapter(1); })
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 4 })
  }

  @Builder
  auxBar() {
    Row() {
      Text(this.sleepButtonText())
        .fontSize(META_FONT_SIZE + 1)
        .fontColor(this.sleepMinutes > 0 ? this.colors.primary : this.colors.onSurfaceVariant)
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 14, right: 14 })
        .textAlign(TextAlign.Center)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .backgroundColor(this.sleepMinutes > 0
          ? Md3ColorScheme.withAlpha(this.colors.primary, 0.12) : this.colors.surfaceContainerHigh)
        .stateStyles({ pressed: { opacity: 0.6 } })
        .accessibilityDescription('定时关闭')
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
        .onClick((): void => {
          this.sleepPanelVisible = !this.sleepPanelVisible;
        })
      Blank()

      Text('目录')
        .fontSize(META_FONT_SIZE + 1)
        .fontColor(this.colors.onSurfaceVariant)
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 14, right: 14 })
        .textAlign(TextAlign.Center)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .stateStyles({ pressed: { opacity: 0.6 } })
        .accessibilityDescription('书籍目录')
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
        .onClick((): void => {
          router.pushUrl({
            url: 'pages/TocPage',
            params: {
              bookUrl: this.bookUrl,
              bookName: this.bookName,
              chapterIndex: this.chapterIndex,
              returnRoute: 'pages/AudioPlayPage',
            }
          }).catch((e: Error): void => {
            ToastHelper.short(`打开目录失败：${e.message}`);
          });
        })

      Text('停止')
        .fontSize(META_FONT_SIZE + 1)
        .fontColor(this.colors.onErrorContainer)
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 12, right: 12 })
        .textAlign(TextAlign.Center)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .backgroundColor(this.colors.errorContainer)
        .stateStyles({ pressed: { opacity: 0.6 } })
        .accessibilityDescription('停止播放')
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
        .onClick((): void => {
          this.stop();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 4 })
  }

  @Builder
  sleepPanel() {
    if (this.sleepPanelVisible) {
      Row() {
        ForEach(SLEEP_OPTIONS, (mins: number): void => {
          Text(mins === 0 ? '关' : `${mins}分`)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.sleepMinutes === mins ? this.colors.onPrimary : this.secondaryTextColor())
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.sleepMinutes === mins ? this.colors.primary : this.colors.surfaceContainerHigh)
            .margin({ left: 6 })
            .onClick((): void => {
              this.setSleepTimer(mins);
            })
        }, (mins: number): string => `sleep-${mins}`)
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .margin({ top: 8 })
    }
  }

  @Builder
  readerBody() {
    Scroll() {
      Column({ space: PARAGRAPH_GAP }) {
        this.coverHero()
        this.chapterInfo()
        this.speedVolumeSection()
        this.progressSection()
        this.transportBar()
        this.auxBar()
        this.sleepPanel()
      }
      .width('100%')
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 32 })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  build() {
    Navigation() {
      Column() {
        this.topBar()
        if (this.loading) {
          LoadingView({
            state: LoadingState.LOADING,
            message: '正在准备播放…',
            detail: '读取章节与音频地址',
            colors: this.colors,
          })
            .layoutWeight(1)
        } else if (this.errorText.length > 0) {
          Column() {
            Text(this.errorText)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.error)
              .textAlign(TextAlign.Center)
              .width('100%')
            Button('下一章')
              .buttonStyle(ButtonStyleMode.NORMAL)
              // 第一梯队：热区补到 44vp 无障碍基线（原 40vp 偏小），错误态重试按钮更易点按
              .height(MD3_TOUCH_TARGET_MIN)
              .margin({ top: 12 })
              .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
              .onClick((): void => {
                this.errorText = '';
                this.switchChapter(1, true); // force：错误态下 prepared 恒 false
              })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .padding(HMOS_MARGIN_SIDE)
        } else {
          this.readerBody()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(true)
    .hideBackButton(true)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
