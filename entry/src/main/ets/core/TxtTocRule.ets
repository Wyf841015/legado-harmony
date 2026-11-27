/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/TxtTocRule.kt（757 B）
 * 差异：
 *   · Room @Entity(tableName = "txtTocRules") → relationalStore 表 txtTocRules
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_TXT_TOC_RULE，本文件字段与列**逐列对应**
 *   · 主键 id 是 `INTEGER NOT NULL, PRIMARY KEY(id)`，**没有 AUTOINCREMENT**（与 replace_rules 不同）：
 *     上游默认 System.currentTimeMillis()。这里默认 0 表示「未落库」，写库前调 assignIdIfAbsent()
 *   · Gson @SerializedName(value = "chapterRule", alternate = ["rule"]) → txtTocRuleFromJson()
 *     同时接受新键 "chapterRule" 与旧备份的 "rule"
 *   · example: String? → string，'' 等价于上游 null
 *   · serialNumber 默认 -1（与上游同值）：内置规则集用 0 起的正数编号，
 *     -1 = 用户新建、尚未编号，写库时由数据层按顺序重排
 *   · enable → 布尔列（Room INTEGER 0/1）
 *   · Kotlin equals/hashCode 只比 id → hasSameKey()
 *
 * ⚠️ book/TxtParser.ets 里另有一份 `export interface TxtTocRule`（字段与本类完全一致，供解析器消费，
 *    并内联了 26 条内置规则）。core 是底层，不反向 import book/；接通数据层后应由 TxtParser
 *    改为 `import { TxtTocRule } from '../core/TxtTocRule'`（接口换类，字段名不用动）。
 *    本实体只承载**用户自定义规则**的落库。
 */

/** 表名。与 legado Room @Entity(tableName = "txtTocRules") 一致（驼峰表名，别改成下划线） */
export const TXT_TOC_RULE_TABLE: string = 'txtTocRules';

/** 未编号（用户新建、等待数据层重排），对应上游 TxtTocRule(serialNumber = -1) */
export const TXT_TOC_RULE_SERIAL_UNSET: number = -1;

/** TXT 目录规则（章节/分卷标题正则） */
export class TxtTocRule {
  /** **主键**。0 = 未落库，写库前调 assignIdIfAbsent() 取毫秒时间戳 */
  id: number = 0;

  /** 规则名（会原样回填进 TxtParseResult.usedRule） */
  name: string = '';

  /** 章节标题正则（Java/legado 语法，支持 (?m) 前缀与捕获组） */
  chapterRule: string = '';

  /** 分卷标题正则；'' = 不区分分卷 */
  volumeRule: string = '';

  /** 规则示例（仅展示用）；'' 等价于上游 null */
  example: string = '';

  /** 排序号，越小越优先尝试；TXT_TOC_RULE_SERIAL_UNSET(-1) = 待编号 */
  serialNumber: number = TXT_TOC_RULE_SERIAL_UNSET;

  /** 是否启用；关闭的规则不参与 selectRule() 的匹配 */
  enable: boolean = true;

  // ── 派生访问 ──

  /** 展示名：优先规则名，没起名时退化成章节正则的前 40 字 */
  displayName(): string {
    const n: string = this.name.trim();
    if (n.length > 0) {
      return n;
    }
    if (this.chapterRule.length <= 40) {
      return this.chapterRule;
    }
    return `${this.chapterRule.substring(0, 40)}…`;
  }

  /** 是否区分分卷 */
  hasVolumeRule(): boolean {
    return this.volumeRule.trim().length > 0;
  }

  /**
   * 保证主键非 0：未落库时用 nowMs（毫秒时间戳，语义同上游默认值）。
   * 返回最终使用的 id。同一毫秒内批量新建仍会撞键，调用方连号时请自行 nowMs + i。
   */
  assignIdIfAbsent(nowMs: number): number {
    if (this.id <= 0) {
      this.id = nowMs;
    }
    return this.id;
  }

  /** 等价于 Kotlin equals()/hashCode()：只比主键 id */
  hasSameKey(other: TxtTocRule): boolean {
    return this.id === other.id;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): TxtTocRule {
    const txtTocRule = new TxtTocRule();
    txtTocRule.id = this.id;
    txtTocRule.name = this.name;
    txtTocRule.chapterRule = this.chapterRule;
    txtTocRule.volumeRule = this.volumeRule;
    txtTocRule.example = this.example;
    txtTocRule.serialNumber = this.serialNumber;
    txtTocRule.enable = this.enable;
    return txtTocRule;
  }

  /** 序列化成本实体的 JSON（备份导入导出 / 跨页传参用） */
  txtTocRuleToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（旧备份里可能存着损坏/半截 JSON，不该让整个导入失败） */
  static txtTocRuleFromJson(json: string): TxtTocRule | null {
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
    const txtTocRule = new TxtTocRule();
    if (typeof obj.id === 'number') {
      txtTocRule.id = obj.id as number;
    }
    if (typeof obj.name === 'string') {
      txtTocRule.name = obj.name as string;
    }
    if (typeof obj.chapterRule === 'string') {
      txtTocRule.chapterRule = obj.chapterRule as string;
    }
    if (typeof obj.volumeRule === 'string') {
      txtTocRule.volumeRule = obj.volumeRule as string;
    }
    if (typeof obj.example === 'string') {
      txtTocRule.example = obj.example as string;
    }
    if (typeof obj.serialNumber === 'number') {
      txtTocRule.serialNumber = obj.serialNumber as number;
    }
    if (typeof obj.enable === 'boolean') {
      txtTocRule.enable = obj.enable as boolean;
    }
    // Gson @SerializedName(value = "chapterRule", alternate = ["rule"])：兼容旧备份里的 "rule" 键
    if (typeof obj.chapterRule !== 'string' && typeof obj.rule === 'string') {
      txtTocRule.chapterRule = obj.rule as string;
    }
    return txtTocRule;
  }
}
