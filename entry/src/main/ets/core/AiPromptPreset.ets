/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/AiPromptPreset.kt（604 B）
 * 差异：
 *   · Room @Entity(tableName = "ai_prompt_presets") → relationalStore 表 ai_prompt_presets，
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_AI_PROMPT_PRESET：**9 个列逐列对应**。
 *   · 上游这个实体就是「taskType + 一段指令文本 + 排序/内置标记」，没有参数列：
 *     温度/输出上限一律由内置模板（AiTaskTemplates）给，用户改提示词不影响采样参数。
 *   · builtIn / enabled 是 Room 的 Boolean（列上存 0/1 INTEGER）→ ArkTS boolean，
 *     fromJson 同时兼容 boolean 与 0/1（备份文件两种都出现过）。
 *   · Kotlin Parcelable → aiPromptPresetToJson() / aiPromptPresetFromJson()。
 *   · **不 import 其它 core 实体**（防循环依赖），只 import ai/ 层。
 *
 * 与 ai/ 层的对应关系（toTaskTemplate 逐字段映射）：
 *   taskType                 → AiTaskType（aiTaskTypeFrom 宽松解析，认不出按 CUSTOM）
 *   instruction              → TaskTemplate.promptTemplate（就是模板正文）
 *   name                     → TaskTemplate.name（空则沿用内置名）
 *   （本表无参数字段）        → TaskTemplate.temperature / maxOutputTokens 取内置默认
 *   description              → 沿用内置模板的说明（本表没这一列）
 *   占位符（{{content}} 等）  → PromptBuilder 的 PLACEHOLDER_*（校验用，见 unknownPlaceholders）
 * 供 AiTaskRunner 使用：把模板正文塞进 TaskInput.templateOverride，或者直接用
 * 本实体的 toTaskTemplate() 结果做比对/预览 —— 两条路都不需要改 ai/ 代码。
 */
import {
  AiTaskType, aiTaskTypeFrom, TaskTemplate, AiTaskTemplates
} from '../ai/AiTaskRunner';
import {
  PromptBuilder, PromptVars, PLACEHOLDER_CONTENT, PLACEHOLDER_QUESTION, PLACEHOLDER_TITLE
} from '../ai/PromptBuilder';

/** 表名。与 legado Room @Entity(tableName = "ai_prompt_presets") 一致 */
export const AI_PROMPT_PRESET_TABLE: string = 'ai_prompt_presets';

/** 一条用户可选的提示词预置（同一 taskType 下可以有多条，按 sortNumber 排） */
export class AiPromptPreset {
  /** **主键**：预置 id */
  id: string = '';

  /** 任务类型（AiTaskType 的字符串值，见 aiTaskTypeFrom 的兼容表） */
  taskType: string = '';

  /** 展示名（UI 列表里那行标题） */
  name: string = '';

  /** 提示词正文（含 {{占位符}}），存的就是最终发给模型的那段指令 */
  instruction: string = '';

  /** 是否在 UI 里可选 */
  enabled: boolean = true;

  /** 是否内置（内置项不允许删除，只允许停用/复制） */
  builtIn: boolean = false;

  /** 同一 taskType 内的排序号（小的在前） */
  sortNumber: number = 0;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 最后修改时间（毫秒） */
  updatedAt: number = 0;

  // ─────────────────── 派生访问 ───────────────────

  /** 任务类型枚举（宽松解析，认不出按 CUSTOM —— 与 AiTaskRunner 的折叠策略一致） */
  toTaskType(): AiTaskType {
    return aiTaskTypeFrom(this.taskType);
  }

  /** 展示名（空则退化为任务类型的内置名，UI 不出现空行） */
  display(): string {
    if (this.name.length > 0) {
      return this.name;
    }
    return AiTaskTemplates.nameOf(this.toTaskType());
  }

  /** 指令里出现的占位符（规范化名，按出现顺序去重） */
  placeholders(): string[] {
    return PromptBuilder.listPlaceholders(this.instruction);
  }

  /**
   * 指令里出现的、PromptBuilder 不认识的占位符。
   * 拼错（{{contnet}}）会出现在这里 —— 配置页应该据此提示，而不是静静发一串花括号给模型。
   */
  unknownPlaceholders(): string[] {
    return PromptBuilder.findUnknownPlaceholders(this.instruction, new PromptVars());
  }

  /** 是否用了 {{content}}（要求内容的模板必须带它，否则正文根本没进提示词） */
  usesContent(): boolean {
    return PromptBuilder.hasPlaceholder(this.instruction, PLACEHOLDER_CONTENT);
  }

  /** 是否用了 {{question}} */
  usesQuestion(): boolean {
    return PromptBuilder.hasPlaceholder(this.instruction, PLACEHOLDER_QUESTION);
  }

  /** 是否用了 {{title}} */
  usesTitle(): boolean {
    return PromptBuilder.hasPlaceholder(this.instruction, PLACEHOLDER_TITLE);
  }

  /** 是否可选（启用 + 指令非空） */
  isUsable(): boolean {
    return this.enabled && this.instruction.trim().length > 0;
  }

  /** 排序比较（同 taskType 内按 sortNumber，再按 id 稳定兜底） */
  compareBySort(other: AiPromptPreset): number {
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
    if (this.instruction.trim().length === 0) {
      return '提示词正文（instruction）为空';
    }
    const unknown: string[] = this.unknownPlaceholders();
    if (unknown.length > 0) {
      return '提示词里有不认识的占位符：' + unknown.join('、');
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
  clone(): AiPromptPreset {
    const out = new AiPromptPreset();
    out.id = this.id;
    out.taskType = this.taskType;
    out.name = this.name;
    out.instruction = this.instruction;
    out.enabled = this.enabled;
    out.builtIn = this.builtIn;
    out.sortNumber = this.sortNumber;
    out.createdAt = this.createdAt;
    out.updatedAt = this.updatedAt;
    return out;
  }

  // ─────────────────── → ai/ 层 ───────────────────

  /**
   * 转成 AiTaskRunner 用的模板：内置模板打底（拿到温度/输出上限/说明），
   * 再用本实体的 name + instruction 覆盖提示词部分。
   * 直接喂 AiTaskInput.templateOverride 也行（AiTaskRunner.templateOf 会做同样的覆盖）。
   */
  toTaskTemplate(): TaskTemplate {
    const type: AiTaskType = this.toTaskType();
    const base: TaskTemplate = AiTaskTemplates.get(type);
    const out: TaskTemplate = base.copy();
    out.taskType = type;
    if (this.name.length > 0) {
      out.name = this.name;
    }
    if (this.instruction.length > 0) {
      out.promptTemplate = this.instruction;
    }
    return out;
  }

  /** 直接可塞进 TaskInput.templateOverride 的模板正文（'' 表示不该覆盖） */
  templateOverride(): string {
    return this.instruction.trim().length > 0 ? this.instruction : '';
  }

  // ─────────────────── JSON ───────────────────

  aiPromptPresetToJson(): string {
    return JSON.stringify(this);
  }

  static aiPromptPresetFromJson(json: string): AiPromptPreset | null {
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
    const out = new AiPromptPreset();
    if (typeof obj.id === 'string') {
      out.id = obj.id as string;
    }
    if (typeof obj.taskType === 'string') {
      out.taskType = obj.taskType as string;
    }
    if (typeof obj.name === 'string') {
      out.name = obj.name as string;
    }
    if (typeof obj.instruction === 'string') {
      out.instruction = obj.instruction as string;
    }
    if (typeof obj.enabled === 'boolean') {
      out.enabled = obj.enabled as boolean;
    } else if (typeof obj.enabled === 'number') {
      out.enabled = (obj.enabled as number) !== 0;
    }
    if (typeof obj.builtIn === 'boolean') {
      out.builtIn = obj.builtIn as boolean;
    } else if (typeof obj.builtIn === 'number') {
      out.builtIn = (obj.builtIn as number) !== 0;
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
}
