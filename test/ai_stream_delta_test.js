/**
 * AI 真流式增量回调测试（provider 层）
 * 运行：node test/ai_stream_delta_test.js
 */
'use strict';
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS } = U;
const KIT_STUBS = {
  '@kit.NetworkKit': { http: {} },
  '@kit.ArkTS': { util: {} },
  '@kit.BasicServicesKit': { BusinessError: class {} },
  '@kit.ArkData': { relationalStore: {}, preferences: {} },
  '@kit.AbilityKit': { common: {} },
  '@kit.ArkUI': {},
  '@kit.CoreFileKit': {},
  '@kit.CryptoArchitectureKit': {},
};
const origLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (KIT_STUBS[request] !== undefined) return KIT_STUBS[request];
  return origLoad.apply(this, arguments);
};
const AP = loadEts(path.join(ETS, 'ai/AiProvider.ets'));
const { OpenAiCompatProvider, AiProviderConfig, AiHttpResult, ChatRequest } = AP;
const { PromptMessage, ChatRole } = loadEts(path.join(ETS, 'ai/PromptBuilder.ets'));

function makeConfig() {
  const cfg = new AiProviderConfig();
  cfg.id = 'p'; cfg.name = 'P'; cfg.baseUrl = 'https://api.test/v1'; cfg.apiKey = 'sk-test-123456789'; cfg.model = 'm';
  return cfg;
}
function ssePiece(text) {
  return 'data: ' + JSON.stringify({ choices: [{ delta: { content: text } }] }) + '\n\n';
}

async function main() {
  console.log('== 真流式增量回调 ==');
  const chunks = [
    ssePiece('你'), ssePiece('好'),
    'data: ' + JSON.stringify({ choices: [{ delta: { content: '世界' } }] }) + '\n\n',
    'data: [DONE]\n\n',
  ];
  const full = chunks.join('');
  let streamed = '';
  const transport = {
    async postJsonStream(url, body, headers, timeout, retry, onChunk) {
      for (const c of chunks) {
        streamed += c;
        onChunk(c);
      }
      const r = AiHttpResult.success(200, full, 12);
      return r;
    },
  };
  const provider = new OpenAiCompatProvider(makeConfig(), transport);
  const req = new ChatRequest();
  req.messages = [new PromptMessage(ChatRole.USER, 'hi')];
  const deltas = [];
  const resp = await provider.streamChat(req, (d) => deltas.push(d));
  eq(deltas.join(''), '你好世界', 'onDelta 按分块增量输出');
  eq(resp.text, '你好世界', '最终 ChatResponse 文本正确');
  eq(resp.streamed, true, 'streamed=true');

  console.log('== SSE 跨分块切割 ==');
  const splitChunks = [ssePiece('前半'), ssePiece('后半'), 'data: [DONE]\n\n'].join('').split('\n\n').map((s, i, a) => i < a.length - 1 ? s + '\n\n' : s);
  const raw = splitChunks.join('');
  // 每次只喂 3 个字符，模拟 TCP 碎片
  const tinyChunks = [];
  for (let i = 0; i < raw.length; i += 3) tinyChunks.push(raw.substring(i, i + 3));
  const deltas2 = [];
  const transport2 = {
    async postJsonStream(url, body, headers, timeout, retry, onChunk) {
      for (const c of tinyChunks) onChunk(c);
      return AiHttpResult.success(200, raw, 3);
    },
  };
  const provider2 = new OpenAiCompatProvider(makeConfig(), transport2);
  const resp2 = await provider2.streamChat(req, (d) => deltas2.push(d));
  eq(deltas2.join(''), '前半后半', '跨分块 SSE 不丢字');
  eq(resp2.text, '前半后半', '跨分块最终文本正确');

  console.log('== 无 postJsonStream 时回退 ==');
  let calledPlain = false;
  const fallbackTransport = {
    async postJson() {
      calledPlain = true;
      return AiHttpResult.success(200, JSON.stringify({ choices: [{ message: { content: '回退' } }] }), 1);
    },
  };
  const provider3 = new OpenAiCompatProvider(makeConfig(), fallbackTransport);
  const deltas3 = [];
  const resp3 = await provider3.streamChat(req, (d) => deltas3.push(d));
  ok(calledPlain, '回退调用 postJson');
  eq(deltas3.length, 0, '无流式传输时没有假增量');
  eq(resp3.text, '回退', '回退仍得到完整回复');

  U.finish();
}
main().catch((e) => { console.error(e); process.exit(1); });
