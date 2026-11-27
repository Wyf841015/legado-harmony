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
import { DictRuleDao, TxtTocRuleDao } from '../data/dao/SmallRuleDaos';
import { DictRule } from '../core/DictRule';
import { TxtTocRule } from '../core/TxtTocRule';

/** 字典规则空态 */
export const DICT_EMPTY_TEXT: string = '还没有字典规则\n字典规则用于在阅读时查词/查百科';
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

  async save(rule: DictRule, isNew: boolean): Promise<boolean> {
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
      if (isNew) {
        await dao.insert(rule);
        this.lastMessage = '已新建字典规则';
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
