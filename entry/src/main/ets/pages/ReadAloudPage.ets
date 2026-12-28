/**
 * 朗读控制页 —— 只做属性绑定与事件转发。
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/ui/book/read/aloud/ReadAloudDialog.kt
 *     → 播放/暂停/上一段/下一段/停止 + 语速/音量 + 引擎选择
 *   · app/src/main/java/io/legado/app/help/readaloud/BaseReadAloudService.kt（通知栏那套 UI）
 *     → 一期的「弹层式控制面板」：不做常驻通知，退出页面即停
 *
 * ⚠️ 本文件里**没有任何会算错的逻辑**（原因见 docs/UI-layer-verification-limits.md：
 *    `.compiler` 会把 build() 体整个清空，build() 内零类型检查）。分工：
 *      · 播放状态机 / 预取 / 跨章衔接 → readaloud/ReadAloudController.ets（169 条断言覆盖）
 *      · 真机出声（MediaKit）          → playback/AvPlayerSink.ets（只能真机验）
 *      · 引擎配置存取 / 出错脱敏        → playback/TtsEngineStore.ets
 *      · 会话装配 + 文案换算            → playback/ReadAloudWiring.ets
 *    非 build 方法只有三类：取色 token、事件转发、把会话状态搬进 @State。
 *
 * 段落高亮怎么来的（真机需对齐的一点）：
 *   `ReadAloudController.getSegments()` 给出本章全部 `SpeechSegment{text,start,end,index}`，
 *   当前播到哪一段由 `getPosition()` 给出（`segmentIndex`）。本页左侧的段列表直接渲染
 *   控制器的切句结果，所以高亮与播放**天然同一套下标**，不存在两套偏移互相打脸的问题。
 *   若要把高亮搬回阅读页正文里，才需要关心 `start/end` 与阅读器段落偏移是否同源
 *   （见 docs/P6-readaloud-handoff.md §4.4）。
 */

import { TYPO_TITLE_S, TYPO_BODY_L, TYPO_CAPTION } from '../theme/Typography';
import { HIcon } from '../ui/HarmonyIcon';
import {HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_CARD, HMOS_GAP_CARD,
  HMOS_FONT_SUBTITLE_L, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M, HMOS_BUTTON_HEIGHT_NORMAL} from '../theme/HmosTokens';
import { router } from '@kit.ArkUI';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_MEDIUM,
  MD3_RADIUS_LARGE,
  MD3_RADIUS_FULL,
  MD3_TOUCH_TARGET_MIN,
  MD3_STATE_PRESS_OPACITY,
  MD3_ELEVATION_LEVEL1,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { ToastHelper } from '../ui/ToastHelper';
import { WindowImmersive } from '../theme/WindowImmersive';
import { MediaSessionBridge, MediaSessionHooks, MediaPlaybackState } from '../playback/MediaSessionBridge';
import { LoadingView, LoadingState } from '../ui/LoadingView';
import { AppSlider, SliderChangeEvent } from '../ui/AppSlider';
import { DropDownMenu, DropDownMenuGroup, DropDownOption, DropDownSelectEvent } from '../ui/DropDownMenu';
import { ReadAloudPosition, ReadAloudState } from '../readaloud/ReadAloudController';
import { SpeechSegment } from '../readaloud/SpeechSplitter';
import { TtsEngineConfig, TtsEngineStore } from '../playback/TtsEngineStore';
import { CloudTtsEngineSync } from '../playback/CloudTtsEngineSync';
import { AudioDownloadResult, ChapterAudioProgress } from '../data/dao/ReadAloudAudioDownloadDao';
import {
  PageAloudListener,
  ReadAloudRouteParams,
  ReadAloudSession,
  ReadAloudText,
  ReadAloudVoiceMode,
  ReaderChapterSource
} from '../playback/ReadAloudWiring';
import { BookChapter } from '../core/BookChapter';
import { AloudSessionHolder } from '../playback/AloudSessionHolder';
import { AloudFloatOverlay } from '../ui/AloudFloatOverlay';
import { AudioSessionHolder } from '../playback/AudioSession';
import { AudioFloatOverlay } from '../ui/AudioFloatOverlay';
import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { image } from '@kit.ImageKit';
import { DbProvider } from '../data/db/DbProvider';
import { BookDao } from '../data/dao/BookDao';
import { Book } from '../core/Book';
import { CastSyntaxConfig, decodeCastSyntax } from '../core/CastSyntax';
import { CastVoiceBinding, CastRuleSpec } from '../core/CastMarkup';
import { SpeakerCharacterSpec } from '../core/LocalSpeakerResolver';
import { ReadAloudSpeech, READ_ALOUD_MANAGED_BY_CONFIGURED_TTS } from '../core/ReadAloudSpeech';
import { buildEngineVoiceEntries, syncVoiceCatalog, VoiceCatalogEntry } from
  '../readaloud/SpeechVoiceRouter';
import { ReadAloudVoiceDao } from '../data/dao/TtsDao';
import { RegexCastRuleDao, VoicePoolDao, VoiceBindingDao, VoiceBindingRow,
  VoiceEffectPresetDao } from '../data/dao/VoiceDao';
import { VoiceEffectPreset } from '../core/VoiceEffectPreset';
import { enabledVoiceIdsOf, pickRotationPoolId } from '../core/VoicePoolRotation';
import { BgmPlayer } from '../playback/BgmPlayer';
import { CharacterProfileDao } from '../data/dao/BookLoreDao';
import { BookCharacterProfile } from '../core/BookKnowledge';
import { RegexCastRule } from '../core/RegexCastRule';
import { VoicePool } from '../core/VoicePoolEntities';
import { ChapterRoleAssignment } from '../core/ChapterRoleAssignment';
import { CastCharacterDao, ChapterRoleAssignmentDao } from '../data/dao/CastDao';
import { CastCharacter } from '../core/CastCharacter';
import { AppPrefs, PREF_READ_ALOUD_MULTI_ROLE } from '../utils/AppPrefs';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';

/** 全局色板缓存键（P4 主题服务写这里） */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 多角色识别符号配置的 preferences 键（与 MultiRoleRecognitionPage 一致） */
const CAST_SYNTAX_KEY: string = 'castSyntax';

/** 引擎下拉项的 id 前缀 */
const MENU_ID_ENGINE_PREFIX: string = 'engine:';

/** 字号（fp） */
const PAGE_TITLE_FONT_SIZE: number = TYPO_TITLE_S;
const SECTION_FONT_SIZE: number = TYPO_BODY_L;
const BODY_FONT_SIZE: number = TYPO_BODY_L;
const META_FONT_SIZE: number = TYPO_CAPTION;
const CHIP_FONT_SIZE: number = TYPO_CAPTION;
/** 尺寸（vp） */
const PAGE_PADDING: number = 16;
const HEADER_HEIGHT: number = 56;
const CONTROL_BUTTON_SIZE: number = 52;
/** 书封宽高比（宽/高）：3:4 规格 */
const COVER_ASPECT: number = 0.72;
const CONTROL_BUTTON_MAIN_SIZE: number = 64;
const CHIP_RADIUS: number = 999;
const CHIP_PADDING_H: number = 10;
const SEGMENT_ROW_RADIUS: number = 8;
const PARAGRAPH_GAP: number = 8;
/** 不透明度 */
const SECONDARY_TEXT_OPACITY: number = 0.62;
const DISABLED_OPACITY: number = 0.38;
/** 语速滑块范围（与 TtsEngineStore 的倍速区间一致） */
const SPEED_MIN: number = 0.5;
const SPEED_MAX: number = 3.0;
const SPEED_STEP: number = 0.1;
const SPEED_DEFAULT: number = 1.0;
/** 音量滑块 */
const VOLUME_MIN: number = 0;
const VOLUME_MAX: number = 1;
const VOLUME_STEP: number = 0.05;
const VOLUME_DEFAULT: number = 1;

/** 未显式传入色板时的兜底：优先 AppStorage 全局色板，否则 MD3 亮色基准 */
function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
export struct ReadAloudPage {
  /** 主题色板（P4 主题服务写入 AppStorage） */
  @StorageLink('appColorScheme') private colors: Md3ColorScheme = resolveColors();

  /** 播放状态（字符串枚举，直接当 @State 用） */
  @State private stateValue: ReadAloudState = ReadAloudState.IDLE;
  /** 是否正在播（控制按钮形态用） */
  @State private playing: boolean = false;
  /** 是否已经播完整本 */
  @State private finished: boolean = false;
  /** 当前章标题 / 章序号文案 */
  @State private chapterTitle: string = '';
  /** 书名 / 作者 / 封面：沉浸式播放页要展示，从 bookUrl 查库补上（路由只带 url） */
  @State private bookName: string = '';
  @State private bookAuthor: string = '';
  @State private coverUrl: string = '';
  @State private chapterNumber: string = '';
  /** 当前章序号（下载音频用） */
  @State private currentChapterIndex: number = 0;
  /** 下载本章音频 */
  @State private audioDownloading: boolean = false;
  @State private audioTip: string = '';
  /** 媒体会话（锁屏/耳机/通知中心播控；建立失败只降级，不影响朗读） */
  // 全局共享：退出页面/切到别的 App 都不能撤它，否则后台播会被系统冻结
  private mediaSession: MediaSessionBridge = MediaSessionBridge.shared();
  /** 上一次写进媒体卡片的章节名（只在章节变化时重设元数据） */
  private lastMediaChapter: string = '';
  /** 上次推给系统的书名（DB 书名后到时要能补推） */
  private lastMediaBook: string = '';
  /** 当前段在章内的下标（0 基）与段总数 */
  @State private segmentIndex: number = -1;
  @State private segmentTotal: number = 0;
  /** 本章切句结果（左侧列表渲染源） */
  @State private segments: SpeechSegment[] = [];
  /** 需要高亮的行下标（-1 = 无） */
  @State private highlightIndex: number = -1;
  /** 当前段文本（顶部大字卡片） */
  @State private currentText: string = '';
  /** 段内播放进度 0..1（细进度条） */
  @State private audioRatio: number = 0;
  /** 段进度条百分比（0..100） */
  @State private segmentPercent: number = 0;

  /** 可用引擎（下拉） */
  @State private engines: TtsEngineConfig[] = [];
  @State private engineIndex: number = 0;
  @State private engineMenuExpanded: boolean = false;
  /** 当前引擎的音色列表与选中下标 */
  @State private voices: string[] = [];
  @State private voiceIndex: number = 0;
  /** 朗读模式（多角色 / 单引擎），首屏状态卡显示 */
  @State private voiceModeLabel: string = '单引擎朗读';
  @State private voiceModeSummary: string = '';
  @State private voiceModeMultiRole: boolean = false;
  /** 多角色朗读开关（关 = 单引擎朗读），落盘到 preferences */
  @State private multiRoleOn: boolean = true;

  /** 语速 / 音量 / 段定位滑块（AppSlider 是 @Link 双向绑定，必须是 @State） */
  @State private speedValue: number = SPEED_DEFAULT;
  @State private volumeValue: number = VOLUME_DEFAULT;
  @State private seekValue: number = 1;

  /** 错误提示（空串 = 无） */
  @State private errorText: string = '';
  /** 定时关闭面板是否展开 */
  @State private sleepPanelVisible: boolean = false;
  /** 定时关闭：剩余毫秒（0 = 未开启）。用于面板上的倒计时文案 */
  @State private sleepRemainMs: number = 0;
  /** 章节模式：播完当前章就停 */
  @State private sleepAtChapterEnd: boolean = false;
  /** 定时的 tick 句柄（-1 = 未开启） */
  private sleepTickId: number = -1;
  /** 定时到期时间戳（0 = 未开启，分钟模式用） */
  private sleepDeadline: number = 0;
  /** 轻提示（会话级 notice，非错误） */
  @State private noticeText: string = '';
  /** 首屏状态 */
  @State private loading: boolean = true;
  @State private bootFailed: boolean = false;
  /** 一个引擎都没配 */
  @State private noEngine: boolean = false;

  /** 会话（普通字段：不参与渲染，只作句柄） */
  private session: ReadAloudSession | null = null;
  private listener: PageAloudListener = new PageAloudListener();
  /** 路由入参 */
  private bookUrl: string = '';
  private startChapter: number = -1;
  private startSegment: number = 0;
  /** 章内字符偏移（-1 = 不用）：阅读页传过来，用于「从当前页接着读」 */
  private startCharOffset: number = -1;
  /** 第五层①：朗读播放页同样进入自动全屏沉浸（与阅读页共用偏好） */
  private immersiveOn: boolean = false;
  /** 偏好已解析完成：避免首次 onPageShow 用初始 false 去恢复系统条 */
  private immersiveLoaded: boolean = false;

  /* ═══════════════════════ 生命周期 ═══════════════════════ */

  aboutToAppear(): void {
    // 第五层①：朗读播放页进入即自动全屏沉浸，与阅读页同一偏好
    WindowImmersive.loadAndApply(getContext(this) as common.Context).then((on: boolean): void => {
      this.immersiveOn = on;
      this.immersiveLoaded = true;
    });
    // 播放页自己有完整控制（进度/语速/章节），收起全局胶囊，避免叠两层
    AloudFloatOverlay.setSuppressed(true);
    this.boot();
  }

  /**
   * 从引擎设置页返回时刷新引擎列表（配置可能被改过）。
   * 之前在「一个引擎都没有」的空态停住的话，这里要接着把会话装起来，
   * 否则用户配完引擎回来还是一屏空态。
   */
  onPageShow(): void {
    // 第五层①：从目录/引擎设置页返回时窗口系统条可能被改过，重新落地一次沉浸
    if (this.immersiveLoaded) {
      WindowImmersive.apply(getContext(this) as common.Context, this.immersiveOn);
    }
    // 会话被对方（音频播放）互斥踢掉时自愈：重建，避免卡在失效会话上
    if (this.session !== null && this.session.isReleased()) {
      console.info('[ReadAloudPage] 会话已被互斥释放，重新 boot');
      this.session = null;
      this.boot();
      return;
    }
    // 目录点章 → back 回来时，从 AppStorage 取待切章节（避免多层路由栈）。
    // **先取后删**：不管本次能不能消费都清掉，否则键会残留到之后某次
    // onPageShow 被当成本次用户意图执行（莫名跳章）。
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
    if (pending !== undefined && pending >= 0 && pendingBook === this.bookUrl
      && (pendingTarget === undefined || pendingTarget === 'pages/ReadAloudPage')
      && (pendingTs === undefined || Date.now() - pendingTs < 60000)) {
      if (this.session !== null) {
        this.switchToChapterIndex(pending);
      } else {
        // 会话还没起来（首屏 boot 中 / 刚被互斥释放）→ 让 boot 直接从这一章开始，
        // 否则这次点击就白点了
        this.startChapter = pending;
        this.currentChapterIndex = pending;
      }
    }
    if (this.loading) {
      return;
    }
    // bootFailed 时不能跳过刷新：用户可能刚在引擎页修好配置，
    // 这里要先清失败态再重扫引擎列表，否则永远停在错误屏（P2）
    if (this.bootFailed) {
      this.bootFailed = false;
      this.refreshEnginesFromStore();
      if (this.engines.length > 0 && this.bookUrl.length > 0) {
        this.boot();
      }
      return;
    }
    this.refreshEnginesFromStore();
    if (this.session === null && this.engines.length > 0 && this.bookUrl.length > 0) {
      this.boot();
    }
    // 从别的页面回来（不是首次 boot，页面实例还在）：aboutToDisappear 里
    // listener 被 detach 过，会话仍指着那个已清空的旧引用 —— 不重绑的话
    // 段号、进度、播放状态都不会再刷新到界面上。
    if (this.session !== null) {
      this.session.rebindListener(this.listener);
      this.refreshFromSession();
      // 从引擎设置页切了引擎 → 立即把当前会话切过去（引擎与音色未变时内部直接返回）
      this.syncSessionEngine().catch((raw: ESObject): void => {
        console.error('[ReadAloudPage] 返回时切换引擎失败: ' + `${raw}`);
      });
    }
  }

  /** 返回朗读页时把会话引擎与 store 当前选择对齐 */
  private async syncSessionEngine(): Promise<void> {
    const session: ReadAloudSession | null = this.session;
    const engine: TtsEngineConfig | null = this.currentEngine();
    if (session === null || engine === null) {
      return;
    }
    await session.switchEngine(engine, this.currentVoice());
    this.refreshFromSession();
  }

  /** 跳引擎设置/目录等子页时恢复系统条：onPageHide 不销毁本页，aboutToDisappear 不会执行 */
  onPageHide(): void {
    if (this.immersiveOn) {
      WindowImmersive.apply(getContext(this) as common.Context, false);
    }
  }

  /** 页面销毁：停播 + 释放播放器（MediaKit 的 AVPlayer 必须显式 release） */
  aboutToDisappear(): void {
    // 第五层①：离页恢复系统条，否则回到阅读页/书架会顶到状态栏底下
    if (this.immersiveOn) {
      WindowImmersive.apply(getContext(this) as common.Context, false);
    }
    AloudFloatOverlay.setSuppressed(false);
    // 定时器必须先清：页面销毁后回调还会跑一次，那时 session 已经不可用
    this.cancelSleepTimer();
    // ⚠ 这里**不释放**朗读会话 —— 这正是「后台播放」：
    // 退出播放页、回到阅读页、切到别的 tab，声音都继续。
    // 只做两件事：
    // 只解绑回调：否则会话还在播，回调继续往已销毁页面的 @State 上写。
    //
    // ⚠ 媒体会话**不能撤**。之前这里写了 `mediaSession.destroy()`，
    // 结果切到别的 App 时 AVSession 被销毁 —— 系统不再认为本应用在播音频，
    // 长时任务失效，几十秒后进程被冻结，声音就断了。
    // 用户实测「改造前能后台播、改造后不能」就是这一行的锅。
    // AVSession 现在归 MediaSessionBridge.shared() 管，活到 release 为止。
    this.listener.detach();
    this.lastMediaChapter = '';
    // 还在播 → 把控制权交给浮动条（后台播放的可视入口）。
    // 状态先写 AppStorage，浮动条那边 @StorageLink 直接读。
    const live: ReadAloudSession | null = this.session;
    if (live !== null) {
      AppStorage.setOrCreate<boolean>('aloudFloatPlaying', live.isPlaying());
      AppStorage.setOrCreate<string>('aloudFloatCover', this.coverUrl);
      // 书名/封面到手了 → 补推一次元数据（实况窗的书名与封面来自这里）。
      // 这里是 then 回调（loadBookMeta 不是 async），所以只发不等。
      this.pushMediaMetadata().catch((raw: ESObject): void => {
        console.warn('[ReadAloud] 补推媒体元数据失败: ' + `${raw}`);
      });
      AppStorage.setOrCreate<string>('aloudFloatBook', this.bookName);
      // 浮动条点封面要能回到播放页，需要 bookUrl 作参数
      AppStorage.setOrCreate<string>('aloudFloatBookUrl', this.bookUrl);
      // 离开播放页 → 放开抑制，全局胶囊会由轮询重新挂上
    }
    this.session = null;
  }

  /**
   * 系统返回键：照常返回，但**不停**朗读。
   *
   * 原注释是「先停掉声音再退，避免退到阅读页还有人在念」—— 那是在没有后台
   * 播放需求时的判断。现在要求后台继续播，返回就等于「收起播放器」，
   * 声音留着，由浮动条或通知栏控制。
   */
  onBackPress(): boolean {
    return false;
  }

  /* ═══════════════════════ 非 build 逻辑（可被类型检查） ═══════════════════════ */

  /**
   * 首屏装配：
   *   参数 → 引擎列表 → 打开书（目录）→ 建会话 → 从阅读位置开始播。
   * 任何一步失败都落到 `bootFailed + errorText`，页面显示可读原因与重试按钮。
   */
  /** 本书 ReadConfig.ttsEngine（单本朗读引擎覆盖；空串 = 跟随全局选中引擎） */
  private bookTtsEngine: string = '';

  /**
   * 查书籍元数据（封面 / 书名 / 作者）与本书朗读引擎覆盖。
   *
   * 朗读页从路由只拿到 bookUrl，但沉浸式播放页要展示封面和书名。
   * 不阻塞 boot：查不到就用「书名首字」占位，朗读本身不受影响。
   */
  private async loadBookMeta(): Promise<void> {
    const url: string = this.bookUrl;
    if (url.length === 0) {
      return;
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const book: Book | null = await new BookDao(store).getBook(url);
      if (book === null) {
        return;
      }
      this.bookName = book.name;
      this.bookAuthor = book.author;
      // 单本书朗读设置里的 TTS 引擎覆盖
      this.bookTtsEngine = book.readConfigObj().ttsEngine;
      // 立刻写 AppStorage：全局胶囊（OverlayManager）没有页面态，只能从这里取。
      // 不写的话，一直停在播放页期间胶囊显示的是「书」占位字。
      AppStorage.setOrCreate<string>('aloudFloatBook', book.name);
      AppStorage.setOrCreate<string>('aloudFloatBookUrl', this.bookUrl);
      // 自定义封面优先，与书架展示口径一致
      this.coverUrl = book.customCoverUrl.length > 0 ? book.customCoverUrl : book.coverUrl;
      AppStorage.setOrCreate<string>('aloudFloatCover', this.coverUrl);
    } catch (raw) {
      // 封面缺失不该拦住朗读
      console.warn('[ReadAloud] 书籍元数据读取失败: ' + `${raw}`);
    }
  }

  private async boot(): Promise<void> {
    this.loading = true;
    this.bootFailed = false;
    this.errorText = '';
    const params: ReadAloudRouteParams = ReadAloudRouteParams.from(router.getParams());
    this.bookUrl = params.bookUrl;
    this.startChapter = params.chapterIndex;
    this.startSegment = params.segmentIndex;
    this.startCharOffset = params.charOffset;
    // 朗读与音频播放互斥：上一本书的音频如果还在播，先停掉（否则两路声音共存、
    // 两条浮动条也叠在一起）。
    // ⚠ 用 releaseAsync 等实况窗撤干净再往下走：迟到的 destroy 会把朗读刚建好
    // 的 AVSession 置空，实况窗就「没及时更新」或直接消失了。
    if (AudioSessionHolder.has()) {
      console.info('[ReadAloud] 检测到音频在播，先停掉（互斥）');
      AudioFloatOverlay.setSuppressed(true);
      await AudioSessionHolder.releaseAsync();
    }
    await this.loadBookMeta();

    const store: TtsEngineStore = TtsEngineStore.shared();
    try {
      await store.load();
      // 内置系统朗读引擎（鸿蒙）：没有时补一条，保证「装上就能读」
      await store.ensureSystemEngine();
      // 云引擎页写的是 DB，朗读页读的是 TtsEngineStore：进入前先同步一次
      await CloudTtsEngineSync.sync();
    } catch (raw) {
      this.failBoot('读取引擎配置失败：' + TtsEngineStore.reasonOf(raw));
      return;
    }
    this.refreshEnginesFromStore();
    if (this.engines.length === 0) {
      this.noEngine = true;
      this.loading = false;
      return;
    }
    if (this.bookUrl.length === 0) {
      this.failBoot('缺少书籍参数（bookUrl），无法朗读');
      return;
    }

    // 已有同一本书的会话在播 → 接管它，不要从头再起一个
    // （从阅读页/后台回到播放页时走这条：进度、播放状态原样接上）
    const live: ReadAloudSession | null = AloudSessionHolder.get();
    if (live !== null && AloudSessionHolder.owns(this.bookUrl)) {
      this.session = live;
      this.wireListener(live);
      // 把会话的回调重新指到**本页面**的 listener 上。
      live.rebindListener(this.listener);
      // 目录/书签点了别的章 → 同书会话也要切到那一章（否则一直放旧章）。
      // 浮动条回跳 startChapter 传的是会话自己的当前章 → 相等，不切，恢复现场。
      const wantChapter: number = this.startChapter;
      const liveChapter: number = live.currentChapterIndex();
      if (wantChapter >= 0 && wantChapter !== liveChapter) {
        const engine: TtsEngineConfig | null = this.currentEngine();
        if (engine !== null) {
          this.segmentIndex = -1;
          const switched: boolean = await live.start(engine, wantChapter, 0,
            this.speedValue, this.currentVoice());
          console.info(`[ReadAloudPage] 同书切章 ${liveChapter} → ${wantChapter} ok=${switched}`);
        }
      }
      this.loading = false;
      this.refreshFromSession();
      this.setupMediaSession();
      return;
    }
    // 换了另一本书：先把旧会话收掉，并**等它把进度存完**，再起新会话。
    //
    // 用户规则：后台听着 A，在 B 上点朗读 → 保存 A 的播放进度，然后开始播 B。
    // 所以这里必须 await：release() 内部会 await 最后一笔进度落盘。
    // 不等待的话，B 起播和 A 存盘会并发，A 的位置可能写到一半就被新会话的
    // 状态盖掉（两本书共用同一套 durChapter 字段之外的时序问题）。
    if (live !== null) {
      try {
        await AloudSessionHolder.release();
      } catch (raw) {
        console.warn('[ReadAloudPage] 换书时释放旧会话失败: ' + TtsEngineStore.reasonOf(raw));
      }
    }

    const session: ReadAloudSession = new ReadAloudSession(this.listener);
    this.session = session;
    // 交给全局持有者 —— 页面销毁后它还要继续播，不能再跟着页面走
    AloudSessionHolder.set(session, this.bookUrl);
    this.wireListener(session);
    // 多角色识别符号：默认符号先挂上，让分配表/正则规则/本地人物识别都能生效；
    // 用户自定义符号读出来后再覆盖（读不到就当没有，不影响朗读）
    session.setCastSyntax(new CastSyntaxConfig());
    const uiCtx = getContext(this) as common.Context;
    AppPrefs.getString(uiCtx, CAST_SYNTAX_KEY, '').then((text: string) => {
      if (text.length === 0) {
        return;
      }
      const config: CastSyntaxConfig = decodeCastSyntax(text);
      session.setCastSyntax(config);
    }).catch((): void => {});
    // 多角色朗读开关（默认开）：关掉后按单引擎朗读，重启后保持上次选择
    AppPrefs.getNumber(uiCtx, PREF_READ_ALOUD_MULTI_ROLE, 1).then((value: number) => {
      const on: boolean = value !== 0;
      this.multiRoleOn = on;
      session.setMultiRoleEnabled(on);
      this.refreshVoiceMode();
    }).catch((): void => {});
    this.loadCastBindings(session);
    const opened: boolean = await session.openBook(this.bookUrl);
    if (!opened) {
      this.failBoot(session.lastError());
      return;
    }
    const engine: TtsEngineConfig | null = this.currentEngine();
    if (engine === null) {
      this.noEngine = true;
      this.loading = false;
      return;
    }
    this.speedValue = this.clampSpeed(this.speedValue);
    this.voices = engine.voices;
    this.voiceIndex = 0;
    this.seekValue = 1;
    // 有字符偏移就从偏移处开始（阅读页「从当前页接着读」）；
    // 没传（如从目录直接进）才按段序号走，等价于原来的章首语义。
    const started: boolean = this.startCharOffset >= 0
      ? await session.startAt(engine, this.startChapter, this.startCharOffset,
        this.speedValue, this.currentVoice())
      : await session.start(engine, this.startChapter, this.startSegment,
        this.speedValue, this.currentVoice());
    this.loading = false;
    this.refreshFromSession();
    if (started) {
      // 媒体会话：锁屏/耳机/通知中心的播控入口。失败不阻断朗读。
      this.setupMediaSession();
    }
    if (!started) {
      const message: string = session.lastError();
      this.errorText = message.length > 0 ? message : '这一章没有可朗读的正文';
      ToastHelper.long(this.errorText);
    }
  }

  /** 监听桥：控制器的四个回调 → 页面 @State */
  private wireListener(session: ReadAloudSession): void {
    this.listener.onStateCb = (state: ReadAloudState): void => {
      this.stateValue = state;
      this.playing = state === ReadAloudState.PLAYING;
      this.refreshFromSession();
      this.syncMediaState(state);
      // 朗读 BGM：跟随朗读状态起播/暂停/停止，失败静默降级，绝不阻断朗读
      BgmPlayer.shared().applyFromPrefs(getContext(this) as common.Context, `${state}`)
        .catch((): void => {});
    };
    this.listener.onPositionCb = (position: ReadAloudPosition): void => {
      this.applyPosition(position);
    };
    this.listener.onErrorCb = (message: string): void => {
      // 控制器给的已经是「引擎名 + 状态码」的人话，这里只补一次脱敏
      const safe: string = TtsEngineStore.sanitize(message, this.currentEngine());
      this.errorText = safe;
      this.playing = false;
      ToastHelper.long(safe);
    };
    this.listener.onChapterEndCb = (chapterIndex: number): void => {
      // 章节模式：这里立刻收停，别让「自动下一章」把用户已经睡着的夜里继续念下去。
      // 先判定时再写提示，避免先提示「继续下一章」再暂停的自相矛盾文案。
      if (this.sleepAtChapterEnd) {
        this.sleepAtChapterEnd = false;
        this.session?.pause();
        this.noticeText = '已播完' + ReadAloudText.chapterNumberText(chapterIndex) + '，定时到已暂停';
        return;
      }
      this.noticeText = '已播完' + ReadAloudText.chapterNumberText(chapterIndex) + '，继续下一章';
    };
    session.onAudioProgress = (ratio: number): void => {
      this.audioRatio = ratio;
    };
  }

  /** 首屏失败 */
  private failBoot(message: string): void {
    this.loading = false;
    this.bootFailed = true;
    this.errorText = message.length > 0 ? message : '朗读初始化失败';
    ToastHelper.long(this.errorText);
  }

  /** 重新装配（失败态的重试按钮） */
  private async retryBoot(): Promise<void> {
    await this.shutdownAndWait();
    await this.boot();
  }

  /** 关闭会话（同步入口：内部异步，失败只记日志） */
  private shutdown(): void {
    const task: Promise<void> = this.shutdownAndWait();
    task.then((): void => {
    }).catch((raw: ESObject): void => {
      console.warn('[ReadAloudPage] 释放会话失败: ' + TtsEngineStore.reasonOf(raw));
    });
  }

  /** 关闭会话（可 await；重试路径要等它把播放器释放干净） */
  private async shutdownAndWait(): Promise<void> {
    const session: ReadAloudSession | null = this.session;
    this.session = null;
    BgmPlayer.shared().stop();
    // 媒体会话先撤：避免播控命令打到已释放的播放器
    await this.mediaSession.destroy();
    this.lastMediaChapter = '';
    if (session === null) {
      return;
    }
    // 这个会话可能同时被全局持有。必须通过 holder 释放，否则 holder 里会
    // 残留一个「已释放」的会话：owns() 仍返回 true，重进播放页会接管它，
    // 用户一按播放就收到「播放器已释放，无法继续播放」。
    if (AloudSessionHolder.get() === session) {
      await AloudSessionHolder.release();
      return;
    }
    await session.release();
  }

  /** 把会话状态整体搬进 @State（状态变化/换段/换章后调用） */
  private refreshFromSession(): void {
    const session: ReadAloudSession | null = this.session;
    if (session === null) {
      return;
    }
    this.stateValue = session.state();
    this.playing = session.isPlaying();
    this.finished = session.hasFinished();
    this.segments = session.segments();
    this.segmentTotal = this.segments.length;
    this.applyPosition(session.position());
    const sinkError: string = session.lastError();
    if (sinkError.length > 0) {
      this.errorText = sinkError;
    }
    this.refreshVoiceMode();
  }

  /** 从会话取朗读模式摘要，刷新首屏「多角色 / 单引擎」状态卡 */
  private refreshVoiceMode(): void {
    const session: ReadAloudSession | null = this.session;
    if (session === null) {
      return;
    }
    const mode: ReadAloudVoiceMode = session.voiceMode();
    this.voiceModeLabel = mode.modeLabel;
    this.voiceModeSummary = mode.summary;
    this.voiceModeMultiRole = mode.multiRole;
    this.multiRoleOn = mode.multiRoleOn;
  }

  /**
   * 多角色朗读开关：关掉即单引擎朗读（所有段落走当前引擎与所选音色），
   * 打开按角色绑定 / 正则规则 / 人物档案自动切换。切换后立即落盘并重开当前段。
   */
  private onToggleMultiRole(on: boolean): void {
    // 初始化回显 / 偏好异步回读时 onChange 也会触发，值没变就不重复处理
    if (on === this.multiRoleOn) {
      return;
    }
    this.multiRoleOn = on;
    const session: ReadAloudSession | null = this.session;
    if (session !== null) {
      session.setMultiRoleEnabled(on);
      this.refreshVoiceMode();
    }
    AppPrefs.setNumber(getContext(this) as common.Context, PREF_READ_ALOUD_MULTI_ROLE, on ? 1 : 0)
      .catch((): void => {});
    this.noticeText = on ? '已开启多角色朗读' : '已切换到单引擎朗读';
    if (session !== null) {
      session.restartCurrentSegment().then((): void => {
        this.refreshFromSession();
      }).catch((): void => {});
    }
  }

  /** 位置 → 章信息 / 段下标 / 高亮行 / 进度 */
  private applyPosition(position: ReadAloudPosition): void {
    if (position.chapterIndex >= 0) {
      this.currentChapterIndex = position.chapterIndex;
    }
    this.chapterTitle = ReadAloudText.chapterText(position);
    this.chapterNumber = ReadAloudText.chapterNumberText(position.chapterIndex);
    this.segmentIndex = position.isValid() ? position.segmentIndex : -1;
    this.currentText = position.isValid() ? position.text : '';
    this.highlightIndex = ReadAloudText.highlightIndexOf(position, this.segments);
    // 章节变了就更新锁屏卡片标题（内部会判重，不会每次进度回调都写）
    this.pushMediaMetadata();
    this.segmentPercent = ReadAloudText.progressPercent(this.segmentIndex, this.segmentTotal);
    const nextSeek: number = this.segmentIndex >= 0 ? this.segmentIndex + 1 : 1;
    if (Math.abs(nextSeek - this.seekValue) >= 1) {
      this.seekValue = nextSeek;
    }
  }

  /** 引擎列表刷新（保留当前选择） */
  private refreshEnginesFromStore(): void {
    const store: TtsEngineStore = TtsEngineStore.shared();
    const list: TtsEngineConfig[] = store.listEnabled();
    const previousKey: string = this.engines.length > 0 && this.engineIndex < this.engines.length
      ? this.engines[this.engineIndex].engineKey : store.selectedKey();
    this.engines = list;
    this.noEngine = list.length === 0;
    // 优先使用本书 ReadConfig.ttsEngine，其次跟随 store 里落盘的选中引擎
    // （引擎设置页「使用」/新建后即时生效），选中的被停用或删除时再退回上一次的引擎，最后兜底第一项。
    const preferredKeys: string[] = [this.bookTtsEngine, store.selectedKey(), previousKey];
    let index: number = -1;
    for (let k: number = 0; k < preferredKeys.length && index < 0; k++) {
      for (let i: number = 0; i < list.length; i++) {
        if (list[i].engineKey === preferredKeys[k]) {
          index = i;
          break;
        }
      }
    }
    if (index < 0) {
      index = 0;
    }
    this.engineIndex = index;
    this.voices = list.length > 0 ? list[index].voices : [];
    if (this.voiceIndex >= this.voices.length) {
      this.voiceIndex = 0;
    }
  }

  /**
   * 多角色配音：读本书的角色→音色绑定，并把「哪句归谁」的读取器交给朗读会话。
   *
   * 两件事都失败不要紧 —— 朗读继续，只是没有多角色区分（不影响基础功能）。
   */
  private loadCastBindings(session: ReadAloudSession): void {
    if (this.bookUrl.length === 0) {
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      const charDao: CastCharacterDao = new CastCharacterDao(store);
      const assignDao: ChapterRoleAssignmentDao = new ChapterRoleAssignmentDao(store);
      const bookUrl: string = this.bookUrl;
      session.setCastAssignmentLoader((chapterIndex: number): Promise<ChapterRoleAssignment[]> => {
        return assignDao.byChapter(bookUrl, chapterIndex);
      });
      // 音效预设目录：角色/正则规则按预设名解析音高与语速
      new VoiceEffectPresetDao(store).all().then((presets: VoiceEffectPreset[]): void => {
        session.setVoiceEffectPresets(presets);
      }).catch(() => {});
      // 音色池轮换：选默认池（或第一个启用且有成员的池），旁白段按段轮换音色
      this.loadVoicePoolRotation(store, session).then((): void => {
        this.refreshVoiceMode();
      }).catch((e: Error) => {
        console.warn('[ReadAloud] 读音色池轮换失败: ' + e.message);
      });
      // 音色目录：把已配置引擎的音色同步进 read_aloud_voices，
      // 让角色绑定能从 voiceId 反查引擎类型/引擎 id/speakerId 实现自动换引擎
      this.syncVoiceCatalog(store, session).catch((e: Error) => {
        console.warn('[ReadAloud] 同步音色目录失败: ' + e.message);
      });
      // 旁白/未知角色的回退音色链（对标 BuildSpeechPlanUseCase 的 fallbackVoices）
      this.loadVoiceFallbacks(store, session, bookUrl).catch((e: Error) => {
        console.warn('[ReadAloud] 读旁白兜底音色失败: ' + e.message);
      });
      // 人物档案：正文里没有现成分配表时，按姓名/别名 + 对话引导语自动识别说话人
      this.loadLocalSpeakers(store, session, bookUrl).catch((e: Error) => {
        console.warn('[ReadAloud] 读人物档案失败: ' + e.message);
      });
      // 正则规则兜底：分配表为空时按规则即时生成角色；
      // 规则上选的目标音色(itemId)与音效预设(voiceEffect)并进绑定表，让 routeFor 真正消费
      const ruleDao: RegexCastRuleDao = new RegexCastRuleDao(store);
      const poolDao: VoicePoolDao = new VoicePoolDao(store);
      const ruleBindingsTask: Promise<CastVoiceBinding[]> = ruleDao.allRules().then((rules: RegexCastRule[]) => {
        return poolDao.allPools().then((pools: VoicePool[]) => {
          const nameOf: Map<string, string> = new Map<string, string>();
          for (let i = 0; i < pools.length; i++) {
            nameOf.set(pools[i].id, pools[i].name);
          }
          const specs: CastRuleSpec[] = [];
          const ruleBindings: CastVoiceBinding[] = [];
          for (let i = 0; i < rules.length; i++) {
            const r: RegexCastRule = rules[i];
            if (!r.enabled || r.poolKind !== 'role') {
              continue;
            }
            const spec: CastRuleSpec = new CastRuleSpec();
            spec.name = r.name;
            spec.pattern = r.pattern;
            spec.useRegex = r.useRegex;
            const poolName: string | undefined = nameOf.get(r.poolId);
            spec.poolLabel = poolName === undefined ? '' : poolName;
            spec.voiceEffect = r.voiceEffect;
            spec.enabled = r.enabled;
            spec.order = r.order;
            spec.scope = r.scope;
            spec.excludeScope = r.excludeScope;
            specs.push(spec);
            if (r.name.trim().length > 0
              && (r.itemId.trim().length > 0 || r.voiceEffect.trim().length > 0)) {
              ruleBindings.push(new CastVoiceBinding(r.name.trim(), spec.poolLabel,
                r.itemId.trim(), r.voiceEffect.trim()));
            }
          }
          session.setCastRules(specs, bookUrl);
          this.refreshVoiceMode();
          return ruleBindings;
        });
      }).catch((e: Error) => {
        console.warn('[ReadAloud] 读多角色规则失败: ' + e.message);
        return [] as CastVoiceBinding[];
      });
      // 两个来源：cast_characters（多角色页，带声音池）+ book_voice_bindings
      // （书籍语音绑定页，按角色 id 绑音色）。前者优先，后者作为兜底 ——
      // 这样用户在「语音旁白」页选过的音色也能在多角色朗读里生效。
      return charDao.byBook(bookUrl).then((rows: CastCharacter[]) => {
        const bindings: CastVoiceBinding[] = [];
        for (let i = 0; i < rows.length; i++) {
          const c: CastCharacter = rows[i];
          if (!c.hasVoice()) {
            continue;
          }
          bindings.push(new CastVoiceBinding(c.name, c.poolLabel, c.voiceId, c.voiceEffect));
        }
        return this.mergeVoiceBindings(store, bookUrl, bindings);
      }).then((merged: CastVoiceBinding[]) => {
        // 正则规则的目标音色/音效作为兜底补充（显式角色绑定优先）
        return ruleBindingsTask.then((ruleBindings: CastVoiceBinding[]): void => {
          const out: CastVoiceBinding[] = merged.slice(0);
          for (let i = 0; i < ruleBindings.length; i++) {
            const rb: CastVoiceBinding = ruleBindings[i];
            let exists: boolean = false;
            for (let j = 0; j < out.length; j++) {
              if (out[j].name === rb.name && (out[j].voiceId.length > 0
                || out[j].voiceEffect.length > 0)) {
                exists = true;
                break;
              }
            }
            if (!exists) {
              out.push(rb);
            }
          }
          session.setCastBindings(out);
          this.refreshVoiceMode();
        });
      });
    }).catch((e: Error) => {
      console.warn('[ReadAloud] 读多角色配置失败: ' + e.message);
    });
  }

  /** 音色池轮换：默认池优先，其次第一个启用且有成员的池 */
  private async loadVoicePoolRotation(store: relationalStore.RdbStore,
    session: ReadAloudSession): Promise<void> {
    const poolDao: VoicePoolDao = new VoicePoolDao(store);
    const pools: VoicePool[] = await poolDao.allPools();
    const membersByPool: Map<string, string[]> = new Map<string, string[]>();
    for (let i = 0; i < pools.length; i++) {
      const rows = await poolDao.membersOf(pools[i].id);
      membersByPool.set(pools[i].id, enabledVoiceIdsOf(rows));
    }
    const picked: string = pickRotationPoolId(pools, membersByPool);
    session.setVoicePoolRotation(picked.length === 0 ? [] : (membersByPool.get(picked) ?? []));
  }

  /**
   * 把 book_voice_bindings（角色 id → 音色）并进绑定表。
   * 已有同名同池的条目优先（用户在多角色页显式绑的），其余按角色名补一条（池标签留空）。
   */
  private mergeVoiceBindings(store: relationalStore.RdbStore, bookUrl: string,
    base: CastVoiceBinding[]): Promise<CastVoiceBinding[]> {
    const bindingDao: VoiceBindingDao = new VoiceBindingDao(store);
    const profileDao: CharacterProfileDao = new CharacterProfileDao(store);
    return bindingDao.byBook(bookUrl).then((rows: VoiceBindingRow[]) => {
      const charRows: VoiceBindingRow[] = [];
      for (let i = 0; i < rows.length; i++) {
        if (rows[i].subjectType === 'character' && rows[i].voiceId.trim().length > 0) {
          charRows.push(rows[i]);
        }
      }
      if (charRows.length === 0) {
        return base;
      }
      return profileDao.byBook(bookUrl, false).then((profiles: BookCharacterProfile[]) => {
        const nameOf: Map<string, string> = new Map<string, string>();
        for (let i = 0; i < profiles.length; i++) {
          nameOf.set(profiles[i].id, profiles[i].name);
        }
        const out: CastVoiceBinding[] = base.slice(0);
        for (let i = 0; i < charRows.length; i++) {
          const row: VoiceBindingRow = charRows[i];
          const name: string | undefined = nameOf.get(row.subjectId);
          if (name === undefined || name.trim().length === 0) {
            continue;
          }
          let duplicated: boolean = false;
          let duplicateAt: number = -1;
          for (let j = 0; j < out.length; j++) {
            if (out[j].name === name) {
              duplicated = true;
              duplicateAt = j;
              break;
            }
          }
          if (duplicated) {
            // 用户锁定过的绑定优先于多角色页/自动生成的同名绑定
            if (row.locked && duplicateAt >= 0) {
              out[duplicateAt] = new CastVoiceBinding(name, out[duplicateAt].poolLabel, row.voiceId, '');
            }
            continue;
          }
          out.push(new CastVoiceBinding(name, '', row.voiceId, ''));
        }
        return out;
      });
    });
  }

  /**
   * 把 TtsEngineStore 中已配置引擎的音色同步进 read_aloud_voices，并注入朗读会话。
   *
   * 对标参考项目 SyncReadAloudVoicesUseCase：
   *   · 只回收 managedBy = configured_tts 的旧行，用户手加音色/源目录不受影响；
   *   · 稳定 id 由 (engineType, engineId, speakerId) 推出，重复进朗读页不会翻倍；
   *   · 用户的 enabled / excluded 开关在同步时保留。
   */
  private async syncVoiceCatalog(store: relationalStore.RdbStore,
    session: ReadAloudSession): Promise<void> {
    const dao: ReadAloudVoiceDao = new ReadAloudVoiceDao(store);
    const entries: VoiceCatalogEntry[] = buildEngineVoiceEntries(
      TtsEngineStore.shared().listEnabled());
    const existing: ReadAloudSpeech[] = await dao.list('');
    const synced = syncVoiceCatalog(existing, entries,
      [READ_ALOUD_MANAGED_BY_CONFIGURED_TTS]);
    const byId: Map<string, ReadAloudSpeech> = new Map<string, ReadAloudSpeech>();
    for (let i: number = 0; i < existing.length; i++) {
      byId.set(existing[i].id, existing[i]);
    }
    for (let i: number = 0; i < synced.voices.length; i++) {
      const v: ReadAloudSpeech = synced.voices[i];
      const old: ReadAloudSpeech | undefined = byId.get(v.id);
      if (old === undefined || !this.sameVoiceRow(old, v)) {
        await dao.upsert(v);
      }
    }
    const usable: ReadAloudSpeech[] = [];
    for (let i: number = 0; i < synced.voices.length; i++) {
      if (synced.voices[i].isUsable()) {
        usable.push(synced.voices[i]);
      }
    }
    session.setVoiceCatalog(usable);
  }

  private sameVoiceRow(a: ReadAloudSpeech, b: ReadAloudSpeech): boolean {
    return a.engineType === b.engineType && a.engineId === b.engineId
      && a.speakerId === b.speakerId && a.displayName === b.displayName
      && a.managedBy === b.managedBy && a.enabled === b.enabled
      && a.available === b.available && a.excluded === b.excluded
      && a.revision === b.revision;
  }

  /** 旁白/未知角色的回退音色（按 BuildSpeechPlanUseCase 的优先级） */
  private async loadVoiceFallbacks(store: relationalStore.RdbStore,
    session: ReadAloudSession, bookUrl: string): Promise<void> {
    const rows: VoiceBindingRow[] = await new VoiceBindingDao(store).byBook(bookUrl);
    const priority: string[] = ['narrator', 'unknown', 'unknown_male', 'unknown_female',
      'male_lead', 'female_lead', 'male_supporting', 'female_supporting', 'default'];
    const ids: string[] = [];
    for (let p: number = 0; p < priority.length; p++) {
      for (let i: number = 0; i < rows.length; i++) {
        if (rows[i].subjectType === priority[p] && rows[i].voiceId.trim().length > 0) {
          ids.push(rows[i].voiceId.trim());
        }
      }
    }
    session.setVoiceFallbacks(ids);
  }

  /** 人物档案 → 本地说话人识别候选（声音池标签从 cast_characters 回填） */
  private async loadLocalSpeakers(store: relationalStore.RdbStore,
    session: ReadAloudSession, bookUrl: string): Promise<void> {
    const profiles: BookCharacterProfile[] =
      await new CharacterProfileDao(store).byBook(bookUrl, false);
    if (profiles.length === 0) {
      session.setLocalSpeakers([]);
      this.refreshVoiceMode();
      return;
    }
    const castRows: CastCharacter[] = await new CastCharacterDao(store).byBook(bookUrl);
    const poolOf: Map<string, string> = new Map<string, string>();
    for (let i: number = 0; i < castRows.length; i++) {
      const c: CastCharacter = castRows[i];
      if (c.poolLabel.trim().length > 0 && !poolOf.has(c.name)) {
        poolOf.set(c.name, c.poolLabel.trim());
      }
    }
    const specs: SpeakerCharacterSpec[] = [];
    for (let i: number = 0; i < profiles.length; i++) {
      const p: BookCharacterProfile = profiles[i];
      if (p.name.trim().length === 0) {
        continue;
      }
      const pool: string | undefined = poolOf.get(p.name);
      specs.push(new SpeakerCharacterSpec(p.id, p.name, p.aliases(),
        pool === undefined ? '' : pool));
    }
    session.setLocalSpeakers(specs);
    this.refreshVoiceMode();
  }

  /**
   * 下载本章音频：把这一章每句先合成落盘，之后断网也能听、且播放时直接命中缓存。
   * 与播放共用同一套缓存 key（engineKey/voice/speed），不会重复合成。
   */
  private async downloadChapterAudio(): Promise<void> {
    if (this.audioDownloading) {
      return;
    }
    const session: ReadAloudSession | null = this.session;
    if (session === null) {
      this.audioTip = '朗读会话还没初始化好，稍后再试';
      return;
    }
    this.audioDownloading = true;
    this.audioTip = '准备中…';
    try {
      const result: AudioDownloadResult | null = await session.downloadChapterAudio(
        this.currentChapterIndex,
        (p: ChapterAudioProgress): void => {
          this.audioTip = `已合成 ${p.done}/${p.total}（${p.percent()}%）`;
        });
      if (result === null) {
        this.audioTip = session.lastError().length > 0
          ? session.lastError() : '下载失败';
      } else if (result.total === 0) {
        this.audioTip = '这一章没有可朗读的内容';
      } else if (result.complete()) {
        this.audioTip = `完成：${result.saved} 句已缓存`;
      } else {
        this.audioTip = `部分完成：${result.saved}/${result.total} 句`
          + (result.lastError.length > 0 ? `，最近错误：${result.lastError}` : '');
      }
    } finally {
      this.audioDownloading = false;
    }
  }

  /** 「下载本章音频」卡片 */
  @Builder
  audioDownloadCard() {
    Column() {
      Row() {
        Text('离线音频')
          .fontSize(SECTION_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Button(this.audioDownloading ? '合成中…' : '下载本章')
          .buttonStyle(ButtonStyleMode.TEXTUAL)
          .height(HMOS_BUTTON_HEIGHT_NORMAL)
          .responseRegion({ x: 0, y: -5, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .enabled(!this.audioDownloading)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.downloadChapterAudio();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text('把这一章每一句先合成好存到本地：之后断网也能听，再听同一章不会重复合成。')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .width('100%')
        .margin({ top: 6 })
      if (this.audioTip.length > 0) {
        Text(this.audioTip)
          .fontSize(META_FONT_SIZE)
          .fontColor(this.colors.primary)
          .width('100%')
          .margin({ top: 6 })
      }
    }
    .width('100%')
    .padding(PAGE_PADDING)
    .borderRadius(MD3_RADIUS_LARGE)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
  }

  /** 目录点章：跳到指定章节（与 switchChapter 共用 start 机制） */
  private switchToChapterIndex(target: number): void {
    const session: ReadAloudSession | null = this.session;
    if (session === null || target < 0 || target === this.currentChapterIndex) {
      // 静默 return 让用户以为"点了没反应"，这里至少留一句反馈
      if (session === null) {
        ToastHelper.short('朗读会话尚未就绪，请稍后重试');
      }
      return;
    }
    const engine: TtsEngineConfig | null = this.currentEngine();
    if (engine === null) {
      ToastHelper.short('未选择朗读引擎，请先在设置里选一个');
      return;
    }
    session.stop();
    this.segmentIndex = -1;
    session.start(engine, target, 0, this.speedValue, this.currentVoice()).then((ok: boolean): void => {
      if (ok) {
        this.currentChapterIndex = target;
        this.refreshFromSession();
      }
    }).catch((raw: ESObject): void => {
      ToastHelper.short('切章失败: ' + `${raw}`);
    });
  }

  /* ───────── 章节切换 ───────── */

  /**
   * 上/下一章。
   *
   * 走的是「停掉当前 → 用新 chapterIndex 重新 start」，而不是给 session 加一个
   * 切章 API：start() 本来就用 chapterIndex 定位（第 493 行 from = chapterIndex），
   * 复用它比在会话里再维护一套游标状态更不容易出偏差。
   */
  private switchChapter(delta: number): void {
    const session: ReadAloudSession | null = this.session;
    if (session === null) {
      return;
    }
    const total: number = session.getChapterSource().chapterCount();
    const target: number = this.currentChapterIndex + delta;
    if (target < 0) {
      ToastHelper.short('已经是第一章');
      return;
    }
    if (total > 0 && target >= total) {
      ToastHelper.short('已经是最后一章');
      return;
    }
    const engine: TtsEngineConfig | null = this.currentEngine();
    if (engine === null) {
      return;
    }
    session.stop();
    // 章节切换后从第一段开始，不复用原来的段下标
    this.segmentIndex = -1;
    const task: Promise<boolean> = session.start(engine, target, 0, this.speedValue, this.currentVoice());
    task.then((ok: boolean): void => {
      if (ok) {
        this.currentChapterIndex = target;
        this.refreshFromSession();
        return;
      }
      const message: string = session.lastError();
      ToastHelper.short(message.length > 0 ? message : '切换章节失败');
    }).catch((raw: ESObject): void => {
      ToastHelper.short('切换章节失败：' + TtsEngineStore.reasonOf(raw));
    });
  }

  /* ───────── 定时关闭 ───────── */

  /** 分钟模式：minutes 分钟后暂停。0 表示取消 */
  private startSleepTimer(minutes: number): void {
    this.cancelSleepTimer();
    this.sleepAtChapterEnd = false;
    this.sleepPanelVisible = false;
    if (minutes <= 0) {
      ToastHelper.short('已取消定时关闭');
      return;
    }
    this.sleepDeadline = Date.now() + minutes * 60_000;
    this.sleepRemainMs = minutes * 60_000;
    this.sleepTickId = setInterval((): void => {
      const left: number = this.sleepDeadline - Date.now();
      this.sleepRemainMs = left > 0 ? left : 0;
      if (left <= 0) {
        this.cancelSleepTimer();
        // 到点只暂停不退出：用户可能还想听，重新点播放即可
        this.session?.pause();
        ToastHelper.short('定时到，已暂停朗读');
      }
    }, 1000);
    ToastHelper.short(`${minutes} 分钟后暂停`);
  }

  /** 章节模式：播完当前章暂停（不是退出，与分钟模式一致） */
  private startSleepAtChapterEnd(): void {
    this.cancelSleepTimer();
    this.sleepAtChapterEnd = true;
    this.sleepPanelVisible = false;
    ToastHelper.short('播完本章后暂停');
  }

  /** 取消定时（两种模式都清） */
  private cancelSleepTimer(): void {
    if (this.sleepTickId >= 0) {
      clearInterval(this.sleepTickId);
      this.sleepTickId = -1;
    }
    this.sleepDeadline = 0;
    this.sleepRemainMs = 0;
    if (this.sleepAtChapterEnd) {
      this.sleepAtChapterEnd = false;
    }
  }

  /** 定时按钮上的文案 */
  private sleepButtonText(): string {
    if (this.sleepAtChapterEnd) {
      return '本章后停';
    }
    if (this.sleepRemainMs > 0) {
      const totalSec: number = Math.floor(this.sleepRemainMs / 1000);
      const mm: number = Math.floor(totalSec / 60);
      const ss: number = totalSec % 60;
      return `${mm}:${ss < 10 ? '0' : ''}${ss}`;
    }
    return '定时';
  }

  private currentEngine(): TtsEngineConfig | null {
    if (this.engines.length === 0) {
      return null;
    }
    if (this.engineIndex < 0 || this.engineIndex >= this.engines.length) {
      return this.engines[0];
    }
    return this.engines[this.engineIndex];
  }

  /** 当前音色（没配音色返回空串 = 引擎默认） */
  private currentVoice(): string {
    if (this.voices.length === 0) {
      return '';
    }
    if (this.voiceIndex < 0 || this.voiceIndex >= this.voices.length) {
      return this.voices[0];
    }
    return this.voices[this.voiceIndex];
  }

  /** 倍速夹取到滑块区间（TtsEngineConfig 的语速范围在设置页定，这里再夹一次防越界） */
  private clampSpeed(speed: number): number {
    const engine: TtsEngineConfig | null = this.currentEngine();
    let min: number = SPEED_MIN;
    let max: number = SPEED_MAX;
    if (engine !== null) {
      min = engine.speedMin > SPEED_MIN ? engine.speedMin : SPEED_MIN;
      max = engine.speedMax < SPEED_MAX ? engine.speedMax : SPEED_MAX;
      if (max <= min) {
        min = SPEED_MIN;
        max = SPEED_MAX;
      }
    }
    let out: number = speed;
    if (out < min) {
      out = min;
    }
    if (out > max) {
      out = max;
    }
    return Math.round(out * 10) / 10;
  }

  /** 语速滑块区间（引擎配的范围若更窄，按引擎的来） */
  private speedMin(): number {
    const engine: TtsEngineConfig | null = this.currentEngine();
    if (engine !== null && engine.speedMin > SPEED_MIN && engine.speedMin < SPEED_MAX) {
      return engine.speedMin;
    }
    return SPEED_MIN;
  }

  private speedMax(): number {
    const engine: TtsEngineConfig | null = this.currentEngine();
    if (engine !== null && engine.speedMax > SPEED_MIN && engine.speedMax < SPEED_MAX) {
      return engine.speedMax;
    }
    return SPEED_MAX;
  }

  /** 段定位滑块上界（段数为 0 时给 1，避免 min == max 的除零） */
  private seekMax(): number {
    return this.segmentTotal > 0 ? this.segmentTotal : 1;
  }

  /* ── 播放控制（事件转发） ── */

  /** 播放 / 暂停 */
  private async onToggle(): Promise<void> {
    const session: ReadAloudSession | null = this.session;
    if (session === null) {
      return;
    }
    this.errorText = '';
    await session.toggle();
    this.refreshFromSession();
    const error: string = session.lastError();
    if (error.length > 0) {
      this.errorText = error;
      ToastHelper.long(error);
    }
  }

  /** 上一段 */
  private async onPrevious(): Promise<void> {
    const session: ReadAloudSession | null = this.session;
    if (session === null) {
      return;
    }
    this.audioRatio = 0;
    await session.previous();
    this.refreshFromSession();
    this.toastSessionError(session);
  }

  /** 下一段 */
  private async onNext(): Promise<void> {
    const session: ReadAloudSession | null = this.session;
    if (session === null) {
      return;
    }
    this.audioRatio = 0;
    await session.next();
    this.refreshFromSession();
    this.toastSessionError(session);
  }

  /** 停止 */
  private onStop(): void {
    const session: ReadAloudSession | null = this.session;
    if (session !== null) {
      session.stop();
    }
    // 「停止」是唯一真正结束朗读的入口 —— 释放全局会话，后台也不再播。
    // （退出页面 / 返回键都不调这里，那些只是收起播放器）
    AloudSessionHolder.release().catch((raw: ESObject): void => {
      console.warn('[ReadAloudPage] 释放会话失败: ' + TtsEngineStore.reasonOf(raw));
    });
    this.session = null;
    this.audioRatio = 0;
    this.refreshFromSession();
    this.syncMediaState(ReadAloudState.STOPPED);
  }

  /* ── 媒体会话（AVSession） ── */

  /**
   * 建立媒体会话并把播控按钮接到现有播放逻辑上。
   * 这里刻意不复用 onToggle 之外的路径：系统的「播放/暂停」只表达意图，
   * 具体状态由会话 toggle 后回调 onStateCb 决定，避免和页面按钮抢状态。
   */
  private async setupMediaSession(): Promise<void> {
    if (this.mediaSession.isActive()) {
      return;
    }
    const hooks: MediaSessionHooks = new MediaSessionHooks();
    // ⚠ 播控回调**必须**转发到全局会话，不能闭包 this（播放页）。
    //
    // 朗读是后台播放：用户回书架后这个页面已经销毁，而媒体会话和顶部实况窗
    // 都还在。回调如果指向 this，按下去就是打在一个死对象上 —— 表现正是
    // 「实况窗的按钮点了没反应」。
    hooks.onPlay = (): void => {
      const live: ReadAloudSession | null = AloudSessionHolder.get();
      if (live !== null && !live.isPlaying()) {
        live.resume().catch((raw: ESObject): void => {
          console.warn('[ReadAloudPage] 播控恢复失败: ' + TtsEngineStore.reasonOf(raw));
        });
      }
    };
    hooks.onPause = (): void => {
      const live: ReadAloudSession | null = AloudSessionHolder.get();
      if (live !== null && live.isPlaying()) {
        live.pause();
      }
    };
    hooks.onStop = (): void => {
      AloudSessionHolder.release().catch((raw: ESObject): void => {
        console.warn('[ReadAloudPage] 播控停止失败: ' + TtsEngineStore.reasonOf(raw));
      });
    };
    hooks.onNext = (): void => {
      console.info('[ReadAloudPage] onNext → 会话');
      const live: ReadAloudSession | null = AloudSessionHolder.get();
      if (live === null) {
        console.warn('[ReadAloudPage] onNext: 会话为空，无法切章');
      }
      if (live !== null) {
        // ⚠ next() 是**下一段**，不是下一章。实况窗的「下一首」对应下一章，
        // 走 switchChapter；段级留给 fastForward。
        live.switchChapter(1).catch((raw: ESObject): void => {
          console.warn('[ReadAloudPage] 播控下一章失败: ' + TtsEngineStore.reasonOf(raw));
        });
      }
    };
    hooks.onPrevious = (): void => {
      console.info('[ReadAloudPage] onPrevious → 会话');
      const live: ReadAloudSession | null = AloudSessionHolder.get();
      if (live === null) {
        console.warn('[ReadAloudPage] onPrevious: 会话为空，无法切章');
      }
      if (live !== null) {
        // 同上：previous() 是上一**段**，上一章要走 switchChapter(-1)
        live.switchChapter(-1).catch((raw: ESObject): void => {
          console.warn('[ReadAloudPage] 播控上一章失败: ' + TtsEngineStore.reasonOf(raw));
        });
      }
    };
    // 快进/快退键 → 段级跳转。
    //
    // 系统这两键是**按秒**的（回调固定 time=15），只挪一段的话体感等于没反应，
    // 所以按本章平均段长把 15 秒折算成「跳几段」（15 秒约 5-8 段）。
    hooks.onFastForward = (seconds: number): void => {
      const live: ReadAloudSession | null = AloudSessionHolder.get();
      if (live === null) {
        return;
      }
      const steps: number = live.segmentsForSeconds(seconds);
      const nextIndex: number = live.currentIndex() + steps;
      console.info('[ReadAloudPage] fastForward ' + `${seconds}` + 's → +' + `${steps}` + '段'
        + '（' + `${live.currentIndex()}` + '→' + `${live.currentIndex() + steps}` + '）');
      if (nextIndex >= live.segmentCount()) {
        // 冲到本章末尾 → 交给"下一章"，别静默什么都不做
        live.switchChapter(1).catch((raw: ESObject): void => {
          console.warn('[ReadAloudPage] 播控快进（跨章）失败: ' + TtsEngineStore.reasonOf(raw));
        });
        return;
      }
      live.seekToSegment(nextIndex).then((ok: boolean): void => {
        console.info('[ReadAloudPage] 快进到段 ' + `${nextIndex}` + ' ok=' + `${ok}`
          + ' 段数=' + `${live.segmentCount()}`);
        if (!ok) {
          console.warn('[ReadAloudPage] 快进失败 lastError=' + live.lastError());
        }
      }).catch((raw: ESObject): void => {
        console.warn('[ReadAloudPage] 播控快进异常: ' + TtsEngineStore.reasonOf(raw));
      });
    };
    hooks.onRewind = (seconds: number): void => {
      const live: ReadAloudSession | null = AloudSessionHolder.get();
      if (live === null) {
        return;
      }
      const steps: number = live.segmentsForSeconds(seconds);
      const prevIndex: number = live.currentIndex() - steps;
      console.info('[ReadAloudPage] rewind ' + `${seconds}` + 's → -' + `${steps}` + '段'
        + '（' + `${live.currentIndex()}` + '→' + `${live.currentIndex() - steps}` + '）');
      if (prevIndex < 0) {
        // 退过本章开头 → 交给"上一章"
        live.switchChapter(-1).catch((raw: ESObject): void => {
          console.warn('[ReadAloudPage] 播控快退（跨章）失败: ' + TtsEngineStore.reasonOf(raw));
        });
        return;
      }
      live.seekToSegment(prevIndex).then((ok: boolean): void => {
        console.info('[ReadAloudPage] 快退到段 ' + `${prevIndex}` + ' ok=' + `${ok}`
          + ' 段数=' + `${live.segmentCount()}`);
        if (!ok) {
          console.warn('[ReadAloudPage] 快退失败 lastError=' + live.lastError());
        }
      }).catch((raw: ESObject): void => {
        console.warn('[ReadAloudPage] 播控快退异常: ' + TtsEngineStore.reasonOf(raw));
      });
    };
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const ok: boolean = await this.mediaSession.start(context, hooks);
    if (!ok) {
      console.warn('[ReadAloudPage] 媒体会话建立失败: ' + this.mediaSession.lastError());
      return;
    }
    this.lastMediaChapter = '';
    await this.pushMediaMetadata();
    await this.syncMediaState(this.stateValue);
  }

  /** 元数据（书名 + 章节名）；章节没变就不重复写 */
  private async pushMediaMetadata(): Promise<void> {
    if (!this.mediaSession.isActive()) {
      return;
    }
    // 书名/封面是异步从 DB 取的，可能比第一帧元数据晚到 —— 只比章节名的话，
    // 这次补推会被判成「没变化」而跳过，实况窗就一直是 URL 末段那个名字。
    const titleNow: string = this.bookTitle();
    if (this.chapterTitle.length === 0
      || (this.chapterTitle === this.lastMediaChapter && titleNow === this.lastMediaBook)) {
      return;
    }
    this.lastMediaChapter = this.chapterTitle;
    this.lastMediaBook = titleNow;
    // 封面：系统卡片只认 PixelMap，网络地址要先解出来（内部按 URL 缓存）
    const cover: image.PixelMap | null = await this.mediaSession.loadCover(this.coverUrl);
    // 本章估算时长：字数 ÷ (每秒字数 × 倍速)，给副标题显示用
    const live: ReadAloudSession | null = AloudSessionHolder.get();
    const durationMs: number = live !== null ? live.estimatedDurationMs() : 0;
    // AVPlaybackState.duration 才是进度条总长度（AVMetadata 里没有这个字段）
    this.mediaSession.updateDuration(durationMs);
    await this.mediaSession.setMetadata(this.bookUrl, this.bookTitle(), this.chapterTitle,
      cover, durationMs);
    await this.pushMediaQueue();
  }

  /**
   * 把全书章节设成系统播放队列。
   *
   * **这是「上一章 / 下一章」按钮能出现在实况窗/锁屏卡片上的前提**：
   * AVSession 只有在既有播放队列、又有 playNext/playPrevious 监听时，
   * 才会把这两个命令算进 validCommands。光注册监听、不给队列，系统认为
   * 没有可跳目标，按钮不渲染。
   *
   * 队列内容不变就不重复设（全书 148 章每次推送都是无用开销）。
   */
  private async pushMediaQueue(): Promise<void> {
    if (!this.mediaSession.isActive() || this.mediaSession.queueLength() > 0) {
      return;
    }
    const session: ReadAloudSession | null = AloudSessionHolder.get();
    if (session === null) {
      return;
    }
    const total: number = session.getChapterSource().chapterCount();
    if (total <= 0) {
      return;
    }
    const source: ReaderChapterSource = session.getChapterSource();
    const titles: string[] = [];
    for (let i = 0; i < total; i++) {
      const chapter: BookChapter | null = source.chapterAt(i);
      titles.push(chapter !== null ? source.displayTitle(chapter) : '');
    }
    await this.mediaSession.setQueue(this.bookTitle(), titles);
  }

  /**
   * 书名。
   *
   * 优先用 `loadBookMeta()` 从 DB 取到的真实书名 —— 之前只从 bookUrl 末段
   * 截取，拿到的是 `xxx.epub` 或一串 URL 编码，实况窗上显示的就不是书名。
   * 兜底顺序：DB 书名 → URL 末段 → 「朗读」。
   */
  private bookTitle(): string {
    if (this.bookName.length > 0) {
      return this.bookName;
    }
    const url: string = this.bookUrl;
    if (url.length === 0) {
      return '朗读';
    }
    const cut: number = url.lastIndexOf('/');
    const tail: string = cut >= 0 && cut + 1 < url.length ? url.substring(cut + 1) : url;
    try {
      const decoded: string = decodeURIComponent(tail);
      return decoded.length > 0 ? decoded : '朗读';
    } catch (raw) {
      return tail.length > 0 ? tail : '朗读';
    }
  }

  /** 播放态同步到系统（锁屏卡片 / 媒体中心） */
  private async syncMediaState(state: ReadAloudState): Promise<void> {
    if (!this.mediaSession.isActive()) {
      return;
    }
    let mapped: MediaPlaybackState = MediaPlaybackState.STOPPED;
    if (state === ReadAloudState.PLAYING) {
      mapped = MediaPlaybackState.PLAYING;
    } else if (state === ReadAloudState.PAUSED) {
      mapped = MediaPlaybackState.PAUSED;
    }
    const live: ReadAloudSession | null = AloudSessionHolder.get();
    const positionMs: number = live !== null ? live.estimatedPositionMs() : 0;
    await this.mediaSession.setState(mapped, positionMs, this.speedValue);
  }

  /** 会话有错就弹一下（成功路径不打扰） */
  private toastSessionError(session: ReadAloudSession): void {
    const error: string = session.lastError();
    if (error.length === 0) {
      return;
    }
    this.errorText = error;
    ToastHelper.long(error);
  }

  /** 点段列表的某一行 → 从该段开始 */
  private async onPickSegment(index: number): Promise<void> {
    const session: ReadAloudSession | null = this.session;
    if (session === null || index < 0) {
      return;
    }
    this.audioRatio = 0;
    await session.seekToSegment(index);
    this.refreshFromSession();
    this.toastSessionError(session);
  }

  /** 段定位滑块松手 → 跳段（滑块是 1 基，段下标是 0 基） */
  private async onSeekSegment(value: number): Promise<void> {
    const target: number = Math.round(value) - 1;
    if (target === this.segmentIndex) {
      return;
    }
    await this.onPickSegment(target);
  }

  /** 语速变化：对下一段生效（当前段音频已按旧倍速合成） */
  private onSpeedChange(value: number): void {
    const next: number = this.clampSpeed(value);
    this.speedValue = next;
    const session: ReadAloudSession | null = this.session;
    if (session !== null) {
      session.setSpeed(next);
    }
    this.noticeText = '语速 ' + ReadAloudText.speedText(next) + '（从下一段起生效）';
  }

  /** 音量变化：立即生效 */
  private onVolumeChange(value: number): void {
    let next: number = value;
    if (next < VOLUME_MIN) {
      next = VOLUME_MIN;
    }
    if (next > VOLUME_MAX) {
      next = VOLUME_MAX;
    }
    this.volumeValue = next;
    const session: ReadAloudSession | null = this.session;
    if (session !== null) {
      session.setVolume(next);
    }
  }

  /* ── 引擎下拉 ── */

  /** 下拉项构造（id = `engine:<engineKey>`） */
  private engineMenuGroups(): DropDownMenuGroup[] {
    const options: DropDownOption[] = [];
    for (let i: number = 0; i < this.engines.length; i++) {
      const engine: TtsEngineConfig = this.engines[i];
      const option: DropDownOption = {
        id: MENU_ID_ENGINE_PREFIX + engine.engineKey,
        title: engine.name + '（' + engine.kindLabel() + '）',
      };
      options.push(option);
    }
    if (options.length === 0) {
      const empty: DropDownOption = { id: MENU_ID_ENGINE_PREFIX + 'none', title: '还没有配置引擎' };
      options.push(empty);
    }
    const group: DropDownMenuGroup = { id: 'engines', title: '朗读引擎', options: options };
    const groups: DropDownMenuGroup[] = [];
    groups.push(group);
    return groups;
  }

  /** 下拉当前选中 id */
  private engineMenuSelectedIds(): string[] {
    const engine: TtsEngineConfig | null = this.currentEngine();
    if (engine === null) {
      return [];
    }
    return [MENU_ID_ENGINE_PREFIX + engine.engineKey];
  }

  /** 选中引擎 → 换引擎（保持位置重开当前段） */
  private async onEngineSelect(event: DropDownSelectEvent): Promise<void> {
    this.engineMenuExpanded = false;
    const id: string = event.optionId;
    if (id.indexOf(MENU_ID_ENGINE_PREFIX) !== 0) {
      return;
    }
    const engineKey: string = id.substring(MENU_ID_ENGINE_PREFIX.length);
    let target: number = -1;
    for (let i: number = 0; i < this.engines.length; i++) {
      if (this.engines[i].engineKey === engineKey) {
        target = i;
        break;
      }
    }
    await this.applyEngineByIndex(target);
  }

  /** 按下标切换当前引擎（Select 下拉与旧 DropDown 共用） */
  private async applyEngineByIndex(target: number): Promise<void> {
    if (target < 0 || target >= this.engines.length || target === this.engineIndex) {
      return;
    }
    this.engineIndex = target;
    this.voices = this.engines[target].voices;
    this.voiceIndex = 0;
    const engine: TtsEngineConfig = this.engines[target];
    // 选中并落盘：重启后仍记住当前引擎（与引擎设置页「使用」同一套持久化）
    TtsEngineStore.shared().choose(engine.engineKey).catch((): void => {});
    this.speedValue = this.clampSpeed(this.speedValue);
    this.refreshVoiceMode();
    const session: ReadAloudSession | null = this.session;
    if (session === null) {
      return;
    }
    await session.switchEngine(engine, this.currentVoice());
    this.refreshFromSession();
    this.noticeText = '已切换到 ' + engine.name;
    this.toastSessionError(session);
  }

  /* ── 音色 ── */

  /** 音色 chips 点击 → 换音色（同样保持位置重开） */
  private async onPickVoice(index: number): Promise<void> {
    if (index === this.voiceIndex) {
      return;
    }
    this.voiceIndex = index;
    const session: ReadAloudSession | null = this.session;
    const engine: TtsEngineConfig | null = this.currentEngine();
    if (session === null || engine === null) {
      return;
    }
    await session.switchEngine(engine, this.currentVoice());
    this.refreshFromSession();
    this.noticeText = '音色：' + this.currentVoice();
    this.toastSessionError(session);
  }

  /**
   * 当前引擎名（没配引擎时给占位而不是空白）。
   *
   * 顶栏右上角改成纯图标后暂时没有调用点 —— 故意留着：
   * 引擎名是唯一能看出「当前用哪个 TTS」的信息，将来若要显示在别处直接用。
   */
  private currentEngineName(): string {
    const engine: TtsEngineConfig | null = this.currentEngine();
    if (engine === null || engine.name.length === 0) {
      return '未配置';
    }
    return engine.name;
  }

  /** 朗读设置统一归口到「语音设置」，与阅读页、设置页入口保持一致 */
  private openEngineSettings(): void {
    router.pushUrl({ url: 'pages/VoiceSettingsPage' }).catch((raw: ESObject): void => {
      ToastHelper.long('打开语音设置失败：' + TtsEngineStore.reasonOf(raw));
    });
  }

  /* ── 取色 token ── */

  private secondaryTextColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, SECONDARY_TEXT_OPACITY);
  }

  private disabledColor(base: number): number {
    return Md3ColorScheme.withAlpha(base, DISABLED_OPACITY);
  }

  private pressedColor(base: number): number {
    return Md3ColorScheme.withAlpha(base, MD3_STATE_PRESS_OPACITY);
  }

  /** 主控按钮底色：播完/未开始时用 secondaryContainer，表示「该重新开始了」 */
  private mainButtonColor(): number {
    return this.playing ? this.colors.primary : this.colors.primaryContainer;
  }

  /** 主控按钮前景色 */
  private mainButtonForeground(): number {
    return this.playing ? this.colors.onPrimary : this.colors.onPrimaryContainer;
  }

  /** 主控按钮文案 */
  private mainButtonLabel(): string {
    if (this.playing) {
      return '暂停';
    }
    if (this.finished) {
      return '重播';
    }
    return this.stateValue === ReadAloudState.PAUSED ? '继续' : '播放';
  }

  /** 段列表某行的底色 */
  private segmentBackground(index: number): number {
    if (index === this.highlightIndex) {
      return this.colors.primaryContainer;
    }
    return SemanticColors.transparent();
  }

  /** 段列表某行的前景色 */
  private segmentForeground(index: number): number {
    if (index === this.highlightIndex) {
      return this.colors.onPrimaryContainer;
    }
    return this.secondaryTextColor();
  }

  /**
   * 沉浸式顶部栏（替代系统标题栏）。
   *
   * 播放页要的是「一眼看到封面和当前在听什么」，标题栏的标题+返回箭头属于导航信息，
   * 在这里让位给内容 —— 只留收起箭头、中间一行状态、右边引擎入口。
   */
  @Builder
  topBar() {
    Row() {
      // 左上角：返回书籍（回原来的阅读页，位置不丢）
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: 'book', iconSize: 22, color: this.colors.onSurface })
      }
      .width(MD3_TOUCH_TARGET_MIN)
      .height(MD3_TOUCH_TARGET_MIN)
      .backgroundColor(Color.Transparent)
      .accessibilityDescription('返回书籍')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        this.openBookForRead();
      })

      // 中间状态用 layoutWeight 撑开，不用两个 Blank ——
      // Blank 会平分剩余空间，两侧元素窄的时候会被按到接近 0 宽
      Text(this.chapterNumber + ' · ' + ReadAloudText.stateLabel(this.stateValue))
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .textAlign(TextAlign.Center)

      // 右上角：语音引擎入口，一个图标（和左侧返回书籍对称）。
      // 用 audio 图标而不是齿轮：这里代表「声音/朗读引擎」，不是「设置」。
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: 'audio', iconSize: 22, color: this.colors.onSurface })
      }
      .width(MD3_TOUCH_TARGET_MIN)
      .height(MD3_TOUCH_TARGET_MIN)
      .backgroundColor(Color.Transparent)
      .accessibilityDescription('语音设置')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        this.openEngineSettings();
      })
    }
    .width('100%')
    .height(MD3_TOUCH_TARGET_MIN + 8)
    .padding({ left: 8, right: 8 })
    // 沉浸模式（hideTitleBar(true)）下内容会顶到状态栏下面，
    // 顶栏不让开就会被系统状态栏盖住 —— 表现是「顶栏那块位置全是白的，图标和文字都不见」。
    .margin({ top: this.topInsetVp() })
    .alignItems(VerticalAlign.Center)
  }

  /**
   * 顶部系统状态栏高度（vp）。
   *
   * EntryAbility 启动时已把 `statusBarHeightVp` 写进 AppStorage，一直没人用 ——
   * 自绘顶栏的页面需要它来避开状态栏。拿不到时退回 0（不偏移，不会把内容顶出屏幕）。
   */
  private topInsetVp(): number {
    const h: number | undefined = AppStorage.get<number>('statusBarHeightVp');
    return h !== undefined && h > 0 ? h : 0;
  }

  /**
   * 无封面占位字：书名首字（去书名号/引号；代理对不切半）。
   *
   * 用 charCode 判断而不用正则：字符类里必然出现裸的单双引号，
   * 而 `scripts/ui_spec_audit.js` 的 stripCode() 会把裸引号当字符串起点，
   * 一路吞到下一个引号 —— 结果把文件后半段代码全当字符串剥掉，审计直接失效。
   */
  private coverInitial(): string {
    const text: string = this.bookName.length > 0 ? this.bookName : this.chapterTitle;
    let start: number = 0;
    while (start < text.length) {
      const cp: number = text.charCodeAt(start);
      // 《 「 『 （ ( 【 [ " ' “ ” 以及空白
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

  /** 副标题：书名 · 作者（缺哪个省哪个） */
  private bookSubtitle(): string {
    if (this.bookName.length === 0) {
      return this.bookAuthor;
    }
    return this.bookAuthor.length > 0 ? this.bookName + ' · ' + this.bookAuthor : this.bookName;
  }

  /** 沉浸式封面：有封面用封面，没有用书名首字占位（不引入新资源） */
  @Builder
  coverHero() {
    Column() {
      if (this.coverUrl.length > 0) {
        Image(this.coverUrl)
          .width('56%')
          .aspectRatio(COVER_ASPECT)
          .objectFit(ImageFit.Cover)
          .borderRadius(HMOS_RADIUS_CARD)
          .shadow({
            radius: 20,
            color: Md3ColorScheme.withAlpha(this.colors.scrim, 0.32),
            offsetX: 0,
            offsetY: 8
          })
      } else {
        Column() {
          Text(this.coverInitial())
            .fontSize(48)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.colors.onPrimaryContainer)
        }
        .width('56%')
        .aspectRatio(COVER_ASPECT)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.colors.primaryContainer)
        .borderRadius(HMOS_RADIUS_CARD)
        .shadow({
          radius: 20,
          color: Md3ColorScheme.withAlpha(this.colors.scrim, 0.32),
          offsetX: 0,
          offsetY: 8
        })
      }
    }
    .width('100%')
    .padding({ top: HMOS_GAP_CARD, bottom: HMOS_GAP_CARD })
    .justifyContent(FlexAlign.Center)
  }

  /** 章节信息：当前章标题 + 书名/作者 + 回到阅读 */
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

      // 返回书籍的入口已经挪到顶栏左上角，这里只留书名·作者，不再放重复按钮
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

  /**
   * 返回书籍（回到阅读页）。
   *
   * 用 `router.back()`，而不是 pushUrl 一个新的 ReaderPage。
   *
   * 朗读页本来就是从阅读页 push 上来的（`ReaderPage.openReadAloud`），
   * 再 push 一个 ReaderPage 会叠出第二个阅读页实例 —— 返回要按两次、
   * 整本书重新加载、原来读到的那一页也丢了。之前「点返回书籍出错」就是这么来的。
   *
   * 兜底：栈里确实没有上一页时（比如以后从通知栏直接进朗读页）才 push 新的。
   */
  private openBookForRead(): void {
    if (this.bookUrl.length === 0) {
      return;
    }
    const chapter: number = this.startChapter;
    // 这里**不**释放会话：返回书籍 = 收起播放器，声音继续，
    // 由浮动条或通知栏控制。这也正是「后台播放」的意义所在。
    // （之前这里调 shutdown()，既停了不该停的播放，又留下一个「已释放」的
    //   会话在 AloudSessionHolder 里 —— 重进播放页接管它，一按播放就报
    //   「播放器已释放，无法继续播放」。）
    // 注意：router.getLength() 返回的是 string（鸿蒙这个 API 的类型如此），要先转数字
    if (Number(router.getLength()) > 1) {
      router.back();
      return;
    }
    router.pushUrl({
      url: 'pages/ReaderPage',
      params: { bookUrl: this.bookUrl, chapterIndex: chapter, chapterTitle: this.chapterTitle }
    }).catch((raw: ESObject): void => {
      ToastHelper.short('打开阅读失败: ' + TtsEngineStore.reasonOf(raw));
    });
  }

  /**
   * 传输控制：一行 5 个（上一章 / 上一段 / 播放暂停 / 下一段 / 下一章）。
   *
   * 参考主流有声书播放器的排布。注意这里**没有 ±15 秒**：
   * 朗读是实时 TTS 逐段合成播放，音频不是可随机定位的文件，按秒 seek 做不到。
   * 用「上一段 / 下一段」顶上 —— 语义等价（跳过一小段），且真的可用。
   */
  @Builder
  transportBar() {
    Row() {
      this.transportButton('skip_previous', '上一章', this.controlsEnabled(), (): void => {
        this.switchChapter(-1);
      })

      this.transportButton('chevron_left', '上一段', this.controlsEnabled(), (): void => {
        this.onPrevious();
      })

      Text(this.mainButtonLabel())
        .fontSize(SECTION_FONT_SIZE + 1)
        .fontColor(this.mainButtonForeground())
        .width(CONTROL_BUTTON_MAIN_SIZE)
        .height(CONTROL_BUTTON_MAIN_SIZE)
        .textAlign(TextAlign.Center)
        .borderRadius(CONTROL_BUTTON_MAIN_SIZE / 2)
        .backgroundColor(this.mainButtonColor())
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .accessibilityDescription(this.mainButtonLabel())
        .onClick((): void => {
          this.onToggle();
        })

      this.transportButton('chevron_right', '下一段', this.controlsEnabled(), (): void => {
        this.onNext();
      })

      this.transportButton('skip_next', '下一章', this.controlsEnabled(), (): void => {
        this.switchChapter(1);
      })
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 4 })
  }

  /** 传输控制里的小按钮（图标 + 小字，44vp 热区） */
  @Builder
  transportButton(icon: string, label: string, isEnabled: boolean, action: () => void) {
    Column({ space: 2 }) {
      HIcon({
        name: icon,
        iconSize: 22,
        color: isEnabled ? this.colors.onSurfaceVariant : this.disabledColor(this.colors.onSurfaceVariant)
      })
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(isEnabled ? this.secondaryTextColor() : this.disabledColor(this.secondaryTextColor()))
        .maxLines(1)
    }
    .width(56)
    .height(MD3_TOUCH_TARGET_MIN + 8)
    .justifyContent(FlexAlign.Center)
    .borderRadius(MD3_RADIUS_MEDIUM)
    .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
    .accessibilityDescription(label)
    .onClick((): void => {
      if (isEnabled) {
        action();
      }
    })
  }

  /** 是否可用播放控制（没有段/没加载完时禁用） */
  private controlsEnabled(): boolean {
    return this.session !== null && this.segmentTotal > 0 && !this.loading && !this.bootFailed;
  }

  /* ═══════════════════════ 视图 ═══════════════════════ */

  build() {
    Navigation() {
    Column() {

      this.topBar()

      if (this.loading) {
        LoadingView({
          state: LoadingState.LOADING,
          message: '正在准备朗读…',
          detail: '读取引擎配置与章节目录',
          colors: this.colors,
        })
          .layoutWeight(1)
      } else if (this.bootFailed) {
        LoadingView({
          state: LoadingState.ERROR,
          message: this.errorText,
          detail: this.bookUrl,
          retryText: '重试',
          colors: this.colors,
          onRetry: (): void => {
            this.retryBoot();
          },
        })
          .layoutWeight(1)
      } else if (this.noEngine) {
        this.emptyEngineView()
      } else {
        this.readerBody()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)

    }
    // 沉浸式：不要系统标题栏，顶部自绘一行（收起 + 状态 + 引擎入口）
    .hideTitleBar(true)
    .hideBackButton(true)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }

  /* ── 没有引擎时的空态 ── */
  @Builder
  emptyEngineView() {
    Column() {
      Text('还没有可用的朗读引擎')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.onSurface)
      Text('朗读需要一条 HTTP TTS 源或一个云端引擎（名称 / url 模板 / 音色）。')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .textAlign(TextAlign.Center)
        .margin({ top: 8 })
      Text('去配置引擎')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.onPrimary)
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 20, right: 20 })
        .textAlign(TextAlign.Center)
        .backgroundColor(this.colors.primary)
        .borderRadius(MD3_RADIUS_FULL)
        .margin({ top: 20 })
        .onClick((): void => {
          this.openEngineSettings();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .padding(PAGE_PADDING)
  }

  /* ── 主体（可滚动） ── */
  @Builder
  readerBody() {
    Scroll() {
      Column({ space: PARAGRAPH_GAP }) {
        // 播放器主区：封面 → 章节 → 进度 → 传输控制 → 辅助
        this.coverHero()
        this.chapterInfo()
        // 朗读模式状态卡：一眼区分多角色 / 音色池轮换 / 单引擎，单引擎可直接看当前引擎并切换
        this.voiceModeCard()
        // 语速/音量提到内容上方：调这两个是听书时最高频的操作，
        // 埋在分段列表下面要滚半天才够得到。
        this.speedVolumeSection()
        this.progressSection()
        this.transportBar()
        this.auxBar()
        // 以下是信息/配置区，往下滚才见，不抢首屏
        this.nowPlayingCard()
        // 全文分段列表按需求隐藏：108 段全铺出来把页面拉得很长，
        // 定位用上面的滑块就够。需要时把下面这行取消注释即可恢复。
        // this.segmentList()
        this.audioDownloadCard()
        this.engineSection()
        if (this.errorText.length > 0) {
          this.errorBanner()
        }
        if (this.noticeText.length > 0) {
          Text(this.noticeText)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.colors.tertiary)
            .width('100%')
            .padding({ left: 4, right: 4 })
        }
      }
      .width('100%')
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 32 })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  /* ── 当前段高亮卡片 ── */
  @Builder
  nowPlayingCard() {
    Column() {
      Row() {
        Text(this.chapterTitle)
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(ReadAloudText.progressText(this.segmentIndex, this.segmentTotal))
          .fontSize(META_FONT_SIZE)
          .fontColor(this.colors.primary)
      }
      .width('100%')

      Text(this.currentText.length > 0 ? this.currentText : '等待开始…')
        .fontSize(BODY_FONT_SIZE + 1)
        .lineHeight(BODY_FONT_SIZE * 1.8)
        .fontColor(this.currentText.length > 0 ? this.colors.onSurface : this.secondaryTextColor())
        .width('100%')
        .margin({ top: 8 })
        .maxLines(6)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        // 固定 6 行高度：段文本长短不一时卡片高度恒定。
        // 高度会变时，播放中每换一段就把下方滑块上下顶一次，正在拖拽的手势会被中断
        // —— 真机表现就是「播放时音量和语速拖不动，暂停后能拖」。
        .height(BODY_FONT_SIZE * 1.8 * 6)

      // 段内播放进度（很细，只表示「这一句念到哪」）
      Progress({ value: this.audioRatio * 100, total: 100, type: ProgressType.Linear })
        .width('100%')
        .height(2)
        .color(this.colors.primary)
        .backgroundColor(this.colors.outlineVariant)
        .margin({ top: 10 })
    }
    .width('100%')
    .padding(12)
    .backgroundColor(this.colors.surfaceContainerHigh)
    .borderRadius(MD3_RADIUS_LARGE)
    .shadow({ radius: MD3_ELEVATION_LEVEL1 * 2, color: Md3ColorScheme.withAlpha(this.colors.scrim, 0.16) })
    .margin({ top: 12 })
  }

  /* ── 段进度条 + 段定位 ── */
  @Builder
  /**
   * 进度 + 定位（合并成一个滑块）。
   *
   * 原来这里是三样东西在表达同一件事：进度文字、独立 Progress 条、「定位到段」滑块。
   * 现在并成一个可拖拽滑块 —— 轨道本身就是播放进度，拖它就是定位，
   * 上方只留一行文字读数。少占一档高度，也不会出现「进度条和滑块位置对不上」。
   */
  progressSection() {
    Column() {
      Row() {
        Text(ReadAloudText.progressText(this.segmentIndex, this.segmentTotal))
          .fontSize(META_FONT_SIZE)
          .fontColor(this.colors.onSurface)
        Blank()
        Text(`${this.segmentPercent}` + '%')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
      }
      .width('100%')

      AppSlider({
        value: $seekValue,
        // 标题置空：读数已经在上面那行，没必要再画一遍「定位到段」
        title: '',
        min: 1,
        max: this.seekMax(),
        step: 1,
        suffix: '段',
        isEnabled: this.controlsEnabled(),
        colors: this.colors,
        onChange: (e: SliderChangeEvent): void => {
          if (e.finished) {
            this.onSeekSegment(e.value);
          }
        },
      })
        .width('100%')
        .margin({ top: 2 })
    }
    .width('100%')
  }

  /**
   * 辅助栏：定时关闭 + 停止。
   *
   * 这两个原来分别在 chapterBar / controlBar 里，重排成播放器布局后
   * 章级导航并进了 transportBar，定时和停止收在这里，功能一个不少。
   */
  @Builder
  auxBar() {
    Row() {
      // 定时按钮兼任倒计时显示：开启后直接看得到还剩多久，不用再点开面板确认
      Text(this.sleepButtonText())
        .fontSize(META_FONT_SIZE + 1)
        .fontColor(this.sleepRemainMs > 0 || this.sleepAtChapterEnd
          ? this.colors.primary : this.colors.onSurfaceVariant)
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 14, right: 14 })
        .textAlign(TextAlign.Center)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .backgroundColor(this.sleepRemainMs > 0 || this.sleepAtChapterEnd
          ? Md3ColorScheme.withAlpha(this.colors.primary, 0.12) : this.colors.surfaceContainerHigh)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .accessibilityDescription('定时关闭')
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
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .accessibilityDescription('书籍目录')
        .onClick((): void => {
          router.pushUrl({
            url: 'pages/TocPage',
            params: {
              bookUrl: this.bookUrl,
              bookName: this.bookName,
              chapterIndex: this.currentChapterIndex,
              returnRoute: 'pages/ReadAloudPage',
            }
          }).catch((raw: ESObject): void => {
            ToastHelper.short('打开目录失败: ' + `${raw}`);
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
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .accessibilityDescription('停止朗读')
        .onClick((): void => {
          this.onStop();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 4 })
  }

  /* ── 语速 / 音量 ── */
  @Builder
  speedVolumeSection() {
    Column({ space: 2 }) {
      AppSlider({
        value: $speedValue,
        title: '语速',
        min: this.speedMin(),
        max: this.speedMax(),
        step: SPEED_STEP,
        suffix: 'x',
        colors: this.colors,
        onChange: (e: SliderChangeEvent): void => {
          this.onSpeedChange(e.value);
        },
      })
        .width('100%')

      AppSlider({
        value: $volumeValue,
        title: '音量',
        min: VOLUME_MIN,
        max: VOLUME_MAX,
        step: VOLUME_STEP,
        showBubble: false,
        suffix: '',
        colors: this.colors,
        onChange: (e: SliderChangeEvent): void => {
          this.onVolumeChange(e.value);
        },
      })
        .width('100%')

      Row() {
        Text(ReadAloudText.speedText(this.speedValue) + ' · 音量 ' + ReadAloudText.volumeText(this.volumeValue))
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
        Blank()
        Text('语速对下一段生效')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.disabledColor(this.colors.onSurface))
      }
      .width('100%')
      .padding({ left: 4, right: 4 })
    }
    .width('100%')
  }

  /* ── 朗读模式状态卡（多角色 / 音色池轮换 / 单引擎） ── */
  @Builder
  voiceModeCard() {
    Column() {
      Row() {
        Text('多角色朗读')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.colors.onSurface)
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.multiRoleOn })
          .selectedColor(switchSelectedColor(this.colors))
          .switchPointColor(switchPointColor(this.colors))
          .switchStyle(switchStyleFor(this.colors))
          .onChange((isOn: boolean): void => {
            this.onToggleMultiRole(isOn);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 8 })

      Row() {
        Text(this.voiceModeLabel)
          .fontSize(CHIP_FONT_SIZE)
          .fontColor(this.voiceModeMultiRole
            ? this.colors.onPrimaryContainer : this.colors.onSecondaryContainer)
          .backgroundColor(this.voiceModeMultiRole
            ? this.colors.primaryContainer : this.colors.secondaryContainer)
          .borderRadius(CHIP_RADIUS)
          .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H, top: 3, bottom: 3 })
        Blank()
        Text(this.voiceModeMultiRole ? '按角色自动切换' : '单一引擎')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .maxLines(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.voiceModeMultiRole) {
        Text(this.voiceModeSummary.length > 0
          ? this.voiceModeSummary
          : '按角色绑定与规则自动切换引擎与音色')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width('100%')
          .margin({ top: 6 })
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      } else {
        if (this.multiRoleOn) {
          Text('多角色朗读已开启，但还没有角色配置（角色绑定 / 正则规则 / 人物档案）；先到「语音设置 → 以角色」添加规则或给角色绑定音色后才会按角色切换')
            .fontSize(META_FONT_SIZE)
            .fontColor(this.secondaryTextColor())
            .width('100%')
            .margin({ top: 6 })
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        Row() {
          Text('当前引擎')
            .fontSize(META_FONT_SIZE)
            .fontColor(this.secondaryTextColor())
          Blank()
          if (this.engines.length > 0) {
            this.engineSelect()
          } else {
            Text(this.currentEngineName())
              .fontSize(META_FONT_SIZE)
              .fontColor(this.colors.onSurface)
          }
        }
        .width('100%')
        .margin({ top: 6 })
        .alignItems(VerticalAlign.Center)

        if (this.voiceModeSummary.length > 0) {
          Text(this.voiceModeSummary)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.secondaryTextColor())
            .width('100%')
            .margin({ top: 4 })
        }
      }
    }
    .width('100%')
    .padding(12)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(MD3_RADIUS_LARGE)
  }

  /** 当前引擎下拉（Select，与设置页同为项目内真机验证可用的控件） */
  @Builder
  engineSelect() {
    Select(this.engines.map((e: TtsEngineConfig): SelectOption => {
      const item: SelectOption = { value: e.name + '（' + e.kindLabel() + '）' };
      return item;
    }))
      .selected(this.engineIndex)
      .value(this.engineIndex >= 0 && this.engineIndex < this.engines.length
        ? this.engines[this.engineIndex].name + '（' + this.engines[this.engineIndex].kindLabel() + '）'
        : this.currentEngineName())
      .font({ size: META_FONT_SIZE })
      .fontColor(this.colors.primary)
      .selectedOptionFontColor(this.colors.primary)
      .optionFontColor(this.colors.onSurface)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .onSelect((index: number): void => {
        void this.applyEngineByIndex(index);
      })
  }

  /* ── 引擎选择 + 音色 ── */
  @Builder
  engineSection() {
    Column() {
      // 引擎入口在顶栏右上角，这里只留音色选择（当前引擎的音色，就地切换有意义）
      if (this.voices.length > 0) {
        Column() {
          Text('音色')
            .fontSize(META_FONT_SIZE)
            .fontColor(this.secondaryTextColor())
            .width('100%')
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.voices, (voice: string, index: number) => {
              Text(voice)
                .fontSize(CHIP_FONT_SIZE)
                .fontColor(index === this.voiceIndex ? this.colors.onSecondaryContainer : this.secondaryTextColor())
                .backgroundColor(index === this.voiceIndex ? this.colors.secondaryContainer : this.colors.surfaceContainerHigh)
                .borderRadius(CHIP_RADIUS)
                .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H, top: 4, bottom: 4 })
                .margin({ right: 6, top: 6 })
                .onClick((): void => {
                  this.onPickVoice(index);
                })
                .hoverEffect(HoverEffect.Highlight)
            }, (voice: string, index: number) => `voice-${index}-${voice}`)
          }
          .width('100%')
        }
        .width('100%')
        .margin({ top: 6 })
      }
    }
    .width('100%')
  }

  /* ── 错误横幅（已脱敏，可直接截图反馈） ── */
  @Builder
  errorBanner() {
    Row() {
      Text(this.errorText)
        .fontSize(META_FONT_SIZE)
        .fontColor(this.colors.onErrorContainer)
        .layoutWeight(1)
        .maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Stack() {
        HIcon({ name: 'close', iconSize: 20, color: this.colors.onErrorContainer })
      }
      .width(32)
      .height(32)
      .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .accessibilityDescription('关闭')
      .onClick((): void => {
        this.errorText = '';
      })
      .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .padding(10)
    .backgroundColor(this.colors.errorContainer)
    .borderRadius(MD3_RADIUS_MEDIUM)
    .alignItems(VerticalAlign.Top)
  }

  /* ── 段落列表（点哪段从哪段念） ── */
  @Builder
  segmentList() {
    Column() {
      Row() {
        Text('本章分段')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
        Blank()
        Text('点一段从该段开始')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.disabledColor(this.colors.onSurface))
      }
      .width('100%')
      .margin({ bottom: 6 })

      ForEach(this.segments, (segment: SpeechSegment, index: number) => {
        Row() {
          Text(`${index + 1}`)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.segmentForeground(index))
            .width(28)
            .textAlign(TextAlign.End)
          Text(segment.text)
            .fontSize(BODY_FONT_SIZE)
            .lineHeight(BODY_FONT_SIZE * 1.7)
            .fontColor(index === this.highlightIndex ? this.colors.onPrimaryContainer : this.colors.onSurface)
            .layoutWeight(1)
            .margin({ left: 8 })
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .padding({ left: 6, right: 8, top: 6, bottom: 6 })
        .backgroundColor(this.segmentBackground(index))
        .borderRadius(SEGMENT_ROW_RADIUS)
        .onClick((): void => {
          this.onPickSegment(index);
        })
        .hoverEffect(HoverEffect.Highlight)
      }, (segment: SpeechSegment, index: number) => ReadAloudText.segmentKey(segment))
    }
    .width('100%')
    .padding({ top: 8 })
  }
}
