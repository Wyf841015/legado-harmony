/**
 * AI 对话 ViewModel（我的 → 其它 → AI 对话）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/main/ai/AiChatViewModel.kt（路由 MainRouteAiChat）
 *
 * 能力边界（诚实标注）：
 *   · 会话与消息读写真实表（ai_chat_conversations / ai_chat_messages）
 *   · 发送消息走 ai/AiProvider 的 OpenAI 兼容链路（AiProviderFactory → provider.chat）
 *   · **服务商配置来自 ai_provider_profiles 表**；本工程暂未做「设置 → AI」配置界面，
 *     所以首次使用会提示「尚未配置服务商」而不是静默失败或假装回复
 *   · 模型名存 preferences（PREF_AI_CHAT_MODEL），因为上游的 model 来自 ai_model_profiles，
 *     本工程该表的 UI 也未做，先用一个可填的模型名把链路打通
 *
 * 为什么不在 VM 里拼 SSE 流式：provider.chat() 是非流式完整回复，先保证可用与可测；
 * 流式需要与 UI 增量刷新配合，属于下一步。
 */
import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { DbProvider } from '../data/db/DbProvider';
import { ChatConversationDao, ChatMessageDao, ProviderProfileDao } from '../data/dao/AiChatDao';
import { AiChatConversation } from '../core/AiChatConversation';
import { AiChatMessage } from '../core/AiChatMessage';
import { AiProviderConfig, AiProviderFactory, ChatRequest, ChatResponse } from '../ai/AiProvider';
import { ChatRole, PromptMessage } from '../ai/PromptBuilder';
import { AppPrefs } from '../utils/AppPrefs';

/** 模型名在 preferences 里的键 */
export const PREF_AI_CHAT_MODEL: string = 'aiChatModel';
/** 空会话列表文案 */
export const AI_EMPTY_TEXT: string = '还没有对话\n点右下角「+」开始一段新对话';

/** 一条消息的展示行 */
export class ChatBubble {
  id: string = '';
  /** 'user' / 'assistant' */
  role: string = '';
  text: string = '';
  /** 时间展示（HH:mm） */
  timeText: string = '';
  /** 是否是我方 */
  isMine: boolean = false;

  constructor(id: string, role: string, text: string, timeText: string, isMine: boolean) {
    this.id = id;
    this.role = role;
    this.text = text;
    this.timeText = timeText;
    this.isMine = isMine;
  }
}

/** partsJson（`[{"type":"text","text":"..."}]` 形态）→ 纯文本 */
function textOfParts(partsJson: string): string {
  if (partsJson.length === 0 || partsJson === '[]') {
    return '';
  }
  try {
    const arr: Record<string, ESObject>[] = JSON.parse(partsJson) as Record<string, ESObject>[];
    const buf: string[] = [];
    for (let i = 0; i < arr.length; i++) {
      const t: ESObject = arr[i]['text'];
      if (typeof t === 'string') {
        buf.push(t as string);
      }
    }
    return buf.join('\n');
  } catch (e) {
    // 结构不认识时原样回显，便于排查
    return partsJson;
  }
}

/** 纯文本 → partsJson */
function partsOfText(text: string): string {
  return JSON.stringify([{ type: 'text', text: text }]);
}

function hhmm(ms: number): string {
  const d: Date = new Date(ms);
  const hh: string = d.getHours() < 10 ? `0${d.getHours()}` : `${d.getHours()}`;
  const mi: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
  return `${hh}:${mi}`;
}

@Observed
export class AiChatViewModel {
  private convDao: ChatConversationDao | null = null;
  private msgDao: ChatMessageDao | null = null;
  private providerDao: ProviderProfileDao | null = null;

  /* ── 数据 ── */

  conversations: AiChatConversation[] = [];
  bubbles: ChatBubble[] = [];

  /** 当前打开的会话 id（'' = 停在会话列表） */
  activeId: string = '';
  /** 当前会话标题 */
  activeTitle: string = '';
  /** 输入框内容 */
  draft: string = '';

  /* ── 状态 ── */

  isLoading: boolean = false;
  isSending: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';

  /** 服务商是否已配置（用于 UI 提示） */
  hasProvider: boolean = false;
  /** 模型名（preferences） */
  modelName: string = '';

  isEmpty: boolean = false;
  emptyText: string = AI_EMPTY_TEXT;

  constructor(convDao: ChatConversationDao | null, msgDao: ChatMessageDao | null,
    providerDao: ProviderProfileDao | null) {
    this.convDao = convDao;
    this.msgDao = msgDao;
    this.providerDao = providerDao;
  }

  static async create(): Promise<AiChatViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new AiChatViewModel(
      new ChatConversationDao(store), new ChatMessageDao(store), new ProviderProfileDao(store));
  }

  private requireConv(): ChatConversationDao {
    if (this.convDao === null) {
      throw new Error('AI_NO_DAO: 未注入 ChatConversationDao');
    }
    return this.convDao;
  }

  private requireMsg(): ChatMessageDao {
    if (this.msgDao === null) {
      throw new Error('AI_NO_DAO: 未注入 ChatMessageDao');
    }
    return this.msgDao;
  }

  static reasonOf(raw: Object): string {
    return raw instanceof Error ? raw.message : String(raw);
  }

  /* ── 初始化 ── */

  /**
   * 重新读一次「有没有启用的服务商」。
   * 从服务商配置页返回时调用：用户可能刚启用/停用了某条配置。
   */
  async reloadProviders(): Promise<void> {
    if (this.providerDao === null) {
      return;
    }
    try {
      this.hasProvider = (await this.providerDao.count()) > 0;
    } catch (e) {
      console.warn('[AiChat] reloadProviders 失败: ' + `${e}`);
    }
  }

  async loadConversations(ctx: common.Context): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      this.conversations = await this.requireConv().all();
      if (this.providerDao !== null) {
        this.hasProvider = (await this.providerDao.count()) > 0;
      }
      this.modelName = await AppPrefs.getString(ctx, PREF_AI_CHAT_MODEL, '');
      this.loadedOnce = true;
      this.isEmpty = this.conversations.length === 0;
    } catch (raw) {
      this.loadError = AiChatViewModel.reasonOf(raw);
      this.conversations = [];
      this.isEmpty = true;
    } finally {
      this.isLoading = false;
    }
  }

  /** 保存模型名（页面提供入口） */
  async saveModelName(ctx: common.Context, model: string): Promise<void> {
    this.modelName = model.trim();
    await AppPrefs.setString(ctx, PREF_AI_CHAT_MODEL, this.modelName);
  }

  /* ── 会话操作 ── */

  /** 新建会话并进入 */
  async newConversation(): Promise<void> {
    const now: number = Date.now();
    const c: AiChatConversation = new AiChatConversation();
    c.id = `c_${now}`;
    c.title = '新对话';
    c.createdAt = now;
    c.updatedAt = now;
    try {
      await this.requireConv().insert(c);
      this.conversations = await this.requireConv().all();
      this.activeId = c.id;
      this.activeTitle = c.title;
      this.bubbles = [];
    } catch (raw) {
      this.lastMessage = `新建失败：${AiChatViewModel.reasonOf(raw)}`;
    }
  }

  /** 打开会话，加载消息 */
  async openConversation(id: string, title: string): Promise<void> {
    this.activeId = id;
    this.activeTitle = title;
    try {
      const list: AiChatMessage[] = await this.requireMsg().byConversation(id);
      const bubbles: ChatBubble[] = [];
      for (let i = 0; i < list.length; i++) {
        const m: AiChatMessage = list[i];
        const isMine: boolean = m.role === 'user';
        bubbles.push(new ChatBubble(m.id, m.role, textOfParts(m.partsJson),
          hhmm(m.createdAt), isMine));
      }
      this.bubbles = bubbles;
    } catch (raw) {
      this.lastMessage = `加载消息失败：${AiChatViewModel.reasonOf(raw)}`;
    }
  }

  /** 返回会话列表 */
  backToList(): void {
    this.activeId = '';
    this.activeTitle = '';
    this.bubbles = [];
    this.draft = '';
  }

  async deleteConversation(id: string): Promise<boolean> {
    try {
      await this.requireConv().deleteById(id);
      this.conversations = await this.requireConv().all();
      this.isEmpty = this.conversations.length === 0;
      if (this.activeId === id) {
        this.backToList();
      }
      this.lastMessage = '已删除对话';
      return true;
    } catch (raw) {
      this.lastMessage = `删除失败：${AiChatViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /* ── 发送 ── */

  /**
   * 发送一条消息。
   * 无服务商配置 / 无模型名时**不发送**，把原因写进 lastMessage（不假装有回复）。
   */
  async send(): Promise<boolean> {
    const text: string = this.draft.trim();
    if (text.length === 0) {
      this.lastMessage = '请输入内容';
      return false;
    }
    if (this.activeId.length === 0) {
      this.lastMessage = '请先新建或打开一个对话';
      return false;
    }
    if (this.isSending) {
      return false;
    }
    if (this.providerDao === null) {
      this.lastMessage = 'AI 数据层未就绪';
      return false;
    }

    let cfg: AiProviderConfig | null = null;
    try {
      cfg = await this.providerDao.firstEnabled();
    } catch (raw) {
      this.lastMessage = `读取服务商配置失败：${AiChatViewModel.reasonOf(raw)}`;
      return false;
    }
    if (cfg === null) {
      this.lastMessage = '尚未配置 AI 服务商：需要先在数据库 ai_provider_profiles 里有一条启用的配置';
      return false;
    }
    if (this.modelName.length === 0) {
      this.lastMessage = '尚未设置模型名：请先在右上「模型」里填写（如 deepseek-chat）';
      return false;
    }

    this.isSending = true;
    const now: number = Date.now();
    try {
      // 1. 落库用户消息
      const userMsg: AiChatMessage = new AiChatMessage();
      userMsg.id = `m_${now}_u`;
      userMsg.conversationId = this.activeId;
      userMsg.role = 'user';
      userMsg.partsJson = partsOfText(text);
      userMsg.createdAt = now;
      await this.requireMsg().insert(userMsg);
      this.bubbles = this.bubbles.concat([new ChatBubble(userMsg.id, 'user', text, hhmm(now), true)]);
      this.draft = '';

      // 2. 组装历史（含刚发的一条）
      const req: ChatRequest = new ChatRequest();
      req.model = this.modelName;
      const msgs: PromptMessage[] = [];
      for (let i = 0; i < this.bubbles.length; i++) {
        const b: ChatBubble = this.bubbles[i];
        const role: ChatRole = b.role === 'user' ? ChatRole.USER : ChatRole.ASSISTANT;
        msgs.push(new PromptMessage(role, b.text));
      }
      req.messages = msgs;

      // 3. 调用
      const provider = AiProviderFactory.create(cfg);
      const resp: ChatResponse = await provider.chat(req);
      const replyText: string = resp.hasText() ? resp.text : '(模型返回空内容)';
      const replyAt: number = Date.now();

      // 4. 落库助手消息
      const botMsg: AiChatMessage = new AiChatMessage();
      botMsg.id = `m_${replyAt}_a`;
      botMsg.conversationId = this.activeId;
      botMsg.role = 'assistant';
      botMsg.partsJson = partsOfText(replyText);
      botMsg.createdAt = replyAt;
      botMsg.thinkingDuration = replyAt - now;
      await this.requireMsg().insert(botMsg);

      this.bubbles = this.bubbles.concat([
        new ChatBubble(botMsg.id, 'assistant', replyText, hhmm(replyAt), false)
      ]);

      // 5. 首条消息把会话名改成提问摘要
      if (this.activeTitle === '新对话') {
        const title: string = text.length > 20 ? `${text.substring(0, 20)}…` : text;
        await this.requireConv().updateTitle(this.activeId, title, replyAt);
        this.activeTitle = title;
      } else {
        await this.requireConv().touch(this.activeId, replyAt);
      }
      this.conversations = await this.requireConv().all();
      this.lastMessage = '';
      return true;
    } catch (raw) {
      this.lastMessage = `发送失败：${AiChatViewModel.reasonOf(raw)}`;
      return false;
    } finally {
      this.isSending = false;
    }
  }
}
