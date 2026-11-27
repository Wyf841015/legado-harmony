/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/RegexCastGroup.kt（1545 字节）
 * 表：regex_cast_groups（DDL 见 data/db/Schema.ets → SQL_CREATE_REGEX_CAST_GROUP）
 *
 * 正则角色的分组：与角色声音池 / 背景音乐池的分组**同一种形状**（可嵌套的文件夹树），
 * 列表交互（折叠、拖动排序、组开关）走同一套部件，所以字段与
 * core/VoicePoolEntities.ets 的 VoicePoolGroup 完全一致：
 *   · parentId 空串 = 根层
 *   · order 是同一父级下的手动顺序
 *   · enabled 关掉 = 整棵子树停用（停用链在拉平目录时算 usable）
 * 被 RegexCastRule.groupId 引用。
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · 主键 id 上游是 String（schema 也是 TEXT），保持 string
 *   · Long → number；Boolean → boolean
 *
 * 本文件零 import。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 根层分组 id：parentId 为它表示「没有父分组」 */
export const REGEX_CAST_GROUP_ROOT_ID: string = '';

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v: ESObject = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取数值字段（Int / Long）；缺失/类型不符 → def */
function readNum(o: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = o[key];
  return typeof v === 'number' ? Math.round(v as number) : def;
}

/** 取布尔字段；兼容 SQLite 的 0/1 与 "1"/"true" */
function readBool(o: Record<string, ESObject>, key: string, def: boolean): boolean {
  const v: ESObject = o[key];
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  if (typeof v === 'number') {
    return (v as number) !== 0;
  }
  if (typeof v === 'string') {
    const s: string = (v as string).trim().toLowerCase();
    return s === 'true' || s === '1';
  }
  return def;
}

/* ══════════════════════════ 实体 ══════════════════════════ */

/** 正则角色的一个分组（可嵌套，行为等同文件夹） */
export class RegexCastGroup {
  /** 主键（String） */
  id: string = '';

  /** 组名（同一父级下唯一，由唯一索引 (parentId, name) 保证） */
  name: string = '';

  /** 父分组 id；REGEX_CAST_GROUP_ROOT_ID('') = 根层 */
  parentId: string = REGEX_CAST_GROUP_ROOT_ID;

  /** 父级内手动顺序（长按拖动排序回写这里） */
  order: number = 0;

  /** 组开关：关掉 = 整棵子树停用（规则本身不动，只是不再进候选） */
  enabled: boolean = true;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否是根层分组 */
  isRoot(): boolean {
    return this.parentId.length === 0;
  }

  /** 是否是 parentId 所指分组的直接子组（'' = 找根层） */
  isChildOf(parentId: string): boolean {
    return this.parentId === parentId;
  }

  /** 唯一索引对应的键串 `parentId|name`（同级重名判重） */
  identityKey(): string {
    return `${this.parentId}|${this.name}`;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): RegexCastGroup {
    const r: RegexCastGroup = new RegexCastGroup();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.id = readStr(o, 'id', r.id);
      r.name = readStr(o, 'name', r.name);
      r.parentId = readStr(o, 'parentId', r.parentId);
      r.order = readNum(o, 'order', r.order);
      r.enabled = readBool(o, 'enabled', r.enabled);
      r.createdAt = readNum(o, 'createdAt', r.createdAt);
      r.updatedAt = readNum(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new RegexCastGroup();
    }
    return r;
  }

  /** 序列化（键顺序 = 字段声明顺序，全部原始值） */
  toJson(): string {
    return JSON.stringify(this);
  }
}
