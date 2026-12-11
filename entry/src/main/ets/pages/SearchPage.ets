import { TYPO_BODY_L, TYPO_BODY, TYPO_CAPTION, TYPO_META } from '../theme/Typography';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
/**
 * 搜索页 —— 只做属性绑定与事件转发
 *
 * 迁移自 legado:
 *   · ui/main/search/SearchScreen.kt（搜索框 + 历史/热词 + 结果列表 + 每源进度）
 *   · ui/widget/components/book/SearchBookItem.kt（结果行：封面 / 书名 / 作者 / 来源徽标 / 最新章节）
 *   注：`.reference/legado-with-MD3` 未同步 `ui/main/search/` 目录，界面语义按 SearchBookItem.kt
 *   与 SearchRepository.kt 的字段口径重写。
 *
 * 结构对应关系：
 *   · 顶部：复用 ui/SearchBar（自带历史下拉 + 防抖 + 清空/取消/回车）
 *   · 未搜索时：搜索历史 + 热词面板（点一下直接搜）
 *   · 搜索中：进度区（已完成源数/总数 + 命中书数 + 进度条 + 取消按钮）
 *     + 每源状态面板（成功 / 失败 / 无结果 / 进行中，圆点着色，随每源结束实时刷新）
 *   · 主体：结果列表（书名 / 作者·分类·字数 / 来源徽标 / 最新章节），点击进 pages/BookInfoPage
 *     （LazyForEach + 本文件内的数据源，写法对齐 BookshelfPage 的 ShelfBookDataSource）
 *   · 空态 / 错误态：ui/LoadingView 三态组件
 *
 * ⚠️ 本文件里**没有任何会算错的逻辑**：并发调度、限流、逐步合并去重、取消、错误隔离、
 * 关键字历史全在 viewmodel/SearchViewModel.ets（普通 class，可被 .compiler 真检查 +
 * Node 断言，验证脚本 test/search_viewmodel_test.js）。
 * 原因见 docs/UI-layer-verification-limits.md：检查器会清空 build() 体，build() 内零类型检查。
 * 这里留下的非 build 方法只有「取色 token」「派生文案判定」「事件转发」三类，
 * 外加一个纯搬运的 LazyForEach 数据源（只存数组 + 派发通知，不做任何计算）。
 */

import { router } from '@kit.ArkUI';
import {
  RdbSearchKeywordStore,
  SearchListener,
  SearchResultCell,
  SearchSnapshot,
  SearchSourceRow,
  SearchSourceStatus,
  SearchState,
  SearchSummary,
  SearchViewModel,
  SourceOption,
} from '../viewmodel/SearchViewModel';
import { SearchBar, SearchChangeSource, SearchHistoryEvent, SearchQueryEvent } from '../ui/SearchBar';
import { LoadingState, LoadingView } from '../ui/LoadingView';
import { BottomSheet, SheetActionItem } from '../ui/BottomSheet';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import { BookCoverView } from '../ui/BookCoverView';
import { fetchBookMeta } from '../core/bookmeta/DoubanBookMeta';
import { fetchMangaMeta } from '../core/bookmeta/MangaMetaChain';
import { SettingsBridge, KEY_COVER_AUTO_FILL_DOUBAN, KEY_COVER_STRICT_MATCH } from '../utils/SettingsBridge';
import { BookMeta } from '../core/bookmeta/DoubanBookMeta';
import { BOOK_TYPE_IMAGE } from '../core/Book';
// ListItem 与 ArkUI 内建的 ListItem 同名，必须起别名
import { AppListItem as MdListItem } from '../ui/ListItem';
import {
  Md3ColorScheme,
  MD3_ELEVATION_LEVEL1,
  MD3_RADIUS_FULL,
  MD3_RADIUS_LARGE,
  MD3_RADIUS_MEDIUM,
  MD3_TOUCH_TARGET_MIN,
  ThemeTokens,
} from '../theme/ThemeTokens';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookRepository } from '../data/repository/BookRepository';
import { HiddenWebViewHost } from '../components/HiddenWebViewHost';

/** 全局色板缓存键（P4 主题切换写这里） */
/** 书详情路由参数（ArkTS 要求对象字面量对应显式声明类型） */
interface BookInfoRouteParams {
  bookUrl: string;
  origin: string;
  originName: string;
  name: string;
  author: string;
  /** 搜索结果里的封面 URL（书源返回 / 豆瓣兜底），带去详情页避免加入书架后封面丢失 */
  coverUrl: string;
  /** '1' = 从搜索结果点进来：URL 撞上书架里的书时也要按这条结果的来源打开 */
  fromSearch: string;
  /** 本次搜索命中的全部来源（JSON 数组），详情页换源弹窗直接列出，不再重新搜 */
  sources: string;
}

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 页面内边距（vp） */
const PAGE_PADDING: number = 16;
/** 结果行间距 / 内边距（vp） */
const ROW_GAP: number = 8;
/** 搜索范围弹层基础高度：分组通常不多，够放 6-7 项即可 */
const SCOPE_SHEET_HEIGHT: number = 340;
const ROW_PADDING: number = 8;
/** 封面尺寸（vp） */
const COVER_WIDTH: number = 52;
const COVER_HEIGHT: number = 72;
const COVER_RADIUS: number = 8;
/** 字号（fp） */
const TITLE_FONT_SIZE: number = TYPO_BODY_L;
const SUBTITLE_FONT_SIZE: number = TYPO_CAPTION;
const CHAPTER_FONT_SIZE: number = TYPO_CAPTION;
const BADGE_FONT_SIZE: number = TYPO_META;
const SECTION_FONT_SIZE: number = TYPO_BODY;
const PROGRESS_FONT_SIZE: number = TYPO_CAPTION;
const COVER_INITIAL_FONT_SIZE: number = 22;
/** 徽标尺寸（vp） */
const BADGE_HEIGHT: number = 18;
const BADGE_PADDING_H: number = 6;
/** 每源状态面板最大高度（vp） */
const SOURCE_PANEL_MAX_HEIGHT: number = 240;
/**
 * 每源状态面板最多渲染多少行。
 * 面板本身只有 240vp（一屏几行），全扫几千源时把全部行铺进 ForEach 会
 * 在主线程上堆出几千个组件，是 THREAD_BLOCK_6S 的放大器。这里只留失败行
 * （用户要看原因）+ 最近结束的行，其余行仍留在 vm.sources 里供计数使用。
 */
const SOURCE_PANEL_MAX_ROWS: number = 80;
/** 进度条高度（vp） */
const PROGRESS_BAR_HEIGHT: number = 3;
/** 历史下拉最多展示条数 */
const SEARCH_BAR_HISTORY_SHOWN: number = 8;
/** 输入防抖（ms） */
const SEARCH_BAR_DEBOUNCE_MS: number = 300;
/**
 * 结果增量追加的合帧窗口（ms）。
 * 一帧 ≈ 16ms：窗口内多次新结果合并成一次 LazyForEach 追加，
 * 体感上仍是「逐步返回」，但把几千次变更通知压成每帧最多一次。
 */
const INCREMENTAL_FRAME_MS: number = 16;
/** 未命中颜色/不透明度 */
const SECONDARY_TEXT_OPACITY: number = 0.62;
const SHADOW_OPACITY: number = 0.08;
/** 封面占位底色有几种（页面把它映射到容器色 token） */
const COVER_TINT_COUNT: number = 4;
/** 热词/历史 chip 高度（vp） */
const CHIP_HEIGHT: number = 32;
const CHIP_PADDING_H: number = 12;
/** 详情页路由（BookInfoPage 从路由参数读 bookUrl） */
const BOOK_INFO_PAGE_URL: string = 'pages/BookInfoPage';
/** 文案 */
const TEXT_HISTORY: string = '搜索历史';
const TEXT_HOT_WORD: string = '大家都在搜';
const TEXT_CLEAR: string = '清空';
const TEXT_CANCEL: string = '取消';
const TEXT_SOURCE_PANEL: string = '书源状态';
const TEXT_RETRY: string = '重试';
const TEXT_SHELF_BADGE: string = '已在书架';
const TEXT_PLACEHOLDER: string = '搜索书名或作者';
/** 状态圆点字形（未开跑是空心点） */
const DOT_SETTLED_OR_RUNNING: string = '●';
const DOT_PENDING: string = '○';

/** 未显式传入色板时的兜底：优先 AppStorage 全局色板，否则 MD3 亮色基准 */
function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 取书源仓储：DB 未初始化时不抛到 UI 线程，交给 ViewModel 报错态 */
function trySourceRepository(): BookSourceRepository | null {
  try {
    return BookSourceRepository.fromProvider();
  } catch (raw) {
    const err = raw as Error;
    const reason: string = err !== null && err !== undefined && err.message !== undefined
      ? err.message : `${raw}`;
    console.warn('[SearchPage] 书源仓储不可用: ' + reason);
    return null;
  }
}

/** 取书籍仓储（书架查重 / 加入书架）；不可用时返回 null */
function tryBookRepository(): BookRepository | null {
  try {
    return BookRepository.fromProvider();
  } catch (raw) {
    console.warn('[SearchPage] 书籍仓储不可用');
    return null;
  }
}

/* ═══════════════════════ LazyForEach 数据源 ═══════════════════════ */

/**
 * ArkUI 的 `IDataSource` / `DataChangeListener` 是 ets-loader 的**全局内置声明**，
 * 本工程的类型检查集（.compiler/types）只覆盖 @ohos.* 模块层，没有这两个名字。
 * 因此按官方签名补一份同形接口（与 BookshelfViewModel 的 ShelfIDataSource 处理方式一致：
 * 真机上框架使用的是 ArkUI 的原始声明，结构一致即可直接传）。
 */
interface SearchDataChangeListener {
  onDataReloaded(): void;

  onDataAdd(index: number): void;

  onDataMove(from: number, to: number): void;

  onDataDelete(index: number): void;

  onDataChange(index: number): void;
}

interface SearchIDataSource {
  totalCount(): number;

  getData(index: number): SearchResultCell;

  registerDataChangeListener(listener: SearchDataChangeListener): void;

  unregisterDataChangeListener(listener: SearchDataChangeListener): void;
}

/**
 * 结果列表数据源：包住 ViewModel 推来的 SearchResultCell 数组，向 LazyForEach 派发变更。
 *
 * 为什么放在页面文件里：SearchViewModel 已定稿不允许改，而 `Array.push` 不触发重绘
 * （见 ViewModel 文件头「@Observed 只观察顶层字段」），所以列表改成数据源驱动：
 * ViewModel 每次 `results = results.slice()` 后经 listener 通知页面，页面整体替换一次。
 * 本类只做「存数组 + 通知」，不含任何计算。
 */
class SearchResultDataSource implements SearchIDataSource {
  private cells: SearchResultCell[] = [];
  private listeners: SearchDataChangeListener[] = [];

  totalCount(): number {
    return this.cells.length;
  }

  /** 越界返回空 cell（LazyForEach 在数据收缩的同一帧可能仍按旧索引取） */
  getData(index: number): SearchResultCell {
    if (index < 0 || index >= this.cells.length) {
      return new SearchResultCell();
    }
    return this.cells[index];
  }

  registerDataChangeListener(listener: SearchDataChangeListener): void {
    if (this.listeners.indexOf(listener) >= 0) {
      return;
    }
    this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: SearchDataChangeListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  /** 整体替换（ViewModel 每推一次快照走这条） */
  setCells(cells: SearchResultCell[]): void {
    this.cells = cells.slice();
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }

  /**
   * 增量追加：搜索中每批新结果只通知新增项，LazyForEach 仅构建这些项。
   * 与 setCells 的 onDataReloaded 不同，这里绝不整表重建——整表重建是
   * 4000 源全扫时主线程被连续占用、进详情返回后闪退的根因。
   */
  appendCells(added: SearchResultCell[]): void {
    if (added.length === 0) {
      return;
    }
    const start: number = this.cells.length;
    for (let i = 0; i < added.length; i++) {
      this.cells.push(added[i]);
    }
    for (let i = 0; i < this.listeners.length; i++) {
      for (let j = 0; j < added.length; j++) {
        this.listeners[i].onDataAdd(start + j);
      }
    }
  }

  /** 当前条数（页面判断该画列表还是空态） */
  size(): number {
    return this.cells.length;
  }
}

/* ═══════════════════════ 页面 listener ═══════════════════════ */

/**
 * 页面挂的 listener：ViewModel 每源结束都会推一次（逐步返回）。
 * 这里只做两件事：把结果搬进数据源、搜索收尾时给一次汇总提示；
 * 其余判定全部读 ViewModel 的公开字段与派生方法，不在这里重算。
 */
class PageSearchListener implements SearchListener {
  /** 结果集变化 → 同步数据源 */
  private onResults: () => void;
  /** 搜索收尾 → 提示 + 收面板 */
  private onDone: (summary: SearchSummary) => void;
  /**
   * 距上次真正同步结果列表的通知数。
   * VM 的快照仍每源推一次（逐步返回语义），但 syncResults() 会 filteredResults() 遍历
   * 全部结果 + setCells() 复制 + onDataReloaded() 让 LazyForEach 整表重建；全扫几千源、
   * 尤其取消后源在几毫秒内密集结算时，每通知都同步会把主线程卡死（THREAD_BLOCK_6S）。
   * 这里按批节流，收尾/取消强制同步一次保证最终状态完整。
   */
  private pendingSyncs: number = 0;
  /**
   * 首批结果是否已显示过。
   *
   * 首屏体验：全扫几千源时，前面慢源可能拖到几十个源结束才有第一本书。若和后续
   * 一样攒够 UI_FLUSH_EVERY(60) 个源才同步，用户要点搜索后干等好几秒才看到东西。
   * 所以「第一次出现结果」走快速通道立即同步；只有首批之后才按批节流防卡顿。
   * 每轮搜索（state→SEARCHING）重置。
   */
  private firstBatchShown: boolean = false;

  constructor(onResults: () => void, onDone: (summary: SearchSummary) => void) {
    this.onResults = onResults;
    this.onDone = onDone;
  }

  onStateChanged(state: number): void {
    if (state === SearchState.SEARCHING) {
      // 新一轮：重置节流与首屏标志，让首批结果能立刻显示
      this.pendingSyncs = 0;
      this.firstBatchShown = false;
    }
    console.info(`[SearchPage] 搜索态 → ${state}`);
  }

  onSourceSettled(row: SearchSourceRow): void {
    // 全扫几千源时这里每秒会调几十次；console.info 在真机上是同步落盘，
    // 曾经是主线程卡顿热点。需要排查时再临时打开。
    // console.info(`[SearchPage] ${row.name} ${row.statusText()} ${row.detailText()}`);
  }

  onResultsChanged(snapshot: SearchSnapshot): void {
    // 首批快速通道：一旦有第一本书，立刻同步让用户看到，不等攒满 60 个源。
    // syncResultsIncremental 内部有 setTimeout 合帧 + 游标去重，首批立即触发不会卡主线程。
    if (!this.firstBatchShown && snapshot.resultCount > 0) {
      this.firstBatchShown = true;
      this.pendingSyncs = 0;
      console.info(`[SearchPage] 首批结果 ${snapshot.finished}/${snapshot.total} 源，${snapshot.resultCount} 本`);
      this.onResults();
      return;
    }
    this.pendingSyncs = this.pendingSyncs + 1;
    if (this.pendingSyncs >= SearchViewModel.UI_FLUSH_EVERY) {
      this.pendingSyncs = 0;
      console.info(`[SearchPage] 逐步返回 ${snapshot.finished}/${snapshot.total} 源，${snapshot.resultCount} 本`);
      this.onResults();
    }
  }

  onSearchFinished(summary: SearchSummary): void {
    // 收尾强制同步一次（攒不满一批的尾巴也要落到列表）
    this.pendingSyncs = 0;
    console.info(`[SearchPage] 搜索收尾 ${summary.totalSources} 源，${summary.totalBooks} 本`);
    this.onResults();
    this.onDone(summary);
  }
}

/* ═══════════════════════ 页面 ═══════════════════════ */

/** 类型过滤选项（值对齐 core/Book 的 BOOK_TYPE_*，-1 = 全部） */
const FILTER_TYPES: string[] = ['全部', '小说', '有声', '漫画'];
const FILTER_VALUES: number[] = [-1, 8, 32, 64];

@Entry
@Component
struct SearchPage {
  /** 全部派生状态都在这一个 @Observed 对象里（字段扁平，见 ViewModel 文件头） */
  @State private vm: SearchViewModel = new SearchViewModel(trySourceRepository(), tryBookRepository());
  /** 主题色板（P4 主题服务写入 AppStorage） */
  @StorageLink('appColorScheme') private colors: Md3ColorScheme = resolveColors();
  /** 搜索框文本（SearchBar 用 @Link 双向绑定） */
  @State private query: string = '';
  /** 每源状态面板是否「手动」展开（搜索中会强制展开，见 sourcesVisible） */
  @State private showSourcePanel: boolean = false;
  /**
   * 搜索范围：group / sourceUrls / 两者都空 = 全部启用书源。
   * 上游对应 SearchScreen 的 ScopeSelectSheet。
   */
  @State private searchGroup: string = '';
  /** 选中的具体书源 URL（空数组 = 不限具体源） */
  @State private scopeSourceUrls: string[] = [];
  /** 可选分组（从启用书源的 bookSourceGroup 聚合） */
  @State private groupOptions: string[] = [];
  /** 可选书源（名称+URL，供范围弹窗筛选；第一次点范围时才加载） */
  @State private sourceOptions: SourceOption[] = [];
  /** 书源选项是否正在加载（防重复触发） */
  private sourceOptionsLoading: boolean = false;
  /** 因切换搜索范围而中断了搜索，选完范围后要按新范围重搜 */
  private resumeAfterScope: boolean = false;
  /** 范围弹窗选项缓存：书源有几千个，不能每次 build 都重新生成一整份数组 */
  @State private scopeSheetItems: SheetActionItem[] = [];
  /** 范围选择浮层是否展开 */
  @State private showScopeSheet: boolean = false;
  /** 结果列表数据源（LazyForEach 用；不由 @State 驱动，靠 onDataReloaded 通知） */
  private resultSource: SearchResultDataSource = new SearchResultDataSource();
  /** 已同步到数据源的结果数：增量追加的游标，全量刷新时重置 */
  private syncedResultCount: number = 0;
  /** 已排入「合帧追加」的标记：同一帧内多次增量通知只追加一次 */
  private incrementalPending: boolean = false;
  /** 增量合帧定时器句柄（-1 = 没有待执行的） */
  private incrementalTimer: number = -1;
  /** 从详情页返回后的延迟恢复定时器句柄（-1 = 没有） */
  private resumeTimer: number = -1;
  /** 封面补全的轮次号：新一轮开始让上一轮立刻放弃 */
  private coverFillSeq: number = 0;
  /** 因跳转详情页而暂停了搜索（回来后提示） */
  private pausedByNavigation: boolean = false;

  /* ═══════════ 生命周期 ═══════════ */

  aboutToAppear(): void {
    this.vm.setKeywordStore(RdbSearchKeywordStore.fromProvider());
    // 按本机性能等级自动定并发（探不到就用默认 6）：避免小内存设备并发过高把整机拖死
    this.vm.applyDeviceCapacity();
    this.vm.setListener(new PageSearchListener(
      (): void => {
        // 搜索中的高频通知：只追加新项，绝不整表重建
        this.syncResultsIncremental();
      },
      (summary: SearchSummary): void => {
        this.onSearchFinished(summary);
        this.fillCoversFromDouban();
      },
    ));
    this.loadHistory();
    this.loadGroupOptions();
    this.syncResults();
    // 书架搜索框「从书源搜索」带关键词跳转过来：直接开搜，不让用户再输一遍。
    // 路由参数是普通对象，ArkTS 不允许裸对象字面量，用 Record 类型接。
    try {
      const params: Record<string, Object> = router.getParams() as Record<string, Object>;
      if (params !== undefined && params !== null) {
        const incoming: Object | undefined = params['keyword'];
        if (typeof incoming === 'string' && (incoming as string).trim().length > 0) {
          this.query = (incoming as string).trim();
          this.doSearch(this.query);
        }
      }
    } catch (e) {
      console.error('[SearchPage] 读取路由参数失败: ' + `${e}`);
    }
  }

  aboutToDisappear(): void {
    // 两个定时器都必须清：合帧回调会去 appendCells 已销毁页面的数据源，
    // 延迟恢复回调会在页面已经不存在的 600ms 后仍调 resume。
    if (this.incrementalTimer >= 0) {
      clearTimeout(this.incrementalTimer);
      this.incrementalTimer = -1;
    }
    if (this.resumeTimer >= 0) {
      clearTimeout(this.resumeTimer);
      this.resumeTimer = -1;
    }
    this.incrementalPending = false;
    // 离开页面就停手：取消只置标志位，不抛异常
    this.vm.cancel();
    this.vm.setListener(null);
  }

  /**
   * pushUrl 进书籍详情时搜索页只是 hide（不会走 aboutToDisappear），
   * 几千源的搜索会和详情页的详情/目录/封面请求叠加，真机上大概率 OOM 闪退。
   * 这里暂停搜索（保留队列和已完成结果），返回后自动继续。
   */
  onPageHide(): void {
    if (this.vm.isSearching() && !this.vm.isPaused()) {
      // 暂停而非取消：队列和已完成结果保留，返回后继续跑
      this.vm.pause();
      this.pausedByNavigation = true;
      console.info('[SearchPage] 离开页面，搜索已暂停（可恢复）');
    }
  }

  onPageShow(): void {
    if (this.pausedByNavigation) {
      this.pausedByNavigation = false;
      if (this.vm.isPaused()) {
        // 详情页返回时它自己的详情/目录/封面请求可能还在飞，
        // 立刻恢复搜索会再次叠加内存峰值。留 600ms 给那边收尾。
        if (this.resumeTimer >= 0) {
          clearTimeout(this.resumeTimer);
        }
        this.resumeTimer = setTimeout((): void => {
          this.resumeTimer = -1;
          if (this.vm.isPaused()) {
            this.vm.resume();
            ToastHelper.short('继续搜索');
          }
        }, 600);
      }
    }
  }

  /* ═══════════ 非 build 逻辑（取色 + 派生判定 + 事件转发） ═══════════ */

  /**
   * 全量刷新（低频）：搜索开始/结束、过滤切换、封面补全、重置。
   * 排序在这里生效。搜索过程中绝不能走这条——它会让 LazyForEach 整表重建。
   */
  private syncResults(): void {
    const cells: SearchResultCell[] = this.vm.filteredResults();
    this.resultSource.setCells(cells);
    this.syncedResultCount = this.vm.results.length;
  }

  /**
   * 增量刷新（高频，搜索中每源结束都会来一次）：
   * 只把 VM 新增的结果追加进数据源，onDataAdd 让 LazyForEach 仅构建新项。
   * 搜索中不做过滤/排序，避免每次追加都全量重算；收尾时 syncResults() 统一排序。
   *
   * 合帧：全扫几千源时这里会被调用几千次。每次都直接 appendCells 等于几千轮
   * LazyForEach 变更通知，主线程被切碎 → 滚动掉帧、严重时被判 THREAD_BLOCK。
   * 用一个挂起标记把同一帧内的多次调用合并成一次追加（16ms ≈ 一帧）。
   * 游标 syncedResultCount 不提前推进，所以合帧期间的全量刷新（会重置游标）
   * 不会导致重复追加：flush 时再比一次长度即可。
   */
  private syncResultsIncremental(): void {
    if (this.incrementalPending) {
      return;
    }
    if (this.vm.results.length <= this.syncedResultCount) {
      return;
    }
    this.incrementalPending = true;
    // 句柄要留着：页面销毁后这个回调仍会去 appendCells 已销毁页面的数据源
    this.incrementalTimer = setTimeout((): void => {
      this.incrementalTimer = -1;
      this.incrementalPending = false;
      const all: SearchResultCell[] = this.vm.results;
      if (all.length <= this.syncedResultCount) {
        return;
      }
      // 增量追加也必须过一遍过滤：以前直接 slice 就 append，开着
      // 「仅文本 / 精确搜索」时新到的书会无视过滤出现在列表里。
      // 排序仍留到收尾的 syncResults()（增量里做全量排序会卡主线程）。
      const added: SearchResultCell[] = [];
      for (let i = this.syncedResultCount; i < all.length; i++) {
        if (this.vm.passesFilter(all[i])) {
          added.push(all[i]);
        }
      }
      // 游标是「已消费的原始结果数」，与 syncResults 里 vm.results.length 同语义
      this.syncedResultCount = all.length;
      if (added.length > 0) {
        this.resultSource.appendCells(added);
      }
    }, INCREMENTAL_FRAME_MS);
  }

  /**
   * 豆瓣封面兜底：搜索收尾后，对前 10 本无封面的书按书名查豆瓣补 coverUrl。
   * 限制数量 + 同书名去重，避免几千源全扫时发出海量请求。
   */
  private async fillCoversFromDouban(): Promise<void> {
    // 轮次号 + 起始关键字：补封面最多串行 20 次网络请求，期间用户很可能
    // 已经改了关键字重新搜、或者离开了页面。以前没有任何检查，最后那次
    // syncResults() 会把「新一轮正在增量追加的列表」整体重建一次
    // （滚动位置丢失，且与增量游标交错）。
    const seq: number = ++this.coverFillSeq;
    const keywordAtStart: string = this.vm.keyword;
    const cells: SearchResultCell[] = this.vm.filteredResults();
    const seen: Set<string> = new Set<string>();
    const targets: SearchResultCell[] = [];
    for (let i = 0; i < cells.length && targets.length < 10; i++) {
      const c: SearchResultCell = cells[i];
      if (c.coverUrl.length > 0 || c.name.length === 0 || seen.has(c.name)) {
        continue;
      }
      seen.add(c.name);
      targets.push(c);
    }
    if (targets.length === 0) {
      return;
    }
    // 「更多 → 封面 → 从豆瓣等补全封面」：关掉后搜索结果不再自动补封面。
    // 注意这里不能 return —— 后面 syncResults() 负责把结果显示出来。
    if (SettingsBridge.bool(KEY_COVER_AUTO_FILL_DOUBAN, true)) {
      for (let i = 0; i < targets.length; i++) {
        // 期间换了关键字/重开一轮 → 立刻放弃，别再发请求也别再刷新列表
        if (seq !== this.coverFillSeq || this.vm.keyword !== keywordAtStart) {
          console.info('[SearchPage] 封面补全让位于新一轮搜索');
          return;
        }
        // 漫画补封面：Bangumi → 当当 → 豆瓣（豆瓣漫画条目少，放最后）
        const isManga: boolean = (targets[i].bookType & BOOK_TYPE_IMAGE) > 0;
        const strict: boolean = SettingsBridge.bool(KEY_COVER_STRICT_MATCH, false);
        const author: string = targets[i].author.trim();
        let meta: BookMeta | null = null;
        if (isManga) {
          // 严格模式 + coverOnly 时 Bangumi 拿不到作者会返回 null，
          // 由当当兜底（当当能拿到作者做双字段校验）
          meta = await fetchMangaMeta(targets[i].name, true, author, strict);
        }
        if (meta === null) {
          meta = await fetchBookMeta(targets[i].name, author, strict);
        }
        if (meta !== null && meta.cover.length > 0) {
          targets[i].coverUrl = meta.cover;
        }
      }
    }
    // 收尾再确认一次：只有仍是本轮、关键字没变才刷新整表
    if (seq !== this.coverFillSeq || this.vm.keyword !== keywordAtStart) {
      return;
    }
    this.syncResults();
  }

  /**
   * 每源面板的可见行：失败行（要看原因）在前，再补最近结束的行。
   * 全扫几千源时只渲染有限行，避免 ForEach 一次构建几千个组件卡死主线程。
   * 行对象是原地修改的，截断只影响显示，不影响 vm.sources 的计数/汇总。
   */
  private visibleSourceRows(): SearchSourceRow[] {
    const rows: SearchSourceRow[] = this.vm.sources;
    if (rows.length <= SOURCE_PANEL_MAX_ROWS) {
      return rows;
    }
    const shown: SearchSourceRow[] = [];
    for (let i = 0; i < rows.length && shown.length < SOURCE_PANEL_MAX_ROWS; i++) {
      if (rows[i].status === SearchSourceStatus.FAILED) {
        shown.push(rows[i]);
      }
    }
    for (let i = rows.length - 1; i >= 0 && shown.length < SOURCE_PANEL_MAX_ROWS; i--) {
      if (shown.indexOf(rows[i]) < 0) {
        shown.push(rows[i]);
      }
    }
    return shown;
  }

  /** 搜索收尾：刷新列表 + 收面板 + 一次汇总提示 */
  private onSearchFinished(summary: SearchSummary): void {
    this.syncResults();
    this.showSourcePanel = false;
    if (summary.state === SearchState.CANCELLED) {
      ToastHelper.short('已取消搜索');
      return;
    }
    ToastHelper.short(summary.summaryText());
  }

  /** 读搜索历史（异步，失败只记日志；VM 内部已兜底） */
  private loadHistory(): void {
    this.vm.loadHistory().catch((raw: ESObject): void => {
      console.warn('[SearchPage] 读取历史失败: ' + `${raw}`);
    });
  }

  /** 发起搜索：关键字为空给提示，不打扰 ViewModel */
  private doSearch(word: string): void {
    const trimmed: string = word.trim();
    if (trimmed.length === 0) {
      ToastHelper.short('请输入搜索关键字');
      return;
    }
    this.showSourcePanel = false;
    const task: Promise<SearchSummary> = this.vm.search(trimmed, this.searchGroup, this.scopeSourceUrls);
    // search() 开头的 resetRunState 会清空 vm.results；必须紧接着把空列表同步到 UI，
    // 否则上一轮的书会留在新一轮列表里 —— 搜 A 再搜 B 仍看到 A 的结果（V9 串台）。
    // 同步放在 search() 之后：它内部到第一个 await 前已完成清空，这里拿到的一定是空表。
    this.syncResults();
    task.then((): void => {
      // 收尾提示由 PageSearchListener.onSearchFinished 负责，这里只兜底同步一次
      this.syncResults();
    }).catch((raw: ESObject): void => {
      console.error('[SearchPage] 搜索异常: ' + `${raw}`);
    });
  }

  /** 搜索框输入变化（已防抖）：只做「清空时回初始态」这一件事，不自动搜索 */
  private handleQueryChange(event: SearchQueryEvent): void {
    if (event.query.length === 0 && event.source === SearchChangeSource.CLEAR) {
      this.vm.reset();
      this.showSourcePanel = false;
      this.syncResults();
    }
  }

  /** 回车/搜索键：立刻搜 */
  /** 读可选分组（搜索范围选择用；失败静默 —— 范围是增强，不该挡住搜索） */
  private loadGroupOptions(): void {
    this.vm.listSourceGroups().then((groups: string[]): void => {
      this.groupOptions = groups;
      this.rebuildScopeItems();
    }).catch((): void => {
      this.groupOptions = [];
      this.rebuildScopeItems();
    });
  }

  /**
   * 点「范围」入口。
   * 弹窗是条件挂载的：打开那一刻 items 是什么，面板就固定显示什么，
   * 之后 sourceOptions 异步加载完也不会刷新。所以必须先加载完再打开。
   */
  private openScopeSheet(): void {
    // 搜索中切范围：先停掉在飞的几千个源，否则「加载全量书源 + 搜索并发」
    // 会叠爆内存导致卡死/闪退。选中范围后再按新范围重搜。
    if (this.vm.isSearching()) {
      this.resumeAfterScope = this.query.trim().length > 0;
      this.vm.cancel();
      this.syncResults();
      ToastHelper.short('已暂停搜索，选好范围后自动重搜');
    }
    // 弹窗条件挂载，打开那一刻 items 是什么就固定显示什么，
    // 必须先把书源加载完再打开，否则过滤框输入时检索不到书源。
    if (this.sourceOptions.length === 0 && !this.sourceOptionsLoading) {
      this.sourceOptionsLoading = true;
      ToastHelper.short('正在载入书源…');
      this.vm.listEnabledSourceOptions().then((options: SourceOption[]): void => {
        this.sourceOptions = options;
        this.sourceOptionsLoading = false;
        this.rebuildScopeItems();
        this.showScopeSheet = true;
      }).catch((): void => {
        this.sourceOptionsLoading = false;
        this.rebuildScopeItems();
        this.showScopeSheet = true;
      });
      return;
    }
    this.rebuildScopeItems();
    this.showScopeSheet = true;
  }

  /** 当前范围显示文案 */
  private scopeLabel(): string {
    if (this.scopeSourceUrls.length === 1) {
      const url: string = this.scopeSourceUrls[0];
      for (let i = 0; i < this.sourceOptions.length; i++) {
        if (this.sourceOptions[i].url === url) {
          return `书源：${this.sourceOptions[i].name}`;
        }
      }
      return '书源：1 个';
    }
    if (this.scopeSourceUrls.length > 1) {
      return `书源：${this.scopeSourceUrls.length} 个`;
    }
    return this.searchGroup.length === 0 ? '全部书源' : `分组：${this.searchGroup}`;
  }

  /**
   * 重建范围选项缓存：第一项「全部书源」，然后分组，然后具体书源。
   * id 前缀区分类型：group:<分组名> / source:<书源URL>；空串 = 全搜。
   * 只在分组/书源列表变化时调用，不在 build 路径上（几千项每次重建会卡）。
   */
  private rebuildScopeItems(): void {
    const list: SheetActionItem[] = [];
    list.push({ id: '', title: '全部书源', description: '搜索所有启用书源（默认）' });
    const groupCount: number = this.groupOptions.length;
    const sourceCount: number = this.sourceOptions.length;
    // 书源始终放进候选集：默认视图由 BottomSheet 过滤掉（只显示分组），
    // 用户在过滤框输入时才能同时检索分组和书源。
    // 分组与书源交替排列，保证输入前的默认可见区里两类都有。
    const total: number = Math.max(groupCount, sourceCount);
    for (let i = 0; i < total; i++) {
      if (i < groupCount) {
        const g: string = this.groupOptions[i];
        list.push({ id: `group:${g}`, title: `分组：${g}`, description: '搜索该分组的启用书源' });
      }
      if (i < sourceCount) {
        const s: SourceOption = this.sourceOptions[i];
        list.push({ id: `source:${s.url}`, title: s.name, description: s.url });
      }
    }
    this.scopeSheetItems = list;
  }

  /** 选中范围：解析 id 前缀，组/源二选一（互斥） */
  private pickScope(id: string): void {
    this.searchGroup = '';
    this.scopeSourceUrls = [];
    if (id.startsWith('group:')) {
      this.searchGroup = id.substring('group:'.length);
    } else if (id.startsWith('source:')) {
      const url: string = id.substring('source:'.length);
      if (url.length > 0) {
        this.scopeSourceUrls = [url];
      }
    }
    this.showScopeSheet = false;
    ToastHelper.short(`搜索范围：${this.scopeLabel()}`);
    // 因切范围而中断过搜索 → 按新范围重搜（只搜选中的源，负载小）
    if (this.resumeAfterScope) {
      this.resumeAfterScope = false;
      if (this.query.trim().length > 0) {
        this.doSearch(this.query);
      }
    }
  }

  private handleSubmit(event: SearchQueryEvent): void {
    this.doSearch(event.query);
  }

  /** 点「取消」：搜索中中断在飞的源（已返回的结果保留）；不在搜索中则回初始态 */
  private handleCancel(): void {
    if (this.vm.isSearching()) {
      this.vm.cancel();
      this.syncResults();
      ToastHelper.short('已取消搜索');
      return;
    }
    this.vm.reset();
    this.showSourcePanel = false;
    this.syncResults();
  }

  /** 搜索框里点历史下拉的某一项：直接搜 */
  private handleHistoryPick(event: SearchHistoryEvent): void {
    this.query = event.keyword;
    this.doSearch(event.keyword);
  }

  /** 点历史 / 热词 chip */
  private pickWord(word: string): void {
    this.query = word;
    this.doSearch(word);
  }

  /** 点「清空历史」 */
  private handleHistoryClear(): void {
    this.vm.clearHistory().then((): void => {
      ToastHelper.short('已清空搜索历史');
    }).catch((raw: ESObject): void => {
      console.warn('[SearchPage] 清空历史失败: ' + `${raw}`);
    });
  }

  /** 点结果行：进书籍详情（BookInfoPage 从路由参数读 bookUrl） */
  private openBook(cell: SearchResultCell): void {
    const params: BookInfoRouteParams = {
      bookUrl: cell.bookUrl,
      origin: cell.origin,
      originName: cell.originName,
      name: cell.name,
      author: cell.author,
      coverUrl: cell.coverUrl,
      fromSearch: '1',
      sources: SearchResultCell.sourcesJson(cell.sources),
    };
    const options: router.RouterOptions = { url: BOOK_INFO_PAGE_URL, params: params };
    router.pushUrl(options).catch((raw: ESObject): void => {
      console.warn('[SearchPage] 打开详情页失败: ' + `${raw}`);
      ToastHelper.short(`暂时打不开详情页：${cell.name}`);
    });
  }

  /** 重试：拿当前关键字再搜一次 */
  private retry(): void {
    this.doSearch(this.vm.keyword.length > 0 ? this.vm.keyword : this.query);
  }

  /** 展开/收起每源状态面板 */
  private toggleSourcePanel(): void {
    this.showSourcePanel = !this.showSourcePanel;
  }

  /* ── 派生判定（全部读 ViewModel，页面不重算） ── */

  /** 是否显示历史/热词面板（还没开始搜时） */
  private showSuggest(): boolean {
    if (this.vm.state !== SearchState.IDLE) {
      return false;
    }
    return this.vm.historyWords.length > 0 || this.vm.hotWords.length > 0;
  }

  /** 是否显示进度区（搜过就显示，含搜索中 / 完成 / 取消） */
  private showProgress(): boolean {
    return this.vm.state !== SearchState.IDLE;
  }

  /** 每源状态面板是否可见：只由手动展开态决定（默认收起，搜索中也不自动展开） */
  private sourcesVisible(): boolean {
    if (this.vm.sources.length === 0) {
      return false;
    }
    return this.showSourcePanel;
  }

  /** 搜索中是否可取消 */
  private canCancel(): boolean {
    return this.vm.isSearching();
  }

  /** 进度百分比（0..100），供 Progress 组件 */
  private progressPercent(): number {
    if (this.vm.totalSources <= 0) {
      return 0;
    }
    const percent: number = Math.round(this.vm.finishedSources * 100 / this.vm.totalSources);
    if (percent < 0) {
      return 0;
    }
    return percent > 100 ? 100 : percent;
  }

  /** 各状态计数文案：「成功 8 · 空 2 · 失败 1」 */
  private countsText(): string {
    if (this.vm.totalSources <= 0) {
      return '';
    }
    return `成功 ${this.vm.successCount} · 空 ${this.vm.emptyCount} · 失败 ${this.vm.failedCount}`;
  }

  /** 每源状态面板折叠按钮文案 */
  private sourcePanelToggleText(): string {
    return this.showSourcePanel ? `${TEXT_SOURCE_PANEL} ▴` : `${TEXT_SOURCE_PANEL} ▾`;
  }

  /** 空态/错误态：有错误文案或全部失败时画错误态（带重试），否则画空态 */
  private emptyState(): LoadingState {
    if (this.vm.errorText.length > 0) {
      return LoadingState.ERROR;
    }
    if (this.vm.totalSources > 0 && this.vm.failedCount === this.vm.totalSources) {
      return LoadingState.ERROR;
    }
    return LoadingState.EMPTY;
  }

  /** 加载态文案：「正在搜索 12/20 源…」 */
  private loadingText(): string {
    return `正在搜索 ${this.vm.finishedSources}/${this.vm.totalSources} 源…`;
  }

  /** 错误态详情：失败源清单 */
  private errorDetail(): string {
    if (this.vm.failedSources.length === 0) {
      return '';
    }
    return '失败书源：' + this.vm.failedSources.join('、');
  }

  /** 是否该画结果列表 */
  private showResultList(): boolean {
    return this.resultSource.size() > 0 || this.vm.hasResults();
  }

  /* ── 取色（一律走 token，禁硬编码色值） ── */

  /** 每源状态圆点颜色 */
  private sourceStatusColor(row: SearchSourceRow): number {
    if (row.status === SearchSourceStatus.SUCCESS) {
      return this.colors.primary;
    }
    if (row.status === SearchSourceStatus.FAILED) {
      return this.colors.error;
    }
    if (row.status === SearchSourceStatus.RUNNING) {
      return this.colors.tertiary;
    }
    return this.colors.onSurfaceVariant;
  }

  /** 每源状态圆点字形：排队中是空心点，其余实心点 */
  private sourceStatusDot(row: SearchSourceRow): string {
    return row.status === SearchSourceStatus.PENDING ? DOT_PENDING : DOT_SETTLED_OR_RUNNING;
  }

  /** 进度条颜色：取消态灰掉，完成态主色，搜索中第三色 */
  private progressColor(): number {
    if (this.vm.state === SearchState.CANCELLED) {
      return this.colors.onSurfaceVariant;
    }
    if (this.vm.state === SearchState.FINISHED) {
      return this.colors.primary;
    }
    return this.colors.tertiary;
  }

  /** 次要文字色（onSurfaceVariant + 62%） */
  private secondaryTextColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurfaceVariant, SECONDARY_TEXT_OPACITY);
  }

  /** 结果行封面占位底色（按书名散列到容器色 token，避免一片同色） */
  private coverTint(cell: SearchResultCell): number {
    const name: string = cell.name;
    let hash: number = 0;
    for (let i = 0; i < name.length; i++) {
      hash = (hash * 31 + name.charCodeAt(i)) | 0;
    }
    const index: number = Math.abs(hash) % COVER_TINT_COUNT;
    if (index === 0) {
      return this.colors.primaryContainer;
    }
    if (index === 1) {
      return this.colors.secondaryContainer;
    }
    if (index === 2) {
      return this.colors.tertiaryContainer;
    }
    return this.colors.surfaceContainerHighest;
  }

  /** 封面占位字色 */
  private coverInitialColor(): number {
    return this.colors.onSurfaceVariant;
  }

  /** 来源徽标文字色 */
  private badgeTextColor(): number {
    return this.colors.onPrimaryContainer;
  }

  /** 来源徽标底色 */
  private badgeBackground(): number {
    return this.colors.primaryContainer;
  }

  /** chip 底色 */
  private chipBackground(): number {
    return this.colors.surfaceContainerHigh;
  }

  /** 历史 chip 文字色 */
  private chipTextColor(): number {
    return this.colors.onSurface;
  }

  /** 热词 chip 文字色（用主色与历史区分） */
  private hotChipTextColor(): number {
    return this.colors.primary;
  }

  /** 结果行阴影色 */
  private rowShadowColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, SHADOW_OPACITY);
  }

  /* ═══════════ UI 片段（纯声明，无逻辑） ═══════════ */

  /** 未搜索时的历史 / 热词面板 */
  /**
   * 结果过滤条（对照上游 SearchScreen）：
   * 全部 / 小说 / 有声 / 漫画 类型筛选 + 精确搜索开关。
   * 上游还有网格布局切换与内容质量检测，这里未实现（见 SKILL 待办）。
   */
  @Builder
  filterBar() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(FILTER_TYPES, (label: string, i: number) => {
          Text(label)
            .fontSize(SUBTITLE_FONT_SIZE)
            .fontColor(this.vm.typeFilter === FILTER_VALUES[i] ? this.colors.onPrimary
              : this.colors.onSurfaceVariant)
            .height(CHIP_HEIGHT)
            .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H })
            .borderRadius(MD3_RADIUS_FULL)
            .backgroundColor(this.vm.typeFilter === FILTER_VALUES[i] ? this.colors.primary
              : this.chipBackground())
            .onClick((): void => {
              this.vm.typeFilter = FILTER_VALUES[i];
              this.refreshResultSource();
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (label: string) => `f-${label}`)
        Row({ space: 2 }) {
          Text('精确')
            .fontSize(SUBTITLE_FONT_SIZE)
            .fontColor(this.vm.precisionSearch ? this.colors.onPrimary : this.colors.onSurfaceVariant)
          if (this.vm.precisionSearch) {
            HIcon({ name: 'checkmark', iconSize: SUBTITLE_FONT_SIZE,
              color: this.colors.onPrimary })
          }
        }
        .height(CHIP_HEIGHT)
        .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H })
        .borderRadius(MD3_RADIUS_FULL)
        .backgroundColor(this.vm.precisionSearch ? this.colors.primary : this.chipBackground())
        .onClick((): void => {
          this.vm.precisionSearch = !this.vm.precisionSearch;
          this.refreshResultSource();
        })
        .hoverEffect(HoverEffect.Highlight)
      }
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(CHIP_HEIGHT + 8)
    .margin({ bottom: 4 })
  }

  /** 过滤条件变化后重建列表数据源（低频操作，允许整表重建） */
  private refreshResultSource(): void {
    this.resultSource.setCells(this.vm.filteredResults());
    this.syncedResultCount = this.vm.results.length;
  }

  @Builder
  suggestPanel() {
    Column() {
      if (this.vm.historyWords.length > 0) {
        Row() {
          Text(TEXT_HISTORY)
            .layoutWeight(1)
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.onSurfaceVariant)

          Text(TEXT_CLEAR)
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.primary)
            .constraintSize({ minHeight: MD3_TOUCH_TARGET_MIN })
            .padding({ left: ROW_GAP, right: ROW_GAP })
            .onClick(() => {
              this.handleHistoryClear();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .height(MD3_TOUCH_TARGET_MIN)
        .alignItems(VerticalAlign.Center)

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.vm.historyWords, (word: string) => {
            Text(word)
              .fontSize(SUBTITLE_FONT_SIZE)
              .fontColor(this.chipTextColor())
              .height(CHIP_HEIGHT)
              .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H })
              .backgroundColor(this.chipBackground())
              .borderRadius(MD3_RADIUS_FULL)
              .margin({ right: ROW_GAP, bottom: ROW_GAP })
              .onClick(() => {
                this.pickWord(word);
              })
              .hoverEffect(HoverEffect.Highlight)
          }, (word: string) => `h-${word}`)
        }
        .width('100%')
      }

      if (this.vm.hotWords.length > 0) {
        Text(TEXT_HOT_WORD)
          .width('100%')
          .fontSize(SECTION_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: ROW_GAP, bottom: ROW_GAP })

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.vm.hotWords, (word: string) => {
            Text(word)
              .fontSize(SUBTITLE_FONT_SIZE)
              .fontColor(this.hotChipTextColor())
              .height(CHIP_HEIGHT)
              .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H })
              .backgroundColor(this.chipBackground())
              .borderRadius(MD3_RADIUS_FULL)
              .margin({ right: ROW_GAP, bottom: ROW_GAP })
              .onClick(() => {
                this.pickWord(word);
              })
              .hoverEffect(HoverEffect.Highlight)
          }, (word: string) => `hot-${word}`)
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: ROW_GAP })
    .alignItems(HorizontalAlign.Start)
  }

  /** 进度区：已完成源数/总数 + 状态 + 取消 + 进度条 + 各状态计数 + 面板折叠 */
  @Builder
  progressBar() {
    Column() {
      Row() {
        Text(this.vm.progressText())
          .layoutWeight(1)
          .fontSize(PROGRESS_FONT_SIZE)
          .fontColor(this.progressColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Text(this.vm.stateText())
          .fontSize(PROGRESS_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .margin({ right: ROW_GAP })

        if (this.canCancel()) {
          Text(TEXT_CANCEL)
            .fontSize(PROGRESS_FONT_SIZE)
            .fontColor(this.colors.error)
            .constraintSize({ minHeight: MD3_TOUCH_TARGET_MIN })
            .padding({ left: ROW_GAP, right: ROW_GAP })
            .onClick(() => {
              this.handleCancel();
            })
            .hoverEffect(HoverEffect.Highlight)
        }

        if (this.vm.sources.length > 0) {
          Text(this.sourcePanelToggleText())
            .fontSize(PROGRESS_FONT_SIZE)
            .fontColor(this.colors.primary)
            .constraintSize({ minHeight: MD3_TOUCH_TARGET_MIN })
            .padding({ left: ROW_GAP })
            .onClick(() => {
              this.toggleSourcePanel();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Progress({ value: this.progressPercent(), total: 100, type: ProgressType.Linear })
        .color(this.progressColor())
        .backgroundColor(this.colors.surfaceVariant)
        .height(PROGRESS_BAR_HEIGHT)
        .width('100%')

      Text(this.countsText())
        .width('100%')
        .fontSize(BADGE_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 4 })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: ROW_GAP })
    .alignItems(HorizontalAlign.Start)
  }

  /** 每源状态面板（失败原因就在行尾，随每源结束实时刷新） */
  @Builder
  sourcePanel() {
    Scroll() {
      Column() {
        ForEach(this.visibleSourceRows(), (row: SearchSourceRow) => {
          MdListItem({
            title: row.name,
            subtitle: row.statusText(),
            iconText: this.sourceStatusDot(row),
            iconColor: this.sourceStatusColor(row),
            value: row.detailText(),
            showDivider: true,
            colors: this.colors,
          })
        }, (row: SearchSourceRow) => `${row.url}#${row.status}#${row.bookCount}`)
      }
      .width('100%')
    }
    .width('100%')
    .constraintSize({ maxHeight: SOURCE_PANEL_MAX_HEIGHT })
    .scrollBar(BarState.Auto)
    .backgroundColor(this.colors.surfaceContainer)
    .borderRadius(MD3_RADIUS_MEDIUM)
    .margin({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: ROW_GAP })
  }

  /** 单条结果行：封面 / 书名 / 作者·分类·字数 / 来源徽标 / 最新章节 */
  @Builder
  resultRow(cell: SearchResultCell) {
    Row() {
      // 封面：有 URL 用 BookCoverView（onError 自动回首字）；无 URL 保持原自绘占位
      if (cell.coverUrl.length > 0) {
        BookCoverView({
          url: cell.coverUrl, title: cell.name, colors: this.colors,
          coverWidth: COVER_WIDTH, coverHeight: COVER_HEIGHT,
          // 与详情页封面共享同一个 id（bookUrl），Static 只做透明度过渡。
          sharedId: cell.bookUrl
        })
      } else {
        Stack() {
          Text(cell.coverInitial())
            .fontSize(COVER_INITIAL_FONT_SIZE)
            .fontColor(this.coverInitialColor())
        }
        .width(COVER_WIDTH)
        .height(COVER_HEIGHT)
        .backgroundColor(this.coverTint(cell))
        .borderRadius(COVER_RADIUS)
      }

      Column() {
        Row() {
          Text(cell.name)
            .layoutWeight(1)
            .fontSize(TITLE_FONT_SIZE)
            .fontColor(this.colors.onSurface)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          if (cell.inShelf) {
            Text(TEXT_SHELF_BADGE)
              .fontSize(BADGE_FONT_SIZE)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ left: ROW_GAP })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(cell.subtitle())
          .width('100%')
          .fontSize(SUBTITLE_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })

        Row() {
          Text(cell.originBadge())
            .fontSize(BADGE_FONT_SIZE)
            .fontColor(this.badgeTextColor())
            .height(BADGE_HEIGHT)
            .padding({ left: BADGE_PADDING_H, right: BADGE_PADDING_H })
            .backgroundColor(this.badgeBackground())
            .borderRadius(MD3_RADIUS_FULL)
            .margin({ right: ROW_GAP })

          Text(cell.lastChapterText())
            .layoutWeight(1)
            .fontSize(CHAPTER_FONT_SIZE)
            .fontColor(this.secondaryTextColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 4 })
      }
      .layoutWeight(1)
      .height(COVER_HEIGHT)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: ROW_GAP * 1.5 })
    }
    .width('100%')
    .padding(ROW_PADDING)
    .borderRadius(MD3_RADIUS_LARGE)
    .backgroundColor(this.colors.surfaceContainerLow)
    .shadow({
      radius: MD3_ELEVATION_LEVEL1,
      color: this.rowShadowColor(),
      offsetX: 0,
      offsetY: MD3_ELEVATION_LEVEL1,
    })
    // 第二层④：搜索结果卡片按压反馈。卡片面积大，缩放比按钮更轻（0.98），避免整卡过冲。
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .onClick(() => {
      this.openBook(cell);
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /** 结果列表（LazyForEach + 数据源：长列表只构建可见项） */
  @Builder
  resultList() {
    List({ space: ROW_GAP }) {
      LazyForEach(this.resultSource, (cell: SearchResultCell) => {
        ListItem() {
          this.resultRow(cell)
        }
        .accessibilityGroup(true)
        // key 必须**唯一**：LazyForEach 遇到重复 key 会复用错项、渲染错乱，
        // 部分版本直接抛异常闪退。这里用与去重完全一致的 mergeKey（书名+作者），
        // 才是「一个 cell 一个 key」的保证。
        // 之前用 origin#bookUrl 是不唯一的：多个 cell 可能共享同一 bookUrl
        // （同一详情地址被多源共用，或源没返回地址时都为空串）。
      }, (cell: SearchResultCell) => `${cell.mergeKey()}#${cell.coverUrl}#${cell.inShelf ? 1 : 0}`)
    }
    .layoutWeight(1)
    .width('100%')
    // 每项都带封面图：默认缓存太小，滚动时上下刚露头的项被反复销毁重建，
    // Image 要重新走一次解码。缓存 4 项足够（每张按 sourceSize 解码后仅 ~135KB）。
    .cachedCount(4)
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: ROW_GAP })
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring)
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Column() {
      // 后台 WebView 宿主：searchUrl 里带 webView:true 的书源需要它渲染动态页面，
      // 没挂这个组件时 WebViewFetcher 拿不到渲染器，那些源只能降级成静态请求
      HiddenWebViewHost()
      // ① 搜索条（防抖 / 清空 / 取消 / 历史下拉都由组件自带）
      Column() {
        SearchBar({
          query: $query,
          placeholder: TEXT_PLACEHOLDER,
          history: this.vm.historyWords,
          historyTitle: TEXT_HISTORY,
          maxHistory: SEARCH_BAR_HISTORY_SHOWN,
          debounceMs: SEARCH_BAR_DEBOUNCE_MS,
          showHistory: true,
          showHistoryClear: true,
          autoFocus: false,
          onQueryChange: (e: SearchQueryEvent) => {
            this.handleQueryChange(e);
          },
          onSubmit: (e: SearchQueryEvent) => {
            this.handleSubmit(e);
          },
          onCancel: () => {
            this.handleCancel();
          },
          onHistoryPick: (e: SearchHistoryEvent) => {
            this.handleHistoryPick(e);
          },
          onHistoryClear: () => {
            this.handleHistoryClear();
          },
          colors: this.colors,
        })
      }
      .width('100%')
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING })

      // ①-b 搜索范围：始终显示（默认全搜；第一次点开时才懒加载书源列表，
      // 不能用 sourceOptions.length 做显示条件——没加载时永远为 0，入口出不来）
      Row() {
        Text('范围')
          .fontSize(SUBTITLE_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)
        Text(this.scopeLabel())
          .fontSize(SUBTITLE_FONT_SIZE)
          .fontColor(this.colors.primary)
          .layoutWeight(1)
          .textAlign(TextAlign.End)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 6, bottom: 2 })
      .onClick((): void => {
        this.openScopeSheet();
      })
      .hoverEffect(HoverEffect.Highlight)

      // ② 未搜索时的历史 / 热词
      if (this.showSuggest()) {
        this.suggestPanel()
      }

      // ③ 进度区（已完成源数/总数 + 取消按钮）
      if (this.showProgress()) {
        this.progressBar()
      }

      // ④ 每源状态面板（默认收起，点进度区「书源状态 ▾」展开）
      if (this.sourcesVisible()) {
        this.sourcePanel()
      }

      // ④-b 结果过滤条（有结果才出现，避免空态页多一条无意义控件）
      if (this.vm.results.length > 0) {
        this.filterBar()
      }

      // ⑤ 主体：加载态 / 空态·错误态 / 结果列表
      if (this.vm.shouldShowLoading()) {
        Column() {
          LoadingView({
            state: LoadingState.LOADING,
            message: this.loadingText(),
            colors: this.colors,
          })
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.vm.shouldShowEmpty()) {
        Column() {
          LoadingView({
            state: this.emptyState(),
            message: this.vm.emptyText(),
            detail: this.errorDetail(),
            retryText: TEXT_RETRY,
            showRetry: true,
            actionText: TEXT_RETRY,
            onRetry: () => {
              this.retry();
            },
            onAction: () => {
              this.retry();
            },
            colors: this.colors,
          })
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.showResultList()) {
        this.resultList()
      } else {
        // 初始态：等用户输入（历史/热词已在上面）
        Blank()
      }

      // 搜索范围选择：必须条件挂载。
      // 常驻挂载时 bindSheet 的 sheetBody builder 只在首次构建时绑定，
      // 之后 @Prop items/filterable 变化不会让面板内容刷新 —— 真机症状是
      // 弹窗只有标题和 X，内容区完全空白（过滤框也不见）。项目其它 BottomSheet
      // 都是条件挂载，这里改成每次打开新建组件，所有入参必是当下值。
      if (this.showScopeSheet) {
        BottomSheet({
          show: true,
          title: '搜索范围',
          sheetHeight: SCOPE_SHEET_HEIGHT,
          showClose: true,
          colors: this.colors,
          filterable: true,
          filterPlaceholder: '搜索分组 / 书源',
          maxResults: 20,
          items: this.scopeSheetItems,
          onItemClick: (id: string): void => {
            this.pickScope(id);
          },
          onClose: (): void => {
            this.showScopeSheet = false;
          },
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
    .alignItems(HorizontalAlign.Start)
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }
}
