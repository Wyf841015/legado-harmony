/**
 * 提示词组装 + token 预算截断（纯逻辑，零 import —— 可被 .compiler 真检查，
 * 也能 Node 转译后跑断言，见 test/prompt_builder_test.js）
 *
 * 迁移自 legado:
 *   app/src/main/java/io/legado/app/domain/model/AiPromptTemplate.kt（模板与占位符约定）
 *   app/src/main/java/io/legado/app/ui/config/ai/prompt/AiPromptConfigViewModel.kt（任务→提示词映射）
 *   app/src/main/java/io/legado/app/data/repository/ai/AiReasoningRequest.kt（上下文裁剪顺序）
 *
 * 与上游的差异：
 *   · 上游把「模板渲染」散在 AiTextRepositoryImpl 里用 String.format / replace 做；
 *     这里收敛成一个纯函数 assemble()，输入输出都是显式对象，便于单测。
 *   · 上游没有独立的 token 估算模块（直接用模型 contextWindow 一刀切）。
 *     这里加 estimateTokens()：中文 ≈1 字 1 token，英文 ≈4 字 1 token，
 *     只为「别把上下文撑爆」服务，不追求与厂商 tokenizer 逐 token 对齐。
 *   · 截断优先级按本项目要求固定为：① 从最旧的历史开始删 ② 再缩书正文 ③ 用户当前问题永不截断。
 *     上游是按 chunk 切正文、历史整段丢，没有这个优先级概念。
 *
 * 为什么本文件不 import 任何东西：
 *   PromptBuilder 是整个 AI 层的叶子节点（AiProvider / ChatSession / AiTaskRunner 都依赖它），
 *   保持零 import 才能被 Node 直接转译执行，让预算与截断逻辑跑真断言而不是「看起来对」。
 */

// ───────────────────────── 角色 ─────────────────────────

/**
 * 对话角色。对应 OpenAI 的 role 字段，也对应上游 AiMessageRole。
 * TOOL 已支持（tool calling 回灌）：工具执行结果以 role='tool' 追加到历史。
 */
export enum ChatRole {
  SYSTEM = 'system',
  USER = 'user',
  ASSISTANT = 'assistant',
  TOOL = 'tool'
}

/** 宽松解析角色字符串（持久化里存的是 string）；不认识的一律当 user */
export function chatRoleFrom(value: string): ChatRole {
  const lower: string = value.toLowerCase();
  if (lower === 'system') {
    return ChatRole.SYSTEM;
  }
  if (lower === 'assistant') {
    return ChatRole.ASSISTANT;
  }
  if (lower === 'tool') {
    return ChatRole.TOOL;
  }
  return ChatRole.USER;
}

/**
 * 一条待发送消息（不含 id/时间戳，那是 ChatSession 的事）。
 * toolCallId / toolCallsJson 是 tool calling 专用，默认空串 —— 普通对话完全不受影响。
 *   · role='tool' 时 toolCallId 必填（关联 assistant 的 tool_calls id）
 *   · role='assistant' 且带 tool_calls 时 toolCallsJson 是序列化好的 tool_calls 数组
 * 用字符串而非结构化对象，是为了让本文件保持零 import（详见文件头）。
 */
export class PromptMessage {
  role: ChatRole = ChatRole.USER;
  content: string = '';
  /** role='tool' 时对应的 tool_call id */
  toolCallId: string = '';
  /** role='assistant' 时携带的 tool_calls JSON 数组字符串（空 = 普通文本消息） */
  toolCallsJson: string = '';

  constructor(role: ChatRole, content: string) {
    this.role = role;
    this.content = content;
  }

  isSystem(): boolean {
    return this.role === ChatRole.SYSTEM;
  }

  static system(content: string): PromptMessage {
    return new PromptMessage(ChatRole.SYSTEM, content);
  }

  static user(content: string): PromptMessage {
    return new PromptMessage(ChatRole.USER, content);
  }

  static assistant(content: string): PromptMessage {
    return new PromptMessage(ChatRole.ASSISTANT, content);
  }

  /** 工具执行结果回灌消息 */
  static tool(content: string, toolCallId: string): PromptMessage {
    const out = new PromptMessage(ChatRole.TOOL, content);
    out.toolCallId = toolCallId;
    return out;
  }

  /** 助手发起工具调用的消息（content 常为空，重点是 toolCallsJson） */
  static assistantWithTools(toolCallsJson: string): PromptMessage {
    const out = new PromptMessage(ChatRole.ASSISTANT, '');
    out.toolCallsJson = toolCallsJson;
    return out;
  }
}

// ───────────────────────── 占位符名 ─────────────────────────

export const PLACEHOLDER_CONTENT: string = 'content';
export const PLACEHOLDER_TITLE: string = 'title';
export const PLACEHOLDER_AUTHOR: string = 'author';
export const PLACEHOLDER_CHAPTER: string = 'chapter';
export const PLACEHOLDER_QUESTION: string = 'question';
export const PLACEHOLDER_BOOK_NAME: string = 'bookname';
export const PLACEHOLDER_SUMMARY: string = 'summary';
export const PLACEHOLDER_INSTRUCTION: string = 'instruction';

/** 所有被 PromptVars 认识的占位符（规范化后的名字） */
export const KNOWN_PLACEHOLDERS: string[] = [
  PLACEHOLDER_CONTENT,
  PLACEHOLDER_TITLE,
  PLACEHOLDER_AUTHOR,
  PLACEHOLDER_CHAPTER,
  PLACEHOLDER_QUESTION,
  PLACEHOLDER_BOOK_NAME,
  PLACEHOLDER_SUMMARY,
  PLACEHOLDER_INSTRUCTION
];

// ───────────────────────── token 估算常量 ─────────────────────────

/** 中日韩字符：1 字 ≈ 1 token（粗估，宁高不低，避免超窗口被服务端截断） */
export const TOKENS_PER_CJK_CHAR: number = 1;

/** 拉丁/数字/符号：4 字 ≈ 1 token */
export const CHARS_PER_LATIN_TOKEN: number = 4;

/** 每条消息的固定开销（OpenAI 风格：role 分隔符等）。只用于预算，不参与替换 */
export const TOKENS_PER_MESSAGE_OVERHEAD: number = 4;

/** 正文被截断时追加的提示语（本身也吃预算） */
export const TRUNCATION_MARKER: string = '\n…（正文过长，已截断）';

/**
 * 组装时代表「正文插槽」的哨兵：先把模板渲染成不带正文的形态，
 * 后面再决定正文放多少 —— 这样「问题部分」从头到尾不被改动能被断言。
 * 选不可打印控制字符，正常文本里不会出现。
 */
export const CONTENT_SLOT: string = '\u0001<ai-content>\u0001';

// ───────────────────────── 变量容器 ─────────────────────────

/**
 * 模板变量。字段全部给默认空串：模板里出现但调用方没给的占位符会渲染成空，
 * 而不是把 `{{author}}` 原样喂给模型（那是上游的一个小毛病）。
 */
export class PromptVars {
  /** 书/章节正文 —— 唯一可能被预算截断的变量 */
  content: string = '';
  /** 书名 */
  title: string = '';
  /** 作者 */
  author: string = '';
  /** 章节名（含「第 N 章」时由调用方拼） */
  chapter: string = '';
  /** 用户当前提问（永不截断） */
  question: string = '';
  /** 书名别名，模板里写 {{bookName}} 也能命中 */
  bookName: string = '';
  /** 已有摘要/前情提要，可选 */
  summary: string = '';
  /** 自定义指令（自定义任务用） */
  instruction: string = '';

  /** 取值；不认识的返回 null（调用方据此决定「保持原样」） */
  get(name: string): string | null {
    const key: string = PromptBuilder.normalizeName(name);
    if (key === PLACEHOLDER_CONTENT || key === 'text') {
      return this.content;
    }
    if (key === PLACEHOLDER_TITLE) {
      return this.title;
    }
    if (key === PLACEHOLDER_AUTHOR) {
      return this.author;
    }
    if (key === PLACEHOLDER_CHAPTER || key === 'chaptertitle') {
      return this.chapter;
    }
    if (key === PLACEHOLDER_QUESTION || key === 'ask') {
      return this.question;
    }
    if (key === PLACEHOLDER_BOOK_NAME || key === 'book') {
      return this.bookName;
    }
    if (key === PLACEHOLDER_SUMMARY) {
      return this.summary;
    }
    if (key === PLACEHOLDER_INSTRUCTION) {
      return this.instruction;
    }
    return null;
  }

  /** 是否认识这个名字（别名也算） */
  has(name: string): boolean {
    return this.get(name) !== null;
  }

  copy(): PromptVars {
    const out = new PromptVars();
    out.content = this.content;
    out.title = this.title;
    out.author = this.author;
    out.chapter = this.chapter;
    out.question = this.question;
    out.bookName = this.bookName;
    out.summary = this.summary;
    out.instruction = this.instruction;
    return out;
  }

  /** 返回副本（不污染调用方对象） */
  withContent(content: string): PromptVars {
    const out = this.copy();
    out.content = content;
    return out;
  }

  withQuestion(question: string): PromptVars {
    const out = this.copy();
    out.question = question;
    return out;
  }
}

// ───────────────────────── 预算与请求/结果 ─────────────────────────

/** 预算与截断策略。maxPromptTokens <= 0 表示「不限」，只做占位符替换 */
export class PromptBudget {
  /** 提示词总预算（不含输出预留；调用方自行从 contextWindow 里减掉 maxOutputTokens） */
  maxPromptTokens: number = 6000;
  /** 最少保留最近几条非 system 历史（预算再紧也不删） */
  minHistoryKeep: number = 0;
  /** 是否带历史（false → 一条都不带，只发 system + 当前请求） */
  includeHistory: boolean = true;
  /** 正文额度为 0 时是否允许整块丢弃（false → 宁可超预算也不丢） */
  allowDropContent: boolean = true;
  /** 模板里没有 {{question}} 时，是否把问题补成单独一条 user 消息 */
  appendQuestionIfMissing: boolean = true;
}

/** 组装请求 */
export class PromptBuildRequest {
  /** 提示词模板，含 {{占位符}} */
  template: string = '';
  /** 变量 */
  vars: PromptVars = new PromptVars();
  /** 历史对话（旧 → 新），system 消息会单独取出且永不删除 */
  history: PromptMessage[] = [];
  /** 系统提示词；空串则不产生 system 消息 */
  systemPrompt: string = '';
  /** 预算策略 */
  budget: PromptBudget = new PromptBudget();
}

/** 组装结果（既有最终消息，也带足诊断信息，UI 层可直接展示「本次丢了 N 条历史」） */
export class PromptBuildResult {
  /** 最终消息列表：system? → 历史 → 当前 user → 补的 question? */
  messages: PromptMessage[] = [];
  /** 系统提示词回填（方便调用方展示） */
  systemPrompt: string = '';
  /** 最终 user 消息正文（含注入的书正文） */
  userContent: string = '';
  /** 最终消息列表的 token 估算（真实重算，不是过程值） */
  estimatedTokens: number = 0;
  /** 预算上限（回填，便于断言 ≤） */
  budgetTokens: number = 0;
  /** true = 没有发生任何截断/丢弃 */
  complete: boolean = true;
  /** 被丢掉的历史条数 */
  droppedHistoryCount: number = 0;
  /** 正文被截断（非空但变短） */
  contentTruncated: boolean = false;
  /** 正文被整块丢弃 */
  contentDropped: boolean = false;
  /** 预算装不下不可截断的部分（模板+问题+system+保护历史）；此时结果可能超预算 */
  overBudget: boolean = false;
  /** 诊断信息（中文，可直接给 UI/日志；不含任何密钥） */
  notes: string[] = [];
}

// ───────────────────────── 主体 ─────────────────────────

/**
 * 提示词组装器。全静态方法，无状态。
 *
 * 典型用法：
 *   const req = new PromptBuildRequest();
 *   req.template = '《{{title}}》正文：{{content}}\n\n问题：{{question}}';
 *   req.vars = vars;
 *   req.history = session.toPromptMessages();
 *   const result = PromptBuilder.assemble(req);
 */
export class PromptBuilder {
  // ── 占位符 ──

  /** 规范化占位符名：去空白、转小写、去掉 `_` 和 `-`（{{Book_Name}} → bookname） */
  static normalizeName(raw: string): string {
    return raw.trim().toLowerCase().split('_').join('').split('-').join('');
  }

  /** 找出模板里所有的占位符名（规范化后，按出现顺序，已去重） */
  static listPlaceholders(template: string): string[] {
    const out: string[] = [];
    const re = new RegExp('\\{\\{\\s*([A-Za-z0-9_\\-]+)\\s*\\}\\}', 'g');
    let m: RegExpExecArray | null = re.exec(template);
    while (m !== null) {
      const name: string = PromptBuilder.normalizeName(m[1]);
      if (name.length > 0 && out.indexOf(name) < 0) {
        out.push(name);
      }
      m = re.exec(template);
    }
    return out;
  }

  /**
   * 模板里是否含某个占位符（支持别名与大小写；不认识的占位符一律不算命中）。
   * 例：hasPlaceholder('{{Book_Name}}', 'bookname') → true；hasPlaceholder('{{foo}}', 'foo') → false
   */
  static hasPlaceholder(template: string, name: string): boolean {
    const target: string = PromptBuilder.canonicalName(name);
    const probe = new PromptVars();
    const names: string[] = PromptBuilder.listPlaceholders(template);
    for (let i = 0; i < names.length; i++) {
      if (probe.has(names[i]) && PromptBuilder.canonicalName(names[i]) === target) {
        return true;
      }
    }
    return false;
  }

  /** 是否是 PromptVars 认识的占位符（含别名） */
  static isKnownPlaceholder(name: string): boolean {
    const probe = new PromptVars();
    return probe.has(name);
  }

  /** 别名 → 正式名；不认识的原样返回 */
  static canonicalName(name: string): string {
    const key: string = PromptBuilder.normalizeName(name);
    if (key === 'text' || key === PLACEHOLDER_CONTENT) {
      return PLACEHOLDER_CONTENT;
    }
    if (key === 'chaptertitle' || key === PLACEHOLDER_CHAPTER) {
      return PLACEHOLDER_CHAPTER;
    }
    if (key === 'ask' || key === PLACEHOLDER_QUESTION) {
      return PLACEHOLDER_QUESTION;
    }
    if (key === 'book' || key === PLACEHOLDER_BOOK_NAME) {
      return PLACEHOLDER_BOOK_NAME;
    }
    return key;
  }

  /** 模板里出现但 PromptVars 不认识的占位符（拼错时会出现在这里，便于配置界面提示） */
  static findUnknownPlaceholders(template: string, vars: PromptVars): string[] {
    const out: string[] = [];
    const names: string[] = PromptBuilder.listPlaceholders(template);
    for (let i = 0; i < names.length; i++) {
      if (!vars.has(names[i])) {
        out.push(names[i]);
      }
    }
    return out;
  }

  /**
   * 替换占位符。
   * · 认识的占位符 → 变量值（未赋值则为空串）
   * · 不认识的占位符 → **保持原样**（让拼写错误显形，而不是静默变空）
   * · 占位符内可以有空格：{{ content }} / {{content }}
   */
  static replacePlaceholders(template: string, vars: PromptVars): string {
    const re = new RegExp('\\{\\{\\s*([A-Za-z0-9_\\-]+)\\s*\\}\\}', 'g');
    const pieces: string[] = [];
    let cursor: number = 0;
    let m: RegExpExecArray | null = re.exec(template);
    while (m !== null) {
      pieces.push(template.substring(cursor, m.index));
      const value: string | null = vars.get(m[1]);
      pieces.push(value === null ? m[0] : value);
      cursor = m.index + m[0].length;
      m = re.exec(template);
    }
    pieces.push(template.substring(cursor));
    return pieces.join('');
  }

  // ── token 估算 ──

  /** 单个 UTF-16 码元是否算「中日韩全角」（≈1 token/字） */
  static isCjkCode(code: number): boolean {
    if (code >= 0x3400 && code <= 0x4dbf) {
      return true; // 扩展 A
    }
    if (code >= 0x4e00 && code <= 0x9fff) {
      return true; // 基本区
    }
    if (code >= 0xf900 && code <= 0xfaff) {
      return true; // 兼容表意
    }
    if (code >= 0x3040 && code <= 0x30ff) {
      return true; // 假名
    }
    if (code >= 0xac00 && code <= 0xd7af) {
      return true; // 谚文
    }
    if (code >= 0x3000 && code <= 0x303f) {
      return true; // CJK 标点（，。、「」等）
    }
    if (code >= 0xff00 && code <= 0xffef) {
      return true; // 全角字符
    }
    return false;
  }

  /**
   * 粗估 token 数：ceil(CJK 字数 × 1 + 其余码元数 ÷ 4)。
   * 不追求与厂商 tokenizer 对齐，只保证「中文不低估」。
   */
  static estimateTokens(text: string): number {
    if (text.length === 0) {
      return 0;
    }
    let cjk: number = 0;
    let other: number = 0;
    for (let i = 0; i < text.length; i++) {
      if (PromptBuilder.isCjkCode(text.charCodeAt(i))) {
        cjk++;
      } else {
        other++;
      }
    }
    return Math.ceil(cjk * TOKENS_PER_CJK_CHAR + other / CHARS_PER_LATIN_TOKEN);
  }

  /** 单条消息的预算占用（含固定开销） */
  static estimateMessageTokens(msg: PromptMessage): number {
    return PromptBuilder.estimateTokens(msg.content) + TOKENS_PER_MESSAGE_OVERHEAD;
  }

  static estimateMessagesTokens(messages: PromptMessage[]): number {
    let total: number = 0;
    for (let i = 0; i < messages.length; i++) {
      total += PromptBuilder.estimateMessageTokens(messages[i]);
    }
    return total;
  }

  /** 最大的、token 估算不超过 maxTokens 的**前缀**长度（不切断代理对） */
  static truncateToTokens(text: string, maxTokens: number): string {
    if (maxTokens <= 0 || text.length === 0) {
      return '';
    }
    if (PromptBuilder.estimateTokens(text) <= maxTokens) {
      return text;
    }
    let lo: number = 0;
    let hi: number = text.length;
    // 前缀 token 数随长度单调不减，二分找最大可行前缀
    while (lo < hi) {
      const mid: number = Math.ceil((lo + hi) / 2);
      if (PromptBuilder.estimateTokens(text.substring(0, mid)) <= maxTokens) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return PromptBuilder.safePrefix(text, lo);
  }

  /** 取前 len 个码元，若末尾切在高位代理上则退一位，避免半个 emoji */
  static safePrefix(text: string, len: number): string {
    let n: number = len < 0 ? 0 : (len > text.length ? text.length : len);
    if (n > 0 && n < text.length) {
      const code: number = text.charCodeAt(n - 1);
      if (code >= 0xd800 && code <= 0xdbff) {
        n--;
      }
    }
    return text.substring(0, n);
  }

  // ── 组装 ──

  /**
   * 组装最终消息列表。截断优先级（硬性）：
   *   ① 历史：从最旧的一条开始删，直到预算够（minHistoryKeep 保护最新的 N 条）
   *   ② 书正文：仍超预算才缩（保留头部 + 截断提示语）；额度为 0 时按 allowDropContent 决定是否整块丢弃
   *   ③ 用户当前问题：永不截断。真装不下时 overBudget = true，由调用方决定（换模型/降 maxOutputTokens）
   */
  static assemble(req: PromptBuildRequest): PromptBuildResult {
    const result = new PromptBuildResult();
    const budget: PromptBudget = req.budget;
    const maxTokens: number = budget.maxPromptTokens;
    const limited: boolean = maxTokens > 0;
    result.budgetTokens = maxTokens;
    result.systemPrompt = req.systemPrompt;

    // ① 用哨兵占位渲染，把「正文」从固定部分里剥出来
    const rendered: string = PromptBuilder.replacePlaceholders(
      req.template, req.vars.withContent(CONTENT_SLOT));
    const hasSlot: boolean = rendered.indexOf(CONTENT_SLOT) >= 0;
    const fixedText: string = rendered.split(CONTENT_SLOT).join('');
    if (!hasSlot && req.vars.content.length > 0) {
      result.notes.push('模板里没有 {{content}} 占位符，书正文未注入');
    }

    // ② 历史分层：system 永不删，其余可删
    const systemHistory: PromptMessage[] = [];
    const droppable: PromptMessage[] = [];
    if (budget.includeHistory) {
      for (let i = 0; i < req.history.length; i++) {
        if (req.history[i].isSystem()) {
          systemHistory.push(req.history[i]);
        } else {
          droppable.push(req.history[i]);
        }
      }
    } else {
      result.droppedHistoryCount = req.history.length;
      if (req.history.length > 0) {
        result.notes.push('按配置不带历史，已丢弃 ' + req.history.length + ' 条');
      }
    }

    // ③ 模板里没有 {{question}} 时，把问题补成单独一条 user 消息
    const questionText: string = req.vars.question;
    const templateHasQuestion: boolean = PromptBuilder.hasPlaceholder(
      req.template, PLACEHOLDER_QUESTION);
    const appendQuestion: boolean = budget.appendQuestionIfMissing &&
      !templateHasQuestion && questionText.length > 0;

    // ④ 组装闭包（同一套规则算出「给定正文 + 已删前缀」时的完整消息与 token 数）
    let keepFrom: number = 0;
    let finalContent: string = req.vars.content;

    const compose = (content: string, from: number): PromptMessage[] => {
      const out: PromptMessage[] = [];
      if (req.systemPrompt.length > 0) {
        out.push(PromptMessage.system(req.systemPrompt));
      }
      for (let i = 0; i < systemHistory.length; i++) {
        out.push(systemHistory[i]);
      }
      for (let i = from; i < droppable.length; i++) {
        out.push(droppable[i]);
      }
      out.push(PromptMessage.user(
        PromptBuilder.replacePlaceholders(req.template, req.vars.withContent(content))));
      if (appendQuestion) {
        out.push(PromptMessage.user(questionText));
      }
      return out;
    };

    const measure = (content: string, from: number): number => {
      return PromptBuilder.estimateMessagesTokens(compose(content, from));
    };

    // ⑤ 阶段一：从最旧的历史开始删（正文保持原样）
    const protectedCount: number = budget.minHistoryKeep > 0 ? budget.minHistoryKeep : 0;
    if (limited) {
      while (measure(finalContent, keepFrom) > maxTokens &&
        (droppable.length - keepFrom) > protectedCount) {
        keepFrom++;
        result.droppedHistoryCount++;
      }
    }

    if (result.droppedHistoryCount > 0) {
      result.notes.push('已丢弃最旧的 ' + result.droppedHistoryCount + ' 条历史以腾出预算');
    }

    // ⑥ 阶段二：仍超预算 → 缩书正文
    if (limited && hasSlot && req.vars.content.length > 0 && measure(finalContent, keepFrom) > maxTokens) {
      const zeroContentTokens: number = measure('', keepFrom);
      if (zeroContentTokens >= maxTokens) {
        // 连正文都不要也装不下 —— 正文全丢（或按配置保留）仍超，交给 overBudget
        result.contentTruncated = true;
        if (budget.allowDropContent) {
          finalContent = '';
          result.contentDropped = true;
          result.notes.push('正文已整块丢弃：仅问题/历史就占满预算');
        } else {
          finalContent = req.vars.content;
          result.notes.push('预算不足但配置禁止丢弃正文，保留全文');
        }
      } else {
        finalContent = PromptBuilder.fitContent(req.vars.content, maxTokens,
          (candidate: string): number => measure(candidate, keepFrom));
        result.contentTruncated = true;
        if (finalContent.length === 0) {
          result.contentDropped = true;
          result.notes.push('正文已整块丢弃：预算连截断提示语都放不下');
        } else {
          result.notes.push('正文已截断，仅保留开头 ' + finalContent.length + ' 字');
        }
      }
    }

    // ⑦ 落最终结果 + 真实重算
    const messages: PromptMessage[] = compose(finalContent, keepFrom);
    result.messages = messages;
    result.userContent = messages.length > 0 ? messages[messages.length - 1].content : '';
    result.estimatedTokens = PromptBuilder.estimateMessagesTokens(messages);
    if (limited && result.estimatedTokens > maxTokens) {
      result.overBudget = true;
      result.notes.push('问题/模板本身已超预算（' + result.estimatedTokens +
        ' > ' + maxTokens + '），问题未被截断');
    }
    result.complete = !result.contentTruncated && !result.contentDropped &&
      result.droppedHistoryCount === 0 && !result.overBudget;
    return result;
  }

  /**
   * 在 token 预算内尽量多地保留正文头部（必要时附截断提示语）。
   * fitOf(candidate) 返回该候选正文在完整提示词里的 token 占用（单调不减），
   * 因此可以对字符长度做二分，得到「能放下的最长头部」。
   */
  static fitContent(content: string, maxTokens: number,
    fitOf: (candidate: string) => number): string {
    const withMarker = (len: number): string => {
      const head: string = PromptBuilder.safePrefix(content, len);
      return head.length > 0 ? head + TRUNCATION_MARKER : '';
    };

    // 先试「头部 + 提示语」
    let best: number = PromptBuilder.maxFittingPrefix(content.length,
      (len: number): boolean => fitOf(withMarker(len)) <= maxTokens);
    if (best > 0) {
      return withMarker(best);
    }
    // 提示语都放不下 → 只放头部
    best = PromptBuilder.maxFittingPrefix(content.length,
      (len: number): boolean => fitOf(PromptBuilder.safePrefix(content, len)) <= maxTokens);
    return best > 0 ? PromptBuilder.safePrefix(content, best) : '';
  }

  /** 二分：最大的满足 ok(n) 的 n（ok 单调，ok(0) 为真也照样能算） */
  static maxFittingPrefix(maxLen: number, ok: (len: number) => boolean): number {
    let lo: number = 0;
    let hi: number = maxLen > 0 ? maxLen : 0;
    while (lo < hi) {
      const mid: number = Math.ceil((lo + hi) / 2);
      if (ok(mid)) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /**
   * 纯聊天场景的便捷入口：system + 历史 + 当前问题。
   * 等价于用模板 '{{question}}' 走一遍 assemble（问题因此永不截断）。
   */
  static assembleChat(history: PromptMessage[], question: string, systemPrompt: string,
    budget: PromptBudget): PromptBuildResult {
    const req = new PromptBuildRequest();
    req.template = '{{' + PLACEHOLDER_QUESTION + '}}';
    req.vars = new PromptVars().withQuestion(question);
    req.history = history;
    req.systemPrompt = systemPrompt;
    req.budget = budget;
    return PromptBuilder.assemble(req);
  }
}
