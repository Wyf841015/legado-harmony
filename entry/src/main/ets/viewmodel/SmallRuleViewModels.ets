/**
 * 两个「小规则」页的 ViewModel：字典规则 / TXT 目录规则。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   · ui/book/dict/DictRuleViewModel.kt     → DictRuleViewModel（MainRouteDictRule）
 *   · ui/book/txtTocRule/TxtTocRuleViewModel.kt → TxtTocRuleViewModel（MainRouteTxtTocRule）
 *
 * 两者逻辑完全同构（列表 / 启用开关 / 新建 / 编辑 / 删除 / 搜索），
 * 仅字段与主键不同，故合在一个文件里，避免两份 300 行的复制品。
 *
 * 数据层：data/dao/SmallRuleDaos.ets（本次新建；表与实体早已存在，属于「已建表未接线」）
 */
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { DictRuleDao, TxtTocRuleDao, HighlightTagRuleDao } from '../data/dao/SmallRuleDaos';
import { DictRule } from '../core/DictRule';
import { TxtTocRule } from '../core/TxtTocRule';
import { HighlightTagRule } from '../core/HighlightTagRule';
import { toggleKey, selectAllKeys, clearKeys, moveKey, rankOf } from './RuleBatch';

/** 字典规则空态 */
export const DICT_EMPTY_TEXT: string = '还没有字典规则\n字典规则用于在阅读时查词/查百科';
/** 标签规则空态 */
export const TAG_RULE_EMPTY_TEXT: string = '还没有标签规则\n标签规则用于在正文里按正则高亮关键词';
/** TXT 目录规则空态 */
export const TOC_EMPTY_TEXT: string = '还没有 TXT 目录规则\n导入 TXT 时用它自动切分章节与卷';

// ═══════════════════════════ 字典规则 ═══════════════════════════

@Observed
export class DictRuleViewModel {
  private dao: DictRuleDao | null = null;

  rules: DictRule[] = [];
  rows: DictRule[] = [];

  keyword: string = '';

  isLoading: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';

  totalCount: number = 0;
  enabledCount: number = 0;
  isEmpty: boolean = false;
  emptyText: string = DICT_EMPTY_TEXT;

  constructor(dao: DictRuleDao | null) {
    this.dao = dao;
  }

  static async create(): Promise<DictRuleViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new DictRuleViewModel(new DictRuleDao(store));
  }

  private requireDao(): DictRuleDao {
    if (this.dao === null) {
      throw new Error('DICT_NO_DAO: 未注入 DictRuleDao');
    }
    return this.dao;
  }

  static reasonOf(raw: Object): string {
    return raw instanceof Error ? raw.message : String(raw);
  }

  async load(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      this.rules = await this.requireDao().all();
      this.loadedOnce = true;
      this.rebuildVisible();
    } catch (raw) {
      this.loadError = DictRuleViewModel.reasonOf(raw);
      this.rules = [];
      this.rows = [];
      this.totalCount = 0;
      this.enabledCount = 0;
      this.isEmpty = true;
    } finally {
      this.isLoading = false;
    }
  }

  setKeyword(kw: string): void {
    this.keyword = kw;
    this.rebuildVisible();
  }

  rebuildVisible(): void {
    const kw: string = this.keyword.trim().toLowerCase();
    const kept: DictRule[] = [];
    let enabled: number = 0;
    for (let i = 0; i < this.rules.length; i++) {
      const r: DictRule = this.rules[i];
      if (r.enabled) {
        enabled++;
      }
      if (kw.length === 0 || r.name.toLowerCase().includes(kw)
        || r.urlRule.toLowerCase().includes(kw)) {
        kept.push(r);
      }
    }
    this.rows = kept;
    this.totalCount = this.rules.length;
    this.enabledCount = enabled;
    this.isEmpty = kept.length === 0;
  }

  async save(rule: DictRule, isNew: boolean, oldName: string = ''): Promise<boolean> {
    if (rule.name.trim().length === 0) {
      this.lastMessage = '规则名不能为空';
      return false;
    }
    if (rule.urlRule.trim().length === 0) {
      this.lastMessage = 'URL 规则不能为空';
      return false;
    }
    try {
      const dao: DictRuleDao = this.requireDao();
      // name 是主键：改名必须删旧插新，直接 update 会以新名为 WHERE 条件改不到旧记录
      const renamed: boolean = !isNew && oldName.length > 0 && oldName !== rule.name;
      if (isNew || renamed) {
        if (renamed) {
          await dao.deleteByName(oldName);
        }
        await dao.insert(rule);
        this.lastMessage = renamed ? '已改名并保存' : '已新建字典规则';
      } else {
        await dao.update(rule);
        this.lastMessage = '已保存修改';
      }
      await this.load();
      return true;
    } catch (raw) {
      this.lastMessage = `保存失败：${DictRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  async toggle(rule: DictRule): Promise<boolean> {
    try {
      const next: boolean = !rule.enabled;
      await this.requireDao().setEnabled(rule.name, next);
      await this.load();
      this.lastMessage = next ? '已启用' : '已禁用';
      return true;
    } catch (raw) {
      this.lastMessage = `操作失败：${DictRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  async deleteRule(rule: DictRule): Promise<boolean> {
    try {
      await this.requireDao().deleteByName(rule.name);
      await this.load();
      this.lastMessage = '已删除';
      return true;
    } catch (raw) {
      this.lastMessage = `删除失败：${DictRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /* ── 多选 / 批量 / 重排（P2-10） ── */
  selectedKeys: string[] = [];
  isMultiSelect: boolean = false;

  selectedCount(): number {
    return this.selectedKeys.length;
  }

  isSelected(rule: DictRule): boolean {
    return this.selectedKeys.indexOf(rule.name) >= 0;
  }

  toggleMultiSelect(): void {
    this.isMultiSelect = !this.isMultiSelect;
    this.selectedKeys = clearKeys();
  }

  toggleSelected(rule: DictRule): void {
    this.selectedKeys = toggleKey(this.selectedKeys, rule.name);
  }

  selectAllVisible(): void {
    const keys: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      keys.push(this.rows[i].name);
    }
    this.selectedKeys = selectAllKeys(keys);
  }

  clearSelection(): void {
    this.selectedKeys = clearKeys();
  }

  private selectedRules(): DictRule[] {
    const out: DictRule[] = [];
    for (let i = 0; i < this.rules.length; i++) {
      if (this.selectedKeys.indexOf(this.rules[i].name) >= 0) {
        out.push(this.rules[i]);
      }
    }
    return out;
  }

  async batchSetEnabled(enabled: boolean): Promise<number> {
    const targets: DictRule[] = this.selectedRules();
    if (targets.length === 0) {
      this.lastMessage = '请先勾选规则';
      return 0;
    }
    try {
      for (let i = 0; i < targets.length; i++) {
        await this.requireDao().setEnabled(targets[i].name, enabled);
      }
      this.lastMessage = `已${enabled ? '启用' : '禁用'} ${targets.length} 条`;
      this.clearSelection();
      await this.load();
      return targets.length;
    } catch (raw) {
      this.lastMessage = `批量操作失败：${DictRuleViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  async batchDelete(): Promise<number> {
    const targets: DictRule[] = this.selectedRules();
    if (targets.length === 0) {
      this.lastMessage = '请先勾选规则';
      return 0;
    }
    try {
      await this.requireDao().delete(...targets);
      this.lastMessage = `已删除 ${targets.length} 条`;
      this.clearSelection();
      await this.load();
      return targets.length;
    } catch (raw) {
      this.lastMessage = `删除失败：${DictRuleViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  async moveVisible(from: number, to: number): Promise<boolean> {
    if (from < 0 || to < 0 || from >= this.rows.length || to >= this.rows.length) {
      return false;
    }
    const keys: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      keys.push(this.rows[i].name);
    }
    const next: string[] = moveKey(keys, from, to);
    const ordered: DictRule[] = [];
    for (let i = 0; i < next.length; i++) {
      const idx: number = rankOf(keys, next[i]);
      if (idx >= 0) {
        const clone: DictRule = this.rows[idx].clone();
        clone.sortNumber = i + 1;
        ordered.push(clone);
      }
    }
    try {
      await this.requireDao().update(...ordered);
      await this.load();
      this.lastMessage = '顺序已保存';
      return true;
    } catch (raw) {
      this.lastMessage = `排序失败：${DictRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  blank(): DictRule {
    const d: DictRule = new DictRule();
    let maxSort: number = 0;
    for (let i = 0; i < this.rules.length; i++) {
      if (this.rules[i].sortNumber > maxSort) {
        maxSort = this.rules[i].sortNumber;
      }
    }
    d.sortNumber = maxSort + 1;
    d.enabled = true;
    return d;
  }
}

// ═══════════════════════════ TXT 目录规则 ═══════════════════════════

@Observed
export class TxtTocRuleViewModel {
  private dao: TxtTocRuleDao | null = null;

  rules: TxtTocRule[] = [];
  rows: TxtTocRule[] = [];

  keyword: string = '';

  isLoading: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';

  totalCount: number = 0;
  enabledCount: number = 0;
  isEmpty: boolean = false;
  emptyText: string = TOC_EMPTY_TEXT;

  constructor(dao: TxtTocRuleDao | null) {
    this.dao = dao;
  }

  static async create(): Promise<TxtTocRuleViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new TxtTocRuleViewModel(new TxtTocRuleDao(store));
  }

  private requireDao(): TxtTocRuleDao {
    if (this.dao === null) {
      throw new Error('TOC_NO_DAO: 未注入 TxtTocRuleDao');
    }
    return this.dao;
  }

  static reasonOf(raw: Object): string {
    return raw instanceof Error ? raw.message : String(raw);
  }

  async load(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      this.rules = await this.requireDao().all();
      this.loadedOnce = true;
      this.rebuildVisible();
    } catch (raw) {
      this.loadError = TxtTocRuleViewModel.reasonOf(raw);
      this.rules = [];
      this.rows = [];
      this.totalCount = 0;
      this.enabledCount = 0;
      this.isEmpty = true;
    } finally {
      this.isLoading = false;
    }
  }

  setKeyword(kw: string): void {
    this.keyword = kw;
    this.rebuildVisible();
  }

  rebuildVisible(): void {
    const kw: string = this.keyword.trim().toLowerCase();
    const kept: TxtTocRule[] = [];
    let enabled: number = 0;
    for (let i = 0; i < this.rules.length; i++) {
      const r: TxtTocRule = this.rules[i];
      if (r.enable) {
        enabled++;
      }
      if (kw.length === 0 || r.name.toLowerCase().includes(kw)
        || r.chapterRule.toLowerCase().includes(kw)) {
        kept.push(r);
      }
    }
    this.rows = kept;
    this.totalCount = this.rules.length;
    this.enabledCount = enabled;
    this.isEmpty = kept.length === 0;
  }

  async save(rule: TxtTocRule, isNew: boolean): Promise<boolean> {
    if (rule.name.trim().length === 0) {
      this.lastMessage = '规则名不能为空';
      return false;
    }
    if (rule.chapterRule.trim().length === 0) {
      this.lastMessage = '章节规则不能为空';
      return false;
    }
    try {
      const dao: TxtTocRuleDao = this.requireDao();
      if (isNew) {
        await dao.insert(rule);
        this.lastMessage = '已新建目录规则';
      } else {
        await dao.update(rule);
        this.lastMessage = '已保存修改';
      }
      await this.load();
      return true;
    } catch (raw) {
      this.lastMessage = `保存失败：${TxtTocRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  async toggle(rule: TxtTocRule): Promise<boolean> {
    try {
      const next: boolean = !rule.enable;
      await this.requireDao().setEnabled(rule.id, next);
      await this.load();
      this.lastMessage = next ? '已启用' : '已禁用';
      return true;
    } catch (raw) {
      this.lastMessage = `操作失败：${TxtTocRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  async deleteRule(rule: TxtTocRule): Promise<boolean> {
    try {
      await this.requireDao().deleteById(rule.id);
      await this.load();
      this.lastMessage = '已删除';
      return true;
    } catch (raw) {
      this.lastMessage = `删除失败：${TxtTocRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /* ── 多选 / 批量 / 重排（P2-10） ── */
  selectedKeys: string[] = [];
  isMultiSelect: boolean = false;

  selectedCount(): number {
    return this.selectedKeys.length;
  }

  isSelected(rule: TxtTocRule): boolean {
    return this.selectedKeys.indexOf(`${rule.id}`) >= 0;
  }

  toggleMultiSelect(): void {
    this.isMultiSelect = !this.isMultiSelect;
    this.selectedKeys = clearKeys();
  }

  toggleSelected(rule: TxtTocRule): void {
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

  private selectedRules(): TxtTocRule[] {
    const out: TxtTocRule[] = [];
    for (let i = 0; i < this.rules.length; i++) {
      if (this.selectedKeys.indexOf(`${this.rules[i].id}`) >= 0) {
        out.push(this.rules[i]);
      }
    }
    return out;
  }

  async batchSetEnabled(enabled: boolean): Promise<number> {
    const targets: TxtTocRule[] = this.selectedRules();
    if (targets.length === 0) {
      this.lastMessage = '请先勾选规则';
      return 0;
    }
    try {
      for (let i = 0; i < targets.length; i++) {
        await this.requireDao().setEnabled(targets[i].id, enabled);
      }
      this.lastMessage = `已${enabled ? '启用' : '禁用'} ${targets.length} 条`;
      this.clearSelection();
      await this.load();
      return targets.length;
    } catch (raw) {
      this.lastMessage = `批量操作失败：${TxtTocRuleViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  async batchDelete(): Promise<number> {
    const targets: TxtTocRule[] = this.selectedRules();
    if (targets.length === 0) {
      this.lastMessage = '请先勾选规则';
      return 0;
    }
    try {
      await this.requireDao().delete(...targets);
      this.lastMessage = `已删除 ${targets.length} 条`;
      this.clearSelection();
      await this.load();
      return targets.length;
    } catch (raw) {
      this.lastMessage = `删除失败：${TxtTocRuleViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  /** serialNumber 是本表上游的排序字段（不是章节序号），按可见顺序写回 */
  async moveVisible(from: number, to: number): Promise<boolean> {
    if (from < 0 || to < 0 || from >= this.rows.length || to >= this.rows.length) {
      return false;
    }
    const keys: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      keys.push(`${this.rows[i].id}`);
    }
    const next: string[] = moveKey(keys, from, to);
    const ordered: TxtTocRule[] = [];
    for (let i = 0; i < next.length; i++) {
      const idx: number = rankOf(keys, next[i]);
      if (idx >= 0) {
        const clone: TxtTocRule = this.rows[idx].clone();
        clone.serialNumber = i + 1;
        ordered.push(clone);
      }
    }
    try {
      await this.requireDao().update(...ordered);
      await this.load();
      this.lastMessage = '顺序已保存';
      return true;
    } catch (raw) {
      this.lastMessage = `排序失败：${TxtTocRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  blank(): TxtTocRule {
    const t: TxtTocRule = new TxtTocRule();
    let maxSerial: number = 0;
    for (let i = 0; i < this.rules.length; i++) {
      if (this.rules[i].serialNumber > maxSerial) {
        maxSerial = this.rules[i].serialNumber;
      }
    }
    t.serialNumber = maxSerial + 1;
    t.enable = true;
    return t;
  }
}

// ═══════════════════════════ 标签规则（高亮标签） ═══════════════════════════

@Observed
export class HighlightTagRuleViewModel {
  private dao: HighlightTagRuleDao | null = null;

  rules: HighlightTagRule[] = [];
  rows: HighlightTagRule[] = [];

  keyword: string = '';

  isLoading: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';

  totalCount: number = 0;
  enabledCount: number = 0;
  isEmpty: boolean = false;
  emptyText: string = TAG_RULE_EMPTY_TEXT;

  constructor(dao: HighlightTagRuleDao | null) {
    this.dao = dao;
  }

  static async create(): Promise<HighlightTagRuleViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new HighlightTagRuleViewModel(new HighlightTagRuleDao(store));
  }

  private requireDao(): HighlightTagRuleDao {
    if (this.dao === null) {
      throw new Error('TAG_RULE_NO_DAO: 未注入 HighlightTagRuleDao');
    }
    return this.dao;
  }

  static reasonOf(raw: Object): string {
    return raw instanceof Error ? raw.message : String(raw);
  }

  async load(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      this.rules = await this.requireDao().all();
      this.loadedOnce = true;
      this.rebuildVisible();
    } catch (raw) {
      this.loadError = HighlightTagRuleViewModel.reasonOf(raw);
      this.rules = [];
      this.rows = [];
      this.totalCount = 0;
      this.enabledCount = 0;
      this.isEmpty = true;
    } finally {
      this.isLoading = false;
    }
  }

  setKeyword(kw: string): void {
    this.keyword = kw;
    this.rebuildVisible();
  }

  rebuildVisible(): void {
    const kw: string = this.keyword.trim().toLowerCase();
    const kept: HighlightTagRule[] = [];
    let enabled: number = 0;
    for (let i = 0; i < this.rules.length; i++) {
      const r: HighlightTagRule = this.rules[i];
      if (r.enabled) {
        enabled++;
      }
      if (kw.length === 0 || r.title.toLowerCase().includes(kw)
        || r.pattern.toLowerCase().includes(kw)) {
        kept.push(r);
      }
    }
    this.rows = kept;
    this.totalCount = this.rules.length;
    this.enabledCount = enabled;
    this.isEmpty = kept.length === 0;
  }

  async save(rule: HighlightTagRule, isNew: boolean): Promise<boolean> {
    if (rule.title.trim().length === 0) {
      this.lastMessage = '标签名不能为空';
      return false;
    }
    if (rule.pattern.trim().length === 0) {
      this.lastMessage = '匹配规则不能为空';
      return false;
    }
    try {
      const dao: HighlightTagRuleDao = this.requireDao();
      if (isNew) {
        await dao.insert(rule);
        this.lastMessage = '已新建标签规则';
      } else {
        await dao.update(rule);
        this.lastMessage = '已保存修改';
      }
      await this.load();
      return true;
    } catch (raw) {
      this.lastMessage = `保存失败：${HighlightTagRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  async toggle(rule: HighlightTagRule): Promise<boolean> {
    try {
      const next: boolean = !rule.enabled;
      await this.requireDao().setEnabled(rule.id, next);
      await this.load();
      this.lastMessage = next ? '已启用' : '已禁用';
      return true;
    } catch (raw) {
      this.lastMessage = `操作失败：${HighlightTagRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  async deleteRule(rule: HighlightTagRule): Promise<boolean> {
    try {
      await this.requireDao().deleteById(rule.id);
      await this.load();
      this.lastMessage = '已删除';
      return true;
    } catch (raw) {
      this.lastMessage = `删除失败：${HighlightTagRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /* ── 多选 / 批量 / 重排（P2-10） ── */
  selectedKeys: string[] = [];
  isMultiSelect: boolean = false;

  selectedCount(): number {
    return this.selectedKeys.length;
  }

  isSelected(rule: HighlightTagRule): boolean {
    return this.selectedKeys.indexOf(`${rule.id}`) >= 0;
  }

  toggleMultiSelect(): void {
    this.isMultiSelect = !this.isMultiSelect;
    this.selectedKeys = clearKeys();
  }

  toggleSelected(rule: HighlightTagRule): void {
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

  private selectedRules(): HighlightTagRule[] {
    const out: HighlightTagRule[] = [];
    for (let i = 0; i < this.rules.length; i++) {
      if (this.selectedKeys.indexOf(`${this.rules[i].id}`) >= 0) {
        out.push(this.rules[i]);
      }
    }
    return out;
  }

  async batchSetEnabled(enabled: boolean): Promise<number> {
    const targets: HighlightTagRule[] = this.selectedRules();
    if (targets.length === 0) {
      this.lastMessage = '请先勾选规则';
      return 0;
    }
    try {
      for (let i = 0; i < targets.length; i++) {
        await this.requireDao().setEnabled(targets[i].id, enabled);
      }
      this.lastMessage = `已${enabled ? '启用' : '禁用'} ${targets.length} 条`;
      this.clearSelection();
      await this.load();
      return targets.length;
    } catch (raw) {
      this.lastMessage = `批量操作失败：${HighlightTagRuleViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  async batchDelete(): Promise<number> {
    const targets: HighlightTagRule[] = this.selectedRules();
    if (targets.length === 0) {
      this.lastMessage = '请先勾选规则';
      return 0;
    }
    try {
      await this.requireDao().delete(...targets);
      this.lastMessage = `已删除 ${targets.length} 条`;
      this.clearSelection();
      await this.load();
      return targets.length;
    } catch (raw) {
      this.lastMessage = `删除失败：${HighlightTagRuleViewModel.reasonOf(raw)}`;
      return 0;
    }
  }

  async moveVisible(from: number, to: number): Promise<boolean> {
    if (from < 0 || to < 0 || from >= this.rows.length || to >= this.rows.length) {
      return false;
    }
    const keys: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      keys.push(`${this.rows[i].id}`);
    }
    const next: string[] = moveKey(keys, from, to);
    const ordered: HighlightTagRule[] = [];
    for (let i = 0; i < next.length; i++) {
      const idx: number = rankOf(keys, next[i]);
      if (idx >= 0) {
        const clone: HighlightTagRule = new HighlightTagRule();
        clone.id = this.rows[idx].id;
        clone.title = this.rows[idx].title;
        clone.pattern = this.rows[idx].pattern;
        clone.enabled = this.rows[idx].enabled;
        clone.order = i + 1;
        ordered.push(clone);
      }
    }
    try {
      await this.requireDao().update(...ordered);
      await this.load();
      this.lastMessage = '顺序已保存';
      return true;
    } catch (raw) {
      this.lastMessage = `排序失败：${HighlightTagRuleViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  blank(): HighlightTagRule {
    const r: HighlightTagRule = new HighlightTagRule();
    let maxOrder: number = 0;
    for (let i = 0; i < this.rules.length; i++) {
      if (this.rules[i].order > maxOrder) {
        maxOrder = this.rules[i].order;
      }
    }
    r.order = maxOrder + 1;
    r.enabled = true;
    return r;
  }
}
