/**
 * 会话管理（内存 + 可选持久化注入）
 *
 * 迁移自 legado:
 *   app/src/main/java/io/legado/app/data/entities/AiChatConversation.kt（会话元数据）
 *   app/src/main/java/io/legado/app/data/entities/AiChatMessage.kt（消息与 role/createdAt）
 *   app/src/main/java/io/legado/app/data/repository/AiChatRepository.kt（增删查 + 分支）
 *   app/src/main/java/io/legado/app/ui/config/ai/AiConfigViewModel.kt（上下文窗口维护）
 *
 * 与上游的差异：
 *   · 上游把消息正文塞进 partsJson（多模态分段），本层只存纯文本 text —— 不做图片/工具调用，
 *     需要时再扩 parts。branchIndex / parentMessageId / isSelected（回答分支树）本层不实现：
 *     消息只追加不回改，重新生成走"删掉最后一条 assistant 再发"。
 *   · 上游靠 Room + Flow 直接观察数据库；本层是内存数组 + 可选 ChatSessionStore 注入，
 *     这样单测能跑真逻辑（注入内存 store），ArkTS 侧接 relationalStore 时再实现这个接口。
 *   · 上游没有显式滑窗（靠 contextWindow 在请求前裁剪）；本层把滑窗做成显式 trim()，
 *     规则固定：**system 消息永不删**，其余从最旧开始丢，且至少保留最近 minKeepRecent 条。
 *   · thinkingDuration（思考耗时）保留字段位，本层记为 0（没有增量流式，见 AiProvider 说明）。
 */

import { ChatRole, PromptBuilder, PromptMessage } from './PromptBuilder';

// ───────────────────────── 消息 ─────────────────────────

/** 一条落库/在内存里的消息 */
export class SessionMessage {
  /** 会话内唯一 id（`<conversationId>#<seq>`，便于日志定位） */
  id: string = '';
  role: ChatRole = ChatRole.USER;
  content: string = '';
  createdAt: number = 0;
  /** 建的时候算好，避免每次 trim 重算整列 */
  tokens: number = 0;

  isSystem(): boolean {
    return this.role === ChatRole.SYSTEM;
  }

  isUser(): boolean {
    return this.role === ChatRole.USER;
  }

  toPrompt(): PromptMessage {
    return new PromptMessage(this.role, this.content);
  }

  copy(): SessionMessage {
    const out = new SessionMessage();
    out.id = this.id;
    out.role = this.role;
    out.content = this.content;
    out.createdAt = this.createdAt;
    out.tokens = this.tokens;
    return out;
  }

  /** 由待发送消息转成会话消息（tokens 按 PromptBuilder 的估算口径算好） */
  static fromPrompt(id: string, prompt: PromptMessage, createdAt: number): SessionMessage {
    const out = new SessionMessage();
    out.id = id;
    out.role = prompt.role;
    out.content = prompt.content;
    out.createdAt = createdAt;
    out.tokens = PromptBuilder.estimateMessageTokens(prompt);
    return out;
  }
}

// ───────────────────────── 持久化注入点 ─────────────────────────

/**
 * 会话持久化接口。不实现也能用（纯内存）；
 * 接 relationalStore 时实现这三个方法即可，其余逻辑不感知存储。
 */
export interface ChatSessionStore {
  loadMessages(conversationId: string): Promise<SessionMessage[]>;
  saveMessages(conversationId: string, messages: SessionMessage[]): Promise<void>;
  clearMessages(conversationId: string): Promise<void>;
}

/** 内存假 store（单测用，也可当作"不落盘"运行时实现） */
export class InMemoryChatStore implements ChatSessionStore {
  /** 最近一次写入的消息，便于断言 */
  saved: SessionMessage[] = [];
  saveCount: number = 0;
  loadCount: number = 0;
  clearCount: number = 0;

  async loadMessages(conversationId: string): Promise<SessionMessage[]> {
    this.loadCount++;
    const out: SessionMessage[] = [];
    for (let i = 0; i < this.saved.length; i++) {
      out.push(this.saved[i].copy());
    }
    return out;
  }

  async saveMessages(conversationId: string, messages: SessionMessage[]): Promise<void> {
    this.saveCount++;
    const out: SessionMessage[] = [];
    for (let i = 0; i < messages.length; i++) {
      out.push(messages[i].copy());
    }
    this.saved = out;
  }

  async clearMessages(conversationId: string): Promise<void> {
    this.clearCount++;
    this.saved = [];
  }
}

// ───────────────────────── 选项与统计 ─────────────────────────

/** 会话配置 */
export class ChatSessionOptions {
  /** 会话 id（对齐 AiChatConversation.id） */
  conversationId: string = '';
  /** 系统提示词；空串表示没有 system 消息 */
  systemPrompt: string = '';
  /** 上下文窗口 token 上限；<=0 不限制 */
  maxContextTokens: number = 8000;
  /** 最多保留多少条**非 system** 消息；<=0 不限制 */
  maxMessages: number = 40;
  /** 滑窗时至少保留最近几条非 system 消息（保护最近对话不被打断） */
  minKeepRecent: number = 2;
  /** 追加后自动 trim */
  autoTrim: boolean = true;
  /** 有 store 时是否每次变更都落盘 */
  autoPersist: boolean = true;

  copy(): ChatSessionOptions {
    const out = new ChatSessionOptions();
    out.conversationId = this.conversationId;
    out.systemPrompt = this.systemPrompt;
    out.maxContextTokens = this.maxContextTokens;
    out.maxMessages = this.maxMessages;
    out.minKeepRecent = this.minKeepRecent;
    out.autoTrim = this.autoTrim;
    out.autoPersist = this.autoPersist;
    return out;
  }

  /**
   * 按模型窗口算 prompt 预算：contextWindow - 输出预留。
   * 参数非法（0 窗口）时保留原值不动，返回 false 表示没改成。
   */
  applyModelWindow(contextWindow: number, maxOutputTokens: number): boolean {
    if (contextWindow <= 0) {
      return false;
    }
    const reserve: number = maxOutputTokens > 0 ? maxOutputTokens : 0;
    const room: number = contextWindow - reserve;
    if (room <= 0) {
      // 输出预留比窗口还大 —— 给一半窗口，避免把上下文压成 0
      this.maxContextTokens = Math.floor(contextWindow / 2);
      return true;
    }
    this.maxContextTokens = room;
    return true;
  }
}

/** trim 结果 */
export class TrimOutcome {
  /** 本次丢掉的条数 */
  dropped: number = 0;
  /** trim 之后的 token 估算 */
  tokens: number = 0;
  /** trim 之后仍然超预算（minKeepRecent / system 撑住了） */
  overBudget: boolean = false;
}

/** 会话统计（给 UI 显示「上下文已用 x/y」） */
export class ChatSessionStats {
  conversationId: string = '';
  /** 总条数（含 system） */
  messageCount: number = 0;
  /** 非 system 条数 */
  nonSystemCount: number = 0;
  systemCount: number = 0;
  /** 上下文 token 估算 */
  estimatedTokens: number = 0;
  /** 预算上限（<=0 表示不限） */
  maxContextTokens: number = 0;
  /** 累计被滑窗丢掉的条数 */
  droppedCount: number = 0;
  /** 是否还有落盘能力 */
  persistent: boolean = false;

  /** 使用率 0~1（不限时返回 0） */
  usageRatio(): number {
    if (this.maxContextTokens <= 0) {
      return 0;
    }
    const ratio: number = this.estimatedTokens / this.maxContextTokens;
    return ratio > 1 ? 1 : ratio;
  }
}

// ───────────────────────── 会话 ─────────────────────────

/**
 * 会话：消息列表 + 上下文窗口维护（滑窗删旧消息，system 永不删）。
 *
 * 用法：
 *   const session = new ChatSession(options, store);   // store 可省，省了就纯内存
 *   await session.load();
 *   await session.appendUser('这本书讲了什么？');
 *   const history = session.historyForPrompt(true); // 排除刚追加的这条问题
 *   ...
 *   await session.appendAssistant(answer);
 */
export class ChatSession {
  private options: ChatSessionOptions;
  private storeRef: ChatSessionStore | null;
  private items: SessionMessage[] = [];
  private seq: number = 0;
  private dropped: number = 0;
  private persistCount: number = 0;
  private loadedFlag: boolean = false;

  constructor(options?: ChatSessionOptions, store?: ChatSessionStore) {
    this.options = options !== undefined && options !== null ? options.copy() : new ChatSessionOptions();
    this.storeRef = store !== undefined && store !== null ? store : null;
    if (this.options.systemPrompt.length > 0) {
      this.insertSystem(this.options.systemPrompt);
    }
  }

  // ── 读取 ──

  getOptions(): ChatSessionOptions {
    return this.options.copy();
  }

  /** 消息快照（副本，外部改不到内部状态） */
  getMessages(): SessionMessage[] {
    const out: SessionMessage[] = [];
    for (let i = 0; i < this.items.length; i++) {
      out.push(this.items[i].copy());
    }
    return out;
  }

  count(): number {
    return this.items.length;
  }

  nonSystemCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.items.length; i++) {
      if (!this.items[i].isSystem()) {
        n++;
      }
    }
    return n;
  }

  getStore(): ChatSessionStore | null {
    return this.storeRef;
  }

  isLoaded(): boolean {
    return this.loadedFlag;
  }

  systemText(): string {
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].isSystem()) {
        return this.items[i].content;
      }
    }
    return '';
  }

  /** 转成待发送消息（system 在前，其余按时间顺序） */
  toPromptMessages(): PromptMessage[] {
    const out: PromptMessage[] = [];
    for (let i = 0; i < this.items.length; i++) {
      out.push(this.items[i].toPrompt());
    }
    return out;
  }

  /**
   * 给下一次请求用的历史。trailingUserIsCurrent=true 时排除最后一条（当前提问），
   * 因为当前提问会被 PromptBuilder 单独放进模板/追加消息里，重复发会浪费预算。
   */
  historyForPrompt(trailingUserIsCurrent: boolean): PromptMessage[] {
    const all: PromptMessage[] = this.toPromptMessages();
    if (!trailingUserIsCurrent || all.length === 0) {
      return all;
    }
    const last: PromptMessage = all[all.length - 1];
    if (last.role !== ChatRole.USER) {
      return all;
    }
    const out: PromptMessage[] = [];
    for (let i = 0; i < all.length - 1; i++) {
      out.push(all[i]);
    }
    return out;
  }

  contextTokens(): number {
    return PromptBuilder.estimateMessagesTokens(this.toPromptMessages());
  }

  lastMessage(role: ChatRole): SessionMessage | null {
    for (let i = this.items.length - 1; i >= 0; i--) {
      if (this.items[i].role === role) {
        return this.items[i].copy();
      }
    }
    return null;
  }

  lastMessageText(role: ChatRole): string {
    const found: SessionMessage | null = this.lastMessage(role);
    return found !== null ? found.content : '';
  }

  stats(): ChatSessionStats {
    const out = new ChatSessionStats();
    out.conversationId = this.options.conversationId;
    out.messageCount = this.items.length;
    out.nonSystemCount = this.nonSystemCount();
    out.systemCount = this.items.length - out.nonSystemCount;
    out.estimatedTokens = this.contextTokens();
    out.maxContextTokens = this.options.maxContextTokens;
    out.droppedCount = this.dropped;
    out.persistent = this.storeRef !== null;
    return out;
  }

  // ── 写入 ──

  /** 建一条消息（id / tokens 由内部生成） */
  private make(role: ChatRole, content: string, createdAt: number): SessionMessage {
    this.seq++;
    const id: string = (this.options.conversationId.length > 0
      ? this.options.conversationId : 'session') + '#' + this.seq;
    return SessionMessage.fromPrompt(id, new PromptMessage(role, content), createdAt);
  }

  private insertSystem(content: string): void {
    // system 永远在第一位；已存在则替换内容（新建消息以刷新 tokens）
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].isSystem()) {
        const updated: SessionMessage = this.make(ChatRole.SYSTEM, content, this.items[i].createdAt);
        updated.id = this.items[i].id;
        this.items[i] = updated;
        return;
      }
    }
    const created: SessionMessage = this.make(ChatRole.SYSTEM, content, Date.now());
    this.items.unshift(created);
  }

  /** 设置/替换 system 提示词；传空串则移除 system 消息 */
  setSystemPrompt(content: string): void {
    if (content.length === 0) {
      const kept: SessionMessage[] = [];
      for (let i = 0; i < this.items.length; i++) {
        if (!this.items[i].isSystem()) {
          kept.push(this.items[i]);
        }
      }
      this.items = kept;
      this.options.systemPrompt = '';
      return;
    }
    this.options.systemPrompt = content;
    this.insertSystem(content);
  }

  /** 追加一条消息（默认会 trim + 落盘） */
  async appendMessage(role: ChatRole, content: string, createdAt?: number): Promise<SessionMessage> {
    const ts: number = createdAt !== undefined && createdAt !== null ? createdAt : Date.now();
    const created: SessionMessage = this.make(role, content, ts);
    if (role === ChatRole.SYSTEM) {
      this.insertSystem(content);
      await this.persist();
      return this.getMessages()[0];
    }
    this.items.push(created);
    if (this.options.autoTrim) {
      this.trim();
    }
    await this.persist();
    return created.copy();
  }

  async appendUser(content: string, createdAt?: number): Promise<SessionMessage> {
    return await this.appendMessage(ChatRole.USER, content, createdAt);
  }

  async appendAssistant(content: string, createdAt?: number): Promise<SessionMessage> {
    return await this.appendMessage(ChatRole.ASSISTANT, content, createdAt);
  }

  /**
   * 滑窗维护上下文：system 永不删；其余从最旧开始丢，
   * 直到条数与 token 都回到窗口内，或只剩 minKeepRecent 条。
   */
  trim(): TrimOutcome {
    const out = new TrimOutcome();
    while (this.overWindow()) {
      if (this.nonSystemCount() <= this.protectedCount()) {
        break;
      }
      const removed: boolean = this.dropOldestNonSystem();
      if (!removed) {
        break;
      }
      out.dropped++;
      this.dropped++;
    }
    out.tokens = this.contextTokens();
    out.overBudget = this.overWindow();
    return out;
  }

  private protectedCount(): number {
    const configured: number = this.options.minKeepRecent;
    return configured > 0 ? configured : 0;
  }

  private overWindow(): boolean {
    if (this.options.maxMessages > 0 && this.nonSystemCount() > this.options.maxMessages) {
      return true;
    }
    if (this.options.maxContextTokens > 0 && this.contextTokens() > this.options.maxContextTokens) {
      return true;
    }
    return false;
  }

  private dropOldestNonSystem(): boolean {
    for (let i = 0; i < this.items.length; i++) {
      if (!this.items[i].isSystem()) {
        this.items.splice(i, 1);
        return true;
      }
    }
    return false;
  }

  // ── 持久化 ──

  /** 从注入的 store 载入（覆盖内存态）；无 store 时返回 0 且不改状态 */
  async load(): Promise<number> {
    const target: ChatSessionStore | null = this.storeRef;
    if (target === null) {
      this.loadedFlag = true;
      return 0;
    }
    const loaded: SessionMessage[] = await target.loadMessages(this.options.conversationId);
    const kept: SessionMessage[] = [];
    let maxSeq: number = 0;
    for (let i = 0; i < loaded.length; i++) {
      kept.push(loaded[i].copy());
      const seq: number = ChatSession.seqOf(loaded[i].id);
      if (seq > maxSeq) {
        maxSeq = seq;
      }
    }
    this.items = kept;
    this.seq = maxSeq;
    this.loadedFlag = true;
    // 落库的消息可能来自更宽松的窗口配置，载入后按当前配置收一次
    this.trim();
    return kept.length;
  }

  /** 从 id 里恢复自增号（`conv#12` → 12）；解析不出来返回 0 */
  static seqOf(id: string): number {
    const at: number = id.lastIndexOf('#');
    if (at < 0 || at === id.length - 1) {
      return 0;
    }
    const tail: string = id.substring(at + 1);
    const n: number = Number.parseInt(tail, 10);
    return Number.isNaN(n) ? 0 : n;
  }

  private async persist(): Promise<void> {
    const target: ChatSessionStore | null = this.storeRef;
    if (target === null || !this.options.autoPersist) {
      return;
    }
    this.persistCount++;
    await target.saveMessages(this.options.conversationId, this.getMessages());
  }

  /** 清空（含 store） */
  async clear(): Promise<void> {
    this.items = [];
    this.dropped = 0;
    this.seq = 0;
    const target: ChatSessionStore | null = this.storeRef;
    if (target !== null) {
      await target.clearMessages(this.options.conversationId);
    }
    // 清空后把 system 提示词放回去（用户没让它丢）
    if (this.options.systemPrompt.length > 0) {
      this.insertSystem(this.options.systemPrompt);
    }
  }

  /** 落盘次数（诊断/测试用） */
  persistCountValue(): number {
    return this.persistCount;
  }
}
