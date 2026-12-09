/**
 * 书源管理页 —— 只做属性绑定与事件转发
 *
 * 迁移自 legado:
 *   · ui/config/bookSource/BookSourceScreen.kt（顶部搜索 + 分组下拉 + 排序菜单 + 列表 + 底部批量条）
 *   · ui/config/bookSource/BookSourceAdapter.kt（每行：名称 / 分组 / 启用开关 / 权重）
 *   · ui/config/bookSource/CheckSourceDialog.kt（体检结果面板，按级别分组可折叠）
 *   · help/storage/Restore.kt / Backup.kt 的导入导出入口（文件路径选择弹窗）
 *
 * ⚠️ 本文件里**没有任何会算错的逻辑**：过滤、排序、分组折算、权重夹取、
 * 多选集合、体检分级、导入结果汇总、导出内容全在 viewmodel/BookSourceViewModel.ets
 * （普通 class，可被 .compiler 真检查 + Node 断言）。
 * 原因见 docs/UI-layer-verification-limits.md：检查器会把 build() 体整个清空，build() 内零类型检查。
 * 这里留下的非 build 方法只有「取色 token」与「事件转发」两类。
 *
 * 组件层声明不在本工程类型集里（.compiler/types 只覆盖 @ohos.* 模块层）的部分，
 * 沿用 P4 书架页的处理办法：不用 CustomDialogController / bindMenu，改用页面内浮层自绘，
 * 配色口径与 ui/AppDialog、ui/ListItem 一致（真机接入完整 SDK 后可原地替换）。
 */
import { HIcon } from '../ui/HarmonyIcon';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { HMOS_TOUCH_TARGET_MIN,
  HMOS_DIALOG_MAX_WIDTH
} from '../theme/HmosTokens';
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { pasteboard } from '@kit.BasicServicesKit';
import {
  BookSourceViewModel,
  SourceRow,
  SourceGroupOption,
  SourceGroupDialogAction,
  SourceGroupCleanOutcome,
  SourceImportOutcome,
  SourceImportItem,
  SourceExportOutcome,
  SourceIssueLine,
  SourceSortMode,
  SourceStateFilter,
  SOURCE_STATE_FILTER_LABELS,
  SOURCE_GROUP_FILTER_ALL,
  SOURCE_GROUP_FILTER_UNGROUPED,
  SOURCE_WEIGHT_MAX,
  SOURCE_WEIGHT_MIN,
} from '../viewmodel/BookSourceViewModel';
import { BookSource } from '../core/BookSource';
import { ArrayDataSource } from '../ui/LazyData';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookSourceMergeMode } from '../backup/BookSourceIO';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_MEDIUM,
  MD3_RADIUS_LARGE,
  MD3_RADIUS_SMALL,
  MD3_TOUCH_TARGET_MIN,
  MD3_STATE_PRESS_OPACITY,
  MD3_ELEVATION_LEVEL1,
} from '../theme/ThemeTokens';
import { LoadingView, LoadingState } from '../ui/LoadingView';
import { ToastHelper } from '../ui/ToastHelper';
import { DropDownMenu, DropDownMenuGroup, DropDownOption, DropDownSelectEvent } from '../ui/DropDownMenu';
import {
  classifyScanText, ScanDecision, ACTION_IMPORT_JSON, KIND_BOOK_SOURCE, KIND_RSS_SOURCE,
  KIND_ADD_TO_SHELF
} from '../core/QrImport';
import {
  matchSourceForUrl, SourceMatchResult, looksLikeBookUrl
} from '../core/SourceMatcher';
import { scanQrCode, ScanOutcome } from '../service/QrScanner';
import { SegmentedControl } from '../ui/SegmentedControl';
import { ONLINE_CHECK_KEYS, onlineCheckLabel } from '../service/OnlineSourceChecker';
// ListItem 与 ArkUI 内建的 ListItem 同名，必须起别名
import { AppListItem as MdListItem } from '../ui/ListItem';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';

/** 全局色板缓存键（P4 主题切换写这里） */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 字号（fp） */
const PAGE_TITLE_FONT_SIZE: number = 22;
const PAGE_SUBTITLE_FONT_SIZE: number = 12;
const ROW_TITLE_FONT_SIZE: number = 15;
const ROW_META_FONT_SIZE: number = 11;
const SECTION_FONT_SIZE: number = 15;
const CHIP_FONT_SIZE: number = 11;
/** 尺寸（vp） */
const PAGE_PADDING: number = 16;
const HEADER_HEIGHT: number = 56;
const ROW_MIN_HEIGHT: number = 64;
// 两行批量操作栏：每行 48vp（触控底线 44vp + 余量）
const SELECTION_BAR_HEIGHT: number = 96;
const CONTROL_HEIGHT: number = 32;
const CHIP_RADIUS: number = 6;
const CHIP_PADDING_H: number = 8;

/**
 * 行内权重调节控件（vp）。
 *
 * 这三个值必须成组使用：按钮定框 WEIGHT_BTN_SIZE、图标与加号同 WEIGHT_ICON_SIZE、
 * 数字槽宽 WEIGHT_TEXT_WIDTH 且**高度也给 WEIGHT_BTN_SIZE** ——
 * 少给高度就会出现「数字比两侧按钮高半行」的错位。
 */
const WEIGHT_BTN_SIZE: number = 28;
const WEIGHT_ICON_SIZE: number = 18;
const WEIGHT_FONT_SIZE: number = 12;
const WEIGHT_TEXT_WIDTH: number = 34;
/** 不透明度 */
const SECONDARY_TEXT_OPACITY: number = 0.62;
const DISABLED_OPACITY: number = 0.38;
const SCRIM_OPACITY: number = 0.32;
/** 行内长按进多选的时长（ms） */
const ROW_LONG_PRESS_DURATION: number = 400;
/** 分组下拉 / 排序菜单的 id 前缀（与 ViewModel 的分组哨兵值区分开） */
const MENU_ID_ALL: string = 'group:all';
const MENU_ID_UNGROUPED: string = 'group:ungrouped';
const MENU_ID_GROUP_PREFIX: string = 'group:';
const MENU_ID_SORT_PREFIX: string = 'sort:';

/** 未显式传入色板时的兜底：优先 AppStorage 全局色板，否则 MD3 亮色基准 */
function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 取仓储：DB 未初始化时不抛到 UI 线程，交给 ViewModel 的 loadSources 报错态 */
function tryRepository(): BookSourceRepository | null {
  try {
    return BookSourceRepository.fromProvider();
  } catch (raw) {
    const err = raw as Error;
    const reason: string = err !== null && err !== undefined && err.message !== undefined
      ? err.message : `${raw}`;
    console.warn('[BookSourcePage] 仓储不可用: ' + reason);
    return null;
  }
}

/**
 * picker 返回的 URI → 用户在文件管理器里看到的完整路径。
 *
 * 系统文件选择器给的是 `file://docs/storage/Users/currentUser/Download/x.json`
 * 这类 URI（百分号编码），直接展示会有 `file://docs` 前缀和一串 `%E4%B8%AD`。
 * `docs/` 段映射回 `/storage/…`，再做一次解码；解码失败就退回原串。
 */
function fullPathOf(uri: string): string {
  let p: string = uri.trim();
  if (p.startsWith('file://')) {
    p = p.substring('file://'.length);
  } else if (p.startsWith('docs://')) {
    p = p.substring('docs://'.length);
  }
  if (p.startsWith('docs/')) {
    p = '/' + p.substring('docs/'.length);
  }
  try {
    return decodeURIComponent(p);
  } catch (e) {
    return p;
  }
}

/** 异步动作的统一 catch（页面只负责提示，不吞错） */
function reasonOf(raw: ESObject): string {
  const err = raw as Error;
  if (err !== null && err !== undefined && err.message !== undefined && err.message.length > 0) {
    return err.message;
  }
  return `${raw}`;
}

@Entry
@Component
struct BookSourcePage {
  /** 全部派生状态都在这一组 @Observed 对象里（字段扁平，见 ViewModel 文件头） */
  @State private vm: BookSourceViewModel = new BookSourceViewModel(tryRepository());
  /** 书源列表数据源：书源可达上千条，必须 LazyForEach（只建可视区 + 少量缓冲） */
  private rowSource: ArrayDataSource<SourceRow> = new ArrayDataSource<SourceRow>([], (): SourceRow => new SourceRow());
  /** 拖拽排序的源行 URL（同页传递，不走 UnifiedData；仅手动顺序模式可用） */
  private dragSourceUrl: string = '';
  @State private importDetailExpanded: boolean = false;
  /**
   * 选中的本地书源文件 URI（有值时导入走文件读取，不进输入框）。
   *
   * 只由 pickSourceFile / 用户手动编辑输入框两条路径改动 —— 程序化改输入框已经
   * 在下面被彻底移除（那是「要点两次才生效」的根因，见 pickSourceFile 注释）。
   */
  @State private pickedSourceUri: string = '';
  /** 已选文件名（展示用） */
  @State private pickedSourceName: string = '';
  /** 已选文件完整路径（展示用，解码后的可读路径） */
  @State private pickedSourcePath: string = '';
  /** 主题色板（P4 主题服务写入 AppStorage） */
  @StorageLink('appColorScheme') private colors: Md3ColorScheme = resolveColors();
  /** SegmentedControl 的下标（@Link 双向绑定，变化时同步给 VM） */
  @State private stateFilterIndex: number = 0;
  /** 分组下拉 / 排序菜单的展开态（DropDownMenu 的 @Link） */
  @State private groupMenuExpanded: boolean = false;
  @State private sortMenuExpanded: boolean = false;
  /** 行操作浮层（点一行弹出） */
  @State private actionSheetVisible: boolean = false;
  @State private actionSheetUrl: string = '';
  @State private actionSheetName: string = '';
  /** 删除确认浮层 */
  @State private confirmDeleteVisible: boolean = false;

  /* ═══════════ 生命周期 ═══════════ */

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
    this.reload();
  }

  aboutToAppear(): void {
    // 在线体检配置从设置存储读回（不在 VM 构造里读，避免 Node 单测碰 preferences）
    this.vm.initOnlineCheckSettings();
    // 订阅页「一键导入」链接 / 扫码深链带 qrImport 进来：预填地址并打开导入面板，
    // 让用户自行选覆盖策略（与上游 OnLineImportActivity → BookSourceManage 一致）。
    const params: ESObject = router.getParams();
    const record: Record<string, ESObject> | null =
      (params === undefined || params === null) ? null : params as Record<string, ESObject>;
    const incoming: string = record === null || record['qrImport'] === undefined
      ? '' : `${record['qrImport']}`;
    if (incoming.length > 0) {
      this.vm.setImportPath(incoming);
      this.vm.openImportPanel();
    }
    // legado://import/addToBookshelf?src=<书籍链接>：书源加载完成后按域名/规则匹配并打开详情
    const bookUrlParam: string = record === null || record['openBookUrl'] === undefined
      ? '' : `${record['openBookUrl']}`;
    if (bookUrlParam.length > 0) {
      this.pendingBookUrl = bookUrlParam;
    }
    this.reload();
  }

  /* ═══════════ 非 build 逻辑（可被类型检查；只做取色与转发） ═══════════ */

  /**
   * 把 vm.rows 同步进 LazyForEach 数据源。
   * 所有会改动 rows 的路径（加载/筛选/排序/增删/启用切换）都必须过这里，
   * 否则列表数据和 vm 会脱节 —— LazyForEach 只认数据源，不会自己读 vm。
   */
  private syncRows(): void {
    this.rowSource.setItems(this.vm.rows);
  }

  /**
   * 行级状态变化后只刷该行（勾选/启用/权重/发现开关）。
   *
   * 两步缺一不可：① 把 VM 里换过的新 row 写进数据源 ② 通知该行刷新。
   * 只做 ② 的话 LazyForEach 的 getData 仍返回旧对象 —— 顶部计数变了但图标不动。
   * 只有「整张表被替换」（加载/筛选/排序/删除）才走 syncRows() 整体重载。
   */
  private notifyRowChanged(bookSourceUrl: string): void {
    // ⚠ 先判「结构有没有变」，这一步不能省。
    //
    // 改权重在权重排序下会触发 VM 的 rebuildVisible()：整表重排 + `this.rows`
    // 换新数组。此时若还按「新数组的下标」去 replaceItem 旧数组，就会把这一行的
    // 数据塞进另一个书源的槽位 —— 表现为列表冒出重复行，用户点那一行操作的
    // 其实是别的源（可能误禁用/误删）。而且行级替换本身也修不了顺序。
    // 所以：url 序列一致才做行级刷新，不一致就整表重载。
    if (!this.sameRowOrder()) {
      this.syncRows();
      return;
    }
    const items: SourceRow[] = this.rowSource.snapshot();
    for (let i = 0; i < items.length; i++) {
      if (items[i].bookSourceUrl === bookSourceUrl) {
        // 关键：先把 VM 里换过的新 row 写进数据源，再通知刷新。
        // 只 notifyItemChanged 的话 LazyForEach 的 getData 仍返回旧对象，
        // 表现为「顶部计数变了、勾选框/开关图标却不动」。
        const fresh: SourceRow | null = this.vmRowOf(bookSourceUrl);
        if (fresh === null) {
          // VM 里已经没有这一行（被筛掉/删掉）→ 只能整表重载
          this.syncRows();
        } else {
          // 索引取数据源自己的（上面已确认两边序列一致，此时两者下标等价）
          this.rowSource.replaceItem(i, fresh);
        }
        return;
      }
    }
    // 数据源里找不到这一行（新行）→ 整表重载
    this.syncRows();
  }

  /** 数据源与 VM 当前 rows 的 url 序列是否完全一致（长度 + 顺序） */
  private sameRowOrder(): boolean {
    const items: SourceRow[] = this.rowSource.snapshot();
    const rows: SourceRow[] = this.vm.rows;
    if (items.length !== rows.length) {
      return false;
    }
    for (let i = 0; i < rows.length; i++) {
      if (items[i].bookSourceUrl !== rows[i].bookSourceUrl) {
        return false;
      }
    }
    return true;
  }

  /** 在 VM 当前 rows 里按 url 找行对象 */
  private vmRowOf(url: string): SourceRow | null {
    const rows: SourceRow[] = this.vm.rows;
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].bookSourceUrl === url) {
        return rows[i];
      }
    }
    return null;
  }

  /** 加载书源列表 */
  private pendingBookUrl: string = '';

  private reload(): void {
    const task: Promise<void> = this.vm.loadSources();
    task.then((): void => {
      this.syncRows();
      if (this.vm.loadError.length > 0) {
        ToastHelper.long('书源加载失败：' + this.vm.loadError);
      }
      if (this.pendingBookUrl.length > 0) {
        const url: string = this.pendingBookUrl;
        this.pendingBookUrl = '';
        this.openBookByUrl(url);
      }
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 统一错误提示 */
  private reportError(raw: ESObject): void {
    const reason: string = reasonOf(raw);
    console.warn('[BookSourcePage] ' + reason);
    ToastHelper.long('操作失败：' + reason);
  }

  /** 异步动作统一收尾：成功提示 + 失败 toast */
  private runAction(task: Promise<number>, successText: string): void {
    task.then((count: number): void => {
      this.syncRows();
      ToastHelper.short(successText.length > 0 ? successText : `完成（${count} 项）`);
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 次要文字色（onSurface + 62%） */
  private secondaryTextColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, SECONDARY_TEXT_OPACITY);
  }

  /** 遮罩色 */
  private scrimColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, SCRIM_OPACITY);
  }

  /** 禁用态文字色 */
  private disabledColor(base: number): number {
    return Md3ColorScheme.withAlpha(base, DISABLED_OPACITY);
  }

  /** 按下态底色（state layer） */
  private pressedColor(base: number): number {
    return Md3ColorScheme.withAlpha(base, MD3_STATE_PRESS_OPACITY);
  }

  /** 权重正负对应的语义色：正 = primary，负 = error，0 = onSurfaceVariant */
  private weightColor(weight: number): number {
    if (weight > 0) {
      return this.colors.primary;
    }
    if (weight < 0) {
      return this.colors.error;
    }
    return this.colors.onSurfaceVariant;
  }

  /** 体检级别对应的语义色 */
  private levelColor(level: number): number {
    if (level === 0) {
      return this.colors.error;
    }
    if (level === 1) {
      return this.colors.tertiary;
    }
    return this.colors.onSurfaceVariant;
  }

  /* ── 分组下拉 / 排序菜单的选项构造（纯映射，无业务判断） ── */

  /** 分组下拉：一个分组，选项 = 全部 / 各分组 / 未分组 */
  private groupMenuGroups(): DropDownMenuGroup[] {
    const options: DropDownOption[] = [];
    for (const option of this.vm.groupOptions) {
      const id: string = BookSourcePage.groupMenuIdOf(option);
      const item: DropDownOption = { id: id, title: `${option.title}（${option.count}）` };
      options.push(item);
    }
    if (options.length === 0) {
      const all: DropDownOption = { id: MENU_ID_ALL, title: '全部书源（0）' };
      options.push(all);
    }
    const group: DropDownMenuGroup = { id: 'group', title: '分组', options: options };
    const groups: DropDownMenuGroup[] = [];
    groups.push(group);
    return groups;
  }

  /** 分组下拉项 → 菜单 id（哨兵值映射成稳定 id，避开空串） */
  private static groupMenuIdOf(option: SourceGroupOption): string {
    if (option.name === SOURCE_GROUP_FILTER_ALL) {
      return MENU_ID_ALL;
    }
    if (option.name === SOURCE_GROUP_FILTER_UNGROUPED) {
      return MENU_ID_UNGROUPED;
    }
    return MENU_ID_GROUP_PREFIX + option.name;
  }

  /** 分组下拉当前选中项 */
  private groupMenuSelectedIds(): string[] {
    if (this.vm.groupFilter === SOURCE_GROUP_FILTER_ALL) {
      return [MENU_ID_ALL];
    }
    if (this.vm.groupFilter === SOURCE_GROUP_FILTER_UNGROUPED) {
      return [MENU_ID_UNGROUPED];
    }
    return [MENU_ID_GROUP_PREFIX + this.vm.groupFilter];
  }

  /** 点分组下拉的选项 */
  private onGroupOptionSelect(event: DropDownSelectEvent): void {
    this.groupMenuExpanded = false;
    if (event.optionId === MENU_ID_ALL) {
      this.vm.setGroupFilter(SOURCE_GROUP_FILTER_ALL);
      this.syncRows();
      return;
    }
    if (event.optionId === MENU_ID_UNGROUPED) {
      this.vm.setGroupFilter(SOURCE_GROUP_FILTER_UNGROUPED);
      this.syncRows();
      return;
    }
    if (event.optionId.startsWith(MENU_ID_GROUP_PREFIX)) {
      this.vm.setGroupFilter(event.optionId.substring(MENU_ID_GROUP_PREFIX.length));
      this.syncRows();
    }
  }

  /** 排序菜单：一个分组，五个选项 */
  private sortMenuGroups(): DropDownMenuGroup[] {
    const modes: SourceSortMode[] = [
      SourceSortMode.WEIGHT_DESC,
      SourceSortMode.WEIGHT_ASC,
      SourceSortMode.CUSTOM_ORDER,
      SourceSortMode.NAME,
      SourceSortMode.RESPOND_TIME,
    ];
    const options: DropDownOption[] = [];
    for (const mode of modes) {
      const item: DropDownOption = {
        id: MENU_ID_SORT_PREFIX + mode,
        title: BookSourceViewModel.sortLabel(mode),
      };
      options.push(item);
    }
    const group: DropDownMenuGroup = { id: 'sort', title: '排序', options: options };
    const groups: DropDownMenuGroup[] = [];
    groups.push(group);
    return groups;
  }

  private sortMenuSelectedIds(): string[] {
    return [MENU_ID_SORT_PREFIX + this.vm.sortMode];
  }

  private onSortOptionSelect(event: DropDownSelectEvent): void {
    this.sortMenuExpanded = false;
    const raw: string = event.optionId.startsWith(MENU_ID_SORT_PREFIX)
      ? event.optionId.substring(MENU_ID_SORT_PREFIX.length) : '';
    const mode: number = Number.parseInt(raw, 10);
    if (Number.isFinite(mode)) {
      this.vm.setSortMode(mode as SourceSortMode);
      this.syncRows();
    }
  }

  /** SegmentedControl 切换 → 状态筛选 */
  private onStateFilterChange(index: number): void {
    this.stateFilterIndex = index;
    this.vm.setStateFilterIndex(index);
    this.syncRows();
  }

  /* ── 行交互 ── */

  private onRowClick(row: SourceRow): void {
    if (this.vm.isEditMode) {
      this.vm.toggleSelect(row.bookSourceUrl);
      this.notifyRowChanged(row.bookSourceUrl);
      return;
    }
    this.openActionSheet(row);
  }

  private onRowLongPress(row: SourceRow): void {
    if (this.vm.isEditMode) {
      this.vm.toggleSelect(row.bookSourceUrl);
      this.notifyRowChanged(row.bookSourceUrl);
      return;
    }
    this.vm.enterEditMode();
    this.vm.toggleSelect(row.bookSourceUrl);
    this.syncRows();
  }

  /** 「允许发现 / 禁止发现」菜单文案（按当前状态取反） */
  private exploreLabel(url: string): string {
    const rows: SourceRow[] = this.vm.rows;
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].bookSourceUrl === url) {
        return rows[i].enabledExplore ? '禁止参与发现' : '允许参与发现';
      }
    }
    return '切换发现状态';
  }

  /** 切换该源的发现开关 */
  private toggleExplore(url: string): void {
    let current: boolean = true;
    const rows: SourceRow[] = this.vm.rows;
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].bookSourceUrl === url) {
        current = rows[i].enabledExplore;
        break;
      }
    }
    this.vm.setExploreEnabled(url, !current).then((ok: boolean): void => {
      if (!ok) {
        ToastHelper.short('切换失败（书源可能已删除）');
        return;
      }
      this.notifyRowChanged(url);
      ToastHelper.short(current ? '已禁止参与发现' : '已允许参与发现');
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 复制书源地址 */
  private copySourceUrl(url: string): void {
    if (url.length === 0) {
      ToastHelper.short('地址为空');
      return;
    }
    pasteboard.getSystemPasteboard()
      .setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, url))
      .then((): void => {
        ToastHelper.short('书源地址已复制');
      })
      .catch((): void => {
        ToastHelper.short('复制失败');
      });
  }

  private openActionSheet(row: SourceRow): void {
    this.actionSheetUrl = row.bookSourceUrl;
    this.actionSheetName = row.name;
    this.actionSheetVisible = true;
  }

  private closeActionSheet(): void {
    this.actionSheetVisible = false;
  }

  /* ── 单条动作转发 ── */

  private toggleSourceEnabled(row: SourceRow, enabled: boolean): void {
    const task: Promise<boolean> = this.vm.setEnabled(row.bookSourceUrl, enabled);
    task.then((ok: boolean): void => {
      if (ok) {
        this.notifyRowChanged(row.bookSourceUrl);
        ToastHelper.short(enabled ? '已启用' : '已禁用');
      }
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  private changeWeight(url: string, up: boolean): void {
    const task: Promise<number> = up ? this.vm.increaseWeight(url) : this.vm.decreaseWeight(url);
    task.then((weight: number): void => {
      this.notifyRowChanged(url);
      ToastHelper.short(`权重 ${weight}`);
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  private moveOrder(url: string, up: boolean): void {
    const task: Promise<boolean> = this.vm.moveSourceBy(url, up);
    task.then((ok: boolean): void => {
      this.closeActionSheet();
      if (!ok) {
        ToastHelper.short(up ? '已经在最前面' : '已经在最后面');
        return;
      }
      this.syncRows();
      ToastHelper.short(up ? '上移一位' : '下移一位');
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  private moveEdge(url: string, toTop: boolean): void {
    const task: Promise<boolean> = this.vm.moveToEdge(url, toTop);
    task.then((): void => {
      this.closeActionSheet();
      // vm.rows 被整体替换，LazyForEach 只认 rowSource —— 必须同步，否则列表不动
      this.syncRows();
      ToastHelper.short(toTop ? '已置顶' : '已置底');
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 只有「手动顺序」排序模式、非多选态才显示拖拽把手 */
  private canDragRows(): boolean {
    return this.vm.sortMode === SourceSortMode.CUSTOM_ORDER && !this.vm.isEditMode;
  }

  /** 拖拽落到目标行：把源行移到目标位置，整批重编号落库 */
  private dropRow(targetUrl: string): void {
    const src: string = this.dragSourceUrl;
    this.dragSourceUrl = '';
    if (src.length === 0 || src === targetUrl) {
      return;
    }
    this.vm.moveSourceTo(src, targetUrl).then((ok: boolean): void => {
      if (!ok) {
        return;
      }
      this.syncRows();
      ToastHelper.short('已调整顺序');
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  private deleteOne(url: string): void {
    const task: Promise<number> = this.vm.deleteSource(url);
    task.then((count: number): void => {
      this.closeActionSheet();
      // 同批量删除：删一条也改变了数组长度，必须整体重载
      this.syncRows();
      ToastHelper.short(`已删除 ${count} 个书源`);
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /* ── 批量动作转发 ── */

  private deleteSelected(): void {
    const task: Promise<number> = this.vm.deleteSelected();
    task.then((count: number): void => {
      this.confirmDeleteVisible = false;
      // 批量删除是数组结构变化（长度都变了），不能走 notifyRowChanged 单行刷新，
      // 必须整体重载数据源 —— 否则 LazyForEach 仍持有删除前的旧数组，列表一动不动。
      this.syncRows();
      ToastHelper.short(`已删除 ${count} 个书源`);
    }).catch((raw: ESObject): void => {
      this.confirmDeleteVisible = false;
      this.reportError(raw);
    });
  }

  private setSelectedEnabled(enabled: boolean): void {
    this.runAction(this.vm.setSelectedEnabled(enabled), enabled ? '已批量启用' : '已批量禁用');
  }

  /** 批量允许/禁止参与发现（上游 SetExploreEnabled） */
  private setSelectedExplore(enabled: boolean): void {
    this.runAction(this.vm.setSelectedExploreEnabled(enabled),
      enabled ? '已允许参与发现' : '已禁止参与发现');
  }

  /** 间隔体检：先把选中项所在区间全选，再打开离线体检面板 */
  private selectIntervalAndCheck(): void {
    const count: number = this.vm.selectInterval();
    if (count === 0) {
      ToastHelper.short('请先选中至少一个书源');
      return;
    }
    this.vm.runCheck(true);
  }

  private cleanGroups(): void {
    const task: Promise<SourceGroupCleanOutcome> = this.vm.cleanDirtyGroups();
    task.then((outcome: SourceGroupCleanOutcome): void => {
      // rebuildVisible 会重建整个 rows 数组，不同步数据源列表就不动
      this.syncRows();
      ToastHelper.short(outcome.summaryText());
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  private confirmGroupDialog(): void {
    const task: Promise<number> = this.vm.confirmGroupDialog();
    task.then((count: number): void => {
      this.syncRows();
      ToastHelper.short(count > 0 ? `已更新 ${count} 个书源` : this.vm.lastMessage);
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  private confirmWeightDialog(): void {
    const task: Promise<number> = this.vm.confirmWeightDialog();
    task.then((weight: number): void => {
      this.closeActionSheet();
      this.syncRows();
      ToastHelper.short(`权重已设为 ${weight}`);
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /* ── 体检 ── */

  /**
   * 扫码导入（上游 ui/qrcode + ui/association/OnLineImportActivity 的等价物）。
   *
   * 解析出三种结果，分别处理：
   *   · 书源 → 预填导入框并打开导入面板（让用户看到内容、选覆盖策略，不静默写库）
   *   · 订阅源 → 带着内容跳到订阅页（那边 importJson 本来就支持 URL 与 JSON）
   *   · 其它已知类型（规则/主题/排版/TTS/嗅探）→ 统一在线导入页，
   *     与网页「一键导入」共用拉取、预览、落库链路
   */
  private async scanImport(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const outcome: ScanOutcome = await scanQrCode(ctx);
    if (!outcome.ok) {
      if (!outcome.cancelled && outcome.error.length > 0) {
        ToastHelper.short(outcome.error);
      }
      return;
    }
    const decision: ScanDecision = classifyScanText(outcome.text);
    if (decision.supported && decision.intent.kind === KIND_BOOK_SOURCE) {
      // JSON 直接给原文；URL 给解析出的地址（scheme 里的 src 已解码）
      this.vm.importPath = decision.action === ACTION_IMPORT_JSON ? outcome.text : decision.intent.srcUrl;
      this.clearPickedFile();
      this.vm.openImportPanel();
      ToastHelper.short(decision.hint);
      return;
    }
    if (decision.supported && decision.intent.kind === KIND_ADD_TO_SHELF) {
      this.openBookByUrl(decision.intent.srcUrl);
      return;
    }
    if (decision.supported && decision.intent.kind === KIND_RSS_SOURCE) {
      router.pushUrl({
        url: 'pages/RssSourceManagePage',
        params: { qrImport: decision.intent.srcUrl }
      }).catch((e: Error): void => {
        ToastHelper.short(`打开订阅页失败：${e.message}`);
      });
      return;
    }
    // 已知类型但书源页没有导入入口（规则/主题/排版/TTS/嗅探）：
    // 交给统一的在线导入页，与网页「一键导入」走同一条链路。
    // scheme 带原始深链；裸 JSON 带原文与嗅探出的 kind，避免二次猜测。
    if (decision.intent.fromScheme && decision.intent.srcUrl.length > 0) {
      router.pushUrl({
        url: 'pages/OnlineImportPage',
        params: { url: decision.intent.raw }
      }).catch((e: Error): void => {
        ToastHelper.short(`打开导入页失败：${e.message}`);
      });
      return;
    }
    if (decision.action === ACTION_IMPORT_JSON && decision.supported) {
      router.pushUrl({
        url: 'pages/OnlineImportPage',
        params: { text: outcome.text, kind: decision.intent.kind }
      }).catch((e: Error): void => {
        ToastHelper.short(`打开导入页失败：${e.message}`);
      });
      return;
    }
    // 不支持的：把原因原样告诉用户
    ToastHelper.short(decision.hint);
  }

  /**
   * 按书籍链接加书架（上游 ui/association/AddToBookshelfDialog 的等价物）。
   *
   * 在**已启用的书源**里按「后缀指定 → 域名 → 详情页正则」三段匹配，
   * 匹配到就带 origin 打开书籍详情页 —— 那边的 openCandidate 会去取详情，
   * 用户在详情里点「加入书架」即可（不在这里静默入库，加书架该由用户确认）。
   */
  private openBookByUrl(rawUrl: string): void {
    if (!looksLikeBookUrl(rawUrl)) {
      ToastHelper.long('这不是书籍链接（需要 http/https 地址）');
      return;
    }
    const enabled: BookSource[] = this.vm.sources.filter((s: BookSource): boolean => s.enabled);
    if (enabled.length === 0) {
      ToastHelper.long('还没有启用任何书源，无法解析书籍链接');
      return;
    }
    const matched: SourceMatchResult = matchSourceForUrl(enabled, rawUrl);
    if (!matched.matched()) {
      ToastHelper.long(`${matched.describe()}；先导入对应网站的书源再试`);
      return;
    }
    const source: BookSource = matched.source as BookSource;
    router.pushUrl({
      url: 'pages/BookInfoPage',
      params: {
        bookUrl: matched.realBookUrl,
        origin: source.bookSourceUrl,
        originName: source.bookSourceName
      }
    }).then((): void => {
      ToastHelper.short(matched.describe());
    }).catch((e: Error): void => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  private runCheck(selectedOnly: boolean): void {
    if (this.vm.totalCount === 0) {
      ToastHelper.short('还没有可体检的书源');
      return;
    }
    ToastHelper.short('正在离线体检…');
    const task: Promise<void> = this.vm.runCheck(selectedOnly);
    task.then((): void => {
      ToastHelper.short(this.vm.checkSummaryText);
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /* ── 导入 / 导出 ── */

  /** 清掉「已选本地文件」状态（用户手动编辑输入框 / 取消弹窗时调用） */
  private clearPickedFile(): void {
    this.pickedSourceUri = '';
    this.pickedSourceName = '';
    this.pickedSourcePath = '';
  }

  /**
   * 选本地书源文件（只记录选择，不立刻读内容）。
   *
   * ## 为什么不再往输入框里写文件名（用户报「要加两次文件才生效」的根因）
   *
   * 旧实现选完文件会 `vm.setImportPath(name)`，这个写入会触发 TextArea 的
   * `onChange`；而 onChange 里「用户手动改了输入框 → 丢弃已选文件」的逻辑
   * 会把刚记下的 pickedSourceUri 清掉。于是第一次点「解析并预览」实际走的是
   * 「按路径导入 `xxx.json`」——那只是个文件名，必然「文件不存在」。
   * 第二次选同一个文件时输入框内容没变化、不再触发 onChange，才恢复正常。
   *
   * 现在：选文件**只**更新 pickedSourceUri/名称/完整路径，输入框一个字都不写，
   * 程序化写入引发的 onChange 也随之消失；只有用户真的动手输入才会丢弃已选文件。
   *
   * 内容读取推迟到「解析并预览」那一步（书源库可能几 MB，不能塞进输入框）。
   */
  private async pickSourceFile(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = ['书源文件|.json,.txt', '所有文件|.*'];
      const pickerInst: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      const selected: string[] = await pickerInst.select(options);
      if (selected.length === 0) {
        return;
      }
      const uri: string = selected[0];
      const fullPath: string = fullPathOf(uri);
      const slash: number = fullPath.lastIndexOf('/');
      const name: string = slash >= 0 ? fullPath.substring(slash + 1) : fullPath;
      this.pickedSourceUri = uri;
      this.pickedSourceName = name;
      this.pickedSourcePath = fullPath;
      ToastHelper.short(`已选择 ${name}，点「解析并预览」`);
      console.info('[BookSource] 已选择本地书源文件: ' + fullPath);
    } catch (raw) {
      ToastHelper.short('选择文件失败：' + `${raw}`);
      console.warn('[BookSource] 选择文件失败: ' + `${raw}`);
    }
  }

  /**
   * 读已选本地文件的内容；失败时提示并返回空串。
   *
   * 读成功就清掉「已选文件」状态 —— 后续「确认导入」用的是预览里已解析好的
   * 书源对象，不再需要 URI；同时避免用户关掉弹窗后再次打开还带着旧文件。
   */
  private readPickedFileText(): string {
    if (this.pickedSourceUri.length === 0) {
      return '';
    }
    let text: string = '';
    try {
      const file = fs.openSync(this.pickedSourceUri, fs.OpenMode.READ_ONLY);
      try {
        const stat = fs.statSync(file.fd);
        const buf: ArrayBuffer = new ArrayBuffer(stat.size);
        const readLen: number = fs.readSync(file.fd, buf);
        const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
        text = decoder.decodeToString(new Uint8Array(buf.slice(0, readLen)));
      } finally {
        fs.closeSync(file);
      }
    } catch (raw) {
      ToastHelper.short('读取文件失败：' + `${raw}`);
      console.warn('[BookSource] 读取文件失败: ' + `${raw}`);
      return '';
    }
    this.clearPickedFile();
    return text;
  }

  /** 第一步：解析输入并生成逐条勾选预览（不写库） */
  private prepareImport(): void {
    let input: string = this.vm.importPath;
    if (this.pickedSourceUri.length > 0) {
      const text: string = this.readPickedFileText();
      if (text.length === 0) {
        return;
      }
      input = text;
      console.info('[BookSource] 从文件预览 chars=' + text.length);
    }
    this.vm.prepareImportPreview(input, false).then((count: number): void => {
      if (count === 0 && this.vm.importSummaryText.length > 0) {
        ToastHelper.short(this.vm.importSummaryText);
      }
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 第二步：只导入勾选的条目 */
  private confirmImportPreview(): void {
    this.vm.confirmImportPreview().then((outcome: SourceImportOutcome): void => {
      ToastHelper.long(outcome.summaryText());
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  private doImport(): void {
    const mode: BookSourceMergeMode = this.vm.importMode;
    let task: Promise<SourceImportOutcome>;
    if (this.pickedSourceUri.length > 0) {
      // 选中了本地文件：读内容直接喂解析器（不经过输入框，避免大文件被截断）
      const text: string = this.readPickedFileText();
      if (text.length === 0) {
        return;
      }
      console.info('[BookSource] 从文件导入 chars=' + text.length);
      task = this.vm.importFromText(text, mode);
    } else {
      task = this.vm.importFromFile(this.vm.importPath, mode);
    }
    task.then((outcome: SourceImportOutcome): void => {
      ToastHelper.long(outcome.summaryText());
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /**
   * 导出书源：先让用户选保存位置，再写进去。
   *
   * 旧实现把 JSON 写到 `defaultJsonPath()`（应用沙箱 filesDir/bookSource/），
   * 用户在文件管理器里根本看不到那个目录 —— 只能手输路径，而路径是沙箱内部路径，
   * 输了也访问不到。改走 DocumentViewPicker：系统文件选择器，落点用户自己定。
   *
   * 这里用 fs.openSync(uri) 直写而不是 FileUtils.writeTextAtomic(path)：
   * picker 给的是 `file://docs/...` URI，不是沙箱绝对路径，原子写那套
   * （先 .tmp 再 rename）在 URI 上不成立。
   */
  private doExport(): void {
    if (this.vm.exportBusy) {
      return;
    }
    const targets: number = this.vm.selectedCount > 0
      ? this.vm.selectedCount : this.vm.sources.length;
    if (targets === 0) {
      ToastHelper.short('没有可导出的书源');
      return;
    }
    let json: string = '';
    try {
      json = this.vm.exportJsonText();
    } catch (raw) {
      this.reportError(raw);
      return;
    }
    if (json.length === 0) {
      ToastHelper.short('没有可导出的书源');
      return;
    }
    this.vm.exportBusy = true;
    const opts: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    opts.newFileNames = [`bookSource_${Date.now()}.json`];
    const pickerInst: picker.DocumentViewPicker = new picker.DocumentViewPicker(getContext(this));
    pickerInst.save(opts).then((uris: string[]): void => {
      if (uris.length === 0) {
        this.vm.exportBusy = false;
        return;                       // 用户取消了选择，不是错误
      }
      const file: fs.File = fs.openSync(uris[0],
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, json);
      } finally {
        fs.closeSync(file);
      }
      this.vm.exportBusy = false;
      this.vm.exportSummaryText = `已导出 ${targets} 个书源（${json.length} 字符）`;
      ToastHelper.long(this.vm.exportSummaryText);
    }).catch((raw: ESObject): void => {
      this.vm.exportBusy = false;
      this.reportError(raw);
    });
  }

  @Builder
  navTitle() {
    Column() {
      Text(this.vm.headerTitle())
        .fontSize(PAGE_TITLE_FONT_SIZE)
        .fontColor(this.colors.onSurface)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      // 副标题是「启用 2549 / 共 2583（当前 120）」这种长串。
      // 原来没设 maxLines：标题栏宽度要扣掉右侧「调试/更多」两个按钮，
      // 文案一长就自动换行，第二行被标题栏固定高度切掉 —— 表现就是「有些文字没显示出来」。
      Text(this.vm.headerSubtitle())
        .fontSize(PAGE_SUBTITLE_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .margin({ top: 2 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 12, right: 4 })
  }

  @Builder
  navMenus() {
    Row({ space: 4 }) {
      if (this.vm.isEditMode) {
        Button() {
          Text('取消')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.primary)
        }
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 12, right: 12 })
        .backgroundColor(Color.Transparent)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick(() => {
          this.vm.exitEditMode();
        })
      } else {
        Button() {
          Text('调试')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.primary)
        }
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 8, right: 8 })
        .backgroundColor(Color.Transparent)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick(() => {
          router.pushUrl({
            url: 'pages/SourceDebugPage',
            params: { type: 'book' }
          }).catch(() => {});
        })

        Button({ type: ButtonType.Circle }) {
          HIcon({ name: 'more', iconSize: 22, color: this.colors.onSurfaceVariant })
        }
        .width(MD3_TOUCH_TARGET_MIN)
        .height(MD3_TOUCH_TARGET_MIN)
        .backgroundColor(Color.Transparent)
        .accessibilityDescription('更多操作')
        .bindMenu([
          {
            value: '新建书源',
            action: () => {
              router.pushUrl({ url: 'pages/BookSourceEditPage' }).catch((e: Error) => {
                ToastHelper.short(`打开失败：${e.message}`);
              });
            }
          },
          {
            // 多选入口：此前只有长按行 400ms 能进，拖拽把手/点击会抢手势，
            // 用户普遍找不到 → 表现为「无法多选」。菜单里给一个明确入口。
            value: '多选书源',
            action: () => {
              this.vm.enterEditMode();
              this.syncRows();
            }
          },
          {
            value: '体检',
            action: () => {
              if (this.vm.checkRan) {
                this.vm.showCheckPanel();
              } else {
                this.runCheck(false);
              }
            }
          },
          {
            value: '在线体检',
            action: () => {
              this.vm.openOnlineCheckPanel();
            }
          },
          {
            value: '扫码导入',
            action: () => {
              this.scanImport();
            }
          },
          {
            value: '导入',
            action: () => {
              this.clearPickedFile();
              this.vm.openImportPanel();
            }
          },
          {
            value: '导出',
            action: () => {
              this.vm.openExportPanel();
            }
          },
          {
            value: '登录',
            action: () => {
              router.pushUrl({ url: 'pages/SourceLoginPage' }).catch(() => {});
            }
          }
        ])
      }
    }
    .alignItems(VerticalAlign.Center)
    .padding({ right: 8 })
  }

  /** 导出 JSON 预览（复制到剪贴板的行为留给后续任务，这里只展示字符数） */
  private previewExport(): void {
    const json: string = this.vm.exportJsonText();
    this.vm.exportSummaryText = `JSON 预览：${json.length} 字符 / ${this.vm.exportTargets().length} 个书源`;
    ToastHelper.short(this.vm.exportSummaryText);
  }

  /* ═══════════ UI ═══════════ */

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.confirmDeleteVisible) {
      this.confirmDeleteVisible = false;
      return true;
    }
    return false;
  }

  build() {
    Navigation() {
    Stack() {
      Column() {
        this.filterBar()
        if (this.vm.dirtyGroupTotal > 0) {
          this.dirtyBanner()
        }

        if (this.vm.isLoading && !this.vm.loadedOnce) {
          Column() {
            LoadingView({
              state: LoadingState.LOADING,
              message: '正在加载书源…',
              colors: this.colors,
            })
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.vm.loadError.length > 0) {
          Column() {
            LoadingView({
              state: LoadingState.ERROR,
              message: '书源加载失败',
              detail: this.vm.loadError,
              colors: this.colors,
              onRetry: (): void => {
                this.reload();
              },
            })
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.vm.shouldShowEmpty()) {
          Column() {
            LoadingView({
              state: LoadingState.EMPTY,
              message: this.vm.emptyText,
              colors: this.colors,
              actionText: this.vm.keyword.length > 0 ? '清空搜索' : '刷新',
              onAction: (): void => {
                if (this.vm.keyword.length > 0) {
                  this.vm.clearKeyword();
                  // 同样要同步数据源，否则清空搜索后列表仍停在「无结果」状态
                  this.syncRows();
                } else {
                  this.reload();
                }
              },
            })
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
        } else {
          this.listBody()
        }

        if (this.vm.isEditMode) {
          this.selectionBar()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })

      if (this.vm.checkPanelVisible) {
        this.checkOverlay()
      }
      if (this.vm.onlineCheckPanelVisible) {
        this.onlineCheckOverlay()
      }
      if (this.actionSheetVisible) {
        this.actionSheet()
      }
      if (this.vm.groupDialogVisible) {
        this.textInputOverlay(this.vm.groupDialogTitle, this.vm.groupDialogInput, '分组名',
          (value: string): void => {
            this.vm.setGroupDialogInput(value);
          },
          (): void => {
            this.vm.closeGroupDialog();
          },
          (): void => {
            this.confirmGroupDialog();
          })
      }
      if (this.vm.weightDialogVisible) {
        this.textInputOverlay(`${this.vm.weightDialogName}：权重（${SOURCE_WEIGHT_MIN} ~ ${SOURCE_WEIGHT_MAX}）`,
          this.vm.weightDialogInput, '权重数值',
          (value: string): void => {
            this.vm.setWeightDialogInput(value);
          },
          (): void => {
            this.vm.closeWeightDialog();
          },
          (): void => {
            this.confirmWeightDialog();
          })
      }
      if (this.vm.importVisible) {
        this.importOverlay()
      }
      if (this.vm.exportVisible) {
        this.exportOverlay()
      }
      if (this.confirmDeleteVisible) {
        this.confirmOverlay()
      }
    }
    .width('100%')
    .height('100%')

    }
    .hideTitleBar(false)
    .hideBackButton(true)
    .title(this.navTitle, {
      // Navigation 标题栏是沉浸光感（液态玻璃）少数「普通组件也能生效」的位置之一
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }

  /* ── 搜索 + 状态分段 + 分组下拉 + 排序菜单 ── */
  @Builder
  filterBar() {
    Column() {
      Row() {
        TextInput({ text: this.vm.keyword, placeholder: '搜索书源名 / 地址 / 分组（本地过滤）' })
          .fontSize(ROW_META_FONT_SIZE + 2)
          .height(MD3_TOUCH_TARGET_MIN)
          .backgroundColor(this.colors.surfaceVariant)
          .fontColor(this.colors.onSurface)
          .placeholderColor(this.secondaryTextColor())
          .borderRadius(MD3_RADIUS_MEDIUM)
          .layoutWeight(1)
          .onChange((value: string) => {
            this.vm.setKeyword(value);
            // 必须同步数据源：LazyForEach 只认 rowSource，不会自己读 vm.rows。
            // 漏这一行的症状是「计数变了（当前 N）、列表纹丝不动」——
            // 分组/状态/排序那几个筛选都调了 syncRows，唯独关键词路径漏了。
            this.syncRows();
          })
      }
      .width('100%')
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING })

      // 筛选区：**两排**。
      //
      // 原来三件挤在一排、各自 layoutWeight(1)，等于各占 1/3 宽：
      //   · 分段控件那 1/3 里还要放「全部 / 已启用 / 已禁用」三个选项 → 每选项仅约 35vp，
      //     「已启用」「已禁用」被截成「已…」
      //   · 「分组」下拉和排序下拉同样只有 1/3 → 「全部书源」「权重从高到低」被截
      // 这两个组件内部都是 layoutWeight 等分 + TextOverflow.Ellipsis，宽度不够就必然截字，
      // 所以只能靠给足宽度解决，不能靠调字号。
      //
      // 拆两排后：第一排分段控件独占整行（每选项约 112vp），
      // 第二排两个下拉各占一半（约 164vp），都能放下完整文案。
      Row() {
        SegmentedControl({
          labels: SOURCE_STATE_FILTER_LABELS,
          selectedIndex: $stateFilterIndex,
          colors: this.colors,
          onChange: (e) => {
            this.onStateFilterChange(e.index);
          },
        })
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 8 })

      Row({ space: 8 }) {
        DropDownMenu({
          label: '分组',
          groups: this.groupMenuGroups(),
          selectedIds: this.groupMenuSelectedIds(),
          colors: this.colors,
          expanded: $groupMenuExpanded,
          onSelect: (e: DropDownSelectEvent): void => {
            this.onGroupOptionSelect(e);
          },
        })
          .layoutWeight(1)

        DropDownMenu({
          label: this.vm.sortLabelText(),
          groups: this.sortMenuGroups(),
          selectedIds: this.sortMenuSelectedIds(),
          colors: this.colors,
          expanded: $sortMenuExpanded,
          onSelect: (e: DropDownSelectEvent): void => {
            this.onSortOptionSelect(e);
          },
        })
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 8, bottom: 8 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
  }

  /* ── 脏分组提示条 ── */
  @Builder
  dirtyBanner() {
    Row() {
      Text(`有 ${this.vm.dirtyGroupTotal} 个书源的分组需要清理（多余空白 / 重复名 / 失效标记）`)
        .fontSize(ROW_META_FONT_SIZE)
        .fontColor(this.colors.onTertiaryContainer)
        .layoutWeight(1)
        .maxLines(2)
      Text('清理')
        .fontSize(ROW_META_FONT_SIZE)
        .fontColor(this.colors.primary)
        .padding({ left: 8, right: 8 })
        .height(CONTROL_HEIGHT)
        .onClick(() => {
          this.cleanGroups();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 6, bottom: 6 })
    .backgroundColor(this.colors.tertiaryContainer)
  }

  /* ── 列表主体 ── */
  @Builder
  listBody() {
    List({ space: 0 }) {
      LazyForEach(this.rowSource, (row: SourceRow) => {
        ListItem() {
          this.rowItem(row)
        }
      }, (row: SourceRow) => `${row.bookSourceUrl}|${row.enabled}|${row.weight}|${row.isSelected}|${row.groupText}|${row.customOrder}`)
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    .scrollBar(BarState.Auto)
  }

  /* ── 单行：名称 / 分组 / 启用开关 / 权重 ── */
  @Builder
  rowItem(row: SourceRow) {
    Column() {
      Row() {
        // 拖拽把手：只有手动顺序模式、非多选态才出现；长按把手触发拖拽，
        // 与行本体的 400ms 长按进多选互不干扰。
        if (this.canDragRows()) {
          Column() {
            Stack() {
              HIcon({ name: 'line_3_horizontal', iconSize: 18, color: this.secondaryTextColor() })
            }
            .width(24)
            .height(ROW_MIN_HEIGHT - 16)
            .draggable(true)
            .onDragStart((): DragItemInfo => {
              this.dragSourceUrl = row.bookSourceUrl;
              return {};
            })
          }
          .justifyContent(FlexAlign.Center)
        }
        if (this.vm.isEditMode) {
          // 多选勾选框：与权重按钮同样的问题 —— 裸 HIcon 只给 width 不给高度，
          // 图标既不在垂直方向居中、也拿不到 28×28 的方框。用 Stack 定框。
          Stack() {
            HIcon({ name: row.isSelected ? 'check' : 'radio', iconSize: WEIGHT_ICON_SIZE,
              color: row.isSelected ? this.colors.primary : this.colors.onSurfaceVariant })
          }
          .width(WEIGHT_BTN_SIZE)
          .height(WEIGHT_BTN_SIZE)
          .alignContent(Alignment.Center)
          .responseRegion({ x: -6, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .accessibilityDescription('筛选')
          .onClick(() => {
            this.vm.toggleSelect(row.bookSourceUrl);
            // 与整行点击/长按同口径：toggleSelect 只换 vm.rows 里的对象，
            // 不通知 LazyForEach 数据源的话勾选框图标不会刷新（点了没反应）。
            this.notifyRowChanged(row.bookSourceUrl);
          })
          .hoverEffect(HoverEffect.Highlight)
        }

        Column() {
          Row() {
            Text(row.name)
              .fontSize(ROW_TITLE_FONT_SIZE)
              .fontColor(row.enabled ? this.colors.onSurface : this.secondaryTextColor())
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(`#${row.index}`)
              .fontSize(ROW_META_FONT_SIZE)
              .fontColor(this.secondaryTextColor())
              .margin({ left: 6 })
          }
          .width('100%')

          Row() {
            Text(row.groupText)
              .fontSize(CHIP_FONT_SIZE)
              .fontColor(this.colors.onSecondaryContainer)
              .backgroundColor(this.colors.secondaryContainer)
              .borderRadius(CHIP_RADIUS)
              .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H, top: 2, bottom: 2 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              // 只留 45%：右侧 metaText（类型 · 权重 · 延迟）才是这一行最该看的信息。
              // 原来给到 70%，分组名一长就把 metaText 挤成省略号 —— 表现就是「有些文字没显示出来」。
              .constraintSize({ maxWidth: '45%' })

            Text(row.metaText)
              .fontSize(ROW_META_FONT_SIZE)
              .fontColor(this.secondaryTextColor())
              .margin({ left: 6 })
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .margin({ top: 4 })
          .alignItems(VerticalAlign.Center)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .height(ROW_MIN_HEIGHT)
        .justifyContent(FlexAlign.Center)
        .onClick(() => {
          this.onRowClick(row);
        })
        .hoverEffect(HoverEffect.Highlight)
        .gesture(
          LongPressGesture({ repeat: false, duration: ROW_LONG_PRESS_DURATION })
            .onAction(() => {
              this.onRowLongPress(row);
            })
        )

        Column() {
          Toggle({ type: ToggleType.Switch, isOn: row.enabled })
            .selectedColor(this.colors.primary)
            .onChange((isOn: boolean) => {
              this.toggleSourceEnabled(row, isOn);
            })

          Row() {
            // 权重减一。
            // HIcon 渲染的是裸 SymbolGlyph / Path，直接给它设 width/height 只会撑开布局，
            // **字形本身不会居中**（HarmonyIcon 里已注明「需要居中的场景由调用方用 Stack 包裹」）。
            // 这就是「每条记录的删除按钮文字没有居中」的根因 —— 必须用 Stack 定框。
            Stack() {
              HIcon({ name: 'close', iconSize: WEIGHT_ICON_SIZE, color: this.colors.onSurfaceVariant })
            }
            .width(WEIGHT_BTN_SIZE)
            .height(WEIGHT_BTN_SIZE)
            .alignContent(Alignment.Center)
            .borderRadius(MD3_RADIUS_SMALL)
            .backgroundColor(this.pressedColor(this.colors.onSurface))
            .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .accessibilityDescription('关闭')
            .onClick(() => {
              this.changeWeight(row.bookSourceUrl, false);
            })
            .hoverEffect(HoverEffect.Highlight)

            // 权重值：显式给 height，否则按自身行高排，与两侧 28×28 按钮基线对不齐
            Text(`${row.weight}`)
              .fontSize(WEIGHT_FONT_SIZE)
              .fontColor(this.weightColor(row.weight))
              .width(WEIGHT_TEXT_WIDTH)
              .height(WEIGHT_BTN_SIZE)
              .maxLines(1)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                if (this.vm.isEditMode) {
                  return;
                }
                this.vm.openWeightDialog(row.bookSourceUrl);
              })
              .hoverEffect(HoverEffect.Highlight)

            // 权重加一。同样用 Stack 定框，且字号与左侧图标一致 ——
            // 原来是 Text('+') 用 SECTION_FONT_SIZE(15) 对着 iconSize 18，两边字形一大一小。
            Stack() {
              Text('+')
                .fontSize(WEIGHT_ICON_SIZE)
                .fontColor(this.colors.onSurfaceVariant)
            }
            .width(WEIGHT_BTN_SIZE)
            .height(WEIGHT_BTN_SIZE)
            .alignContent(Alignment.Center)
            .borderRadius(MD3_RADIUS_SMALL)
            .backgroundColor(this.pressedColor(this.colors.onSurface))
            .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .onClick(() => {
              this.changeWeight(row.bookSourceUrl, true);
            })
            .hoverEffect(HoverEffect.Highlight)
          }
          .margin({ top: 2 })
          .alignItems(VerticalAlign.Center)
        }
        .alignItems(HorizontalAlign.End)
      }
      .width('100%')
      .constraintSize({ minHeight: ROW_MIN_HEIGHT })
      .alignItems(VerticalAlign.Center)

      Divider()
        .color(this.colors.outlineVariant)
    }
    .width('100%')
    .padding({ top: 8 })
    .backgroundColor(row.isSelected ? this.pressedColor(this.colors.primary) : this.colors.background)
    .onDrop((): void => {
      this.dropRow(row.bookSourceUrl);
    })
  }

  /* ── 多选操作栏 ── */
  @Builder
  selectionBar() {
    Column() {
      Divider().color(this.colors.outlineVariant)
      Row() {
        Text(this.vm.isAllSelected ? '取消全选' : '全选')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.isAllSelected) {
              this.vm.clearSelection();
            } else {
              this.vm.selectAll();
            }
            // 三者内部都走 rebuildVisible() 整体替换 vm.rows，
            // LazyForEach 只认 rowSource，必须同步，否则列表不刷新
            this.syncRows();
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('反选')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            this.vm.invertSelection();
            this.syncRows();
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('启用')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.onSurface
            : this.disabledColor(this.colors.onSurface))
          .layoutWeight(1)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.setSelectedEnabled(true);
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('禁用')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.onSurface
            : this.disabledColor(this.colors.onSurface))
          .layoutWeight(1)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.setSelectedEnabled(false);
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('改分组')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.onSurface
            : this.disabledColor(this.colors.onSurface))
          .layoutWeight(1)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.vm.openGroupDialog(SourceGroupDialogAction.SET_GROUP, '');
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('导出')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            this.vm.openExportPanel();
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('删除')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.error
            : this.disabledColor(this.colors.error))
          .layoutWeight(1)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.confirmDeleteVisible = true;
            }
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .height(SELECTION_BAR_HEIGHT / 2)

      // 第二行：上游批量发现 / 间隔体检（仅多选时可见，避免挤占正常阅读空间）
      Row() {
        Text('允许发现')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.onSurface
            : this.disabledColor(this.colors.onSurface))
          .layoutWeight(1)
          .height(SELECTION_BAR_HEIGHT / 2)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.setSelectedExplore(true);
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('禁止发现')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.onSurface
            : this.disabledColor(this.colors.onSurface))
          .layoutWeight(1)
          .height(SELECTION_BAR_HEIGHT / 2)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.setSelectedExplore(false);
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('间隔体检')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.onSurface
            : this.disabledColor(this.colors.onSurface))
          .layoutWeight(1)
          .height(SELECTION_BAR_HEIGHT / 2)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.selectIntervalAndCheck();
            }
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .height(SELECTION_BAR_HEIGHT / 2)
    }
    .width('100%')
    .backgroundColor(this.colors.surfaceContainer)
  }

  /* ── 行操作浮层 ── */
  @Builder
  actionSheet() {
    Column() {
      Column() {
        Text(this.actionSheetName)
          .fontSize(SECTION_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .padding({ left: PAGE_PADDING, top: 12, bottom: 4 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        MdListItem({
          title: '编辑书源…',
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            const url: string = this.actionSheetUrl;
            this.closeActionSheet();
            router.pushUrl({
              url: 'pages/BookSourceEditPage',
              params: { 'bookSourceUrl': url }
            }).catch((e: Error) => {
              ToastHelper.short(`打开失败：${e.message}`);
            });
          },
        })
        // 允许 / 禁止参与发现（上游 enable_explore / disable_explore）
        MdListItem({
          title: this.exploreLabel(this.actionSheetUrl),
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            const url: string = this.actionSheetUrl;
            this.closeActionSheet();
            this.toggleExplore(url);
          },
        })
        // 复制书源地址（导出/分享单条时最常用）
        MdListItem({
          title: '复制书源地址',
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            const url: string = this.actionSheetUrl;
            this.closeActionSheet();
            this.copySourceUrl(url);
          },
        })
        MdListItem({
          title: '设置权重…',
          value: `${this.vm.weightDialogCurrent}`,
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.vm.openWeightDialog(this.actionSheetUrl);
            this.closeActionSheet();
          },
        })
        MdListItem({
          title: '权重 +1',
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.changeWeight(this.actionSheetUrl, true);
            this.closeActionSheet();
          },
        })
        MdListItem({
          title: '权重 -1',
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.changeWeight(this.actionSheetUrl, false);
            this.closeActionSheet();
          },
        })
        MdListItem({
          title: '手动顺序上移',
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.moveOrder(this.actionSheetUrl, true);
          },
        })
        MdListItem({
          title: '手动顺序下移',
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.moveOrder(this.actionSheetUrl, false);
          },
        })
        MdListItem({
          title: '置顶',
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.moveEdge(this.actionSheetUrl, true);
          },
        })
        MdListItem({
          title: '置底',
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.moveEdge(this.actionSheetUrl, false);
          },
        })
        MdListItem({
          title: '改分组…',
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.vm.openGroupDialogForSource(SourceGroupDialogAction.SET_GROUP, '',
              this.actionSheetUrl);
            this.closeActionSheet();
          },
        })
        MdListItem({
          title: '加入分组…',
          value: '',
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.vm.openGroupDialogForSource(SourceGroupDialogAction.ADD_GROUP, '',
              this.actionSheetUrl);
            this.closeActionSheet();
          },
        })
        MdListItem({
          title: '从分组移除…',
          value: this.vm.groupTitle(),
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.vm.openGroupDialogForSource(SourceGroupDialogAction.REMOVE_GROUP,
              this.vm.groupFilter, this.actionSheetUrl);
            this.closeActionSheet();
          },
        })
        MdListItem({
          title: '重命名当前分组…',
          value: this.vm.groupTitle(),
          showDivider: true,
          colors: this.colors,
          onItemClick: (): void => {
            this.vm.openGroupDialog(SourceGroupDialogAction.RENAME, this.vm.groupFilter);
            this.closeActionSheet();
          },
        })
        MdListItem({
          title: '删除这个书源',
          value: '',
          destructive: true,
          showDivider: false,
          colors: this.colors,
          onItemClick: (): void => {
            this.deleteOne(this.actionSheetUrl);
          },
        })
        Text('取消')
          .fontSize(SECTION_FONT_SIZE)
          .fontColor(this.colors.primary)
          .width('100%')
          .height(MD3_TOUCH_TARGET_MIN)
          .margin({ top: 8 })
          .onClick(() => {
            this.closeActionSheet();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius({ topLeft: MD3_RADIUS_LARGE, topRight: MD3_RADIUS_LARGE })
      .shadow({ radius: MD3_ELEVATION_LEVEL1 * 2, color: this.scrimColor() })
      .padding({ bottom: PAGE_PADDING })
      .constraintSize({ maxHeight: '80%' })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    .backgroundColor(this.scrimColor())
    .onClick(() => {
      this.closeActionSheet();
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /* ── 体检结果面板（按 level 分组，可折叠） ── */
  @Builder
  checkOverlay() {
    Column() {
      Column() {
        Row() {
          Text('书源体检')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.onSurface)
            .layoutWeight(1)
          Text('重新体检')
            .fontSize(ROW_META_FONT_SIZE)
            .fontColor(this.colors.primary)
            .padding({ left: 8, right: 8 })
            .height(CONTROL_HEIGHT)
            .onClick(() => {
              this.runCheck(this.vm.checkSelectedOnly);
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('关闭')
            .fontSize(ROW_META_FONT_SIZE)
            .fontColor(this.colors.onSurfaceVariant)
            .padding({ left: 8, right: 8 })
            .height(CONTROL_HEIGHT)
            .onClick(() => {
              this.vm.hideCheckPanel();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 12, bottom: 4 })

        Text(this.vm.checkSummaryText)
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width('100%')
          .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 8 })

        Scroll() {
          Column() {
            this.checkLevelSection(0, '错误', this.vm.checkErrorCount, this.vm.checkErrorExpanded,
              this.vm.checkErrorLines)
            this.checkLevelSection(1, '警告', this.vm.checkWarningCount, this.vm.checkWarningExpanded,
              this.vm.checkWarningLines)
            this.checkLevelSection(2, '提示', this.vm.checkInfoCount, this.vm.checkInfoExpanded,
              this.vm.checkInfoLines)
            if (this.vm.checkErrorCount === 0 && this.vm.checkWarningCount === 0
              && this.vm.checkInfoCount === 0) {
              Text('全部书源都没有发现离线可判的问题')
                .fontSize(ROW_META_FONT_SIZE)
                .fontColor(this.secondaryTextColor())
                .width('100%')
                .padding(PAGE_PADDING)
            }
          }
          .width('100%')
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
      .width('100%')
      .height('86%')
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius({ topLeft: MD3_RADIUS_LARGE, topRight: MD3_RADIUS_LARGE })
      .shadow({ radius: MD3_ELEVATION_LEVEL1 * 2, color: this.scrimColor() })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    .backgroundColor(this.scrimColor())
  }

  /* ── 在线体检浮层：执行参数 + 6 项开关 + 进度 + 结果 ── */
  @Builder
  onlineCheckOverlay() {
    Column() {
      Column() {
        Row() {
          Text('书源在线体检')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.onSurface)
            .layoutWeight(1)
          Text('关闭')
            .fontSize(ROW_META_FONT_SIZE)
            .fontColor(this.colors.onSurfaceVariant)
            .padding({ left: 8, right: 8 })
            .height(CONTROL_HEIGHT)
            .onClick(() => {
              this.vm.hideOnlineCheckPanel();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 12, bottom: 4 })

        Text(this.vm.onlineCheckSummaryText)
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width('100%')
          .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 2 })
        Text(`进度 ${this.vm.onlineCheckDone}/${this.vm.onlineCheckTotal}`)
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width('100%')
          .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 6 })

        Row() {
          Text('开始在线体检')
            .fontSize(ROW_META_FONT_SIZE)
            .fontColor(this.colors.primary)
            .layoutWeight(1)
            .height(CONTROL_HEIGHT)
            .onClick(() => {
              if (this.vm.onlineCheckBusy) {
                return;
              }
              this.vm.runOnlineCheck(false).catch((raw: ESObject): void => {
                this.reportError(raw);
              });
            })
            .hoverEffect(HoverEffect.Highlight)
          if (this.vm.onlineCheckBusy) {
            Text('取消')
              .fontSize(ROW_META_FONT_SIZE)
              .fontColor(this.levelColor(0))
              .height(CONTROL_HEIGHT)
              .padding({ left: 12, right: 8 })
              .onClick(() => {
                this.vm.cancelOnlineCheck();
              })
              .hoverEffect(HoverEffect.Highlight)
          }
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING })

        Scroll() {
          Column() {
            Column() {
              Text('执行参数')
                .fontSize(ROW_META_FONT_SIZE)
                .fontColor(this.secondaryTextColor())
                .margin({ bottom: 4 })
              Row() {
                Text('超时(秒)').fontSize(CHIP_FONT_SIZE).width(66)
                TextInput({ text: `${this.vm.onlineTimeoutSeconds}` })
                  .type(InputType.Number)
                  .width(64)
                  .height(CONTROL_HEIGHT)
                  .onChange((v: string): void => {
                    const n: number = Number(v);
                    if (Number.isFinite(n) && n >= 1 && n <= 120) {
                      this.vm.onlineTimeoutSeconds = Math.floor(n);
                    }
                  })
                Text('线程').fontSize(CHIP_FONT_SIZE).margin({ left: 12 })
                TextInput({ text: `${this.vm.onlineThreadCount}` })
                  .type(InputType.Number)
                  .width(64)
                  .height(CONTROL_HEIGHT)
                  .onChange((v: string): void => {
                    const n: number = Number(v);
                    if (Number.isFinite(n) && n >= 1 && n <= 32) {
                      this.vm.onlineThreadCount = Math.floor(n);
                    }
                  })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              Row() {
                Text('最多(0=全部)').fontSize(CHIP_FONT_SIZE).width(96)
                TextInput({ text: `${this.vm.onlineLimit}` })
                  .type(InputType.Number)
                  .width(64)
                  .height(CONTROL_HEIGHT)
                  .onChange((v: string): void => {
                    const n: number = Number(v);
                    if (Number.isFinite(n) && n >= 0 && n <= 10000) {
                      this.vm.onlineLimit = Math.floor(n);
                    }
                  })
                Text('关键词').fontSize(CHIP_FONT_SIZE).margin({ left: 12 })
                TextInput({ text: this.vm.onlineKeyword })
                  .width(100)
                  .height(CONTROL_HEIGHT)
                  .onChange((v: string): void => {
                    this.vm.onlineKeyword = v;
                  })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              Row() {
                Text('快速模式（独立项并发）').fontSize(CHIP_FONT_SIZE).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.vm.onlineQuickMode })
                  .onChange((v: boolean): void => {
                    this.vm.onlineQuickMode = v;
                  })
              }
              .width('100%')
              .height(CONTROL_HEIGHT)

              Row() {
                Column() {
                  Text('不通过自动禁用').fontSize(CHIP_FONT_SIZE)
                  Text('任一开启项失败即禁用，禁用的源不出现在发现页')
                    .fontSize(CHIP_FONT_SIZE)
                    .fontColor(this.secondaryTextColor())
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.vm.onlineAutoDisable })
                  .onChange((v: boolean): void => {
                    this.vm.onlineAutoDisable = v;
                  })
              }
              .width('100%')
              .height(CONTROL_HEIGHT)

              Text('检查项（✓通过 / ✗失败 / -关闭）')
                .fontSize(CHIP_FONT_SIZE)
                .fontColor(this.secondaryTextColor())
                .margin({ top: 6, bottom: 2 })
              ForEach(ONLINE_CHECK_KEYS, (key: string) => {
                Row() {
                  Text(onlineCheckLabel(key)).fontSize(CHIP_FONT_SIZE).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.vm.onlineCheckFlag(key) })
                    .onChange((v: boolean): void => {
                      this.vm.setOnlineCheckFlag(key, v);
                    })
                }
                .width('100%')
                .height(CONTROL_HEIGHT)
              })

              Divider().color(this.colors.outlineVariant).margin({ top: 8, bottom: 8 })
              Text('体检结果')
                .fontSize(ROW_META_FONT_SIZE)
                .fontColor(this.secondaryTextColor())
              ForEach(this.vm.onlineCheckLines, (line: string) => {
                Text(line)
                  .fontSize(CHIP_FONT_SIZE)
                  .fontColor(this.colors.onSurface)
                  .width('100%')
                  .padding({ top: 4, bottom: 4 })
              })
              if (this.vm.onlineCheckLines.length === 0) {
                Text('尚未体检，或没有可体检的书源')
                  .fontSize(CHIP_FONT_SIZE)
                  .fontColor(this.secondaryTextColor())
                  .padding(PAGE_PADDING)
              }
            }
            .width('100%')
            .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
          }
          .width('100%')
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
      .width('100%')
      .height('86%')
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius({ topLeft: MD3_RADIUS_LARGE, topRight: MD3_RADIUS_LARGE })
      .shadow({ radius: MD3_ELEVATION_LEVEL1 * 2, color: this.scrimColor() })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    .backgroundColor(this.scrimColor())
  }

  /* 体检面板里的一个级别分区（标题行可点折叠） */
  @Builder
  checkLevelSection(level: number, title: string, count: number, expanded: boolean,
    lines: SourceIssueLine[]) {
    Column() {
      Row() {
        Text(expanded ? '▾' : '▸')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width(16)
        Text(`${title} ${count}`)
          .fontSize(ROW_META_FONT_SIZE + 1)
          .fontColor(this.levelColor(level))
          .layoutWeight(1)
      }
      .width('100%')
      .height(CONTROL_HEIGHT + 4)
      .onClick(() => {
        this.vm.toggleCheckGroup(level);
      })
      .hoverEffect(HoverEffect.Highlight)

      if (expanded) {
        Column() {
          ForEach(lines, (line: SourceIssueLine, index: number) => {
            Column() {
              Row() {
                Text(line.sourceName)
                  .fontSize(CHIP_FONT_SIZE)
                  .fontColor(this.colors.onSurfaceVariant)
                  .backgroundColor(this.colors.surfaceVariant)
                  .borderRadius(CHIP_RADIUS)
                  .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H, top: 2, bottom: 2 })
                  .maxLines(1)
                  .constraintSize({ maxWidth: '60%' })
                Text(line.field.length > 0 ? line.field : '整体')
                  .fontSize(CHIP_FONT_SIZE)
                  .fontColor(this.secondaryTextColor())
                  .margin({ left: 6 })
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .width('100%')

              Text(line.message)
                .fontSize(CHIP_FONT_SIZE)
                .fontColor(this.colors.onSurface)
                .width('100%')
                .margin({ top: 2 })
            }
            .width('100%')
            .padding({ top: 6, bottom: 6 })
          }, (line: SourceIssueLine, index: number) => `${line.sourceUrl}|${line.field}|${index}`)
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
  }

  /* ── 导入弹窗（文件路径 + 去重模式 + 结果明细） ── */
  @Builder
  importOverlay() {
    Column() {
      Column() {
        Text('导入书源')
          .fontSize(SECTION_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 8 })

        // 原来这里是单行 TextInput：粘贴几千条书源的 JSON 只有一行高，
        // 看着像被截断了（实际没截，但根本没法检查和编辑）。换成多行 TextArea。
        TextArea({ text: this.vm.importPath, placeholder: '书源 URL / JSON 文本 / 本地文件路径' })
          .fontSize(ROW_META_FONT_SIZE)
          .constraintSize({ minHeight: 96, maxHeight: 200 })
          .backgroundColor(this.colors.surfaceVariant)
          .fontColor(this.colors.onSurface)
          .placeholderColor(this.secondaryTextColor())
          .borderRadius(MD3_RADIUS_MEDIUM)
          .onChange((value: string) => {
            // 只有**用户真的动手输入**才丢弃已选文件：页面自己不再程序化改输入框，
            // 所以这里不会再把刚选好的文件误清掉（「点两次才生效」的根因）。
            if (this.pickedSourceUri.length > 0) {
              this.clearPickedFile();
            }
            this.vm.setImportPath(value);
          })

        // 本地文件选择：手机上粘贴大段 JSON 不现实，走系统文件选择器直接读
        Button(this.pickedSourcePath.length > 0 ? '重新选择本地文件' : '选择本地文件')
          .fontSize(ROW_META_FONT_SIZE)
          .height(MD3_TOUCH_TARGET_MIN)
          .width('100%')
          .margin({ top: 8 })
          .backgroundColor(this.colors.surfaceVariant)
          .fontColor(this.colors.primary)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick(() => {
            this.pickSourceFile();
          })

        // 已选文件：显示**完整路径**（解码后），并说明它优先于上面的输入框
        if (this.pickedSourcePath.length > 0) {
          Column() {
            Row() {
              Text('已选文件（导入时优先使用）')
                .fontSize(CHIP_FONT_SIZE)
                .fontColor(this.colors.primary)
                .layoutWeight(1)
              Text('清除')
                .fontSize(CHIP_FONT_SIZE)
                .fontColor(this.secondaryTextColor())
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                .onClick(() => {
                  this.clearPickedFile();
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Text(this.pickedSourcePath)
              .fontSize(CHIP_FONT_SIZE)
              .fontColor(this.colors.onSurface)
              .width('100%')
              .margin({ top: 4 })
              .copyOption(CopyOptions.LocalDevice)
          }
          .width('100%')
          .padding(8)
          .margin({ top: 8 })
          .backgroundColor(this.colors.surfaceContainerHigh)
          .borderRadius(CHIP_RADIUS)
          .alignItems(HorizontalAlign.Start)
        }

        Text('同源处理方式')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width('100%')
          .margin({ top: 12, bottom: 4 })

        Row() {
          this.importModeChip(BookSourceMergeMode.OVERWRITE, '覆盖')
          this.importModeChip(BookSourceMergeMode.SKIP, '跳过')
          this.importModeChip(BookSourceMergeMode.DUPLICATE, '建副本')
        }
        .width('100%')

        Text(this.vm.importSummaryText.length > 0 ? this.vm.importSummaryText
          : '支持书源 URL、JSON 文本、legado bookSource.json（裸数组/单对象/带 version 包装/'
            + '紧凑单行/一行一条/带注释与尾逗号）')
          .fontSize(CHIP_FONT_SIZE)
          .fontColor(this.vm.importSummaryText.length > 0 ? this.colors.onSurface
            : this.secondaryTextColor())
          .width('100%')
          .margin({ top: 12 })

        if (this.vm.importDetailLines.length > 0) {
          Scroll() {
            Column() {
              ForEach(this.vm.importDetailLines, (line: string, index: number) => {
                Text(line)
                  .fontSize(CHIP_FONT_SIZE)
                  .fontColor(this.secondaryTextColor())
                  .width('100%')
              }, (line: string, index: number) => `${index}|${line}`)
            }
            .width('100%')
          }
          .width('100%')
          .constraintSize({ maxHeight: this.importDetailExpanded ? 480 : 240 })
          .margin({ top: 8 })
        }
        // 明细可展开：3907 条导入时 2583 条新增会把失败详情挤出可视区，
        // 默认 240vp + 点击展开 480vp，失败已置顶但仍给用户看全量明细的能力。
        if (this.vm.importDetailLines.length > 3) {
          Text(this.importDetailExpanded ? '收起明细' : '展开全部明细')
            .fontSize(CHIP_FONT_SIZE)
            .fontColor(this.colors.primary)
            .width('100%')
            .textAlign(TextAlign.Center)
            .margin({ top: 4 })
            .onClick(() => {
              this.importDetailExpanded = !this.importDetailExpanded;
            })
            .hoverEffect(HoverEffect.Highlight)
        }

        // 逐条勾选预览（对齐上游 BatchImportDialog）：解析后先列出，默认只勾新增+更新
        if (this.vm.importPreviewItems.length > 0) {
          Column() {
            Row() {
              Text(`待导入 ${this.vm.importPreviewItems.length} 条 · 已选 ${this.vm.selectedImportCount()} 条`)
                .fontSize(ROW_META_FONT_SIZE)
                .fontColor(this.colors.onSurface)
                .layoutWeight(1)
              Text('全选')
                .fontSize(CHIP_FONT_SIZE)
                .fontColor(this.colors.primary)
                .padding({ left: 6, right: 6 })
                .onClick(() => this.vm.selectAllImportItems(true)).hoverEffect(HoverEffect.Highlight)
              Text('全不选')
                .fontSize(CHIP_FONT_SIZE)
                .fontColor(this.colors.primary)
                .padding({ left: 6, right: 6 })
                .onClick(() => this.vm.selectAllImportItems(false)).hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .margin({ top: 8, bottom: 4 })

            Scroll() {
              Column() {
                ForEach(this.vm.importPreviewItems, (item: SourceImportItem, index: number) => {
                  Row() {
                    Checkbox({ name: `import-${index}` })
                      .select(item.selected)
                      .selectedColor(this.colors.primary)
                      .onChange((value: boolean): void => {
                        this.vm.toggleImportItem(index);
                      })
                    Column() {
                      Text(item.name)
                        .fontSize(CHIP_FONT_SIZE)
                        .fontColor(this.colors.onSurface)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .width('100%')
                      Text(`${item.status} · ${item.url}`)
                        .fontSize(CHIP_FONT_SIZE - 1)
                        .fontColor(item.status === '新增' ? this.colors.primary
                          : item.status === '更新' ? this.colors.tertiary : this.secondaryTextColor())
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .width('100%')
                    }
                    .layoutWeight(1)
                    .margin({ left: 8 })
                    .alignItems(HorizontalAlign.Start)
                  }
                  .width('100%')
                  .padding({ top: 4, bottom: 4 })
                }, (item: SourceImportItem, index: number): string =>
                  `${item.url}|${item.status}|${item.selected ? 1 : 0}|${index}`)
              }
              .width('100%')
            }
            .width('100%')
            .constraintSize({ maxHeight: 200 })

            Row() {
              Text('保留原名')
                .fontSize(ROW_META_FONT_SIZE)
                .fontColor(this.colors.onSurface)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.vm.importKeepName })
                .onChange((on: boolean): void => {
                  this.vm.setImportKeepName(on);
                })
            }
            .width('100%')
            .margin({ top: 4 })
          }
          .width('100%')
        }

        Row() {
          Text('取消')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.primary)
            .height(MD3_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.pressedColor(this.colors.primary))
            .borderRadius(MD3_RADIUS_MEDIUM)
            .onClick(() => {
              // 关掉弹窗就把「已选文件」一并丢掉：下次打开不该带着上一次的文件
              this.clearPickedFile();
              this.vm.closeImportPanel();
            })
            .hoverEffect(HoverEffect.Highlight)
          Text(this.vm.importBusy ? '处理中…'
            : this.vm.importPreviewItems.length > 0 ? `确认导入 ${this.vm.selectedImportCount()} 条`
              : '解析并预览')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.onPrimary)
            .height(MD3_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.vm.importBusy ? this.disabledColor(this.colors.primary)
              : this.colors.primary)
            .borderRadius(MD3_RADIUS_MEDIUM)
            .margin({ left: 12 })
            .onClick(() => {
              if (!this.vm.importBusy) {
                if (this.vm.importPreviewItems.length > 0) {
                  this.confirmImportPreview();
                } else {
                  this.prepareImport();
                }
              }
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 16 })
      }
      .width('90%')
      .constraintSize({ maxWidth: HMOS_DIALOG_MAX_WIDTH })
      .padding(PAGE_PADDING)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
      .shadow({ radius: MD3_ELEVATION_LEVEL1 * 2, color: this.scrimColor() })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.scrimColor())
  }

  /* 导入弹窗里的去重模式单选片 */
  @Builder
  importModeChip(mode: BookSourceMergeMode, title: string) {
    Text(title)
      .fontSize(ROW_META_FONT_SIZE)
      .fontColor(this.vm.importMode === mode ? this.colors.onPrimary : this.colors.onSurface)
      .backgroundColor(this.vm.importMode === mode ? this.colors.primary
        : this.colors.surfaceVariant)
      .borderRadius(CHIP_RADIUS)
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .margin({ right: 8 })
      .onClick(() => {
        this.vm.setImportMode(mode);
      })
      .hoverEffect(HoverEffect.Highlight)
  }

  /* ── 导出弹窗（文件路径 + 预览 + 结果） ── */
  @Builder
  exportOverlay() {
    Column() {
      Column() {
        Text('导出书源')
          .fontSize(SECTION_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 8 })

        Text(`导出范围：${this.vm.selectedCount > 0 ? `选中 ${this.vm.selectedCount} 个`
          : '当前可见的全部书源'}`)
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width('100%')
          .margin({ bottom: 8 })

        Text('点「导出到文件」后会弹出系统文件选择器，保存位置由你自己定')
          .fontSize(CHIP_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .backgroundColor(this.colors.surfaceVariant)
          .borderRadius(MD3_RADIUS_MEDIUM)

        Text(this.vm.exportSummaryText.length > 0 ? this.vm.exportSummaryText
          : '导出的 JSON 与 legado bookSource.json 同构，可直接互相导入')
          .fontSize(CHIP_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width('100%')
          .margin({ top: 12 })

        Row() {
          Text('预览')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.primary)
            .height(MD3_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.pressedColor(this.colors.primary))
            .borderRadius(MD3_RADIUS_MEDIUM)
            .onClick(() => {
              this.previewExport();
            })
            .hoverEffect(HoverEffect.Highlight)
          Text(this.vm.exportBusy ? '导出中…' : '导出到文件')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.onPrimary)
            .height(MD3_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.vm.exportBusy ? this.disabledColor(this.colors.primary)
              : this.colors.primary)
            .borderRadius(MD3_RADIUS_MEDIUM)
            .margin({ left: 12 })
            .onClick(() => {
              if (!this.vm.exportBusy) {
                this.doExport();
              }
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 16 })

        Text('关闭')
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .height(MD3_TOUCH_TARGET_MIN)
          .margin({ top: 4 })
          .onClick(() => {
            this.vm.closeExportPanel();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('90%')
      .constraintSize({ maxWidth: HMOS_DIALOG_MAX_WIDTH })
      .padding(PAGE_PADDING)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
      .shadow({ radius: MD3_ELEVATION_LEVEL1 * 2, color: this.scrimColor() })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.scrimColor())
  }

  /* ── 通用文本输入弹窗（分组名 / 权重都用它） ── */
  @Builder
  textInputOverlay(title: string, value: string, placeholder: string,
    onChange: (value: string) => void, onCancel: () => void, onConfirm: () => void) {
    Column() {
      Column() {
        Text(title)
          .fontSize(SECTION_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 12 })
          .maxLines(2)

        TextInput({ text: value, placeholder: placeholder })
          .fontSize(ROW_META_FONT_SIZE + 1)
          .height(MD3_TOUCH_TARGET_MIN)
          .backgroundColor(this.colors.surfaceVariant)
          .fontColor(this.colors.onSurface)
          .placeholderColor(this.secondaryTextColor())
          .borderRadius(MD3_RADIUS_MEDIUM)
          .onChange((text: string) => {
            onChange(text);
          })

        Row() {
          Text('取消')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.primary)
            .height(MD3_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.pressedColor(this.colors.primary))
            .borderRadius(MD3_RADIUS_MEDIUM)
            .onClick(() => {
              onCancel();
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('确定')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.onPrimary)
            .height(MD3_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.colors.primary)
            .borderRadius(MD3_RADIUS_MEDIUM)
            .margin({ left: 12 })
            .onClick(() => {
              onConfirm();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 16 })
      }
      .width('86%')
      .padding(PAGE_PADDING)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
      .shadow({ radius: MD3_ELEVATION_LEVEL1 * 2, color: this.scrimColor() })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.scrimColor())
  }

  /* ── 删除确认浮层 ── */
  @Builder
  confirmOverlay() {
    Column() {
      Column() {
        Text('删除书源')
          .fontSize(SECTION_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`确定删除选中的 ${this.vm.selectedCount} 个书源？删除后不可恢复。`)
          .fontSize(ROW_META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .margin({ bottom: 16 })
        Row() {
          Text('取消')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.primary)
            .height(MD3_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.pressedColor(this.colors.primary))
            .borderRadius(MD3_RADIUS_MEDIUM)
            .onClick(() => {
              this.confirmDeleteVisible = false;
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('删除')
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.onError)
            .height(MD3_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.colors.error)
            .borderRadius(MD3_RADIUS_MEDIUM)
            .margin({ left: 12 })
            .onClick(() => {
              this.deleteSelected();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
      }
      .width('82%')
      .padding(PAGE_PADDING)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
      .shadow({ radius: MD3_ELEVATION_LEVEL1 * 2, color: this.scrimColor() })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.scrimColor())
  }
}
