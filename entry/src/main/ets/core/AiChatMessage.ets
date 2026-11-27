/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/AiChatMessage.kt（643 B）
 * 差异：
 *   · Room @Entity(tableName = "ai_chat_messages") → relationalStore 表 ai_chat_messages，
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_AI_CHAT_MESSAGE：**9 个列逐列对应**。
 *   · partsJson 在上游是「多模态分段」数组（文本/图片/工具调用混排）。本层只落纯文本，
 *     仍按 JSON 数组存：`[{"type":"text","text":"..."}]`（数组存 JSON 字符串列是项目硬约定），
 *     这样将来真要加图片分段，不用改列、不用迁移历史数据。
 *     解析是宽松的：整段纯文本字符串、`{"text":"..."}` 单对象、数组三种都认（见 textContent）。
 *   · `parentMessageId: String?` → string，'' 等价于 null（= 这条是分支的根）。
 *   · isSelected 是 Room Boolean（0/1）→ boolean；branchIndex / thinkingDuration 是 Int。
 *     branchIndex / isSelected / parentMessageId（回答分支树）在 ai/ChatSession 里**没有实现**
 *     （消息只追加不回改，重新生成走「删掉最后一条 assistant 再发」），这里照样把列读出来，
 *     既不丢上游数据，也让将来接分支时前端有字段可用。
 *   · thinkingDuration 同理：本层没有增量流式（见 ai/AiProvider 文件头），写库时记 0。
 *   · Kotlin Parcelable → aiChatMessageToJson() / aiChatMessageFromJson()。
 *   · **不 import 其它 core 实体**（防循环依赖），只 import ai/ 层。
 *
 * 与 ai/ 层的对应关系（toSessionMessage 逐字段映射）：
 *   id             → SessionMessage.id
 *   role           → SessionMessage.role（字符串 → ChatRole，chatRoleFrom 宽松解析）
 *   partsJson.text → SessionMessage.content（多段文本按顺序拼接）
 *   createdAt      → SessionMessage.createdAt
 *   （无对应列）    → SessionMessage.tokens（由 PromptBuilder.estimateMessageTokens 现算）
 *   conversationId → 落盘键：ChatSessionStore.loadMessages(conversationId) 的分组依据
 *   branchIndex / isSelected / parentMessageId / thinkingDuration → ai/ 层不消费（见上）
 */
import { ChatRole, chatRoleFrom, PromptBuilder, PromptMessage } from '../ai/PromptBuilder';
import { SessionMessage } from '../ai/ChatSession';

/** 表名。与 legado Room @Entity(tableName = "ai_chat_messages") 一致 */
export const AI_CHAT_MESSAGE_TABLE: string = 'ai_chat_messages';

/** 分段类型（partsJson 里 type 字段的取值；本层只产生 TEXT） */
export const AI_PART_TYPE_TEXT: string = 'text';

/** 一条消息分段（partsJson 数组的元素形状） */
export interface AiMessagePart {
  /** 分段类型，见 AI_PART_TYPE_* */
  type: string;
  /** 文本内容（type = text 时有意义） */
  text: string;
}

/** 空的分段数组 JSON（上游 partsJson 非空列，所以空消息写 '[]' 而不是 ''） */
export const AI_EMPTY_PARTS_JSON: string = '[]';

/** 一条 AI 对话消息（落库版；在内存里用 ai/ChatSession 的 SessionMessage） */
export class AiChatMessage {
  /** **主键**：消息 id（ai/ChatSession 生成的形如 `<conversationId>#<seq>`） */
  id: string = '';

  /** 所属会话（对应 AiChatConversation.id） */
  conversationId: string = '';

  /** 角色列，取值 'system' / 'user' / 'assistant'（见 ChatRole） */
  role: string = 'user';

  /** 消息正文分段，JSON 数组串：`[{"type":"text","text":"..."}]` */
  partsJson: string = AI_EMPTY_PARTS_JSON;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 回答分支序号（同一 parentMessageId 下第几个候选；本层不实现分支树） */
  branchIndex: number = 0;

  /** 该分支是否被选中展示（本层恒 true） */
  isSelected: boolean = true;

  /** 父消息 id；'' = 分支根（上游 null） */
  parentMessageId: string = '';

  /** 思考耗时（毫秒）；本层没有增量流式，恒 0 */
  thinkingDuration: number = 0;

  // ─────────────────── 派生访问 ───────────────────

  /** 角色枚举（宽松解析，认不出的按 user —— 与 chatRoleFrom 一致） */
  toChatRole(): ChatRole {
    return chatRoleFrom(this.role);
  }

  /** 消息正文：把 partsJson 里的文本分段按顺序拼起来；脏数据 → ''（不抛） */
  textContent(): string {
    const raw: string = this.partsJson;
    if (raw === null || raw === undefined || raw.trim().length === 0) {
      return '';
    }
    let parsed: ESObject;
    try {
      parsed = JSON.parse(raw) as ESObject;
    } catch (e) {
      // 历史上可能存过裸文本（不是合法 JSON）→ 原样当正文，别把消息弄丢
      return raw;
    }
    if (typeof parsed === 'string') {
      return parsed as string;
    }
    if (Array.isArray(parsed)) {
      const arr: ESObject[] = parsed as ESObject[];
      const texts: string[] = [];
      for (let i = 0; i < arr.length; i++) {
        const item = arr[i] as Record<string, ESObject>;
        if (item === null || item === undefined) {
          continue;
        }
        const type: ESObject = item['type'];
        const kind: string = typeof type === 'string' ? (type as string) : AI_PART_TYPE_TEXT;
        if (kind !== AI_PART_TYPE_TEXT) {
          continue;
        }
        const text: ESObject = item['text'];
        if (typeof text === 'string') {
          texts.push(text as string);
        }
      }
      return texts.join('');
    }
    if (parsed !== null && parsed !== undefined) {
      const single = parsed as Record<string, ESObject>;
      const text: ESObject = single['text'];
      if (typeof text === 'string') {
        return text as string;
      }
    }
    return '';
  }

  /** 写回正文（统一成单段 text；空串写 '[]'，保持列非空） */
  setTextContent(text: string): void {
    if (text.length === 0) {
      this.partsJson = AI_EMPTY_PARTS_JSON;
      return;
    }
    this.partsJson = '[{"type":' + JSON.stringify(AI_PART_TYPE_TEXT) +
      ',"text":' + JSON.stringify(text) + '}]';
  }

  /** 分段列表（UI 要渲染多模态时用；本层通常只有一段 text） */
  parts(): AiMessagePart[] {
    const out: AiMessagePart[] = [];
    const raw: string = this.partsJson;
    if (raw === null || raw === undefined || raw.trim().length === 0) {
      return out;
    }
    let parsed: ESObject;
    try {
      parsed = JSON.parse(raw) as ESObject;
    } catch (e) {
      const fallback: AiMessagePart = { type: AI_PART_TYPE_TEXT, text: raw };
      out.push(fallback);
      return out;
    }
    if (!Array.isArray(parsed)) {
      const text: string = this.textContent();
      if (text.length > 0) {
        const one: AiMessagePart = { type: AI_PART_TYPE_TEXT, text };
        out.push(one);
      }
      return out;
    }
    const arr: ESObject[] = parsed as ESObject[];
    for (let i = 0; i < arr.length; i++) {
      const item = arr[i] as Record<string, ESObject>;
      if (item === null || item === undefined) {
        continue;
      }
      const type: ESObject = item['type'];
      const text: ESObject = item['text'];
      const part: AiMessagePart = {
        type: typeof type === 'string' ? (type as string) : AI_PART_TYPE_TEXT,
        text: typeof text === 'string' ? (text as string) : ''
      };
      out.push(part);
    }
    return out;
  }

  /** 是否系统消息 */
  isSystem(): boolean {
    return this.toChatRole() === ChatRole.SYSTEM;
  }

  /** 是否用户消息 */
  isUser(): boolean {
    return this.toChatRole() === ChatRole.USER;
  }

  /** 是否助手消息 */
  isAssistant(): boolean {
    return this.toChatRole() === ChatRole.ASSISTANT;
  }

  /** 是否是某个分支的子消息 */
  isBranchChild(): boolean {
    return this.parentMessageId.length > 0;
  }

  /** 是否有正文（空消息不该展示） */
  hasText(): boolean {
    return this.textContent().trim().length > 0;
  }

  /** 落库前校验：'' = 可用 */
  validate(): string {
    if (this.id.trim().length === 0) {
      return 'id 未配置';
    }
    if (this.conversationId.trim().length === 0) {
      return 'conversationId 未配置';
    }
    if (this.role.trim().length === 0) {
      return 'role 未配置';
    }
    if (this.partsJson.trim().length === 0) {
      return 'partsJson 为空（空消息也要写 []）';
    }
    return '';
  }

  /** 拷贝 */
  clone(): AiChatMessage {
    const out = new AiChatMessage();
    out.id = this.id;
    out.conversationId = this.conversationId;
    out.role = this.role;
    out.partsJson = this.partsJson;
    out.createdAt = this.createdAt;
    out.branchIndex = this.branchIndex;
    out.isSelected = this.isSelected;
    out.parentMessageId = this.parentMessageId;
    out.thinkingDuration = this.thinkingDuration;
    return out;
  }

  // ─────────────────── ↔ ai/ 层 ───────────────────

  /** 转成待发送消息（PromptBuilder / ChatRequest.messages 直接能用） */
  toPromptMessage(): PromptMessage {
    return new PromptMessage(this.toChatRole(), this.textContent());
  }

  /**
   * 转成 ai/ChatSession 的会话消息（**含 token 估算**，口径与 ChatSession 内部一致）。
   * 供 ChatSessionStore.loadMessages() 的实现使用：查库 → 逐条转 SessionMessage。
   */
  toSessionMessage(): SessionMessage {
    const role: ChatRole = this.toChatRole();
    const content: string = this.textContent();
    return SessionMessage.fromPrompt(this.id, new PromptMessage(role, content), this.createdAt);
  }

  /** 反方向：把内存里的会话消息存成落库实体（ChatSessionStore.saveMessages 的实现用） */
  static fromSessionMessage(conversationId: string, message: SessionMessage): AiChatMessage {
    const out = new AiChatMessage();
    out.id = message.id;
    out.conversationId = conversationId;
    out.role = message.role;
    out.setTextContent(message.content);
    out.createdAt = message.createdAt;
    out.branchIndex = 0;
    out.isSelected = true;
    out.parentMessageId = '';
    out.thinkingDuration = 0;
    return out;
  }

  /** 便捷构造：一条纯文本消息 */
  static createText(id: string, conversationId: string, role: ChatRole, text: string,
    createdAt: number): AiChatMessage {
    const out = new AiChatMessage();
    out.id = id;
    out.conversationId = conversationId;
    out.role = role;
    out.setTextContent(text);
    out.createdAt = createdAt;
    return out;
  }

  /** 由一条 ai/ChatSession 消息推一个落库 id（`<conversationId>#<seq>`；没有 seq 时用时间戳） */
  static fallbackId(conversationId: string, message: SessionMessage): string {
    if (message.id.length > 0) {
      return message.id;
    }
    const prefix: string = conversationId.length > 0 ? conversationId : 'session';
    return prefix + '#' + (message.createdAt > 0 ? message.createdAt : Date.now()).toString();
  }

  /** 估算这条消息占多少 prompt token（含固定开销，口径同 PromptBuilder） */
  estimatedTokens(): number {
    return PromptBuilder.estimateMessageTokens(this.toPromptMessage());
  }

  // ─────────────────── JSON ───────────────────

  aiChatMessageToJson(): string {
    return JSON.stringify(this);
  }

  static aiChatMessageFromJson(json: string): AiChatMessage | null {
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
    const out = new AiChatMessage();
    if (typeof obj.id === 'string') {
      out.id = obj.id as string;
    }
    if (typeof obj.conversationId === 'string') {
      out.conversationId = obj.conversationId as string;
    }
    if (typeof obj.role === 'string') {
      out.role = obj.role as string;
    }
    if (typeof obj.partsJson === 'string') {
      out.partsJson = obj.partsJson as string;
    }
    if (typeof obj.createdAt === 'number') {
      out.createdAt = obj.createdAt as number;
    }
    if (typeof obj.branchIndex === 'number') {
      out.branchIndex = obj.branchIndex as number;
    }
    if (typeof obj.isSelected === 'boolean') {
      out.isSelected = obj.isSelected as boolean;
    } else if (typeof obj.isSelected === 'number') {
      out.isSelected = (obj.isSelected as number) !== 0;
    }
    if (typeof obj.parentMessageId === 'string') {
      out.parentMessageId = obj.parentMessageId as string;
    }
    if (typeof obj.thinkingDuration === 'number') {
      out.thinkingDuration = obj.thinkingDuration as number;
    }
    return out;
  }
}
