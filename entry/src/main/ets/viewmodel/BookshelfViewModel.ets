/**
 * 书架页 ViewModel —— **一切会算错的逻辑都在这里**
 *
 * 迁移自 legado:
 *   · ui/main/bookshelf/BookshelfViewModel.kt（62 KB：分组/排序/搜索/多选/批量中间态）
 *   · ui/main/bookshelf/BookShelfItem.kt（书架行投影 + 派生属性：未读章数、标签、封面选择）
 *   · data/repository/BookshelfRepository.kt 的 sortBooks（已在 data/repository/BookRepository 落地）
 *
 * 为什么逻辑必须写在这个文件里（见 docs/UI-layer-verification-limits.md）：
 *   本工程的 ArkTS 检查器会把 `build() { … }` 整个清空，build() 内的代码零类型检查。
 *   所以排序 / 过滤 / 分页 / 进度换算 / 多选集合一律写成**普通 class 方法**：
 *   它们能被真正类型检查，也能被 ohos-typescript 转译后在 Node 里跑断言
 *   （验证脚本：`entry/src/test/bookshelf_viewmodel_test.js`）。
 *   页面（pages/BookshelfPage.ets）只剩属性绑定与事件转发。
 *
 * 与 Kotlin 侧的差异：
 *   · StateFlow / combine 的响应式推导 → **扁平字段 + 显式 rebuild**。ArkUI 的 @Observed 只观察
 *     顶层字段的新值，嵌套对象改内层不触发重绘，所以 cell 列表整体重建（rebuildVisible），
 *     不做「改 cell 里的一个 bool」的局部刷新；多选切换同理。
 *   · flow* 多路 Flow 并发 → 单次 `queryShelf` 查询 + 内存排序/过滤（keyword 走内存，不查库）。
 *   · 分组（book_groups 表）本次 P1 没有 DAO，所以**分组实体由外部注入**（setGroups）；
 *     本类只负责把「内置分组 + 自定义分组 + 书数」折算成 tabs。
 *   · 私密（isPrivate）/ 分组掩码两套语义照 repository：
 *       setBooksHidden      → 私密。隐藏后从公开书架消失（本地立即移除，不再 queryShelf）。
 *       hideBooksFromGroup  → 从某个自定义分组摘掉（清 `group` 位）。只有当前正看这个分组时才移出列表。
 *   · legado 的 seriesId 收纳（文件夹）不在本次范围：cell 保留了 seriesId/seriesOrder 透传，
 *     折叠逻辑留给后续任务。
 */
import { BookRepository, ShelfFilter, ShelfQuery, ShelfSort } from '../data/repository/BookRepository';
import { ReadRecordRepository } from '../data/repository/ReadRecordRepository';
import { ReadRecord } from '../core/ReadRecord';
import { DateUtils } from '../utils/DateUtils';
import { BookShelfItem, GroupBookCount } from '../data/dao/BookDao';
import {
  Book,
  BOOK_TYPE_AUDIO,
  BOOK_TYPE_IMAGE,
  BOOK_TYPE_LOCAL,
  BOOK_TYPE_UPDATE_ERROR,
  BOOK_TYPE_VIDEO,
} from '../core/Book';
import {
  BookGroup,
  BOOK_GROUP_ID_ALL,
  BOOK_GROUP_ID_AUDIO,
  BOOK_GROUP_ID_ERROR,
  BOOK_GROUP_ID_LOCAL,
  BOOK_GROUP_ID_MANGA,
  BOOK_GROUP_ID_READ_FINISHED,
  BOOK_GROUP_ID_READING,
  BOOK_GROUP_ID_TEXT,
  BOOK_GROUP_ID_UNREAD,
  BOOK_GROUP_ID_VIDEO,
} from '../core/BookGroup';
import { StringUtils } from '../utils/StringUtils';
import { PREF_SHELF_LAYOUT_MODE } from '../utils/AppPrefs';
import { BookInfoViewModel } from './BookInfoViewModel';
import { ChapterRepository } from '../data/repository/ChapterRepository';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';

/* ═══════════════════════ 常量 ═══════════════════════ */

/** 网格最小列数：窄屏（折叠屏外屏 / 小屏手机）也至少两列 */
export const SHELF_GRID_MIN_COLUMNS: number = 2;
/** 网格最大列数：平板横屏封顶，再多封面就过小 */
export const SHELF_GRID_MAX_COLUMNS: number = 8;
/** 网格单列封面宽度（vp），决定「一行放几本」 */
export const SHELF_GRID_COVER_WIDTH: number = 96;
/** 网格列间距（vp） */
export const SHELF_GRID_GAP: number = 8;
/** 网格左右页面内边距（vp），两侧合计 */
export const SHELF_GRID_SIDE_PADDING: number = 16;
/** 封面占位底色有几种（页面把它映射到 primary/secondary/tertiary/… 的容器色 token） */
export const SHELF_COVER_TINT_COUNT: number = 4;
/** 空态文案：书架真的一本书都没有 */
export const SHELF_EMPTY_TEXT: string = '书架还是空的';
/** 空态文案：搜索没有命中 */
export const SHELF_EMPTY_SEARCH_TEXT: string = '没有匹配的书';
/** 空态文案：筛选条（在读/未读…）没有命中 */
export const SHELF_EMPTY_FILTER_TEXT: string = '这个筛选下没有书';

/** 排序循环顺序：与 legado 书架「排序方式」下拉顺序一致 */
const SHELF_SORT_CYCLE: number[] = [
  ShelfSort.DUR_CHAPTER_TIME,
  ShelfSort.LATEST_CHAPTER_TIME,
  ShelfSort.LATEST_OR_DUR,
  ShelfSort.NAME,
  ShelfSort.AUTHOR,
  ShelfSort.ORDER,
];

/** 内置分组 tab 的静态定义（title 取自 BOOK_GROUP_ID_* 的语义；不依赖 context） */
class BuiltInGroupDef {
  groupId: number = 0;
  title: string = '';

  constructor(groupId: number, title: string) {
    this.groupId = groupId;
    this.title = title;
  }
}

/** 书架顶部默认展示的内置分组（顺序即 tab 顺序） */
const SHELF_BUILT_IN_GROUPS: BuiltInGroupDef[] = [
  new BuiltInGroupDef(BOOK_GROUP_ID_ALL, '全部书籍'),
  new BuiltInGroupDef(BOOK_GROUP_ID_LOCAL, '本地'),
  new BuiltInGroupDef(BOOK_GROUP_ID_AUDIO, '音频'),
  new BuiltInGroupDef(BOOK_GROUP_ID_MANGA, '漫画'),
  new BuiltInGroupDef(BOOK_GROUP_ID_TEXT, '小说'),
  new BuiltInGroupDef(BOOK_GROUP_ID_VIDEO, '视频'),
  new BuiltInGroupDef(BOOK_GROUP_ID_UNREAD, '未读'),
  new BuiltInGroupDef(BOOK_GROUP_ID_READING, '在读'),
  new BuiltInGroupDef(BOOK_GROUP_ID_READ_FINISHED, '已读完'),
  new BuiltInGroupDef(BOOK_GROUP_ID_ERROR, '更新失败'),
];

/** 书架布局模式（legado 的 bookshelfLayoutMode：0 = 列表，1 = 网格；这里枚举独立表达） */
export enum ShelfLayoutMode {
  GRID = 0,
  LIST = 1,
}

/**
 * 书架偏好读写端口。
 *
 * 页面注入 AppPrefs（基于 preferences 落盘），ViewModel 只依赖这个接口：
 * 既能持久化布局，又不把 UIAbilityContext / @kit.ArkData 带进纯逻辑层，
 * Node 断言可直接用内存实现验证「修改 → 落盘 → 冷启动读回」。
 */
export interface ShelfPrefsPort {
  getNumber(key: string, def: number): Promise<number>;
  setNumber(key: string, value: number): Promise<void>;
}

/* ═══════════════════════ 书架单元（UI 直接绑定的扁平视图模型） ═══════════════════════ */

/**
 * 一格的展示数据。全部字段扁平、全部是基本类型：
 * ArkUI 的 @Observed 不会观察嵌套对象的内层字段，扁平才能在整体重建时一次性刷新。
 * 颜色不在这里：VM 只给 `coverTintIndex`，页面按主题 token 取色（禁硬编码色值）。
 */
export class ShelfBookCell {
  /** 身份（books 表主键） */
  bookUrl: string = '';
  name: string = '';
  author: string = '';
  /** 书源名 / 本地文件名 */
  originName: string = '';
  /** 展示用封面（自定义封面优先）；空串表示无封面 → 用 coverInitial + 底色占位 */
  coverUrl: string = '';
  /**
   * 书源封面（不掺自定义封面）。
   * 单独留一份是为了「优先自定义封面」开关关掉时能退回它 ——
   * 只存合并后的 coverUrl 就没法反选了。
   */
  originCoverUrl: string = '';
  /** 无封面时的占位字（书名首字） */
  coverInitial: string = '';
  /** 占位底色下标 0..SHELF_COVER_TINT_COUNT-1（页面映射到 token） */
  coverTintIndex: number = 0;
  /** 标签行（customTag + kind + 字数，已去重，' · ' 连接） */
  tagText: string = '';
  /** 当前阅读章名 */
  durChapterTitle: string = '';
  /** 最新章节名 */
  latestChapterTitle: string = '';
  /** 字数（书源给的字符串，如 "120万字"） */
  wordCount: string = '';
  /** 目录总数 */
  totalChapterNum: number = 0;
  /** 当前章索引（0 基） */
  durChapterIndex: number = 0;
  /** 未读章数 = max(total - index - 1, 0) */
  unreadChapterNum: number = 0;
  /** 阅读进度百分比 0..100 */
  progressPercent: number = 0;
  /** 进度文案，如 "32%"；totalChapterNum 为 0 时是空串（不画进度） */
  progressText: string = '';
  /** 是否已有阅读进度（决定要不要画进度条） */
  hasProgress: boolean = false;
  /** 是否已读到最后一章 */
  isFinished: boolean = false;
  /** 是否有新章（lastCheckCount > 0） */
  isNew: boolean = false;
  /** 多选态是否被选中 */
  isSelected: boolean = false;
  isLocal: boolean = false;
  isAudio: boolean = false;
  isImage: boolean = false;
  isVideo: boolean = false;
  /** 更新失败（书源失效） */
  isUpError: boolean = false;
  canUpdate: boolean = true;
  /** 手动排序值（自定义排序用） */
  orderValue: number = 0;
  /** 最近阅读时间（毫秒） */
  durChapterTime: number = 0;
  /**
   * 本书累计阅读时长文案（如「3 小时 20 分」）；空串表示没读过或没取到。
   * 口径来自 readRecord 表，而 readRecord 是「设备 × 书名+作者」一条、
   * **没有 bookUrl**，所以只能按 书名+作者 去匹配，不是按书主键。
   */
  readTimeText: string = '';
  /** 最新章节时间（毫秒） */
  latestChapterTime: number = 0;
  /** 分组位掩码 */
  groupMask: number = 0;
  /** 收纳系列（透传，折叠留给后续任务） */
  seriesId: string = '';
  seriesOrder: number = 0;
}

/* ═══════════════════════ LazyForEach 数据源 ═══════════════════════ */

/**
 * ArkUI 的 `IDataSource` / `DataChangeListener` 是 ets-loader 的**全局内置声明**，
 * 本工程的类型检查集（.compiler/types）只覆盖 @ohos.* 模块层，没有这两个名字。
 * 因此按官方签名补一份同形接口（处理方式与 ui/AppDialog.ets 的 AppDialogController 一致：
 * 真机上框架注入/使用的是 ArkUI 的原始声明，结构一致即可直接传）。
 */
export interface ShelfDataChangeListener {
  onDataReloaded(): void;

  onDataAdd(index: number): void;

  onDataMove(from: number, to: number): void;

  onDataDelete(index: number): void;

  onDataChange(index: number): void;
}

export interface ShelfIDataSource {
  totalCount(): number;

  getData(index: number): ShelfBookCell;

  registerDataChangeListener(listener: ShelfDataChangeListener): void;

  unregisterDataChangeListener(listener: ShelfDataChangeListener): void;
}

/**
 * 书架列表数据源：包住 cell 数组，向 LazyForEach 派发变更。
 * 放在 ViewModel 层而不是页面里，是为了让它也能被类型检查和 Node 断言覆盖。
 */
export class ShelfBookDataSource implements ShelfIDataSource {
  private cells: ShelfBookCell[] = [];
  private listeners: ShelfDataChangeListener[] = [];

  constructor(cells: ShelfBookCell[] = []) {
    this.cells = cells;
  }

  totalCount(): number {
    return this.cells.length;
  }

  /** 越界返回空 cell（LazyForEach 在数据收缩的同一帧可能仍按旧索引取） */
  getData(index: number): ShelfBookCell {
    if (index < 0 || index >= this.cells.length) {
      return new ShelfBookCell();
    }
    return this.cells[index];
  }

  registerDataChangeListener(listener: ShelfDataChangeListener): void {
    if (this.listeners.indexOf(listener) >= 0) {
      return;
    }
    this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: ShelfDataChangeListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  /** 当前监听器数量（测试用：确认页面卸载后不泄漏） */
  listenerCount(): number {
    return this.listeners.length;
  }

  /** 只读快照（页面/测试取当前可见 cell） */
  snapshot(): ShelfBookCell[] {
    return this.cells.slice();
  }

  /** 整体替换（排序/过滤/多选后走这条） */
  setCells(cells: ShelfBookCell[]): void {
    this.cells = cells;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }

  /** 单格刷新（多选切换这类「只改一格」的场景） */
  notifyItemChanged(index: number): void {
    if (index < 0 || index >= this.cells.length) {
      return;
    }
    for (const listener of this.listeners) {
      listener.onDataChange(index);
    }
  }
}

/* ═══════════════════════ 分组 tab ═══════════════════════ */

/** 书架顶部分组项：内置分组（负 id）+ 自定义分组（正 id） */
export class ShelfGroupTab {
  groupId: number = 0;
  title: string = '';
  /** 书数角标；未知时是 -1（不画角标） */
  count: number = -1;
  isBuiltIn: boolean = true;

  constructor(groupId: number = 0, title: string = '', count: number = -1, isBuiltIn: boolean = true) {
    this.groupId = groupId;
    this.title = title;
    this.count = count;
    this.isBuiltIn = isBuiltIn;
  }
}

/* ═══════════════════════ ViewModel ═══════════════════════ */

/**
 * 书架 ViewModel。
 *
 * 用法（页面）：
 *   @State private vm: BookshelfViewModel = new BookshelfViewModel(repo);
 *   aboutToAppear() { this.vm.loadBooks(); }
 *   之后页面只读 vm.cells / vm.isLoading / vm.isEditMode 这些**扁平字段**，事件转发回 VM 方法。
 */
@Observed
export class BookshelfViewModel {

  /** 仓储；为 null 时（例如预览/测试）所有 DB 动作抛出明确错误，不静默 */
  private repository: BookRepository | null = null;

  /* ── 数据 ── */

  /** 当前分组/筛选条件下的全量书架投影（未过滤未排序） */
  books: BookShelfItem[] = [];
  /** 过滤 + 排序后的可见列表（UI 绑这个） */
  cells: ShelfBookCell[] = [];
  /** LazyForEach 数据源（cells 的包装） */
  dataSource: ShelfBookDataSource = new ShelfBookDataSource();
  /** 分组实体（外部注入：P1 没有 book_groups DAO） */
  groups: BookGroup[] = [];
  /** 顶部分组 tab（内置 + 自定义，含书数角标） */
  groupTabs: ShelfGroupTab[] = [];
  /** 系统分组书数（用于角标） */
  groupCounts: GroupBookCount[] = [];

  /* ── 查询态 ── */

  /** 当前分组：负值为内置虚拟分组，正值为自定义分组 */
  groupId: number = BOOK_GROUP_ID_ALL;
  /** 当前分组标题（页面顶部展示） */
  groupTitle: string = '全部书籍';
  /** 筛选条 */
  filter: ShelfFilter = ShelfFilter.ALL;
  /** 搜索关键字（本地内存过滤，不查库） */
  keyword: string = '';
  /** 搜索模式：true 时顶部输入框展开，且 filter 不可用（与 legado 交互一致） */
  searchMode: boolean = false;

  /* ── 排序 ── */

  /** 排序方式，取值见 ShelfSort 的 6 种 */
  bookSort: number = ShelfSort.DUR_CHAPTER_TIME;
  /** 是否降序 */
  sortDescending: boolean = true;

  /* ── 布局 ── */

  /** 网格 / 列表 */
  layout: ShelfLayoutMode = ShelfLayoutMode.GRID;
  /** 网格生效列数（随屏宽重算，见 setViewportWidth） */
  gridColumns: number = 3;

  /* ── 加载态 ── */

  isLoading: boolean = false;
  /** 加载错误文案，空串表示无错误 */
  loadError: string = '';
  /** 是否已经成功加载过一次（用于「第一次进来画 loading，之后静默刷新」） */
  loadedOnce: boolean = false;

  /* ── 多选 ── */

  isEditMode: boolean = false;
  /** 选中集合。用数组不用 Set：@Observed 观察的是顶层字段赋值，数组整体替换语义更明确 */
  selectedUrls: string[] = [];
  /** 选中数量（派生，随 rebuild 同步） */
  selectedCount: number = 0;
  /** 可见项是否已全选 */
  isAllSelected: boolean = false;

  /* ── 汇总 ── */

  /** 全量书数（未过滤） */
  totalCount: number = 0;
  /** 可见书数（过滤后） */
  visibleCount: number = 0;
  /** 是否空态 */
  isEmpty: boolean = false;
  /** 空态文案（按「搜索中 / 有筛选 / 真空」区分） */
  emptyText: string = SHELF_EMPTY_TEXT;

  constructor(repository: BookRepository | null = null) {
    this.repository = repository;
  }

  /* ═══════════ 依赖注入 ═══════════ */

  /** 运行期换仓储（页面在 DB 初始化完成后再塞进来） */
  attachRepository(repository: BookRepository): void {
    this.repository = repository;
  }

  hasRepository(): boolean {
    return this.repository !== null;
  }

  private requireRepository(): BookRepository {
    const repo: BookRepository | null = this.repository;
    if (repo === null) {
      throw new Error('BookshelfViewModel: 未注入 BookRepository，无法执行书架数据库操作');
    }
    return repo;
  }

  /* ═══════════ 加载 ═══════════ */

  /**
   * 加载书架：按「分组 + 筛选条」查库，关键字**不进 SQL**（本地内存过滤，见 rebuildVisible）。
   * repository.queryShelf 的优先级是 keyword > filter > groupId，这里 keyword 恒为空串，
   * 所以传进去的 filter/groupId 一定生效。
   */
  async loadBooks(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      const repo: BookRepository = this.requireRepository();
      const query: ShelfQuery = new ShelfQuery(this.groupId, '', this.filter);
      const items: BookShelfItem[] = await repo.queryShelf(query);
      // 先拉累计阅读时长（失败不影响书架），再投影成 cell
      await this.loadReadTimes();
      this.applyLoaded(items);
      this.loadedOnce = true;
    } catch (raw) {
      this.loadError = BookshelfViewModel.reasonOf(raw);
      this.books = [];
      this.totalCount = 0;
      this.rebuildVisible();
    } finally {
      this.isLoading = false;
    }
  }

  /**
   * 「书名#作者」→ 累计阅读时长（毫秒）。
   * readRecord 是按书名+作者记的（没有 bookUrl），所以书架只能按同样口径匹配。
   */
  private readTimeMap: Map<string, number> = new Map<string, number>();

  /** 本书累计阅读时长（毫秒），没记录返回 0 */
  private readTimeOf(name: string, author: string): number {
    const v: number | undefined = this.readTimeMap.get(`${name}#${author}`);
    return v === undefined ? 0 : v;
  }

  /**
   * 拉阅读记录并建索引。失败不抛 —— 阅读时长是附加信息，
   * 拿不到就不显示，不该让整个书架加载失败。
   */
  async loadReadTimes(): Promise<void> {
    try {
      const repo: ReadRecordRepository = ReadRecordRepository.fromProvider();
      const records: ReadRecord[] = await repo.getAllRecords();
      const map: Map<string, number> = new Map<string, number>();
      for (let i = 0; i < records.length; i++) {
        const r: ReadRecord = records[i];
        const key: string = `${r.bookName}#${r.bookAuthor}`;
        const old: number | undefined = map.get(key);
        map.set(key, (old === undefined ? 0 : old) + r.readTime);
      }
      this.readTimeMap = map;
    } catch (raw) {
      console.error('[BookshelfViewModel] 阅读时长加载失败: ' + `${raw}`);
    }
  }

  /** 重新加载（下拉刷新 / 批量操作后） */
  async refresh(): Promise<void> {
    await this.loadBooks();
  }

  /**
   * 拉系统分组书数（顶部 tab 的角标）。失败不影响书架主流程，所以自己吞掉异常并留日志。
   * 自定义分组的书数用 getUserGroupBookCount 逐组查（分组很多时由页面按需调用）。
   */
  async loadGroupCounts(): Promise<void> {
    const repo: BookRepository | null = this.repository;
    if (repo === null) {
      return;
    }
    try {
      const counts: GroupBookCount[] = await repo.getSystemGroupCounts();
      this.setGroupCounts(counts);
    } catch (raw) {
      console.warn('[BookshelfViewModel] 分组书数加载失败: ' + BookshelfViewModel.reasonOf(raw));
    }
  }

  /**
   * 落库结果 → 内存。剔除 not-shelf（已从书架移除但行还在）。
   * 纯函数式的一步，单独暴露便于测试直接喂数据。
   */
  applyLoaded(items: BookShelfItem[]): void {
    const kept: BookShelfItem[] = [];
    for (const item of items) {
      if (item.isNotShelf()) {
        continue;
      }
      kept.push(item);
    }
    this.books = kept;
    this.totalCount = kept.length;
    this.loadError = '';
    this.rebuildVisible();
  }

  /* ═══════════ 过滤 + 排序 + 重建（核心） ═══════════ */

  /**
   * 重建可见列表：关键字过滤 → 排序 → 生成 cell → 同步选中态与汇总。
   * 所有派生字段（计数、空态、数据源）都在这一个出口更新，避免多处状态漂移。
   */
  rebuildVisible(): void {
    const filtered: BookShelfItem[] = this.filteredBooks();
    const sorted: BookShelfItem[] = this.sortedBooks(filtered);
    this.pruneSelection(sorted);
    const cells: ShelfBookCell[] = [];
    for (const item of sorted) {
      cells.push(BookshelfViewModel.cellOf(item, this.isSelected(item.bookUrl),
        this.readTimeOf(item.name, item.author)));
    }
    this.cells = cells;
    this.visibleCount = cells.length;
    this.dataSource.setCells(cells);
    this.isEmpty = cells.length === 0;
    this.emptyText = this.resolveEmptyText();
    this.syncSelectionSummary();
  }

  /**
   * 可见性过滤（本地内存，两步）：
   *   ① 自定义分组：掩码里没有这一位就不显示（批量「从分组移除」清位之后本地立即生效，
   *      不必等重新查库；`group` 是位掩码，groupId 就是位号）
   *   ② 关键字：大小写不敏感，命中书名/作者/书源名/标签（legado BookUiItem.matches 口径）
   */
  private filteredBooks(): BookShelfItem[] {
    const key: string = StringUtils.trim(this.keyword);
    const inSearch: boolean = this.searchMode && key.length > 0;
    const inUserGroup: boolean = this.groupId > 0;
    const out: BookShelfItem[] = [];
    for (const item of this.books) {
      if (inUserGroup && (item.group & this.groupId) === 0) {
        continue;
      }
      if (inSearch && !BookshelfViewModel.matchesKeyword(item, key)) {
        continue;
      }
      out.push(item);
    }
    return out;
  }

  /** 排序：直接复用仓储里那 6 种（含降序）实现，避免两套口径漂移 */
  private sortedBooks(list: BookShelfItem[]): BookShelfItem[] {
    return BookRepository.sortShelfItems(list, this.bookSort, this.sortDescending);
  }

  /** 选中集合裁剪到可见项（切换分组/搜索后，看不见的书不该继续被算进「已选」） */
  private pruneSelection(sorted: BookShelfItem[]): void {
    if (this.selectedUrls.length === 0) {
      return;
    }
    const visible: Set<string> = new Set<string>();
    for (const item of sorted) {
      visible.add(item.bookUrl);
    }
    const kept: string[] = [];
    for (const url of this.selectedUrls) {
      if (visible.has(url)) {
        kept.push(url);
      }
    }
    this.selectedUrls = kept;
  }

  /** 空态文案：搜索态优先，其次筛选条，最后才是真的空书架 */
  private resolveEmptyText(): string {
    if (this.searchMode && StringUtils.trim(this.keyword).length > 0) {
      return SHELF_EMPTY_SEARCH_TEXT;
    }
    if (this.filter !== ShelfFilter.ALL) {
      return SHELF_EMPTY_FILTER_TEXT;
    }
    return SHELF_EMPTY_TEXT;
  }

  /** 选中数量 / 全选态（派生字段，任何选中集合变化后都要跑） */
  private syncSelectionSummary(): void {
    this.selectedCount = this.selectedUrls.length;
    this.isAllSelected = this.cells.length > 0 && this.selectedUrls.length === this.cells.length;
  }

  /* ═══════════ 分组 / 筛选 / 搜索 ═══════════ */

  /** 注入分组实体（外部加载 book_groups 后调用） */
  setGroups(groups: BookGroup[]): void {
    this.groups = groups;
    this.groupTabs = BookshelfViewModel.buildGroupTabs(groups, this.groupCounts);
    this.groupTitle = this.resolveGroupTitle(this.groupId);
  }

  /** 注入系统分组书数（角标） */
  setGroupCounts(counts: GroupBookCount[]): void {
    this.groupCounts = counts;
    this.groupTabs = BookshelfViewModel.buildGroupTabs(this.groups, counts);
  }

  /**
   * 切分组：清选中态 + 重新查库。
   * 注意：同步改 groupId/groupTitle 再 await，页面在第一帧就能把标题切过去（legado 亦然）。
   */
  async setGroup(groupId: number): Promise<void> {
    if (this.groupId === groupId) {
      return;
    }
    this.groupId = groupId;
    this.groupTitle = this.resolveGroupTitle(groupId);
    this.clearSelection();
    await this.loadBooks();
  }

  /** 分组标题：优先自定义分组名，其次内置分组名，兜底「全部书籍」 */
  resolveGroupTitle(groupId: number): string {
    // 内置分组优先用定义里的短标题（与分类条 groupTabBar 一致）。
    // 若先匹配库里的分组实体，内置项 groupName 已是「本地」再拼 suffix「本地」，
    // 副标题就会出现「本地 本地」这种重复串。
    for (const def of SHELF_BUILT_IN_GROUPS) {
      if (def.groupId === groupId) {
        return def.title;
      }
    }
    for (const group of this.groups) {
      if (group.groupId === groupId) {
        return group.getManageName().display();
      }
    }
    return groupId > 0 ? `分组 ${groupId}` : '全部书籍';
  }

  /** 筛选条：切了要重新查库（筛选在 SQL 侧，见 BookRepository.queryShelfByFilter） */
  async setFilter(filter: ShelfFilter): Promise<void> {
    if (this.filter === filter) {
      return;
    }
    this.filter = filter;
    this.clearSelection();
    await this.loadBooks();
  }

  /** 进入搜索模式（清选中、清关键字） */
  setSearchMode(active: boolean): void {
    this.searchMode = active;
    if (!active) {
      this.keyword = '';
    }
    this.clearSelection();
    this.rebuildVisible();
  }

  /** 关键字变化：纯内存过滤，**不查库** */
  setKeyword(keyword: string): void {
    this.keyword = keyword;
    this.rebuildVisible();
  }

  /** 清空关键字但保留搜索模式 */
  clearKeyword(): void {
    this.setKeyword('');
  }

  /* ═══════════ 排序 ═══════════ */

  /** 指定排序方式：自定义序（ORDER）默认升序，其余默认降序（与 legado 的默认口径一致） */
  setSort(bookSort: number): void {
    this.bookSort = bookSort;
    this.sortDescending = BookshelfViewModel.defaultDescendingFor(bookSort);
    this.rebuildVisible();
  }

  /** 只翻转方向 */
  toggleSortDescending(): void {
    this.sortDescending = !this.sortDescending;
    this.rebuildVisible();
  }

  /** 循环切到下一个排序方式（长按排序按钮 / 菜单「下一个」） */
  cycleSort(): void {
    const current: number = this.bookSort;
    let index: number = SHELF_SORT_CYCLE.indexOf(current);
    index = index < 0 ? 0 : (index + 1) % SHELF_SORT_CYCLE.length;
    this.setSort(SHELF_SORT_CYCLE[index]);
  }

  /** 自定义序（手动拖拽结果）默认升序，其余时间/名字类默认降序 */
  static defaultDescendingFor(bookSort: number): boolean {
    return bookSort !== ShelfSort.ORDER;
  }

  /** 排序名（菜单文案） */
  static sortLabel(bookSort: number): string {
    switch (bookSort) {
      case ShelfSort.LATEST_CHAPTER_TIME:
        return '最新更新';
      case ShelfSort.LATEST_OR_DUR:
        return '最新或阅读';
      case ShelfSort.NAME:
        return '书名';
      case ShelfSort.AUTHOR:
        return '作者';
      case ShelfSort.ORDER:
        return '自定义';
      default:
        return '最近阅读';
    }
  }

  /** 筛选条名（菜单文案） */
  static filterLabel(filter: ShelfFilter): string {
    switch (filter) {
      case ShelfFilter.UNREAD:
        return '未读';
      case ShelfFilter.READING:
        return '在读';
      case ShelfFilter.READ_FINISHED:
        return '已读完';
      case ShelfFilter.READ_FINISHED_UPDATE:
        return '读完·连载';
      case ShelfFilter.READ_FINISHED_COMPLETE:
        return '读完·完结';
      case ShelfFilter.UPDATE_ERROR:
        return '更新失败';
      case ShelfFilter.MANGA:
        return '漫画';
      case ShelfFilter.VIDEO:
        return '视频';
      case ShelfFilter.TEXT:
        return '文本';
      case ShelfFilter.AUDIO:
        return '音频';
      case ShelfFilter.LOCAL:
        return '本地';
      default:
        return '全部';
    }
  }

  /* ═══════════ 布局（含持久化） ═══════════ */

  /** 偏好端口；由页面注入 AppPrefs 实现，未注入时布局切换只改内存态（如纯逻辑测试） */
  private prefsPort: ShelfPrefsPort | null = null;
  /** 最近一次屏宽（vp）；读取持久化布局后据此重算网格列数 */
  private viewportWidthVp: number = 0;
  /** 用户已经主动切过布局：忽略迟到的异步读回，避免覆盖用户刚点下的选择 */
  private layoutUserTouched: boolean = false;

  /** 注入持久化端口（页面 aboutToAppear 里调用） */
  attachPrefsPort(port: ShelfPrefsPort): void {
    this.prefsPort = port;
  }

  /**
   * 冷启动读取已保存的布局。
   * 键不存在或值非法时保持默认 GRID；读失败不抛，不能让配置读取拖垮书架。
   */
  async loadLayoutPref(): Promise<ShelfLayoutMode> {
    const port: ShelfPrefsPort | null = this.prefsPort;
    if (port !== null && !this.layoutUserTouched) {
      try {
        const raw: number = await port.getNumber(PREF_SHELF_LAYOUT_MODE, ShelfLayoutMode.GRID);
        if (!this.layoutUserTouched && (raw === ShelfLayoutMode.GRID || raw === ShelfLayoutMode.LIST)) {
          this.applyLayout(raw);
        }
      } catch (raw) {
        console.warn('[BookshelfVM] 书架布局读取失败: ' + `${raw}`);
      }
    }
    return this.layout;
  }

  /** 切网格/列表，并立即落盘 */
  setLayout(layout: ShelfLayoutMode): void {
    this.layoutUserTouched = true;
    this.applyLayout(layout);
    this.persistLayout(layout);
  }

  /** 只改内存态（布局值 + 派生列数） */
  private applyLayout(layout: ShelfLayoutMode): void {
    this.layout = layout;
    if (layout === ShelfLayoutMode.LIST) {
      this.gridColumns = 1;
    } else if (this.viewportWidthVp > 0) {
      this.gridColumns = BookshelfViewModel.computeGridColumns(this.viewportWidthVp);
    }
  }

  /** 异步写盘；失败只记日志，不影响当前会话内的布局切换 */
  private persistLayout(layout: ShelfLayoutMode): void {
    const port: ShelfPrefsPort | null = this.prefsPort;
    if (port === null) {
      return;
    }
    port.setNumber(PREF_SHELF_LAYOUT_MODE, layout).catch((raw: ESObject): void => {
      console.warn('[BookshelfVM] 书架布局保存失败: ' + `${raw}`);
    });
  }

  toggleLayout(): void {
    this.setLayout(this.layout === ShelfLayoutMode.GRID ? ShelfLayoutMode.LIST : ShelfLayoutMode.GRID);
  }

  /**
   * 屏宽变化时重算列数（响应式：宽屏多列 / 窄屏少列）。
   * 列表模式恒为 1 列。
   */
  setViewportWidth(widthVp: number): void {
    this.viewportWidthVp = widthVp;
    if (this.layout === ShelfLayoutMode.LIST) {
      this.gridColumns = 1;
      return;
    }
    this.gridColumns = BookshelfViewModel.computeGridColumns(widthVp);
  }

  /**
   * 由可用宽度推列数：`floor((可用宽度 + 间距) / (封面宽 + 间距))`，
   * 再夹到 [MIN, MAX]。用「+间距」是因为 n 列之间有 n-1 个间距却占了 n 份宽度。
   */
  static computeGridColumns(widthVp: number, coverWidthVp: number = SHELF_GRID_COVER_WIDTH,
    gapVp: number = SHELF_GRID_GAP, sidePaddingVp: number = SHELF_GRID_SIDE_PADDING): number {
    const usable: number = widthVp - sidePaddingVp * 2;
    const cell: number = coverWidthVp + gapVp;
    if (!(usable > 0) || !(cell > 0)) {
      return SHELF_GRID_MIN_COLUMNS;
    }
    const columns: number = Math.floor((usable + gapVp) / cell);
    if (columns < SHELF_GRID_MIN_COLUMNS) {
      return SHELF_GRID_MIN_COLUMNS;
    }
    if (columns > SHELF_GRID_MAX_COLUMNS) {
      return SHELF_GRID_MAX_COLUMNS;
    }
    return columns;
  }

  /* ═══════════ 多选 ═══════════ */

  /** 长按进多选 */
  enterEditMode(): void {
    if (this.isEditMode) {
      return;
    }
    this.isEditMode = true;
    this.selectedUrls = [];
    this.rebuildVisible();
  }

  exitEditMode(): void {
    if (!this.isEditMode) {
      return;
    }
    this.isEditMode = false;
    this.selectedUrls = [];
    this.rebuildVisible();
  }

  toggleEditMode(): void {
    if (this.isEditMode) {
      this.exitEditMode();
    } else {
      this.enterEditMode();
    }
  }

  clearSelection(): void {
    if (this.selectedUrls.length === 0) {
      this.syncSelectionSummary();
      return;
    }
    this.selectedUrls = [];
    if (this.cells.length > 0) {
      this.rebuildVisible();
    } else {
      this.syncSelectionSummary();
    }
  }

  isSelected(bookUrl: string): boolean {
    return this.selectedUrls.indexOf(bookUrl) >= 0;
  }

  /** 点一格：多选态切换选中，否则交给页面打开阅读（页面自己判断 isEditMode） */
  toggleSelect(bookUrl: string): void {
    const index: number = this.selectedUrls.indexOf(bookUrl);
    if (index >= 0) {
      this.selectedUrls.splice(index, 1);
    } else {
      this.selectedUrls.push(bookUrl);
    }
    this.selectedUrls = this.selectedUrls.slice();
    const cellIndex: number = this.cellIndexOf(bookUrl);
    if (cellIndex >= 0) {
      this.cells[cellIndex].isSelected = index < 0;
      this.dataSource.notifyItemChanged(cellIndex);
    }
    this.syncSelectionSummary();
  }

  /** 全选可见项 */
  selectAll(): void {
    const urls: string[] = [];
    for (const cell of this.cells) {
      urls.push(cell.bookUrl);
    }
    this.selectedUrls = urls;
    this.rebuildVisible();
  }

  /** 反选可见项 */
  invertSelection(): void {
    const urls: string[] = [];
    for (const cell of this.cells) {
      if (!this.isSelected(cell.bookUrl)) {
        urls.push(cell.bookUrl);
      }
    }
    this.selectedUrls = urls;
    this.rebuildVisible();
  }

  /** 可见列表里某本书的下标（-1 = 不在可见列表） */
  cellIndexOf(bookUrl: string): number {
    for (let i = 0; i < this.cells.length; i++) {
      if (this.cells[i].bookUrl === bookUrl) {
        return i;
      }
    }
    return -1;
  }

  /** 选中集合对应的原始投影（批量操作要用 durChapterIndex 等原字段） */
  selectedBooks(): BookShelfItem[] {
    const out: BookShelfItem[] = [];
    for (const url of this.selectedUrls) {
      const item: BookShelfItem | null = this.findBook(url);
      if (item !== null) {
        out.push(item);
      }
    }
    return out;
  }

  /** 按 bookUrl 找原始投影 */
  findBook(bookUrl: string): BookShelfItem | null {
    for (const item of this.books) {
      if (item.bookUrl === bookUrl) {
        return item;
      }
    }
    return null;
  }

  /* ═══════════ 批量操作（写库 + 本地状态同步） ═══════════ */

  /**
   * 批量删除：books 表整行删除（+ 目录）。
   * 返回删除本数；选中为空时是 0，不做任何 IO。
   */
  /** 当前可见的全部书（更新目录用：没勾书就更新全部可见书） */
  /** 当前可见的全部书（导出书单/导入去重/下拉刷新用，含本地书） */
  allVisibleBooks(): BookShelfItem[] {
    const cells: ShelfBookCell[] = this.dataSource.snapshot();
    const out: BookShelfItem[] = [];
    for (let i = 0; i < cells.length; i++) {
      const item: BookShelfItem | null = this.findBook(cells[i].bookUrl);
      if (item !== null) {
        out.push(item);
      }
    }
    return out;
  }

  /** 可更新目录的书（仅在线书源书，本地书 canUpdate=false） */
  allVisibleBooksForToc(): BookShelfItem[] {
    return this.allVisibleBooks().filter((b: BookShelfItem): boolean => b.canUpdate);
  }

  /**
   * 更新目录：逐本走 BookInfoViewModel.openBook + loadDetail(true) 真实重拉目录并入库。
   * 本地书没有书源，canUpdate=false 跳过；返回成功本数。
   */
  async refreshToc(bookUrls: string[]): Promise<number> {
    let ok: number = 0;
    for (let i = 0; i < bookUrls.length; i++) {
      const item: BookShelfItem | null = this.findBook(bookUrls[i]);
      if (item === null || !item.canUpdate) {
        continue;
      }
      try {
        const vm: BookInfoViewModel = new BookInfoViewModel();
        vm.attachRepositories(
          BookRepository.fromProvider(),
          ChapterRepository.fromProvider(),
          BookSourceRepository.fromProvider()
        );
        const opened: boolean = await vm.openBook(item.bookUrl);
        if (opened) {
          const done: boolean = await vm.loadDetail(true);
          if (done) {
            ok++;
          }
        }
      } catch (e) {
        console.error('[BookshelfVM] 更新目录失败 ' + item.name + ': ' + `${e}`);
      }
    }
    if (ok > 0) {
      await this.loadBooks();
    }
    return ok;
  }

  async deleteSelected(): Promise<number> {
    const urls: string[] = this.selectedUrls.slice();
    if (urls.length === 0) {
      return 0;
    }
    const repo: BookRepository = this.requireRepository();
    const books: Book[] = [];
    for (const url of urls) {
      const item: BookShelfItem | null = this.findBook(url);
      if (item !== null) {
        books.push(BookshelfViewModel.toLightBook(item));
      }
    }
    if (books.length > 0) {
      await repo.deleteBooks(books);
    }
    this.removeLocal(urls);
    this.selectedUrls = [];
    this.isEditMode = false;
    this.rebuildVisible();
    return urls.length;
  }

  /** 批量移入自定义分组（`group` 位置位，可多组共存） */
  async moveSelectedToGroup(groupId: number): Promise<number> {
    const urls: string[] = this.selectedUrls.slice();
    if (urls.length === 0 || groupId <= 0) {
      return 0;
    }
    const repo: BookRepository = this.requireRepository();
    const changed: number = await repo.moveBooksToGroup(urls, groupId);
    this.applyGroupMask(urls, groupId, true);
    this.selectedUrls = [];
    this.isEditMode = false;
    this.rebuildVisible();
    return changed;
  }

  /**
   * 批量从当前分组摘除（清 `group` 位）—— 这是 legado 的「从分组移除」，
   * 与「隐藏（私密）」不是一回事：书还在别的分组/归档里。
   */
  async removeSelectedFromGroup(groupId: number): Promise<number> {
    const urls: string[] = this.selectedUrls.slice();
    if (urls.length === 0 || groupId <= 0) {
      return 0;
    }
    const repo: BookRepository = this.requireRepository();
    const changed: number = await repo.hideBooksFromGroup(urls, groupId);
    this.applyGroupMask(urls, groupId, false);
    this.selectedUrls = [];
    this.isEditMode = false;
    this.rebuildVisible();
    return changed;
  }

  /**
   * 批量隐藏/取消隐藏（私密语义）。
   * 隐藏后这些书不再属于公开书架，所以本地直接移出列表；取消隐藏需要重新查库才能找回来。
   */
  async setSelectedHidden(hidden: boolean): Promise<number> {
    const urls: string[] = this.selectedUrls.slice();
    if (urls.length === 0) {
      return 0;
    }
    const repo: BookRepository = this.requireRepository();
    await repo.setBooksHidden(urls, hidden);
    if (hidden) {
      this.removeLocal(urls);
    } else {
      await this.loadBooks();
    }
    this.selectedUrls = [];
    this.isEditMode = false;
    this.rebuildVisible();
    return urls.length;
  }

  /** 批量置顶（order 压到最小值之前，需要「自定义」排序才看得见效果） */
  async pinSelected(): Promise<number> {
    const urls: string[] = this.selectedUrls.slice();
    if (urls.length === 0) {
      return 0;
    }
    const repo: BookRepository = this.requireRepository();
    const changed: number = await repo.moveBooksToTop(urls);
    this.selectedUrls = [];
    this.isEditMode = false;
    await this.loadBooks();
    return changed;
  }

  /* ── 单本快捷入口（长按菜单用） ── */

  /** 单本删除 */
  async deleteBook(bookUrl: string): Promise<number> {
    const item: BookShelfItem | null = this.findBook(bookUrl);
    if (item === null) {
      return 0;
    }
    const repo: BookRepository = this.requireRepository();
    await repo.deleteBook(BookshelfViewModel.toLightBook(item));
    this.removeLocal([bookUrl]);
    this.rebuildVisible();
    return 1;
  }

  /** 单本置顶 */
  async pinBook(bookUrl: string): Promise<number> {
    const repo: BookRepository = this.requireRepository();
    const changed: number = await repo.moveBooksToTop([bookUrl]);
    await this.loadBooks();
    return changed;
  }

  /* ── 「显示隐藏的书」：隐藏必须是可逆的 ── */

  /** 被隐藏的书（弹窗列表用；不进公开书架） */
  hiddenBooks: Book[] = [];

  /** 拉取隐藏书列表（打不开「显示隐藏的书」时不会影响书架本身） */
  async loadHiddenBooks(): Promise<number> {
    let repo: BookRepository;
    try {
      repo = this.requireRepository();
    } catch (raw) {
      this.hiddenBooks = [];
      return 0;
    }
    try {
      const list: Book[] = await repo.getHiddenBooks();
      this.hiddenBooks = list;
      return list.length;
    } catch (raw) {
      console.warn('[Bookshelf] 读取隐藏书失败: ' + `${raw}`);
      this.hiddenBooks = [];
      return 0;
    }
  }

  /**
   * 取消隐藏：把书放回公开书架。
   *
   * 只改 isPrivate 一个标记，然后重新查库 —— 因为书架列表是按可见口径
   * 从数据库查出来的，本地拼不回去（顺序、分组、计数都要一致）。
   */
  async unhideBook(bookUrl: string): Promise<boolean> {
    if (bookUrl.length === 0) {
      return false;
    }
    const repo: BookRepository = this.requireRepository();
    await repo.setBooksHidden([bookUrl], false);
    const left: Book[] = [];
    for (let i = 0; i < this.hiddenBooks.length; i++) {
      if (this.hiddenBooks[i].bookUrl !== bookUrl) {
        left.push(this.hiddenBooks[i]);
      }
    }
    this.hiddenBooks = left;
    await this.loadBooks();
    return true;
  }

  /** 单本隐藏（私密）；hidden=false 时需重新查库才能找回该行 */
  async hideBook(bookUrl: string, hidden: boolean): Promise<void> {
    const repo: BookRepository = this.requireRepository();
    await repo.setBooksHidden([bookUrl], hidden);
    if (hidden) {
      this.removeLocal([bookUrl]);
      this.rebuildVisible();
    } else {
      await this.loadBooks();
    }
  }

  /** 单本从某分组摘除 */
  async hideBookFromGroup(bookUrl: string, groupId: number): Promise<number> {
    if (groupId <= 0) {
      return 0;
    }
    const repo: BookRepository = this.requireRepository();
    const changed: number = await repo.hideBooksFromGroup([bookUrl], groupId);
    this.applyGroupMask([bookUrl], groupId, false);
    this.rebuildVisible();
    return changed;
  }

  /**
   * 单本加入某分组（`group` 位置位）。
   *
   * 与 `moveSelectedToGroup` 的区别：那个读 `selectedUrls`（多选态专用），
   * 这个直接吃 bookUrl —— 单本长按菜单里没有选中态，拿不到 selectedUrls。
   */
  async moveBookToGroup(bookUrl: string, groupId: number): Promise<number> {
    if (groupId <= 0) {
      return 0;
    }
    const repo: BookRepository = this.requireRepository();
    const changed: number = await repo.moveBooksToGroup([bookUrl], groupId);
    this.applyGroupMask([bookUrl], groupId, true);
    this.rebuildVisible();
    return changed;
  }

  /**
   * 查询单本当前的 `group` 掩码（自定义分组的位集合）。
   *
   * 不读内存里的 `this.books`：分组选择浮层可能从搜索态、其它分组 tab
   * 或详情页返回后打开，那本书不一定还在当前列表里；直接查库才是准的。
   */
  async bookGroupMask(bookUrl: string): Promise<number> {
    if (bookUrl.length === 0) {
      return 0;
    }
    const repo: BookRepository = this.requireRepository();
    const books: Book[] = await repo.getBooksByUrls([bookUrl]);
    return books.length > 0 ? books[0].group : 0;
  }

  /** 本地移除（不写库）：批量删除/隐藏后立即生效 */
  private removeLocal(bookUrls: string[]): void {
    const drop: Set<string> = new Set<string>();
    for (const url of bookUrls) {
      drop.add(url);
    }
    const kept: BookShelfItem[] = [];
    for (const item of this.books) {
      if (!drop.has(item.bookUrl)) {
        kept.push(item);
      }
    }
    this.books = kept;
    this.totalCount = kept.length;
  }

  /** 本地镜像 group 位掩码（与 repository.applyGroupBit 同口径：置位/清位） */
  private applyGroupMask(bookUrls: string[], groupId: number, added: boolean): void {
    const targets: Set<string> = new Set<string>();
    for (const url of bookUrls) {
      targets.add(url);
    }
    for (const item of this.books) {
      if (!targets.has(item.bookUrl)) {
        continue;
      }
      const mask: number = item.group;
      item.group = added ? (mask | groupId) : (mask & ~groupId);
    }
  }

  /* ═══════════ 派生静态逻辑（都可 Node 断言） ═══════════ */

  /**
   * 阅读进度百分比：`floor((durChapterIndex + 1) * 100 / totalChapterNum)`。
   * 「一章都没读」（index=0 且 pos=0）算 0%；读过任意位置后至少 1%，读完最后一章 100%。
   * 口径与 legado `getUnreadChapterNum = max(total - index - 1, 0)` 互补。
   */
  static progressPercent(durChapterIndex: number, totalChapterNum: number, durChapterPos: number): number {
    if (totalChapterNum <= 0) {
      return 0;
    }
    if (durChapterIndex <= 0 && durChapterPos <= 0) {
      return 0;
    }
    let index: number = durChapterIndex;
    if (index < 0) {
      index = 0;
    }
    if (index > totalChapterNum - 1) {
      index = totalChapterNum - 1;
    }
    const percent: number = Math.floor(((index + 1) * 100) / totalChapterNum);
    if (percent < 1) {
      return 1;
    }
    if (percent > 100) {
      return 100;
    }
    return percent;
  }

  /** 未读章数（legado: max(total - index - 1, 0)） */
  static unreadChapterNum(totalChapterNum: number, durChapterIndex: number): number {
    const left: number = totalChapterNum - durChapterIndex - 1;
    return left > 0 ? left : 0;
  }

  /** 是否已读完（读到最后一章） */
  static isFinished(totalChapterNum: number, durChapterIndex: number): boolean {
    return totalChapterNum > 0 && durChapterIndex >= totalChapterNum - 1;
  }

  /** 是否「读过」（有 progress 才画进度条） */
  static hasRead(durChapterIndex: number, durChapterPos: number): boolean {
    return durChapterIndex > 0 || durChapterPos > 0;
  }

  /** 展示用封面：自定义封面优先 */
  static displayCover(item: BookShelfItem): string {
    if (item.customCoverUrl.length > 0) {
      return item.customCoverUrl;
    }
    return item.coverUrl;
  }

  /** 无封面占位字：书名首字（去括号/引号/空白；空名兜底「书」；代理对不切半） */
  static coverInitialOf(name: string): string {
    let text: string = StringUtils.trim(name);
    text = text.replace(/^[《「『（(【\["'“”\s]+/, '');
    if (text.length === 0) {
      return '书';
    }
    const first: number = text.charCodeAt(0);
    if (first >= 0xD800 && first <= 0xDBFF && text.length > 1) {
      return text.substring(0, 2);
    }
    return text.substring(0, 1).toUpperCase();
  }

  /** 占位底色下标：同一本书恒定（不能每次重绘换色） */
  static coverTintIndexOf(seed: string): number {
    let hash: number = 0;
    for (let i = 0; i < seed.length; i++) {
      hash = (hash * 31 + seed.charCodeAt(i)) % 1000003;
    }
    return hash % SHELF_COVER_TINT_COUNT;
  }

  /** 标签拆分（customTag / kind 用 ',' 或换行分隔，去重保序） */
  static tagsOf(customTag: string, kind: string, wordCount: string): string[] {
    const out: string[] = [];
    BookshelfViewModel.pushTags(out, customTag);
    BookshelfViewModel.pushTags(out, kind);
    const word: string = StringUtils.trim(wordCount);
    if (word.length > 0 && out.indexOf(word) < 0) {
      out.push(word);
    }
    return out;
  }

  private static pushTags(out: string[], raw: string): void {
    if (raw.length === 0) {
      return;
    }
    const parts: string[] = raw.replace(/\n/g, ',').split(',');
    for (const part of parts) {
      const tag: string = StringUtils.trim(part);
      if (tag.length > 0 && out.indexOf(tag) < 0) {
        out.push(tag);
      }
    }
  }

  /** 标签行文案（' · ' 连接） */
  static tagTextOf(item: BookShelfItem): string {
    return BookshelfViewModel.tagsOf(item.customTag, item.kind, item.wordCount).join(' · ');
  }

  /** 关键字匹配（对齐 legado BookUiItem.matches：书名/作者/书源名/标签，忽略大小写） */
  static matchesKeyword(item: BookShelfItem, keyword: string): boolean {
    const key: string = StringUtils.trim(keyword).toLowerCase();
    if (key.length === 0) {
      return true;
    }
    if (item.name.toLowerCase().indexOf(key) >= 0) {
      return true;
    }
    if (item.author.toLowerCase().indexOf(key) >= 0) {
      return true;
    }
    if (item.originName.toLowerCase().indexOf(key) >= 0) {
      return true;
    }
    const tags: string[] = BookshelfViewModel.tagsOf(item.customTag, item.kind, item.wordCount);
    for (const tag of tags) {
      if (tag.toLowerCase().indexOf(key) >= 0) {
        return true;
      }
    }
    return false;
  }

  /** 投影 → 单元格（唯一的 cell 构造出口） */
  static cellOf(item: BookShelfItem, selected: boolean, readTimeMs: number = 0): ShelfBookCell {
    const cell: ShelfBookCell = new ShelfBookCell();
    cell.bookUrl = item.bookUrl;
    cell.name = item.name.length > 0 ? item.name : '未命名';
    cell.author = item.author;
    cell.originName = item.originName;
    cell.coverUrl = BookshelfViewModel.displayCover(item);
    cell.originCoverUrl = item.coverUrl;
    cell.readTimeText = readTimeMs > 0 ? DateUtils.formatReadDuration(readTimeMs) : '';
    cell.coverInitial = BookshelfViewModel.coverInitialOf(item.name);
    cell.coverTintIndex = BookshelfViewModel.coverTintIndexOf(item.bookUrl);
    cell.tagText = BookshelfViewModel.tagTextOf(item);
    cell.durChapterTitle = item.durChapterTitle;
    cell.latestChapterTitle = item.latestChapterTitle;
    cell.wordCount = item.wordCount;
    cell.totalChapterNum = item.totalChapterNum;
    cell.durChapterIndex = item.durChapterIndex;
    cell.unreadChapterNum = BookshelfViewModel.unreadChapterNum(item.totalChapterNum, item.durChapterIndex);
    cell.progressPercent =
      BookshelfViewModel.progressPercent(item.durChapterIndex, item.totalChapterNum, item.durChapterPos);
    cell.progressText = item.totalChapterNum > 0 ? `${cell.progressPercent}%` : '';
    cell.hasProgress = BookshelfViewModel.hasRead(item.durChapterIndex, item.durChapterPos);
    cell.isFinished = BookshelfViewModel.isFinished(item.totalChapterNum, item.durChapterIndex);
    cell.isNew = item.lastCheckCount > 0;
    cell.isSelected = selected;
    cell.isLocal = (item.type & BOOK_TYPE_LOCAL) > 0;
    cell.isAudio = (item.type & BOOK_TYPE_AUDIO) > 0;
    cell.isImage = (item.type & BOOK_TYPE_IMAGE) > 0;
    cell.isVideo = (item.type & BOOK_TYPE_VIDEO) > 0;
    cell.isUpError = (item.type & BOOK_TYPE_UPDATE_ERROR) > 0;
    cell.canUpdate = item.canUpdate;
    cell.orderValue = item.order;
    cell.durChapterTime = item.durChapterTime;
    cell.latestChapterTime = item.latestChapterTime;
    cell.groupMask = item.group;
    cell.seriesId = item.seriesId;
    cell.seriesOrder = item.seriesOrder;
    return cell;
  }

  /** 书架投影 → 轻量 Book（删除/写回只需要身份与可更新字段，对应 legado toLightBook） */
  static toLightBook(item: BookShelfItem): Book {
    const book: Book = new Book();
    book.bookUrl = item.bookUrl;
    book.origin = item.origin;
    book.originName = item.originName;
    book.name = item.name;
    book.author = item.author;
    book.coverUrl = item.coverUrl;
    book.customCoverUrl = item.customCoverUrl;
    book.latestChapterTitle = item.latestChapterTitle;
    book.latestChapterTime = item.latestChapterTime;
    book.lastCheckCount = item.lastCheckCount;
    book.totalChapterNum = item.totalChapterNum;
    book.durChapterTitle = item.durChapterTitle;
    book.durChapterIndex = item.durChapterIndex;
    book.durChapterPos = item.durChapterPos;
    book.durChapterTime = item.durChapterTime;
    book.type = item.type;
    book.group = item.group;
    book.order = item.order;
    book.canUpdate = item.canUpdate;
    book.wordCount = item.wordCount;
    book.kind = item.kind;
    book.customTag = item.customTag;
    book.seriesId = item.seriesId;
    book.seriesOrder = item.seriesOrder;
    return book;
  }

  /** 内置分组实体（无自定义分组时也能画 tab） */
  static builtInGroups(): BookGroup[] {
    const out: BookGroup[] = [];
    for (let i = 0; i < SHELF_BUILT_IN_GROUPS.length; i++) {
      const def: BuiltInGroupDef = SHELF_BUILT_IN_GROUPS[i];
      const group: BookGroup = new BookGroup();
      group.groupId = def.groupId;
      group.groupName = def.title;
      group.order = i;
      group.show = true;
      out.push(group);
    }
    return out;
  }

  /**
   * 分组 tab：内置在前（固定顺序），自定义在后（按 order 升序，show=false 不显示）。
   * 书数角标来自 GroupBookCount，缺失时是 -1（不画角标）。
   */
  static buildGroupTabs(groups: BookGroup[], counts: GroupBookCount[]): ShelfGroupTab[] {
    const countMap: Map<number, number> = new Map<number, number>();
    for (const count of counts) {
      countMap.set(count.groupId, count.count);
    }
    const userGroups: BookGroup[] = [];
    for (const group of groups) {
      if (group.groupId > 0 && group.show) {
        userGroups.push(group);
      }
    }
    userGroups.sort((a: BookGroup, b: BookGroup): number => a.order - b.order);
    const tabs: ShelfGroupTab[] = [];
    for (const def of SHELF_BUILT_IN_GROUPS) {
      const count: number | undefined = countMap.get(def.groupId);
      tabs.push(new ShelfGroupTab(def.groupId, def.title, count === undefined ? -1 : count, true));
    }
    for (const group of userGroups) {
      const count: number | undefined = countMap.get(group.groupId);
      tabs.push(new ShelfGroupTab(group.groupId, group.getManageName().display(),
        count === undefined ? -1 : count, false));
    }
    return tabs;
  }

  /* ═══════════ 杂项 ═══════════ */

  /** 顶部标题：多选态显示已选数量，否则是分组名 + （有新章时的提示） */
  headerTitle(): string {
    if (this.isEditMode) {
      return this.selectedCount > 0 ? `已选 ${this.selectedCount} 项` : '选择书籍';
    }
    return this.groupTitle;
  }

  /** 顶部副标题：可见/全量书数 */
  headerSubtitle(): string {
    if (this.visibleCount === this.totalCount) {
      return `${this.totalCount} 本`;
    }
    return `${this.visibleCount} / ${this.totalCount} 本`;
  }

  /** 空态是否该画（加载中/有错误时由页面画 LoadingView 的其它态） */
  shouldShowEmpty(): boolean {
    return !this.isLoading && this.loadError.length === 0 && this.isEmpty;
  }

  /** 错误原因提取（Error.message 优先，非 Error 走字符串化） */
  private static reasonOf(raw: ESObject): string {
    const err = raw as Error;
    if (err !== null && err !== undefined && err.message !== undefined && err.message.length > 0) {
      return err.message;
    }
    return `${raw}`;
  }
}
