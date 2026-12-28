/**
 * 漫画阅读页（书籍详情/目录 → 漫画章节 / 上游 MainRouteReadManga）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/book/read/MangaReaderActivity.kt + ui/book/read/page/MangaPageView.kt
 *
 * 阅读形态：上游是 ViewPager 一页一屏（可切左右/上下、双页、裁边）。
 * 本工程第一版用**竖向连续滚动**（条漫模式）—— 这是中文网络漫画的主流排版，
 * 且不需要分页测量就能保证不裁切；横向翻页/双页/裁边属于后续增强，配置项已在
 * settings/ 里占位（SettingsMangaPage）。
 *
 * 数据链路（全部复用既有模块，不新造）：
 *   章节正文 ← service/ChapterCache.readContent(bookUrl, chapterIndex)
 *     （正文里是 <img src> 列表；若未缓存则明确提示先打开一次）
 *   图片地址解析 ← comic/MangaPageParser.parse(content, baseUrl)
 *     （负责相对地址 / 协议相对地址 / data: 直通）
 *
 * 已覆盖：竖向连续滚动、章内上一章/下一章、图片磁盘缓存 + 前后预取（MangaLoader：
 *   并发 3、按 URL 哈希落盘到 cache/manga/<书哈希>/<章>/）、缓存进度提示。
 * 未覆盖（如实标注）：双指缩放拖拽、长按保存到相册。
 */
import { router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { pasteboard, BusinessError } from '@kit.BasicServicesKit';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { AppPrefs } from '../utils/AppPrefs';
import { SettingsBridge, KEY_MANGA_RIGHT_TO_LEFT, KEY_MANGA_CROP_BORDERS,
  KEY_MANGA_DOUBLE_PAGE } from '../utils/SettingsBridge';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { BookChapter } from '../core/BookChapter';
import { ChapterCache } from '../service/ChapterCache';
import { BookDao } from '../data/dao/BookDao';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { Book } from '../core/Book';
import { BookSource } from '../core/BookSource';
import { HttpClient, StrResponse } from '../net/HttpClient';
import { ChapterRefreshResult, refreshChapterUrl, looksTimeSensitive } from '../net/ChapterUrlRefresher';
import { WidgetSnapshot } from '../utils/WidgetSnapshot';
import { AnalyzeRule, RuleVariableStore } from '../rule/engine/AnalyzeRule';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { injectSourceContext } from '../rule/engine/SourceContext';
import { MangaPageParser, MangaPage } from '../comic/MangaPageParser';
import {
  MangaLoader, MangaLoaderConfig, MangaPageLoad, HttpMangaImageFetcher
} from '../comic/MangaLoader';
import fs from '@ohos.file.fs';
import { FileUtils } from '../utils/FileUtils';
import { LocalBookLoader } from '../book/LocalBookLoader';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_TAG, HMOS_TITLE_BAR_HEIGHT,
  HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { HIcon } from '../ui/HarmonyIcon';
import { BottomSheet, SheetActionItem } from '../ui/BottomSheet';
import { BookmarkDao } from '../data/dao/BookmarkDao';
import { Bookmark } from '../core/Bookmark';
import { PageFlipMode, PAGE_FLIP_MODES, PAGE_FLIP_LABELS, nextPageFlipMode } from '../viewmodel/SettingsViewModel';
import { image } from '@kit.ImageKit';
import { componentSnapshot } from '@kit.ArkUI';
import { PageCurlOverlay } from '../ui/PageCurlOverlay';
import { PageCurlGeometry } from '../core/PageCurlGeometry';

/**
 * Image.onComplete 的回调参数（SDK 里是内联匿名类型，ArkTS 严格模式必须显式声明）。
 * 只用到 width/height —— 图片的**原始像素**尺寸，用来算宽高比。
 */
/** 图片解码尺寸（sourceSize 用，ArkTS 要求显式类型） */
interface ImageDecodeSize {
  width: number;
  height: number;
}

interface ImageLoadEvent {
  width: number;
  height: number;
  componentWidth: number;
  componentHeight: number;
  loadingStatus: number;
  contentWidth: number;
  contentHeight: number;
  contentOffsetX: number;
  contentOffsetY: number;
}

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

/**
 * 底栏工具序号。
 *
 * ⚠ 与文字阅读页（ReaderPage 的 TOOL_*）是两套表，不要混用：漫画没有正文，
 * 「搜索正文 / 字号 / 朗读」在这里没有意义，所以只保留通用的那几项。
 * 序号**不代表显示顺序**，显示顺序由 build() 里 mangaTool(...) 的调用顺序决定。
 */
const MTOOL_BACK: number = 0;
const MTOOL_TOC: number = 1;
const MTOOL_BOOKMARK: number = 2;
const MTOOL_SHARE: number = 3;
const MTOOL_SETTINGS: number = 4;
const MTOOL_MORE: number = 5;

/** 「更多」弹层基础高度（vp）：4 个选项 + 标题刚好够，不用再上拉 */
const MORE_SHEET_HEIGHT: number = 340;

/**
 * 工具栏「亮相」时长（ms）。
 *
 * 进页时先亮出来，让用户知道这里有目录/书签/分享，随后自动淡出进入沉浸阅读。
 * 视频播放器是同一套心智：控件不会一直压着画面，但也不会一进来就藏得没影。
 */
const TOOLBAR_AUTO_HIDE_MS: number = 2600;

/**
 * 越界翻章阈值（vp）—— **比一次章内翻页滑动更长**。
 *
 * 两个门槛同时满足才换章（见 onReaderTouch）：
 *   ① 这一按**必须按在边界上**（按下时列表已经贴底/贴顶）；
 *   ② 按下后还要再推这么远。
 *
 * ① 是关键：原来只看位移，一次"从中间甩到底"的滑动，收尾时已经贴底，
 * 剩下的位移直接把章翻过去 —— 读者想看最后一页反而被翻走。
 * 现在「把你带到最后一页的那一下」永远不算翻章，必须松手后再来一下。
 *
 * ② 的取值参考：章内滑动一屏 ≈ 300~400vp，取 280vp（约 1/3 屏）保证
 * 「只是想再蹭一点看末尾」不会被误判成换章。
 */
const EDGE_TURN_THRESHOLD: number = 280;

/** 翻章提示停留时长（ms） */
const CHAPTER_HINT_MS: number = 1800;

/**
 * 「撑满高度」允许的最大放大倍数（相对图片原始像素）。
 *
 * 超宽页撑满高度是为了让折叠页/跨页分镜的细节看得清，前提是这一页本来就**很高**
 * （放大倍数接近 1）。章节末尾那种 800×389 的收尾横幅比视口宽得多、却只有一屏的
 * 1/6 高，撑满高度等于放大近 6 倍 —— 一屏只能看到一小块，读者看到的是一张"坏了"的图。
 * 超过这个倍数就退回按宽度适配（整张可见，想细看再双指放大）。
 */
const WIDE_MAX_UPSCALE: number = 2;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

class MangaParams {
  bookUrl: string = '';
  chapterIndex: number = 0;
  chapterTitle: string = '';
  /**
   * 书签/阅读记录带过来的「章内位置」。
   *
   * 漫画里这个值是**页序号**（与 books.durChapterPos 同一口径），不是字符偏移 ——
   * BookmarkPage 跳转时一律传 chapterPos，文字书当字符位置、图片书当页号。
   * 少了它，漫画书签点进去只能落到章首，书签等于没用。
   */
  chapterPos: number = 0;
  /**
   * 进入后直接落到**末页**。
   *
   * 「在顶部继续下拉 → 上一章」时用：上一章要从末尾接着往前读，
   * 落回章首等于把读者推回它已经看完的地方。
   * 与 chapterPos 互斥，同时传时 toEnd 优先。
   */
  toEnd: boolean = false;
}

/**
 * 漫画页的懒加载数据源。
 *
 * ⚠ 为什么必须用 LazyForEach 而不是 ForEach：
 * `ForEach` 会**一次性构建列表里所有页**的 Image 组件。一本 100 页的漫画就是
 * 100 张位图同时申请 —— 每张按屏宽解码也要 3~6 MB，合计几百 MB，真机上直接
 * 内存耗尽：系统开始杀进程，PDF 渲染、图片解析、书源抓取全部失败。
 * `LazyForEach` 只构建可见的那几页，滚出屏幕立刻回收，内存占用是恒定的。
 */
class MangaPageSource implements IDataSource {
  private items: MangaPage[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): MangaPage {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const pos: number = this.listeners.indexOf(listener);
    if (pos >= 0) {
      this.listeners.splice(pos, 1);
    }
  }

  /** 整体换一批数据（首次加载 / 切章 / 失败清空） */
  reset(items: MangaPage[]): void {
    this.items = items;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }
}

/** 普通页最大缩放倍数（上游 MangaReaderScreen 同量级） */
const MAX_ZOOM: number = 4;
/**
 * 超宽页（横向长图）的最大缩放倍数。
 *
 * 超宽页走「整页缩略」：一眼看全整页，代价是 5.5:1 的折叠说明书缩到屏宽后
 * 高度只剩约 64vp，字小到读不了。必须靠双指放大看细节，所以上限要比普通页大。
 * 缩略宽度约 353vp，8 倍 ≈ 2824vp，配合原生分辨率解码（不降采样）在 3~4 倍内
 * 仍是 1:1 像素，越往上才开始拉伸变糊。
 */
const MAX_ZOOM_WIDE: number = 8;
/**
 * 超宽页横向最多撑到几屏宽。
 *
 * 撑满高度后的宽度 = 可用高度 × 宽高比。5.5:1 的折叠说明书在 714vp 高的屏上
 * 就是约 3900vp（约 11 屏），这属于正常范围。上限只为挡住极端长图
 * （30:1 那种会把滚动内容撑到几万 vp，拖垮布局）。
 */
const MAX_WIDE_SCREENS: number = 24;
/**
 * 图片解码单边上限。GPU 纹理常见上限是 4096，超过后 Image 组件解码失败会
 * **显示空白**（真机症状：图已生成、提示「已缓存 N/N 页」，但页面全白）。
 * 渲染侧已把输出压到 ≤4000，这里再兜一道，兼容走「无参整页渲染」时的超大图。
 */
const MAX_DECODE_SIDE: number = 4096;
/** 漫画进度落盘节流（毫秒）。翻页密集时别每页都写库 */
const PROGRESS_SAVE_MS: number = 5000;

@Entry
@Component
struct MangaReaderPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  @State private chapterIndex: number = 0;
  @State private chapterTitle: string = '';
  /** 书名 / 作者：书签按「书名+作者」关联、分享要带书名，都要在进页时查一次 books 表 */
  @State private bookName: string = '';
  @State private bookAuthor: string = '';
  /** 「更多」底部弹层 */
  @State private moreVisible: boolean = false;
  /**
   * 底部工具栏是否展开。
   *
   * 原来它是 Column 的第二个子节点（常驻底栏），一整条压在图片下沿：
   * 条漫每屏本来就短，两百多 vp 被工具条吃掉，读者实际能看到的内容只剩七成。
   * 改成浮层 + 可收起：进页亮一下给用户认路，随后自动淡出，点画面任意处再唤出。
   */
  @State private toolbarVisible: boolean = true;
  /** 翻章提示（"已到最后一页，正在加载下一章"之类），空串 = 不显示 */
  @State private chapterHint: string = '';
  /** 书签正在写入（防连点写两条同毫秒书签） */
  private bookmarkBusy: boolean = false;
  @State private pages: MangaPage[] = [];
  /**
   * 列表真正的数据源（懒加载）。`pages` 只用来做长度/判空等状态判断，
   * 渲染一律走 pageSource —— 否则 ForEach 会把整本漫画一次性解码。
   */
  private pageSource: MangaPageSource = new MangaPageSource();
  @State private isLoading: boolean = false;
  @State private loadError: string = '';
  @State private hasPrev: boolean = false;
  @State private hasNext: boolean = false;

  private chapterDao: BookChapterDao | null = null;
  private bookDao: BookDao | null = null;
  private sourceDao: BookSourceDao | null = null;
  /** 页序号 → 本地缓存文件路径（下载落盘后可离线看，页与页之间不再重复请求） */
  @State private localPaths: Map<number, string> = new Map<number, string>();

  /* ── 缩放/拖拽（对照上游 MangaReaderScreen 的双指缩放与双击） ── */
  /** 当前被缩放的页序号（-1 = 没有页处于缩放态） */
  @State private zoomPageIndex: number = -1;
  /** 缩放倍数 */
  @State private zoomScale: number = 1;
  /** 捏合开始时的基准倍数（ArkUI 的 e.scale 是相对手势起点的累积值） */
  private zoomBaseScale: number = 1;
  /** 缩放后的平移量 */
  @State private zoomDx: number = 0;
  @State private zoomDy: number = 0;

  /** 预加载后续页（对照上游 setting.manga.preloadNext）；关掉可省流量 */
  @State private preloadNext: boolean = true;
  /** 图片质量（对照上游 setting.manga.quality）：low / medium / high */
  @State private imageQuality: string = 'high';
  /** 正在按书源规则抓正文（首次打开某一章时） */
  @State private fetchingContent: boolean = false;
  /** 从右到左阅读（setting.manga.rightToLeft）：翻转图片列表的水平排列 */
  @State private rightToLeft: boolean = false;
  /** 自动裁白边（setting.manga.cropBorders）：裁掉扫描件四周留白 */
  @State private cropBorders: boolean = false;
  /** 横屏双页（setting.manga.doublePageLandscape）：横屏时两页并排 */
  @State private doublePageLandscape: boolean = true;
  /** 当前是否横屏（由窗口尺寸变化更新） */
  @State private isLandscape: boolean = false;
  /** 加载器（磁盘缓存 + 并发限制 + 前后预取） */
  private loader: MangaLoader | null = null;
  /** PDF 页缓存自愈只做一次（渲染失败时不要反复重试） */
  private pdfRebuilt: boolean = false;
  private prefetching: boolean = false;
  /** 已经渲染到的最远页（决定续预取起点） */
  private seenIndex: number = 0;
  /**
   * 列表**首个可见页**。
   *
   * 存进度只能存这个，不能存 `seenIndex` —— 后者是"滚到过的最远页"，
   * 一屏显示 3-4 页时它比真实阅读位置靠后一屏，恢复时就会多进一屏
   * （用户报的"重新打开会多进 3 张图"）。
   * `seenIndex` 继续只用于预取：它是"最远到过哪"，正好适合判断该拉哪些图。
   */
  private visibleStart: number = 0;
  /**
   * 进度已就绪 = 恢复流程走完，可以开始往库里写。
   *
   * 没有它的话：进页面 → List 先报 onScrollIndex(0,…) → visibleStart=0
   * → 用户还没滚到恢复位就退出 → saveProgress(true) 把 0 写进库，
   * 真实进度被自己的初始状态覆盖掉。
   */
  private progressReady: boolean = false;
  /** 列表滚动器：恢复上次读到的页需要它 */
  private listScroller: Scroller = new Scroller();
  /** 待恢复的页序号（-1 = 不需要恢复） */
  private resumePage: number = -1;

  /* ── 进度锚点（对照参考项目 MangaWebtoonViewportAnchor）──
   * durChapterPos 只存页序号，图片尺寸变化/相邻章插入都会让页码错位。
   * 额外按「书+章」存当前页的图片 URL（key），恢复时优先按 key 定位，
   * 页码只作兜底。存 AppPrefs 不改数据库 schema。 */
  private anchorKey: string = '';
  private anchorChapter: number = -1;
  /** 进章后直接落到末页（「上一章」从末尾接读） */
  private resumeToEnd: boolean = false;
  /** 上次进度落盘时间（节流用） */
  private lastProgressSave: number = 0;

  /* ── 越界翻章（到底再上推 → 下一章；到顶再下拉 → 上一章） ── */
  /** 按下时的手指 Y（vp），用位移量而不是绝对坐标判断方向 */
  private edgeTouchY: number = 0;
  /** 按下那一刻列表是否已经贴底 / 贴顶（决定这一按有没有翻章资格） */
  private edgeStartAtBottom: boolean = false;
  private edgeStartAtTop: boolean = false;
  /** 一次触摸里是否已经触发过翻章（防同一次拖动重复翻） */
  private edgeTurnFired: boolean = false;
  /** 翻章进行中（router.replaceUrl 到新页面挂载之间会有一小段空窗） */
  private turning: boolean = false;

  /* ── 图片翻页（页漫：一张图一页，复用文字书的翻页模式设置） ── */
  /**
   * 漫画独立翻页模式（不跟随文字书全局设置）：
   * 0=翻页（一张图一页，用 cover/slide/fade 特效）/ 4=滚动（条漫连续滚动）。
   * 用户可在「更多」菜单里切；落盘用 AppPrefs，重启保留。
   */
  @StorageLink('mangaFlipMode') mangaFlipMode: number = PageFlipMode.COVER;

  /* ── 九宫格点击动作（对照参考项目 clickActions）──
   * 动作码：-1 无 / 0 菜单 / 1 下一页 / 2 上一页 / 3 下一章 / 4 上一章。
   * 索引 = row*3+col（0=左上 … 8=右下）。默认与上游一致。 */
  private static readonly DEFAULT_CLICK_ACTIONS: number[] =
    [-1, -1, 1, 2, 0, 1, 2, 1, 1];
  @State private clickActions: number[] = MangaReaderPage.DEFAULT_CLICK_ACTIONS.slice();
  /** 九宫格点击设置弹层 */
  @State private clipGridVisible: boolean = false;
  /** 翻页模式下的当前页序号 */
  @State private mangaPageIndex: number = 0;
  /** 翻页动画位移（vp）：cover/slide/parallax 用 */
  @State private flipDx: number = 0;
  /** 翻页动画透明度：fade 用 */
  @State private flipOpacity: number = 1;
  /** 是否正在播翻页动画（防连点） */
  private flipAnimating: boolean = false;
  /** 章末过渡态：翻到最后一页再翻一次进入，显示下一章预告卡（对照参考 ChapterTransition） */
  @State private atChapterTransition: boolean = false;

  /* ── 卷曲档（仿真/iOS/谷歌）状态：复用文字书的 PageCurlOverlay + Geometry ── */
  @State private curlActive: boolean = false;
  @State private curlTouchX: number = 0;
  @State private curlTouchY: number = 0;
  @State private curlCornerX: number = 0;
  @State private curlCornerY: number = 0;
  @State private curlMaxSpan: number = 0;
  @State private curlSnapshotRev: number = 0;
  private curlForward: boolean = true;
  private curlSweepTimer: number = -1;
  private curlSettleTimer: number = -1;
  private curlStartX: number = 0;
  private curlStartY: number = 0;
  private curlDir: number = 0;
  private curlCaptureGen: number = 0;
  /** 当前折页快照（原生内存，必须显式 release；对照 ReaderPage.discardSnapshot） */
  private curlSnapshot: image.PixelMap | null = null;
  /** 普通翻页 setTimeout 句柄（换章/离页要能取消，否则回调写回旧章页位） */
  private flipTimer: number = -1;
  /** 工具栏自动收起定时器；-1 = 没有 */
  private toolbarTimer: number = -1;
  /** 第四层④：漫画阅读同样自动全屏沉浸；与文字阅读共用 reader.immersive.b 设置 */
  private immersiveOn: boolean = false;
  /** 翻章提示定时器 */
  private hintTimer: number = -1;

  /** 首次显示紧跟 aboutToAppear，跳过一次，避免开页查两遍库 */
  private firstShowHandled: boolean = false;

  /**
   * 从子页返回时刷新。本页是 @Entry 页面，这个钩子由框架调用;
   * 缺了它就是「在子页改完数据，返回看到的还是旧列表」。
   * 这里调用的方法与 aboutToAppear 里是同一个，行为一致。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    // 第四层④：从子页返回/系统下拉回来时，系统条状态可能被别的页面改过，
    // 每次回到漫画阅读都重新落地一次沉浸。
    this.applyWindowImmersive(this.immersiveOn);
    this.loadMangaPrefs();
  }

  onPageHide(): void {
    // router.pushUrl 跳子页只触发 onPageHide、不销毁本页（aboutToDisappear 不跑）。
    // 不在这里恢复系统条，子页就会继承全屏布局、顶部栏顶进状态栏。
    if (this.immersiveOn) {
      this.applyWindowImmersive(false);
    }
  }

  aboutToDisappear(): void {
    // 退出必须立即写：节流窗口内离开的话，这次阅读位置就丢了
    this.saveProgress(true);
    // 第四层④：退出漫画阅读必须恢复系统条，否则其他页面会顶到状态栏底下。
    // 翻章已是「原地换章」、不重建页面，所以这里只在真正离页时执行。
    if (this.immersiveOn) {
      this.applyWindowImmersive(false);
    }
    // 定时器不清理会在页面销毁后继续回调，操作已失效的 @State
    this.clearToolbarTimer();
    if (this.hintTimer !== -1) {
      clearTimeout(this.hintTimer);
      this.hintTimer = -1;
    }
    // 翻页/卷曲：取消在途动画 + 丢弃原生内存快照（对照 ReaderPage.aboutToDisappear）
    this.cancelCurlAnimations();
    this.discardCurlSnapshot();
  }

  aboutToAppear(): void {
    this.loadMangaPrefs();
    this.detectOrientation();
    // 进页先把工具条亮出来（给用户认路：这里有目录/书签/分享），
    // 2.6 秒后自动淡出，进入沉浸阅读。
    this.showToolbar();
    const params = router.getParams() as MangaParams;
    if (params !== undefined && params !== null) {
      this.bookUrl = params.bookUrl !== undefined ? params.bookUrl : '';
      this.chapterIndex = params.chapterIndex !== undefined ? params.chapterIndex : 0;
      this.chapterTitle = params.chapterTitle !== undefined ? params.chapterTitle : '';
      // 书签/阅读记录带过来的页位（见 MangaParams.chapterPos 注释）
      if (params.chapterPos !== undefined && params.chapterPos > 0) {
        this.resumePage = params.chapterPos;
      }
      // 「上一章」从末尾接读（见 MangaParams.toEnd 注释）
      this.resumeToEnd = params.toEnd === true;
    }
    if (this.bookUrl.length === 0) {
      this.loadError = '缺少 bookUrl 参数';
      return;
    }
    // 没带 chapterIndex 说明是从书架/详情页直接点进来的 —— 要接着上次读。
    // 带了就用传进来的章（目录、翻章跳转都走这条）。
    const fromParam: boolean = params !== undefined && params !== null
      && params.chapterIndex !== undefined;

    DbProvider.awaitStore().then(async (store: relationalStore.RdbStore): Promise<void> => {
      this.chapterDao = new BookChapterDao(store);
      this.bookDao = new BookDao(store);
      this.sourceDao = new BookSourceDao(store);
      // 书名/作者：书签与分享都要用。原来这里只在「没有参数」时才查书，
      // 于是从目录进漫画时书名为空，书签会存成空书名（书签页按书名+作者查，等于丢了）。
      const book: Book | null = await this.bookDao.getBook(this.bookUrl);
      if (book !== null) {
        this.bookName = book.name;
        this.bookAuthor = book.author;
        if (!fromParam) {
          if (book.durChapterIndex > 0) {
            this.chapterIndex = book.durChapterIndex;
          }
          // 页位留到图片加载完再滚 —— 那时 List 才有足够高度的内容
          if (book.durChapterPos > 0) {
            this.resumePage = book.durChapterPos;
          }
        }
      }
      await this.load();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  /**
   * 漫画阅读进度落盘。
   *
   * 写的是 `books` 表的 `durChapterIndex` / `durChapterPos` / `durChapterTime`
   * —— 与文字阅读、朗读**共用同一组字段**（同一本书"读到哪"只有一个位置）。
   *
   * `durChapterTime` 是整个链路的关键：书架「最近阅读」和「最新或阅读」两种
   * 排序都读它。以前漫画从不写这三个字段，所以漫画既不能断点续读，在书架
   * 里也永远排在最后。
   *
   * @param force true = 立即写（退出页面/切章时），false = 受 5 秒节流
   */
  /** 锚点存储键：按书 + 章隔离，URL 做键名会太长，用长度+哈希摘要 */
  private anchorPrefKey(chapter: number): string {
    let hash: number = 0;
    for (let i: number = 0; i < this.bookUrl.length; i++) {
      hash = (hash * 31 + this.bookUrl.charCodeAt(i)) | 0;
    }
    return 'setting.manga.anchor.' + hash + '.' + chapter;
  }

  /** 读取本章锚点：异步，读取后若章号仍匹配则按 key 定位页位 */
  private restoreAnchor(chapter: number): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    AppPrefs.getString(ctx, this.anchorPrefKey(chapter), '')
      .then((raw: string): void => {
        if (raw.length === 0 || chapter !== this.chapterIndex) {
          return;
        }
        try {
          const obj: object = JSON.parse(raw) as object;
          const key: string = (obj as Record<string, string>)['key'] ?? '';
          if (key.length === 0) {
            return;
          }
          const idx: number = this.pages.findIndex((p: MangaPage): boolean => p.url === key);
          if (idx >= 0) {
            this.anchorKey = key;
            this.anchorChapter = chapter;
            // 锚点命中：异步回调里直接定位（此时 load 的同步恢复早已跑完）
            this.resumePage = -1;
            this.mangaPageIndex = idx;
            this.visibleStart = idx;
            if (this.isFlipMode()) {
              this.progressReady = true;
            } else {
              setTimeout((): void => {
                try {
                  this.listScroller.scrollToIndex(idx, false, ScrollAlign.START);
                  this.visibleStart = idx;
                } catch (e) {
                  console.warn('[MangaReader] 锚点定位失败: ' + `${e}`);
                }
                this.progressReady = true;
              }, 120);
            }
          }
        } catch (e) {
          console.warn('[MangaReader] 锚点解析失败: ' + `${e}`);
        }
      }).catch((): void => {});
  }

  private saveProgress(force: boolean): void {
    const dao: BookDao | null = this.bookDao;
    if (dao === null || this.bookUrl.length === 0) {
      return;
    }
    // 恢复流程未走完，此时 visibleStart 还是初始 0，写进去就是自毁进度
    if (!this.progressReady) {
      return;
    }
    const now: number = Date.now();
    if (!force && now - this.lastProgressSave < PROGRESS_SAVE_MS) {
      return;
    }
    this.lastProgressSave = now;
    // 锚点：记录当前页图片 URL（key），恢复时按 key 定位而非纯页码。
    // 只在可见页有效时写，避免加载中 pages 为空写入空 key。
    if (this.visibleStart >= 0 && this.visibleStart < this.pages.length) {
      this.anchorKey = this.pages[this.visibleStart].url;
      this.anchorChapter = this.chapterIndex;
      const ctx = getContext(this) as common.UIAbilityContext;
      AppPrefs.setString(ctx, this.anchorPrefKey(this.chapterIndex),
        JSON.stringify({ key: this.anchorKey, chapter: this.anchorChapter }))
        .catch((): void => {});
    }
    // durChapterPos 记"本章顶部可见的是第几页" —— 恢复时把这页对到屏幕顶部，
    // 位置才和离开时一致。
    dao.upReadProgress(this.bookUrl, this.chapterIndex, this.visibleStart, now)
      .catch((e: Error): void => {
        console.warn('[MangaReader] 进度落盘失败: ' + e.message);
      });
    // 服务卡片：漫画也联动（书型全覆盖），进度按「第 N 章 · 第 M 页」文案
    WidgetSnapshot.syncFromReader(getContext(this) as common.Context,
      this.bookName, this.chapterTitle,
      '第 ' + (this.chapterIndex + 1) + ' 章 · 第 ' + (this.visibleStart + 1) + ' 页',
      this.bookUrl);
  }

  /**
   * 本章图片缓存目录：cache/manga/<bookUrl 哈希>/<chapterIndex>/。
   * 章级目录便于「清一章」和「整本清理」，与 MangaLoader 的设计约定一致。
   */
  private cacheDirFor(): string {
    const base: string = FileUtils.cacheDir();
    let hash: number = 0;
    for (let i = 0; i < this.bookUrl.length; i++) {
      hash = (hash * 31 + this.bookUrl.charCodeAt(i)) | 0;
    }
    const dir: string = `${base}/manga/${(hash >>> 0).toString(16)}/${this.chapterIndex}`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      console.warn('[MangaReader] 建缓存目录失败: ' + `${e}`);
    }
    return dir;
  }

  /** 建（或复用）本章加载器 */
  private ensureLoader(): MangaLoader {
    const existing: MangaLoader | null = this.loader;
    if (existing !== null) {
      return existing;
    }
    const config: MangaLoaderConfig = new MangaLoaderConfig(this.cacheDirFor(), 3);
    const created: MangaLoader = new MangaLoader(new HttpMangaImageFetcher(), config);
    this.loader = created;
    return created;
  }

  /**
   * 预取：把「当前可见 + 前后各 prefetchRadius 页」拉下来落盘，并把路径写进 localPaths。
   * 滚动条漫没法精确知道可见页，这里按「已加载到的最大页」往后推窗口。
   */
  private async prefetchFrom(startIndex: number): Promise<void> {
    const loader: MangaLoader | null = this.loader;
    if (loader === null || this.prefetching) {
      return;
    }
    this.prefetching = true;
    try {
      const around: MangaPageLoad[] = await loader.prefetchAround(startIndex);
      if (around.length === 0) {
        return;
      }
      const next: Map<number, string> = new Map<number, string>();
      this.localPaths.forEach((v: string, k: number) => {
        next.set(k, v);
      });
      let changed: boolean = false;
      for (let i = 0; i < around.length; i++) {
        const one: MangaPageLoad = around[i];
        if (one.ok && one.path.length > 0 && next.get(one.index) !== one.path) {
          next.set(one.index, one.path);
          changed = true;
        }
      }
      if (changed) {
        this.localPaths = next;
      }
    } catch (e) {
      console.warn('[MangaReader] 预取失败: ' + `${e}`);
    } finally {
      this.prefetching = false;
    }
  }

  /**
   * 图片签名过期：清掉本章正文缓存 → 重抓正文（内部会先重解析章节直链）
   * → 重新解析出带新签名的图片地址，替换整章页面。用户无感。
   * 失败时保留原页与原错误提示，不破坏阅读。
   */
  private async refreshSignedImages(): Promise<void> {
    try {
      await ChapterCache.removeChapter(this.bookUrl, this.chapterIndex);
      const fresh: string = await this.fetchContentForManga();
      if (fresh.length === 0) {
        console.warn('[MangaReaderPage] 图片签名刷新：重抓正文失败');
        return;
      }
      const parsed: MangaPage[] = MangaPageParser.parse(fresh, this.currentBaseUrl);
      if (parsed.length === 0) {
        console.warn('[MangaReaderPage] 图片签名刷新：解析出 0 页');
        return;
      }
      // 只换图片地址，保留当前阅读页号，避免跳回第 1 页
      const keep: number = this.visibleStart;
      this.pages = parsed;
      this.pageSource.reset(parsed);
      if (keep >= 0 && keep < parsed.length) {
        setTimeout((): void => { this.listScroller.scrollToIndex(keep, false); }, 50);
      }
      this.imgError = '';
      console.info('[MangaReaderPage] 图片签名已更新，共 ' + parsed.length + ' 页');
    } catch (raw) {
      console.warn('[MangaReaderPage] 图片签名刷新异常：' + `${raw}`);
    }
  }

  /** 渲染用地址：优先本地缓存，其次原始 URL（Image 支持远程直连） */
  private srcOf(p: MangaPage): string {
    const local: string | undefined = this.localPaths.get(p.index);
    return local !== undefined && local.length > 0 ? `file://${local}` : p.url;
  }

  /**
   * 从章节 resourceUrl 读本地图片路径。
   * EPUB / UMD / PDF 解析器把抽出的图片 JSON.stringify 后写进这个字段
   * （DAO 有列、此前只有音频用），这里作为漫画阅读的「本地图片源」。
   */
  private static localChapterImages(chapter: BookChapter | null): string[] {
    if (chapter === null || chapter.resourceUrl.length < 2
      || chapter.resourceUrl.charAt(0) !== '[') {
      return [];
    }
    try {
      const arr: ESObject[] = JSON.parse(chapter.resourceUrl) as ESObject[];
      if (!Array.isArray(arr)) {
        return [];
      }
      const out: string[] = [];
      for (let i = 0; i < arr.length; i++) {
        const one: string = `${arr[i]}`;
        if (one.length > 0) {
          out.push(one);
        }
      }
      return out;
    } catch (e) {
      console.warn('[MangaReader] resourceUrl 不是合法图片数组: ' + `${e}`);
      return [];
    }
  }

  private async load(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    this.pages = [];
    this.pageSource.reset([]);
    this.localPaths = new Map<number, string>();
    this.loader = null;
    try {
      // ① 相邻章节可用性（决定上一章/下一章按钮）
      if (this.chapterDao !== null) {
        const prev: BookChapter | null = await this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex - 1);
        const next: BookChapter | null = await this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex + 1);
        this.hasPrev = prev !== null && !prev.isVolume;
        this.hasNext = next !== null && !next.isVolume;
      }

      // ② 章节自身信息（标题 + baseUrl）
      let baseUrl: string = '';
      let curChapter: BookChapter | null = null;
      if (this.chapterDao !== null) {
        const cur: BookChapter | null = await this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex);
        if (cur !== null) {
          curChapter = cur;
          if (this.chapterTitle.length === 0) {
            this.chapterTitle = cur.title;
          }
          baseUrl = cur.url;
          if (baseUrl.length === 0) {
            baseUrl = cur.baseUrl;
          }
        }
      }
      this.currentBaseUrl = baseUrl;

      // ③ 图片来源：本地解析器抽出的图片优先（章节 resourceUrl），
      //    没有才走书源抓正文 + MangaPageParser。这样本地 EPUB/UMD/PDF 的
      //    图片章不用联网、也不会被「书源 ruleContent 为空」判成抓不到内容。
      const localImages: string[] = MangaReaderPage.localChapterImages(curChapter);
      // 缓存自愈：PDF 页图被清掉（清缓存 / 旧版本遗留）时，按源文件重建到同一批路径。
      // 只做一次，避免渲染失败时反复重试拖住阅读页。
      if (localImages.length > 0 && !this.pdfRebuilt
        && this.bookUrl.toLowerCase().endsWith('.pdf')
        && !(await FileUtils.exist(localImages[0]))) {
        this.pdfRebuilt = true;
        ToastHelper.short('页面缓存缺失，正在按源文件重建…');
        const rebuilt: number = await LocalBookLoader.rebuildPdfPages(this.bookUrl);
        if (rebuilt > 0) {
          ToastHelper.short(`已重建 ${rebuilt} 页`);
        }
      }
      let parsed: MangaPage[] = [];
      if (localImages.length > 0) {
        // 图片已在磁盘，直接填 localPaths；srcOf() 会加 file:// 前缀渲染
        for (let i = 0; i < localImages.length; i++) {
          parsed.push(new MangaPage(i, `${localImages[i]}`));
          this.localPaths.set(i, localImages[i]);
        }
      } else {
        let content: string = '';
        const cached: boolean = await ChapterCache.has(this.bookUrl, this.chapterIndex);
        if (cached) {
          content = await ChapterCache.readContent(this.bookUrl, this.chapterIndex);
        }
        if (content.length === 0) {
          this.fetchingContent = true;
          content = await this.fetchContentForManga();
          this.fetchingContent = false;
        }
        if (content.length === 0) {
          this.loadError = '抓不到这一章的内容\n书源可能已失效，或需要登录后才能看';
          return;
        }
        parsed = MangaPageParser.parse(content, baseUrl);
      }
      if (parsed.length === 0) {
        this.loadError = '这一章没有解析到图片\n可能不是漫画章节，或图片地址需要登录后才可见';
        return;
      }
      this.pages = parsed;
      this.pageSource.reset(parsed);
      // 锚点：图片列表就绪后按 key 精确定位（异步，命中则覆盖下面的页码恢复）
      this.restoreAnchor(this.chapterIndex);
      // 图片列表就绪再把滚动条拉到上次读到的页。
      // 必须在这一步之后做：List 要先把 item 建出来、量出高度，
      // scrollToIndex 才有落点（提前调用会滚到 0）。
      // 「上一章」要落到末页，所以目标值在 toEnd 时取最后一页。
      const wantEnd: boolean = this.resumeToEnd;
      this.resumeToEnd = false;
      const target: number = wantEnd ? parsed.length - 1 : this.resumePage;
      if (target >= 0) {
        this.resumePage = -1;
        // 翻页模式：直接定位当前页（不依赖列表 scrollToIndex）
        if (this.isFlipMode()) {
          this.mangaPageIndex = Math.max(0, Math.min(parsed.length - 1, target));
          this.visibleStart = this.mangaPageIndex;
        }
        setTimeout((): void => {
          // 翻页模式没有 List，scrollToIndex 无绑定且会覆盖刚算好的页位 —— 直接早退
          if (this.isFlipMode()) {
            this.progressReady = true;
            return;
          }
          try {
            // ScrollAlign.START：把目标页对到屏幕顶部，与保存时的语义一致。
            // 末页用 END，让最后一页的底边贴住屏幕底边 —— 这样「再上推就换章」
            // 不用先滑一段空白。
            this.listScroller.scrollToIndex(target, false,
              wantEnd ? ScrollAlign.END : ScrollAlign.START);
            this.visibleStart = target;
          } catch (e) {
            console.warn('[MangaReader] 恢复页位失败: ' + `${e}`);
          }
          // 定位落地之后才允许写库
          this.progressReady = true;
        }, 120);
      } else {
        // 不需要恢复（从参数进 / 没有历史进度）→ 立刻可以写
        this.progressReady = true;
      }

      // ⑤ 网络书才装配下载器并预取首屏；本地图片已落盘，跳过 HTTP 下载
      if (localImages.length === 0) {
        const loader: MangaLoader = this.ensureLoader();
        const urls: string[] = [];
        for (let i = 0; i < parsed.length; i++) {
          urls.push(parsed[i].url);
        }
        loader.setPages(urls);
        this.prefetchFrom(0);
      }
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
    } finally {
      this.isLoading = false;
    }
  }

  /**
   * 按书源 ruleContent 抓本章正文，并写进 ChapterCache（之后重看不再发请求）。
   *
   * 链路与 ReadBookViewModel.fetchRawForPrefetch 完全一致，不新造：
   *   书源 → chapter.getAbsoluteURL() → HttpClient.get → AnalyzeRule.getStringAsync
   *   → ChapterCache.write
   *
   * 漫画正文的三种形态（HTML / JSON / 纯文本一行一条）都交给 MangaPageParser，
   * 这里只负责「把书源给的内容原样取回来」—— 不做任何清洗，避免把 <img> 洗掉。
   */
  private async fetchContentForManga(isRetry: boolean = false): Promise<string> {
    if (this.bookDao === null || this.sourceDao === null || this.chapterDao === null) {
      return '';
    }
    try {
      const book: Book | null = await this.bookDao.getBook(this.bookUrl);
      if (book === null || book.origin.length === 0) {
        return '';
      }
      const source: BookSource | null = await this.sourceDao.getBookSource(book.origin);
      if (source === null || source.ruleContent.content.length === 0) {
        return '';
      }
      const chapter: BookChapter | null =
        await this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex);
      if (chapter === null) {
        return '';
      }
      const url: string = chapter.getAbsoluteURL();
      if (url.length === 0) {
        return '';
      }
      const resp: StrResponse = await HttpClient.get(url);
      if (!resp.ok) {
        // 时效签名过期：重解析目录拿新直链重试一次（用户无感）
        if (!isRetry && looksTimeSensitive(url)) {
          const retried: string = await this.retryMangaWithFreshUrl(chapter, source, book.name);
          if (retried.length > 0) {
            return retried;
          }
        }
        return '';
      }
      const analyzer = new AnalyzeRule(SHARED_JS_EVALUATOR);
      analyzer.setVariableStore(chapter as RuleVariableStore);
      injectSourceContext(analyzer, source);
      analyzer.setContent(resp.body, url);
      let text: string = await analyzer.getStringAsync(source.ruleContent.content);
      if (text.length === 0) {
        if (!isRetry && looksTimeSensitive(url)) {
          const retried: string = await this.retryMangaWithFreshUrl(chapter, source, book.name);
          if (retried.length > 0) {
            return retried;
          }
        }
        return '';
      }
      await ChapterCache.write(this.bookUrl, this.chapterIndex, chapter.title, chapter.url,
        text, 'utf-8', book.name);
      return text;
    } catch (raw) {
      console.warn('[MangaReaderPage] 抓正文失败：'
        + (raw instanceof Error ? raw.message : String(raw)));
      return '';
    }
  }

  /** 漫画时效直链过期：重解析目录拿新地址，换 URL 后重试一次 */
  private async retryMangaWithFreshUrl(chapter: BookChapter, source: BookSource,
    bookName: string): Promise<string> {
    const baseUrl: string = chapter.baseUrl.length > 0 ? chapter.baseUrl : source.bookSourceUrl;
    const result: ChapterRefreshResult = await refreshChapterUrl(
      source, baseUrl, bookName, this.bookAuthor, this.bookUrl,
      this.chapterIndex, chapter.title, source.getHeaderMap(''));
    if (result.url.length === 0) {
      console.warn('[MangaReaderPage] 章节直链重解析失败：' + result.reason);
      return '';
    }
    chapter.url = result.url;
    chapter.baseUrl = baseUrl;
    await ChapterCache.removeChapter(this.bookUrl, this.chapterIndex);
    console.info('[MangaReaderPage] 章节链接已过期，已自动更新后重新加载');
    return await this.fetchContentForManga(true);
  }

  /** 该页是否处于缩放态 */
  private isZoomed(pageIndex: number): boolean {
    return this.zoomPageIndex === pageIndex;
  }

  /** 还原缩放与平移 */
  /**
   * 把平移量钳在放大余量内。
   *
   * 放大 scale 倍时，图片相对视口多出来的部分是 (scale-1)/scale 的半幅，
   * 超出这个范围就完全看不到图了。留一点余量是为了拖动时不至于"顶死"。
   */
  private clampPan(value: number, scale: number, axisWidth: number): number {
    if (scale <= 1.01) {
      return 0;
    }
    // 图片 `width('100%')` + Contain，显示宽度≈父容器宽度。放大 scale 倍后
    // 相对视口多出来的量是 axisWidth*(scale-1)，居中时每边一半。
    // translate 走的是变换前坐标系（vp），所以直接按这个余量钳即可。
    const base: number = axisWidth > 0 ? axisWidth : 360;
    const limit: number = (base * (scale - 1)) / 2;
    return value > limit ? limit : (value < -limit ? -limit : value);
  }

  /** 列表实测尺寸（vp）：平移钳制要用，0 = 还没量到 */
  @State private listW: number = 0;
  @State private listH: number = 0;

  /**
   * 每页图片的原始宽高比（w/h），按页索引存；0 = 还没拿到尺寸。
   *
   * 用途：说明书/扫描件这类**超长横向页**（实测有 6236x1133 的折叠说明书，
   * 宽高比 5.5:1）按宽度适配会被压成很矮的一条 —— 这是「整页缩略」的既定取舍，
   * 靠双指放大看细节。比例还用于算显示高度（平移钳制）与放大倍数上限。
   * 数组变化要整体替换引用，否则 @State 不触发重绘。
   */
  @State private imgRatios: number[] = [];
  /**
   * 每页图片的**原始像素宽度**（px）。只用来判断「撑满高度会不会把它放大过头」
   * —— 章节末尾那种 800×389 的收尾横幅撑满高度要放大近 6 倍，得退回按宽度适配。
   * 与 imgRatios 同步维护、同步整体替换引用。
   */
  @State private imgNatW: number[] = [];
  /**
   * 图片加载失败信息（显示在页脚）。真机排查用：图片文件存在但显示空白时，
   * Image 组件会给出具体原因（解码失败 / 路径不可读 / 尺寸超限等）。
   */
  @State private imgError: string = '';
  /** 本章图片签名过期已自动刷新过一次（防 403 死循环），换章时重置 */
  private imageRefreshRetried: boolean = false;
  /** 当前章的 baseUrl（图片相对地址补全 + 签名刷新重解析用） */
  private currentBaseUrl: string = '';
  /** 每页自己的横向滚动控制器（超宽页撑满高度后左右滑看全幅） */
  private hScrollers: Map<number, Scroller> = new Map<number, Scroller>();

  private ratioOf(index: number): number {
    return index >= 0 && index < this.imgRatios.length ? this.imgRatios[index] : 0;
  }

  /** 该页图片的原始像素宽（0 = 还没加载完） */
  private natWOf(index: number): number {
    return index >= 0 && index < this.imgNatW.length ? this.imgNatW[index] : 0;
  }

  /** 记录图片原始比例（onComplete 时调；同值不重复赋值，避免无谓重绘） */
  private setRatio(index: number, w: number, h: number): void {
    if (w <= 0 || h <= 0 || index < 0 || index > 50000) {
      return;
    }
    const ratio: number = w / h;
    if (index >= this.imgRatios.length) {
      const next: number[] = this.imgRatios.slice();
      const nextW: number[] = this.imgNatW.slice();
      while (next.length <= index) {
        next.push(0);
        nextW.push(0);
      }
      next[index] = ratio;
      nextW[index] = w;
      this.imgRatios = next;
      this.imgNatW = nextW;
      return;
    }
    const cur: number = this.imgRatios[index];
    const curW: number = this.imgNatW[index];
    // 比例没变就不用重绘（onComplete 会重复触发，每次 set 都触发一次全量重算）
    if (cur > 0 && Math.abs(cur - ratio) < 0.002 && curW > 0) {
      return;
    }
    const next: number[] = this.imgRatios.slice();
    const nextW: number[] = this.imgNatW.slice();
    next[index] = ratio;
    nextW[index] = w;
    this.imgRatios = next;
    this.imgNatW = nextW;
  }

  /**
   * 是否是「超宽页」：比视口明显更宽（按 1.5 倍判，不是 1.1 倍）。
   *
   * 阈值不能贴太近：竖屏的屏比约 0.6，普通漫画竖页是 0.6~0.75，用 1.1 倍
   * （阈值 0.66）会把大半竖页误判成超宽、全部撑满高度并强制横向滚动。
   * 1.5 倍（阈值 0.89）只抓真正横向的跨页分镜和折叠说明书。
   *
   * 超宽页撑满可用高度 + 横向滚动；普通页按宽度适配、竖向由 List 滚。
   */
  private isWidePage(index: number): boolean {
    const ratio: number = this.ratioOf(index);
    if (ratio <= 0) {
      return false;
    }
    // ⚠ 视口还没量到（首帧 listW/listH 为 0）时不能直接返回 false：
    // LazyForEach 建项时视口往往还是 0，一旦按普通页定死，后面视口有了也不会
    // 重新判定 —— 超宽页就永远缩在那一条上。这里用常见竖屏尺寸兜底，
    // 判定结果和真实视口基本一致。
    const w: number = this.listW > 1 ? this.listW : 360;
    const h: number = this.listH > 1 ? this.listH : 640;
    if (ratio <= (w / h) * 1.5) {
      return false;
    }
    // 宽得过分、但个子很矮的页（章节末尾的收尾横幅就是 800×389）不能撑满高度：
    // 撑满等于把 228vp 宽的图拉到 1400vp 以上，一屏只剩一小块可见，看着像图坏了。
    // 原始像素宽已知时用「放大倍数」卡一道；未知（首帧）先按超宽处理，
    // onComplete 拿到尺寸后 key 会翻成 'n' 重建。
    const natW: number = this.natWOf(index);
    if (natW > 0) {
      const natVp: number = px2vp(natW);
      if (natVp > 1 && h * ratio > natVp * WIDE_MAX_UPSCALE) {
        return false;
      }
    }
    return true;
  }

  /**
   * 列表真正可用的高度（vp）。
   *
   * 「上一章 / 下一章」已经从列表里搬出去固定在屏幕底部，所以 listH 本身就是
   * 图片能用的全部高度 —— 不用再扣系统栏（列表底部正好停在按钮上方）。
   */
  private availH(): number {
    return this.listH > 1 ? this.listH : 640;
  }

  /**
   * 该页最终的显示尺寸（vp）—— 宽高同源，保证比例始终等于原图。
   *
   * ⚠ 这里**不按 GPU 纹理上限压缩显示尺寸**：纹理上限约束的是「解码后的像素」
   * （源图 4096×745，本身就在 4096 上限内），Image 显示到多大 vp 区域都只是
   * GPU 贴图缩放，不会截断。之前误把显示 vp 换算成 px 去压缩，结果图缩成半屏。
   *
   *   · 超宽页 → 按可用高度撑满反算宽度 → 横向滚动看全幅；
   *   · 普通页 → 按可用宽度适配反算高度 → 竖向由 List 滚动。
   */
  private fitSize(index: number): ImageDecodeSize {
    const ratio: number = this.ratioOf(index);
    const viewW: number = this.contentW();
    const viewH: number = this.availH();
    if (ratio <= 0) {
      return { width: Math.max(1, viewW), height: Math.max(1, viewH) };
    }
    if (this.isWidePage(index)) {
      const h: number = viewH;
      return { width: Math.max(1, h * ratio), height: Math.max(1, h) };
    }
    const w: number = viewW;
    return { width: Math.max(1, w), height: Math.max(1, w / ratio) };
  }

  /** 超宽页自己的横向滚动控制器 */
  private hScrollerOf(index: number): Scroller {
    let sc: Scroller | undefined = this.hScrollers.get(index);
    if (sc === undefined) {
      sc = new Scroller();
      this.hScrollers.set(index, sc);
    }
    return sc;
  }

  /** 列表内图片的实际可用宽度（vp）：列表左右各有 4vp padding */
  private contentW(): number {
    if (this.listW > 8) {
      return this.listW - 8;
    }
    return this.listW > 0 ? this.listW : 360;
  }

  /**
   * 该页图片盒的宽度（vp）—— 与 pageH 同源，来自 fitSize() 的等比压缩结果。
   * 普通页铺满列表宽；超宽页按可用高度反算，再一并压到纹理上限内。
   */
  private pageW(index: number): number {
    return this.fitSize(index).width;
  }

  /**
   * 该页图片盒的高度（vp）—— 与 pageW 同源，保证宽高比始终等于图片原始比例。
   */
  private pageH(index: number): number {
    return this.fitSize(index).height;
  }

  /** 该页的放大倍数上限：超宽页撑满后已经 1:1，不需要比普通页更大的上限 */
  private zoomLimitOf(index: number): number {
    return this.isWidePage(index) ? MAX_ZOOM_WIDE : MAX_ZOOM;
  }

  /**
   * 解码目标的最长边（**vp**）。
   *
   * ⚠ `Image.sourceSize` 的单位是 vp，不是 px。以前直接把 `MAX_DECODE_SIDE = 4096`
   * 当 vp 传，等于要求把每张图解码到 4096vp ≈ 14336 物理像素宽 ——
   * 单张就 100 MB 以上，几页同时解码直接把设备内存打爆（系统开始杀进程，
   * PDF 渲染、图片解析跟着一起失败）。这里换算成「4096 px 对应的 vp」，
   * 既卡住 GPU 纹理上限，也不会再放大解码。
   */
  private decodeCapVp(): number {
    const cap: number = px2vp(MAX_DECODE_SIDE);
    return cap > 1 ? cap : 1170;
  }

  /**
   * 按**这页要用多大**算解码尺寸。
   *
   *   · 视口/比例还没量到 → 先给一屏宽的保守值。**绝不能给上限**：
   *     懒加载首次构建时 listW 常为 0，一旦按上限解码，整屏图同时吃掉几百 MB。
   *   · 普通页 → 解码到视口宽度（竖屏即屏宽），高度按图片比例。
   *   · 超宽页 → 解码到纹理上限（≈4096px）。它整页缩略后只有约 64vp 高，
   *     全靠放大看细节；按屏宽解码的话放大 4 倍就是拿 1236px 位图拉近万像素。
   */
  private decodeSizeOf(index: number): ImageDecodeSize {
    const ratio: number = this.ratioOf(index);
    const cap: number = this.decodeCapVp();
    // 视口还没量到（首帧）→ 按常见手机屏宽兜底，不能给 cap
    const baseW: number = Math.min(cap, this.listW > 0 ? this.listW : 360);
    if (this.isWidePage(index)) {
      const h: number = ratio > 0 ? Math.max(1, Math.min(cap, cap / ratio)) : cap;
      return { width: Math.max(1, cap), height: Math.max(1, h) };
    }
    const out: ImageDecodeSize = { width: Math.max(1, baseW), height: Math.max(1, baseW) };
    if (ratio > 0) {
      out.height = Math.max(1, Math.min(cap, baseW / ratio));
    } else if (this.listH > 0) {
      // 比例未知 → 按视口高度给，onComplete 拿到比例后会重算
      out.height = Math.max(1, Math.min(cap, this.listH));
    }
    return out;
  }

  /** 有没有任意一页处于放大态 */
  private isAnyZoomed(): boolean {
    return this.zoomPageIndex >= 0 && this.zoomScale > 1.01;
  }

  private resetZoom(): void {
    this.zoomPageIndex = -1;
    this.zoomScale = 1;
    this.zoomDx = 0;
    this.zoomDy = 0;
  }

  /** 本章缓存进度文案（如「已缓存 8/20 页」） */
  private cacheText(): string {
    return `已缓存 ${this.localPaths.size}/${this.pages.length} 页`;
  }

  /**
   * 翻章：**原地换章**，不重建页面实例。
   *
   * 旧实现用 router.replaceUrl 到同一个 MangaReaderPage：新实例的 aboutToAppear 会再亮一次
   * 工具栏（用户看到「滑到下一章弹出菜单栏」），旧实例 aboutToDisappear 又会恢复系统条
   * （状态栏闪一下）。页面重建还会丢掉翻页手势状态，越界翻章容易连触发。
   * 现在直接改 chapterIndex 并复用 load()：状态、工具栏、沉浸全都不动，只有图片换一批。
   */
  /** 当前档是否卷曲三档 */
  private isCurlMode(): boolean {
    const m: number = this.mangaFlipMode;
    return m === PageFlipMode.SIMULATION || m === PageFlipMode.SIMULATION2
      || m === PageFlipMode.IOS_CURL || m === PageFlipMode.GOOGLE_CURL;
  }

  /** 三档页角 y：仿真跟触点、iOS 顶角、谷歌底角（与文字书同口径） */
  private curlCornerYFor(forward: boolean, capturedY: number): number {
    const h: number = this.listH > 0 ? this.listH : 720;
    if (this.mangaFlipMode === PageFlipMode.IOS_CURL) {
      return 1; // 顶角：从下往上卷
    }
    if (this.mangaFlipMode === PageFlipMode.GOOGLE_CURL) {
      return h - 1; // 底角：从上往下卷
    }
    if (this.mangaFlipMode === PageFlipMode.SIMULATION2) {
      return PageCurlGeometry.cornerYSectioned(forward, capturedY, h);
    }
    return PageCurlGeometry.cornerY(forward, capturedY, h); // 仿真：固定底角
  }

  private curlSettleTargetY(): number {
    const h: number = this.listH > 0 ? this.listH : 720;
    const ratio: number = Math.min(Math.max(this.curlStartY / h, 0), 1);
    return Math.max(1, h * (0.06 + 0.12 * ratio));
  }

  private computeCurlMaxSpan(forward: boolean): number {
    const w: number = this.listW > 0 ? this.listW : 360;
    const targetX: number = forward ? -w : w * 2;
    const startX: number = this.curlTouchX;
    const startY: number = this.curlTouchY;
    return Math.hypot(targetX - startX, this.curlSettleTargetY() - startY);
  }

  /** 丢弃折页快照：PixelMap 是原生内存，必须显式 release（对照 ReaderPage.discardSnapshot） */
  private discardCurlSnapshot(): void {
    this.curlCaptureGen = this.curlCaptureGen + 1; // 飞行中的快照回调靠它判活
    if (this.curlSnapshot !== null) {
      this.curlSnapshot.release().catch((): void => {});
      this.curlSnapshot = null;
    }
    AppStorage.setOrCreate('readerCurlSnapshot', null);
  }

  /** 取消所有卷曲/翻页动画：换章、离页、切档都要调，避免回调写死页面或多翻一页 */
  private cancelCurlAnimations(): void {
    if (this.curlSweepTimer >= 0) {
      clearInterval(this.curlSweepTimer);
      this.curlSweepTimer = -1;
    }
    if (this.flipTimer >= 0) {
      clearTimeout(this.flipTimer);
      this.flipTimer = -1;
    }
    this.flipAnimating = false;
    this.flipDx = 0;
    this.flipOpacity = 1;
    this.curlActive = false;
    this.curlDir = 0;
  }

  /** 抓当前漫画页快照（给 PageCurlOverlay 当折页纹理） */
  private captureCurlSnapshot(): void {
    const gen: number = this.curlCaptureGen + 1;
    this.curlCaptureGen = gen;
    componentSnapshot.get('mangaFlipImage')
      .then((pm: image.PixelMap): void => {
        if (gen !== this.curlCaptureGen) {
          pm.release().catch((): void => {});
          return;
        }
        // 新快照到位才丢上一张：避免动画中途 release 正在用的纹理
        if (this.curlSnapshot !== null) {
          this.curlSnapshot.release().catch((): void => {});
        }
        this.curlSnapshot = pm;
        AppStorage.setOrCreate('readerCurlSnapshot', pm);
        this.curlSnapshotRev = this.curlSnapshotRev + 1;
      })
      .catch((raw: ESObject): void => {
        console.warn('[MangaCurl] snapshot failed: ' + `${raw}`);
        this.curlActive = false;
        this.curlDir = 0;
      });
  }

  private beginCurl(forward: boolean, x: number, y: number): void {
    const w: number = this.listW > 0 ? this.listW : 360;
    this.curlForward = forward;
    this.curlCornerX = forward ? w : 0;
    this.curlCornerY = this.curlCornerYFor(forward, y);
    this.curlTouchX = x;
    this.curlTouchY = y;
    this.curlMaxSpan = this.computeCurlMaxSpan(forward);
    this.curlActive = true;
    this.captureCurlSnapshot();
  }

  private updateCurl(x: number, y: number): void {
    const w: number = this.listW > 0 ? this.listW : 360;
    const h: number = this.listH > 0 ? this.listH : 720;
    this.curlTouchX = PageCurlGeometry.dragX(this.curlForward, x, w);
    this.curlTouchY = this.mangaFlipMode === PageFlipMode.SIMULATION2
      ? PageCurlGeometry.dragYSectioned(this.curlForward, this.curlStartY, y, h)
      : y;
    this.curlSnapshotRev = this.curlSnapshotRev + 1;
  }

  /** 松手提交/取消：commit 时折缝扫过整页，动画结束再换页/换章 */
  private settleCurl(commit: boolean): void {
    if (!commit) {
      const w: number = this.listW > 0 ? this.listW : 360;
      const h: number = this.listH > 0 ? this.listH : 720;
      const target = PageCurlGeometry.settledTouch(this.curlForward, false, w, h);
      this.getUIContext().animateTo({
        duration: 240,
        curve: Curve.FastOutSlowIn,
        onFinish: (): void => { this.curlActive = false; this.curlDir = 0; }
      }, (): void => {
        this.curlTouchX = target.x;
        this.curlTouchY = target.y;
        this.curlSnapshotRev = this.curlSnapshotRev + 1;
      });
      return;
    }
    const w: number = this.listW > 0 ? this.listW : 360;
    const targetX: number = this.curlForward ? -w : w * 2;
    const targetY: number = this.curlSettleTargetY();
    const startX: number = this.curlTouchX;
    const startY: number = this.curlTouchY;
    const steps: number = 14;
    const stepX: number = (targetX - startX) / steps;
    const stepY: number = (targetY - startY) / steps;
    let frame: number = 0;
    if (this.curlSweepTimer >= 0) { clearInterval(this.curlSweepTimer); }
    this.curlSweepTimer = setInterval((): void => {
      frame = frame + 1;
      if (frame >= steps) {
        clearInterval(this.curlSweepTimer);
        this.curlSweepTimer = -1;
        this.curlActive = false;
        this.curlDir = 0;
        this.applyFlipCommit(this.curlForward);
        return;
      }
      this.curlTouchX = startX + stepX * frame;
      this.curlTouchY = startY + stepY * frame;
      this.curlSnapshotRev = this.curlSnapshotRev + 1;
    }, 20);
  }

  /** 章末过渡：预加载相邻章正文到缓存（不切章），让真正换章时秒开 */
  private prefetchAdjacentChapter(): void {
    if (!this.hasNext || this.bookUrl.length === 0) { return; }
    const next: number = this.chapterIndex + 1;
    ChapterCache.readContent(this.bookUrl, next).catch((): void => {});
  }

  /** 卷曲动画结束后真正翻页（章末换章 / 章内移动） */
  private applyFlipCommit(forward: boolean): void {
    const cur: number = this.mangaPageIndex;
    if ((forward && cur >= this.pages.length - 1) || (!forward && cur <= 0)) {
      this.jump(forward ? 1 : -1);
      return;
    }
    this.mangaPageIndex = forward ? cur + 1 : cur - 1;
    this.visibleStart = this.mangaPageIndex;
    this.saveProgress(false);
  }

  /** 卷曲档拖拽手势：首次移动定方向，跟手更新触点，松手按位移/甩速判定 */
  private onMangaCurlDragUpdate(event: GestureEvent): void {
    if (this.listW <= 0) { return; }
    const forward: boolean = event.offsetX < 0;
    const dir: number = forward ? 1 : -1;
    if (this.curlDir === 0) {
      if (forward && this.mangaPageIndex >= this.pages.length - 1) {
        // 卷曲档章末：与点击档一致，先过渡卡 + 预加载，再翻才换章
        if (!this.atChapterTransition) {
          this.atChapterTransition = true;
          this.prefetchAdjacentChapter();
        } else {
          this.atChapterTransition = false;
          this.jump(1);
        }
        return;
      }
      if (!forward && this.mangaPageIndex <= 0) {
        this.jump(-1);
        return;
      }
      this.curlDir = dir;
      this.beginCurl(forward, this.curlStartX, this.curlStartY);
    }
    if (this.curlDir !== dir) { return; }
    this.updateCurl(this.curlStartX + event.offsetX, this.curlStartY + event.offsetY);
  }

  private onMangaCurlDragEnd(event: GestureEvent): void {
    if (this.curlDir === 0 || !this.curlActive) {
      this.curlDir = 0;
      this.curlActive = false;
      return;
    }
    const w: number = this.listW > 0 ? this.listW : 360;
    const ratio: number = Math.abs(this.curlTouchX - this.curlCornerX) / w;
    const commit: boolean = ratio >= 0.3 || Math.abs(event.offsetX) >= w * 0.3 ||
      (this.curlDir > 0 ? event.velocityX <= -900 : event.velocityX >= 900);
    this.settleCurl(commit);
  }

  /** 执行九宫格点击动作（对照参考 performMangaClickAction） */
  private performMangaClickAction(action: number): void {
    if (action === 0) {
      this.toggleToolbar();
    } else if (action === 1) {
      this.flipPage(true);
    } else if (action === 2) {
      this.flipPage(false);
    } else if (action === 3) {
      this.jump(1);
    } else if (action === 4) {
      this.jump(-1);
    }
    // -1 = 无动作
  }

  /** 按点击坐标算九宫格索引（0..8） */
  private mangaClickRegionIndex(x: number, y: number, w: number, h: number): number {
    const col: number = Math.max(0, Math.min(2, Math.floor(x / Math.max(1, w / 3))));
    const row: number = Math.max(0, Math.min(2, Math.floor(y / Math.max(1, h / 3))));
    return row * 3 + col;
  }

  /** 点击九宫格：读配置动作并执行 */
  private onMangaGridClick(x: number, y: number, w: number, h: number): void {
    const idx: number = this.mangaClickRegionIndex(x, y, w, h);
    const action: number = idx >= 0 && idx < this.clickActions.length
      ? this.clickActions[idx] : 0;
    this.performMangaClickAction(action);
  }

  /** 更多菜单切换：翻页 ↔ 滚动；写 AppStorage + 落盘，立即生效 */
  private toggleFlipMode(): void {
    // 切档时取消在途动画，否则旧档位的回调会在新档位下继续翻页
    this.cancelCurlAnimations();
    this.discardCurlSnapshot();
    const next: number = nextPageFlipMode(this.mangaFlipMode);
    this.mangaFlipMode = next;
    AppStorage.setOrCreate('mangaFlipMode', next);
    const ctx = getContext(this) as common.UIAbilityContext;
    AppPrefs.setNumber(ctx, 'mangaFlipMode', next).catch((): void => {});
    const idx: number = PAGE_FLIP_MODES.indexOf(next);
    ToastHelper.short('翻页方式：' + (idx >= 0 ? PAGE_FLIP_LABELS[idx] : '滚动'));
  }

  /** 是否走「一张图一页」翻页模式（SCROLL 档保留原条漫滚动） */
  private isFlipMode(): boolean {
    // 仅由漫画独立翻页档决定：SCROLL=滚动，其它档=翻页。
    // ⚠ 不要用 isWidePage/ratioOf 做条漫自动判定 —— 翻页视图的 Image 没有
    // onComplete 填 imgRatios，翻页模式下 ratio 恒为 0，会把所有漫画判成滚动（回归）。
    return this.mangaFlipMode !== PageFlipMode.SCROLL;
  }

  /** 翻页动画时长（与文字书 READER_FLIP 对齐的手感） */
  private flipDuration(): number {
    return 260;
  }

  /**
   * 图片翻页：forward=true 下一张，false 上一张。
   * 到章末再翻 → jump(1)；到章首再翻 → jump(-1)；否则在当前章内移动 mangaPageIndex。
   */
  private flipPage(forward: boolean): void {
    if (this.flipAnimating || this.turning || this.pages.length === 0) {
      return;
    }
    const cur: number = this.mangaPageIndex;
    const isEnd: boolean = cur >= this.pages.length - 1;
    const isStart: boolean = cur <= 0;
    // 章末下一页：先进入过渡卡（预告下一章 + 触发预加载），再翻一次才换章
    if (forward && isEnd) {
      if (!this.atChapterTransition) {
        this.atChapterTransition = true;
        this.prefetchAdjacentChapter();
      } else {
        this.atChapterTransition = false;
        this.jump(1);
      }
      return;
    }
    // 章首上一章：直接换章（上游章首也有过渡卡，这里简化）
    if (!forward && isStart) {
      this.jump(-1);
      return;
    }
    // 从过渡态往回翻：退回最后一页
    if (!forward && this.atChapterTransition) {
      this.atChapterTransition = false;
      return;
    }
    this.flipAnimating = true;
    const mode: number = this.mangaFlipMode;
    const dist: number = this.listW > 0 ? this.listW : 360;
    // 动画起止：cover/slide 整页位移；parallax 位移小一点；fade 改透明度
    if (mode === PageFlipMode.FADE) {
      this.flipOpacity = 1;
      this.getUIContext().animateTo({ duration: this.flipDuration() }, (): void => {
        this.flipOpacity = 0;
      });
    } else {
      this.flipDx = 0;
      const shift: number = mode === PageFlipMode.PARALLAX ? dist * 0.22 : dist;
      this.getUIContext().animateTo({ duration: this.flipDuration() }, (): void => {
        this.flipDx = forward ? -shift : shift;
      });
    }
    this.flipTimer = setTimeout((): void => {
      this.flipTimer = -1;
      this.mangaPageIndex = forward ? cur + 1 : cur - 1;
      this.visibleStart = this.mangaPageIndex;
      this.flipDx = 0;
      this.flipOpacity = 1;
      this.flipAnimating = false;
      this.saveProgress(false);
    }, this.flipDuration());
  }

  private jump(delta: number): void {
    if (this.turning) {
      return;
    }
    const target: number = this.chapterIndex + delta;
    if (target < 0) {
      return;
    }
    if (delta > 0 && !this.hasNext) {
      this.showChapterHint('已经是最后一章了');
      return;
    }
    if (delta < 0 && !this.hasPrev) {
      this.showChapterHint('已经是第一章了');
      return;
    }
    this.turning = true;
    // 换章时取消在途翻页/卷曲动画：否则动画回调会把新章页位改回旧章、或多翻一页
    this.cancelCurlAnimations();
    this.discardCurlSnapshot();
    this.saveProgress(true);
    this.hideToolbar();
    this.showChapterHint(delta > 0 ? `下一章 · ${target + 1}` : `上一章 · ${target + 1}`);

    this.chapterIndex = target;
    // load() 只在标题为空时回填，换章必须清空，否则一直显示上一章标题
    this.chapterTitle = '';
    this.visibleStart = 0;
    this.mangaPageIndex = delta < 0 ? Math.max(0, this.pages.length - 1) : 0;
    this.flipDx = 0;
    this.flipOpacity = 1;
    this.curlActive = false;
    this.curlDir = 0;
    this.atChapterTransition = false;
    this.seenIndex = -1;
    this.pdfRebuilt = false;
    this.imageRefreshRetried = false;
    this.resetZoom();
    // 往前翻从章首开始；往回翻落末页（与 replaceUrl 的 toEnd 语义一致）
    this.resumePage = delta > 0 ? 0 : -1;
    this.resumeToEnd = delta < 0;
    this.load().catch((raw: ESObject): void => {
      console.error('[MangaReaderPage] 翻章加载失败: ' + `${raw}`);
    }).finally((): void => {
      this.turning = false;
    });
  }

  /* ══════════════════════════════════════════════════════════════
     工具栏显隐 + 越界翻章（沉浸阅读的两条腿）

     ① 工具栏：原来是常驻底栏，一直压着画面下沿；现在默认亮 2.6s 后自动淡出，
        点画面任意处唤出、点工具项后自动收起，滚动也收起。
     ② 越界翻章：条漫是一根长条，一章读完必然停在最底部，此时再上推没有任何
        可滚动内容 —— 这个"无效的滑动"正好可以当成翻章意图。
     ══════════════════════════════════════════════════════════════ */

  /** 展开工具栏，并排一次自动收起（重复调用会重置计时） */
  private showToolbar(): void {
    this.clearToolbarTimer();
    this.toolbarVisible = true;
    this.scheduleToolbarAutoHide();
  }

  private hideToolbar(): void {
    this.clearToolbarTimer();
    this.toolbarVisible = false;
  }

  private toggleToolbar(): void {
    if (this.toolbarVisible) {
      this.hideToolbar();
    } else {
      this.showToolbar();
    }
  }

  private scheduleToolbarAutoHide(): void {
    this.clearToolbarTimer();
    this.toolbarTimer = setTimeout((): void => {
      this.toolbarTimer = -1;
      this.toolbarVisible = false;
    }, TOOLBAR_AUTO_HIDE_MS);
  }

  private clearToolbarTimer(): void {
    if (this.toolbarTimer !== -1) {
      clearTimeout(this.toolbarTimer);
      this.toolbarTimer = -1;
    }
  }

  /** 顶部一行轻提示（翻章 / 已到边界），自动消失 */
  private showChapterHint(text: string): void {
    if (this.hintTimer !== -1) {
      clearTimeout(this.hintTimer);
    }
    this.chapterHint = text;
    this.hintTimer = setTimeout((): void => {
      this.hintTimer = -1;
      this.chapterHint = '';
    }, CHAPTER_HINT_MS);
  }

  /**
   * 列表是否已经贴到底 / 贴到顶。
   *
   * 不用 onReachEnd / onReachStart：那两个回调只在"刚碰到边界"的那一帧触发一次，
   * 用户按住不放继续推是不会再回调的，正好漏掉我们要检测的那个动作。
   */
  private atListBottom(): boolean {
    try {
      return this.listScroller.isAtEnd();
    } catch (e) {
      return false;
    }
  }

  private atListTop(): boolean {
    try {
      return this.listScroller.currentOffset().yOffset <= 1;
    } catch (e) {
      return false;
    }
  }

  /**
   * 列表触摸监听：只看不动，不消费事件。
   *
   * 到底后继续上推（手指上移，位移为负）→ 下一章；
   * 到顶后继续下拉（手指下移，位移为正）→ 上一章。
   * 反过来（到底下拉 / 到顶上推）都是有效滚动，绝不能翻章，否则读者想看
   * 上一屏内容会被直接甩到另一章去。
   *
   * ⚠ 「按下时就在边界上」是硬前提：一次从中间甩到底的滑动，收尾时列表已经贴底，
   * 若只看位移，后半段位移会立刻满足翻章条件 —— 读者正想看最后一页，却被翻走。
   * 现在这种「把你带到最后一页」的滑动永远不算翻章，必须松手后再推一次。
   */
  private onReaderTouch(e: TouchEvent): void {
    if (this.isAnyZoomed() || this.turning || this.pages.length === 0) {
      return;
    }
    if (e.touches.length === 0) {
      return;
    }
    const y: number = e.touches[0].y;
    if (e.type === TouchType.Down) {
      this.edgeTouchY = y;
      this.edgeTurnFired = false;
      // 起手时是否已经贴边：只认这种「在边界上再推」的动作
      this.edgeStartAtBottom = this.atListBottom();
      this.edgeStartAtTop = this.atListTop();
      return;
    }
    if (e.type !== TouchType.Move || this.edgeTurnFired) {
      return;
    }
    const dy: number = y - this.edgeTouchY;
    if (dy <= -EDGE_TURN_THRESHOLD && this.edgeStartAtBottom) {
      this.edgeTurnFired = true;
      this.turnChapter(1);
    } else if (dy >= EDGE_TURN_THRESHOLD && this.edgeStartAtTop) {
      this.edgeTurnFired = true;
      this.turnChapter(-1);
    }
  }

  /** 越界翻章：交给 jump() 做边界判断、落盘与原地换章 */
  private turnChapter(delta: number): void {
    this.jump(delta);
  }

  /* ══════════════════════════════════════════════════════════════
     底栏工具（目录 / 书签 / 分享 / 设置 / 更多）

     —— 与文字阅读页（ReaderPage 的 TOOL_* 那一组）对齐：文字书能做的
     「看目录、加书签、分享这一章」在漫画 / PDF 下同样应该能做。
     原来底栏只有「上一章 / 下一章」，读者要换章只能从头翻目录、想分享只能
     退回书架去找书，PDF 甚至完全没法跳页 —— 这里补齐同一组入口。
     ══════════════════════════════════════════════════════════════ */

  /** 退出阅读（先落盘进度，再返回） */
  private leaveReader(): void {
    this.saveProgress(true);
    router.back();
  }

  /** 目录：跳 TocPage（目录页点章节会按书籍类型分发回本页） */
  private openToc(): void {
    if (this.bookUrl.length === 0) {
      ToastHelper.short('书籍信息还没加载好，稍后再试');
      return;
    }
    router.pushUrl({
      url: 'pages/TocPage',
      params: { bookUrl: this.bookUrl, chapterIndex: this.chapterIndex, bookName: this.bookName }
    }).catch((e: Error) => {
      ToastHelper.short(`打开目录失败：${e.message}`);
    });
  }

  /**
   * 加书签。
   *
   * `chapterPos` 存**页序号**（当前屏顶部那一页），与 books.durChapterPos 同口径；
   * 书签页跳转时原样回传，本页在 aboutToAppear 里读 MangaParams.chapterPos 恢复页位。
   * 书名/作者为空时（books 表里没有这条记录）明确拒绝，不写脏数据。
   */
  private async addBookmarkHere(): Promise<void> {
    if (this.bookUrl.length === 0 || this.bookName.length === 0) {
      ToastHelper.short('书籍信息还没加载好，稍后再试');
      return;
    }
    if (this.bookmarkBusy) {
      return;
    }
    this.bookmarkBusy = true;
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: BookmarkDao = new BookmarkDao(store);
      const mark: Bookmark = new Bookmark();
      mark.time = Date.now();
      mark.bookName = this.bookName;
      mark.bookAuthor = this.bookAuthor;
      mark.bookUrl = this.bookUrl;
      mark.chapterIndex = this.chapterIndex;
      mark.chapterPos = this.visibleStart;
      mark.chapterName = this.chapterTitle;
      // 摘录用「第 N 页」：漫画没有正文，写一段图片地址在书签列表里毫无意义
      mark.bookText = `第 ${this.visibleStart + 1} 页`;
      mark.content = '';
      await dao.insert(mark);
      ToastHelper.short(`已加书签：${this.chapterTitle} 第 ${this.visibleStart + 1} 页`);
    } catch (raw) {
      const err = raw as Error;
      ToastHelper.short(`加书签失败：${err.message}`);
    } finally {
      this.bookmarkBusy = false;
    }
  }

  /**
   * 分享当前章节：交给系统分享面板（Share Kit），与文字阅读页同一套做法。
   * 本地书（PDF/EPUB）没有 url，就只分享「书名 · 章节名」，同样能发出去。
   */
  private shareChapter(): void {
    const head: string = [this.bookName, this.chapterTitle]
      .filter((s: string): boolean => s.length > 0).join(' · ');
    if (head.length === 0) {
      ToastHelper.short('当前章节没有可分享的内容');
      return;
    }
    const payload: string = this.bookUrl.length > 0 ? `${head}\n${this.bookUrl}` : head;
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
        console.error('[MangaReader] 调起分享面板失败: ' + `${e.code} ${e.message}`);
        ToastHelper.short('没有可用的分享应用，已改为复制');
        this.copyChapterLink(head, payload);
      });
  }

  /** 分享面板不可用时的降级：复制到剪贴板 */
  private copyChapterLink(head: string, payload: string): void {
    pasteboard.getSystemPasteboard()
      .setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, payload))
      .then((): void => {
        ToastHelper.short('章节信息已复制');
      })
      .catch((raw: ESObject): void => {
        console.error('[MangaReader] 复制失败: ' + `${raw}`);
        ToastHelper.short('复制失败');
      });
  }

  /** 漫画阅读设置（翻页方向 / 裁边 / 预加载 / 画质） */
  private openMangaSettings(): void {
    router.pushUrl({ url: 'pages/SettingsMangaPage' }).catch((e: Error) => {
      ToastHelper.short(`打开设置失败：${e.message}`);
    });
  }

  /** 「更多」弹层的选项表 */
  private moreItems(): SheetActionItem[] {
    const items: SheetActionItem[] = [];
    items.push({ id: 'reload', title: '重新解析本章', description: '图片没加载出来、或书源换过时用' });
    const fIdx: number = PAGE_FLIP_MODES.indexOf(this.mangaFlipMode);
    items.push({ id: 'flipmode', title: '翻页方式：' + (fIdx >= 0 ? PAGE_FLIP_LABELS[fIdx] : '滚动'),
      description: '点按切换 覆盖/滑动/视差/淡入/滚动/仿真/iOS卷曲/谷歌卷曲/仿真2' });
    items.push({ id: 'clickgrid', title: '九宫格点击设置', description: '改每格：无/菜单/上下页/上下章' });
    items.push({ id: 'bookinfo', title: '书籍详情', description: this.bookName.length > 0 ? this.bookName : '章节与书源信息' });
    items.push({ id: 'bookmarks', title: '全部书签', description: '查看这本书以及其它书签' });
    items.push({ id: 'clear', title: '清理本章图片缓存', description: this.cacheText(), destructive: true });
    return items;
  }

  private onMoreAction(id: string): void {
    this.moreVisible = false;
    if (id === 'flipmode') {
      this.toggleFlipMode();
    } else if (id === 'clickgrid') {
      this.clipGridVisible = true;
    } else if (id === 'reload') {
      this.load().catch((e: Error) => {
        ToastHelper.short(`重新解析失败：${e.message}`);
      });
    } else if (id === 'bookinfo') {
      if (this.bookUrl.length === 0) {
        return;
      }
      router.pushUrl({ url: 'pages/BookInfoPage', params: { bookUrl: this.bookUrl } })
        .catch((e: Error) => {
          ToastHelper.short(`打开详情失败：${e.message}`);
        });
    } else if (id === 'bookmarks') {
      router.pushUrl({ url: 'pages/BookmarkPage' }).catch((e: Error) => {
        ToastHelper.short(`打开书签失败：${e.message}`);
      });
    } else if (id === 'clear') {
      this.clearChapterCache().catch((e: Error) => {
        ToastHelper.short(`清理失败：${e.message}`);
      });
    }
  }

  /**
   * 清掉本章已下载的图片，然后重新加载（重新走网络 / 重新读本地解析结果）。
   * 缓存目录按「书哈希/章号」隔离，删它不会碰到别的章、也不会碰 PDF 的页图目录。
   */
  private async clearChapterCache(): Promise<void> {
    const dir: string = this.cacheDirFor();
    const ok: boolean = await FileUtils.deletePath(dir, true);
    if (!ok) {
      ToastHelper.short('清理失败：目录不可删或不存在');
      return;
    }
    ToastHelper.short('本章缓存已清理，正在重新加载');
    await this.load();
  }

  /**
   * 第四层④：与文字阅读页一致的窗口沉浸实现。
   * setWindowLayoutFullScreen(true) 只让布局延伸进系统条区域，不会隐藏系统条；
   * 必须再调 setWindowSystemBarEnable([]) 才真正全屏。退出时逆序恢复。
   */
  private applyWindowImmersive(on: boolean): void {
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      if (on) {
        const hiddenBars: Array<'status' | 'navigation'> = [];
        // 两条调用独立发出，避免其中一条在跳转瞬间被拒导致另一条跳过
        win.setWindowLayoutFullScreen(true)
          .catch((raw: ESObject): void => {
            console.error('[MangaReaderPage] 沉浸进入失败: ' + `${raw}`);
          });
        win.setWindowSystemBarEnable(hiddenBars)
          .catch((raw: ESObject): void => {
            console.error('[MangaReaderPage] 沉浸进入失败: ' + `${raw}`);
          });
      } else {
        const shownBars: Array<'status' | 'navigation'> = ['status', 'navigation'];
        win.setWindowSystemBarEnable(shownBars)
          .catch((raw: ESObject): void => {
            console.error('[MangaReaderPage] 沉浸复位失败: ' + `${raw}`);
          });
        win.setWindowLayoutFullScreen(false)
          .catch((raw: ESObject): void => {
            console.error('[MangaReaderPage] 沉浸复位失败: ' + `${raw}`);
          });
      }
    }).catch((raw: ESObject): void => {
      console.error('[MangaReaderPage] 取窗口失败: ' + `${raw}`);
    });
  }

  /** 读取漫画阅读偏好 */
  private loadMangaPrefs(): void {
    const ctx = getContext(this);
    // 沉浸与文字阅读共用同一设置：默认开，用户关掉后漫画同样不隐藏系统条
    AppPrefs.getNumber(ctx, 'reader.immersive.b', 1)
      .then((v: number): void => {
        this.immersiveOn = v !== 0;
        this.applyWindowImmersive(this.immersiveOn);
      }).catch((raw: ESObject): void => {
        console.error('[MangaReaderPage] 沉浸设置读取失败: ' + `${raw}`);
      });
    // 漫画独立翻页模式（默认翻页）：从 AppPrefs 恢复，重启保留
    AppPrefs.getNumber(ctx, 'mangaFlipMode', PageFlipMode.COVER)
      .then((v: number): void => {
        this.mangaFlipMode = PAGE_FLIP_MODES.indexOf(v) >= 0 ? v : PageFlipMode.COVER;
      }).catch((): void => {});
    // 漫画布局开关用同步读取（SettingsBridge 缓存已在启动时加载），即时生效
    this.rightToLeft = SettingsBridge.bool(KEY_MANGA_RIGHT_TO_LEFT, false);
    this.cropBorders = SettingsBridge.bool(KEY_MANGA_CROP_BORDERS, false);
    this.doublePageLandscape = SettingsBridge.bool(KEY_MANGA_DOUBLE_PAGE, true);
    AppPrefs.getNumber(ctx, 'setting.manga.preloadNext.b', 1)
      .then((v: number): void => {
        this.preloadNext = v !== 0;
      }).catch((raw: ESObject): void => {
        console.error('[MangaReaderPage] 预加载开关读取失败: ' + `${raw}`);
      });
    AppPrefs.getString(ctx, 'setting.manga.quality', 'high')
      .then((v: string): void => {
        this.imageQuality = v.length > 0 ? v.toLowerCase() : 'high';
      }).catch((raw: ESObject): void => {
        console.error('[MangaReaderPage] 画质读取失败: ' + `${raw}`);
      });
    // 九宫格点击动作：存 JSON 数组，缺失/损坏用默认
    AppPrefs.getString(ctx, 'setting.manga.clickActions', '')
      .then((v: string): void => {
        if (v.length === 0) { return; }
        try {
          const arr: number[] = JSON.parse(v) as number[];
          if (arr.length === 9) {
            this.clickActions = arr;
          }
        } catch (e) {
          console.warn('[MangaReader] 点击动作解析失败: ' + `${e}`);
        }
      }).catch((): void => {});
  }

  /** 循环切换某格动作：-1→0→1→2→3→4→-1（无/菜单/下页/上页/下章/上章） */
  private cycleClickAction(slot: number): void {
    if (slot < 0 || slot >= 9) { return; }
    const cur: number = this.clickActions[slot];
    const next: number = cur >= 4 ? -1 : cur + 1;
    const arr: number[] = this.clickActions.slice();
    arr[slot] = next;
    this.clickActions = arr; // 整体替换触发重绘（V1 @State 不感知数组元素内层变化）
    const ctx = getContext(this) as common.UIAbilityContext;
    AppPrefs.setString(ctx, 'setting.manga.clickActions', JSON.stringify(arr))
      .catch((): void => {});
    const labels: string[] = ['无', '菜单', '下页', '上页', '下章', '上章'];
    ToastHelper.short('动作：' + labels[next + 1]);
  }

  /**
   * 画质 → ArkUI 解码插值。
   * low 用 None（像素化但内存最低）；medium 用 Medium；high 用 High。
   * 注意这控制的是**解码/缩放插值**，不改变网络下载的原图。
   */
  /** 检测横竖屏：横屏 + 双页开关开启时用两列布局 */
  private detectOrientation(): void {
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window): void => {
        const props: window.WindowProperties = win.getWindowProperties();
        this.isLandscape = props.windowRect.width > props.windowRect.height;
        // 监听旋转，实时切换单页/双页布局
        win.on('windowSizeChange', (size: window.Size): void => {
          this.isLandscape = size.width > size.height;
        });
      }).catch((): void => {
        this.isLandscape = false;
      });
    } catch (e) {
      this.isLandscape = false;
    }
  }

  private interpolation(): ImageInterpolation {
    if (this.imageQuality === 'low') {
      return ImageInterpolation.None;
    }
    if (this.imageQuality === 'medium') {
      return ImageInterpolation.Medium;
    }
    return ImageInterpolation.High;
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 页漫翻页视图：一张图一页，点按左右半屏翻页，复用文字书的 cover/slide/parallax/fade。
   * 图片仍走 srcOf() 的本地缓存优先，解码尺寸沿用 decodeSizeOf()，不额外预加载整章。
   */
  @Builder
  flipPageView() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 图片 + 三段点击区：内层 Stack 居中，图片铺满、点击层覆盖整屏
      Stack({ alignContent: Alignment.Center }) {
        if (this.atChapterTransition) {
          // 章末过渡卡：预告下一章，再翻一次才真正换章（对照参考 ChapterTransition）
          Column() {
            Text('本章已读完')
              .fontSize(HMOS_FONT_TITLE_S)
              .fontColor(this.colors.onSurface)
            Text(this.hasNext ? '再翻一页进入下一章' : '已是最后一章')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.primary)
              .margin({ top: 12 })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.colors.surfaceContainerLow)
        } else if (this.pages.length > this.mangaPageIndex) {
          Image(this.srcOf(this.pages[this.mangaPageIndex]))
            .id('mangaFlipImage')
            .width(this.pageW(this.mangaPageIndex))
            .height(this.pageH(this.mangaPageIndex))
            .objectFit(this.isWidePage(this.mangaPageIndex) ? ImageFit.Fill : ImageFit.Contain)
            .sourceSize(this.decodeSizeOf(this.mangaPageIndex))
            .interpolation(this.interpolation())
            .alt($r('app.media.app_icon'))
            .opacity(this.mangaFlipMode === PageFlipMode.FADE ? this.flipOpacity : 1)
            .translate({ x: this.flipDx })
            .scale({ x: this.rightToLeft ? -1 : 1 })
            .onError((err: ImageError): void => {
              this.imgError = '第 ' + (this.mangaPageIndex + 1) + ' 页加载失败：' + err.message;
              if (!this.imageRefreshRetried && looksTimeSensitive(this.pages[this.mangaPageIndex].url)) {
                this.imageRefreshRetried = true;
                this.refreshSignedImages();
              }
            })
        }
        // 三段点击区（与文字书一致）：左30%上一页、中40%弹菜单、右30%下一页
        // 卷曲档：点击区不参与（交给拖拽手势）；普通档用九宫格点击分区
        if (!this.isCurlMode()) {
          Row() {
          }
          .width('100%')
          .height('100%')
          .onClick((e: ClickEvent): void => {
            this.onMangaGridClick(e.x, e.y, this.listW, this.listH);
          })
        }
        // 卷曲档：下层邻页（真实视图，折起区透出它）+ 折页层
        if (this.isCurlMode()) {
          Image(this.srcOf(this.pages[Math.max(0, Math.min(this.pages.length - 1,
            this.mangaPageIndex + (this.curlForward ? 1 : -1)))]))
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .scale({ x: this.rightToLeft ? -1 : 1 })
          PageCurlOverlay({
            snapshotRev: this.curlSnapshotRev,
            touchX: this.curlTouchX,
            touchY: this.curlTouchY,
            capturedY: this.curlStartY,
            cornerX: this.curlCornerX,
            cornerY: this.curlCornerY,
            maxSpan: this.curlMaxSpan,
            pageWidth: this.listW,
            pageHeight: this.listH,
            backPaperColor: SemanticColors.backPaperRgba(this.colors.background),
            edgeHighlightColor: SemanticColors.edgeHighlightRgba(
              SemanticColors.isDarkScheme(this.colors)),
            active: this.curlActive
          })
        }
      }
      // 卷曲档：短点（非拖拽）弹菜单，与文字书 TapZone.MENU 一致
      .onClick((): void => {
        if (this.isCurlMode() && this.curlDir === 0) { this.toggleToolbar(); }
      })
      // 卷曲档拖拽手势：盖在最上层（toolbar 除外，toolbar 在更外层）
      .gesture(
        PanGesture({ fingers: 1, distance: 4 })
          .onActionStart((event: GestureEvent): void => {
            this.curlStartX = event.fingerList.length > 0 ? event.fingerList[0].localX : 0;
            this.curlStartY = event.fingerList.length > 0 ? event.fingerList[0].localY : 0;
          })
          .onActionUpdate((event: GestureEvent): void => {
            if (this.isCurlMode()) { this.onMangaCurlDragUpdate(event); }
          })
          .onActionEnd((event: GestureEvent): void => {
            if (this.isCurlMode()) { this.onMangaCurlDragEnd(event); }
          })
      )
      .width('100%')
      .height('100%')
      // 章节提示浮层（贴底）
      if (this.chapterHint.length > 0) {
        this.chapterHintBar()
      }
      // 工具栏（贴底）—— 放在独立 Column 里避免被点击层盖住
      if (this.toolbarVisible) {
        Column() {
          this.bottomBar()
          Text((this.mangaPageIndex + 1) + ' / ' + this.pages.length)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.surface, 0.6))
            .margin({ bottom: 8 })
            .hitTestBehavior(HitTestMode.Transparent)
        }
        .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .layoutWeight(1)
    .backgroundColor(this.colors.surfaceContainerLow)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    .onAreaChange((oldV: Area, newV: Area): void => {
      const w: number = Number(newV.width);
      const h: number = Number(newV.height);
      if (w > 0 && Math.abs(w - this.listW) > 1) { this.listW = w; }
      if (h > 0 && Math.abs(h - this.listH) > 1) { this.listH = h; }
    })
  }

  /** 九宫格配置面板单格 */
  @Builder
  clickGridCell(idx: number) {
    Column() {
      Text(['无', '菜单', '下页', '上页', '下章', '上章'][this.clickActions[idx] + 1])
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.clickActions[idx] < 0 ? this.colors.onSurfaceVariant : this.colors.primary)
    }
    .width('33%')
    .height(56)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.surface, 0.6))
    .borderRadius(HMOS_RADIUS_TAG)
    .margin(2)
    .onClick((): void => { this.cycleClickAction(idx); })
  }

  build() {
    Stack() {
    Navigation() {
      Column() {

        if (this.loadError.length > 0) {
          Column() {
            HIcon({ name: 'picture', iconSize: 48, color: this.colors.onSurfaceVariant })
              .margin({ bottom: 12 })
            Text(this.loadError)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurfaceVariant)
              .textAlign(TextAlign.Center)
            Text('重试')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.primary)
              .height(HMOS_TOUCH_TARGET_MIN)
              .padding({ left: 20, right: 20 })
              .borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
              .margin({ top: 16 })
              .onClick((): void => {
                this.load().catch((e: Error) => {
                  ToastHelper.short(`重试失败：${e.message}`);
                });
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .padding(HMOS_MARGIN_SIDE)
        } else if (this.pages.length > 0) {
          // 页漫翻页模式：一张图一页，复用文字书的翻页特效；条漫模式保留原连续滚动。
          if (this.isFlipMode()) {
            this.flipPageView()
          } else {
          // 竖向连续滚动（条漫模式）+ 浮动工具栏。
          //
          // 工具栏原来是 Column 的第二个子节点（常驻底栏），一直压着画面下沿；
          // 现在叠在 Stack 底层对齐，图片区吃满整屏高度，工具条只在需要时浮上来。
          Stack({ alignContent: Alignment.Bottom }) {
          List({ scroller: this.listScroller }) {
            // ⚠ 必须是 LazyForEach：ForEach 会一次性建出**所有页**的 Image，
            // 一本漫画几百 MB 位图同时驻留 → 真机内存耗尽，连带 PDF/图片解析全挂。
            LazyForEach(this.pageSource, (p: MangaPage) => {
              ListItem() {
                Column() {
                  // 横向滚动容器：普通页的图正好铺满（不会滚），超宽页的图更宽 → 左右滑。
                  // ⚠ 只套这一层：再嵌一层竖向 Scroll 会把内层内容压回视口尺寸
                  // （实测 Image 被压成 353x695，图缩成一条）。竖向翻页交给外层 List。
                  Scroll(this.hScrollerOf(p.index)) {
                    // ⚠ Scroll 的直接子节点会被按视口尺寸约束，必须垫一层 Row 当内容盒，
                    // 用绝对宽高承载溢出，横向滚动才真的生效。
                    Row() {
                      Image(this.srcOf(p))
                        .width(this.pageW(p.index))
                        // 显式给高度：只给 width 时 Image 会参考 sourceSize 的比例去推布局高，
                        // 超宽页容易被推成一屏高、图缩在中间一小块。
                        .height(this.pageH(p.index))
                        // 超宽页宽高都是按比例算好的，Fill 不会变形且没有白边；
                        // 普通页用 Contain，比例未知时（首帧）也不会被拉伸变形。
                        .objectFit(this.isWidePage(p.index) ? ImageFit.Fill : ImageFit.Contain)
                        .sourceSize(this.decodeSizeOf(p.index))
                        .onError((err: ImageError): void => {
                          this.imgError = '第 ' + (p.index + 1) + ' 页加载失败：' + err.message;
                          // 签名过期（auth_key/timestamp）导致 403：自动重抓本章正文换一批新地址。
                          // 每章只自动刷新一次，避免新签名仍失效时无限重试。
                          if (!this.imageRefreshRetried && looksTimeSensitive(p.url)) {
                            this.imageRefreshRetried = true;
                            this.refreshSignedImages();
                          }
                        })
                        .interpolation(this.interpolation())
                        .alt($r('app.media.app_icon'))
                        .borderRadius(HMOS_RADIUS_TAG)
                        // 「自动裁白边」：开启时放大 4% 并用父容器 clip 裁掉四周扫描留白
                        // （对有装订白边的扫描页效果明显；无白边页仅轻微裁切）
                        .clip(this.cropBorders)
                        .scale({
                          x: (this.isZoomed(p.index) ? this.zoomScale : 1) * (this.cropBorders ? 1.04 : 1)
                            * (this.rightToLeft ? -1 : 1),
                          // 「从右到左」：水平镜像翻转；竖屏条漫下即把页序/画面左右对调
                          y: (this.isZoomed(p.index) ? this.zoomScale : 1) * (this.cropBorders ? 1.04 : 1)
                        })
                        .translate({
                          x: this.isZoomed(p.index) ? this.zoomDx : 0,
                          y: this.isZoomed(p.index) ? this.zoomDy : 0
                        })
                        // 放大后的图会盖住页码等兄弟节点，把图层提到最上面，
                        // 避免出现「页码文字浮在放大图上」的错位感
                        .zIndex(this.isZoomed(p.index) ? 2 : 0)
                        // ⚠ 不要用 hitTestBehavior(HitTestMode.Transparent) 来解决
                        // "图片上滑不动"：它让触摸同时流给父级 List，于是双指缩放时
                        // 列表也在滚，图片被滚出屏幕/位置乱跳，表现为"缩放后图片消失"，
                        // 而且滚动和缩放互相抢，时灵时不灵。
                        // 正确做法是下面的 parallelGesture —— 并行识别、不独占触摸。
                        .parallelGesture(
                          GestureGroup(GestureMode.Parallel,
                            PinchGesture({ fingers: 2 })
                              .onActionStart((): void => {
                                this.zoomPageIndex = p.index;
                                this.zoomBaseScale = this.zoomScale;
                              })
                              .onActionUpdate((e: GestureEvent): void => {
                                const next: number = this.zoomBaseScale * e.scale;
                                const cap: number = this.zoomLimitOf(p.index);
                                this.zoomScale = next < 1 ? 1 : (next > cap ? cap : next);
                              })
                              .onActionEnd((): void => {
                                // 缩回 1 倍就顺手把平移也归零，避免图留在屏幕外
                                if (this.zoomScale <= 1.01) {
                                  this.resetZoom();
                                }
                              }),
                            // ⚠ 关键：单指 PanGesture 只在**放大后**才挂。
                            // 未放大时如果也挂着，它会先于外层横向 Scroll 抢到触摸
                            // （onActionUpdate 里 return 也没用，事件已经被消费），
                            // 结果就是「横向滚不到边」——实测滑 980px 只滚了 55vp。
                            // ⚠ PanGesture 没有 enabled()，改用「阈值调到极大」来禁用：
                            // 未放大时 distance=1e9（手指永远滑不到，等于不参与识别），
                            // 放大后才恢复 30vp。这样未放大时触摸能透传给外层横向 Scroll。
                            // 之前常驻 distance=30 会抢先消费事件 → 横滑只滚了 55vp。
                            PanGesture({
                              fingers: 1,
                              distance: this.isZoomed(p.index) && this.zoomScale > 1.01 ? 30 : 1e9
                            })
                              .onActionUpdate((e: GestureEvent): void => {
                                if (!this.isZoomed(p.index) || this.zoomScale <= 1.01) {
                                  return;
                                }
                                // 平移必须钳在放大出来的余量内。无界累加会把图推出可视区
                                // —— 看起来就是"图片消失了"，松手也找不回来。
                                this.zoomDx = this.clampPan(this.zoomDx + e.offsetX, this.zoomScale,
                                  this.pageW(p.index));
                                this.zoomDy = this.clampPan(this.zoomDy + e.offsetY, this.zoomScale,
                                  this.pageH(p.index));
                              }),
                            // ⚠ 单击和双击必须放进同一个 Exclusive 组：
                            // 并列写在 Parallel 组里的话，双击会被拆成两次单击
                            // —— 一边放大一边把工具栏切两下，等于没反应。
                            // Exclusive 组里单击要等双击判定超时（约 300ms）才触发，
                            // 代价是唤出工具栏有半拍延迟，换来双击缩放不被干扰。
                            GestureGroup(GestureMode.Exclusive,
                              TapGesture({ count: 1 })
                                .onAction((e: GestureEvent): void => {
                                  const f = e.fingerList;
                                  const tx: number = f.length > 0 ? f[0].localX : this.listW / 2;
                                  const ty: number = f.length > 0 ? f[0].localY : this.listH / 2;
                                  // 条漫模式：下一页/上一页动作 = 滚动一屏（对照参考项目）
                                  const idx: number = this.mangaClickRegionIndex(tx, ty, this.listW, this.listH);
                                  const action: number = idx >= 0 && idx < this.clickActions.length
                                    ? this.clickActions[idx] : 0;
                                  if (action === 0) {
                                    this.toggleToolbar();
                                  } else if (action === 1 || action === 2) {
                                    this.listScroller.scrollTo({
                                      xOffset: 0,
                                      yOffset: this.listScroller.currentOffset().yOffset
                                        + (action === 1 ? this.listH * 0.8 : -this.listH * 0.8)
                                    });
                                  } else if (action === 3) {
                                    this.jump(1);
                                  } else if (action === 4) {
                                    this.jump(-1);
                                  }
                                }),
                              TapGesture({ count: 2 })
                                .onAction((): void => {
                                  if (this.isZoomed(p.index) && this.zoomScale > 1.01) {
                                    this.resetZoom();
                                  } else {
                                    this.zoomPageIndex = p.index;
                                    this.zoomScale = 2;
                                    this.zoomDx = 0;
                                    this.zoomDy = 0;
                                  }
                                })
                            )
                          )
                        )
                        .onComplete((evt?: ImageLoadEvent): void => {
                          // 记下图片原始宽高比：超宽页撑满高度、放大倍数上限、平移余量
                          // 都依赖它；key 里也带着它，比例到达后才会重建。
                          if (evt !== undefined && evt.width > 0 && evt.height > 0) {
                            this.setRatio(p.index, evt.width, evt.height);
                          }
                          // 滚动到第 N 页就把 N 之后一屏的图也拉下来（幂等，已在则空转）
                          if (p.index >= this.seenIndex) {
                            this.seenIndex = p.index;
                            // 读到新的一页就试着落盘（5 秒节流，不会每页都写）
                            this.saveProgress(false);
                            // 开关关闭时只记位不预取，省流量
                            if (this.preloadNext) {
                              this.prefetchFrom(p.index);
                            }
                          }
                        })
                    }
                    .width(this.pageW(p.index))
                    .height(this.pageH(p.index))
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  // 超宽页一屏只看得到一段，滚动条是「还能往右滑」的唯一提示
                  .scrollBar(this.isWidePage(p.index) ? BarState.Auto : BarState.Off)
                  .width('100%')
                  .height(this.pageH(p.index))
                  if (this.imgError.length > 0) {
                    Text(this.imgError)
                      .fontSize(HMOS_FONT_CAPTION_L)
                      .fontColor(this.colors.error)
                      .margin({ top: 4 })
                      .textAlign(TextAlign.Center)
                  }
                  // 超宽页已经撑满整屏高度，再挂一行页码会让它超出可视区、
                  // 每次都得往下蹭一点才看得见。这类页不显示页码（底部有「已缓存」）。
                  if (!this.isWidePage(p.index)) {
                    Text(`${p.index + 1} / ${this.pages.length}`)
                      .fontSize(HMOS_FONT_CAPTION_L)
                      .fontColor(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.35))
                      .margin({ top: 4, bottom: 8 })
                  }
                }
                .width('100%')
              }
              .accessibilityGroup(true)
            }, (p: MangaPage): string =>
              // key 必须含三样东西，少一样就会「图停在首帧的尺寸上」：
              // ① 宽高比 —— 撑满高度、放大上限、平移余量都由它决定；
              // ② 是否超宽 —— 它由 ratio 和**视口比例**共同决定，ratio 到了但视口
              //    还没量到（listH=0）时会先判成普通页，之后视口有了必须重建；
              // ③ 视口尺寸 —— 同上，视口变化会改变「算不算超宽」的结论。
              `${p.index}|${p.url}|${Math.round(this.ratioOf(p.index) * 1000)}`
                + `|${this.isWidePage(p.index) ? 'w' : 'n'}`
                + `|${Math.round(this.listW)}x${Math.round(this.listH)}`)
          }
          .layoutWeight(1)
          .width('100%')
          // 前后各留 1 页缓冲就够连续滚动；留多了等于多解码几张位图，
          // 内存峰值直接翻倍（这是「资源耗尽」的另一半原因）。
          .cachedCount(1)
          // 「横屏双页」：横屏且开关开启时两列并排（lanes=2），否则单列
          .lanes(this.doublePageLandscape && this.isLandscape ? 2 : 1)
          .padding({ left: 4, right: 4 })
          // 竖向滚动条：多页时能看出"下面还有内容"，单页 PDF 时自动隐藏
          .scrollBar(BarState.Auto)
          // 放大状态下禁掉列表滚动：否则双指缩放时列表也在滚，图片跟着位移
          // —— 用户看到的就是"缩放后图片消失/乱跳"。
          // start = 首个可见页，end = 末个可见页。
          // 存进度用 start（顶部页），预取用 end（最远页）—— 两者语义不同。
          .onScrollIndex((start: number, end: number): void => {
            if (start !== this.visibleStart) {
              this.visibleStart = start;
              this.saveProgress(false);
            }
            if (end > this.seenIndex) {
              this.seenIndex = end;
            }
          })
          .enableScrollInteraction(!this.isAnyZoomed())
          // 越界翻章：到底再上推 / 到顶再下拉（只看触摸，不消费事件，
          // 所以列表照常滚，只是在边界处多认一个"无效滑动"当翻章意图）
          .onTouch((e: TouchEvent): void => {
            this.onReaderTouch(e);
          })
          // 一滚动就收工具栏：滚动 = 在读，工具条压着画面没有意义
          .onScrollStart((): void => {
            if (this.toolbarVisible) {
              this.hideToolbar();
            }
          })
          // 实测尺寸：缩放后平移的可视余量按它算
          .onAreaChange((oldV: Area, newV: Area): void => {
            const w: number = Number(newV.width);
            const h: number = Number(newV.height);
            if (w > 0 && Math.abs(w - this.listW) > 1) {
              this.listW = w;
            }
            if (h > 0 && Math.abs(h - this.listH) > 1) {
              this.listH = h;
            }
          })
          .backgroundColor(this.colors.surfaceContainerLow)
          // 显示区一直铺到屏幕最底部：否则底部会留出一条系统手势条高度的
          // 异色带（父容器 background 色），看起来像"显示区没到底"。
          // 只扩绘制区域，不改布局高度。
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
          .width('100%')
          .height('100%')

          // 翻章提示：浮在顶部，不挡图片交互
          if (this.chapterHint.length > 0) {
            this.chapterHintBar()
          }

          // 浮动工具栏：默认亮 2.6s 后自动淡出，点画面唤出
          if (this.toolbarVisible) {
            this.bottomBar()
          }
          }
          .layoutWeight(1)
          .width('100%')
          } // end else 条漫滚动
        } else {
          // 首次加载中
          Column() {
            Text(this.fetchingContent ? '正在按书源规则抓取本章内容…'
              : (this.isLoading ? '正在解析图片…' : '没有内容'))
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurfaceVariant)          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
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
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
    .width('100%')
    .height('100%')

    // 「更多」弹层：与页面同层叠在 Navigation 之上（自绘遮罩 + 面板，
    // 不用 bindSheet —— 项目里 bindSheet 在真机上点不动，见 BottomSheet.ets 文件头）
    BottomSheet({
      show: this.moreVisible,
      title: '更多操作',
      sheetHeight: MORE_SHEET_HEIGHT,
      colors: this.colors,
      items: this.moreItems(),
      onItemClick: (id: string): void => {
        this.onMoreAction(id);
      },
      onClose: (): void => {
        this.moreVisible = false;
      }
    })
    // 九宫格点击配置弹层（自绘，与 BottomSheet 同层）
    if (this.clipGridVisible) {
      Column() {
        Text('点击区域设置')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text('点每格切换动作：无 → 菜单 → 下页 → 上页 → 下章 → 上章')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 16 })
        Column() {
          ForEach([0, 1, 2, 3, 4, 5, 6, 7, 8], (slot: number): void => {
            Row() {
              ForEach([0, 1, 2], (col: number): void => {
                this.clickGridCell(slot - slot % 3 + col)
              })
            }
            .width('100%')
          })
        }
        .width('100%')
        Row() {
          Text('完成')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.primary)
            .padding({ left: 20, right: 20, top: 10, bottom: 10 })
            .onClick((): void => { this.clipGridVisible = false; })
        }
        .margin({ top: 16 })
      }
      .padding(20)
      .backgroundColor(this.colors.surfaceContainer)
      .borderRadius(HMOS_RADIUS_CARD)
      .width('86%')
      .onClick((): void => {})
    }
    }
    .width('100%')
    .height('100%')
  }

  /**
   * 标题栏（含副标题）。
   *
   * 原为自绘顶栏里的 Column{主标题 + 副标题}。自绘顶栏拿不到系统返回手势与标题动效，
   * 且 `.systemMaterial()` 挂普通 Row 不生效（`Material inactive: out of scope`）。
   * Navigation 的 .title() 接受 CustomBuilder，副标题原样保留、信息不丢。
   */
  @Builder
  navTitle() {
    Column() {
      Text(this.chapterTitle.length > 0 ? this.chapterTitle : '漫画阅读')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      if (this.pages.length > 0) {
        Text(`${this.pages.length} 页 · 第 ${this.chapterIndex + 1} 章`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('重新解析')
        .onClick((): void => {
          this.load().catch((e: Error) => {
            ToastHelper.short(`重试失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /**
   * 底栏工具项（图标 + 文字）。
   *
   * ⚠ @Builder 不能收函数类型参数（CONVENTIONS §0），所以按**序号**分派，
   * 序号表见文件头的 MTOOL_*；加动作时改 onMangaTool 那一张表即可。
   */
  @Builder
  mangaTool(id: number) {
    Column({ space: 2 }) {
      HIcon({ name: this.toolIconOf(id), iconSize: 22, color: this.colors.onSurfaceVariant })
      Text(this.toolLabelOf(id))
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
    }
    .layoutWeight(1)
    .height(HMOS_TOUCH_TARGET_MIN)
    .justifyContent(FlexAlign.Center)
    .accessibilityDescription(this.toolLabelOf(id))
    .stateStyles({ pressed: { opacity: 0.6 } })
    .onClick((): void => {
      this.onMangaTool(id);
    })
  }

  private toolLabelOf(id: number): string {
    if (id === MTOOL_BACK) {
      return '返回';
    }
    if (id === MTOOL_TOC) {
      return '目录';
    }
    if (id === MTOOL_BOOKMARK) {
      return '书签';
    }
    if (id === MTOOL_SHARE) {
      return '分享';
    }
    if (id === MTOOL_SETTINGS) {
      return '设置';
    }
    return '更多';
  }

  private toolIconOf(id: number): string {
    if (id === MTOOL_BACK) {
      return 'back';
    }
    if (id === MTOOL_TOC) {
      return 'list';
    }
    if (id === MTOOL_BOOKMARK) {
      return 'bookmark';
    }
    if (id === MTOOL_SHARE) {
      return 'share';
    }
    if (id === MTOOL_SETTINGS) {
      return 'settings';
    }
    return 'more';
  }

  private onMangaTool(id: number): void {
    // 点完就收：工具条的作用是"选一个动作"，动作选完还压着画面没有意义。
    // 「更多」弹层要盖在页面上，先把工具条收掉，层次才干净。
    this.hideToolbar();
    if (id === MTOOL_BACK) {
      this.leaveReader();
    } else if (id === MTOOL_TOC) {
      this.openToc();
    } else if (id === MTOOL_BOOKMARK) {
      this.addBookmarkHere().catch((e: Error) => {
        ToastHelper.short(`加书签失败：${e.message}`);
      });
    } else if (id === MTOOL_SHARE) {
      this.shareChapter();
    } else if (id === MTOOL_SETTINGS) {
      this.openMangaSettings();
    } else {
      this.moreVisible = true;
    }
  }

  /**
   * 浮动工具栏。
   *
   * 叠在图片上方、贴屏幕底部，圆角卡片 + 半透明底 + 投影 —— 既看得出是"浮层"，
   * 又不至于像实心底栏那样把画面切成两截。收起后这一层整个销毁（`if` 条件渲染），
   * 图片区恢复整屏，不再有"永远压着一条"的问题。
   */
  @Builder
  bottomBar() {
    Column() {
      // 工具行：与文字阅读页同一组入口（返回/目录/书签/分享/设置/更多）
      Row() {
        this.mangaTool(MTOOL_BACK)
        this.mangaTool(MTOOL_TOC)
        this.mangaTool(MTOOL_BOOKMARK)
        this.mangaTool(MTOOL_SHARE)
        this.mangaTool(MTOOL_SETTINGS)
        this.mangaTool(MTOOL_MORE)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 翻章行
      Row() {
        Text('上一章')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.hasPrev ? this.colors.primary : this.colors.onSurfaceVariant)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.hasPrev
          ? Md3ColorScheme.withAlpha(this.colors.primary, 0.10)
          : this.colors.surfaceContainer)
        .onClick((): void => {
          if (this.hasPrev) {
            this.jump(-1);
          } else {
            ToastHelper.short('已经是第一章');
          }
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('下一章')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.hasNext ? this.colors.onPrimary : this.colors.onSurfaceVariant)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.hasNext ? this.colors.primary : this.colors.surfaceContainer)
        .margin({ left: 12 })
        .onClick((): void => {
          if (this.hasNext) {
            this.jump(1);
          } else {
            ToastHelper.short('已经是最后一章');
          }
        })
        .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .margin({ top: 4 })

      Text(this.cacheText())
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 6 })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 10 })
    // 左右各留一条缝、底部留出系统手势条的位置：卡片浮起来才像"浮层"，
    // 贴满整宽又变成底栏了。
    .margin({ left: 10, right: 10, bottom: 12 })
    .borderRadius(HMOS_RADIUS_CARD)
    // 94% 不透明：底下是漫画画面，纯实心会让卡片显得突兀，再透就压不住噪点
    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.surface, 0.94))
    .shadow({ radius: 20, color: Md3ColorScheme.withAlpha(this.colors.scrim, 0.24), offsetY: 4 })
    // 放大态下图片会盖住这块区域，文字浮在图上很难看。
    // 用透明度让位而不是 visibility：尺寸不动，缩放中的图片不会重新布局。
    .opacity(this.isAnyZoomed() ? 0 : 1)
    .hitTestBehavior(this.isAnyZoomed() ? HitTestMode.None : HitTestMode.Default)
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: 48 }))
      .animation({ duration: 180, curve: Curve.FastOutSlowIn }))
  }

  /** 顶部轻提示（翻章 / 已到边界）：胶囊、无命中、自动消失 */
  @Builder
  chapterHintBar() {
    Column() {
      Text(this.chapterHint)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurface)
        .padding({ left: 14, right: 14, top: 7, bottom: 7 })
        .borderRadius(HMOS_RADIUS_FULL)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.surface, 0.92))
        .shadow({ radius: 12, color: Md3ColorScheme.withAlpha(this.colors.scrim, 0.18), offsetY: 2 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 12 })
    // 提示条只是反馈，不能挡住翻页/缩放
    .hitTestBehavior(HitTestMode.None)
    .transition(TransitionEffect.OPACITY.animation({ duration: 160, curve: Curve.FastOutSlowIn }))
  }
}
