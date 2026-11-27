/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/VoiceEffectPreset.kt（2097 字节）
 * 表：voice_effect_presets（DDL 见 data/db/Schema.ets → SQL_CREATE_VOICE_EFFECT_PRESET）
 *
 * 变声器预设：给某个角色的声音再加一层「音高 / 语速 / 混响 / 金属感」。
 * 上游全部参数都用平台自带能力实现（Media3 Sonic 的 PlaybackParameters、系统 TTS 的
 * setPitch/setSpeechRate、AudioEffect 的 PresetReverb / Equalizer），本层只存参数，
 * 不碰音频管线 —— 应用侧对应 readaloud/ 的播放链路（本工程尚未接这部分）。
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · **主键是 name（String），不是 id**：角色表（cast_characters.voiceEffect、
 *     chapter_role_assignments.voiceEffect、regex_cast_rules.voiceEffect）按**名字**引用预设。
 *     这样做的好处：导库/换设备后仍认得出来；找不到或已停用的预设按「不变声」处理，
 *     不会因为一条过期记录让朗读直接失败。
 *   · Float → number（pitch/speed）；Boolean → boolean；Long → number
 *   · 取值范围在 resolvedPitch() / resolvedSpeed() 里夹紧（上游靠注释约定 0.25–4 / 0.5–2）
 *
 * 本文件零 import。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 音高倍率区间（与音色自带音高相乘） */
export const VOICE_EFFECT_PITCH_MIN: number = 0.25;
export const VOICE_EFFECT_PITCH_MAX: number = 4;

/** 语速倍率区间（与朗读语速相乘） */
export const VOICE_EFFECT_SPEED_MIN: number = 0.5;
export const VOICE_EFFECT_SPEED_MAX: number = 2;

/** 不加混响（对应 AudioEffect 预设号 0）；其余值是平台 PresetReverb 的预设号 */
export const VOICE_EFFECT_REVERB_NONE: number = 0;

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v: ESObject = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取整数（Int / Long）；缺失/类型不符 → def */
function readInt(o: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = o[key];
  return typeof v === 'number' ? Math.round(v as number) : def;
}

/** 取浮点（Float）；缺失/类型不符 → def */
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

/** 夹到 [min, max]；NaN 收成下界（NaN 传给 Sonic/PlaybackParameters 会直接把播放搞坏） */
function clampFloat(value: number, min: number, max: number): number {
  if (value !== value) {
    return min;
  }
  if (value < min) {
    return min;
  }
  if (value > max) {
    return max;
  }
  return value;
}

/* ══════════════════════════ 实体 ══════════════════════════ */

/**
 * 一条变声器预设。
 *
 * 生效条件：调用方按 name 取到**启用中**的预设才套用；取不到 = 不变声。
 * 内置预设（builtin=true）删除时会连带回收，导入同名记录则覆盖参数。
 */
export class VoiceEffectPreset {
  /** 预设名 = 身份（主键）；角色表按它引用，改名等于换预设 */
  name: string = '';

  /** 音高倍率 0.25–4，与音色自带音高相乘 */
  pitch: number = 1;

  /** 语速倍率 0.5–2，与朗读语速相乘（两层乘完再夹一次朗读侧的上限） */
  speed: number = 1;

  /** 平台混响预设号，0 = 不加混响（见 VOICE_EFFECT_REVERB_NONE / AudioEffect.PRESET_*） */
  reverbPreset: number = VOICE_EFFECT_REVERB_NONE;

  /** 中频带通：机器人/电话音那种金属感（走 Equalizer，非 0/1 音量） */
  metal: boolean = false;

  /** 是否启用（停用 = 引用它的角色按「不变声」处理） */
  enabled: boolean = true;

  /** 列表顺序（设置页排序用） */
  order: number = 0;

  /** 内置预设标记：删除时连带回收，导入同名记录会覆盖参数 */
  builtin: boolean = false;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否等于「不变声」：音高/语速都是 1、无混响、无金属感 */
  isNeutral(): boolean {
    return this.pitch === 1 && this.speed === 1
      && this.reverbPreset === VOICE_EFFECT_REVERB_NONE && !this.metal;
  }

  /** 是否配了混响 */
  hasReverb(): boolean {
    return this.reverbPreset !== VOICE_EFFECT_REVERB_NONE;
  }

  /** 可用性：启用且不是「不变声」（不变声的预设没有套用价值，直接按没配处理） */
  isApplicable(): boolean {
    return this.enabled && !this.isNeutral();
  }

  /** 合法化的音高（0.25–4） */
  resolvedPitch(): number {
    return clampFloat(this.pitch, VOICE_EFFECT_PITCH_MIN, VOICE_EFFECT_PITCH_MAX);
  }

  /** 合法化的语速（0.5–2） */
  resolvedSpeed(): number {
    return clampFloat(this.speed, VOICE_EFFECT_SPEED_MIN, VOICE_EFFECT_SPEED_MAX);
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例（默认实例 = 不变声，最安全的降级） */
  static fromJson(text: string): VoiceEffectPreset {
    const r: VoiceEffectPreset = new VoiceEffectPreset();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.name = readStr(o, 'name', r.name);
      r.pitch = clampFloat(readFloat(o, 'pitch', r.pitch), VOICE_EFFECT_PITCH_MIN, VOICE_EFFECT_PITCH_MAX);
      r.speed = clampFloat(readFloat(o, 'speed', r.speed), VOICE_EFFECT_SPEED_MIN, VOICE_EFFECT_SPEED_MAX);
      r.reverbPreset = readInt(o, 'reverbPreset', r.reverbPreset);
      r.metal = readBool(o, 'metal', r.metal);
      r.enabled = readBool(o, 'enabled', r.enabled);
      r.order = readInt(o, 'order', r.order);
      r.builtin = readBool(o, 'builtin', r.builtin);
      r.createdAt = readInt(o, 'createdAt', r.createdAt);
      r.updatedAt = readInt(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new VoiceEffectPreset();
    }
    return r;
  }

  /** 序列化（键顺序 = 字段声明顺序，全部原始值） */
  toJson(): string {
    return JSON.stringify(this);
  }
}
