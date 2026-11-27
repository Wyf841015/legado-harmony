/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/DictRule.kt（1358 B）
 * 差异：
 *   · Room @Entity(tableName = "dictRules") → relationalStore 表 dictRules
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_DICT_RULE：五列，字段与列**逐列对应**
 *   · 主键是业务字段 **name**（不是自增 id），与上游 @PrimaryKey var name 一致；同名规则覆盖
 *   · Kotlin `suspend fun search(word)` 依赖 AnalyzeUrl / AnalyzeRule → **不搬进 core**：
 *     core 是纯数据层，解析/请求属 rule/ 与 net/ 的职责。这里只保留
 *     `useBodyAsResult()` 这类不依赖 IO 的判定，取词结果由 rule 层组装。
 *   · enabled → 布尔列（Room INTEGER 0/1）；sortNumber 小的先查
 *   · Kotlin equals/hashCode 比 name → hasSameKey()
 */

/** 表名。与 legado Room @Entity(tableName = "dictRules") 一致（驼峰表名） */
export const DICT_RULE_TABLE: string = 'dictRules';

/** 字典规则：点词查词时用哪套「取词 URL + 解析规则」 */
export class DictRule {
  /** **主键**：规则名（用户可读的唯一标识） */
  name: string = '';

  /** 取词 URL 规则（legado 语法，支持 `{{key}}` / @js 等，由 rule 层解析） */
  urlRule: string = '';

  /** 取词结果解析规则；'' = 直接把响应体当结果返回（对应上游 showRule.isBlank() 分支） */
  showRule: string = '';

  /** 是否启用 */
  enabled: boolean = true;

  /** 排序号，越小越优先出现在查词菜单里 */
  sortNumber: number = 0;

  /** 是否「直接用响应体作为结果」（上游：showRule 为空时返回 body） */
  useBodyAsResult(): boolean {
    return this.showRule.trim().length === 0;
  }

  /** 展示名（当前与 name 同值，保留方法以便后续加「名称 (域名)」这类格式） */
  displayName(): string {
    return this.name;
  }

  /** 等价于 Kotlin equals()/hashCode()：只比 name */
  hasSameKey(other: DictRule): boolean {
    return this.name === other.name;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): DictRule {
    const dictRule = new DictRule();
    dictRule.name = this.name;
    dictRule.urlRule = this.urlRule;
    dictRule.showRule = this.showRule;
    dictRule.enabled = this.enabled;
    dictRule.sortNumber = this.sortNumber;
    return dictRule;
  }

  /** 序列化成本实体的 JSON（跨页传参 / AppStorage） */
  dictRuleToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（跨页传参/本地缓存的 JSON 可能被旧版本写坏） */
  static dictRuleFromJson(json: string): DictRule | null {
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
    const dictRule = new DictRule();
    if (typeof obj.name === 'string') {
      dictRule.name = obj.name as string;
    }
    if (typeof obj.urlRule === 'string') {
      dictRule.urlRule = obj.urlRule as string;
    }
    if (typeof obj.showRule === 'string') {
      dictRule.showRule = obj.showRule as string;
    }
    if (typeof obj.enabled === 'boolean') {
      dictRule.enabled = obj.enabled as boolean;
    }
    if (typeof obj.sortNumber === 'number') {
      dictRule.sortNumber = obj.sortNumber as number;
    }
    return dictRule;
  }
}
