/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BgmSceneMark.kt（1894 字节）
 * 表：bgm_scene_marks（DDL 见 data/db/Schema.ets → SQL_CREATE_BGM_SCENE_MARK）
 *
 * 正文背景音乐场景标记：某章某一段起，背景音乐换成这一条。
 *
 * 与 chapter_role_assignments 同一套锚点思路（章内序号，不存字符偏移），差别在于它
 * **不往正文里注入任何字符**：朗读链路读到的还是原正文，标记只是界面上给这段加的视觉胶囊，
 * 所以正文一字不改、也不会被 TTS 念出来。
 *
 * 池名/曲名存**名字**而不是 id：导库、换设备后仍认得出来，找不到时按「没分配」处理，
 * 不会让朗读因为一条过期记录而失败。
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · 复合主键 (bookUrl, chapterIndex, paragraphOrdinal)，没有自己的 id
 *   · Float → number；Boolean → boolean；Int/Long → number
 *   · 响度两级相乘：本表 volume（场景级）× BgmTrack.volume（曲目级），见 effectiveVolume()
 *
 * 本文件零 import。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 音量区间（Kotlin 注释的 0f–1f） */
export const BGM_SCENE_VOLUME_MIN: number = 0;
export const BGM_SCENE_VOLUME_MAX: number = 1;

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取数值字段（Int 序号 / Long 毫秒）；缺失/类型不符 → def */
function readNum(o: Record<string, ESObject>, key: string, def: number): number {
  const v = o[key];
  return typeof v === 'number' ? Math.round(v as number) : def;
}

/** 取浮点（Float 音量）；缺失/类型不符 → def */
function readFloat(o: Record<string, ESObject>, key: string, def: number): number {
  const v = o[key];
  return typeof v === 'number' ? v as number : def;
}

/** 取布尔字段；兼容 SQLite 的 0/1 与 "1"/"true" */
function readBool(o: Record<string, ESObject>, key: string, def: boolean): boolean {
  const v = o[key];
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

/** 夹到 0..1；NaN 当成 1（= 不额外压音量） */
function clampVolume(value: number): number {
  if (value !== value) {
    return BGM_SCENE_VOLUME_MAX;
  }
  if (value < BGM_SCENE_VOLUME_MIN) {
    return BGM_SCENE_VOLUME_MIN;
  }
  if (value > BGM_SCENE_VOLUME_MAX) {
    return BGM_SCENE_VOLUME_MAX;
  }
  return value;
}

/* ══════════════════════════ 实体 ══════════════════════════ */

/** 正文里的一条背景音乐场景标记 */
export class BgmSceneMark {
  /** 书 URL（复合主键第一列） */
  bookUrl: string = '';

  /** 章节序号（复合主键第二列，0 起） */
  chapterIndex: number = 0;

  /** 正文段落序号（复合主键第三列，0 起；跳过空行，章节标题不算正文） */
  paragraphOrdinal: number = 0;

  /** 背景音乐池名：朗读时从池内启用的配乐里随机取一首；'' = 不换（沿用上一段） */
  poolName: string = '';

  /** 指定配乐名，非空时**优先于** poolName（用户点名单首的场景） */
  trackName: string = '';

  /** 是否启用；false = 这段起「不要背景音乐」（用来掐掉从上一章延续过来的场景） */
  enabled: boolean = true;

  /** 本段音量 0..1，与配乐曲目自身音量相乘；1 = 不额外压 */
  volume: number = BGM_SCENE_VOLUME_MAX;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 复合主键键串 `bookUrl|chapterIndex|paragraphOrdinal`（胶囊挂载点即用它） */
  identityKey(): string {
    return `${this.bookUrl}|${this.chapterIndex}|${this.paragraphOrdinal}`;
  }

  /** 是否点了具体某一首（trackName 非空，压过 poolName） */
  targetsTrack(): boolean {
    return this.trackName.trim().length > 0;
  }

  /** 是否只指定了池（按池内随机取） */
  targetsPool(): boolean {
    return !this.targetsTrack() && this.poolName.trim().length > 0;
  }

  /** 是否真的会发声：启用 + 池名或曲名至少有一个 */
  hasTarget(): boolean {
    return this.enabled && (this.targetsTrack() || this.targetsPool());
  }

  /**
   * 是否是「从这一段起关掉背景音乐」。
   * 两种写法都算：enabled = false，或启用了但池名与曲名都空（上游注释里
   * 「空串 = 这段起不要背景音乐」那种存量数据）。
   */
  isSilence(): boolean {
    return !this.enabled || (!this.targetsTrack() && !this.targetsPool());
  }

  /** 实际播放音量 = 场景音量 × 曲目音量，夹到 0..1（任一侧是 1 时等于另一侧） */
  effectiveVolume(trackVolume: number): number {
    return clampVolume(clampVolume(this.volume) * clampVolume(trackVolume));
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): BgmSceneMark {
    const r: BgmSceneMark = new BgmSceneMark();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.bookUrl = readStr(o, 'bookUrl', r.bookUrl);
      r.chapterIndex = readNum(o, 'chapterIndex', r.chapterIndex);
      r.paragraphOrdinal = readNum(o, 'paragraphOrdinal', r.paragraphOrdinal);
      r.poolName = readStr(o, 'poolName', r.poolName);
      r.trackName = readStr(o, 'trackName', r.trackName);
      r.enabled = readBool(o, 'enabled', r.enabled);
      r.volume = clampVolume(readFloat(o, 'volume', r.volume));
      r.createdAt = readNum(o, 'createdAt', r.createdAt);
      r.updatedAt = readNum(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new BgmSceneMark();
    }
    return r;
  }

  /** 序列化（键顺序 = 字段声明顺序，全部原始值） */
  toJson(): string {
    return JSON.stringify(this);
  }
}
