/**
 * 预置任务执行（对应上游 AiTaskPreset / AiTaskType）
 *
 * 迁移自 legado:
 *   app/src/main/java/io/legado/app/data/entities/AiTaskPreset.kt（taskType + promptTemplate + paramsJson）
 *   app/src/main/java/io/legado/app/ui/config/ai/prompt/AiPromptConfigViewModel.kt（任务→默认提示词表）
 *   app/src/main/java/io/legado/app/ui/config/ai/summary/AiSummaryConfigViewModel.kt（章节摘要参数）
 *   app/src/main/java/io/legado/app/data/repository/AiTextRepositoryImpl.kt（任务执行流程）
 *
 * 与上游的差异：
 *   · **内置提示词是重写的**：上游提示词在 R.string.ai_prompt_default_*（XML 资源）里，
 *     .reference 只 sparse-checkout 了 .kt，拿不到 string 资源。所以下面的模板按
 *     上游同名任务的**意图**重写（书籍摘要/章节摘要/角色分析/润色/自定义），
 *     不是逐字照搬。要逐字对齐就把模板入口换成 AiTaskPreset.promptTemplate（见 TaskInput.templateOverride）。
 *   · 上游任务类型有 8 种（CHAT / TRANSLATE_CHAPTER / SUMMARIZE_CHAPTER / CLEAN_SELECTION /
 *     TEXT_FACTORY / ANALYZE_SPEECH / IDENTIFY_CHARACTERS / BOOKSHELF_AUTO_GROUP）。
 *     本层只落 5 种（书籍摘要 / 章节摘要 / 角色分析 / 内容润色 / 自定义），其余走 CUSTOM +
 *     自定义指令，避免为一次性任务堆一堆枚举。aiTaskTypeFrom() 会把上游名字折过来。
 *   · 上游的 chunkPolicyJson（长文分块递归摘要）本层不做：预算不够时由 PromptBuilder 截正文
 *     并在 TaskResult.notes 里如实报告。真要分块，调用方按章节循环调 run() 即可。
 *   · 上游 paramsJson 里存 temperature/topP/maxOutputTokens；本层直接在 TaskTemplate 上表达。
 */

import {
  PromptBudget, PromptBuildRequest, PromptBuildResult, PromptBuilder,
  PromptMessage, PromptVars
} from './PromptBuilder';
import { AiProvider, ChatRequest, ChatResponse, AiProviderConfig } from './AiProvider';

// ───────────────────────── 任务类型 ─────────────────────────

/** 预置任务类型。字符串值即持久化值（对齐上游 AiTaskType 的写法） */
export enum AiTaskType {
  /** 整本书/大段内容的摘要 */
  BOOK_SUMMARY = 'book_summary',
  /** 单章摘要 */
  CHAPTER_SUMMARY = 'chapter_summary',
  /** 角色分析 */
  CHARACTER_ANALYSIS = 'character_analysis',
  /** 内容润色 */
  POLISH = 'polish',
  /** 自定义（提示词由用户给） */
  CUSTOM = 'custom'
}

/** 宽松解析任务类型：兼容上游的 taskType 字符串，认不出的一律 CUSTOM */
export function aiTaskTypeFrom(value: string): AiTaskType {
  const lower: string = value.trim().toLowerCase();
  if (lower === 'book_summary' || lower === 'summarize_book' || lower === 'booksummary') {
    return AiTaskType.BOOK_SUMMARY;
  }
  if (lower === 'chapter_summary' || lower === 'summarize_chapter' || lower === 'summary') {
    return AiTaskType.CHAPTER_SUMMARY;
  }
  if (lower === 'character_analysis' || lower === 'identify_characters' || lower === 'character') {
    return AiTaskType.CHARACTER_ANALYSIS;
  }
  if (lower === 'polish' || lower === 'clean_selection' || lower === 'proofread') {
    return AiTaskType.POLISH;
  }
  return AiTaskType.CUSTOM;
}

// ───────────────────────── 模板 ─────────────────────────

/**
 * 一个预置任务的完整定义。
 * 字段对齐 AiTaskPreset：taskType / promptTemplate / paramsJson(temperature,maxOutputTokens) / name。
 */
export class TaskTemplate {
  taskType: AiTaskType = AiTaskType.CUSTOM;
  /** 展示名（中文，直接给 UI 用） */
  name: string = '';
  /** 一句话说明（UI 副标题） */
  description: string = '';
  /** 提示词模板，含 {{占位符}} */
  promptTemplate: string = '';
  /** 默认温度 */
  temperature: number = 0.3;
  /** 默认输出上限（0 = 不发，用服务端默认） */
  maxOutputTokens: number = 0;
  /** 是否要求有正文（没有正文时不建议执行） */
  requireContent: boolean = true;

  copy(): TaskTemplate {
    const out = new TaskTemplate();
    out.taskType = this.taskType;
    out.name = this.name;
    out.description = this.description;
    out.promptTemplate = this.promptTemplate;
    out.temperature = this.temperature;
    out.maxOutputTokens = this.maxOutputTokens;
    out.requireContent = this.requireContent;
    return out;
  }
}

// ── 内置提示词（重写版，见文件头的差异说明） ──

export const TEMPLATE_BOOK_SUMMARY: string =
  '你是一位资深图书编辑。请**只**依据下面给出的内容写一份结构化摘要，' +
  '不要编造情节，也不要引用没给出的信息。\n\n' +
  '书名：{{title}}\n' +
  '作者：{{author}}\n\n' +
  '内容节选：\n{{content}}\n\n' +
  '请按以下结构输出：\n' +
  '1. 一句话概括\n' +
  '2. 主要人物及其关系\n' +
  '3. 情节脉络（按阶段）\n' +
  '4. 主题与风格\n' +
  '5. 适合的读者\n' +
  '若节选不足以判断某一项，直接写「节选未覆盖」。';

export const TEMPLATE_CHAPTER_SUMMARY: string =
  '你是一位阅读助手。请为下面这一章写一段摘要，供读者回顾前情。\n\n' +
  '书名：{{title}}\n' +
  '章节：{{chapter}}\n\n' +
  '正文：\n{{content}}\n\n' +
  '要求：\n' +
  '· 300 字以内，按时间顺序\n' +
  '· 保留关键人物名、地点和结果\n' +
  '· 只写正文里出现过的事实，不要推测后续剧情';

export const TEMPLATE_CHARACTER_ANALYSIS: string =
  '你是一位文学分析助手。请基于下面的正文片段分析角色。\n\n' +
  '书名：{{title}}\n' +
  '作者：{{author}}\n' +
  '章节：{{chapter}}\n\n' +
  '正文：\n{{content}}\n\n' +
  '请输出：\n' +
  '1. 出场角色清单（姓名／身份／与其他角色的关系）\n' +
  '2. 每个角色的性格特征，每条都要附正文依据\n' +
  '3. 角色之间的冲突与动机\n' +
  '4. 易混淆的名字，说明区分方法\n' +
  '没有出场的角色不要列。';

export const TEMPLATE_POLISH: string =
  '你是一位中文文字编辑。请润色下面的文本，保持原意与信息量不变。\n\n' +
  '作者：{{author}}\n\n' +
  '原文：\n{{content}}\n\n' +
  '要求：\n' +
  '· 只改表达，不加内容、不删事实\n' +
  '· 保持段落顺序与对话归属\n' +
  '· 直接输出润色后的正文，不要解释、不要加标题';

export const TEMPLATE_CUSTOM: string =
  '{{instruction}}\n\n{{content}}';

/** 默认温度 */
export const TEMPERATURE_SUMMARY: number = 0.3;
export const TEMPERATURE_ANALYSIS: number = 0.2;
export const TEMPERATURE_POLISH: number = 0.4;
export const TEMPERATURE_CUSTOM: number = 0.7;

/**
 * 内置任务模板表。对齐上游 AiPromptConfigViewModel 的 taskPromptMetas，
 * 但提示词是重写的（见文件头）。
 */
export class AiTaskTemplates {
  static get(type: AiTaskType): TaskTemplate {
    const out = new TaskTemplate();
    out.taskType = type;
    if (type === AiTaskType.BOOK_SUMMARY) {
      out.name = '书籍摘要';
      out.description = '按固定结构概括全书内容';
      out.promptTemplate = TEMPLATE_BOOK_SUMMARY;
      out.temperature = TEMPERATURE_SUMMARY;
      out.requireContent = true;
    } else if (type === AiTaskType.CHAPTER_SUMMARY) {
      out.name = '章节摘要';
      out.description = '为一章写 300 字以内前情提要';
      out.promptTemplate = TEMPLATE_CHAPTER_SUMMARY;
      out.temperature = TEMPERATURE_SUMMARY;
      out.requireContent = true;
    } else if (type === AiTaskType.CHARACTER_ANALYSIS) {
      out.name = '角色分析';
      out.description = '提取出场角色、性格与关系';
      out.promptTemplate = TEMPLATE_CHARACTER_ANALYSIS;
      out.temperature = TEMPERATURE_ANALYSIS;
      out.requireContent = true;
    } else if (type === AiTaskType.POLISH) {
      out.name = '内容润色';
      out.description = '改表达不改事实';
      out.promptTemplate = TEMPLATE_POLISH;
      out.temperature = TEMPERATURE_POLISH;
      out.requireContent = true;
    } else {
      out.name = '自定义';
      out.description = '用自定义指令处理选中内容';
      out.promptTemplate = TEMPLATE_CUSTOM;
      out.temperature = TEMPERATURE_CUSTOM;
      out.requireContent = false;
    }
    return out;
  }

  static all(): TaskTemplate[] {
    return [
      AiTaskTemplates.get(AiTaskType.BOOK_SUMMARY),
      AiTaskTemplates.get(AiTaskType.CHAPTER_SUMMARY),
      AiTaskTemplates.get(AiTaskType.CHARACTER_ANALYSIS),
      AiTaskTemplates.get(AiTaskType.POLISH),
      AiTaskTemplates.get(AiTaskType.CUSTOM)
    ];
  }

  static promptOf(type: AiTaskType): string {
    return AiTaskTemplates.get(type).promptTemplate;
  }

  static nameOf(type: AiTaskType): string {
    return AiTaskTemplates.get(type).name;
  }
}

// ───────────────────────── 输入 / 输出 ─────────────────────────

/** 一次任务的输入（字段对齐 AiTaskPreset + 阅读上下文） */
export class TaskInput {
  taskType: AiTaskType = AiTaskType.CUSTOM;
  /** 书名 */
  bookName: string = '';
  /** 作者 */
  author: string = '';
  /** 章节名（如「第 12 章 夜行」） */
  chapterTitle: string = '';
  /** 书/章节正文 —— 唯一可能被预算截断的部分 */
  content: string = '';
  /** 用户提问（自定义任务或带提问的摘要） */
  question: string = '';
  /** 自定义指令（CUSTOM 必需） */
  instruction: string = '';
  /** 已有摘要/前情提要，可选注入 {{summary}} */
  summary: string = '';
  /** 历史对话（旧→新），通常来自 ChatSession.historyForPrompt(true) */
  history: PromptMessage[] = [];
  /** 覆盖内置模板（用户在设置里改过提示词时传 AiTaskPreset.promptTemplate） */
  templateOverride: string = '';
  /** 覆盖温度；<0 用模板默认 */
  temperatureOverride: number = -1;
  /** 覆盖输出上限；<=0 不发 */
  maxOutputTokens: number = 0;
  /** 额外 system 提示词；空串表示不额外加 */
  systemPrompt: string = '';
}

/** prepare() 的产物：可直接喂给 PromptBuilder 的中间态（纯计算，可断言） */
export class PreparedTask {
  taskType: AiTaskType = AiTaskType.CUSTOM;
  template: TaskTemplate = new TaskTemplate();
  vars: PromptVars = new PromptVars();
  budget: PromptBudget = new PromptBudget();
  /** 组装结果（含最终消息与诊断） */
  prompt: PromptBuildResult = new PromptBuildResult();
  temperature: number = 0.7;
  maxOutputTokens: number = 0;
  /** 组装前的输入校验问题（'' = 没问题） */
  problem: string = '';
}

/** 一次任务执行的结果 */
export class TaskResult {
  ok: boolean = false;
  taskType: AiTaskType = AiTaskType.CUSTOM;
  /** 模型输出正文 */
  text: string = '';
  /** 思考过程（可为空） */
  reasoning: string = '';
  /** 提示词 token 估算 */
  promptTokens: number = 0;
  /** 服务端回报的 completion tokens（0 = 未回报） */
  completionTokens: number = 0;
  /** 本次实际使用的温度（模板默认或调用方覆盖） */
  temperature: number = 0;
  providerName: string = '';
  model: string = '';
  /** 被预算丢掉的历史条数 */
  droppedHistoryCount: number = 0;
  contentTruncated: boolean = false;
  contentDropped: boolean = false;
  overBudget: boolean = false;
  /** 失败原因（已脱敏：provider 名 + 状态码 + 服务端片段） */
  error: string = '';
  /** 组装阶段的诊断信息 */
  notes: string[] = [];
  /** 组装明细（调试/展示「本次带了什么上下文」） */
  promptDetail: PromptBuildResult = new PromptBuildResult();
}

// ───────────────────────── 执行器 ─────────────────────────

/**
 * 预置任务执行器：模板选择 → 变量填充 → 预算裁剪 → 调 provider。
 *
 * 用法：
 *   const runner = new AiTaskRunner(provider, budget, config);
 *   const result = await runner.run(input);
 *   if (result.ok) { show(result.text); } else { toast(result.error); }
 */
export class AiTaskRunner {
  private provider: AiProvider | null;
  private budget: PromptBudget;
  private config: AiProviderConfig | null;

  constructor(provider: AiProvider | null, budget?: PromptBudget, config?: AiProviderConfig) {
    this.provider = provider;
    this.budget = budget !== undefined && budget !== null ? budget : new PromptBudget();
    this.config = config !== undefined && config !== null ? config : null;
  }

  getBudget(): PromptBudget {
    return this.budget;
  }

  /** 换提供方/预算（配置页改完参数后调用） */
  setProvider(provider: AiProvider | null, config?: AiProviderConfig): void {
    this.provider = provider;
    if (config !== undefined && config !== null) {
      this.config = config;
    }
  }

  /**
   * 纯计算：选模板、填变量、按预算组装。
   * 不发网络请求，因此可以被单测逐条断言（见 test/ai_task_runner_test.js）。
   */
  prepare(input: TaskInput): PreparedTask {
    const out = new PreparedTask();
    out.taskType = input.taskType;

    const template: TaskTemplate = AiTaskRunner.templateOf(input);
    out.template = template;

    // ① 变量
    out.vars = AiTaskRunner.varsOf(input, template);

    // ② 预算（复制一份，避免调用方改到共享对象）
    out.budget = AiTaskRunner.copyBudget(this.budget);

    // ③ 组装
    const req = new PromptBuildRequest();
    req.template = template.promptTemplate;
    req.vars = out.vars;
    req.history = input.history;
    req.systemPrompt = input.systemPrompt;
    req.budget = out.budget;
    out.prompt = PromptBuilder.assemble(req);

    // ④ 参数
    out.temperature = input.temperatureOverride >= 0
      ? input.temperatureOverride : template.temperature;
    out.maxOutputTokens = input.maxOutputTokens > 0
      ? input.maxOutputTokens : template.maxOutputTokens;

    // ⑤ 输入校验（不抛，交给调用方决定提示还是继续）
    out.problem = AiTaskRunner.validate(input, template);
    return out;
  }

  /** 执行任务；失败不抛，统一落到 TaskResult.error（已脱敏） */
  async run(input: TaskInput): Promise<TaskResult> {
    const prepared: PreparedTask = this.prepare(input);
    const result = new TaskResult();
    result.taskType = input.taskType;
    result.promptTokens = prepared.prompt.estimatedTokens;
    result.temperature = prepared.temperature;
    result.droppedHistoryCount = prepared.prompt.droppedHistoryCount;
    result.contentTruncated = prepared.prompt.contentTruncated;
    result.contentDropped = prepared.prompt.contentDropped;
    result.overBudget = prepared.prompt.overBudget;
    result.notes = prepared.prompt.notes;
    result.promptDetail = prepared.prompt;
    if (this.config !== null) {
      result.providerName = this.config.name.length > 0 ? this.config.name : this.config.id;
      result.model = this.config.model;
    }

    if (prepared.problem.length > 0) {
      result.error = '任务输入不完整：' + prepared.problem;
      return result;
    }
    if (this.provider === null) {
      result.error = '未配置 AI 提供方';
      return result;
    }
    if (prepared.prompt.messages.length === 0) {
      result.error = '组装结果为 0 条消息';
      return result;
    }

    const req = new ChatRequest();
    req.messages = prepared.prompt.messages;
    req.temperature = prepared.temperature;
    req.maxTokens = prepared.maxOutputTokens;
    req.stream = false;

    try {
      const resp: ChatResponse = await this.provider.chat(req);
      result.text = resp.text;
      result.reasoning = resp.reasoning;
      result.completionTokens = resp.completionTokens;
      result.model = resp.model.length > 0 ? resp.model : result.model;
      result.ok = resp.hasText();
      if (!result.ok) {
        result.error = 'AI 返回了空内容';
      }
      return result;
    } catch (e) {
      // AiProviderError 的 message 已经脱敏；非预期异常也走一遍 message（不含密钥）
      const err = e as Error;
      result.error = err !== undefined && err !== null && err.message !== undefined
        ? err.message : 'AI 调用失败（未知错误）';
      result.ok = false;
      return result;
    }
  }

  // ── 纯函数辅助 ──

  /** 选模板：用户覆盖 > 内置 */
  static templateOf(input: TaskInput): TaskTemplate {
    const base: TaskTemplate = AiTaskTemplates.get(input.taskType);
    if (input.templateOverride.length > 0) {
      const custom: TaskTemplate = base.copy();
      custom.promptTemplate = input.templateOverride;
      return custom;
    }
    return base;
  }

  /**
   * 填变量。bookName 同时写进 {{title}} 和 {{bookName}}（很多模板两个名字都写），
   * 章节名缺省时用书名兜底，避免模板里出现「章节：」后面空着。
   */
  static varsOf(input: TaskInput, template: TaskTemplate): PromptVars {
    const vars = new PromptVars();
    vars.content = input.content;
    vars.title = input.bookName;
    vars.bookName = input.bookName;
    vars.author = input.author;
    vars.chapter = input.chapterTitle.length > 0 ? input.chapterTitle : input.bookName;
    vars.question = input.question;
    vars.summary = input.summary;
    vars.instruction = input.instruction.length > 0
      ? input.instruction : ('请按你的专业判断处理下面的内容。');
    if (input.taskType === AiTaskType.CUSTOM && input.instruction.length === 0) {
      // CUSTOM 没有指令时把问题当指令（用户点了「问 AI」但没写指令的常见路径）
      vars.instruction = input.question;
    }
    return vars;
  }

  /** 输入校验：返回 '' 表示可以执行 */
  static validate(input: TaskInput, template: TaskTemplate): string {
    if (template.requireContent && input.content.trim().length === 0) {
      return '缺少正文（' + template.name + '需要内容）';
    }
    if (input.taskType === AiTaskType.CUSTOM) {
      const instruction: string = input.instruction.trim().length > 0
        ? input.instruction.trim() : input.question.trim();
      if (instruction.length === 0) {
        return '自定义任务缺少指令（instruction 或 question 至少给一个）';
      }
    }
    const templateText: string = input.templateOverride.length > 0
      ? input.templateOverride : template.promptTemplate;
    if (templateText.trim().length === 0) {
      return '提示词模板为空';
    }
    return '';
  }

  /** 复制预算（PromptBudget 是可变对象，避免多个任务共享同一份被改串） */
  static copyBudget(source: PromptBudget): PromptBudget {
    const out = new PromptBudget();
    out.maxPromptTokens = source.maxPromptTokens;
    out.minHistoryKeep = source.minHistoryKeep;
    out.includeHistory = source.includeHistory;
    out.allowDropContent = source.allowDropContent;
    out.appendQuestionIfMissing = source.appendQuestionIfMissing;
    return out;
  }

  /**
   * 按模型能力造一份合适预算：prompt 预算 = 上下文窗口 − 输出预留。
   * contextWindow <= 0 时返回默认预算（不猜窗口）。
   */
  static budgetFor(config: AiProviderConfig, maxOutputTokens: number): PromptBudget {
    const budget = new PromptBudget();
    const reserve: number = maxOutputTokens > 0 ? maxOutputTokens
      : (config.maxTokens > 0 ? config.maxTokens : 0);
    if (config.contextWindow > 0) {
      const room: number = config.contextWindow - reserve;
      budget.maxPromptTokens = room > 0 ? room : Math.floor(config.contextWindow / 2);
    }
    return budget;
  }
}
