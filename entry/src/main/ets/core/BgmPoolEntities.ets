/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BgmPoolEntities.kt（4091 字节）
 *
 * 上游一个文件定义 **4 张表**，这里同样一个文件 4 个类（命名后缀区分）：
 *   1. BgmPoolGroup  → bgm_pool_groups   可嵌套的分组（DDL: SQL_CREATE_BGM_POOL_GROUP）
 *   2. BgmPool       → bgm_pools         背景音乐池（DDL: SQL_CREATE_BGM_POOL）
 *   3. BgmPoolMember → bgm_pool_members  池 ⇄ 配乐 多对多（DDL: SQL_CREATE_BGM_POOL_MEMBER）
 *   4. BgmTrack      → bgm_tracks        配乐库（扁平的音频文件清单，DDL: SQL_CREATE_BGM_TRACK）
 *
 * 为什么和声音池（core/VoicePoolEntities.ets）分成两套同构的表：
 *   背景音乐池要和角色声音池用同一套分组/排序/拖动语义，但两套数据分开存放，
 *   角色候选池的读取链路一行都不用碰（改 BGM 不会影响配音）。
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · 主键 id 上游是 String，schema 里也是 TEXT，这里保持 string；
 *     BgmPoolMember 是复合主键 (poolId, trackId)
 *   · Long → number；Float → number；Boolean → boolean（SQLite 侧 INTEGER 0/1）
 *   · BgmTrack.path 只存**应用私有目录下的副本路径**，不记 content uri：
 *     _uri 权限在部分厂商 ROM 上不可持久化，原文件被删/移动也会让播放直接失败
 *   · 响度两级相乘：BgmTrack.volume（曲目级）× BgmSceneMark.volume（场景级），
 *     见 core/BgmSceneMark.ets 的 effectiveVolume
 *
 * 本文件零 import。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 根层分组 id：parentId / groupId 为它表示「没有父分组 / 未分组」 */
export const BGM_POOL_ROOT_ID: string = '';

/** 曲目/场景音量的合法区间（Kotlin 注释里的 0f–1f） */
export const BGM_VOLUME_MIN: number = 0;
export const BGM_VOLUME_MAX: number = 1;

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v: ESObject = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取整数（Int / Long 毫秒、字节数）；缺失/类型不符 → def */
function readInt(o: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = o[key];
  return typeof v === 'number' ? Math.round(v as number) : def;
}

/** 取浮点（Float 音量）；缺失/类型不符 → def */
function readFloat(o: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = o[key];
  return typeof v === 'number' ? v as number : def;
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

/** 音量夹到 0..1（NaN 也收成下界，避免把 NaN 传给播放器） */
function clampVolume(value: number): number {
  if (value !== value) {
    return BGM_VOLUME_MAX;
  }
  if (value < BGM_VOLUME_MIN) {
    return BGM_VOLUME_MIN;
  }
  if (value > BGM_VOLUME_MAX) {
    return BGM_VOLUME_MAX;
  }
  return value;
}

/* ══════════════════════════ 1. 分组 ══════════════════════════ */

/**
 * 背景音乐分组：可嵌套（parentId 指回本表，BGM_POOL_ROOT_ID = 根层）。
 * 结构与 VoicePoolGroup 完全一致（见上游注释），但表分开存。
 */
export class BgmPoolGroup {
  /** 主键（String） */
  id: string = '';

  /** 组名（同一父级下唯一） */
  name: string = '';

  /** 父分组 id；'' = 根层 */
  parentId: string = BGM_POOL_ROOT_ID;

  /** 同级内的手动顺序（长按拖动排序回写这里） */
  order: number = 0;

  /** 关掉 = 整棵子树不作为背景音乐候选，已分配好的场景不动 */
  enabled: boolean = true;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否是根层分组 */
  isRoot(): boolean {
    return this.parentId.length === 0;
  }

  /** 唯一索引对应的键串 `parentId|name` */
  identityKey(): string {
    return `${this.parentId}|${this.name}`;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): BgmPoolGroup {
    const r: BgmPoolGroup = new BgmPoolGroup();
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
      return new BgmPoolGroup();
    }
    return r;
  }

  /** 序列化 */
  toJson(): string {
    return JSON.stringify(this);
  }
}

/* ══════════════════════════ 2. 背景音乐池 ══════════════════════════ */

/** 背景音乐池：一组配乐的集合（战斗 / 日常 / 悲伤…），场景分配时选到这一层 */
export class BgmPool {
  /** 主键（String） */
  id: string = '';

  /** 池名（全局唯一） */
  name: string = '';

  /** 所属分组 id（BgmPoolGroup.id）；'' = 未分组 */
  groupId: string = BGM_POOL_ROOT_ID;

  /** 分组内手动顺序 */
  order: number = 0;

  /** 是否启用（停用 = 不进候选清单） */
  enabled: boolean = true;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否未分组 */
  isUngrouped(): boolean {
    return this.groupId.length === 0;
  }

  /** 能否作为候选池：池启用且所属组启用（组的启用由调用方按树拉平后传入） */
  isCandidate(groupEnabled: boolean): boolean {
    return this.enabled && groupEnabled;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): BgmPool {
    const r: BgmPool = new BgmPool();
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
      r.order = readInt(o, 'order', r.order);
      r.enabled = readBool(o, 'enabled', r.enabled);
      r.createdAt = readInt(o, 'createdAt', r.createdAt);
      r.updatedAt = readInt(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new BgmPool();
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
 * 配乐 → 背景音乐池归属（多对多，与 VoicePoolMember 同构）。
 * 一首曲子可以进多个池（同一首「夜雨」既能配悲伤也能配悬疑），所以配乐库保持扁平。
 */
export class BgmPoolMember {
  /** 池 id（BgmPool.id） */
  poolId: string = '';

  /** 配乐 id（BgmTrack.id） */
  trackId: string = '';

  /** 池内启用开关：停用的曲目不进随机抽取 */
  enabled: boolean = true;

  /** 复合主键键串 `poolId|trackId` */
  identityKey(): string {
    return `${this.poolId}|${this.trackId}`;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): BgmPoolMember {
    const r: BgmPoolMember = new BgmPoolMember();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.poolId = readStr(o, 'poolId', r.poolId);
      r.trackId = readStr(o, 'trackId', r.trackId);
      r.enabled = readBool(o, 'enabled', r.enabled);
    } catch (e) {
      return new BgmPoolMember();
    }
    return r;
  }

  /** 序列化 */
  toJson(): string {
    return JSON.stringify(this);
  }
}

/* ══════════════════════════ 4. 配乐 ══════════════════════════ */

/**
 * 背景音乐池里的一条配乐：用户从本机导入的音频文件，导入时复制进应用目录。
 *
 * 只存副本路径，不记 content uri —— _uri 权限在部分厂商 ROM 上不可持久化，
 * 而且原文件被删/移动会让播放直接失败。
 */
export class BgmTrack {
  /** 主键（String） */
  id: string = '';

  /** 曲目名（全局唯一，默认取文件名去后缀） */
  name: string = '';

  /** 应用私有目录下的绝对路径（如 externalFiles/bgm/xxx.mp3） */
  path: string = '';

  /** 时长（毫秒）；0 = 导入时读不出来（播放器加载后回填） */
  durationMs: number = 0;

  /** 文件字节数；0 = 未知 */
  sizeBytes: number = 0;

  /** 列表内手动顺序 */
  order: number = 0;

  /** 关掉即不作为背景音乐候选（与角色声音池的池开关同语义） */
  enabled: boolean = true;

  /**
   * 曲目自身音量 0..1。
   * 场景还能再压一档（BgmSceneMark.volume），实际播放取两者乘积 ——
   * 所以「导入的音乐太大声」在库里调一次就全池生效。
   */
  volume: number = BGM_VOLUME_MAX;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否可用于播放：启用 + 路径非空 + 时长已知（0 也能播，但循环点算不准） */
  isPlayable(): boolean {
    return this.enabled && this.path.trim().length > 0;
  }

  /** 时长是否已知（毫秒 > 0） */
  hasDuration(): boolean {
    return this.durationMs > 0;
  }

  /** 合法化的曲目音量（0..1） */
  resolvedVolume(): number {
    return clampVolume(this.volume);
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): BgmTrack {
    const r: BgmTrack = new BgmTrack();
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
      r.path = readStr(o, 'path', r.path);
      r.durationMs = readInt(o, 'durationMs', r.durationMs);
      r.sizeBytes = readInt(o, 'sizeBytes', r.sizeBytes);
      r.order = readInt(o, 'order', r.order);
      r.enabled = readBool(o, 'enabled', r.enabled);
      r.volume = clampVolume(readFloat(o, 'volume', r.volume));
      r.createdAt = readInt(o, 'createdAt', r.createdAt);
      r.updatedAt = readInt(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new BgmTrack();
    }
    return r;
  }

  /** 序列化 */
  toJson(): string {
    return JSON.stringify(this);
  }
}
