/**
 * 阅读页（滚动 + 真分页，8 档翻页动画）。逻辑全在 viewmodel/ReadBookViewModel.ets，
 * 本文件只做三件事：布局、把 UI 事件转成 ViewModel 调用、把 ViewModel 字段绑到样式。
 *
 * 为什么不在这里写逻辑（docs/UI-layer-verification-limits.md）：
 *   `build()` 的体在类型检查前会被整体清空（ArkUI 的尾随块语法不是合法 TS），
 *   所以 build() 里写下的任何计算都「编译期看不见、只能真机试错」。
 *   凡是会算错的（进度换算、段落切分、三路章节加载、繁简转换）都放进 ViewModel。
 *
 * 与上游的对应（legado feature/reader + ui/book/read）：
 *   · 顶部 AppBar / 底部菜单的沉浸式显隐 ⇐ ReaderView 的菜单状态
 *   · 正文 Scroll + 逐段 Text     ⇐ 滚动模式（8 档翻页之一，见 ReaderPage 的 PageFlipMode）
 *   · 真分页（Stack 三层 + translate）⇐ 覆盖/仿真/卷曲等分页档位，见下方「真分页」注释块
 *   · 目录 / 设置弹层              ⇐ TocActivity / ReadStyleDialog，这里用已有 BottomSheet 承载
 *
 * 组件层类型说明：`.compiler` 的声明集只覆盖 `@ohos.*` / `@kit.*` 模块层，
 * 没有 `Scroller` / `ClickEvent` 这类 ArkUI 组件层全局类型（实测它们只出现在 build() 体内才不报错）。
 * 因此本页**不使用 Scroller**：进度靠 ViewModel 累计 onScroll 的增量，
 * 章节内位置恢复靠 `Scroll.initialOffset`（只在首次布局生效，语义正好匹配「开章定位」）。
 */
import { rlog } from '../utils/DebugLog';
import { AutoBackupService, AutoBackupTrigger } from '../backup/AutoBackupService';
import { batteryInfo, pasteboard, BusinessError } from '@kit.BasicServicesKit';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { MeasureUtils, MeasureOptions } from '@kit.ArkUI';
import { TextMeasurer, PaginateOptions, Pages, paginate } from '../util/Paginator';
import {HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_L,
  HMOS_FONT_CAPTION_M, HMOS_FONT_SUBTITLE_M, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD,
  HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL, HMOS_RADIUS_TAG, HMOS_TOUCH_TARGET_MIN, HMOS_BUTTON_HEIGHT_NORMAL,
  HMOS_DIALOG_MAX_WIDTH
} from '../theme/HmosTokens';
import { motionSpring } from '../theme/MotionSpring';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { componentSnapshot } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { PageCurlOverlay } from '../ui/PageCurlOverlay';
import { BookmarkDao } from '../data/dao/BookmarkDao';
import { DbProvider } from '../data/db/DbProvider';
import { ReadRecordRepository } from '../data/repository/ReadRecordRepository';
import { ReadRecordSession } from '../core/ReadRecordSession';
import {
  AppPrefs, PREF_EYE_ON, PREF_EYE_INTENSITY, PREF_EYE_AUTO_NIGHT, PREF_EYE_SCHEDULE,
  PREF_EYE_START, PREF_EYE_END
} from '../utils/AppPrefs';
import { SettingsBridge } from '../utils/SettingsBridge';
import { KEY_READER_ONE_HAND } from '../utils/SettingsBridge';
import {
  isEyeProtectionActive, filterColorForIntensity, nowMinutesOf, clampIntensity,
  EYE_DEFAULT_INTENSITY, EyeFilterColor
} from '../core/EyeProtection';
import {
  charsetLabel, nextCharset, canonicalCharset, shouldOfferCharset, looksGarbled,
  charsetSwitchTip
} from '../core/LocalCharset';
import {
  DictEntryView, DictPanelState, resolveWord, toPanelState
} from '../core/DictPanel';
import { DictLookup, DictResult } from '../translate/DictLookup';
import { RuleDictQuery } from '../translate/RuleDictQuery';
import { DictRule } from '../core/DictRule';
import { DictRuleDao } from '../data/dao/SmallRuleDaos';
import { detectLanguage, LANG_EN, LANG_ZH, TARGET_LANGUAGES, YoudaoTranslateEngine } from '../translate/TranslateEngine';
import { TranslateBatcher, BatchConfig, TranslateOutcome } from '../translate/TranslateBatcher';
import { TranslateCache } from '../translate/TranslateCache';
import { TranslationSettings } from '../translate/TranslationSettings';
import {
  paragraphsToSource, sourceCharCount, shouldTranslate, isSameLanguage, translateResultText,
  splitTranslatedLines, targetCodeAt, targetIndexOfCode, targetLabelAt, clampTargetIndex, TRANSLATE_TARGET_DEFAULT_INDEX
} from '../core/TranslatePanel';
import { Bookmark } from '../core/Bookmark';
import { relationalStore } from '@kit.ArkData';
import { WidgetSnapshot } from '../utils/WidgetSnapshot';
import {
  AutoTurnAction, AutoTurnState, decideTurn, clampIntervalSeconds, autoTurnLabel,
  AUTO_TURN_INTERVAL_OPTIONS
} from '../core/AutoPageTurn';
import { CurlPoint, PageCurlGeometry } from '../core/PageCurlGeometry';
import { PageCharIndex } from '../core/PageCharIndex';
import { PrefsSettingsStore } from '../utils/PrefsSettingsStore';
import { HIcon } from '../ui/HarmonyIcon';
import { ToastHelper } from '../ui/ToastHelper';
import { sharedDownloader } from '../viewmodel/DownloadViewModel';
import { ChapterRef } from '../service/BookDownloader';
import { ReadAloudSession, PageAloudListener, ReadAloudText } from '../playback/ReadAloudWiring';
import { AloudSessionHolder } from '../playback/AloudSessionHolder';
import { ReadAloudPosition, ReadAloudState } from '../readaloud/ReadAloudController';
import { TtsEngineConfig, TtsEngineStore } from '../playback/TtsEngineStore';
import { AppSlider, SliderChangeEvent } from '../ui/AppSlider';
import { MediaSessionBridge, MediaSessionHooks, MediaPlaybackState } from '../playback/MediaSessionBridge';
import { common } from '@kit.AbilityKit';
import { HighlightSpan } from '../core/HighlightSpans';
import {
  HIGHLIGHT_UNDERLINE_NONE, HIGHLIGHT_UNDERLINE_STRIKE
} from '../core/HighlightRule';
import {
  PageFlipMode, SettingsViewModel, PAGE_FLIP_MODES, PAGE_FLIP_LABELS,
  nextPageFlipMode, pageFlipOptionOf,
} from '../viewmodel/SettingsViewModel';
import { router, window } from '@kit.ArkUI';
import {
  ReadBookViewModel,
  TapZone
} from '../viewmodel/ReadBookViewModel';
import { ContentImages } from '../rule/js/ContentImages';
import { AloudCoord } from '../utils/AloudCoord';
import { ReaderImageLoader } from '../service/ReaderImageLoader';
import { looksTimeSensitive } from '../net/ChapterUrlRefresher';
import { BookChapter } from '../core/BookChapter';
import { ReaderTheme, ReaderThemeMode } from '../theme/ReaderTheme';
import { LoadingState, LoadingView } from '../ui/LoadingView';
import { BottomSheet } from '../ui/BottomSheet';
import { HiddenWebViewHost } from '../components/HiddenWebViewHost';
import { PerfOverlay } from '../components/PerfOverlay';
import { bubbleStyle, cachedReviewCount, forceSoftwareBubble, fetchReviewCounts,
  clearAllReviews, hasReviewRule } from '../service/ParagraphBubbleService';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookSource } from '../core/BookSource';
import {
  ReaderAction, ReaderActionRegistry, ReaderActionGroup,
  TEXT_SELECT_ACTIONS, TextSelectAction,
  actionEnabled, actionDisabledReason,
} from '../core/ReaderActions';
import { MarkingViewModel } from '../viewmodel/MarkingViewModel';
import { MarkingSheet } from './MarkingSheet';
import { TOP_CUTOUT_INSET_KEY } from '../theme/WindowImmersive';
import { BP_WIDTH, BP_FOLD, BpFold } from '../theme/BreakpointObserver';
import {
  readerMaxWidthFor, CHECKUP_AUTO_TURN_ON_KEY, CHECKUP_AUTO_TURN_SECONDS_KEY
} from '../core/ReadingCheckup';
import {
  MarkingSpan, MarkingFragment, TextProcessStyle,
  MARK_SOLID, MARKING_DEFAULT_COLOR, UNDERLINE_NONE,
  effectToStyle, clipSpansToParagraph, splitByMarkingSpans,
} from '../core/MarkingModels';
import {
  ReaderShrinkDecision, ReaderBarAnchor,
  READER_BAR_ANIMATION_MS, READER_BAR_WIDE_BREAKPOINT,
} from '../core/ReaderBarLayout';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { inputConsumer } from '@kit.InputKit';
import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BookProgress } from '../core/BookProgress';
import { pushProgress, pullProgress, shouldAdoptProgress } from '../sync/SyncManager';

/** 顶栏 / 底栏高度（vp） */
const TOP_BAR_HEIGHT: number = 56;
const BOTTOM_BAR_HEIGHT: number = 72;
/** 手动翻页同步朗读后，抑制跟读的时长（ms）：见 aloudSyncUntil 注释 */
const ALOUD_SYNC_SUPPRESS_MS: number = 800;
/** 朗读控制条：按钮尺寸与标题栏按钮尺寸（vp） */
const ALOUD_BTN_SIZE: number = 44;
const ALOUD_HEADER_BTN_SIZE: number = 32;
/** 正文左右边距（vp） */
const BODY_PADDING_H: number = 20;
/** 正文上下边距（vp） */
// 正文上下只留一点点呼吸位：再大就是大片空白了。
// 视觉要求是「上顶到状态栏、下顶到章节信息栏」，靠分页把这部分算准来填满。
// 视觉要求：正文上顶到状态栏、下顶到章节信息栏，所以纵向 padding 直接归零。
// 顶部呼吸位靠状态栏自身的区域分隔，不需要额外空白。
/** 系统默认行高相对字号的倍率（用于把测量总高换算成行数） */
/**
 * 把测量总高换算成行数用的「默认行高 / 字号」之比。
 *
 * 实测反推：一页按 R=1.4 算出来是 19 行（测量 703vp），实际只渲染了 13 行
 * （约 480vp），差 1.46 倍。19 = 13 × 默认行高 /(字号 × R)，代入得 R ≈ 1.0，
 * 也就是 measureTextSize 用的默认行高差不多就等于字号本身。
 * 取 1.0 后测量值与实际渲染对得上，页底不再空一大块。
 */
const DEFAULT_LINE_RATIO: number = 2.25;
/**
 * 一段阅读会话的最小时长（毫秒）。上游 MIN_READ_DURATION = 10s：
 * 太短的停留（翻一下就退）不入库，否则首页时长统计会被碎片记录灌水。
 */
const MIN_READ_SESSION_MS: number = 10 * 1000;

/** 阅读会话自动提交间隔（毫秒）。上游 AUTO_SAVE_INTERVAL = 120s */
const READ_SESSION_AUTO_COMMIT_MS: number = 120 * 1000;

/**
 * 翻页后停手多久才自动写一次进度（毫秒）。
 * 连续翻页会不断重置，只有停下来才落盘。
 */
const AUTO_SAVE_DEBOUNCE_MS: number = 2000;
const BODY_PADDING_V: number = 0;
/**
 * 正文区底部高度：一份纵向 padding + 常驻底栏信息条的净高。
 *
 * 原来写的是 3 倍 padding + 28（= 76vp），实测底栏在 1260×2844 的屏上只占 40px
 * 左右，等于每页白留了 238px（约三行字）—— 翻到某页段落又刚好塞不下，
 * 底部就空出一大块。这里按底栏实际高度给，留出的余量够用又不浪费版面。
 * 分页和渲染必须引用同一个常量，数值一旦不一致，算出的页就会装不下、
 * 内容溢出后 Scroll 滚动起来，表现为首页顶格、末行被底栏切断。
 */
const BODY_PADDING_BOTTOM: number = BODY_PADDING_V;

/**
 * 分页高度的安全余量。
 *
 * measureHeight 量出来的比 Text 实际渲染的高度偏小（实测同一页按测量值排了 580
 * 却渲染到 2750px，直接压到状态栏上）。这点偏差在段落边界上会被放大成「最后一页
 * 装不下」，与其去追测量口径，不如留一档余量吸收掉 —— 代价只是每页少排半行。
 */
// 测量口径已经补上 lineHeight / letterSpacing，不再需要额外余量。
// 留着反而让每页底部固定空出一条，视觉上就是「下面还有一大块空白」。
const PAGE_HEIGHT_SAFETY: number = 0;
/** 段落间距的额外行距补偿（vp）：段距由 VM 给出，这里只补一个最小值避免段落粘在一起 */
const PARAGRAPH_MIN_GAP: number = 4;
/** 目录窗口半径：只渲染当前章前后各 100 章（一期用普通 ForEach，见 vm.tocWindow 注释） */
// 目录只渲染当前章附近的条目。原来取 100，在 200+ 章的书里等价于「全渲染」，
// 而且窗口起点恒为 0 —— 打开目录永远从第 1 章开始，看不到正在读的那章。
const TOC_WINDOW_HALF: number = 20;
/** 目录每页章节数（翻页浏览全部） */
const TOC_PAGE_SIZE: number = 41;
/** 取不到布局尺寸时的兜底（vp） */
const FALLBACK_VIEWPORT_WIDTH: number = 360;
const FALLBACK_VIEWPORT_HEIGHT: number = 640;
/** 设置面板里主题色块的尺寸（vp） */
const THEME_SWATCH_SIZE: number = 40;

/** 触控目标最小边（vp），与 ThemeTokens.MD3_TOUCH_TARGET_MIN 同值 */
const TOUCH_TARGET: number = 44;
/** 字号步进 */
const FONT_SIZE_STEP: number = 1;
/** 菜单浮层圆角（vp） */
const PANEL_RADIUS: number = 16;
/** 进度条高度（vp） */
const PROGRESS_HEIGHT: number = 4;

/* 阅读器底部工具栏的动作序号（@Builder 不能收函数，靠序号分派） */
const TOOL_BACK: number = 0;
const TOOL_TOC: number = 1;
/** 进度条跳章跨度超过该值先确认（上游 confirm_skip_to_chapter） */
const SKIP_CONFIRM_THRESHOLD: number = 10;

/**
 * 底栏动作序号。
 *
 * ⚠ 序号**不代表显示顺序** —— 显示顺序由 build() 里 readerTool(...) 的调用顺序决定。
 * 2026-12-08 底栏第三格由「翻译」换成「分享」并把分享挪到最末（更多之前），
 * 序号沿用 2 以免和历史持久化数据对不上。
 */
const TOOL_SHARE: number = 2;
const TOOL_BOOKMARK: number = 3;
const TOOL_SEARCH: number = 4;
const TOOL_FONT: number = 5;
const TOOL_READALOUD: number = 6;
/** 更多操作：bindMenu 承载 AI 对话 / 书源调试 / 阅读概览等扩展入口 */
const TOOL_MORE: number = 7;

/**
 * 「更多」面板高度（vp）。
 *
 * 不用 bindMenu：项目里 BookSourceEditPage / BookshelfPage 两处都记录了
 * 「bindMenu 在真机上点不动」，改成本项目已验证的 BottomSheet 浮层。
 */
const MORE_SHEET_HEIGHT: number = 480;
/** 更多面板内容滚动区最大高度（vp） */
const MORE_SHEET_MAX_SCROLL: number = 420;
/** 更多面板里图标列宽（vp） */
const MORE_ROW_ICON_SIZE: number = 20;
/** 更多面板行文字尺寸 */
const MORE_ROW_LABEL_SIZE: number = 15;
const MORE_ROW_DESC_SIZE: number = 11;
/** 未实现项的不透明度（M3 disabled 规范值） */
const MORE_DISABLED_OPACITY: number = 0.38;

/**
 * 真分页用的测量器：拿 UIContext 的 measureTextSize 量真实文本高度。
 * 等宽估算（ApproxMeasurer）在中英混排时会偏，正式渲染必须走这里。
 */
class UcTextMeasurer implements TextMeasurer {
  private utils: MeasureUtils;
  constructor(utils: MeasureUtils) {
    this.utils = utils;
  }
measureHeight(text: string, fontSize: number, lineHeight: number, maxWidth: number,
    letterSpacing: number, fontWeight: number = 400): number {
    if (maxWidth <= 0 || text.length === 0) {
      return 0;
    }
    let hVp: number = 0;
    try {
      // 行数怎么数才准：先量「一行」的实际高度当基准，再用总高去除它。
      //
      // 之前用一个猜的比例（字号 × 1.2 / 1.4 / 2.0 …）把总高换算成行数，
      // 比例一变结果就跟着漂，字号或行距一改误差更大 —— 表现出来就是
      // 翻页后每页行数不一样。maxLines: 1 量出来的就是货真价实的单行高度，
      // 不再需要任何经验系数。
      const oneLineOptions: MeasureOptions = {
        textContent: '中',
        fontSize: fontSize,
        constraintWidth: maxWidth,
        maxLines: 1,
        fontWeight: fontWeight
      };
      const oneLine = this.utils.measureTextSize(oneLineOptions);
      const oneLinePx: number = typeof oneLine.height === 'number'
        ? oneLine.height : Number(oneLine.height);
      const oneLineVp: number = px2vp(oneLinePx);

      const options: MeasureOptions = {
        textContent: text,
        fontSize: fontSize,
        constraintWidth: maxWidth,
        letterSpacing: letterSpacing,
        fontWeight: fontWeight
      };
      const size = this.utils.measureTextSize(options);
      const hPx: number = typeof size.height === 'number' ? size.height : Number(size.height);
      // measureTextSize 返回 px，fontSize / maxWidth 是 vp，必须换算
      const totalVp: number = px2vp(hPx);

      if (oneLineVp > 0) {
        const lines: number = Math.max(1, Math.round(totalVp / oneLineVp));
        hVp = lines * lineHeight;
      } else {
        hVp = totalVp;
      }
    } catch (e) {
      // 测量失败退化到估算，宁可排版略糙也不能崩
      const ratio: number = Math.max(1, Math.ceil(text.length / 18));
      hVp = ratio * lineHeight;
    }
    return hVp;
  }
}

/**
 * 这个目录条目是不是真章节。
 *
 * 书源的目录里常混着「捧场名单」「活动汇总」这类公告条目，它们和章节用同一套
 * 样式列出来，层级看不出来。这里按标题是否含「第 X 章」粗判，非章节条目压成次要色。
 */
function isChapterTitle(title: string): boolean {
  if (title.length === 0) {
    return false;
  }
  return /第\s*[0-9一二三四五六七八九十百千零〇○两]+\s*[章节回卷]/.test(title);
}

/**
 * 书签时间戳的短格式（月-日 时:分）。
 * 模块级函数，不能写进 build()。
 */
function formatBookmarkTime(ms: number): string {
  const d: Date = new Date(ms);
  const mm: string = `${d.getMonth() + 1}`.padStart(2, '0');
  const dd: string = `${d.getDate()}`.padStart(2, '0');
  const hh: string = `${d.getHours()}`.padStart(2, '0');
  const mi: string = `${d.getMinutes()}`.padStart(2, '0');
  return `${mm}-${dd} ${hh}:${mi}`;
}

@Entry
@Component
export struct ReaderPage {
  /** 书地址。@Entry 根组件没有父级，@Prop 恒为 '' 且触发编译 WARN；
   * 改为普通字段，统一由 router.getParams() 提供（P1） */
  private bookUrl: string = '';
  /** 路由参数里的定位目标（书签跳转用；-1 = 没指定，按上次阅读进度恢复） */
  private targetChapterIndex: number = -1;
  private targetChapterPos: number = -1;

  /** 全部阅读状态 */
  @State vm: ReadBookViewModel = new ReadBookViewModel();
  /** 目录翻页：当前页起始章索引（0-based），打开目录时定位到当前章 */
  @State private tocPageStart: number = 0;
  /** 跨页面实例的诊断阶段：@State vm 被重建时 vm.debugStage 会丢，
   *  AppStorage 里的值能留住，联机看界面即可判断真正走到哪一步 */
  @StorageLink('dbgStage') dbgStage: string = '-';
  /** boot 幂等标记：aboutToAppear / onPageShow 都可能触发 */
  private bootStarted: boolean = false;
  /** 错误文案镜像：@Observed 深层字段变化不保证重建 LoadingView，
   *  这里用原始类型 @State 承接，确保错误一定能刷到屏幕上 */
  @State private statusText: string = '';
  /**
   * 当前书源是否声明了 customButton（决定「源自定义」菜单项显隐）。
   *
   * ReaderActions.hiddenIds 是普通 Set，改了不触发重渲染；以前菜单显隐能对
   * 全靠「打开 BottomSheet 时恰好重渲染一次」这个隐式依赖。做成 @State 后
   * setHidden 才真正驱动 UI。
   */
  @State private hasCustomButton: boolean = false;
  @State private bootTimedOut: boolean = false;
  /** 菜单（顶部 AppBar + 底部进度）是否显示 */
  /** 菜单默认收起，点屏幕中央（TapGesture）即可唤出 */
  @State menuVisible: boolean = false;
  /* ── 页内朗读（不跳独立播放页：会话、控制条、划线都在阅读页完成） ── */
  /** 朗读会话；null = 本页没在朗读 */
  private aloudSession: ReadAloudSession | null = null;
  /**
   * 手动翻页触发的「朗读同步」抑制窗口。
   *
   * 分页器会把长段落切开，新页首行所在的朗读段**可能起始于上一页**。
   * 同步到该段后 controller 报回的 position.start 落在上一页，
   * followAloudPosition 就会把阅读区拽回上一页；回到上一页又触发一次同步 ——
   * 于是两页之间来回震荡。加一个短窗口把这期间的跟读吞掉。
   */
  private aloudSyncUntil: number = 0;

  /** 是否已启动朗读（决定浮动按钮是否显示） */
  @State private aloudActive: boolean = false;
  /** 是否正在播（浮动按钮图标与播放/暂停切换用） */
  @State private aloudPlaying: boolean = false;
  /**
   * 当前朗读段落在**章内**的字符区间 [start, end)（UTF-16 码元）。
   *
   * 为什么不用文本包含判断划线：分页器会按高度切开段落，一个段落可能散在两页的多个片段里，
   * 朗读的句子也可能跨段落边界（含 \n），用 `paragraph.indexOf(spoken)` 在切分后的单页片段里
   * 经常匹配不到 —— 表现就是「跨页时划线不出来 / 慢半拍」。改用章内偏移区间求交，精确且不受切分影响。
   */
  @State private aloudStart: number = -1;
  @State private aloudEnd: number = -1;
  /**
   * 每页每个正文片段对应的章内字符区间 [start, end)，与 pages / currentPageParagraphs 一一对应。
   * 在 repaginate 里按切分顺序累加生成；非 @State（随 pages 一起被读取，重排时整体替换）。
   */
  private pageSegRanges: Array<Array<[number, number]>> = [];
  /** 跟随记录：上一次已跟到的朗读位置（没推进就不动界面） */
  private aloudSyncedChapter: number = -1;
  private aloudSyncedOffset: number = -1;
  /** 朗读进度跟随定时器 */
  private aloudSyncTimer: number = -1;
  /** 控制条是否展开 */
  @State private aloudPanelOpen: boolean = false;
  /** 浮动按钮拖拽偏移（相对初始右下角位置） */
  @State private fabOffsetX: number = 0;
  @State private fabOffsetY: number = 0;
  /** 拖动开始时的偏移基准 */
  private fabStartX: number = 0;
  private fabStartY: number = 0;
  /** 浮动按钮刚拖完的时间戳：拖拽结束系统会补发一次点击，要忽略 */
  private fabDragEndAt: number = 0;
  /* ── 朗读控制条：可拖拽 + 可收纳（对齐文档「闪控窗」的拖拽区/收起思路，纯应用内实现）── */
  /** 控制条拖拽偏移（相对初始位置） */
  @State private aloudBarOffsetX: number = 0;
  @State private aloudBarOffsetY: number = 0;
  /** 拖动开始时的偏移基准 */
  private aloudBarStartX: number = 0;
  private aloudBarStartY: number = 0;
  /** 控制条刚拖完的时间戳：松手会补发 click，靠它忽略 */
  private aloudBarDragEndAt: number = 0;
  /** 是否收纳成一条（只留状态行）；命中率高，默认不收纳 */
  @State private aloudBarCollapsed: boolean = false;
  /**
   * 翻页连翻收缩决策（纯逻辑，见 core/ReaderBarLayout.ets）。
   * 对齐 lxmusic 的「滚动 → 两排↔单排」思路，但触发信号换成 pageIndex：
   * 真分页下每页 Scroll 都从头显示，onScroll 增量不再是可靠的滚动位置。
   */
  private shrinkDecision: ReaderShrinkDecision = new ReaderShrinkDecision();
  /** 朗读倍速（控制条里可调，改动对下一段生效） */
  @State private aloudSpeed: number = 1.0;
  /** 朗读音量（控制条里可调，0~1，改动立即生效） */
  @State private aloudVolume: number = 1.0;
  /* ── 朗读定时关闭（分钟倒计时 / 本章后停）── */
  /** 定时面板是否展开 */
  @State private sleepPanelVisible: boolean = false;
  /** 剩余毫秒（0 = 未开启），驱动按钮上的倒计时文案 */
  @State private sleepRemainMs: number = 0;
  /** 本章后停模式 */
  @State private sleepAtChapterEnd: boolean = false;
  /** 定时 tick 句柄（-1 = 未开启） */
  private sleepTickId: number = -1;
  /** 分钟模式到期时间戳 */
  private sleepDeadline: number = 0;
  /** 朗读错误（显示在控制条下方，不弹 Toast 打断阅读） */
  @State private aloudError: string = '';
  /**
   * 媒体会话：熄屏/切后台能不能继续播，取决于系统是否认这里是"媒体播放"。
   * 没有它时真机表现是「熄屏 30 秒后朗读停住」（实测：熄屏 3 分钟无新合成）。
   */
  /**
   * 媒体会话**必须**用全局单例。
   *
   * 原来这里是 `new MediaSessionBridge()`，于是阅读页和播放页各有一个实例，
   * 却共用同一个 session tag（`legado-read-aloud`）。系统只保留一个，媒体
   * 卡片（实况窗）可能连到阅读页那个 —— 按钮点下去不回调到正在播放的那个，
   * 表现就是「按钮全都没反应」。
   */
  private aloudMedia: MediaSessionBridge = MediaSessionBridge.shared();
  /** 上一次写进锁屏卡片的章节名（只在换章时重写元数据） */
  private aloudMediaChapter: string = '';
  /* 沉浸阅读时顶栏永久隐藏，时间和电量只能靠底栏自己画（参考微信读书的底栏信息条） */
  /* ── 真分页（按官方「阅读器翻页」最佳实践：Stack 三层 + translate） ── */
  @State private pages: Pages = [];
  @State @Watch('onPageIndexChanged') private pageIndex: number = 0;
  /** 续读定位只做一次（视口就绪后触发） */
  private progressRestored: boolean = false;
  /** 翻页后的自动保存定时器（-1 = 没排期） */
  private autoSaveTimer: number = -1;
  /** 阅读时长仓库（首次 flush 时懒加载） */
  private recordRepo: ReadRecordRepository | null = null;
  /** 当前这段阅读会话的起点（毫秒，0 = 当前没有进行中的会话） */
  private sessionStartTime: number = 0;
  /** 阅读会话自动提交定时器 */
  private sessionTimer: number = -1;
  /** 换章进行中（异步取内容期间挡住后续翻页，防止一次手势连跳多章） */
  private chapterTurning: boolean = false;
  /**
   * 正文重建计数器。
   *
   * 主层 ForEach 的 key 用的是 vm.chapterIndex，但 vm 是 @State 而 chapterIndex 是它的
   * 内部字段 —— 内部字段变了不会让组件重建，ForEach 也就不会重新求值。
   * 目录跳转能刷新是撞上了 repaginate 里 pages 重新赋值，书签跳转就露馅了
   * （章号变了、正文还是上一章）。跳转后手动递增这个值强制重建。
   */
  @State private contentTick: number = 0;
  /** 节流重排的定时器句柄（-1 = 没有待执行的） */
  private repaginateTimer: number = -1;
  @State private clockText: string = '';
  @State private batteryPct: number = -1;
  private clockTimer: number = -1;
  /** 系统半模态可见性：同一个组件只能绑一个 bindSheet，用 mode 切换内容 */
  @State private sheetVisible: boolean = false;
  /** 1 = 目录，2 = 阅读设置 */
  @State private sheetMode: number = 1;

  /** 正文区可滚动内容高度 / 视口宽高（由 onAreaChange 记录，用于进度换算） */
  @State contentHeight: number = 0;
  /** 正文滚动控制器：支持「章内翻一屏」，翻到章末才进下一章 */
  private pageScroller: Scroller = new Scroller();
  /** 是否已滚到本章末尾：用 onReachEnd 事件判定，避免高度算术误差导致永远进不了下一章 */
  @State private atChapterEnd: boolean = false;
  /** 自动翻页：开关 / 间隔秒 / 间隔选择弹层 */
  @State private autoTurnOn: boolean = false;
  @State private autoTurnSeconds: number = 10;
  private autoTurnTimer: number = -1;
  /** 待确认的跳章目标（-1 = 没有待确认跳转；上游 confirm_skip_to_chapter） */
  @State private pendingJump: number = -1;

  /* ── 阅读背景图（对照上游 themeConfig 的 background_image） ── */
  /** 背景图 URI（空 = 用主题纯色） */
  @State private readerBgImage: string = '';
  /** 背景图不透明度 0~100（越大越淡，保证正文可读） */
  @State private readerBgAlpha: number = 30;
  /** 阅读时常亮（离开页面要复位） */
  private keepScreenOn: boolean = true;
  /** 沉浸模式（隐藏状态栏/导航栏）；进页面按设置恢复，离开复位 */
  private immersiveOn: boolean = false;
  /**
   * 顶部挖孔避让高度（vp）：EntryAbility 通过 avoidAreaChange 持续发布。
   * 全屏沉浸时系统不再为页面避让状态栏/挖孔，正文顶部要自己补这段距离。
   */
  @StorageProp(TOP_CUTOUT_INSET_KEY) @Watch('onCutoutInsetChange')
  private cutoutTopInsetVp: number = 0;
  /** 实际落到正文根层 top padding 的值（仅沉浸态非零，@State 驱动重渲染） */
  @State private topSafeInsetVp: number = 0;

  private onCutoutInsetChange(): void {
    if (this.immersiveOn) {
      this.topSafeInsetVp = this.cutoutTopInsetVp;
    }
  }
  @State private translating: boolean = false;
  @State private translateTip: string = '';
  @State private translateText: string = '';
  @State private translateTarget: number = TRANSLATE_TARGET_DEFAULT_INDEX;
  /** 目录弹窗的页签：0 = 目录、1 = 书签 */
  @State private tocTab: number = 0;
  /** 本书书签（按时间倒序） */
  @State private bookMarks: Bookmark[] = [];
  private translateCache: TranslateCache = new TranslateCache();
  /* ─── 护眼（整屏滤光）─── */
  @State private eyeOn: boolean = false;
  @State private eyeIntensity: number = EYE_DEFAULT_INTENSITY;
  @State private eyeAutoNight: boolean = false;
  @State private eyeSchedule: boolean = false;
  @State private eyeStart: string = '22:00';
  @State private eyeEnd: string = '07:00';
  /** 每分钟重算一次是否生效（时段边界要能实时切换） */
  private eyeTimer: number = -1;
  @State private eyeActive: boolean = false;
  /** 第四层③：跟随 App 主题档位时，App 深浅色切换要实时重算护眼（不能等下一分钟定时器） */
  @StorageProp('appDarkMode') @Watch('onAppDarkChanged') private appDarkMode: boolean = false;
  @State private refreshingChapter: boolean = false;
  /** 本地书编码切换中的标记与提示 */
  @State private charsetBusy: boolean = false;
  /** 查词（选中文字 → 词典）：面板状态 + 待查词 */
  @State private dictWord: string = '';
  @State private dictLoading: boolean = false;
  @State private dictSummary: string = '查询中…';
  @State private dictEntries: DictEntryView[] = [];
  @State private dictErrors: string[] = [];
  @State private dictCandidates: string[] = [];
  @State private dictNoDictionary: boolean = false;
  /** 选中文字的浮动提示（有选中才显示「查词」按钮） */
  @State private pickedWord: string = '';
  /**
   * 阅读器动作注册表（GAP-P0-02）。
   * 顶栏 / 更多菜单 / 长按菜单都从它取，页面只负责渲染与分发。
   */
  private actions: ReaderActionRegistry = new ReaderActionRegistry();
  /** 完整选中文本（文本选择菜单用；pickedWord 是其中的「词」） */
  @State private pickedText: string = '';
  /** 选中文本所在段落在**章内**的起始下标（-1 = 未知，如邻页层拿不到） */
  @State private pickedSegStart: number = -1;
  /** 选中文本在**段落内**的起始下标 */
  @State private pickedParaStart: number = 0;
  /** 更多菜单可见性（GAP-P0-02：注册表驱动的 BottomSheet，替代原 3 项 bindMenu） */
  @State private moreVisible: boolean = false;

  /* ── 划线/笔记（GAP-P0-03）── */
  /** 标记面板可见性 */
  @State private markingVisible: boolean = false;
  /** 编辑中的效果 */
  @State private markingEffect: string = MARK_SOLID;
  /** 编辑中的颜色 */
  @State private markingColor: number = MARKING_DEFAULT_COLOR;
  /** 编辑中的备注 */
  @State private markingNote: string = '';
  /** 编辑中的选中文本 */
  @State private markingText: string = '';
  /** 是否在编辑已有标记 */
  @State private markingEditing: boolean = false;
  /** 正在编辑的标记 id */
  @State private markingEditId: string = '';
  /** 保存中（防重复点） */
  @State private markingBusy: boolean = false;
  /** 当前章可渲染的标记区间（章内坐标） */
  @State private markingSpans: MarkingSpan[] = [];
  /** 因正文变更定位不到的标记条数 */
  @State private markingLostCount: number = 0;
  /** 标记 ViewModel（异步创建，未就绪时为 null） */
  private markingVm: MarkingViewModel | null = null;
  /** 初始化进行中的 Promise：并发点划线时复用，避免重复 create */
  private markingInitTask: Promise<void> | null = null;
  /** A2: 每本书只在首次绑定时拉取一次远端标注，换书重置 */
  private markingSynced: boolean = false;
  private markingSyncedBook: string = '';
  /** 音量键翻页：全局开关（AppPrefs），默认关闭 */
  private volumeKeyPage: boolean = false;
  /** 从阅读体检页返回后，检测设置变更时间戳 */
  private settingsAppliedAt: number = 0;
  /** 连续阅读休息提醒（开关与时长可在「阅读设置 → 阅读舒适度」调整） */
  private restTimer: number = -1;
  private readSessionSince: number = 0;
  private lastRestReminderAt: number = 0;
  private restReminderEnabled: boolean = true;
  private restReminderMinutes: number = 40;
  /** P2 阅读尺 / 字重 / 对齐（AppPrefs 持久化） */
  @State private rulerOn: boolean = false;
  @State private rulerY: number = 100;
  private rulerDragStartY: number = 0;
  @State private textWeight: number = 0;
  @State private textAlignMode: number = 0;
  /**
   * 单手模式（AppPrefs 持久化 reader.oneHand.b）：
   * 点屏幕上/下/左/右任意处翻下一页，只有中间区域弹菜单；上一页靠右滑。
   * 入口在阅读页「更多」菜单第一项。
   */
  @State private oneHandOn: boolean = false;
  /** 按键连发节流：长按音量键时每 250ms 最多翻一页 */
  private volumeKeyAt: number = 0;
  /** 注册状态：on/off 必须用同一个 callback 引用 */
  private volumeRegistered: boolean = false;
  private volumeUpCb: () => void = (): void => {};
  private volumeDownCb: () => void = (): void => {};
  /**
   * 一次性定时器统一入口：离页时全清，避免回调打在死页面上。
   * 4 处 scrollTo 原来是匿名 setTimeout，页面销毁后仍会执行。
   */
  private defer(ms: number, cb: () => void): void {
    const id: number = setTimeout((): void => {
      this.pendingTimeouts = this.pendingTimeouts.filter((x: number): boolean => x !== id);
      if (this.pageDestroyed) {
        return;
      }
      cb();
    }, ms);
    this.pendingTimeouts.push(id);
  }

  private clearDeferred(): void {
    for (const id of this.pendingTimeouts) {
      clearTimeout(id);
    }
    this.pendingTimeouts = [];
  }

  /**
   * 离页标记：异步回调（偏好读取、页面快照）返回时页面可能已销毁。
   * 两类回调都靠它 + captureGen 判活，避免写死页面 / 泄漏 PixelMap。
   */
  private pageDestroyed: boolean = false;
  /** 快照代次：每次抓图 +1，旧回调带着过期 gen 返回就 release 掉 */
  private captureGen: number = 0;
  /** 离页需清理的一次性定时器（scrollTo / 重排等） */
  private pendingTimeouts: number[] = [];
  /** 当前段的标记片段缓存：key = 段文本，避免 build 里重复切分 */
  private markingFragCache: Map<string, MarkingFragment[]> = new Map<string, MarkingFragment[]>();
  /** 启用中的字典数（0 = 不显示查词入口） */
  @State private dictRuleCount: number = 0;
  @State private charsetTip: string = '';
  /** 当前书源是否启用（禁用动作只在非本地书出现） */
  @State private sourceEnabled: boolean = true;
  @State private disablingSource: boolean = false;
  @State private refreshChapterTip: string = '';

  @State viewportWidth: number = FALLBACK_VIEWPORT_WIDTH;

  /** 当前窗口宽度（vp），用于大屏给正文限宽 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 折叠屏形态（0 非折叠 / 1 折叠 / 2 展开 / 3 悬停半折）。
   *
   * 悬停态窗口只剩上半屏高度，正文会由 onAreaChange → repaginate 自动重排，
   * 这里额外做两件事：① 半折时收起朗读条（否则它压在仅剩的正文上）；
   * ② 展开/折叠切换后页码保持（repaginate 已有 keepPage，这里只兜底一次）。
   */
  @StorageProp(BP_FOLD) @Watch('onFoldStatusChanged') foldStatus: number = 0;

  /**
   * 平板/折叠屏展开后的正文最大宽度（vp）。
   *
   * 不限宽的话 1000vp 一行约 50 字——远超阅读舒适区（中文 28–35 字）。
   * 780 − 左右边距 40 ≈ 740vp ≈ 33 字，正好落在舒适区。
   * 限宽后 `viewportWidth` 由内层 Scroll 的 onAreaChange 自动上报窄宽度，
   * 翻页/卷曲几何全部按窄视口重算，不需要改动画代码。
   */
  private readerMaxWidth(): number {
    // 与阅读体检共用同一口径（core/ReadingCheckup.readerMaxWidthFor），避免两处断点漂移
    return readerMaxWidthFor(this.winWidth);
  }
  @State viewportHeight: number = FALLBACK_VIEWPORT_HEIGHT;
  /**
   * 正文内嵌图：已取到的 PixelMap / 取图失败集合。
   * 用 @State + 整体替换引用来触发重渲染（Map/Set 内部变更不被观察）。
   */
  @State private imagePixels: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  @State private imageFailures: Set<string> = new Set<string>();
  /** 正在取图的 URL（普通字段，不需要触发渲染） */
  private imagePending: Set<string> = new Set<string>();
  /** 正文图片签名过期已自动整章刷新过的章下标（防死循环）；靠 chapterIndex 比较天然区分换章 */
  private imageRefreshRetriedChapter: number = -1;

  /**
   * 离开页面：一定要停掉自动翻页定时器。
   * 否则退回书架后定时器还在跑，会继续翻 vm 的页（并在后台反复触发渲染）。
   */
  aboutToDisappear(): void {
    // 先置位再清理：await 中的偏好读取 / 飞行中的快照回调都要靠它判活
    this.pageDestroyed = true;
    this.captureGen = this.captureGen + 1;
    this.clearDeferred();
    if (this.repaginateTimer !== -1) {
      clearTimeout(this.repaginateTimer);
      this.repaginateTimer = -1;
    }
    this.unregisterVolumeKeys();
    // 退出阅读页自动备份（机会触发，同 upstream ReadBookController.onPause）
    AutoBackupService.run(getContext(this) as common.UIAbilityContext, AutoBackupTrigger.READ_EXIT)
      .catch((raw: ESObject): void => { console.error('[ReaderPage] autoBackup err: ' + `${raw}`); });
    this.stopAloudSync();
    // 折页快照：离开阅读页必须释放（整屏 PixelMap，不 release 只能等 GC）
    this.discardSnapshot();
    // 正文图片：真正的 release 在 ReaderImageLoader.clear()（它拥有所有权）；
    // 这里换空 Map 只是丢页面对它的引用 —— 不能在这里再 release 一次，会重复释放。
    this.imagePixels = new Map<string, image.PixelMap>();
    this.imageFailures = new Set<string>();
    this.imagePending.clear();
    ReaderImageLoader.clear();
    // 离开阅读页：朗读必须停（否则会在别的页面背后继续念，用户找不到关的地方）
    if (this.aloudSession !== null) {
      this.stopReadAloud();
    }
    // 离开阅读页必须复位沉浸模式，否则其他页面会顶到状态栏底下。
    // 第四层④：隐藏的是系统条本身（不只是布局延伸），所以退出要一并恢复。
    if (this.immersiveOn) {
      this.applyWindowImmersive(false);
    }
    // 离开阅读页必须关掉常亮，否则系统会一直被这条请求占着
    if (this.keepScreenOn) {
      window.getLastWindow(getContext(this)).then((win: window.Window): void => {
        win.setWindowKeepScreenOn(false).catch((raw: ESObject): void => {
          console.error('[ReaderPage] 常亮复位失败: ' + `${raw}`);
        });
      }).catch((): void => {
        // 窗口已经没了，无需处理
      });
    }
    // 兜底：切后台被回收、或从别的入口离页时不会走 onBackPress，
    // 这里再存一次章内位置，否则这几条路径同样只记住章不记住页
    if (this.pages.length > 0) {
      this.syncProgressPos();
      this.vm.saveProgress(true).catch((raw: ESObject): void => {
        console.warn('[ReaderPage] 离页时进度保存失败: ' + `${raw}`);
      });
    }
    // 离页把最后一段阅读时长落盘（不足 10 秒的会被 flushReadSession 自己丢掉）
    this.flushReadSession();
    if (this.sessionTimer >= 0) {
      clearInterval(this.sessionTimer);
      this.sessionTimer = -1;
    }
    if (this.autoSaveTimer >= 0) {
      clearTimeout(this.autoSaveTimer);
      this.autoSaveTimer = -1;
    }
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    this.autoTurnOn = false;
    this.stopAutoTurnTimer();
    this.syncAutoTurnMirror();
    this.stopEyeTimer();
    if (this.restTimer >= 0) {
      clearInterval(this.restTimer);
      this.restTimer = -1;
    }
    this.cancelCurlAnimations();
  }

  /** 读全局「音量键翻页」开关；读不到就保持关闭，不影响阅读 */
  private async loadVolumeKeySetting(): Promise<void> {
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      // 设置页的 SWITCH 统一存到 `${key}.b`（见 SettingsListShell.setBool），
      // 这里必须读同一个键；漏掉 .b 会永远拿到默认值 0，开关看起来开了其实没生效。
      this.volumeKeyPage = (await AppPrefs.getNumber(ctx, 'setting.other.volumeKeyPage.b', 0)) === 1;
    } catch (raw) {
      this.volumeKeyPage = false;
    }
    // P1-4: await 期间可能已退页 —— 此时绝不能再注册全局按键监听
    if (this.pageDestroyed) {
      return;
    }
    if (this.volumeKeyPage) {
      this.registerVolumeKeys();
    } else {
      this.unregisterVolumeKeys();
    }
  }

  /**
   * 音量键翻页走 inputConsumer.on('keyPressed')，不走组件 onKeyEvent。
   * 原因：onKeyEvent 只有获焦组件才收到，阅读页根 Stack 常态无焦点；
   * 华为官方对「阅读场景音量键翻页」也是推荐 inputConsumer —— 它会拦截
   * 系统音量面板，按键只用于翻页。
   */
  private registerVolumeKeys(): void {
    if (this.volumeRegistered) {
      return;
    }
    try {
      const upCfg: inputConsumer.KeyPressedConfig = {
        key: KeyCode.KEYCODE_VOLUME_UP, action: 1, isRepeat: true,
      };
      const downCfg: inputConsumer.KeyPressedConfig = {
        key: KeyCode.KEYCODE_VOLUME_DOWN, action: 1, isRepeat: true,
      };
      this.volumeUpCb = (): void => {
        this.onVolumeKey(true);
      };
      this.volumeDownCb = (): void => {
        this.onVolumeKey(false);
      };
      inputConsumer.on('keyPressed', upCfg, this.volumeUpCb);
      inputConsumer.on('keyPressed', downCfg, this.volumeDownCb);
      this.volumeRegistered = true;
    } catch (raw) {
      console.warn('[ReaderPage] 音量键监听注册失败: ' + `${raw}`);
    }
  }

  private unregisterVolumeKeys(): void {
    if (!this.volumeRegistered) {
      return;
    }
    try {
      inputConsumer.off('keyPressed', this.volumeUpCb);
      inputConsumer.off('keyPressed', this.volumeDownCb);
    } catch (raw) {
      console.warn('[ReaderPage] 音量键监听注销失败: ' + `${raw}`);
    }
    this.volumeRegistered = false;
  }

  /** 节流后翻页；音量上=上一页，音量下=下一页 */
  private onVolumeKey(up: boolean): void {
    if (!this.volumeKeyPage) {
      return;
    }
    const now: number = Date.now();
    if (now - this.volumeKeyAt < 250) {
      return;
    }
    this.volumeKeyAt = now;
    if (up) {
      this.turnPageBackward();
    } else {
      this.turnPageForward();
    }
  }

  aboutToAppear(): void {
    this.pageDestroyed = false;
    this.captureGen = 0;
    this.loadVolumeKeySetting();
    this.loadReaderBg();
    this.applyKeepScreenOn();
    this.loadReaderExtras();
    this.startRestReminder();
    this.applyImmersive();
    // 沉浸阅读没有系统状态栏，底栏自己画时间/电量：进页面刷一次，之后每 30s 跟一次
    this.refreshStatusInfo();
    if (this.clockTimer < 0) {
      this.clockTimer = setInterval(() => {
        this.refreshStatusInfo();
      }, 30000);
    }
    // 真机实测：aboutToAppear 里 setTimeout(100ms) 的回调不会触发（arkui 页面
    // 首次挂载后定时器被丢），导致 boot() 永不执行、一直停在「目录为空」。
    // 直接同步启动 boot()；它内部第一个 await 之前只有 resetAll/字段赋值，
    // 真正的异步（DB/网络）都在 await 之后，不会阻塞首帧。
    this.dbgStage = 'appear';
    // 「源自定义」先默认隐藏：绝大多数书源没有 customButton，
    // 等确认当前书源声明了才放开（菜单项是打开时才 build 的，这个异步查询远早于用户点开菜单）
    this.actions.setHidden('sourceCustom', true);
    this.hasCustomButton = false;
    this.vm.isCurrentSourceCustomButton().then((has: boolean): void => {
      this.actions.setHidden('sourceCustom', !has);
      this.hasCustomButton = has; // @State：驱动菜单重建
    }).catch((): void => {
      // 查不到书源就当没有自定义按钮
    });
    // 开始记录阅读时长：进页面即起一段会话，之后每 2 分钟自动提交一次，
    // 这样长时间阅读中途被回收也只丢最后一个周期的时长
    this.startReadSession();
    if (this.sessionTimer < 0) {
      this.sessionTimer = setInterval((): void => {
        this.flushReadSession();
      }, READ_SESSION_AUTO_COMMIT_MS);
    }
    this.boot();
  }

  /** 划线列表点条目后写 AppStorage，回阅读页这里消费并跳章 */
  private async consumeMarkJump(): Promise<void> {
    const chapter: number | undefined = AppStorage.get<number>('markJumpChapter');
    if (chapter === undefined) {
      return;
    }
    AppStorage.delete('markJumpChapter');
    const pos: number = AppStorage.get<number>('markJumpPos') ?? 0;
    AppStorage.delete('markJumpPos');
    if (chapter < 0 || chapter >= this.vm.chapterCount) {
      return;
    }
    // 用现成方法一次跳章 + 章内定位（划线锚点就是章内字符偏移）
    await this.vm.jumpToChapterPos(chapter, pos);
    this.afterChapterLoaded();
  }

  onPageShow(): void {
    this.dbgStage = this.dbgStage + '|show';
    // 第四层④：每次「进入/回到阅读」都把全屏沉浸重新落到窗口。
    // 从设置页、系统下拉等路径回来时窗口各系统条状态可能被别的页面改过，
    // 只靠 aboutToAppear 恢复一次会漏掉这些路径（表现为回到阅读后状态栏又冒出来）。
    this.applyWindowImmersive(this.immersiveOn);
    // 从划线列表点条目返回：跳到对应章节与章内位置
    this.consumeMarkJump();
    // 从阅读体检页返回：设置可能有变，重新读盘并重排
    const appliedAt: number | undefined = AppStorage.get<number>('readerSettingsChangedAt');
    if (appliedAt !== undefined && appliedAt !== this.settingsAppliedAt) {
      this.settingsAppliedAt = appliedAt;
      this.vm.loadSettings().then((): void => {
        this.repaginate(true);
      }).catch((raw: ESObject): void => {
        console.warn('[ReaderPage] 体检后重载设置失败: ' + `${raw}`);
      });
      // 体检页也可能改了护眼滤光/夜间时段：重新读盘让滤光即时生效
      this.loadEyeSettings().catch((): void => {});
    }
    // 从「高亮规则 / 分组规则」等页面返回时规则可能已改，重新载入一次。
    // 失败只降级为「没有高亮」，不影响阅读（VM 内部已 try/catch）。
    if (this.bootStarted) {
      this.vm.loadHighlightRules().catch((): void => {});
    }
    // 朗读在后台播着的时候回到阅读页：显示位置要跟上朗读进度，
    // 否则会停在「上次阅读处」，和耳朵听到的对不上。
    this.syncToAloudProgress();
    this.startAloudSync();
    // 在播就保证胶囊在场。之前 show() 全项目只有一个调用点
    // （播放页 aboutToDisappear），从别的路径回来就永远不显示 ——
    // 用户看到的就是「后台在播，但胶囊不见了」。
    // 从设置页/后台回来时重新开始计算连续阅读，离开期间的时间不能算进休息提醒。
    // 先重载阅读尺 / 休息提醒偏好与背景图，保证在设置页改完后立刻生效。
    this.loadReaderBg();
    this.loadReaderExtras();
    this.resumeRestReminder();
  }

  /** 页面离开（push 设置/体检页或切后台）：暂停连续阅读计时，避免后台累计误提醒 */
  onPageHide(): void {
    this.pauseRestReminder();
    // router.pushUrl 跳子页只触发 onPageHide、不销毁本页（aboutToDisappear 不跑）。
    // 不在这里恢复系统条，子页就会继承「布局全屏 + 隐藏系统条」，
    // 表现为所有被打开的子页顶部栏顶进状态栏、压住第一行内容。
    if (this.immersiveOn) {
      this.applyWindowImmersive(false);
    }
  }

  /**
   * 把阅读页的显示位置对齐到朗读的当前进度。
   *
   * 两台定位系统唯一的公共坐标是**章内字符偏移**：
   * 朗读侧有段索引（切句产物），阅读页有 `pageSegRanges`（分页产物），
   * 两边都建在 `paragraphs.join('\n')` 这个坐标系上。
   *
   * 只在「这本书有活跃朗读会话」时才动，朗读没在播时阅读页保持用户自己翻到的位置。
   */
  private syncToAloudProgress(): void {
    const session: ReadAloudSession | null = AloudSessionHolder.get();
    if (session === null || !AloudSessionHolder.owns(this.vm.bookUrl)) {
      // 这本书没在朗读 → 解除门禁，阅读页自己说了算
      this.vm.aloudChapterIndex = -1;
      this.aloudSyncedChapter = -1;
      this.aloudSyncedOffset = -1;
      return;
    }
    const chapter: number = session.currentChapterIndex();
    const offset: number = session.currentCharOffset();
    if (chapter < 0 || offset < 0) {
      return;
    }
    // 朗读章告知 ViewModel：朗读停在别的章时，阅读页退出不许用旧位置覆盖
    this.vm.aloudChapterIndex = chapter;
    // 朗读位置没推进 → 不动界面。否则用户手动翻页会被每 2 秒拽回朗读处，
    // 变成"翻不动"。只有朗读真的往前走时才跟随。
    if (chapter === this.aloudSyncedChapter && offset === this.aloudSyncedOffset) {
      return;
    }
    this.aloudSyncedChapter = chapter;
    this.aloudSyncedOffset = offset;
    if (chapter !== this.vm.chapterIndex) {
      // 跨章：走 ViewModel 的跳章 + 既有的切章收尾（内部会重新分页并定位到 durChapterPos）
      if (this.chapterTurning) {
        return;
      }
      this.chapterTurning = true;
      this.vm.jumpToChapterPos(chapter, offset).then((jumped: boolean): void => {
        this.chapterTurning = false;
        if (jumped) {
          this.afterChapterLoaded();
        }
      }).catch((): void => {
        this.chapterTurning = false;
      });
      return;
    }
    // 同章：直接翻到包含该字符偏移的那一页
    if (this.pages.length === 0) {
      return;
    }
    const target: number = this.pageIndexForCharOffset(offset);
    if (target >= 0 && target !== this.pageIndex) {
      this.pageIndex = target;
      this.pageScroller.scrollTo({ xOffset: 0, yOffset: 0 });
    }
  }

  /**
   * 开/关"跟随朗读进度"的定时器。
   *
   * 朗读位置变化没有回调（ReadAloudListener 只有状态与错误），所以轮询。
   * 2 秒粒度对"眼睛跟上耳朵"够用，又不至于频繁打断分页。
   */
  private startAloudSync(): void {
    if (this.aloudSyncTimer >= 0) {
      return;
    }
    this.aloudSyncTimer = setInterval((): void => {
      this.syncToAloudProgress();
    }, 2000);
  }

  private stopAloudSync(): void {
    if (this.aloudSyncTimer >= 0) {
      clearInterval(this.aloudSyncTimer);
      this.aloudSyncTimer = -1;
    }
  }

  /**
   * 朗读正在播就确保胶囊在屏上（幂等：已显示时 show() 自己会返回）。
   *
   * 胶囊是「全局朗读控制器」，只要会话活跃、且用户不在播放页，它就该在。
   * 不能只在播放页退出那一刻调用 —— 那条路径失败（窗口创建异常）或被跳过，
   * 用户就彻底失去控制入口，只能回播放页。
   */

  /** 章内字符偏移 → 页索引（找不到返回 -1） */
  private pageIndexForCharOffset(offset: number): number {
    for (let i = 0; i < this.pageSegRanges.length; i++) {
      const ranges: Array<[number, number]> = this.pageSegRanges[i];
      for (let j = 0; j < ranges.length; j++) {
        const r: [number, number] = ranges[j];
        if (offset >= r[0] && offset < r[1]) {
          return i;
        }
      }
    }
    return -1;
  }

  /** 系统返回：先落盘进度再退出（返回 true 拦下这次返回，落盘完成后再 back） */
  onBackPress(): boolean {
    this.persistAndLeave();
    return true;
  }

  /* ─────────────────────────── 生命周期 ─────────────────────────── */

  /** 打开书：先读设置，再走 ViewModel 的 openBook（书信息 + 目录 + 上次章节 + 正文） */
  private async boot(): Promise<void> {
    if (this.bootStarted) {
      return;
    }
    this.bootStarted = true;
    this.dbgStage = 'boot:enter';
    this.vm.debugStage = 'boot:enter';
    this.resolveTargetPosition();
    const url: string = this.resolveBookUrl();
    if (url.length === 0) {
      this.dbgStage = 'boot:no-url';
      this.vm.debugStage = 'boot:no-url';
      return;
    }
    this.dbgStage = 'boot:url=' + url.substring(0, 36);
    this.vm.debugStage = 'boot:url';
    // 15s 兜底：openBook 若卡在某个 await（慢网络/目录抓取），不能永远停在「正在加载正文」
    const timerId: number = setTimeout((): void => {
      if (this.vm.paragraphs.length === 0 && this.vm.errorText.length === 0) {
        this.bootTimedOut = true;
      }
    }, 15000);
    const ok: boolean = await this.vm.openBook(url);
    clearTimeout(timerId);
    // 单本书的翻页动画覆盖（BookReadConfigPage 保存的 pageAnim）；未设置沿用全局
    if (ok) {
      const book = this.vm.currentBook();
      if (book !== null) {
        const anim: number = book.readConfigObj().pageAnim;
        this.pageFlipOverride = anim >= 0 ? SettingsViewModel.pageFlipFromPageAnim(anim) : -1;
      }
    }
    // 书签跳转：openBook 会按"上次阅读进度"恢复，这里再覆盖成书签指定的章与位置
    if (ok && this.targetChapterIndex >= 0) {
      const jumped: boolean = await this.vm.jumpToChapterPos(this.targetChapterIndex,
        this.targetChapterPos >= 0 ? this.targetChapterPos : 0);
      if (!jumped) {
        ToastHelper.short('书签位置已失效，已停在上次阅读处');
      }
      this.targetChapterIndex = -1;
      this.targetChapterPos = -1;
    }
    await this.loadEyeSettings();
    await this.loadDictRuleCount();
    // 正文高亮规则：VM 里一直有 loadHighlightRules()，但**从来没人调用** ——
    // highlightRules 永远是空数组，本页下面 6 处按规则切 Span 的代码全部走空分支，
    // 用户在「高亮规则」里配好的规则在阅读页根本不生效。进书时载入一次。
    await this.vm.loadHighlightRules();
    // 「打开时自动翻译」：外文正文自动在后台翻译，结果缓存到翻译面板，用户打开即可看
    if (ok && TranslationSettings.autoTranslate() && this.vm.paragraphs.length > 0) {
      const src: string = paragraphsToSource(this.vm.paragraphs);
      const lang: string = detectLanguage(src);
      const cfgLang: string = TranslationSettings.targetLang();
      const tgt: string = cfgLang.length > 0 ? cfgLang : LANG_ZH;
      if (!isSameLanguage(lang, tgt)) {
        this.translateTarget = Math.max(0, targetIndexOfCode(tgt));
        void this.translateChapter();
      }
    }
    // 段评气泡：书源配置 ruleReview 时按段抓评论数（异步、失败静默），供 paragraphView 渲染
    if (ok && this.vm.bookOrigin.length > 0) {
      clearAllReviews();
      void DbProvider.awaitStore().then((store: relationalStore.RdbStore): Promise<BookSource | null> => {
        return new BookSourceRepository(store).getSource(this.vm.bookOrigin);
      }).then((src: BookSource | null): Promise<number> => {
        // 「源自定义」菜单项只在书源声明 customButton 时出现（其他源整项不显示）
        this.actions.setHidden('sourceCustom', src === null || !src.customButton);
        this.hasCustomButton = src !== null && src.customButton;
        if (!hasReviewRule(src)) {
          return Promise.resolve(0);
        }
        return fetchReviewCounts(src, this.vm.paragraphs, this.vm.chapterUrlAt(this.vm.chapterIndex));
      }).then((n: number): void => {
        if (n > 0) {
          this.contentTick += 1; // 触发段落重建，让气泡显示出来
        }
      }).catch((): void => {
        // 段评抓取失败不影响阅读
      });
    }
    this.statusText = this.vm.errorText;
    this.dbgStage = 'open:' + (ok ? 'ok' : 'fail') + ' ch=' + this.vm.chapterCount
      + ' p=' + this.vm.paragraphs.length + ' err=' + this.vm.errorText.substring(0, 30);
  }

  /** 读路由参数里的定位目标（书签跳转：chapterIndex + chapterPos） */
  private resolveTargetPosition(): void {
    const params = router.getParams();
    if (params === undefined || params === null) {
      return;
    }
    const record = params as Record<string, ESObject>;
    const idx: ESObject = record['chapterIndex'];
    if (typeof idx === 'number') {
      this.targetChapterIndex = Math.round(idx as number);
    }
    const pos: ESObject = record['chapterPos'];
    if (typeof pos === 'number') {
      this.targetChapterPos = Math.round(pos as number);
    }
  }

  /** 书地址来源：预留字段优先，其次路由参数 */
  private resolveBookUrl(): string {
    if (this.bookUrl.length > 0) {
      return this.bookUrl;
    }
    const params = router.getParams();
    if (params === undefined || params === null) {
      return '';
    }
    const record = params as Record<string, ESObject>;
    const value: ESObject = record['bookUrl'];
    if (typeof value === 'string') {
      return value as string;
    }
    return '';
  }

  /**
   * 把当前页位置同步进 vm.durChapterPos。
   *
   * vm.durChapterPos 只有滚动模式会按比例更新，翻页模式下页翻过去了它也停在旧值。
   * 退出时 saveProgress 存的就是这个字段 —— 所以重进书只能回到章首，章内进度全丢。
   * 任何要落盘的路径都得先调这个。
   */
  private syncProgressPos(): void {
    if (this.pages.length === 0) {
      return;
    }
    this.vm.durChapterPos = this.currentPageCharPos();
  }

  /* ═════════════════ 阅读时长统计 ═════════════════ */

  /**
   * 开始一段阅读会话。
   *
   * 上游 ReadBook.initReadTime / upReadTime 的口径：会话是一段 [startTime, endTime]
   * 区间，落盘后把起点推到 endTime 接着记下一段，而不是整场阅读一记到底 ——
   * 这样中途退出、被系统回收都不会把时长算重。
   */
  private startReadSession(): void {
    if (this.sessionStartTime <= 0) {
      this.sessionStartTime = Date.now();
    }
  }

  private async ensureRecordRepo(): Promise<ReadRecordRepository | null> {
    if (this.recordRepo !== null) {
      return this.recordRepo;
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      this.recordRepo = new ReadRecordRepository(store);
      return this.recordRepo;
    } catch (raw) {
      console.warn('[READTIME] 拿不到数据库: ' + `${raw}`);
      return null;
    }
  }

  /**
   * 把当前这段会话落盘，并把起点推到此刻。
   *
   * 不足 10 秒的停留直接丢弃（上游 MIN_READ_DURATION），否则翻一下就退的
   * 碎片停留会把首页「今日阅读时长」灌成虚高。
   */
  private async flushReadSession(): Promise<void> {
    const start: number = this.sessionStartTime;
    if (start <= 0) {
      return;
    }
    const end: number = Date.now();
    const duration: number = end - start;
    if (duration < MIN_READ_SESSION_MS) {
      // 不满一段就先攒着，起点不动，等下次连上一起算
      rlog('[READTIME] 会话过短，跳过 duration=' + duration);
      return;
    }
    // 先推进起点，避免保存失败导致同一段被重复累加
    this.sessionStartTime = end;
    const repo: ReadRecordRepository | null = await this.ensureRecordRepo();
    if (repo === null) {
      return;
    }
    const session: ReadRecordSession = new ReadRecordSession();
    // 单设备场景设备标识留空，与上游 initReadTime 一致（deviceId = ""）
    session.deviceId = '';
    session.bookName = this.vm.bookName;
    session.bookAuthor = this.vm.bookAuthor;
    session.bookUrl = this.vm.bookUrl;
    session.startTime = start;
    session.endTime = end;
    // 字段名是 words，但上游存的是「结束时所在章节序号」，不是字数
    session.words = this.vm.chapterIndex;
    try {
      const saved: boolean = await repo.saveSession(session);
      rlog('[READTIME] 落盘 duration=' + duration + 'ms saved=' + saved
        + ' ch=' + this.vm.chapterIndex + ' book=' + this.vm.bookName);
    } catch (raw) {
      console.warn('[READTIME] 保存失败: ' + `${raw}`);
    }
  }

  /**
   * 翻页后排一次自动保存。
   *
   * 只在退出时保存的话，读到一半被系统回收 / 强杀进程，这一段进度就丢了。
   * 这里做防抖：连续翻页时不断重置定时器，停手 2 秒才真正写库，
   * 避免每翻一页都打一次 DB。写库本身的节流由 saveProgress 管。
   */
  private scheduleAutoSave(): void {
    if (this.autoSaveTimer >= 0) {
      clearTimeout(this.autoSaveTimer);
    }
    this.autoSaveTimer = setTimeout((): void => {
      this.autoSaveTimer = -1;
      if (this.pages.length === 0) {
        rlog('[AUTOSAVE] skip pages=0');
        return;
      }
      this.syncProgressPos();
      rlog('[AUTOSAVE] fire ch=' + this.vm.chapterIndex + ' pos=' + this.vm.durChapterPos
        + ' page=' + this.pageIndex);
      this.vm.saveProgress(false).catch((raw: ESObject): void => {
        console.warn('[ReaderPage] 自动保存进度失败: ' + `${raw}`);
      });
      // 跨设备续读：进度随本地一起写进同步落地缓存（必写分布式 KV，可选远端同步）
      const remoteSnapshot: BookProgress = BookProgress.of(
        this.vm.bookName, this.vm.bookAuthor, this.vm.chapterIndex,
        this.vm.durChapterPos, Date.now(), this.vm.chapterTitle);
      pushProgress(getContext(this) as common.Context, remoteSnapshot).catch((): void => {});
      // 服务卡片数据源：与跨设备快照同一时机写入，卡片进程从同 bundle 的 Preferences 读
      this.syncWidgetSnapshot();
      // A2: 划线/笔记随进度一起推送到另一台设备（自动保存已有防抖，不会每次翻页都写）
      if (this.markingVm !== null) {
        this.markingVm.pushAnnotations(getContext(this) as common.Context).catch((): void => {});
      }
    }, AUTO_SAVE_DEBOUNCE_MS);
  }

  /** 写「继续阅读」卡片快照并主动推送；失败静默，绝不影响翻页 */
  private syncWidgetSnapshot(): void {
    // 统一走 WidgetSnapshot 公共入口（文字/漫画/音频/视频共用），进度文案按文字书口径
    WidgetSnapshot.syncFromReader(getContext(this) as common.Context,
      this.vm.bookName, this.vm.chapterTitle,
      '第 ' + (this.vm.chapterIndex + 1) + ' 章 · ' + Math.round(this.turnProgress * 100) + '%',
      this.vm.bookUrl);
  }

  /**
   * 退出前保存进度。
   *
   * 顺序不能反：原来先 router.back() 再异步 saveProgress，页面一销毁，
   * 那个 await 链就被掐断，进度根本没写进库 —— 表现就是「只记住章、记不住章内位置」。
   * 现在先等保存落盘（DB 写是毫秒级），再返回。
   */
  private async persistAndLeave(): Promise<void> {
    this.syncProgressPos();
    try {
      await this.vm.saveProgress(true);
    } catch (raw) {
      console.warn('[ReaderPage] 返回时进度保存失败: ' + `${raw}`);
    }
    // 阅读时长也要在离页前落盘，否则返回键这一趟的时长就丢了
    try {
      await this.flushReadSession();
    } catch (raw) {
      console.warn('[ReaderPage] 返回时阅读时长保存失败: ' + `${raw}`);
    }
    router.back();
  }

  /** 重试（正文拉取失败时 LoadingView 的按钮） */
  private async retryLoad(): Promise<void> {
    this.statusText = '';
    await this.vm.reloadChapter();
    this.statusText = this.vm.errorText;
  }

  /* ─────────────────────────── 交互 ─────────────────────────── */

  /**
   * 正文区点击：左侧上一章 / 中间显隐菜单 / 右侧下一章（分区判定在 VM 里）。
   *
   * 顶栏已改用系统 Navigation 组件：命中测试交给框架，不再保留「按钮上报矩形 + 根节点
   * 手动分发」的老路（那条路会误吞正文点击，且顶栏按钮早已不依赖它）。
   */
  private handleContentTap(x: number, width: number, y: number = -1): void {
    // 拖拽中/刚拖完：忽略这次由手势补发的点击
    if (this.turnDir !== 0 || Date.now() - this.lastDragEndAt < 350) {
      return;
    }
    // 长按选字松手后系统会补发一次点击：若不抑制，会切出普通菜单，和划线菜单一起弹。
    // 这里把「刚选完文字」的点击吞掉；清掉选区让下次点击恢复正常。
    if (this.lastTextSelectAt > 0 && Date.now() - this.lastTextSelectAt < 600) {
      // 只吞掉这次点击并清时间戳；pickedText 必须保留，否则划线菜单会被一起关掉
      this.lastTextSelectAt = 0;
      return;
    }
    // 同一次点按会被 onClick 与 TapGesture 各派发一次（真机实测两条日志时间戳相同），
    // 不去重的话「呼出菜单」会被立刻再关掉 —— 表现为点中央毫无反应。
    const now: number = Date.now();
    if (now - this.lastContentTapAt < 120) {
      return;
    }
    this.lastContentTapAt = now;
    const safeWidth: number = width > 0 ? width : FALLBACK_VIEWPORT_WIDTH;
    // 单手模式：上/下/左/右都翻下一页，只有中间区域弹菜单；关闭时保持原左/中/右三分区
    let zone: TapZone;
    if (this.oneHandOn) {
      const safeHeight: number = this.viewportHeight > 0 ? this.viewportHeight : FALLBACK_VIEWPORT_HEIGHT;
      const yRatio: number = y >= 0 ? y / safeHeight : -1;
      zone = this.vm.tapZoneForOneHand(x / safeWidth, yRatio);
    } else {
      zone = this.vm.tapZoneOf(x / safeWidth);
    }
    rlog('[TURN] tap zone=' + zone + ' off=' + Math.round(this.currentOffsetY()) +
      ' vh=' + Math.round(this.viewportHeight) + ' mode=' + this.effectivePageFlip() +
      ' content=' + Math.round(this.contentHeight));
    if (zone === TapZone.MENU) {
      this.getUIContext().animateTo({
        // 菜单显隐是离散状态切换，交给弹簧让依赖 menuVisible 的浮条位移自然回弹。
        // if(menuVisible) 新建的组件不参与动画，但 barY/fabY 这些一直挂载的
        // 位置计算会随 State 变化被 animateTo 采样，真机手感有可见差异。
        curve: motionSpring(),
      }, (): void => {
        this.menuVisible = !this.menuVisible;
        // 打开普通菜单时清掉残留选区：保证一次只显示一个菜单
        if (this.menuVisible && this.pickedText.length > 0) {
          this.clearPickedText();
        }
      });
      return;
    }
    if (zone === TapZone.PREV) {
      if (this.startTurn(false)) {
        return;
      }
      this.turnPageBackward();
      return;
    }
    // 到章末先换章，再翻页（否则会翻到不存在的页上）
    if (this.atChapterEnd) {
      this.atChapterEnd = false;
      this.goNext();
      return;
    }
    if (this.startTurn(true)) {
      return;
    }
    this.turnPageForward();
  }

  /* ══════════ 翻页动画（对齐上游 ReaderPageTransition / PageAnim） ══════════ */

  /** 翻页方式：0 覆盖 / 1 滑动 / 2 无动画 / 3 滚动（滚动走连续滚动，不翻转） */
  @StorageLink('readerPageFlipMode') pageFlip: number = PageFlipMode.COVER;
  /** 单本书 ReadConfig.pageAnim 覆盖值（-1 = 沿用全局） */
  private pageFlipOverride: number = -1;
  /** 当前生效的翻页方式：单本覆盖优先，其次全局设置 */
  private effectivePageFlip(): number {
    return this.pageFlipOverride >= 0 ? this.pageFlipOverride : this.pageFlip;
  }
  /** 翻转方向：+1 下一页 / -1 上一页 / 0 未翻转 */
  @State turnDir: number = 0;
  /** 翻转进度 0..1 */
  @State turnProgress: number = 0;
  /** 邻页的滚动偏移（下一页 / 上一页） */
  @State turnToOffset: number = 0;
  private neighborScroller: Scroller = new Scroller();
  /** 拖拽起始 offset（手势累计位移以按下点为基准） */
  private dragStartOffset: number = 0;
  /**
   * 上一次拖拽结束的时间戳。
   * 真机实测：横向滑动手势结束后系统还会补发一次 onClick，
   * 若不过滤，会出现「往右滑（想看上一页）却又被点击逻辑推去下一页」。
   */
  private lastDragEndAt: number = 0;
  /** 上一次内容点按的时间戳（去重用，见 handleContentTap） */
  private lastContentTapAt: number = 0;
  /** 最近一次文本选择（长按选字）的时间戳：用于抑制松手后补发的点击，避免两个菜单一起弹 */
  private lastTextSelectAt: number = 0;

  /* ── 仿真（卷曲）翻页状态 ── */
  /** 折页层是否激活 */
  @State curlActive: boolean = false;
  /** 触点（vp） */
  @State curlTouchX: number = 0;
  @State curlTouchY: number = 0;
  /** 锁定的页角 */
  @State curlCornerX: number = 0;
  @State curlCornerY: number = 0;
  /** 快照版本（变化 → 折页层重绘） */
  @State curlSnapshotRev: number = 0;
  /** 当前页快照（仿真贴图；不参与 diff，故不放 @State） */
  private curlSnapshot: image.PixelMap | null = null;
  /** 本次折页方向 */
  private curlForward: boolean = true;
  /** 手势起点（页内绝对坐标） */
  private curlStartX: number = 0;
  private curlStartY: number = 0;
  /**
   * P2 修复：扫页动画/延时收尾的定时器句柄。
   * 原来是局部变量，离页/换章时取消不了，残余帧仍改 curlTouchX/Y 并 commitTurn。
   */
  private curlSweepTimer: number = -1;
  private curlSettleTimer: number = -1;

  /**
   * 收尾目标跨度 = |settledTouch(committed) − corner|。
   * 起手时算一次，传给折页层做进度/淡出的归一化基准 ——
   * 折到终点时它正好归零，和 commitTurn 衔接得上。
   */
  @State curlMaxSpan: number = 0;

  /** 是否走仿真（卷曲）翻页 */
  private isCurlMode(): boolean {
    return this.effectivePageFlip() === PageFlipMode.SIMULATION
      || this.effectivePageFlip() === PageFlipMode.SIMULATION2
      || this.effectivePageFlip() === PageFlipMode.IOS_CURL
      || this.effectivePageFlip() === PageFlipMode.GOOGLE_CURL;
  }

  /**
   * 卷曲档的锁定页角 y：
   *   · 仿真 = 跟触点上下半屏（上游 SimulationPageDelegate）；
   *   · iOS 卷曲 = 固定顶角（从下往上卷，Apple Books 观感）；
   *   · 谷歌卷曲 = 固定底角（从上往下卷，Play Books 观感）。
   * 三种共用同一套折页几何，差别只在页角与卷起方向 —— 与上游把三档拆成
   * 三个 renderer 但共用 PageCurlGeometry 的做法同构。
   */
  /**
   * 收尾目标跨度：折页层拿它归一化进度与淡出（终点处 fade 恰好归零）。
   * 终点是扫过整页的左上远处（−w,−h），不是对角线镜像点 —— 后者折起区才半页。
   */
  private curlSettleTargetY(): number {
    const h: number = this.viewportHeight;
    if (h <= 0) {
      return 1;
    }
    // 起手越靠下，扫出终点略往下；仍紧贴顶边（>0），不会触发 calculate 的 y 夹取。
    const ratio: number = Math.min(Math.max(this.curlStartY / h, 0), 1);
    return Math.max(1, h * (0.06 + 0.12 * ratio));
  }

  private computeCurlMaxSpan(forward: boolean, capturedY: number = this.curlStartY): number {
    const targetX: number = forward
      ? -this.viewportWidth
      : this.viewportWidth * 2;
    const targetY: number = this.curlSettleTargetY();
    const cornerX: number = forward ? this.viewportWidth : 0;
    const cornerY: number = this.curlCornerYFor(forward, capturedY);
    const span: number = Math.hypot(targetX - cornerX, targetY - cornerY);
    return span > 1 ? span : Math.hypot(this.viewportWidth, this.viewportHeight);
  }

  private curlCornerYFor(forward: boolean, capturedY: number): number {
    // 顶角和底角原来写反了：注释写「iOS 卷曲固定底角、谷歌卷曲固定顶角」，
    // 代码却是 iOS→0（顶角）、谷歌→viewportHeight（底角）。选 iOS 卷曲时
    // 折角从右上角掀起来，观感完全不对。
    if (this.effectivePageFlip() === PageFlipMode.IOS_CURL) {
      return this.viewportHeight;
    }
    if (this.effectivePageFlip() === PageFlipMode.GOOGLE_CURL) {
      // 原来这里返回 0（顶角）→ 回翻时折角落在 (0,0) 左上角，
      // 整页贴图被挤到左上角一小块。真书是从底角往上掀，统一回到底部。
      return this.viewportHeight;
    }
    if (this.effectivePageFlip() === PageFlipMode.SIMULATION2) {
      // 原项目 ReaderCurlTouchPolicy.cornerY 的分区口径：
      // 前翻按起手 y 选顶角/底角，回翻固定底角。
      return PageCurlGeometry.cornerYSectioned(
        forward, capturedY, this.viewportHeight);
    }
    return PageCurlGeometry.cornerY(forward, capturedY, this.viewportHeight);
  }

  /**
   * 释放当前页快照。
   *
   * PixelMap 是**原生内存**：一屏 RGBA 在 1080×2340 上约 10MB、1260×2840 上约 14MB。
   * 只把字段置 null 不算回收，要等 GC finalizer，大对象滞后明显。
   * 而翻页是最高频操作 —— 长章连续翻页时这些「已无用但未释放」的整屏图会迅速堆积
   * （翻 50 页就是 500MB 级）。所以每次丢弃都要显式 release()。
   *
   * AppStorage 那份引用（折页层通过 @StorageLink 拿）也要一起清掉。
   */
  private discardSnapshot(): void {
    if (this.curlSnapshot !== null) {
      this.curlSnapshot.release().catch((): void => {
      });
      this.curlSnapshot = null;
    }
    AppStorage.setOrCreate('readerCurlSnapshot', null);
  }

  /** 抓当前页快照：折页层拿它做贴图（失败就退化成无特效，不阻断翻页） */
  private capturePageSnapshot(): void {
    // P1-3: 代次 + 判活，避免离页后飞行中的回调把 PixelMap 写回死页面
    const gen: number = this.captureGen + 1;
    this.captureGen = gen;
    componentSnapshot.get('readerPageSurface')
      .then((pm: image.PixelMap): void => {
        if (this.pageDestroyed || gen !== this.captureGen) {
          pm.release().catch((): void => {});
          return;
        }
        this.curlSnapshot = pm;
        // 折页层通过 @StorageLink 拿这张图（普通成员传不过去，见 PageCurlOverlay 注释）
        AppStorage.setOrCreate('readerCurlSnapshot', pm);
        this.curlSnapshotRev = this.curlSnapshotRev + 1;
        rlog('[CURL] snapshot ok rev=' + this.curlSnapshotRev);
      })
      .catch((raw: ESObject): void => {
        console.warn('[TURN] snapshot failed: ' + `${raw}`);
        this.curlActive = false;
      });
  }

  /** 开始折页：锁角 + 置触点 + 拿快照 */
  private beginCurl(forward: boolean, startX: number, startY: number): void {
    this.curlForward = forward;
    this.curlCornerX = forward ? this.viewportWidth : 0;
    this.curlCornerY = this.curlCornerYFor(forward, startY);
    this.curlMaxSpan = this.computeCurlMaxSpan(forward, startY);
    this.curlTouchX = startX;
    this.curlTouchY = startY;
    this.curlActive = true;
    if (this.curlSnapshot === null) {
      this.capturePageSnapshot();
    } else {
      this.curlSnapshotRev = this.curlSnapshotRev + 1;
    }
  }

  /** 拖拽中：触点跟手（夹在页内，避免贝塞尔塌陷） */
  private updateCurl(x: number, y: number): void {
    this.curlTouchX = PageCurlGeometry.dragX(this.curlForward, x, this.viewportWidth);
    this.curlTouchY = this.effectivePageFlip() === PageFlipMode.SIMULATION2
      ? PageCurlGeometry.dragYSectioned(
        this.curlForward, this.curlStartY, y, this.viewportHeight)
      : y;
    this.curlSnapshotRev = this.curlSnapshotRev + 1;
  }

  /** 收尾：commit ? 折缝扫过整页直到当前页消失 : 折回原位 */
  private settleCurl(commit: boolean): void {
    if (commit) {
      // 华为阅读式收尾：触点从当前位置继续扫到左上远处，折起区由「右下角一块」
      // 逐渐扩大到盖满整页 —— 观感就是一条斜带从右往左扫过、整页翻走消失。
      // 关键：终点必须越过左上角（−w,−h），只走到对角线镜像点的话折起区才半页。
      // 终点：x 出到页外（左侧），y 停在顶边附近 —— 触点一旦 x<0，几何的
      // start1 反解修正就不再生效，折起区直接铺满整页（实测 (-w,0.1) 覆盖四角）。
      // y 不送负值：calculate 会把 y 夹到 [0.1,h-0.1]，送负值只会被夹，没意义。
      const targetX: number = this.curlForward
        ? -this.viewportWidth
        : this.viewportWidth * 2;
      const targetY: number = this.curlSettleTargetY();
      const startX: number = this.curlTouchX;
      const startY: number = this.curlTouchY;
      const travel: number = Math.hypot(targetX - startX, targetY - startY);
      const span: number = Math.hypot(this.viewportWidth, this.viewportHeight);
      const duration: number = Math.max(
        PageCurlGeometry.settleDurationForTravel(travel, span), 1);
      rlog('[TURN] curl settle commit sweep from=' + Math.round(startX) +
        ',' + Math.round(startY) + ' to=' + Math.round(targetX) + ',' + targetY +
        ' travel=' + Math.round(travel) + ' dur=' + duration);
      // 用逐帧定时器驱动，而不是 animateTo —— animateTo 的曲线插值在触点跨越
      // 页内→页外时会被几何反解拉回，视觉上「翻到一半停住」。直线扫过更可靠。
      const steps: number = Math.max(6, Math.min(20, Math.floor(duration / 24)));
      const stepX: number = (targetX - startX) / steps;
      const stepY: number = (targetY - startY) / steps;
      let frame: number = 0;
      this.cancelCurlAnimations();
      this.curlSweepTimer = setInterval((): void => {
        frame = frame + 1;
        if (frame >= steps) {
          clearInterval(this.curlSweepTimer);
          this.curlSweepTimer = -1;
          this.curlTouchX = targetX;
          this.curlTouchY = targetY;
          this.curlSnapshotRev = this.curlSnapshotRev + 1;
          this.curlActive = false;
          this.commitTurn();
          return;
        }
        this.curlTouchX = startX + stepX * frame;
        this.curlTouchY = startY + stepY * frame;
        this.curlSnapshotRev = this.curlSnapshotRev + 1;
      }, Math.max(16, Math.floor(duration / steps)));
      return;
    }

    // 取消：触点退回页角本身，折页自然收没
    const target: CurlPoint = PageCurlGeometry.settledTouch(
      this.curlForward, false, this.viewportWidth, this.viewportHeight);
    const travel: number =
      Math.hypot(target.x - this.curlTouchX, target.y - this.curlTouchY);
    const span: number = Math.hypot(this.viewportWidth, this.viewportHeight);
    const duration: number = Math.max(
      PageCurlGeometry.settleDurationForTravel(travel, span), 1);
    this.getUIContext().animateTo({
      duration: duration,
      curve: Curve.FastOutSlowIn,
      onFinish: (): void => {
        this.curlActive = false;
        this.turnDir = 0;
        this.turnProgress = 0;
      }
    }, () => {
      this.curlTouchX = target.x;
      this.curlTouchY = target.y;
    });
  }

  /**
   * 当前「滚动位置」== 页号 × 视口高。
   * 真分页之后不再有真实的 Scroll 偏移，但保留这个语义能让
   * 章末判定（isChapterEndTarget）、进度百分比等一整套现有逻辑原样工作。
   */
  private currentOffsetY(): number {
    return this.pageOffsetOf(this.pageIndex);
  }

  /** 跳到指定虚拟偏移对应的页（内部把 offset 折算成页号） */
  private gotoPageOffset(offset: number): void {
    const total: number = this.totalPages();
    const idx: number = this.viewportHeight > 0 ? Math.round(offset / this.viewportHeight) : 0;
    this.pageIndex = Math.max(0, Math.min(total - 1, idx));
    // 手动翻页（点击前进/后退、滑动、卷曲收尾都汇聚到这里）：
    // 朗读要立刻切到新页首行，而不是继续念上一页剩下的内容
    this.syncAloudToCurrentPage();
  }

  /** 当前页位移：覆盖 = 整页左移；滑动 = 与邻页同步平移 */
  private currentTranslationX(): number {
    if (this.turnDir === 0) {
      return 0;
    }
    const w: number = this.viewportWidth;
    const p: number = this.turnProgress;
    if (this.effectivePageFlip() === PageFlipMode.COVER) {
      // 覆盖：当前页整页移走，露出下层那一页（前进往左、回翻往右）
      return this.turnDir > 0 ? -w * p : w * p;
    }
    if (this.effectivePageFlip() === PageFlipMode.SLIDE) {
      return this.turnDir > 0 ? -w * p : w * p;
    }
    // 视差：上层走得快、下层走得慢，两层错开才是视差
    if (this.effectivePageFlip() === PageFlipMode.PARALLAX) {
      return this.turnDir > 0 ? -w * p : w * p;
    }
    return 0;
  }

  /** 邻页位移：覆盖 = 静止 / 从左侧滑入；滑动 = 从另一侧跟进 */
  private neighborTranslationX(): number {
    if (this.turnDir === 0) {
      return 0;
    }
    const w: number = this.viewportWidth;
    const p: number = this.turnProgress;
    if (this.effectivePageFlip() === PageFlipMode.COVER) {
      // 覆盖：下层页原地不动，等当前页移开
      return 0;
    }
    if (this.effectivePageFlip() === PageFlipMode.SLIDE) {
      return this.turnDir > 0 ? w * (1 - p) : -w * (1 - p);
    }
    // 视差：两层同向走，下层只走 22%（上游 ReaderParallaxPolicy.movementFraction）。
    // 之前写成 `w * (1 - p) * 0.22`，那是「从另一侧滑入」，属于滑动档的做法，
    // 视差要的是两页朝同一方向、一快一慢地错开。
    if (this.effectivePageFlip() === PageFlipMode.PARALLAX) {
      return this.turnDir > 0 ? -w * p * 0.22 : w * p * 0.22;
    }
    return 0;
  }

  /** 当前页透明度：无动画档直接让位，淡入淡出档与邻页反向同步淡出 */
  private currentOpacity(): number {
    if (this.turnDir === 0) {
      return 1;
    }
    if (this.effectivePageFlip() === PageFlipMode.NONE) {
      return 0;
    }
    if (this.effectivePageFlip() === PageFlipMode.FADE) {
      // 原来只让邻页淡入、当前页不动，等于「叠一层再硬切」，不是淡入淡出
      return 1 - this.turnProgress;
    }
    return 1;
  }

  /** 邻页透明度：淡入淡出档用（上游 FADE 的 next.alpha = progress） */
  private neighborOpacity(): number {
    if (this.effectivePageFlip() === PageFlipMode.FADE) {
      return this.turnProgress;
    }
    return 1;
  }

  /** 动画时长按剩余距离比例（上游 settleDurationMillis 的简化） */
  private turnDuration(remaining: number): number {
    const page: number = this.viewportWidth;
    if (page <= 0) {
      return 240;
    }
    const ratio: number = Math.min(1, remaining / page);
    return Math.max(120, Math.round(320 * ratio));
  }

  /**
   * 水平翻页：返回 true 表示已接管，调用方不要再走滚动路径。
   * 语义对齐上游 ReaderPageTransitionPolicy.release：进度 ≥ 0.35 或速度 ≥ 900 才提交。
   */
  /** P2：取消未完成的翻页动画定时器（离页/换章/手动翻页时调用） */
  private cancelCurlAnimations(): void {
    const hadSweep: boolean = this.curlSweepTimer >= 0;
    if (hadSweep) {
      clearInterval(this.curlSweepTimer);
      this.curlSweepTimer = -1;
    }
    if (this.curlSettleTimer >= 0) {
      clearTimeout(this.curlSettleTimer);
      this.curlSettleTimer = -1;
    }
    // 扫页被中途打断时收尾状态要复位，否则折页层停在中途那帧
    if (hadSweep) {
      this.curlActive = false;
      this.curlSnapshotRev = this.curlSnapshotRev + 1;
    }
  }

  private startTurn(forward: boolean): boolean {
    if (this.effectivePageFlip() === PageFlipMode.SCROLL || this.turnDir !== 0) {
      return false;
    }
    const from: number = this.currentOffsetY();
    const target: number = forward ? from + this.viewportHeight : Math.max(0, from - this.viewportHeight);
    if (forward && target <= from) {
      return false;
    }
    if (!forward && target >= from) {
      return false;
    }
    if (forward && this.isChapterEndTarget(target)) {
      // 章末不做章内动画，交给上层去 goNext（handleContentTap / onAutoTurnTick）
      return false;
    }
    rlog('[TURN] start forward=' + forward + ' from=' + Math.round(from) +
      ' target=' + Math.round(target) + ' dur=' + this.turnDuration(this.viewportWidth));
    // 卷曲族：先把快照抓下来（此时邻页还没显示，快照才是「干净」的当前页），
    // 再置 turnDir 让邻页出现在底下，最后收尾折出去
    if (this.isCurlMode()) {
      this.discardSnapshot();
      this.capturePageSnapshot();
      this.turnToOffset = target;
      this.turnProgress = 1;
      const startX: number = PageCurlGeometry.programmaticX(forward, this.viewportWidth);
      const startY: number = this.effectivePageFlip() === PageFlipMode.IOS_CURL ? this.viewportHeight
        : (this.effectivePageFlip() === PageFlipMode.GOOGLE_CURL ? 0
          : (this.effectivePageFlip() === PageFlipMode.SIMULATION2
            ? PageCurlGeometry.programmaticYSectioned(
              true, this.viewportHeight / 2, this.viewportHeight)
            : PageCurlGeometry.cornerY(true, this.viewportHeight / 2, this.viewportHeight)));
      this.curlForward = forward;
      this.curlStartX = startX;
      this.curlStartY = startY;
      this.curlCornerX = forward ? this.viewportWidth : 0;
      this.curlCornerY = this.curlCornerYFor(forward, startY);
      this.curlMaxSpan = this.computeCurlMaxSpan(forward, startY);
      this.curlTouchX = startX;
      this.curlTouchY = startY;
      this.curlActive = true;
      this.turnDir = forward ? 1 : -1;
      this.cancelCurlAnimations();
      this.curlSettleTimer = setTimeout((): void => {
        this.curlSettleTimer = -1;
        this.settleCurl(true);
      }, 24);
      return true;
    }
    this.turnDir = forward ? 1 : -1;
    this.turnToOffset = target;
    this.turnProgress = 0;
    const duration: number = this.effectivePageFlip() === PageFlipMode.NONE ? 0 : this.turnDuration(this.viewportWidth);
    this.getUIContext().animateTo({
      duration: duration,
      curve: Curve.FastOutSlowIn,
      onFinish: (): void => {
        this.commitTurn();
      }
    }, () => {
      this.turnProgress = 1;
    });
    return true;
  }

  /** 收尾：真实内容挪到目标页，再复位过渡状态（顺序不能反，否则会闪回） */
  /**
   * 目标滚动位置是否已经越过本章末尾。
   * 不能只靠 Scroll.onReachEnd：翻页动画里 scrollTo 到末尾时它不一定回调，
   * 而且 commitTurn 会把 atChapterEnd 清零，章末就永远换不了章。
   */
  /**
   * target 折算出的页号是否已经到本章最后一页。
   *
   * 不能再用 contentHeight 比对：contentHeight 是渲染后回填的，
   * 换章瞬间它还停在上一章的值，判定会把中途任意一页都当成章末。
   */
  private isChapterEndTarget(target: number): boolean {
    if (this.pages.length === 0 || this.viewportHeight <= 0) {
      return false;
    }
    const idx: number = Math.round(target / this.viewportHeight);
    return idx >= this.pages.length - 1;
  }

  private commitTurn(): void {
    const target: number = this.turnToOffset;
    const forward: boolean = this.turnDir > 0;
    rlog('[TURN] commit -> ' + Math.round(target));
    this.turnProgress = 0;
    this.turnDir = 0;
    this.gotoPageOffset(target);
    // 每页都是独立内容，翻到新页要从顶部看起。
    // 立即调 scrollTo 作用在旧内容上（此时新页还没重建），实测不生效，
    // 于是新页首行会停在上一页的滚动位置 —— 看起来就是顶部空一大块。
    // 等一帧让新页挂上去再归零。
    try {
      this.pageScroller.scrollTo({ xOffset: 0, yOffset: 0 });
    } catch (e) {
    }
    this.defer(16, (): void => {
      try {
        this.pageScroller.scrollTo({ xOffset: 0, yOffset: 0 });
      } catch (e) {
      }
    });
    this.atChapterEnd = false;
    // 翻页后按防抖排一次自动保存：读到一半被强杀也不丢这一段的进度
    this.scheduleAutoSave();
    // 滑动翻页到章末：必须主动换章（原来只清零 atChapterEnd，滑动永远不跳下一章）
    if (forward && this.isChapterEndTarget(target)) {
      this.goNext();
    }
  }

  /** 拖拽中：跟手更新进度（方向锁定后不再改向，等价上游 lockedDirection） */
  private onTurnDragUpdate(dx: number): void {
    if (this.effectivePageFlip() === PageFlipMode.SCROLL || this.viewportWidth <= 0) {
      return;
    }
    if (this.turnDir === 0) {
      this.dragStartOffset = this.currentOffsetY();
    }
    const forward: boolean = dx < 0;
    const dir: number = forward ? 1 : -1;
    if (this.turnDir !== 0 && this.turnDir !== dir) {
      return;
    }
    const target: number = forward
      ? this.dragStartOffset + this.viewportHeight
      : Math.max(0, this.dragStartOffset - this.viewportHeight);
    // 没有可翻的邻居页就不跟手（章首/章末交给换章逻辑）
    if (forward && target <= this.dragStartOffset) {
      return;
    }
    if (!forward && target >= this.dragStartOffset) {
      return;
    }
    this.turnDir = dir;
    this.turnToOffset = target;
    this.turnProgress = Math.min(1, Math.abs(dx) / this.viewportWidth);
  }

  /** 松手：进度 ≥ 0.35 或甩速 ≥ 900 提交，否则回弹（上游 release 判定） */
  private onTurnDragEnd(velocityX: number): void {
    this.lastDragEndAt = Date.now();
    if (this.effectivePageFlip() === PageFlipMode.SCROLL) {
      // 滚动模式没有「页」：单手模式下点击只能前进，右滑（正向甩动）回退一屏补上「上一页」
      if (this.oneHandOn && velocityX >= 900) {
        this.scrollBackOneScreen();
      }
      this.turnDir = 0;
      this.turnProgress = 0;
      return;
    }
    if (this.turnDir === 0) {
      this.turnDir = 0;
      this.turnProgress = 0;
      return;
    }
    rlog('[TURN] dragEnd dir=' + this.turnDir + ' p=' + this.turnProgress.toFixed(2) +
      ' v=' + Math.round(velocityX) + ' target=' + Math.round(this.turnToOffset));
    const velocityCommits: boolean = this.turnDir > 0 ? velocityX <= -900 : velocityX >= 900;
    const commit: boolean = this.turnProgress >= 0.35 || velocityCommits;
    const from: number = this.turnProgress;
    if (commit) {
      this.getUIContext().animateTo({
        duration: this.turnDuration(this.viewportWidth * (1 - from)),
        curve: Curve.FastOutSlowIn,
        onFinish: (): void => {
          this.commitTurn();
        }
      }, () => {
        this.turnProgress = 1;
      });
      return;
    }
    this.getUIContext().animateTo({
      duration: this.turnDuration(this.viewportWidth * from),
      curve: Curve.FastOutSlowIn,
      onFinish: (): void => {
        this.turnDir = 0;
        this.turnProgress = 0;
      }
    }, () => {
      this.turnProgress = 0;
    });
  }

  /** 滚动模式单手右滑：向上回退一屏（对齐分页模式右滑上一页） */
  private scrollBackOneScreen(): void {
    const step: number = this.viewportHeight > 0 ? this.viewportHeight : FALLBACK_VIEWPORT_HEIGHT;
    const target: number = Math.max(0, this.currentOffsetY() - step);
    this.pageScroller.scrollTo({ xOffset: 0, yOffset: target });
  }

  /** 手势触点绝对 x（vp）；拿不到就用起点兜底 */
  private fingerX(event: GestureEvent): number {
    const list = event.fingerList;
    if (list !== undefined && list !== null && list.length > 0) {
      return list[0].localX;
    }
    return this.curlStartX + event.offsetX;
  }

  private fingerY(event: GestureEvent): number {
    const list = event.fingerList;
    if (list !== undefined && list !== null && list.length > 0) {
      return list[0].localY;
    }
    return this.curlStartY + event.offsetY;
  }

  /** 仿真档拖拽：第一次移动时才确定方向与目标页 */
  private onCurlDragUpdate(event: GestureEvent): void {
    if (this.viewportWidth <= 0) {
      return;
    }
    const forward: boolean = event.offsetX < 0;
    const dir: number = forward ? 1 : -1;
    if (this.turnDir === 0) {
      const from: number = this.currentOffsetY();
      const target: number = forward ? from + this.viewportHeight
        : Math.max(0, from - this.viewportHeight);
      // 没有可翻的邻页就不起折页（章首/章末交给换章逻辑）
      if (forward && target <= from) {
        return;
      }
      if (!forward && target >= from) {
        return;
      }
      this.dragStartOffset = from;
      this.turnDir = dir;
      this.turnToOffset = target;
      this.turnProgress = 1;
      this.beginCurl(forward, this.curlStartX, this.curlStartY);
    }
    if (this.turnDir !== dir) {
      return;
    }
    const x: number = this.curlStartX + event.offsetX;
    const y: number = this.curlStartY + event.offsetY;
    this.updateCurl(x, y);
  }

  /** 仿真档松手：按甩速判提交，再折出去/折回来 */
  private onCurlDragEnd(event: GestureEvent): void {
    this.lastDragEndAt = Date.now();
    if (this.turnDir === 0 || !this.curlActive) {
      this.turnDir = 0;
      this.turnProgress = 0;
      this.curlActive = false;
      return;
    }
    // 折过去多少 = 触点到页角的距离 / 页宽；甩速够快直接提交（上游同一口径）
    const distance: number = Math.abs(this.curlTouchX - this.curlCornerX);
    const ratio: number = this.viewportWidth > 0 ? distance / this.viewportWidth : 0;
    const velocityCommits: boolean = this.turnDir > 0 ? event.velocityX <= -900 : event.velocityX >= 900;
    const commit: boolean = ratio >= 0.35 || velocityCommits ||
      Math.abs(event.offsetX) >= this.viewportWidth * 0.35;
    rlog('[TURN] curlEnd dir=' + this.turnDir + ' ratio=' + ratio.toFixed(2) +
      ' v=' + Math.round(event.velocityX) + ' commit=' + commit);
    this.settleCurl(commit);
  }

  /** ARGB 数字 → rgba() 字符串（折页层要 CSS 颜色） */
  private argbToRgba(argb: number, alpha: number): string {
    const a: number = Math.max(0, Math.min(1, alpha));
    const red: number = (argb >>> 16) & 0xFF;
    const green: number = (argb >>> 8) & 0xFF;
    const blue: number = argb & 0xFF;
    return `rgba(${red}, ${green}, ${blue}, ${a.toFixed(2)})`;
  }

  /** 纸背底色：正文背景提亮一档（卷起来那面比正面更亮） */
  private backPaperColor(): string {
    return SemanticColors.backPaperRgba(this.vm.backgroundColor());
  }

  /** 纸背边缘高光：亮色主题用白，暗色主题用浅灰（纯白在暗色下像描边） */
  private edgeHighlightColor(): string {
    return SemanticColors.edgeHighlightRgba(this.vm.isDarkTheme());
  }

  /** 翻页档位文案 */
  private pageFlipLabelOf(mode: number): string {
    if (mode === PageFlipMode.SLIDE) {
      return '滑动';
    }
    if (mode === PageFlipMode.PARALLAX) {
      return '视差';
    }
    if (mode === PageFlipMode.FADE) {
      return '淡入淡出';
    }
    if (mode === PageFlipMode.SCROLL) {
      return '滚动';
    }
    if (mode === PageFlipMode.SIMULATION) {
      return '仿真';
    }
    if (mode === PageFlipMode.SIMULATION2) {
      return '仿真2';
    }
    if (mode === PageFlipMode.IOS_CURL) {
      return 'iOS 卷曲';
    }
    if (mode === PageFlipMode.GOOGLE_CURL) {
      return '谷歌卷曲';
    }
    if (mode === PageFlipMode.NONE) {
      return '无动画';
    }
    return '覆盖';
  }

  /**
   * 下拉框直接选翻页动画（下标 = PAGE_FLIP_MODES / PAGE_FLIP_LABELS 的下标）。
   * 与设置页 `SettingsPage.applyPageFlip` 写同一份配置：AppStorage 立即生效 +
   * SettingsViewModel 落盘，避免两份失步。
   */
  private applyPageFlip(index: number): void {
    if (index < 0 || index >= PAGE_FLIP_MODES.length) {
      return;
    }
    const next: number = PAGE_FLIP_MODES[index];
    this.pageFlip = next;
    this.pageFlipOverride = next;
    AppStorage.setOrCreate('readerPageFlipMode', next);
    try {
      const svm: SettingsViewModel = new SettingsViewModel(new PrefsSettingsStore());
      svm.load();
      svm.setPageFlipAt(index);
      svm.save();
    } catch (e) {
      console.error('[TURN] save pageFlip failed: ' + e);
    }
  }

  /**
   * 点一下切到下一档，并落盘。
   *
   * ⚠️ 这里以前写的是 `(this.effectivePageFlip() + 1) % 8`，是错的 —— `pageFlip` 存的是
   * **PageFlipMode 枚举值**，而 `setPageFlipAt()` 收的是 **PAGE_FLIP_MODES 的下标**。
   * 两者只在 COVER..SCROLL（0..4）区间恰好相等，之后就错位：
   *
   *     枚举 SIMULATION=6 / IOS_CURL=7 / GOOGLE_CURL=8
   *     下标        5     /       6     /          7
   *
   * 后果有两个，都不轻：
   *   ① iOS 卷曲**永远切不到**（从 SIMULATION 按枚举+1 得到 7，再当下标查得 GOOGLE_CURL）
   *   ② 枚举值被当成下标写回 `this.effectivePageFlip()` 和 AppStorage，等于往配置里塞脏数据；
   *      一旦当前是 GOOGLE_CURL(8)，(8+1)%8=1 直接跳到 SLIDE，连 COVER 都回不去
   *
   * 正确做法：拿当前枚举值去 PAGE_FLIP_MODES 里反查下标 → 下标 +1 取模 → 再转回枚举值。
   * 这份可选列表本身不含 NONE（NONE=5 只为兼容历史配置保留、设置页不提供），
   * 所以轮转天然跳过「无动画」，与设置页给出的选项一致。
   */
  private cyclePageFlip(): void {
    const next: number = nextPageFlipMode(this.effectivePageFlip());
    const nextIdx: number = pageFlipOptionOf(next);
    this.pageFlip = next;
    this.pageFlipOverride = next;
    // 只写设置本体：以前这里还额外写了顶层的 readerPageFlipMode，两份会失步
    // （实测 prefs 里顶层 6、readingSettings 里 7），重启后按哪个来全看加载顺序。
    AppStorage.setOrCreate('readerPageFlipMode', next);
    // 写进设置本体（SettingsViewModel + 落盘 store），与设置页共用同一份配置
    try {
      const svm: SettingsViewModel = new SettingsViewModel(new PrefsSettingsStore());
      svm.load();
      svm.setPageFlipAt(nextIdx);
      svm.save();
    } catch (e) {
      console.error('[TURN] save pageFlip failed: ' + e);
    }
  }

  /**
   * 相邻页索引：真分页之后不再靠 Scroll 偏移「滚一格」，直接渲染相邻那一页。
   * 越界（章首往前 / 章末往后）返回 -1 —— 跨章直接切章，不做跟手动画。
   */
  private neighborPageIndex(): number {
    let idx: number = -1;
    if (this.turnDir > 0) {
      idx = this.pageIndex + 1;
    } else if (this.turnDir < 0) {
      idx = this.pageIndex - 1;
    }
    if (idx < 0 || idx >= this.pages.length) {
      return -1;
    }
    return idx;
  }

  /** 邻页层：只渲染不接手势，避免抢走当前页的点击/滚动 */
  @Builder
  neighborLayer() {
    ForEach([this.neighborPageIndex()], (neighborIdx: number) => {
      Scroll(this.neighborScroller) {
        Column({ space: this.paragraphGap() }) {
          ForEach(this.pageParagraphsAt(neighborIdx), (paragraph: string, index: number) => {
            Text(this.vm.paragraphText(paragraph, index === 0))
              .width('100%')
              .fontSize(this.vm.bodyFontSize())
              .lineHeight(this.vm.bodyLineHeight())
              .letterSpacing(this.vm.bodyLetterSpacing())
              .fontColor(index === 0 ? this.vm.titleColor() : this.vm.textColor())
              .fontFamily(this.vm.fontFamily)
              .fontWeight(index === 0 ? FontWeight.Medium : this.bodyFontWeight())
              .textAlign(index === 0 ? TextAlign.Center : this.bodyTextAlign())
              // 允许选择（同时给用户复制能力）；选中后弹「查词」
              .copyOption(CopyOptions.LocalDevice)
              .onTextSelectionChange((start: number, end: number): void => {
                // 邻页层没有直接的 segStart，从分页区间表里取该段在章内的起点
                const rs: Array<[number, number]> | undefined = this.pageSegRanges[neighborIdx];
                const seg: number = rs !== undefined && index < rs.length ? rs[index][0] : -1;
                this.onParagraphSelected(
                  this.vm.paragraphText(paragraph, index === 0), start, end, seg);
              })
          }, (paragraph: string, index: number) => `nb-${neighborIdx}-${index}`)
        }
        .width('100%')
        .padding({
          left: this.vm.bodyPaddingH(),
          right: this.vm.bodyPaddingH(),
          top: BODY_PADDING_V,
          bottom: BODY_PADDING_BOTTOM
        })
      }
      .width('100%')
      .height('100%')
      // 与主正文层同步避让挖孔，翻页动画过程中邻页文字不钻进打孔区
      .padding({ top: this.topSafeInsetVp })
      .scrollBar(BarState.Off)
      .initialOffset({ xOffset: 0, yOffset: 0 })
      .hitTestBehavior(HitTestMode.None)
    }, (offset: number) => `nb-${offset}`)
  }

  /**
   * 章内翻页（legado 的翻页语义）：
   * 一章还没读完时，点右侧只往下滚一屏；滚到章末才进下一章。
   * 章首再点左侧才回上一章。
   */
  private turnPageForward(): void {
    // 已经到章末（或本章一屏就能显示完）：进下一章
    if (this.atChapterEnd) {
      this.atChapterEnd = false;
      this.goNext();
      return;
    }
    let offsetY: number = 0;
    try {
      offsetY = this.currentOffsetY();
    } catch (e) {
      offsetY = 0;
    }
    // 章内下翻一屏（不夹边界，避免误判成到底而卡住）
    const target: number = offsetY + this.viewportHeight;
    if (this.isChapterEndTarget(target)) {
      this.atChapterEnd = false;
      this.goNext();
      return;
    }
    this.gotoPageOffset(target);
  }

  /** 章内上翻；章首再点左侧才回上一章 */
  private turnPageBackward(): void {
    let offsetY: number = 0;
    try {
      offsetY = this.currentOffsetY();
    } catch (e) {
      offsetY = 0;
    }
    if (offsetY > 8) {
      const target: number = Math.max(0, offsetY - this.viewportHeight);
      try {
        this.gotoPageOffset(target);
      } catch (e) {
      }
      return;
    }
    this.goPrev();
  }

  /** Scroll.onScroll：只把增量交给 VM，换算在 VM 里做 */
  private onScrollDelta(deltaY: number): void {
    this.vm.accumulateScrollDelta(deltaY, this.contentHeight, this.viewportHeight);
  }

  /** 正文内容尺寸变化（换章 / 换字号后会重新排版） */
  private onContentAreaChange(height: number): void {
    // 真分页下 contentHeight 不再是 Scroll 的实际内容高，而是「页数 × 页高」，
    // 这样 isChapterEndTarget 的语义（最后一个页偏移）保持不变。
    this.contentHeight = this.totalPages() * this.viewportHeight;
  }

  /** 视口尺寸变化 */
  /**
   * 翻页收缩（对齐 lxmusic 的滚动 → 两排↔单排，但用 pageIndex 当信号）。
   *
   * 只收朗读条，不收菜单：菜单是用户主动点出来的操作面板，自动收走会打断操作；
   * 朗读条是"跟着读"的辅助层，连翻 2 页说明用户在专注阅读，收成一条让出正文。
   * 用户想看全控件点一下 FAB 就能展开，这是 lxmusic「点圆钮回两排」的等价交互。
   */
  private onPageIndexChanged(): void {
    const wide: boolean = this.viewportWidth >= READER_BAR_WIDE_BREAKPOINT;
    const shouldShrink: boolean = this.shrinkDecision.onPageChanged(this.pageIndex, wide);
    if (!shouldShrink || !this.aloudActive || this.aloudBarCollapsed) {
      return;
    }
    this.setAloudCollapsed(true);
  }

  /**
   * 朗读控制条折叠态统一切换（离散布尔翻转 → 弹簧曲线）。
   *
   * 用户主动操作（FAB / 控制条头部按钮）与翻页自动收起共用这一条路径，
   * 保证展开、收起手感一致；此前只有自动收起那一条用了弹簧，其余仍是硬切。
   * 翻页核心 turnProgress 的连续动画不走这里，仍保留贝塞尔曲线 ——
   * 弹簧欠阻尼过冲会越过 0/1 导致绘制越界（见 MotionSpring.ets 文件头实测记录）。
   */
  private setAloudCollapsed(next: boolean): void {
    if (this.aloudBarCollapsed === next) {
      return;
    }
    this.getUIContext().animateTo({
      // 弹簧自行算时长，忽略 duration（保留字段仅为可读性/兜底）
      duration: READER_BAR_ANIMATION_MS,
      curve: motionSpring(),
    }, (): void => {
      this.aloudBarCollapsed = next;
    });
  }

  /** 是否折叠屏悬停半折态（窗口只剩上半屏） */
  private isHalfFolded(): boolean {
    return this.foldStatus === BpFold.HALF_FOLDED;
  }

  /** 折叠屏形态变化 */
  private onFoldStatusChanged(): void {
    if (this.foldStatus === BpFold.HALF_FOLDED && this.aloudActive) {
      // 半折：只剩半屏，朗读条会把正文挤没，直接收成一条
      this.aloudBarCollapsed = true;
    }
  }

  private onViewportAreaChange(width: number, height: number): void {
    const changed: boolean = Math.abs(width - this.viewportWidth) > 2
      || Math.abs(height - this.viewportHeight) > 2;
    this.viewportWidth = width;
    this.viewportHeight = height;
    if (changed) {
      this.repaginate(true);
      this.contentHeight = this.totalPages() * this.viewportHeight;
    }
    // 视口就绪、分页出结果之后才能按字符位置定位页码。
    // 只做一次：之后的重排是用户改字号/旋转等行为，页码该怎么保持由那边决定。
    if (!this.progressRestored && this.pages.length > 0 && this.vm.paragraphs.length > 0) {
      this.progressRestored = true;
      // 书签进来时位置由 boot 里的 jumpToChapterPos 决定，别再被续读位置覆盖
      if (this.targetChapterIndex < 0) {
        this.tryAdoptRemoteProgress().then((adopted: boolean): void => {
          if (!adopted) {
            this.restorePageFromPos();
          }
        }).catch((): void => {
          this.restorePageFromPos();
        });
      }
    }
  }

  /** 上一章 */
  /** 翻章反馈：先亮出「正在加载第 N 章」，避免失败章看起来像没响应 */
  private showChapterLoadingHint(index: number): void {
    if (index >= 0 && index < this.vm.chapterCount) {
      const title: string = this.vm.chapterTitleAt(index);
      this.statusText = title.length > 0 ? '正在加载：' + title : '正在加载第 ' + (index + 1) + ' 章…';
    } else {
      this.statusText = '正在加载…';
    }
  }

  private async goPrev(): Promise<void> {
    if (this.chapterTurning) {
      return;
    }
    this.chapterTurning = true;
    try {
      this.showChapterLoadingHint(this.vm.chapterIndex - 1);
      this.atChapterEnd = false;
      await this.vm.prevChapter();
      this.afterChapterLoaded();
      this.statusText = this.vm.errorText;
      this.menuVisible = false;
    } finally {
      this.chapterTurning = false;
    }
    // 回上一章时落在章末（legado 语义）：否则新章停在章首，
    // 再点左侧会立刻退回更前面一章，连续左翻会一路倒章
    if (this.vm.errorText.length === 0) {
      try {
        this.pageIndex = Math.max(0, this.totalPages() - 1);
      } catch (e) {
        // Scroll 尚未重建完成时忽略，下一次左翻会继续按章首逻辑处理
      }
    }
  }

  /* ─────────── 自动翻页 ─────────── */

  /**
   * 开/关自动翻页。
   *
   * 判定全部交给 core/AutoPageTurn.decideTurn（纯函数，有 23 条断言），
   * 这里只做三件事：起停定时器、在 tick 里执行判定结果、用户手动操作时顺手关掉。
   */
  private toggleAutoTurn(on: boolean): void {
    this.autoTurnOn = on;
    this.syncAutoTurnMirror();
    if (!on) {
      this.stopAutoTurnTimer();
      return;
    }
    this.startAutoTurnTimer();
  }

  /**
   * 自动翻页是阅读页会话态（未落盘），镜像到 AppStorage 供阅读体检页读取；
   * 键名由 core/ReadingCheckup 统一导出。
   */
  private syncAutoTurnMirror(): void {
    AppStorage.setOrCreate<boolean>(CHECKUP_AUTO_TURN_ON_KEY, this.autoTurnOn);
    AppStorage.setOrCreate<number>(CHECKUP_AUTO_TURN_SECONDS_KEY, this.autoTurnSeconds);
  }

  private startAutoTurnTimer(): void {
    this.stopAutoTurnTimer();
    const period: number = clampIntervalSeconds(this.autoTurnSeconds) * 1000;
    this.autoTurnTimer = setInterval((): void => {
      this.onAutoTurnTick();
    }, period);
  }

  private stopAutoTurnTimer(): void {
    if (this.autoTurnTimer > 0) {
      clearInterval(this.autoTurnTimer);
      this.autoTurnTimer = -1;
    }
  }

  /** 一拍：按纯函数判定翻页 / 等待 / 停止 */
  private onAutoTurnTick(): void {
    const state: AutoTurnState = new AutoTurnState(
      this.autoTurnOn,
      this.vm.errorText.length === 0 && this.vm.paragraphs.length > 0,
      this.atChapterEnd,
      this.vm.chapterIndex,
      this.vm.chapterCount,
      this.vm.chapterIndex + 1 < this.vm.chapterCount
    );
    const action: AutoTurnAction = decideTurn(state);
    if (action === AutoTurnAction.STOP) {
      this.autoTurnOn = false;
      this.stopAutoTurnTimer();
      this.syncAutoTurnMirror();
      ToastHelper.short('已到全书末尾，自动翻页停止');
      return;
    }
    if (action !== AutoTurnAction.TURN) {
      return;
    }
    if (this.atChapterEnd) {
      this.atChapterEnd = false;
      this.goNext();
      return;
    }
    // 自动翻页也要按用户选择的翻页动画走：startTurn 内部按 pageFlip 分流
    // （覆盖/滑动/仿真卷曲/无动画），仿真档抓快照 + settleCurl 出动画。
    if (this.startTurn(true)) {
      return;
    }
    // 上一拍动画还没结束（turnDir≠0）：跳过这一拍，不用无动画跳页覆盖动画。
    if (this.turnDir !== 0) {
      return;
    }
    this.turnPageForward();
  }

  /** 改变间隔：开着的话按新间隔重建定时器 */
  private setAutoTurnSeconds(seconds: number): void {
    this.autoTurnSeconds = clampIntervalSeconds(seconds);
    this.syncAutoTurnMirror();
    if (this.autoTurnOn) {
      this.startAutoTurnTimer();
    }
  }

  /** 间隔循环切到下一档（选项表在 core/AutoPageTurn 里） */
  private cycleAutoTurnInterval(): void {
    const list: number[] = AUTO_TURN_INTERVAL_OPTIONS;
    let at: number = list.indexOf(this.autoTurnSeconds);
    if (at < 0) {
      at = 0;
    }
    this.setAutoTurnSeconds(list[(at + 1) % list.length]);
  }

  /** 下一章 */
  private async goNext(): Promise<void> {
    // 换章是异步的（要取内容）。没这个闸，快速连滑会在 nextChapter 还没返回时
    // 反复触发，一次手势能连跳好几章 —— 真机上滑 14 次跑到第 16 章就是这么来的。
    if (this.chapterTurning) {
      return;
    }
    this.chapterTurning = true;
    // P2：换章时取消未完成的翻页动画，避免残余帧 commitTurn 覆盖新章
    this.cancelCurlAnimations();
    try {
      this.showChapterLoadingHint(this.vm.chapterIndex + 1);
      this.atChapterEnd = false;
      await this.vm.nextChapter();
      this.afterChapterLoaded();
      this.statusText = this.vm.errorText;
      this.menuVisible = false;
    } finally {
      this.chapterTurning = false;
    }
  }

  /** 底部章节进度条拖动：按百分比跳章（滚动态下没有页号，用章序号定位） */
  private async seekChapter(percent: number): Promise<void> {
    if (this.vm.chapterCount <= 1) {
      return;
    }
    const target: number = Math.round((percent / 100) * (this.vm.chapterCount - 1));
    // 跨度过大时先确认，避免拖进度条误触跳到几十章之外（上游 confirm_skip_to_chapter）
    if (Math.abs(target - this.vm.chapterIndex) > SKIP_CONFIRM_THRESHOLD) {
      this.pendingJump = target;
      return;
    }
    await this.vm.jumpToChapter(target);
    this.afterChapterLoaded();
  }

  /** 确认跳章（弹窗点「跳转」） */
  private async confirmPendingJump(): Promise<void> {
    const target: number = this.pendingJump;
    this.pendingJump = -1;
    if (target < 0) {
      return;
    }
    await this.vm.jumpToChapter(target);
    this.afterChapterLoaded();
  }

  /** 打开目录（系统半模态） */
  /**
   * 打开朗读控制页。
   * 朗读链路（切句 / 预取 / 跨章衔接 / TTS 引擎）在 readaloud + playback 里早已完备，
   * 缺的只是这个入口 —— 带当前书地址与章节过去即可。
   */
  /* ─────────── 重取本章 ─────────── */

  /**
   * 重取当前章（删掉本章磁盘缓存后联网重下）。
   *
   * 和「刷新目录」是两件事：刷新目录只重解析章节列表，正文仍读缓存。
   * 正文错乱/遇到防盗版占位段落时，需要的是这个。
   */
  private async refreshCurrentChapter(): Promise<void> {
    if (this.refreshingChapter) {
      return;
    }
    this.refreshingChapter = true;
    this.refreshChapterTip = '重取中…';
    try {
      const ok: boolean = await this.vm.refreshCurrentChapter();
      this.refreshChapterTip = ok
        ? `已重取：${this.vm.chapterTitle}`
        : (this.vm.errorText.length > 0 ? this.vm.errorText : '重取失败');
    } catch (raw) {
      const err = raw as Error;
      this.refreshChapterTip = `重取失败：${err.message}`;
    } finally {
      this.refreshingChapter = false;
    }
  }

  /* ─────────── 查词（选中文字 → 词典）─────────── */

  /** 启动时数一下启用中的字典（0 时不显示查词入口，免得点了提示"没字典"） */
  private async loadDictRuleCount(): Promise<void> {
    try {
      const store = await DbProvider.awaitStore();
      const rules: DictRule[] = await new DictRuleDao(store).enabled();
      this.dictRuleCount = rules.length;
    } catch (raw) {
      // 读不到就当没有字典：不影响阅读，只是不显示查词入口
      this.dictRuleCount = 0;
    }
  }

  /**
   * 正文选中变化：把选中的范围解析成要查的词。
   *
   * ArkUI 给的是字符下标，用户手指压出来的范围常常只有半个词，
   * 所以交给 resolveWord 做左右扩展（详见 core/DictPanel）。
   */
  private onParagraphSelected(paragraph: string, start: number, end: number,
    segStart: number = -1): void {
    // 完整选中文本：文本选择菜单（复制/书内搜索/翻译/问 AI/划线）要用。
    // 与 pickedWord 分开 —— 后者是 resolveWord 归并出来的「词」，只服务查词。
    const s: number = Math.max(0, Math.min(start, paragraph.length));
    const e: number = Math.max(s, Math.min(end, paragraph.length));
    const sel: string = paragraph.substring(s, e).trim();
    this.pickedText = sel;
    if (sel.length > 0) {
      // 长按选中文字：记录时间（抑制松手补发的点击）+ 关掉普通菜单，两个菜单不共存
      this.lastTextSelectAt = Date.now();
      this.menuVisible = false;
    } else {
      // 选区被取消：时间戳归零，点击恢复正常
      this.lastTextSelectAt = 0;
    }
    // 记下位置：划线要把「段内偏移」换算成「章内偏移」才能存锚点
    this.pickedSegStart = segStart;
    this.pickedParaStart = s;

    if (!this.dictLookupEnabled()) {
      this.pickedWord = '';
      return;
    }
    const picked = resolveWord(paragraph, start, end);
    this.pickedWord = picked.word;
  }

  /** 选中文本在章内的字符位置；拿不到段落起点时退回段内偏移 */
  private pickedTextPosition(): number {
    if (this.pickedSegStart < 0) {
      return this.pickedParaStart;
    }
    return this.pickedSegStart + this.pickedParaStart;
  }

  /** 有没有启用中的字典（没有就不显示查词入口，免得点了说"没字典"） */
  private dictLookupEnabled(): boolean {
    return this.dictRuleCount > 0;
  }

  /**
   * 查词。
   *
   * 上游 ui/dict/DictActivity 的等价物：DictLookup 按优先级并发查各字典，
   * 单字典失败只记 errors（不影响其他字典的结果）。
   */
  private async lookupWord(word: string): Promise<void> {
    const target: string = word.trim();
    if (target.length === 0) {
      return;
    }
    this.dictWord = target;
    this.sheetMode = 4;
    this.sheetVisible = true;
    this.dictLoading = true;
    this.dictSummary = '查询中…';
    this.dictEntries = [];
    this.dictErrors = [];
    this.dictCandidates = [];
    this.dictNoDictionary = false;
    try {
      const store = await DbProvider.awaitStore();
      const rules: DictRule[] = await new DictRuleDao(store).enabled();
      if (rules.length === 0) {
        this.dictRuleCount = 0;
        this.applyDictState(toPanelState(new DictResult(target), 0));
        return;
      }
      this.dictRuleCount = rules.length;
      const lookup: DictLookup = new DictLookup(new RuleDictQuery());
      const result = await lookup.lookup(target, rules);
      this.applyDictState(toPanelState(result, rules.length));
    } catch (raw) {
      const err = raw as Error;
      this.dictErrors = [`查词失败：${err.message}`];
      this.dictSummary = '查词失败';
    } finally {
      this.dictLoading = false;
    }
  }

  private applyDictState(state: DictPanelState): void {
    this.dictWord = state.word.length > 0 ? state.word : this.dictWord;
    this.dictEntries = state.entries;
    this.dictErrors = state.errors;
    this.dictCandidates = state.candidates;
    this.dictNoDictionary = state.noDictionary;
    this.dictSummary = state.summary();
  }

  /* ─────────── 禁用当前书源 ─────────── */

  private async refreshSourceEnabled(): Promise<void> {
    if (this.vm.isLocalBook) {
      return;
    }
    try {
      this.sourceEnabled = await this.vm.isCurrentSourceEnabled();
    } catch (raw) {
      console.warn('[SOURCE] 读取书源状态失败: ' + `${raw}`);
    }
  }

  /**
   * 禁用当前书源（上游 disable_source）。
   *
   * 书源返回乱码/防盗版/404 时，用户想的是"先把它关了，免得它污染搜索结果"，
   * 而不是"删掉书源"—— 本方法只置 enabled=false，随时能在书源页重新打开。
   */
  private async disableCurrentSource(): Promise<void> {
    if (this.disablingSource || this.vm.isLocalBook) {
      return;
    }
    this.disablingSource = true;
    try {
      const done: boolean = await this.vm.disableCurrentSource();
      if (done) {
        this.sourceEnabled = false;
        ToastHelper.short('已禁用当前书源（可在书源页重新启用）');
      } else {
        ToastHelper.short('禁用失败：找不到当前书源');
      }
    } catch (raw) {
      const err = raw as Error;
      ToastHelper.short(`禁用失败：${err.message}`);
    } finally {
      this.disablingSource = false;
    }
  }

  /** 重新启用当前书源 */
  private async enableCurrentSource(): Promise<void> {
    if (this.disablingSource || this.vm.isLocalBook) {
      return;
    }
    this.disablingSource = true;
    try {
      const done: boolean = await this.vm.enableCurrentSource();
      if (done) {
        this.sourceEnabled = true;
        ToastHelper.short('已重新启用当前书源');
      } else {
        ToastHelper.short('启用失败：找不到当前书源');
      }
    } catch (raw) {
      const err = raw as Error;
      ToastHelper.short(`启用失败：${err.message}`);
    } finally {
      this.disablingSource = false;
    }
  }

  /* ─────────── 本地书编码 ─────────── */

  /**
   * 换一个编码重读当前章（本地 TXT 专用）。
   *
   * 本地书没有响应头可判编码，导入时猜错就整本乱码；上游把这个动作限定在 isLocalBook。
   * 切换后落库 + 删本章缓存 + 重读，并用 looksGarbled 判断"这次像不像正常了"。
   */
  private async switchCharset(): Promise<void> {
    if (this.charsetBusy || !shouldOfferCharset(this.vm.isLocalBook)) {
      return;
    }
    this.charsetBusy = true;
    const target: string = nextCharset(this.vm.bookCharset);
    this.charsetTip = `正在按 ${charsetLabel(target)} 重新解码…`;
    try {
      const text: string = await this.vm.changeLocalCharset(target);
      const garbled: boolean = looksGarbled(text);
      this.charsetTip = charsetSwitchTip(target, garbled);
    } catch (raw) {
      const err = raw as Error;
      this.charsetTip = `切换失败：${err.message}`;
    } finally {
      this.charsetBusy = false;
    }
  }

  /* ─────────── 护眼（整屏滤光）─────────── */

  /**
   * 重算护眼是否生效。
   *
   * 判定全在 core/EyeProtection.isEyeProtectionActive（57 条断言）：
   * 手动开关 **或** 跟随深色，再叠加可选时段（支持跨零点）。
   * 页面只负责"每分钟问一次"，不自己写时间比较。
   */
  private refreshEyeActive(): void {
    this.eyeActive = isEyeProtectionActive(this.eyeOn, this.eyeAutoNight, this.isDarkTheme(),
      this.eyeSchedule, this.eyeStart, this.eyeEnd, nowMinutesOf(new Date()));
  }

  /**
   * 当前是否深色。第四层③修正：
   *   · 旧实现把 mode===2（PARCHMENT 暖黄浅纸）误判为深色，mode===4/5（真深色）反而判浅色，
   *     「跟随深色」因此完全失灵；改为复用 ReaderTheme.isDark() 单一真相源。
   *   · FOLLOW_APP 档位读 AppStorage 的 appDarkMode，与 App 深浅色实时联动。
   */
  private isDarkTheme(): boolean {
    const mode: number = this.vm.themeMode !== undefined ? this.vm.themeMode : ReaderThemeMode.FOLLOW_APP;
    if (mode === ReaderThemeMode.FOLLOW_APP) {
      return this.appDarkMode;
    }
    return ReaderTheme.isDark(mode as ReaderThemeMode);
  }

  /** App 深浅色切换时，FOLLOW_APP 档位的「跟随深色」护眼立即重算 */
  private onAppDarkChanged(): void {
    this.refreshEyeActive();
    this.syncEyeTimer();
  }

  /**
   * 当前叠加色（未生效时 alpha=0，等于不渲染）。
   *
   * 第四层③「护眼与主题实时联动」：护眼滤光的目的是压低浅色纸面的蓝光，
   * 深色 / 纯黑主题底色本身已是暗色、蓝光问题很小，再叠暖色只会把 AMOLED 纯黑糊成灰板。
   * 所以深色主题下按 0.35 折减 alpha（保留一点暖意但不破坏深色层次），
   * 浅色主题维持原强度。切换主题时 changeTheme/onAppDarkChanged 已触发重算。
   */
  private eyeOverlayColor(): number {
    if (!this.eyeActive) {
      return SemanticColors.transparent();
    }
    const color: EyeFilterColor = filterColorForIntensity(this.eyeIntensity);
    if (this.isDarkTheme()) {
      const a: number = Math.round(color.alpha * 255 * 0.35);
      return ((a & 0xff) << 24) | ((color.red & 0xff) << 16)
        | ((color.green & 0xff) << 8) | (color.blue & 0xff);
    }
    return color.toArgb();
  }

  private startEyeTimer(): void {
    this.stopEyeTimer();
    this.eyeTimer = setInterval((): void => {
      this.refreshEyeActive();
    }, 60000);
  }

  private stopEyeTimer(): void {
    if (this.eyeTimer > 0) {
      clearInterval(this.eyeTimer);
      this.eyeTimer = -1;
    }
  }

  /**
   * 读回护眼设置。
   *
   * 用户设过的强度/时段必须跨重启保留 —— 每次进阅读器都退回默认，
   * 等于每次都要重调一遍，跟"没做这个功能"体感一样。
   */
  private async loadEyeSettings(): Promise<void> {
    try {
      const ctx = getContext(this) as common.Context;
      this.eyeOn = (await AppPrefs.getNumber(ctx, PREF_EYE_ON, 0)) === 1;
      this.eyeIntensity = clampIntensity(await AppPrefs.getNumber(ctx, PREF_EYE_INTENSITY,
        EYE_DEFAULT_INTENSITY));
      this.eyeAutoNight = (await AppPrefs.getNumber(ctx, PREF_EYE_AUTO_NIGHT, 0)) === 1;
      this.eyeSchedule = (await AppPrefs.getNumber(ctx, PREF_EYE_SCHEDULE, 0)) === 1;
      this.eyeStart = await AppPrefs.getString(ctx, PREF_EYE_START, '22:00');
      this.eyeEnd = await AppPrefs.getString(ctx, PREF_EYE_END, '07:00');
      this.refreshEyeActive();
      this.syncEyeTimer();
    } catch (raw) {
      // 读不出来就用默认值，不影响阅读
      console.warn('[EYE] 读取护眼设置失败: ' + `${raw}`);
    }
  }

  /** 保存护眼设置（开关/强度/跟随深色/时段任一变化都落盘） */
  private persistEye(): void {
    const ctx = getContext(this) as common.Context;
    AppPrefs.setNumber(ctx, PREF_EYE_ON, this.eyeOn ? 1 : 0).catch((): void => {
    });
    AppPrefs.setNumber(ctx, PREF_EYE_INTENSITY, this.eyeIntensity).catch((): void => {
    });
    AppPrefs.setNumber(ctx, PREF_EYE_AUTO_NIGHT, this.eyeAutoNight ? 1 : 0).catch((): void => {
    });
    AppPrefs.setNumber(ctx, PREF_EYE_SCHEDULE, this.eyeSchedule ? 1 : 0).catch((): void => {
    });
    AppPrefs.setString(ctx, PREF_EYE_START, this.eyeStart).catch((): void => {
    });
    AppPrefs.setString(ctx, PREF_EYE_END, this.eyeEnd).catch((): void => {
    });
  }

  /**
   * 护眼定时器统一同步：只要护眼「仍可能生效」就要跑时钟，
   * 使限定时段的边界切换、跟随深色的主题切换都能实时生效，而不只是在手动开关打开时。
   */
  private syncEyeTimer(): void {
    if (this.eyeOn || (this.eyeAutoNight && this.isDarkTheme())) {
      this.startEyeTimer();
    } else {
      this.stopEyeTimer();
    }
  }

  private toggleEye(on: boolean): void {
    this.eyeOn = on;
    this.refreshEyeActive();
    this.syncEyeTimer();
  }

  /* ─────────── 翻译 ─────────── */

  /** 打开翻译面板（复用同一个 bindSheet，靠 sheetMode 切内容） */
  private openTranslate(): void {
    this.translateTip = '';
    this.translateText = '';
    // 目标语言原来恒为简体中文，中文书一进来就被「同语种」拦下，
    // 表现就是点了翻译毫无反应。这里按正文语言挑一个不同的目标：
    // 中文正文 → 英文，其余 → 简体中文（用户仍可在面板里改）。
    const paragraphs: string[] = this.vm.paragraphs;
    // 设置里的「目标语言」优先；未指定（空）时才按正文语种自动挑选
    const configured: string = TranslationSettings.targetLang();
    const configuredIndex: number = configured.length > 0 ? targetIndexOfCode(configured) : -1;
    if (configuredIndex >= 0) {
      this.translateTarget = configuredIndex;
    } else if (paragraphs.length > 0) {
      const detected: string = detectLanguage(paragraphsToSource(paragraphs));
      this.translateTarget = isSameLanguage(detected, LANG_ZH)
        ? targetIndexOfCode(LANG_EN) : targetIndexOfCode(LANG_ZH);
    }
    this.sheetMode = 3;
    this.sheetVisible = true;
  }

  /**
   * 翻译本章。
   *
   * translate/ 下的引擎与批处理器早就完备（含切块、去重、缓存、重试），
   * 之前只是没人调用。这里只用免费 GTX 引擎（不需要 token）。
   * 目标语言与正文同语种时直接提示，不做无意义的网络往返。
   */
  private async translateChapter(): Promise<void> {
    if (this.translating) {
      return;
    }
    const paragraphs: string[] = this.vm.paragraphs;
    if (!shouldTranslate(paragraphs)) {
      this.translateTip = '这一章内容太少，不用翻译';
      return;
    }
    const source: string = paragraphsToSource(paragraphs);
    const target: string = targetCodeAt(this.translateTarget);
    const detected: string = detectLanguage(source);
    if (isSameLanguage(detected, target)) {
      this.translateTip = `正文看起来已经是${targetLabelAt(this.translateTarget)}，不需要翻译`;
      return;
    }
    this.translating = true;
    this.translateText = '';
    this.translateTip = `翻译中（${sourceCharCount(paragraphs)} 字）…`;
    try {
      // 有道而不是 Google：gtx 国内连不通且无超时，会永远挂在「翻译中」；
      // 也不用 MyMemory —— 它会把长文本截断，整章翻下来等于丢内容。
      // 自定义翻译接口（settings.translate.endpoint）作为引擎基址；留空用内置有道端点
      const customEndpoint: string = TranslationSettings.endpoint();
      const apiKey: string = TranslationSettings.apiKey();
      const engine: YoudaoTranslateEngine = (customEndpoint.length > 0 || apiKey.length > 0)
        ? new YoudaoTranslateEngine(customEndpoint, apiKey) : new YoudaoTranslateEngine();
      const config: BatchConfig = new BatchConfig();
      // 有道 demo 接口限流很严：并发请求会直接 411「请求频率过快」，
      // 整章按 1200 字切块 + 并发 2 发出去，43 段全灭。改成串行、
      // 块开大一点（少发几次）、失败后退避久一点。
      config.concurrency = 1;
      // 「合并段落」开启：切块更大，把被切断的段落合并后整段翻译，效果更自然
      config.maxCharsPerChunk = TranslationSettings.mergeParagraph() ? 1800 : 900;
      config.maxRetries = 2;
      config.retryBaseDelayMs = 1500;
      config.retryMaxDelayMs = 6000;
      const batcher: TranslateBatcher = new TranslateBatcher(engine, this.translateCache, config);
      // 源语言不能传 'auto'：MyMemory 会直接退
      // 「'AUTO' IS AN INVALID SOURCE LANGUAGE」，等于整章翻不出来。
      // detected 上面已经算过了，直接用实际语种。
      const outcome: TranslateOutcome = await batcher.translateText(source, detected, target);
      this.translateText = outcome.text;
      this.translateTip = translateResultText(outcome.partial, outcome.failedChunks,
        outcome.cacheHits, outcome.requestCount);
      if (outcome.errors.length > 0) {
        this.translateTip += `（${outcome.errors[0].substring(0, 40)}）`;
      }
    } catch (raw) {
      const err = raw as Error;
      this.translateTip = `翻译失败：${err.message}`;
    } finally {
      this.translating = false;
    }
  }

  /**
   * 重新翻译本章（上游 retranslate_chapter + retranslate_confirm）。
   * 先清掉翻译缓存，否则 Batcher 直接命中缓存，用户会觉得「点了没变化」。
   */
  private async retranslateChapter(): Promise<void> {
    if (this.translating) {
      return;
    }
    this.translateCache.clear();
    this.translateText = '';
    this.translateTip = '正在重新翻译…';
    await this.translateChapter();
  }

  /** 用系统浏览器打开当前章节原文（上游 use_browser_open） */
  private openChapterInBrowser(): void {
    const url: string = this.vm.chapterUrlAt(this.vm.chapterIndex);
    if (url.length === 0) {
      ToastHelper.short('当前章节没有可打开的地址');
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.startAbility({
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: url
    }).catch((e: Error) => {
      ToastHelper.short(`打开浏览器失败：${e.message}`);
    });
  }

  /**
   * 「分享」：把当前章节的「书名 · 章节名 + 原文地址」交给系统分享面板。
   *
   * 用的是 HarmonyOS 官方 Share Kit（`@kit.ShareKit` → `systemShare`），不是第三方库：
   * 系统面板自己列出微信 / QQ / 邮件 / 蓝牙 / 中转站等所有能接文本的应用，
   * 应用既不需要维护目标列表，也不涉及任何开源许可证（系统 API 无附带版权义务）。
   * 用了 `UniformDataType.TEXT`（纯文本）而不是 URL 类型：本地书没有 url 也能分享，
   * 而书架里的网文链接作为文本粘到聊天里同样可点。
   *
   * 没有任何可用分享目标时（如精简系统 / 用户卸载了所有 IM），
   * 降级为复制到剪贴板，避免「点了没反应」。
   */
  private shareChapter(): void {
    const title: string = this.vm.chapterTitleAt(this.vm.chapterIndex);
    const name: string = this.vm.bookName;
    const url: string = this.vm.chapterUrlAt(this.vm.chapterIndex);
    if (title.length === 0 && url.length === 0) {
      ToastHelper.short('当前章节没有可分享的内容');
      return;
    }
    const head: string = [name, title].filter((s: string): boolean => s.length > 0).join(' · ');
    const payload: string = url.length > 0 ? `${head}\n${url}` : head;
    const ctx = getContext(this) as common.UIAbilityContext;
    const data: systemShare.SharedData = new systemShare.SharedData({
      utd: utd.UniformDataType.TEXT,
      content: payload,
      title: head,
      description: '来自「阅读」的章节分享'
    });
    const controller: systemShare.ShareController = new systemShare.ShareController(data);
    controller.show(ctx, { previewMode: systemShare.SharePreviewMode.DETAIL })
      .catch((e: BusinessError): void => {
        console.error('[ReaderPage] 调起分享面板失败: ' + `${e.code} ${e.message}`);
        ToastHelper.short('没有可用的分享应用，已改为复制');
        this.copyChapterLink();
      });
  }

  /**
   * 「分享」的降级路径：把同样的内容放进剪贴板。
   *
   * 只被 shareChapter 的 catch 和分享面板内的系统「复制」项覆盖不到的场景使用；
   * 不再单独做菜单入口（菜单里只有「分享」一项）。
   */
  private copyChapterLink(): void {
    const title: string = this.vm.chapterTitleAt(this.vm.chapterIndex);
    const name: string = this.vm.bookName;
    const url: string = this.vm.chapterUrlAt(this.vm.chapterIndex);
    if (title.length === 0 && url.length === 0) {
      ToastHelper.short('当前章节没有可复制的内容');
      return;
    }
    const head: string = [name, title].filter((s: string): boolean => s.length > 0).join(' · ');
    const payload: string = url.length > 0 ? `${head}\n${url}` : head;
    pasteboard.getSystemPasteboard()
      .setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, payload))
      .then((): void => {
        ToastHelper.short(url.length > 0 ? '章节链接已复制' : '书名与章节名已复制');
      })
      .catch((raw: ESObject): void => {
        console.error('[ReaderPage] 复制章节链接失败: ' + `${raw}`);
        ToastHelper.short('复制失败');
      });
  }

  /** 翻译面板内容 */
  @Builder
  dictSheetContent() {
    Column() {
      if (this.dictLoading) {
        Row() {
          LoadingProgress().width(22).height(22)
          Text('查询中…')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.vm.secondaryColor())
            .margin({ left: 8 })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 24, bottom: 24 })
      } else if (this.dictNoDictionary) {
        Column() {
          Text('还没有启用任何字典')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.vm.textColor())
          Text('到「我的 → 规则 → 字典规则」里启用或新建一条，再回来长按选中文字查词')
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.vm.secondaryColor())
            .textAlign(TextAlign.Center)
            .margin({ top: 6 })
        }
        .width('100%')
        .padding(24)
        .alignItems(HorizontalAlign.Center)
      } else if (this.dictEntries.length === 0) {
        Column() {
          Text(this.dictSummary)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.vm.textColor())
          ForEach(this.dictErrors, (e: string) => {
            Text(e)
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.vm.secondaryColor())
              .margin({ top: 4 })
          }, (e: string) => `dict-err-${e}`)
        }
        .width('100%')
        .padding(24)
        .alignItems(HorizontalAlign.Center)
      } else {
        List({ space: 10 }) {
          ForEach(this.dictEntries, (entry: DictEntryView, index: number) => {
            ListItem() {
              Column() {
                Row() {
                  Text(entry.word)
                    .fontSize(HMOS_FONT_BODY_L)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.vm.textColor())
                  if (entry.extra.length > 0) {
                    Text(entry.extra)
                      .fontSize(HMOS_FONT_BODY_S)
                      .fontColor(this.vm.secondaryColor())
                      .margin({ left: 8 })
                  }
                  Blank()
                  Text(entry.dictName)
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(this.vm.secondaryColor())
                }
                .width('100%')

                ForEach(entry.lines, (line: string, li: number) => {
                  Text(line)
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.vm.textColor())
                    .width('100%')
                    .margin({ top: 4 })
                }, (line: string, li: number) => `dict-${index}-${line}-${li}`)
              }
              .width('100%')
              .padding(10)
              .backgroundColor(this.vm.panelColor())
              .borderRadius(HMOS_RADIUS_SMALL)
              .alignItems(HorizontalAlign.Start)
            }
            .accessibilityGroup(true)
          }, (entry: DictEntryView, index: number) => `entry-${index}-${entry.dictName}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)

        // 失败信息不藏起来：部分字典失败时用户要能看到哪个失败了
        if (this.dictErrors.length > 0) {
          Text(this.dictErrors.join('；'))
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.vm.secondaryColor())
            .width('100%')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 6 })
        }
      }

      // 候选词：点一下换词重查（中文分词经常有歧义）
      if (this.dictCandidates.length > 1) {
        Row({ space: 8 }) {
          ForEach(this.dictCandidates, (cand: string) => {
            Text(cand)
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(cand === this.dictWord ? this.vm.accentColor() : this.vm.secondaryColor())
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .backgroundColor(this.vm.panelColor())
              .borderRadius(HMOS_RADIUS_SMALL)
              .onClick(() => {
                this.lookupWord(cand);
              })
              .hoverEffect(HoverEffect.Highlight)
          }, (cand: string) => `cand-${cand}`)
        }
        .width('100%')
        .margin({ top: 8 })
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, bottom: 16 })
  }

  @Builder
  translateSheetContent() {
    Column() {
      Row() {
        Text('目标语言')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.vm.secondaryColor())
        Blank()
        Select(TARGET_LANGUAGES.map((lang) => {
          const item: SelectOption = { value: lang.label };
          return item;
        }))
          .selected(clampTargetIndex(this.translateTarget))
          .value(targetLabelAt(this.translateTarget))
          .font({ size: 14 })
          // 输入框本体在阅读面板上 → 取阅读主题强调色；下拉弹层底色由系统按**应用**色模式决定，
          // 选项文字必须取应用色板，否则「App 深色 + 既白主题」时弹层是深底、选项字还是深色。
          .fontColor(this.vm.accentColor())
          .selectedOptionFontColor(ThemeTokens.current().primary)
          .optionFontColor(ThemeTokens.current().onSurface)
          .backgroundColor(this.vm.backgroundColor())
          .onSelect((index: number) => {
            this.translateTarget = clampTargetIndex(index);
            this.translateText = '';
            this.translateTip = '';
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
      .alignItems(VerticalAlign.Center)

      Row() {
        Button(this.translating ? '翻译中…' : '翻译本章')
          .buttonStyle(ButtonStyleMode.EMPHASIZED)
          .layoutWeight(1)
          .height(40)
          .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .enabled(!this.translating)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.translateChapter();
          })
        // 重新翻译（上游 retranslate_chapter）：清缓存后重跑，解决「结果没变化」
        Button('重新翻译')
          .buttonStyle(ButtonStyleMode.NORMAL)
          .layoutWeight(0.6)
          .height(40)
          .margin({ left: 10 })
          .enabled(!this.translating)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .onClick((): void => {
            this.retranslateChapter().catch((e: Error) => {
              this.translateTip = `重新翻译失败：${e.message}`;
            });
          })
      }
      .width('90%')
      .constraintSize({ maxWidth: HMOS_DIALOG_MAX_WIDTH })
      .margin({ top: 10 })

      if (this.translateTip.length > 0) {
        Text(this.translateTip)
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.vm.secondaryColor())
          .width('100%')
          .padding({ left: 16, right: 16, top: 8 })
          .lineHeight(17)
      }

      if (this.translateText.length > 0) {
        Scroll() {
          Column() {
            ForEach(splitTranslatedLines(this.translateText), (line: string, i: number) => {
              Text(line)
                .fontSize(HMOS_FONT_BODY_L)
                .fontColor(this.vm.textColor())
                .width('100%')
                .lineHeight(24)
                .margin({ bottom: 8 })
            }, (line: string, i: number) => `tr-${line}-${i}`)
            // 「保留原文」开启：译文下方以次要色显示原文，方便对照
            if (TranslationSettings.keepOriginal()) {
              Divider().margin({ top: 12, bottom: 12 })
              ForEach(this.vm.paragraphs, (line: string, i: number) => {
                Text(line)
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(this.vm.secondaryColor())
                  .width('100%')
                  .lineHeight(20)
                  .margin({ bottom: 6 })
              }, (line: string, i: number) => `orig-${line}-${i}`)
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 8, bottom: 16 })
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
        .margin({ top: 8 })
      } else {
        Blank()
      }
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
  }

  /**
   * 给当前章加书签。
   *
   * 书签列表页（pages/BookmarkPage）本来就有、BookmarkDao 也齐，唯独"在阅读中
   * 随手标记""这个动作没有入口 —— 之前只能退出阅读器去书签页，而书签页只能看不能建。
   *
   * 位置用 vm.durChapterPos（阅读器里唯一的章内进度口径，与续读定位同一个值）。
   */
  private async addBookmarkHere(): Promise<void> {
    if (this.vm.bookUrl.length === 0) {
      ToastHelper.short('书籍信息还没加载好，稍后再试');
      return;
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: BookmarkDao = new BookmarkDao(store);
      const mark: Bookmark = new Bookmark();
      mark.time = Date.now();
      mark.bookName = this.vm.bookName;
      mark.bookAuthor = this.vm.bookAuthor;
      mark.bookUrl = this.vm.bookUrl;
      mark.chapterIndex = this.vm.chapterIndex;
      // 存当前页的起始字符位置（不是 durChapterPos，翻页模式下它不更新）
      mark.chapterPos = this.currentPageCharPos();
      rlog('[BOOKMARK] save ch=' + this.vm.chapterIndex + ' page=' + this.pageIndex
        + ' pages=' + this.pages.length + ' pos=' + mark.chapterPos
        + ' durPos=' + this.vm.durChapterPos);
      mark.chapterName = this.vm.chapterTitle;
      // 书签正文摘要：取章首一段，方便在书签列表里认出是哪一处
      mark.bookText = this.vm.paragraphs.length > 0
        ? this.vm.paragraphs[0].substring(0, 60) : '';
      mark.content = '';
      await dao.insert(mark);
      ToastHelper.short(`已加书签：${this.vm.chapterTitle}`);
      this.menuVisible = false;
    } catch (raw) {
      const err = raw as Error;
      ToastHelper.short(`加书签失败：${err.message}`);
    }
  }

  /** 打开正文搜索（带上当前书，SearchContentPage 只认 bookUrl/bookName） */
  private openSearchContent(): void {
    if (this.vm.bookUrl.length === 0) {
      ToastHelper.short('书籍信息还没加载好，稍后再试');
      return;
    }
    const params: Record<string, ESObject> = {
      'bookUrl': this.vm.bookUrl,
      'bookName': this.vm.bookName
    };
    const options: router.RouterOptions = { url: 'pages/SearchContentPage', params: params };
    router.pushUrl(options).catch((raw: ESObject): void => {
      ToastHelper.short('打开搜索失败：' + `${raw}`);
    });
  }

  /* ══════════════ 页内朗读（会话 / 控制条 / 划线） ══════════════ */

  /**
   * 在阅读页内启动朗读（不再跳独立的播放页）。
   *
   * 会话复用 playback/ReadAloudWiring 的 ReadAloudSession —— 合成、缓存、预取、
   * 跨章都在那里，这里只做「页面绑定」：状态回调 → @State，位置回调 → 划线文本。
   */
  /**
   * 打开朗读播放页（沉浸式播放器）。
   *
   * 早先这里是「页内朗读」：会话、控制条、正文划线都在阅读页里完成，不跳页。
   * 现在改成跳独立播放页 —— 那边有封面、章节、进度和完整的传输控制，
   * 比在阅读页顶部挤一条控制条清楚得多。
   *
   * 页内朗读的实现没有删，改名保留在 `startInPageAloud()`（带正文划线和翻页跟读），
   * 将来若要回到「边看边听」直接改回调用它即可。
   *
   * 章节号带上（播放页从这一章开始）；段位置不传，从本章开头读更符合预期。
   */
  private openReadAloud(): void {
    if (this.vm.bookUrl.length === 0) {
      ToastHelper.short('书籍信息还没加载好，稍后再试');
      return;
    }
    const chapter: number = this.vm.chapterIndex;
    // 当前页第一段在章内的字符起点 —— 播放页据此「从当前页接着读」。
    // 段序号在这里算不出来（要等对方加载 + 切句），所以传字符偏移。
    // -1（该页没有可定位的段）时对方退回章首，不会读错位置。
    const charOffset: number = this.segRangeAt(this.pageIndex, 0)[0];
    router.pushUrl({
      url: 'pages/ReadAloudPage',
      params: { bookUrl: this.vm.bookUrl, chapterIndex: chapter, charOffset: charOffset }
    }).catch((raw: ESObject): void => {
      ToastHelper.short('打开朗读失败: ' + `${raw}`);
    });
  }

  private async startInPageAloud(): Promise<void> {
    if (this.vm.bookUrl.length === 0) {
      ToastHelper.short('书籍信息还没加载好，稍后再试');
      return;
    }
    if (this.aloudSession !== null) {
      // 已在朗读：菜单里的入口当「显示控制条」用，避免重复建会话（会双声）
      this.aloudPanelOpen = true;
      return;
    }
    const store: TtsEngineStore = TtsEngineStore.shared();
    await store.load();
    await store.ensureSystemEngine();
    const engine: TtsEngineConfig | null = store.selected();
    if (engine === null) {
      ToastHelper.short('还没有可用的朗读引擎，去「朗读设置」里选一个');
      return;
    }
    const listener: PageAloudListener = new PageAloudListener();
    listener.onStateCb = (state: ReadAloudState): void => {
      this.aloudPlaying = state === ReadAloudState.PLAYING;
      if (state === ReadAloudState.STOPPED) {
        this.aloudPlaying = false;
      }
      this.syncAloudMediaState(state);
    };
    listener.onPositionCb = (position: ReadAloudPosition): void => {
      // 章内精确区间：划线与翻页都以它为准，跨页切段也不失配。
      // 朗读的 start/end 基于「去图片标记的纯文本」，而阅读页分页/高亮用
      // vm.paragraphs.join('\n')（保留图片标记）当标尺 —— 含图片的章节里两套
      // 坐标会差一截。用当前朗读句在标尺里做文本匹配，换算成阅读页坐标。
      const mapped: [number, number] = this.aloudRangeToReader(position);
      this.aloudStart = mapped[0];
      this.aloudEnd = mapped[1];
      const hit: number = this.countAloudHits();
      rlog(`[ALOUD-POS] start=${position.start} end=${position.end} `
        + `pages=${this.pages.length} page=${this.pageIndex} hits=${hit} `
        + `text=${position.text.substring(0, 12)}`);
      this.pushAloudMediaMetadata(position.chapterTitle);
      // 跟读：朗读走到别的章/别的页时，阅读区跟过去，否则划线漂在看不见的地方
      this.followAloudPosition(position).catch((raw: ESObject): void => {
        console.warn('[ReaderPage] 跟读翻页失败: ' + `${raw}`);
      });
    };
    listener.onErrorCb = (message: string): void => {
      this.aloudError = TtsEngineStore.sanitize(message, engine);
      this.aloudPlaying = false;
    };
    listener.onChapterEndCb = (chapterIndex: number): void => {
      // 本章后停：播完立刻收停，别让自动下一章把用户已经睡着的夜里继续念下去。
      // 控制器在进下一章之前回调这里，所以 pause 就够（无需 stop）。
      if (this.sleepAtChapterEnd) {
        this.sleepAtChapterEnd = false;
        this.aloudSession?.pause();
        this.aloudError = '已播完' + ReadAloudText.chapterNumberText(chapterIndex) + '，定时到已暂停';
        return;
      }
      this.aloudError = '已播完' + ReadAloudText.chapterNumberText(chapterIndex) + '，继续下一章';
    };
    const session: ReadAloudSession = new ReadAloudSession(listener);
    this.aloudSession = session;
    this.cancelSleepTimer();
    this.aloudError = '';
    this.aloudStart = -1;
    this.aloudEnd = -1;
    const opened: boolean = await session.openBook(this.vm.bookUrl);
    if (!opened) {
      this.stopReadAloud();
      this.aloudError = session.lastError().length > 0 ? session.lastError() : '打开书籍失败';
      ToastHelper.short(this.aloudError);
      return;
    }
    this.aloudActive = true;
    this.aloudPanelOpen = true;
    // 恢复上次调过的音量（新会话 sink 默认 100%，不恢复会突然变回满音量）
    session.setVolume(this.aloudVolume);
    // 从**当前页首行**开始，而不是章节开头（原来是硬编码 segmentIndex = 0，
    // 表现就是「点朗读总是从本章第一句开始」）。段索引要等章节加载 + 切句才知道，
    // 所以走 startAt(章内字符偏移)，由 controller 内部换算。
    const readerOffset: number = this.charPosAtPageStart(this.pageIndex);
    // 阅读页标尺含图片标记，朗读正文不含 —— 反向换算，否则从错误位置起读
    const startOffset: number = AloudCoord.readerToAloud(this.vm.paragraphs, readerOffset);
    rlog(`[ALOUD-START] page=${this.pageIndex}/${this.pages.length - 1} `
      + `readerOffset=${readerOffset} aloudOffset=${startOffset}`);
    const started: boolean = await session.startAt(engine, this.vm.chapterIndex, startOffset,
      this.aloudSpeed, engine.defaultVoice());
    if (!started) {
      this.aloudError = session.lastError().length > 0 ? session.lastError() : '这一章没有可朗读的正文';
      this.aloudPlaying = false;
      return;
    }
    this.aloudPlaying = session.isPlaying();
    await this.setupAloudMedia();
  }

  /* ── 媒体会话：锁屏 / 耳机 / 通知中心的播控与后台保活 ── */

  /**
   * 建立并激活媒体会话。
   *
   * 这一步不是"顺手接个播控"：系统按「有没有活跃音频会话」判断能否在后台继续跑，
   * 只有 module.json5 的 audioPlayback 声明是不够的（实测熄屏后朗读会停）。
   */
  private async setupAloudMedia(): Promise<void> {
    if (this.aloudMedia.isActive()) {
      return;
    }
    const hooks: MediaSessionHooks = new MediaSessionHooks();
    hooks.onPlay = (): void => {
      if (!this.aloudPlaying) {
        this.toggleReadAloud();
      }
    };
    hooks.onPause = (): void => {
      if (this.aloudPlaying) {
        this.toggleReadAloud();
      }
    };
    hooks.onStop = (): void => {
      this.stopReadAloud();
    };
    hooks.onNext = (): void => {
      this.stepReadAloud(true);
    };
    hooks.onPrevious = (): void => {
      this.stepReadAloud(false);
    };
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const ok: boolean = await this.aloudMedia.start(context, hooks);
    if (!ok) {
      console.warn('[ReaderPage] 媒体会话建立失败: ' + this.aloudMedia.lastError());
      return;
    }
    this.aloudMediaChapter = '';
    await this.pushAloudMediaMetadata(this.vm.chapterTitle);
    await this.syncAloudMediaState(this.aloudPlaying ? ReadAloudState.PLAYING : ReadAloudState.IDLE);
  }

  /** 锁屏卡片标题（书名 + 章节名）；章节没变就不重复写 */
  private async pushAloudMediaMetadata(chapterTitle: string): Promise<void> {
    if (!this.aloudMedia.isActive() || chapterTitle.length === 0
      || chapterTitle === this.aloudMediaChapter) {
      return;
    }
    this.aloudMediaChapter = chapterTitle;
    await this.aloudMedia.setMetadata(this.vm.bookUrl, this.vm.bookName, chapterTitle);
  }

  /** 播放态同步到系统 */
  private async syncAloudMediaState(state: ReadAloudState): Promise<void> {
    if (!this.aloudMedia.isActive()) {
      return;
    }
    let mapped: MediaPlaybackState = MediaPlaybackState.STOPPED;
    if (state === ReadAloudState.PLAYING) {
      mapped = MediaPlaybackState.PLAYING;
    } else if (state === ReadAloudState.PAUSED) {
      mapped = MediaPlaybackState.PAUSED;
    }
    await this.aloudMedia.setState(mapped, 0, this.aloudSpeed);
  }

  /** 播放 / 暂停 */
  private async toggleReadAloud(): Promise<void> {
    const session: ReadAloudSession | null = this.aloudSession;
    if (session === null) {
      return;
    }
    await session.toggle();
    this.aloudPlaying = session.isPlaying();
  }

  /** 上一段 / 下一段 */
  private async stepReadAloud(forward: boolean): Promise<void> {
    const session: ReadAloudSession | null = this.aloudSession;
    if (session === null) {
      return;
    }
    if (forward) {
      await session.next();
    } else {
      await session.previous();
    }
    this.aloudPlaying = session.isPlaying();
  }

  /** 停止并清理（控制条的关闭按钮 / 页面销毁） */
  private stopReadAloud(): void {
    const session: ReadAloudSession | null = this.aloudSession;
    this.aloudSession = null;
    this.cancelSleepTimer();
    this.sleepPanelVisible = false;
    this.aloudActive = false;
    this.aloudPlaying = false;
    this.aloudPanelOpen = false;
    // 收纳态与拖拽偏移都复位：下次唤起朗读时控制条回到默认位置、默认展开，
    // 否则上一轮收起来的状态会一直延续，用户会以为「控制条不见了」
    this.aloudBarCollapsed = false;
    this.aloudBarOffsetX = 0;
    this.aloudBarOffsetY = 0;
    this.aloudStart = -1;
    this.aloudEnd = -1;
    if (session !== null) {
      session.stop();
      session.release().catch((raw: ESObject): void => {
        console.error('[ReaderPage] 释放朗读会话失败: ' + `${raw}`);
      });
    }
    this.aloudMediaChapter = '';
    // 只有确实没有朗读会话在用，才撤媒体会话。
    // 否则在播放页后台朗读时回到阅读页、这里一停就会把全局 session 干掉，
    // 系统卡片还在但点击无人接收。
    if (AloudSessionHolder.get() === null) {
      this.aloudMedia.destroy().catch((raw: ESObject): void => {
        console.error('[ReaderPage] 释放媒体会话失败: ' + `${raw}`);
      });
    }
  }

  /** 倍速调整（对下一段生效，与朗读页口径一致） */
  private onAloudSpeedChange(value: number): void {
    const next: number = value < 0.5 ? 0.5 : (value > 2.0 ? 2.0 : value);
    this.aloudSpeed = next;
    const session: ReadAloudSession | null = this.aloudSession;
    if (session !== null) {
      session.setSpeed(next);
    }
  }

  /** 音量调整：立即生效（与朗读页口径一致） */
  private onAloudVolumeChange(value: number): void {
    const next: number = value < 0 ? 0 : (value > 1 ? 1 : value);
    this.aloudVolume = next;
    const session: ReadAloudSession | null = this.aloudSession;
    if (session !== null) {
      session.setVolume(next);
    }
  }

  /* ── 章节切换 + 定时关闭（从旧朗读页移植到页内控制条）── */

  /**
   * 上/下一章：停掉当前会话 → 用新 chapterIndex 重新 start（复用 start 的章定位），
   * 成功后把阅读区也切到该章并重排，保证页内划线/翻页跟着新章走。
   */
  private async switchAloudChapter(delta: number): Promise<void> {
    const session: ReadAloudSession | null = this.aloudSession;
    if (session === null) {
      return;
    }
    const total: number = session.getChapterSource().chapterCount();
    const target: number = this.vm.chapterIndex + delta;
    if (target < 0) {
      ToastHelper.short('已经是第一章');
      return;
    }
    if (total > 0 && target >= total) {
      ToastHelper.short('已经是最后一章');
      return;
    }
    const store: TtsEngineStore = TtsEngineStore.shared();
    const engine: TtsEngineConfig | null = store.selected();
    if (engine === null) {
      return;
    }
    session.stop();
    const ok: boolean = await session.start(engine, target, 0, this.aloudSpeed, engine.defaultVoice());
    if (!ok) {
      const message: string = session.lastError();
      ToastHelper.short(message.length > 0 ? message : '切换章节失败');
      return;
    }
    session.setVolume(this.aloudVolume);
    // 阅读区跟随：loadChapter 只换数据，必须补 afterChapterLoaded 才会重新分页
    await this.vm.loadChapter(target, false);
    this.afterChapterLoaded();
    this.aloudPlaying = session.isPlaying();
    this.aloudMediaChapter = '';
    await this.pushAloudMediaMetadata(this.vm.chapterTitle);
  }

  /** 分钟模式：minutes 分钟后暂停；0 = 取消 */
  private startSleepTimer(minutes: number): void {
    this.cancelSleepTimer();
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
        this.aloudSession?.pause();
        this.aloudPlaying = false;
        ToastHelper.short('定时到，已暂停朗读');
      }
    }, 1000);
    ToastHelper.short(`${minutes} 分钟后暂停`);
  }

  /** 章节模式：播完当前章暂停 */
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
    this.sleepAtChapterEnd = false;
  }

  /** 定时按钮文案：倒计时 / 本章后停 / 定时 */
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

  /** 朗读设置统一归口到「语音设置」：引擎、音色池、多角色、BGM、音效都在同一处 */
  private openAloudSettings(): void {
    router.pushUrl({ url: 'pages/VoiceSettingsPage' }).catch((raw: ESObject): void => {
      ToastHelper.short('打开语音设置失败：' + `${raw}`);
    });
  }

  /**
   * 朗读位置 → 阅读页位置（跟读）。
   *
   * 只在「朗读的那一段不在当前页」时才翻，避免用户手动翻到别处看时被强行拽回。
   * 跨章时先切章再定位（loadChapter 只换数据，必须补 afterChapterLoaded 才会重新分页）。
   */
  private async followAloudPosition(position: ReadAloudPosition): Promise<void> {
    if (position.start < 0) {
      return;
    }
    // 刚被手动翻页同步过：这段时间内的 position 回调由同步本身引起，不能再拿来翻页，
    // 否则「新页首行的段起始于上一页」会让阅读区在两页之间来回震荡
    if (Date.now() < this.aloudSyncUntil) {
      rlog(`[ALOUD-FOLLOW] suppressed start=${position.start}`);
      return;
    }
    if (position.chapterIndex >= 0 && position.chapterIndex !== this.vm.chapterIndex) {
      await this.vm.loadChapter(position.chapterIndex, false);
      this.afterChapterLoaded();
    }
    // 用朗读段的章内起点精确算页号：不能用「段首位置」，因为分页器会切开长段落，
    // 段首还在上一页时算出的页号 == 当前页，会直接 return，导致读到下一页却不翻页。
    // position.start 是 SpeechSplitter 在「段落.join('\n')」上的偏移，与分页坐标系一致。
    const page: number = this.pageIndexAtCharPos(position.start);
    rlog(`[ALOUD-FOLLOW] start=${position.start} targetPage=${page} curPage=${this.pageIndex}`);
    if (page === this.pageIndex) {
      return;
    }
    this.pageIndex = page;
    this.contentTick++;
    // 每页内容是独立的一屏（Scroll 里只放当前页），所以翻页后是滚回 0，
    // 不是滚到 page*viewportHeight —— 后者会把新页滚出可视区，顶部出现半截文字。
    this.defer(40, (): void => {
      this.pageScroller.scrollTo({ xOffset: 0, yOffset: 0 });
    });
  }

  /* ══════════════ 页内朗读 UI ══════════════ */

  /** 浮动朗读按钮（可拖动；点一下展开控制条） */
  @Builder
  aloudFab() {
    Column() {
      HIcon({
        name: this.aloudPlaying ? 'pause' : 'play',
        iconSize: 24,
        // 强调色上的图标按强调色亮度自动取深/浅（亮橙 accent 配白图标只有 2:1）
        color: SemanticColors.onAccent(this.vm.accentColor())
      })
    }
    .width(56)
    .height(56)
    .borderRadius(HMOS_RADIUS_FULL)
    .backgroundColor(this.vm.accentColor())
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .shadow({ radius: 8, color: Md3ColorScheme.withAlpha(ThemeTokens.current().scrim, 0.5) })
    .position({ x: this.fabX(), y: this.fabY() })
    .onClick((): void => {
      // 拖完松手会补发一次 click，不拦的话「拖到新位置」会顺手把控制条开关一次
      if (Date.now() - this.fabDragEndAt < 300) {
        return;
      }
      // FAB 是控制条的收起/展开开关，但必须区分三态，不能简单取反 panelOpen：
      //   关闭态(panelOpen=false)  → 展开
      //   收缩态(collapsed=true)   → 展开（此时 panelOpen 仍为 true，
      //                               取反会把整个控制条关掉，真机 12-02 踩过）
      //   展开态                   → 收成一条（不是关闭，FAB 还在才能再次展开）
      if (!this.aloudPanelOpen) {
        this.aloudPanelOpen = true;
        this.setAloudCollapsed(false);
      } else if (this.aloudBarCollapsed) {
        this.setAloudCollapsed(false);
      } else {
        this.setAloudCollapsed(true);
      }
      // 用户主动操作 → 清掉连翻计数，避免刚展开就被下一次翻页收走
      this.shrinkDecision.reset();
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(
      PanGesture({ fingers: 1 })
        .onActionStart((): void => {
          this.fabStartX = this.fabOffsetX;
          this.fabStartY = this.fabOffsetY;
        })
        .onActionUpdate((event: GestureEvent): void => {
          this.fabOffsetX = this.fabStartX + event.offsetX;
          this.fabOffsetY = this.fabStartY + event.offsetY;
        })
        .onActionEnd((): void => {
          this.clampFab();
          this.fabDragEndAt = Date.now();
        })
        .onActionCancel((): void => {
          this.clampFab();
          this.fabDragEndAt = Date.now();
        })
    )
  }

  /**
   * 朗读条锚点（贴底栏 + 菜单让位）。
   * 每次重算一个轻量对象，纯计算无副作用；放在方法里而不是 @State，
   * 因为视口/菜单/拖拽任一变化都会触发 build 重跑，不需要额外缓存。
   */
  private barAnchor(): ReaderBarAnchor {
    const width: number = this.viewportWidth > 0 ? this.viewportWidth : FALLBACK_VIEWPORT_WIDTH;
    const height: number = this.viewportHeight > 0 ? this.viewportHeight : 800;
    // 信息条高度：top 6 + bottom 2 + 字号行高约 16 ≈ 24；菜单面板 = 底栏工具行 + 进度行
    const infoBar: number = 24;
    const menuPanel: number = BOTTOM_BAR_HEIGHT + 12;
    return new ReaderBarAnchor(width, height, this.navInsetVp(), infoBar, menuPanel,
      this.isHalfFolded());
  }

  /** 浮动按钮 x（贴右边，可拖） */
  private fabX(): number {
    return this.barAnchor().fabX(this.fabOffsetX);
  }

  /** 浮动按钮 y（贴底栏上沿；菜单展开时让出整个面板，收起时只让出信息条） */
  private fabY(): number {
    return this.barAnchor().fabY(this.menuVisible, this.fabOffsetY);
  }

  /** 拖出边界后夹回来（不夹会让按钮拖丢，用户找不回来） */
  private clampFab(): void {
    const width: number = this.viewportWidth > 0 ? this.viewportWidth : FALLBACK_VIEWPORT_WIDTH;
    const height: number = this.viewportHeight > 0 ? this.viewportHeight : 800;
    const minX: number = -width + 56 + 32;
    const maxX: number = -16;
    if (this.fabOffsetX > maxX) {
      this.fabOffsetX = maxX;
    }
    if (this.fabOffsetX < minX) {
      this.fabOffsetX = minX;
    }
    // 纵向相对「贴底栏的初始 y」夹取：上方不越过状态栏，下方不沉到导航条里。
    // 旧实现按 height*0.62 算，锚点改贴底栏后会把按钮夹回屏幕中下部。
    const baseY: number = this.barAnchor().fabY(this.menuVisible, 0);
    const minY: number = 60 - baseY;
    const maxY: number = height - this.navInsetVp() - 56 - baseY;
    if (this.fabOffsetY > maxY) {
      this.fabOffsetY = maxY;
    }
    if (this.fabOffsetY < minY) {
      this.fabOffsetY = minY;
    }
  }

  /** 朗读控制条（展开态 = 标题栏 + 全部控件；收纳态 = 只剩标题栏） */
  @Builder
  aloudControlBar() {
    Column({ space: 8 }) {
      // ── 标题栏：兼作拖拽区（对齐文档里「拖拽区」的做法，纯应用内实现）──
      Row({ space: 6 }) {
        HIcon({ name: 'drag_handle', iconSize: 16, color: Md3ColorScheme.withAlpha(this.vm.secondaryColor(), 0.7) })
        Text(this.aloudError.length > 0 ? this.aloudError : this.aloudStatusText())
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.aloudError.length > 0 ? ThemeTokens.current().error : this.vm.secondaryColor())
          .layoutWeight(1)
          .maxLines(this.aloudBarCollapsed ? 1 : 2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        this.aloudHeaderButton(this.aloudBarCollapsed ? 'expand_more' : 'expand_less',
          this.vm.secondaryColor(), this.aloudBarCollapsed ? '展开控制条' : '收起控制条',
          (): void => {
            if (Date.now() - this.aloudBarDragEndAt < 300) {
              return;
            }
            this.setAloudCollapsed(!this.aloudBarCollapsed);
            if (!this.aloudBarCollapsed) {
              this.shrinkDecision.reset();
            }
          })
        this.aloudHeaderButton('close', this.vm.accentColor(), '停止朗读', (): void => {
          if (Date.now() - this.aloudBarDragEndAt < 300) {
            return;
          }
          this.stopReadAloud();
        })
      }
      .width('100%')
      .height(ALOUD_HEADER_BTN_SIZE)
      .alignItems(VerticalAlign.Center)
      .gesture(
        PanGesture({ fingers: 1 })
          .onActionStart((): void => {
            this.aloudBarStartX = this.aloudBarOffsetX;
            this.aloudBarStartY = this.aloudBarOffsetY;
          })
          .onActionUpdate((event: GestureEvent): void => {
            this.aloudBarOffsetX = this.aloudBarStartX + event.offsetX;
            this.aloudBarOffsetY = this.aloudBarStartY + event.offsetY;
          })
          .onActionEnd((): void => {
            this.clampAloudBar();
            this.aloudBarDragEndAt = Date.now();
          })
          .onActionCancel((): void => {
            this.clampAloudBar();
            this.aloudBarDragEndAt = Date.now();
          })
      )

      if (!this.aloudBarCollapsed) {
      Row({ space: 4 }) {
        this.aloudBarButton('prev', (): void => {
          this.stepReadAloud(false);
        })
        this.aloudBarButton('play', (): void => {
          this.toggleReadAloud();
        })
        this.aloudBarButton('next', (): void => {
          this.stepReadAloud(true);
        })
        this.aloudBarButton('settings', (): void => {
          this.openAloudSettings();
        })
        Blank()
      }
      .width('100%')

      Row() {
        Text('语速')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.vm.secondaryColor())
        AppSlider({
          value: $aloudSpeed,
          min: 0.5,
          max: 2.0,
          step: 0.1,
          showBubble: false,
          colors: this.readerControlColors(),
          onChange: (e: SliderChangeEvent): void => {
            this.onAloudSpeedChange(e.value);
          },
        })
          .layoutWeight(1)
        Text(this.aloudSpeed.toFixed(1) + 'x')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.vm.accentColor())
      }
      .width('100%')

      Row() {
        Text('音量')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.vm.secondaryColor())
        AppSlider({
          value: $aloudVolume,
          min: 0,
          max: 1,
          step: 0.05,
          showBubble: false,
          colors: this.readerControlColors(),
          onChange: (e: SliderChangeEvent): void => {
            this.onAloudVolumeChange(e.value);
          },
        })
          .layoutWeight(1)
        Text(Math.round(this.aloudVolume * 100) + '%')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.vm.accentColor())
      }
      .width('100%')

      // 章节导航 + 定时（旧独立朗读页的 chapterBar，移植到页内控制条）
      Row({ space: 6 }) {
        Text('上一章')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.vm.secondaryColor())
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .padding({ top: 6, bottom: 6 })
          .borderRadius(HMOS_RADIUS_SMALL)
          .backgroundColor(this.vm.dividerColor())
          .onClick((): void => {
            this.switchAloudChapter(-1);
          })
          .hoverEffect(HoverEffect.Highlight)
        Text(this.sleepButtonText())
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.sleepRemainMs > 0 || this.sleepAtChapterEnd
            ? this.vm.accentColor() : this.vm.secondaryColor())
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .padding({ top: 6, bottom: 6 })
          .borderRadius(HMOS_RADIUS_SMALL)
          .backgroundColor(this.sleepRemainMs > 0 || this.sleepAtChapterEnd
            ? this.vm.dividerColor() : this.vm.backgroundColor())
          .onClick((): void => {
            this.sleepPanelVisible = !this.sleepPanelVisible;
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('下一章')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.vm.secondaryColor())
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .padding({ top: 6, bottom: 6 })
          .borderRadius(HMOS_RADIUS_SMALL)
          .backgroundColor(this.vm.dividerColor())
          .onClick((): void => {
            this.switchAloudChapter(1);
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')

      if (this.sleepPanelVisible) {
        Row({ space: 6 }) {
          Text('15 分')
            .fontSize(HMOS_FONT_BODY_S).fontColor(this.vm.accentColor()).layoutWeight(1)
            .textAlign(TextAlign.Center).padding({ top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_SMALL).backgroundColor(this.vm.dividerColor())
            .onClick((): void => { this.startSleepTimer(15); }).hoverEffect(HoverEffect.Highlight)
          Text('30 分')
            .fontSize(HMOS_FONT_BODY_S).fontColor(this.vm.accentColor()).layoutWeight(1)
            .textAlign(TextAlign.Center).padding({ top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_SMALL).backgroundColor(this.vm.dividerColor())
            .onClick((): void => { this.startSleepTimer(30); }).hoverEffect(HoverEffect.Highlight)
          Text('60 分')
            .fontSize(HMOS_FONT_BODY_S).fontColor(this.vm.accentColor()).layoutWeight(1)
            .textAlign(TextAlign.Center).padding({ top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_SMALL).backgroundColor(this.vm.dividerColor())
            .onClick((): void => { this.startSleepTimer(60); }).hoverEffect(HoverEffect.Highlight)
          Text('本章后停')
            .fontSize(HMOS_FONT_BODY_S).fontColor(this.vm.accentColor()).layoutWeight(1)
            .textAlign(TextAlign.Center).padding({ top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_SMALL).backgroundColor(this.vm.dividerColor())
            .onClick((): void => { this.startSleepAtChapterEnd(); }).hoverEffect(HoverEffect.Highlight)
          if (this.sleepRemainMs > 0 || this.sleepAtChapterEnd) {
            Text('取消')
              .fontSize(HMOS_FONT_BODY_S).fontColor(ThemeTokens.current().error).layoutWeight(1).textAlign(TextAlign.Center).padding({ top: 4, bottom: 4 })
              .borderRadius(HMOS_RADIUS_SMALL).backgroundColor(this.vm.dividerColor())
              .onClick((): void => {
                this.cancelSleepTimer();
                this.sleepPanelVisible = false;
                ToastHelper.short('已取消定时关闭');
              })
              .hoverEffect(HoverEffect.Highlight)
          }
        }
        .width('100%')
      }
      } // end if (!aloudBarCollapsed)
    }
    .width(this.aloudBarWidth())
    .padding(this.aloudBarCollapsed ? 10 : 12)
    // 半透明底 + 胶囊圆角 + 同规格投影。
    // ⚠ 这里**不再**调 .systemMaterial()：沉浸光感的普通组件只在
    //   Navigation/NavDestination 标题栏、或 barPosition=BarPosition.End 的 Tabs
    //   底部页签栏里生效；阅读器这条是内容区里自绘的浮条，系统会直接忽略
    //   （日志 Material inactive: out of scope），之前「真机是一块实色板」的结论
    //   其实是位置不合法，不是透明度不够。0.97 的底色是为了挡住正文透出形成重影。
    .backgroundColor(Md3ColorScheme.withAlpha(this.vm.panelColor(), 0.97))
    .borderRadius(HMOS_RADIUS_BUTTON)
    .border({ width: 1, color: Md3ColorScheme.withAlpha(this.vm.dividerColor(), 0.5) })
    .shadow({ radius: 20, color: SemanticColors.shadow(ThemeTokens.current()), offsetX: 0, offsetY: -4 })
    .clip(true)
    .position({ x: this.aloudBarX(), y: this.aloudBarY() })
  }

  /**
   * 控制条里的方形图标按钮。
   *
   * 传的是 kind 而不是显示图标名：@Builder 的**值参数不参与刷新**，
   * 把 icon 名直接传进来时播放/暂停图标永远停在初始那个（真机踩过）。
   * 所以 kind 只用来选按钮身份，真正取值在 builder 内部读 this.aloudPlaying。
   */
  @Builder
  aloudBarButton(kind: string, action: () => void) {
    Stack() {
      HIcon({
        name: kind === 'play' ? (this.aloudPlaying ? 'pause' : 'play')
          : (kind === 'prev' ? 'skip_previous'
            : (kind === 'next' ? 'skip_next' : 'settings')),
        iconSize: 20,
        color: this.vm.textColor()
      })
    }
    .width(ALOUD_BTN_SIZE)
    .height(ALOUD_BTN_SIZE)
    // 不加深色圆底：标题栏的收起/关闭、更多菜单行都是裸图标，
    // 这里加圆会让一排里只有这四个像「按钮」，风格割裂（真机 12-02 用户反馈）。
    // Stack 保留 44vp 尺寸作为点击热区，视觉上是裸图标。
    .onClick(action).hoverEffect(HoverEffect.Highlight)
  }

  /**
   * 控制条标题栏的图标按钮（收起/展开/关闭）。
   *
   * label 是读屏语义：图标名是动态的（展开/收起是同一个按钮的两种状态），
   * 写死成图标名会让读屏念出 "expand_more"。语义必须跟着状态走。
   */
  @Builder
  aloudHeaderButton(icon: string, tint: ResourceColor, label: string, action: () => void) {
    Stack() {
      HIcon({ name: icon, iconSize: 18, color: tint })
    }
    .width(ALOUD_HEADER_BTN_SIZE)
    .height(ALOUD_HEADER_BTN_SIZE)
    .borderRadius(ALOUD_HEADER_BTN_SIZE / 2)
    .accessibilityDescription(label)
    .onClick(action).hoverEffect(HoverEffect.Highlight)
  }

  /** 控制条 y：贴底栏、优先放按钮上方；空间不够挪到下方。再叠加用户拖拽的偏移 */
  private aloudBarY(): number {
    return this.barAnchor().barY(this.menuVisible, this.aloudBarCollapsed,
      this.sleepPanelVisible, this.fabOffsetY, this.aloudBarOffsetY);
  }

  /** 控制条 x：默认贴左；菜单展开且控制条展开时向右让位，避免压住工具行 */
  private aloudBarX(): number {
    return this.barAnchor().barX(this.menuVisible, this.aloudBarCollapsed, this.aloudBarOffsetX);
  }

  /** 控制条宽度：两侧留边，宽屏下不无限拉宽 */
  private aloudBarWidth(): number {
    return this.barAnchor().barWidth();
  }

  /** 标题栏状态文案：收纳成一条时也要能看出在朗读什么 */
  private aloudStatusText(): string {
    if (!this.aloudPlaying) {
      return '已暂停';
    }
    const sped: string = this.aloudSpeed.toFixed(1) + 'x';
    if (this.aloudBarCollapsed) {
      return '正在朗读 · ' + sped;
    }
    return '正在朗读';
  }

  /**
   * 控制条拖出边界后夹回来。
   *
   * 与 clampFab 同一套思路：不夹的话拖丢了用户找不回来。区别是控制条更宽
   * （页宽 − 32），所以横向可移动范围比按钮小得多。
   */
  private clampAloudBar(): void {
    const width: number = this.viewportWidth > 0 ? this.viewportWidth : FALLBACK_VIEWPORT_WIDTH;
    const height: number = this.viewportHeight > 0 ? this.viewportHeight : 800;
    const barWidth: number = width - 32;
    // 左边最小只能到 16 −（barWidth − 32），保证至少 32vp 留在屏内
    const minX: number = -(barWidth - 32);
    const maxX: number = 16;
    if (this.aloudBarOffsetX > maxX) {
      this.aloudBarOffsetX = maxX;
    }
    if (this.aloudBarOffsetX < minX) {
      this.aloudBarOffsetX = minX;
    }
    // 纵向相对「贴底栏的初始 y」夹取，保证控制条整条留在屏内。
    const baseY: number = this.barAnchor().barY(this.menuVisible, this.aloudBarCollapsed,
      this.sleepPanelVisible, this.fabOffsetY, 0);
    const barHeight: number = this.barAnchor().barHeight(this.aloudBarCollapsed, this.sleepPanelVisible);
    const minY: number = 60 - baseY;
    const maxY: number = height - this.navInsetVp() - barHeight - baseY;
    if (this.aloudBarOffsetY > maxY) {
      this.aloudBarOffsetY = maxY;
    }
    if (this.aloudBarOffsetY < minY) {
      this.aloudBarOffsetY = minY;
    }
  }

  private openToc(): void {
    this.sheetMode = 1;
    this.sheetVisible = true;
    // 目录定位到当前章所在页（每页 41 章），翻页按钮可浏览全部
    this.tocPageStart = Math.max(0, Math.min(
      this.currentChapterIndex() - TOC_WINDOW_HALF,
      Math.max(0, this.vm.chapterCount - TOC_PAGE_SIZE)));
    this.refreshSourceEnabled();
    this.loadBookMarks();
  }

  /**
   * 载入本书书签。
   *
   * 之前书签只能加不能看 —— 检查过 pages/BookmarkPage 和 BookmarkDao 都在，
   * 少的是「在阅读中就地翻书签」这条入口，只能退出阅读器去书签页。
   * 这里挂到目录弹窗的第二个页签上，与上游把书签放在目录里的做法一致。
   */
  private loadBookMarks(): void {
    if (this.vm.bookUrl.length === 0) {
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore): void => {
      const dao: BookmarkDao = new BookmarkDao(store);
      dao.byBook(this.vm.bookName, this.vm.bookAuthor).then((list: Bookmark[]): void => {
        this.bookMarks = list;
      }).catch((raw: ESObject): void => {
        console.error('[ReaderPage] 读取书签失败: ' + `${raw}`);
      });
    }).catch((raw: ESObject): void => {
      console.error('[ReaderPage] 打开书签库失败: ' + `${raw}`);
    });
  }

  /**
   * 删除一条书签。
   *
   * 阅读页的书签弹层原来只能看和跳，删不掉 —— 加错了书签只能去书签页处理。
   * 这里按主键 time 删，删完立刻重载列表（弹层里的计数也跟着变）。
   */
  private deleteBookmark(mark: Bookmark): void {
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      const dao: BookmarkDao = new BookmarkDao(store);
      return dao.deleteByTime(mark.time);
    }).then((): void => {
      this.loadBookMarks();
      ToastHelper.short('已删除书签');
      rlog('[BOOKMARK] delete ch=' + mark.chapterIndex + ' time=' + mark.time);
    }).catch((raw: ESObject): void => {
      ToastHelper.short('删除失败：' + `${raw}`);
      console.warn('[BOOKMARK] 删除失败: ' + `${raw}`);
    });
  }

  /** 跳到书签所在位置 */
  private jumpToBookmark(mark: Bookmark): void {
    rlog('[BOOKMARK] tap ch=' + mark.chapterIndex + ' pos=' + mark.chapterPos
      + ' cur=' + this.vm.chapterIndex + ' chapters=' + this.vm.chapterCount);
    this.sheetVisible = false;
    this.menuVisible = false;
    this.vm.jumpToChapterPos(mark.chapterIndex, mark.chapterPos)
      .then((ok: boolean): void => {
        rlog('[BOOKMARK] jump result=' + ok + ' now=' + this.vm.chapterIndex
          + ' err=' + this.vm.errorText);
        // 必须重排：jumpToChapterPos 只换数据，不重新分页也不更新 contentHeight，
        // 漏了这一步就是「章号变了但页面还是原来那屏」。
        // 目录点击跳转的 pickChapter 一直有这一步，书签这边先前漏掉了。
        this.afterChapterLoaded();
        // 按书签的字符位置落到具体页。jumpToChapterPos 只把位置写进 durChapterPos，
        // 页号得自己换算 —— 少了这一步，书签一律显示成章首第 1 页。
        this.pageIndex = this.pageIndexAtCharPos(mark.chapterPos);
        // 再显式踢一次重建：主层 ForEach 认的是 vm 的内部字段，不会自动响应
        this.contentTick++;
        // 重建后 Scroll 是新的实例，等它挂上去再滚到目标页
        const targetOffset: number = this.pageIndex * this.viewportHeight;
        this.defer(60, (): void => {
          this.pageScroller.scrollTo({ xOffset: 0, yOffset: targetOffset });
        });
        this.statusText = this.vm.errorText;
        if (!ok) {
          ToastHelper.short('书签位置已失效，已停在本章开头');
        }
      })
      .catch((raw: ESObject): void => {
        console.error('[BOOKMARK] jump failed: ' + `${raw}`);
        ToastHelper.short('跳转失败：' + `${raw}`);
      });
  }

  /** 打开阅读设置（系统半模态） */
  private openSettings(): void {
    this.sheetMode = 2;
    this.sheetVisible = true;
  }

  /** 关闭半模态 */
  private closeSheet(): void {
    this.sheetVisible = false;
  }

  /** 目录点击 */
  private async pickChapter(index: number): Promise<void> {
    this.closeSheet();
    await this.vm.jumpToChapter(index);
    this.afterChapterLoaded();
  }

  /** 字号 ± */
  /**
   * 节流重排：滑杆 onDrag 会连续回调，每次整章重新分页会卡顿，
   * 停手 150ms 后统一排一次。
   */
  private repaginateDebounced(): void {
    if (this.repaginateTimer !== -1) {
      clearTimeout(this.repaginateTimer);
    }
    this.repaginateTimer = setTimeout((): void => {
      this.repaginateTimer = -1;
      this.repaginate(true);
      this.contentHeight = this.totalPages() * this.viewportHeight;
    }, 150);
  }

  private async changeFontSize(step: number): Promise<void> {
    // 字号变了每页能放的字就变了，必须重排（保住百分比位置）。
    // 调字号时用户习惯连点（调到舒服为止），同步整章重排会一路顿挫 ——
    // 所以走节流，停手 150ms 后统一排一次（contentHeight 在节流回调里同步）。
    try {
      await this.vm.stepFontSize(step);
    } catch (raw) {
      console.warn('[Reader] setFontSize failed: ' + `${raw}`);
    }
    this.repaginateDebounced();
  }

  /** 繁简切换（VM 内部会重算段落，保持章节与位置） */
  private async changeChineseConvert(type: number): Promise<void> {
    try {
      await this.vm.setChineseConvert(type);
    } catch (raw) {
      console.warn('[Reader] setChineseConvert failed: ' + `${raw}`);
    }
    // 繁简转换会改字数，分页要重算
    this.repaginate(true);
    this.contentHeight = this.totalPages() * this.viewportHeight;
  }

  /** 主题切换 */
  private async changeTheme(mode: number): Promise<void> {
    try {
      await this.vm.setThemeMode(mode);
    } catch (raw) {
      console.warn('[Reader] setThemeMode failed: ' + `${raw}`);
    }
    // 第四层③：切到/切离深色主题时，「跟随深色」的护眼要立即重算，
    // 不能等下一分钟定时器才生效（用户反馈主题切了护眼却没跟上）
    this.refreshEyeActive();
    this.syncEyeTimer();
  }

  /** 字体切换 */
  private async changeFontFamily(family: string): Promise<void> {
    try {
      await this.vm.setFontFamily(family);
    } catch (raw) {
      console.warn('[Reader] setFontFamily failed: ' + `${raw}`);
    }
  }

  /* ─────────────────────────── 取值（绑定用） ─────────────────────────── */

  /** 主题档位列表（设置面板循环渲染） */
  private themeModes(): ReaderThemeMode[] {
    return ReaderTheme.modes();
  }

  private themeLabel(mode: ReaderThemeMode): string {
    return ReaderTheme.displayName(mode);
  }

  /** 主题色块颜色：直接用该档位的正文背景色 */
  private themeSwatch(mode: ReaderThemeMode): number {
    return ReaderTheme.palette(mode).background;
  }

  /** 该主题是否深色（色块描边用） */
  private themeIsDark(mode: ReaderThemeMode): boolean {
    return ReaderTheme.isDark(mode);
  }

  /** 目录翻页页码文案，如「21-41 / 101」 */
  private tocPageLabel(): string {
    const total: number = this.vm.chapterCount;
    if (total === 0) {
      return '0 / 0';
    }
    const from: number = this.tocPageStart + 1;
    const to: number = Math.min(total, this.tocPageStart + TOC_PAGE_SIZE);
    return `${from}-${to} / ${total}`;
  }

  /** 当前章的绝对序号（目录高亮用） */
  private currentChapterIndex(): number {
    return this.vm.chapterIndex;
  }

  /** 段落间距（含最小补偿） */
  private paragraphGap(): number {
    return this.vm.paragraphGap() > PARAGRAPH_MIN_GAP ? this.vm.paragraphGap() : PARAGRAPH_MIN_GAP;
  }

  /** 是否展示错误态 */
  private showError(): boolean {
    if (this.bootTimedOut) {
      return true;
    }
    if (this.vm.errorText.length > 0) {
      return true;
    }
    // 兜底：加载已结束但仍无正文 → 不能永远停在「正在加载正文…」
    return !this.vm.pageLoading && this.vm.paragraphs.length === 0;
  }

  /** 错误/加载提示文案（空正文兜底给明确提示，不改 @State 避免重渲染） */
  private statusMessage(): string {
    return this.statusMessageBase();
  }

  private statusMessageBase(): string {
    if (this.statusText.length > 0) {
      return this.statusText;
    }
    if (this.vm.errorText.length > 0) {
      return this.vm.errorText;
    }
    if (this.bootTimedOut) {
      return '加载超时：书源响应过慢或规则失效，请换源或检查网络';
    }
    if (this.showError()) {
      return this.vm.chapterCount === 0 ? '目录为空：本地文件未解析或书源目录规则失效' : '本书没有可阅读的正文：本地文件缺失或章节区间无效';
    }
    return '正在加载正文…';
  }

  /** 正文其实是漫画（书源类型标错）→ 切到漫画阅读器继续看 */
  private switchToMangaReader(): void {
    router.replaceUrl({
      url: 'pages/MangaReaderPage',
      params: { bookUrl: this.vm.bookUrl, chapterIndex: this.vm.chapterIndex }
    });
  }

  /** 底部进度条当前值（0..100，按全书进度） */
  private progressValue(): number {
    return this.vm.bookPercent() * 100;
  }

  /* ─────────────────────────── 视图 ─────────────────────────── */


  /* ───────── 系统组件：Navigation 标题栏 + bindSheet 半模态 ───────── */

  /**
   * 阅读页半模态（目录/设置/翻译/词典/更多）统一使用不透明阅读面板色实底，不接 systemMaterial：
   * 真机实测强制深色 App + 浅色阅读主题下，传 systemMaterial 会让系统 SheetPage 底色变成
   * 深色系弹窗色（#202224）且 materialColor 叠色不提亮，导致深底压深色文字。
   * 直接用不透明 panelColor（withAlpha 置 alpha=1，避免半透明叠到正文上），与 vm 文字色严格同源。
   */
  private sheetRootColor(): number {
    return Md3ColorScheme.withAlpha(this.vm.panelColor(), 1);
  }

  /**
   * 目录条目底色：材质生效时非当前章透明，让整块面板统一是同一张毛玻璃；
   * 当前章保留 accent 高亮（选中态必须能一眼认出）。材质关闭时沿用原不透明底色。
   * 高亮底色取阅读主题 accent 的 20%（= ReaderPalette.selectionBackground 同一口径），
   * 不再写死冷蓝 —— 目录与阅读主题同源，换主题不会串色。
   */
  private tocItemColor(active: boolean): number {
    if (active) {
      // 高亮底色用带 alpha 的颜色，不用 Row.opacity —— 后者会把整行文字一起淡化
      return Md3ColorScheme.withAlpha(this.vm.accentColor(), 0.20);
    }
    return this.sheetRootColor();
  }

  /** 目录浮层前景/次级/强调色：全部取阅读主题 palette，与正文、设置面板同源 */
  private tocFg(): number {
    return this.vm.textColor();
  }

  private tocSecondary(): number {
    return this.vm.secondaryColor();
  }

  private tocAccent(): number {
    return this.vm.accentColor();
  }

  /**
   * 阅读主题派生的子控件色板（朗读语速/音量滑条、正文加载/错误视图用）：
   * 子组件不传 colors 时会落回 defaultColors()（App 色板快照），强制深色 App + 浅色阅读主题下
   * 会出现浅灰轨道/浅色提示字印到浅色阅读纸上。这里克隆并覆写为阅读主题 palette。
   */
  private readerControlColors(): Md3ColorScheme {
    const sc: Md3ColorScheme = ThemeTokens.current().copy();
    sc.primary = this.vm.accentColor();
    sc.primaryContainer = this.vm.accentColor();
    sc.onPrimaryContainer = Md3ColorScheme.withAlpha(this.vm.panelColor(), 1);
    sc.onPrimary = Md3ColorScheme.withAlpha(this.vm.backgroundColor(), 1);
    sc.onSurfaceVariant = this.vm.secondaryColor();
    sc.outlineVariant = this.vm.dividerColor();
    sc.surface = Md3ColorScheme.withAlpha(this.vm.panelColor(), 1);
    sc.surfaceVariant = Md3ColorScheme.withAlpha(this.vm.textColor(), 0.16);
    sc.surfaceContainerHighest = sc.surfaceVariant;
    return sc;
  }

  private sheetTitleText(): string {
    return this.sheetMode === 1
      ? `目录（${this.vm.chapterCount}）`
      : (this.sheetMode === 3 ? '翻译本章' : (this.sheetMode === 4 ? `词典 · ${this.dictWord}` : '阅读设置'));
  }

  /** 自绘半模态标题栏：系统 title / showClose 字色只跟系统色模式，强制深色下与阅读面板字色错配 */
  @Builder
  readerSheetHeader() {
    Row() {
      Text(this.sheetTitleText())
        .fontSize(HMOS_FONT_SUBTITLE_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.tocFg())
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      HIcon({ name: 'close', iconSize: HMOS_FONT_SUBTITLE_M, color: this.tocSecondary() })
        .width(TOUCH_TARGET)
        .height(TOUCH_TARGET)
        .accessibilityDescription('关闭')
        .onClick(() => {
          this.sheetVisible = false;
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 4 })
    .alignItems(VerticalAlign.Center)
  }

  /**
   * 正文图片块。
   *
   * 三种状态都画出来，不靠"图没出来就当没有"：
   *   · 已取到 → `Image(pixelMap)`，宽度铺满正文、高度按内容但夹到视口 45%
   *     （真分页下页面高度固定，不夹会出现一张长图占满整屏、下面的字全被挤走）；
   *   · 失败   → 一行"图片加载失败（点一下重试）"，点它清失败态重取；
   *   · 加载中 → 转圈 + "图片加载中"。
   *
   * @param url 图片地址（已由 ContentImages 补全成绝对地址）
   */
  /** 正文图片宽度（本书 ReadConfig.imageStyle：FULL=铺满 / SINGLE=单图 / TEXT=小图） */
  private bookImageWidth(): string {
    const style: string = this.vm.imageStyle.toUpperCase();
    if (style === 'SINGLE') {
      return '80%';
    }
    if (style === 'TEXT') {
      return '45%';
    }
    return '100%';
  }

  /** 正文图片最大高度：FULL/SINGLE 给更大展示区，默认仍夹在 45% 视口 */
  private bookImageMaxHeight(): number {
    const style: string = this.vm.imageStyle.toUpperCase();
    if (style === 'SINGLE') {
      return this.viewportHeight * 0.85;
    }
    if (style === 'FULL') {
      return this.viewportHeight * 0.7;
    }
    return this.viewportHeight * 0.45;
  }

  @Builder
  imageBlockView(url: string, keyPrefix: string) {
    Column() {
      if (this.imagePixels.get(url) !== undefined) {
        Image(this.imagePixels.get(url))
          .width(this.bookImageWidth())
          .constraintSize({ maxHeight: this.bookImageMaxHeight() })
          .objectFit(ImageFit.Contain)
          .borderRadius(HMOS_RADIUS_TAG)
          .onAppear(() => {
            this.ensureImage(url);
          })
      } else if (this.imageFailures.has(url)) {
        Row({ space: 6 }) {
          Text('图片加载失败')
            .fontSize(this.vm.bodyFontSize() * 0.85)
            .fontColor(this.vm.textColor())
            .opacity(0.55)
          Text('重试')
            .fontSize(this.vm.bodyFontSize() * 0.85)
            .fontColor(this.vm.accentColor())
            .onClick(() => {
              this.retryImage(url);
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .onAppear(() => {
          // 失败态也要记账：不清空就永远不会重取
        })
      } else {
        Row({ space: 8 }) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(this.vm.accentColor())
          Text('图片加载中')
            .fontSize(this.vm.bodyFontSize() * 0.85)
            .fontColor(this.vm.textColor())
            .opacity(0.55)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .onAppear(() => {
          this.ensureImage(url);
        })
      }
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .alignItems(HorizontalAlign.Center)
  }

  /** 取图（同一 URL 只发一次；结果写进 @State 触发重渲染） */
  private ensureImage(url: string): void {
    if (url.length === 0) {
      return;
    }
    if (this.imagePixels.has(url) || this.imageFailures.has(url) || this.imagePending.has(url)) {
      return;
    }
    this.imagePending.add(url);
    ReaderImageLoader.load(url, this.vm.imagesSource(), this.vm.imagesBookJson())
      .then((pixelMap: image.PixelMap | null): void => {
        this.imagePending.delete(url);
        if (pixelMap !== null) {
          const next: Map<string, image.PixelMap> = new Map<string, image.PixelMap>(this.imagePixels);
          next.set(url, pixelMap);
          this.imagePixels = next;      // 整体替换：Map 内部变更不会被观察
          return;
        }
        const failures: Set<string> = new Set<string>(this.imageFailures);
        failures.add(url);
        this.imageFailures = failures;
      })
      .catch((raw: ESObject): void => {
        this.imagePending.delete(url);
        const failures: Set<string> = new Set<string>(this.imageFailures);
        failures.add(url);
        this.imageFailures = failures;
        console.warn('[ReaderPage] 正文图片加载失败 ' + url + '：' + `${raw}`);
      });
  }

  /** 重试：清掉失败态重新取（同时清加载器里的失败记忆） */
  private retryImage(url: string): void {
    // 时效签名过期：重取同一 URL 必然再 403。改为整章重抓（内部经
    // ChapterUrlRefresher 换直链 + 重解析出带新签名的图片地址），每章限一次。
    if (looksTimeSensitive(url) && this.imageRefreshRetriedChapter !== this.vm.chapterIndex) {
      this.imageRefreshRetriedChapter = this.vm.chapterIndex;
      const failures: Set<string> = new Set<string>(this.imageFailures);
      failures.delete(url);
      this.imageFailures = failures;
      this.imagePixels = new Map<string, image.PixelMap>();
      this.imagePending.clear();
      ReaderImageLoader.resetFailures();
      this.vm.refreshCurrentChapter().then((ok: boolean): void => {
        if (ok) {
          this.afterChapterLoaded();
          this.statusText = '图片链接已过期，已自动更新后重新加载';
        } else {
          this.statusText = '图片链接已过期，重取失败';
        }
      }).catch((raw: ESObject): void => {
        console.warn('[ReaderPage] 正文图片签名刷新失败: ' + `${raw}`);
      });
      return;
    }
    const failures: Set<string> = new Set<string>(this.imageFailures);
    failures.delete(url);
    this.imageFailures = failures;
    this.imagePending.delete(url);
    ReaderImageLoader.resetFailures();
    this.ensureImage(url);
  }

  /**
   * 一段正文。
   *
   * 没有高亮命中时走原来的纯 Text 快路径（整章几千段，建 Span 有明显开销）；
   * 有命中才建 Text + Span。Span 只套「规则真的设了的东西」，
   * 没设的属性不写，避免覆盖主题色。
   */
  @Builder
  paragraphView(paragraph: string, isTitle: boolean, keyPrefix: string,
    segStart: number = -1, segEnd: number = -1) {
    Column() {
      // 图片标记段（正文里的 <img>）：走独立渲染，不参与文字排版/高亮/选中
      if (ContentImages.isMarker(paragraph)) {
        this.imageBlockView(ContentImages.urlOf(paragraph), keyPrefix)
      } else {
        Column() {
          Text() {
        if (this.hasMarkingIn(keyPrefix, paragraph, isTitle, segStart)) {
          // 有用户划线：按标记切分渲染（标记优先于书源高亮规则，两者不叠加）
          ForEach(this.markingFragmentsOf(keyPrefix, paragraph, isTitle, segStart),
            (frag: MarkingFragment, i: number) => {
              if (frag.plain()) {
                Span(frag.text)
              } else {
                Span(frag.text)
                  .fontColor(this.markingTextColor(frag.style))
                  .decoration({
                    type: this.markingDecoration(frag.style),
                    color: this.markingDecorationColor(frag.style)
                  })
                  .textBackgroundStyle({
                    color: this.markingBgColor(frag.style),
                    radius: 2
                  })
              }
            }, (frag: MarkingFragment, i: number) => `${keyPrefix}-mk-${i}-${frag.markId}`)
        } else {
        ForEach(this.vm.highlightSpansOf(paragraph, isTitle), (span: HighlightSpan, i: number) => {
          if (span.plain()) {
            Span(span.text)
          } else {
            Span(span.text)
              .fontColor(this.highlightColorOf(span.ruleIndex, isTitle))
              .fontWeight(this.highlightWeightOf(span.ruleIndex))
              .fontStyle(this.highlightItalicOf(span.ruleIndex) ? FontStyle.Italic : FontStyle.Normal)
              .decoration({
                type: this.highlightDecorationOf(span.ruleIndex),
                color: this.highlightColorOf(span.ruleIndex, isTitle)
              })
              .textBackgroundStyle({
                color: this.highlightBgOf(span.ruleIndex),
                radius: this.highlightRadiusOf(span.ruleIndex)
              })
          }
        }, (span: HighlightSpan, i: number) => `${keyPrefix}-${i}-${span.ruleIndex}`)
        }
      }
      .width('100%')
      .fontSize(this.vm.bodyFontSize())
      // 章节标题压成一行：像「第一章 为什么悟道的是王阳明」这种长标题在窄屏上折行后，
      // 第二行常常只剩一个字（孤字行），很难看；中文没有孤行控制（orphans），
      // 所以用自适应字号把它收进一行。
      //
      // 字号上限刻意等于正文：分页器（repaginate → paginate）是按 bodyFontSize
      // 统一测量所有段落的，标题若渲染得比测量值大，那一页就会装不下、底线被切断。
      // 只允许往下缩（实际高度 ≤ 测量高度）才安全。标题的识别度靠居中 + 加粗给。
      .maxLines(isTitle ? 1 : 999999)
      .minFontSize(isTitle ? this.vm.bodyFontSize() - 4 : 0)
      .maxFontSize(isTitle ? this.vm.bodyFontSize() : 1000)
      .heightAdaptivePolicy(isTitle
        ? TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST
        : TextHeightAdaptivePolicy.MAX_LINES_FIRST)
      // 标题居中 + 加粗：原来标题和正文只差一个颜色，视觉上几乎分不出是标题
      .fontWeight(isTitle ? FontWeight.Medium : this.bodyFontWeight())
      .lineHeight(this.vm.bodyLineHeight())
      .letterSpacing(this.vm.bodyLetterSpacing())
      .fontColor(isTitle ? this.vm.titleColor() : this.vm.textColor())
      .fontFamily(this.vm.fontFamily)
      // 正在朗读的这一段加下划线（参考项目也是"念到哪划到哪"，比整段变色干扰小）。
      // 用章内偏移区间求交，段被分页切开时跨页两半都能正确命中，不受文本匹配失配影响。
      .decoration({
        type: this.isAloudRange(segStart, segEnd) ? TextDecorationType.Underline : TextDecorationType.None,
        color: this.vm.accentColor()
      })
      .copyOption(CopyOptions.LocalDevice)
      .onTextSelectionChange((start: number, end: number): void => {
        this.onParagraphSelected(paragraph, start, end, segStart);
      })
      .textAlign(isTitle ? TextAlign.Center : this.bodyTextAlign())

      // 段评气泡（bubble.package / forceSoftware）：该段有段评数时显示气泡
      if (cachedReviewCount(paragraph) > 0) {
        Row() {
          Row({ space: 2 }) {
            HIcon({ name: 'message', iconSize: 11, color: bubbleStyle().textColor })
            Text(`${cachedReviewCount(paragraph)}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(bubbleStyle().textColor)
          }
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor(bubbleStyle().color)
            .opacity(bubbleStyle().alpha)
            .borderRadius(HMOS_RADIUS_SMALL)
            // 强制软件渲染：关闭硬件叠加（部分机型气泡残影时打开）
            .renderGroup(!forceSoftwareBubble())
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
      }
        }
        .width('100%')
      }
    }
    .width('100%')
  }

  /** 命中段的字色（未设为主题色，不能用透明） */
  private highlightColorOf(ruleIndex: number, isTitle: boolean): ResourceColor {
    const rules = this.vm.highlightRules;
    if (ruleIndex < 0 || ruleIndex >= rules.length) {
      return isTitle ? this.vm.titleColor() : this.vm.textColor();
    }
    const c: number | undefined = rules[ruleIndex].textColor;
    return c === undefined ? (isTitle ? this.vm.titleColor() : this.vm.textColor()) : c;
  }

  private highlightWeightOf(ruleIndex: number): FontWeight {
    const rules = this.vm.highlightRules;
    if (ruleIndex < 0 || ruleIndex >= rules.length) {
      return FontWeight.Normal;
    }
    const w: number = rules[ruleIndex].fontWeight;
    return w >= 700 ? FontWeight.Bold : (w >= 500 ? FontWeight.Medium : FontWeight.Normal);
  }

  private highlightItalicOf(ruleIndex: number): boolean {
    const rules = this.vm.highlightRules;
    return ruleIndex >= 0 && ruleIndex < rules.length && rules[ruleIndex].isItalic;
  }

  /** 下划线样式映射（0 = 无） */
  private highlightDecorationOf(ruleIndex: number): TextDecorationType {
    const rules = this.vm.highlightRules;
    if (ruleIndex < 0 || ruleIndex >= rules.length) {
      return TextDecorationType.None;
    }
    const mode: number = rules[ruleIndex].underlineMode;
    if (mode === HIGHLIGHT_UNDERLINE_STRIKE) {
      return TextDecorationType.LineThrough;
    }
    // 实线/虚线/波浪/双线/SVG 统一落到 Underline（Span 不支持线型细分）
    return mode === HIGHLIGHT_UNDERLINE_NONE ? TextDecorationType.None : TextDecorationType.Underline;
  }

  /** 命中段底色（未设为透明） */
  private highlightBgOf(ruleIndex: number): ResourceColor {
    const rules = this.vm.highlightRules;
    if (ruleIndex < 0 || ruleIndex >= rules.length) {
      return Color.Transparent;
    }
    const c: number | undefined = rules[ruleIndex].bgColor;
    return c === undefined ? Color.Transparent : c;
  }

  private highlightRadiusOf(ruleIndex: number): number {
    const rules = this.vm.highlightRules;
    if (ruleIndex < 0 || ruleIndex >= rules.length) {
      return 0;
    }
    return Math.max(0, Math.round(rules[ruleIndex].borderRadius));
  }

  /**
   * 阅读器底部工具栏的一项：图标在上、文字在下、等宽平分。
   * 与底部导航（ui/BottomNav）同一套视觉标准，只是尺寸小一号（这里要挤 6 项）。
   *
   * 参数用**序号**而不是回调：ArkTS 的 @Builder 不能收函数类型参数（CONVENTIONS §0），
   * 点击后按序号分派到 onReaderTool。
   */
  @Builder
  readerTool(id: number) {
    Column({ space: 2 }) {
      if (this.toolIcon(id).length > 0) {
        HIcon({
          name: this.toolIcon(id),
          iconSize: 22,
          color: this.toolAccent(id) ? this.vm.accentColor() : this.vm.panelForeground()
        })
      } else {
        // Aa 没有系统 Symbol，直接用字形（上游 legado 也是文字 Aa）
        Text('Aa')
          .fontSize(20)
          .fontWeight(FontWeight.Medium)
          .height(22)
          .fontColor(this.toolAccent(id) ? this.vm.accentColor() : this.vm.panelForeground())
      }
      Text(this.toolLabel(id))
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.toolAccent(id) ? this.vm.accentColor() : this.vm.secondaryColor())
        .maxLines(1)
    }
    .layoutWeight(1)
    .height(HMOS_TOUCH_TARGET_MIN)
    .justifyContent(FlexAlign.Center)
    .accessibilityDescription(this.toolLabel(id))
    .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
    // 第二层①：原生点击缩放反馈（stateStyles 的 scale 不合法，见 10905203）。
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.95 })
    .onClick(() => {
      this.onReaderTool(id);
    })
  }

  /**
   * 更多操作按钮：用 bindMenu 承载扩展入口，避免底栏再加一排按钮。
   * 只放**已有真实页面/能力**的项，不做点了没反应的假开关。
   */
  @Builder
  moreTool() {
    Column({ space: 2 }) {
      HIcon({ name: 'more', iconSize: 22, color: this.vm.panelForeground() })
      Text('更多')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.vm.secondaryColor())
        .maxLines(1)
    }
    .layoutWeight(1)
    .height(HMOS_TOUCH_TARGET_MIN)
    .justifyContent(FlexAlign.Center)
    .accessibilityDescription('更多阅读操作')
    .stateStyles({ pressed: { opacity: 0.6 } })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.95 })
    .onClick(() => {
      // GAP-P0-02：原来这里是 bindMenu（真机点不动，且只有 3 项硬编码），
      // 改成打开注册表驱动的 BottomSheet 浮层。
      this.moreVisible = true;
    })
  }

  /** 带当前书/章节上下文跳 AI 对话（AiChatPage 注入为 system 消息） */
  private openAiChatWithContext(): void {
    const params: Record<string, ESObject> = {
      'bookUrl': this.vm.bookUrl,
      'bookName': this.vm.bookName,
      'bookAuthor': this.vm.bookAuthor,
      'chapterIndex': this.vm.chapterIndex,
      'chapterTitle': this.vm.chapterTitle
    };
    router.pushUrl({ url: 'pages/AiChatPage', params: params }).catch((raw: ESObject): void => {
      ToastHelper.short('打开 AI 对话失败：' + `${raw}`);
    });
  }

  /**
   * 底部工具栏序号 → 动作 id。
   *
   * @Builder 不能收函数，只能靠序号分派；序号与注册表 id 的对应关系集中在这里，
   * 加动作时改这一张表 + READER_ACTIONS 即可，不必再改四五个 if 链。
   */
  private toolActionId(id: number): string {
    if (id === TOOL_BACK) {
      return 'back';
    }
    if (id === TOOL_TOC) {
      return 'toc';
    }
    if (id === TOOL_SHARE) {
      return 'share';
    }
    if (id === TOOL_BOOKMARK) {
      return 'bookmark';
    }
    if (id === TOOL_SEARCH) {
      return 'search';
    }
    if (id === TOOL_FONT) {
      return 'settings';
    }
    return 'readaloud';
  }

  /** 序号 → 动作定义（越界返回 undefined） */
  private actionOf(toolId: number): ReaderAction | undefined {
    return this.actions.get(this.toolActionId(toolId));
  }

  private toolLabel(id: number): string {
    const a: ReaderAction | undefined = this.actionOf(id);
    return a === undefined ? '' : a.label;
  }

  private toolIcon(id: number): string {
    const a: ReaderAction | undefined = this.actionOf(id);
    return a === undefined ? '' : a.icon;
  }

  /** 「返回」是退出类动作，用前景色；其余是工具，用强调色 */
  private toolAccent(id: number): boolean {
    return this.toolActionId(id) !== 'back';
  }

  private onReaderTool(id: number): void {
    const a: ReaderAction | undefined = this.actionOf(id);
    if (a === undefined) {
      return;
    }
    // 只拦「尚未实现」的项：顶栏这 7 个都已实现，加这道门禁不会改变现有行为，
    // 但以后往顶栏加未实现动作时会明确提示而不是点了没反应。
    // （needsChapter 的灰显留给「更多」菜单，那边是新增 UI，不会回归）
    if (!a.implemented) {
      ToastHelper.short(actionDisabledReason(a, true));
      return;
    }
    const aid: string = a.id;
    if (aid === 'back') {
      this.persistAndLeave();
    } else if (aid === 'toc') {
      this.openToc();
    } else if (aid === 'share') {
      // 2026-12-08：底栏第三格由「翻译」换成「分享」，并把它排到最末。
      // 翻译没有消失，只是退到「更多 → 文本 → 翻译」（onMoreAction 里仍走 openTranslate）。
      this.menuVisible = false;
      this.shareChapter();
    } else if (aid === 'bookmark') {
      this.addBookmarkHere();
    } else if (aid === 'search') {
      this.openSearchContent();
    } else if (aid === 'settings') {
      this.openSettings();
    } else {
      this.openReadAloud();
    }
  }

  /* ══════════════════════════════════════════════════════════════
     更多菜单（GAP-P0-02）
     —— 注册表驱动，替代原来硬编码 3 项且真机点不动的 bindMenu
     ══════════════════════════════════════════════════════════════ */

  /** 当前是否有章节正文（决定 needsChapter 类动作是否可点） */
  private hasChapterBody(): boolean {
    return this.vm.paragraphs.length > 0;
  }

  /** 更多菜单行文字色：不可点时用次级色，可点时用正文色 */
  private moreRowColor(a: ReaderAction): ResourceColor {
    return a.implemented ? this.vm.textColor() : this.vm.secondaryColor();
  }

  /**
   * 「更多」第一项：单手模式开关。
   * 放在动作分组之前固定第一位，不参与注册表排序（它是开关不是动作）。
   * Toggle 自身不吃触摸，整行点击统一走 Row.onClick，避免行与开关各触发一次导致翻转两次。
   */
  @Builder
  oneHandRow() {
    Row({ space: 10 }) {
      HIcon({ name: 'drag_handle', iconSize: MORE_ROW_ICON_SIZE, color: this.vm.textColor() })
        .width(26)
      Column() {
        Text('单手模式')
          .fontSize(MORE_ROW_LABEL_SIZE)
          .fontColor(this.vm.textColor())
          .maxLines(1)
        Text('点任意处翻下一页，中间弹菜单；右滑回上一页')
          .fontSize(MORE_ROW_DESC_SIZE)
          .fontColor(this.vm.secondaryColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.oneHandOn })
        .selectedColor(switchSelectedColor(this.readerControlColors()))
        .switchPointColor(switchPointColor(this.readerControlColors()))
        .switchStyle(switchStyleFor(this.readerControlColors()))
        .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    .height(HMOS_TOUCH_TARGET_MIN + 10)
    .padding({ left: 16, right: 16 })
    .onClick((): void => {
      this.toggleOneHand(!this.oneHandOn);
    })
    .hoverEffect(HoverEffect.Highlight)
    .accessibilityDescription('单手模式开关')
  }

  @Builder
  moreSheetContent() {
    Scroll() {
      Column() {
        // 第一项固定为单手模式开关（用户约定：放第一个位置）
        this.oneHandRow()
        ForEach(this.actions.moreMenuGrouped(), (g: ReaderActionGroup) => {
          Text(g.label)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.vm.secondaryColor())
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 4 })
          ForEach(g.items, (a: ReaderAction) => {
            if (a.id === 'page_flip') {
              // 翻页动画档位多（9 档），点击循环不直观且真机点不动；
              // 与设置页保持一致，直接使用已验证可用的系统 Select 下拉框。
              this.morePageFlipRow(a)
            } else {
              this.moreActionRow(a)
            }
          }, (a: ReaderAction) => `more-${a.id}-${a.implemented}-${a.needsChapter}`)
        }, (g: ReaderActionGroup) => `grp-${g.group}`)
      }
      .width('100%')
      .padding({ bottom: 16 })
    }
    .width('100%')
    .constraintSize({ maxHeight: MORE_SHEET_MAX_SCROLL })
    .scrollBar(BarState.Off)
  }

  /** 翻页动画下拉框（更多菜单 / 阅读设置面板共用） */
  @Builder
  pageFlipSelect() {
    Select([
      { value: PAGE_FLIP_LABELS[0] },
      { value: PAGE_FLIP_LABELS[1] },
      { value: PAGE_FLIP_LABELS[2] },
      { value: PAGE_FLIP_LABELS[3] },
      { value: PAGE_FLIP_LABELS[4] },
      { value: PAGE_FLIP_LABELS[5] },
      { value: PAGE_FLIP_LABELS[6] },
      { value: PAGE_FLIP_LABELS[7] },
      { value: PAGE_FLIP_LABELS[8] }
    ])
      .selected(pageFlipOptionOf(this.effectivePageFlip()) < 0 ? 0 : pageFlipOptionOf(this.effectivePageFlip()))
      .value(this.pageFlipLabelOf(this.effectivePageFlip()))
      .font({ size: HMOS_FONT_BODY_M })
      .fontColor(this.vm.accentColor())
      .selectedOptionFontColor(this.vm.accentColor())
      .optionFontColor(this.vm.textColor())
      .backgroundColor(Md3ColorScheme.withAlpha(this.vm.accentColor(), 0.12))
      .onSelect((index: number): void => {
        this.applyPageFlip(index);
      })
  }

  /** 更多菜单中的「翻页动画」行：右侧是 Select 下拉，直接选目标档位 */
  @Builder
  morePageFlipRow(a: ReaderAction) {
    Row({ space: 10 }) {
      HIcon({ name: a.icon, iconSize: MORE_ROW_ICON_SIZE, color: this.moreRowColor(a) })
        .width(26)
      Column() {
        Text(a.label)
          .fontSize(MORE_ROW_LABEL_SIZE)
          .fontColor(this.moreRowColor(a))
          .maxLines(1)
        Text(a.desc)
          .fontSize(MORE_ROW_DESC_SIZE)
          .fontColor(this.vm.secondaryColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      this.pageFlipSelect()
    }
    .width('100%')
    .height(HMOS_TOUCH_TARGET_MIN + 10)
    .padding({ left: 16, right: 16 })
  }

  @Builder
  moreActionRow(a: ReaderAction) {
    Row({ space: 10 }) {
      HIcon({ name: a.icon, iconSize: MORE_ROW_ICON_SIZE, color: this.moreRowColor(a) })
        .width(26)
      Column() {
        Text(a.label)
          .fontSize(MORE_ROW_LABEL_SIZE)
          .fontColor(this.moreRowColor(a))
          .maxLines(1)
        Text(a.desc)
          .fontSize(MORE_ROW_DESC_SIZE)
          .fontColor(this.vm.secondaryColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      // 未实现：明说，不伪装成可用。角标文案可由动作自带 pendingText 覆盖
      // （默认是「未实现」；「底层有、链路没接」这类可写「未接入」）
      if (!a.implemented) {
        Text(a.pendingText === undefined ? '未实现' : a.pendingText)
          .fontSize(MORE_ROW_DESC_SIZE)
          .fontColor(this.vm.secondaryColor())
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(HMOS_RADIUS_TAG)
          .border({ width: 1, color: Md3ColorScheme.withAlpha(this.vm.dividerColor(), 0.8) })
      }
    }
    .width('100%')
    .height(HMOS_TOUCH_TARGET_MIN + 10)
    .padding({ left: 16, right: 16 })
    .opacity(a.implemented ? 1 : MORE_DISABLED_OPACITY)
    .onClick(() => {
      this.onMoreAction(a.id);
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /**
   * 更多菜单分发。
   *
   * 统一门禁：未实现 / 缺章节都给出明确原因再返回，
   * 避免「点了没反应又不知道为什么」。
   */
  /**
   * 「源自定义」菜单项：把点击交给书源的 `callBackJs`（事件 clickCustomButton）。
   * 是否显示该项由 `actions.setHidden('sourceCustom', ...)` 控制，见 aboutToAppear。
   */
  private async runSourceCustom(): Promise<void> {
    const msg: string = await this.vm.runSourceCustomButton();
    if (msg.length === 0) {
      ToastHelper.short('当前书源没有自定义按钮');
      return;
    }
    ToastHelper.short(msg);
  }

  private onMoreAction(id: string): void {
    const a: ReaderAction | undefined = this.actions.get(id);
    if (a === undefined) {
      return;
    }
    const hasCh: boolean = this.hasChapterBody();
    if (!actionEnabled(a, hasCh)) {
      ToastHelper.short(actionDisabledReason(a, hasCh));
      return;
    }
    this.moreVisible = false;

    if (id === 'toc') {
      this.openToc();
    } else if (id === 'search') {
      this.openSearchContent();
    } else if (id === 'translate') {
      this.menuVisible = false;
      this.openTranslate();
    } else if (id === 'dictionary') {
      const w: string = this.pickedText.length > 0 ? this.pickedText : this.pickedWord;
      if (w.length > 0) {
        this.lookupWord(w);
      } else {
        ToastHelper.short('先在正文里选中要查的词');
      }
    } else if (id === 'readaloud') {
      this.openReadAloud();
    } else if (id === 'bookmark') {
      this.addBookmarkHere();
    } else if (id === 'bookmark_list') {
      this.openBookmarkList();
    } else if (id === 'chapter_in_browser') {
      this.openChapterInBrowser();
    } else if (id === 'share') {
      this.shareChapter();
    } else if (id === 'sourceCustom') {
      void this.runSourceCustom();
    } else if (id === 'settings') {
      this.openSettings();
    } else if (id === 'page_flip') {
      this.cyclePageFlip();
    } else if (id === 'eye_care') {
      this.toggleEye(!this.eyeOn);
      this.persistEye();
    } else if (id === 'auto_turn') {
      this.toggleAutoTurn(!this.autoTurnOn);
    } else if (id === 'ai_chat') {
      this.openAiChatWithContext();
    } else if (id === 'source_debug') {
      router.pushUrl({ url: 'pages/SourceDebugPage', params: { type: 'book' } })
        .catch((): void => {
        });
    } else if (id === 'list_marks' || id === 'export_marks') {
      // 查看/导出划线统一走划线列表页：顶栏提供 MD / JSON 两种导出，
      // 不再在读者菜单里留一条只导出 MD、文件名也未清洗的重复路径。
      AppStorage.setOrCreate<string>('markBookName', this.vm.bookName);
      AppStorage.setOrCreate<string>('markBookAuthor', this.vm.bookAuthor);
      router.pushUrl({ url: 'pages/MarkingListPage' }).catch((): void => {});
    } else if (id === 'read_stats') {
      router.pushUrl({ url: 'pages/ReadRecordOverviewPage' })
        .catch((): void => {
        });
    } else if (id === 'keep_screen_on') {
      this.toggleKeepScreenOn();
    } else if (id === 'full_screen') {
      this.toggleImmersive();
    } else if (id === 'replace_rule') {
      // 正文净化已在 ReadBookViewModel 里生效：这里提示本章命中了哪几条规则，
      // 再跳规则页编辑。别改回「未接入」——那是过期的历史文案。
      this.openReplaceRules();
    } else if (id === 'change_source') {
      this.openChangeSource();
    } else if (id === 'cache_chapter') {
      this.cacheCurrentChapter();
    } else if (id === 'cache_all') {
      this.cacheWholeBook();
    } else if (id === 'theme' || id === 'font_family' || id === 'chinese_convert') {
      // 这三项要在设置面板里选具体值（主题枚举/字体名/繁简类型），
      // 直接轮转容易给错值，统一打开设置面板让用户挑。
      this.openSettings();
    } else {
      ToastHelper.short(actionDisabledReason(a, hasCh));
    }
  }

  /** 书签列表：没有书签时给提示，有则打开目录面板的书签时段 */
  private openBookmarkList(): void {
    this.loadBookMarks();
    this.openToc();
    this.sheetMode = 1;
    this.sheetVisible = true;
  }

  /* ══════════════════════════════════════════════════════════════
     文本选择菜单分发（GAP-P0-02；划线/笔记为 GAP-P0-03 入口）
     ══════════════════════════════════════════════════════════════ */

  private onTextAction(id: string): void {
    let act: TextSelectAction | undefined = undefined;
    for (let i = 0; i < TEXT_SELECT_ACTIONS.length; i++) {
      if (TEXT_SELECT_ACTIONS[i].id === id) {
        act = TEXT_SELECT_ACTIONS[i];
        break;
      }
    }
    if (act === undefined) {
      return;
    }
    if (act.needsSelection && this.pickedText.length === 0) {
      ToastHelper.short('先选中一段文字');
      return;
    }
    if (!act.implemented) {
      ToastHelper.short(`「${act.label}」尚未实现`);
      return;
    }
    const text: string = this.pickedText;
    if (id === 'copy') {
      this.copyPickedText();
    } else if (id === 'search_in_book') {
      this.clearPickedText();
      this.openSearchContent();
    } else if (id === 'dictionary') {
      const w: string = this.pickedWord.length > 0 ? this.pickedWord : text;
      this.clearPickedText();
      this.lookupWord(w);
    } else if (id === 'translate') {
      this.clearPickedText();
      this.menuVisible = false;
      this.openTranslate();
    } else if (id === 'ai_ask') {
      this.clearPickedText();
      this.openAiChatWithContext();
    } else if (id === 'highlight') {
      this.beginMarking(MARK_SOLID);
    } else if (id === 'note') {
      this.beginMarking(MARK_SOLID);
    }
  }

  private clearPickedText(): void {
    this.pickedText = '';
    this.pickedWord = '';
    this.lastTextSelectAt = 0;
  }

  private copyPickedText(): void {
    const text: string = this.pickedText;
    if (text.length === 0) {
      return;
    }
    pasteboard.getSystemPasteboard()
      .setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text))
      .then((): void => {
        ToastHelper.short('已复制');
        this.clearPickedText();
      })
      .catch((raw: ESObject): void => {
        console.error('[ReaderPage] 复制失败: ' + `${raw}`);
        ToastHelper.short('复制失败');
      });
  }

  /* ══════════════════════════════════════════════════════════════
     划线 / 笔记（GAP-P0-03）
     ══════════════════════════════════════════════════════════════ */

  /**
   * 初始化标记 ViewModel 并加载当前章标记。
   * 幂等：ViewModel 只创建一次，书/章变化时重新绑定并重新加载。
   */
  private async initMarking(): Promise<void> {
    // 已有一个初始化在跑：并发调用复用同一个 Promise，避免重复 create 导致状态错乱
    if (this.markingInitTask !== null) {
      await this.markingInitTask;
      if (this.markingVm !== null) {
        return;
      }
    }
    if (this.markingVm === null) {
      const task: Promise<void> = (async (): Promise<void> => {
        try {
          this.markingVm = await MarkingViewModel.create();
        } catch (raw) {
          console.error('[MARK] 初始化失败: ' + `${raw}`);
        }
      })();
      this.markingInitTask = task;
      await task;
      this.markingInitTask = null;
    }
    if (this.vm.bookName.length === 0) {
      // 书还没打开，等 afterChapterLoaded 再试
      return;
    }
    const maybeVm: MarkingViewModel | null = this.markingVm;
    if (maybeVm === null) {
      return;
    }
    const vm: MarkingViewModel = maybeVm;
    if (this.markingSynced && this.markingSyncedBook !== this.vm.bookName) {
      this.markingSynced = false;
    }
    vm.bindBook(this.vm.bookName, this.vm.bookAuthor, this.vm.bookUrl);
    vm.bindChapter(this.vm.chapterIndex, this.vm.chapterTitle);
    await vm.loadChapter();
    // A2: 首次绑定这本书时从分布式 KV 合并另一台设备的划线/笔记
    if (!this.markingSynced) {
      this.markingSynced = true;
      this.markingSyncedBook = this.vm.bookName;
      const added: number = await vm.pullAnnotations(getContext(this) as common.Context);
      if (added > 0) {
        await vm.loadChapter();
        this.refreshMarkingSpans();
      }
    }
    this.refreshMarkingSpans();
  }

  /** 重新解析当前章的可渲染标记区间（换章/增删后都要调） */
  private refreshMarkingSpans(): void {
    if (this.markingVm === null) {
      return;
    }
    const content: string = this.vm.paragraphs.join('\n');
    this.markingSpans = this.markingVm.resolveSpans(content);
    this.markingLostCount = this.markingVm.unresolvableCount;
    this.markingFragCache.clear();
    if (this.markingLostCount > 0) {
      ToastHelper.short(`${this.markingLostCount} 条标记因正文变更已失效`);
    }
  }

  /** 打开标记面板（新建） */
  private async beginMarking(effect: string): Promise<void> {
    // 划线可能在换章前就被点到：这里就地等初始化完成，不再「稍后再试」。
    // initMarking 幂等（只 create 一次 + 重复 bindBook/bindChapter 安全），可重复调用。
    if (this.markingVm === null) {
      await this.initMarking();
    }
    if (this.markingVm === null) {
      ToastHelper.short('标记功能初始化失败，请重新打开书本');
      return;
    }
    if (this.pickedText.length === 0) {
      ToastHelper.short('先选中一段正文');
      return;
    }
    const pos: number = this.pickedTextPosition();
    const ctxBefore: string = '';
    const ctxAfter: string = '';
    this.markingVm.beginCreate(this.pickedText, pos, ctxBefore, ctxAfter);
    this.markingText = this.markingVm.editingText;
    this.markingEffect = MARK_SOLID;
    this.markingColor = MARKING_DEFAULT_COLOR;
    this.markingNote = '';
    this.markingEditing = false;
    this.markingEditId = '';
    this.markingVisible = true;
  }

  /** 打开标记面板（编辑已有） */
  private editMarking(id: string): void {
    if (this.markingVm === null) {
      return;
    }
    if (!this.markingVm.beginEdit(id)) {
      ToastHelper.short('这条标记已不存在');
      return;
    }
    this.markingText = this.markingVm.editingText;
    this.markingEffect = this.markingVm.selectedEffect;
    this.markingColor = this.markingVm.selectedColor;
    this.markingNote = this.markingVm.editingNote;
    this.markingEditing = true;
    this.markingEditId = id;
    this.markingVisible = true;
  }

  /** 保存当前编辑 */
  private async saveMarking(): Promise<void> {
    if (this.markingVm === null || this.markingBusy) {
      return;
    }
    this.markingBusy = true;
    try {
      this.markingVm.setEffect(this.markingEffect);
      this.markingVm.setColor(this.markingColor);
      this.markingVm.setNote(this.markingNote);
      const okSaved: boolean = await this.markingVm.saveEditing();
      ToastHelper.short(this.markingVm.lastMessage);
      if (okSaved) {
        this.markingVisible = false;
        this.clearPickedText();
        this.refreshMarkingSpans();
      }
    } finally {
      this.markingBusy = false;
    }
  }

  /** 删除当前编辑的标记 */
  private async deleteMarking(): Promise<void> {
    if (this.markingVm === null || this.markingEditId.length === 0) {
      return;
    }
    const okDeleted: boolean = await this.markingVm.removeMark(this.markingEditId);
    ToastHelper.short(this.markingVm.lastMessage);
    if (okDeleted) {
      this.markingVisible = false;
      this.markingEditId = '';
      this.refreshMarkingSpans();
    }
  }

  private closeMarking(): void {
    if (this.markingVm !== null) {
      this.markingVm.cancelEdit();
    }
    this.markingVisible = false;
  }

  /**
   * 取某一段的标记片段（渲染用）。
   *
   * 段内相对坐标由 clipSpansToParagraph 换算；结果按 `segStart:段落文本` 缓存，
   * 避免 build() 每帧重复切分（一章几十段，每段都切会明显拖慢翻页）。
   */
  private markingFragmentsOf(markingKey: string, paragraph: string, isTitle: boolean,
    segStart: number): MarkingFragment[] {
    const cacheKey: string = `${segStart}:${markingKey}`;
    const hit: MarkingFragment[] | undefined = this.markingFragCache.get(cacheKey);
    if (hit !== undefined) {
      return hit;
    }
    // 必须用「实际渲染的文本」切分：segStart 也是按这份文本算出来的，
    // 用裸 paragraph 会因为首行缩进差两个字符，导致划线整体偏移。
    const body: string = this.vm.paragraphText(paragraph, isTitle);
    let frags: MarkingFragment[] = [];
    if (this.markingSpans.length === 0 || segStart < 0) {
      // 无标记或拿不到章内偏移：返回单个 plain 片段，走原渲染路径
      const f: MarkingFragment = new MarkingFragment();
      f.text = body;
      frags.push(f);
    } else {
      const rel: MarkingSpan[] = clipSpansToParagraph(this.markingSpans, segStart, body.length);
      frags = splitByMarkingSpans(body, rel);
    }
    this.markingFragCache.set(cacheKey, frags);
    return frags;
  }

  /** 这一段有没有标记（决定是否走 Span 分支） */
  private hasMarkingIn(markingKey: string, paragraph: string, isTitle: boolean,
    segStart: number): boolean {
    const frags: MarkingFragment[] = this.markingFragmentsOf(markingKey, paragraph, isTitle, segStart);
    if (frags.length !== 1) {
      return true;
    }
    return !frags[0].plain();
  }

  /** 标记片段的文字色：背景/字体色效果要真的改色，其余不改 */
  private markingTextColor(style: TextProcessStyle | undefined): ResourceColor {
    if (style !== undefined && style.textColor !== undefined) {
      return style.textColor;
    }
    return this.vm.textColor();
  }

  /** 标记片段的背景：背景色效果才有 */
  private markingBgColor(style: TextProcessStyle | undefined): ResourceColor {
    if (style !== undefined && style.bgColor !== undefined) {
      return style.bgColor;
    }
    return Color.Transparent;
  }

  /** 标记片段的下划线样式（实线/虚线/波浪/删除线/荧光） */
  private markingDecoration(style: TextProcessStyle | undefined): TextDecorationType {
    if (style === undefined) {
      return TextDecorationType.None;
    }
    const m: number = style.underlineMode;
    if (m === 1) {
      return TextDecorationType.Underline;
    }
    if (m === 6) {
      return TextDecorationType.LineThrough;
    }
    // 虚线/波浪/荧光在 ArkUI 的 TextDecorationType 里没有对应枚举，
    // 统一退化成实线下划线（颜色仍是用户选的），不做假的「看起来像波浪」
    if (m === 2 || m === 3 || m === 7) {
      return TextDecorationType.Underline;
    }
    return TextDecorationType.None;
  }

  /** 标记片段的下划线颜色 */
  private markingDecorationColor(style: TextProcessStyle | undefined): ResourceColor {
    if (style !== undefined && style.underlineColor !== undefined) {
      return style.underlineColor;
    }
    return this.vm.accentColor();
  }

  /** 底部安全区（vp）：悬浮面板要靠它避开手势条 */
  /**
   * 重新分页。换章 / 改字号 / 改行距 / 视口尺寸变化都要重算。
   *
   * @param keepRatio 是否按百分比保住当前阅读位置（换章时 false → 回第 1 页）
   */
  private repaginate(keepRatio: boolean): void {
    if (this.viewportWidth <= 0 || this.viewportHeight <= 0) {
      return;
    }
    const ratioBefore: number = this.totalPages() > 1
      ? this.pageIndex / (this.totalPages() - 1) : 0;
    const usableW: number = Math.max(80, this.viewportWidth - this.vm.bodyPaddingH() * 2);
    // 每页顶部都留出标题那一行的高度：原来只有第 1 页因为 paragraphs[0] 是标题
    // 而多占一行，第 2 页起没有，翻页时正文起始位置就从 y=364 跳到 y=267，
    // 看起来像「翻页后上下空间变了」。统一预留后每页正文对齐。
    // 扣的必须和渲染时的 padding 完全一致：上 1 份、下 BODY_PADDING_BOTTOM，
    // 再减去标题预留。之前只扣了上下各一份（-32），实际底部占 76，
    // 每页多算了 60px —— 内容溢出后滚动，首页正文被顶到状态栏、末行被底栏切掉。
    const usableH: number = Math.max(80, this.viewportHeight - BODY_PADDING_V
      - BODY_PADDING_BOTTOM - this.titleReservedHeight() - PAGE_HEIGHT_SAFETY);
    const opt: PaginateOptions = {
      fontSize: this.vm.bodyFontSize(),
      lineHeight: this.vm.bodyLineHeight(),
      pageWidth: usableW,
      pageHeight: usableH,
      paragraphGap: this.paragraphGap(),
      letterSpacing: this.vm.bodyLetterSpacing(),
      fontWeight: this.bodyWeightValue()
    };
    let measured: Pages = [];
    const bodyParas: string[] = this.bodyParagraphs();
    try {
      const measurer: UcTextMeasurer = new UcTextMeasurer(this.getUIContext().getMeasureUtils());
      measured = paginate(bodyParas, measurer, opt);
    } catch (e) {
      // 分页失败时退回「整章一页」，至少还能读
      measured = [bodyParas];
    }
    this.pages = measured;
    this.buildPageSegRanges();
    const total: number = this.totalPages();
    if (keepRatio && total > 1) {
      this.pageIndex = Math.max(0, Math.min(total - 1, Math.round(ratioBefore * (total - 1))));
    } else {
      this.pageIndex = 0;
    }
  }

  /** 换章之后统一收尾：重新分页 + 回到第 1 页 + 同步虚拟内容高 */
  private afterChapterLoaded(): void {
    this.repaginate(false);
    // 主层 ForEach 的 key = chapterIndex * 1000 + contentTick，翻页时复用 Scroll。
    // 跨章跳靠 chapterIndex 变会重建；但「跳到当前章」「同章换位置」「pages 恰好
    // 没换引用」时 key 不变 → 正文不重建、停在旧屏，表现为跳转时灵时不灵。
    // 所有换章入口（目录/进度条/确认跳章/跨设备续读）都走这里，统一踢一次强制重建。
    this.contentTick++;
    this.contentHeight = this.totalPages() * this.viewportHeight;
    this.atChapterEnd = false;
    // 换章后同步卡片快照：卡片内容要跟着当前章走，不能只靠翻页时的自动保存
    // （目录跳章/进度条跳章不走 commitTurn，之前卡片会停在旧章）。
    this.syncWidgetSnapshot();
    // 换章后重新加载该章的划线/笔记（异步，不阻塞首屏）
    this.initMarking().catch((raw: ESObject): void => {
      console.error('[MARK] 加载失败: ' + `${raw}`);
    });
    rlog('[PAGE] chapter loaded pages=' + this.totalPages());
  }

  /**
   * 章节加载完后按 durChapterPos 定位到具体页（续读用）。
   *
   * repaginate 会把 pageIndex 重置成 0，所以必须排完版再定位。
   * 之前完全没有这一步 —— durChapterPos 存对了也没人读，一进书永远停在第 1 页。
   */
  /**
   * 跨设备续读：读另一台设备写下的进度。
   * 同章只改章内偏移，再交给 restorePageFromPos 定位；跨章走既有 jumpToChapterPos。
   * 读不到/没授权/不是更新的快照都返回 false，走原来的本地恢复。
   */
  private async tryAdoptRemoteProgress(): Promise<boolean> {
    if (this.vm.bookName.length === 0) {
      return false;
    }
    const remote: BookProgress | null = await pullProgress(
      getContext(this) as common.Context, this.vm.bookName, this.vm.bookAuthor);
    if (remote === null) {
      return false;
    }
    if (!await shouldAdoptProgress(getContext(this) as common.Context,
      this.vm.lastReadTime, remote.durChapterTime)) {
      return false;
    }
    if (remote.durChapterIndex === this.vm.chapterIndex) {
      this.vm.durChapterPos = remote.durChapterPos;
      return false;
    }
    const jumped: boolean = await this.vm.jumpToChapterPos(remote.durChapterIndex, remote.durChapterPos);
    if (jumped) {
      this.afterChapterLoaded();
    }
    return jumped;
  }

  private restorePageFromPos(): void {
    if (this.pages.length === 0) {
      return;
    }
    const pos: number = this.vm.durChapterPos;
    if (pos <= 0) {
      this.pageIndex = 0;
      return;
    }
    this.pageIndex = this.pageIndexAtCharPos(pos);
    const targetOffset: number = this.pageIndex * this.viewportHeight;
    this.defer(60, (): void => {
      try {
        this.pageScroller.scrollTo({ xOffset: 0, yOffset: targetOffset });
      } catch (e) {
      }
    });
    rlog('[PAGE] restore pos=' + pos + ' -> page=' + this.pageIndex);
  }

  /**
   * 当前页在章内的起始字符位置。
   *
   * 书签原来直接存 vm.durChapterPos，但那个值只有滚动模式会按比例更新，
   * 翻页模式下页翻过去了它还是旧值（实测书签全存成 0），于是书签只能跳章首。
   * 这里按分页结果把前面所有页的字符数累加起来，才是「这一页从第几个字开始」。
   */
  private currentPageCharPos(): number {
    let acc: number = 0;
    const upto: number = Math.min(this.pageIndex, this.pages.length);
    for (let i = 0; i < upto; i++) {
      const page: string[] = this.pages[i];
      for (let j = 0; j < page.length; j++) {
        // 与 chapterCharCount 的口径一致：段末补一个换行符
        acc += page[j].length + 1;
      }
    }
    return acc;
  }

  /**
   * 顶部给章节标题预留的高度。
   *
   * 现在是 0：曾经试过每页都预留一行标题的高度，好让各页正文起始位置一致，
   * 但标题只在每章第 1 页有，其余页就是纯空白 —— 实测每页白占 54vp（约两行），
   * 上下留白一眼可见地多。标题回归正文流（它是 paragraphs[0]），
   * 各页高度一致靠分页把 padding 算准来保证，不靠预留空白。
   */
  private titleReservedHeight(): number {
    return 0;
  }

  /**
   * 参与分页的正文段落（已剔掉开头那行章节标题）。
   *
   * 章节标题是 content processor 拼在 paragraphs[0] 的，如果让它跟着分页走，
   * 就只有第 1 页会多占一行。标题改成固定渲染在顶部预留区，这里把它摘掉。
   */
  private bodyParagraphs(): string[] {
    const all: string[] = this.vm.paragraphs;
    if (all.length === 0) {
      return all;
    }
    // 标题（paragraphs[0]）留在正文流里一起参与分页。
    // 之前为配合顶部预留把它摘掉过，预留取消后必须原样还回来，
    // 否则章节标题在正文里就彻底不见了。
    return all;
  }

  /**
   * 构建每页每个片段的章内字符区间，与 pages 一一对应。
   *
   * 分页器会按高度切开长段落，切出来的片段之间**没有** \n；而没被切开的相邻段落之间有 \n。
   * 与其复刻分页器的累加细节，不如拿「整章连接串」当标尺，按顺序对每个片段做 indexOf：
   * 片段一定是标尺的子串且顺序不变，游标只前进，能精确还原每个片段在章内的 [start, end)。
   */
  private buildPageSegRanges(): void {
    const chapterText: string = this.vm.paragraphs.join('\n');
    const all: Array<Array<[number, number]>> = [];
    let cursor: number = 0;
    for (let i = 0; i < this.pages.length; i++) {
      const page: string[] = this.pages[i];
      const ranges: Array<[number, number]> = [];
      for (let j = 0; j < page.length; j++) {
        const seg: string = page[j];
        if (seg.length === 0) {
          ranges.push([cursor, cursor]);
          continue;
        }
        const found: number = chapterText.indexOf(seg, cursor);
        const start: number = found >= 0 ? found : cursor;
        const end: number = start + seg.length;
        ranges.push([start, end]);
        cursor = end;
      }
      all.push(ranges);
    }
    this.pageSegRanges = all;
  }

  /**
   * 朗读坐标 → 阅读页坐标（含图片标记的章节需要换算，见 AloudCoord）。
   */
  private aloudRangeToReader(position: ReadAloudPosition): [number, number] {
    const paras: string[] = this.vm.paragraphs;
    if (!AloudCoord.hasMarkers(paras)) {
      return [position.start, position.end];
    }
    return [
      AloudCoord.aloudToReader(paras, position.start),
      AloudCoord.aloudToReader(paras, position.end),
    ];
  }

  /** 诊断：当前朗读区间在当前页命中几个片段（>0 说明划线数据正确） */
  private countAloudHits(): number {
    if (this.aloudStart < 0 || this.aloudEnd <= this.aloudStart) {
      return -1;
    }
    const ranges: Array<[number, number]> | undefined = this.pageSegRanges[this.pageIndex];
    if (ranges === undefined) {
      return -2;
    }
    let n: number = 0;
    for (const r of ranges) {
      if (r[0] < this.aloudEnd && r[1] > this.aloudStart) {
        n++;
      }
    }
    return n;
  }

  /** 取某页某片段的章内区间（越界返回无效区间 [-1,-1]） */
  private segRangeAt(page: number, index: number): [number, number] {
    const ranges: Array<[number, number]> | undefined = this.pageSegRanges[page];
    if (ranges === undefined || index < 0 || index >= ranges.length) {
      return [-1, -1];
    }
    return ranges[index];
  }

  /**
   * 该正文片段是否正在朗读：与 [aloudStart, aloudEnd) 有交集即高亮。
   * 章内偏移区间求交，跨页切段/句子跨段都能正确命中。
   */
  private isAloudRange(start: number, end: number): boolean {
    if (this.aloudStart < 0 || this.aloudEnd <= this.aloudStart) {
      return false;
    }
    return start < this.aloudEnd && end > this.aloudStart;
  }

  /** 某页首行对应的章内字符偏移（pageIndexAtCharPos 的逆运算） */
  private charPosAtPageStart(page: number): number {
    return PageCharIndex.pageStartOffset(this.pages, page);
  }

  /**
   * 手动翻页后把朗读拽到新页首行。
   *
   * 只在朗读已启动时生效；暂停态也同步（controller 的 seekToOffset 在非播放态
   * 只更新位置不出声），这样恢复播放时接的是当前看到的位置。
   */
  private syncAloudToCurrentPage(): void {
    const session: ReadAloudSession | null = this.aloudSession;
    if (session === null || !this.aloudActive) {
      return;
    }
    const readerOffset: number = this.charPosAtPageStart(this.pageIndex);
    // 阅读页标尺含图片标记，朗读正文不含 —— 反向换算后再 seek
    const offset: number = AloudCoord.readerToAloud(this.vm.paragraphs, readerOffset);
    // 先设抑制窗口再 seek：position 回调是异步回来的，顺序反了会先跟读一次
    this.aloudSyncUntil = Date.now() + ALOUD_SYNC_SUPPRESS_MS;
    session.seekToOffset(offset).catch((raw: ESObject): void => {
      console.warn('[ReaderPage] 朗读同步到当前页失败: ' + `${raw}`);
    });
  }

  /** 字符位置落在第几页（与 currentPageCharPos 互逆） */
  private pageIndexAtCharPos(charPos: number): number {
    return PageCharIndex.pageOfOffset(this.pages, charPos);
  }

  /** 本章总页数 */
  private totalPages(): number {
    return this.pages.length > 0 ? this.pages.length : 1;
  }

  /** 当前页的段落 */
  private currentPageParagraphs(): string[] {
    if (this.pages.length === 0) {
      return this.vm.paragraphs;
    }
    const idx: number = Math.max(0, Math.min(this.pageIndex, this.pages.length - 1));
    return this.pages[idx];
  }

  /** 指定页的段落（翻页动画渲染相邻页用） */
  private pageParagraphsAt(index: number): string[] {
    if (this.pages.length === 0) {
      return this.vm.paragraphs;
    }
    if (index < 0 || index >= this.pages.length) {
      return [];
    }
    return this.pages[index];
  }

  /** 虚拟页偏移：offset 语义保持不变，值 = 页号 × 视口高（老的章末判定/进度全兼容） */
  private pageOffsetOf(index: number): number {
    return index * this.viewportHeight;
  }

  /** 刷新底栏右侧的「时间 · 电量」 */
  private refreshStatusInfo(): void {
    const d: Date = new Date();
    const hh: string = d.getHours() < 10 ? '0' + d.getHours() : `${d.getHours()}`;
    const mm: string = d.getMinutes() < 10 ? '0' + d.getMinutes() : `${d.getMinutes()}`;
    this.clockText = hh + ':' + mm;
    try {
      const soc: number = batteryInfo.batterySOC;
      this.batteryPct = typeof soc === 'number' && soc >= 0 ? Math.round(soc) : -1;
    } catch (e) {
      this.batteryPct = -1;
    }
  }

  /** 底栏右侧文案："11:09 · 89%"（拿不到电量就只显示时间） */
  private statusInfoText(): string {
    return this.batteryPct >= 0 ? this.clockText + ' · ' + this.batteryPct + '%' : this.clockText;
  }

  private navInsetVp(): number {
    const h: number = AppStorage.get<number>('navigationBarHeightVp') ?? 0;
    return h > 0 ? Math.min(h, 8) : 6;
  }

  @Builder
  navTitle() {
    Column() {
      Text(this.vm.bookName)
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.vm.panelForeground())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.vm.chapterPositionText())
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.vm.secondaryColor())
    }
    .alignItems(HorizontalAlign.Center)
    .width('100%')
  }

  @Builder
  navMenus() {
    Row({ space: 2 }) {
      Button('目录')
        .buttonStyle(ButtonStyleMode.TEXTUAL)
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.vm.panelForeground())
        .height(TOUCH_TARGET)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick(() => {
          this.openToc();
        })
      Button('朗读')
        .buttonStyle(ButtonStyleMode.TEXTUAL)
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.vm.panelForeground())
        .height(TOUCH_TARGET)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick(() => {
          this.openReadAloud();
        })
      Button('Aa')
        .buttonStyle(ButtonStyleMode.TEXTUAL)
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.vm.panelForeground())
        .height(TOUCH_TARGET)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick(() => {
          this.openSettings();
        })
    }
    .padding({ right: 8 })
  }

  @Builder
  sheetContent() {
    Column() {
      this.readerSheetHeader()
      Column() {
        if (this.sheetMode === 1) {
          this.tocSheet()
        } else if (this.sheetMode === 3) {
          this.translateSheetContent()
        } else if (this.sheetMode === 4) {
          this.dictSheetContent()
        } else {
          this.settingsSheet()
        }
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  tocSheet() {
        Column() {
          // 目录 / 书签 两个页签。书签以前只能加、看不到，浏览入口缺失
          Row() {
            // 选中态原来只靠颜色区分，太弱；给当前页签加一条下划线
            Text('目录')
              .fontSize(HMOS_FONT_SUBTITLE_M)
              .fontColor(this.tocTab === 0 ? this.tocAccent() : this.tocSecondary())
              .height(TOUCH_TARGET)
              .padding({ left: 16, right: 16 })
              .border({
                width: { bottom: this.tocTab === 0 ? 2 : 0 },
                color: this.tocAccent()
              })
              .onClick(() => {
                this.tocTab = 0;
              })
              .hoverEffect(HoverEffect.Highlight)
            Text(`书签（${this.bookMarks.length}）`)
              .fontSize(HMOS_FONT_SUBTITLE_M)
              .fontColor(this.tocTab === 1 ? this.tocAccent() : this.tocSecondary())
              .height(TOUCH_TARGET)
              .padding({ left: 16, right: 16 })
              .border({
                width: { bottom: this.tocTab === 1 ? 2 : 0 },
                color: this.tocAccent()
              })
              .onClick(() => {
                this.tocTab = 1;
                this.loadBookMarks();
              })
              .hoverEffect(HoverEffect.Highlight)
            Blank()
          }
          .width('100%')
          .padding({ bottom: 4 })

          if (this.tocTab === 1) {
            this.bookmarkSheetList()
          }

          if (this.tocTab === 0) {
          Row() {
            Text(this.vm.chapterPositionText())
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.tocSecondary())
            Blank()
            Text('刷新目录')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.tocAccent())
              .height(TOUCH_TARGET)
              .padding({ left: 8, right: 8 })
              .onClick(() => {
                this.vm.refreshTocFromSource().catch((raw: ESObject): void => {
                  console.error('[ReaderPage] 刷新目录失败: ' + `${raw}`);
                });
              })
              .hoverEffect(HoverEffect.Highlight)
            // 原来孤零零一个「缓存」，看不出是正文来源还是可点的动作
            Text('正文：' + this.vm.contentSourceText())
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.tocSecondary())
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 4 })

          // 目录翻页行：窗口渲染一页章节，靠按钮浏览全部（超长书不全量渲染避免卡顿）
          Row() {
            Text('◀ 上一页')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.tocPageStart <= 0 ? this.tocSecondary() : this.tocAccent())
              .height(TOUCH_TARGET)
              .padding({ left: 12, right: 12 })
              .onClick(() => {
                this.tocPageStart = Math.max(0, this.tocPageStart - TOC_PAGE_SIZE);
              })
            Blank()
            Text(this.tocPageLabel())
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.tocSecondary())
            Blank()
            Text('下一页 ▶')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.tocPageStart + TOC_PAGE_SIZE >= this.vm.chapterCount
                ? this.tocSecondary() : this.tocAccent())
              .height(TOUCH_TARGET)
              .padding({ left: 12, right: 12 })
              .onClick(() => {
                if (this.tocPageStart + TOC_PAGE_SIZE < this.vm.chapterCount) {
                  this.tocPageStart += TOC_PAGE_SIZE;
                }
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 8 })

          // 「刷新目录」只重解析章节列表，正文仍读缓存；正文错乱时要的是下面这个
          Row() {
            Text(this.refreshChapterTip.length > 0 ? this.refreshChapterTip : '正文错乱/遇到防盗版段落时用')
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.tocSecondary())
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (!this.vm.isLocalBook) {
              // 之前只有「禁用书源」一条路，点了就回不来 —— 按钮文案变成「已禁用」
              // 并且点不动，用户只能去书源管理里手动开回来。这里做成双向开关。
              Text(this.sourceEnabled ? '禁用书源' : '启用书源')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.sourceEnabled ? this.tocSecondary() : this.tocAccent())
                .height(TOUCH_TARGET)
                .padding({ left: 8, right: 8 })
                .onClick(() => {
                  if (this.sourceEnabled) {
                    this.disableCurrentSource();
                  } else {
                    this.enableCurrentSource();
                  }
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            // 用浏览器打开当前章节（上游 use_browser_open）
            Text('浏览器')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.tocAccent())
              .height(TOUCH_TARGET)
              .padding({ left: 8, right: 8 })
              .onClick(() => {
                this.openChapterInBrowser();
              })
              .hoverEffect(HoverEffect.Highlight)
            Text(this.refreshingChapter ? '重取中…' : '重取本章')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.refreshingChapter ? this.tocSecondary() : this.tocAccent())
              .height(TOUCH_TARGET)
              .padding({ left: 8, right: 8 })
              .onClick(() => {
                this.refreshCurrentChapter();
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 8 })
          .alignItems(VerticalAlign.Center)

          List({ initialIndex: 0 }) {
            ForEach(this.vm.tocPage(this.tocPageStart, TOC_PAGE_SIZE), (chapter: BookChapter, index: number) => {
              ListItem() {
                Row() {
                  Text(this.vm.chapterLabelAt(chapter.index))
                    .fontSize(HMOS_FONT_BODY_L)
                    .fontColor(chapter.index === this.currentChapterIndex()
                      ? this.tocAccent() : this.tocFg())
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                }
                .width('100%')
                .height(TOUCH_TARGET)
                .padding({ left: 16, right: 16 })
                .backgroundColor(this.tocItemColor(
                  chapter.index === this.currentChapterIndex()))
                .onClick(() => {
                  this.pickChapter(chapter.index);
                })
                .hoverEffect(HoverEffect.Highlight)
              }
              .accessibilityGroup(true)
            }, (chapter: BookChapter, index: number) => `toc-${chapter.index}-${index}`)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Auto)
          // 最后一条原来紧贴手势条，留出底部安全区
          .padding({ bottom: 12 })
          .backgroundColor(this.sheetRootColor())
          }
        }
        .width('100%')
        .height('100%')
        // 第四层②：根容器材质生效时透明，让 bindSheet 的 HDS 材质透上来；
        // 内部列表项底色保持不透明，保证长列表文字可读
        .backgroundColor(this.sheetRootColor())
  }

  /** 目录弹窗的「书签」页签：本书书签列表，点一下跳过去 */
  @Builder
  bookmarkSheetList() {
    if (this.bookMarks.length === 0) {
      Column() {
        Text('还没有书签')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.vm.secondaryColor())
        Text('在阅读页菜单点「书签」即可给当前位置做标记')
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.vm.secondaryColor())
          .margin({ top: 8 })
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(this.sheetRootColor())
    } else {
      List() {
        ForEach(this.bookMarks, (mark: Bookmark) => {
          ListItem() {
            Column({ space: 4 }) {
              Row() {
                Text(mark.chapterName.length > 0 ? mark.chapterName : '未命名章节')
                  .fontSize(HMOS_FONT_SUBTITLE_M)
                  .fontColor(mark.chapterIndex === this.currentChapterIndex()
                    ? this.vm.accentColor() : this.vm.textColor())
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                Text(formatBookmarkTime(mark.time))
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.secondaryColor())
                HIcon({ name: 'xmark', iconSize: 16, color: this.vm.secondaryColor() })
                  .width(TOUCH_TARGET)
                  .height(TOUCH_TARGET)
                  .accessibilityDescription('关闭')
                  .onClick(() => {
                    this.deleteBookmark(mark);
                  })
                  .hoverEffect(HoverEffect.Highlight)
              }
              .width('100%')
              if (mark.bookText.length > 0) {
                Text(mark.bookText.replace(/\s+/g, ' '))
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.secondaryColor())
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .alignItems(HorizontalAlign.Start)
            .backgroundColor(this.tocItemColor(mark.chapterIndex === this.currentChapterIndex()))
            .onClick(() => {
              this.jumpToBookmark(mark);
            })
            .hoverEffect(HoverEffect.Highlight)
          }
        }, (mark: Bookmark) => `bm-${mark.time}`)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .backgroundColor(this.sheetRootColor())
    }
  }

  @Builder
  settingsSheet() {
        Scroll() {
          Column({ space: 12 }) {
            Row() {
              Column() {
                Text('阅读体检')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.textColor())
                Text('30 秒版式体检 + 当前设置检查')
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.secondaryColor())
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Row({ space: 2 }) {
                Text('打开')
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.accentColor())
                HIcon({ name: 'chevron_right', iconSize: 16, color: this.vm.accentColor() })
              }
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
            .height(HMOS_TOUCH_TARGET_MIN)
            .alignItems(VerticalAlign.Center)
            .onClick((): void => {
              this.sheetVisible = false;
              router.pushUrl({ url: 'pages/ReadingCheckupPage' }).catch((): void => {});
            })

            // 字号
            Row() {
              Text('字号')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.textColor())
              Blank()
              Text('A-')
                .fontSize(HMOS_FONT_BODY_L)
                .fontColor(this.vm.textColor())
                .width(TOUCH_TARGET)
                .height(TOUCH_TARGET)
                .textAlign(TextAlign.Center)
                .onClick(() => {
                  this.changeFontSize(-FONT_SIZE_STEP);
                })
                .hoverEffect(HoverEffect.Highlight)
              Text(`${this.vm.bodyFontSize()}`)
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.textColor())
                .width(40)
                .textAlign(TextAlign.Center)
              Text('A+')
                .fontSize(HMOS_FONT_BODY_L)
                .fontColor(this.vm.textColor())
                .width(TOUCH_TARGET)
                .height(TOUCH_TARGET)
                .textAlign(TextAlign.Center)
                .onClick(() => {
                  this.changeFontSize(FONT_SIZE_STEP);
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')

            // 行距
            Column() {
              Row() {
                Text('行距')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.textColor())
                Blank()
                Text(`${this.vm.lineSpacing.toFixed(1)} 倍`)
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.secondaryColor())
              }
              .width('100%')
              Slider({ value: this.vm.lineSpacing, min: 1, max: 3, step: 0.1 })
                .width('100%')
                .selectedColor(this.vm.accentColor())
                .onChange(async (value: number): Promise<void> => {
                  // 行高变了每页能放的行数就变了，必须重排 —— 只存盘不重排的话
                  // 正文不会有任何变化，看着就像设置既没生效也没保存
                  try {
                    await this.vm.setLineSpacing(value);
                  } catch (raw) {
                    console.warn('[Reader] setLineSpacing failed: ' + `${raw}`);
                  }
                  this.repaginateDebounced();
                })
            }
            .width('100%')

            // 段距
            Column() {
              Row() {
                Text('段距')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.textColor())
                Blank()
                Text(`${this.vm.paragraphGap()} vp`)
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.secondaryColor())
              }
              .width('100%')
              Slider({ value: this.vm.paragraphGap(), min: 0, max: 32, step: 1 })
                .width('100%')
                .selectedColor(this.vm.accentColor())
                .onChange(async (value: number): Promise<void> => {
                  try {
                    await this.vm.setParagraphSpacing(value);
                  } catch (raw) {
                    console.warn('[Reader] setParagraphSpacing failed: ' + `${raw}`);
                  }
                  this.repaginateDebounced();
                })
            }
            .width('100%')

            // 背景
            Row() {
              ForEach(this.themeModes(), (mode: ReaderThemeMode) => {
                Column() {
                  Row()
                    .width(THEME_SWATCH_SIZE)
                    .height(THEME_SWATCH_SIZE)
                    .borderRadius(THEME_SWATCH_SIZE / 2)
                    .backgroundColor(this.themeSwatch(mode))
                    .border({
                      width: this.vm.themeMode === mode ? 2 : 1,
                      color: this.vm.themeMode === mode ? this.vm.accentColor() : this.vm.dividerColor()
                    })
                  Text(this.themeLabel(mode))
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(this.vm.secondaryColor())
                    .margin({ top: 4 })
                }
                .layoutWeight(1)
                .onClick(() => {
                  this.changeTheme(mode);
                })
                .hoverEffect(HoverEffect.Highlight)
              }, (mode: ReaderThemeMode) => `theme-${mode}`)
            }
            .width('100%')

            // 字体
            Row() {
              ForEach(this.vm.fontOptions(), (option: object, index: number) => {
                Text(`${this.vm.fontOptions()[index].label}`)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.fontFamily === this.vm.fontOptions()[index].family
                    ? this.vm.backgroundColor() : this.vm.textColor())
                  .backgroundColor(this.vm.fontFamily === this.vm.fontOptions()[index].family
                    ? this.vm.accentColor() : this.vm.panelColor())
                  .borderRadius(HMOS_RADIUS_CARD)
                  .height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .padding({ left: 12, right: 12 })
                  .margin({ right: 8 })
                  .onClick(() => {
                    this.changeFontFamily(this.vm.fontOptions()[index].family);
                  })
                  .hoverEffect(HoverEffect.Highlight)
              }, (option: object, index: number) => `font-${index}`)
            }
            .width('100%')

            // 繁简
            Row() {
              Text('繁简')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.textColor())
              Blank()
              ForEach([0, 1, 2], (type: number) => {
                Text(type === 0 ? '原文' : (type === 1 ? '简体' : '繁体'))
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.chineseConvert === type
                    ? this.vm.backgroundColor() : this.vm.textColor())
                  .backgroundColor(this.vm.chineseConvert === type
                    ? this.vm.accentColor() : this.vm.panelColor())
                  .borderRadius(HMOS_RADIUS_CARD)
                  .height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .padding({ left: 12, right: 12 })
                  .margin({ left: 8 })
                  .onClick(() => {
                    this.changeChineseConvert(type);
                  })
                  .hoverEffect(HoverEffect.Highlight)
              }, (type: number) => `convert-${type}`)
            }
            .width('100%')

            // 本地书编码（网络书有响应头可判，只有本地 TXT 需要手动切）
            if (shouldOfferCharset(this.vm.isLocalBook)) {
              Row() {
                Text('本地书编码')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.textColor())
                Blank()
                Text(charsetLabel(this.vm.bookCharset))
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.accentColor())
                  .margin({ right: 8 })
                Button(this.charsetBusy ? '切换中…' : '换编码')
                  .buttonStyle(ButtonStyleMode.NORMAL)
                  .height(HMOS_BUTTON_HEIGHT_NORMAL)
                  .responseRegion({ x: 0, y: -5, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.accentColor())
                  .enabled(!this.charsetBusy)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => {
                    this.switchCharset();
                  })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              if (this.charsetTip.length > 0) {
                Text(this.charsetTip)
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.secondaryColor())
                  .width('100%')
                  .margin({ top: 2 })
              }
            }

            // 护眼（整屏滤光）：开关 + 强度 + 跟随深色 + 时段
            Column() {
              Row() {
                Text('护眼滤光')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.textColor())
                if (this.eyeActive) {
                  Text('生效中')
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(this.vm.accentColor())
                    .margin({ left: 8 })
                }
                Blank()
                Toggle({ type: ToggleType.Switch, isOn: this.eyeOn })
                  .selectedColor(switchSelectedColor(this.readerControlColors()))
                  .switchPointColor(switchPointColor(this.readerControlColors()))
                  .switchStyle(switchStyleFor(this.readerControlColors()))
                  .onChange((on: boolean): void => {
                    this.toggleEye(on);
                    this.persistEye();
                  })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              if (this.eyeOn) {
                Row() {
                  Text('强度')
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.vm.secondaryColor())
                  Slider({ value: this.eyeIntensity, min: 0, max: 100, step: 5 })
                    .layoutWeight(1)
                    .selectedColor(this.vm.accentColor())
                    .margin({ left: 8 })
                    .onChange((value: number): void => {
                      this.eyeIntensity = clampIntensity(value);
                      this.refreshEyeActive();
                      this.persistEye();
                    })
                  Text(`${this.eyeIntensity}`)
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(this.vm.secondaryColor())
                    .width(30)
                    .textAlign(TextAlign.End)
                }
                .width('100%')
                .margin({ top: 4 })
                .alignItems(VerticalAlign.Center)

                Row() {
                  Text('跟随深色')
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.vm.secondaryColor())
                    .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.eyeAutoNight })
                    .selectedColor(switchSelectedColor(this.readerControlColors()))
                    .switchPointColor(switchPointColor(this.readerControlColors()))
                    .switchStyle(switchStyleFor(this.readerControlColors()))
                    .onChange((on: boolean): void => {
                      this.eyeAutoNight = on;
                      this.refreshEyeActive();
                      this.syncEyeTimer();
                      this.persistEye();
                    })
                }
                .width('100%')
                .margin({ top: 4 })
                .alignItems(VerticalAlign.Center)

                Row() {
                  Text('限定时段')
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.vm.secondaryColor())
                    .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.eyeSchedule })
                    .selectedColor(switchSelectedColor(this.readerControlColors()))
                    .switchPointColor(switchPointColor(this.readerControlColors()))
                    .switchStyle(switchStyleFor(this.readerControlColors()))
                    .onChange((on: boolean): void => {
                      this.eyeSchedule = on;
                      this.refreshEyeActive();
                      this.persistEye();
                    })
                }
                .width('100%')
                .margin({ top: 4 })
                .alignItems(VerticalAlign.Center)

                if (this.eyeSchedule) {
                  Row() {
                    TextInput({ text: this.eyeStart, placeholder: '22:00' })
                      .height(HMOS_BUTTON_HEIGHT_NORMAL)
                      .fontSize(HMOS_FONT_BODY_M)
                      .fontColor(this.vm.textColor())
                      .placeholderColor(this.vm.secondaryColor())
                      .backgroundColor(Md3ColorScheme.withAlpha(this.vm.textColor(), 0.08))
                      .layoutWeight(1)
                      .onChange((v: string): void => {
                        this.eyeStart = v;
                        this.refreshEyeActive();
                        this.persistEye();
                      })
                    Text('到')
                      .fontSize(HMOS_FONT_BODY_S)
                      .fontColor(this.vm.secondaryColor())
                      .margin({ left: 8, right: 8 })
                    TextInput({ text: this.eyeEnd, placeholder: '07:00' })
                      .height(HMOS_BUTTON_HEIGHT_NORMAL)
                      .fontSize(HMOS_FONT_BODY_M)
                      .fontColor(this.vm.textColor())
                      .placeholderColor(this.vm.secondaryColor())
                      .backgroundColor(Md3ColorScheme.withAlpha(this.vm.textColor(), 0.08))
                      .layoutWeight(1)
                      .onChange((v: string): void => {
                        this.eyeEnd = v;
                        this.refreshEyeActive();
                        this.persistEye();
                      })
                  }
                  .width('100%')
                  .margin({ top: 6 })
                  .alignItems(VerticalAlign.Center)
                  Text('支持跨零点（如 22:00 到 07:00）；时间写错时按「不限制时段」处理')
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(this.vm.secondaryColor())
                    .width('100%')
                    .margin({ top: 4 })
                }
              }
            }
            .width('100%')

            // 自动翻页：开关 + 间隔（间隔用 Button 循环，同翻页动画的理由）
            Row() {
              Text('自动翻页')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.textColor())
              if (this.autoTurnOn) {
                Text(`每 ${this.autoTurnSeconds} 秒`)
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.secondaryColor())
                  .margin({ left: 8 })
              }
              Blank()
              if (this.autoTurnOn) {
                Button('换间隔')
                  .buttonStyle(ButtonStyleMode.NORMAL)
                  .height(HMOS_BUTTON_HEIGHT_NORMAL)
                  .responseRegion({ x: 0, y: -5, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.accentColor())
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => {
                    this.cycleAutoTurnInterval();
                  })
                  .margin({ right: 8 })
              }
              Toggle({ type: ToggleType.Switch, isOn: this.autoTurnOn })
                .selectedColor(switchSelectedColor(this.readerControlColors()))
                .switchPointColor(switchPointColor(this.readerControlColors()))
                .switchStyle(switchStyleFor(this.readerControlColors()))
                .onChange((on: boolean): void => {
                  this.toggleAutoTurn(on);
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            // 翻页动画档位：与更多菜单、设置页一致，改用 Select 下拉直选
            Row() {
              Text('翻页动画')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.textColor())
              Blank()
              this.pageFlipSelect()
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            // 正文净化 / 重新分段
            Row() {
              Text('替换净化')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.textColor())
              // 生效角标（上游 replace_badge）：本章真正改动过文本的规则条数。
              // 没有它，用户开了净化也看不出是否起作用（规则写错时静默不生效）
              if (this.vm.replaceRuleEnabled) {
                Text(this.vm.effectiveReplaceNames.length > 0
                  ? `${this.vm.effectiveReplaceNames.length} 条生效`
                  : '本章 0 条命中')
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.effectiveReplaceNames.length > 0
                    ? this.vm.accentColor() : this.vm.secondaryColor())
                  .backgroundColor(this.vm.effectiveReplaceNames.length > 0
                    ? Md3ColorScheme.withAlpha(this.vm.accentColor(), 0.13)
                    : SemanticColors.transparent())
                  .borderRadius(HMOS_RADIUS_SMALL)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .margin({ left: 8 })
              }
              Blank()
              Toggle({ type: ToggleType.Switch, isOn: this.vm.replaceRuleEnabled })
                .selectedColor(switchSelectedColor(this.readerControlColors()))
                .switchPointColor(switchPointColor(this.readerControlColors()))
                .switchStyle(switchStyleFor(this.readerControlColors()))
                .onChange(async (isOn: boolean): Promise<void> => {
                  try {
                    await this.vm.setReplaceRuleEnabled(isOn);
                  } catch (raw) {
                    console.warn('[Reader] setReplaceRuleEnabled failed: ' + `${raw}`);
                  }
                })
            }
            .width('100%')

            Row() {
              Text('重新分段')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.textColor())
              Blank()
              Toggle({ type: ToggleType.Switch, isOn: this.vm.reSegmentEnabled })
                .selectedColor(switchSelectedColor(this.readerControlColors()))
                .switchPointColor(switchPointColor(this.readerControlColors()))
                .switchStyle(switchStyleFor(this.readerControlColors()))
                .onChange(async (isOn: boolean): Promise<void> => {
                  try {
                    await this.vm.setReSegmentEnabled(isOn);
                  } catch (raw) {
                    console.warn('[Reader] setReSegmentEnabled failed: ' + `${raw}`);
                  }
                })
            }
            .width('100%')

            // 阅读尺（行聚焦）
            Row() {
              Column() {
                Text('阅读尺')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.vm.textColor())
                Text('高亮当前阅读带，上下淡出；可拖动色带')
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.vm.secondaryColor())
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.rulerOn })
                .selectedColor(switchSelectedColor(this.readerControlColors()))
                .switchPointColor(switchPointColor(this.readerControlColors()))
                .switchStyle(switchStyleFor(this.readerControlColors()))
                .onChange((on: boolean): void => {
                  this.toggleRuler(on);
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            // 字重 / 对比（类似阅读器 font weight 增强）
            Row() {
              Text('字重')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.textColor())
              Blank()
              Button(this.textWeightLabel())
                .buttonStyle(ButtonStyleMode.NORMAL)
                .height(HMOS_BUTTON_HEIGHT_NORMAL)
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.accentColor())
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => {
                  this.cycleTextWeight();
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            // 文本对齐
            Row() {
              Text('对齐')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.textColor())
              Blank()
              Button(this.textAlignLabel())
                .buttonStyle(ButtonStyleMode.NORMAL)
                .height(HMOS_BUTTON_HEIGHT_NORMAL)
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.accentColor())
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => {
                  this.cycleTextAlign();
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            // 休息提醒：跳全局「阅读设置 → 阅读舒适度」调整开关与间隔
            Row() {
              Text('休息提醒')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.vm.textColor())
              Blank()
              Text(this.restReminderEnabled ? `每 ${this.restReminderMinutes} 分钟` : '已关闭')
                .fontSize(HMOS_FONT_BODY_S)
                .fontColor(this.vm.secondaryColor())
              HIcon({ name: 'chevron_right', iconSize: 16, color: this.vm.accentColor() })
            }
            .width('100%')
            .height(HMOS_TOUCH_TARGET_MIN)
            .alignItems(VerticalAlign.Center)
            .accessibilityDescription('设置连续阅读休息提醒')
            .onClick((): void => {
              this.sheetVisible = false;
              router.pushUrl({ url: 'pages/SettingsOtherPage' }).catch((): void => {});
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 24 })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
  }

  /** 读取阅读尺 / 字重 / 对齐偏好 */
  private loadReaderExtras(): void {
    const ctx = getContext(this);
    AppPrefs.getNumber(ctx, 'reader.ruler.b', 0).then((v: number): void => {
      this.rulerOn = v !== 0;
      if (this.rulerOn) {
        this.rulerY = this.defaultRulerY();
      }
    }).catch((): void => {});
    AppPrefs.getNumber(ctx, 'reader.textWeight.b', 0).then((v: number): void => {
      if (this.pageDestroyed) {
        return;
      }
      const next: number = Math.max(0, Math.min(2, Math.round(v)));
      if (next !== this.textWeight) {
        this.textWeight = next;
        // 分页测量用字重（bodyWeightValue）会影响每页行数；首屏 boot 可能已按默认 400 量过
        this.repaginateDebounced();
      }
    }).catch((): void => {});
    AppPrefs.getNumber(ctx, 'reader.textAlign.b', 0).then((v: number): void => {
      if (this.pageDestroyed) {
        return;
      }
      const next: number = v === 1 ? 1 : 0;
      if (next !== this.textAlignMode) {
        this.textAlignMode = next;
        this.repaginateDebounced();
      }
    }).catch((): void => {});
    AppPrefs.getNumber(ctx, 'reader.oneHand.b', 0).then((v: number): void => {
      this.oneHandOn = v !== 0;
    }).catch((): void => {});
    AppPrefs.getNumber(ctx, 'reader.restReminder.enabled.b', 1).then((v: number): void => {
      this.restReminderEnabled = v !== 0;
    }).catch((): void => {});
    AppPrefs.getString(ctx, 'reader.restReminder.minutes', '40').then((v: string): void => {
      const n: number = Number(v);
      this.restReminderMinutes = Number.isFinite(n) ? Math.max(10, Math.min(180, Math.round(n))) : 40;
    }).catch((): void => {});
  }

  private defaultRulerY(): number {
    const h: number = this.viewportHeight > 0 ? this.viewportHeight : 640;
    return Math.max(40, Math.round(h * 0.32));
  }

  private rulerBandHeight(): number {
    const lh: number = this.vm.bodyLineHeight() > 0 ? this.vm.bodyLineHeight() : 32;
    return Math.max(48, Math.round(lh * 3));
  }

  private toggleRuler(on: boolean): void {
    this.rulerOn = on;
    if (on) {
      this.rulerY = this.defaultRulerY();
    }
    AppPrefs.setNumber(getContext(this), 'reader.ruler.b', on ? 1 : 0)
      .catch((): void => {});
    SettingsBridge.notify('reader.ruler.b', on ? '1' : '0');
    ToastHelper.short(on ? '已开启阅读尺，可拖动色带' : '已关闭阅读尺');
  }

  /**
   * 单手模式开关（入口：阅读页「更多」第一项）。
   * 开启后点击分区改为「中间弹菜单、其余翻下一页」，上一页靠右滑；关闭恢复左/中/右三分区。
   */
  private toggleOneHand(on: boolean): void {
    this.oneHandOn = on;
    AppPrefs.setNumber(getContext(this), 'reader.oneHand.b', on ? 1 : 0)
      .catch((): void => {});
    SettingsBridge.notify(KEY_READER_ONE_HAND + '.b', on ? '1' : '0');
    ToastHelper.short(on
      ? '已开启单手模式：点任意处翻下一页，中间弹菜单，右滑回上一页'
      : '已关闭单手模式');
  }

  private moveRuler(y: number): void {
    const maxY: number = Math.max(0, this.viewportHeight - this.rulerBandHeight() - 24);
    this.rulerY = Math.max(0, Math.min(maxY, Math.round(y)));
  }

  private textWeightLabel(): string {
    if (this.textWeight === 2) {
      return '加粗';
    }
    if (this.textWeight === 1) {
      return '中等';
    }
    return '默认';
  }

  private bodyWeightValue(): number {
    if (this.textWeight === 2) {
      return 700;
    }
    if (this.textWeight === 1) {
      return 500;
    }
    return 400;
  }

  private bodyFontWeight(): FontWeight {
    if (this.textWeight === 2) {
      return FontWeight.Bold;
    }
    if (this.textWeight === 1) {
      return FontWeight.Medium;
    }
    return FontWeight.Normal;
  }

  private cycleTextWeight(): void {
    this.textWeight = (this.textWeight + 1) % 3;
    AppPrefs.setNumber(getContext(this), 'reader.textWeight.b', this.textWeight)
      .catch((): void => {});
    this.repaginateDebounced();
    ToastHelper.short(`字重：${this.textWeightLabel()}`);
  }

  private textAlignLabel(): string {
    return this.textAlignMode === 1 ? '两端对齐' : '默认左对齐';
  }

  private bodyTextAlign(): TextAlign {
    return this.textAlignMode === 1 ? TextAlign.JUSTIFY : TextAlign.Start;
  }

  private cycleTextAlign(): void {
    this.textAlignMode = this.textAlignMode === 1 ? 0 : 1;
    AppPrefs.setNumber(getContext(this), 'reader.textAlign.b', this.textAlignMode)
      .catch((): void => {});
    this.repaginateDebounced();
    ToastHelper.short(`对齐：${this.textAlignLabel()}`);
  }

  private startRestReminder(): void {
    this.resumeRestReminder();
  }

  /** 开始或恢复连续阅读计时；重复调用会清零（页面显示/回到前台时用） */
  private resumeRestReminder(): void {
    this.readSessionSince = Date.now();
    this.lastRestReminderAt = 0;
    if (!this.restReminderEnabled) {
      this.pauseRestReminder();
      return;
    }
    if (this.restTimer < 0) {
      this.restTimer = setInterval((): void => {
        this.checkRestReminder();
      }, 1000 * 60);
    }
  }

  /** 离开页面/切后台时停止计时，返回页面再重新开始 */
  private pauseRestReminder(): void {
    if (this.restTimer >= 0) {
      clearInterval(this.restTimer);
      this.restTimer = -1;
    }
    this.readSessionSince = 0;
  }

  private checkRestReminder(): void {
    if (this.pageDestroyed || !this.restReminderEnabled) {
      return;
    }
    const now: number = Date.now();
    const minutes: number = Math.max(10, Math.min(180, this.restReminderMinutes));
    const limit: number = minutes * 60 * 1000;
    if (now - this.readSessionSince >= limit && now - this.lastRestReminderAt >= limit) {
      this.lastRestReminderAt = now;
      ToastHelper.long(`已连续阅读 ${minutes} 分钟，建议休息 5 分钟并远眺 20 秒`);
    }
  }

  /**
   * 阅读时保持常亮（对照上游 setting.other.keepScreenOn）。
   * 进页面按设置开启，离开页面必须复位，否则会一直占着屏幕。
   */
  private applyKeepScreenOn(): void {
    AppPrefs.getNumber(getContext(this), 'setting.other.keepScreenOn.b', 1)
      .then((v: number): void => {
        this.keepScreenOn = v !== 0;
        window.getLastWindow(getContext(this)).then((win: window.Window): void => {
          win.setWindowKeepScreenOn(this.keepScreenOn).catch((raw: ESObject): void => {
            console.error('[ReaderPage] 常亮设置失败: ' + `${raw}`);
          });
        }).catch((raw: ESObject): void => {
          console.error('[ReaderPage] 取窗口失败: ' + `${raw}`);
        });
      }).catch((raw: ESObject): void => {
        console.error('[ReaderPage] 常亮开关读取失败: ' + `${raw}`);
      });
  }

  /**
   * 常亮开关（阅读器动作 keep_screen_on）。
   *
   * 与 applyKeepScreenOn 的区别：那个是「进页面按设置恢复」，这个是用户当场切换。
   * 切换后立刻写回设置，下次进阅读器仍是这个状态。
   */
  private toggleKeepScreenOn(): void {
    const next: boolean = !this.keepScreenOn;
    this.keepScreenOn = next;
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      win.setWindowKeepScreenOn(next).catch((raw: ESObject): void => {
        console.error('[ReaderPage] 常亮切换失败: ' + `${raw}`);
      });
    }).catch((raw: ESObject): void => {
      console.error('[ReaderPage] 取窗口失败: ' + `${raw}`);
    });
    AppPrefs.setNumber(getContext(this), 'setting.other.keepScreenOn.b', next ? 1 : 0)
      .catch((raw: ESObject): void => {
        console.error('[ReaderPage] 常亮设置写回失败: ' + `${raw}`);
      });
    ToastHelper.short(next ? '已开启屏幕常亮' : '已关闭屏幕常亮');
  }

  /**
   * 第四层④：把「沉浸」真正落到窗口。
   *
   * 旧实现只调 setWindowLayoutFullScreen(true)——那只是让内容延伸进系统条区域，
   * 状态栏 / 导航条本身仍然显示（SDK 明确写了 layout full screen 不影响系统条显示）。
   * 现在按 SDK 推荐的成对写法：进入时先布局全屏，再 setWindowSystemBarEnable([])
   * 把两条系统栏真正隐藏；退出时逆序，先恢复系统条再退出全屏布局，避免内容跳一下。
   */
  private applyWindowImmersive(on: boolean): void {
    // 全屏布局 + 隐藏系统条后页面不再自动避让挖孔，正文顶部补安全区；
    // 退出沉浸时归零（系统条已恢复，避让由系统负责）。
    this.topSafeInsetVp = on ? this.cutoutTopInsetVp : 0;
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      if (on) {
        const hiddenBars: Array<'status' | 'navigation'> = [];
        // 两条调用必须独立发出：链式 .then 时若前一条在跳转瞬间被拒，
        // 后一条永不执行，窗口会停在半沉浸态，目标页标题栏顶进状态栏。
        win.setWindowLayoutFullScreen(true)
          .catch((raw: ESObject): void => {
            console.error('[ReaderPage] 沉浸进入失败: ' + `${raw}`);
          });
        win.setWindowSystemBarEnable(hiddenBars)
          .catch((raw: ESObject): void => {
            console.error('[ReaderPage] 沉浸进入失败: ' + `${raw}`);
          });
      } else {
        const shownBars: Array<'status' | 'navigation'> = ['status', 'navigation'];
        win.setWindowSystemBarEnable(shownBars)
          .catch((raw: ESObject): void => {
            console.error('[ReaderPage] 沉浸复位失败: ' + `${raw}`);
          });
        win.setWindowLayoutFullScreen(false)
          .catch((raw: ESObject): void => {
            console.error('[ReaderPage] 沉浸复位失败: ' + `${raw}`);
          });
      }
    }).catch((raw: ESObject): void => {
      console.error('[ReaderPage] 取窗口失败: ' + `${raw}`);
    });
  }

  /** 沉浸模式：隐藏状态栏与导航栏（阅读器动作 full_screen） */
  private toggleImmersive(): void {
    const next: boolean = !this.immersiveOn;
    this.immersiveOn = next;
    this.applyWindowImmersive(next);
    AppPrefs.setNumber(getContext(this), 'reader.immersive.b', next ? 1 : 0)
      .catch((raw: ESObject): void => {
        console.error('[ReaderPage] 沉浸设置写回失败: ' + `${raw}`);
      });
    ToastHelper.short(next ? '已进入沉浸模式' : '已退出沉浸模式');
  }

  /** 进页面按设置恢复沉浸模式；默认开（进入阅读即自动全屏沉浸） */
  private applyImmersive(): void {
    AppPrefs.getNumber(getContext(this), 'reader.immersive.b', 1)
      .then((v: number): void => {
        this.immersiveOn = v !== 0;
        this.applyWindowImmersive(this.immersiveOn);
      }).catch((raw: ESObject): void => {
        console.error('[ReaderPage] 沉浸设置读取失败: ' + `${raw}`);
      });
  }

  /**
   * 替换净化（阅读器动作 replace_rule）。
   *
   * 这里不重复实现一遍净化：净化在 `ReadBookViewModel` 取正文时已经做了，
   * 缺的只是「让用户看见它到底有没有生效」的入口。所以给出本章生效/报错的条数，
   * 再指向规则管理页。
   */
  private openReplaceRules(): void {
    const names: string[] = this.vm.effectiveReplaceNames;
    const errs: string[] = this.vm.effectiveReplaceErrors;
    let msg: string = names.length > 0
      ? `本章有 ${names.length} 条替换规则改动了文本：${names.join('、')}`
      : '本章没有替换规则改动文本（可在「替换净化」里检查规则是否命中）';
    if (errs.length > 0) {
      msg += `；${errs.length} 条规则出错已跳过`;
    }
    ToastHelper.long(msg);
    router.pushUrl({ url: 'pages/ReplaceRulePage' }).catch((raw: ESObject): void => {
      console.error('[ReaderPage] 打开替换规则页失败: ' + `${raw}`);
    });
  }

  /**
   * 缓存本章（阅读器动作 cache_chapter）。
   *
   * 不自己写一套下载：走 `sharedDownloader()` 单例 —— 下载管理页监控的就是同一份
   * BookDownloader，否则阅读页发起的任务在下载页看不见进度。
   */
  private cacheCurrentChapter(): void {
    // 必须用 vm.bookUrl：页面自身的 bookUrl 是从未赋值的预留字段，恒为 ''。
    if (this.vm.bookUrl.length === 0) {
      ToastHelper.short('还没有打开的书，无法缓存');
      return;
    }
    const chapters: BookChapter[] = this.vm.chapters;
    if (chapters.length === 0) {
      ToastHelper.short('目录还没加载，先刷新目录');
      return;
    }
    const idx: number = this.vm.chapterIndex;
    if (idx < 0 || idx >= chapters.length) {
      ToastHelper.short('当前章节不在目录里');
      return;
    }
    const ch: BookChapter = chapters[idx];
    if (ch.url.length === 0) {
      ToastHelper.short('这一章没有正文地址（卷名/占位章），无需缓存');
      return;
    }
    const one: ChapterRef[] = [{ index: ch.index, title: ch.title, url: ch.url }];
    sharedDownloader().start(this.vm.bookUrl, one);
    ToastHelper.short(`开始缓存《${ch.title}》`);
    router.pushUrl({ url: 'pages/DownloadPage' }).catch((raw: ESObject): void => {
      console.error('[ReaderPage] 打开下载页失败: ' + `${raw}`);
    });
  }

  /**
   * 缓存全本（阅读器动作 cache_all）。
   *
   * 交给 BookDownloader：已缓存的章节它在服务层跳过，这里不用先筛一遍
   * （筛一遍反而要遍历磁盘，慢且容易和下载状态打架）。
   */
  private cacheWholeBook(): void {
    // 同 cacheCurrentChapter：用 vm.bookUrl，页面预留字段恒为空。
    if (this.vm.bookUrl.length === 0) {
      ToastHelper.short('还没有打开的书，无法缓存');
      return;
    }
    const chapters: BookChapter[] = this.vm.chapters;
    if (chapters.length === 0) {
      ToastHelper.short('目录还没加载，先刷新目录');
      return;
    }
    const refs: ChapterRef[] = [];
    for (let i = 0; i < chapters.length; i++) {
      if (chapters[i].url.length > 0) {
        refs.push({ index: chapters[i].index, title: chapters[i].title, url: chapters[i].url });
      }
    }
    if (refs.length === 0) {
      ToastHelper.short('目录里没有可下载的章节');
      return;
    }
    sharedDownloader().start(this.vm.bookUrl, refs);
    ToastHelper.short(`已开始缓存全书（${refs.length} 章，已缓存的会自动跳过）`);
    router.pushUrl({ url: 'pages/DownloadPage' }).catch((raw: ESObject): void => {
      console.error('[ReaderPage] 打开下载页失败: ' + `${raw}`);
    });
  }

  /** 换源（阅读器动作 change_source）：书名+作者走详情页的换源链路 */
  private openChangeSource(): void {
    // 同缓存入口：用 vm.bookUrl，页面预留字段恒为空。
    if (this.vm.bookUrl.length === 0) {
      ToastHelper.short('还没有打开的书，无法换源');
      return;
    }
    const params: Record<string, Object> = { 'bookUrl': this.vm.bookUrl };
    router.pushUrl({ url: 'pages/BookInfoPage', params: params }).catch((raw: ESObject): void => {
      ToastHelper.short('打开详情失败：' + `${raw}`);
    });
  }

  /** 读取阅读背景图配置 */
  private loadReaderBg(): void {
    const ctx = getContext(this);
    AppPrefs.getString(ctx, 'readerBgImage', '').then((uri: string): void => {
      this.readerBgImage = uri;
    }).catch((raw: ESObject): void => {
      console.error('[ReaderPage] 背景图读取失败: ' + `${raw}`);
    });
    AppPrefs.getNumber(ctx, 'readerBgAlpha', 30).then((v: number): void => {
      this.readerBgAlpha = v;
    }).catch((raw: ESObject): void => {
      console.error('[ReaderPage] 背景透明度读取失败: ' + `${raw}`);
    });
  }

  build() {
    // 朗读浮动胶囊挂在这一层：页面内浮层，不依赖子窗口
    Stack({ alignContent: Alignment.BottomEnd }) {
    // 顶栏用系统 Navigation 标题栏（命中测试与安全区由框架负责），
    // 目录/设置用系统半模态 bindSheet，不再自定义浮层与坐标分发。
    Column() {
      Stack({ alignContent: Alignment.Top }) {
      // ⓪ 背景图层：有图时铺满在最底层，透明度由设置控制（保证正文仍然清晰）
      if (this.readerBgImage.length > 0) {
        Image(this.readerBgImage)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .opacity((100 - this.readerBgAlpha) / 100)
          .hitTestBehavior(HitTestMode.Transparent)
      }
      // ① 正文层（点击：左 = 上一章 / 中 = 显隐菜单 / 右 = 下一章）
      Stack() {
        // 大屏限宽（readerMaxWidth）：正文居中，两侧留白，行宽回到舒适区
        // 下一页垫在当前页下面（覆盖效果要能露出它）
        // 前进/回翻都要垫一层邻页：Cover 的「当前页移走露出下一层」全靠它。
        // 原来只在 turnDir > 0 时画，回翻就成了一片空白（用户看到「回翻没动画」）。
        if (this.turnDir !== 0 && this.effectivePageFlip() !== PageFlipMode.SCROLL
          && this.effectivePageFlip() !== PageFlipMode.FADE && this.vm.paragraphs.length > 0) {
          Column() {
            this.neighborLayer()
          }
          .width('100%')
          .height('100%')
          .translate({ x: this.neighborTranslationX() })
          .backgroundColor(this.vm.backgroundColor())
        }
        if (this.vm.paragraphs.length === 0) {
          // 没有正文：加载中或错误（错误带重试）
          Column() {
            LoadingView({
              state: this.showError() ? LoadingState.ERROR : LoadingState.LOADING,
              message: this.statusMessage(),
              detail: this.showError() ? this.vm.contentSourceText() : this.vm.chapterTitle,
              colors: this.readerControlColors(),
              onRetry: () => {
                this.retryLoad();
              }
            })
              .width('100%')
            // 坏章出口：站点不提供本章正文（付费/下架/规则失效）时，
            // 让用户能直接跳到相邻章节，而不是卡在错误页反复重试
            if (this.showError() && this.vm.chapterCount > 0) {
              Row({ space: 12 }) {
                Button('上一章')
                  .buttonStyle(ButtonStyleMode.NORMAL)
                  .enabled(this.vm.chapterIndex > 0)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => {
                    this.showChapterLoadingHint(this.vm.chapterIndex - 1);
                    this.vm.loadChapter(this.vm.chapterIndex - 1, false)
                      .then((): void => { this.statusText = this.vm.errorText; });
                  })
                Button('下一章')
                  .buttonStyle(ButtonStyleMode.NORMAL)
                  .enabled(this.vm.chapterIndex < this.vm.chapterCount - 1)
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => {
                    this.showChapterLoadingHint(this.vm.chapterIndex + 1);
                    this.vm.loadChapter(this.vm.chapterIndex + 1, false)
                      .then((): void => { this.statusText = this.vm.errorText; });
                  })
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
              .margin({ top: 12, bottom: 24 })
            }
          }
          .width('100%')
          .height('100%')
          .margin({ top: BODY_PADDING_V * 4 })
          // 正文没加载出来（加载中/错误）时，左右区域同样能翻章：
          // 否则这一层遮罩会把翻页手势全吃掉，用户只能反复点重试
          .onClick((event: ClickEvent) => {
            this.handleContentTap(event.x, this.viewportWidth);
          })
        } else {
          /**
           * 用 ForEach 的 key = 章节序号，把 Scroll 在换章时**整体重建**：
           * `initialOffset` 只在首次布局生效，重建才能让「开章定位到上次读完的位置」
           * 和「换章回到章首」这两个语义同时成立（一期不引 Scroller，见文件头说明）。
           */
          // key 只跟章节走：翻页（pageIndex 变）时复用同一个 Scroll，只替换文字。
          // 早先 key 里带了 pageIndex，每次翻页都把 Scroll 整体销毁重建 ——
          // 重建那一帧 Scroll 连同它的 backgroundColor 一起没了，露出 Stack 底色，
          // 视觉上就是「翻完页先闪一个灰色页面」（用户实测）。
          ForEach([this.vm.chapterIndex * 1000 + this.contentTick], (chapterKey: number) => {
            Scroll(this.pageScroller) {
              // 逐段 Text：整章塞一个 Text 会在几千字时明显掉帧
              Column({ space: this.paragraphGap() }) {
                // 引擎兜底：书源 bookSourceType 标成文本（书被 resync 成 TEXT）时，
                // 文字阅读器只能显示一行行图片地址。检测到这种正文就给一键切换入口，
                // 不依赖书源元数据，对未来新源同样有效。
                if (this.vm.mangaContentDetected) {
                  Row({ space: 8 }) {
                    Text('这一章是漫画，文字模式只显示图片地址')
                      .fontSize(HMOS_FONT_BODY_S)
                      .fontColor(this.vm.secondaryColor())
                    Text('切换漫画模式 >')
                      .fontSize(HMOS_FONT_BODY_S)
                      .fontColor(this.vm.accentColor())
                      .onClick((): void => { this.switchToMangaReader(); })
                  }
                  .width('100%')
                  .justifyContent(FlexAlign.Center)
                  .padding({ top: 8, bottom: 8 })
                }
                ForEach(this.currentPageParagraphs(), (paragraph: string, index: number) => {
                  // 章标题只在该章第 1 页显示（它是 paragraphs[0]）
                  this.paragraphView(paragraph, this.pageIndex === 0 && index === 0,
                    `${chapterKey}-${this.pageIndex}`,
                    this.segRangeAt(this.pageIndex, index)[0],
                    this.segRangeAt(this.pageIndex, index)[1])
                }, (paragraph: string, index: number) => `${chapterKey}-${this.pageIndex}-${index}`)
              }
              .width('100%')
              // 内容比一屏短时，Column 默认会把子元素在主轴居中 ——
              // 正文就浮在屏幕中间、上下各留一大块空白。显式钉到顶部。
              .justifyContent(FlexAlign.Start)
              .alignItems(HorizontalAlign.Start)
              .padding({
                left: this.vm.bodyPaddingH(),
                right: this.vm.bodyPaddingH(),
                top: BODY_PADDING_V,
                bottom: BODY_PADDING_BOTTOM
              })
              .onAreaChange((oldValue: Area, newValue: Area) => {
                this.onContentAreaChange(Number(newValue.height));
              })
            }
            .width('100%')
            .height('100%')
            // 当前页必须盖住下层邻页：缺这条底色，翻页中途两层文字会重影
            .backgroundColor(this.vm.backgroundColor())
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.None)
            .align(Alignment.Top)
            // 真分页下每页都从头显示，不再靠 initialOffset 恢复位置（位置由 pageIndex 决定）
            .initialOffset({ xOffset: 0, yOffset: 0 })
            .onScroll((xOffset: number, yOffset: number) => {
              this.onScrollDelta(yOffset);
            })
            .onReachEnd(() => {
              this.atChapterEnd = true;
            })
            .onAreaChange((oldValue: Area, newValue: Area) => {
              this.onViewportAreaChange(Number(newValue.width), Number(newValue.height));
            })
            .onClick((event: ClickEvent) => {
              this.handleContentTap(event.x, this.viewportWidth, event.y);
            })
          }, (chapterIndex: number) => `body-${chapterIndex}`)
        }
        // 只有淡入淡出档需要把邻页盖在当前页上面；
        // 覆盖/滑动/视差都由下面那层统一渲染，这里再画一层就是三重重影
        if (this.turnDir !== 0 && this.effectivePageFlip() === PageFlipMode.FADE
          && this.vm.paragraphs.length > 0) {
          Column() {
            this.neighborLayer()
          }
          .width('100%')
          .height('100%')
          .translate({ x: this.neighborTranslationX() })
          .opacity(this.neighborOpacity())
          .backgroundColor(this.vm.backgroundColor())
        }
      }
      .width('100%')
      .height('100%')
      .constraintSize({ maxWidth: this.readerMaxWidth() })
      // 全屏沉浸时正文顶部避让挖孔屏；padding 计入本层高度，Scroll 视口随之变矮，
      // onViewportAreaChange 会自动触发 repaginate，分页不会多算一屏。
      .padding({ top: this.topSafeInsetVp })
      .id('readerPageSurface')
      .backgroundColor(this.vm.backgroundColor())
      // 点击捕获必须和 PanGesture 在**同一层**：
      // 正文子组件的 onClick 被 parallelGesture(PanGesture) 吃掉（实测点击正文/中央都没反应，
      // 连 handleContentTap 里的日志都不打）。提到这一层后点按才到得了翻页/唤菜单逻辑。
      .onClick((event: ClickEvent) => {
        this.handleContentTap(event.x, this.viewportWidth, event.y);
      })
      .translate({ x: this.currentTranslationX() })
      .opacity(this.currentOpacity())
      .parallelGesture(
        // onClick 在这层实测不触发（PanGesture 抢走了触摸），显式加一个 TapGesture
        // 和 PanGesture 并行识别：纯点按由 Tap 处理，滑动仍走 Pan 翻页，互不干扰。
        GestureGroup(GestureMode.Parallel,
          TapGesture({ count: 1 })
            .onAction((event: GestureEvent) => {
              this.handleContentTap(this.fingerX(event), this.viewportWidth, this.fingerY(event));
            }),
          PanGesture({ direction: PanDirection.Horizontal, distance: 6 })
          .onActionStart((event: GestureEvent) => {
            const x: number = this.fingerX(event);
            const y: number = this.fingerY(event);
            this.curlStartX = x;
            this.curlStartY = y;
            // 卷曲族：趁邻页还没显示先抓好快照，避免快照把邻页也拍进去
            if (this.isCurlMode()) {
              this.discardSnapshot();
              this.capturePageSnapshot();
            }
          })
          .onActionUpdate((event: GestureEvent) => {
            if (this.isCurlMode()) {
              this.onCurlDragUpdate(event);
            } else {
              this.onTurnDragUpdate(event.offsetX);
            }
          })
          .onActionEnd((event: GestureEvent) => {
            if (this.isCurlMode()) {
              this.onCurlDragEnd(event);
            } else {
              this.onTurnDragEnd(event.velocityX);
            }
          })
          .onActionCancel(() => {
            this.lastDragEndAt = Date.now();
            this.turnDir = 0;
            this.turnProgress = 0;
            this.curlActive = false;
          })
        )
      )

      // ②.5 仿真折页层：盖在正文上，只画「被折起来的那部分」，其余透明露出邻页
      if (this.isCurlMode()) {
        PageCurlOverlay({
          // snapshot 走 @StorageLink，不能当构造参数传（ArkTS 禁止初始化 @StorageLink）
          snapshotRev: this.curlSnapshotRev,
          touchX: this.curlTouchX,
          touchY: this.curlTouchY,
          capturedY: this.curlStartY,
          cornerX: this.curlCornerX,
          cornerY: this.curlCornerY,
          maxSpan: this.curlMaxSpan,
          pageWidth: this.viewportWidth,
          pageHeight: this.viewportHeight,
          backPaperColor: this.backPaperColor(),
          edgeHighlightColor: this.edgeHighlightColor(),
          active: this.curlActive
        })
      }

      // ②' 跳章确认（上游 confirm_skip_to_chapter）：进度条拖动跨度过大时先问一句
      if (this.pendingJump >= 0) {
        Column() {
          Column() {
            Text('确认跳章')
              .fontSize(HMOS_FONT_BODY_L)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.vm.panelForeground())
              .margin({ bottom: 10 })
            Text(`从第 ${this.vm.chapterIndex + 1} 章跳到第 ${this.pendingJump + 1} 章，跨度 ${Math.abs(this.pendingJump - this.vm.chapterIndex)} 章。`)
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.vm.secondaryColor())
              .margin({ bottom: 18 })
            Row() {
              Text('取消')
                .fontSize(HMOS_FONT_SUBTITLE_M)
                .fontColor(this.vm.panelForeground())
                .height(TOUCH_TARGET)
                .layoutWeight(1)
                .textAlign(TextAlign.Center)
                .borderRadius(HMOS_RADIUS_BUTTON)
                .backgroundColor(this.vm.backgroundColor())
                .onClick((): void => {
                  this.pendingJump = -1;
                })
                .hoverEffect(HoverEffect.Highlight)
              Text('跳转')
                .fontSize(HMOS_FONT_SUBTITLE_M)
                .fontColor(this.vm.accentColor())
                .height(TOUCH_TARGET)
                .layoutWeight(1)
                .textAlign(TextAlign.Center)
                .borderRadius(HMOS_RADIUS_BUTTON)
                .backgroundColor(this.vm.backgroundColor())
                .margin({ left: 12 })
                .onClick((): void => {
                  this.confirmPendingJump().catch((raw: ESObject): void => {
                    console.error('[ReaderPage] 跳章失败: ' + `${raw}`);
                  });
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
          }
          .width('82%')
          .padding(20)
          .backgroundColor(this.vm.backgroundColor())
          .borderRadius(PANEL_RADIUS)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        // 阅读器翻页画布固定黑底（绘图容器，不跟随应用主题）。
        .backgroundColor(SemanticColors.canvasBackdrop())
        .opacity(0.92)
      }

      // ②.6 页内朗读：浮动按钮 + 展开控制条（不跳独立播放页，会话就在本页）
      if (this.aloudActive) {
        if (this.aloudPanelOpen) {
          this.aloudControlBar()
        }
        this.aloudFab()
      }

      // ②' 护眼叠加层：盖在正文上、菜单下，且**不吃点击**（hitTest Transparent）
      if (this.eyeActive) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.eyeOverlayColor())
          .hitTestBehavior(HitTestMode.Transparent)
      }

      // ②'' 阅读尺（行聚焦）：上下淡出，中间色带可拖动；色带吃掉拖动，其余不吃点击
      if (this.rulerOn) {
        Column()
          .position({ x: 0, y: 0 })
          .width('100%')
          .height(Math.max(0, this.rulerY))
          .backgroundColor(SemanticColors.rulerMask(ThemeTokens.current()))
          .hitTestBehavior(HitTestMode.None)
        Column()
          .position({ x: 0, y: this.rulerY + this.rulerBandHeight() })
          .width('100%')
          .height(Math.max(0, this.viewportHeight - this.rulerY - this.rulerBandHeight()))
          .backgroundColor(SemanticColors.rulerMask(ThemeTokens.current()))
          .hitTestBehavior(HitTestMode.None)
        Column()
          .position({ x: 0, y: this.rulerY })
          .width('100%')
          .height(this.rulerBandHeight())
          .backgroundColor(SemanticColors.rulerBand(ThemeTokens.current()))
          .border({
            width: { top: 1, bottom: 1 },
            color: this.vm.accentColor()
          })
          .gesture(
            PanGesture({ direction: PanDirection.Vertical, distance: 4 })
              .onActionStart((): void => {
                this.rulerDragStartY = this.rulerY;
              })
              .onActionUpdate((event: GestureEvent): void => {
                this.moveRuler(this.rulerDragStartY + event.offsetY);
              })
          )
      }

      // ②'' 文本选择菜单（GAP-P0-02）
      //     原来的「查词浮条」只能查词；改成按 TEXT_SELECT_ACTIONS 渲染多动作。
      //     未实现的（划线/笔记，等 GAP-P0-03 接 DAO）灰显但不隐藏 —— 明确告知边界。
      if (this.pickedText.length > 0 && !this.menuVisible) {
        Column() {
          Blank()
          Column() {
            // 选中内容预览 + 关闭
            Row({ space: 10 }) {
              Text(`「${this.pickedText.length > 16
                ? this.pickedText.substring(0, 16) + '…' : this.pickedText}」`)
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.vm.secondaryColor())
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text('关闭')
                .fontSize(HMOS_FONT_BODY_S)
                .fontColor(this.vm.panelForeground())
                .opacity(0.7)
                .height(TOUCH_TARGET)
                .padding({ left: 8, right: 8 })
                .onClick(() => {
                  this.clearPickedText();
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')

            // 动作条：Flex 换行，窄屏也不会挤出屏幕
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(TEXT_SELECT_ACTIONS, (act: TextSelectAction) => {
                Text(act.label)
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(act.implemented
                    ? this.vm.panelForeground() : this.vm.secondaryColor())
                  .opacity(act.implemented ? 1 : MORE_DISABLED_OPACITY)
                  .height(TOUCH_TARGET)
                  .padding({ left: 12, right: 12 })
                  .borderRadius(HMOS_RADIUS_CARD)
                  .backgroundColor(act.implemented
                    ? Md3ColorScheme.withAlpha(this.vm.accentColor(), 0.12)
                    : Md3ColorScheme.withAlpha(this.vm.dividerColor(), 0.5))
                  .margin({ right: 8, top: 6 })
                  .onClick(() => {
                    this.onTextAction(act.id);
                  })
                  .hoverEffect(HoverEffect.Highlight)
              }, (act: TextSelectAction) => `tsel-${act.id}-${act.implemented}`)
            }
            .width('100%')
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
          .backgroundColor(this.vm.panelColor())
          .borderRadius(HMOS_RADIUS_CARD)
          .margin({ left: 16, right: 16, bottom: 24 })
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.Transparent)
      }

      // ③ 常驻底栏信息条：菜单收起时也显示（对齐微信读书，沉浸阅读不丢书名/时间/电量）
      if (!this.menuVisible) {
        Column() {
          Blank()
          Row() {
            Text(this.vm.chapterPositionText() + ' · ' + this.vm.bookPercentText())
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.vm.secondaryColor())
              .maxLines(1)
            Blank()
            Text(this.vm.bookName)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.vm.panelForeground())
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: '40%' })
            Blank()
            Text(this.statusInfoText())
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.vm.secondaryColor())
              .maxLines(1)
          }
          .width('100%')
          // 自带一层页面底色（92%），正文不会从字缝里透出来；留一点通透感不显生硬
          .backgroundColor(Md3ColorScheme.withAlpha(this.vm.backgroundColor(), 0.92))
          .padding({ left: 20, right: 20, top: 6, bottom: 2 })
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.Transparent)
      }

      // ④ 底部进度条 + 上/下一章（用 Blank 顶到底部，避免依赖 position 百分比）
      if (this.menuVisible) {
        Column() {
          Blank()
          // 底栏面板：上面一行是常用入口，下面一行是章节进度
          Column() {
            Row() {
              this.readerTool(TOOL_BACK)
              this.readerTool(TOOL_TOC)
              this.readerTool(TOOL_BOOKMARK)
              this.readerTool(TOOL_SEARCH)
              this.readerTool(TOOL_FONT)
              this.readerTool(TOOL_READALOUD)
              // 「分享」放最末（更多之前）；更多永远是宫格最后一项
              this.readerTool(TOOL_SHARE)
              this.moreTool()
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .padding({ top: 6, bottom: 2 })

            // 信息行：左侧章节/进度、中间书名、右侧时间·电量（对齐微信读书底栏信息条）
            Row() {
              Text(this.vm.chapterPositionText() + ' · ' + this.vm.bookPercentText())
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.vm.secondaryColor())
                .maxLines(1)
              Blank()
              Text(this.vm.bookName)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.vm.panelForeground())
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: '40%' })
              Blank()
              Text(this.statusInfoText())
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.vm.secondaryColor())
                .maxLines(1)
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 4 })

            // 进度行：两端是上/下一章，中间可拖动的进度条
            Row() {
              Text(this.vm.hasPrevChapter() ? '上一章' : '已是首章')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.vm.hasPrevChapter() ? this.vm.panelForeground() : this.vm.secondaryColor())
                .height(TOUCH_TARGET)
                .padding({ left: 8, right: 8 })
                .onClick(() => {
                  this.goPrev();
                })
                .hoverEffect(HoverEffect.Highlight)
              Column() {
                Progress({ value: this.progressValue(), total: 100, type: ProgressType.Linear })
                  .width('100%')
                  .height(PROGRESS_HEIGHT)
                  .color(this.vm.accentColor())
                  .backgroundColor(this.vm.dividerColor())
                Slider({ value: this.progressValue(), min: 0, max: 100, step: 1 })
                  .width('100%')
                  .height(24)
                  .selectedColor(this.vm.accentColor())
                  .onChange((value: number) => {
                    this.seekChapter(value);
                  })
              }
              .layoutWeight(1)
              .padding({ left: 4, right: 4 })
              Text(this.vm.hasNextChapter() ? '下一章' : '已是末章')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.vm.hasNextChapter() ? this.vm.panelForeground() : this.vm.secondaryColor())
                .height(TOUCH_TARGET)
                .padding({ left: 8, right: 8 })
                .onClick(() => {
                  this.goNext();
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .height(BOTTOM_BAR_HEIGHT - 24)
            .padding({ left: 4, right: 4, bottom: 4 })          }
          .width('100%')
          // 悬浮胶囊 + 半透明底（同朗读播放条）。
          // 材质在本位置不生效（内容区自绘浮条，不在沉浸光感的生效范围内），
          // 0.97 的底色负责挡住正文透出、避免重影，读字优先。
          .backgroundColor(Md3ColorScheme.withAlpha(this.vm.panelColor(), 0.97))
          .borderRadius(HMOS_RADIUS_BUTTON)
          .border({ width: 1, color: Md3ColorScheme.withAlpha(this.vm.dividerColor(), 0.5) })
          .shadow({ radius: 20, color: SemanticColors.shadow(ThemeTokens.current()), offsetX: 0, offsetY: -4 })
          .clip(true)
          .margin({ left: 16, right: 16, bottom: 12 + this.navInsetVp() })
        }
        .width('100%')
        .height('100%')
        // 这个全屏容器只用来把底栏贴到底部，但它压在顶栏之上会把顶栏的点击全吃掉，
        // 设为 Transparent：自己不响应，子节点（底栏按钮）照常响应，事件可穿透到下层
        .hitTestBehavior(HitTestMode.Transparent)
      }
      // webView:true 书源规则需要后台 WebView 渲染（Nuxt/Vue SPA 正文）
      HiddenWebViewHost()
      // 更多菜单浮层（GAP-P0-02）：放在性能浮层之前，让性能浮层仍是最上层
      BottomSheet({
        show: this.moreVisible,
        title: '更多',
        sheetHeight: MORE_SHEET_HEIGHT,
        showClose: true,
        bottomInset: this.navInsetVp(),
        // 面板底/材质赋色/标题字色与 moreSheetContent 的阅读主题色同源，
        // 避免强制深色下「App 深底 + 阅读浅主题深字」导致看不清
        usePanelTheme: true,
        panelBg: this.vm.panelColor(),
        panelFg: this.vm.textColor(),
        panelDark: this.isDarkTheme(),
        // 内容来自 contentSlot，不显示 items 空态
        showEmptyHint: false,
        onClose: () => {
          this.moreVisible = false;
        },
      }) {
        this.moreSheetContent()
      }
      // 划线/笔记编辑面板（GAP-P0-03）：与更多菜单同为浮层，放性能浮层之前
      MarkingSheet({
        show: this.markingVisible,
        effect: this.markingEffect,
        color: this.markingColor,
        note: this.markingNote,
        selectedText: this.markingText,
        isEditing: this.markingEditing,
        busy: this.markingBusy,
        onEffect: (e: string) => {
          this.markingEffect = e;
        },
        onColor: (c: number) => {
          this.markingColor = c;
        },
        onNoteChange: (n: string) => {
          this.markingNote = n;
        },
        onSave: () => {
          this.saveMarking();
        },
        onDelete: () => {
          this.deleteMarking();
        },
        onClose: () => {
          this.closeMarking();
        },
      })
      // 性能浮层（lab.showPerfOverlay）：必须放在 Stack 最后，否则会被不透明的
      // 正文层 / 底栏盖住（真机实测：dumpLayout 有文字但截图完全看不见）。
      // Row 撑满宽度把浮层顶到右上角，且整行 Transparent 不抢正文点击。
      Row() {
        PerfOverlay()
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .hitTestBehavior(HitTestMode.Transparent)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.vm.backgroundColor())
    }
    // 原来这层是 Navigation，靠 hideTitleBar(true) 藏标题栏。实测藏是藏了，
    // 但内容区顶端仍然让出约一条标题栏的高度（1260×2844 上是 200 多 px），
    // 正文永远顶不到状态栏。顶栏本来设计成永久隐藏，Navigation 在这里只剩下
    // 占位这一个作用，换成普通 Column，正文才能真正上顶到状态栏。
    .width('100%')
    .height('100%')
    .bindSheet($$this.sheetVisible, this.sheetContent, {
      height: this.sheetMode === 1 ? 420 : (this.sheetMode === 3 ? 560 : (this.sheetMode === 4 ? 520 : 460)),
      dragBar: true,
      showClose: false,
      // 阅读面板固定用不透明阅读主题 panelColor 实底（不接 systemMaterial，防强制深色下
      // 系统 SheetPage 深底盖住面板色导致深底深字）；背景色与 sheetRootColor() 完全一致。
      systemMaterial: undefined,
      backgroundColor: Md3ColorScheme.withAlpha(this.vm.panelColor(), 1),
      // 标题与关闭按钮在 sheetContent 顶部自绘（readerSheetHeader，取阅读主题字色）
      title: undefined
    })
    .width('100%')
    .height('100%')
    .backgroundColor(this.vm.backgroundColor())
    }
  }
}
