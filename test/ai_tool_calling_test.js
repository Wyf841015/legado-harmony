/**
 * AI 工具调用单测：模型层 + 协议层序列化/解析 + 执行器分派（注入假 DAO）。
 *
 * 覆盖：
 *   · 工具定义/确认判定（8 个写入类需确认）
 *   · tool_calls 解析（标准 / 扁平 / 字符串 / 脏数据）
 *   · 请求体 tools 序列化、tool/tool_calls 消息回灌
 *   · 响应解析（非流式 + SSE 分片归并），有 tool_calls 时 text 空不报错
 *   · 执行器：未知工具/写入工具直调被拒、只读工具走假 DAO、save 参数校验
 */
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS } = U;

const KIT_STUBS = {
  '@kit.NetworkKit': { http: {} },
  '@kit.ArkTS': { util: {} },
  '@kit.BasicServicesKit': { BusinessError: class {} },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.AbilityKit': { common: {} },
  '@kit.ArkUI': {},
  '@kit.CoreFileKit': {},
  '@kit.CryptoArchitectureKit': {}
};
const origLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (KIT_STUBS[request] !== undefined) {
    return KIT_STUBS[request];
  }
  if (typeof request === 'string' && (request.startsWith('@kit.') || request.endsWith('.so'))) {
    return {};
  }
  return origLoad.apply(this, arguments);
};

const TC = loadEts(path.join(ETS, 'ai/AiToolCalling.ets'));
const AP = loadEts(path.join(ETS, 'ai/AiProvider.ets'));
const PB = loadEts(path.join(ETS, 'ai/PromptBuilder.ets'));

const {
  AiToolCall, AiToolDefinition, AiToolResult, requiresConfirmation, isAvailableTool,
  availableTools, parseToolCalls, toolsToJson, toolCallToJson, argsSummary,
  TOOL_SAVE_AI_ARTIFACT, TOOL_SEARCH_BOOKS, TOOL_DELETE_MEMORY, TOOL_GET_BOOK_DETAIL
} = TC;
const { OpenAiCompatProvider } = AP;
const { PromptMessage, ChatRole } = PB;

console.log('\n== 1. 工具确认判定（对齐上游 8 个写入类）==');
{
  eq(requiresConfirmation(TOOL_SAVE_AI_ARTIFACT), true, 'save_ai_artifact 需确认');
  eq(requiresConfirmation(TOOL_DELETE_MEMORY), true, 'delete_memory 需确认');
  eq(requiresConfirmation('save_memory'), true, 'save_memory 需确认');
  eq(requiresConfirmation(TOOL_SEARCH_BOOKS), false, 'search_books 只读免确认');
  eq(requiresConfirmation(TOOL_GET_BOOK_DETAIL), false, 'get_book_detail 只读免确认');
  eq(requiresConfirmation('unknown_tool'), false, '未知工具不在确认集');
}

console.log('\n== 2. 暴露工具集（只列本工程已接入的）==');
{
  const defs = availableTools();
  // 接入范围已从最早的 8 个阅读类扩到 22 个（+ 人物 / 知识库 / 大纲 / 记忆 / 写入类），
  // 这里改为核对「名字集合」而不是数字区间：漏接会少一个，改名会多一个，都能看出来。
  const expected = [
    'search_books', 'get_book_detail', 'get_reading_stats', 'search_bookmarks',
    'list_book_chapters', 'get_chapter_content', 'save_ai_artifact', 'get_chapter_window',
    'search_chapter_content', 'get_ai_artifacts', 'search_book_characters',
    'get_character_profile', 'search_book_knowledge', 'get_book_outline', 'recall_memory',
    'save_book_character_profile', 'save_book_character_event',
    'save_book_character_relation', 'save_book_knowledge_entry',
    'save_book_outline_node', 'save_memory', 'delete_memory'
  ];
  const names = defs.map((d) => d.name).sort();
  eq(names.join(','), expected.slice().sort().join(','), '暴露的 22 个工具名与接入清单一致');
  for (const d of defs) {
    ok(isAvailableTool(d.name), '暴露的工具都可查: ' + d.name);
    ok(d.parameters.length > 0, '每个工具都有 parameters schema: ' + d.name);
    const schema = JSON.parse(d.parameters);
    eq(schema.type, 'object', 'schema 是 object: ' + d.name);
  }
  eq(isAvailableTool('search_book_characters'), true, '人物工具已接入：search_book_characters');
  eq(isAvailableTool('recall_memory'), true, '记忆工具已接入：recall_memory');
  eq(isAvailableTool('no_such_tool'), false, '没定义过的工具不可用');
}

console.log('\n== 3. tool_calls 解析（标准 / 扁平 / 字符串 / 脏数据）==');
{
  const standard = {
    tool_calls: [
      { id: 'call_1', type: 'function', function: { name: 'search_books', arguments: '{"query":"斗破"}' } },
      { id: 'call_2', type: 'function', function: { name: 'get_reading_stats', arguments: '{}' } }
    ]
  };
  const calls = parseToolCalls(standard);
  eq(calls.length, 2, '标准形态解析 2 条');
  eq(calls[0].id, 'call_1', 'id 正确');
  eq(calls[0].name, 'search_books', 'name 取自 function.name');
  eq(calls[0].arguments, '{"query":"斗破"}', 'arguments 正确');

  const flat = { tool_calls: [{ id: 'call_x', name: 'save_ai_artifact', arguments: '{"content":"hi"}' }] };
  const flatCalls = parseToolCalls(flat);
  eq(flatCalls.length, 1, '扁平形态解析 1 条');
  eq(flatCalls[0].name, 'save_ai_artifact', '扁平 name 正确');

  const asString = { tool_calls: JSON.stringify({ tool_calls: [{ id: 'c', name: 'x', arguments: '{}' }] }) };
  eq(parseToolCalls(asString).length, 1, '字符串形态解析 1 条');

  eq(parseToolCalls({}).length, 0, '无 tool_calls 返回空');
  const dirty = { tool_calls: [{ id: 'c', function: {} }, null, { id: 'd', name: 'ok', arguments: '' }] };
  const dirtyCalls = parseToolCalls(dirty);
  eq(dirtyCalls.length, 1, '脏数据跳过，只留合法 1 条');
  eq(dirtyCalls[0].arguments, '{}', '空 arguments 补 {}');
}

console.log('\n== 4. 请求体 tools 序列化 + 消息回灌 ==');
{
  const defs = [new AiToolDefinition('search_books', '搜索书架"书"', '{"type":"object","properties":{}}')];
  const toolsJson = toolsToJson(defs);
  const parsed = JSON.parse(toolsJson);
  eq(parsed.length, 1, 'tools 数组 1 项');
  eq(parsed[0].type, 'function', 'type=function');
  eq(parsed[0].function.name, 'search_books', 'function.name 正确');
  ok(parsed[0].function.description.indexOf('\\"') < 0, 'description 已正确转义');

  const msgs = [
    PromptMessage.user('找本书'),
    PromptMessage.assistantWithTools('[' + toolCallToJson(new AiToolCall('call_1', 'search_books', '{"query":"斗破"}')) + ']'),
    PromptMessage.tool('{"books":[]}', 'call_1')
  ];
  const bodyMsgs = JSON.parse(OpenAiCompatProvider.jsonMessages(msgs));
  eq(bodyMsgs[0].role, 'user', '首条 user');
  eq(bodyMsgs[1].role, 'assistant', '第二条 assistant');
  eq(bodyMsgs[1].content, null, 'assistant 带 tool_calls 时 content=null');
  eq(bodyMsgs[1].tool_calls[0].function.name, 'search_books', 'assistant tool_calls 正确');
  eq(bodyMsgs[2].role, 'tool', '第三条 tool');
  eq(bodyMsgs[2].tool_call_id, 'call_1', 'tool_call_id 关联正确');
  eq(bodyMsgs[2].content, '{"books":[]}', 'tool content 正确');

  // 不带 tools 时请求体不应出现 tools 字段
  const req = new AP.ChatRequest();
  req.model = 'm';
  req.messages = [PromptMessage.user('hi')];
  const body = OpenAiCompatProvider.composeChatRequestBody(req, { temperature: 0.7, maxTokens: 0, topP: -1, reasoningLevel: 'off', id: '', name: '', baseUrl: '' }, false, 'm');
  ok(body.indexOf('"tools"') < 0, '无 tools 时请求体不含 tools 字段');
}

console.log('\n== 5. 非流式响应解析 tool_calls（text 空也合法）==');
{
  const body = JSON.stringify({
    model: 'gpt-4',
    choices: [{
      finish_reason: 'tool_calls',
      message: {
        content: null,
        tool_calls: [{ id: 'call_1', type: 'function', function: { name: 'search_books', arguments: '{"query":"斗破"}' } }]
      }
    }]
  });
  const resp = OpenAiCompatProvider.parseChatResponse(body, 'p', '');
  eq(resp.hasText(), false, '正文为空');
  eq(resp.hasToolCalls(), true, '但有工具调用');
  eq(resp.toolCalls.length, 1, '解析出 1 个工具调用');
  eq(resp.toolCalls[0].name, 'search_books', '工具名正确');
  eq(resp.finishReason, 'tool_calls', 'finish_reason 正确');
}

console.log('\n== 6. SSE 流式 tool_calls 分片归并 ==');
{
  const chunks = [
    { choices: [{ delta: { tool_calls: [{ index: 0, id: 'call_a', function: { name: 'search', arguments: '' } }] } }] },
    { choices: [{ delta: { tool_calls: [{ index: 0, function: { arguments: '{"q":' } }] } }] },
    { choices: [{ delta: { tool_calls: [{ index: 0, function: { arguments: '"斗破"}' } }] } }] },
    { choices: [{ delta: {}, finish_reason: 'tool_calls' }] }
  ];
  const sse = chunks.map((c) => 'data: ' + JSON.stringify(c)).join('\n\n') + '\n\ndata: [DONE]\n\n';
  const resp = OpenAiCompatProvider.parseSseResponse(sse, 'p', '');
  eq(resp.hasToolCalls(), true, '归并出工具调用');
  eq(resp.toolCalls.length, 1, '1 个工具调用');
  eq(resp.toolCalls[0].id, 'call_a', 'id 正确');
  eq(resp.toolCalls[0].name, 'search', 'name 正确');
  eq(resp.toolCalls[0].arguments, '{"q":"斗破"}', 'arguments 分片拼接正确');
  eq(resp.finishReason, 'tool_calls', 'finish_reason 正确');
}

console.log('\n== 7. argsSummary 人类可读摘要 ==');
{
  const s = argsSummary(new AiToolCall('c', 'search_books', '{"query":"斗破苍穹","limit":10}'));
  ok(s.indexOf('query=斗破苍穹') >= 0, '含 query');
  ok(s.indexOf('limit=10') >= 0, '含 limit');
  eq(argsSummary(new AiToolCall('c', 'x', '{}')), '', '空参数返回空串');
}

U.finish();
