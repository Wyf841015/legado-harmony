/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/ReplaceRule.kt（3301 B）
 * 差异：
 *   · Room @Entity(tableName = "replace_rules") → relationalStore 表 replace_rules
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_REPLACE_RULE，本文件字段与列**逐列对应**
 *   · @Parcelize / Parcelable → 普通 class（ArkTS 无 parcelize）
 *   · 主键 id 是 SQLite AUTOINCREMENT 列：上游 Kotlin 默认值 System.currentTimeMillis()
 *     且 autoGenerate = true；这里沿用 data/dao/ReplaceRuleDao.ets 已确立的约定 ——
 *     **id = 0 表示「交给数据库自增」，非 0 表示按显式 id 写入**。
 *     上游允许同名规则（业务上靠 name + group 区分，没有唯一索引），所以主键不能换成业务字段。
 *   · Kotlin `@ColumnInfo(name = "sortOrder") var order` → 字段名直接叫 sortOrder：
 *     `order` 是 SQL 关键字，列名先行，字段名与列名保持一致，省掉一层映射
 *   · group / scope / excludeScope: String? → string，'' 等价于上游 null（与 DAO 里的读写口径一致）
 *   · 布尔列沿用 Room 的 INTEGER 0/1 语义（isEnabled / isRegex / scopeTitle / scopeContent）
 *   · `val regex: Regex by lazy`（@Transient，不入库）→ compileRegex()：不缓存、不进 JSON，
 *     保证 xxxToJson() 的输出只有表列。（缓存由规则引擎自己持有）
 *   · Kotlin equals/hashCode 只比 id → hasSameKey()
 *   · 不 implements core/BookChapter.ChapterReplaceRule：实体之间不互相 import（避免循环依赖）。
 *     DAO 层让 ReplaceRuleRow implements 该接口即可；本类字段名与其完全一致，可逐字段赋值切换。
 *
 * 切换提示（给 data/dao/ReplaceRuleDao.ets 的改造者）：
 *   本文件导出的 REPLACE_RULE_TABLE / REPLACE_RULE_DEFAULT_TIMEOUT 与 DAO 里的同名常量**值相同**。
 *   把 ReplaceRuleRow 换成 import 本实体时，请删掉 DAO 里的那两份本地声明，否则同文件内同名导入会冲突。
 *   字段名（含 group/scope/excludeScope/sortOrder）与 ReplaceRuleRow 逐一对应，可直接赋值互转。
 */

/** 表名。与 legado Room @Entity(tableName = "replace_rules") 一致（下划线风格，别改） */
export const REPLACE_RULE_TABLE: string = 'replace_rules';

/** 正则超时默认值（毫秒），对应 Kotlin getValidTimeoutMillisecond() 里的 3000L */
export const REPLACE_RULE_DEFAULT_TIMEOUT: number = 3000;

/** 新建规则的默认排序值 = Kotlin Int.MIN_VALUE（排在最后，等 updateAllOrders 重排） */
export const REPLACE_RULE_MIN_SORT_ORDER: number = -2147483648;

/**
 * 列表型文本列的分隔符。与 core/BookSource.GROUP_SPLIT_REGEX 同一口径，
 * 但本文件不 import 它（实体互不依赖），因此在此处单独声明一份。
 */
const REPLACE_RULE_LIST_SPLIT: RegExp = /[,，;；]/;

/**
 * 替换净化规则：把正文/标题里的一段内容按正则或纯文本替换掉。
 * 表格顺序 = DDL 列顺序，便于对照 Schema.ets 逐列核对。
 */
export class ReplaceRule {
  /** **主键**（AUTOINCREMENT）。0 = 未落库（交给数据库自增），非 0 = 显式 id */
  id: number = 0;

  /** 规则名 */
  name: string = '';

  /** 分组（逗号分隔多值），'' 等价于上游 null */
  group: string = '';

  /** 被替换内容；isRegex = true 时是正则 */
  pattern: string = '';

  /** 替换为 */
  replacement: string = '';

  /** 作用范围（书名 / 书源 URL 的子串，逗号分隔），'' 等价于 null = 不限制 */
  scope: string = '';

  /** 作用于章节标题 */
  scopeTitle: boolean = false;

  /** 作用于正文 */
  scopeContent: boolean = true;

  /** 排除范围（书名 / 书源 URL 的子串，逗号分隔），命中则本条不生效 */
  excludeScope: string = '';

  /** 是否启用（执行出错时会被置 false 回写） */
  isEnabled: boolean = true;

  /** true = 按正则替换，false = 纯文本替换 */
  isRegex: boolean = true;

  /** 正则超时（毫秒）；<= 0 时按 getValidTimeoutMillisecond() 回退 3000 */
  timeoutMillisecond: number = REPLACE_RULE_DEFAULT_TIMEOUT;

  /** 排序号（列名 sortOrder，Kotlin 属性名 order）；越小越先执行 */
  sortOrder: number = REPLACE_RULE_MIN_SORT_ORDER;

  // ── 派生访问 ──

  /** 对应 Kotlin getDisplayNameGroup()：「名称 (分组)」，无分组时只有名称 */
  getDisplayNameGroup(): string {
    if (this.group.trim().length === 0) {
      return this.name;
    }
    return `${this.name} (${this.group})`;
  }

  /** 生效的正则超时，对应 Kotlin getValidTimeoutMillisecond() */
  getValidTimeoutMillisecond(): number {
    if (this.timeoutMillisecond <= 0) {
      return REPLACE_RULE_DEFAULT_TIMEOUT;
    }
    return this.timeoutMillisecond;
  }

  /**
   * 编译正则，对应 Kotlin 的 `val regex by lazy`。
   * 非正则规则 / 空 pattern / 语法错误都返回 null（不抛异常，调用方按 null 跳过）。
   *
   * Java 允许 `(?m) (?s) (?i)` 这类内联标志前缀，JS 不支持 → 这里把它们剥出来转成 flags。
   * 其余 Java 专有语法（如 `\p{Han}` 之外的 POSIX 类）仍可能编译失败，届时返回 null。
   */
  /**
   * ⚠️ 注意：本方法不带 `g` 标志（flags 只有 m/s/i），`String.replace` 只替换第一处。
   * 正文/标题净化的实际路径**不调用本方法**：
   *   · 正文 → viewmodel/ReadBookViewModel.compileRuleRegex()（强制 flags='g'）
   *   · 标题 → BookChapter.ets L478 `new RegExp(rule.pattern, 'g')`
   * 本方法保留仅为实体自洽（Kotlin regex by lazy 对应物），当前 ETS 源码零调用。
   * 若要让正文支持「一条规则替换多处」，改的是 ReadBookViewModel 那处，别改这里。
   */
  compileRegex(): RegExp | null {
    if (!this.isRegex || this.pattern.length === 0) {
      return null;
    }
    let body: string = this.pattern;
    let flags: string = '';
    while (body.length > 4 && body.startsWith('(?') && body.charAt(3) === ')') {
      const f: string = body.charAt(2);
      if (f !== 'm' && f !== 's' && f !== 'i') {
        break;
      }
      if (!flags.includes(f)) {
        flags += f;
      }
      body = body.substring(4);
    }
    try {
      return new RegExp(body, flags);
    } catch (e) {
      return null;
    }
  }

  /**
   * 对应 Kotlin isValid()：pattern 非空、正则能编译、且不以裸 `|` 结尾
   * （以 `|` 结尾能编译但匹配时会超时，上游同样判为非法）。
   */
  isValid(): boolean {
    if (this.pattern.length === 0) {
      return false;
    }
    if (this.isRegex) {
      if (this.compileRegex() === null) {
        return false;
      }
      if (this.pattern.endsWith('|') && !this.pattern.endsWith('\\|')) {
        return false;
      }
    }
    return true;
  }

  /** 作用范围是否命中（SQL：scope LIKE '%name%' or LIKE '%origin%' or scope is null/''） */
  matchesScope(bookName: string, bookOrigin: string): boolean {
    if (this.scope.length === 0) {
      return true;
    }
    if (bookName.length === 0 && bookOrigin.length === 0) {
      // SQL 语义：LIKE '%%' 恒真
      return true;
    }
    if (bookName.length > 0 && this.scope.includes(bookName)) {
      return true;
    }
    return bookOrigin.length > 0 && this.scope.includes(bookOrigin);
  }

  /** 排除范围是否命中（SQL：excludeScope not LIKE '%name%' and not LIKE '%origin%'） */
  isExcludedByScope(bookName: string, bookOrigin: string): boolean {
    if (this.excludeScope.length === 0) {
      return false;
    }
    if (bookName.length > 0 && this.excludeScope.includes(bookName)) {
      return true;
    }
    return bookOrigin.length > 0 && this.excludeScope.includes(bookOrigin);
  }

  /** 等价于 DAO findEnabledByTitleScope(name, origin) 的单行判定 */
  appliesToTitle(bookName: string, bookOrigin: string): boolean {
    return this.isEnabled && this.scopeTitle
      && this.matchesScope(bookName, bookOrigin)
      && !this.isExcludedByScope(bookName, bookOrigin);
  }

  /** 等价于 DAO findEnabledByContentScope(name, origin) 的单行判定 */
  appliesToContent(bookName: string, bookOrigin: string): boolean {
    return this.isEnabled && this.scopeContent
      && this.matchesScope(bookName, bookOrigin)
      && !this.isExcludedByScope(bookName, bookOrigin);
  }

  /** 分组列表（按 , ， ; ； 切分，去空白、去空项） */
  groupList(): string[] {
    const out: string[] = [];
    const parts: string[] = this.group.split(REPLACE_RULE_LIST_SPLIT);
    for (let i = 0; i < parts.length; i++) {
      const s: string = parts[i].trim();
      if (s.length > 0) {
        out.push(s);
      }
    }
    return out;
  }

  /** 作用范围列表（切分规则同 groupList） */
  scopeList(): string[] {
    const out: string[] = [];
    const parts: string[] = this.scope.split(REPLACE_RULE_LIST_SPLIT);
    for (let i = 0; i < parts.length; i++) {
      const s: string = parts[i].trim();
      if (s.length > 0) {
        out.push(s);
      }
    }
    return out;
  }

  /** 等价于 Kotlin equals()/hashCode()：只比主键 id */
  hasSameKey(other: ReplaceRule): boolean {
    return this.id === other.id;
  }

  /** 拷贝（全字段都是基本类型，逐字段复制即为深拷） */
  clone(): ReplaceRule {
    const r = new ReplaceRule();
    r.id = this.id;
    r.name = this.name;
    r.group = this.group;
    r.pattern = this.pattern;
    r.replacement = this.replacement;
    r.scope = this.scope;
    r.scopeTitle = this.scopeTitle;
    r.scopeContent = this.scopeContent;
    r.excludeScope = this.excludeScope;
    r.isEnabled = this.isEnabled;
    r.isRegex = this.isRegex;
    r.timeoutMillisecond = this.timeoutMillisecond;
    r.sortOrder = this.sortOrder;
    return r;
  }

  // ── JSON 往返（备份导出 / 规则分享 / 跨页传参） ──

  replaceRuleToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（备份文件里可能有旧版本/半截 JSON） */
  static replaceRuleFromJson(json: string): ReplaceRule | null {
    if (json.length === 0) {
      return null;
    }
    let obj: Record<string, ESObject>;
    try {
      obj = JSON.parse(json) as Record<string, ESObject>;
    } catch (e) {
      return null;
    }
    if (obj === null || obj === undefined) {
      return null;
    }
    const r = new ReplaceRule();
    if (typeof obj.id === 'number') {
      r.id = obj.id as number;
    }
    if (typeof obj.name === 'string') {
      r.name = obj.name as string;
    }
    if (typeof obj.group === 'string') {
      r.group = obj.group as string;
    }
    if (typeof obj.pattern === 'string') {
      r.pattern = obj.pattern as string;
    }
    if (typeof obj.replacement === 'string') {
      r.replacement = obj.replacement as string;
    }
    if (typeof obj.scope === 'string') {
      r.scope = obj.scope as string;
    }
    if (typeof obj.scopeTitle === 'boolean') {
      r.scopeTitle = obj.scopeTitle as boolean;
    }
    if (typeof obj.scopeContent === 'boolean') {
      r.scopeContent = obj.scopeContent as boolean;
    }
    if (typeof obj.excludeScope === 'string') {
      r.excludeScope = obj.excludeScope as string;
    }
    if (typeof obj.isEnabled === 'boolean') {
      r.isEnabled = obj.isEnabled as boolean;
    }
    if (typeof obj.isRegex === 'boolean') {
      r.isRegex = obj.isRegex as boolean;
    }
    if (typeof obj.timeoutMillisecond === 'number') {
      r.timeoutMillisecond = obj.timeoutMillisecond as number;
    }
    if (typeof obj.sortOrder === 'number') {
      r.sortOrder = obj.sortOrder as number;
    }
    return r;
  }
}
