/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/RuleSub.kt（665 字节）
 * 表：ruleSubs（见 data/db/Schema.ets 的 SQL_CREATE_RULE_SUB，7 列，主键 id）
 *
 * 用途：**规则订阅源** —— 一个远程 URL（书源合集 / 订阅源合集 / 替换规则合集）的登记项，
 * 记录它的类型、是否自动更新、上次更新时间。真正的规则内容仍存在各自的表里
 * （book_sources / rssSources / replace_rules），本表只管「从哪同步、什么时候同步过」。
 *
 * 差异（逐条对照 Kotlin）：
 *   · Room @Entity + data class → 普通 class，无参 + 字段全默认值
 *   · 主键 `id: Long = System.currentTimeMillis()` → `id: number = 0`，
 *     由调用方 ensureId(now) 补（实体层不读系统时间，保持可测）
 *   · `update: Long = System.currentTimeMillis()`（列名 update 是 SQL 关键字，建表已加反引号）
 *     → 同名字段 `update`，默认 0 并由调用方按需赋值
 *   · `autoUpdate: Boolean` → boolean（列是 INTEGER，0/1；DAO 层做转换）
 *   · Kotlin `object RuleSubType { const val ... }` → 导出的 number 常量 + 判定方法
 *   · 全字段基本类型，无数组/Map 列
 *   · `xxxToJson()` + `static xxxFromJson()`：备份导出 / 跨页传参
 *
 * 本文件零 import。
 */

// ═══════════════════════ 订阅类型（type 列），对应 Kotlin object RuleSubType ═══════════════════════

/** 书源 */
export const RULE_SUB_TYPE_BOOK_SOURCE: number = 0;
/** 订阅源（RSS） */
export const RULE_SUB_TYPE_RSS_SOURCE: number = 1;
/** 替换规则 */
export const RULE_SUB_TYPE_REPLACE_RULE: number = 2;
/** 自动识别（按 URL 内容判断是上面哪一种） */
export const RULE_SUB_TYPE_AUTO: number = 3;

/** 全部合法类型；AUTO 只在「导入时」有意义，落库前应被识别成具体类型 */
export const ALL_RULE_SUB_TYPES: number[] = [
  RULE_SUB_TYPE_BOOK_SOURCE,
  RULE_SUB_TYPE_RSS_SOURCE,
  RULE_SUB_TYPE_REPLACE_RULE,
  RULE_SUB_TYPE_AUTO
];

/** 从 JSON 对象里取字符串；缺失/类型不符返回 '' */
function readStr(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  return typeof v === 'string' ? v as string : '';
}

/** 取数值；缺失/类型不符返回 def */
function readNum(obj: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = obj[key];
  return typeof v === 'number' ? v as number : def;
}

/** 取布尔（兼容 0/1 整数写法）；缺失/类型不符返回 def */
function readBool(obj: Record<string, ESObject>, key: string, def: boolean): boolean {
  const v: ESObject = obj[key];
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  if (typeof v === 'number') {
    return (v as number) !== 0;
  }
  return def;
}

/**
 * 规则订阅源。
 */
export class RuleSub {
  /** 主键（上游默认当前毫秒时间戳；这里默认 0，写入前调 ensureId） */
  id: number = 0;

  /** 展示名 */
  name: string = '';

  /** 订阅地址（http/https） */
  url: string = '';

  /** 类型，见 RULE_SUB_TYPE_* */
  type: number = RULE_SUB_TYPE_BOOK_SOURCE;

  /** 手动排序号，小的在前 */
  customOrder: number = 0;

  /** 是否随「刷新订阅」自动拉取 */
  autoUpdate: boolean = false;

  /** 上次成功同步的时间（毫秒）；0 = 从未同步 */
  update: number = 0;

  /** 主键为空时用给定时间戳补上（等价 Kotlin 默认值 System.currentTimeMillis()） */
  ensureId(nowMillis: number): void {
    if (this.id === 0) {
      this.id = nowMillis;
    }
  }

  /** 是否书源合集 */
  isBookSource(): boolean {
    return this.type === RULE_SUB_TYPE_BOOK_SOURCE;
  }

  /** 是否订阅源（RSS）合集 */
  isRssSource(): boolean {
    return this.type === RULE_SUB_TYPE_RSS_SOURCE;
  }

  /** 是否替换规则合集 */
  isReplaceRule(): boolean {
    return this.type === RULE_SUB_TYPE_REPLACE_RULE;
  }

  /** 是否还需识别类型（AUTO 只在导入阶段出现，长期停留说明导入没走完） */
  needsTypeDetect(): boolean {
    return this.type === RULE_SUB_TYPE_AUTO;
  }

  /** 是否从未同步过 */
  neverUpdated(): boolean {
    return this.update <= 0;
  }

  /**
   * 距上次同步是否已超过给定毫秒数。
   * 从未同步过恒 true；now 由调用方传入（实体层不读系统时间）。
   */
  isStale(nowMillis: number, maxAgeMillis: number): boolean {
    if (this.neverUpdated()) {
      return true;
    }
    return nowMillis - this.update >= maxAgeMillis;
  }

  /** 主键判等 */
  hasSameKey(other: RuleSub): boolean {
    return this.id === other.id;
  }

  /** 序列化成本实体的 JSON */
  ruleSubToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static ruleSubFromJson(json: string): RuleSub | null {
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
    const r = new RuleSub();
    r.id = readNum(obj, 'id', 0);
    r.name = readStr(obj, 'name');
    r.url = readStr(obj, 'url');
    r.type = readNum(obj, 'type', RULE_SUB_TYPE_BOOK_SOURCE);
    r.customOrder = readNum(obj, 'customOrder', 0);
    r.autoUpdate = readBool(obj, 'autoUpdate', false);
    r.update = readNum(obj, 'update', 0);
    return r;
  }

  /** 批量解析（JSON 数组字符串 → 列表；脏元素跳过，整体脏则空数组） */
  static ruleSubListFromJson(json: string): RuleSub[] {
    const out: RuleSub[] = [];
    if (json.trim().length === 0) {
      return out;
    }
    try {
      const parsed: ESObject = JSON.parse(json) as ESObject;
      if (!Array.isArray(parsed)) {
        return out;
      }
      const items: ESObject[] = parsed as ESObject[];
      for (let i: number = 0; i < items.length; i++) {
        const one: RuleSub | null = RuleSub.ruleSubFromJson(
          JSON.stringify(items[i] as Record<string, ESObject>)
        );
        if (one !== null) {
          out.push(one);
        }
      }
    } catch (e) {
      return out;
    }
    return out;
  }
}
