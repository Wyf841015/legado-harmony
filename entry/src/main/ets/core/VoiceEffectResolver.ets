/**
 * 音效预设 → 合成参数的纯解析（零 @kit 依赖，可直接在 Node 里断言）。
 *
 * 为什么单独抽出来：角色表 / 正则规则表 / 章节分配表里存的 `voiceEffect`
 * 只是**预设名**（见 core/VoiceEffectPreset.ets 的主键约定），真正要作用到
 * TTS 引擎上必须先按名字查启用中的预设，再解析成音高倍率与语速倍率。
 * 找不到、停用或「不变声」的预设统一返回中性参数，绝不让角色朗读失败。
 */
import { VoiceEffectPreset } from './VoiceEffectPreset';

/** 一段朗读实际应用的音效参数 */
export class VoiceEffectParams {
  /** 音高倍率（0.25–4），系统 TTS 的 extra['pitch'] */
  pitch: number = 1;
  /** 语速倍率（0.5–2），与用户朗读倍速相乘 */
  speedFactor: number = 1;
  /** 进缓存 key 的标签（中性为 ''） */
  tag: string = '';
  /** 混响预设号（0 = 不加混响） */
  reverbPreset: number = 0;
  /** 金属音开关 */
  metal: boolean = false;
}

function clamp(value: number, min: number, max: number): number {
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

function percentOf(value: number): number {
  return Math.round(value * 100);
}

/**
 * 按预设名解析音效参数。
 * @param presets 全部预设（按名称索引）
 * @param name 角色/规则引用的预设名；空串 = 不变声
 */
export function resolveVoiceEffectParams(presets: VoiceEffectPreset[], name: string): VoiceEffectParams {
  const out = new VoiceEffectParams();
  const key: string = name === undefined || name === null ? '' : name.trim();
  if (key.length === 0) {
    return out;
  }
  let found: VoiceEffectPreset | null = null;
  for (let i = 0; i < presets.length; i++) {
    if (presets[i].name === key) {
      found = presets[i];
      break;
    }
  }
  if (found === null || !found.isApplicable()) {
    return out;
  }
  out.pitch = clamp(found.resolvedPitch(), 0.25, 4);
  out.speedFactor = clamp(found.resolvedSpeed(), 0.5, 2);
  out.reverbPreset = found.reverbPreset;
  out.metal = found.metal;
  out.tag = `p${percentOf(out.pitch)}s${percentOf(out.speedFactor)}`;
  return out;
}
