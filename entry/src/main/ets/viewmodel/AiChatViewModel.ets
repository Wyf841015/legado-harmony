/**
 * AI 对话 ViewModel（我的 → 其它 → AI 对话）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/main/ai/AiChatViewModel.kt（路由 MainRouteAiChat）
 *
 * 能力边界（诚实标注）：
 *   · 会话与消息读写真实表（ai_chat_conversations / ai_chat_messages）
 *   · 发送消息走 ai/AiProvider 的 OpenAI 兼容链路（AiProviderFactory → provider.chat）
 *   · **服务商配置来自 ai_provider_profiles 表**；未配置时提示「尚未配置服务商」而不是静默失败
 *   · 默认模型名存 preferences（PREF_AI_CHAT_MODEL）；发消息时按这个名字匹配
 *     ai_model_profiles 档案（modelId 或 displayName），应用其服务商 / 温度 / topP /
 *     输出上限 / 推理档位（ProviderProfileDao.resolveForModel）。档案不存在时退回旧行为。
 *
 * P2-12 补齐：reasoning_content 作为 partsJson 的 reasoning 分段落库并展示；
 * 重新生成按上游 parentMessageId / branchIndex / isSelected 落新分支（不删旧版），
 * UI 只加载 isSelected=1 的消息；会话列表搜索与重命名均为纯 UI 状态 + DAO updateTitle。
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
import { RequestCancellation } from '../net/HttpClient';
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
  /** 模型返回的思考过程（DeepSeek-R1 / GLM reasoning_content），可能为空 */
  reasoning: string = '';
  /** 时间展示（HH:mm） */
  timeText: string = '';
  /** 是否是我方 */
  isMine: boolean = false;
  /** 父用户消息 id（重新生成分支用） */
  parentMessageId: string = '';
  /** 第几版回答（0 = 首版） */
  branchIndex: number = 0;

  constructor(id: string, role: string, text: string, timeText: string, isMine: boolean,
    reasoning: string = '', parentMessageId: string = '', branchIndex: number = 0) {
    this.id = id;
    this.role = role;
    this.text = text;
    this.timeText = timeText;
    this.isMine = isMine;
    this.reasoning = reasoning;
    this.parentMessageId = parentMessageId;
    this.branchIndex = branchIndex;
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
      const kind: ESObject = arr[i]['type'];
      if (kind !== undefined && kind !== 'text') {
        continue;
      }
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

/** partsJson 里的 reasoning 分段 → 纯文本（本工程新增，上游是 AiMessagePart.Reasoning） */
export function reasoningOfParts(partsJson: string): string {
  if (partsJson.length === 0 || partsJson === '[]') {
    return '';
  }
  try {
    const arr: Record<string, ESObject>[] = JSON.parse(partsJson) as Record<string, ESObject>[];
    const buf: string[] = [];
    for (let i = 0; i < arr.length; i++) {
      const kind: ESObject = arr[i]['type'];
      if (kind !== 'reasoning') {
        continue;
      }
      const t: ESObject = arr[i]['text'];
      if (typeof t === 'string') {
        buf.push(t as string);
      }
    }
    return buf.join('\n');
  } catch (e) {
    return '';
  }
}

/** partsJson 的一个分段（ArkTS 不允许无类型对象字面量，显式声明） */
class ChatMessagePart {
  type: string = '';
  text: string = '';

  constructor(type: string, text: string) {
    this.type = type;
    this.text = text;
  }
}

/** 正文 + 思考过程 → partsJson（reasoning 段不参与 textOfParts，正文展示不受影响） */
export function partsOfMessage(text: string, reasoning: string): string {
  const parts: ChatMessagePart[] = [];
  parts.push(new ChatMessagePart('text', text));
  if (reasoning.length > 0) {
    parts.push(new ChatMessagePart('reasoning', reasoning));
  }
  return JSON.stringify(parts);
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
  /** 会话列表搜索词（只按标题过滤，不落库） */
  conversationSearch: string = '';
  bubbles: ChatBubble[] = [];

  /** 当前打开的会话 id（'' = 停在会话列表） */
  activeId: string = '';
  /** 当前会话标题 */
  activeTitle: string = '';
  /** 输入框内容 */
  draft: string = '';

  /* ── 阅读上下文（从阅读器跳进来时注入，作为 system 消息，不落库） ── */

  readingBookUrl: string = '';
  readingBookName: string = '';
  readingBookAuthor: string = '';
  readingChapterIndex: number = -1;
  readingChapterTitle: string = '';

  /** 阅读器带过来的上下文是否有效 */
  hasReadingContext(): boolean {
    return this.readingBookName.length > 0 || this.readingBookUrl.length > 0;
  }

  /** 页面跳转后注入（在 VM create 成功、loadConversations 之前调） */
  setReadingContext(bookUrl: string, bookName: string, bookAuthor: string,
    chapterIndex: number, chapterTitle: string): void {
    this.readingBookUrl = bookUrl;
    this.readingBookName = bookName;
    this.readingBookAuthor = bookAuthor;
    this.readingChapterIndex = chapterIndex;
    this.readingChapterTitle = chapterTitle;
  }

  /** 把阅读上下文作为 system 消息前置到历史前面（不落库，仅本次请求） */
  withReadingContext(messages: PromptMessage[]): PromptMessage[] {
    if (!this.hasReadingContext()) {
      return messages;
    }
    const author: string = this.readingBookAuthor.length > 0 ? this.readingBookAuthor : '未知';
    const chapter: string = this.readingChapterIndex >= 0
      ? `第 ${this.readingChapterIndex + 1} 章《${this.readingChapterTitle}》` : '当前章节';
    const system: PromptMessage = PromptMessage.system(
      `用户正在阅读《${this.readingBookName}》（作者：${author}），当前位置是${chapter}。` +
      '请结合这本书和当前阅读位置理解他的问题；如上下文不足，直接说明，不要编造情节。');
    const out: PromptMessage[] = [system];
    for (let i = 0; i < messages.length; i++) {
      out.push(messages[i]);
    }
    return out;
  }

  /* ── 状态 ── */

  isLoading: boolean = false;
  isSending: boolean = false;
  /** 当前生成的取消令牌（null = 没在生成），对齐上游 streamingJob?.cancel() */
  private cancellation: RequestCancellation | null = null;
  /** 是否以「停止生成」结束（UI 据此提示，不伪装成正常回复） */
  wasStopped: boolean = false;
  /** 底层 HTTP 为非流式（一次返回完整 body）；此处仅做前端分段显示，不伪装成真流式 */
  isStreaming: boolean = false;
  /** 分段显示定时器（-1 = 无） */
  private streamTimerId: number = -1;
  /** 当前分段显示的完整文本（停止时用于补全气泡，不丢内容） */
  private streamFullText: string = '';

  /** 正在生成且最后一条是我方消息 → UI 显示「生成中」占位气泡 */
  isAwaitingReply(): boolean {
    if (!this.isSending || this.wasStopped || this.bubbles.length === 0) {
      return false;
    }
    return this.bubbles[this.bubbles.length - 1].isMine;
  }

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

  /** 会话列表搜索：标题包含即可（大小写不敏感），空词返回全部 */
  visibleConversations(): AiChatConversation[] {
    const key: string = this.conversationSearch.trim().toLowerCase();
    if (key.length === 0) {
      return this.conversations;
    }
    const out: AiChatConversation[] = [];
    for (let i = 0; i < this.conversations.length; i++) {
      const c: AiChatConversation = this.conversations[i];
      if (c.title.toLowerCase().indexOf(key) >= 0) {
        out.push(c);
      }
    }
    return out;
  }

  /** 重新读取当前会话选中的消息分支（上游 observeSelectedMessages 的等价） */
  private async reloadActiveMessages(): Promise<void> {
    const list: AiChatMessage[] = await this.requireMsg().byConversationSelected(this.activeId);
    const bubbles: ChatBubble[] = [];
    for (let i = 0; i < list.length; i++) {
      const m: AiChatMessage = list[i];
      const isMine: boolean = m.role === 'user';
      bubbles.push(new ChatBubble(m.id, m.role, textOfParts(m.partsJson), hhmm(m.createdAt),
        isMine, reasoningOfParts(m.partsJson), m.parentMessageId, m.branchIndex));
    }
    this.bubbles = bubbles;
  }

  /**
   * 停止生成（对齐上游 AiChatIntent.StopGenerating → streamingJob?.cancel()）。
   * 取消底层 HTTP 请求；已落库的用户消息保留，不落半截助手消息（非流式拿不到部分文本）。
   */
  stopGenerating(): void {
    const token: RequestCancellation | null = this.cancellation;
    if (token === null || !this.isSending) {
      return;
    }
    token.cancel();
    this.wasStopped = true;
    this.finishStream();
    this.lastMessage = '已停止生成';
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
    // 上游 selectConversation 会 cancel streamingJob：切走就别让旧回复写进新会话
    if (this.isSending) {
      this.stopGenerating();
    }
    this.activeId = id;
    this.activeTitle = title;
    try {
      await this.reloadActiveMessages();
    } catch (raw) {
      this.lastMessage = `加载消息失败：${AiChatViewModel.reasonOf(raw)}`;
    }
  }

  /** 返回会话列表 */
  backToList(): void {
    if (this.isSending) {
      this.stopGenerating();
    }
    this.activeId = '';
    this.activeTitle = '';
    this.bubbles = [];
    this.draft = '';
  }

  /** 重命名会话（对齐上游 RenameConversation） */
  async renameConversation(id: string, title: string): Promise<boolean> {
    const next: string = title.trim();
    if (id.length === 0 || next.length === 0) {
      this.lastMessage = '标题不能为空';
      return false;
    }
    try {
      await this.requireConv().updateTitle(id, next, Date.now());
      this.conversations = await this.requireConv().all();
      if (this.activeId === id) {
        this.activeTitle = next;
      }
      this.lastMessage = '已重命名';
      return true;
    } catch (raw) {
      this.lastMessage = `重命名失败：${AiChatViewModel.reasonOf(raw)}`;
      return false;
    }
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
      cfg = await this.providerDao.resolveForModel(this.modelName);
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
    this.wasStopped = false;
    this.lastMessage = '';
    const token: RequestCancellation = new RequestCancellation();
    this.cancellation = token;
    const now: number = Date.now();
    try {
      // 1. 落库用户消息
      const userMsg: AiChatMessage = new AiChatMessage();
      userMsg.id = `m_${now}_u`;
      userMsg.conversationId = this.activeId;
      userMsg.role = 'user';
      userMsg.partsJson = partsOfMessage(text, '');
      userMsg.createdAt = now;
      await this.requireMsg().insert(userMsg);
      this.bubbles = this.bubbles.concat([new ChatBubble(userMsg.id, 'user', text, hhmm(now), true)]);
      this.draft = '';

      // 2. 组装历史（含刚发的一条）
      const req: ChatRequest = new ChatRequest();
      req.model = cfg.model.length > 0 ? cfg.model : this.modelName;
      req.cancellation = token;
      const msgs: PromptMessage[] = [];
      for (let i = 0; i < this.bubbles.length; i++) {
        const b: ChatBubble = this.bubbles[i];
        const role: ChatRole = b.role === 'user' ? ChatRole.USER : ChatRole.ASSISTANT;
        msgs.push(new PromptMessage(role, b.text));
      }
      req.messages = this.withReadingContext(msgs);

      // 3. 调用（非流式：一次拿完整回复；令牌让「停止生成」能中断底层请求）
      const provider = AiProviderFactory.create(cfg);
      const resp: ChatResponse = await provider.chat(req);
      if (token.cancelled || this.wasStopped) {
        // 停止生成：用户消息已落库，但不落半截助手消息，也不改会话标题
        this.lastMessage = '已停止生成';
        return false;
      }
      const replyText: string = resp.hasText() ? resp.text : '(模型返回空内容)';
      const replyAt: number = Date.now();

      // 4. 落库助手消息
      const botMsg: AiChatMessage = new AiChatMessage();
      botMsg.id = `m_${replyAt}_a`;
      botMsg.conversationId = this.activeId;
      botMsg.role = 'assistant';
      botMsg.partsJson = partsOfMessage(replyText, resp.reasoning);
      botMsg.createdAt = replyAt;
      botMsg.thinkingDuration = replyAt - now;
      botMsg.parentMessageId = userMsg.id;
      botMsg.branchIndex = 0;
      await this.requireMsg().insert(botMsg);

      this.bubbles = this.bubbles.concat([
        new ChatBubble(botMsg.id, 'assistant', '', hhmm(replyAt), false,
          resp.reasoning, userMsg.id, 0)
      ]);
      // 底层非流式，但前端分段展开，长回复不再"憋到最后一下"才出现
      this.streamReply(replyText, botMsg.id);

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
      if (token.cancelled || this.wasStopped) {
        this.lastMessage = '已停止生成';
      } else {
        this.lastMessage = `发送失败：${AiChatViewModel.reasonOf(raw)}`;
      }
      return false;
    } finally {
      this.isSending = false;
      if (this.cancellation === token) {
        this.cancellation = null;
      }
    }
  }

  /**
   * 前端分段显示：底层已一次拿完整回复并落库，这里只把气泡文本逐帧展开，
   * 让长回复不必等整段写完才有反馈。停止生成时停止定时器并补全文本。
   */
  private streamReply(full: string, bubbleId: string): void {
    if (full.length === 0) {
      return;
    }
    this.isStreaming = true;
    this.streamFullText = full;
    const step: number = Math.max(1, Math.ceil(full.length / 40));
    let pos: number = 0;
    this.streamTimerId = setInterval((): void => {
      if (this.streamTimerId < 0) {
        return;
      }
      pos = Math.min(full.length, pos + step);
      const next: ChatBubble[] = [];
      for (let i = 0; i < this.bubbles.length; i++) {
        const b: ChatBubble = this.bubbles[i];
        if (b.id === bubbleId) {
          next.push(new ChatBubble(b.id, b.role, full.substring(0, pos), b.timeText,
            b.isMine, b.reasoning, b.parentMessageId, b.branchIndex));
        } else {
          next.push(b);
        }
      }
      this.bubbles = next;
      if (pos >= full.length) {
        this.finishStream();
      }
    }, 30);
  }

  /** 停止分段显示并补全文本（不丢完整回复） */
  private finishStream(): void {
    if (this.streamTimerId >= 0) {
      clearInterval(this.streamTimerId);
      this.streamTimerId = -1;
    }
    // 停止时把最后一条助手气泡补全，避免停在半截
    if (this.streamFullText.length > 0 && this.bubbles.length > 0) {
      const last: ChatBubble = this.bubbles[this.bubbles.length - 1];
      if (last.role === 'assistant' && last.text.length < this.streamFullText.length) {
        const next: ChatBubble[] = this.bubbles.slice(0, -1);
        next.push(new ChatBubble(last.id, last.role, this.streamFullText, last.timeText,
          last.isMine, last.reasoning, last.parentMessageId, last.branchIndex));
        this.bubbles = next;
      }
    }
    this.streamFullText = '';
    this.isStreaming = false;
  }

  /**
   * 重新生成一条助手回复（对齐上游 RegenerateMessage）。
   * 不删除旧版本：旧分支置为未选中，新分支作为同一父消息下的下一版落库。
   * 历史只包含父用户消息之前的内容，语义与上游 historyBeforeParent 一致。
   */
  async regenerateMessage(messageId: string): Promise<boolean> {
    if (this.isSending) {
      this.lastMessage = '正在生成中，请先停止';
      return false;
    }
    let targetIndex: number = -1;
    for (let i = 0; i < this.bubbles.length; i++) {
      if (this.bubbles[i].id === messageId) {
        targetIndex = i;
        break;
      }
    }
    if (targetIndex < 0 || this.bubbles[targetIndex].role !== 'assistant') {
      this.lastMessage = '只能重新生成助手的回复';
      return false;
    }
    const old: ChatBubble = this.bubbles[targetIndex];
    let parentIndex: number = -1;
    for (let i = 0; i < this.bubbles.length; i++) {
      if (this.bubbles[i].id === old.parentMessageId) {
        parentIndex = i;
        break;
      }
    }
    if (parentIndex < 0) {
      // 老数据没有 parentMessageId：向前找最近一条用户消息
      for (let i = targetIndex - 1; i >= 0; i--) {
        if (this.bubbles[i].role === 'user') {
          parentIndex = i;
          break;
        }
      }
    }
    if (parentIndex < 0 || this.bubbles[parentIndex].role !== 'user') {
      this.lastMessage = '找不到这条回复对应的提问';
      return false;
    }
    if (this.providerDao === null) {
      this.lastMessage = 'AI 数据层未就绪';
      return false;
    }
    let cfg: AiProviderConfig | null = null;
    try {
      cfg = await this.providerDao.resolveForModel(this.modelName);
    } catch (raw) {
      this.lastMessage = `读取服务商配置失败：${AiChatViewModel.reasonOf(raw)}`;
      return false;
    }
    if (cfg === null || this.modelName.length === 0) {
      this.lastMessage = '尚未配置 AI 服务商或模型名';
      return false;
    }

    const parent: ChatBubble = this.bubbles[parentIndex];
    const msgs: PromptMessage[] = [];
    for (let i = 0; i < parentIndex; i++) {
      const b: ChatBubble = this.bubbles[i];
      const role: ChatRole = b.role === 'user' ? ChatRole.USER : ChatRole.ASSISTANT;
      msgs.push(new PromptMessage(role, b.text));
    }
    msgs.push(new PromptMessage(ChatRole.USER, parent.text));

    this.isSending = true;
    this.wasStopped = false;
    this.lastMessage = '';
    const token: RequestCancellation = new RequestCancellation();
    this.cancellation = token;
    const startedAt: number = Date.now();
    try {
      const req: ChatRequest = new ChatRequest();
      req.model = cfg.model.length > 0 ? cfg.model : this.modelName;
      req.messages = this.withReadingContext(msgs);
      req.cancellation = token;
      const resp: ChatResponse = await AiProviderFactory.create(cfg).chat(req);
      if (token.cancelled || this.wasStopped) {
        this.lastMessage = '已停止生成';
        return false;
      }
      const replyText: string = resp.hasText() ? resp.text : '(模型返回空内容)';
      const replyAt: number = Date.now();
      const branch: number = old.branchIndex + 1;
      const botMsg: AiChatMessage = new AiChatMessage();
      botMsg.id = `m_${replyAt}_a_r${branch}`;
      botMsg.conversationId = this.activeId;
      botMsg.role = 'assistant';
      botMsg.partsJson = partsOfMessage(replyText, resp.reasoning);
      botMsg.createdAt = replyAt;
      botMsg.thinkingDuration = replyAt - startedAt;
      botMsg.parentMessageId = parent.id;
      botMsg.branchIndex = branch;
      botMsg.isSelected = true;
      await this.requireMsg().unselectBranches(parent.id);
      await this.requireMsg().insert(botMsg);
      await this.reloadActiveMessages();
      await this.requireConv().touch(this.activeId, replyAt);
      this.conversations = await this.requireConv().all();
      this.lastMessage = `已重新生成（第 ${branch + 1} 版）`;
      return true;
    } catch (raw) {
      if (token.cancelled || this.wasStopped) {
        this.lastMessage = '已停止生成';
      } else {
        this.lastMessage = `重新生成失败：${AiChatViewModel.reasonOf(raw)}`;
      }
      return false;
    } finally {
      this.isSending = false;
      if (this.cancellation === token) {
        this.cancellation = null;
      }
    }
  }
}
