/**
 * AI 工具调用（function calling）数据模型与纯函数。
 *
 * 迁移自 legado 上游：
 *   data/repository/AiToolRepository.kt（22 个内置工具 + 8 个需确认工具）
 *   data/repository/ai/OpenAiChatHandler.kt（tool_calls 协议）
 *
 * 本文件只放「纯数据 + 可测纯函数」，不碰网络、不碰 DAO：
 *   · 请求侧：ChatRequest.tools 用 AiToolDefinition[]（JSON Schema 字符串）
 *   · 响应侧：ChatResponse.toolCalls 用 AiToolCall[]（模型请求执行的工具）
 *   · 回灌侧：工具执行结果按 role='tool' 消息追加（toolCallId 对应）
 *   · 确认侧：requiresConfirmation(name) 判断写入类工具是否要用户确认
 *
 * 与上游一致的关键约定：8 个写入类工具需要用户确认，其余 14 个只读工具直接执行。
 * 本工程按「诚实标注」原则：只把**真正接了 DAO 执行器**的工具放进 availableTools()
 * 发给模型；上游有但本工程无 DAO 的工具不暴露，避免模型点了一个执行不了的按钮。
 *
 * 为什么零 import：
 *   AiProvider / AiChatViewModel 都依赖它，保持叶子节点才能被 Node 转译后跑真断言。
 */
import { JsonUtils } from '../utils/JsonUtils';

// ───────────────────────── 工具名常量（对齐上游） ─────────────────────────

export const TOOL_SEARCH_BOOKS: string = 'search_books';
export const TOOL_GET_BOOK_DETAIL: string = 'get_book_detail';
export const TOOL_LIST_BOOK_CHAPTERS: string = 'list_book_chapters';
export const TOOL_GET_CHAPTER_CONTENT: string = 'get_chapter_content';
export const TOOL_GET_CHAPTER_WINDOW: string = 'get_chapter_window';
export const TOOL_SEARCH_CHAPTER_CONTENT: string = 'search_chapter_content';
export const TOOL_SEARCH_BOOKMARKS: string = 'search_bookmarks';
export const TOOL_GET_READING_STATS: string = 'get_reading_stats';
export const TOOL_GET_AI_ARTIFACTS: string = 'get_ai_artifacts';
export const TOOL_SEARCH_BOOK_CHARACTERS: string = 'search_book_characters';
export const TOOL_GET_CHARACTER_PROFILE: string = 'get_character_profile';
export const TOOL_SEARCH_BOOK_KNOWLEDGE: string = 'search_book_knowledge';
export const TOOL_GET_BOOK_OUTLINE: string = 'get_book_outline';
export const TOOL_SAVE_AI_ARTIFACT: string = 'save_ai_artifact';
export const TOOL_SAVE_BOOK_CHARACTER_PROFILE: string = 'save_book_character_profile';
export const TOOL_SAVE_BOOK_CHARACTER_EVENT: string = 'save_book_character_event';
export const TOOL_SAVE_BOOK_CHARACTER_RELATION: string = 'save_book_character_relation';
export const TOOL_SAVE_BOOK_KNOWLEDGE_ENTRY: string = 'save_book_knowledge_entry';
export const TOOL_SAVE_BOOK_OUTLINE_NODE: string = 'save_book_outline_node';
export const TOOL_SAVE_MEMORY: string = 'save_memory';
export const TOOL_RECALL_MEMORY: string = 'recall_memory';
export const TOOL_DELETE_MEMORY: string = 'delete_memory';

/**
 * 写入类工具（需用户确认）。与上游 confirmationRequiredTools 完全一致：
 * 6 个 save_* + save_memory + delete_memory。只读工具一律不弹确认。
 */
export const CONFIRM_TOOLS: string[] = [
  TOOL_SAVE_AI_ARTIFACT,
  TOOL_SAVE_BOOK_CHARACTER_PROFILE,
  TOOL_SAVE_BOOK_CHARACTER_EVENT,
  TOOL_SAVE_BOOK_CHARACTER_RELATION,
  TOOL_SAVE_BOOK_KNOWLEDGE_ENTRY,
  TOOL_SAVE_BOOK_OUTLINE_NODE,
  TOOL_SAVE_MEMORY,
  TOOL_DELETE_MEMORY
];

/** 这个工具执行前是否要用户确认 */
export function requiresConfirmation(name: string): boolean {
  return CONFIRM_TOOLS.indexOf(name) >= 0;
}

// ───────────────────────── 数据模型 ─────────────────────────

/**
 * 一条工具定义（发给模型的 tools 数组元素）。
 * parameters 是 JSON Schema 字符串（OpenAI tools[].function.parameters 形态）。
 */
export class AiToolDefinition {
  name: string = '';
  description: string = '';
  /** JSON Schema 字符串，形如 {"type":"object","properties":{...},"required":[...]} */
  parameters: string = '';

  constructor(name: string, description: string, parameters: string = '') {
    this.name = name;
    this.description = description;
    this.parameters = parameters;
  }
}

/** 模型请求调用的一个工具（message.tool_calls[] 元素） */
export class AiToolCall {
  /** 工具调用 id（服务端给，回灌 tool 消息要靠它关联） */
  id: string = '';
  /** 工具名（必须是 availableTools 里的名字） */
  name: string = '';
  /** 实参 JSON 字符串（arguments 字段，形如 {"query":"斗破"}） */
  arguments: string = '';

  constructor(id: string, name: string, argumentsJson: string = '') {
    this.id = id;
    this.name = name;
    this.arguments = argumentsJson;
  }
}

/** 一次工具执行的结果（回灌 role='tool' 消息用） */
export class AiToolResult {
  /** 对应的 AiToolCall.id */
  toolCallId: string = '';
  /** 工具名（便于 UI 展示） */
  name: string = '';
  /** 结果正文（JSON 字符串或纯文本，作为 tool 消息 content） */
  content: string = '';
  /** 执行是否成功（失败时 content 里放错误说明，仍要回灌，让模型知道并改口） */
  ok: boolean = true;

  constructor(toolCallId: string, name: string, content: string, ok: boolean = true) {
    this.toolCallId = toolCallId;
    this.name = name;
    this.content = content;
    this.ok = ok;
  }
}

/** 工具调用的执行/确认状态（UI 卡片用） */
export const TOOL_STATE_PENDING: string = 'pending';
export const TOOL_STATE_RUNNING: string = 'running';
export const TOOL_STATE_DONE: string = 'done';
export const TOOL_STATE_REJECTED: string = 'rejected';
export const TOOL_STATE_FAILED: string = 'failed';

/** 一条待确认/执行中的工具调用（气泡里展示 + 用户确认/拒绝） */
export class PendingToolCall {
  toolCall: AiToolCall = new AiToolCall('', '');
  /** 人类可读的实参摘要（UI 展示，避免直接甩 JSON） */
  argsSummary: string = '';
  state: string = TOOL_STATE_PENDING;
  /** 执行结果（done/failed 时有值） */
  result: AiToolResult | null = null;

  constructor(toolCall: AiToolCall, argsSummary: string = '') {
    this.toolCall = toolCall;
    this.argsSummary = argsSummary;
  }
}

// ───────────────────────── JSON Schema 构造（小工具） ─────────────────────────

/** 一个 string 属性的 schema 片段（手动拼，避免无类型对象字面量） */
function propString(desc: string): string {
  return '{"type":"string","description":' + jsonQuote(desc) + '}';
}

/** 一个 integer 属性的 schema 片段 */
function propInt(desc: string): string {
  return '{"type":"integer","description":' + jsonQuote(desc) + '}';
}

/** object schema：properties + required */
function propNum(desc: string): string {
  return '{"type":"number","description":' + JSON.stringify(desc) + '}';
}

function objectSchema(props: string[][], required: string[]): string {
  const parts: string[] = [];
  for (let i = 0; i < props.length; i++) {
    parts.push(jsonQuote(props[i][0]) + ':' + props[i][1]);
  }
  const req: string[] = [];
  for (let i = 0; i < required.length; i++) {
    req.push(jsonQuote(required[i]));
  }
  return '{"type":"object","properties":{' + parts.join(',') +
    '},"required":[' + req.join(',') + ']}';
}

/** 最小 JSON 字符串转义（与 OpenAiCompatProvider.jsonString 同口径） */
export function jsonQuote(text: string): string {
  const out: string[] = ['"'];
  for (let i = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    const code: number = text.charCodeAt(i);
    if (ch === '"') {
      out.push('\\"');
    } else if (ch === '\\') {
      out.push('\\\\');
    } else if (ch === '\n') {
      out.push('\\n');
    } else if (ch === '\r') {
      out.push('\\r');
    } else if (ch === '\t') {
      out.push('\\t');
    } else if (code < 0x20) {
      out.push('\\u0000');
    } else {
      out.push(ch);
    }
  }
  out.push('"');
  return out.join('');
}

// ───────────────────────── 本工程实际暴露的工具 ─────────────────────────

/**
 * 只列**本工程 AiToolExecutor 真正实现了**的工具，按上游同名同义。
 * 上游另外 16 个（章节窗口/人物图谱/记忆等）需要额外 DAO，本工程暂时不暴露，
 * 让模型看不到 = 不可能点到执行不了的工具。
 */
export function availableTools(): AiToolDefinition[] {
  const out: AiToolDefinition[] = [];
  out.push(new AiToolDefinition(TOOL_SEARCH_BOOKS,
    '按书名或作者搜索本地书架。留空则返回最近阅读的书。',
    objectSchema([
      ['query', propString('搜索关键词（书名/作者/来源名），留空列出最近阅读')],
      ['limit', propInt('最多返回多少本，调用方会封顶')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_GET_BOOK_DETAIL,
    '获取某本书的元数据和阅读进度；不给标识则用最近阅读的书。',
    objectSchema([
      ['bookUrl', propString('search_books 返回的准确书籍 URL/id')],
      ['bookName', propString('书名，bookUrl 缺失时使用')],
      ['bookAuthor', propString('作者')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_GET_READING_STATS,
    '获取本地阅读统计：累计阅读时长、书籍数量等。',
    objectSchema([], [])));
  out.push(new AiToolDefinition(TOOL_SEARCH_BOOKMARKS,
    '在书架范围内搜索书签和笔记（按正文/备注/书名/章节关键字）。',
    objectSchema([
      ['query', propString('书签正文、备注、书名或章节关键字')],
      ['bookName', propString('可选：限定书名')],
      ['limit', propInt('最多返回多少条，调用方会封顶')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_LIST_BOOK_CHAPTERS,
    '列出本地书架某本书的章节元数据。',
    objectSchema([
      ['bookUrl', propString('准确的书籍 URL/id')],
      ['bookName', propString('书名，bookUrl 缺失时使用')],
      ['query', propString('可选：章节标题关键字')],
      ['limit', propInt('最多返回多少章，调用方会封顶')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_GET_CHAPTER_CONTENT,
    '读取某章已缓存的正文（绝不联网下载）。',
    objectSchema([
      ['bookUrl', propString('准确的书籍 URL/id')],
      ['bookName', propString('书名')],
      ['chapterIndex', propInt('从 0 开始的章节下标')],
      ['maxChars', propInt('最多返回多少字，调用方会封顶')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_SAVE_AI_ARTIFACT,
    '把一段 AI 生成结果保存为本地 AI 产物。写入类操作，需要用户确认后执行。',
    objectSchema([
      ['title', propString('产物标题/说明')],
      ['content', propString('要保存的正文内容')],
      ['bookName', propString('可选：关联书名')]
    ], ['content'])));
  // ── 以下为补齐的上游工具（表/DAO 均已存在，接上即可用） ──
  out.push(new AiToolDefinition(TOOL_GET_CHAPTER_WINDOW,
    '一次读取某章及其前后相邻章的缓存正文，用于连续性检查。绝不联网下载。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')],
      ['bookName', propString('书名，bookUrl 缺失时使用')],
      ['chapterIndex', propInt('中心章节下标（从 0 开始），默认当前阅读章')],
      ['before', propInt('向前包含几章，调用方会封顶')],
      ['after', propInt('向后包含几章，调用方会封顶')],
      ['maxCharsPerChapter', propInt('每章最多返回多少字，调用方会封顶')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_SEARCH_CHAPTER_CONTENT,
    '按人物名/情节关键词/地点/短语搜索某本书的缓存章节正文。绝不联网下载。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')],
      ['bookName', propString('书名，bookUrl 缺失时使用')],
      ['query', propString('搜索关键词')],
      ['aroundChapterIndex', propInt('优先返回离该章最近的结果，默认当前阅读章')],
      ['limit', propInt('最多返回几章，调用方会封顶')],
      ['maxChars', propInt('每条摘录最多多少字，调用方会封顶')]
    ], ['query'])));
  out.push(new AiToolDefinition(TOOL_GET_AI_ARTIFACTS,
    '读取已保存的 AI 产物（如章节摘要）。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')],
      ['bookName', propString('书名，bookUrl 缺失时使用')],
      ['chapterIndex', propInt('可选：章节下标')],
      ['taskType', propString('可选：产物类型，如 summarize_chapter')],
      ['limit', propInt('最多返回几条，调用方会封顶')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_SEARCH_BOOK_CHARACTERS,
    '搜索某本书已保存的人物设定（姓名/别名/性格/简介）。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')],
      ['bookName', propString('书名，bookUrl 缺失时使用')],
      ['query', propString('人物名/别名/简介关键词，留空列出最近更新')],
      ['limit', propInt('最多返回几条，调用方会封顶')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_GET_CHARACTER_PROFILE,
    '取一个人物设定及其事件与关系；事件可按章节上限过滤，避免剧透。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')],
      ['bookName', propString('书名，bookUrl 缺失时使用')],
      ['characterId', propString('人物 id')],
      ['characterName', propString('id 缺失时用人物名或别名')],
      ['maxChapterIndex', propInt('只含该章及之前的事件')],
      ['limit', propInt('事件/关系最多返回几条')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_SEARCH_BOOK_KNOWLEDGE,
    '搜索某本书的世界观知识条目（规则/地点/势力/物品/术语/时间线/风格/主题）。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')],
      ['bookName', propString('书名，bookUrl 缺失时使用')],
      ['query', propString('标题/关键词/正文关键词，留空列出高优先级')],
      ['type', propString('可选：条目类型')],
      ['chapterIndex', propInt('只含覆盖该章的条目')],
      ['limit', propInt('最多返回几条，调用方会封顶')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_GET_BOOK_OUTLINE,
    '读取某本书的大纲节点（卷/篇章/章/场景），可按章节或节点类型过滤。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')],
      ['bookName', propString('书名，bookUrl 缺失时使用')],
      ['chapterIndex', propInt('可选：只返回覆盖该章的节点')],
      ['nodeType', propString('可选：节点类型，如 volume/arc/chapter/scene')],
      ['limit', propInt('最多返回几条，调用方会封顶')]
    ], [])));
  out.push(new AiToolDefinition(TOOL_RECALL_MEMORY,
    '回忆已保存的用户偏好/事实。conversationId 留空取全局记忆。',
    objectSchema([
      ['conversationId', propString('留空取全局记忆；传会话 id 取该会话的记忆')]
    ], [])));
  // ── 写入类（需用户确认，executeWrite 才落库） ──
  out.push(new AiToolDefinition(TOOL_SAVE_BOOK_CHARACTER_PROFILE,
    '保存或更新某本书的人物设定。写入类操作，需要用户确认后执行。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')], ['bookName', propString('书名')],
      ['id', propString('已有 id 时表示更新')], ['name', propString('人物名')],
      ['aliasesJson', propString('别名数组的 JSON 字符串')],
      ['tagsJson', propString('标签数组的 JSON 字符串')],
      ['role', propString('male_lead/female_lead/male_supporting/female_supporting')],
      ['personality', propString('性格描述')], ['summary', propString('简介')],
      ['confidence', propNum('置信度 0~1')]
    ], ['name'])));
  out.push(new AiToolDefinition(TOOL_SAVE_BOOK_CHARACTER_EVENT,
    '保存某个人物的事件/时间线条目。写入类操作，需要用户确认后执行。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')], ['bookName', propString('书名')],
      ['characterId', propString('人物 id')], ['characterName', propString('id 缺失时用人物名')],
      ['chapterIndex', propInt('事件所在章节下标')], ['chapterTitle', propString('章节标题')],
      ['eventTimeText', propString('故事内时间')], ['content', propString('事件内容')],
      ['importance', propInt('重要度')], ['evidenceJson', propString('证据数组 JSON 字符串')],
      ['confidence', propNum('置信度 0~1')]
    ], ['content'])));
  out.push(new AiToolDefinition(TOOL_SAVE_BOOK_CHARACTER_RELATION,
    '保存两个人物的有向关系。写入类操作，需要用户确认后执行。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')], ['bookName', propString('书名')],
      ['fromCharacterId', propString('起点人物 id')], ['fromCharacterName', propString('起点人物名')],
      ['toCharacterId', propString('终点人物 id')], ['toCharacterName', propString('终点人物名')],
      ['relationType', propString('关系类型，如 恋人/师徒/敌对')],
      ['summary', propString('关系说明')], ['attitude', propString('起点对终点的态度')],
      ['chapterIndex', propInt('关系确立章节')], ['evidenceJson', propString('证据数组 JSON 字符串')],
      ['confidence', propNum('置信度 0~1')]
    ], ['relationType'])));
  out.push(new AiToolDefinition(TOOL_SAVE_BOOK_KNOWLEDGE_ENTRY,
    '保存世界观知识条目（规则/地点/势力/物品/术语等）。写入类操作，需要用户确认后执行。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')], ['bookName', propString('书名')],
      ['type', propString('条目类型')], ['title', propString('条目标题')],
      ['keywordsJson', propString('触发关键词数组 JSON 字符串')],
      ['content', propString('条目内容')],
      ['scopeStartChapter', propInt('适用起始章')], ['scopeEndChapter', propInt('适用结束章')],
      ['priority', propInt('优先级')], ['evidenceJson', propString('证据数组 JSON 字符串')],
      ['confidence', propNum('置信度 0~1')]
    ], ['title', 'content'])));
  out.push(new AiToolDefinition(TOOL_SAVE_BOOK_OUTLINE_NODE,
    '保存书籍大纲节点（卷/篇章/章/场景）。写入类操作，需要用户确认后执行。',
    objectSchema([
      ['bookUrl', propString('准确书籍 URL/id')], ['bookName', propString('书名')],
      ['id', propString('已有 id 时表示更新')], ['parentId', propString('父节点 id')],
      ['nodeType', propString('book/volume/arc/chapter/scene')],
      ['title', propString('节点标题')], ['summary', propString('节点摘要')],
      ['startChapterIndex', propInt('覆盖起始章')], ['endChapterIndex', propInt('覆盖结束章')],
      ['order', propInt('同级排序')], ['confidence', propNum('置信度 0~1')]
    ], ['title'])));
  out.push(new AiToolDefinition(TOOL_SAVE_MEMORY,
    '保存一条长期记忆（用户偏好/事实）。写入类操作，需要用户确认后执行。',
    objectSchema([
      ['key', propString('记忆键，如 favorite_genre')],
      ['value', propString('要记住的内容')],
      ['conversationId', propString('留空为全局记忆')]
    ], ['key', 'value'])));
  out.push(new AiToolDefinition(TOOL_DELETE_MEMORY,
    '删除一条已保存的记忆。写入类操作，需要用户确认后执行。',
    objectSchema([
      ['key', propString('要删除的记忆键')],
      ['conversationId', propString('留空为全局记忆')]
    ], ['key'])));
  return out;
}

/** 工具名是否在本工程暴露（executor 也据此拒绝未知工具） */
export function isAvailableTool(name: string): boolean {
  const list: AiToolDefinition[] = availableTools();
  for (let i = 0; i < list.length; i++) {
    if (list[i].name === name) {
      return true;
    }
  }
  return false;
}

// ───────────────────────── 解析 / 序列化 ─────────────────────────

/**
 * 从响应 message 里解析 tool_calls 数组。兼容三种形态：
 *   · 标准 OpenAI：message.tool_calls = [{id,type:'function',function:{name,arguments}}]
 *   · 部分网关：message.tool_calls = [{id,name,arguments}]（少了 function 层）
 *   · tool_calls 是 JSON 字符串（少见的网关行为）
 * 脏数据跳过，不让一条坏调用毁掉整批。
 */
export function parseToolCalls(message: Record<string, ESObject>): AiToolCall[] {
  const out: AiToolCall[] = [];
  let raw: ESObject = message['tool_calls'];
  if (raw === null || raw === undefined) {
    return out;
  }
  if (typeof raw === 'string') {
    const parsed: Record<string, ESObject> | null = JsonUtils.parseObject(raw as string);
    raw = parsed === null ? null : (parsed as ESObject)['tool_calls'];
    if (raw === null || raw === undefined) {
      return out;
    }
  }
  if (!Array.isArray(raw)) {
    return out;
  }
  const arr: ESObject[] = raw as ESObject[];
  for (let i = 0; i < arr.length; i++) {
    const item: Record<string, ESObject> | null = JsonUtils.parseObject(
      JsonUtils.stringify(arr[i]));
    if (item === null) {
      continue;
    }
    const id: string = JsonUtils.getString(item, 'id', '') || ('call_' + i.toString());
    let name: string = JsonUtils.getString(item, 'name', '');
    let args: string = JsonUtils.getString(item, 'arguments', '');
    const fn: Record<string, ESObject> | null = JsonUtils.getObject(item, 'function');
    if (fn !== null) {
      const n: string = JsonUtils.getString(fn, 'name', '');
      const a: string = JsonUtils.getString(fn, 'arguments', '');
      if (n.length > 0) {
        name = n;
      }
      if (a.length > 0) {
        args = a;
      }
    }
    if (name.length === 0) {
      continue;
    }
    out.push(new AiToolCall(id, name, args.length > 0 ? args : '{}'));
  }
  return out;
}

/** 把工具定义数组序列化成 OpenAI tools JSON 片段（不含外层 []） */
export function toolsToJson(defs: AiToolDefinition[]): string {
  const items: string[] = [];
  for (let i = 0; i < defs.length; i++) {
    const d: AiToolDefinition = defs[i];
    items.push('{"type":"function","function":{"name":' + jsonQuote(d.name) +
      ',"description":' + jsonQuote(d.description) +
      ',"parameters":' + (d.parameters.length > 0 ? d.parameters : '{"type":"object","properties":{}}') +
      '}}');
  }
  return '[' + items.join(',') + ']';
}

/** 把一次工具调用序列化成 tool_calls 数组里的一个元素（assistant 消息回灌用） */
export function toolCallToJson(call: AiToolCall): string {
  return '{"id":' + jsonQuote(call.id) +
    ',"type":"function","function":{"name":' + jsonQuote(call.name) +
    ',"arguments":' + jsonQuote(call.arguments) + '}}';
}

/** 把一组工具调用序列化成完整 tool_calls 数组字符串（assistantWithTools 用） */
export function toolCallsToJson(calls: AiToolCall[]): string {
  const items: string[] = [];
  for (let i = 0; i < calls.length; i++) {
    items.push(toolCallToJson(calls[i]));
  }
  return '[' + items.join(',') + ']';
}

/**
 * 实参摘要：把 {"query":"斗破","limit":10} 变成 "query=斗破, limit=10"，
 * UI 确认卡片上给人看的，不是给模型看的。
 */
export function argsSummary(call: AiToolCall): string {
  if (call.arguments.length === 0) {
    return '';
  }
  const obj: Record<string, ESObject> | null = JsonUtils.parseObject(call.arguments);
  if (obj === null) {
    return call.arguments.length > 60 ? call.arguments.substring(0, 60) + '…' : call.arguments;
  }
  const parts: string[] = [];
  const keys: string[] = Object.keys(obj);
  for (let i = 0; i < keys.length; i++) {
    const v: ESObject = obj[keys[i]];
    let text: string;
    if (typeof v === 'string') {
      text = v as string;
    } else if (typeof v === 'number' || typeof v === 'boolean') {
      text = String(v);
    } else {
      text = JsonUtils.stringify(v);
    }
    if (text.length > 30) {
      text = text.substring(0, 30) + '…';
    }
    parts.push(keys[i] + '=' + text);
  }
  return parts.join(', ');
}
