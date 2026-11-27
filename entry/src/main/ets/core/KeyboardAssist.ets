/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/KeyboardAssist.kt（520 字节）
 * 表：keyboardAssists（见 data/db/Schema.ets 的 SQL_CREATE_KEYBOARD_ASSIST）
 * 主键：**(type, key) 联合**（上游 @Entity(tableName = "keyboardAssists", primaryKeys = ["type", "key"])）
 * 索引：无
 *
 * 用途：小工具 —— 自定义键盘的快捷输入按钮。
 * `key` 是按钮标签（也参与主键），`value` 是点下去插入到输入框的文本，
 * `serialNo` 决定同一 type 内的展示顺序；`type` 是分组，上游**没有**为它定义常量枚举
 * （建表默认 0，DAO 只按 type 过滤排序），所以本层也不编语义，原样透传。
 *
 * 差异（逐条对照 Kotlin）：
 *   · Room @Entity + @Parcelize data class → 普通 class，无参 + 字段全默认值
 *   · 联合主键 (type, key) 不是自增 id —— 本类**没有** id 字段；判等用 hasSameKey() / compositeKey()
 *   · Room 的 ColumnInfo(defaultValue = ...) 只是列默认值，本层照样给 Java 侧同款默认值
 *     （type 0 / key '' / value '' / serialNo 0）
 *   · Kotlin 有非空约束（key、value 没有 `?`）—— 本类同样不给 undefined：
 *     反序列化缺字段时保留 ''，避免「插入了空格子」的行流进键盘
 *   · 全字段基本类型，无数组/Map 列
 *   · `xxxToJson()` + `static xxxFromJson()`：备份导出（上游 Backup 里就是 keyboardAssists.json）
 *     与跨页传参
 *
 * 本文件零 import。
 */

/** 联合主键视图（非表列）：一个快捷输入项的身份 */
export interface KeyboardAssistKey {
  type: number;
  key: string;
}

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

/**
 * 键盘快捷输入项（同一 type 内按 serialNo 升序展示）。
 */
export class KeyboardAssist {
  /** 分组类型（上游未定义常量，原样透传）—— 主键第 1 列，列默认 0 */
  type: number = 0;

  /** 按钮标签 —— 主键第 2 列，列默认 '' */
  key: string = '';

  /** 点下去插入输入框的文本，列默认 '' */
  value: string = '';

  /** 排序号，同 type 内小的在前，列默认 0 */
  serialNo: number = 0;

  /** 联合主键视图 */
  compositeKeyObj(): KeyboardAssistKey {
    const k: KeyboardAssistKey = { type: this.type, key: this.key };
    return k;
  }

  /** 可直接当 Map 键的复合串（\u0001 分隔，避免 key 里含分隔符撞车） */
  compositeKey(): string {
    return `${this.type}\u0001${this.key}`;
  }

  /** 两列联合主键判等 */
  hasSameKey(other: KeyboardAssist): boolean {
    return this.type === other.type && this.key === other.key;
  }

  /**
   * 是否有效（有标签 + 有插入内容；空 value 的按钮点下去什么都不会发生）。
   * 标签只判长度**不 trim**：空格键按钮的标签就是一个空格，trim 掉会被判成无效。
   */
  isUsable(): boolean {
    return this.key.length > 0 && this.value.length > 0;
  }

  /** 序列化成本实体的 JSON */
  keyboardAssistToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static keyboardAssistFromJson(json: string): KeyboardAssist | null {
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
    const a = new KeyboardAssist();
    a.type = readNum(obj, 'type', 0);
    a.key = readStr(obj, 'key');
    a.value = readStr(obj, 'value');
    a.serialNo = readNum(obj, 'serialNo', 0);
    return a;
  }

  /** 批量解析（JSON 数组字符串 → 列表；脏元素跳过，整体脏则空数组） */
  static keyboardAssistListFromJson(json: string): KeyboardAssist[] {
    const out: KeyboardAssist[] = [];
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
        const one: KeyboardAssist | null = KeyboardAssist.keyboardAssistFromJson(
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

  /**
   * 按 serialNo 升序排序（同号按 key 字典序，保证渲染顺序稳定）。
   * 原地排序并返回入参，便于链式调用。
   */
  static sortBySerialNo(list: KeyboardAssist[]): KeyboardAssist[] {
    list.sort((a: KeyboardAssist, b: KeyboardAssist) => {
      if (a.serialNo !== b.serialNo) {
        return a.serialNo - b.serialNo;
      }
      return a.key < b.key ? -1 : (a.key > b.key ? 1 : 0);
    });
    return list;
  }
}
