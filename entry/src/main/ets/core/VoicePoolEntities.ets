/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/VoicePoolEntities.kt（3425 字节）
 *
 * 上游一个文件定义 **3 张表**，这里同样一个文件 3 个类（命名后缀区分，不去拆 3 个 .ets ——
 * 声音池的读链路永远是「组 + 池 + 成员」一起查，拆开只会让调用方多 import 两次）：
 *   1. VoicePoolGroup  → voice_pool_groups   可嵌套的分组（DDL: SQL_CREATE_VOICE_POOL_GROUP）
 *   2. VoicePool       → voice_pools         声音池（DDL: SQL_CREATE_VOICE_POOL）
 *   3. VoicePoolMember → voice_pool_members  池 ⇄ 音色 多对多（DDL: SQL_CREATE_VOICE_POOL_MEMBER）
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · 主键 id 上游是 String（`randomUUID` 那种），schema 里也是 TEXT，这里保持 string；
 *     VoicePoolMember 是复合主键 (poolId, voiceId)，没有自己的 id
 *   · Long → number；Boolean → boolean（SQLite 侧 INTEGER 0/1）
 *   · 上游 Kotlin 属性名 `order` → 保持同名（SQLite 里 `order` 需反引号，Schema 里已处理）
 *   · 组开关的语义照抄：关掉 = **整棵子树**不再作为「新建角色分配」的候选池，
 *     已建好的角色不动（只影响候选清单，不影响存量数据）
 *   · VoicePool.groupName 是旧版纯字符串分组，仅保留给备份/兼容读取；
 *     权威归属是 groupId → VoicePoolGroup。写入时应同步刷新 groupName，
 *     否则导出的备份会和当前分组背离（见 syncLegacyGroupName）
 *
 * 本文件零 import。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 根层分组 id：parentId / groupId 为它表示「没有父分组 / 未分组」 */
export const VOICE_POOL_ROOT_ID: string = '';

/** 默认声音池的种子名（首次使用时种子化；全部可删除，仅作初始数据） */
export const VOICE_POOL_DEFAULT_NAMES: string[] = [
  '男童', '女童', '男少年', '女少女', '男青年', '女青年',
  '男中年', '女中年', '男老年', '女老年', '卡通人物', '旁白', '其他'
];

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v: ESObject = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取数值字段（Int / Long）；缺失/类型不符 → def */
function readInt(o: Record<string, ESObject>, key: string, def: number): number {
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

/* ══════════════════════════ 1. 分组 ══════════════════════════ */

/**
 * 声音池分组：可嵌套（parentId 指回本表，VOICE_POOL_ROOT_ID = 根层），行为等同文件夹。
 *
 * 旧版是 voice_pools.groupName 那个纯字符串（只能一层、改名要全表改写），
 * 首次进入声音池页时由 VoicePoolStore 一次性升级成这里的行。
 */
export class VoicePoolGroup {
  /** 主键（String） */
  id: string = '';

  /** 组名（同一父级下唯一，由唯一索引 (parentId, name) 保证） */
  name: string = '';

  /** 父分组 id；VOICE_POOL_ROOT_ID('') = 根层 */
  parentId: string = VOICE_POOL_ROOT_ID;

  /** 同级内的手动顺序（长按拖动排序回写这里） */
  order: number = 0;

  /** 组开关：关掉后整棵子树（含子组里的池）都不再作为新建角色分配的候选池 */
  enabled: boolean = true;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否是根层分组 */
  isRoot(): boolean {
    return this.parentId.length === 0;
  }

  /** 树的边：本组是否是 parent 的直接子组（'' = 找根层） */
  isChildOf(parentId: string): boolean {
    return this.parentId === parentId;
  }

  /** 唯一索引对应的键串 `parentId|name`（同级重名判重） */
  identityKey(): string {
    return `${this.parentId}|${this.name}`;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): VoicePoolGroup {
    const r: VoicePoolGroup = new VoicePoolGroup();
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
      r.order = readInt(o, 'order', r.order);
      r.enabled = readBool(o, 'enabled', r.enabled);
      r.createdAt = readInt(o, 'createdAt', r.createdAt);
      r.updatedAt = readInt(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new VoicePoolGroup();
    }
    return r;
  }

  /** 序列化 */
  toJson(): string {
    return JSON.stringify(this);
  }
}

/* ══════════════════════════ 2. 声音池 ══════════════════════════ */

/**
 * 声音池：音色的粗分类集合（男童/女少女/卡通人物…），用户可增删改。
 *
 * 它是「分配角色」悬浮窗里那个「声音池」下拉的权威来源（只列启用的池），
 * 取代了旧版写死在代码里的 VoicePool 枚举。
 */
export class VoicePool {
  /** 主键（String） */
  id: string = '';

  /** 池名（全局唯一，由唯一索引 name 保证） */
  name: string = '';

  /** 所属分组 id（VoicePoolGroup.id）；VOICE_POOL_ROOT_ID = 未分组 */
  groupId: string = VOICE_POOL_ROOT_ID;

  /**
   * 旧版的分组**显示路径**（如 `女声/少女`），仅保留给备份与兼容读取。
   *
   * 权威归属已经是 groupId；写入时用 syncLegacyGroupName 同步刷新，
   * 别让两者长期背离 —— 否则导出的备份换了设备会分错组。
   */
  groupName: string = '';

  /** 分组内手动顺序（长按拖动排序回写这里） */
  order: number = 0;

  /** 是否启用（停用 = 不进候选清单，池内成员关系保留） */
  enabled: boolean = true;

  /** 种子默认池标记（仅信息用途，不影响删除） */
  isDefault: boolean = false;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否未分组 */
  isUngrouped(): boolean {
    return this.groupId.length === 0;
  }

  /** 能否作为候选池：池本身启用，且（若给了组开关）所属组也启用 */
  isCandidate(groupEnabled: boolean): boolean {
    return this.enabled && groupEnabled;
  }

  /** 刷新旧版分组显示路径（groupPath 由调用方按分组树拼好，如 `女声/少女`） */
  syncLegacyGroupName(groupPath: string): void {
    this.groupName = groupPath;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): VoicePool {
    const r: VoicePool = new VoicePool();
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
      r.groupId = readStr(o, 'groupId', r.groupId);
      r.groupName = readStr(o, 'groupName', r.groupName);
      r.order = readInt(o, 'order', r.order);
      r.enabled = readBool(o, 'enabled', r.enabled);
      r.isDefault = readBool(o, 'isDefault', r.isDefault);
      r.createdAt = readInt(o, 'createdAt', r.createdAt);
      r.updatedAt = readInt(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new VoicePool();
    }
    return r;
  }

  /** 序列化 */
  toJson(): string {
    return JSON.stringify(this);
  }
}

/* ══════════════════════════ 3. 池内成员 ══════════════════════════ */

/**
 * 音色 → 声音池归属（多对多，复合主键 poolId + voiceId）。
 *
 * 独立表而不给 read_aloud_voices 加列：音色行会被引擎同步 REPLACE 重建，
 * 成员关系必须与音色行的生命周期解耦，否则每次同步都会把归组信息冲掉。
 */
export class VoicePoolMember {
  /** 池 id（VoicePool.id） */
  poolId: string = '';

  /** 音色 id（ReadAloudSpeech.id） */
  voiceId: string = '';

  /** 池内启用开关：停用的音色不出现在分配角色的音色菜单里 */
  enabled: boolean = true;

  /** 复合主键键串 `poolId|voiceId` */
  identityKey(): string {
    return `${this.poolId}|${this.voiceId}`;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): VoicePoolMember {
    const r: VoicePoolMember = new VoicePoolMember();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.poolId = readStr(o, 'poolId', r.poolId);
      r.voiceId = readStr(o, 'voiceId', r.voiceId);
      r.enabled = readBool(o, 'enabled', r.enabled);
    } catch (e) {
      return new VoicePoolMember();
    }
    return r;
  }

  /** 序列化 */
  toJson(): string {
    return JSON.stringify(this);
  }
}
