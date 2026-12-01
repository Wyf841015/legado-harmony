/**
 * 替换净化 ViewModel。
 *
 * 迁移来源：legado app/src/main/java/io/legado/app/ui/book/replace/ReplaceRuleViewModel.kt
 *   对应路由 MainRouteReplaceRules（「我的 → 规则 → 替换净化」）
 *
 * 数据层复用 data/dao/ReplaceRuleDao.ets（已与 Kotlin 对齐的完整 CRUD）：
 *   all() / findById() / insert() / update() / delete() / summary() / allGroupsUnProcessed()
 * 这些方法此前零 UI 引用，本次接入。
 *
 * 规则语义（见 core/ReplaceRule.ets 与 ChapterReplaceRule 契约）：
 *   · isRegex=true 时 pattern 按正则处理，false 时按纯文本
 *   · scopeTitle / scopeContent 分别控制是否作用于章节标题 / 正文
 *   · scope / excludeScope 为书名或书源名（逗号分隔），'' = 全部
 *   · isEnabled 在执行出错时会被引擎回写为 false（本页开关与之一致）
 */
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { ReplaceRuleDao, ReplaceRuleRow } from '../data/dao/ReplaceRuleDao';
import { toggleKey, selectAllKeys, clearKeys, moveKey, rankOf, invertKeys, moveToEdgeKeys,
  splitGroupList, renameGroupInList, removeGroupFromList } from './RuleBatch';
import { ReplaceRuleParseResult, ReplaceRuleImportItem, parseReplaceRulesJson,
  buildImportPreview, ReplaceRuleMergeMode } from './ReplaceRuleIO';

/** 空列表文案 */
export const REPLACE_EMPTY_TEXT: string = '还没有替换规则\n点右上角「+」新建，或从备份导入';

@Observed
export class ReplaceRuleViewModel {
  private dao: ReplaceRuleDao | null = null;

  /* ── 数据 ── */

  /** 全量规则（排序后） */
  rules: ReplaceRuleRow[] = [];
  /** 关键字过滤后的可见行（UI 绑这个） */
  rows: ReplaceRuleRow[] = [];
  /** 当前分组筛选（'' = 全部），对应上游 ReplaceRuleScreen 的分组 Tab */
  activeGroup: string = '';
  /** 可选分组（从全部规则聚合，去重 + 排序） */
  groupTabs: string[] = [];

  /* ── 批量导入（对齐书源页 SourceImportItem 那套） ── */
  /** 导入预览条目 */
  importItems: ReplaceRuleImportItem[] = [];
  /** 导入面板是否展开 */
  importPanelVisible: boolean = false;
  /** 导入进行中 */
  importBusy: boolean = false;
  /** 导入摘要 / 错误文案 */
  importSummaryText: string = '';
  /** 同名规则处理方式（覆盖 / 跳过 / 建副本） */
  importMode: ReplaceRuleMergeMode = ReplaceRuleMergeMode.OVERWRITE;
  /** 当前导入的已解析规则（切模式时用它重建预览，不必重读文件） */
  private pendingImportRules: ReplaceRuleRow[] = [];

  /* ── 查询态 ── */

  keyword: string = '';
  isSearch: boolean = false;

  /* ── 状态 ── */

  isLoading: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';

  /* ── 汇总 ── */

  totalCount: number = 0;
  enabledCount: number = 0;
  visibleCount: number = 0;
  isEmpty: boolean = false;
  emptyText: string = REPLACE_EMPTY_TEXT;

  constructor(dao: ReplaceRuleDao | null) {
    this.dao = dao;
  }

  static async create(): Promise<ReplaceRuleViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new ReplaceRuleViewModel(new ReplaceRuleDao(store));
  }

  private requireDao(): ReplaceRuleDao {
    if (this.dao === null) {
      throw new Error('REPLACE_NO_DAO: 未注入 ReplaceRuleDao');
    }
    return this.dao;
  }

  static reasonOf(raw: Object): string {
    if (raw instanceof Error) {
      return raw.message;
    }
    return String(raw);
  }

  /* ── 加载 ── */

  async load(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      const all: ReplaceRuleRow[] = await this.requireDao().all();
      this.rules = all;
      this.loadedOnce = true;
      this.rebuildVisible();
    } catch (raw) {
      this.loadError = ReplaceRuleViewModel.reasonOf(raw);
      this.rules = [];
      this.rows = [];
      this.totalCount = 0;
      this.enabledCount = 0;
      this.visibleCount = 0;
      this.isEmpty = true;
    } finally {
      this.isLoading = false;
    }
  }

  async refresh(): Promise<void> {
    await this.load();
  }

  /* ── 过滤 ── */

  setKeyword(kw: string): void {
    this.keyword = kw;
    this.rebuildVisible();
  }

  toggleSearch(): void {
    this.isSearch = !this.isSearch;
    if (!this.isSearch) {
      this.keyword = '';
      this.rebuildVisible();
    }
  }

  private match(rule: ReplaceRuleRow): boolean {
    // 分组筛选在前：它是显式的范围选择，命中与否不受关键词影响
    if (this.activeGroup.length > 0) {
      const groups: string[] = splitGroupList(rule.group);
      if (groups.indexOf(this.activeGroup) < 0) {
        return false;
      }
    }
    const kw: string = this.keyword.trim().toLowerCase();
    if (kw.length === 0) {
      return true;
    }
    return rule.name.toLowerCase().includes(kw)
      || rule.pattern.toLowerCase().includes(kw)
      || rule.replacement.toLowerCase().includes(kw)
      || rule.group.toLowerCase().includes(kw);
  }

  rebuildVisible(): void {
    const kept: ReplaceRuleRow[] = [];
    const tabs: string[] = [];
    let enabled: number = 0;
    for (let i = 0; i < this.rules.length; i++) {
      const r: ReplaceRuleRow = this.rules[i];
      if (r.isEnabled) {
        enabled++;
      }
      // 分组 Tab 从**全部规则**聚合，不是从筛选后的 kept ——
      // 否则选中某个分组后，其它分组的 Tab 会消失，用户就切不回去了。
      const groups: string[] = splitGroupList(r.group);
      for (let j = 0; j < groups.length; j++) {
        if (tabs.indexOf(groups[j]) < 0) {
          tabs.push(groups[j]);
        }
      }
      if (this.match(r)) {
        kept.push(r);
      }
    }
    tabs.sort((a: string, b: string): number => a.localeCompare(b));
    this.groupTabs = tabs;
    // 分组被删空 / 改名的边界：当前选中项不在候选里就退回「全部」，
    // 否则会停在一个空列表上，用户看不出是被筛空了
    if (this.activeGroup.length > 0 && tabs.indexOf(this.activeGroup) < 0) {
      this.activeGroup = '';
      this.rebuildVisible();
      return;
    }
    // 排序：sortOrder 升序 → 名称（与 DAO 的 order by 一致）
    kept.sort((a: ReplaceRuleRow, b: ReplaceRuleRow): number => {
      if (a.sortOrder !== b.sortOrder) {
        return a.sortOrder - b.sortOrder;
      }
      return a.name.localeCompare(b.name);
    });
    this.rows = kept;
    this.totalCount = this.rules.length;
    this.enabledCount = enabled;
    this.visibleCount = kept.length;
    this.isEmpty = kept.length === 0;
  }

  /* ── 写操作 ── */

  /** 新建或更新（id == 0 视为新建，交给 DAO 自增） */
  async saveRule(rule: ReplaceRuleRow): Promise<boolean> {
    if (rule.name.trim().length === 0) {
      this.lastMessage = '规则名不能为空';
      return false;
    }
    if (rule.pattern.length === 0) {
      this.lastMessage = '被替换内容不能为空';
      return false;
    }
    if (!rule.scopeTitle && !rule.scopeContent) {
      this.lastMessage = '至少要勾选「作用于标题」或「作用于正文」';
      return false;
    }
    try {
      const dao: ReplaceRuleDao = this.requireDao();
      if (rule.id === 0) {
        await dao.insert(rule);
        this.lastMessage = '已新建规则';
      } else {
        await dao.update(rule);
        this.lastMessage = '已保存修改';
      }
      await this.load();
      return true;
    } catch (raw) {
      this.lastMessage = `保存失败：${ReplaceRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /** 切换启用（开关即时生效） */
  async toggleEnabled(rule: ReplaceRuleRow): Promise<boolean> {
    try {
      const next: boolean = !rule.isEnabled;
      const edited: ReplaceRuleRow = this.cloneOf(rule);
      edited.isEnabled = next;
      await this.requireDao().update(edited);
      await this.load();
      this.lastMessage = next ? '已启用' : '已禁用';
      return true;
    } catch (raw) {
      this.lastMessage = `操作失败：${ReplaceRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  async deleteRule(rule: ReplaceRuleRow): Promise<boolean> {
    try {
      await this.requireDao().delete(rule);
      await this.load();
      this.lastMessage = '已删除';
      return true;
    } catch (raw) {
      this.lastMessage = `删除失败：${ReplaceRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /* ═══════════ 多选 / 批量 / 重排（P2-10） ═══════════ */

  selectedKeys: string[] = [];
  isMultiSelect: boolean = false;

  selectedCount(): number {
    return this.selectedKeys.length;
  }

  isSelected(rule: ReplaceRuleRow): boolean {
    return this.selectedKeys.indexOf(`${rule.id}`) >= 0;
  }

  toggleMultiSelect(): void {
    this.isMultiSelect = !this.isMultiSelect;
    this.selectedKeys = clearKeys();
  }

  toggleSelected(rule: ReplaceRuleRow): void {
    this.selectedKeys = toggleKey(this.selectedKeys, `${rule.id}`);
  }

  selectAllVisible(): void {
    const keys: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      keys.push(`${this.rows[i].id}`);
    }
    this.selectedKeys = selectAllKeys(keys);
  }

  clearSelection(): void {
    this.selectedKeys = clearKeys();
  }

  /** 切换分组 Tab（'' = 全部） */
  setActiveGroup(group: string): void {
    this.activeGroup = group;
    this.rebuildVisible();
  }

  /**
   * 重命名分组：把所有规则里该分组名替换成新名。
   *
   * 逐条改写而不是 Delete+Insert：规则有 sortOrder、enabled、scope 等一堆字段，
   * 走 DAO 的 update 只动 group 列，不会把排序和开关状态碰掉。
   * 返回被改动的规则条数（0 表示没有命中）。
   */
  async renameGroup(oldName: string, newName: string): Promise<number> {
    const from: string = oldName.trim();
    const to: string = newName.trim();
    if (from.length === 0) {
      this.lastMessage = '原分组名为空';
      return 0;
    }
    if (to.length === 0) {
      this.lastMessage = '新分组名不能为空';
      return 0;
    }
    if (from === to) {
      this.lastMessage = '新旧分组名相同';
      return 0;
    }
    return this.rewriteGroups((raw: string): string => renameGroupInList(raw, from, to),
      `已重命名分组「${from}」→「${to}」`);
  }

  /** 删除分组：把该分组从每条规则的 group 里剔掉（一条规则可能在多个分组里） */
  async deleteGroup(name: string): Promise<number> {
    const target: string = name.trim();
    if (target.length === 0) {
      this.lastMessage = '分组名为空';
      return 0;
    }
    return this.rewriteGroups((raw: string): string => removeGroupFromList(raw, target),
      `已删除分组「${target}」`);
  }

  /**
   * 分组改写共用骨架：算新值 → 只挑真变了的规则 → DAO 批量 update → 重载。
   *
   * 只提交真正变化的行，避免把几十条没动过的规则也写一遍（写多了会无谓触发
   * 数据库事务与列表刷新）。
   */
  private async rewriteGroups(rewrite: (raw: string) => string, doneText: string): Promise<number> {
    const changed: ReplaceRuleRow[] = [];
    for (let i = 0; i < this.rules.length; i++) {
      const origin: ReplaceRuleRow = this.rules[i];
      const next: string = rewrite(origin.group);
      if (next === origin.group) {
        continue;
      }
      const row: ReplaceRuleRow = new ReplaceRuleRow();
      row.id = origin.id;
      row.name = origin.name;
      row.group = next;
      row.pattern = origin.pattern;
      row.replacement = origin.replacement;
      row.scope = origin.scope;
      row.scopeTitle = origin.scopeTitle;
      row.scopeContent = origin.scopeContent;
      row.excludeScope = origin.excludeScope;
      row.isEnabled = origin.isEnabled;
      row.isRegex = origin.isRegex;
      row.sortOrder = origin.sortOrder;
      changed.push(row);
    }
    if (changed.length === 0) {
      this.lastMessage = '没有规则使用该分组';
      return 0;
    }
    try {
      await this.requireDao().update(...changed);
      await this.load();
      this.lastMessage = `${doneText}（影响 ${changed.length} 条）`;
      return changed.length;
    } catch (raw) {
      this.lastMessage = `分组改写失败：${ReplaceRuleViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  /**
   * 反选：可见列表里没勾的变成勾上，已勾的取消。
   *
   * 筛选态下按 rows（当前可见）算，不是按全量 rules —— 用户在「只看禁用」
   * 视图里点反选，预期是反转眼前这批，把看不见的也勾上反而危险（批量删会误伤）。
   */
  invertSelection(): void {
    const all: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      all.push(`${this.rows[i].id}`);
    }
    this.selectedKeys = invertKeys(all, this.selectedKeys);
  }

  /**
   * 批量置顶 / 置底：勾选的规则整体挪到最前或最后，它们彼此的相对顺序不变。
   * 落库复用 moveVisible 那条路径（重排 → 重写 sortOrder → load），
   * 保证重进页面顺序还在。
   */
  async batchMoveToEdge(toTop: boolean): Promise<boolean> {
    if (this.selectedKeys.length === 0) {
      this.lastMessage = '请先勾选规则';
      return false;
    }
    const all: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      all.push(`${this.rows[i].id}`);
    }
    const nextKeys: string[] = moveToEdgeKeys(all, this.selectedKeys, toTop);
    const ordered: ReplaceRuleRow[] = [];
    for (let i = 0; i < nextKeys.length; i++) {
      const idx: number = rankOf(all, nextKeys[i]);
      if (idx >= 0) {
        ordered.push(this.cloneOf(this.rows[idx]));
      }
    }
    for (let i = 0; i < ordered.length; i++) {
      ordered[i].sortOrder = i;
    }
    try {
      await this.requireDao().updateAllOrders(ordered);
      await this.load();
      this.lastMessage = toTop ? `已置顶 ${this.selectedKeys.length} 条` : `已置底 ${this.selectedKeys.length} 条`;
      return true;
    } catch (raw) {
      this.lastMessage = `排序失败：${ReplaceRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /* ───────────── 批量导入 ───────────── */

  /**
   * 解析文本并生成导入预览。
   *
   * 只做预览不落库 —— 导入是破坏性操作（可能覆盖同名规则），必须先让用户看到
   * 「哪条是新增、哪条会覆盖、哪条已存在」再决定。
   */
  previewImportText(text: string): void {
    this.importBusy = true;
    try {
      const parsed: ReplaceRuleParseResult = parseReplaceRulesJson(text);
      if (!parsed.ok) {
        this.importItems = [];
        this.importPanelVisible = false;
        this.importSummaryText = parsed.error;
        return;
      }
      this.pendingImportRules = parsed.rules;
      this.importItems = buildImportPreview(parsed.rules, this.rules, this.importMode);
      this.importPanelVisible = true;
      this.refreshImportSummary(parsed.skipped);
    } finally {
      this.importBusy = false;
    }
  }

  /** 复制一行规则并改名（副本模式用，不改原 item.rule） */
  private static withName(src: ReplaceRuleRow, name: string): ReplaceRuleRow {
    const row: ReplaceRuleRow = new ReplaceRuleRow();
    row.id = 0;
    row.name = name;
    row.group = src.group;
    row.pattern = src.pattern;
    row.replacement = src.replacement;
    row.scope = src.scope;
    row.scopeTitle = src.scopeTitle;
    row.scopeContent = src.scopeContent;
    row.excludeScope = src.excludeScope;
    row.isEnabled = src.isEnabled;
    row.isRegex = src.isRegex;
    row.timeoutMillisecond = src.timeoutMillisecond;
    row.sortOrder = src.sortOrder;
    return row;
  }

  /** 切换同名处理方式：用已解析的规则按新模式重建预览（不重读文件） */
  setImportMode(mode: ReplaceRuleMergeMode): void {
    this.importMode = mode;
    if (this.pendingImportRules.length === 0 || !this.importPanelVisible) {
      return;
    }
    this.importItems = buildImportPreview(this.pendingImportRules, this.rules, mode);
    this.refreshImportSummary(0);
  }

  /** 刷新摘要文案（含副本/跳过计数） */
  private refreshImportSummary(invalidSkipped: number): void {
    const addCount: number = this.countImportStatus('新增');
    const updCount: number = this.countImportStatus('更新');
    const existCount: number = this.countImportStatus('已存在');
    const dupCount: number = this.countImportStatus('副本');
    const skipCount: number = this.countImportStatus('跳过');
    const parts: string[] = [];
    parts.push(`新增 ${addCount}`);
    parts.push(`更新 ${updCount}`);
    parts.push(`已存在 ${existCount}`);
    if (dupCount > 0) {
      parts.push(`副本 ${dupCount}`);
    }
    if (skipCount > 0) {
      parts.push(`跳过 ${skipCount}`);
    }
    const skipped: string = invalidSkipped > 0 ? `，跳过 ${invalidSkipped} 条无效项` : '';
    this.importSummaryText = `共 ${this.pendingImportRules.length} 条：${parts.join(' / ')}${skipped}`;
  }

  private countImportStatus(status: string): number {
    let n: number = 0;
    for (let i = 0; i < this.importItems.length; i++) {
      if (this.importItems[i].status === status) {
        n++;
      }
    }
    return n;
  }

  /** 切换单条勾选（整体替换数组，保证 @Observed 感知） */
  toggleImportItem(index: number): void {
    if (index < 0 || index >= this.importItems.length) {
      return;
    }
    const items: ReplaceRuleImportItem[] = this.importItems.slice();
    const item: ReplaceRuleImportItem = items[index];
    const next: ReplaceRuleImportItem = new ReplaceRuleImportItem(item.rule, item.status, item.targetName);
    next.selected = !item.selected;
    items[index] = next;
    this.importItems = items;
  }

  /** 全选 / 全不选 */
  selectAllImportItems(selected: boolean): void {
    const items: ReplaceRuleImportItem[] = [];
    for (let i = 0; i < this.importItems.length; i++) {
      const src: ReplaceRuleImportItem = this.importItems[i];
      const next: ReplaceRuleImportItem = new ReplaceRuleImportItem(src.rule, src.status, src.targetName);
      next.selected = selected;
      items.push(next);
    }
    this.importItems = items;
  }

  /** 取消导入（关面板并清空） */
  cancelImport(): void {
    this.importItems = [];
    this.importPanelVisible = false;
    this.importSummaryText = '';
  }

  /**
   * 落库：新增走 insert，覆盖走 update（按同名找到库里的那条，用它的 id）。
   *
   * 覆盖时**不搬文件里的 id** —— 那个 id 是导出那台机器上的，直接沿用会把
   * 本机库里无关的行顶掉。用同名匹配出本机 id 才是安全的。
   */
  async applyImport(): Promise<number> {
    if (this.importItems.length === 0) {
      this.lastMessage = '没有可导入的规则';
      return 0;
    }
    const toInsert: ReplaceRuleRow[] = [];
    const toUpdate: ReplaceRuleRow[] = [];
    for (let i = 0; i < this.importItems.length; i++) {
      const item: ReplaceRuleImportItem = this.importItems[i];
      if (!item.selected) {
        continue;
      }
      if (item.status === '新增' || item.status === '副本') {
        // 副本：改名后作为新规则插入，id 仍交给数据库自增（不沿用导出机的 id）
        const row: ReplaceRuleRow = item.status === '副本'
          ? ReplaceRuleViewModel.withName(item.rule, item.targetName)
          : item.rule;
        row.id = 0;
        toInsert.push(row);
        continue;
      }
      if (item.status === '跳过') {
        continue;
      }
      // 更新 / 已存在：找到库里同名那条的 id
      let localId: number = 0;
      for (let j = 0; j < this.rules.length; j++) {
        if (this.rules[j].name === item.rule.name) {
          localId = this.rules[j].id;
          break;
        }
      }
      if (localId === 0) {
        // 预览后库被改过（另一处删了同名规则）→ 退化成新增，别丢数据
        toInsert.push(item.rule);
        continue;
      }
      const row: ReplaceRuleRow = new ReplaceRuleRow();
      row.id = localId;
      row.name = item.rule.name;
      row.group = item.rule.group;
      row.pattern = item.rule.pattern;
      row.replacement = item.rule.replacement;
      row.scope = item.rule.scope;
      row.scopeTitle = item.rule.scopeTitle;
      row.scopeContent = item.rule.scopeContent;
      row.excludeScope = item.rule.excludeScope;
      row.isRegex = item.rule.isRegex;
      row.isEnabled = item.rule.isEnabled;
      row.timeoutMillisecond = item.rule.timeoutMillisecond;
      row.sortOrder = item.rule.sortOrder;
      toUpdate.push(row);
    }
    if (toInsert.length === 0 && toUpdate.length === 0) {
      this.lastMessage = '没有勾选任何条目';
      return 0;
    }
    this.importBusy = true;
    try {
      const dao = this.requireDao();
      if (toInsert.length > 0) {
        await dao.insert(...toInsert);
      }
      if (toUpdate.length > 0) {
        await dao.update(...toUpdate);
      }
      await this.load();
      this.importItems = [];
      this.importPanelVisible = false;
      this.lastMessage = `导入完成：新增 ${toInsert.length} 条，覆盖 ${toUpdate.length} 条`;
      this.importSummaryText = '';
      return toInsert.length + toUpdate.length;
    } catch (raw) {
      this.lastMessage = `导入失败：${ReplaceRuleViewModel.reasonOf(raw)}`;
      return 0;
    } finally {
      this.importBusy = false;
    }
  }

  /** 批量启用/禁用，直接走 DAO 的事务式批量接口 */
  async batchSetEnabled(enabled: boolean): Promise<number> {
    if (this.selectedKeys.length === 0) {
      this.lastMessage = '请先勾选规则';
      return 0;
    }
    const ids: number[] = [];
    for (let i = 0; i < this.selectedKeys.length; i++) {
      ids.push(Number.parseInt(this.selectedKeys[i], 10));
    }
    try {
      await this.requireDao().updateEnabledBatch(ids, enabled);
      this.lastMessage = `已${enabled ? '启用' : '禁用'} ${ids.length} 条`;
      this.clearSelection();
      await this.load();
      return ids.length;
    } catch (raw) {
      this.lastMessage = `批量操作失败：${ReplaceRuleViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  async batchDelete(): Promise<number> {
    if (this.selectedKeys.length === 0) {
      this.lastMessage = '请先勾选规则';
      return 0;
    }
    const ids: number[] = [];
    for (let i = 0; i < this.selectedKeys.length; i++) {
      ids.push(Number.parseInt(this.selectedKeys[i], 10));
    }
    const done: number = await this.deleteByIds(ids);
    this.clearSelection();
    return done;
  }

  /** 在可见列表内移动一条规则，并把新顺序写回 sortOrder（持久化，重进仍在） */
  async moveVisible(from: number, to: number): Promise<boolean> {
    if (from < 0 || to < 0 || from >= this.rows.length || to >= this.rows.length) {
      return false;
    }
    const keys: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      keys.push(`${this.rows[i].id}`);
    }
    const next: string[] = moveKey(keys, from, to);
    const ordered: ReplaceRuleRow[] = [];
    for (let i = 0; i < next.length; i++) {
      const idx: number = rankOf(keys, next[i]);
      if (idx >= 0) {
        ordered.push(this.cloneOf(this.rows[idx]));
      }
    }
    for (let i = 0; i < ordered.length; i++) {
      ordered[i].sortOrder = i;
    }
    try {
      await this.requireDao().updateAllOrders(ordered);
      await this.load();
      this.lastMessage = '顺序已保存';
      return true;
    } catch (raw) {
      this.lastMessage = `排序失败：${ReplaceRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /** 批量删除已勾选的？—— 第一版只支持单条删除，这里留出按 id 删的入口 */
  async deleteByIds(ids: number[]): Promise<number> {
    let done: number = 0;
    for (let i = 0; i < ids.length; i++) {
      let target: ReplaceRuleRow | null = null;
      for (let j = 0; j < this.rules.length; j++) {
        if (this.rules[j].id === ids[i]) {
          target = this.rules[j];
          break;
        }
      }
      if (target !== null) {
        try {
          await this.requireDao().delete(target);
          done++;
        } catch (e) {
          // 单条失败不阻断其它
        }
      }
    }
    await this.load();
    this.lastMessage = `已删除 ${done} 条`;
    return done;
  }

  /** 复制一份可编辑副本（避免直接改列表里的对象导致 UI 先变后验证） */
  /* ═══════════ 导出与排序（对照上游 export / sort_name_* / sort_new_first / sort_old_first） ═══════════ */

  /** 当前排序方式（0 默认 / 1 名称升 / 2 名称降 / 3 新建在前 / 4 旧在前） */
  sortMode: number = 0;

  /** 导出为 JSON（保留全部字段，便于再导入） */
  exportJson(): string {
    const list: string[] = [];
    for (let i = 0; i < this.rules.length; i++) {
      const r: ReplaceRuleRow = this.rules[i];
      // 与上游 ReplaceRule 实体字段对齐（含 id/order/作用域/超时），导出后原样导入不丢字段
      list.push(JSON.stringify({
        'id': r.id,
        'name': r.name,
        'group': r.group,
        'pattern': r.pattern,
        'replacement': r.replacement,
        'scope': r.scope,
        'scopeTitle': r.scopeTitle,
        'scopeContent': r.scopeContent,
        'excludeScope': r.excludeScope,
        'isRegex': r.isRegex,
        'isEnabled': r.isEnabled,
        'timeoutMillisecond': r.timeoutMillisecond,
        'order': r.sortOrder,
      }));
    }
    return `[\n${list.join(',\n')}\n]`;
  }

  /**
   * 排序。只重排 rules 数组并重建可见列表，**不写库**
   * （顺序是展示偏好，不该悄悄改用户的持久化顺序）。
   */
  sortBy(mode: number): void {
    this.sortMode = mode;
    if (mode === 0) {
      return;
    }
    const copy: ReplaceRuleRow[] = this.rules.slice();
    if (mode === 1) {
      copy.sort((a: ReplaceRuleRow, b: ReplaceRuleRow): number => a.name.localeCompare(b.name));
    } else if (mode === 2) {
      copy.sort((a: ReplaceRuleRow, b: ReplaceRuleRow): number => b.name.localeCompare(a.name));
    } else if (mode === 3) {
      copy.sort((a: ReplaceRuleRow, b: ReplaceRuleRow): number => b.id - a.id);
    } else {
      copy.sort((a: ReplaceRuleRow, b: ReplaceRuleRow): number => a.id - b.id);
    }
    this.rules = copy;
    this.rebuildVisible();
  }

  cloneOf(src: ReplaceRuleRow): ReplaceRuleRow {
    const r: ReplaceRuleRow = new ReplaceRuleRow();
    r.id = src.id;
    r.name = src.name;
    r.group = src.group;
    r.pattern = src.pattern;
    r.replacement = src.replacement;
    r.scope = src.scope;
    r.scopeTitle = src.scopeTitle;
    r.scopeContent = src.scopeContent;
    r.excludeScope = src.excludeScope;
    r.isEnabled = src.isEnabled;
    r.isRegex = src.isRegex;
    r.timeoutMillisecond = src.timeoutMillisecond;
    r.sortOrder = src.sortOrder;
    return r;
  }

  /** 新建空白规则（sortOrder 取当前最小 - 1，与上游「新规则排最前」一致） */
  blankRule(): ReplaceRuleRow {
    const r: ReplaceRuleRow = new ReplaceRuleRow();
    let minOrder: number = 0;
    for (let i = 0; i < this.rules.length; i++) {
      if (this.rules[i].sortOrder < minOrder) {
        minOrder = this.rules[i].sortOrder;
      }
    }
    r.sortOrder = minOrder - 1;
    r.isEnabled = true;
    r.isRegex = true;
    r.scopeContent = true;
    return r;
  }
}
