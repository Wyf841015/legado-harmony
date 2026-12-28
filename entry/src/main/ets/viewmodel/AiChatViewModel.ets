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
import { PromptPresetDao, TaskPresetDao } from '../data/dao/AiProfileDao';
import { AiTaskRunner, AiTaskType, TaskInput, TaskResult } from '../ai/AiTaskRunner';
import { AiPromptPreset } from '../core/AiPromptPreset';
import { AI_CAPABILITY_TOOLS } from '../core/AiModelProfile';
import { AiTaskPreset } from '../core/AiTaskPreset';
import { AiChatConversation } from '../core/AiChatConversation';
import { AiChatMessage } from '../core/AiChatMessage';
import { AiProviderConfig, AiProviderFactory, ChatRequest, ChatResponse, OpenAiCompatProvider } from '../ai/AiProvider';
import { ChatRole, PromptMessage, PromptBuilder } from '../ai/PromptBuilder';
import {
  AiToolCall, AiToolResult, PendingToolCall, availableTools, requiresConfirmation,
  argsSummary, toolCallsToJson
} from '../ai/AiToolCalling';
import { AiToolExecutor } from '../ai/AiToolExecutor';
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
  private promptDao: PromptPresetDao | null = null;
  private taskDao: TaskPresetDao | null = null;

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

  /** 提示词预设（taskType=chat）→ 对话 system 前缀；没有/停用返回空 */
  private async chatPromptInstruction(): Promise<string> {
    if (this.promptDao === null) {
      return '';
    }
    try {
      const list: AiPromptPreset[] = await this.promptDao.all();
      for (let i = 0; i < list.length; i++) {
        const p: AiPromptPreset = list[i];
        if (p.isUsable() && p.taskType.toLowerCase() === 'chat') {
          return p.instruction.trim();
        }
      }
    } catch (raw) {
      console.warn('[AiChat] 读取提示词预设失败: ' + AiChatViewModel.reasonOf(raw));
    }
    return '';
  }

  /** 按模型上下文窗口裁剪历史：保留 system 与最新消息，从最旧的非 system 消息开始丢 */
  private fitToWindow(messages: PromptMessage[], contextWindow: number,
    maxOutputTokens: number): PromptMessage[] {
    if (contextWindow <= 0) {
      return messages;
    }
    const reserve: number = maxOutputTokens > 0 ? maxOutputTokens : 0;
    const budget: number = Math.max(512, contextWindow - reserve);
    const systems: PromptMessage[] = [];
    const rest: PromptMessage[] = [];
    for (let i = 0; i < messages.length; i++) {
      if (messages[i].isSystem()) {
        systems.push(messages[i]);
      } else {
        rest.push(messages[i]);
      }
    }
    let kept: PromptMessage[] = rest;
    while (kept.length > 1
      && PromptBuilder.estimateMessagesTokens(systems.concat(kept)) > budget) {
      kept = kept.slice(1);
    }
    const out: PromptMessage[] = [];
    for (let i = 0; i < systems.length; i++) {
      out.push(systems[i]);
    }
    for (let i = 0; i < kept.length; i++) {
      out.push(kept[i]);
    }
    return out;
  }

  /** 历史消息 + 阅读上下文 + 用户提示词预设（system 在前），再按模型窗口裁剪 */
  private async buildRequestMessages(messages: PromptMessage[],
    cfg: AiProviderConfig | null = null): Promise<PromptMessage[]> {
    let out: PromptMessage[] = this.withReadingContext(messages);
    const instruction: string = await this.chatPromptInstruction();
    if (instruction.length > 0) {
      const next: PromptMessage[] = [PromptMessage.system(instruction)];
      for (let i = 0; i < out.length; i++) {
        next.push(out[i]);
      }
      out = next;
    }
    if (cfg !== null) {
      out = this.fitToWindow(out, cfg.contextWindow, cfg.maxTokens);
    }
    return out;
  }

  /**
   * 摘要当前对话：用「摘要任务」预设（taskType=summary，优先 isDefault 的启用项）执行 AiTaskRunner，
   * 结果作为一条助手消息落库。没有任务预设时用内置章节摘要模板。
   */
  async summarizeActive(): Promise<boolean> {
    if (this.isSending) {
      return false;
    }
    if (this.activeId.length === 0) {
      this.lastMessage = '请先打开一个对话';
      return false;
    }
    if (this.providerDao === null || this.msgDao === null) {
      this.lastMessage = 'AI 数据层未就绪';
      return false;
    }
    if (this.bubbles.length === 0) {
      this.lastMessage = '当前对话没有可摘要的内容';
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
      this.lastMessage = '尚未配置 AI 服务商';
      return false;
    }
    this.isSending = true;
    this.lastMessage = '';
    try {
      const lines: string[] = [];
      for (let i = 0; i < this.bubbles.length; i++) {
        const b: ChatBubble = this.bubbles[i];
        lines.push((b.isMine ? '用户：' : '助手：') + b.text);
      }
      const content: string = lines.join('\n');
      const input: TaskInput = new TaskInput();
      input.taskType = AiTaskType.CHAPTER_SUMMARY;
      input.content = content;
      input.bookName = this.readingBookName.length > 0 ? this.readingBookName : '当前对话';
      input.chapterTitle = this.readingChapterTitle;
      if (this.taskDao !== null) {
        const presets: AiTaskPreset[] = await this.taskDao.all();
        let picked: AiTaskPreset | null = null;
        for (let i = 0; i < presets.length; i++) {
          const p: AiTaskPreset = presets[i];
          if (!p.enabled) {
            continue;
          }
          const t: string = p.taskType.toLowerCase();
          if (t !== 'summary' && t !== 'chapter_summary' && t !== 'book_summary') {
            continue;
          }
          if (picked === null || p.isDefault) {
            picked = p;
          }
          if (p.isDefault) {
            break;
          }
        }
        if (picked !== null) {
          picked.applyTo(input);
          if (picked.modelProfileId.length > 0) {
            const presetCfg: AiProviderConfig | null =
              await this.providerDao.resolveForModel(picked.modelProfileId);
            if (presetCfg !== null) {
              cfg = presetCfg;
            }
          }
        }
      }
      const runner: AiTaskRunner = new AiTaskRunner(AiProviderFactory.create(cfg), undefined, cfg);
      const result: TaskResult = await runner.run(input);
      if (!result.ok || result.text.trim().length === 0) {
        this.lastMessage = result.error.length > 0 ? `摘要失败：${result.error}` : '摘要返回空内容';
        return false;
      }
      const now: number = Date.now();
      const botMsg: AiChatMessage = new AiChatMessage();
      botMsg.id = `m_${now}_s`;
      botMsg.conversationId = this.activeId;
      botMsg.role = 'assistant';
      botMsg.partsJson = partsOfMessage(result.text, result.reasoning);
      botMsg.createdAt = now;
      botMsg.thinkingDuration = 0;
      botMsg.parentMessageId = '';
      botMsg.branchIndex = 0;
      await this.msgDao.insert(botMsg);
      this.bubbles = this.bubbles.concat([
        new ChatBubble(botMsg.id, 'assistant', result.text, hhmm(now), false,
          result.reasoning, '', 0)
      ]);
      this.conversations = await this.requireConv().all();
      return true;
    } catch (raw) {
      this.lastMessage = `摘要失败：${AiChatViewModel.reasonOf(raw)}`;
      return false;
    } finally {
      this.isSending = false;
    }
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
  /** 真流式增量气泡 id（空串 = 当前没有真流式增量气泡） */
  private liveBubbleId: string = '';

  /* ── 工具调用（function calling）状态 ── */

  /** 工具执行器（null = 无数据层，工具调用会如实降级为失败回灌） */
  private toolExecutor: AiToolExecutor | null = null;
  /** 工具执行需要的 store（写入类工具落库用） */
  private toolStore: relationalStore.RdbStore | null = null;
  /** 正在等待用户确认的写入类工具调用（UI 显示确认卡片；空 = 无待确认） */
  pendingTools: PendingToolCall[] = [];
  /** 是否处于「工具确认挂起」态（此时 isSending=false，但对话未结束） */
  awaitingToolConfirm: boolean = false;
  /** 工具流程的最后一轮用户提问（确认/拒绝后据此继续请求），不落库 */
  private toolRoundQuestion: string = '';
  /** 待确认流程挂起时的上下文（用户点确认/拒绝后据此继续，跨方法保存） */
  private toolRoundCfg: AiProviderConfig | null = null;
  private toolRoundCalls: AiToolCall[] = [];
  private toolRoundResults: Map<string, AiToolResult> = new Map();
  private toolRoundReasoning: string = '';
  private toolRoundParentId: string = '';
  private toolRoundStartedAt: number = 0;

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
    providerDao: ProviderProfileDao | null, toolExecutor: AiToolExecutor | null = null,
    toolStore: relationalStore.RdbStore | null = null,
    promptDao: PromptPresetDao | null = null, taskDao: TaskPresetDao | null = null) {
    this.convDao = convDao;
    this.msgDao = msgDao;
    this.providerDao = providerDao;
    this.toolExecutor = toolExecutor;
    this.toolStore = toolStore;
    this.promptDao = promptDao;
    this.taskDao = taskDao;
  }

  static async create(): Promise<AiChatViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new AiChatViewModel(
      new ChatConversationDao(store), new ChatMessageDao(store), new ProviderProfileDao(store),
      new AiToolExecutor(store), store, new PromptPresetDao(store), new TaskPresetDao(store));
  }

  /** 测试注入工具执行器（Node 里传假对象） */
  injectToolExecutor(executor: AiToolExecutor | null, store: relationalStore.RdbStore | null = null): void {
    this.toolExecutor = executor;
    this.toolStore = store;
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
    this.discardLiveBubble();
    this.cancelPendingTools();
    this.lastMessage = '已停止生成';
  }

  /**
   * 页面销毁时清掉残留的分段显示定时器。
   * stopGenerating() 只在请求进行中才调 finishStream()，若请求已完成、气泡还在逐段展示，
   * 退页后 setInterval 会继续持有已销毁的页面状态约 1.2s。这里无条件收尾，不改任何业务状态。
   */
  dispose(): void {
    this.finishStream();
  }

  /** 丢弃待确认工具（切会话/停止生成时调用，避免确认卡片跨会话残留） */
  cancelPendingTools(): void {
    this.pendingTools = [];
    this.awaitingToolConfirm = false;
    this.toolRoundCfg = null;
    this.toolRoundCalls = [];
    this.toolRoundResults = new Map<string, AiToolResult>();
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
    this.cancelPendingTools();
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
    this.cancelPendingTools();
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
      req.messages = await this.buildRequestMessages(msgs, cfg);
      // 暴露本工程已接入的工具；无工具执行器或模型档案没标 tools 能力位时不发 tools
      req.tools = (this.toolExecutor === null || !cfg.supports(AI_CAPABILITY_TOOLS))
        ? [] : availableTools();
      this.toolRoundQuestion = text;

      // 3. 调用：优先真流式（传输层支持 postJsonStream 时逐块回调）；否则 provider 内部自动回退完整响应
      const provider = AiProviderFactory.create(cfg);
      this.liveBubbleId = '';
      const liveBubbleId: string = `live_${now}`;
      const onDelta = (delta: string): void => {
        if (token.cancelled || this.wasStopped || delta.length === 0) {
          return;
        }
        this.appendLiveDelta(liveBubbleId, delta, userMsg.id);
      };
      const resp: ChatResponse = await provider.streamChat(req, onDelta);
      if (token.cancelled || this.wasStopped) {
        // 停止生成：用户消息已落库，但不落半截助手消息，也不改会话标题
        this.discardLiveBubble();
        this.lastMessage = '已停止生成';
        return false;
      }
      // 模型请求执行工具 → 走工具编排（不落助手正文、不分段显示）
      if (resp.hasToolCalls()) {
        this.discardLiveBubble();
        return await this.handleToolCalls(resp.toolCalls, cfg, provider, resp.reasoning);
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

      const replacedLive: boolean = this.replaceLiveBubble(botMsg.id, replyAt, replyText,
        resp.reasoning, userMsg.id);
      if (!replacedLive) {
        this.bubbles = this.bubbles.concat([
          new ChatBubble(botMsg.id, 'assistant', '', hhmm(replyAt), false,
            resp.reasoning, userMsg.id, 0)
        ]);
        // 传输层不支持真流式时，前端分段展开，长回复不再"憋到最后一下"才出现
        this.streamReply(replyText, botMsg.id);
      }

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
      this.discardLiveBubble();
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

  /** 真流式增量：首块到达时创建助手气泡，后续把增量追加到气泡末尾 */
  private appendLiveDelta(bubbleId: string, delta: string, parentId: string): void {
    if (this.liveBubbleId.length === 0) {
      this.liveBubbleId = bubbleId;
      this.isStreaming = true;
      this.streamFullText = delta;
      this.bubbles = this.bubbles.concat([
        new ChatBubble(bubbleId, 'assistant', delta, hhmm(Date.now()), false, '', parentId, 0)
      ]);
      return;
    }
    this.streamFullText += delta;
    const next: ChatBubble[] = [];
    for (let i = 0; i < this.bubbles.length; i++) {
      const b: ChatBubble = this.bubbles[i];
      if (b.id === bubbleId) {
        next.push(new ChatBubble(b.id, b.role, b.text + delta, b.timeText,
          b.isMine, b.reasoning, b.parentMessageId, b.branchIndex));
      } else {
        next.push(b);
      }
    }
    this.bubbles = next;
  }

  /** 真流式失败/停止/转工具调用时移除半截气泡，不留下假消息 */
  private discardLiveBubble(): void {
    const id: string = this.liveBubbleId;
    this.liveBubbleId = '';
    this.streamFullText = '';
    this.isStreaming = false;
    if (id.length === 0) {
      return;
    }
    const next: ChatBubble[] = [];
    for (let i = 0; i < this.bubbles.length; i++) {
      if (this.bubbles[i].id !== id) {
        next.push(this.bubbles[i]);
      }
    }
    this.bubbles = next;
  }

  /** 真流式完成后把临时气泡替换为已落库的最终消息 id + 完整文本 */
  private replaceLiveBubble(finalId: string, replyAt: number, text: string,
    reasoning: string, parentId: string): boolean {
    const id: string = this.liveBubbleId;
    if (id.length === 0) {
      return false;
    }
    this.liveBubbleId = '';
    this.streamFullText = '';
    this.isStreaming = false;
    const next: ChatBubble[] = [];
    let replaced: boolean = false;
    for (let i = 0; i < this.bubbles.length; i++) {
      const b: ChatBubble = this.bubbles[i];
      if (b.id === id) {
        next.push(new ChatBubble(finalId, 'assistant', text, hhmm(replyAt), false,
          reasoning, parentId, 0));
        replaced = true;
      } else {
        next.push(b);
      }
    }
    this.bubbles = next;
    return replaced;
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

  // ───────────────────── 工具调用编排（function calling） ─────────────────────

  /**
   * 模型返回 tool_calls 后的编排入口。
   *   · 只读工具：立即执行
   *   · 写入工具：放入 pendingTools，弹确认卡片，等用户决定
   * 结果按 tool_call_id 对应，全部就绪后回灌模型继续生成最终回复。
   */
  private async handleToolCalls(calls: AiToolCall[], cfg: AiProviderConfig,
    provider: OpenAiCompatProvider, reasoning: string): Promise<boolean> {
    // 挂起上下文（写入类确认后会回用）
    this.toolRoundCfg = cfg;
    this.toolRoundCalls = calls;
    this.toolRoundResults = new Map<string, AiToolResult>();
    this.toolRoundReasoning = reasoning;
    this.toolRoundParentId = this.bubbles.length > 0 ? this.bubbles[this.bubbles.length - 1].id : '';
    this.toolRoundStartedAt = Date.now();

    // 展示一条「助手请求执行工具」的气泡（不落库，纯过程提示）
    const names: string[] = [];
    for (let i = 0; i < calls.length; i++) {
      names.push(calls[i].name);
    }
    const tip: string = `调用工具：${names.join('、')}`;
    this.bubbles = this.bubbles.concat([
      new ChatBubble(`tool_req_${Date.now()}`, 'assistant', tip, hhmm(Date.now()), false)
    ]);

    this.pendingTools = [];
    let hasPending: boolean = false;
    for (let i = 0; i < calls.length; i++) {
      const call: AiToolCall = calls[i];
      if (requiresConfirmation(call.name)) {
        // 写入类：挂起等确认，卡片上显示实参摘要
        const pending = new PendingToolCall(call, argsSummary(call));
        this.pendingTools.push(pending);
        hasPending = true;
      } else {
        // 只读类：立即执行
        const result: AiToolResult = this.toolExecutor === null
          ? new AiToolResult(call.id, call.name, '{"error":"工具执行器未就绪"}', false)
          : await this.toolExecutor.execute(call);
        this.toolRoundResults.set(call.id, result);
      }
    }

    if (hasPending) {
      // 等用户确认：此刻不算「正在生成」，但对话未结束
      this.awaitingToolConfirm = true;
      this.lastMessage = '有写入操作需要你确认';
      return true;
    }
    // 全是只读：直接回灌并继续
    return await this.finishToolRound(provider);
  }

  /** 用户确认待执行的写入工具（UI 确认卡片「允许」） */
  async confirmTools(): Promise<boolean> {
    if (!this.awaitingToolConfirm || this.toolRoundCfg === null) {
      return false;
    }
    this.awaitingToolConfirm = false;
    for (let i = 0; i < this.pendingTools.length; i++) {
      const pending: PendingToolCall = this.pendingTools[i];
      if (requiresConfirmation(pending.toolCall.name)) {
        pending.state = 'running';
        const result: AiToolResult = this.toolExecutor === null
          ? new AiToolResult(pending.toolCall.id, pending.toolCall.name,
            '{"error":"工具执行器未就绪"}', false)
          : await this.toolExecutor.executeWrite(pending.toolCall, this.toolStore);
        pending.result = result;
        pending.state = result.ok ? 'done' : 'failed';
        this.toolRoundResults.set(pending.toolCall.id, result);
      }
    }
    return await this.finishToolRound(AiProviderFactory.create(this.toolRoundCfg));
  }

  /** 用户拒绝待执行的写入工具（UI 确认卡片「拒绝」） */
  async rejectTools(): Promise<boolean> {
    if (!this.awaitingToolConfirm || this.toolRoundCfg === null) {
      return false;
    }
    this.awaitingToolConfirm = false;
    for (let i = 0; i < this.pendingTools.length; i++) {
      const pending: PendingToolCall = this.pendingTools[i];
      pending.state = 'rejected';
      pending.result = new AiToolResult(pending.toolCall.id, pending.toolCall.name,
        '{"error":"用户拒绝执行该工具"}', false);
      this.toolRoundResults.set(pending.toolCall.id, pending.result);
    }
    return await this.finishToolRound(AiProviderFactory.create(this.toolRoundCfg));
  }

  /**
   * 所有工具结果就绪 → 回灌模型 → 拿最终回复 → 落库 + 分段显示。
   * 回灌消息不落库（partsJson 装不下 tool_calls 结构），只在内存里构造这一轮请求。
   */
  private async finishToolRound(provider: OpenAiCompatProvider): Promise<boolean> {
    const cfg: AiProviderConfig | null = this.toolRoundCfg;
    if (cfg === null) {
      this.lastMessage = '工具流程上下文丢失';
      this.pendingTools = [];
      return false;
    }
    // 组装：历史气泡 → assistant(tool_calls) → 每条 tool 结果
    const msgs: PromptMessage[] = [];
    for (let i = 0; i < this.bubbles.length; i++) {
      const b: ChatBubble = this.bubbles[i];
      if (b.id.startsWith('tool_req_')) {
        continue; // 过程提示气泡不作为历史回灌
      }
      if (b.role === 'user' || b.role === 'assistant') {
        const role: ChatRole = b.role === 'user' ? ChatRole.USER : ChatRole.ASSISTANT;
        msgs.push(new PromptMessage(role, b.text));
      }
    }
    // 把 assistant 的 tool_calls 追加回历史（OpenAI 要求 tool 消息前必须有对应的 assistant tool_calls）
    msgs.push(PromptMessage.assistantWithTools(toolCallsToJson(this.toolRoundCalls)));
    for (let i = 0; i < this.toolRoundCalls.length; i++) {
      const call: AiToolCall = this.toolRoundCalls[i];
      const result: AiToolResult | undefined = this.toolRoundResults.get(call.id);
      const content: string = result === undefined ? '{"error":"工具未执行"}' : result.content;
      msgs.push(PromptMessage.tool(content, call.id));
    }

    const req: ChatRequest = new ChatRequest();
    req.model = cfg.model.length > 0 ? cfg.model : this.modelName;
    req.messages = await this.buildRequestMessages(msgs, cfg);
    req.cancellation = this.cancellation !== null ? this.cancellation : new RequestCancellation();
    // 第二轮不再发 tools：避免模型继续点工具导致无限循环（最多两轮）
    req.tools = [];

    this.isSending = true;
    this.wasStopped = false;
    try {
      const resp: ChatResponse = await provider.chat(req);
      if (this.wasStopped) {
        this.lastMessage = '已停止生成';
        return false;
      }
      const replyText: string = resp.hasText() ? resp.text : '(工具执行完毕，模型未给出正文)';
      const replyAt: number = Date.now();
      const botMsg: AiChatMessage = new AiChatMessage();
      botMsg.id = `m_${replyAt}_a_tool`;
      botMsg.conversationId = this.activeId;
      botMsg.role = 'assistant';
      botMsg.partsJson = partsOfMessage(replyText, this.toolRoundReasoning);
      botMsg.createdAt = replyAt;
      botMsg.thinkingDuration = replyAt - this.toolRoundStartedAt;
      botMsg.parentMessageId = this.toolRoundParentId;
      botMsg.branchIndex = 0;
      await this.requireMsg().insert(botMsg);

      this.bubbles = this.bubbles.concat([
        new ChatBubble(botMsg.id, 'assistant', '', hhmm(replyAt), false,
          this.toolRoundReasoning, this.toolRoundParentId, 0)
      ]);
      this.streamReply(replyText, botMsg.id);

      if (this.activeTitle === '新对话' && this.toolRoundQuestion.length > 0) {
        const q: string = this.toolRoundQuestion;
        const title: string = q.length > 20 ? `${q.substring(0, 20)}…` : q;
        await this.requireConv().updateTitle(this.activeId, title, replyAt);
        this.activeTitle = title;
      } else {
        await this.requireConv().touch(this.activeId, replyAt);
      }
      this.conversations = await this.requireConv().all();
      this.lastMessage = '';
      return true;
    } catch (raw) {
      this.lastMessage = `工具回灌后生成失败：${AiChatViewModel.reasonOf(raw)}`;
      return false;
    } finally {
      this.isSending = false;
      this.pendingTools = [];
      this.awaitingToolConfirm = false;
      this.toolRoundCfg = null;
      this.toolRoundCalls = [];
      this.toolRoundResults = new Map<string, AiToolResult>();
    }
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
      req.messages = await this.buildRequestMessages(msgs, cfg);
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
