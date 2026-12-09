/**
 * 音频书播放页（上游 ui/book/audio/AudioPlayScreen.kt）。
 *
 * 为什么单独一页：音频书（BOOK_TYPE_AUDIO）的章节 url 是 mp3/m4a 这类媒体地址，
 * 之前统一落到 ReaderPage（文字阅读器）—— 打开就是空白正文，等于没实现。
 *
 * 实现取舍：
 *   · 播放器用 @kit.MediaKit 的 AVPlayer 直接播 URL（流式），不用 Video 组件
 *     （Video 会给音频加一块黑底视频区，且没有 setSpeed/精确 seek）；
 *   · 章节 url 若不是媒体地址（有的源给播放页），复用 net/MediaUrlExtractor 从
 *     HTML 里抽地址（与视频页同一套逻辑，扩展名表已含常见音频格式）；
 *   · 进度记忆复用 viewmodel/VideoPlaybackPrefs（同一份 preferences 键，按 书+章节 存）；
 *   · AVPlayer 的每个原生调用都包 try/catch，失败转成人话 Toast，不让异常飞到 UI 线程。
 *
 * 已知边界（真机需复测）：AVPlayer 的 duration/timeUpdate 回调时机、
 * 以及 release() 在页面快速进出时是否稳定。
 */
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import media from '@ohos.multimedia.media';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { BookChapter } from '../core/BookChapter';
import { Book } from '../core/Book';
import { BookSource } from '../core/BookSource';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookRepository } from '../data/repository/BookRepository';
import { HttpClient, StrResponse } from '../net/HttpClient';
import { MediaCandidate, extractMediaCandidates, looksLikeMediaUrl } from '../net/MediaUrlExtractor';
import { AudioResolveResult, resolveFromHtml } from '../net/AudioUrlResolver';
import { DEFAULT_SOURCE_UA } from '../rule/engine/SourceContext';
import { CookieStore } from '../net/CookieStore';
import { positionOf, savePosition, formatClock } from '../viewmodel/VideoPlaybackPrefs';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_SHEET, HMOS_RADIUS_TAG, HMOS_TITLE_BAR_HEIGHT,
  HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;
/** 定时关闭可选分钟数（0 = 关闭） */
const SLEEP_OPTIONS: number[] = [0, 15, 30, 60];

/** 支持的倍速 */
const SPEEDS: number[] = [0.75, 1, 1.25, 1.5, 2];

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

  @State private bookUrl: string = '';
  @State private chapterIndex: number = 0;
  @State private chapterTitle: string = '';
  @State private mediaUrl: string = '';
  @State private loading: boolean = true;
  @State private errorText: string = '';
  /** 播放状态 */
  @State private playing: boolean = false;
  @State private prepared: boolean = false;
  @State private seconds: number = 0;
  @State private duration: number = 0;
  @State private speed: number = 1;
  @State private seeking: number = 0;
  @State private dragging: boolean = false;

  /* ── 定时关闭（睡眠定时；上游音频播放器的定时停止） ── */
  /** 选定的定时分钟数（0 = 未开启） */
  @State private sleepMinutes: number = 0;
  /** 剩余秒数（0 = 未开启） */
  @State private sleepRemain: number = 0;
  private sleepTimer: number = -1;

  private player: media.AVPlayer | null = null;
  /** 播放代次：切章/离开时递增，迟到的 createAVPlayer 回调据此丢弃，防野指针 */
  private playerGeneration: number = 0;
  /** 书源请求头（含 UA/Cookie/Referer），抓播放页与 AVPlayer 播放共用 */
  private requestHeaders: Map<string, string> = new Map<string, string>();
  private chapterDao: BookChapterDao | null = null;
  private lastSavedSecond: number = -1;
  private lastSaveAt: number = 0;
  private restored: boolean = false;

  aboutToAppear(): void {
    const params: ESObject = router.getParams();
    const record: Record<string, ESObject> | null =
      (params === undefined || params === null) ? null : params as Record<string, ESObject>;
    this.bookUrl = paramText(record, 'bookUrl');
    this.chapterTitle = paramText(record, 'chapterTitle');
    const idxText: string = paramText(record, 'chapterIndex');
    this.chapterIndex = idxText.length > 0 ? Number(idxText) : 0;
    this.boot();
  }

  aboutToDisappear(): void {
    this.cancelSleepTimer();
    this.persistPosition(true);
    this.releasePlayer();
  }

  private async boot(): Promise<void> {
    if (this.bookUrl.length === 0) {
      this.errorText = '缺少书籍参数';
      this.loading = false;
      return;
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      this.chapterDao = new BookChapterDao(store);
      const chapter: BookChapter | null =
        await this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex);
      if (chapter === null) {
        this.errorText = '章节不存在';
        return;
      }
      if (this.chapterTitle.length === 0) {
        this.chapterTitle = chapter.title;
      }
      const url: string = chapter.url.length > 0 ? chapter.url : chapter.baseUrl;
      if (url.length === 0) {
        this.errorText = '这一章没有音频地址';
        return;
      }
      // 先加载书源 + 书籍：即使 chapter.url 是媒体直链，也可能需要书源 header/cookie 鉴权。
      // （旧版只在「正文规则解析」分支加载 source，直链无解 —— 已修）
      let source: BookSource | null = null;
      let book: Book | null = null;
      try {
        book = await BookRepository.fromProvider().getBook(this.bookUrl);
        const origin: string = book === null ? '' : book.origin;
        if (origin.length > 0) {
          source = await BookSourceRepository.fromProvider().getSource(origin);
        }
      } catch (e) {
        source = null;
      }
      this.requestHeaders = this.buildHeaders(source, url);
      console.info(`[AudioPlay] boot url=${url} source=${source === null ? 'null' : source.getKey()} headers=${this.requestHeaders.size}`);

      // 章节 url 本身就是媒体文件：直接播（最快路径）
      if (looksLikeMediaUrl(url)) {
        console.info('[AudioPlay] 快速路径：媒体直链');
        this.mediaUrl = url;
        this.startPlayback();
        return;
      }
      // 播放页：抓 HTML（带书源 header/cookie），先按书源 ruleContent.content 解析播放地址
      // （对齐 legado AudioPlay.loadPlayUrl：音频的「正文」就是播放链接），取不到再降级通用抽取。
      const page: StrResponse = await this.fetchChapterPage(url);
      console.info(`[AudioPlay] 播放页抓取 ok=${page.ok} bodyLen=${page.body.length} code=${page.code}`);
      if (!page.ok || page.body.length === 0) {
        this.errorText = '播放页请求失败，可用浏览器打开试试';
        return;
      }
      let playUrl: string = '';
      if (source !== null && source.ruleContent.content.trim().length > 0) {
        const resolved: AudioResolveResult = resolveFromHtml(page.body, url, source, chapter, book);
        playUrl = resolved.playUrl;
        console.info(`[AudioPlay] 正文规则解析 playUrlLen=${playUrl.length} lyricLen=${resolved.lyric.length}`);
      }
      if (playUrl.length === 0) {
        // 降级：通用 HTML 媒体地址抽取（无书源规则 / 规则失效时）
        const list: MediaCandidate[] = extractMediaCandidates(page.body, url);
        playUrl = list.length > 0 ? list[0].url : '';
        console.info(`[AudioPlay] 通用抽取候选=${list.length} playUrlLen=${playUrl.length}`);
      }
      if (playUrl.length === 0) {
        this.errorText = '这一章是播放页，且没找到音频地址（可用浏览器打开试试）';
        return;
      }
      console.info(`[AudioPlay] 起播 playUrl=${playUrl.substring(0, 160)}`);
      this.mediaUrl = playUrl;
      this.startPlayback();
    } catch (raw) {
      this.errorText = `加载失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
    } finally {
      this.loading = false;
    }
  }

  /**
   * 构造请求头：书源自定义 header（含 @js / 登录头 / UA）+ 该书源的 Cookie + Referer。
   * 抓播放页和 AVPlayer 播媒体都用这一份，解决「源需要鉴权时无解」。
   */
  private buildHeaders(source: BookSource | null, pageUrl: string): Map<string, string> {
    const headers: Map<string, string> = source === null
      ? new Map<string, string>()
      : source.getHeaderMap(DEFAULT_SOURCE_UA, true);
    if (!headers.has('Referer')) {
      headers.set('Referer', pageUrl);
    }
    if (source !== null) {
      try {
        const cookie: string = CookieStore.getCookieSync(source.getKey());
        if (cookie.length > 0 && !headers.has('Cookie')) {
          headers.set('Cookie', cookie);
        }
      } catch (e) {
        // cookie 读不到不阻断播放
      }
    }
    return headers;
  }

  /** 抓播放页 HTML（带书源 header/cookie/Referer）。解析交给 AudioUrlResolver / MediaUrlExtractor。 */
  private async fetchChapterPage(pageUrl: string): Promise<StrResponse> {
    try {
      return await HttpClient.get(pageUrl, this.requestHeaders);
    } catch (e) {
      return { ok: false, code: 0, body: '', headers: new Map<string, string>(),
        finalUrl: pageUrl, error: `${e}`, cookies: '', charset: '', callTime: 0 };
    }
  }

  /** 创建 AVPlayer 并播放（带书源 header；带代次校验，迟到回调不写野指针） */
  private prepareAndPlay(p: media.AVPlayer, gen: number): void {
    if (gen !== this.playerGeneration) {
      return;
    }
    const state: string = p.state;
    // AVPlayer 状态机：idle → initialized → prepared → playing。
    // prepare() 只能在 initialized/stopped 调；新建 player 在 setMediaSource 后
    // 可能仍是 idle，直接 prepare 会报 "The current state is idle"。
    // 所以：idle 就等 stateChange 到 initialized 再进来；其它状态按状态机处理。
    if (state === 'idle') {
      console.info(`[AudioPlay] prepareAndPlay gen=${gen} state=idle，等 initialized`);
      return; // stateChange 回调里收到 initialized 会再次调用本方法
    }
    if (state !== 'initialized' && state !== 'stopped') {
      console.info(`[AudioPlay] prepareAndPlay gen=${gen} 跳过 state=${state}`);
      return;
    }
    p.prepare().then((): void => {
      if (gen !== this.playerGeneration) {
        return;
      }
      console.info(`[AudioPlay] prepare() promise resolved gen=${gen} state=${p.state}`);
      // ⚠ prepare() 的 Promise resolve 早于状态机真正到 prepared！
      // 真机实测：then 里 p.state 仍是 initialized，此时 play() 被 SDK 拒绝
      // "current state is initialized. Play only supports prepared/paused/completed"。
      // 所以这里不 play，交给 stateChange('prepared') 回调去做（见 bindPlayerEvents）。
    }).catch((raw: ESObject): void => {
      const msg: string = `${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      console.error(`[AudioPlay] prepare 失败 gen=${gen}: ${msg}`);
      this.errorText = `播放失败：${msg}`;
    });
  }

  private startPlayback(): void {
    const gen: number = ++this.playerGeneration;
    const headers: Record<string, string> = {};
    this.requestHeaders.forEach((value: string, key: string): void => {
      headers[key] = value;
    });
    console.info(`[AudioPlay] startPlayback gen=${gen} url=${this.mediaUrl.substring(0, 140)} headers=${Object.keys(headers).join(',')}`);
    media.createAVPlayer().then((created: media.AVPlayer): Promise<void> => {
      // 迟到的回调（已切章/已离页）直接释放，不写 this.player
      if (gen !== this.playerGeneration) {
        created.release().catch((): void => {});
        return Promise.reject(new Error('stale player'));
      }
      this.player = created;
      this.bindPlayerEvents(created, gen);
      // 用 MediaSource 注入 header（created.url 无 header 入口），对齐上游 ExoPlayerHelper
      const src: media.MediaSource = media.createMediaSourceWithUrl(this.mediaUrl, headers);
      // HLS(fMP4) 流需要显式声明 MIME，否则 AVPlayer 探测容器失败报
      // "CONTAINER_ERR unsupport container format type, null"（猫耳FM m3u8 实测）。
      if (this.mediaUrl.toLowerCase().indexOf('.m3u8') >= 0) {
        src.setMimeType(media.AVMimeTypes.APPLICATION_M3U8);
        console.info(`[AudioPlay] setMimeType(APPLICATION_M3U8) gen=${gen}`);
      }
      return created.setMediaSource(src);
    }).then((): void => {
      // 不在这里直接 prepare：setMediaSource 后 player 可能仍是 idle，
      // 由 stateChange(initialized) 回调触发 prepareAndPlay。
      if (gen !== this.playerGeneration) {
        return;
      }
      console.info(`[AudioPlay] setMediaSource 完成 gen=${gen} state=${this.player?.state}`);
      // 若已是 initialized（同步到达），直接 prepare；否则等 stateChange
      const p: media.AVPlayer | null = this.player;
      if (p !== null) {
        this.prepareAndPlay(p, gen);
      }
    }).catch((raw: ESObject): void => {
      const msg: string = `${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      if (msg.indexOf('stale player') >= 0 || msg.indexOf('no player') >= 0) {
        return; // 切章/离页导致的正常取消，不报错误
      }
      console.error(`[AudioPlay] 播放失败 gen=${gen}: ${msg}`);
      this.errorText = `播放失败：${msg}`;
    });
  }

  private bindPlayerEvents(p: media.AVPlayer, gen: number): void {
    p.on('stateChange', (state: string): void => {
      if (gen !== this.playerGeneration) {
        return; // 旧 player 的事件丢弃
      }
      if (state !== 'completed') {
        console.info(`[AudioPlay] stateChange gen=${gen} state=${state}`);
        // 新建 player 在 setMediaSource 后由 idle → initialized，
        // 此时才允许 prepare()。避免此前直接 prepare 报 "state is idle"。
        if (state === 'initialized' && !this.prepared) {
          this.prepareAndPlay(p, gen);
        }
        // ⚠ prepare() 的 Promise resolve 早于状态真正到 prepared，
        // 所以 play() 必须等这个 stateChange('prepared') 回调（真机实测
        // 在 then 里 play 报 "current state is initialized"）。
        if (state === 'prepared' && !this.playing) {
          this.prepared = true;
          console.info(`[AudioPlay] stateChange(prepared) gen=${gen} → play()`);
          this.restorePosition();
          p.play();
          this.playing = true;
          console.info(`[AudioPlay] play() 已调用 gen=${gen}`);
        }
        // setSpeed 只能在 prepared/playing/paused/completed 调；
        // 在 playing 状态设一次（含初始倍速），避免刚 prepare 完报 5400102。
        if (state === 'playing') {
          this.applySpeed(p);
        }
        return;
      }
      console.info(`[AudioPlay] completed gen=${gen} → 下一章`);
      this.playing = false;
      // 播完自动切下一章（对齐上游 STATE_ENDED → AudioPlay.next()）
      this.persistPosition(true);
      this.seconds = 0;
      this.switchChapter(1);
    });
    p.on('timeUpdate', (time: number): void => {
      if (gen !== this.playerGeneration) {
        return;
      }
      this.seconds = time / 1000;
      this.persistPosition(false);
    });
    p.on('durationUpdate', (duration: number): void => {
      if (gen !== this.playerGeneration) {
        return;
      }
      this.duration = duration / 1000;
    });
    p.on('error', (err: ESObject): void => {
      if (gen !== this.playerGeneration) {
        return;
      }
      console.error(`[AudioPlay] player error gen=${gen}: ${err instanceof Error ? (err as Error).message : `${err}`}`);
      this.errorText = `播放器错误：${err instanceof Error ? (err as Error).message : `${err}`}`;
      this.playing = false;
    });
  }

  private applySpeed(p: media.AVPlayer): void {
    try {
      p.setSpeed(this.speed);
    } catch (e) {
      console.warn('[AudioPlay] setSpeed 失败: ' + `${e}`);
    }
  }

  private togglePlay(): void {
    const p: media.AVPlayer | null = this.player;
    if (p === null) {
      return;
    }
    try {
      if (this.playing) {
        p.pause();
        this.playing = false;
        this.persistPosition(true);
      } else {
        p.play();
        this.playing = true;
      }
    } catch (raw) {
      ToastHelper.short(`操作失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  private seekTo(seconds: number): void {
    const p: media.AVPlayer | null = this.player;
    if (p === null) {
      return;
    }
    try {
      p.seek(Math.max(Math.floor(seconds * 1000), 0));
      this.seconds = seconds;
    } catch (e) {
      console.warn('[AudioPlay] seek 失败: ' + `${e}`);
    }
  }

  private restorePosition(): void {
    if (this.restored) {
      return;
    }
    this.restored = true;
    const ctx = getContext(this) as common.UIAbilityContext;
    positionOf(ctx, this.bookUrl, this.chapterIndex).then((sec: number): void => {
      if (sec <= 1) {
        return;
      }
      // 用 AVPlayer.duration（prepared 后可读，单位 ms）做末尾守卫。
      // 旧版用 this.duration（初值 0，靠 durationUpdate 回填）→ 守卫恒真，
      // 会把旧进度 seek 到超过当前章末尾的位置，续听静默失效。
      const p: media.AVPlayer | null = this.player;
      const durSec: number = p === null ? 0 : p.duration / 1000;
      if (durSec > 0 && sec >= durSec - 1) {
        return; // 旧进度已接近/超过本章末尾，从头播
      }
      this.seekTo(sec);
      ToastHelper.short(`已从 ${formatClock(sec)} 继续播放`);
    }).catch((): void => {});
  }

  private persistPosition(force: boolean): void {
    if (this.bookUrl.length === 0 || this.seconds <= 0) {
      return;
    }
    const now: number = Date.now();
    const second: number = Math.floor(this.seconds);
    if (!force && (now - this.lastSaveAt < 5000 || second === this.lastSavedSecond)) {
      return;
    }
    this.lastSaveAt = now;
    this.lastSavedSecond = second;
    const ctx = getContext(this) as common.UIAbilityContext;
    savePosition(ctx, this.bookUrl, this.chapterIndex, this.seconds).catch((): void => {});
  }

  private releasePlayer(): void {
    // 递增代次：让在飞的 createAVPlayer().then 回调失效（否则迟到回调把旧 player 写回 = 野指针）
    this.playerGeneration++;
    const p: media.AVPlayer | null = this.player;
    this.player = null;
    if (p === null) {
      return;
    }
    try {
      p.off('stateChange');
      p.off('timeUpdate');
      p.off('durationUpdate');
      p.off('error');
    } catch (e) {
      // off 失败不阻塞释放
    }
    p.release().catch((): void => {});
  }

  /** 切换章节（同书内） */
  private async switchChapter(delta: number): Promise<void> {
    const target: number = this.chapterIndex + delta;
    if (target < 0) {
      ToastHelper.short('已经是第一章');
      return;
    }
    if (this.chapterDao === null) {
      return;
    }
    const next: BookChapter | null = await this.chapterDao.getChapterByIndex(this.bookUrl, target);
    if (next === null) {
      ToastHelper.short(delta > 0 ? '已经是最后一章' : '已经是第一章');
      return;
    }
    this.persistPosition(true);
    this.releasePlayer();
    this.chapterIndex = target;
    this.chapterTitle = next.title;
    this.mediaUrl = '';
    this.seconds = 0;
    this.duration = 0;
    this.prepared = false;
    this.playing = false;
    this.restored = false;
    this.lastSavedSecond = -1;
    this.loading = true;
    await this.boot();
  }

  /**
   * 标题栏（含副标题）。
   *
   * 原为自绘顶栏里的 Column{主标题 + 副标题}。自绘顶栏拿不到系统返回手势与标题动效，
   * 且 `.systemMaterial()` 挂普通 Row 不生效（`Material inactive: out of scope`）。
   * Navigation 的 .title() 接受 CustomBuilder，所以副标题原样保留、信息不丢。
   */
  @Builder
  navTitle() {
    Column() {
      Text('音频书')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontColor(this.colors.onSurface)
        .width('100%')
      if (this.chapterTitle.length > 0) {
        Text(this.chapterTitle)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  coverArea() {
    Column() {
      HIcon({ name: 'music', iconSize: 48, color: Md3ColorScheme.withAlpha(this.colors.primary, 0.85) })
      Text(this.chapterTitle.length > 0 ? this.chapterTitle : '音频')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .textAlign(TextAlign.Center)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 16 })
    }
    .width('100%')
    .padding(HMOS_GAP_SECTION)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  controls() {
    Column() {
      Slider({
        value: this.dragging ? this.seeking : this.seconds,
        min: 0,
        max: this.duration > 0 ? this.duration : 1,
        step: 1,
        style: SliderStyle.OutSet
      })
        .width('100%')
        .blockColor(this.colors.primary)
        .selectedColor(this.colors.primary)
        .onChange((value: number, mode: SliderChangeMode): void => {
          if (mode === SliderChangeMode.Begin) {
            this.dragging = true;
            this.seeking = value;
          } else if (mode === SliderChangeMode.Moving) {
            this.seeking = value;
          } else {
            // End / Click 都直接生效
            this.dragging = false;
            this.seekTo(value);
          }
        })

      Row() {
        Text(formatClock(this.dragging ? this.seeking : this.seconds))
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
        Blank()
        Text(formatClock(this.duration))
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')

      Row() {
        Button('上一章')
          .buttonStyle(ButtonStyleMode.TEXTUAL)
          .height(HMOS_TOUCH_TARGET_MIN)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.switchChapter(-1);
          })
        Blank()
        Stack() {
          HIcon({
            name: this.playing ? 'pause' : 'play',
            iconSize: 28,
            color: this.colors.onPrimary
          })
        }
        .width(64)
        .height(64)
        .borderRadius(HMOS_RADIUS_SHEET)
        .backgroundColor(this.colors.primary)
        .onClick((): void => {
          this.togglePlay();
        })
        .hoverEffect(HoverEffect.Highlight)
        Blank()
        Button('下一章')
          .buttonStyle(ButtonStyleMode.TEXTUAL)
          .height(HMOS_TOUCH_TARGET_MIN)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.switchChapter(1);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 8 })

      Row() {
        Text('倍速')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
        ForEach(SPEEDS, (rate: number) => {
          Text(`${rate}x`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.speed === rate ? this.colors.onPrimary : this.colors.onSurfaceVariant)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.speed === rate ? this.colors.primary
              : this.colors.surfaceContainerHigh)
            .margin({ left: 6 })
            .onClick((): void => {
              this.speed = rate;
              const p: media.AVPlayer | null = this.player;
              if (p !== null) {
                this.applySpeed(p);
              }
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (rate: number) => `audio-rate-${rate}`)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 12 })

      // 定时关闭：点选分钟后倒计时，到点暂停播放
      Row() {
        Text('定时关闭')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
        ForEach(SLEEP_OPTIONS, (mins: number) => {
          Text(mins === 0 ? '关' : `${mins}分`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.sleepMinutes === mins ? this.colors.onPrimary : this.colors.onSurfaceVariant)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.sleepMinutes === mins ? this.colors.primary
              : this.colors.surfaceContainerHigh)
            .margin({ left: 6 })
            .onClick((): void => {
              this.setSleepTimer(mins);
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (mins: number) => `sleep-${mins}`)
        if (this.sleepRemain > 0) {
          Blank()
          Text(formatClock(this.sleepRemain))
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 12 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /** 设置 / 取消定时关闭（mins = 0 表示关闭） */
  private setSleepTimer(mins: number): void {
    this.cancelSleepTimer();
    if (mins <= 0) {
      this.sleepMinutes = 0;
      this.sleepRemain = 0;
      ToastHelper.short('已关闭定时');
      return;
    }
    this.sleepMinutes = mins;
    this.sleepRemain = mins * 60;
    this.sleepTimer = setInterval((): void => {
      if (this.sleepRemain <= 1) {
        this.cancelSleepTimer();
        this.sleepMinutes = 0;
        this.sleepRemain = 0;
        const p: media.AVPlayer | null = this.player;
        if (p !== null) {
          p.pause();
        }
        this.playing = false;
        ToastHelper.short('定时到，已暂停');
        return;
      }
      this.sleepRemain = this.sleepRemain - 1;
    }, 1000);
  }

  private cancelSleepTimer(): void {
    if (this.sleepTimer >= 0) {
      clearInterval(this.sleepTimer);
      this.sleepTimer = -1;
    }
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {

        if (this.loading) {
          Column() {
            LoadingProgress()
              .width(40)
              .height(40)
              .color(this.colors.primary)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.errorText.length > 0) {
          Column() {
            Text(this.errorText)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.error)
              .textAlign(TextAlign.Center)
              .width('100%')
            if (this.mediaUrl.length > 0) {
              Button('用浏览器打开')
                .buttonStyle(ButtonStyleMode.NORMAL)
                .height(40)
                .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .margin({ top: 12 })
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => {
                  router.pushUrl({
                    url: 'pages/WebViewPage',
                    params: { url: this.mediaUrl, title: this.chapterTitle }
                  }).catch((e: Error) => {
                    ToastHelper.short(`打开失败：${e.message}`);
                  });
                })
            }
            // 出错时给「下一章」出口：当前章失效时切到下一章常能恢复播放，
            // 否则错误分支吞掉 controls 后用户被困在这一章（对齐上游 AudioPlay.next）。
            Button('下一章')
              .buttonStyle(ButtonStyleMode.NORMAL)
              .height(40)
              .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .margin({ top: 12 })
              .stateStyles({ pressed: { opacity: 0.6 } })
              .onClick((): void => {
                this.errorText = '';
                this.switchChapter(1);
              })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .padding(HMOS_MARGIN_SIDE)
        } else {
          Scroll() {
            Column() {
              this.coverArea()
              this.controls()
              if (this.mediaUrl.length > 0) {
                Text(this.mediaUrl)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                  .margin({ top: HMOS_GAP_CARD })
                  .copyOption(CopyOptions.LocalDevice)
              }
              Blank().height(HMOS_GAP_SECTION)
            }
            .width('100%')
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title(this.navTitle, {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
