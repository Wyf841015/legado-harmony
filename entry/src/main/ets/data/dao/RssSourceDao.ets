/**
 * RSS 订阅源 DAO。
 *
 * 迁移来源：legado app/src/main/java/io/legado/app/data/dao/RssSourceDao.kt
 *   · @Query("select * from rssSources")                    → allSources()
 *   · @Query("select * from rssSources where sourceUrl = :url") → getByUrl()
 *   · @Insert(onConflict = REPLACE)                          → insert()
 *   · @Update                                                → update()
 *   · @Delete                                                → delete()
 *   · 分组去重 `select distinct sourceGroup ...`              → groupNames()
 *
 * 表结构见 data/db/Schema.ets `SQL_CREATE_RSS_SOURCE`（45 列，主键 sourceUrl）。
 * 列顺序与本文件 `RSS_SOURCE_COLUMNS` 完全一致 —— 它同时决定 insert/update 的 `?` 绑定顺序。
 *
 * 设计取舍（与 BookSourceDao 一致）：DAO 只发 SQL，不持有事务与连接生命周期；
 * `store` 由构造参数注入，方便测试替换并避免反向依赖 DbProvider。
 */
import { relationalStore } from '@kit.ArkData';
import { RssSource } from '../../core/RssSource';
import { TABLE_RSS_SOURCE } from '../db/Schema';
import { DataChangeBus, DataChangeDomain } from '../../core/DataChangeBus';

/**
 * rssSources 全列，**顺序即绑定参数顺序**（toValues 必须逐项对齐）。
 * 第 0 项必须是主键 sourceUrl（update 语句靠它做 WHERE 定位）。
 */
const RSS_SOURCE_COLUMNS: string[] = [
  'sourceUrl', 'sourceName', 'sourceIcon', 'sourceGroup', 'sourceComment', 'enabled',
  'variableComment', 'jsLib', 'enabledCookieJar', 'concurrentRate', 'header',
  'loginUrl', 'loginUi', 'loginCheckJs', 'coverDecodeJs', 'sortUrl', 'singleUrl',
  'articleStyle', 'ruleArticles', 'ruleNextPage', 'ruleTitle', 'rulePubDate',
  'ruleDescription', 'ruleImage', 'ruleLink', 'ruleContent', 'contentWhitelist',
  'contentBlacklist', 'shouldOverrideUrlLoading', 'style', 'enableJs', 'loadWithBaseUrl',
  'injectJs', 'preloadJs', 'startHtml', 'startStyle', 'startJs', 'showWebLog',
  'lastUpdateTime', 'customOrder', 'type', 'preload', 'cacheFirst', 'searchUrl',
  'redirectPolicy'
];

/** 生成 n 个 `?` 占位符 */
function repeatMarks(n: number): string {
  const parts: string[] = [];
  for (let i = 0; i < n; i++) {
    parts.push('?');
  }
  return parts.join(', ');
}

/** `col = ?` 赋值子句（跳过下标 skip 的列，通常是主键） */
function buildAssignments(columns: string[], skip: number): string {
  const parts: string[] = [];
  for (let i = 0; i < columns.length; i++) {
    if (i !== skip) {
      parts.push(`${columns[i]} = ?`);
    }
  }
  return parts.join(', ');
}

/** 等价的 Room `@Insert(onConflict = REPLACE)` */
const RSS_SOURCE_INSERT_SQL: string =
  `insert or replace into ${TABLE_RSS_SOURCE}(${RSS_SOURCE_COLUMNS.join(', ')}) ` +
  `values(${repeatMarks(RSS_SOURCE_COLUMNS.length)})`;

/** 等价的 Room `@Update`：按主键整行覆盖 */
const RSS_SOURCE_UPDATE_SQL: string =
  `update ${TABLE_RSS_SOURCE} set ${buildAssignments(RSS_SOURCE_COLUMNS, 0)} where sourceUrl = ?`;

// ─────────────────────────── ResultSet 读取工具 ───────────────────────────

/** 列名 → 列下标；用列名读，避免 select * 与实体字段顺序强耦合 */
function buildColumnIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const index = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    index.set(names[i], i);
  }
  return index;
}

/** 读文本列：列不存在或为 NULL 一律返回 ''（Kotlin String? ≡ ''） */
function readStr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): string {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return '';
  }
  return rs.getString(i);
}

/** 读数值列：列不存在或为 NULL 返回 def */
function readNumOr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string, def: number): number {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return def;
  }
  return rs.getLong(i);
}

/** 读布尔列（Room 存 INTEGER 0/1）：列不存在或为 NULL 返回 def */
function readBoolOr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string, def: boolean): boolean {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return def;
  }
  return rs.getLong(i) !== 0;
}

/** 布尔 → 绑定值（Room 的 INTEGER 0/1 语义） */
function boolValue(v: boolean): number {
  return v ? 1 : 0;
}

// ─────────────────────────── DAO ───────────────────────────

export class RssSourceDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  // ── 私有查询骨架 ──

  private async selectList<T>(sql: string, args: Array<relationalStore.ValueType>,
    mapper: (rs: relationalStore.ResultSet, idx: Map<string, number>) => T): Promise<T[]> {
    const rs = await this.store.querySql(sql, args);
    const out: T[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(mapper(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  private async selectOne<T>(sql: string, args: Array<relationalStore.ValueType>,
    mapper: (rs: relationalStore.ResultSet, idx: Map<string, number>) => T): Promise<T | null> {
    const rs = await this.store.querySql(sql, args);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return mapper(rs, buildColumnIndex(rs));
    } finally {
      rs.close();
    }
  }

  private async scalarNum(sql: string, args: Array<relationalStore.ValueType>): Promise<number> {
    const rs = await this.store.querySql(sql, args);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  private async scalarList(sql: string, args: Array<relationalStore.ValueType>): Promise<string[]> {
    const rs = await this.store.querySql(sql, args);
    const out: string[] = [];
    try {
      while (rs.goToNextRow()) {
        if (!rs.isColumnNull(0)) {
          out.push(rs.getString(0));
        }
      }
    } finally {
      rs.close();
    }
    return out;
  }

  private async exec(sql: string, args: Array<relationalStore.ValueType>): Promise<void> {
    await this.store.executeSql(sql, args);
  }

  // ── 行 → 实体 ──

  private readRssSource(rs: relationalStore.ResultSet, idx: Map<string, number>): RssSource {
    const s = new RssSource();
    s.sourceUrl = readStr(rs, idx, 'sourceUrl');
    s.sourceName = readStr(rs, idx, 'sourceName');
    s.sourceIcon = readStr(rs, idx, 'sourceIcon');
    s.sourceGroup = readStr(rs, idx, 'sourceGroup');
    s.sourceComment = readStr(rs, idx, 'sourceComment');
    // Kotlin enabled 非空默认 true
    s.enabled = readBoolOr(rs, idx, 'enabled', true);
    s.variableComment = readStr(rs, idx, 'variableComment');
    s.jsLib = readStr(rs, idx, 'jsLib');
    // Kotlin Boolean? 默认 true；NULL 按 true 处理（与 legado 行为一致）
    s.enabledCookieJar = readBoolOr(rs, idx, 'enabledCookieJar', true);
    s.concurrentRate = readStr(rs, idx, 'concurrentRate');
    s.header = readStr(rs, idx, 'header');
    s.loginUrl = readStr(rs, idx, 'loginUrl');
    s.loginUi = readStr(rs, idx, 'loginUi');
    s.loginCheckJs = readStr(rs, idx, 'loginCheckJs');
    s.coverDecodeJs = readStr(rs, idx, 'coverDecodeJs');
    s.sortUrl = readStr(rs, idx, 'sortUrl');
    s.singleUrl = readBoolOr(rs, idx, 'singleUrl', false);
    s.articleStyle = readNumOr(rs, idx, 'articleStyle', 0);
    s.ruleArticles = readStr(rs, idx, 'ruleArticles');
    s.ruleNextPage = readStr(rs, idx, 'ruleNextPage');
    s.ruleTitle = readStr(rs, idx, 'ruleTitle');
    s.rulePubDate = readStr(rs, idx, 'rulePubDate');
    s.ruleDescription = readStr(rs, idx, 'ruleDescription');
    s.ruleImage = readStr(rs, idx, 'ruleImage');
    s.ruleLink = readStr(rs, idx, 'ruleLink');
    s.ruleContent = readStr(rs, idx, 'ruleContent');
    s.contentWhitelist = readStr(rs, idx, 'contentWhitelist');
    s.contentBlacklist = readStr(rs, idx, 'contentBlacklist');
    s.shouldOverrideUrlLoading = readStr(rs, idx, 'shouldOverrideUrlLoading');
    s.style = readStr(rs, idx, 'style');
    s.enableJs = readBoolOr(rs, idx, 'enableJs', true);
    s.loadWithBaseUrl = readBoolOr(rs, idx, 'loadWithBaseUrl', true);
    s.injectJs = readStr(rs, idx, 'injectJs');
    s.preloadJs = readStr(rs, idx, 'preloadJs');
    s.startHtml = readStr(rs, idx, 'startHtml');
    s.startStyle = readStr(rs, idx, 'startStyle');
    s.startJs = readStr(rs, idx, 'startJs');
    s.showWebLog = readBoolOr(rs, idx, 'showWebLog', false);
    s.lastUpdateTime = readNumOr(rs, idx, 'lastUpdateTime', 0);
    s.customOrder = readNumOr(rs, idx, 'customOrder', 0);
    s.type = readNumOr(rs, idx, 'type', 0);
    s.preload = readBoolOr(rs, idx, 'preload', false);
    s.cacheFirst = readBoolOr(rs, idx, 'cacheFirst', false);
    s.searchUrl = readStr(rs, idx, 'searchUrl');
    s.redirectPolicy = readStr(rs, idx, 'redirectPolicy');
    return s;
  }

  // ── 实体 → 绑定值（顺序必须与 RSS_SOURCE_COLUMNS 一致）──

  private toValues(s: RssSource): Array<relationalStore.ValueType> {
    return [
      s.sourceUrl, s.sourceName, s.sourceIcon, s.sourceGroup, s.sourceComment, boolValue(s.enabled),
      s.variableComment, s.jsLib, boolValue(s.enabledCookieJar), s.concurrentRate, s.header,
      s.loginUrl, s.loginUi, s.loginCheckJs, s.coverDecodeJs, s.sortUrl, boolValue(s.singleUrl),
      s.articleStyle, s.ruleArticles, s.ruleNextPage, s.ruleTitle, s.rulePubDate,
      s.ruleDescription, s.ruleImage, s.ruleLink, s.ruleContent, s.contentWhitelist,
      s.contentBlacklist, s.shouldOverrideUrlLoading, s.style, boolValue(s.enableJs),
      boolValue(s.loadWithBaseUrl), s.injectJs, s.preloadJs, s.startHtml, s.startStyle, s.startJs,
      boolValue(s.showWebLog), s.lastUpdateTime, s.customOrder, s.type, boolValue(s.preload),
      boolValue(s.cacheFirst), s.searchUrl, s.redirectPolicy
    ];
  }

  // ── 读 ──

  /** 全部订阅源，置顶（customOrder 大在前）→ 名称（对齐上游列表排序） */
  async allSources(): Promise<RssSource[]> {
    return await this.selectList(
      `select * from ${TABLE_RSS_SOURCE} order by customOrder desc, sourceName asc`,
      [], (rs, idx) => this.readRssSource(rs, idx));
  }

  /** 按分组取（sourceGroup 逗号/分号分隔，用 LIKE 匹配成员） */
  async sourcesByGroup(group: string): Promise<RssSource[]> {
    if (group.length === 0) {
      return await this.allSources();
    }
    return await this.selectList(
      `select * from ${TABLE_RSS_SOURCE} where sourceGroup like ? ` +
      `order by customOrder desc, sourceName asc`,
      [`%${group}%`], (rs, idx) => this.readRssSource(rs, idx));
  }

  /** 只取启用的订阅源 */
  async enabledSources(): Promise<RssSource[]> {
    return await this.selectList(
      `select * from ${TABLE_RSS_SOURCE} where enabled = 1 ` +
      `order by customOrder desc, sourceName asc`,
      [], (rs, idx) => this.readRssSource(rs, idx));
  }

  /** 按名称模糊搜索（订阅页搜索框用） */
  async searchByName(keyword: string): Promise<RssSource[]> {
    if (keyword.length === 0) {
      return await this.allSources();
    }
    return await this.selectList(
      `select * from ${TABLE_RSS_SOURCE} where sourceName like ? or sourceUrl like ? ` +
      `order by customOrder desc, sourceName asc`,
      [`%${keyword}%`, `%${keyword}%`], (rs, idx) => this.readRssSource(rs, idx));
  }

  /** 按 url 取单条 */
  async getByUrl(url: string): Promise<RssSource | null> {
    return await this.selectOne(
      `select * from ${TABLE_RSS_SOURCE} where sourceUrl = ?`,
      [url], (rs, idx) => this.readRssSource(rs, idx));
  }

  /** 订阅源总数 */
  async allCount(): Promise<number> {
    return await this.scalarNum(`select count(*) from ${TABLE_RSS_SOURCE}`, []);
  }

  /** 是否存在该订阅源 */
  async has(url: string): Promise<boolean> {
    const n = await this.scalarNum(
      `select exists(select 1 from ${TABLE_RSS_SOURCE} where sourceUrl = ?)`, [url]);
    return n !== 0;
  }

  /** 分组名去重清单（'' 与 NULL 剔除） */
  async groupNames(): Promise<string[]> {
    return await this.scalarList(
      `select distinct sourceGroup from ${TABLE_RSS_SOURCE} ` +
      `where sourceGroup is not null and sourceGroup != '' order by sourceGroup asc`, []);
  }

  // ── 写 ──

  /** 批量插入/覆盖（主键 sourceUrl 冲突即整行替换，对齐 @Insert(REPLACE)） */
  async insert(...sources: RssSource[]): Promise<void> {
    for (let i = 0; i < sources.length; i++) {
      await this.exec(RSS_SOURCE_INSERT_SQL, this.toValues(sources[i]));
    }
  }

  /** 批量整行更新（按主键定位，对齐 Room @Update） */
  async update(...sources: RssSource[]): Promise<void> {
    for (let i = 0; i < sources.length; i++) {
      const values = this.toValues(sources[i]);
      const args: Array<relationalStore.ValueType> = values.slice(1);
      args.push(values[0]);
      await this.exec(RSS_SOURCE_UPDATE_SQL, args);
    }
  }

  /** 批量删除（按主键，对齐 Room @Delete） */
  async delete(...sources: RssSource[]): Promise<void> {
    for (let i = 0; i < sources.length; i++) {
      await this.deleteByUrl(sources[i].sourceUrl);
    }
  }

  /** 按 url 删除单条 */
  async deleteByUrl(url: string): Promise<void> {
    await this.exec(`delete from ${TABLE_RSS_SOURCE} where sourceUrl = ?`, [url]);
  }

  /** 设置启用/禁用（订阅页「禁用源」菜单、管理页开关/批量、编辑页保存） */
  async setEnabled(url: string, enabled: boolean): Promise<void> {
    await this.exec(
      `update ${TABLE_RSS_SOURCE} set enabled = ? where sourceUrl = ?`,
      [boolValue(enabled), url]);
    // 写库成功后广播：订阅页只显示启用源，开关一变必须立即重查，
    // 不能等返回主框架再靠 tabRevisible 兜底（订阅页 @Component 无有效 onPageShow）。
    DataChangeBus.bump(DataChangeDomain.RSS);
  }

  /** 设置置顶顺序（订阅页「置顶」菜单；升序序号的相反数使置顶项排前） */
  async setCustomOrder(url: string, order: number): Promise<void> {
    await this.exec(
      `update ${TABLE_RSS_SOURCE} set customOrder = ? where sourceUrl = ?`,
      [order, url]);
  }
}
