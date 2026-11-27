/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/AiTaskPreset.kt（707 B）
 * 差异：
 *   · Room @Entity(tableName = "ai_task_presets") → relationalStore 表 ai_task_presets，
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_AI_TASK_PRESET：**13 个列逐列对应**。
 *   · `paramsJson: String?` / `chunkPolicyJson: String?` 是可空字符串列 → string，'' 等价于 null；
 *     分别解析成本文件内的两个嵌套 interface（AiTaskParams / AiChunkPolicy），
 *     **不 import 其它实体**（同样的形状在 AiModelProfile 里另有一份，宁可重复也不互相依赖）。
 *   · isDefault / enabled 是 Room Boolean（0/1 INTEGER）→ ArkTS boolean。
 *   · **chunkPolicyJson 在本层不生效**：ai/AiTaskRunner 明确不做「长文分块递归摘要」
 *     （预算不够时由 PromptBuilder 截正文并在 notes 里如实报告）。这里仍然解析并暴露
 *     chunkPolicy()，让配置界面能照原样编辑/回写、不丢上游数据；真要做分块，调用方按
 *     maxCharsPerChunk 自己切章节循环调 run()，见 isChunkingEnabled() 的注释。
 *   · Kotlin Parcelable → aiTaskPresetToJson() / aiTaskPresetFromJson()。
 *
 * 与 ai/ 层的对应关系（applyTo 逐字段映射到 TaskInput）：
 *   taskType        → TaskInput.taskType（AiTaskType，宽松解析）
 *   promptTemplate  → TaskInput.templateOverride（非空才覆盖内置模板）
 *   paramsJson      → TaskInput.temperatureOverride / TaskInput.maxOutputTokens
 *   name            → TaskTemplate.name（UI 展示）
 *   modelProfileId  → 本层不直接消费：AiTaskRunner 只认注入的 AiProvider+AiProviderConfig，
 *                     调用方按这一列去挑 AiModelProfile → applyTo(config) 后注入。
 */
import { AiTaskType, aiTaskTypeFrom, TaskTemplate, AiTaskTemplates, TaskInput } from '../ai/AiTaskRunner';

/** 表名。与 legado Room @Entity(tableName = "ai_task_presets") 一致 */
export const AI_TASK_PRESET_TABLE: string = 'ai_task_presets';

/**
 * 任务默认参数（paramsJson 的形状）。哨兵语义与 AiModelParams 一致：
 * temperature/topP < 0 = 不覆盖，maxOutputTokens ≤ 0 = 不发。
 */
export interface AiTaskParams {
  /** 采样温度；< 0 → 用模板默认（AiTaskTemplates 给的那档） */
  temperature: number;
  /** 核采样；< 0 → 不发 top_p */
  topP: number;
  /** 输出上限；≤ 0 → 用模板默认 */
  maxOutputTokens: number;
}

/**
 * 长文分块策略（chunkPolicyJson 的形状）。
 * 上游用它做「切块 → 逐块摘要 → 递归汇总」；本层只把参数原样保存（见文件头差异说明）。
 */
export interface AiChunkPolicy {
  /** 每块最大字符数；≤ 0 表示不分块 */
  maxCharsPerChunk: number;
  /** 相邻块重叠字符数（避免切断上下文） */
  overlapChars: number;
  /** 最多处理多少块；≤ 0 表示不限 */
  maxChunks: number;
  /** 是否把各块结果再汇总一次 */
  recursive: boolean;
}

/** 全默认任务参数（哨兵值 = 没配） */
export function defaultAiTaskParams(): AiTaskParams {
  const out: AiTaskParams = { temperature: -1, topP: -1, maxOutputTokens: 0 };
  return out;
}

/** 全默认分块策略（不分块） */
export function defaultAiChunkPolicy(): AiChunkPolicy {
  const out: AiChunkPolicy = { maxCharsPerChunk: 0, overlapChars: 0, maxChunks: 0, recursive: false };
  return out;
}

/** 一个预置任务（任务类型 + 模板 + 参数 + 用哪个模型） */
export class AiTaskPreset {
  /** **主键**：预置 id */
  id: string = '';

  /** 任务类型（AiTaskType 的字符串值） */
  taskType: string = '';

  /** 展示名 */
  name: string = '';

  /** 用哪个模型配置跑（对应 AiModelProfile.id；'' 表示用全局默认模型） */
  modelProfileId: string = '';

  /** 提示词模板正文（含 {{占位符}}），非空时覆盖内置模板 */
  promptTemplate: string = '';

  /** 任务参数 JSON（形状见 AiTaskParams）；'' 表示用模板默认 */
  paramsJson: string = '';

  /** 分块策略 JSON（形状见 AiChunkPolicy）；'' 表示不分块 */
  chunkPolicyJson: string = '';

  /** 是否在 UI 里可选 */
  enabled: boolean = true;

  /** 是否该 taskType 的默认预置（同类型里最多一条生效） */
  isDefault: boolean = false;

  /** 同一 taskType 内的排序号（小的在前） */
  sortNumber: number = 0;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 最后修改时间（毫秒） */
  updatedAt: number = 0;

  // ─────────────────── 派生访问 ───────────────────

  /** 任务类型枚举（宽松解析，认不出按 CUSTOM） */
  toTaskType(): AiTaskType {
    return aiTaskTypeFrom(this.taskType);
  }

  /** 展示名（空则退化为内置任务名） */
  display(): string {
    if (this.name.length > 0) {
      return this.name;
    }
    return AiTaskTemplates.nameOf(this.toTaskType());
  }

  /** 解析 paramsJson（脏数据 → 哨兵默认值，不抛） */
  paramsOrDefaults(): AiTaskParams {
    const out: AiTaskParams = defaultAiTaskParams();
    const json: string = this.paramsJson;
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
    out.temperature = AiTaskPreset.readNumber(obj, 'temperature', out.temperature);
    out.topP = AiTaskPreset.readNumber(obj, 'topP', out.topP);
    out.maxOutputTokens = AiTaskPreset.readNumber(obj, 'maxOutputTokens', out.maxOutputTokens);
    if (out.maxOutputTokens <= 0) {
      out.maxOutputTokens = AiTaskPreset.readNumber(obj, 'max_tokens',
        AiTaskPreset.readNumber(obj, 'maxTokens', 0));
    }
    return out;
  }

  /** 写回 paramsJson（全哨兵 → ''） */
  setParams(params: AiTaskParams): void {
    const parts: string[] = [];
    if (params.temperature >= 0) {
      parts.push('"temperature":' + AiTaskPreset.jsonNumber(params.temperature));
    }
    if (params.topP >= 0) {
      parts.push('"topP":' + AiTaskPreset.jsonNumber(params.topP));
    }
    if (params.maxOutputTokens > 0) {
      parts.push('"maxOutputTokens":' + Math.trunc(params.maxOutputTokens).toString());
    }
    this.paramsJson = parts.length > 0 ? '{' + parts.join(',') + '}' : '';
  }

  /** 解析 chunkPolicyJson（脏数据 → 全默认），键名同时认驼峰与下划线写法 */
  chunkPolicy(): AiChunkPolicy {
    const out: AiChunkPolicy = defaultAiChunkPolicy();
    const json: string = this.chunkPolicyJson;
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
    out.maxCharsPerChunk = AiTaskPreset.readNumber(obj, 'maxCharsPerChunk',
      AiTaskPreset.readNumber(obj, 'max_chars_per_chunk', AiTaskPreset.readNumber(obj, 'maxChunkSize', 0)));
    out.overlapChars = AiTaskPreset.readNumber(obj, 'overlapChars',
      AiTaskPreset.readNumber(obj, 'overlap_chars', AiTaskPreset.readNumber(obj, 'overlap', 0)));
    out.maxChunks = AiTaskPreset.readNumber(obj, 'maxChunks',
      AiTaskPreset.readNumber(obj, 'max_chunks', 0));
    const recursive: ESObject = obj['recursive'];
    if (typeof recursive === 'boolean') {
      out.recursive = recursive as boolean;
    } else if (typeof recursive === 'number') {
      out.recursive = (recursive as number) !== 0;
    } else {
      const summarize: ESObject = obj['summarize'];
      out.recursive = summarize === true;
    }
    return out;
  }

  /** 写回 chunkPolicyJson（全默认 → ''） */
  setChunkPolicy(policy: AiChunkPolicy): void {
    const parts: string[] = [];
    if (policy.maxCharsPerChunk > 0) {
      parts.push('"maxCharsPerChunk":' + Math.trunc(policy.maxCharsPerChunk).toString());
    }
    if (policy.overlapChars > 0) {
      parts.push('"overlapChars":' + Math.trunc(policy.overlapChars).toString());
    }
    if (policy.maxChunks > 0) {
      parts.push('"maxChunks":' + Math.trunc(policy.maxChunks).toString());
    }
    if (policy.recursive) {
      parts.push('"recursive":true');
    }
    this.chunkPolicyJson = parts.length > 0 ? '{' + parts.join(',') + '}' : '';
  }

  /**
   * 这条预置**是否声明**要分块（策略开了 maxCharsPerChunk）。
   * 注意：ai/AiTaskRunner 不做分块，声明了也不会自动生效 —— 调用方要按这个宽度自己切内容。
   */
  isChunkingEnabled(): boolean {
    return this.chunkPolicy().maxCharsPerChunk > 0;
  }

  /** 是否可选（启用 + 目标类型有内置模板 + 模板非空） */
  isUsable(): boolean {
    if (!this.enabled) {
      return false;
    }
    if (this.promptTemplate.trim().length === 0) {
      return AiTaskTemplates.get(this.toTaskType()).promptTemplate.length > 0;
    }
    return true;
  }

  /** 排序比较（同 taskType 内按 sortNumber，再按 id 稳定兜底） */
  compareBySort(other: AiTaskPreset): number {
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
    if (this.taskType.trim().length === 0) {
      return 'taskType 未配置';
    }
    const template: string = this.promptTemplate.length > 0
      ? this.promptTemplate : AiTaskTemplates.promptOf(this.toTaskType());
    if (template.trim().length === 0) {
      return '提示词模板为空';
    }
    const params: AiTaskParams = this.paramsOrDefaults();
    if (params.temperature > 2) {
      return 'temperature 超出范围（0~2）';
    }
    const policy: AiChunkPolicy = this.chunkPolicy();
    if (policy.overlapChars > 0 && policy.maxCharsPerChunk > 0 &&
      policy.overlapChars >= policy.maxCharsPerChunk) {
      return 'overlapChars 必须小于 maxCharsPerChunk';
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
  clone(): AiTaskPreset {
    const out = new AiTaskPreset();
    out.id = this.id;
    out.taskType = this.taskType;
    out.name = this.name;
    out.modelProfileId = this.modelProfileId;
    out.promptTemplate = this.promptTemplate;
    out.paramsJson = this.paramsJson;
    out.chunkPolicyJson = this.chunkPolicyJson;
    out.enabled = this.enabled;
    out.isDefault = this.isDefault;
    out.sortNumber = this.sortNumber;
    out.createdAt = this.createdAt;
    out.updatedAt = this.updatedAt;
    return out;
  }

  // ─────────────────── → ai/ 层 ───────────────────

  /** 转成 TaskTemplate（内置模板打底 + 本实体的模板/参数覆盖） */
  toTaskTemplate(): TaskTemplate {
    const type: AiTaskType = this.toTaskType();
    const base: TaskTemplate = AiTaskTemplates.get(type);
    const out: TaskTemplate = base.copy();
    out.taskType = type;
    if (this.name.length > 0) {
      out.name = this.name;
    }
    if (this.promptTemplate.trim().length > 0) {
      out.promptTemplate = this.promptTemplate;
    }
    const params: AiTaskParams = this.paramsOrDefaults();
    if (params.temperature >= 0) {
      out.temperature = params.temperature;
    }
    if (params.maxOutputTokens > 0) {
      out.maxOutputTokens = params.maxOutputTokens;
    }
    return out;
  }

  /**
   * 把本预置的参数盖到一份 TaskInput 上（**原地改并返回同一个对象**，便于链式）：
   *   taskType           ← toTaskType()
   *   templateOverride   ← promptTemplate（非空才覆盖）
   *   temperatureOverride← params.temperature（<0 → -1，表示用模板默认）
   *   maxOutputTokens    ← params.maxOutputTokens（≤0 → 0，表示不发）
   * 不动 bookName/author/content/history 这些「本次阅读上下文」，那些由调用方填。
   */
  applyTo(input: TaskInput): TaskInput {
    input.taskType = this.toTaskType();
    const template: string = this.promptTemplate.trim();
    if (template.length > 0) {
      input.templateOverride = this.promptTemplate;
    }
    const params: AiTaskParams = this.paramsOrDefaults();
    input.temperatureOverride = params.temperature >= 0 ? params.temperature : -1;
    input.maxOutputTokens = params.maxOutputTokens > 0 ? params.maxOutputTokens : 0;
    return input;
  }

  // ─────────────────── JSON ───────────────────

  aiTaskPresetToJson(): string {
    return JSON.stringify(this);
  }

  static aiTaskPresetFromJson(json: string): AiTaskPreset | null {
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
    const out = new AiTaskPreset();
    if (typeof obj.id === 'string') {
      out.id = obj.id as string;
    }
    if (typeof obj.taskType === 'string') {
      out.taskType = obj.taskType as string;
    }
    if (typeof obj.name === 'string') {
      out.name = obj.name as string;
    }
    if (typeof obj.modelProfileId === 'string') {
      out.modelProfileId = obj.modelProfileId as string;
    }
    if (typeof obj.promptTemplate === 'string') {
      out.promptTemplate = obj.promptTemplate as string;
    }
    if (typeof obj.paramsJson === 'string') {
      out.paramsJson = obj.paramsJson as string;
    }
    if (typeof obj.chunkPolicyJson === 'string') {
      out.chunkPolicyJson = obj.chunkPolicyJson as string;
    }
    if (typeof obj.enabled === 'boolean') {
      out.enabled = obj.enabled as boolean;
    } else if (typeof obj.enabled === 'number') {
      out.enabled = (obj.enabled as number) !== 0;
    }
    if (typeof obj.isDefault === 'boolean') {
      out.isDefault = obj.isDefault as boolean;
    } else if (typeof obj.isDefault === 'number') {
      out.isDefault = (obj.isDefault as number) !== 0;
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

  /** JSON 数字输出（NaN/Infinity 落成 0） */
  private static jsonNumber(value: number): string {
    if (!Number.isFinite(value)) {
      return '0';
    }
    return value.toString();
  }
}
