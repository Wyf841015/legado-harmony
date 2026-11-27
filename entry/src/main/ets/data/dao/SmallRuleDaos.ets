/**
 * 两个「小规则表」的 DAO：字典规则（dictRules）与 TXT 目录规则（txtTocRules）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   · data/dao/DictRuleDao.kt      → DictRuleDao
 *   · data/dao/TxtTocRuleDao.kt    → TxtTocRuleDao
 *   对应路由 MainRouteDictRule（我的 → 规则 → 字典规则）
 *            MainRouteTxtTocRule（我的 → 规则 → TXT 目录规则）
 *
 * 为什么两个 DAO 放同一文件：两者都是「小型规则表 + 完全相同的 CRUD 形状」，
 * 各写一个 200 行文件只会制造重复；表结构、表名、实体仍各自独立，行为互不影响。
 *
 * 表 DDL 早已存在于 data/db/Schema.ets（SQL_CREATE_DICT_RULE / SQL_CREATE_TXT_TOC_RULE），
 * 此前只是没有 DAO 也没有 UI —— 属于「已建表未接线」。
 *
 * 约定与其它 DAO 一致：只发 SQL，不持有事务；store 由构造参数注入。
 */
import { relationalStore } from '@kit.ArkData';
import { DictRule } from '../../core/DictRule';
import { TxtTocRule } from '../../core/TxtTocRule';
import { HighlightTagRule } from '../../core/HighlightTagRule';
import { TABLE_DICT_RULE, TABLE_TXT_TOC_RULE, TABLE_HIGHLIGHT_TAG_RULE } from '../db/Schema';

// ─────────────────────────── 通用工具 ───────────────────────────

function buildColumnIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const index = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    index.set(names[i], i);
  }
  return index;
}

function readStr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): string {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return '';
  }
  return rs.getString(i);
}

function readNumOr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string, def: number): number {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return def;
  }
  return rs.getLong(i);
}

function readBoolOr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string, def: boolean): boolean {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return def;
  }
  return rs.getLong(i) !== 0;
}

function boolValue(v: boolean): number {
  return v ? 1 : 0;
}

// ─────────────────────────── 字典规则 ───────────────────────────

/** dictRules 全列（顺序即绑定顺序，第 0 项是主键 name） */
const DICT_COLUMNS: string[] = ['name', 'urlRule', 'showRule', 'enabled', 'sortNumber'];

const DICT_INSERT_SQL: string =
  `insert or replace into ${TABLE_DICT_RULE}(${DICT_COLUMNS.join(', ')}) values(?, ?, ?, ?, ?)`;

const DICT_UPDATE_SQL: string =
  `update ${TABLE_DICT_RULE} set urlRule = ?, showRule = ?, enabled = ?, sortNumber = ? where name = ?`;

/**
 * 字典规则 DAO。
 * 语义：urlRule 抓取词条页，showRule 从页面提取释义展示；enabled=false 时不参与查询。
 */
export class DictRuleDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private async selectList(sql: string, args: Array<relationalStore.ValueType>): Promise<DictRule[]> {
    const rs = await this.store.querySql(sql, args);
    const out: DictRule[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.read(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  private read(rs: relationalStore.ResultSet, idx: Map<string, number>): DictRule {
    const d = new DictRule();
    d.name = readStr(rs, idx, 'name');
    d.urlRule = readStr(rs, idx, 'urlRule');
    d.showRule = readStr(rs, idx, 'showRule');
    d.enabled = readBoolOr(rs, idx, 'enabled', true);
    d.sortNumber = readNumOr(rs, idx, 'sortNumber', 0);
    return d;
  }

  private toValues(d: DictRule): Array<relationalStore.ValueType> {
    return [d.name, d.urlRule, d.showRule, boolValue(d.enabled), d.sortNumber];
  }

  /** 全部（按 sortNumber 升序 → 名称） */
  async all(): Promise<DictRule[]> {
    return await this.selectList(
      `select * from ${TABLE_DICT_RULE} order by sortNumber asc, name asc`, []);
  }

  /** 只取启用的（查词时按顺序尝试） */
  async enabled(): Promise<DictRule[]> {
    return await this.selectList(
      `select * from ${TABLE_DICT_RULE} where enabled = 1 order by sortNumber asc, name asc`, []);
  }

  async getByName(name: string): Promise<DictRule[]> {
    return await this.selectList(`select * from ${TABLE_DICT_RULE} where name = ?`, [name]);
  }

  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(*) from ${TABLE_DICT_RULE}`, []);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async insert(...rules: DictRule[]): Promise<void> {
    for (let i = 0; i < rules.length; i++) {
      await this.store.executeSql(DICT_INSERT_SQL, this.toValues(rules[i]));
    }
  }

  async update(...rules: DictRule[]): Promise<void> {
    for (let i = 0; i < rules.length; i++) {
      const v = this.toValues(rules[i]);
      const args: Array<relationalStore.ValueType> = [v[1], v[2], v[3], v[4], v[0]];
      await this.store.executeSql(DICT_UPDATE_SQL, args);
    }
  }

  async deleteByName(name: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_DICT_RULE} where name = ?`, [name]);
  }

  async delete(...rules: DictRule[]): Promise<void> {
    for (let i = 0; i < rules.length; i++) {
      await this.deleteByName(rules[i].name);
    }
  }

  async setEnabled(name: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_DICT_RULE} set enabled = ? where name = ?`, [boolValue(enabled), name]);
  }
}

// ─────────────────────────── TXT 目录规则 ───────────────────────────

/** txtTocRules 全列（第 0 项是主键 id） */
const TOC_COLUMNS: string[] = [
  'id', 'name', 'chapterRule', 'volumeRule', 'example', 'serialNumber', 'enable'
];

const TOC_INSERT_SQL: string =
  `insert or replace into ${TABLE_TXT_TOC_RULE}(${TOC_COLUMNS.join(', ')}) values(?, ?, ?, ?, ?, ?, ?)`;

const TOC_UPDATE_SQL: string =
  `update ${TABLE_TXT_TOC_RULE} set name = ?, chapterRule = ?, volumeRule = ?, example = ?, ` +
  `serialNumber = ?, enable = ? where id = ?`;

/**
 * TXT 目录规则 DAO。
 * 语义：导入 TXT 时按 chapterRule / volumeRule 切分章节与卷；id = 0 约定交给数据库自增。
 */
export class TxtTocRuleDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private async selectList(sql: string, args: Array<relationalStore.ValueType>): Promise<TxtTocRule[]> {
    const rs = await this.store.querySql(sql, args);
    const out: TxtTocRule[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.read(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  private read(rs: relationalStore.ResultSet, idx: Map<string, number>): TxtTocRule {
    const t = new TxtTocRule();
    t.id = readNumOr(rs, idx, 'id', 0);
    t.name = readStr(rs, idx, 'name');
    t.chapterRule = readStr(rs, idx, 'chapterRule');
    t.volumeRule = readStr(rs, idx, 'volumeRule');
    t.example = readStr(rs, idx, 'example');
    t.serialNumber = readNumOr(rs, idx, 'serialNumber', 0);
    t.enable = readBoolOr(rs, idx, 'enable', true);
    return t;
  }

  private toValues(t: TxtTocRule): Array<relationalStore.ValueType> {
    return [t.id, t.name, t.chapterRule, t.volumeRule, t.example, t.serialNumber, boolValue(t.enable)];
  }

  /** 全部（按 serialNumber 升序 → 名称） */
  async all(): Promise<TxtTocRule[]> {
    return await this.selectList(
      `select * from ${TABLE_TXT_TOC_RULE} order by serialNumber asc, name asc`, []);
  }

  /** 只取启用的（导入 TXT 时按顺序尝试匹配） */
  async enabled(): Promise<TxtTocRule[]> {
    return await this.selectList(
      `select * from ${TABLE_TXT_TOC_RULE} where enable = 1 order by serialNumber asc, name asc`, []);
  }

  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(*) from ${TABLE_TXT_TOC_RULE}`, []);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  /** id 为 0 时由 SQLite 自增 */
  async insert(...rules: TxtTocRule[]): Promise<void> {
    for (let i = 0; i < rules.length; i++) {
      const t = rules[i];
      if (t.id === 0) {
        await this.store.executeSql(
          `insert into ${TABLE_TXT_TOC_RULE}(name, chapterRule, volumeRule, example, serialNumber, enable) ` +
          `values(?, ?, ?, ?, ?, ?)`,
          [t.name, t.chapterRule, t.volumeRule, t.example, t.serialNumber, boolValue(t.enable)]);
      } else {
        await this.store.executeSql(TOC_INSERT_SQL, this.toValues(t));
      }
    }
  }

  async update(...rules: TxtTocRule[]): Promise<void> {
    for (let i = 0; i < rules.length; i++) {
      const t = rules[i];
      const args: Array<relationalStore.ValueType> = [
        t.name, t.chapterRule, t.volumeRule, t.example, t.serialNumber, boolValue(t.enable), t.id
      ];
      await this.store.executeSql(TOC_UPDATE_SQL, args);
    }
  }

  async deleteById(id: number): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_TXT_TOC_RULE} where id = ?`, [id]);
  }

  async delete(...rules: TxtTocRule[]): Promise<void> {
    for (let i = 0; i < rules.length; i++) {
      await this.deleteById(rules[i].id);
    }
  }

  async setEnabled(id: number, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_TXT_TOC_RULE} set enable = ? where id = ?`, [boolValue(enabled), id]);
  }
}

// ─────────────────────────── 标签规则（高亮标签） ───────────────────────────

/** highlightTagRules 全列（第 0 项是主键 id） */
const TAG_COLUMNS: string[] = ['id', 'title', 'pattern', 'enabled', 'order'];

const TAG_INSERT_SQL: string =
  `insert or replace into ${TABLE_HIGHLIGHT_TAG_RULE}(${TAG_COLUMNS.join(', ')}) values(?, ?, ?, ?, ?)`;

const TAG_UPDATE_SQL: string =
  `update ${TABLE_HIGHLIGHT_TAG_RULE} set title = ?, pattern = ?, enabled = ?, ` +
  `\`order\` = ? where id = ?`;

/**
 * 标签规则 DAO（上游 HighlightTagRuleDao.kt，路由 MainRouteHighlightTagRule）。
 * 语义：阅读时用 pattern（正则）匹配正文，命中片段按规则着色/高亮。
 * 注意 `order` 是 SQL 保留字，SQL 里必须带反引号。
 */
export class HighlightTagRuleDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private async selectList(sql: string, args: Array<relationalStore.ValueType>): Promise<HighlightTagRule[]> {
    const rs = await this.store.querySql(sql, args);
    const out: HighlightTagRule[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.read(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  private read(rs: relationalStore.ResultSet, idx: Map<string, number>): HighlightTagRule {
    const r = new HighlightTagRule();
    r.id = readNumOr(rs, idx, 'id', 0);
    r.title = readStr(rs, idx, 'title');
    r.pattern = readStr(rs, idx, 'pattern');
    r.enabled = readBoolOr(rs, idx, 'enabled', true);
    r.order = readNumOr(rs, idx, 'order', 0);
    return r;
  }

  private toValues(r: HighlightTagRule): Array<relationalStore.ValueType> {
    return [r.id, r.title, r.pattern, boolValue(r.enabled), r.order];
  }

  async all(): Promise<HighlightTagRule[]> {
    return await this.selectList(
      `select * from ${TABLE_HIGHLIGHT_TAG_RULE} order by \`order\` asc, title asc`, []);
  }

  async enabled(): Promise<HighlightTagRule[]> {
    return await this.selectList(
      `select * from ${TABLE_HIGHLIGHT_TAG_RULE} where enabled = 1 order by \`order\` asc, title asc`, []);
  }

  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(*) from ${TABLE_HIGHLIGHT_TAG_RULE}`, []);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async insert(...rules: HighlightTagRule[]): Promise<void> {
    for (let i = 0; i < rules.length; i++) {
      const r = rules[i];
      const id: number = r.id !== 0 ? r.id : Date.now() + i;
      const args: Array<relationalStore.ValueType> = [
        id, r.title, r.pattern, boolValue(r.enabled), r.order
      ];
      await this.store.executeSql(TAG_INSERT_SQL, args);
    }
  }

  async update(...rules: HighlightTagRule[]): Promise<void> {
    for (let i = 0; i < rules.length; i++) {
      const r = rules[i];
      const args: Array<relationalStore.ValueType> = [
        r.title, r.pattern, boolValue(r.enabled), r.order, r.id
      ];
      await this.store.executeSql(TAG_UPDATE_SQL, args);
    }
  }

  async deleteById(id: number): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_HIGHLIGHT_TAG_RULE} where id = ?`, [id]);
  }

  async delete(...rules: HighlightTagRule[]): Promise<void> {
    for (let i = 0; i < rules.length; i++) {
      await this.deleteById(rules[i].id);
    }
  }

  async setEnabled(id: number, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_HIGHLIGHT_TAG_RULE} set enabled = ? where id = ?`, [boolValue(enabled), id]);
  }
}
