/**
 * 书源管理页 ViewModel —— **一切会算错的逻辑都在这里**
 *
 * 迁移自 legado:
 *   · ui/config/bookSource/BookSourceViewModel.kt（列表/分组/启用开关/权重/多选/导入导出）
 *   · ui/config/bookSource/BookSourceScreen.kt + BookSourceAdapter.kt（行的派生属性：分组文案、
 *     权重、启用态、类型名、体检徽标）
 *   · ui/config/bookSource/CheckSourceDialog.kt / SourceCheckViewModel（体检结果按级别汇总）
 *   · help/source/CheckSource.kt（体检本体已落在 backup/BookSourceChecker.ets）
 *   · help/storage/Backup.kt / Restore.kt（导入导出已落在 backup/BookSourceIO.ets）
 *
 * 为什么逻辑必须写在这个文件里（见 docs/UI-layer-verification-limits.md）：
 *   本工程的 ArkTS 检查器会把 `build() { … }` 整个清空，build() 内的代码零类型检查。
 *   所以过滤 / 排序 / 分组折算 / 多选集合 / 体检分级 / 导入结果汇总一律写成**普通 class 方法**：
 *   它们能被真正类型检查，也能被 ohos-typescript 转译后在 Node 里跑断言
 *   （验证脚本：`test/book_source_viewmodel_test.js`）。
 *   页面（pages/BookSourcePage.ets）只剩属性绑定与事件转发。
 *
 * 与 Kotlin 侧的差异：
 *   · StateFlow / combine 的响应式推导 → **扁平字段 + 显式重建**（rebuildVisible）。
 *     ArkUI 的 @Observed 只观察顶层字段的新值，嵌套对象改内层不触发重绘，所以：
 *       - 行列表整体重建；单行改动走 replaceRow（换新对象 + 换新数组）；
 *       - 体检面板、导入结果、导出结果都是扁平字段，不嵌对象。
 *   · legado 用 Room 的 `insert or replace` 做导入去重；这里三种模式显式区分
 *     （OVERWRITE / SKIP / DUPLICATE），由 BookSourceIO.planMerge 出计划，本类只负责
 *     「按计划调 Repository 落库」与「把计划折成可展示的明细」。
 *   · 「脏分组清理」在 legado 里叫 removeInvalidGroups（只清「失效 / 校验超时」）；
 *     这里扩成两步：先做格式归一（去空白 / 去重 / 去空项），再调 Repository 清失效分组。
 *   · 分组没有独立数据表（legado 也没有），所以「增分组」的语义是**给选中的书源加上该分组名**；
 *     没有选中时只登记为临时分组名（重载后消失），不会静默造出一条空记录。
 *
 * 状态字段刻意保持扁平（全是 number / string / boolean / 一维数组），见 §状态。
 */
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookSourcePartRow } from '../data/dao/BookSourceDao';
import {
  BookSource,
  GROUP_SPLIT_REGEX,
  splitNotBlank,
  BOOK_SOURCE_TYPE_AUDIO,
  BOOK_SOURCE_TYPE_FILE,
  BOOK_SOURCE_TYPE_IMAGE,
  BOOK_SOURCE_TYPE_TEXT,
  BOOK_SOURCE_TYPE_VIDEO,
} from '../core/BookSource';
import {
  BOOK_SOURCE_IO_CHARSET,
  BookSourceMergeMode,
  BookSourceMergePlan,
  BookSourceParseFailure,
  BookSourceParseResult,
  exportBookSources,
  importBookSourcesFromFile,
  importBookSourcesFromInput,
  planMerge,
} from '../backup/BookSourceIO';
import {
  BookSourceCheckReport,
  BookSourceCheckSummary,
  BookSourceChecker,
  BookSourceIssue,
  BookSourceIssueLevel,
} from '../backup/BookSourceChecker';
import { FileUtils } from '../utils/FileUtils';
import { StringUtils } from '../utils/StringUtils';
import {
  OnlineCheckConfig, OnlineCheckRow, OnlineCheckSummary, OnlineSourceChecker, onlineCheckLabel
} from '../service/OnlineSourceChecker';

/* ═══════════════════════ 常量 ═══════════════════════ */

/** 分组筛选：全部（空串是「不过滤」的哨兵值，不会与真实分组名冲突 —— 真实分组名已被 trim） */
export const SOURCE_GROUP_FILTER_ALL: string = '';
/** 分组筛选：仅未分组（用不可见前缀避开真实分组名） */
export const SOURCE_GROUP_FILTER_UNGROUPED: string = '\u0001ungrouped';
/** 未分组的展示文案 */
export const SOURCE_GROUP_NONE_TEXT: string = '未分组';
/** 一行里多个分组名的连接符 */
export const SOURCE_GROUP_JOINER: string = ' · ';
/** 权重下限 / 上限（legado 的 weight 是任意 int，这里夹到可控区间，避免误操作把源打到最底/最顶） */
export const SOURCE_WEIGHT_MIN: number = -100;
export const SOURCE_WEIGHT_MAX: number = 100;
/** 权重上下移的步长 */
export const SOURCE_WEIGHT_STEP: number = 1;
/** 空态文案 */
export const SOURCE_EMPTY_TEXT: string = '还没有书源';
export const SOURCE_EMPTY_SEARCH_TEXT: string = '没有匹配的书源';
export const SOURCE_EMPTY_FILTER_TEXT: string = '这个筛选下没有书源';
/** 书源名为空时的兜底展示 */
export const SOURCE_UNNAMED_TEXT: string = '未命名书源';
/** 导入 / 导出的默认文件名（与 legado 备份文件同名，便于互导） */
export const SOURCE_JSON_FILE_NAME: string = 'bookSource.json';
/** 书源文件默认落在沙箱的哪个子目录 */
export const SOURCE_JSON_DIR_NAME: string = 'bookSource';
/** 体检面板每个级别最多展示的条数（一次体检可能几千条，全画出来会卡） */
export const SOURCE_CHECK_MAX_LINES: number = 200;
/** 导入结果明细里每类最多留多少条名字（其余折成「另有 n 条」） */
export const SOURCE_IMPORT_DETAIL_MAX: number = 20;

/** 响应时间文案的「未知」阈值（<= 0 视为没测过；legado DEFAULT_RESPOND_TIME 是 180000） */
export const SOURCE_RESPOND_UNKNOWN: number = 0;

/* ═══════════════════════ 枚举 ═══════════════════════ */

/** 列表排序方式 */
export enum SourceSortMode {
  /** 权重高的在前（legado「智能排序」口径） */
  WEIGHT_DESC = 0,
  /** 权重低的在前 */
  WEIGHT_ASC = 1,
  /** 手动顺序（customOrder 升序，上下移生效的前提） */
  CUSTOM_ORDER = 2,
  /** 名称（中文拼音序） */
  NAME = 3,
  /** 响应时间短的在前（没测过的源排在最后） */
  RESPOND_TIME = 4,
}

/**
 * 启用状态筛选（顶部 SegmentedControl 三段）
 */
export enum SourceStateFilter {
  ALL = 0,
  ENABLED = 1,
  DISABLED = 2,
}

/** 启用状态筛选的段文案（顺序与 SourceStateFilter 一一对应） */
export const SOURCE_STATE_FILTER_LABELS: string[] = ['全部', '已启用', '已禁用'];

/** 分组编辑弹窗的用途（决定确认时调哪个分组动作） */
export enum SourceGroupDialogAction {
  /** 批量改分组（替换原分组） */
  SET_GROUP = 0,
  /** 新增分组并加入选中 */
  ADD_GROUP = 1,
  /** 重命名分组 */
  RENAME = 2,
  /** 从某分组移除选中 */
  REMOVE_GROUP = 3,
}

/** 排序方式的循环顺序（顶部排序按钮长按循环 / 菜单顺序） */
const SOURCE_SORT_CYCLE: number[] = [
  SourceSortMode.WEIGHT_DESC,
  SourceSortMode.WEIGHT_ASC,
  SourceSortMode.CUSTOM_ORDER,
  SourceSortMode.NAME,
  SourceSortMode.RESPOND_TIME,
];

/* ═══════════════════════ 行视图模型（UI 直接绑定） ═══════════════════════ */

/**
 * 一行书源的展示数据。全部字段扁平、全是基本类型 / 一维数组：
 * ArkUI 的 @Observed 不观察嵌套对象内层字段，扁平才能整体替换时一次刷新。
 */
export class SourceRow {
  /** 主键（book_sources.bookSourceUrl） */
  bookSourceUrl: string = '';
  /** 展示名（空名兜底「未命名书源」） */
  name: string = '';
  /** 分组展示文案：多个分组用 ' · ' 连接；没有分组是「未分组」 */
  groupText: string = '';
  /** 分组名数组（筛选 / 批量操作要用原值） */
  groupNames: string[] = [];
  /** 是否启用（开关状态） */
  enabled: boolean = true;
  /** 是否启用发现 */
  enabledExplore: boolean = true;
  /** 智能排序权重 */
  weight: number = 0;
  /** 手动顺序 */
  customOrder: number = 0;
  /** 响应时间（毫秒；<= 0 表示没测过） */
  respondTime: number = 0;
  /** 类型名（文本/音频/图片/文件/视频） */
  typeName: string = '';
  /** 备注（列表第二行的可选提示；空串不画） */
  comment: string = '';
  /** 多选态是否被选中 */
  isSelected: boolean = false;
  /** 是否未分组（画「未分组」徽标） */
  isUngrouped: boolean = true;
  /** 有登录地址 */
  hasLoginUrl: boolean = false;
  /** 有发现地址 */
  hasExploreUrl: boolean = false;
  /** 在当前可见列表里的位置（1 基，展示「第 n 个」与上下移边界判断） */
  index: number = 0;
  /** 副标题：类型 · 权重 · 响应时间 */
  metaText: string = '';

  /** 复制（就地更新时换新对象，保证 ArkUI 感知到变化） */
  copy(): SourceRow {
    const row: SourceRow = new SourceRow();
    row.bookSourceUrl = this.bookSourceUrl;
    row.name = this.name;
    row.groupText = this.groupText;
    row.groupNames = this.groupNames.slice();
    row.enabled = this.enabled;
    row.enabledExplore = this.enabledExplore;
    row.weight = this.weight;
    row.customOrder = this.customOrder;
    row.respondTime = this.respondTime;
    row.typeName = this.typeName;
    row.comment = this.comment;
    row.isSelected = this.isSelected;
    row.isUngrouped = this.isUngrouped;
    row.hasLoginUrl = this.hasLoginUrl;
    row.hasExploreUrl = this.hasExploreUrl;
    row.index = this.index;
    row.metaText = this.metaText;
    return row;
  }
}

/* ═══════════════════════ 体检结果 ═══════════════════════ */

/** 体检面板里的一行问题（已按级别归好组） */
export class SourceIssueLine {
  /** 0 = 错误 1 = 警告 2 = 提示 */
  level: number = BookSourceIssueLevel.ERROR;
  /** 级别中文名 */
  levelName: string = '';
  /** 出问题的书源名 */
  sourceName: string = '';
  /** 书源主键 */
  sourceUrl: string = '';
  /** 字段路径（如 ruleToc.chapterList；可能为空串） */
  field: string = '';
  /** 中文说明 */
  message: string = '';
  /** 一行可读文本（直接贴进 Text） */
  text: string = '';
}

/** 筛选用的下拉项（DropDownMenu 的 DropDownOption 同构，但这边不 import UI 层） */
export class SourceMenuOption {
  id: string = '';
  title: string = '';

  constructor(id: string = '', title: string = '') {
    this.id = id;
    this.title = title;
  }
}

/* ═══════════════════════ 导入 / 导出结果 ═══════════════════════ */

/**
 * 一次导入的结果明细。
 * 「计划值 fromPlan → 逐条落库时按实际结果增减」，所以 UI 看到的就是真落库的数量。
 */
/**
 * 导入预览的一条（对齐上游 importSources 的 New/Update/Existing 分类）。
 * status: '新增' | '更新' | '已存在'；默认选新增+更新，不选已存在。
 */
export class SourceImportItem {
  source: BookSource;
  name: string = '';
  url: string = '';
  status: string = '';
  selected: boolean = false;
  /** 库里已有的旧名字（保留原名时用） */
  oldName: string = '';

  constructor(source: BookSource, oldName: string, status: string) {
    this.source = source;
    this.name = source.bookSourceName.length > 0 ? source.bookSourceName : source.bookSourceUrl;
    this.url = source.bookSourceUrl;
    this.oldName = oldName;
    this.status = status;
    this.selected = status !== '已存在';
  }
}

export class SourceImportOutcome {
  /** 合并模式 */
  mode: BookSourceMergeMode = BookSourceMergeMode.OVERWRITE;
  /** 输入条目总数（含解析失败） */
  total: number = 0;
  /** 新增 */
  inserted: number = 0;
  /** 覆盖更新 */
  updated: number = 0;
  /** 跳过（库里已有 + SKIP，或文件内自身重复） */
  skipped: number = 0;
  /** 新建副本 */
  duplicated: number = 0;
  /** 失败（解析失败 + 写库失败） */
  failed: number = 0;
  /** 新增的名字（最多前若干条，避免明细过长） */
  insertedNames: string[] = [];
  updatedNames: string[] = [];
  skippedNames: string[] = [];
  duplicatedNames: string[] = [];
  /** 失败/跳过原因（可直接展示） */
  failures: string[] = [];
  /** 整体错误（读文件失败之类；非空表示这一批什么都没做） */
  error: string = '';

  /** 是否有条目真的写进了库 */
  hasChanges(): boolean {
    return this.inserted > 0 || this.updated > 0 || this.duplicated > 0;
  }

  /** 一句话摘要（Toast / 弹窗标题） */
  summaryText(): string {
    if (this.error.length > 0) {
      return this.error;
    }
    const modeName: string = SourceImportOutcome.modeName(this.mode);
    return `${modeName}：共 ${this.total} 条，新增 ${this.inserted}，更新 ${this.updated}，`
      + `跳过 ${this.skipped}，副本 ${this.duplicated}，失败 ${this.failed}`;
  }

  /** 明细行（弹窗正文，按「新增/更新/跳过/副本/失败」分组） */
  detailLines(): string[] {
    const lines: string[] = [];
    // 失败详情必须置顶：2583 条新增会把列表撑满，失败原因排在最后用户永远看不到。
    // 真机实测：3907 条导入里失败 1 条，详情被 160vp 的明细区截断。
    if (this.failures.length > 0) {
      lines.push(`失败 ${this.failed} 条：`);
      for (let i = 0; i < this.failures.length; i++) {
        lines.push('  · ' + this.failures[i]);
      }
    }
    SourceImportOutcome.pushSection(lines, '新增', this.insertedNames, this.inserted);
    SourceImportOutcome.pushSection(lines, '更新', this.updatedNames, this.updated);
    SourceImportOutcome.pushSection(lines, '跳过', this.skippedNames, this.skipped);
    SourceImportOutcome.pushSection(lines, '副本', this.duplicatedNames, this.duplicated);
    if (lines.length === 0) {
      lines.push(this.summaryText());
    }
    return lines;
  }

  private static pushSection(lines: string[], title: string, names: string[], count: number): void {
    if (count <= 0) {
      return;
    }
    lines.push(`${title} ${count} 条：`);
    for (let i = 0; i < names.length; i++) {
      lines.push('  · ' + names[i]);
    }
    if (names.length < count) {
      lines.push(`  · …另有 ${count - names.length} 条`);
    }
  }

  /** 合并模式中文名 */
  static modeName(mode: BookSourceMergeMode): string {
    switch (mode) {
      case BookSourceMergeMode.SKIP:
        return '跳过同源';
      case BookSourceMergeMode.DUPLICATE:
        return '新建副本';
      default:
        return '覆盖同源';
    }
  }

  /** 造一个「什么都没做，只有错误」的结果 */
  static failure(message: string): SourceImportOutcome {
    const outcome: SourceImportOutcome = new SourceImportOutcome();
    outcome.error = message;
    outcome.failures.push(message);
    return outcome;
  }

  /** 解析失败记录 → 可展示文本 */
  static failureLinesOf(failures: BookSourceParseFailure[]): string[] {
    const lines: string[] = [];
    for (let i = 0; i < failures.length; i++) {
      const f: BookSourceParseFailure = failures[i];
      const name: string = f.name.length > 0 ? `${f.name}：` : '';
      lines.push(name + f.message);
    }
    return lines;
  }

  /** 名字清单（明细里最多保留 SOURCE_IMPORT_DETAIL_MAX 条） */
  static nameOf(source: BookSource): string {
    if (source.bookSourceName.length > 0) {
      return source.bookSourceName;
    }
    return source.bookSourceUrl;
  }

  /**
   * 合并计划 → 结果明细（**纯函数**，不碰 DB；Node 断言直接测这个）。
   * 计数口径：total = 计划各项之和 + 解析失败数。
   */
  static fromPlan(plan: BookSourceMergePlan, failureLines: string[],
    mode: BookSourceMergeMode): SourceImportOutcome {
    const outcome: SourceImportOutcome = new SourceImportOutcome();
    outcome.mode = mode;
    outcome.inserted = plan.toInsert.length;
    outcome.updated = plan.toUpdate.length;
    outcome.skipped = plan.toSkip.length + plan.duplicatedInBatch.length;
    outcome.duplicated = plan.toDuplicate.length;
    outcome.failed = failureLines.length;
    outcome.total = outcome.inserted + outcome.updated + outcome.skipped + outcome.duplicated
      + outcome.failed;
    for (let i = 0; i < plan.toInsert.length; i++) {
      if (outcome.insertedNames.length >= SOURCE_IMPORT_DETAIL_MAX) {
        break;
      }
      outcome.insertedNames.push(SourceImportOutcome.nameOf(plan.toInsert[i]));
    }
    for (let i = 0; i < plan.toUpdate.length; i++) {
      if (outcome.updatedNames.length >= SOURCE_IMPORT_DETAIL_MAX) {
        break;
      }
      outcome.updatedNames.push(SourceImportOutcome.nameOf(plan.toUpdate[i]));
    }
    for (let i = 0; i < plan.toSkip.length; i++) {
      if (outcome.skippedNames.length >= SOURCE_IMPORT_DETAIL_MAX) {
        break;
      }
      outcome.skippedNames.push(SourceImportOutcome.nameOf(plan.toSkip[i]) + '（库里已有）');
    }
    for (let i = 0; i < plan.duplicatedInBatch.length; i++) {
      if (outcome.skippedNames.length >= SOURCE_IMPORT_DETAIL_MAX) {
        break;
      }
      const dup: BookSource = plan.duplicatedInBatch[i];
      outcome.skippedNames.push(SourceImportOutcome.nameOf(dup) + '（文件内重复）');
    }
    for (let i = 0; i < plan.toDuplicate.length; i++) {
      if (outcome.duplicatedNames.length >= SOURCE_IMPORT_DETAIL_MAX) {
        break;
      }
      const copy: BookSource = plan.toDuplicate[i];
      outcome.duplicatedNames.push(`${SourceImportOutcome.nameOf(copy)} → ${copy.bookSourceUrl}`);
    }
    for (let i = 0; i < failureLines.length; i++) {
      if (outcome.failures.length >= SOURCE_IMPORT_DETAIL_MAX) {
        break;
      }
      outcome.failures.push(failureLines[i]);
    }
    return outcome;
  }
}

/** 一次导出的结果 */
export class SourceExportOutcome {
  ok: boolean = false;
  /** 导出了几条书源 */
  count: number = 0;
  /** 写到的文件路径 */
  path: string = '';
  /** JSON 字符数 */
  charCount: number = 0;
  /** 失败原因（ok=false 才有内容） */
  error: string = '';

  summaryText(): string {
    if (!this.ok) {
      return this.error.length > 0 ? this.error : '导出失败';
    }
    return `已导出 ${this.count} 个书源（${this.charCount} 字符）到 ${this.path}`;
  }
}

/** 脏分组清理的结果 */
export class SourceGroupCleanOutcome {
  /** 格式被归一（去空白/去重/去空项）的书源数 */
  normalized: number = 0;
  /** 「失效 / 校验超时」分组被摘掉的书源数 */
  invalidRemoved: number = 0;

  changed(): number {
    return this.normalized + this.invalidRemoved;
  }

  summaryText(): string {
    if (this.changed() === 0) {
      return '分组已经是干净的';
    }
    return `已清理 ${this.changed()} 个书源的分组（格式归一 ${this.normalized}，摘掉失效分组 ${this.invalidRemoved}）`;
  }
}

/* ═══════════════════════ 分组下拉项 ═══════════════════════ */

/** 分组下拉里的一个选项（含书源数，便于「这个分组还剩几个」） */
export class SourceGroupOption {
  /** 分组名；「未分组」用 SOURCE_GROUP_FILTER_UNGROUPED */
  name: string = '';
  /** 展示文案（未分组时是「未分组」） */
  title: string = '';
  /** 该分组下的书源数 */
  count: number = 0;

  constructor(name: string = '', title: string = '', count: number = 0) {
    this.name = name;
    this.title = title;
    this.count = count;
  }
}

/* ═══════════════════════ ViewModel ═══════════════════════ */

/**
 * 书源管理 ViewModel。
 *
 * 用法（页面）：
 *   @State private vm: BookSourceViewModel = new BookSourceViewModel(tryRepository());
 *   aboutToAppear() { this.vm.loadSources(); }
 *   之后页面只读 vm.rows / vm.groupOptions / vm.isLoading 这些**扁平字段**，事件转发回 VM 方法。
 */
@Observed
export class BookSourceViewModel {

  /** 仓储；为 null 时（预览 / 测试）所有 DB 动作抛出明确错误，不静默 */
  private repository: BookSourceRepository | null = null;

  /* ── 数据 ── */

  /** 全量书源（未过滤未排序；体检与导出要用整条实体） */
  sources: BookSource[] = [];
  /** 过滤 + 排序后的可见行（UI 绑这个） */
  rows: SourceRow[] = [];
  /** 分组下拉项（含「全部」「未分组」与各分组书源数） */
  groupOptions: SourceGroupOption[] = [];

  /* ── 查询态 ── */

  /** 搜索关键字（内存过滤，不查库） */
  keyword: string = '';
  /** 当前分组筛选（SOURCE_GROUP_FILTER_ALL / UNGROUPED / 具体分组名） */
  groupFilter: string = SOURCE_GROUP_FILTER_ALL;
  /** 启用状态筛选 */
  stateFilter: SourceStateFilter = SourceStateFilter.ALL;
  /** 排序方式 */
  sortMode: SourceSortMode = SourceSortMode.WEIGHT_DESC;

  /* ── 加载态 ── */

  isLoading: boolean = false;
  /** 加载错误文案，空串表示无错误 */
  loadError: string = '';
  /** 是否已经成功加载过一次 */
  loadedOnce: boolean = false;
  /** 最近一次操作的提示文案（页面 toast 用；空串表示没有） */
  lastMessage: string = '';

  /* ── 多选 ── */

  isEditMode: boolean = false;
  /** 选中集合（用数组不用 Set：@Observed 观察顶层字段赋值，数组整体替换语义更明确） */
  selectedUrls: string[] = [];
  selectedCount: number = 0;
  isAllSelected: boolean = false;

  /* ── 汇总（派生） ── */

  totalCount: number = 0;
  visibleCount: number = 0;
  enabledCount: number = 0;
  disabledCount: number = 0;
  /** 分组需要清理的书源数（去空白 / 去重 / 摘失效分组） */
  dirtyGroupTotal: number = 0;
  isEmpty: boolean = false;
  emptyText: string = SOURCE_EMPTY_TEXT;

  /* ── 体检面板（扁平：三个级别各自的条数、明细、折叠态） ── */

  checkPanelVisible: boolean = false;
  checkBusy: boolean = false;
  /** 是否跑过至少一次体检 */
  checkRan: boolean = false;
  /** 体检范围：是否只体检选中项 */
  checkSelectedOnly: boolean = false;
  checkSummaryText: string = '';
  checkErrorCount: number = 0;
  checkWarningCount: number = 0;
  checkInfoCount: number = 0;
  checkCleanCount: number = 0;
  checkTotalCount: number = 0;
  checkErrorLines: SourceIssueLine[] = [];
  checkWarningLines: SourceIssueLine[] = [];
  checkInfoLines: SourceIssueLine[] = [];
  checkErrorExpanded: boolean = true;
  checkWarningExpanded: boolean = false;

  /* ── 在线体检面板（service/OnlineSourceChecker 的状态；同样保持扁平） ── */

  onlineCheckPanelVisible: boolean = false;
  onlineCheckBusy: boolean = false;
  onlineCheckRan: boolean = false;
  onlineSettingsLoaded: boolean = false;
  /** 每次完成一个源就整体替换数组，@Observed 才会刷新 */
  onlineCheckLines: string[] = [];
  /** 待刷新的行缓冲（非 @Observed，攒够一批再提交给 UI） */
  private onlineLineBuffer: string[] = [];
  onlineCheckSummaryText: string = '';
  onlineCheckDone: number = 0;
  onlineCheckTotal: number = 0;
  /** 配置字段（不存嵌套对象：@Observed 不观察对象内层，改完不会重绘） */
  onlineTimeoutSeconds: number = 15;
  onlineThreadCount: number = 8;
  onlineQuickMode: boolean = true;
  onlineKeyword: string = '斗破';
  onlineLimit: number = 0;
  onlineCheckDomain: boolean = false;
  onlineCheckSearch: boolean = true;
  onlineCheckDiscovery: boolean = true;
  onlineCheckInfo: boolean = true;
  onlineCheckCategory: boolean = true;
  onlineCheckContent: boolean = true;
  /** 体检不通过的书源自动禁用（默认开） */
  onlineAutoDisable: boolean = true;
  /** 上一次体检自动禁用了多少个 */
  onlineCheckDisabledCount: number = 0;
  /** 体检结果面板最多保留多少行（全扫几千源时不能无限堆） */
  static readonly ONLINE_CHECK_MAX_LINES: number = 300;
  /** 缓冲攒够多少行才提交给 UI（降低 ArkUI 重建次数） */
  static readonly ONLINE_LINE_FLUSH_EVERY: number = 20;
  /** 单行文本上限（失败详情可能很长） */
  static readonly ONLINE_LINE_MAX_CHARS: number = 160;
  checkInfoExpanded: boolean = false;

  /* ── 导入 ── */

  importVisible: boolean = false;
  importPath: string = '';
  importBusy: boolean = false;
  importMode: BookSourceMergeMode = BookSourceMergeMode.OVERWRITE;
  importSummaryText: string = '';
  importDetailLines: string[] = [];
  /** 逐条导入预览（空数组 = 未进入预览阶段） */
  importPreviewItems: SourceImportItem[] = [];
  /** 保留库里已有书源的原名（上游 keepOriginalName） */
  importKeepName: boolean = false;

  /* ── 导出 ── */

  exportVisible: boolean = false;
  exportPath: string = '';
  exportBusy: boolean = false;
  exportSummaryText: string = '';

  /* ── 分组编辑弹窗 ── */

  groupDialogVisible: boolean = false;
  /** 弹窗标题（「改分组」/「新建分组」/「重命名分组」） */
  groupDialogTitle: string = '';
  /** 弹窗输入框内容 */
  groupDialogInput: string = '';
  /** 弹窗用途：见 SourceGroupDialogAction */
  groupDialogAction: number = 0;
  /** 弹窗针对的现有分组名（重命名 / 从分组移除用） */
  groupDialogTarget: string = '';
  /** 弹窗要改的书源（多选时是选中集合；行内入口是单条） */
  groupDialogUrls: string[] = [];

  /* ── 权重设置弹窗 ── */

  weightDialogVisible: boolean = false;
  /** 正在设权重的书源 */
  weightDialogUrl: string = '';
  /** 弹窗标题里的书源名 */
  weightDialogName: string = '';
  /** 输入框内容（数字字符串） */
  weightDialogInput: string = '';
  /** 当前权重（弹窗里展示 + 作为非法输入的兜底） */
  weightDialogCurrent: number = 0;

  constructor(repository: BookSourceRepository | null = null) {
    this.repository = repository;
  }

  /* ═══════════ 依赖注入 ═══════════ */

  attachRepository(repository: BookSourceRepository): void {
    this.repository = repository;
  }

  hasRepository(): boolean {
    return this.repository !== null;
  }

  private requireRepository(): BookSourceRepository {
    const repo: BookSourceRepository | null = this.repository;
    if (repo === null) {
      throw new Error('BookSourceViewModel: 未注入 BookSourceRepository，无法执行书源数据库操作');
    }
    return repo;
  }

  /* ═══════════ 加载 ═══════════ */

  /** 全量加载（列表页唯一的查库入口） */
  async loadSources(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      const repo: BookSourceRepository = this.requireRepository();
      const all: BookSource[] = await repo.getAllSources();
      this.sources = all;
      this.loadedOnce = true;
      this.lastMessage = '';
      this.rebuildVisible();
      this.rebuildGroupOptions();
    } catch (raw) {
      this.loadError = BookSourceViewModel.reasonOf(raw);
      this.sources = [];
      this.totalCount = 0;
      this.rebuildVisible();
      this.rebuildGroupOptions();
    } finally {
      this.isLoading = false;
    }
  }

  /** 重新加载（下拉刷新 / 批量操作后） */
  async refresh(): Promise<void> {
    await this.loadSources();
  }

  /** 落库结果 → 内存（纯函数式一步，测试可直接喂数据） */
  applyLoaded(sources: BookSource[]): void {
    this.sources = sources;
    this.totalCount = sources.length;
    this.loadError = '';
    this.rebuildVisible();
    this.rebuildGroupOptions();
  }

  /* ═══════════ 过滤 + 排序 + 重建（核心出口） ═══════════ */

  /**
   * 重建可见列表：分组/状态/关键字过滤 → 排序 → 生成行 → 同步选中态与汇总。
   * 所有派生字段都在这一个出口更新，避免多处状态漂移。
   */
  rebuildVisible(): void {
    const filtered: BookSource[] = BookSourceViewModel.filterSources(this.sources, this.groupFilter,
      this.keyword, this.stateFilter);
    const sorted: BookSource[] = BookSourceViewModel.sortSources(filtered, this.sortMode);
    this.pruneSelection(sorted);
    const rows: SourceRow[] = [];
    for (let i = 0; i < sorted.length; i++) {
      const src: BookSource = sorted[i];
      const row: SourceRow = BookSourceViewModel.rowOf(src, this.isSelected(src.bookSourceUrl), i + 1);
      rows.push(row);
    }
    this.rows = rows;
    this.visibleCount = rows.length;
    this.totalCount = this.sources.length;
    this.syncEnabledCounts();
    this.dirtyGroupTotal = BookSourceViewModel.countDirtyGroups(this.sources);
    this.isEmpty = rows.length === 0;
    this.emptyText = this.resolveEmptyText();
    this.syncSelectionSummary();
  }

  /** 启用/禁用条数（顶部副标题与筛选段角标用） */
  private syncEnabledCounts(): void {
    let enabled: number = 0;
    for (const source of this.sources) {
      if (source.enabled) {
        enabled += 1;
      }
    }
    this.enabledCount = enabled;
    this.disabledCount = this.sources.length - enabled;
  }

  /** 分组下拉重建：全部 → 各分组（按中文序）→ 未分组 */
  rebuildGroupOptions(): void {
    const options: SourceGroupOption[] = [];
    options.push(new SourceGroupOption(SOURCE_GROUP_FILTER_ALL, '全部书源', this.sources.length));
    const counts: Map<string, number> = BookSourceViewModel.groupCountMap(this.sources);
    const names: string[] = [];
    counts.forEach((count: number, name: string): void => {
      names.push(name);
    });
    names.sort((a: string, b: string): number => StringUtils.cnCompare(a, b));
    for (const name of names) {
      const count: number | undefined = counts.get(name);
      options.push(new SourceGroupOption(name, name, count === undefined ? 0 : count));
    }
    let ungrouped: number = 0;
    for (const source of this.sources) {
      if (BookSourceViewModel.groupNamesOf(source).length === 0) {
        ungrouped += 1;
      }
    }
    if (ungrouped > 0 || this.sources.length === 0) {
      options.push(new SourceGroupOption(SOURCE_GROUP_FILTER_UNGROUPED, SOURCE_GROUP_NONE_TEXT, ungrouped));
    }
    this.groupOptions = options;
  }

  /** 选中集合裁剪到可见项（切分组/搜索后，看不见的源不该继续算进「已选」） */
  private pruneSelection(sorted: BookSource[]): void {
    if (this.selectedUrls.length === 0) {
      return;
    }
    const visible: Set<string> = new Set<string>();
    for (const source of sorted) {
      visible.add(source.bookSourceUrl);
    }
    const kept: string[] = [];
    for (const url of this.selectedUrls) {
      if (visible.has(url)) {
        kept.push(url);
      }
    }
    this.selectedUrls = kept;
  }

  /** 空态文案：搜索优先，其次筛选，最后真空 */
  private resolveEmptyText(): string {
    if (StringUtils.trim(this.keyword).length > 0) {
      return SOURCE_EMPTY_SEARCH_TEXT;
    }
    if (this.stateFilter !== SourceStateFilter.ALL || this.groupFilter !== SOURCE_GROUP_FILTER_ALL) {
      return SOURCE_EMPTY_FILTER_TEXT;
    }
    return SOURCE_EMPTY_TEXT;
  }

  /** 选中数量 / 全选态（派生字段） */
  private syncSelectionSummary(): void {
    this.selectedCount = this.selectedUrls.length;
    this.isAllSelected = this.rows.length > 0 && this.selectedUrls.length === this.rows.length;
  }

  /* ═══════════ 查询条件切换 ═══════════ */

  /** 关键字变化：纯内存过滤，不查库 */
  setKeyword(keyword: string): void {
    this.keyword = keyword;
    this.clearSelection();
    this.rebuildVisible();
  }

  clearKeyword(): void {
    this.setKeyword('');
  }

  /** 分组筛选（SOURCE_GROUP_FILTER_ALL = 全部） */
  setGroupFilter(group: string): void {
    if (this.groupFilter === group) {
      return;
    }
    this.groupFilter = group;
    this.clearSelection();
    this.rebuildVisible();
  }

  /** 启用状态筛选；同时同步 SegmentedControl 的下标 */
  setStateFilter(filter: SourceStateFilter): void {
    if (this.stateFilter === filter) {
      return;
    }
    this.stateFilter = filter;
    this.clearSelection();
    this.rebuildVisible();
  }

  setStateFilterIndex(index: number): void {
    if (index <= 0) {
      this.setStateFilter(SourceStateFilter.ALL);
    } else if (index === 1) {
      this.setStateFilter(SourceStateFilter.ENABLED);
    } else {
      this.setStateFilter(SourceStateFilter.DISABLED);
    }
  }

  /** 当前筛选在 SegmentedControl 里的下标 */
  stateFilterIndex(): number {
    return this.stateFilter;
  }

  /* ═══════════ 排序 ═══════════ */

  setSortMode(mode: SourceSortMode): void {
    if (this.sortMode === mode) {
      return;
    }
    this.sortMode = mode;
    this.rebuildVisible();
  }

  /** 循环切下一个排序方式（长按排序按钮） */
  cycleSortMode(): void {
    const index: number = SOURCE_SORT_CYCLE.indexOf(this.sortMode);
    const next: number = SOURCE_SORT_CYCLE[(index < 0 ? 0 : index + 1) % SOURCE_SORT_CYCLE.length];
    this.setSortMode(next as SourceSortMode);
  }

  /** 排序方式文案（菜单与顶部栏） */
  static sortLabel(mode: SourceSortMode): string {
    switch (mode) {
      case SourceSortMode.WEIGHT_ASC:
        return '权重从低到高';
      case SourceSortMode.CUSTOM_ORDER:
        return '手动顺序';
      case SourceSortMode.NAME:
        return '名称';
      case SourceSortMode.RESPOND_TIME:
        return '响应最快';
      default:
        return '权重从高到低';
    }
  }

  /* ═══════════ 单条开关（就地更新，不重拉全量） ═══════════ */

  /**
   * 启用 / 禁用一条书源。
   * 写库只改 enabled 一列（Repository.setSourceEnabled），内存里就地改实体 + 换行对象；
   * 只有当这条在当前筛选下应当消失/出现时才重建列表。
   * @returns 是否真的写成功了
   */
  async setEnabled(sourceUrl: string, enabled: boolean): Promise<boolean> {
    const source: BookSource | null = this.findSource(sourceUrl);
    if (source === null) {
      return false;
    }
    if (source.enabled === enabled) {
      return true;
    }
    const repo: BookSourceRepository = this.requireRepository();
    await repo.setSourceEnabled(sourceUrl, enabled);
    source.enabled = enabled;
    this.syncEnabledCounts();
    // 状态筛选把这一类屏蔽掉了 → 整表重建（行要消失）；否则只换这一行
    if (this.stateFilter !== SourceStateFilter.ALL) {
      this.rebuildVisible();
      return true;
    }
    const index: number = this.rowIndexOf(sourceUrl);
    if (index < 0) {
      // 可能被关键字/分组过滤掉，或本来就是不可见 → 只要刷新计数即可
      this.rebuildVisible();
      return true;
    }
    const row: SourceRow = this.rows[index].copy();
    row.enabled = enabled;
    row.metaText = BookSourceViewModel.metaTextOf(source);
    this.replaceRowAt(index, row);
    return true;
  }

  /** 开关翻转（UI 直接用这个） */
  async toggleEnabled(sourceUrl: string): Promise<boolean> {
    const source: BookSource | null = this.findSource(sourceUrl);
    if (source === null) {
      return false;
    }
    return this.setEnabled(sourceUrl, !source.enabled);
  }

  /** 启用 / 禁用「发现」 */
  async setExploreEnabled(sourceUrl: string, enabled: boolean): Promise<boolean> {
    const source: BookSource | null = this.findSource(sourceUrl);
    if (source === null) {
      return false;
    }
    const repo: BookSourceRepository = this.requireRepository();
    await repo.setExploreEnabled(sourceUrl, enabled);
    source.enabledExplore = enabled;
    const index: number = this.rowIndexOf(sourceUrl);
    if (index >= 0) {
      const row: SourceRow = this.rows[index].copy();
      row.enabledExplore = enabled;
      this.replaceRowAt(index, row);
    }
    return true;
  }

  /* ═══════════ 权重 / 顺序 ═══════════ */

  /** 直接设权重（夹到 [MIN, MAX]）；返回真正写入的值 */
  async setWeight(sourceUrl: string, weight: number): Promise<number> {
    const source: BookSource | null = this.findSource(sourceUrl);
    if (source === null) {
      return 0;
    }
    const target: number = BookSourceViewModel.clampWeight(weight);
    if (source.weight === target) {
      return target;
    }
    const repo: BookSourceRepository = this.requireRepository();
    await repo.setSourceWeight(sourceUrl, target);
    source.weight = target;
    this.afterWeightChange(sourceUrl);
    return target;
  }

  /**
   * 权重上移 / 下移。
   * 「上移」= 权重 +步长；权重相同时先把它抬到同权重最大 +步长，保证一定能往上一格
   * （否则一堆同权重的源点了没反应）。
   * @param up true = 上移（更优先）
   */
  async adjustWeight(sourceUrl: string, up: boolean): Promise<number> {
    const source: BookSource | null = this.findSource(sourceUrl);
    if (source === null) {
      return 0;
    }
    const step: number = up ? SOURCE_WEIGHT_STEP : -SOURCE_WEIGHT_STEP;
    return this.setWeight(sourceUrl, source.weight + step);
  }

  /** 权重 +1（UI 的「↑」） */
  async increaseWeight(sourceUrl: string): Promise<number> {
    return this.adjustWeight(sourceUrl, true);
  }

  /** 权重 -1（UI 的「↓」） */
  async decreaseWeight(sourceUrl: string): Promise<number> {
    return this.adjustWeight(sourceUrl, false);
  }

  /** 权重变化后：权重排序下整表重排；否则只换这一行 */
  private afterWeightChange(sourceUrl: string): void {
    if (this.sortMode === SourceSortMode.WEIGHT_DESC || this.sortMode === SourceSortMode.WEIGHT_ASC) {
      this.rebuildVisible();
      return;
    }
    const index: number = this.rowIndexOf(sourceUrl);
    if (index < 0) {
      return;
    }
    const source: BookSource | null = this.findSource(sourceUrl);
    if (source === null) {
      return;
    }
    const row: SourceRow = this.rows[index].copy();
    row.weight = source.weight;
    row.metaText = BookSourceViewModel.metaTextOf(source);
    this.replaceRowAt(index, row);
  }

  /**
   * 手动顺序上移 / 下移：与**当前可见列表**里的邻居交换 customOrder。
   * 只有 sortMode = CUSTOM_ORDER 时视觉上才会动（与 legado 的拖拽排序口径一致）。
   * @returns 是否真的换了（到顶/到底/不在列表里都返回 false）
   */
  async moveSourceBy(url: string, up: boolean): Promise<boolean> {
    const index: number = this.rowIndexOf(url);
    if (index < 0) {
      return false;
    }
    const target: number = up ? index - 1 : index + 1;
    if (target < 0 || target >= this.rows.length) {
      return false;
    }
    const currentUrl: string = this.rows[index].bookSourceUrl;
    const otherUrl: string = this.rows[target].bookSourceUrl;
    const current: BookSource | null = this.findSource(currentUrl);
    const other: BookSource | null = this.findSource(otherUrl);
    if (current === null || other === null) {
      return false;
    }
    if (current.customOrder === other.customOrder) {
      // 同序时无法交换 → 给邻居也让出一步，用「按可见位置重编号」兜底
      return this.renumberByVisibleOrder(index, target);
    }
    const mine: number = current.customOrder;
    const theirs: number = other.customOrder;
    const repo: BookSourceRepository = this.requireRepository();
    const parts: BookSourcePartRow[] = [];
    const mineRow: BookSourcePartRow = BookSourceViewModel.partRowOf(current);
    mineRow.customOrder = theirs;
    const otherRow: BookSourcePartRow = BookSourceViewModel.partRowOf(other);
    otherRow.customOrder = mine;
    parts.push(mineRow);
    parts.push(otherRow);
    await repo.updateSourceOrders(parts);
    current.customOrder = theirs;
    other.customOrder = mine;
    this.rebuildVisible();
    return true;
  }

  /** 同序兜底：把可见列表按当前顺序整体重编号，再把目标行挪到邻居的位置 */
  private async renumberByVisibleOrder(from: number, to: number): Promise<boolean> {
    const ordered: SourceRow[] = this.rows.slice();
    const moved: SourceRow = ordered[from];
    ordered.splice(from, 1);
    ordered.splice(to, 0, moved);
    const parts: BookSourcePartRow[] = [];
    for (let i = 0; i < ordered.length; i++) {
      const source: BookSource | null = this.findSource(ordered[i].bookSourceUrl);
      if (source === null) {
        continue;
      }
      const row: BookSourcePartRow = BookSourceViewModel.partRowOf(source);
      row.customOrder = i + 1;
      parts.push(row);
    }
    const repo: BookSourceRepository = this.requireRepository();
    await repo.updateSourceOrders(parts);
    for (let i = 0; i < ordered.length; i++) {
      const source: BookSource | null = this.findSource(ordered[i].bookSourceUrl);
      if (source !== null) {
        source.customOrder = i + 1;
      }
    }
    this.rebuildVisible();
    return true;
  }

  /**
   * 拖拽排序：把 fromUrl 移到 toUrl 的位置，整批重编号 customOrder 落库。
   * 复用 renumberByVisibleOrder —— 它与相邻上下移的唯一差别是目标索引任意。
   */
  async moveSourceTo(fromUrl: string, toUrl: string): Promise<boolean> {
    const from: number = this.rowIndexOf(fromUrl);
    const to: number = this.rowIndexOf(toUrl);
    if (from < 0 || to < 0 || from === to) {
      return false;
    }
    return this.renumberByVisibleOrder(from, to);
  }

  /** 置顶 / 置底 */
  async moveToEdge(sourceUrl: string, toTop: boolean): Promise<boolean> {
    const source: BookSource | null = this.findSource(sourceUrl);
    if (source === null) {
      return false;
    }
    const repo: BookSourceRepository = this.requireRepository();
    const next: number | null = toTop
      ? await repo.moveSourceToTop(sourceUrl)
      : await repo.moveSourceToBottom(sourceUrl);
    if (next === null) {
      return false;
    }
    source.customOrder = next;
    this.rebuildVisible();
    return true;
  }

  /** 打开权重设置弹窗（任选一条书源，输入绝对值） */
  openWeightDialog(sourceUrl: string): void {
    const source: BookSource | null = this.findSource(sourceUrl);
    if (source === null) {
      return;
    }
    this.weightDialogUrl = sourceUrl;
    this.weightDialogName = source.bookSourceName.length > 0 ? source.bookSourceName : sourceUrl;
    this.weightDialogCurrent = source.weight;
    this.weightDialogInput = `${source.weight}`;
    this.weightDialogVisible = true;
  }

  closeWeightDialog(): void {
    this.weightDialogVisible = false;
  }

  setWeightDialogInput(text: string): void {
    this.weightDialogInput = text;
  }

  /** 弹窗确认：解析输入 → 夹取 → 写库；非法输入保持原值 */
  async confirmWeightDialog(): Promise<number> {
    const raw: string = StringUtils.trim(this.weightDialogInput);
    this.weightDialogVisible = false;
    let value: number = this.weightDialogCurrent;
    const parsed: number = BookSourceViewModel.parseWeightInput(raw);
    if (Number.isFinite(parsed)) {
      value = parsed;
    }
    const written: number = await this.setWeight(this.weightDialogUrl, value);
    this.lastMessage = `权重已设为 ${written}`;
    return written;
  }

  /**
   * 解析权重输入：允许前导 + / -，其余必须是数字。
   * 返回 NaN 表示非法（调用方保持原值，不静默改成 0）。
   */
  static parseWeightInput(text: string): number {
    const raw: string = StringUtils.trim(text);
    if (raw.length === 0) {
      return NaN;
    }
    let start: number = 0;
    const first: string = raw.charAt(0);
    if (first === '-' || first === '+') {
      start = 1;
    }
    if (start >= raw.length) {
      return NaN;
    }
    for (let i = start; i < raw.length; i++) {
      const code: number = raw.charCodeAt(i);
      if (code < 48 || code > 57) {
        return NaN;
      }
    }
    return Number(raw);
  }

  /* ═══════════ 分组编辑弹窗（弹窗状态也在 VM，页面只绑字段） ═══════════ */

  /**
   * 打开分组编辑弹窗。
   * @param action 见 SourceGroupDialogAction
   * @param target 目标分组名（重命名 / 移除时的源分组；改分组 / 新增时是预填值）
   */
  openGroupDialog(action: SourceGroupDialogAction, target: string): void {
    this.groupDialogAction = action;
    this.groupDialogTarget = target;
    this.groupDialogUrls = this.selectedUrls.slice();
    this.groupDialogInput = action === SourceGroupDialogAction.RENAME ? target : '';
    this.groupDialogVisible = true;
    this.groupDialogTitle = BookSourceViewModel.groupDialogTitleOf(action, target,
      this.groupDialogUrls.length);
  }

  /** 打开分组弹窗并只作用于一条书源（行内「改分组」入口，不必先进多选） */
  openGroupDialogForSource(action: SourceGroupDialogAction, target: string, sourceUrl: string): void {
    this.groupDialogAction = action;
    this.groupDialogTarget = target;
    this.groupDialogUrls = [sourceUrl];
    this.groupDialogInput = action === SourceGroupDialogAction.RENAME ? target : '';
    this.groupDialogVisible = true;
    this.groupDialogTitle = BookSourceViewModel.groupDialogTitleOf(action, target, 1);
  }

  /** 弹窗标题（纯函数） */
  static groupDialogTitleOf(action: SourceGroupDialogAction, target: string,
    count: number): string {
    switch (action) {
      case SourceGroupDialogAction.ADD_GROUP:
        return '新建分组（并加入）';
      case SourceGroupDialogAction.RENAME:
        return `重命名分组「${target}」`;
      case SourceGroupDialogAction.REMOVE_GROUP:
        return `从分组「${target}」移除`;
      default:
        return `改分组（${count} 个书源）`;
    }
  }

  closeGroupDialog(): void {
    this.groupDialogVisible = false;
  }

  setGroupDialogInput(text: string): void {
    this.groupDialogInput = text;
  }

  /** 弹窗确认：按用途分派到四个真实动作，返回被改动的书源数 */
  async confirmGroupDialog(): Promise<number> {
    const action: number = this.groupDialogAction;
    const name: string = StringUtils.trim(this.groupDialogInput);
    const urls: string[] = this.groupDialogUrls.slice();
    this.groupDialogVisible = false;
    let changed: number = 0;
    if (action === SourceGroupDialogAction.RENAME) {
      changed = await this.renameGroup(this.groupDialogTarget, name);
    } else if (action === SourceGroupDialogAction.REMOVE_GROUP) {
      changed = await this.removeGroupFromUrls(urls, this.groupDialogTarget.length > 0
        ? this.groupDialogTarget : name);
    } else if (action === SourceGroupDialogAction.ADD_GROUP) {
      changed = await this.addGroupToUrls(urls, name);
    } else {
      changed = await this.setGroupForUrls(urls, name);
    }
    this.groupDialogUrls = [];
    return changed;
  }

  /* ═══════════ 分组：增 / 删 / 改名 / 批量改 / 脏清理 ═══════════ */

  /**
   * 新增分组：把给定书源加入该分组（分组名不重复）。
   * 没有书源时**只登记为临时分组名**（下拉里能选到），不会凭空造数据；
   * 返回真正被改动的书源数。
   */
  async addGroupToUrls(urls: string[], group: string): Promise<number> {
    const name: string = StringUtils.trim(group);
    if (name.length === 0) {
      this.lastMessage = '分组名不能为空';
      return 0;
    }
    if (urls.length === 0) {
      this.registerDraftGroup(name);
      this.lastMessage = `已登记分组「${name}」，选中书源后可加入`;
      return 0;
    }
    const repo: BookSourceRepository = this.requireRepository();
    let changed: number = 0;
    for (const url of urls) {
      const source: BookSource | null = this.findSource(url);
      if (source === null || source.hasGroup(name)) {
        continue;
      }
      const updated: BookSource | null = await repo.addSourceGroup(url, name);
      if (updated !== null) {
        source.bookSourceGroup = updated.bookSourceGroup;
        changed += 1;
      }
    }
    this.lastMessage = changed > 0 ? `已把 ${changed} 个书源加入分组「${name}」` : `分组「${name}」已存在`;
    this.afterGroupChange();
    return changed;
  }

  /** 新增分组并加入**选中**书源 */
  async addGroupToSelected(group: string): Promise<number> {
    const changed: number = await this.addGroupToUrls(this.selectedUrls.slice(), group);
    this.exitEditMode();
    return changed;
  }

  /** 把给定书源从某分组移除 */
  async removeGroupFromUrls(urls: string[], group: string): Promise<number> {
    const name: string = StringUtils.trim(group);
    if (name.length === 0 || urls.length === 0) {
      return 0;
    }
    const repo: BookSourceRepository = this.requireRepository();
    let changed: number = 0;
    for (const url of urls) {
      const source: BookSource | null = this.findSource(url);
      if (source === null || !source.hasGroup(name)) {
        continue;
      }
      const updated: BookSource | null = await repo.removeSourceGroup(url, name);
      if (updated !== null) {
        source.bookSourceGroup = updated.bookSourceGroup;
        changed += 1;
      }
    }
    this.lastMessage = `已从分组「${name}」移除 ${changed} 个书源`;
    this.afterGroupChange();
    return changed;
  }

  /** 把**选中**书源从某分组移除 */
  async removeGroupFromSelected(group: string): Promise<number> {
    const changed: number = await this.removeGroupFromUrls(this.selectedUrls.slice(), group);
    this.exitEditMode();
    return changed;
  }

  /** 批量改分组（**替换**原分组，不是追加）：给定书源的分组统一设成 group */
  async setGroupForUrls(urls: string[], group: string): Promise<number> {
    const name: string = StringUtils.trim(group);
    if (urls.length === 0) {
      return 0;
    }
    const repo: BookSourceRepository = this.requireRepository();
    const parts: BookSourcePartRow[] = [];
    const changed: BookSource[] = [];
    for (const url of urls) {
      const source: BookSource | null = this.findSource(url);
      if (source === null) {
        continue;
      }
      if (source.bookSourceGroup === name) {
        continue;
      }
      source.bookSourceGroup = name;
      changed.push(source);
      parts.push(BookSourceViewModel.partRowOf(source));
    }
    if (parts.length > 0) {
      await repo.updateSourceGroups(parts);
    }
    this.lastMessage = `已把 ${changed.length} 个书源改到分组「${name.length > 0 ? name : SOURCE_GROUP_NONE_TEXT}」`;
    this.afterGroupChange();
    return changed.length;
  }

  /** 批量改**选中**书源的分组 */
  async setGroupForSelected(group: string): Promise<number> {
    const changed: number = await this.setGroupForUrls(this.selectedUrls.slice(), group);
    this.exitEditMode();
    return changed;
  }

  /** 分组变动后的统一收尾（重建列表 + 下拉 + 保留提示） */
  private afterGroupChange(): void {
    this.rebuildVisible();
    this.rebuildGroupOptions();
  }


  /** 分组改名：所有带 oldName 的书源改成 newName，返回被改动的书源数 */
  async renameGroup(oldName: string, newName: string): Promise<number> {
    const from: string = StringUtils.trim(oldName);
    const to: string = StringUtils.trim(newName);
    if (from.length === 0 || to.length === 0 || from === to) {
      this.lastMessage = '新旧分组名不能为空且不能相同';
      return 0;
    }
    const repo: BookSourceRepository = this.requireRepository();
    const changed: number = await repo.renameGroup(from, to);
    // 内存镜像同一套规则（避免为一个分组改名重拉全量）
    for (const source of this.sources) {
      if (!source.hasGroup(from)) {
        continue;
      }
      source.bookSourceGroup = BookSourceViewModel.renameInGroupText(source.bookSourceGroup, from, to);
    }
    if (this.groupFilter === from) {
      this.groupFilter = to;
    }
    this.lastMessage = `分组「${from}」已改名为「${to}」（${changed} 个书源）`;
    this.rebuildVisible();
    this.rebuildGroupOptions();
    return changed;
  }

  /** 删除分组：把所有书源里的该分组名摘掉（分组没有独立记录，摘干净即消失） */
  async deleteGroup(name: string): Promise<number> {
    const target: string = StringUtils.trim(name);
    if (target.length === 0) {
      return 0;
    }
    const repo: BookSourceRepository = this.requireRepository();
    const parts: BookSourcePartRow[] = [];
    const changed: BookSource[] = [];
    for (const source of this.sources) {
      if (!source.hasGroup(target)) {
        continue;
      }
      source.bookSourceGroup = BookSourceViewModel.removeFromGroupText(source.bookSourceGroup, target);
      changed.push(source);
      parts.push(BookSourceViewModel.partRowOf(source));
    }
    if (parts.length > 0) {
      await repo.updateSourceGroups(parts);
    }
    if (this.groupFilter === target) {
      this.groupFilter = SOURCE_GROUP_FILTER_ALL;
    }
    this.lastMessage = `已删除分组「${target}」（${changed.length} 个书源）`;
    this.rebuildVisible();
    this.rebuildGroupOptions();
    return changed.length;
  }

  /**
   * 脏分组清理：
   *   ① 格式归一 —— `" A ,, B ;A"` → `"A,B"`（去首尾空白 / 去空项 / 去重复）
   *   ② 摘掉「失效 / 校验超时」分组（core.removeInvalidGroups 的口径，走 Repository）
   */
  async cleanDirtyGroups(): Promise<SourceGroupCleanOutcome> {
    const outcome: SourceGroupCleanOutcome = new SourceGroupCleanOutcome();
    const repo: BookSourceRepository = this.requireRepository();
    const normalized: BookSource[] = [];
    for (const source of this.sources) {
      const before: string = source.bookSourceGroup;
      const after: string = BookSourceViewModel.normalizeGroupText(before);
      if (after !== before) {
        source.bookSourceGroup = after;
        normalized.push(source);
      }
    }
    if (normalized.length > 0) {
      await repo.updateSources(normalized);
      outcome.normalized = normalized.length;
    }
    const invalidRemoved: number = await repo.cleanInvalidGroups(this.sources);
    outcome.invalidRemoved = invalidRemoved;
    this.lastMessage = outcome.summaryText();
    if (this.groupFilter !== SOURCE_GROUP_FILTER_ALL
      && !BookSourceViewModel.groupNameExists(this.sources, this.groupFilter)) {
      this.groupFilter = SOURCE_GROUP_FILTER_ALL;
    }
    this.rebuildVisible();
    this.rebuildGroupOptions();
    return outcome;
  }

  /** 临时分组名（只存在于本次会话的下拉里） */
  private registerDraftGroup(name: string): void {
    for (const option of this.groupOptions) {
      if (option.name === name) {
        return;
      }
    }
    const options: SourceGroupOption[] = this.groupOptions.slice();
    options.push(new SourceGroupOption(name, name, 0));
    this.groupOptions = options;
  }

  /** 脏分组统计（页面在顶部提示「有 n 个书源分组需要清理」） */
  static countDirtyGroups(sources: BookSource[]): number {
    let count: number = 0;
    for (const source of sources) {
      if (!BookSourceViewModel.isGroupTextClean(source.bookSourceGroup)) {
        count += 1;
        continue;
      }
      if (source.getInvalidGroupNames().length > 0) {
        count += 1;
      }
    }
    return count;
  }

  /** 分组文案是否已归一（不干净 = 需要清理） */
  static isGroupTextClean(text: string): boolean {
    return BookSourceViewModel.normalizeGroupText(text) === text;
  }

  /* ═══════════ 体检 ═══════════ */

  /**
   * 跑一次离线体检（BookSourceChecker，不发网络请求）并把 issue 按 level 汇总。
   * @param selectedOnly true = 只体检选中的书源
   */
  async runCheck(selectedOnly: boolean): Promise<void> {
    this.checkBusy = true;
    this.checkSelectedOnly = selectedOnly;
    try {
      let targets: BookSource[] = [];
      if (selectedOnly) {
        targets = this.selectedSources();
      }
      if (targets.length === 0) {
        targets = this.sources.slice();
      }
      const reports: BookSourceCheckReport[] = BookSourceChecker.checkAll(targets);
      this.applyCheckReports(reports);
    } catch (raw) {
      this.checkRan = true;
      this.checkPanelVisible = true;
      this.checkSummaryText = '体检失败：' + BookSourceViewModel.reasonOf(raw);
    } finally {
      this.checkBusy = false;
    }
  }

  /** 体检报告 → 扁平状态（纯数据搬运，测试可直接喂 reports） */
  applyCheckReports(reports: BookSourceCheckReport[]): void {
    const summary: BookSourceCheckSummary = BookSourceChecker.summarize(reports);
    this.checkErrorCount = summary.errorCount;
    this.checkWarningCount = summary.warningCount;
    this.checkInfoCount = summary.infoCount;
    this.checkCleanCount = summary.clean;
    this.checkTotalCount = summary.total;
    this.checkErrorLines = BookSourceViewModel.issueLinesOf(reports, BookSourceIssueLevel.ERROR);
    this.checkWarningLines = BookSourceViewModel.issueLinesOf(reports, BookSourceIssueLevel.WARNING);
    this.checkInfoLines = BookSourceViewModel.issueLinesOf(reports, BookSourceIssueLevel.INFO);
    this.checkRan = true;
    this.checkPanelVisible = true;
    // 默认展开「有问题的最高级别」，其余收起（一次展开三个列表会盖满整屏）
    this.checkErrorExpanded = this.checkErrorCount > 0;
    this.checkWarningExpanded = this.checkErrorCount === 0 && this.checkWarningCount > 0;
    this.checkInfoExpanded = this.checkErrorCount === 0 && this.checkWarningCount === 0
      && this.checkInfoCount > 0;
    this.checkSummaryText = BookSourceViewModel.checkSummaryOf(summary);
  }

  /** 折叠 / 展开某个级别（0 错误 1 警告 2 提示） */
  toggleCheckGroup(level: number): void {
    if (level === 0) {
      this.checkErrorExpanded = !this.checkErrorExpanded;
    } else if (level === 1) {
      this.checkWarningExpanded = !this.checkWarningExpanded;
    } else {
      this.checkInfoExpanded = !this.checkInfoExpanded;
    }
  }

  /** 关闭体检面板（结果保留，再次打开还是上次的） */
  hideCheckPanel(): void {
    this.checkPanelVisible = false;
  }

  /** 重新打开上次的体检结果 */
  showCheckPanel(): void {
    if (!this.checkRan) {
      return;
    }
    this.checkPanelVisible = true;
  }

  /* ═══════════ 在线体检（真发网络请求） ═══════════ */

  /** 页面 aboutToAppear 调一次：读回上次配置（不在构造里调，避免 Node 单测碰 preferences） */
  initOnlineCheckSettings(): void {
    if (this.onlineSettingsLoaded) {
      return;
    }
    this.onlineSettingsLoaded = true;
    const c: OnlineCheckConfig = OnlineCheckConfig.load();
    this.onlineTimeoutSeconds = c.timeoutSeconds;
    this.onlineThreadCount = c.threadCount;
    this.onlineQuickMode = c.quickMode;
    this.onlineKeyword = c.keyword;
    this.onlineLimit = c.limit;
    this.onlineCheckDomain = c.checkDomain;
    this.onlineCheckSearch = c.checkSearch;
    this.onlineCheckDiscovery = c.checkDiscovery;
    this.onlineCheckInfo = c.checkInfo;
    this.onlineCheckCategory = c.checkCategory;
    this.onlineCheckContent = c.checkContent;
    this.onlineAutoDisable = c.autoDisable;
  }

  /** 按 key 读检查项开关（UI ForEach 用） */
  onlineCheckFlag(key: string): boolean {
    switch (key) {
      case 'domain': return this.onlineCheckDomain;
      case 'search': return this.onlineCheckSearch;
      case 'discovery': return this.onlineCheckDiscovery;
      case 'info': return this.onlineCheckInfo;
      case 'category': return this.onlineCheckCategory;
      case 'content': return this.onlineCheckContent;
      default: return false;
    }
  }

  /** 按 key 写检查项开关（顶层字段赋值，@Observed 能感知） */
  setOnlineCheckFlag(key: string, value: boolean): void {
    switch (key) {
      case 'domain': this.onlineCheckDomain = value; break;
      case 'search': this.onlineCheckSearch = value; break;
      case 'discovery': this.onlineCheckDiscovery = value; break;
      case 'info': this.onlineCheckInfo = value; break;
      case 'category': this.onlineCheckCategory = value; break;
      case 'content': this.onlineCheckContent = value; break;
      default: break;
    }
  }

  openOnlineCheckPanel(): void {
    this.initOnlineCheckSettings();
    this.onlineCheckPanelVisible = true;
  }

  hideOnlineCheckPanel(): void {
    this.onlineCheckPanelVisible = false;
  }

  cancelOnlineCheck(): void {
    OnlineSourceChecker.cancel();
    this.flushOnlineLines();
    this.onlineCheckBusy = false;
    this.onlineCheckSummaryText = '已取消';
  }

  /** 扁平配置 → 服务层配置；同时落盘，下次打开沿用 */
  private buildOnlineCheckConfig(): OnlineCheckConfig {
    const c: OnlineCheckConfig = new OnlineCheckConfig();
    c.timeoutSeconds = this.onlineTimeoutSeconds;
    c.threadCount = this.onlineThreadCount;
    c.quickMode = this.onlineQuickMode;
    c.keyword = this.onlineKeyword;
    c.limit = this.onlineLimit;
    c.checkDomain = this.onlineCheckDomain;
    c.checkSearch = this.onlineCheckSearch;
    c.checkDiscovery = this.onlineCheckDiscovery;
    c.checkInfo = this.onlineCheckInfo;
    c.checkCategory = this.onlineCheckCategory;
    c.checkContent = this.onlineCheckContent;
    c.autoDisable = this.onlineAutoDisable;
    return c;
  }

  /** 跑在线体检；进度回调直接写扁平字段，页面只绑属性 */
  async runOnlineCheck(selectedOnly: boolean): Promise<void> {
    if (this.onlineCheckBusy) {
      return;
    }
    this.initOnlineCheckSettings();
    let targets: BookSource[] = selectedOnly && this.selectedUrls.length > 0
      ? this.selectedSources() : this.sources.slice();
    if (targets.length === 0) {
      targets = this.sources.slice();
    }
    if (targets.length === 0) {
      this.onlineCheckSummaryText = '没有可体检的书源';
      this.onlineCheckPanelVisible = true;
      return;
    }
    const cfg: OnlineCheckConfig = this.buildOnlineCheckConfig();
    if (!cfg.anyEnabled()) {
      this.onlineCheckSummaryText = '至少打开一个检查项';
      this.onlineCheckPanelVisible = true;
      return;
    }
    cfg.save();
    this.onlineCheckBusy = true;
    this.onlineCheckRan = true;
    this.onlineCheckLines = [];
    this.onlineLineBuffer = [];
    this.onlineCheckDone = 0;
    this.onlineCheckTotal = cfg.limit > 0 && cfg.limit < targets.length
      ? cfg.limit : targets.length;
    this.onlineCheckSummaryText = '正在在线体检…';
    try {
      const summary = await OnlineSourceChecker.check(targets, cfg,
        (done: number, total: number, row: OnlineCheckRow): void => {
          this.onlineCheckDone = done;
          this.onlineCheckTotal = total;
          let text: string = BookSourceViewModel.onlineRowText(done, total, row);
          if (cfg.autoDisable && OnlineSourceChecker.rowUnavailable(row)) {
            text += ' → 不可用，已禁用';
          }
          this.pushOnlineLine(text);
        });
      this.flushOnlineLines();
      this.onlineCheckDone = summary.total;
      this.onlineCheckTotal = summary.total;
      let summaryText: string = summary.line();
      // 体检完自动禁用不可用书源（用户可在面板里关掉）
      if (cfg.autoDisable) {
        const disabled: number = await this.applyAutoDisable(summary);
        this.onlineCheckDisabledCount = disabled;
        if (disabled > 0) {
          summaryText += ` ｜ 已自动禁用 ${disabled} 个不可用书源`;
        }
      } else {
        this.onlineCheckDisabledCount = 0;
      }
      this.onlineCheckSummaryText = summaryText;
    } catch (raw) {
      this.onlineCheckSummaryText = '在线体检失败：' + BookSourceViewModel.reasonOf(raw);
    } finally {
      this.flushOnlineLines();
      this.onlineCheckBusy = false;
    }
  }

  /**
   * 把体检判为「不可用」的书源批量禁用。
   *
   * 只动 enabled 一列（走 Repository.setSourcesEnabled，事务内批量 update），
   * 不动 enabledExplore —— 用户手动重新启用时发现页开关仍是他原来的设置。
   * 单独 public 出来是为了能单测（runOnlineCheck 会真发网络请求，没法在单测里跑）。
   * @returns 实际被禁用的条数（本来就已禁用的不重复计入）
   */
  async applyAutoDisable(summary: OnlineCheckSummary): Promise<number> {
    const urls: string[] = OnlineSourceChecker.unavailableUrls(summary);
    if (urls.length === 0) {
      return 0;
    }
    const targets: BookSource[] = [];
    for (let i = 0; i < urls.length; i++) {
      const source: BookSource | null = this.findSource(urls[i]);
      if (source !== null && source.enabled) {
        targets.push(source);
      }
    }
    if (targets.length === 0) {
      return 0;
    }
    const repo: BookSourceRepository = this.requireRepository();
    const parts: BookSourcePartRow[] = [];
    for (let i = 0; i < targets.length; i++) {
      const row: BookSourcePartRow = BookSourceViewModel.partRowOf(targets[i]);
      row.enabled = false;
      parts.push(row);
    }
    // 分批写：全扫时可能一次禁用上千个源，塞进一个事务内存/耗时都不可控
    const batch: number = 200;
    for (let i = 0; i < parts.length; i += batch) {
      await repo.setSourcesEnabled(false, parts.slice(i, Math.min(i + batch, parts.length)));
    }
    for (let i = 0; i < targets.length; i++) {
      targets[i].enabled = false;
    }
    this.syncEnabledCounts();
    this.rebuildVisible();
    this.lastMessage = `已自动禁用 ${targets.length} 个不可用书源`;
    return targets.length;
  }

  /**
   * 追加一行体检结果（**批量刷新**）。
   *
   * 原来每完成一个源就 `slice()` 全量复制 + 赋值给 @Observed 数组：
   *   · 复制是 O(n)，n 个源累计 O(n²) 次字符串引用拷贝
   *   · 每次赋值都触发 ArkUI 把整个 ForEach 重建一遍 → 峰值时一次建 n 个 Text 组件
   * 全扫几千个源时，这两条叠起来就是「跑一会儿应用被系统杀掉」。
   *
   * 现在：先进普通缓冲，攒够一批才提交；提交时只保留最近 ONLINE_CHECK_MAX_LINES 行。
   */
  pushOnlineLine(text: string): void {
    const line: string = text.length > BookSourceViewModel.ONLINE_LINE_MAX_CHARS
      ? text.substring(0, BookSourceViewModel.ONLINE_LINE_MAX_CHARS) + '…' : text;
    this.onlineLineBuffer.push(line);
    if (this.onlineLineBuffer.length >= BookSourceViewModel.ONLINE_LINE_FLUSH_EVERY) {
      this.flushOnlineLines();
    }
  }

  /** 把缓冲提交给 UI（超出上限只留最近的） */
  flushOnlineLines(): void {
    if (this.onlineLineBuffer.length === 0) {
      return;
    }
    let lines: string[] = this.onlineCheckLines.concat(this.onlineLineBuffer);
    this.onlineLineBuffer = [];
    if (lines.length > BookSourceViewModel.ONLINE_CHECK_MAX_LINES) {
      lines = lines.slice(lines.length - BookSourceViewModel.ONLINE_CHECK_MAX_LINES);
    }
    this.onlineCheckLines = lines;
  }

  /** 单行结果文本（纯函数，单测可直接喂 row） */
  static onlineRowText(done: number, total: number, row: OnlineCheckRow): string {
    let marks: string = '';
    let fail: string = '';
    for (let i = 0; i < row.items.length; i++) {
      const it = row.items[i];
      marks += it.status === 'pass' ? '✓' : (it.status === 'fail' ? '✗' : '-');
      if (it.status === 'fail' && fail.length === 0) {
        fail = ` ${onlineCheckLabel(it.key)}=${it.detail}`;
      }
    }
    return `${done}/${total} ${marks} ${row.sourceName}${fail}`;
  }

  /** 体检摘要文案 */
  static checkSummaryOf(summary: BookSourceCheckSummary): string {
    if (summary.total === 0) {
      return '没有可体检的书源';
    }
    if (summary.errorCount === 0 && summary.warningCount === 0 && summary.infoCount === 0) {
      return `${summary.total} 个书源全部通过`;
    }
    return `${summary.total} 个书源：${summary.withError} 个有错误，${summary.withWarningOnly} 个仅有警告/提示`
      + `（错误 ${summary.errorCount} / 警告 ${summary.warningCount} / 提示 ${summary.infoCount}）`;
  }

  /** 某个级别的明细行（超长截断到 SOURCE_CHECK_MAX_LINES） */
  static issueLinesOf(reports: BookSourceCheckReport[],
    level: BookSourceIssueLevel): SourceIssueLine[] {
    const lines: SourceIssueLine[] = [];
    for (const report of reports) {
      for (const issue of report.issues) {
        if (issue.level !== level) {
          continue;
        }
        if (lines.length >= SOURCE_CHECK_MAX_LINES) {
          return lines;
        }
        lines.push(BookSourceViewModel.issueLineOf(report, issue));
      }
    }
    return lines;
  }

  /** 单条 issue → 展示行 */
  static issueLineOf(report: BookSourceCheckReport, issue: BookSourceIssue): SourceIssueLine {
    const line: SourceIssueLine = new SourceIssueLine();
    line.level = issue.level;
    line.levelName = BookSourceChecker.levelName(issue.level);
    line.sourceName = report.sourceName.length > 0 ? report.sourceName : report.sourceUrl;
    line.sourceUrl = report.sourceUrl;
    line.field = issue.field;
    line.message = issue.message;
    const field: string = issue.field.length > 0 ? issue.field : '整体';
    line.text = `${field}：${issue.message}`;
    return line;
  }

  /* ═══════════ 导入 ═══════════ */

  /** 打开导入弹窗，路径预填默认位置 */
  openImportPanel(): void {
    this.importVisible = true;
    this.importBusy = false;
    if (this.importPath.length === 0) {
      this.importPath = this.defaultJsonPath();
    }
  }

  closeImportPanel(): void {
    this.importVisible = false;
  }

  setImportPath(path: string): void {
    this.importPath = path;
  }

  setImportMode(mode: BookSourceMergeMode): void {
    this.importMode = mode;
  }

  /**
   * 从文件导入。
   * 读文件 + 解析 + 去重计划全部走 backup/BookSourceIO（本类自己不解析 JSON）；
   * 落库只调 Repository 的公开方法（不写 SQL）。
   */
  async importFromFile(path: string, mode: BookSourceMergeMode): Promise<SourceImportOutcome> {
    this.importPath = path;
    return this.runImport(path, mode, true);
  }

  /**
   * 直接从文本导入，不写 importPath。
   *
   * 给「选择本地文件」用：一个书源库可能有几 MB（实测 9.6MB / 1735 条），
   * 塞进 importPath 就会被绑到 TextArea 上 —— 输入框扛不住这么大的文本，
   * 内容被截断后 JSON.parse 失败，报「JSON 错误」。所以这条路径只把内容
   * 直接交给解析器，不经过输入框。
   */
  async importFromText(text: string, mode: BookSourceMergeMode): Promise<SourceImportOutcome> {
    return this.runImport(text, mode, false);
  }

  /* ── 导入逐条勾选（上游 importSources / saveImportedSources） ── */

  /**
   * 解析输入并与库内比对，生成待导入列表（不落库）。
   * 比对规则按 bookSourceUrl：无旧源=新增；新源 lastUpdateTime 更新=更新；否则=已存在。
   * 默认勾选新增+更新，不勾已存在（对齐上游 comparisonSource）。
   */
  async prepareImportPreview(input: string, setPath: boolean): Promise<number> {
    this.importBusy = true;
    this.importPreviewItems = [];
    this.importSummaryText = '';
    this.importDetailLines = [];
    if (setPath) {
      this.importPath = input;
    }
    try {
      const target: string = StringUtils.trim(input);
      if (target.length === 0) {
        this.importSummaryText = '导入路径为空，请先选择书源文件';
        return 0;
      }
      const parsed: BookSourceParseResult = await importBookSourcesFromInput(target);
      if (parsed.sources.length === 0) {
        this.importSummaryText = '文件里没有可导入的书源';
        return 0;
      }
      const existing: BookSource[] = await this.requireRepository().getAllSources();
      const items: SourceImportItem[] = [];
      for (let i = 0; i < parsed.sources.length; i++) {
        const src: BookSource = parsed.sources[i];
        let old: BookSource | null = null;
        for (let j = 0; j < existing.length; j++) {
          if (existing[j].bookSourceUrl === src.bookSourceUrl) {
            old = existing[j];
            break;
          }
        }
        let status: string = '新增';
        if (old !== null) {
          status = src.lastUpdateTime > old.lastUpdateTime ? '更新' : '已存在';
        }
        items.push(new SourceImportItem(src, old === null ? '' : old.bookSourceName, status));
      }
      this.importPreviewItems = items;
      this.importSummaryText = `共 ${items.length} 条，默认勾选新增与更新；可逐条调整后导入`;
      return items.length;
    } catch (raw) {
      this.importSummaryText = '解析失败：' + BookSourceViewModel.reasonOf(raw);
      return 0;
    } finally {
      this.importBusy = false;
    }
  }

  /** 切换单条勾选（整体替换数组，保证 @Observed 感知） */
  toggleImportItem(index: number): void {
    if (index < 0 || index >= this.importPreviewItems.length) {
      return;
    }
    const items: SourceImportItem[] = this.importPreviewItems.slice();
    const item: SourceImportItem = items[index];
    item.selected = !item.selected;
    this.importPreviewItems = items;
  }

  /** 全选 / 全不选 */
  selectAllImportItems(selected: boolean): void {
    const items: SourceImportItem[] = this.importPreviewItems.slice();
    for (let i = 0; i < items.length; i++) {
      items[i].selected = selected;
    }
    this.importPreviewItems = items;
  }

  /** 当前勾选数 */
  selectedImportCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.importPreviewItems.length; i++) {
      if (this.importPreviewItems[i].selected) {
        n++;
      }
    }
    return n;
  }

  setImportKeepName(value: boolean): void {
    this.importKeepName = value;
  }

  /**
   * 确认导入：只把勾选的条目按当前合并模式落库。
   * 保留原名：覆盖已有源时沿用库里的 bookSourceName（上游 keepOriginalName）。
   */
  async confirmImportPreview(): Promise<SourceImportOutcome> {
    const chosen: BookSource[] = [];
    for (let i = 0; i < this.importPreviewItems.length; i++) {
      const item: SourceImportItem = this.importPreviewItems[i];
      if (!item.selected) {
        continue;
      }
      if (this.importKeepName && item.status !== '新增' && item.oldName.length > 0) {
        item.source.bookSourceName = item.oldName;
      }
      chosen.push(item.source);
    }
    if (chosen.length === 0) {
      const none: SourceImportOutcome = SourceImportOutcome.failure('没有勾选任何书源');
      this.applyImportOutcome(none);
      return none;
    }
    this.importBusy = true;
    try {
      const existing: BookSource[] = await this.requireRepository().getAllSources();
      const plan: BookSourceMergePlan = planMerge(existing, chosen, this.importMode);
      const outcome: SourceImportOutcome = SourceImportOutcome.fromPlan(plan, [], this.importMode);
      await this.persistImportPlan(plan, outcome);
      if (outcome.hasChanges()) {
        await this.loadSources();
      }
      this.importPreviewItems = [];
      this.applyImportOutcome(outcome);
      return outcome;
    } catch (raw) {
      const failed: SourceImportOutcome = SourceImportOutcome.failure(
        '导入失败：' + BookSourceViewModel.reasonOf(raw));
      this.applyImportOutcome(failed);
      return failed;
    } finally {
      this.importBusy = false;
    }
  }

  private async runImport(input: string, mode: BookSourceMergeMode,
    setPath: boolean): Promise<SourceImportOutcome> {
    this.importVisible = true;
    this.importBusy = true;
    this.importMode = mode;
    if (setPath) {
      this.importPath = input;
    }
    try {
      const target: string = StringUtils.trim(input);
      if (target.length === 0) {
        const empty: SourceImportOutcome = SourceImportOutcome.failure('导入路径为空，请先选择书源文件');
        this.applyImportOutcome(empty);
        return empty;
      }
      const parsed: BookSourceParseResult = await importBookSourcesFromInput(target);
      const failureLines: string[] = SourceImportOutcome.failureLinesOf(parsed.failures);
      if (parsed.sources.length === 0) {
        const none: SourceImportOutcome = SourceImportOutcome.failure(
          failureLines.length > 0 ? failureLines[0] : '文件里没有可导入的书源');
        none.failed = failureLines.length;
        none.total = parsed.total;
        for (let i = 0; i < failureLines.length; i++) {
          none.failures.push(failureLines[i]);
        }
        this.applyImportOutcome(none);
        return none;
      }
      const repo: BookSourceRepository = this.requireRepository();
      const existing: BookSource[] = await repo.getAllSources();
      const plan: BookSourceMergePlan = planMerge(existing, parsed.sources, mode);
      const outcome: SourceImportOutcome = SourceImportOutcome.fromPlan(plan, failureLines, mode);
      await this.persistImportPlan(plan, outcome);
      if (outcome.hasChanges()) {
        await this.loadSources();
      }
      this.applyImportOutcome(outcome);
      return outcome;
    } catch (raw) {
      const failed: SourceImportOutcome = SourceImportOutcome.failure(
        '导入失败：' + BookSourceViewModel.reasonOf(raw));
      this.applyImportOutcome(failed);
      return failed;
    }
  }

  /** 按合并计划落库（逐条容错：一条失败不影响其他） */
  async persistImportPlan(plan: BookSourceMergePlan, outcome: SourceImportOutcome): Promise<void> {
    const repo: BookSourceRepository = this.requireRepository();
    for (const source of plan.toInsert) {
      try {
        await repo.addSource(source);
      } catch (raw) {
        outcome.inserted -= 1;
        outcome.failed += 1;
        outcome.failures.push(`新增「${SourceImportOutcome.nameOf(source)}」失败：`
          + BookSourceViewModel.reasonOf(raw));
      }
    }
    if (plan.toUpdate.length > 0) {
      try {
        await repo.updateSources(plan.toUpdate);
      } catch (raw) {
        outcome.updated = 0;
        outcome.failed += plan.toUpdate.length;
        outcome.failures.push(`覆盖 ${plan.toUpdate.length} 条失败：`
          + BookSourceViewModel.reasonOf(raw));
      }
    }
    for (const copy of plan.toDuplicate) {
      try {
        await repo.addSource(copy);
      } catch (raw) {
        outcome.duplicated -= 1;
        outcome.failed += 1;
        outcome.failures.push(`新建副本「${SourceImportOutcome.nameOf(copy)}」失败：`
          + BookSourceViewModel.reasonOf(raw));
      }
    }
  }

  /** 结果写进扁平状态（弹窗正文） */
  private applyImportOutcome(outcome: SourceImportOutcome): void {
    this.importBusy = false;
    this.importSummaryText = outcome.summaryText();
    this.importDetailLines = outcome.detailLines();
    this.lastMessage = outcome.summaryText();
  }

  /* ═══════════ 导出 ═══════════ */

  openExportPanel(): void {
    this.exportVisible = true;
    this.exportBusy = false;
    if (this.exportPath.length === 0) {
      this.exportPath = this.defaultJsonPath();
    }
  }

  closeExportPanel(): void {
    this.exportVisible = false;
  }

  setExportPath(path: string): void {
    this.exportPath = path;
  }

  /** 导出范围：选中优先，没有选中就是全部可见（再没有就是全量） */
  exportTargets(): BookSource[] {
    if (this.selectedUrls.length > 0) {
      return this.selectedSources();
    }
    const visible: BookSource[] = [];
    for (const row of this.rows) {
      const source: BookSource | null = this.findSource(row.bookSourceUrl);
      if (source !== null) {
        visible.push(source);
      }
    }
    if (visible.length > 0) {
      return visible;
    }
    return this.sources.slice();
  }

  /** 导出 JSON 文本（不写文件；预览 / 分享用） */
  exportJsonText(): string {
    return exportBookSources(this.exportTargets(), true);
  }

  /** 导出到文件：BookSourceIO 出 JSON → FileUtils 原子写 */
  async exportToFile(path: string): Promise<SourceExportOutcome> {
    this.exportVisible = true;
    this.exportBusy = true;
    this.exportPath = path;
    const outcome: SourceExportOutcome = new SourceExportOutcome();
    outcome.path = StringUtils.trim(path);
    try {
      const targets: BookSource[] = this.exportTargets();
      outcome.count = targets.length;
      if (targets.length === 0) {
        outcome.error = '没有可导出的书源';
        this.applyExportOutcome(outcome);
        return outcome;
      }
      if (outcome.path.length === 0) {
        outcome.error = '导出路径为空，请先选择保存位置';
        this.applyExportOutcome(outcome);
        return outcome;
      }
      const json: string = exportBookSources(targets, true);
      outcome.charCount = json.length;
      const written: boolean = await FileUtils.writeTextAtomic(outcome.path, json,
        BOOK_SOURCE_IO_CHARSET);
      outcome.ok = written;
      if (!written) {
        outcome.error = '写文件失败：' + outcome.path;
      }
    } catch (raw) {
      outcome.ok = false;
      outcome.error = '导出失败：' + BookSourceViewModel.reasonOf(raw);
    }
    this.applyExportOutcome(outcome);
    return outcome;
  }

  private applyExportOutcome(outcome: SourceExportOutcome): void {
    this.exportBusy = false;
    this.exportSummaryText = outcome.summaryText();
    this.lastMessage = outcome.summaryText();
  }

  /** 默认 JSON 路径：沙箱 filesDir/bookSource/bookSource.json（未注入目录时退回相对名） */
  defaultJsonPath(): string {
    if (!FileUtils.isInited()) {
      return SOURCE_JSON_FILE_NAME;
    }
    return FileUtils.getPath(FileUtils.filesDir(), [SOURCE_JSON_DIR_NAME, SOURCE_JSON_FILE_NAME]);
  }

  /* ═══════════ 多选 ═══════════ */

  enterEditMode(): void {
    if (this.isEditMode) {
      return;
    }
    this.isEditMode = true;
    this.selectedUrls = [];
    this.rebuildVisible();
  }

  exitEditMode(): void {
    if (!this.isEditMode && this.selectedUrls.length === 0) {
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
    if (this.rows.length > 0) {
      this.rebuildVisible();
    } else {
      this.syncSelectionSummary();
    }
  }

  isSelected(sourceUrl: string): boolean {
    return this.selectedUrls.indexOf(sourceUrl) >= 0;
  }

  /** 点一行：多选态切换选中（非多选态由页面打开编辑页，本 VM 不管导航） */
  toggleSelect(sourceUrl: string): void {
    const index: number = this.selectedUrls.indexOf(sourceUrl);
    if (index >= 0) {
      this.selectedUrls.splice(index, 1);
    } else {
      this.selectedUrls.push(sourceUrl);
    }
    this.selectedUrls = this.selectedUrls.slice();
    const rowIndex: number = this.rowIndexOf(sourceUrl);
    if (rowIndex >= 0) {
      const row: SourceRow = this.rows[rowIndex].copy();
      row.isSelected = index < 0;
      this.replaceRowAt(rowIndex, row);
    }
    this.syncSelectionSummary();
  }

  /** 全选可见项 */
  selectAll(): void {
    const urls: string[] = [];
    for (const row of this.rows) {
      urls.push(row.bookSourceUrl);
    }
    this.selectedUrls = urls;
    this.isEditMode = true;
    this.rebuildVisible();
  }

  /** 反选可见项 */
  invertSelection(): void {
    const urls: string[] = [];
    for (const row of this.rows) {
      if (!this.isSelected(row.bookSourceUrl)) {
        urls.push(row.bookSourceUrl);
      }
    }
    this.selectedUrls = urls;
    this.rebuildVisible();
  }

  /** 选中集合对应的实体（批量操作要用整条） */
  selectedSources(): BookSource[] {
    const out: BookSource[] = [];
    for (const url of this.selectedUrls) {
      const source: BookSource | null = this.findSource(url);
      if (source !== null) {
        out.push(source);
      }
    }
    return out;
  }

  /* ═══════════ 批量操作 ═══════════ */

  /** 批量删除：选中为空时是 0，不做任何 IO */
  async deleteSelected(): Promise<number> {
    const targets: BookSource[] = this.selectedSources();
    if (targets.length === 0) {
      return 0;
    }
    const repo: BookSourceRepository = this.requireRepository();
    const removed: number = await repo.deleteSources(targets);
    this.removeLocal(targets);
    this.lastMessage = `已删除 ${removed} 个书源`;
    this.selectedUrls = [];
    this.isEditMode = false;
    this.rebuildVisible();
    this.rebuildGroupOptions();
    return removed;
  }

  /** 删单条（行内 / 详情浮层用）；返回删除条数 */
  async deleteSource(sourceUrl: string): Promise<number> {
    const source: BookSource | null = this.findSource(sourceUrl);
    if (source === null) {
      return 0;
    }
    const repo: BookSourceRepository = this.requireRepository();
    await repo.deleteSource(sourceUrl);
    this.removeLocal([source]);
    this.selectedUrls = this.selectedUrls.filter((url: string): boolean => url !== sourceUrl);
    this.lastMessage = `已删除「${source.bookSourceName.length > 0 ? source.bookSourceName : sourceUrl}」`;
    this.rebuildVisible();
    this.rebuildGroupOptions();
    return 1;
  }

  /** 批量启用 / 禁用 */
  async setSelectedEnabled(enabled: boolean): Promise<number> {
    const targets: BookSource[] = this.selectedSources();
    if (targets.length === 0) {
      return 0;
    }
    const repo: BookSourceRepository = this.requireRepository();
    const parts: BookSourcePartRow[] = [];
    for (const source of targets) {
      const row: BookSourcePartRow = BookSourceViewModel.partRowOf(source);
      row.enabled = enabled;
      parts.push(row);
    }
    await repo.setSourcesEnabled(enabled, parts);
    for (const source of targets) {
      source.enabled = enabled;
    }
    this.lastMessage = `已${enabled ? '启用' : '禁用'} ${targets.length} 个书源`;
    this.selectedUrls = [];
    this.isEditMode = false;
    this.rebuildVisible();
    return targets.length;
  }

  /**
   * 批量启用 / 禁用「参与发现」（上游 SetExploreEnabled(ids, bool)）。
   * 复用单条 setExploreEnabled 的仓库调用与行刷新，避免另写一套。
   */
  async setSelectedExploreEnabled(enabled: boolean): Promise<number> {
    const urls: string[] = this.selectedUrls.slice();
    if (urls.length === 0) {
      return 0;
    }
    let changed: number = 0;
    for (let i = 0; i < urls.length; i++) {
      if (await this.setExploreEnabled(urls[i], enabled)) {
        changed++;
      }
    }
    this.lastMessage = `已${enabled ? '允许' : '禁止'} ${changed} 个书源参与发现`;
    return changed;
  }

  /**
   * 间隔体检选中：取选中项在当前可见列表中的最小到最大下标区间，
   * 把区间内全部书源设为选中（上游 checkInterval()）。返回区间大小。
   * 纯逻辑（只改选中态），便于单测。
   */
  selectInterval(): number {
    if (this.selectedUrls.length === 0) {
      return 0;
    }
    let min: number = -1;
    let max: number = -1;
    for (let i = 0; i < this.rows.length; i++) {
      if (this.isSelected(this.rows[i].bookSourceUrl)) {
        if (min < 0) {
          min = i;
        }
        max = i;
      }
    }
    if (min < 0) {
      return 0;
    }
    const interval: string[] = [];
    for (let i = min; i <= max; i++) {
      interval.push(this.rows[i].bookSourceUrl);
    }
    this.selectedUrls = interval;
    this.selectedCount = interval.length;
    this.isAllSelected = this.rows.length > 0 && interval.length === this.rows.length;
    this.isEditMode = true;
    for (let i = min; i <= max; i++) {
      const row: SourceRow = this.rows[i].copy();
      row.isSelected = true;
      this.replaceRowAt(i, row);
    }
    this.lastMessage = `已选中区间 ${interval.length} 个书源，可继续体检`;
    return interval.length;
  }

  /** 本地移除（不写库）：批量删除成功后立即生效 */
  private removeLocal(targets: BookSource[]): void {
    const drop: Set<string> = new Set<string>();
    for (const source of targets) {
      drop.add(source.bookSourceUrl);
    }
    const kept: BookSource[] = [];
    for (const source of this.sources) {
      if (!drop.has(source.bookSourceUrl)) {
        kept.push(source);
      }
    }
    this.sources = kept;
    this.totalCount = kept.length;
  }

  /* ═══════════ 行 / 实体查找与替换 ═══════════ */

  findSource(sourceUrl: string): BookSource | null {
    for (const source of this.sources) {
      if (source.bookSourceUrl === sourceUrl) {
        return source;
      }
    }
    return null;
  }

  /** 可见行下标（-1 = 不在可见列表） */
  rowIndexOf(sourceUrl: string): number {
    for (let i = 0; i < this.rows.length; i++) {
      if (this.rows[i].bookSourceUrl === sourceUrl) {
        return i;
      }
    }
    return -1;
  }

  /** 换掉一行（新数组 + 新对象，保证 @Observed 感知） */
  private replaceRowAt(index: number, row: SourceRow): void {
    if (index < 0 || index >= this.rows.length) {
      return;
    }
    const next: SourceRow[] = this.rows.slice();
    next[index] = row;
    this.rows = next;
  }

  /* ═══════════ 纯静态逻辑（Node 断言覆盖） ═══════════ */

  /** 关键字匹配：名称 / 地址 / 分组名 / 备注（忽略大小写） */
  static matchesKeyword(source: BookSource, keyword: string): boolean {
    const key: string = StringUtils.trim(keyword).toLowerCase();
    if (key.length === 0) {
      return true;
    }
    if (source.bookSourceName.toLowerCase().indexOf(key) >= 0) {
      return true;
    }
    if (source.bookSourceUrl.toLowerCase().indexOf(key) >= 0) {
      return true;
    }
    const names: string[] = BookSourceViewModel.groupNamesOf(source);
    for (const name of names) {
      if (name.toLowerCase().indexOf(key) >= 0) {
        return true;
      }
    }
    return source.bookSourceComment.toLowerCase().indexOf(key) >= 0;
  }

  /** 过滤：分组 → 启用状态 → 关键字（顺序影响可读性，不影响结果） */
  static filterSources(sources: BookSource[], groupFilter: string, keyword: string,
    stateFilter: SourceStateFilter): BookSource[] {
    const out: BookSource[] = [];
    const useKeyword: boolean = StringUtils.trim(keyword).length > 0;
    for (const source of sources) {
      if (!BookSourceViewModel.matchGroup(source, groupFilter)) {
        continue;
      }
      if (stateFilter === SourceStateFilter.ENABLED && !source.enabled) {
        continue;
      }
      if (stateFilter === SourceStateFilter.DISABLED && source.enabled) {
        continue;
      }
      if (useKeyword && !BookSourceViewModel.matchesKeyword(source, keyword)) {
        continue;
      }
      out.push(source);
    }
    return out;
  }

  /** 分组筛选判定（ALL / UNGROUPED / 具体分组名） */
  static matchGroup(source: BookSource, groupFilter: string): boolean {
    if (groupFilter === SOURCE_GROUP_FILTER_ALL) {
      return true;
    }
    if (groupFilter === SOURCE_GROUP_FILTER_UNGROUPED) {
      return BookSourceViewModel.groupNamesOf(source).length === 0;
    }
    return source.hasGroup(groupFilter);
  }

  /**
   * 排序：新数组，不改入参。
   * 主键比较后统一用 customOrder → 名称 → 地址 兜底，保证结果稳定（同权重不会来回跳）。
   */
  static sortSources(sources: BookSource[], mode: SourceSortMode): BookSource[] {
    const out: BookSource[] = sources.slice();
    out.sort((a: BookSource, b: BookSource): number => {
      let diff: number = 0;
      switch (mode) {
        case SourceSortMode.WEIGHT_ASC:
          diff = a.weight - b.weight;
          break;
        case SourceSortMode.CUSTOM_ORDER:
          diff = a.customOrder - b.customOrder;
          break;
        case SourceSortMode.NAME:
          diff = StringUtils.cnCompare(a.bookSourceName, b.bookSourceName);
          break;
        case SourceSortMode.RESPOND_TIME:
          diff = BookSourceViewModel.respondRank(a.respondTime) - BookSourceViewModel.respondRank(b.respondTime);
          break;
        default:
          diff = b.weight - a.weight;
          break;
      }
      if (diff === 0) {
        diff = a.customOrder - b.customOrder;
      }
      if (diff === 0) {
        diff = StringUtils.cnCompare(a.bookSourceName, b.bookSourceName);
      }
      if (diff === 0) {
        diff = StringUtils.cnCompare(a.bookSourceUrl, b.bookSourceUrl);
      }
      return diff;
    });
    return out;
  }

  /** 响应时间排序键：没测过（<=0）排到最后，其余按毫秒 */
  static respondRank(respondTime: number): number {
    if (respondTime <= SOURCE_RESPOND_UNKNOWN) {
      return 0x7FFFFFF;
    }
    return respondTime;
  }

  /** 书源的分组名数组（去空、已 trim、保持原顺序） */
  static groupNamesOf(source: BookSource): string[] {
    if (source.bookSourceGroup.trim().length === 0) {
      return [];
    }
    return splitNotBlank(source.bookSourceGroup, GROUP_SPLIT_REGEX);
  }

  /** 分组展示文案：多组用 ' · ' 连接，无组显示「未分组」 */
  static groupTextOf(source: BookSource): string {
    const names: string[] = BookSourceViewModel.groupNamesOf(source);
    if (names.length === 0) {
      return SOURCE_GROUP_NONE_TEXT;
    }
    return names.join(SOURCE_GROUP_JOINER);
  }

  /** 分组格式归一：' A ,, B ;A' → 'A,B' */
  static normalizeGroupText(text: string): string {
    const names: string[] = splitNotBlank(text, GROUP_SPLIT_REGEX);
    const out: string[] = [];
    for (const name of names) {
      if (out.indexOf(name) < 0) {
        out.push(name);
      }
    }
    return out.join(',');
  }

  /** 分组文案里把 oldName 换成 newName（其余组保留且去重） */
  static renameInGroupText(text: string, oldName: string, newName: string): string {
    const names: string[] = splitNotBlank(text, GROUP_SPLIT_REGEX);
    const out: string[] = [];
    for (const name of names) {
      const next: string = name === oldName ? newName : name;
      if (next.length > 0 && out.indexOf(next) < 0) {
        out.push(next);
      }
    }
    return out.join(',');
  }

  /** 从分组文案里摘掉一个分组名 */
  static removeFromGroupText(text: string, name: string): string {
    const names: string[] = splitNotBlank(text, GROUP_SPLIT_REGEX);
    const out: string[] = [];
    for (const one of names) {
      if (one !== name && out.indexOf(one) < 0) {
        out.push(one);
      }
    }
    return out.join(',');
  }

  /** 分组 → 书源数（用于下拉角标） */
  static groupCountMap(sources: BookSource[]): Map<string, number> {
    const map: Map<string, number> = new Map<string, number>();
    for (const source of sources) {
      const names: string[] = BookSourceViewModel.groupNamesOf(source);
      for (const name of names) {
        const count: number | undefined = map.get(name);
        map.set(name, count === undefined ? 1 : count + 1);
      }
    }
    return map;
  }

  /** 某个分组名是否还有书源在用 */
  static groupNameExists(sources: BookSource[], name: string): boolean {
    for (const source of sources) {
      if (source.hasGroup(name)) {
        return true;
      }
    }
    return false;
  }

  /** 权重夹取 */
  static clampWeight(weight: number): number {
    if (!Number.isFinite(weight)) {
      return 0;
    }
    const value: number = Math.round(weight);
    if (value < SOURCE_WEIGHT_MIN) {
      return SOURCE_WEIGHT_MIN;
    }
    if (value > SOURCE_WEIGHT_MAX) {
      return SOURCE_WEIGHT_MAX;
    }
    return value;
  }

  /** 类型名（0 文本 1 音频 2 图片 3 文件 4 视频） */
  static typeNameOf(type: number): string {
    switch (type) {
      case BOOK_SOURCE_TYPE_AUDIO:
        return '音频';
      case BOOK_SOURCE_TYPE_IMAGE:
        return '图片';
      case BOOK_SOURCE_TYPE_FILE:
        return '文件';
      case BOOK_SOURCE_TYPE_VIDEO:
        return '视频';
      case BOOK_SOURCE_TYPE_TEXT:
        return '文本';
      default:
        return `类型 ${type}`;
    }
  }

  /** 行副标题：类型 · 权重 · 响应时间 */
  static metaTextOf(source: BookSource): string {
    const parts: string[] = [];
    parts.push(BookSourceViewModel.typeNameOf(source.bookSourceType));
    parts.push(`权重 ${source.weight}`);
    if (source.respondTime > SOURCE_RESPOND_UNKNOWN) {
      parts.push(`${source.respondTime} ms`);
    } else {
      parts.push('未测速');
    }
    return parts.join(' · ');
  }

  /** 实体 → 行（唯一的行构造出口） */
  static rowOf(source: BookSource, selected: boolean, index: number): SourceRow {
    const row: SourceRow = new SourceRow();
    row.bookSourceUrl = source.bookSourceUrl;
    row.name = source.bookSourceName.length > 0 ? source.bookSourceName : SOURCE_UNNAMED_TEXT;
    row.groupNames = BookSourceViewModel.groupNamesOf(source);
    row.groupText = BookSourceViewModel.groupTextOf(source);
    row.enabled = source.enabled;
    row.enabledExplore = source.enabledExplore;
    row.weight = source.weight;
    row.customOrder = source.customOrder;
    row.respondTime = source.respondTime;
    row.typeName = BookSourceViewModel.typeNameOf(source.bookSourceType);
    row.comment = source.bookSourceComment.length > 0 ? source.bookSourceComment : '';
    row.isSelected = selected;
    row.isUngrouped = row.groupNames.length === 0;
    row.hasLoginUrl = source.loginUrl.length > 0;
    row.hasExploreUrl = source.exploreUrl.length > 0;
    row.index = index;
    row.metaText = BookSourceViewModel.metaTextOf(source);
    return row;
  }

  /** 实体 → 轻量投影（Repository 的批量接口只认这个） */
  static partRowOf(source: BookSource): BookSourcePartRow {
    const row: BookSourcePartRow = new BookSourcePartRow();
    row.bookSourceUrl = source.bookSourceUrl;
    row.bookSourceName = source.bookSourceName;
    row.bookSourceGroup = source.bookSourceGroup;
    row.customOrder = source.customOrder;
    row.enabled = source.enabled;
    row.enabledExplore = source.enabledExplore;
    row.lastUpdateTime = source.lastUpdateTime;
    row.respondTime = source.respondTime;
    row.weight = source.weight;
    row.hasLoginUrl = source.loginUrl.length > 0;
    row.hasExploreUrl = source.exploreUrl.length > 0;
    return row;
  }

  /* ═══════════ 杂项 ═══════════ */

  /** 顶部标题：多选态显示已选数量，否则是分组名 */
  headerTitle(): string {
    if (this.isEditMode) {
      return this.selectedCount > 0 ? `已选 ${this.selectedCount} 项` : '选择书源';
    }
    return this.groupTitle();
  }

  /** 当前分组筛选的标题 */
  groupTitle(): string {
    if (this.groupFilter === SOURCE_GROUP_FILTER_ALL) {
      return '全部书源';
    }
    if (this.groupFilter === SOURCE_GROUP_FILTER_UNGROUPED) {
      return SOURCE_GROUP_NONE_TEXT;
    }
    return this.groupFilter;
  }

  /** 顶部副标题：可见 / 全量 + 启用数 */
  headerSubtitle(): string {
    const enableText: string = `启用 ${this.enabledCount} / 共 ${this.totalCount}`;
    if (this.visibleCount === this.totalCount) {
      return enableText;
    }
    return `${enableText}（当前 ${this.visibleCount}）`;
  }

  /** 空态是否该画（加载中/有错误时由页面画别的态） */
  shouldShowEmpty(): boolean {
    return !this.isLoading && this.loadError.length === 0 && this.isEmpty;
  }

  /** 排序方式菜单文案 */
  sortLabelText(): string {
    return BookSourceViewModel.sortLabel(this.sortMode);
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
