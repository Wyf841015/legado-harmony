/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/dao/ReplaceRuleDao.kt（8246 B）
 * 差异：
 *   · Room @Dao + 自动生成实现 → 显式 SQL，RdbStore 由构造参数注入
 *     （本层**不 import** data/db/DbProvider，事务由调用方包）
 *   · Room `Flow<List<T>>` → `Promise<T[]>`（列表页自行刷新，不注册观察者）
 *   · Kotlin 同名重载（updateEnabled 单条/批量）→ 拆名 updateEnabled / updateEnabledBatch
 *   · `@get:Query` 属性（all / allEnabled / minOrder / maxOrder / summary / noGroup）→ 无参方法
 *   · Kotlin 实体叫 ReplaceRule，core/ 里只落地了依赖倒置接口 ChapterReplaceRule
 *     （见 core/BookChapter.ets，只含 name/pattern/replacement/isRegex/isEnabled 五项）。
 *     完整实体尚未落地 → 本文件定义 ReplaceRuleRow 并 `implements ChapterReplaceRule`，
 *     全字段与 Kotlin `data class ReplaceRule` 一一对应。**待补**：core/ReplaceRule.ets
 *     落地后，ReplaceRuleRow 应改为 import 该实体（字段与表列名保持不变即可无痛切换）。
 *   · 表名是 `replace_rules`（下划线风格，与其它表用 POJO 命名不同，沿用 legado 原样）
 *   · `group` 是 SQLite 关键字，SQL 里保持 Kotlin 的反引号写法
 *   · id 主键：Kotlin 默认 System.currentTimeMillis() 且 autoGenerate → 这里 id > 0 时显式写入，
 *     id = 0 时不写 id 列交给库自增，insert 返回实际 rowid
 *   · 布尔列沿用 Room 的 INTEGER 0/1 存储（isEnabled / isRegex / scopeTitle / scopeContent）
 *   · 分组拆分走 repo 无关的 splitNotBlank + StringUtils.cnCompare（对齐 Kotlin dealGroups）
 */
import { relationalStore } from '@kit.ArkData';
import { ChapterReplaceRule } from '../../core/BookChapter';
import { GROUP_SPLIT_REGEX, splitNotBlank } from '../../core/BookSource';
import { StringUtils } from '../../utils/StringUtils';

/** 表名，与 legado Room @Entity(tableName = "replace_rules") 一致 */
export const REPLACE_RULE_TABLE: string = 'replace_rules';

/** Kotlin `Int.MIN_VALUE`：新建规则的默认排序值（排在最后，等待 updateAllOrders 重排） */
export const REPLACE_RULE_MIN_ORDER: number = -2147483648;

/** Kotlin 默认正则超时（毫秒） */
export const REPLACE_RULE_DEFAULT_TIMEOUT: number = 3000;

/** 未分组标记：分组为空或含此串的规则在筛选里算「未分组」（对齐 Kotlin SQL 里的 '%未分组%'） */
export const REPLACE_RULE_NO_GROUP_FLAG: string = '未分组';

/**
 * 替换规则行，对应 Kotlin `data class ReplaceRule`。
 *
 * **待补**：core/ReplaceRule.ets 尚未落地（core/ 里只有 ChapterReplaceRule 接口），
 * 先在 DAO 内定义；它 `implements ChapterReplaceRule`，所以章节标题替换
 * （core/BookChapter.getDisplayTitle）可以直接吃这个对象。
 */
export class ReplaceRuleRow implements ChapterReplaceRule {
  /**
   * 主键。Kotlin 默认取 System.currentTimeMillis() 并 autoGenerate；
   * 这里约定 **0 表示交给数据库自增**，非 0 时按显式 id 写入。
   */
  id: number = 0;

  /** 规则名 */
  name: string = '';

  /** 分组（逗号分隔多值），'' 等价于 Kotlin 的 null */
  group: string = '';

  /** 被替换内容（isRegex=true 时是正则） */
  pattern: string = '';

  /** 替换为 */
  replacement: string = '';

  /** 作用范围（书名/书源名，逗号分隔），'' 等价于 null（表示全部） */
  scope: string = '';

  /** 作用于章节标题 */
  scopeTitle: boolean = false;

  /** 作用于正文 */
  scopeContent: boolean = true;

  /** 排除范围，'' 等价于 null */
  excludeScope: string = '';

  /** 是否启用（执行出错时会被置 false 回写，见 ChapterReplaceRule 契约） */
  isEnabled: boolean = true;

  /** true = 按正则替换，false = 纯文本替换 */
  isRegex: boolean = true;

  /** 正则超时（毫秒） */
  timeoutMillisecond: number = REPLACE_RULE_DEFAULT_TIMEOUT;

  /** 排序序号（对应列名 sortOrder） */
  sortOrder: number = REPLACE_RULE_MIN_ORDER;
}

// ─────────────────────────── 列定义 ───────────────────────────

/** 全列（顺序即绑定顺序；id 是自增主键，单独处理） */
const REPLACE_RULE_COLUMNS: string[] = [
  'name', '`group`', 'pattern', 'replacement', 'scope', 'scopeTitle', 'scopeContent',
  'excludeScope', 'isEnabled', 'isRegex', 'timeoutMillisecond', 'sortOrder'
];

/** `col = ?` 赋值子句 */
function buildAssignments(columns: string[]): string {
  const parts: string[] = [];
  for (let i = 0; i < columns.length; i++) {
    parts.push(`${columns[i]} = ?`);
  }
  return parts.join(', ');
}

/** 生成 n 个 `?` 占位符 */
function repeatMarks(n: number): string {
  const parts: string[] = [];
  for (let i = 0; i < n; i++) {
    parts.push('?');
  }
  return parts.join(', ');
}

/** 生成 `?, ?, ?` 形式的 IN 列表占位符 */
function inMarks(n: number): string {
  return repeatMarks(n);
}

/** 插入（不带 id，交给库自增） */
const INSERT_SQL: string =
  `insert or replace into ${REPLACE_RULE_TABLE}(${REPLACE_RULE_COLUMNS.join(', ')}) ` +
  `values(${repeatMarks(REPLACE_RULE_COLUMNS.length)})`;

/** 插入（显式 id） */
const INSERT_WITH_ID_SQL: string =
  `insert or replace into ${REPLACE_RULE_TABLE}(id, ${REPLACE_RULE_COLUMNS.join(', ')}) ` +
  `values(${repeatMarks(REPLACE_RULE_COLUMNS.length + 1)})`;

/** 整行更新（Room @Update，按 id 定位） */
const UPDATE_SQL: string =
  `update ${REPLACE_RULE_TABLE} set ${buildAssignments(REPLACE_RULE_COLUMNS)} where id = ?`;

/** 未分组条件，对应 Kotlin `\`group\` is null or trim(\`group\`) = '' or trim(\`group\`) like '%未分组%'` */
const NO_GROUP_CONDITION: string =
  "`group` is null or trim(`group`) = '' or trim(`group`) like '%未分组%'";

/** 关键字模糊匹配条件（Kotlin flowSearch*：分组/名称/正则/替换/范围五列，:key 由调用方带 %） */
const SEARCH_CONDITION: string =
  '`group` like ? or name like ? or pattern like ? or replacement like ? or scope like ?';

// ─────────────────────────── ResultSet 读取工具 ───────────────────────────

/** 列名 → 列下标 */
function buildColumnIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const index = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    index.set(names[i], i);
  }
  return index;
}

/** 读文本列：列不存在或 NULL → '' */
function readStr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): string {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return '';
  }
  return rs.getString(i);
}

/** 读数值列：列不存在或 NULL → def */
function readNumOr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string, def: number): number {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return def;
  }
  return rs.getLong(i);
}

/** 读数值列：列不存在或 NULL → 0 */
function readNum(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  return readNumOr(rs, idx, name, 0);
}

/** 读布尔列（INTEGER 0/1）：列不存在或 NULL → def */
function readBoolOr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string, def: boolean): boolean {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return def;
  }
  return rs.getLong(i) !== 0;
}

/** 布尔 → 绑定值（Room 的 0/1 语义） */
function boolValue(v: boolean): number {
  return v ? 1 : 0;
}

// ─────────────────────────── DAO ───────────────────────────

/**
 * 替换规则 DAO。事务由调用方负责（Kotlin 里 @Transaction 的 updateAllOrders 在这里只逐条执行）。
 */
export class ReplaceRuleDao {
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

  /** 首行首列整数；无行或 NULL → 0 */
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

  /** 单列文本查询 */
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

  private emptyArgs(): Array<relationalStore.ValueType> {
    const args: Array<relationalStore.ValueType> = [];
    return args;
  }

  // ── 行 → 实体 ──

  private readRule(rs: relationalStore.ResultSet, idx: Map<string, number>): ReplaceRuleRow {
    const r = new ReplaceRuleRow();
    r.id = readNum(rs, idx, 'id');
    r.name = readStr(rs, idx, 'name');
    r.group = readStr(rs, idx, 'group');
    r.pattern = readStr(rs, idx, 'pattern');
    r.replacement = readStr(rs, idx, 'replacement');
    r.scope = readStr(rs, idx, 'scope');
    r.scopeTitle = readBoolOr(rs, idx, 'scopeTitle', false);
    r.scopeContent = readBoolOr(rs, idx, 'scopeContent', true);
    r.excludeScope = readStr(rs, idx, 'excludeScope');
    r.isEnabled = readBoolOr(rs, idx, 'isEnabled', true);
    r.isRegex = readBoolOr(rs, idx, 'isRegex', true);
    r.timeoutMillisecond = readNumOr(rs, idx, 'timeoutMillisecond', REPLACE_RULE_DEFAULT_TIMEOUT);
    r.sortOrder = readNumOr(rs, idx, 'sortOrder', REPLACE_RULE_MIN_ORDER);
    return r;
  }

  /** 实体 → 绑定值，顺序必须与 REPLACE_RULE_COLUMNS 一致（不含 id） */
  private toValues(r: ReplaceRuleRow): Array<relationalStore.ValueType> {
    const values: Array<relationalStore.ValueType> = [
      r.name,
      r.group,
      r.pattern,
      r.replacement,
      r.scope,
      boolValue(r.scopeTitle),
      boolValue(r.scopeContent),
      r.excludeScope,
      boolValue(r.isEnabled),
      boolValue(r.isRegex),
      r.timeoutMillisecond,
      r.sortOrder
    ];
    return values;
  }

  // ── 排序/清单（Kotlin Flow 与 @get:Query 属性 → Promise） ──

  /** `SELECT * FROM replace_rules ORDER BY sortOrder ASC` */
  async flowAll(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(`SELECT * FROM ${REPLACE_RULE_TABLE} ORDER BY sortOrder ASC`, this.emptyArgs());
  }

  /** 同 flowAll（Kotlin 里两个名字指向同一 SQL） */
  async flowAllAsc(): Promise<ReplaceRuleRow[]> {
    return await this.flowAll();
  }

  /** 按序号倒序 */
  async flowAllDesc(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(`SELECT * FROM ${REPLACE_RULE_TABLE} ORDER BY sortOrder DESC`, this.emptyArgs());
  }

  /** 按名称（忽略大小写）升序 */
  async flowAllNameAsc(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} ORDER BY name COLLATE NOCASE ASC`, this.emptyArgs());
  }

  /** 按名称（忽略大小写）降序 */
  async flowAllNameDesc(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} ORDER BY name COLLATE NOCASE DESC`, this.emptyArgs());
  }

  /** 五列模糊搜索（key 需自带 % 通配符，与 Kotlin 一致），按序号升序 */
  async flowSearchAsc(key: string): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE ${SEARCH_CONDITION} ORDER BY sortOrder ASC`,
      [key, key, key, key, key]);
  }

  /** 五列模糊搜索，按序号降序 */
  async flowSearchDesc(key: string): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE ${SEARCH_CONDITION} ORDER BY sortOrder DESC`,
      [key, key, key, key, key]);
  }

  /** 五列模糊搜索，按名称升序 */
  async flowSearchNameAsc(key: string): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE ${SEARCH_CONDITION} ORDER BY name COLLATE NOCASE ASC`,
      [key, key, key, key, key]);
  }

  /** 五列模糊搜索，按名称降序 */
  async flowSearchNameDesc(key: string): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE ${SEARCH_CONDITION} ORDER BY name COLLATE NOCASE DESC`,
      [key, key, key, key, key]);
  }

  /** 只按分组模糊搜索，按序号升序 */
  async flowGroupSearchAsc(key: string): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE \`group\` LIKE '%' || ? || '%' ORDER BY sortOrder ASC`,
      [key]);
  }

  /** 只按分组模糊搜索，按序号降序 */
  async flowGroupSearchDesc(key: string): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE \`group\` LIKE '%' || ? || '%' ORDER BY sortOrder DESC`,
      [key]);
  }

  /** 只按分组模糊搜索，按名称升序 */
  async flowGroupSearchNameAsc(key: string): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE \`group\` LIKE '%' || ? || '%' ORDER BY name COLLATE NOCASE ASC`,
      [key]);
  }

  /** 只按分组模糊搜索，按名称降序 */
  async flowGroupSearchNameDesc(key: string): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE \`group\` LIKE '%' || ? || '%' ORDER BY name COLLATE NOCASE DESC`,
      [key]);
  }

  /** 未分组规则，按序号升序 */
  async flowNoGroupAsc(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE ${NO_GROUP_CONDITION} ORDER BY sortOrder ASC`,
      this.emptyArgs());
  }

  /** 未分组规则，按序号降序 */
  async flowNoGroupDesc(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE ${NO_GROUP_CONDITION} ORDER BY sortOrder DESC`,
      this.emptyArgs());
  }

  /** 未分组规则，按名称升序 */
  async flowNoGroupNameAsc(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE ${NO_GROUP_CONDITION} ORDER BY name COLLATE NOCASE ASC`,
      this.emptyArgs());
  }

  /** 未分组规则，按名称降序 */
  async flowNoGroupNameDesc(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE ${NO_GROUP_CONDITION} ORDER BY name COLLATE NOCASE DESC`,
      this.emptyArgs());
  }

  /** 五列模糊搜索（Kotlin 同 SQL 的别名），按序号升序 */
  async flowSearch(key: string): Promise<ReplaceRuleRow[]> {
    return await this.flowSearchAsc(key);
  }

  /** 只按分组模糊搜索（Kotlin 同 SQL 的别名） */
  async flowGroupSearch(key: string): Promise<ReplaceRuleRow[]> {
    return await this.flowGroupSearchAsc(key);
  }

  /** 未分组规则（Kotlin flowNoGroup，无排序） */
  async flowNoGroup(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `select * from ${REPLACE_RULE_TABLE} where ${NO_GROUP_CONDITION}`, this.emptyArgs());
  }

  /** 原始分组串（未拆分），供上层 dealGroups */
  async flowGroupsUnProcessed(): Promise<string[]> {
    return await this.scalarList(
      `select \`group\` from ${REPLACE_RULE_TABLE} where \`group\` is not null and \`group\` <> ''`,
      this.emptyArgs());
  }

  /** 去重后的原始分组串（trim 后非空） */
  async allGroupsUnProcessed(): Promise<string[]> {
    return await this.scalarList(
      `select distinct \`group\` from ${REPLACE_RULE_TABLE} where trim(\`group\`) <> ''`,
      this.emptyArgs());
  }

  /** 全部规则（@get:Query all） */
  async all(): Promise<ReplaceRuleRow[]> {
    return await this.flowAll();
  }

  /** 启用中的规则（正文/标题替换的执行集） */
  async allEnabled(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE isEnabled = 1 ORDER BY sortOrder ASC`, this.emptyArgs());
  }

  /** 未分组规则（@get:Query noGroup，注意与 flowNoGroup 的 SQL 略有差异：只认 null / ''） */
  async noGroup(): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `select * from ${REPLACE_RULE_TABLE} where \`group\` is null or \`group\` = ''`, this.emptyArgs());
  }

  /** 最小序号；无数据 0 */
  async minOrder(): Promise<number> {
    return await this.scalarNum(`SELECT MIN(sortOrder) FROM ${REPLACE_RULE_TABLE}`, this.emptyArgs());
  }

  /** 最大序号 */
  async maxOrder(): Promise<number> {
    return await this.scalarNum(`SELECT MAX(sortOrder) FROM ${REPLACE_RULE_TABLE}`, this.emptyArgs());
  }

  /** 未启用条数：`COUNT(*) - SUM(isEnabled)`（Kotlin summary） */
  async summary(): Promise<number> {
    return await this.scalarNum(
      `SELECT COUNT(*) - SUM(isEnabled) FROM ${REPLACE_RULE_TABLE}`, this.emptyArgs());
  }

  // ── 单条/多条读 ──

  /** 按 id 取规则 */
  async findById(id: number): Promise<ReplaceRuleRow | null> {
    return await this.selectOne(
      `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE id = ?`, [id], (rs, idx) => this.readRule(rs, idx));
  }

  /** 按一批 id 取规则（Kotlin findByIds，vararg → 数组入参） */
  async findByIds(ids: number[]): Promise<ReplaceRuleRow[]> {
    if (ids.length === 0) {
      return [];
    }
    const sql = `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE id in (${inMarks(ids.length)})`;
    const args: Array<relationalStore.ValueType> = [];
    for (let i = 0; i < ids.length; i++) {
      args.push(ids[i]);
    }
    return await this.queryRules(sql, args);
  }

  /** 按一批 id 取规则（Kotlin getByIds，Set 入参） */
  async getByIds(ids: number[]): Promise<ReplaceRuleRow[]> {
    return await this.findByIds(ids);
  }

  /** 正文替换的启用规则：限定书名或书源名（scope 为空视为全部），并排除 excludeScope */
  async findEnabledByContentScope(name: string, origin: string): Promise<ReplaceRuleRow[]> {
    const sql = `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE isEnabled = 1 and scopeContent = 1` +
      " AND (scope LIKE '%' || ? || '%' or scope LIKE '%' || ? || '%' or scope is null or scope = '')" +
      " and (excludeScope is null or (excludeScope not LIKE '%' || ? || '%'" +
      " and excludeScope not LIKE '%' || ? || '%'))" +
      ' order by sortOrder';
    return await this.queryRules(sql, [name, origin, name, origin]);
  }

  /** 标题替换的启用规则（同上的 scopeTitle 版本） */
  async findEnabledByTitleScope(name: string, origin: string): Promise<ReplaceRuleRow[]> {
    const sql = `SELECT * FROM ${REPLACE_RULE_TABLE} WHERE isEnabled = 1 and scopeTitle = 1` +
      " AND (scope LIKE '%' || ? || '%' or scope LIKE '%' || ? || '%' or scope is null or scope = '')" +
      " and (excludeScope is null or (excludeScope not LIKE '%' || ? || '%'" +
      " and excludeScope not LIKE '%' || ? || '%'))" +
      ' order by sortOrder';
    return await this.queryRules(sql, [name, origin, name, origin]);
  }

  /** 分组模糊包含 */
  async getByGroup(group: string): Promise<ReplaceRuleRow[]> {
    return await this.queryRules(
      `select * from ${REPLACE_RULE_TABLE} where \`group\` like '%' || ? || '%'`, [group]);
  }

  // ── 写 ──

  /**
   * 批量插入/覆盖，返回落库后的 id 列表（对齐 Kotlin `@Insert(REPLACE) fun insert(...): List<Long>`）。
   * id > 0 时按显式 id 写入，id = 0 时留给库自增，再把 `last_insert_rowid()` 回填给返回值。
   */
  async insert(...replaceRules: ReplaceRuleRow[]): Promise<number[]> {
    const ids: number[] = [];
    for (let i = 0; i < replaceRules.length; i++) {
      const rule = replaceRules[i];
      const values = this.toValues(rule);
      if (rule.id > 0) {
        const args: Array<relationalStore.ValueType> = [rule.id];
        for (let j = 0; j < values.length; j++) {
          args.push(values[j]);
        }
        await this.exec(INSERT_WITH_ID_SQL, args);
        ids.push(rule.id);
      } else {
        await this.exec(INSERT_SQL, values);
        const newId = await this.scalarNum('select last_insert_rowid()', this.emptyArgs());
        ids.push(newId);
      }
    }
    return ids;
  }

  /** 批量整行更新（按 id 定位，对齐 Room @Update） */
  async update(...replaceRules: ReplaceRuleRow[]): Promise<void> {
    for (let i = 0; i < replaceRules.length; i++) {
      const values = this.toValues(replaceRules[i]);
      const args: Array<relationalStore.ValueType> = [];
      for (let j = 0; j < values.length; j++) {
        args.push(values[j]);
      }
      args.push(replaceRules[i].id);
      await this.exec(UPDATE_SQL, args);
    }
  }

  /** 批量删除（按 id，对齐 Room @Delete） */
  async delete(...replaceRules: ReplaceRuleRow[]): Promise<void> {
    const ids: number[] = [];
    for (let i = 0; i < replaceRules.length; i++) {
      ids.push(replaceRules[i].id);
    }
    await this.deleteByIds(ids);
  }

  /** 按 id 批量删除（Kotlin `DELETE FROM replace_rules WHERE id IN (:ids)`） */
  async deleteByIds(ids: number[]): Promise<void> {
    if (ids.length === 0) {
      return;
    }
    const sql = `DELETE FROM ${REPLACE_RULE_TABLE} WHERE id IN (${inMarks(ids.length)})`;
    const args: Array<relationalStore.ValueType> = [];
    for (let i = 0; i < ids.length; i++) {
      args.push(ids[i]);
    }
    await this.exec(sql, args);
  }

  /** 启用/禁用单条 */
  async updateEnabled(id: number, enabled: boolean): Promise<void> {
    await this.exec(
      `UPDATE ${REPLACE_RULE_TABLE} SET isEnabled = ? WHERE id = ?`, [boolValue(enabled), id]);
  }

  /** 启用/禁用一批（Kotlin updateEnabled(ids: List<Long>, enabled)） */
  async updateEnabledBatch(ids: number[], enabled: boolean): Promise<void> {
    if (ids.length === 0) {
      return;
    }
    const args: Array<relationalStore.ValueType> = [boolValue(enabled)];
    for (let i = 0; i < ids.length; i++) {
      args.push(ids[i]);
    }
    const sql = `UPDATE ${REPLACE_RULE_TABLE} SET isEnabled = ? WHERE id IN (${inMarks(ids.length)})`;
    await this.exec(sql, args);
  }

  /** 全部启用/禁用（Kotlin enableAll） */
  async enableAll(enable: boolean): Promise<void> {
    await this.exec(`UPDATE ${REPLACE_RULE_TABLE} SET isEnabled = ?`, [boolValue(enable)]);
  }

  /** 改排序序号 */
  async updateOrder(id: number, order: number): Promise<void> {
    await this.exec(`UPDATE ${REPLACE_RULE_TABLE} SET sortOrder = ? WHERE id = ?`, [order, id]);
  }

  /**
   * 按列表顺序重排（Kotlin @Transaction updateAllOrders：第 i 条序号 = i + 1）。
   * 这里逐条执行、不自己开事务 —— 调用方需要原子性时用 RdbStore 事务包住。
   */
  async updateAllOrders(rules: ReplaceRuleRow[]): Promise<void> {
    for (let i = 0; i < rules.length; i++) {
      await this.updateOrder(rules[i].id, i + 1);
    }
  }

  /** 把指定分组名下的规则改回未分组（`group = NULL`） */
  async clearGroups(groups: string[]): Promise<void> {
    if (groups.length === 0) {
      return;
    }
    const args: Array<relationalStore.ValueType> = [];
    for (let i = 0; i < groups.length; i++) {
      args.push(groups[i]);
    }
    const sql = `UPDATE ${REPLACE_RULE_TABLE} SET \`group\` = NULL WHERE \`group\` IN (${inMarks(groups.length)})`;
    await this.exec(sql, args);
  }

  // ── 分组聚合（Kotlin 默认方法） ──

  /** 拆分多值分组串 + 去重 + 中文排序 */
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

  /** 所有分组（Kotlin allGroups()） */
  async allGroups(): Promise<string[]> {
    return this.dealGroups(await this.allGroupsUnProcessed());
  }

  /** 所有分组（Kotlin flowGroups() → Promise） */
  async flowGroups(): Promise<string[]> {
    return this.dealGroups(await this.flowGroupsUnProcessed());
  }

  /** 内部：跑一条规则查询 SQL */
  private async queryRules(sql: string, args: Array<relationalStore.ValueType>): Promise<ReplaceRuleRow[]> {
    return await this.selectList(sql, args, (rs, idx) => this.readRule(rs, idx));
  }
}
