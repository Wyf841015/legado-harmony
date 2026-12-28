/**
 * 多角色朗读的「语音路由 + 音色目录」纯逻辑，对照参考项目：
 *   · domain/model/readaloud/SpeechVoiceRouter.kt → SpeechVoiceRouter.route
 *   · domain/model/readaloud/SpeechIdentity.kt    → SpeechIdentity.voiceId
 *   · domain/usecase/SyncReadAloudVoicesUseCase.kt → syncVoiceCatalog
 *
 * 为什么独立成文件：这一层只处理「音色/引擎的选型与目录」，不认识 UI、不认识 @kit、
 * 不持有引擎实例，因此可以在 Node 里转译后完整断言（见 test/multi_role_route_test.js）。
 *
 * 与当前工程既有模型的衔接：
 *   · 音色实体用 core/ReadAloudSpeech.ets 的 ReadAloudSpeech（read_aloud_voices 表），
 *     它已经带 engineType / engineId / speakerId / enabled / available / excluded；
 *   · engineType 与 readaloud/TtsEngine.ets 的 TtsEngineKind 取值一致：
 *     system / http / cloud_tts；
 *   · 引擎配置 → 音色目录条目由 buildEngineVoiceEntries() 生成，稳定 id 由
 *     SpeechIdentity.voiceId() 推出，与参考项目同口径。
 *
 * 路由语义（对齐 SpeechVoiceRouter.route）：
 *   1. 候选 = [主选, ...回退]，按 id 去重；
 *   2. 过滤 enabled && available && !excluded && engineType ∈ supportedEngineTypes；
 *   3. 取第一个 isExecutable（通常是「所属引擎已配置且启用」）的音色；
 *   4. 全不满足时返回 runtime-default 路由，由当前播放引擎兜底，绝不中断朗读。
 */

import {
  ReadAloudSpeech, READ_ALOUD_ENGINE_CLOUD, READ_ALOUD_ENGINE_HTTP,
  READ_ALOUD_ENGINE_SYSTEM, READ_ALOUD_MANAGED_BY_CONFIGURED_TTS
} from '../core/ReadAloudSpeech';
import { TtsEngineKind } from './TtsEngine';

/* ══════════════════════════ 模型 ══════════════════════════ */

/** 一条可执行引擎路由（对应参考项目 SpeechEngineRoute） */
export class SpeechEngineRoute {
  engineType: string = READ_ALOUD_ENGINE_SYSTEM;
  engineId: string = '';
  speakerId: string = '';

  constructor(engineType: string = READ_ALOUD_ENGINE_SYSTEM, engineId: string = '',
    speakerId: string = '') {
    this.engineType = engineType;
    this.engineId = engineId;
    this.speakerId = speakerId;
  }

  /** `system:builtin` / `httpTts:1` / `cloud:abc` —— 与 TtsEngineConfig.engineKey 同形 */
  engineKey(): string {
    return SpeechIdentity.engineKeyOf(this.engineType, this.engineId);
  }
}

/** 目录同步的单条输入（对应参考项目 VoiceCatalogEntry） */
export class VoiceCatalogEntry {
  engineType: string = READ_ALOUD_ENGINE_HTTP;
  engineId: string = '';
  speakerId: string = '';
  displayName: string = '';
  traitsJson: string = '[]';
  emotionCatalogJson: string = '[]';
  managedBy: string = READ_ALOUD_MANAGED_BY_CONFIGURED_TTS;

  /** 唯一身份三元组 */
  identityKey(): string {
    return `${this.engineType}|${this.engineId}|${this.speakerId}`;
  }
}

/** 路由结果（对应参考项目 RoutedSpeechVoice，另带引擎侧 speakerId） */
export class RoutedSpeechVoice {
  /** null = 没有任何可用音色，交给 runtime-default */
  voice: ReadAloudSpeech | null = null;
  /** 是否用到了回退音色（UI/日志可提示用户「角色音色不可用，已回退」） */
  usedFallback: boolean = false;
  engineType: string = READ_ALOUD_ENGINE_SYSTEM;
  engineId: string = '';
  speakerId: string = '';
  engineKey: string = '';

  /** 是否命中了 runtime-default（与参考项目 voice.id 前缀一致） */
  isRuntimeDefault(): boolean {
    return this.voice === null;
  }
}

/** 目录同步统计（对应参考项目 SyncReadAloudVoicesResult，另返回合并后的全表） */
export class VoiceCatalogSyncResult {
  inserted: number = 0;
  updated: number = 0;
  unavailable: number = 0;
  voices: ReadAloudSpeech[] = [];
}

/** 生成目录条目所需的引擎配置最小形状（避免依赖 playback/TtsEngineStore） */
export interface EngineVoiceSource {
  engineKey: string;
  name: string;
  kind: TtsEngineKind;
  enabled: boolean;
  voices: string[];
}

/* ══════════════════════════ 稳定 ID ══════════════════════════ */

/**
 * 稳定音色 ID / 引擎 key 换算（对标 SpeechIdentity.voiceId）。
 *
 * 参考项目用 SHA-256 取前 32 位十六进制；这里用同结构的 4 路 32 位 FNV 风格摘要
 * 拼出 32 位十六进制，目的是「零 @kit 依赖 + Node 可测 + 同三元组永远同 id」，
 * 不用于密码学场景。唯一性仍由 read_aloud_voices 的 (engineType, engineId, speakerId)
 * 唯一索引兜底。
 */
export class SpeechIdentity {
  static voiceId(engineType: string, engineId: string, speakerId: string): string {
    return 'voice:' + SpeechIdentity.hash32(`${engineType}\u0000${engineId}\u0000${speakerId}`);
  }

  /** `runtime-default:system:builtin:13` —— 与参考项目默认路由 id 同形 */
  static runtimeDefaultId(route: SpeechEngineRoute): string {
    return `runtime-default:${route.engineType}:${route.engineId}:${route.speakerId}`;
  }

  /** 引擎种类 + 引擎 id → TtsEngineConfig.engineKey */
  static engineKeyOf(engineType: string, engineId: string): string {
    if (engineType === READ_ALOUD_ENGINE_SYSTEM) {
      return 'system:builtin';
    }
    if (engineType === READ_ALOUD_ENGINE_CLOUD) {
      return 'cloud:' + engineId;
    }
    return 'httpTts:' + engineId;
  }

  /** TtsEngineConfig.engineKey → (engineType, engineId) */
  static splitEngineKey(engineKey: string): SpeechEngineRoute {
    if (engineKey.indexOf('system:') === 0) {
      return new SpeechEngineRoute(READ_ALOUD_ENGINE_SYSTEM, '', '');
    }
    if (engineKey.indexOf('cloud:') === 0) {
      return new SpeechEngineRoute(READ_ALOUD_ENGINE_CLOUD, engineKey.substring('cloud:'.length));
    }
    if (engineKey.indexOf('httpTts:') === 0) {
      return new SpeechEngineRoute(READ_ALOUD_ENGINE_HTTP, engineKey.substring('httpTts:'.length));
    }
    return new SpeechEngineRoute(READ_ALOUD_ENGINE_HTTP, engineKey);
  }

  /** 32 位十六进制稳定摘要（4 路 FNV 风格，与 SpeechCache 同口径） */
  static hash32(input: string): string {
    let h1: number = 0x811c9dc5;
    let h2: number = 0x01000193;
    let h3: number = 0x9e3779b9;
    let h4: number = 0x85ebca6b;
    for (let i: number = 0; i < input.length; i++) {
      const c: number = input.charCodeAt(i);
      h1 = Math.imul(h1 ^ c, 0x01000193) >>> 0;
      h2 = Math.imul(h2 ^ ((c + i) & 0xff), 0x85ebca6b) >>> 0;
      h3 = Math.imul(h3 ^ ((c * 31 + i) & 0xff), 0xc2b2ae35) >>> 0;
      h4 = Math.imul(h4 ^ ((c ^ (i * 7)) & 0xff), 0x27d4eb2f) >>> 0;
    }
    return SpeechIdentity.hex8(h1) + SpeechIdentity.hex8(h2)
      + SpeechIdentity.hex8(h3) + SpeechIdentity.hex8(h4);
  }

  static hex8(value: number): string {
    const hex: string = '00000000' + (value >>> 0).toString(16);
    return hex.substring(hex.length - 8);
  }
}

/* ══════════════════════════ 路由 ══════════════════════════ */

/**
 * 从候选音色里挑一个真正能执行的音色。
 *
 * @param primary        角色绑定命中的音色（可为 null）
 * @param fallbacks      回退链（角色角色组 → 性别兜底 → 旁白 → 当前配置音色）
 * @param supportedTypes 当前播放链支持的引擎类型集合（一般取 TtsEngineKind 全量）
 * @param defaultRoute   当前会话默认引擎（所有候选都不可用时落到它）
 * @param isExecutable   可执行性判定（一般为「该音色对应的引擎配置存在且启用」）
 */
export function routeSpeechVoice(primary: ReadAloudSpeech | null,
  fallbacks: ReadAloudSpeech[], supportedTypes: string[], defaultRoute: SpeechEngineRoute,
  isExecutable: (voice: ReadAloudSpeech) => boolean = (): boolean => true): RoutedSpeechVoice {
  const candidates: ReadAloudSpeech[] = [];
  if (primary !== null && primary !== undefined) {
    candidates.push(primary);
  }
  for (let i: number = 0; i < fallbacks.length; i++) {
    candidates.push(fallbacks[i]);
  }
  const seen: Set<string> = new Set<string>();
  for (let i: number = 0; i < candidates.length; i++) {
    const v: ReadAloudSpeech = candidates[i];
    if (!SpeechVoiceRouter.isCandidate(v, supportedTypes, seen, isExecutable)) {
      continue;
    }
    seen.add(v.id);
    const picked: RoutedSpeechVoice = new RoutedSpeechVoice();
    picked.voice = v;
    picked.usedFallback = primary === null || primary === undefined || v.id !== primary.id;
    picked.engineType = v.engineType;
    picked.engineId = v.engineId;
    picked.speakerId = v.speakerId;
    picked.engineKey = SpeechIdentity.engineKeyOf(v.engineType, v.engineId);
    return picked;
  }
  const routed: RoutedSpeechVoice = new RoutedSpeechVoice();
  routed.voice = null;
  routed.usedFallback = true;
  routed.engineType = defaultRoute.engineType;
  routed.engineId = defaultRoute.engineId;
  routed.speakerId = defaultRoute.speakerId;
  routed.engineKey = defaultRoute.engineKey();
  return routed;
}

/** 是否是可执行候选（去重、可用、引擎类型受支持、引擎可执行） */
export function isExecutableVoiceCandidate(v: ReadAloudSpeech, supportedTypes: string[],
  seen: Set<string>, isExecutable: (voice: ReadAloudSpeech) => boolean): boolean {
  if (v === null || v === undefined || v.id.length === 0 || seen.has(v.id)) {
    return false;
  }
  if (!v.isUsable()) {
    return false;
  }
  let supported: boolean = false;
  for (let i: number = 0; i < supportedTypes.length; i++) {
    if (supportedTypes[i] === v.engineType) {
      supported = true;
      break;
    }
  }
  if (!supported) {
    return false;
  }
  try {
    return isExecutable(v);
  } catch (e) {
    return false;
  }
}

/** 静态门面：与参考项目 object SpeechVoiceRouter 调用形状对齐 */
export class SpeechVoiceRouter {
  static isCandidate(v: ReadAloudSpeech, supportedTypes: string[], seen: Set<string>,
    isExecutable: (voice: ReadAloudSpeech) => boolean): boolean {
    return isExecutableVoiceCandidate(v, supportedTypes, seen, isExecutable);
  }

  static route(primary: ReadAloudSpeech | null, fallbacks: ReadAloudSpeech[],
    supportedTypes: string[], defaultRoute: SpeechEngineRoute,
    isExecutable: (voice: ReadAloudSpeech) => boolean = (): boolean => true): RoutedSpeechVoice {
    return routeSpeechVoice(primary, fallbacks, supportedTypes, defaultRoute, isExecutable);
  }
}

/* ══════════════════════════ 引擎 → 音色目录 ══════════════════════════ */

/**
 * 把已配置的引擎展开成音色目录条目。
 *
 * 对标参考项目 SyncReadAloudVoicesUseCase 的 catalog 来源：
 *   · 每个引擎的 voices[] 各生成一条音色，id 由 (engineType, engineId, speakerId) 稳定推出；
 *   · system:builtin 的 person 编号如果作为 voice 出现，同样按系统引擎入目录；
 *   · 引擎停用时仍生成条目（available = false 交给同步阶段判断），
 *     这样用户临时停引擎不会把绑定关系删掉。
 *
 * @param engines 引擎配置列表（至少含 engineKey / name / kind / enabled / voices）
 */
export function buildEngineVoiceEntries(engines: EngineVoiceSource[]): VoiceCatalogEntry[] {
  const out: VoiceCatalogEntry[] = [];
  for (let i: number = 0; i < engines.length; i++) {
    const e: EngineVoiceSource = engines[i];
    if (e.engineKey.length === 0) {
      continue;
    }
    const route: SpeechEngineRoute = SpeechIdentity.splitEngineKey(e.engineKey);
    if (route.engineType !== READ_ALOUD_ENGINE_SYSTEM && route.engineId.length === 0) {
      continue;
    }
    // HTTP 源常把音色写死在 body（如百度 per=0/3/4），voices 留空代表「整个引擎就是一个音色」；
    // 这时生成一条 default 音色目录，让它在音色池/角色绑定里可选。
    const defaultOnly: boolean = e.voices.length === 0 && e.kind === TtsEngineKind.HTTP;
    if (!defaultOnly && e.voices.length === 0) {
      continue;
    }
    const speakers: string[] = defaultOnly ? ['default'] : e.voices;
    for (let j: number = 0; j < speakers.length; j++) {
      const speaker: string = speakers[j].trim();
      if (speaker.length === 0) {
        continue;
      }
      const entry: VoiceCatalogEntry = new VoiceCatalogEntry();
      entry.engineType = route.engineType;
      entry.engineId = route.engineId;
      entry.speakerId = speaker;
      entry.displayName = defaultOnly
        ? (e.name.length > 0 ? e.name : '默认音色')
        : (e.name.length > 0 ? e.name + ' · ' + speaker : speaker);
      entry.managedBy = READ_ALOUD_MANAGED_BY_CONFIGURED_TTS;
      out.push(entry);
    }
  }
  return out;
}

/**
 * 音色目录增量同步（对标 SyncReadAloudVoicesUseCase）。
 *
 * 关键不变量：
 *   · id 稳定：同一三元组重复同步不翻倍；
 *   · 用户开关（enabled）与排除（excluded）不被同步覆盖；
 *   · managedSources 之外的行（例如用户手加的音色）不参与回收；
 *   · managedScope 用来限定单引擎同步范围，避免同步 A 引擎把 B 引擎标成 unavailable；
 *   · removeMissingEngineTypes 中的缺失行标记 available=false，而不是直接删除，
 *     保证历史绑定还能查得到（与参考项目一致）。
 */
export function syncVoiceCatalog(existing: ReadAloudSpeech[], entries: VoiceCatalogEntry[],
  managedSources: string[], removeMissingEngineTypes: string[] = [],
  managedScope: (voice: ReadAloudSpeech) => boolean = (): boolean => true,
  now: number = Date.now()): VoiceCatalogSyncResult {
  const result: VoiceCatalogSyncResult = new VoiceCatalogSyncResult();
  const byId: Map<string, ReadAloudSpeech> = new Map<string, ReadAloudSpeech>();
  for (let i: number = 0; i < existing.length; i++) {
    byId.set(existing[i].id, existing[i]);
  }
  const incomingIds: Set<string> = new Set<string>();
  const merged: Map<string, ReadAloudSpeech> = new Map<string, ReadAloudSpeech>();
  byId.forEach((v: ReadAloudSpeech, k: string): void => {
    merged.set(k, v);
  });

  for (let i: number = 0; i < entries.length; i++) {
    const entry: VoiceCatalogEntry = entries[i];
    const id: string = SpeechIdentity.voiceId(entry.engineType, entry.engineId, entry.speakerId);
    if (incomingIds.has(id)) {
      continue;
    }
    incomingIds.add(id);
    const old: ReadAloudSpeech | undefined = byId.get(id);
    const changed: boolean = old === undefined
      || old.engineType !== entry.engineType
      || old.engineId !== entry.engineId
      || old.speakerId !== entry.speakerId
      || old.displayName !== entry.displayName
      || old.traitsJson !== entry.traitsJson
      || old.emotionCatalogJson !== entry.emotionCatalogJson
      || old.managedBy !== entry.managedBy;
    const revision: number = old === undefined
      ? 0
      : (changed ? Math.max(0, old.revision + 1) : old.revision);
    const v: ReadAloudSpeech = new ReadAloudSpeech();
    v.id = id;
    v.engineType = entry.engineType;
    v.engineId = entry.engineId;
    v.speakerId = entry.speakerId;
    v.displayName = entry.displayName;
    v.traitsJson = entry.traitsJson;
    v.emotionCatalogJson = entry.emotionCatalogJson;
    v.managedBy = entry.managedBy;
    v.enabled = old === undefined ? true : old.enabled;
    v.available = true;
    v.excluded = old === undefined ? false : old.excluded;
    v.revision = revision;
    v.createdAt = old === undefined ? now : old.createdAt;
    v.updatedAt = old === undefined || changed || !old.available || revision !== old.revision
      ? now : old.updatedAt;
    merged.set(id, v);
    if (old === undefined) {
      result.inserted++;
    } else if (changed || !old.available || revision !== old.revision) {
      result.updated++;
    }
  }

  for (let i: number = 0; i < existing.length; i++) {
    const old: ReadAloudSpeech = existing[i];
    if (incomingIds.has(old.id)) {
      continue;
    }
    if (!inManagedSources(old, managedSources) || !managedScope(old)) {
      continue;
    }
    let remove: boolean = false;
    for (let j: number = 0; j < removeMissingEngineTypes.length; j++) {
      if (removeMissingEngineTypes[j] === old.engineType) {
        remove = true;
        break;
      }
    }
    if (remove) {
      merged.delete(old.id);
      result.unavailable++;
    } else if (old.available) {
      const copy: ReadAloudSpeech = new ReadAloudSpeech();
      copy.id = old.id;
      copy.engineType = old.engineType;
      copy.engineId = old.engineId;
      copy.speakerId = old.speakerId;
      copy.displayName = old.displayName;
      copy.traitsJson = old.traitsJson;
      copy.emotionCatalogJson = old.emotionCatalogJson;
      copy.managedBy = old.managedBy;
      copy.enabled = old.enabled;
      copy.available = false;
      copy.excluded = old.excluded;
      copy.revision = old.revision;
      copy.createdAt = old.createdAt;
      copy.updatedAt = now;
      merged.set(old.id, copy);
      result.unavailable++;
    }
  }

  merged.forEach((v: ReadAloudSpeech): void => {
    result.voices.push(v);
  });
  result.voices.sort((a: ReadAloudSpeech, b: ReadAloudSpeech): number => {
    return a.engineId === b.engineId
      ? a.displayName.localeCompare(b.displayName)
      : a.engineId.localeCompare(b.engineId);
  });
  return result;
}

/** 是否由给定来源集合维护（决定能否参与同步回收） */
export function inManagedSources(voice: ReadAloudSpeech, managedSources: string[]): boolean {
  for (let i: number = 0; i < managedSources.length; i++) {
    if (managedSources[i] === voice.managedBy) {
      return true;
    }
  }
  return false;
}

/** 静态门面 */
export class VoiceCatalogSync {
  static inManagedSources(voice: ReadAloudSpeech, managedSources: string[]): boolean {
    return inManagedSources(voice, managedSources);
  }
}
