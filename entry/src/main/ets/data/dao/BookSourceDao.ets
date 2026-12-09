/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/dao/BookSourceDao.kt（14821 B）
 * 差异：
 *   · Room @Dao 注解 + 自动生成实现 → 显式 SQL 字符串，RdbStore 由构造参数注入
 *     （本层**不 import** data/db/DbProvider，避免与建库模块互相阻塞）
 *   · Room 的 `Flow<List<T>>` → `Promise<T[]>`（配合 UI 侧 @State 刷新，不做观察者注册）
 *   · Room 的 `vararg` → ArkTS 剩余参数；Kotlin 里的同名重载（如 delete(key) / delete(list)）
 *     拆成不同方法名（deleteByUrl / deleteParts），ArkTS 禁止函数重载声明
 *   · Room `@get:Query` 属性 → 无参方法（all() / minOrder() / …）
 *   · `Long?` 聚合（SUM 无行时为 null）→ number，null 折叠为 0
 *   · Room `@DatabaseView book_sources_part` 是视图不是表：本文件导出
 *     BOOK_SOURCE_PART_VIEW_DDL，由建库侧执行一次（本层只查询，不建视图）
 *   · BookSourcePart 实体在 core/ 里尚未落地（待补 core/BookSourcePart.ets），
 *     先用本文件的 BookSourcePartRow 承载视图投影结果，字段与 Kotlin 一一对应
 *   · 布尔列沿用 Room 的 INTEGER 0/1 存储，读取时 `!= 0`，比较时不写 `= true`
 *   · 分组拆分沿用 core/BookSource 的 splitNotBlank + GROUP_SPLIT_REGEX（对齐 AppPattern.splitGroupRegex），
 *     分组排序沿用 utils/StringUtils.cnCompare
 */
import { relationalStore } from '@kit.ArkData';
import { BookSource, GROUP_SPLIT_REGEX, splitNotBlank, DEFAULT_RESPOND_TIME } from '../../core/BookSource';
import { StringUtils } from '../../utils/StringUtils';

/** 主表名，与 legado Room @Entity(tableName = "book_sources") 一致 */
export const BOOK_SOURCE_TABLE: string = 'book_sources';

/** 轻量投影视图名，对应 Kotlin `@DatabaseView(viewName = "book_sources_part")` */
export const BOOK_SOURCE_PART_VIEW: string = 'book_sources_part';

/**
 * book_sources_part 视图 DDL —— 建库侧（DbProvider）执行一次即可。
 * 对应 Kotlin：
 *   select bookSourceUrl, bookSourceName, bookSourceGroup, customOrder, enabled, enabledExplore,
 *   (loginUrl is not null and trim(loginUrl) <> '') hasLoginUrl, lastUpdateTime, respondTime, weight,
 *   (exploreUrl is not null and trim(exploreUrl) <> '') hasExploreUrl
 *   from book_sources
 * SQLite 没有布尔类型，Room 把表达式结果落成 0/1，这里显式 CASE 保证同样取值。
 */
export const BOOK_SOURCE_PART_VIEW_DDL: string =
  `create view if not exists ${BOOK_SOURCE_PART_VIEW} as ` +
  'select bookSourceUrl, bookSourceName, bookSourceGroup, customOrder, enabled, enabledExplore, ' +
  "case when loginUrl is not null and trim(loginUrl) <> '' then 1 else 0 end as hasLoginUrl, " +
  'lastUpdateTime, respondTime, weight, ' +
  "case when exploreUrl is not null and trim(exploreUrl) <> '' then 1 else 0 end as hasExploreUrl " +
  `from ${BOOK_SOURCE_TABLE}`;

/**
 * 书源列表轻量行，对应 Kotlin `data class BookSourcePart`（book_sources_part 视图的投影）。
 *
 * **待补**：core/BookSourcePart.ets 尚未落地（本次迁移范围外），先在 DAO 内定义；
 * 落地后本类应删除并改为 import。字段名/含义与 Kotlin 逐项一致。
 */
export class BookSourcePartRow {
  /** 地址，包括 http/https（唯一键） */
  bookSourceUrl: string = '';

  /** 名称 */
  bookSourceName: string = '';

  /** 分组（逗号/分号分隔），'' 表示未分组（Kotlin 侧为 null） */
  bookSourceGroup: string = '';

  /** 手动排序编号 */
  customOrder: number = 0;

  /** 是否启用 */
  enabled: boolean = true;

  /** 启用发现 */
  enabledExplore: boolean = true;

  /** 是否有登录地址（视图计算列） */
  hasLoginUrl: boolean = false;

  /** 最后更新时间（毫秒） */
  lastUpdateTime: number = 0;

  /** 响应时间（毫秒） */
  respondTime: number = DEFAULT_RESPOND_TIME;

  /** 智能排序权重 */
  weight: number = 0;

  /** 是否有发现 url（视图计算列） */
  hasExploreUrl: boolean = false;

  /** 展示名：有分组拼成 "名称 (分组)"，对应 Kotlin getDisPlayNameGroup() */
  getDisPlayNameGroup(): string {
    if (this.bookSourceGroup.trim().length === 0) {
      return this.bookSourceName;
    }
    return `${this.bookSourceName} (${this.bookSourceGroup})`;
  }
}

// ─────────────────────────── 列定义与 SQL ───────────────────────────

/**
 * book_sources 全列，**顺序即绑定参数顺序**（toValues 必须逐项对齐）。
 * 第 0 项必须是主键 bookSourceUrl（update 语句靠它做 WHERE 定位）。
 */
const BOOK_SOURCE_COLUMNS: string[] = [
  'bookSourceUrl', 'bookSourceName', 'bookSourceGroup', 'bookSourceType', 'bookUrlPattern',
  'customOrder', 'enabled', 'enabledExplore', 'jsLib', 'enabledCookieJar', 'concurrentRate',
  'header', 'loginUrl', 'loginUi', 'loginCheckJs', 'coverDecodeJs', 'bookSourceComment',
  'variableComment', 'lastUpdateTime', 'respondTime', 'weight', 'exploreUrl', 'exploreScreen',
  'ruleExplore', 'searchUrl', 'ruleSearch', 'ruleBookInfo', 'ruleToc', 'ruleContent', 'ruleReview',
  'eventListener', 'customButton', 'homepageModules'
];

/** 生成 n 个 `?` 占位符 */
function repeatMarks(n: number): string {
  const parts: string[] = [];
  for (let i = 0; i < n; i++) {
    parts.push('?');
  }
  return parts.join(', ');
}

/** `col = ?` 赋值子句（跳过下标的列） */
function buildAssignments(columns: string[], skip: number): string {
  const parts: string[] = [];
  for (let i = 0; i < columns.length; i++) {
    if (i !== skip) {
      parts.push(`${columns[i]} = ?`);
    }
  }
  return parts.join(', ');
}

/** `insert or replace`：等价的 Room `@Insert(onConflict = REPLACE)` */
const BOOK_SOURCE_INSERT_SQL: string =
  `insert or replace into ${BOOK_SOURCE_TABLE}(${BOOK_SOURCE_COLUMNS.join(', ')}) ` +
  `values(${repeatMarks(BOOK_SOURCE_COLUMNS.length)})`;

/** 等价的 Room `@Update`：按主键整行覆盖 */
const BOOK_SOURCE_UPDATE_SQL: string =
  `update ${BOOK_SOURCE_TABLE} set ${buildAssignments(BOOK_SOURCE_COLUMNS, 0)} where bookSourceUrl = ?`;

/** 视图投影列（与 BOOK_SOURCE_PART_VIEW_DDL 输出列一致） */
/**
 * 发现页轻量行。
 *
 * 只包含发现页真正用到的列：列表展示（名称/分组）、过滤（enabledExplore/customOrder）、
 * 行内状态（hasLoginUrl）、以及分类解析要用的 exploreUrl。
 * `ruleSearch / ruleExplore / ruleBookInfo / ruleToc / ruleContent …` 这些大 JSON
 * **一列都不取** —— 它们占了单行体积的绝大部分，发现页根本用不到。
 */
export interface ExploreSourcePartRow {
  bookSourceUrl: string;
  bookSourceName: string;
  bookSourceGroup: string;
  customOrder: number;
  enabled: boolean;
  enabledExplore: boolean;
  hasLoginUrl: boolean;
  /** 发现地址（分类表 / JS 表达式 / 单地址规则，格式见 parseKinds） */
  exploreUrl: string;
}

const PART_COLUMNS: string =
  'bookSourceUrl, bookSourceName, bookSourceGroup, customOrder, enabled, enabledExplore, ' +
  'hasLoginUrl, lastUpdateTime, respondTime, weight, hasExploreUrl';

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

/** 读数值列：列不存在或为 NULL 返回 0 */
function readNum(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  return readNumOr(rs, idx, name, 0);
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

/**
 * 书源 DAO。所有方法只发 SQL，事务/连接生命周期由调用方（data/repository）负责。
 * `store` 由构造参数注入，便于测试替换与避免循环依赖 DbProvider。
 */
export class BookSourceDao {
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

  /** 取首行首列的整数（SUM/COUNT/EXISTS 都能用）；无行或 NULL → 0 */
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

  /** 取首行首列的文本；无行或 NULL → '' */
  private async scalarStr(sql: string, args: Array<relationalStore.ValueType>): Promise<string> {
    const rs = await this.store.querySql(sql, args);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return '';
      }
      return rs.getString(0);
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

  private readBookSource(rs: relationalStore.ResultSet, idx: Map<string, number>): BookSource {
    const bs = new BookSource();
    bs.bookSourceUrl = readStr(rs, idx, 'bookSourceUrl');
    bs.bookSourceName = readStr(rs, idx, 'bookSourceName');
    bs.bookSourceGroup = readStr(rs, idx, 'bookSourceGroup');
    bs.bookSourceType = readNum(rs, idx, 'bookSourceType');
    bs.bookUrlPattern = readStr(rs, idx, 'bookUrlPattern');
    bs.customOrder = readNum(rs, idx, 'customOrder');
    bs.enabled = readBoolOr(rs, idx, 'enabled', true);
    bs.enabledExplore = readBoolOr(rs, idx, 'enabledExplore', true);
    bs.jsLib = readStr(rs, idx, 'jsLib');
    // Kotlin Boolean? 默认 true，NULL 视为不启用 cookieJar 保存 → 与 legado 一致按 true 处理
    bs.enabledCookieJar = readBoolOr(rs, idx, 'enabledCookieJar', true);
    bs.concurrentRate = readStr(rs, idx, 'concurrentRate');
    bs.header = readStr(rs, idx, 'header');
    bs.loginUrl = readStr(rs, idx, 'loginUrl');
    bs.loginUi = readStr(rs, idx, 'loginUi');
    bs.loginCheckJs = readStr(rs, idx, 'loginCheckJs');
    bs.coverDecodeJs = readStr(rs, idx, 'coverDecodeJs');
    bs.bookSourceComment = readStr(rs, idx, 'bookSourceComment');
    bs.variableComment = readStr(rs, idx, 'variableComment');
    bs.lastUpdateTime = readNum(rs, idx, 'lastUpdateTime');
    bs.respondTime = readNumOr(rs, idx, 'respondTime', DEFAULT_RESPOND_TIME);
    bs.weight = readNum(rs, idx, 'weight');
    bs.exploreUrl = readStr(rs, idx, 'exploreUrl');
    bs.exploreScreen = readStr(rs, idx, 'exploreScreen');
    // 规则列是 Room TypeConverter 落库的 JSON 文本，交给实体的 setXxxJson 还原
    bs.setRuleExploreJson(readStr(rs, idx, 'ruleExplore'));
    bs.searchUrl = readStr(rs, idx, 'searchUrl');
    bs.setRuleSearchJson(readStr(rs, idx, 'ruleSearch'));
    bs.setRuleBookInfoJson(readStr(rs, idx, 'ruleBookInfo'));
    bs.setRuleTocJson(readStr(rs, idx, 'ruleToc'));
    bs.setRuleContentJson(readStr(rs, idx, 'ruleContent'));
    bs.setRuleReviewJson(readStr(rs, idx, 'ruleReview'));
    bs.eventListener = readBoolOr(rs, idx, 'eventListener', false);
    bs.customButton = readBoolOr(rs, idx, 'customButton', false);
    bs.homepageModules = readStr(rs, idx, 'homepageModules');
    return bs;
  }

  /**
   * 搜索专用行映射：只还原搜索链路真正用到的字段。
   *
   * `readBookSource` 会为每行解析 6 段规则 JSON；全量搜索 3717 个源就是 2 万多次
   * `JSON.parse`，这就是「点搜索后界面卡一下」的主因。搜索只用 ruleSearch
   * （其余 5 段规则不参与列表搜索），跳过它们的解析能省掉约 5/6 的解析开销。
   *
   * 未读取的字段保持实体默认值 —— 搜索链路不读它们，行为与完整实体一致。
   */
  private readBookSourceForSearch(rs: relationalStore.ResultSet, idx: Map<string, number>): BookSource {
    const bs = new BookSource();
    bs.bookSourceUrl = readStr(rs, idx, 'bookSourceUrl');
    bs.bookSourceName = readStr(rs, idx, 'bookSourceName');
    bs.bookSourceGroup = readStr(rs, idx, 'bookSourceGroup');
    bs.bookSourceType = readNum(rs, idx, 'bookSourceType');
    bs.customOrder = readNum(rs, idx, 'customOrder');
    bs.enabled = readBoolOr(rs, idx, 'enabled', true);
    bs.jsLib = readStr(rs, idx, 'jsLib');
    bs.enabledCookieJar = readBoolOr(rs, idx, 'enabledCookieJar', true);
    bs.concurrentRate = readStr(rs, idx, 'concurrentRate');
    bs.header = readStr(rs, idx, 'header');
    bs.bookSourceComment = readStr(rs, idx, 'bookSourceComment');
    bs.variableComment = readStr(rs, idx, 'variableComment');
    bs.respondTime = readNumOr(rs, idx, 'respondTime', DEFAULT_RESPOND_TIME);
    bs.weight = readNum(rs, idx, 'weight');
    bs.exploreUrl = readStr(rs, idx, 'exploreUrl');
    bs.searchUrl = readStr(rs, idx, 'searchUrl');
    // 唯一需要完整还原的规则段
    bs.setRuleSearchJson(readStr(rs, idx, 'ruleSearch'));
    return bs;
  }

  private readPart(rs: relationalStore.ResultSet, idx: Map<string, number>): BookSourcePartRow {
    const p = new BookSourcePartRow();
    p.bookSourceUrl = readStr(rs, idx, 'bookSourceUrl');
    p.bookSourceName = readStr(rs, idx, 'bookSourceName');
    p.bookSourceGroup = readStr(rs, idx, 'bookSourceGroup');
    p.customOrder = readNum(rs, idx, 'customOrder');
    p.enabled = readBoolOr(rs, idx, 'enabled', true);
    p.enabledExplore = readBoolOr(rs, idx, 'enabledExplore', true);
    p.hasLoginUrl = readBoolOr(rs, idx, 'hasLoginUrl', false);
    p.lastUpdateTime = readNum(rs, idx, 'lastUpdateTime');
    p.respondTime = readNumOr(rs, idx, 'respondTime', DEFAULT_RESPOND_TIME);
    p.weight = readNum(rs, idx, 'weight');
    p.hasExploreUrl = readBoolOr(rs, idx, 'hasExploreUrl', false);
    return p;
  }

  /** 实体 → 绑定值，顺序必须与 BOOK_SOURCE_COLUMNS 完全一致 */
  private toValues(bs: BookSource): Array<relationalStore.ValueType> {
    const values: Array<relationalStore.ValueType> = [
      bs.bookSourceUrl,
      bs.bookSourceName,
      bs.bookSourceGroup,
      bs.bookSourceType,
      bs.bookUrlPattern,
      bs.customOrder,
      boolValue(bs.enabled),
      boolValue(bs.enabledExplore),
      bs.jsLib,
      boolValue(bs.enabledCookieJar),
      bs.concurrentRate,
      bs.header,
      bs.loginUrl,
      bs.loginUi,
      bs.loginCheckJs,
      bs.coverDecodeJs,
      bs.bookSourceComment,
      bs.variableComment,
      bs.lastUpdateTime,
      bs.respondTime,
      bs.weight,
      bs.exploreUrl,
      bs.exploreScreen,
      bs.ruleExploreJson(),
      bs.searchUrl,
      bs.ruleSearchJson(),
      bs.ruleBookInfoJson(),
      bs.ruleTocJson(),
      bs.ruleContentJson(),
      bs.ruleReviewJson(),
      boolValue(bs.eventListener),
      boolValue(bs.customButton),
      bs.homepageModules
    ];
    return values;
  }

  private emptyArgs(): Array<relationalStore.ValueType> {
    const args: Array<relationalStore.ValueType> = [];
    return args;
  }

  // ── Flow<List<BookSourcePart>> 系列（→ Promise<BookSourcePartRow[]>） ──

  /** `select * from book_sources_part order by customOrder asc` */
  async flowAll(): Promise<BookSourcePartRow[]> {
    return await this.selectList(`select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW} order by customOrder asc`,
      this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  /** 搜索：join 回主表按名称/分组/地址/注释模糊匹配，返回轻量行 */
  async flowSearch(searchKey: string): Promise<BookSourcePartRow[]> {
    const sql = 'select ' + PART_COLUMNS.split(', ').map((c: string) => `bp.${c}`).join(', ') +
      ` from ${BOOK_SOURCE_TABLE} b join ${BOOK_SOURCE_PART_VIEW} bp on b.bookSourceUrl = bp.bookSourceUrl` +
      " where b.bookSourceName like '%' || ? || '%'" +
      " or b.bookSourceGroup like '%' || ? || '%'" +
      " or b.bookSourceUrl like '%' || ? || '%'" +
      " or b.bookSourceComment like '%' || ? || '%'" +
      ' order by b.customOrder asc';
    return await this.selectList(sql, [searchKey, searchKey, searchKey, searchKey],
      (rs, idx) => this.readPart(rs, idx));
  }

  /** 搜索，返回完整书源（对应 Kotlin `fun search(searchKey)`） */
  async search(searchKey: string): Promise<BookSource[]> {
    const sql = `select * from ${BOOK_SOURCE_TABLE}` +
      " where bookSourceName like '%' || ? || '%'" +
      " or bookSourceGroup like '%' || ? || '%'" +
      " or bookSourceUrl like '%' || ? || '%'" +
      " or bookSourceComment like '%' || ? || '%'" +
      ' order by customOrder asc';
    return await this.selectList(sql, [searchKey, searchKey, searchKey, searchKey],
      (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 只在启用书源里搜索，返回轻量行 */
  async flowSearchEnabled(searchKey: string): Promise<BookSourcePartRow[]> {
    const sql = 'select ' + PART_COLUMNS.split(', ').map((c: string) => `bp.${c}`).join(', ') +
      ` from ${BOOK_SOURCE_TABLE} b join ${BOOK_SOURCE_PART_VIEW} bp on b.bookSourceUrl = bp.bookSourceUrl` +
      ' where b.enabled = 1' +
      " and (b.bookSourceName like '%' || ? || '%'" +
      " or b.bookSourceGroup like '%' || ? || '%'" +
      " or b.bookSourceUrl like '%' || ? || '%'" +
      " or b.bookSourceComment like '%' || ? || '%')" +
      ' order by b.customOrder asc';
    return await this.selectList(sql, [searchKey, searchKey, searchKey, searchKey],
      (rs, idx) => this.readPart(rs, idx));
  }

  /** 按分组精确匹配（分组列是逗号分隔的多值串，故用前后缀 like） */
  async flowGroupSearch(searchKey: string): Promise<BookSourcePartRow[]> {
    const sql = `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW}` +
      ' where bookSourceGroup = ?' +
      ' or bookSourceGroup like ? || \',%\'' +
      ' or bookSourceGroup like \'%,\' || ?' +
      ' or bookSourceGroup like \'%,\' || ? || \',%\'' +
      ' order by customOrder asc';
    return await this.selectList(sql, [searchKey, searchKey, searchKey, searchKey],
      (rs, idx) => this.readPart(rs, idx));
  }

  /** 按分组精确匹配，返回完整书源 */
  async groupSearch(searchKey: string): Promise<BookSource[]> {
    const sql = `select * from ${BOOK_SOURCE_TABLE}` +
      ' where bookSourceGroup = ?' +
      ' or bookSourceGroup like ? || \',%\'' +
      ' or bookSourceGroup like \'%,\' || ?' +
      ' or bookSourceGroup like \'%,\' || ? || \',%\'' +
      ' order by customOrder asc';
    return await this.selectList(sql, [searchKey, searchKey, searchKey, searchKey],
      (rs, idx) => this.readBookSource(rs, idx));
  }

  // ── 启用/禁用、发现、首页模块 ──

  /** 启用的书源（轻量行） */
  async flowEnabled(): Promise<BookSourcePartRow[]> {
    return await this.selectList(
      `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW} where enabled = 1 order by customOrder asc`,
      this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  /** 禁用的书源（轻量行） */
  async flowDisabled(): Promise<BookSourcePartRow[]> {
    return await this.selectList(
      `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW} where enabled = 0 order by customOrder asc`,
      this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  /** 带首页模块定义的启用书源（homepageModules 非 null） */
  async flowHomepageModules(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE}` +
      ' where enabled = 1 and enabledExplore = 1 and homepageModules is not null' +
      ' order by customOrder asc',
      this.emptyArgs(), (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 可发现书源（完整实体） */
  async flowExploreSources(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE} where enabled = 1 and enabledExplore = 1 order by customOrder asc`,
      this.emptyArgs(), (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 可发现书源（轻量行） */
  async flowExploreSourceParts(): Promise<BookSourcePartRow[]> {
    return await this.selectList(
      `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW} where enabled = 1 and enabledExplore = 1` +
      ' order by customOrder asc',
      this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  /** 启用发现且有发现地址的书源（发现页数据源） */
  async flowExplore(): Promise<BookSourcePartRow[]> {
    return await this.selectList(
      `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW}`
        + ' where enabled = 1 and enabledExplore = 1 and hasExploreUrl = 1' +
      ' order by customOrder asc',
      this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  /** 有登录地址的书源 */
  async flowLogin(): Promise<BookSourcePartRow[]> {
    return await this.selectList(
      `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW} where hasLoginUrl = 1 order by customOrder asc`,
      this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  /** 未分组（NULL / '' / 含「未分组」） */
  async flowNoGroup(): Promise<BookSourcePartRow[]> {
    return await this.selectList(
      `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW}` +
      " where bookSourceGroup is null or bookSourceGroup = '' or bookSourceGroup like '%未分组%'" +
      ' order by customOrder asc',
      this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  /** 启用发现的轻量行 */
  async flowEnabledExplore(): Promise<BookSourcePartRow[]> {
    return await this.selectList(
      `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW}`
        + ' where enabled = 1 and enabledExplore = 1 order by customOrder asc',
      this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  /** 禁用发现的轻量行 */
  async flowDisabledExplore(): Promise<BookSourcePartRow[]> {
    return await this.selectList(
      `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW} where enabledExplore = 0 order by customOrder asc`,
      this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  /** 发现页搜索：分组或名称模糊匹配 */
  async flowExploreByKey(key: string): Promise<BookSourcePartRow[]> {
    const sql = `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW}` +
      ' where enabled = 1 and enabledExplore = 1 and hasExploreUrl = 1' +
      " and (bookSourceGroup like '%' || ? || '%' or bookSourceName like '%' || ? || '%')" +
      ' order by customOrder asc';
    return await this.selectList(sql, [key, key], (rs, idx) => this.readPart(rs, idx));
  }

  /** 发现页按分组精确筛选（多值分组串） */
  async flowGroupExplore(key: string): Promise<BookSourcePartRow[]> {
    const sql = `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW}` +
      ' where enabled = 1 and enabledExplore = 1 and hasExploreUrl = 1' +
      ' and (bookSourceGroup = ?' +
      ' or bookSourceGroup like ? || \',%\'' +
      ' or bookSourceGroup like \'%,\' || ?' +
      ' or bookSourceGroup like \'%,\' || ? || \',%\')' +
      ' order by customOrder asc';
    return await this.selectList(sql, [key, key, key, key], (rs, idx) => this.readPart(rs, idx));
  }

  // ── 分组串（未拆分，供上层 dealGroups 用） ──

  /** `select distinct bookSourceGroup from book_sources where trim(bookSourceGroup) <> ''` */
  async flowGroupsUnProcessed(): Promise<string[]> {
    return await this.scalarList(
      `select distinct bookSourceGroup from ${BOOK_SOURCE_TABLE} where trim(bookSourceGroup) <> ''`,
      this.emptyArgs());
  }

  /** 启用书源的分组串 */
  async flowEnabledGroupsUnProcessed(): Promise<string[]> {
    return await this.scalarList(
      `select distinct bookSourceGroup from ${BOOK_SOURCE_TABLE}` +
      " where enabled = 1 and trim(bookSourceGroup) <> ''",
      this.emptyArgs());
  }

  /** 发现页书源的分组串 */
  async flowExploreGroupsUnProcessed(): Promise<string[]> {
    return await this.scalarList(
      `select distinct bookSourceGroup from ${BOOK_SOURCE_TABLE}` +
      " where enabled = 1 and enabledExplore = 1 and trim(exploreUrl) <> ''"
        + " and trim(bookSourceGroup) <> ''" +
      ' order by customOrder',
      this.emptyArgs());
  }

  /** 同 allGroupsUnProcessed（同步 @get:Query 属性 → Promise） */
  async allGroupsUnProcessed(): Promise<string[]> {
    return await this.flowGroupsUnProcessed();
  }

  /** 同 allEnabledGroupsUnProcessed */
  async allEnabledGroupsUnProcessed(): Promise<string[]> {
    return await this.flowEnabledGroupsUnProcessed();
  }

  // ── 按分组 / 类型查完整书源 ──

  /** 分组模糊包含 */
  async getByGroup(group: string): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE} where bookSourceGroup like '%' || ? || '%' order by customOrder asc`,
      [group], (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 启用 + 分组精确匹配 */
  async getEnabledByGroup(group: string): Promise<BookSource[]> {
    const sql = `select * from ${BOOK_SOURCE_TABLE} where enabled = 1` +
      ' and (bookSourceGroup = ?' +
      ' or bookSourceGroup like ? || \',%\'' +
      ' or bookSourceGroup like \'%,\' || ?' +
      ' or bookSourceGroup like \'%,\' || ? || \',%\')' +
      ' order by customOrder asc';
    return await this.selectList(sql, [group, group, group, group],
      (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 启用 + 分组精确匹配（轻量行） */
  async getEnabledPartByGroup(group: string): Promise<BookSourcePartRow[]> {
    const sql = `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW} where enabled = 1` +
      ' and (bookSourceGroup = ?' +
      ' or bookSourceGroup like ? || \',%\'' +
      ' or bookSourceGroup like \'%,\' || ?' +
      ' or bookSourceGroup like \'%,\' || ? || \',%\')' +
      ' order by customOrder asc';
    return await this.selectList(sql, [group, group, group, group],
      (rs, idx) => this.readPart(rs, idx));
  }

  /** 分组精确匹配（轻量行） */
  async getPartByGroup(group: string): Promise<BookSourcePartRow[]> {
    const sql = `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW}` +
      ' where bookSourceGroup = ?' +
      ' or bookSourceGroup like ? || \',%\'' +
      ' or bookSourceGroup like \'%,\' || ?' +
      ' or bookSourceGroup like \'%,\' || ? || \',%\'' +
      ' order by customOrder asc';
    return await this.selectList(sql, [group, group, group, group],
      (rs, idx) => this.readPart(rs, idx));
  }

  /** 按书源类型取书源（排除 bookUrlPattern = 'NONE' 的） */
  async getEnabledByType(type: number): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE} where bookUrlPattern != 'NONE' and bookSourceType = ?` +
      ' order by customOrder asc',
      [type], (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 按详情页地址反查启用书源（添加书籍时选源） */
  async getBookSourceAddBook(baseUrl: string): Promise<BookSource | null> {
    return await this.selectOne(
      `select * from ${BOOK_SOURCE_TABLE} where enabled = 1 and bookSourceUrl = ?`,
      [baseUrl], (rs, idx) => this.readBookSource(rs, idx));
  }

  // ── 固定清单（Kotlin @get:Query 属性） ──

  /** 启用且有详情页正则的书源（轻量行） */
  async hasBookUrlPattern(): Promise<BookSourcePartRow[]> {
    const sql = 'select ' + PART_COLUMNS.split(', ').map((c: string) => `bp.${c}`).join(', ') +
      ` from ${BOOK_SOURCE_TABLE} b join ${BOOK_SOURCE_PART_VIEW} bp on b.bookSourceUrl = bp.bookSourceUrl` +
      ' where b.enabled = 1' +
      " and trim(b.bookUrlPattern) <> ''" +
      " and trim(b.bookUrlPattern) <> 'NONE'" +
      ' order by b.customOrder';
    return await this.selectList(sql, this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  /** 未分组（NULL / ''）完整书源 */
  async noGroup(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE} where bookSourceGroup is null or bookSourceGroup = ''`,
      this.emptyArgs(), (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 全部书源，按手动顺序 */
  async all(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE} order by customOrder asc`,
      this.emptyArgs(), (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 全部书源轻量行 */
  async allPart(): Promise<BookSourcePartRow[]> {
    return await this.flowAll();
  }

  /** 启用的完整书源 */
  async allEnabled(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE} where enabled = 1 order by customOrder`,
      this.emptyArgs(), (rs, idx) => this.readBookSource(rs, idx));
  }

  /**
   * 启用的书源（搜索专用投影）：只解析 ruleSearch，跳过其余 5 段规则 JSON。
   *
   * 用于「搜索全部书源」这种一次性拉几千行的场景 —— 完整映射的 JSON.parse
   * 开销会阻塞 UI 线程，表现为点搜索后卡一下。搜索不读其它规则段，跳过安全。
   */
  async allEnabledForSearch(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE} where enabled = 1 order by customOrder`,
      this.emptyArgs(), (rs, idx) => this.readBookSourceForSearch(rs, idx));
  }

  /** 启用的轻量行 */
  async allEnabledPart(): Promise<BookSourcePartRow[]> {
    return await this.flowEnabled();
  }

  /** 禁用的完整书源 */
  async allDisabled(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE} where enabled = 0 order by customOrder`,
      this.emptyArgs(), (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 未分组（含「未分组」）完整书源 */
  async allNoGroup(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE}` +
      " where bookSourceGroup is null or bookSourceGroup = '' or bookSourceGroup like '%未分组%'",
      this.emptyArgs(), (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 启用发现的完整书源 */
  async allEnabledExplore(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE}`
        + ' where enabled = 1 and enabledExplore = 1 order by customOrder',
      this.emptyArgs(), (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 禁用发现的完整书源 */
  async allDisabledExplore(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE} where enabledExplore = 0 order by customOrder`,
      this.emptyArgs(), (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 有登录地址的完整书源 */
  async allLogin(): Promise<BookSource[]> {
    return await this.selectList(
      `select * from ${BOOK_SOURCE_TABLE} where loginUrl is not null and loginUrl != ''`,
      this.emptyArgs(), (rs, idx) => this.readBookSource(rs, idx));
  }

  /**
   * 可发现的源（轻量行，供发现页用）。
   *
   * 与 `allEnabledExplore()` 的区别只在**取多少列**：那边 `select *` 会把每行的
   * 6 段规则 JSON 全读出来再丢掉，几百个源时开页明显卡；这边只取 8 列。
   * 原项目同样用 `BookSourcePart` 轻量实体做发现页（flowExploreSourceParts）。
   */
  async explorePartRows(): Promise<ExploreSourcePartRow[]> {
    // 发现页只显示**启用**的书源：禁用源（含体检自动禁用的）不再出现在这里。
    // 上游只按 enabledExplore 过滤，禁用后仍会显示 —— 这里刻意收紧。
    //
    // 另外挡掉「exploreUrl 为空」的源：enabledExplore 开着但没有发现规则
    // （导入的书源常见），列出来点进去是空列表，等于假入口。直接在 SQL 层滤掉，
    // 免得前端拿到一串点不开的源。
    const sql: string = 'select bookSourceUrl, bookSourceName, bookSourceGroup, customOrder, '
      + 'enabled, enabledExplore, loginUrl, exploreUrl from ' + BOOK_SOURCE_TABLE
      + ' where enabled = 1 and enabledExplore = 1'
      + " and exploreUrl is not null and trim(exploreUrl) <> ''"
      + ' order by customOrder';
    return await this.selectList(sql, this.emptyArgs(),
      (rs, idx) => this.readExplorePart(rs, idx));
  }

  private readExplorePart(rs: relationalStore.ResultSet,
    idx: Map<string, number>): ExploreSourcePartRow {
    const p: ExploreSourcePartRow = {
      bookSourceUrl: readStr(rs, idx, 'bookSourceUrl'),
      bookSourceName: readStr(rs, idx, 'bookSourceName'),
      bookSourceGroup: readStr(rs, idx, 'bookSourceGroup'),
      customOrder: readNum(rs, idx, 'customOrder'),
      enabled: readBoolOr(rs, idx, 'enabled', true),
      enabledExplore: readBoolOr(rs, idx, 'enabledExplore', true),
      hasLoginUrl: readStr(rs, idx, 'loginUrl').length > 0,
      exploreUrl: readStr(rs, idx, 'exploreUrl')
    };
    return p;
  }

  /** 启用的文本类书源（轻量行） */
  async allTextEnabledPart(): Promise<BookSourcePartRow[]> {
    const sql = 'select ' + PART_COLUMNS.split(', ').map((c: string) => `bp.${c}`).join(', ') +
      ` from ${BOOK_SOURCE_TABLE} b join ${BOOK_SOURCE_PART_VIEW} bp on b.bookSourceUrl = bp.bookSourceUrl` +
      ' where b.enabled = 1 and b.bookSourceType = 0 order by b.customOrder';
    return await this.selectList(sql, this.emptyArgs(), (rs, idx) => this.readPart(rs, idx));
  }

  // ── 单条读 ──

  /** 按 url 取完整书源 */
  async getBookSource(key: string): Promise<BookSource | null> {
    return await this.selectOne(
      `select * from ${BOOK_SOURCE_TABLE} where bookSourceUrl = ?`,
      [key], (rs, idx) => this.readBookSource(rs, idx));
  }

  /** 按 url 取轻量行 */
  async getBookSourcePart(key: string): Promise<BookSourcePartRow | null> {
    return await this.selectOne(
      `select ${PART_COLUMNS} from ${BOOK_SOURCE_PART_VIEW} where bookSourceUrl = ?`,
      [key], (rs, idx) => this.readPart(rs, idx));
  }

  /** 书源总数 */
  async allCount(): Promise<number> {
    return await this.scalarNum(`select count(*) from ${BOOK_SOURCE_TABLE}`, this.emptyArgs());
  }

  /** 是否存在该书源 */
  async has(key: string): Promise<boolean> {
    const n = await this.scalarNum(
      `select exists(select 1 from ${BOOK_SOURCE_TABLE} where bookSourceUrl = ?)`, [key]);
    return n !== 0;
  }

  // ── 写 ──

  /** 批量插入/覆盖（主键 bookSourceUrl 冲突即整行替换，对齐 @Insert(REPLACE)） */
  async insert(...bookSources: BookSource[]): Promise<void> {
    for (let i = 0; i < bookSources.length; i++) {
      await this.exec(BOOK_SOURCE_INSERT_SQL, this.toValues(bookSources[i]));
    }
  }

  /** 批量整行更新（按主键定位，对齐 Room @Update） */
  async update(...bookSources: BookSource[]): Promise<void> {
    for (let i = 0; i < bookSources.length; i++) {
      const values = this.toValues(bookSources[i]);
      const args: Array<relationalStore.ValueType> = values.slice(1);
      args.push(values[0]);
      await this.exec(BOOK_SOURCE_UPDATE_SQL, args);
    }
  }

  /** 批量删除（按主键，对齐 Room @Delete） */
  async delete(...bookSources: BookSource[]): Promise<void> {
    for (let i = 0; i < bookSources.length; i++) {
      await this.deleteByUrl(bookSources[i].bookSourceUrl);
    }
  }

  /** 只改排序值（置顶用，避免整行 Object.assign —— ArkTS 禁标准库 Object.assign） */
  async updateOrder(key: string, order: number): Promise<void> {
    await this.exec(
      `update ${BOOK_SOURCE_TABLE} set customOrder = ? where bookSourceUrl = ?`,
      [order, key]);
  }

  /** 按 url 删除单条 */
  async deleteByUrl(key: string): Promise<void> {
    await this.exec(`delete from ${BOOK_SOURCE_TABLE} where bookSourceUrl = ?`, [key]);
  }

  /**
   * 批量删除轻量行对应的书源（对齐 Kotlin `@Transaction fun delete(List<BookSourcePart>)`）。
   * 这里只逐条发 delete，事务由调用方包（DAO 不持有事务控制权）。
   */
  async deleteParts(parts: BookSourcePartRow[]): Promise<void> {
    for (let i = 0; i < parts.length; i++) {
      await this.deleteByUrl(parts[i].bookSourceUrl);
    }
  }

  // ── 排序 ──

  /** 最小手动序号；无数据返回 0 */
  async minOrder(): Promise<number> {
    return await this.scalarNum(`select min(customOrder) from ${BOOK_SOURCE_TABLE}`, this.emptyArgs());
  }

  /** 最大手动序号 */
  async maxOrder(): Promise<number> {
    return await this.scalarNum(`select max(customOrder) from ${BOOK_SOURCE_TABLE}`, this.emptyArgs());
  }

  /**
   * 置顶：customOrder 取 minOrder - 1。
   * 返回新的 customOrder；书源不存在返回 null（对齐 Kotlin `Int?`）。
   * 事务由调用方包（Kotlin 侧是 @Transaction，这里读改写分开执行）。
   */
  async moveToTop(sourceUrl: string): Promise<number | null> {
    const source = await this.getBookSource(sourceUrl);
    if (source === null) {
      return null;
    }
    const min = await this.minOrder();
    source.customOrder = min - 1;
    await this.update(source);
    return source.customOrder;
  }

  /** 置底：customOrder 取 maxOrder + 1 */
  async moveToBottom(sourceUrl: string): Promise<number | null> {
    const source = await this.getBookSource(sourceUrl);
    if (source === null) {
      return null;
    }
    const max = await this.maxOrder();
    source.customOrder = max + 1;
    await this.update(source);
    return source.customOrder;
  }

  /** 是否存在重复的手动序号 */
  async hasDuplicateOrder(): Promise<boolean> {
    const n = await this.scalarNum(
      `select exists (select 1 from ${BOOK_SOURCE_TABLE} group by customOrder having count(customOrder) > 1)`,
      this.emptyArgs());
    return n !== 0;
  }

  // ── 局部列更新（避免整行覆盖并发编辑） ──

  /** 启用/禁用单个书源 */
  async enable(bookSourceUrl: string, enable: boolean): Promise<void> {
    await this.exec(`update ${BOOK_SOURCE_TABLE} set enabled = ? where bookSourceUrl = ?`,
      [boolValue(enable), bookSourceUrl]);
  }

  /** 批量启用/禁用（调用方负责事务） */
  async enableParts(enable: boolean, parts: BookSourcePartRow[]): Promise<void> {
    for (let i = 0; i < parts.length; i++) {
      await this.enable(parts[i].bookSourceUrl, enable);
    }
  }

  /**
   * 写回校验结果：只更新分组 / 注释 / 响应时间三列，
   * 避免整行 @Update 覆盖校验期间的并发编辑。
   */
  async updateCheckResult(bookSourceUrl: string, group: string, comment: string,
    respondTime: number): Promise<void> {
    await this.exec(
      `update ${BOOK_SOURCE_TABLE}` +
      ' set bookSourceGroup = ?, bookSourceComment = ?, respondTime = ?' +
      ' where bookSourceUrl = ?',
      [group, comment, respondTime, bookSourceUrl]);
  }

  /** 启用/禁用发现 */
  async enableExplore(bookSourceUrl: string, enable: boolean): Promise<void> {
    await this.exec(`update ${BOOK_SOURCE_TABLE} set enabledExplore = ? where bookSourceUrl = ?`,
      [boolValue(enable), bookSourceUrl]);
  }

  /** 批量启用/禁用发现 */
  async enableExploreParts(enable: boolean, parts: BookSourcePartRow[]): Promise<void> {
    for (let i = 0; i < parts.length; i++) {
      await this.enableExplore(parts[i].bookSourceUrl, enable);
    }
  }

  /** 改手动序号 */
  async upOrder(bookSourceUrl: string, customOrder: number): Promise<void> {
    await this.exec(`update ${BOOK_SOURCE_TABLE} set customOrder = ? where bookSourceUrl = ?`,
      [customOrder, bookSourceUrl]);
  }

  /** 批量改手动序号（拖拽排序后逐条落库） */
  async upOrderParts(parts: BookSourcePartRow[]): Promise<void> {
    for (let i = 0; i < parts.length; i++) {
      await this.upOrder(parts[i].bookSourceUrl, parts[i].customOrder);
    }
  }

  /** 改分组串 */
  async upGroup(bookSourceUrl: string, bookSourceGroup: string): Promise<void> {
    await this.exec(`update ${BOOK_SOURCE_TABLE} set bookSourceGroup = ? where bookSourceUrl = ?`,
      [bookSourceGroup, bookSourceUrl]);
  }

  /** 批量改分组串 */
  async upGroupParts(parts: BookSourcePartRow[]): Promise<void> {
    for (let i = 0; i < parts.length; i++) {
      await this.upGroup(parts[i].bookSourceUrl, parts[i].bookSourceGroup);
    }
  }

  // ── 分组聚合（Kotlin 默认方法，逻辑照搬） ──

  /** 拆分 + 去重 + 中文排序 */
  private dealGroups(list: string[]): string[] {
    const set = new Set<string>();
    for (let i = 0; i < list.length; i++) {
      const groups = splitNotBlank(list[i], GROUP_SPLIT_REGEX);
      for (let j = 0; j < groups.length; j++) {
        set.add(groups[j]);
      }
    }
    const result = Array.from(set);
    result.sort((a: string, b: string): number => StringUtils.cnCompare(a, b));
    return result;
  }

  /** 全部分组（拆开多值串、去重、中文排序） */
  async allGroups(): Promise<string[]> {
    return this.dealGroups(await this.allGroupsUnProcessed());
  }

  /** 启用书源的分组 */
  async allEnabledGroups(): Promise<string[]> {
    return this.dealGroups(await this.allEnabledGroupsUnProcessed());
  }

  /** 全部分组（Flow 版 → Promise） */
  async flowGroups(): Promise<string[]> {
    return this.dealGroups(await this.flowGroupsUnProcessed());
  }

  /** 发现页分组 */
  async flowExploreGroups(): Promise<string[]> {
    return this.dealGroups(await this.flowExploreGroupsUnProcessed());
  }

  /** 启用书源分组（Flow 版 → Promise） */
  async flowEnabledGroups(): Promise<string[]> {
    return this.dealGroups(await this.flowEnabledGroupsUnProcessed());
  }
}
