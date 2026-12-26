/**
 * 目录页（书籍详情 → 目录 / 上游 MainRouteToc）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/book/toc/TocActivity.kt + TocViewModel.kt
 *
 * 覆盖：
 *   · 章节列表（按 tocLevel 缩进；isVolume 的卷标题单独样式）
 *   · 正序 / 倒序切换
 *   · 章节标题搜索（BookChapterDao.searchInRange，不整本扫描）
 *   · 点击章节 → 直接跳到阅读页对应章节
 *   · 顶部显示章节数与卷数（getChapterCount / getVolumeCount）
 *
 * 已覆盖：章节缓存角标（读 ChapterCache 磁盘缓存）+ 长按进多选 + 批量下载选中章节
 * （走 service/BookDownloader：并发/重试/跳过已缓存都在服务层）。
 *
 * 未覆盖（如实标注，不做假入口）：章节规则编辑（属书源调试范畴）。
 *
 * 数据：data/dao/BookChapterDao.ets（既有，本次只接线）
 */
import { router } from '@kit.ArkUI';
import { ArrayDataSource } from '../ui/LazyData';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { ChapterCache } from '../service/ChapterCache';
import { ReadAloudAudioDownloadDao } from '../data/dao/ReadAloudAudioDownloadDao';
import {
  BookDownloader, ChapterRef, HttpChapterContentProvider, DownloadOptions, DownloadProgressSink
} from '../service/BookDownloader';
import { BookDao } from '../data/dao/BookDao';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { refreshChapterUrl } from '../net/ChapterUrlRefresher';
import { BookSource } from '../core/BookSource';
import { PayAction, PayKind, PayOutcome } from '../rule/engine/PayAction';
import { Book, BOOK_TYPE_VIDEO, BOOK_TYPE_IMAGE, BOOK_TYPE_AUDIO, ALL_BOOK_TYPE } from '../core/Book';
import { bookTypeOfSourceType } from '../viewmodel/SearchViewModel';
import { BookChapter } from '../core/BookChapter';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL, HMOS_RADIUS_TAG, HMOS_TITLE_BAR_HEIGHT,
  HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { ResourceColorTokens } from '../theme/ResourceColorTokens';
import { HIcon } from '../ui/HarmonyIcon';
import { readerRouteOf } from '../utils/ReaderRoute';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 下载进度回调（ArkTS 不允许匿名对象字面量，显式实现 DownloadProgressSink） */
class TocProgressSink implements DownloadProgressSink {
  private cb: (done: number, total: number, failed: number) => void;

  constructor(cb: (done: number, total: number, failed: number) => void) {
    this.cb = cb;
  }

  onProgress(done: number, total: number, failed: number): void {
    this.cb(done, total, failed);
  }
}

/** 下载用的章节引用（ArkTS 不允许匿名对象字面量，显式实现 ChapterRef） */
class TocChapterRef implements ChapterRef {
  index: number = 0;
  title: string = '';
  url: string = '';
  baseUrl: string = '';
}
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 路由参数 */
class TocParams {
  bookUrl: string = '';
  bookName: string = '';
  /** 打开后定位到的章节下标（-1 = 无） */
  chapterIndex: number = -1;
  /** 从哪个播放页进来：点章节后回跳到它（朗读页/音频播放页），否则按书籍类型路由 */
  returnRoute: string = '';
}

@Entry
@Component
struct TocPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  @State private bookName: string = '';
  /** 从播放页进来时记录来源，点章节回跳到它 */
  private returnRoute: string = '';
  /** 书源地址（纠正历史书籍类型时要用它查书源） */
  private bookOrigin: string = '';
  @State private chapters: BookChapter[] = [];
  /**
   * 目录数据源。目录动辄几千章：
   *   · Column + ForEach 会一次性把全部章节建成节点（首帧明显卡）
   *   · 原来的 visible() 在倒序时**每次渲染都新建一个几千元素的数组**，滚动时反复拷贝
   * 现在改成 List + LazyForEach，visible() 只在数据/顺序/关键词变化时算一次。
   */
  private chapterSource: ArrayDataSource<BookChapter> = new ArrayDataSource<BookChapter>([], (): BookChapter => new BookChapter());

  /** 目录列表滚动控制器（「定位当前阅读」用） */
  private listScroller: Scroller = new Scroller();
  @State private keyword: string = '';
  @State private reversed: boolean = false;
  @State private isLoading: boolean = false;
  @State private loadError: string = '';
  @State private chapterCount: number = 0;
  @State private volumeCount: number = 0;
  @State private currentIndex: number = -1;

  /** 书籍类型（决定点章节后去哪个阅读器） */
  @State private bookType: number = 0;

  /** 已缓存章节序号（ChapterCache 磁盘缓存；下载完成后刷新） */
  @State private cachedIndices: number[] = [];
  /** 已下载「听书音频」的章节序号（read_aloud_audio_downloads 且判定完成） */
  @State private audioChapters: number[] = [];
  /** 多选下载 */
  @State private selecting: boolean = false;
  @State private selectedIndices: number[] = [];
  @State private downloading: boolean = false;
  @State private downloadTip: string = '';

  /* ── 更多菜单（对照上游 TocMenuAction 10 项） ── */
  @State private showMore: boolean = false;
  /** 章节行显示字数（上游 show_word_count） */
  @State private showWordCount: boolean = false;

  private dao: BookChapterDao | null = null;
  private bookDao: BookDao | null = null;
  private sourceDao: BookSourceDao | null = null;
  /** 付费操作要用的书实体（含 origin）/ 书源；懒加载一次，失败就当作没有付费能力 */
  private bookEntity: Book | null = null;
  private sourceEntity: BookSource | null = null;
  private downloader: BookDownloader | null = null;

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
    this.loadCacheBadges();
  }

  aboutToAppear(): void {
    const params = router.getParams() as TocParams;
    if (params !== undefined && params !== null) {
      this.bookUrl = params.bookUrl !== undefined ? params.bookUrl : '';
      this.bookName = params.bookName !== undefined ? params.bookName : '';
      this.currentIndex = params.chapterIndex !== undefined ? params.chapterIndex : -1;
      this.returnRoute = params.returnRoute !== undefined ? params.returnRoute : '';
    }
    if (this.bookUrl.length === 0) {
      this.loadError = '缺少 bookUrl 参数';
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new BookChapterDao(store);
      this.bookDao = new BookDao(store);
      this.sourceDao = new BookSourceDao(store);
      return this.load();
    }).then((): Promise<void> => {
      // 读取书籍类型：漫画(64)/视频(4) 要走各自的阅读器，其余走文字阅读器
      if (this.bookDao === null) {
        return Promise.resolve();
      }
      return this.bookDao.flowGetBook(this.bookUrl).then((b: Book | null): Promise<void> => {
        if (b !== null) {
          this.bookType = b.type;
          this.bookOrigin = b.origin;
          if (this.bookName.length === 0) {
            this.bookName = b.name;
          }
        }
        return Promise.resolve();
      }).then((): Promise<void> => {
        // 兜底：历史书架里的漫画书 type 可能还是 TEXT(8) ——
        // 旧版上架时把书源类型整个丢掉了（shelfBookType 硬编码 8）。
        // 这里按书源类型纠正一次，并把纠正结果写回库里，避免每次进目录都判断。
        if (this.sourceDao === null || this.bookDao === null) {
          return Promise.resolve();
        }
        return this.sourceDao.getBookSource(this.bookOrigin).then((src: BookSource | null): Promise<void> => {
          if (src === null) {
            return Promise.resolve();
          }
          const want: number = bookTypeOfSourceType(src.bookSourceType);
          if ((this.bookType & ALL_BOOK_TYPE) === (want & ALL_BOOK_TYPE)) {
            return Promise.resolve();
          }
          const fixed: number = (this.bookType & ~ALL_BOOK_TYPE) | want;
          this.bookType = fixed;
          const dao: BookDao | null = this.bookDao;
          if (dao === null) {
            return Promise.resolve();
          }
          return dao.updateBookType(this.bookUrl, fixed).then((): void => {
            // 静默纠正，不打扰用户
          }).catch((): void => {
            // 写不回库也不影响本次阅读：本次打开章节已经用对了路由
          });
        });
      });
    }).then((): Promise<void> => {
      return this.loadCacheBadges();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  /**
   * 读已缓存**章节序号**（ChapterCache 的磁盘缓存，不是 chapters 表的目录记录）。
   *
   * ⚠ 这里踩过一次坑：`BookChapterDao.getChapterCacheInfoList` 名字很像「章节缓存」，
   * 实际是「目录元数据列表」（返回全部章节的 url/title/index），拿它做角标会把每一章
   * 都标成已缓存。真正的已缓存判断走 ChapterCache.listCachedIndices。
   */
  private async loadCacheBadges(): Promise<void> {
    try {
      const indices: number[] = await ChapterCache.listCachedIndices(this.bookUrl);
      this.cachedIndices = indices.slice(0);
    } catch (e) {
      this.cachedIndices = [];
    }
    // 听书音频：只认「句数对得上」的完整记录（半套不算）
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: ReadAloudAudioDownloadDao = new ReadAloudAudioDownloadDao(store);
      this.audioChapters = await dao.completedChapters(this.bookUrl);
    } catch (e) {
      this.audioChapters = [];
    }
  }

  private hasAudio(index: number): boolean {
    return this.audioChapters.indexOf(index) >= 0;
  }

  private isCached(index: number): boolean {
    return this.cachedIndices.indexOf(index) >= 0;
  }

  /** 勾选视觉变化只刷该行（整体 reload 会把几千章的滚动位置冲回顶部） */
  private notifyChapterChanged(chapterIndex: number): void {
    const rows: BookChapter[] = this.chapterSource.snapshot();
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].index === chapterIndex) {
        this.chapterSource.notifyItemChanged(i);
        return;
      }
    }
  }

  /** 反选（上游 InvertSelection）：在可见章节范围内取反 */
  private invertSelection(): void {
    const vis: BookChapter[] = this.visible();
    const next: number[] = [];
    for (let i = 0; i < vis.length; i++) {
      const c: BookChapter = vis[i];
      if (c.url.length === 0 || c.isVolume) {
        continue;
      }
      if (this.selectedIndices.indexOf(c.index) < 0) {
        next.push(c.index);
      }
    }
    this.selectedIndices = next;
    this.chapterSource.reload();
  }

  /**
   * 从当前阅读章节选到末尾（上游 SelectFromLast）：
   * 没有阅读进度时退化为「从最后一个已选章往后全选」，都没有就从头选。
   */
  private selectToEnd(): void {
    const vis: BookChapter[] = this.visible();
    if (vis.length === 0) {
      return;
    }
    let startAt: number = -1;
    for (let i = 0; i < vis.length; i++) {
      if (vis[i].index === this.currentIndex) {
        startAt = i;
        break;
      }
    }
    if (startAt < 0) {
      startAt = 0;
    }
    const next: number[] = this.selectedIndices.slice();
    for (let i = startAt; i < vis.length; i++) {
      const c: BookChapter = vis[i];
      if (c.url.length === 0 || c.isVolume) {
        continue;
      }
      if (next.indexOf(c.index) < 0) {
        next.push(c.index);
      }
    }
    this.selectedIndices = next;
    this.chapterSource.reload();
  }

  private toggleSelect(index: number): void {
    const at: number = this.selectedIndices.indexOf(index);
    const next: number[] = this.selectedIndices.slice(0);
    if (at >= 0) {
      next.splice(at, 1);
    } else {
      next.push(index);
    }
    this.selectedIndices = next;
    this.notifyChapterChanged(index);
  }

  /**
   * 下载选中的章节。
   *
   * 用 service/BookDownloader（并发 + 重试 + 跳过已缓存都在里面），
   * 这里只负责把目录项转成 ChapterRef 并订阅进度。卷名/空地址章直接跳过。
   */
  private async downloadSelected(): Promise<void> {
    if (this.downloading) {
      return;
    }
    const refs: ChapterRef[] = [];
    for (let i = 0; i < this.chapters.length; i++) {
      const c: BookChapter = this.chapters[i];
      if (c.url.length === 0 || c.isVolume) {
        continue;
      }
      if (this.selectedIndices.indexOf(c.index) < 0) {
        continue;
      }
      const ref: TocChapterRef = new TocChapterRef();
      ref.index = c.index;
      ref.title = c.title;
      ref.url = c.url;
      ref.baseUrl = c.baseUrl;
      refs.push(ref);
    }
    if (refs.length === 0) {
      ToastHelper.short('选中的章节里没有可下载内容');
      return;
    }
    this.downloading = true;
    this.downloadTip = `准备下载 0/${refs.length}`;
    try {
      if (this.downloader === null) {
        const provider: HttpChapterContentProvider = new HttpChapterContentProvider();
        provider.setUrlRefresher(async (chapter: ChapterRef): Promise<string> => {
          const matched: BookChapter | undefined = this.chapters.find(
            (c: BookChapter): boolean => c.url === chapter.url && c.index === chapter.index);
          if (matched === undefined || this.sourceEntity === null) {
            return '';
          }
          const base: string = chapter.baseUrl !== undefined && chapter.baseUrl.length > 0
            ? chapter.baseUrl : matched.baseUrl;
          if (base.length === 0) {
            return '';
          }
          const result = await refreshChapterUrl(this.sourceEntity, base, this.bookName, '',
            this.bookUrl, matched.index, matched.title,
            this.sourceEntity.getHeaderMap(''));
          return result.url;
        });
        this.downloader = new BookDownloader(provider, new DownloadOptions());
      }
      const sink: TocProgressSink = new TocProgressSink((done: number, total: number,
        failed: number): void => {
        this.downloadTip = failed > 0
          ? `已处理 ${done}/${total}（失败 ${failed}）`
          : `已处理 ${done}/${total}`;
      });
      await this.downloader.start(this.bookUrl, refs, sink);
      await this.loadCacheBadges();
      ToastHelper.long(`已下载 ${refs.length} 章`);
      this.selecting = false;
      this.selectedIndices = [];
      this.chapterSource.reload();
    } catch (raw) {
      ToastHelper.long(`下载失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    } finally {
      this.downloading = false;
      this.downloadTip = '';
    }
  }

  private async load(): Promise<void> {
    if (this.dao === null) {
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      const kw: string = this.keyword.trim();
      if (kw.length > 0) {
        // 搜索模式：不排序反转（结果按原位次返回更直观）
        this.chapters = await this.dao.search(this.bookUrl, kw);
      } else {
        this.chapters = await this.dao.getChapterList(this.bookUrl);
        this.chapterCount = await this.dao.getChapterCount(this.bookUrl);
        this.volumeCount = await this.dao.getVolumeCount(this.bookUrl);
      }
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
      this.chapters = [];
    } finally {
      this.isLoading = false;
      this.syncVisible();
    }
    await this.loadPayContext();
  }

  /**
   * 加载 payAction 需要的书实体与书源（没有就置空）。
   * 失败不报错：付费是可选能力，不能影响目录本身。
   */
  private async loadPayContext(): Promise<void> {
    const bookDao: BookDao | null = this.bookDao;
    const sourceDao: BookSourceDao | null = this.sourceDao;
    if (bookDao === null || sourceDao === null) {
      return;
    }
    try {
      const book: Book | null = await bookDao.getBook(this.bookUrl);
      this.bookEntity = book;
      if (book === null || book.origin.length === 0) {
        this.sourceEntity = null;
        return;
      }
      this.sourceEntity = await sourceDao.getBookSource(book.origin);
    } catch (raw) {
      this.bookEntity = null;
      this.sourceEntity = null;
    }
  }

  /** 本章是否可执行书源付费（决定徽记是否可点） */
  private isPayable(c: BookChapter): boolean {
    return PayAction.isPayable(this.bookEntity, this.sourceEntity, c);
  }

  /** 点付费徽记：跑 payAction，按结果打开网页 / 重拉目录 / 提示 */
  private onPayTap(c: BookChapter): void {
    if (!this.isPayable(c)) {
      ToastHelper.short(c.isPay ? '本章已购买' : '该书源没有配置付费操作');
      return;
    }
    const outcome: PayOutcome = PayAction.run(this.sourceEntity, this.bookEntity, c);
    if (outcome.kind === PayKind.OPEN_URL) {
      const origin: string = this.bookEntity === null ? '' : this.bookEntity.origin;
      router.pushUrl({
        url: 'pages/WebViewPage',
        params: { url: outcome.url, title: '购买本章', cookieKey: origin },
      }).catch((raw: ESObject): void => {
        ToastHelper.short(`打开失败：${raw instanceof Error ? raw.message : String(raw)}`);
      });
      return;
    }
    if (outcome.kind === PayKind.REFRESHED) {
      ToastHelper.short('购买成功，重新拉取目录以同步章节状态');
      this.load().catch((raw: ESObject): void => {
        console.warn('[TocPage] 付费后刷新目录失败: ' + `${raw}`);
      });
      return;
    }
    ToastHelper.short(outcome.message);
  }

  /** 展示顺序（是否倒序） */
  private visible(): BookChapter[] {
    if (!this.reversed || this.keyword.trim().length > 0) {
      return this.chapters;
    }
    const out: BookChapter[] = [];
    for (let i = this.chapters.length - 1; i >= 0; i--) {
      out.push(this.chapters[i]);
    }
    return out;
  }

  /** 把展示顺序算一次并推进数据源（不要在 build 里调 visible()） */
  private syncVisible(): void {
    this.chapterSource.setItems(this.visible());
  }

  private openChapter(c: BookChapter): void {
    if (c.isVolume) {
      ToastHelper.short('这是卷标题，请选择具体章节');
      return;
    }
    // 从播放页点进目录 → back 回原播放页 + AppStorage 传待切章节，
    // 避免 pushUrl 造成「播放页→目录→播放页」多层栈、返回要按好几次。
    if (this.returnRoute.length > 0) {
      // 写成一次性令牌：带上**目标路由**和**时间戳**。
      // 只写章节号 + 书号时，消费方无法判断"这条是给谁的、还新不新鲜"，
      // 一旦本次没被消费掉就会残留到之后某次 onPageShow 被误执行
      // （用户看到的是莫名其妙跳到某一章）。
      AppStorage.setOrCreate<number>('playerPendingChapterIndex', c.index);
      AppStorage.setOrCreate<string>('playerPendingBookUrl', this.bookUrl);
      AppStorage.setOrCreate<string>('playerPendingTarget', this.returnRoute);
      AppStorage.setOrCreate<number>('playerPendingTs', Date.now());
      // back 抛错（栈异常）必须把令牌撤掉，否则就成了上面说的残留键
      try {
        router.back();
      } catch (e) {
        AppStorage.delete('playerPendingChapterIndex');
        AppStorage.delete('playerPendingBookUrl');
        AppStorage.delete('playerPendingTarget');
        AppStorage.delete('playerPendingTs');
        ToastHelper.short(`返回失败：${e instanceof Error ? (e as Error).message : `${e}`}`);
      }
      return;
    }
    // 其他入口（书架/搜索）按书籍类型路由，正常 pushUrl。
    const route: string = readerRouteOf(this.bookType);
    router.pushUrl({
      url: route,
      params: { bookUrl: this.bookUrl, chapterIndex: c.index, chapterTitle: c.title }
    }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Stack() {
    Navigation() {
      Column() {
        this.searchBar()

        // 注意：这里**不能**再套一层 Scroll —— LazyForEach 只在可滚动容器自身
        // （List/Grid/Swiper/WaterFlow）里才会按需创建节点，被外层 Scroll 包住时
        // 框架会把所有项一次性建出来（等于退回 ForEach），几千章目录照样卡。
        if (this.chapters.length === 0) {
          Column() {
            HIcon({ name: 'list', iconSize: 24, color: ResourceColorTokens.font_primary(this.colors) })
              .margin({ bottom: 12 })
            Text(this.keyword.trim().length > 0
              ? '没有匹配的章节'
              : '还没有目录\n回到书籍详情刷新一次试试')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurfaceVariant)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ top: 96 })
          .alignItems(HorizontalAlign.Center)
        } else {
          List({ scroller: this.listScroller }) {
            LazyForEach(this.chapterSource, (c: BookChapter) => {
              ListItem() {
                this.chapterRow(c)
              }
            }, (c: BookChapter) => `${c.url}|${c.index}|${this.selectedIndices.indexOf(c.index)}`)
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: HMOS_MARGIN_SIDE + HMOS_GAP_CARD, right: HMOS_MARGIN_SIDE + HMOS_GAP_CARD, top: HMOS_GAP_CARD })
          .borderRadius(HMOS_RADIUS_CARD)
          .backgroundColor(this.colors.surfaceContainerLow)
          .scrollBar(BarState.Auto)
          .margin({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
        }
        Blank().height(HMOS_GAP_SECTION)

        if (this.selecting) {
          this.selectionBar()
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

      // 更多菜单（底部弹出）
      if (this.showMore) {
        Column() {
          Blank()
          this.moreSheet()
        }
        .width('100%')
        .height('100%')
        .backgroundColor(ResourceColorTokens.scrim(this.colors))
        .onClick((): void => {
          this.showMore = false;
        })
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 多选下载操作条 */
  /* ═══════════ 更多菜单（对照上游 TocMenuAction） ═══════════ */

  @Builder
  moreSheet() {
    Column() {
      Divider().color(this.colors.outlineVariant)
      Scroll() {
        Column() {
          this.menuRow('显示字数', this.showWordCount ? '已开启' : '已关闭', (): void => {
            this.showWordCount = !this.showWordCount;
            this.chapterSource.reload();
            this.showMore = false;
          })
          this.menuRow('正序 / 倒序', this.reversed ? '当前倒序' : '当前正序', (): void => {
            this.reversed = !this.reversed;
            this.syncVisible();
            this.showMore = false;
          })
          this.menuRow('定位当前阅读', this.currentIndex >= 0 ? `第 ${this.currentIndex + 1} 章` : '无进度',
            (): void => {
              this.showMore = false;
              this.locateCurrent();
            })
          this.menuRow('更新目录', '', (): void => {
            this.showMore = false;
            this.isLoading = true;
            this.load().then((): void => {
              ToastHelper.short('目录已更新');
            }).catch((e: Error) => {
              ToastHelper.short(`更新失败：${e.message}`);
            });
          })
          this.menuRow('替换规则', '', (): void => {
            this.showMore = false;
            router.pushUrl({ url: 'pages/ReplaceRulePage' });
          })
          this.menuRow('书签管理', '', (): void => {
            this.showMore = false;
            router.pushUrl({
              url: 'pages/BookmarkPage',
              params: { bookName: this.bookName, bookUrl: this.bookUrl }
            });
          })
          this.menuRow('关闭', '', (): void => {
            this.showMore = false;
          })
        }
        .width('100%')
        .padding({ bottom: 12 })
      }
      .constraintSize({ maxHeight: 420 })
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .backgroundColor(this.colors.surfaceContainerHigh)
    .borderRadius({ topLeft: HMOS_RADIUS_CARD, topRight: HMOS_RADIUS_CARD })
  }

  @Builder
  menuRow(label: string, trailing: string, action: () => void) {
    Row() {
      Text(label)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .layoutWeight(1)
      if (trailing.length > 0) {
        Text(trailing)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ right: 4 })
      }
    }
    .width('100%')
    .height(HMOS_TOUCH_TARGET_MIN + 8)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .onClick(action).hoverEffect(HoverEffect.Highlight)
  }

  /** 滚到当前阅读章节（上游 locate_current_reading） */
  private locateCurrent(): void {
    if (this.currentIndex < 0) {
      ToastHelper.short('还没有阅读进度');
      return;
    }
    const vis: BookChapter[] = this.visible();
    for (let i = 0; i < vis.length; i++) {
      if (vis[i].index === this.currentIndex) {
        if (this.listScroller !== null) {
          this.listScroller.scrollToIndex(i);
        }
        return;
      }
    }
  }

  @Builder
  selectionBar() {
    Column() {
      Divider().color(this.colors.outlineVariant)
      if (this.downloadTip.length > 0) {
        Text(this.downloadTip)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 6 })
      }
      Row() {
        Text('取消')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(HMOS_TOUCH_TARGET_MIN)
          .onClick((): void => {
            this.selecting = false;
            this.selectedIndices = [];
            this.chapterSource.reload();
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('反选')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(HMOS_TOUCH_TARGET_MIN)
          .onClick((): void => {
            this.invertSelection();
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('选到末尾')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(HMOS_TOUCH_TARGET_MIN)
          .onClick((): void => {
            this.selectToEnd();
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('全选未缓存')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(HMOS_TOUCH_TARGET_MIN)
          .onClick((): void => {
            const picked: number[] = [];
            for (let i = 0; i < this.chapters.length; i++) {
              const c: BookChapter = this.chapters[i];
              if (c.url.length === 0 || c.isVolume || this.isCached(c.index)) {
                continue;
              }
              picked.push(c.index);
            }
            this.selectedIndices = picked;
            ToastHelper.short(`已选 ${picked.length} 章未缓存`);
          })
          .hoverEffect(HoverEffect.Highlight)
        Text(this.downloading
          ? '下载中…'
          : `下载选中 ${this.selectedIndices.length}`)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.selectedIndices.length > 0
            ? this.colors.onPrimary
            : Md3ColorScheme.withAlpha(this.colors.onPrimary, 0.4))
          .layoutWeight(1.4)
          .textAlign(TextAlign.Center)
          .height(HMOS_TOUCH_TARGET_MIN)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(this.selectedIndices.length > 0
            ? this.colors.primary : this.colors.surfaceContainerHigh)
          .margin({ left: 6, right: 6 })
          .onClick((): void => {
            if (this.selectedIndices.length > 0 && !this.downloading) {
              this.downloadSelected();
            }
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 8, bottom: 8 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .backgroundColor(this.colors.surface)
  }

  /** 标题栏（含副标题，原自绘顶栏的 Column） */
  @Builder
  navTitle() {
    Column() {
      Text('目录')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .width('100%')
      if (this.bookName.length > 0 || this.chapterCount > 0) {
        Text(this.chapterCount > 0
          ? `${this.bookName} · ${this.chapterCount} 章${this.volumeCount > 0 ? ` / ${this.volumeCount} 卷` : ''}`
          : this.bookName)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Text(this.reversed ? '倒序' : '正序')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .height(30)
        .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .padding({ left: 10, right: 10 })
        .borderRadius(HMOS_RADIUS_FULL)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
        .margin({ right: 6 })
        .onClick((): void => {
          this.reversed = !this.reversed;
          this.syncVisible();
        })
        .hoverEffect(HoverEffect.Highlight)
      Stack() {
        HIcon({ name: 'more', iconSize: 20, color: this.colors.onSurfaceVariant })
      }
      .width(CIRCLE_BTN_SIZE)
      .height(CIRCLE_BTN_SIZE)
      .borderRadius(CIRCLE_BTN_SIZE / 2)
      .accessibilityDescription('更多')
      .onClick((): void => {
        this.showMore = true;
      })
      .hoverEffect(HoverEffect.Highlight)
      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('刷新')
        .onClick((): void => {
          this.load().catch((e: Error) => {
            ToastHelper.short(`刷新失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.keyword, placeholder: '搜索章节标题' })
        .layoutWeight(1)
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .onChange((v: string): void => {
          this.keyword = v;
          this.load().catch(() => {});
        })
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
  }

  @Builder
  chapterRow(c: BookChapter) {
    Column() {
      Row() {
        // 缩进反映 tocLevel
        if (c.tocLevel > 0) {
          Blank().width(c.tocLevel * 12)
        }
        Text(c.title.length > 0 ? c.title : '(无标题)')
          .fontSize(c.isVolume ? HMOS_FONT_BODY_L : HMOS_FONT_BODY_M)
          .fontWeight(c.isVolume ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(c.index === this.currentIndex
            ? this.colors.primary
            : (c.isVolume ? this.colors.onSurface : this.colors.onSurfaceVariant))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        // 显示字数（上游 show_word_count）：有 wordCount 才显示，避免空标签
        if (this.showWordCount && c.wordCount.length > 0) {
          Text(c.wordCount)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .margin({ left: 6 })
        }
        if (c.index === this.currentIndex) {
          Text('在读')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.primary)
            .height(20)
            .padding({ left: 6, right: 6 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
            .margin({ left: 6 })
        }
        if (c.isVip || c.isPay) {
          Text(c.isPay ? '已购' : (this.isPayable(c) ? '购买' : 'VIP'))
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.isPayable(c) ? this.colors.primary : this.colors.tertiary)
            .height(20)
            .responseRegion({ x: 0, y: -12, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 6, right: 6 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(
              this.isPayable(c) ? this.colors.primary : this.colors.tertiary, 0.12))
            .margin({ left: 6 })
            .onClick(() => {
              this.onPayTap(c);
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        this.rowBadge(c)
      }
      .width('100%')
      .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    // 第二层④：目录章节行按压反馈。行卡片用 0.98 轻缩放，与搜索/书架同一手感。
    // 多选态下保留点击反馈（toggleSelect），不与长按多选手势冲突。
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .onClick((): void => {
      if (this.selecting) {
        if (!c.isVolume && c.url.length > 0) {
          this.toggleSelect(c.index);
        }
        return;
      }
      this.openChapter(c);
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(
      LongPressGesture({ repeat: false, duration: 500 }).onAction((): void => {
        // 长按进多选（卷名/无地址章不参与）
        if (!this.selecting && !c.isVolume && c.url.length > 0) {
          this.selecting = true;
          this.selectedIndices = [c.index];
        }
      })
    )
  }

  /** 章节行右侧的缓存/勾选角标 */
  @Builder
  rowBadge(c: BookChapter) {
    if (this.selecting) {
      Stack() {
        if (this.selectedIndices.indexOf(c.index) >= 0) {
          HIcon({ name: 'checkmark', iconSize: 14, color: this.colors.onPrimary })
        }
      }
        .width(20)
        .height(20)
        .borderRadius(HMOS_RADIUS_SMALL)
        .borderWidth(this.selectedIndices.indexOf(c.index) >= 0 ? 0 : 1)
        .borderColor(this.colors.outline)
        .backgroundColor(this.selectedIndices.indexOf(c.index) >= 0
          ? this.colors.primary : Color.Transparent)
        .margin({ left: 6 })
    } else {
      if (this.isCached(c.index)) {
        Text('已缓存')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .height(20)
          .padding({ left: 6, right: 6 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .margin({ left: 6 })
      }
      if (this.hasAudio(c.index)) {
        Text('音频')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .height(20)
          .padding({ left: 6, right: 6 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .margin({ left: 6 })
      }
    }
  }
}
