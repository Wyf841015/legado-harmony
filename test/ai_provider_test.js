/**
 * AiProvider 断言测试 —— 真源码转译后跑（协议组装 / 脱敏 / 解析 / 端到端）
 *
 * 运行：node test/ai_provider_test.js
 *
 * 覆盖重点（都是"会出事"的地方）：
 *   · API Key 不能出现在任何错误信息 / 日志摘要里（打码规则逐条断言）
 *   · 非 2xx 时抛的错必须带 provider 名 + 状态码 + 已脱敏片段
 *   · OpenAI 兼容协议的请求体 / 响应体 / SSE 分块解析
 *   · HTTP 走 AiHttpTransport 注入，不碰 @ohos.net.http（真机专属才 stub）
 */
'use strict';

const path = require('path');
const U = require('./ai_test_util');
const { eq, ok, le, throws, throwsAsync, loadEts, ETS, HTTP_STUB } = U;

const PB = loadEts(path.join(ETS, 'ai/PromptBuilder.ets'));
const AP = loadEts(path.join(ETS, 'ai/AiProvider.ets'));

const {
  AiProviderConfig, AiAuthType, AiProviderError, OpenAiCompatProvider, AiProviderFactory,
  HttpClientTransport,
  maskSecret, redactSecrets, errorSnippet, resolveEndpoint, authTypeFrom,
  AI_PROTOCOL_OPENAI_CHAT, DEFAULT_CHAT_PATH, REDACTED, ERROR_SNIPPET_MAX,
  AI_PROTOCOL_OPENAI_IMAGES, AI_REASONING_HIGH, AI_SERVICE_TYPE_IMAGE,
  AI_PROVIDER_PRESETS, applyAiProviderPreset,
} = AP;
const { PromptMessage, ChatRole } = PB;

console.log('载入模块：AiProvider ' + (typeof OpenAiCompatProvider === 'function' ? 'OK' : 'FAIL') +
  ' / PromptBuilder ' + (typeof PromptMessage === 'function' ? 'OK' : 'FAIL'));

/* ═══════════ 工具 ═══════════ */

const FAKE_KEY = 'sk-live-1234567890abcdefghijklmnop';

function makeConfig(overrides) {
  const cfg = new AiProviderConfig();
  cfg.id = 'p1';
  cfg.name = '测试提供方';
  cfg.baseUrl = 'https://api.example.com/v1';
  cfg.apiKey = FAKE_KEY;
  cfg.model = 'test-model';
  cfg.temperature = 0.7;
  cfg.maxTokens = 0;
  if (overrides) {
    Object.assign(cfg, overrides);
  }
  return cfg;
}

/** 假传输：记录调用，返回预设响应 */
function makeTransport(response) {
  const calls = [];
  return {
    calls,
    response,
    async postJson(url, body, headers, timeoutMs, retry) {
      calls.push({ url, body, headers, timeoutMs, retry });
      if (response instanceof Error) {
        throw response;
      }
      return response;
    },
  };
}

function okResult(code, body) {
  const r = new AP.AiHttpResult();
  r.ok = true;
  r.code = code;
  r.body = body;
  r.callTime = 12;
  return r;
}

function failResult(code, body, error) {
  const r = new AP.AiHttpResult();
  r.ok = false;
  r.code = code;
  r.body = body || '';
  r.error = error || '';
  r.callTime = 12;
  return r;
}

const CHAT_OK_BODY = JSON.stringify({
  id: 'chatcmpl-1',
  model: 'test-model-0613',
  choices: [{
    index: 0,
    finish_reason: 'stop',
    message: { role: 'assistant', content: '这是摘要。' },
  }],
  usage: { prompt_tokens: 120, completion_tokens: 30, total_tokens: 150 },
});

async function main() {

/* ═══════════════════════ 1. 密钥打码 ═══════════════════════ */
console.log('\n[1] maskSecret：密钥打码规则');
{
  eq(maskSecret(''), '', '空串 → 空串（不凭空造 ****）');
  eq(maskSecret('abc'), REDACTED, '3 位 → 整体打码');
  eq(maskSecret('abcdefgh'), REDACTED, '8 位（边界）→ 整体打码');
  eq(maskSecret('abcdefghi'), 'abcd' + REDACTED + 'fghi', '9 位 → 首4 + **** + 尾4');
  eq(maskSecret(FAKE_KEY), 'sk-l' + REDACTED + 'mnop', '32 位 key 只露首尾各 4 位');
  ok(maskSecret(FAKE_KEY).indexOf('1234567890') < 0, '中间段不泄漏');
  ok(maskSecret(FAKE_KEY).length < FAKE_KEY.length, '打码后明显变短');
  eq(maskSecret(FAKE_KEY), maskSecret(FAKE_KEY), '幂等（同样输入同样输出）');
  ok(maskSecret(FAKE_KEY) !== maskSecret('sk-live-9999999999abcdefghijklwxyz'), '不同 key 不同打码');
  eq(maskSecret('sk-live-9999999999abcdefghijklwxyz'), 'sk-l' + REDACTED + 'wxyz', '首尾各留 4 位');
}

/* ═══════════════════════ 2. 文本脱敏 ═══════════════════════ */
console.log('\n[2] redactSecrets：错误文本里的密钥一律抹掉');
{
  const text = 'request failed, key=' + FAKE_KEY + ' retry later';
  const out = redactSecrets(text, FAKE_KEY);
  ok(out.indexOf(FAKE_KEY) < 0, '原文里的 key 被抹掉');
  ok(out.indexOf(maskSecret(FAKE_KEY)) >= 0, '替换成打码形式');
  ok(out.indexOf('request failed') >= 0, '非密钥内容保留');

  const skOut = redactSecrets('bad sk-proj-abcdefghijklmn here', '');
  ok(skOut.indexOf('sk-proj-abcdefghijklmn') < 0, 'sk- 前缀密钥被抹');
  ok(skOut.indexOf('sk-' + REDACTED) >= 0, 'sk- 抹成 sk-****');

  const bearerOut = redactSecrets('Authorization: Bearer abcdef123456xyz', '');
  ok(bearerOut.indexOf('abcdef123456xyz') < 0, 'Bearer 令牌被抹');
  ok(bearerOut.indexOf('Bearer ' + REDACTED) >= 0, '保留 Bearer 前缀 + 打码');

  const jsonOut = redactSecrets('{"apiKey":"super-secret-value-123"}', '');
  ok(jsonOut.indexOf('super-secret-value-123') < 0, 'JSON 里的 apiKey 被抹');

  eq(redactSecrets('nothing to hide', FAKE_KEY), 'nothing to hide', '无密钥原样返回');
  eq(redactSecrets('', FAKE_KEY), '', '空串');
}

/* ═══════════════════════ 3. 错误片段 ═══════════════════════ */
console.log('\n[3] errorSnippet：压缩 + 脱敏 + 截断');
{
  eq(errorSnippet('a\nb\rc\td', '', 100), 'a b c d', '换行/制表符压成空格');
  eq(errorSnippet('  pad  ', '', 100), 'pad', '去首尾空白');
  const long = 'x'.repeat(500);
  const cut = errorSnippet(long, '', 20);
  eq(cut.length, 21, '截断长度 = 上限 + 省略号');
  eq(cut.charAt(20), '…', '末尾是省略号');
  eq(errorSnippet(long, '', 0).length, ERROR_SNIPPET_MAX + 1, 'maxLen=0 用默认上限');
  eq(errorSnippet('key=' + FAKE_KEY, FAKE_KEY, 200).indexOf(FAKE_KEY), -1, '先脱敏再返回');
  eq(errorSnippet('短文本', '', 100), '短文本', '不超长时原样');
}

/* ═══════════════════════ 4. URL 拼接 ═══════════════════════ */
console.log('\n[4] resolveEndpoint：baseUrl + chatPath');
{
  eq(resolveEndpoint('https://a.com/v1', '/chat/completions'), 'https://a.com/v1/chat/completions',
    '标准拼接');
  eq(resolveEndpoint('https://a.com/v1/', '/chat/completions'), 'https://a.com/v1/chat/completions',
    'baseUrl 尾斜杠被去掉');
  eq(resolveEndpoint('https://a.com/v1/', 'chat/completions'), 'https://a.com/v1/chat/completions',
    'path 无前导斜杠也补上');
  eq(resolveEndpoint('https://a.com', ''), 'https://a.com', '空 path → 只用 baseUrl');
  eq(resolveEndpoint('https://a.com/v1', 'https://b.com/x'), 'https://b.com/x',
    'path 是绝对 URL 时直接用它');
  eq(resolveEndpoint('http://127.0.0.1:11434/v1/', '/chat/completions'),
    'http://127.0.0.1:11434/v1/chat/completions', '本地 Ollama 场景');
  eq(resolveEndpoint('https://a.com/v1///', '/x'), 'https://a.com/v1/x', '多个尾斜杠都去掉');
}

/* ═══════════════════════ 5. 配置校验 ═══════════════════════ */
console.log('\n[5] AiProviderConfig.validate：缺什么说什么，且不泄漏密钥');
{
  eq(makeConfig().validate(), '', '完整配置 → 通过');
  eq(makeConfig({ baseUrl: '' }).validate(), 'baseUrl 未配置', '缺 baseUrl');
  ok(makeConfig({ baseUrl: 'api.example.com' }).validate().indexOf('http') >= 0,
    'baseUrl 缺协议头要报出来', makeConfig({ baseUrl: 'api.example.com' }).validate());
  ok(makeConfig({ apiKey: '' }).validate().indexOf('apiKey') >= 0, '缺 apiKey');
  eq(makeConfig({ apiKey: '', authType: AiAuthType.NONE }).validate(), '',
    'authType=none 时不需要 apiKey');
  eq(makeConfig({ model: '' }).validate(), 'model 未配置', '缺 model');
  ok(makeConfig({ apiKey: 'secret://kv/ai/key' }).validate().indexOf('密钥引用') >= 0,
    'secret:// 引用明确报不支持');
  ok(makeConfig({ baseUrl: '', apiKey: '' }).validate().indexOf(FAKE_KEY) < 0,
    '校验信息里不出现密钥（此处 key 为空）');
  ok(makeConfig({ model: '' }).validate().indexOf(FAKE_KEY) < 0, '校验信息里不出现密钥');

  // isHttpUrl
  eq(AiProviderConfig.isHttpUrl('http://x'), true, 'http:// 合法');
  eq(AiProviderConfig.isHttpUrl('HTTPS://x'), true, 'HTTPS:// 大小写无关');
  eq(AiProviderConfig.isHttpUrl('ftp://x'), false, 'ftp 不合法');
  eq(AiProviderConfig.isHttpUrl(''), false, '空串不合法');
}

/* ═══════════════════════ 6. 配置摘要与副本 ═══════════════════════ */
console.log('\n[6] describe / maskedApiKey / copy');
{
  const cfg = makeConfig();
  eq(cfg.maskedApiKey(), maskSecret(FAKE_KEY), 'maskedApiKey 与 maskSecret 一致');
  const desc = cfg.describe();
  ok(desc.indexOf(FAKE_KEY) < 0, 'describe 不含明文密钥');
  ok(desc.indexOf('测试提供方') >= 0, 'describe 含 provider 名');
  ok(desc.indexOf('test-model') >= 0, 'describe 含 model');

  const copy = cfg.copy();
  copy.model = 'other-model';
  copy.extraHeaders.set('x-test', '1');
  eq(cfg.model, 'test-model', 'copy 不改原对象');
  eq(cfg.extraHeaders.size, 0, 'copy 的 headers 是真副本');
  eq(copy.apiKey, FAKE_KEY, 'copy 保留密钥（内存内使用）');
  eq(authTypeFrom('NONE'), AiAuthType.NONE, 'authTypeFrom none');
  eq(authTypeFrom('header'), AiAuthType.HEADER, 'authTypeFrom header');
  eq(authTypeFrom('whatever'), AiAuthType.BEARER, '未知认证方式回落 bearer');
  eq(AI_PROTOCOL_OPENAI_CHAT, 'openai_chat', '协议标识字面值');
  eq(DEFAULT_CHAT_PATH, '/chat/completions', '默认 chat 路径');
}

/* ═══════════════════════ 7. 请求头组装 ═══════════════════════ */
console.log('\n[7] composeHeaders：三种认证方式');
{
  const bearer = OpenAiCompatProvider.composeHeaders(makeConfig());
  eq(bearer.get('authorization'), 'Bearer ' + FAKE_KEY, 'bearer 认证头');
  eq(bearer.get('content-type'), 'application/json; charset=utf-8', 'content-type');
  eq(bearer.get('accept'), 'application/json', 'accept');

  const none = OpenAiCompatProvider.composeHeaders(makeConfig({ authType: AiAuthType.NONE, apiKey: '' }));
  eq(none.has('authorization'), false, 'none 不加认证头');

  const header = OpenAiCompatProvider.composeHeaders(makeConfig({
    authType: AiAuthType.HEADER, apiKeyHeaderName: 'x-api-key',
  }));
  eq(header.get('x-api-key'), FAKE_KEY, '自定义头认证');
  eq(header.has('authorization'), false, '自定义头时不加 Bearer');

  const defaultHeaderName = OpenAiCompatProvider.composeHeaders(makeConfig({
    authType: AiAuthType.HEADER, apiKeyHeaderName: '',
  }));
  eq(defaultHeaderName.get('api-key'), FAKE_KEY, '头名为空时用 api-key 兜底');

  const extra = makeConfig();
  extra.extraHeaders.set('HTTP-Referer', 'https://legado.app');
  extra.extraHeaders.set('X-Title', 'legado');
  const withExtra = OpenAiCompatProvider.composeHeaders(extra);
  eq(withExtra.get('HTTP-Referer'), 'https://legado.app', '附加头 1');
  eq(withExtra.get('X-Title'), 'legado', '附加头 2');
}

/* ═══════════════════════ 8. 请求体组装 ═══════════════════════ */
console.log('\n[8] composeChatRequestBody：默认值 / 覆盖 / JSON 转义');
{
  const cfg = makeConfig();
  const req = new AP.ChatRequest();
  req.messages = [new PromptMessage(ChatRole.SYSTEM, '系统'), new PromptMessage(ChatRole.USER, '你好')];

  const body = JSON.parse(OpenAiCompatProvider.composeChatRequestBody(req, cfg, false, 'test-model'));
  eq(body.model, 'test-model', 'model 写入');
  eq(body.messages.length, 2, '两条消息');
  eq(body.messages[0].role, 'system', '第一条 role = system');
  eq(body.messages[0].content, '系统', '第一条内容');
  eq(body.messages[1].role, 'user', '第二条 role = user');
  eq(body.temperature, 0.7, 'temperature 取配置默认');
  eq(body.max_tokens, undefined, 'maxTokens=0 时不发该字段');
  eq(body.stream, undefined, '非流式不发 stream');
  eq(body.top_p, undefined, 'topP<0 不发');

  const req2 = new AP.ChatRequest();
  req2.messages = [new PromptMessage(ChatRole.ASSISTANT, 'hi')];
  req2.temperature = 0.1;
  req2.maxTokens = 512;
  req2.topP = 0.9;
  req2.stream = true;
  const body2 = JSON.parse(OpenAiCompatProvider.composeChatRequestBody(req2, cfg, true, 'm2'));
  eq(body2.temperature, 0.1, '请求级 temperature 覆盖配置');
  eq(body2.max_tokens, 512, '请求级 maxTokens');
  eq(body2.top_p, 0.9, 'topP 写入');
  eq(body2.stream, true, 'stream 写入');
  eq(body2.messages[0].role, 'assistant', 'assistant role');

  const cfgMax = makeConfig({ maxTokens: 2048 });
  const body3 = JSON.parse(OpenAiCompatProvider.composeChatRequestBody(req, cfgMax, false, 'test-model'));
  eq(body3.max_tokens, 2048, '配置级 maxTokens 兜底');

  // 转义
  eq(OpenAiCompatProvider.jsonString('a"b'), '"a\\"b"', '双引号转义');
  eq(OpenAiCompatProvider.jsonString('a\\b'), '"a\\\\b"', '反斜杠转义');
  eq(OpenAiCompatProvider.jsonString('a\nb'), '"a\\nb"', '换行转义');
  eq(OpenAiCompatProvider.jsonString('a\tb'), '"a\\tb"', '制表符转义');
  eq(OpenAiCompatProvider.jsonString('\u0001'), '"\\u0001"', '控制字符转义成 \\uXXXX');
  eq(OpenAiCompatProvider.jsonString('中文'), '"中文"', '中文不转义');
  eq(OpenAiCompatProvider.hex4(0x1f), '001f', 'hex4 补零');
  eq(OpenAiCompatProvider.hex4(0xabcd), 'abcd', 'hex4 普通值');
  eq(OpenAiCompatProvider.jsonNumber(0.5), '0.5', 'jsonNumber');
  eq(OpenAiCompatProvider.jsonNumber(NaN), '0', 'NaN 兜底成 0');

  // 转义后的 body 必须能被 JSON.parse 还原
  const tricky = new AP.ChatRequest();
  tricky.messages = [new PromptMessage(ChatRole.USER, '他说："换行\n也要转义" \\ 结束')];
  const trickyBody = OpenAiCompatProvider.composeChatRequestBody(tricky, cfg, false, 'm');
  const parsedBack = JSON.parse(trickyBody);
  eq(parsedBack.messages[0].content, '他说："换行\n也要转义" \\ 结束', '往返一致');
}

/* ═══════════════════════ 9. 非流式响应解析 ═══════════════════════ */
console.log('\n[9] parseChatResponse：正常 / 思考 / 数组内容 / usage');
{
  const r = OpenAiCompatProvider.parseChatResponse(CHAT_OK_BODY, '测试提供方', FAKE_KEY);
  eq(r.text, '这是摘要。', '正文');
  eq(r.model, 'test-model-0613', 'model');
  eq(r.finishReason, 'stop', 'finish_reason');
  eq(r.promptTokens, 120, 'prompt_tokens');
  eq(r.completionTokens, 30, 'completion_tokens');
  eq(r.totalTokens, 150, 'total_tokens');
  eq(r.hasText(), true, 'hasText');
  eq(r.streamed, false, '非流式');

  const reasoningBody = JSON.stringify({
    choices: [{ message: { content: '', reasoning_content: '我先想一想' } }],
  });
  const err1 = throws(() => OpenAiCompatProvider.parseChatResponse(reasoningBody, 'P', FAKE_KEY),
    '只有思考内容 → 抛错', /思考内容/);
  ok(err1 && err1.providerName === 'P', '错误带 provider 名');

  const arrayContentBody = JSON.stringify({
    choices: [{ message: { content: [{ type: 'text', text: '第一段' }, { type: 'text', text: '第二段' }] } }],
  });
  eq(OpenAiCompatProvider.parseChatResponse(arrayContentBody, 'P', FAKE_KEY).text, '第一段第二段',
    'content 是数组时拼接');

  const legacyBody = JSON.stringify({ choices: [{ text: '旧版 text 字段', finish_reason: 'length' }] });
  const legacy = OpenAiCompatProvider.parseChatResponse(legacyBody, 'P', FAKE_KEY);
  eq(legacy.text, '旧版 text 字段', '兼容旧 /completions 形状');
  eq(legacy.finishReason, 'length', 'finish_reason 透传');

  const noUsage = JSON.stringify({ choices: [{ message: { content: 'x' } }] });
  eq(OpenAiCompatProvider.parseChatResponse(noUsage, 'P', FAKE_KEY).totalTokens, 0, '无 usage → 0');

  throws(() => OpenAiCompatProvider.parseChatResponse('not json', 'P', FAKE_KEY),
    '非法 JSON → 抛错', /不是合法 JSON/);
  throws(() => OpenAiCompatProvider.parseChatResponse(JSON.stringify({ choices: [] }), 'P', FAKE_KEY),
    'choices 空 → 抛错', /choices 为空/);
  throws(() => OpenAiCompatProvider.parseChatResponse(
    JSON.stringify({ choices: [{ message: { content: '  ' } }] }), 'P', FAKE_KEY),
  '空白正文 → 抛错', /空内容/);
  throws(() => OpenAiCompatProvider.parseChatResponse('[]', 'P', FAKE_KEY),
    '顶层是数组 → 抛错', /不是合法 JSON/);
}

/* ═══════════════════════ 10. 服务端错误对象 ═══════════════════════ */
console.log('\n[10] extractApiError：{"error":{...}} 形状');
{
  const root = JSON.parse(JSON.stringify({
    error: { message: 'invalid api key', code: 'invalid_api_key' },
  }));
  eq(OpenAiCompatProvider.extractApiError(root), 'invalid api key', '取 message');
  eq(OpenAiCompatProvider.extractApiError({ error: { code: 'x' } }), 'x', '无 message 取 code');
  eq(OpenAiCompatProvider.extractApiError({ error: {} }), 'AI 提供方返回了错误对象',
    '空 error 对象给兜底文案');
  eq(OpenAiCompatProvider.extractApiError({ error: 'plain string error' }), 'plain string error',
    'error 是字符串');
  eq(OpenAiCompatProvider.extractApiError({ choices: [] }), '', '没有 error 返回空串');

  // 服务端把 key 回显在错误里时，必须被打码
  const echoKey = JSON.stringify({ error: { message: 'bad key ' + FAKE_KEY } });
  const err = throws(() => OpenAiCompatProvider.parseChatResponse(echoKey, 'P', FAKE_KEY),
    '服务端回显密钥 → 抛错', /bad key/);
  ok(err && err.message.indexOf(FAKE_KEY) < 0, '错误信息里没有明文密钥', err && err.message);
  ok(err && err.message.indexOf(maskSecret(FAKE_KEY)) >= 0, '错误信息里是打码后的密钥');
}

/* ═══════════════════════ 11. SSE 分帧 ═══════════════════════ */
console.log('\n[11] parseSseData：SSE 成帧规则');
{
  const simple = 'data: {"a":1}\n\ndata: {"a":2}\n\n';
  const out = OpenAiCompatProvider.parseSseData(simple);
  eq(out.length, 2, '两条载荷');
  eq(out[0], '{"a":1}', '载荷 1');
  eq(out[1], '{"a":2}', '载荷 2');

  const withDone = 'data: {"a":1}\n\ndata: [DONE]\n\ndata: {"a":2}\n\n';
  eq(OpenAiCompatProvider.parseSseData(withDone).length, 1, '[DONE] 之后不再取');

  const crlf = 'data: {"a":1}\r\n\r\ndata: {"a":2}\r\n\r\n';
  eq(OpenAiCompatProvider.parseSseData(crlf).length, 2, 'CRLF 换行');
  eq(OpenAiCompatProvider.parseSseData(crlf)[0], '{"a":1}', 'CRLF 载荷不带 \\r');

  const commented = ': keep-alive\n\ndata: {"a":1}\n\n';
  eq(OpenAiCompatProvider.parseSseData(commented).length, 1, '注释行被忽略');

  const multiLine = 'data: line1\ndata: line2\n\n';
  eq(OpenAiCompatProvider.parseSseData(multiLine)[0], 'line1\nline2', '同事件多行 data 拼接');

  const noTrailing = 'data: {"a":1}';
  eq(OpenAiCompatProvider.parseSseData(noTrailing).length, 1, '没有结尾空行也收尾');

  eq(OpenAiCompatProvider.parseSseData('').length, 0, '空 body');
  eq(OpenAiCompatProvider.parseSseData('event: ping\n\n').length, 0, '只有 event 行 → 无载荷');
  eq(OpenAiCompatProvider.parseSseData('data:   {"a":1}\n\n')[0], '{"a":1}', 'data: 后的空格被吃掉');
}

/* ═══════════════════════ 12. SSE 累加 ═══════════════════════ */
console.log('\n[12] parseSseResponse：分块累加成完整文本');
{
  const sse = [
    'data: ' + JSON.stringify({ model: 'sse-model', choices: [{ delta: { role: 'assistant' } }] }),
    '',
    'data: ' + JSON.stringify({ choices: [{ delta: { content: '第一' } }] }),
    '',
    'data: ' + JSON.stringify({ choices: [{ delta: { content: '段' } }] }),
    '',
    'data: ' + JSON.stringify({ choices: [{ delta: { content: '，第二段。' }, finish_reason: 'stop' }] }),
    '',
    'data: ' + JSON.stringify({ usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 } }),
    '',
    'data: [DONE]',
    '',
  ].join('\n');

  const r = OpenAiCompatProvider.parseSseResponse(sse, 'P', FAKE_KEY);
  eq(r.text, '第一段，第二段。', '分块拼成完整正文');
  eq(r.streamed, true, 'streamed 标记');
  eq(r.chunkCount, 3, '有正文的分块数 3');
  eq(r.model, 'sse-model', 'model 取自分块');
  eq(r.finishReason, 'stop', 'finish_reason');
  eq(r.promptTokens, 10, 'usage prompt');
  eq(r.completionTokens, 5, 'usage completion');
  eq(r.totalTokens, 15, 'usage total');

  const reasonSse = [
    'data: ' + JSON.stringify({ choices: [{ delta: { reasoning_content: '思考中' } }] }),
    '',
    'data: ' + JSON.stringify({ choices: [{ delta: { content: '答案' } }] }),
    '',
  ].join('\n');
  const r2 = OpenAiCompatProvider.parseSseResponse(reasonSse, 'P', FAKE_KEY);
  eq(r2.text, '答案', '正文');
  eq(r2.reasoning, '思考中', '思考内容单独收集');

  const errSse = 'data: ' + JSON.stringify({ error: { message: 'rate limited' } }) + '\n\n';
  throws(() => OpenAiCompatProvider.parseSseResponse(errSse, 'P', FAKE_KEY),
    '分块里带 error → 抛错', /rate limited/);

  throws(() => OpenAiCompatProvider.parseSseResponse('data: [DONE]\n\n', 'P', FAKE_KEY),
    '没有任何正文分块 → 抛错', /没有可用正文/);

  eq(OpenAiCompatProvider.parseSseResponse(
    'data: ' + JSON.stringify({ choices: [{ message: { content: '一次性给全' } }] }) + '\n\n',
    'P', FAKE_KEY).text, '一次性给全', '兼容分块里给 message 而非 delta');
}

/* ═══════════════════════ 13. 端到端（注入假传输） ═══════════════════════ */
console.log('\n[13] chat()：端到端（成功 / 非 2xx / 传输异常）');
{
  const cfg = makeConfig();
  const transport = makeTransport(okResult(200, CHAT_OK_BODY));
  const provider = new OpenAiCompatProvider(cfg, transport);

  const req = new AP.ChatRequest();
  req.messages = [new PromptMessage(ChatRole.USER, '帮我总结')];
  const resp = await provider.chat(req);

  eq(resp.text, '这是摘要。', '端到端正文');
  eq(transport.calls.length, 1, '只发一次请求');
  eq(transport.calls[0].url, 'https://api.example.com/v1/chat/completions', 'URL 正确');
  eq(transport.calls[0].timeoutMs, 60000, '超时取自配置');
  eq(transport.calls[0].headers.get('authorization'), 'Bearer ' + FAKE_KEY, '认证头带上');
  const sentBody = JSON.parse(transport.calls[0].body);
  eq(sentBody.model, 'test-model', 'body 里带 model');
  eq(sentBody.messages[0].content, '帮我总结', 'body 里带消息');
  eq(resp.rawBody, CHAT_OK_BODY, 'rawBody 保留原始响应');

  // 请求级 model 覆盖
  const transport2 = makeTransport(okResult(200, CHAT_OK_BODY));
  const p2 = new OpenAiCompatProvider(cfg, transport2);
  const req2 = new AP.ChatRequest();
  req2.messages = [new PromptMessage(ChatRole.USER, 'x')];
  req2.model = 'override-model';
  await p2.chat(req2);
  eq(JSON.parse(transport2.calls[0].body).model, 'override-model', '请求级 model 覆盖配置');

  // 非 2xx：provider 名 + 状态码 + 脱敏片段
  const failBody = JSON.stringify({ error: { message: 'Invalid key ' + FAKE_KEY } });
  const p3 = new OpenAiCompatProvider(makeConfig(), makeTransport(failResult(401, failBody)));
  const err = await throwsAsync(() => p3.chat(req), 'HTTP 401 → 抛 AiProviderError',
    /测试提供方[\s\S]*HTTP 401/);
  ok(err instanceof AiProviderError, '错误类型是 AiProviderError');
  eq(err.statusCode, 401, 'statusCode = 401');
  eq(err.providerName, '测试提供方', 'providerName');
  eq(err.stage, 'chat 请求', 'stage');
  ok(err.message.indexOf(FAKE_KEY) < 0, '错误信息不含明文密钥', err.message);
  ok(err.message.indexOf(maskSecret(FAKE_KEY)) >= 0, '错误信息里密钥已打码');
  ok(err.message.length < 400, '错误信息不会太长（已截断）', err.message.length);
  eq(err.isRetryable(), false, '401 不值得重试');

  const p429 = new OpenAiCompatProvider(makeConfig(), makeTransport(failResult(429, 'slow down')));
  const err429 = await throwsAsync(() => p429.chat(req), 'HTTP 429 → 抛错', /HTTP 429/);
  eq(err429.isRetryable(), true, '429 值得重试');

  const p500 = new OpenAiCompatProvider(makeConfig(), makeTransport(failResult(500, 'boom')));
  const err500 = await throwsAsync(() => p500.chat(req), 'HTTP 500 → 抛错', /HTTP 500/);
  eq(err500.isRetryable(), true, '5xx 值得重试');

  // 传输层直接抛（DNS / 超时）
  const p4 = new OpenAiCompatProvider(makeConfig(), makeTransport(new Error('timeout after 60s')));
  const err4 = await throwsAsync(() => p4.chat(req), '传输异常 → 抛 AiProviderError',
    /timeout after 60s/);
  eq(err4.statusCode, 0, '网络错误 statusCode = 0');
  eq(err4.isRetryable(), true, '网络错误值得重试');
  ok(err4.message.indexOf('网络/本地错误') >= 0, '错误类型标注为网络错误', err4.message);

  // 传输层抛的错里若带密钥，也要打码
  const p5 = new OpenAiCompatProvider(makeConfig(),
    makeTransport(new Error('proxy rejected Authorization: Bearer ' + FAKE_KEY)));
  const err5 = await throwsAsync(() => p5.chat(req), '传输异常含密钥 → 打码', /proxy rejected/);
  ok(err5.message.indexOf(FAKE_KEY) < 0, '打码掉传输层的密钥泄漏', err5.message);
}

/* ═══════════════════════ 14. 配置/请求校验的先手拦截 ═══════════════════════ */
console.log('\n[14] chat()：配置不全 / 消息为空 → 本地拦截');
{
  const bad = makeConfig({ baseUrl: '' });
  const p = new OpenAiCompatProvider(bad, makeTransport(okResult(200, CHAT_OK_BODY)));
  const req = new AP.ChatRequest();
  req.messages = [new PromptMessage(ChatRole.USER, 'x')];
  const err = await throwsAsync(() => p.chat(req), '缺 baseUrl → 抛错', /baseUrl 未配置/);
  eq(err.stage, '配置校验', 'stage = 配置校验');

  const p2 = new OpenAiCompatProvider(makeConfig(), makeTransport(okResult(200, CHAT_OK_BODY)));
  const emptyReq = new AP.ChatRequest();
  await throwsAsync(() => p2.chat(emptyReq), 'messages 为空 → 抛错', /messages 为空/);

  const noModel = makeConfig({ model: '' });
  const p3 = new OpenAiCompatProvider(noModel, makeTransport(okResult(200, CHAT_OK_BODY)));
  await throwsAsync(() => p3.chat(req), '缺 model → 配置校验先拦（model 未配置）', /model 未配置/);

  // 校验失败时不该发出请求
  const transport = makeTransport(okResult(200, CHAT_OK_BODY));
  const p4 = new OpenAiCompatProvider(makeConfig({ baseUrl: '' }), transport);
  try {
    await p4.chat(req);
  } catch (e) {
    // 预期
  }
  eq(transport.calls.length, 0, '校验失败不发网络请求');
}

/* ═══════════════════════ 15. 流式入口 ═══════════════════════ */
console.log('\n[15] streamChat()：发 stream=true，累加 SSE');
{
  const sseBody = [
    'data: ' + JSON.stringify({ choices: [{ delta: { content: '流式' } }] }),
    '',
    'data: ' + JSON.stringify({ choices: [{ delta: { content: '结果' } }] }),
    '',
    'data: [DONE]',
    '',
  ].join('\n');
  const transport = makeTransport(okResult(200, sseBody));
  const provider = new OpenAiCompatProvider(makeConfig(), transport);
  const req = new AP.ChatRequest();
  req.messages = [new PromptMessage(ChatRole.USER, '流式问')];

  const resp = await provider.streamChat(req);
  eq(resp.text, '流式结果', 'SSE 累加结果');
  eq(resp.streamed, true, 'streamed = true');
  eq(JSON.parse(transport.calls[0].body).stream, true, '请求体带 stream:true');

  // chat(stream=true) 与 streamChat 等价
  const transport2 = makeTransport(okResult(200, sseBody));
  const p2 = new OpenAiCompatProvider(makeConfig(), transport2);
  const req2 = new AP.ChatRequest();
  req2.messages = [new PromptMessage(ChatRole.USER, 'x')];
  req2.stream = true;
  eq((await p2.chat(req2)).text, '流式结果', 'chat(stream=true) 走同样的解析');

  // 流式路径下的非 2xx：错误阶段文案要区分
  const p3 = new OpenAiCompatProvider(makeConfig(), makeTransport(failResult(503, 'unavailable')));
  const err = await throwsAsync(() => p3.streamChat(req), '流式 503 → 抛错', /HTTP 503/);
  eq(err.stage, 'chat 流式请求', '流式阶段名');
}

/* ═══════════════════════ 16. HttpClientTransport（真代码 + stub HttpClient） ═══════════════════════ */
console.log('\n[16] HttpClientTransport：把配置接进 net/HttpClient');
{
  HTTP_STUB.HttpClient.calls.length = 0;
  HTTP_STUB.HttpClient.next = { ok: true, code: 200, body: '{"ok":1}', error: '', callTime: 33 };
  const transport = new HttpClientTransport();
  const headers = new Map();
  headers.set('authorization', 'Bearer x');
  const res = await transport.postJson('https://a.com/v1/chat/completions', '{"m":1}', headers, 5000, 2);

  eq(res.ok, true, 'ok 透传');
  eq(res.code, 200, 'code 透传');
  eq(res.body, '{"ok":1}', 'body 透传');
  eq(res.callTime, 33, 'callTime 透传');
  const sent = HTTP_STUB.HttpClient.calls[0];
  eq(sent.url, 'https://a.com/v1/chat/completions', 'URL 透传');
  eq(sent.method, 'POST', '方法是 POST');
  eq(sent.body, '{"m":1}', 'body 透传');
  eq(sent.readTimeout, 5000, 'readTimeout 来自配置');
  eq(sent.connectTimeout, 5000, 'connectTimeout 来自配置');
  eq(sent.retry, 2, 'retry 来自配置');
  eq(sent.useCookie, false, '不污染 cookie 域');
  eq(sent.headers.get('authorization'), 'Bearer x', '请求头透传');

  HTTP_STUB.HttpClient.next = { ok: false, code: 400, body: '', error: 'bad request', callTime: 5 };
  const res2 = await transport.postJson('https://a.com', '', new Map(), 1000, 0);
  eq(res2.ok, false, '失败透传');
  eq(res2.code, 400, '失败 code');
  eq(res2.error, 'bad request', '失败原因透传');

  HTTP_STUB.HttpClient.next = { ok: false, code: 0, body: '', error: '', callTime: 1 };
  const res3 = await transport.postJson('https://a.com', '', new Map(), 1000, 0);
  eq(res3.error, 'HTTP 0', 'error 为空时兜底成 HTTP <code>');
  HTTP_STUB.HttpClient.next = null;
}

/* ═══════════════════════ 17. 工厂 ═══════════════════════ */
console.log('\n[17] AiProviderFactory.create');
{
  const p = AiProviderFactory.create(makeConfig(), makeTransport(okResult(200, CHAT_OK_BODY)));
  eq(typeof p.chat, 'function', '返回对象有 chat 方法');
  ok(p instanceof OpenAiCompatProvider, '默认实现是 OpenAiCompatProvider');
  const cfg = p.getConfig();
  eq(cfg.name, '测试提供方', 'getConfig 返回配置');
  cfg.name = 'changed';
  eq(p.getConfig().name, '测试提供方', 'getConfig 返回副本');
}

/* ═══════════════════════ 18. 模型列表 / 测试连接（P1-9） ═══════════════════════ */
console.log('\n[18] fetchModels / testConnection / 预设');
{
  const body = JSON.stringify({
    data: [
      { id: 'deepseek-chat', display_name: 'DeepSeek Chat', context_window: 65536, max_tokens: 8192 },
      { id: 'deepseek-reasoner', name: 'R1' },
      { id: '' },
      'plain-model',
    ],
  });
  const models = OpenAiCompatProvider.parseModelsResponse(body, FAKE_KEY);
  eq(models.length, 3, '脏项被跳过');
  eq(models[0].name, 'DeepSeek Chat', 'display_name 优先');
  eq(models[0].contextWindow, 65536, 'context_window 解析');
  eq(models[0].maxOutputTokens, 8192, 'max_tokens 解析');
  eq(models[2].id, 'plain-model', '字符串数组项兼容');
  ok(JSON.stringify(models).indexOf(FAKE_KEY) < 0, '解析结果不含密钥');

  const cfg = makeConfig({ name: 'DeepSeek', modelsUrl: 'https://api.deepseek.com/models' });
  eq(OpenAiCompatProvider.resolveModelsUrl(cfg), 'https://api.deepseek.com/models', '默认 modelsPath 不盖掉 modelsUrl');
  cfg.modelsPath = '/v1/list';
  eq(OpenAiCompatProvider.resolveModelsUrl(cfg), 'https://api.example.com/v1/v1/list', '自定义 modelsPath 优先');

  const calls = [];
  const transport = {
    async postJson() { throw new Error('不该走 postJson'); },
    async getJson(url, headers) {
      calls.push({ url, headers });
      return okResult(200, body);
    },
  };
  const provider = new OpenAiCompatProvider(makeConfig({ modelsPath: '' }), transport);
  const fetched = await provider.fetchModels();
  eq(fetched.length, 3, 'fetchModels 拿到 3 条');
  eq(calls[0].url, 'https://api.example.com/v1/models', 'GET 默认 /models');
  eq(calls[0].headers.get('authorization'), 'Bearer ' + FAKE_KEY, 'GET 带认证头');
  const tested = await provider.testConnection();
  eq(tested.ok, true, 'testConnection 成功');
  eq(tested.modelCount, 3, 'testConnection 报模型数');
  ok(tested.message.indexOf('共找到 3 个模型') >= 0, '成功文案与上游一致');

  const failing = await new OpenAiCompatProvider(makeConfig(), {
    async postJson() { throw new Error('no'); },
    async getJson() { return { ok: false, code: 401, body: '{"error":{"message":"bad key"}}', error: '' }; },
  }).testConnection();
  eq(failing.ok, false, '401 判失败');
  ok(failing.message.indexOf('AI 连接测试失败') === 0, '失败文案前缀');
  ok(failing.message.indexOf(FAKE_KEY) < 0, '失败文案不含密钥');

  const presetCfg = new AiProviderConfig();
  eq(applyAiProviderPreset(presetCfg, 'deepseek'), true, 'DeepSeek 预设存在');
  eq(presetCfg.baseUrl, 'https://api.deepseek.com', '预设填 baseUrl');
  eq(presetCfg.modelsUrl, 'https://api.deepseek.com/models', '预设填 modelsUrl');
  eq(applyAiProviderPreset(presetCfg, 'not_exist'), false, '未知预设拒绝');

  const imageCfg = makeConfig({ serviceType: AI_SERVICE_TYPE_IMAGE, protocol: AI_PROTOCOL_OPENAI_IMAGES });
  ok(imageCfg.validate().indexOf('图像生成') >= 0, '图像服务商明确拒绝文本调用');
}

/* ═══════════════════════ 19. 推理参数与自定义头（P1-9） ═══════════════════════ */
console.log('\n[19] 推理参数 / 自定义头');
{
  const cfg = makeConfig({ reasoningLevel: AI_REASONING_HIGH, topP: 0.9 });
  cfg.extraHeaders.set('HTTP-Referer', 'https://example.com');
  const body = JSON.parse(OpenAiCompatProvider.composeChatRequestBody(
    Object.assign(new AP.ChatRequest(), { messages: [new PromptMessage(ChatRole.USER, 'hi')] }),
    cfg, false, 'test-model'));
  eq(body.reasoning_effort, 'high', '推理档位进请求体');
  eq(body.top_p, 0.9, '配置级 top_p 生效');
  const headers = OpenAiCompatProvider.composeHeaders(cfg);
  eq(headers.get('HTTP-Referer'), 'https://example.com', '自定义头透传');
  const mimo = makeConfig({ id: 'mimo-provider', reasoningLevel: AI_REASONING_HIGH });
  const mimoBody = JSON.parse(OpenAiCompatProvider.composeChatRequestBody(
    Object.assign(new AP.ChatRequest(), { messages: [new PromptMessage(ChatRole.USER, 'hi')] }),
    mimo, false, 'test-model'));
  eq(mimoBody.reasoning_effort, undefined, 'MiMo 不发 reasoning_effort');
}

/* ═══════════ 20. P2-12 消息操作 / 关于保存日志（源码接线 + 解析） ═══════════ */
console.log('\n[20] P2-12 AI 消息与关于页');
{
  const fs = require('fs');
  const vmSrc = fs.readFileSync(path.join(ETS, 'viewmodel/AiChatViewModel.ets'), 'utf8');
  const pageSrc = fs.readFileSync(path.join(ETS, 'pages/AiChatPage.ets'), 'utf8');
  const aboutSrc = fs.readFileSync(path.join(ETS, 'pages/AboutPage.ets'), 'utf8');
  const daoSrc = fs.readFileSync(path.join(ETS, 'data/dao/AiChatDao.ets'), 'utf8');

  ok(vmSrc.indexOf('reasoningOfParts(') > 0, 'VM 解析 reasoning 分段');
  ok(vmSrc.indexOf('export async function regenerateMessage') < 0
    && vmSrc.indexOf('async regenerateMessage(') > 0, 'VM 有重新生成方法');
  ok(vmSrc.indexOf('unselectBranches(parent.id)') > 0, '重新生成保留旧分支');
  ok(vmSrc.indexOf('async renameConversation(') > 0, 'VM 有重命名方法');
  ok(vmSrc.indexOf('visibleConversations()') > 0, 'VM 有会话搜索过滤');
  ok(daoSrc.indexOf('byConversationSelected(') > 0, 'DAO 只加载选中分支');

  ok(pageSrc.indexOf('this.copyText(b.text)') > 0, '消息气泡有复制入口');
  ok(pageSrc.indexOf('this.vm.regenerateMessage(b.id)') > 0, '消息气泡有重新生成入口');
  ok(pageSrc.indexOf('展开思考过程') > 0, '思考过程可展开');
  ok(pageSrc.indexOf('conversationSearchBar()') > 0, '会话列表有搜索框');
  ok(pageSrc.indexOf('this.vm.renameConversation(id, title)') > 0, '会话可重命名');

  ok(aboutSrc.indexOf('private async saveLog()') > 0, '关于页有保存日志方法');
  ok(aboutSrc.indexOf('DocumentViewPicker') > 0, '日志走文档选择器落盘');
  ok(aboutSrc.indexOf("'保存日志'") > 0, '关于页有保存日志入口');

  // reasoning_content 必须能从 OpenAI 兼容响应里解析出来（上游 reasoning 轨迹的数据源）
  const withReasoning = OpenAiCompatProvider.parseChatResponse(JSON.stringify({
    choices: [{ message: { role: 'assistant', content: '答案', reasoning_content: '先想一步' } }]
  }), 'test', FAKE_KEY);
  eq(withReasoning.text, '答案', '正文解析');
  eq(withReasoning.reasoning, '先想一步', '思考内容解析');
}

}

main().then(() => U.finish(), U.guard);
