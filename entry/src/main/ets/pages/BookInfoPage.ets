/**
 * 书籍详情页 —— 只做属性绑定与事件转发
 *
 * 迁移自 legado: ui/book/info/BookInfoScreen.kt（108 KB）
 *
 * 结构对应关系：
 *   · 背景：封面放大铺底 + 高斯模糊 + surface 渐变遮罩（legado: BookInfoBackdropStyle）
 *   · 头部：大封面 + 书名 / 作者 / 分类·字数·来源 / 最新章节
 *   · 按钮组：加入书架 / 开始阅读 / 换源（legado: BookInfoScreen 的底部按钮行）
 *   · 简介：折叠 4 行 + 「展开/收起」（阈值在 VM 的 INTRO_EXPAND_THRESHOLD）
 *   · 目录预览：最近 N 章（N = ViewModel.TOC_PREVIEW_COUNT，切窗算法在 VM）
 *   · 换源弹层：ui/BottomSheet 承载候选列表（评分/章节数/耗时都由 VM 算好）
 *
 * ⚠️ 本文件里**没有任何会算错的逻辑**：匹配度评分、候选排序、目录切窗、简介折叠判定、
 * 封面缓存路径、SearchBook 转换全在 viewmodel/BookInfoViewModel.ets（普通 class，
 * 可被 .compiler 真检查 + Node 断言）。原因见 docs/UI-layer-verification-limits.md：
 * 检查器会清空 build() 体，build() 内零类型检查。这里留下的非 build 方法只有
 * 「取色 token」「路由参数解析」「事件转发」三类。
 *
 * 组件层声明说明（.compiler/types 只覆盖 @ohos.* / @kit.* 模块层，没有 ArkUI 组件层全局类型）：
 *   · 换源弹窗用已有组件 BottomSheet（不用 CustomDialogController / bindSheet）
 *   · 颜色一律取 AppStorage 里的主题色板（P4 主题服务写入），页面里不硬编码色值
 */
import { TYPO_TITLE_S, TYPO_BODY_L, TYPO_BODY, TYPO_CAPTION } from '../theme/Typography';
import { HIcon } from '../ui/HarmonyIcon';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { AppPrefs } from '../utils/AppPrefs';
import { pasteboard } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { BookInfoViewModel, SourceCandidate, TocPreviewItem, TOC_PREVIEW_COUNT,
  ReadSessionMigrator } from '../viewmodel/BookInfoViewModel';
import { RelatedBooksModule } from '../viewmodel/RelatedBooks';
import { SearchBook } from '../core/SearchBook';
import { router } from '@kit.ArkUI';
import { BookRepository } from '../data/repository/BookRepository';
import { ChapterRepository } from '../data/repository/ChapterRepository';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { ReadRecordRepository } from '../data/repository/ReadRecordRepository';
import { FileUtils } from '../utils/FileUtils';
import {
  Md3ColorScheme,
  MD3_ELEVATION_LEVEL1,
  MD3_RADIUS_EXTRA_LARGE,
  MD3_RADIUS_LARGE,
  MD3_RADIUS_MEDIUM,
  MD3_TOUCH_TARGET_MIN,
  ThemeTokens,
} from '../theme/ThemeTokens';
import { LoadingState, LoadingView } from '../ui/LoadingView';
import { BottomSheet } from '../ui/BottomSheet';
import { ToastHelper } from '../ui/ToastHelper';
import { sharedDownloader, ChapterRef } from '../viewmodel/DownloadViewModel';
import { HiddenWebViewHost } from '../components/HiddenWebViewHost';
import { readerRouteOf } from '../utils/ReaderRoute';
import {
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_BODY_L, HMOS_FONT_SUBTITLE_L,
  HMOS_RADIUS_CARD, HMOS_RADIUS_SMALL, HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG, HMOS_RADIUS_SHEET
} from '../theme/HmosTokens';

/** 全局色板缓存键（P4 主题切换写这里） */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/* ── 尺寸（vp） ── */
/** 背景封面高度 */
const BACKDROP_HEIGHT: number = 280;
/** 背景模糊半径 */
const BACKDROP_BLUR: number = 40;
/** 背景封面不透明度（模糊后再压一层，避免抢前景文字） */
const BACKDROP_IMAGE_OPACITY: number = 0.55;
/** 大封面尺寸与圆角 */
const COVER_WIDTH: number = 104;
const COVER_HEIGHT: number = 144;
const COVER_RADIUS: number = MD3_RADIUS_MEDIUM;
/** 页面边距 */
const PAGE_PADDING: number = 16;
/**
 * 忽略「自己写库触发的 dcb:books」的时间窗（毫秒）。
 * 换封面本身要下载 + 落库，给足窗口，避免广播晚到又被当外部变更。
 */
const SELF_WRITE_IGNORE_MS: number = 3000;
const SECTION_GAP: number = 16;
const ROW_GAP: number = 12;
/** 顶栏高度 */
const TOP_BAR_HEIGHT: number = 56;
/** 顶栏文字按钮：字号比小字大一档（去掉「资料/旁白」后横向有余量，太小的字反而难点） */
const TOP_ACTION_FONT_SIZE: number = TYPO_BODY;
/** 顶栏按钮命中区高度（M3 最小触控 44） */
const TOP_ACTION_HEIGHT: number = MD3_TOUCH_TARGET_MIN;
/** 顶栏文字按钮左右内边距 */
const TOP_ACTION_PADDING_H: number = 8;
/** 顶栏图标按钮的视觉尺寸（与文字按钮的字重/字高协调） */
const TOP_ICON_SIZE: number = 22;
/** 主按钮高度*/
const ACTION_BUTTON_HEIGHT: number = 44;
/** 简介折叠区最小高度（保证按钮位置稳定） */
const INTRO_MIN_HEIGHT: number = 64;
/** 轮播/列表行高 */
const CHAPTER_ROW_HEIGHT: number = 44;
const CANDIDATE_ROW_HEIGHT: number = 64;
/** 更多菜单弹层高度（资料/旁白移进来后多两行，抬高一点少滚动） */
const MORE_SHEET_HEIGHT: number = 520;
/** 书架冲突（共存/迁移）弹层高度 */
const CONFLICT_SHEET_HEIGHT: number = 420;

/** 换源弹层高度 */
const SOURCE_SHEET_HEIGHT: number = 460;
/** 封面占位字字号（fp） */
const COVER_INITIAL_FONT_SIZE: number = 34;

/* ── 字号（fp） ── */
const TITLE_FONT_SIZE: number = TYPO_TITLE_S;
const AUTHOR_FONT_SIZE: number = TYPO_BODY;
const META_FONT_SIZE: number = TYPO_CAPTION;
const SECTION_TITLE_FONT_SIZE: number = TYPO_BODY_L;
const BODY_FONT_SIZE: number = TYPO_BODY;
const ACTION_FONT_SIZE: number = TYPO_BODY_L;
const SMALL_FONT_SIZE: number = TYPO_CAPTION;

/* ── 不透明度 ── */
const SECONDARY_TEXT_OPACITY: number = 0.62;
const TERTIARY_TEXT_OPACITY: number = 0.45;
const DISABLED_OPACITY: number = 0.38;
const SCRIM_OPACITY: number = 0.32;

/** 未显式传入色板时的兜底：优先 AppStorage 全局色板，否则 MD3 亮色基准 */
function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 取仓储：DB 未初始化时返回 null（由 VM 的报错态兜底），不把异常抛到 UI 线程 */
function tryBookRepo(): BookRepository | null {
  try {
    return BookRepository.fromProvider();
  } catch (raw) {
    console.warn('[BookInfoPage] BookRepository 不可用: ' + describe(raw));
    return null;
  }
}

function tryChapterRepo(): ChapterRepository | null {
  try {
    return ChapterRepository.fromProvider();
  } catch (raw) {
    console.warn('[BookInfoPage] ChapterRepository 不可用: ' + describe(raw));
    return null;
  }
}

function trySourceRepo(): BookSourceRepository | null {
  try {
    return BookSourceRepository.fromProvider();
  } catch (raw) {
    console.warn('[BookInfoPage] BookSourceRepository 不可用: ' + describe(raw));
    return null;
  }
}

/**
 * 换源后把阅读会话改挂到新副本（库没就绪时返回 null，VM 会跳过这一步）。
 * 放成回调而不是让 VM 直接 new：VM 因此不依赖 relationalStore，Node 断言照跑。
 */
function trySessionMigrator(): ReadSessionMigrator | null {
  try {
    const repo: ReadRecordRepository = ReadRecordRepository.fromProvider();
    return (oldBookUrl: string, newBookUrl: string, newBookName: string,
      newBookAuthor: string): Promise<void> => {
      return repo.reassignSessionOwnership(oldBookUrl, newBookUrl, newBookName, newBookAuthor);
    };
  } catch (raw) {
    console.warn('[BookInfoPage] ReadRecordRepository 不可用: ' + describe(raw));
    return null;
  }
}

/** 错误原因文本（页面只用于 toast/日志，不算业务逻辑） */
function describe(raw: ESObject): string {
  const err = raw as Error;
  if (err !== null && err !== undefined && err.message !== undefined && err.message.length > 0) {
    return err.message;
  }
  return `${raw}`;
}

/** 路由参数里的字符串字段 */
function paramText(params: Record<string, ESObject>, key: string): string {
  const value: ESObject | undefined = params[key];
  if (typeof value === 'string') {
    return value as string;
  }
  return '';
}

@Entry
@Component
export struct BookInfoPage {
  /** 书地址。@Entry 根组件没有父级，@Prop 恒为 '' 且触发编译 WARN；
   * 改为普通字段，统一由 router.getParams() 提供（P1） */
  private bookUrl: string = '';

  /** 全部派生状态（扁平字段，见 ViewModel 文件头） */
  @State private vm: BookInfoViewModel =
    new BookInfoViewModel(tryBookRepo(), tryChapterRepo(), trySourceRepo());
  /** 主题色板（P4 主题服务写入 AppStorage） */
  @StorageLink('appColorScheme') private colors: Md3ColorScheme = resolveColors();
  /** 更多菜单弹层（对照上游 BookInfoMenuAction） */
  @State private showMoreMenu: boolean = false;
  /** 是否显示简介（对照上游 setting.other.showBookIntro） */
  @State private showIntro: boolean = true;

  /** 换源弹层是否展开 */
  @State private showSourceSheet: boolean = false;
  /** 加入书架命中「同作品不同源」时的共存/迁移面板 */
  @State private showConflictSheet: boolean = false;
  /** 候选补详情是否已经触发过（只在第一次打开弹层时补，避免反复爬站点） */
  @State private enriched: boolean = false;

  /* ═══════════ 生命周期 ═══════════ */

  /** 首次显示紧随 aboutToAppear（它内部还有 100ms 延迟 boot），跳过一次 */
  private firstShowHandled: boolean = false;

  /**
   * 从子页返回时重拉详情。
   *
   * 典型场景：进「编辑书籍信息」改完书名/作者/分组/封面返回，
   * 本页仍是打开时那份数据 —— 之前没有这个钩子，只能退出去重进。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.reload();
  }

  /**
   * 书籍域数据变更（由 BookRepository 的结构性写入广播）。
   * 详情页只有一本书，直接重拉；比依赖导航更及时。
   */
  @StorageLink('dcb:books') @Watch('onBooksChanged') private booksVer: number = 0;

  private onBooksChanged(): void {
    // 本页自己刚把封面写进库（换封面 / 补封面）：这条信号是自己发的，忽略。
    // 否则 reload → loadDetail → 补封面 → updateBook → 再广播，顶栏卡在「刷新中」。
    if (Date.now() - this.vm.lastSelfCoverWriteAt < SELF_WRITE_IGNORE_MS) {
      return;
    }
    this.reload();
  }

  aboutToAppear(): void {
    // 换源后阅读时长要跟着新副本走（DB 未就绪时注入 null，VM 自动跳过）
    this.vm.setSessionMigrator(trySessionMigrator());
    AppPrefs.getNumber(getContext(this), 'setting.other.showBookIntro.b', 1)
      .then((v: number): void => {
        this.showIntro = v !== 0;
      }).catch((raw: ESObject): void => {
        console.error('[BookInfoPage] 简介开关读取失败: ' + `${raw}`);
      });
    // 与 ReaderPage 同因：aboutToAppear 里同步调 async boot() 会让真机 UI 线程
    // 在首帧渲染前卡死（目录/详情永远加载不出来）。延迟到首帧之后执行。
    setTimeout((): void => { this.boot(); }, 100);
  }

  /* ═══════════ 非 build 逻辑（只做参数解析与事件转发） ═══════════ */

  /** 打开详情：优先 @Prop，其次路由参数 */
  private boot(): void {
    this.bootstrapSandboxDirs();
    const url: string = this.resolveBookUrl();
    if (url.length === 0) {
      ToastHelper.long('缺少书籍地址');
      return;
    }
    const task: Promise<boolean> = this.vm.openBook(url);
    task.then((opened: boolean): void => {
      if (!opened) {
        this.openFromRouteCandidate(url);
        return;
      }
      // 搜索结果的详情地址可能撞上书架里另一来源的书：此时按搜索结果的来源打开，
      // 不能把用户带进书架里那本书（书名/作者/目录都会错）。
      if (this.shouldOpenAsSearchCandidate()) {
        this.openFromRouteCandidate(url);
        return;
      }
      this.seedRouteSources();
      this.afterLoaded();
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /**
   * 从书源搜索点进详情时，是否需要改走「搜索候选」而不是书架实体。
   * 判据只有一条：路由带来的来源与刚读到的书架书来源不一致。
   */
  private shouldOpenAsSearchCandidate(): boolean {
    return BookInfoViewModel.shouldPreferSearchCandidate(
      this.vm.origin, this.routeParam('origin'), this.routeParam('fromSearch'));
  }

  /** 书架里没有这本书时，尝试用路由参数当「未上架的搜索结果」打开 */
  private openFromRouteCandidate(url: string): void {
    const origin: string = this.routeParam('origin');
    if (origin.length === 0) {
      ToastHelper.long(this.vm.loadError.length > 0 ? this.vm.loadError : '这本书不在书架里');
      return;
    }
    const candidate: SourceCandidate = new SourceCandidate();
    candidate.bookUrl = url;
    candidate.sourceUrl = origin;
    candidate.sourceName = this.routeParam('originName');
    candidate.name = this.routeParam('name');
    candidate.author = this.routeParam('author');
    // 搜索结果自带的封面（书源返回 / 豆瓣兜底）带过来，避免加入书架后封面丢失
    candidate.coverUrl = this.routeParam('coverUrl');
    const task: Promise<boolean> = this.vm.openCandidate(candidate);
    task.then((): void => {
      // 搜索结果里命中的其它源一起带进换源弹层（不用再搜一遍）
      this.seedRouteSources();
      this.afterLoaded();
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /**
   * 详情就绪后的收尾：异步下封面 + 提示。
   * @param withDouban 是否顺带查豆瓣资料。刷新（reload）时传 false：
   *        改由 refreshCoverFromNetwork 只补封面，避免一次刷新发两次豆瓣请求。
   */
  private afterLoaded(withDouban: boolean = true): void {
    const notice: string = this.vm.takeNotice();
    if (notice.length > 0) {
      ToastHelper.short(notice);
    }
    const coverTask: Promise<string> = this.vm.downloadCover();
    coverTask.then((): void => {
      this.flushNotice();
    }).catch((raw: ESObject): void => {
      console.warn('[BookInfoPage] 封面缓存失败: ' + describe(raw));
    });
    // 关联书籍是可选内容：单独拉，失败不影响详情页
    this.vm.loadRelatedBooks().catch((raw: ESObject): void => {
      console.warn('[BookInfoPage] 关联书籍加载失败: ' + describe(raw));
    });
    // 豆瓣资料是可选内容：按书名查，失败不影响详情页。
    // 刷新时跳过（withDouban=false），由 reload 里的 refreshCoverFromNetwork 只补封面。
    if (withDouban) {
      this.vm.loadDoubanMeta().catch((raw: ESObject): void => {
        console.warn('[BookInfoPage] 豆瓣资料加载失败: ' + describe(raw));
      });
    }
  }

  /** 提示队列：把 VM 攒下的一次性提示弹出来 */
  private flushNotice(): void {
    const notice: string = this.vm.takeNotice();
    if (notice.length > 0) {
      ToastHelper.short(notice);
    }
  }

  private reportError(raw: ESObject): void {
    const reason: string = describe(raw);
    console.warn('[BookInfoPage] ' + reason);
    ToastHelper.long('操作失败：' + reason);
  }

  /** 书地址来源：预留字段优先，其次路由参数 */
  private resolveBookUrl(): string {
    if (this.bookUrl.length > 0) {
      return this.bookUrl;
    }
    return this.routeParam('bookUrl');
  }

  /**
   * 沙箱目录兜底注入（幂等）。
   * FileUtils 的目录本应由 EntryAbility 启动时 initWithContext 注入；这里做一次兜底，
   * 否则封面缓存会因为 cacheDir 为空而静默跳过（封面仍能直连远程地址显示）。
   */
  private bootstrapSandboxDirs(): void {
    if (FileUtils.isInited()) {
      return;
    }
    try {
      const ctx = getContext(this) as common.Context;
      FileUtils.initWithContext(ctx);
    } catch (raw) {
      console.warn('[BookInfoPage] 沙箱目录注入失败: ' + describe(raw));
    }
  }

  /** 读一个路由参数字符串 */
  private routeParam(key: string): string {
    const params = router.getParams();
    if (params === undefined || params === null) {
      return '';
    }
    const record = params as Record<string, ESObject>;
    return paramText(record, key);
  }

  /* ── 事件转发 ── */

  /** 复制下载地址 */
  private copyDownloadUrl(url: string): void {
    const data: pasteboard.PasteData =
      pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, url);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      ToastHelper.short('已复制下载地址');
    }).catch((raw: ESObject): void => {
      ToastHelper.short('复制失败：' + describe(raw));
    });
  }

  /** 打开关联书籍的详情 */
  private openRelatedBook(book: SearchBook): void {
    const params: Record<string, ESObject> = {
      'bookUrl': book.bookUrl,
      'origin': book.origin,
      'name': book.name,
      'author': book.author
    };
    const options: router.RouterOptions = { url: 'pages/BookInfoPage', params: params };
    router.pushUrl(options).catch((raw: ESObject): void => {
      ToastHelper.short(`暂时打不开：${book.name}`);
    });
  }

  /** 重新拉详情（顶栏刷新 / 错误态重试） */
  private reload(): void {
    const task: Promise<boolean> = this.vm.loadDetail(true);
    task.then((): void => {
      this.afterLoaded(false);
      // 刷新时封面为空 / 是自动生成的占位图 → 从网络补一张（失败静默，不阻塞刷新）
      this.vm.refreshCoverFromNetwork().catch((raw: ESObject): void => {
        console.warn('[BookInfoPage] 刷新补封面失败: ' + describe(raw));
      });
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 加入书架（命中同作品不同源时改为弹「共存 / 迁移」面板） */
  private addToShelf(): void {
    const task: Promise<boolean> = this.vm.addToShelf();
    task.then((ok: boolean): void => {
      if (this.vm.shelfConflict !== null) {
        this.showConflictSheet = true;
        return;
      }
      this.flushNotice();
      if (!ok && this.vm.loadError.length > 0) {
        ToastHelper.long(this.vm.loadError);
      }
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 冲突面板：共存（两本都留） */
  private chooseCoexist(): void {
    const task: Promise<boolean> = this.vm.coexistWithShelf();
    task.then((ok: boolean): void => {
      this.showConflictSheet = false;
      this.flushNotice();
      if (!ok && this.vm.loadError.length > 0) {
        ToastHelper.long(this.vm.loadError);
      }
    }).catch((raw: ESObject): void => {
      this.showConflictSheet = false;
      this.reportError(raw);
    });
  }

  /** 冲突面板：迁移（用当前源替换书架里那本） */
  private chooseMigrate(): void {
    const task: Promise<boolean> = this.vm.migrateIntoShelf();
    task.then((ok: boolean): void => {
      this.showConflictSheet = false;
      this.flushNotice();
      if (!ok && this.vm.loadError.length > 0) {
        ToastHelper.long(this.vm.loadError);
      }
    }).catch((raw: ESObject): void => {
      this.showConflictSheet = false;
      this.reportError(raw);
    });
  }

  /** 开始阅读：目录已就绪就直接进阅读页 */
  private async startReading(): Promise<void> {
    if (!this.vm.canRead()) {
      ToastHelper.short('还没有目录，先刷新试试');
      return;
    }
    // 搜索结果里的书还没上架，阅读页只认 books 表，不先落库会报「书不存在」。
    const ready: boolean = await this.vm.ensureShelfForReading();
    if (!ready) {
      ToastHelper.short(this.vm.loadError.length > 0 ? this.vm.loadError : '暂时无法阅读');
      return;
    }
    // 按类型分发：漫画 → 漫画阅读器、视频 → 播放器、音频 → 音频播放页、其余 → 文字阅读器
    const route: string = readerRouteOf(this.vm.bookTypeBits());
    router.pushUrl({ url: route, params: { bookUrl: this.vm.bookUrl } });
  }

  /**
   * 发起缓存下载（缓存整本 / 缓存未读）→ 跳下载管理页看进度。
   * 状态共享：sharedDownloader() 单例，下载页监控的就是同一份 BookDownloader。
   */
  private startDownload(mode: string): void {
    if (!this.vm.hasChapterRepository()) {
      ToastHelper.short('数据还没就绪，稍后再试');
      return;
    }
    const task: Promise<ChapterRef[]> = this.vm.collectChaptersForDownload(mode);
    task.then((chapters: ChapterRef[]): void => {
      if (chapters.length === 0) {
        ToastHelper.short('还没有可缓存的章节，先刷新目录');
        return;
      }
      sharedDownloader().start(this.vm.bookUrl, chapters);
      ToastHelper.short(`已开始缓存 ${chapters.length} 章`);
      router.pushUrl({ url: 'pages/DownloadPage' });
    }).catch((raw: ESObject): void => {
      ToastHelper.short('发起缓存失败：' + String(raw));
    });
  }

  /** 点目录预览里的一章 → 进阅读页（阅读页按自己的进度定位） */
  private async openChapter(item: TocPreviewItem): Promise<void> {
    if (this.vm.bookUrl.length === 0) {
      return;
    }
    const ready: boolean = await this.vm.ensureShelfForReading();
    if (!ready) {
      ToastHelper.short(this.vm.loadError.length > 0 ? this.vm.loadError : '暂时无法阅读');
      return;
    }
    router.pushUrl({
      url: readerRouteOf(this.vm.bookTypeBits()),
      params: { bookUrl: this.vm.bookUrl, chapterIndex: item.chapterIndex }
    });
  }

  /**
   * 打开换源弹层。
   *
   * **不再自动搜索**：从搜索结果进来的书已经知道哪些源有这本书（见 seedRouteSources），
   * 弹层先把它们列出来让用户直接切；真没有可用的源时，用户点「搜索其他书源」再搜。
   * 以前每次打开都跑一遍全网搜索，慢、费流量，而且还把搜索结果里已有的源白扔了。
   */
  private openSourceSheet(): void {
    if (!this.vm.canChangeSource()) {
      ToastHelper.short('本地书不需要换源');
      return;
    }
    this.showSourceSheet = true;
    if (this.vm.candidates.length > 0) {
      this.enrichOnce();
    }
  }

  /** 把路由参数里「本次搜索命中的来源」预填进候选（同一本书只填一次） */
  private seedRouteSources(): void {
    const raw: string = this.routeParam('sources');
    if (raw.length === 0) {
      return;
    }
    const items: SourceCandidate[] = BookInfoViewModel.parsePreloadedSources(raw);
    if (items.length === 0) {
      return;
    }
    this.vm.seedCandidates(items);
  }

  /** 候选补目录条数（只在第一次需要展示时补，避免反复爬站点） */
  private enrichOnce(): void {
    if (this.enriched || this.vm.candidates.length === 0) {
      return;
    }
    this.enriched = true;
    const enrichTask: Promise<number> = this.vm.enrichCandidates();
    enrichTask.then((): void => {
      this.flushNotice();
    }).catch((raw: ESObject): void => {
      console.warn('[BookInfoPage] 候选补详情失败: ' + describe(raw));
    });
  }

  /** 触发换源搜索（用户点「搜索」/「重新搜索」才走这里） */
  private searchSources(): void {
    this.enriched = false;
    const task: Promise<number> = this.vm.searchChangeSources();
    task.then((count: number): void => {
      if (count === 0) {
        ToastHelper.short(this.vm.searchProgressText.length > 0 ? this.vm.searchProgressText : '没有找到同名书籍');
        return;
      }
      this.enrichOnce();
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 选中一个候选换源 */
  private applyCandidate(index: number): void {
    this.showSourceSheet = false;
    // 换源期间不需要后台还在跑搜索（结果会盖掉新状态）
    this.vm.cancelSearchSources();
    const task: Promise<boolean> = this.vm.applySourceCandidate(index);
    task.then((ok: boolean): void => {
      this.flushNotice();
      if (!ok && this.vm.loadError.length > 0) {
        ToastHelper.long(this.vm.loadError);
        return;
      }
      const coverTask: Promise<string> = this.vm.downloadCover(true);
      coverTask.then((): void => {
        this.flushNotice();
      }).catch((raw: ESObject): void => {
        console.warn('[BookInfoPage] 换源后封面缓存失败: ' + describe(raw));
      });
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /* ── 取色（全部走 token） ── */

  private backdropMaskStart(): number {
    return Md3ColorScheme.withAlpha(this.colors.surface, 0);
  }

  private backdropMaskEnd(): number {
    return this.colors.surface;
  }

  private coverPlaceholderColor(): number {
    return this.colors.secondaryContainer;
  }

  private cardColor(): number {
    return this.colors.surfaceContainerLow;
  }

  private secondaryColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, SECONDARY_TEXT_OPACITY);
  }

  private tertiaryColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, TERTIARY_TEXT_OPACITY);
  }

  private dividerColor(): number {
    return this.colors.outlineVariant;
  }

  private buttonPrimaryBg(): number {
    return this.colors.primary;
  }

  private buttonPrimaryText(): number {
    return this.colors.onPrimary;
  }

  private buttonTonalBg(): number {
    return this.colors.secondaryContainer;
  }

  private buttonTonalText(): number {
    return this.colors.onSecondaryContainer;
  }

  /* ── 页面状态判定（只读 VM 字段，不做计算） ── */

  private showLoading(): boolean {
    return this.vm.isLoadingInfo && !this.vm.loadedOnce;
  }

  private showError(): boolean {
    return !this.vm.isLoadingInfo && this.vm.loadedOnce === false && this.vm.loadError.length > 0;
  }

  private coverInitial(): string {
    const name: string = this.vm.name.length > 0 ? this.vm.name : '书';
    return name.substring(0, 1);
  }

  /* ═══════════ UI ═══════════ */

  /**
   * 详情加载失败态。
   *
   * 失败最常见的原因是「这个书源挂了 / 换域名了 / 被墙」，这种情况下「重试」几乎必然
   * 还是同样的错误 —— 用户真正需要的是换一个源。旧实现只给一个「重试」按钮，
   * 用户只能退出去从头搜一遍。所以这里直接摆明原因并给换源入口（本地书退化为只重试）。
   */
  @Builder
  loadFailBlock() {
    Column() {
      Stack() {
        HIcon({ name: 'info', iconSize: 44, color: this.colors.error })
      }
      .width(80)
      .height(80)
      .borderRadius(40)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.12))

      Text('详情加载失败')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.error)
        .margin({ top: 16 })

      Text(this.vm.canChangeSource() ? '当前源不可用，请换源试试' : '当前源不可用，请稍后重试')
        .fontSize(BODY_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
        .margin({ top: 8 })

      if (this.vm.loadError.length > 0) {
        Text(this.vm.loadError)
          .fontSize(SMALL_FONT_SIZE)
          .fontColor(this.tertiaryColor())
          .textAlign(TextAlign.Center)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 280 })
          .margin({ top: 8 })
      }

      Row({ space: 12 }) {
        if (this.vm.canChangeSource()) {
          Text('换源试试')
            .fontSize(ACTION_FONT_SIZE)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.buttonPrimaryText())
            .backgroundColor(this.buttonPrimaryBg())
            .borderRadius(MD3_RADIUS_LARGE)
            .height(MD3_TOUCH_TARGET_MIN)
            .padding({ left: 20, right: 20 })
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.openSourceSheet();
            })
            .hoverEffect(HoverEffect.Highlight)
        }

        Text('重试')
          .fontSize(ACTION_FONT_SIZE)
          .fontColor(this.buttonTonalText())
          .backgroundColor(this.buttonTonalBg())
          .borderRadius(MD3_RADIUS_LARGE)
          .height(MD3_TOUCH_TARGET_MIN)
          .padding({ left: 20, right: 20 })
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.reload();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .margin({ top: 20 })
    }
    .width('100%')
    .padding(PAGE_PADDING)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // ① 背景层：封面铺底 + 模糊 + surface 渐变遮罩（颜色全取 token）
      Column() {
        Image(this.vm.coverDisplayUrl())
          .width('100%')
          .height(BACKDROP_HEIGHT)
          .objectFit(ImageFit.Cover)
          .blur(BACKDROP_BLUR)
          .opacity(BACKDROP_IMAGE_OPACITY)
      }
      .width('100%')
      .height(BACKDROP_HEIGHT)
      .backgroundColor(this.coverPlaceholderColor())

      Column()
        .width('100%')
        .height(BACKDROP_HEIGHT)
        .linearGradient({
          angle: 180,
          colors: [[this.backdropMaskStart(), 0.0], [this.backdropMaskEnd(), 0.72],
            [this.backdropMaskEnd(), 1.0]],
        })

      // ② 前景
      Column() {
        this.topBar()

        if (this.showLoading()) {
          LoadingView({
            state: LoadingState.LOADING,
            message: '正在获取详情…',
            colors: this.colors,
          })
            .layoutWeight(1)
        } else if (this.showError()) {
          // 失败态自己画（要两个按钮：换源 / 重试），LoadingView 只支持一个
          Column() {
            this.loadFailBlock()
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Scroll() {
            Column({ space: SECTION_GAP }) {
              this.headerBlock()
              this.sourceRow()
              this.actionRow()
              this.cacheActionRow()
              if (this.showIntro) {
                this.introBlock()
              }
              if (this.vm.doubanMeta !== null) {
                this.doubanBlock()
              }
              this.tocPreviewBlock()
              if (this.vm.downloadUrlList().length > 0) {
                this.downloadBlock()
              }
              if (this.vm.relatedModules.length > 0) {
                this.relatedBlock()
              }
            }
            .width('100%')
            .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 32 })
            .alignItems(HorizontalAlign.Start)
          }
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .align(Alignment.TopStart)
        }
      }
      .width('100%')
      .height('100%')

      // ③ 换源弹层（用已有 BottomSheet 承载）
      BottomSheet({
        show: this.showSourceSheet,
        title: this.vm.changeSourceTitle(),
        sheetHeight: SOURCE_SHEET_HEIGHT,
        showClose: true,
        // 内容全部来自 contentSlot（源列表），不能让「暂无可选项」和列表并存
        showEmptyHint: false,
        colors: this.colors,
        onClose: () => {
          this.showSourceSheet = false;
          // 收起弹层就停掉正在跑的全网搜索：几千个源逐个跑，不能只靠「停止」按钮
          this.vm.cancelSearchSources();
        },
      }) {
        this.sourceSheetContent()
      }

      // ③-b 更多菜单（对照上游 BookInfoMenuAction）
      BottomSheet({
        show: this.showMoreMenu,
        title: '更多',
        sheetHeight: MORE_SHEET_HEIGHT,
        showClose: true,
        showEmptyHint: false,
        colors: this.colors,
        onClose: () => {
          this.showMoreMenu = false;
        },
      }) {
        this.moreMenuContent()
      }
      // ③-c 书架冲突：共存 / 迁移
      BottomSheet({
        show: this.showConflictSheet,
        title: '书架里已有这本书',
        sheetHeight: CONFLICT_SHEET_HEIGHT,
        showClose: true,
        showEmptyHint: false,
        colors: this.colors,
        onClose: () => {
          this.showConflictSheet = false;
          this.vm.dismissShelfConflict();
        },
      }) {
        this.conflictSheetContent()
      }
      // webView:true 书源规则需要后台 WebView 渲染（Nuxt/Vue SPA 目录）
      HiddenWebViewHost()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
  }

  /**
   * 顶栏文字按钮。
   *
   * 为什么不是「Text + height(44)」：Text 的定高只影响行框，字形按基线排，
   * 视觉中心会比几何中心低 1~2vp —— 与右边纯几何居中的图标按钮并排时
   * 一眼就能看出「没对齐」。这里用 Row 撑命中区、由 Flex 居中文字，
   * 文字与图标就落在同一条中心线上。
   */
  @Builder
  topTextButton(label: string, enabled: boolean, action: () => void) {
    Row() {
      Text(label)
        .fontSize(TOP_ACTION_FONT_SIZE)
        .fontColor(enabled ? this.colors.primary : this.tertiaryColor())
        .maxLines(1)
    }
    .height(TOP_ACTION_HEIGHT)
    .padding({ left: TOP_ACTION_PADDING_H, right: TOP_ACTION_PADDING_H })
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .onClick(action)
    .hoverEffect(HoverEffect.Highlight)
  }

  /** 顶栏：返回 + 书名 + 目录/编辑/搜索/刷新 + 更多 */
  @Builder
  topBar() {
    Row() {
      HIcon({ name: 'back', iconSize: 22, color: this.colors.onSurface })
        .width(MD3_TOUCH_TARGET_MIN)
        .height(MD3_TOUCH_TARGET_MIN)
        .accessibilityDescription('返回')
        .onClick(() => {
          router.back();
        })
        .hoverEffect(HoverEffect.Highlight)

      // 标题放书名：当前书源改由头部「书源」一行常驻显示（见 sourceRow）
      Text(this.vm.name.length > 0 ? this.vm.name : '书籍详情')
        .fontSize(AUTHOR_FONT_SIZE)
        .fontColor(this.secondaryColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      this.topTextButton('目录', true, (): void => {
        router.pushUrl({
          url: 'pages/TocPage',
          params: { bookUrl: this.vm.bookUrl, bookName: this.vm.name,
            chapterIndex: this.vm.durChapterIndex }
        });
      })

      this.topTextButton('编辑', true, (): void => {
        router.pushUrl({
          url: 'pages/BookInfoEditPage',
          params: { bookUrl: this.vm.bookUrl }
        });
      })

      this.topTextButton('搜索', true, (): void => {
        router.pushUrl({
          url: 'pages/SearchContentPage',
          params: { bookUrl: this.vm.bookUrl, bookName: this.vm.name }
        });
      })

      this.topTextButton(this.vm.isLoadingInfo ? '刷新中' : '刷新', !this.vm.isLoadingInfo, (): void => {
        if (!this.vm.isLoadingInfo) {
          this.reload();
        }
      })

      HIcon({ name: 'ellipsis_circle', iconSize: TOP_ICON_SIZE, color: this.colors.onSurface })
        .width(MD3_TOUCH_TARGET_MIN)
        .height(MD3_TOUCH_TARGET_MIN)
        .accessibilityDescription('更多')
        .onClick(() => {
          this.showMoreMenu = true;
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .height(TOP_BAR_HEIGHT)
    .padding({ left: 4, right: 8 })
    .alignItems(VerticalAlign.Center)
    // 沉浸光感（HarmonyOS 7）：详情页头部（浮在封面上→ULTRA_THIN）；不支持时上方底色兜底
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.BOOK_DETAIL_HEADER))
  }

  /**
   * 当前书源（常驻一行）。
   *
   * 之前只有顶栏那行小字，且会被截断；换源后用户常常判断不出「现在到底是哪个源」。
   * 这里固定展示来源名。
   * ⚠ 不再挂「换源」按钮：下面按钮组里已有一个，同一屏出现两个一模一样的入口
   * 反而让人犹豫点哪个（真机截图反馈）。换源统一走按钮组。
   */
  @Builder
  sourceRow() {
    Row({ space: 6 }) {
      HIcon({ name: 'swap', iconSize: 14, color: this.tertiaryColor() })
      Text('书源')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.tertiaryColor())
      Text(this.vm.sourceLabel())
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 2, top: 2, bottom: 2 })
    .alignItems(VerticalAlign.Center)
  }

  /** 头部：大封面 + 书名 / 作者 / 分类·字数·来源 / 最新章节 */
  @Builder
  headerBlock() {
    Row({ space: ROW_GAP }) {
      // 封面（无封面时用首字占位，底色取 secondaryContainer）
      Stack({ alignContent: Alignment.Center }) {
        if (this.vm.coverDisplayUrl().length > 0) {
          Image(this.vm.coverDisplayUrl())
            .width(COVER_WIDTH)
            .height(COVER_HEIGHT)
            .objectFit(ImageFit.Cover)
            .borderRadius(COVER_RADIUS)
        } else {
          Text(this.coverInitial())
            .fontSize(COVER_INITIAL_FONT_SIZE)
            .fontColor(this.colors.onSecondaryContainer)
            .width(COVER_WIDTH)
            .height(COVER_HEIGHT)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.coverPlaceholderColor())
            .borderRadius(COVER_RADIUS)
        }
      }
      .width(COVER_WIDTH)
      .height(COVER_HEIGHT)
      .shadow({ radius: MD3_ELEVATION_LEVEL1, color: Md3ColorScheme.withAlpha(this.colors.scrim, SCRIM_OPACITY), offsetY: 2 })
      .borderRadius(COVER_RADIUS)
      // 接住搜索页封面传来的同 id（bookUrl）。放在 Stack 上而不是内部 Image：
      // 搜索候选首帧封面 URL 可能还没异步回填，Stack 里的占位/Image 会切换，
      // 外层 Stack 常驻才能保证转场 id 一直存在。
      .sharedTransition(this.resolveBookUrl(), { type: SharedTransitionEffectType.Static })

      Column({ space: 6 }) {
        Text(this.vm.name.length > 0 ? this.vm.name : '未命名')
          .fontSize(TITLE_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        Text(this.vm.author.length > 0 ? this.vm.author : '佚名')
          .fontSize(AUTHOR_FONT_SIZE)
          .fontColor(this.secondaryColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        Text(this.vm.metaText())
          .fontSize(META_FONT_SIZE)
          .fontColor(this.tertiaryColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        Text(this.vm.latestText())
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        if (this.vm.inBookshelf || this.vm.otherSourceCount() > 0) {
          Row({ space: 6 }) {
            if (this.vm.inBookshelf) {
              Text('已在书架')
                .fontSize(SMALL_FONT_SIZE)
                .fontColor(this.colors.onPrimaryContainer)
                .backgroundColor(this.colors.primaryContainer)
                .borderRadius(MD3_RADIUS_LARGE)
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            }
            if (this.vm.otherSourceCount() > 0) {
              // 搜索结果里同名的其它源：直接写在头部，让用户知道「不止这一个源」
              Text(`可换 ${this.vm.otherSourceCount()} 个源`)
                .fontSize(SMALL_FONT_SIZE)
                .fontColor(this.colors.onSecondaryContainer)
                .backgroundColor(this.colors.secondaryContainer)
                .borderRadius(MD3_RADIUS_LARGE)
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                .onClick(() => {
                  this.openSourceSheet();
                })
            }
          }
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .justifyContent(FlexAlign.Center)
      .height(COVER_HEIGHT)
    }
    .width('100%')
    .padding({ top: 8 })
    .alignItems(VerticalAlign.Center)
  }

  /** 按钮组：加入书架 / 开始阅读 / 换源（颜色全取 token） */
  @Builder
  actionRow() {
    Row({ space: 8 }) {
      Text(this.vm.shelfButtonText())
        .fontSize(ACTION_FONT_SIZE)
        .fontColor(this.vm.inBookshelf ? this.secondaryColor() : this.buttonTonalText())
        .backgroundColor(this.vm.inBookshelf ? this.cardColor() : this.buttonTonalBg())
        .borderRadius(MD3_RADIUS_LARGE)
        .height(ACTION_BUTTON_HEIGHT)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          if (!this.vm.inBookshelf) {
            this.addToShelf();
            return;
          }
          // 已在书架时原来是「什么都不做」—— 按钮明明可点、文字也写着「已在书架」，
          // 点下去毫无反馈，用户第一反应是界面卡住了。
          // 直接进阅读：既然已经在书架里，点它的自然预期就是接着看。
          this.startReading();
        })
        .hoverEffect(HoverEffect.Highlight)
        // 第二层②：与主按钮组同一套点击缩放反馈。
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })

      Text('开始阅读')
        .fontSize(ACTION_FONT_SIZE)
        .fontColor(this.vm.canRead() ? this.buttonPrimaryText() : this.secondaryColor())
        .backgroundColor(this.vm.canRead() ? this.buttonPrimaryBg() : this.cardColor())
        .borderRadius(MD3_RADIUS_LARGE)
        .height(ACTION_BUTTON_HEIGHT)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .opacity(this.vm.canRead() ? 1 : DISABLED_OPACITY)
        .onClick(() => {
          this.startReading();
        })
        .hoverEffect(HoverEffect.Highlight)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })

      Text('换源')
        .fontSize(ACTION_FONT_SIZE)
        .fontColor(this.vm.canChangeSource() ? this.buttonTonalText() : this.secondaryColor())
        .backgroundColor(this.vm.canChangeSource() ? this.buttonTonalBg() : this.cardColor())
        .borderRadius(MD3_RADIUS_LARGE)
        .height(ACTION_BUTTON_HEIGHT)
        .padding({ left: 16, right: 16 })
        .opacity(this.vm.canChangeSource() ? 1 : DISABLED_OPACITY)
        .onClick(() => {
          this.openSourceSheet();
        })
        .hoverEffect(HoverEffect.Highlight)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  /** 缓存入口行：整本 / 未读 → 发起后跳下载管理页（同 legado BookInfo 的缓存按钮组） */
  @Builder
  cacheActionRow() {
    Row({ space: 8 }) {
      Text('缓存整本')
        .fontSize(ACTION_FONT_SIZE)
        .fontColor(this.vm.canRead() ? this.buttonTonalText() : this.secondaryColor())
        .backgroundColor(this.vm.canRead() ? this.buttonTonalBg() : this.cardColor())
        .borderRadius(MD3_RADIUS_LARGE)
        .height(ACTION_BUTTON_HEIGHT)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .opacity(this.vm.canRead() ? 1 : DISABLED_OPACITY)
        .onClick(() => {
          this.startDownload('all');
        })
        .hoverEffect(HoverEffect.Highlight)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })

      Text('缓存未读')
        .fontSize(ACTION_FONT_SIZE)
        .fontColor(this.vm.canRead() ? this.buttonTonalText() : this.secondaryColor())
        .backgroundColor(this.vm.canRead() ? this.buttonTonalBg() : this.cardColor())
        .borderRadius(MD3_RADIUS_LARGE)
        .height(ACTION_BUTTON_HEIGHT)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .opacity(this.vm.canRead() ? 1 : DISABLED_OPACITY)
        .onClick(() => {
          this.startDownload('unread');
        })
        .hoverEffect(HoverEffect.Highlight)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  /** 简介：折叠 4 行 + 展开/收起（阈值与行数都在 VM） */
  @Builder
  introBlock() {
    Column({ space: 8 }) {
      Row() {
        Text('简介')
          .fontSize(SECTION_TITLE_FONT_SIZE)
          .fontColor(this.colors.onSurface)
        Blank()
        if (this.vm.introCanExpand) {
          Text(this.vm.introExpanded ? '收起' : '展开')
            .fontSize(SMALL_FONT_SIZE)
            .fontColor(this.colors.primary)
            .height(MD3_TOUCH_TARGET_MIN)
            .padding({ left: 12 })
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.vm.toggleIntro();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(this.vm.introText.length > 0 ? this.vm.introText : '暂无简介')
        .fontSize(BODY_FONT_SIZE)
        .fontColor(this.vm.introText.length > 0 ? this.colors.onSurfaceVariant : this.tertiaryColor())
        .lineHeight(21)
        .maxLines(this.vm.introMaxLines())
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .constraintSize({ minHeight: INTRO_MIN_HEIGHT })
    }
    .width('100%')
    .padding(12)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.cardColor())
    .borderRadius(MD3_RADIUS_LARGE)
  }

  /** 豆瓣资料的一行：标签 + 值（值为空显示「无」） */
  @Builder
  doubanRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(SMALL_FONT_SIZE)
        .fontColor(this.tertiaryColor())
        .width(64)
      Text(BookInfoViewModel.doubanValue(value))
        .fontSize(SMALL_FONT_SIZE)
        .fontColor(value.length > 0 ? this.colors.onSurfaceVariant : this.tertiaryColor())
        .layoutWeight(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .maxLines(1)
    }
    .width('100%')
    .height(24)
    .alignItems(VerticalAlign.Center)
  }

  /** 豆瓣资料：按书名查的事实性字段（评分/作者/出版社/ISBN…），查不到的显示「无」 */
  @Builder
  doubanBlock() {
    Column({ space: 4 }) {
      Row() {
        Text((this.vm.doubanMeta !== null ? this.vm.doubanMeta.source : '豆瓣') + '资料')
          .fontSize(SECTION_TITLE_FONT_SIZE)
          .fontColor(this.colors.onSurface)
        Blank()
        Text('在' + (this.vm.doubanMeta !== null ? this.vm.doubanMeta.source : '豆瓣') + '查看 ›')
          .fontSize(SMALL_FONT_SIZE)
          .fontColor(this.colors.primary)
          .height(MD3_TOUCH_TARGET_MIN)
          .padding({ left: 12 })
          .onClick(() => {
            this.openDoubanUrl();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 评分行（单独强调）
      Row() {
        Text(this.vm.doubanMeta !== null
          ? this.vm.doubanMeta.source + '评分' : '豆瓣评分')
          .fontSize(SMALL_FONT_SIZE)
          .fontColor(this.tertiaryColor())
          .width(64)
        Text(this.vm.doubanMeta !== null
          ? BookInfoViewModel.doubanRating(this.vm.doubanMeta.rating) : '无')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.vm.doubanMeta !== null && this.vm.doubanMeta.rating > 0
            ? Md3ColorScheme.toRgbHex(ThemeTokens.ratingColorOf(this.colors)) : this.tertiaryColor())
        if (this.vm.doubanMeta !== null && this.vm.doubanMeta.rating > 0) {
          Text(`(${this.vm.doubanMeta.ratingCount} 人评价)`)
            .fontSize(SMALL_FONT_SIZE)
            .fontColor(this.tertiaryColor())
            .margin({ left: 8 })
        }
      }
      .width('100%')
      .height(32)
      .alignItems(VerticalAlign.Center)

      // 只显示本次实际取数网站提供的字段：
      //   豆瓣   → 作者/出版社/出版时间/ISBN/装帧/定价/丛书/原作名
      //   Bangumi→ 作者/出版社/出版时间/定价/原作名（无 ISBN/装帧/丛书）
      //   当当   → 作者/出版社/出版时间/定价（搜索页就这些）
      if (this.vm.doubanMeta !== null) {
        this.doubanRow('作者', this.vm.doubanMeta.author);
        this.doubanRow('出版社', this.vm.doubanMeta.publisher);
        this.doubanRow('出版时间', this.vm.doubanMeta.publishDate);
        this.doubanRow('定价', this.vm.doubanMeta.price);
        if (this.vm.doubanMeta.source === '豆瓣') {
          this.doubanRow('ISBN', this.vm.doubanMeta.isbn);
          this.doubanRow('装帧', this.vm.doubanMeta.binding);
          this.doubanRow('丛书', this.vm.doubanMeta.series);
        }
        if (this.vm.doubanMeta.source !== '当当') {
          this.doubanRow('原作名', this.vm.doubanMeta.originalTitle);
        }
      }
    }
    .width('100%')
    .padding(12)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.cardColor())
    .borderRadius(MD3_RADIUS_LARGE)
  }

  /** 打开豆瓣详情页（系统浏览器） */
  private openDoubanUrl(): void {
    const url: string = this.vm.doubanMeta !== null ? this.vm.doubanMeta.url : '';
    if (url.length === 0) {
      ToastHelper.short(this.vm.doubanMeta !== null && this.vm.doubanMeta.source === 'Bangumi'
        ? '暂无 Bangumi 链接' : '暂无豆瓣链接');
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.startAbility({
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: url
    }).catch((e: Error): void => {
      ToastHelper.short(`打开浏览器失败：${e.message}`);
    });
  }

  /** 目录预览：最近 N 章（切窗在 VM 的 buildPreview） */
  @Builder
  tocPreviewBlock() {
    Column({ space: 4 }) {
      Row() {
        Text(this.vm.tocHeaderText())
          .fontSize(SECTION_TITLE_FONT_SIZE)
          .fontColor(this.colors.onSurface)
        Blank()
        if (this.vm.isLoadingToc) {
          Text('加载中…')
            .fontSize(SMALL_FONT_SIZE)
            .fontColor(this.tertiaryColor())
        } else if (this.vm.hasMoreChapters) {
          Text(`只看最近 ${TOC_PREVIEW_COUNT} 章`)
            .fontSize(SMALL_FONT_SIZE)
            .fontColor(this.tertiaryColor())
        }
      }
      .width('100%')
      .height(MD3_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)

      if (this.vm.previewCount === 0) {
        Text(this.vm.isLoadingToc ? '正在获取目录…' : '暂无目录')
          .fontSize(BODY_FONT_SIZE)
          .fontColor(this.tertiaryColor())
          .width('100%')
          .padding({ top: 12, bottom: 12 })
      } else {
        ForEach(this.vm.previewChapters, (item: TocPreviewItem) => {
          Row({ space: 8 }) {
            Text(`${item.displayIndex}`)
              .fontSize(SMALL_FONT_SIZE)
              .fontColor(this.tertiaryColor())
              .width(36)
            Text(item.title)
              .fontSize(BODY_FONT_SIZE)
              .fontColor(this.colors.onSurface)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (item.isVip) {
              Text('VIP')
                .fontSize(HMOS_FONT_BODY_S)
                .fontColor(this.colors.error)
            }
          }
          .width('100%')
          .height(CHAPTER_ROW_HEIGHT)
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.openChapter(item);
          })
          .hoverEffect(HoverEffect.Highlight)
        }, (item: TocPreviewItem) => `toc-${item.chapterIndex}-${item.title}`)
      }
    }
    .width('100%')
    .padding(12)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.cardColor())
    .borderRadius(MD3_RADIUS_EXTRA_LARGE)
  }

  /**
   * 下载地址（只对「只提供下载服务」的书源有值，上游 Book.downloadUrls）。
   * 点击整行复制地址 —— 这类站的链接通常很长，手抄不现实。
   */
  @Builder
  downloadBlock() {
    Column({ space: 4 }) {
      Row() {
        Text('下载地址')
          .fontSize(SECTION_TITLE_FONT_SIZE)
          .fontColor(this.colors.onSurface)
        Blank()
        Text(`${this.vm.downloadUrlList().length} 个`)
          .fontSize(SMALL_FONT_SIZE)
          .fontColor(this.tertiaryColor())
      }
      .width('100%')
      .height(MD3_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)

      ForEach(this.vm.downloadUrlList(), (url: string) => {
        Row({ space: 8 }) {
          Text(url)
            .fontSize(SMALL_FONT_SIZE)
            .fontColor(this.colors.onSurface)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text('复制')
            .fontSize(SMALL_FONT_SIZE)
            .fontColor(this.colors.primary)
        }
        .width('100%')
        .padding({ top: 8, bottom: 8 })
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.copyDownloadUrl(url);
        })
        .hoverEffect(HoverEffect.Highlight)
      }, (url: string) => `dl-${url}`)
    }
    .width('100%')
    .padding(12)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.cardColor())
    .borderRadius(MD3_RADIUS_EXTRA_LARGE)
  }

  /**
   * 关联书籍（ruleBookInfo.relatedBooks）。每个模块一段，点书直接进那本的详情。
   */
  @Builder
  relatedBlock() {
    Column({ space: 4 }) {
      ForEach(this.vm.relatedModules, (module: RelatedBooksModule) => {
        Row() {
          Text(module.title)
            .fontSize(SECTION_TITLE_FONT_SIZE)
            .fontColor(this.colors.onSurface)
          Blank()
          Text(`${module.books.length} 本`)
            .fontSize(SMALL_FONT_SIZE)
            .fontColor(this.tertiaryColor())
        }
        .width('100%')
        .height(MD3_TOUCH_TARGET_MIN)
        .alignItems(VerticalAlign.Center)

        ForEach(module.books, (book: SearchBook) => {
          Row({ space: 8 }) {
            Text(book.name)
              .fontSize(BODY_FONT_SIZE)
              .fontColor(this.colors.onSurface)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(book.author)
              .fontSize(SMALL_FONT_SIZE)
              .fontColor(this.tertiaryColor())
              .maxLines(1)
          }
          .width('100%')
          .height(CHAPTER_ROW_HEIGHT)
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.openRelatedBook(book);
          })
          .hoverEffect(HoverEffect.Highlight)
        }, (book: SearchBook) => `rel-${module.key}-${book.bookUrl}`)
      }, (module: RelatedBooksModule) => `relmod-${module.key}`)
    }
    .width('100%')
    .padding(12)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.cardColor())
    .borderRadius(MD3_RADIUS_EXTRA_LARGE)
  }

  /* ═══════════ 书架冲突：共存 / 迁移（对照上游 BookshelfConflictSheet） ═══════════ */

  /**
   * 加书架时发现「同一部作品、不同来源」。
   *
   * 两条路的后果完全不同，所以必须让用户选：
   *   · 共存：两本都留在书架，各自独立记进度/时长（不搬运阅读记录）；
   *   · 迁移：等价换源，删掉旧的那本，进度按新目录重算，分组/缓存/时长一并迁过来。
   */
  @Builder
  conflictSheetContent() {
    Column({ space: 12 }) {
      Text(`《${this.vm.name}》已经在书架里了，只是来源不同。`)
        .fontSize(SMALL_FONT_SIZE)
        .fontColor(this.secondaryColor())
        .width('100%')

      this.conflictCard('书架里已有', this.vm.conflictExistingSource(),
        this.vm.conflictExistingChapterText(), this.vm.conflictExistingProgress())
      this.conflictCard('本次来源', this.vm.conflictIncomingSource(),
        this.vm.conflictIncomingChapterText(), '')

      Row({ space: 8 }) {
        this.conflictAction('两本都留', false, true, (): void => {
          this.chooseCoexist();
        })
        this.conflictAction('替换旧的那本', true, this.vm.conflictCanMigrate(), (): void => {
          this.chooseMigrate();
        })
      }
      .width('100%')
      .margin({ top: 4 })

      Text(this.vm.conflictCanMigrate()
        ? '两本都留：两条独立记录，各自记进度与阅读时长。\n替换：删掉旧来源那本，阅读进度、分组和已下载章节都迁到新来源。'
        : '两本都留：两条独立记录，各自记进度与阅读时长。\n当前来源还没解析到目录，暂时不能替换（可先刷新目录再试）。')
        .fontSize(SMALL_FONT_SIZE)
        .fontColor(this.tertiaryColor())
        .width('100%')
        .lineHeight(18)
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
    .alignItems(HorizontalAlign.Start)
  }

  /** 冲突面板里的一张书卡：来源名 + 章节数 + 进度 */
  @Builder
  conflictCard(tag: string, sourceName: string, chapterText: string, extra: string) {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text(tag)
          .fontSize(SMALL_FONT_SIZE)
          .fontColor(this.tertiaryColor())
        Text(sourceName.length > 0 ? sourceName : '未知书源')
          .fontSize(BODY_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (chapterText.length > 0) {
          Text(chapterText)
            .fontSize(SMALL_FONT_SIZE)
            .fontColor(this.secondaryColor())
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (extra.length > 0) {
        Text(extra)
          .fontSize(SMALL_FONT_SIZE)
          .fontColor(this.tertiaryColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(MD3_RADIUS_LARGE)
    .backgroundColor(this.cardColor())
    .alignItems(HorizontalAlign.Start)
  }

  /** 冲突面板按钮（等宽两枚） */
  @Builder
  conflictAction(label: string, primary: boolean, enabled: boolean, action: () => void) {
    Row() {
      Text(label)
        .fontSize(ACTION_FONT_SIZE)
        .fontColor(enabled
          ? (primary ? this.buttonPrimaryText() : this.buttonTonalText())
          : this.secondaryColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .height(ACTION_BUTTON_HEIGHT)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .backgroundColor(enabled
      ? (primary ? this.buttonPrimaryBg() : this.buttonTonalBg())
      : this.cardColor())
    .borderRadius(MD3_RADIUS_LARGE)
    .opacity(enabled ? 1 : DISABLED_OPACITY)
    .onClick(() => {
      if (enabled) {
        action();
      }
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /* ═══════════ 更多菜单（对照上游 BookInfoMenuAction 20 项） ═══════════ */

  @Builder
  moreMenuContent() {
    Scroll() {
      Column() {
        // 顶部原来挤在标题栏里的两个入口移到这里：导航类操作放菜单，标题栏只留高频动作
        this.menuRow('角色资料', '', (): void => {
          this.showMoreMenu = false;
          router.pushUrl({
            url: 'pages/BookLorePage',
            params: { bookUrl: this.vm.bookUrl, bookName: this.vm.name, tab: 'character' }
          });
        })
        this.menuRow('朗读旁白', '', (): void => {
          this.showMoreMenu = false;
          router.pushUrl({
            url: 'pages/BookVoiceCastingPage',
            params: { bookUrl: this.vm.bookUrl, bookName: this.vm.name }
          });
        })
        this.menuRow('复制书籍链接', '', (): void => {
          this.copyText(this.vm.bookUrl, '书籍链接已复制');
        })
        this.menuRow('复制目录链接', '', (): void => {
          const tocUrl: string = this.vm.tocUrlOf();
          if (tocUrl.length === 0) {
            ToastHelper.short('本书没有独立目录地址');
            return;
          }
          this.copyText(tocUrl, '目录链接已复制');
        })
        this.menuRow('允许更新', this.vm.flagOf('canUpdate') ? '已开启' : '已关闭', (): void => {
          this.toggleFlag('canUpdate');
        })
        this.menuRow('私密书籍', this.vm.flagOf('isPrivate') ? '已开启' : '已关闭', (): void => {
          this.toggleFlag('isPrivate');
        })
        this.menuRow('禁用阅读记录', this.vm.flagOf('disableReadRecord') ? '已开启' : '已关闭', (): void => {
          this.toggleFlag('disableReadRecord');
        })
        this.menuRow('阅读设置…', '', (): void => {
          this.showMoreMenu = false;
          router.pushUrl({
            url: 'pages/BookReadConfigPage',
            params: { 'bookUrl': this.vm.bookUrl }
          }).catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
        })
        this.menuRow('阅读记录', '', (): void => {
          this.showMoreMenu = false;
          router.pushUrl({
            url: 'pages/ReadRecordPage',
            params: { bookUrl: this.vm.bookUrl, bookName: this.vm.name }
          });
        })
        this.menuRow('清空本书缓存', '', (): void => {
          this.doClearCache();
        })
        if (this.vm.inBookshelf) {
          this.menuRow('从书架移出', '', (): void => {
            this.doRemoveFromShelf();
          })
        }
      }
      .width('100%')
      .padding({ bottom: 12 })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
  }

  @Builder
  menuRow(label: string, trailing: string, action: () => void) {
    Row() {
      Text(label)
        .fontSize(BODY_FONT_SIZE)
        .fontColor(this.colors.onSurface)
        .layoutWeight(1)
      if (trailing.length > 0) {
        Text(trailing)
          .fontSize(SMALL_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ right: 4 })
      }
    }
    .width('100%')
    .height(MD3_TOUCH_TARGET_MIN + 8)
    .padding({ left: 16, right: 16 })
    .onClick(action).hoverEffect(HoverEffect.Highlight)
  }

  private copyText(text: string, hint: string): void {
    if (text.length === 0) {
      ToastHelper.short('内容为空');
      return;
    }
    pasteboard.getSystemPasteboard()
      .setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text))
      .then((): void => {
        ToastHelper.short(hint);
      })
      .catch((): void => {
        ToastHelper.short('复制失败');
      });
  }

  private toggleFlag(kind: string): void {
    this.vm.toggleBookFlag(kind).then((msg: string): void => {
      if (msg.length === 0) {
        ToastHelper.short('操作失败（书籍可能不在书架）');
        return;
      }
      ToastHelper.short(msg);
    }).catch((e: Error) => {
      ToastHelper.short(`操作失败：${e.message}`);
    });
  }

  private doClearCache(): void {
    this.showMoreMenu = false;
    this.vm.clearBookCache().then((n: number): void => {
      ToastHelper.short(n > 0 ? `已清空 ${n} 章缓存` : '没有可清空的缓存');
    }).catch((e: Error) => {
      ToastHelper.short(`清空失败：${e.message}`);
    });
  }

  private doRemoveFromShelf(): void {
    this.showMoreMenu = false;
    this.vm.removeFromShelf().then((ok: boolean): void => {
      ToastHelper.short(ok ? '已从书架移出' : '移出失败');
    }).catch((e: Error) => {
      ToastHelper.short(`移出失败：${e.message}`);
    });
  }

  /** 换源弹层顶部状态文案（预填 / 已搜 / 搜索中 三种口径） */
  private sourceSheetHint(): string {
    if (this.vm.isSearchingSources) {
      return `${this.vm.searchProgressText}（${this.vm.searchedSourceCount}/${this.vm.totalSourceCount}）`;
    }
    if (this.vm.hasSearchedSources) {
      return `已搜 ${this.vm.searchedSourceCount}/${this.vm.totalSourceCount} 个源`;
    }
    if (this.vm.candidates.length > 0) {
      return `搜索时已找到 ${this.vm.candidates.length} 个能读这本的源`;
    }
    return '还没有搜索过其他书源';
  }

  /** 顶部右侧按钮文案：搜索中 → 停止；搜过 → 重新搜索；有预填没搜过 → 搜索更多 */
  private sourceSheetActionText(): string {
    if (this.vm.isSearchingSources) {
      return '停止';
    }
    if (this.vm.hasSearchedSources) {
      return '重新搜索';
    }
    return this.vm.candidates.length > 0 ? '搜索更多' : '搜索';
  }

  /**
   * 换源弹层空态：还没搜过时的引导。
   * 换源不再「打开就自动搜全网」（慢、费流量），改由用户点这个按钮触发。
   */
  @Builder
  sourceSheetEmpty() {
    Column({ space: 8 }) {
      Text('这本书目前只有当前书源')
        .fontSize(BODY_FONT_SIZE)
        .fontColor(this.colors.onSurface)
        .textAlign(TextAlign.Center)
      Text('搜索其它书源，找到能读这本的更多站点')
        .fontSize(SMALL_FONT_SIZE)
        .fontColor(this.secondaryColor())
        .textAlign(TextAlign.Center)
      Text('搜索其他书源')
        .fontSize(ACTION_FONT_SIZE)
        .fontColor(this.buttonPrimaryText())
        .backgroundColor(this.buttonPrimaryBg())
        .borderRadius(MD3_RADIUS_LARGE)
        .height(ACTION_BUTTON_HEIGHT)
        .padding({ left: 24, right: 24 })
        .textAlign(TextAlign.Center)
        .margin({ top: 8 })
        .onClick(() => {
          this.searchSources();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 32, right: 32 })
  }

  @Builder
  sourceSheetContent() {
    Column() {
      Row() {
        Text(this.sourceSheetHint())
          .fontSize(SMALL_FONT_SIZE)
          .fontColor(this.secondaryColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.sourceSheetActionText())
          .fontSize(SMALL_FONT_SIZE)
          .fontColor(this.colors.primary)
          .height(MD3_TOUCH_TARGET_MIN)
          .padding({ left: 12, right: 12 })
          .onClick(() => {
            // 搜索中：这个按钮变成「停止」，几千个源逐个搜可以随时打断
            if (this.vm.isSearchingSources) {
              this.vm.cancelSearchSources();
              return;
            }
            this.searchSources();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .padding({ left: 16, right: 8, bottom: 4 })
      .alignItems(VerticalAlign.Center)

      if (this.vm.candidates.length === 0) {
        if (this.vm.isSearchingSources) {
          LoadingView({
            state: LoadingState.LOADING,
            message: '正在搜索可换的书源…',
            compact: true,
            colors: this.colors,
          })
            .layoutWeight(1)
        } else if (this.vm.hasSearchedSources) {
          LoadingView({
            state: LoadingState.EMPTY,
            message: '没有找到同名的其它源',
            compact: true,
            colors: this.colors,
          })
            .layoutWeight(1)
        } else {
          this.sourceSheetEmpty()
        }
      } else {
        List() {
          ForEach(this.vm.candidates, (item: SourceCandidate, index: number) => {
            ListItem() {
              Column({ space: 4 }) {
                Row({ space: 8 }) {
                  Text(item.sourceName)
                    .fontSize(BODY_FONT_SIZE)
                    .fontColor(this.colors.onSurface)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  if (item.fromSearchResult) {
                    // 说明这条为什么已经在列表里（来自刚才那次搜索，不是重新搜出来的）
                    Text('搜索命中')
                      .fontSize(10)
                      .fontColor(this.colors.onPrimaryContainer)
                      .backgroundColor(this.colors.primaryContainer)
                      .borderRadius(HMOS_RADIUS_TAG)
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  }
                  if (item.sourceUrl === this.vm.origin) {
                    Text('当前')
                      .fontSize(10)
                      .fontColor(this.colors.onSecondaryContainer)
                      .backgroundColor(this.colors.secondaryContainer)
                      .borderRadius(HMOS_RADIUS_TAG)
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  } else {
                    Text(item.scoreText())
                      .fontSize(SMALL_FONT_SIZE)
                      .fontColor(this.colors.primary)
                  }
                }
                .width('100%')

                Text(`${item.name}${item.author.length > 0 ? ' · ' + item.author : ''}`)
                  .fontSize(SMALL_FONT_SIZE)
                  .fontColor(this.secondaryColor())
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')

                Row({ space: 8 }) {
                  Text(item.chapterCountText())
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(this.tertiaryColor())
                  Text(item.respondTimeText())
                    .fontSize(HMOS_FONT_BODY_S)
                    .fontColor(this.tertiaryColor())
                  if (item.latestChapterTitle.length > 0) {
                    Text(item.latestChapterTitle)
                      .fontSize(HMOS_FONT_BODY_S)
                      .fontColor(this.tertiaryColor())
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                  }
                }
                .width('100%')
              }
              .width('100%')
              .height(CANDIDATE_ROW_HEIGHT)
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 16, right: 16 })
              .onClick(() => {
                // 当前源点了没有意义（切到自己），列表里已标「当前」
                if (item.sourceUrl === this.vm.origin) {
                  return;
                }
                this.applyCandidate(index);
              })
              .hoverEffect(HoverEffect.Highlight)
            }
            .accessibilityGroup(true)
          }, (item: SourceCandidate, index: number) => `cand-${index}-${item.bookUrl}`)
        }
        .width('100%')
        .layoutWeight(1)
        .divider({ strokeWidth: 1, color: this.dividerColor() })
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .height('100%')
  }
}
