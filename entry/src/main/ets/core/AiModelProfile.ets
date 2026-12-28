/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/AiModelProfile.kt（679 B）
 * 差异：
 *   · Room @Entity(tableName = "ai_model_profiles") → relationalStore 表 ai_model_profiles，
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_AI_MODEL_PROFILE：**12 个列逐列对应**。
 *   · Kotlin 的 `defaultParamsJson: String?` → string，'' 等价于 null；
 *     解析成 AiModelParams（本文件内的嵌套 interface，**不 import 其它实体**）。
 *   · capabilities 在 Kotlin 里就是一段字符串（`val capabilities: String = ""`）。
 *     本文件把它规范成 **JSON 字符串数组** `["chat","vision"]`，同时容忍上游/历史数据里的
 *     逗号分隔写法（capabilityList() 两种都认）—— 列类型不变，仍是 TEXT NOT NULL。
 *   · Kotlin Parcelable 由 Room 负责 → 本类提供 aiModelProfileToJson() / aiModelProfileFromJson()。
 *
 * 与 ai/ 层的对应关系（applyTo 逐字段映射）：
 *   modelId         → AiProviderConfig.model
 *   contextWindow   → AiProviderConfig.contextWindow（PromptBuilder 据此算预算）
 *   maxOutputTokens → AiProviderConfig.maxTokens（列值 ≤0 时退回 paramsJson.maxOutputTokens）
 *   paramsJson.temperature → AiProviderConfig.temperature（<0 表示保留 provider 默认）
 *   paramsJson.topP        → 本层不落进配置（ChatRequest.topP 每次请求单独给），
 *                            仅由 paramsOrDefaults() 提供给调用方
 *   providerId 是外键式引用（表上没有真 FK）：和 AiProviderProfile.id 对应，
 *   但因为「实体之间不互相 import」，组合动作交给调用方：
 *     const cfg = profile.toProviderConfig();
 *     model.applyTo(cfg);
 *     const provider = AiProviderFactory.create(cfg);
 */
import {
  AiProviderConfig, AI_REASONING_AUTO, AI_REASONING_OFF
} from '../ai/AiProvider';

/** 表名。与 legado Room @Entity(tableName = "ai_model_profiles") 一致 */
export const AI_MODEL_PROFILE_TABLE: string = 'ai_model_profiles';

/** 能力位（capabilities 列里的取值约定，不做强校验，认不出的一律忽略） */
export const AI_CAPABILITY_CHAT: string = 'chat';
export const AI_CAPABILITY_REASONING: string = 'reasoning';
export const AI_CAPABILITY_VISION: string = 'vision';
export const AI_CAPABILITY_TOOLS: string = 'tools';
export const AI_CAPABILITY_JSON: string = 'json';

/** defaultParamsJson 里认识、但本层不发出去的字段（留着让 UI 如实展示，不假装生效） */
export const AI_UNUSED_MODEL_PARAMS: string[] = ['presencePenalty', 'frequencyPenalty', 'stop', 'seed'];

/**
 * 模型默认参数（defaultParamsJson 的形状）。
 * 全部用「哨兵默认值」表达「没配」：temperature/topP < 0 → 不覆盖上层默认；
 * maxOutputTokens ≤ 0 → 不发 max_tokens（用服务端默认）。
 */
export interface AiModelParams {
  /** 采样温度；< 0 表示不覆盖 */
  temperature: number;
  /** 核采样；< 0 表示不发 top_p */
  topP: number;
  /** 输出上限；≤ 0 表示不发 max_tokens */
  maxOutputTokens: number;
  /** 推理强度；off/auto 不发参数，其余按厂商映射（对齐上游 AiGenerationParams.reasoningLevel） */
  reasoningLevel: string;
}

/** 全默认参数（取值为哨兵，等价于上游 null params） */
export function defaultAiModelParams(): AiModelParams {
  const out: AiModelParams = {
    temperature: -1, topP: -1, maxOutputTokens: 0, reasoningLevel: AI_REASONING_AUTO
  };
  return out;
}

/** 一个可调用的模型（provider 下的具体 model_id 及其窗口/参数） */
export class AiModelProfile {
  /** **主键**：模型配置 id */
  id: string = '';

  /** 所属提供方 id（对应 AiProviderProfile.id，表上无真 FK） */
  providerId: string = '';

  /** 展示名（UI 里显示的「DeepSeek 对话」这类名字，可与 modelId 不同） */
  displayName: string = '';

  /** 真正发给服务端的 model 字段，如 deepseek-chat */
  modelId: string = '';

  /** 上下文窗口（token）；≤0 表示未知，不据此裁剪 */
  contextWindow: number = 0;

  /** 输出上限（token）；≤0 表示未知/不限 */
  maxOutputTokens: number = 0;

  /** 能力位，JSON 字符串数组（见 AI_CAPABILITY_*）；'' 表示未标注 */
  capabilities: string = '';

  /** 默认参数 JSON（形状见 AiModelParams）；'' 表示没有 */
  defaultParamsJson: string = '';

  /** 是否启用 */
  enabled: boolean = true;

  /** 同一 provider 内的排序号（小的在前） */
  sortNumber: number = 0;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 最后修改时间（毫秒） */
  updatedAt: number = 0;

  // ─────────────────── 派生访问 ───────────────────

  /** 展示名（空则退化为 modelId，UI 不出现空白项） */
  display(): string {
    if (this.displayName.length > 0) {
      return this.displayName;
    }
    return this.modelId;
  }

  /** 窗口是否已知（未知时 PromptBuilder 不做硬裁剪） */
  hasContextWindow(): boolean {
    return this.contextWindow > 0;
  }

  /** 输出上限是否已知 */
  hasMaxOutputTokens(): boolean {
    return this.maxOutputTokens > 0;
  }

  /**
   * 解析 defaultParamsJson。脏 JSON / 非对象 → 全哨兵默认值（不抛）。
   * 数字兼容字符串写法（`"0.3"`），上游导入数据里出现过。
   */
  paramsOrDefaults(): AiModelParams {
    const out: AiModelParams = defaultAiModelParams();
    const json: string = this.defaultParamsJson;
    if (json === null || json === undefined || json.trim().length === 0) {
      return out;
    }
    let obj: Record<string, ESObject>;
    try {
      obj = JSON.parse(json) as Record<string, ESObject>;
    } catch (e) {
      return out;
    }
    if (obj === null || obj === undefined) {
      return out;
    }
    out.temperature = AiModelProfile.readNumber(obj, 'temperature', out.temperature);
    out.topP = AiModelProfile.readNumber(obj, 'topP', out.topP);
    out.maxOutputTokens = AiModelProfile.readNumber(obj, 'maxOutputTokens', out.maxOutputTokens);
    if (out.maxOutputTokens <= 0) {
      // 上游另一种写法：max_tokens / maxTokens
      out.maxOutputTokens = AiModelProfile.readNumber(obj, 'max_tokens',
        AiModelProfile.readNumber(obj, 'maxTokens', 0));
    }
    const rawLevel: ESObject = obj['reasoningLevel'];
    if (typeof rawLevel === 'string' && (rawLevel as string).trim().length > 0) {
      out.reasoningLevel = (rawLevel as string).trim().toLowerCase();
    }
    return out;
  }

  /** 写回默认参数（序列化成 JSON 列；全哨兵值时写成 ''，保持「没配」的语义） */
  setParams(params: AiModelParams): void {
    const parts: string[] = [];
    if (params.temperature >= 0) {
      parts.push('"temperature":' + AiModelProfile.jsonNumber(params.temperature));
    }
    if (params.topP >= 0) {
      parts.push('"topP":' + AiModelProfile.jsonNumber(params.topP));
    }
    if (params.maxOutputTokens > 0) {
      parts.push('"maxOutputTokens":' + Math.trunc(params.maxOutputTokens).toString());
    }
    if (params.reasoningLevel !== AI_REASONING_AUTO && params.reasoningLevel !== AI_REASONING_OFF) {
      parts.push('"reasoningLevel":' + JSON.stringify(params.reasoningLevel));
    }
    this.defaultParamsJson = parts.length > 0 ? '{' + parts.join(',') + '}' : '';
  }

  /** 能力位列表（JSON 数组优先，退回逗号分隔；去空、去重、保留原大小写顺序） */
  capabilityList(): string[] {
    const out: string[] = [];
    const raw: string = this.capabilities.trim();
    if (raw.length === 0) {
      return out;
    }
    if (raw.charAt(0) === '[') {
      try {
        const arr: ESObject = JSON.parse(raw) as ESObject[];
        if (arr !== null && arr !== undefined && Array.isArray(arr)) {
          for (let i = 0; i < arr.length; i++) {
            const item: ESObject = arr[i];
            if (typeof item === 'string') {
              const one: string = (item as string).trim();
              if (one.length > 0 && out.indexOf(one) < 0) {
                out.push(one);
              }
            }
          }
          return out;
        }
      } catch (e) {
        // 落到下面的逗号分隔路径
      }
    }
    const parts: string[] = raw.split(',');
    for (let i = 0; i < parts.length; i++) {
      const one: string = parts[i].trim();
      if (one.length > 0 && out.indexOf(one) < 0) {
        out.push(one);
      }
    }
    return out;
  }

  /** 写回能力位（统一落成 JSON 数组串；空列表写成 ''） */
  setCapabilities(list: string[]): void {
    if (list.length === 0) {
      this.capabilities = '';
      return;
    }
    const parts: string[] = [];
    for (let i = 0; i < list.length; i++) {
      const one: string = list[i].trim();
      if (one.length > 0) {
        parts.push(JSON.stringify(one));
      }
    }
    this.capabilities = parts.length > 0 ? '[' + parts.join(',') + ']' : '';
  }

  /** 是否具备某个能力（大小写不敏感） */
  hasCapability(name: string): boolean {
    const target: string = name.trim().toLowerCase();
    const list: string[] = this.capabilityList();
    for (let i = 0; i < list.length; i++) {
      if (list[i].toLowerCase() === target) {
        return true;
      }
    }
    return false;
  }

  /** 是否可用（启用 + 有 modelId + 有 providerId） */
  isUsable(): boolean {
    return this.enabled && this.modelId.trim().length > 0 && this.providerId.trim().length > 0;
  }

  /** 排序比较（同 provider 内按 sortNumber，再按 id 稳定兜底） */
  compareBySort(other: AiModelProfile): number {
    if (this.sortNumber !== other.sortNumber) {
      return this.sortNumber - other.sortNumber;
    }
    return this.id < other.id ? -1 : (this.id > other.id ? 1 : 0);
  }

  /** 落库前校验：'' = 可用 */
  validate(): string {
    if (this.id.trim().length === 0) {
      return 'id 未配置';
    }
    if (this.providerId.trim().length === 0) {
      return 'providerId 未配置';
    }
    if (this.modelId.trim().length === 0) {
      return 'modelId 未配置';
    }
    const params: AiModelParams = this.paramsOrDefaults();
    if (params.temperature > 2) {
      return 'temperature 超出范围（0~2）';
    }
    if (this.contextWindow < 0) {
      return 'contextWindow 不能为负';
    }
    return '';
  }

  /** 写回修改时间 */
  markUpdated(now: number): void {
    this.updatedAt = now > 0 ? now : Date.now();
    if (this.createdAt <= 0) {
      this.createdAt = this.updatedAt;
    }
  }

  /** 拷贝 */
  clone(): AiModelProfile {
    const out = new AiModelProfile();
    out.id = this.id;
    out.providerId = this.providerId;
    out.displayName = this.displayName;
    out.modelId = this.modelId;
    out.contextWindow = this.contextWindow;
    out.maxOutputTokens = this.maxOutputTokens;
    out.capabilities = this.capabilities;
    out.defaultParamsJson = this.defaultParamsJson;
    out.enabled = this.enabled;
    out.sortNumber = this.sortNumber;
    out.createdAt = this.createdAt;
    out.updatedAt = this.updatedAt;
    return out;
  }

  // ─────────────────── → ai/ 层 ───────────────────

  /**
   * 把模型级字段盖到一份 AiProviderConfig 上（**原地改并返回同一个对象**，便于链式）。
   * 典型用法：`model.applyTo(profile.toProviderConfig())`。
   *
   * 覆盖规则（都写死在这里，避免各处自己拼）：
   *   model      ← modelId（**永远覆盖**：模型选择是这一列的唯一职责）
   *   contextWindow ← contextWindow（仅当 >0；免得把 provider 侧算好的窗口清成 0）
   *   maxTokens  ← maxOutputTokens >0 ? 列值 : params.maxOutputTokens
   *   temperature ← params.temperature >=0 ? params 值 : 保持 config 现有值
   */
  applyTo(config: AiProviderConfig): AiProviderConfig {
    if (this.modelId.length > 0) {
      config.model = this.modelId;
    }
    if (this.contextWindow > 0) {
      config.contextWindow = this.contextWindow;
    }
    const params: AiModelParams = this.paramsOrDefaults();
    const maxTokens: number = this.maxOutputTokens > 0 ? this.maxOutputTokens : params.maxOutputTokens;
    if (maxTokens > 0) {
      config.maxTokens = maxTokens;
    }
    if (params.temperature >= 0) {
      config.temperature = params.temperature;
    }
    if (params.topP >= 0) {
      config.topP = params.topP;
    }
    config.reasoningLevel = params.reasoningLevel;
    config.capabilities = this.capabilityList();
    return config;
  }

  /** 本次可用的 prompt 预算（窗口 − 输出预留；窗口未知时返回 0 = 不限） */
  promptBudgetTokens(): number {
    if (this.contextWindow <= 0) {
      return 0;
    }
    const params: AiModelParams = this.paramsOrDefaults();
    const reserve: number = this.maxOutputTokens > 0 ? this.maxOutputTokens : params.maxOutputTokens;
    const room: number = this.contextWindow - (reserve > 0 ? reserve : 0);
    return room > 0 ? room : Math.floor(this.contextWindow / 2);
  }

  // ─────────────────── JSON ───────────────────

  aiModelProfileToJson(): string {
    return JSON.stringify(this);
  }

  static aiModelProfileFromJson(json: string): AiModelProfile | null {
    if (json === null || json === undefined || json.length === 0) {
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
    const out = new AiModelProfile();
    if (typeof obj.id === 'string') {
      out.id = obj.id as string;
    }
    if (typeof obj.providerId === 'string') {
      out.providerId = obj.providerId as string;
    }
    if (typeof obj.displayName === 'string') {
      out.displayName = obj.displayName as string;
    }
    if (typeof obj.modelId === 'string') {
      out.modelId = obj.modelId as string;
    }
    if (typeof obj.contextWindow === 'number') {
      out.contextWindow = obj.contextWindow as number;
    }
    if (typeof obj.maxOutputTokens === 'number') {
      out.maxOutputTokens = obj.maxOutputTokens as number;
    }
    if (typeof obj.capabilities === 'string') {
      out.capabilities = obj.capabilities as string;
    }
    if (typeof obj.defaultParamsJson === 'string') {
      out.defaultParamsJson = obj.defaultParamsJson as string;
    }
    if (typeof obj.enabled === 'boolean') {
      out.enabled = obj.enabled as boolean;
    } else if (typeof obj.enabled === 'number') {
      out.enabled = (obj.enabled as number) !== 0;
    }
    if (typeof obj.sortNumber === 'number') {
      out.sortNumber = obj.sortNumber as number;
    }
    if (typeof obj.createdAt === 'number') {
      out.createdAt = obj.createdAt as number;
    }
    if (typeof obj.updatedAt === 'number') {
      out.updatedAt = obj.updatedAt as number;
    }
    return out;
  }

  // ─────────────────── 内部工具 ───────────────────

  /** 宽松取数字（数字或数字字符串）；取不到用 def */
  private static readNumber(obj: Record<string, ESObject>, name: string, def: number): number {
    const raw: ESObject = obj[name];
    if (typeof raw === 'number') {
      const value: number = raw as number;
      return Number.isFinite(value) ? value : def;
    }
    if (typeof raw === 'string') {
      const parsed: number = Number.parseFloat(raw as string);
      return Number.isNaN(parsed) ? def : parsed;
    }
    return def;
  }

  /** JSON 数字输出（NaN/Infinity 落成 0，不让非法值污染配置） */
  private static jsonNumber(value: number): string {
    if (!Number.isFinite(value)) {
      return '0';
    }
    return value.toString();
  }
}
