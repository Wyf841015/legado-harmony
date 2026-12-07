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
import { AnalyzeRule, RuleVariableStore } from '../rule/engine/AnalyzeRule';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { injectSourceContext } from '../rule/engine/SourceContext';
import { MangaPageParser, MangaPage } from '../comic/MangaPageParser';
import {
  MangaLoader, MangaLoaderConfig, MangaPageLoad, HttpMangaImageFetcher
} from '../comic/MangaLoader';
import fs from '@ohos.file.fs';
import { FileUtils } from '../utils/FileUtils';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_FULL, HMOS_RADIUS_TAG, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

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

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

class MangaParams {
  bookUrl: string = '';
  chapterIndex: number = 0;
  chapterTitle: string = '';
}

/** 最大缩放倍数（上游 MangaReaderScreen 同量级） */
const MAX_ZOOM: number = 4;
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
  @State private pages: MangaPage[] = [];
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
  /** 上次进度落盘时间（节流用） */
  private lastProgressSave: number = 0;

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
    this.loadMangaPrefs();
  }

  aboutToDisappear(): void {
    // 退出必须立即写：节流窗口内离开的话，这次阅读位置就丢了
    this.saveProgress(true);
  }

  aboutToAppear(): void {
    this.loadMangaPrefs();
    this.detectOrientation();
    const params = router.getParams() as MangaParams;
    if (params !== undefined && params !== null) {
      this.bookUrl = params.bookUrl !== undefined ? params.bookUrl : '';
      this.chapterIndex = params.chapterIndex !== undefined ? params.chapterIndex : 0;
      this.chapterTitle = params.chapterTitle !== undefined ? params.chapterTitle : '';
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
      if (!fromParam) {
        const book: Book | null = await this.bookDao.getBook(this.bookUrl);
        if (book !== null) {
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
    // durChapterPos 记"本章顶部可见的是第几页" —— 恢复时把这页对到屏幕顶部，
    // 位置才和离开时一致。
    dao.upReadProgress(this.bookUrl, this.chapterIndex, this.visibleStart, now)
      .catch((e: Error): void => {
        console.warn('[MangaReader] 进度落盘失败: ' + e.message);
      });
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

      // ③ 图片来源：本地解析器抽出的图片优先（章节 resourceUrl），
      //    没有才走书源抓正文 + MangaPageParser。这样本地 EPUB/UMD/PDF 的
      //    图片章不用联网、也不会被「书源 ruleContent 为空」判成抓不到内容。
      const localImages: string[] = MangaReaderPage.localChapterImages(curChapter);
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
      // 图片列表就绪再把滚动条拉到上次读到的页。
      // 必须在这一步之后做：List 要先把 item 建出来、量出高度，
      // scrollToIndex 才有落点（提前调用会滚到 0）。
      if (this.resumePage >= 0) {
        const target: number = this.resumePage;
        this.resumePage = -1;
        setTimeout((): void => {
          try {
            // ScrollAlign.START：把目标页对到屏幕顶部，与保存时的语义一致
            this.listScroller.scrollToIndex(target, false, ScrollAlign.START);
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
  private async fetchContentForManga(): Promise<string> {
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
        return '';
      }
      const analyzer = new AnalyzeRule(SHARED_JS_EVALUATOR);
      analyzer.setVariableStore(chapter as RuleVariableStore);
      injectSourceContext(analyzer, source);
      analyzer.setContent(resp.body, url);
      const text: string = await analyzer.getStringAsync(source.ruleContent.content);
      if (text.length === 0) {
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
   * 宽高比 5.5:1）按宽度适配会被压成很矮的一条，字完全看不清。拿到真实比例后
   * 这类页改成「按可视高度撑满 + 横向滚动」，普通页仍按宽度适配（竖向由 List 滚）。
   * 数组变化要整体替换引用，否则 @State 不触发重绘。
   */
  @State private imgRatios: number[] = [];
  /**
   * 图片加载失败信息（显示在页脚）。真机排查用：图片文件存在但显示空白时，
   * Image 组件会给出具体原因（解码失败 / 路径不可读 / 尺寸超限等）。
   */
  @State private imgError: string = '';
  /** 每页自己的横向滚动控制器（超宽页用） */
  private hScrollers: Map<number, Scroller> = new Map<number, Scroller>();

  private ratioOf(index: number): number {
    return index >= 0 && index < this.imgRatios.length ? this.imgRatios[index] : 0;
  }

  /** 记录图片原始比例（onComplete 时调；同值不重复赋值，避免无谓重绘） */
  private setRatio(index: number, w: number, h: number): void {
    if (w <= 0 || h <= 0 || index < 0 || index > 50000) {
      return;
    }
    const ratio: number = w / h;
    if (index >= this.imgRatios.length) {
      const next: number[] = this.imgRatios.slice();
      while (next.length <= index) {
        next.push(0);
      }
      next[index] = ratio;
      this.imgRatios = next;
      return;
    }
    const cur: number = this.imgRatios[index];
    if (cur > 0 && Math.abs(cur - ratio) < 0.002) {
      return;
    }
    const next: number[] = this.imgRatios.slice();
    next[index] = ratio;
    this.imgRatios = next;
  }

  /**
   * 是否是「超宽页」：比视口明显更宽（留 10% 容差，避免 16:9 图误判）。
   * 判不出来的（尺寸未到 / 视口未量）一律按普通页处理，走原来的宽度适配。
   */
  private isWidePage(index: number): boolean {
    const ratio: number = this.ratioOf(index);
    if (ratio <= 0 || this.listW <= 0 || this.listH <= 0) {
      return false;
    }
    return ratio > (this.listW / this.listH) * 1.1;
  }

  /** 超宽页的显示宽度（vp）：按可视高度撑满后的等比宽度，可超出屏幕 → 横向滚动 */
  private wideWidth(index: number): number {
    const ratio: number = this.ratioOf(index);
    if (ratio <= 0 || this.listH <= 0) {
      return this.listW;
    }
    return Math.max(this.listW, this.listH * ratio);
  }

  /**
   * 按**当前这页实际显示多大**算解码尺寸，不再写死。
   *
   * 之前固定 4096 的问题：小图被无谓放大解码（浪费内存），超宽页又被限制
   * 在 4096 导致横向滚动时模糊。现在：
   *   · 普通页 → 解码到视口宽度（竖屏时就是屏宽），高度按图片比例
   *   · 超宽页 → 解码到横向滚动后的真实显示宽度（listH × 宽高比）
   *   · 只在超过纹理上限时才钳到上限（这是硬件约束，不是裁切）
   */
  private decodeSizeOf(index: number): ImageDecodeSize {
    const ratio: number = this.ratioOf(index);
    const out: ImageDecodeSize = { width: MAX_DECODE_SIDE, height: MAX_DECODE_SIDE };
    if (this.listW <= 0 || this.listH <= 0) {
      return out;
    }
    if (this.isWidePage(index)) {
      // 按高度撑满后的显示宽度就是需要解码的宽度
      out.width = Math.max(1, Math.min(MAX_DECODE_SIDE, Math.round(this.wideWidth(index))));
      out.height = Math.max(1, Math.min(MAX_DECODE_SIDE, Math.round(this.listH)));
      return out;
    }
    const w: number = Math.max(1, Math.min(MAX_DECODE_SIDE, Math.round(this.listW)));
    if (ratio > 0) {
      out.width = w;
      out.height = Math.max(1, Math.min(MAX_DECODE_SIDE, Math.round(w / ratio)));
    } else {
      // 比例未知（图片还没加载完）→ 按视口高度给，首次加载后 onComplete 会重算
      out.width = w;
      out.height = Math.max(1, Math.min(MAX_DECODE_SIDE, Math.round(this.listH)));
    }
    return out;
  }

  private hScrollerOf(index: number): Scroller {
    let sc: Scroller | undefined = this.hScrollers.get(index);
    if (sc === undefined) {
      sc = new Scroller();
      this.hScrollers.set(index, sc);
    }
    return sc;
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

  private jump(delta: number): void {
    const target: number = this.chapterIndex + delta;
    if (target < 0) {
      return;
    }
    router.replaceUrl({
      url: 'pages/MangaReaderPage',
      params: { bookUrl: this.bookUrl, chapterIndex: target, chapterTitle: '' }
    }).catch((e: Error) => {
      ToastHelper.short(`翻章失败：${e.message}`);
    });
  }

  /** 读取漫画阅读偏好 */
  private loadMangaPrefs(): void {
    const ctx = getContext(this);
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

  build() {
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
          // 竖向连续滚动（条漫模式）
          List({ scroller: this.listScroller }) {
            ForEach(this.pages, (p: MangaPage) => {
              ListItem() {
                Column() {
                  if (this.isWidePage(p.index)) {
                    // 超宽页（说明书/横向扫描件）：高度撑满一屏，横向滚动看全幅
                    Scroll(this.hScrollerOf(p.index)) {
                    Image(this.srcOf(p))
                      .width(this.wideWidth(p.index))
                      .height(this.listH)
                      .objectFit(ImageFit.Fill)
                      .sourceSize(this.decodeSizeOf(p.index))
                    .onError((err: ImageError): void => {
                      this.imgError = '第 ' + (p.index + 1) + ' 页加载失败：' + err.message;
                    })
                      .onError((err: ImageError): void => {
                        this.imgError = '第 ' + (p.index + 1) + ' 页加载失败：' + err.message;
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
                              this.zoomScale = next < 1 ? 1 : (next > MAX_ZOOM ? MAX_ZOOM : next);
                            })
                            .onActionEnd((): void => {
                              // 缩回 1 倍就顺手把平移也归零，避免图留在屏幕外
                              if (this.zoomScale <= 1.01) {
                                this.resetZoom();
                              }
                            }),
                                                  // 阈值刻意给到 30vp（默认 5）。未放大时 List 的滚动（阈值 5）先识别、
                          // 先赢，图片上的滑动就是干净的翻页；放大之后 List 已被
                          // enableScrollInteraction(false) 锁住，没有竞争者，30vp 也够灵敏。
                          // 原来用默认阈值，两个手势同时够阈值 -> 赛跑 -> 时灵时不灵。
                          PanGesture({ fingers: 1, distance: 30 })
                            .onActionUpdate((e: GestureEvent): void => {
                              if (!this.isZoomed(p.index) || this.zoomScale <= 1.01) {
                                return;
                              }
                              // 平移必须钳在放大出来的余量内。无界累加会把图推出可视区
                              // —— 看起来就是"图片消失了"，松手也找不回来。
                              this.zoomDx = this.clampPan(this.zoomDx + e.offsetX, this.zoomScale, this.listW);
                              this.zoomDy = this.clampPan(this.zoomDy + e.offsetY, this.zoomScale, this.listH);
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
                      .onComplete((evt?: ImageLoadEvent): void => {
                        // 记下图片原始宽高比：超长横向页（如 6236x1133 的折叠说明书）
                        // 要靠它切成「按高度撑满 + 横向滚动」，否则按宽度适配只剩一条细缝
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
                    .scrollable(ScrollDirection.Horizontal)
                    .scrollBar(BarState.Off)
                    .width('100%')
                    .height(this.listH)
                  } else {
                  Image(this.srcOf(p))
                    .width('100%')
                    .objectFit(ImageFit.Contain)
                    .sourceSize(this.decodeSizeOf(p.index))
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
                            this.zoomScale = next < 1 ? 1 : (next > MAX_ZOOM ? MAX_ZOOM : next);
                          })
                          .onActionEnd((): void => {
                            // 缩回 1 倍就顺手把平移也归零，避免图留在屏幕外
                            if (this.zoomScale <= 1.01) {
                              this.resetZoom();
                            }
                          }),
                                                // 阈值刻意给到 30vp（默认 5）。未放大时 List 的滚动（阈值 5）先识别、
                        // 先赢，图片上的滑动就是干净的翻页；放大之后 List 已被
                        // enableScrollInteraction(false) 锁住，没有竞争者，30vp 也够灵敏。
                        // 原来用默认阈值，两个手势同时够阈值 -> 赛跑 -> 时灵时不灵。
                        PanGesture({ fingers: 1, distance: 30 })
                          .onActionUpdate((e: GestureEvent): void => {
                            if (!this.isZoomed(p.index) || this.zoomScale <= 1.01) {
                              return;
                            }
                            // 平移必须钳在放大出来的余量内。无界累加会把图推出可视区
                            // —— 看起来就是"图片消失了"，松手也找不回来。
                            this.zoomDx = this.clampPan(this.zoomDx + e.offsetX, this.zoomScale, this.listW);
                            this.zoomDy = this.clampPan(this.zoomDy + e.offsetY, this.zoomScale, this.listH);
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
                    .onComplete((evt?: ImageLoadEvent): void => {
                      // 记下图片原始宽高比：超长横向页（如 6236x1133 的折叠说明书）
                      // 要靠它切成「按高度撑满 + 横向滚动」，否则按宽度适配只剩一条细缝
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
                  if (this.imgError.length > 0) {
                    Text(this.imgError)
                      .fontSize(HMOS_FONT_CAPTION_L)
                      .fontColor(this.colors.error)
                      .margin({ top: 4 })
                      .textAlign(TextAlign.Center)
                  }
                  Text(`${p.index + 1} / ${this.pages.length}`)
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.35))
                    .margin({ top: 4, bottom: 8 })
                }
                .width('100%')
              }
              .accessibilityGroup(true)
            }, (p: MangaPage) => `${p.index}|${p.url}`)
            ListItem() {
              this.bottomBar()
            }
          }
          .layoutWeight(1)
          .width('100%')
          // 「横屏双页」：横屏且开关开启时两列并排（lanes=2），否则单列
          .lanes(this.doublePageLandscape && this.isLandscape ? 2 : 1)
          .padding({ left: 4, right: 4 })
          .scrollBar(BarState.Off)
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

  @Builder
  bottomBar() {
    Column() {
      Text(this.cacheText())
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ bottom: 6 })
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
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: 8, bottom: HMOS_GAP_SECTION })
  }
}
