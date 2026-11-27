/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/AiChatConversation.kt（423 B）
 * 差异：
 *   · Room @Entity(tableName = "ai_chat_conversations") → relationalStore 表 ai_chat_conversations，
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_AI_CHAT_CONVERSATION：**6 个列逐列对应**。
 *   · `modelProfileId: String?` → string，'' 等价于上游 null（= 用全局默认模型）。
 *   · reasoningLevel 在上游是自由字符串（默认 "auto"）；这里给出 REASONING_LEVEL_* 常量
 *     与 normalizeReasoningLevel()，但**列类型不变**，认不出的值原样保留不丢。
 *     注意：本层（ai/AiProvider 只落 OpenAI Chat 一套协议）**不发送 reasoning 参数**，
 *     这个列只做展示与透传；真要按档位开关 thinking，得在 provider 侧加字段，
 *     绝不能靠这里静默拼进请求体。
 *   · Kotlin Parcelable → aiChatConversationToJson() / aiChatConversationFromJson()。
 *   · **不 import 其它 core 实体**（防循环依赖），只 import ai/ 层。
 *
 * 与 ai/ 层的对应关系：
 *   id               → ChatSessionOptions.conversationId（ChatSession 用它拼消息 id / 落盘键）
 *   title            → 本层不消费（SessionMessage 没有标题），只给 UI 列表展示
 *   reasoningLevel   → 本层不消费（见上方差异说明）
 *   modelProfileId   → 调用方按它挑 AiModelProfile → applyTo(config) → 注入 ChatSession 之上
 *   createdAt/updatedAt → 不消费（消息自己有 createdAt；这两个列给会话列表排序用）
 *   会话的窗口配置不在表里：toChatSessionOptions() 给默认值，需要按模型窗口收紧时调
 *   applyModelWindow(options, contextWindow, maxOutputTokens)。
 */
import {
  ChatSession, ChatSessionOptions, ChatSessionStore, SessionMessage
} from '../ai/ChatSession';

/** 表名。与 legado Room @Entity(tableName = "ai_chat_conversations") 一致 */
export const AI_CHAT_CONVERSATION_TABLE: string = 'ai_chat_conversations';

/** 思考档位（上游 reasoningLevel 列的约定取值，默认 auto） */
export const AI_REASONING_LEVEL_AUTO: string = 'auto';
export const AI_REASONING_LEVEL_OFF: string = 'off';
export const AI_REASONING_LEVEL_LOW: string = 'low';
export const AI_REASONING_LEVEL_MEDIUM: string = 'medium';
export const AI_REASONING_LEVEL_HIGH: string = 'high';

/** 新建会话的默认标题（与上游 UI 的占位一致） */
export const AI_CHAT_DEFAULT_TITLE: string = '新会话';

/** 把 reasoningLevel 归一化成小写；认不出也原样返回（不丢用户数据） */
export function normalizeReasoningLevel(value: string): string {
  const lower: string = value.trim().toLowerCase();
  if (lower === AI_REASONING_LEVEL_OFF || lower === AI_REASONING_LEVEL_LOW ||
    lower === AI_REASONING_LEVEL_MEDIUM || lower === AI_REASONING_LEVEL_HIGH) {
    return lower;
  }
  if (lower === AI_REASONING_LEVEL_AUTO || lower.length === 0) {
    return AI_REASONING_LEVEL_AUTO;
  }
  return lower;
}

/** 一个 AI 会话（元数据；消息在 ai_chat_messages 表里按 conversationId 关联） */
export class AiChatConversation {
  /** **主键**：会话 id（同时是 ChatSessionOptions.conversationId） */
  id: string = '';

  /** 会话标题（用户改过就用用户的，没改过通常是首条提问的前若干字） */
  title: string = '';

  /** 思考档位，取值见 AI_REASONING_LEVEL_*（本层不发出去，见文件头） */
  reasoningLevel: string = AI_REASONING_LEVEL_AUTO;

  /** 该会话用哪个模型配置（对应 AiModelProfile.id；'' = 全局默认） */
  modelProfileId: string = '';

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 最后修改时间（毫秒；新消息进来时要更新，会话列表按它排序） */
  updatedAt: number = 0;

  // ─────────────────── 派生访问 ───────────────────

  /** 展示标题（空 → 默认占位，UI 不出现空白行） */
  displayTitle(): string {
    const t: string = this.title.trim();
    return t.length > 0 ? t : AI_CHAT_DEFAULT_TITLE;
  }

  /** 是否用全局默认模型 */
  usesDefaultModel(): boolean {
    return this.modelProfileId.trim().length === 0;
  }

  /** 归一化后的档位 */
  normalizedReasoningLevel(): string {
    return normalizeReasoningLevel(this.reasoningLevel);
  }

  /** 是否要求思考（off/auto 之外的档位都算显式要了） */
  wantsReasoning(): boolean {
    const level: string = this.normalizedReasoningLevel();
    return level !== AI_REASONING_LEVEL_OFF && level !== AI_REASONING_LEVEL_AUTO;
  }

  /** 是否比另一条会话更新（会话列表排序用） */
  isNewerThan(other: AiChatConversation): boolean {
    return this.updatedAt > other.updatedAt;
  }

  /** 有新消息进来时刷新时间戳（不改 createdAt） */
  touch(now: number): void {
    this.updatedAt = now > 0 ? now : Date.now();
    if (this.createdAt <= 0) {
      this.createdAt = this.updatedAt;
    }
  }

  /** 首条提问在没设标题时兜底：取前 maxLen 个字符，压掉换行 */
  static titleFromQuestion(question: string, maxLen: number): string {
    const flat: string = question.split('\n').join(' ').split('\r').join(' ').trim();
    if (flat.length === 0) {
      return AI_CHAT_DEFAULT_TITLE;
    }
    const limit: number = maxLen > 0 ? maxLen : 30;
    return flat.length <= limit ? flat : (flat.substring(0, limit) + '…');
  }

  /** 落库前校验：'' = 可用 */
  validate(): string {
    if (this.id.trim().length === 0) {
      return 'id 未配置';
    }
    return '';
  }

  /** 拷贝 */
  clone(): AiChatConversation {
    const out = new AiChatConversation();
    out.id = this.id;
    out.title = this.title;
    out.reasoningLevel = this.reasoningLevel;
    out.modelProfileId = this.modelProfileId;
    out.createdAt = this.createdAt;
    out.updatedAt = this.updatedAt;
    return out;
  }

  // ─────────────────── → ai/ 层 ───────────────────

  /** 转成 ChatSession 的 options（conversationId = id，其余用 ai/ 层默认值） */
  toChatSessionOptions(): ChatSessionOptions {
    const out = new ChatSessionOptions();
    out.conversationId = this.id;
    // 本表没有 systemPrompt 列：系统提示词由调用方（配置页 / 书源上下文）决定，
    // 会话表只管元数据，所以这里刻意留空而不是从 title 之类猜一个。
    out.systemPrompt = '';
    return out;
  }

  /**
   * 按模型窗口收紧 options 的预算（委托 ChatSessionOptions.applyModelWindow）。
   * 返回 false 表示窗口未知（≤0），options 未被改动。
   */
  applyModelWindow(options: ChatSessionOptions, contextWindow: number, maxOutputTokens: number): boolean {
    return options.applyModelWindow(contextWindow, maxOutputTokens);
  }

  /**
   * 直接造一个 ChatSession（options 由本实体派生；store 可省 = 纯内存）。
   * 注意：会话里没有历史消息，调用方接完 relationalStore 后应再 `await session.load()`。
   */
  toChatSession(store?: ChatSessionStore): ChatSession {
    const session = new ChatSession(this.toChatSessionOptions(), store);
    return session;
  }

  /** 把本会话下已落库的消息灌进 session（替代 load()，用于消息由调用方自己查出来的场景） */
  static async restoreSession(session: ChatSession, messages: SessionMessage[]): Promise<number> {
    for (let i = 0; i < messages.length; i++) {
      const one: SessionMessage = messages[i];
      await session.appendMessage(one.role, one.content, one.createdAt);
    }
    return messages.length;
  }

  // ─────────────────── JSON ───────────────────

  aiChatConversationToJson(): string {
    return JSON.stringify(this);
  }

  static aiChatConversationFromJson(json: string): AiChatConversation | null {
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
    const out = new AiChatConversation();
    if (typeof obj.id === 'string') {
      out.id = obj.id as string;
    }
    if (typeof obj.title === 'string') {
      out.title = obj.title as string;
    }
    if (typeof obj.reasoningLevel === 'string') {
      out.reasoningLevel = normalizeReasoningLevel(obj.reasoningLevel as string);
    }
    if (typeof obj.modelProfileId === 'string') {
      out.modelProfileId = obj.modelProfileId as string;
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
