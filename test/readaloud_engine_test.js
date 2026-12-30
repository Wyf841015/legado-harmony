/**
 * TtsEngine / SpeechCache / ReadAloudController 断言测试
 *
 * 运行：
 *   node test/readaloud_engine_test.js
 *
 * 为什么这三个能测：朗读链路里凡是「会算错」的部分（模板替换、语速换算、base64 解码、
 * 缓存 key、状态机推进、预取时机）都被抽成了不碰 @kit 的普通 class，
 * 播放器（AudioSink）、引擎传输（TtsTransport）、章节来源（ReadAloudChapterSource）、
 * 缓存后端（SpeechCacheStore）全部是注入接口，所以这里用假实现就能跑完整流程。
 *
 * 覆盖：
 *   [A] HttpTtsEngine 请求构建：{{speakText}}/{{speakSpeed}}/{{speakSpeedTimes}} 替换、
 *       语速换算、header（JSON 与多行两种写法）、POST body
 *   [B] HttpTtsEngine 响应解码：裸音频 / JSON+base64 / 状态码 / 空响应 / 网络错误
 *   [C] CloudTtsEngine：OpenAI JSON、Azure SSML、通用 JSON 的请求与解码
 *   [D] SpeechCache：key 稳定性、字段隔离（不撞车）、读写清空、统计
 *   [E] ReadAloudController：播放/暂停/停止/上下段、70% 预取、预取命中、章节衔接、
 *       空章跳过、错误上报、代次校验（stop/pause 之后飞行中的结果必须作废）
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 模块加载器 ═══════════ */

const cache = new Map();

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const fn = new Function('exports', 'module', 'require', transpile(file));
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

const ENGINE = loadEts(path.join(ETS, 'readaloud', 'TtsEngine.ets'));
const IMPORT = loadEts(path.join(ETS, 'readaloud', 'AndroidTtsImport.ets'));
const CACHE = loadEts(path.join(ETS, 'readaloud', 'SpeechCache.ets'));
const CTRL = loadEts(path.join(ETS, 'readaloud', 'ReadAloudController.ets'));

/* ═══════════ 断言框架 ═══════════ */

let pass = 0;
let fail = 0;

function ok(cond, name) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  ✗ ' + name);
  }
}

function eq(actual, expected, name) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    pass++;
  } else {
    fail++;
    console.log(`  ✗ ${name}\n      实际: ${a}\n      期望: ${e}`);
  }
}

function bytesOf(buffer) {
  return Array.from(new Uint8Array(buffer));
}

function textOf(buffer) {
  return Buffer.from(new Uint8Array(buffer)).toString('utf8');
}

/** 等异步链跑完（控制器内部有 fire-and-forget 的推进） */
function settle(ms) {
  return new Promise((r) => setTimeout(r, ms === undefined ? 8 : ms));
}

function throwsWith(fn, fragment, name) {
  try {
    fn();
    ok(false, name + '（没有抛异常）');
  } catch (e) {
    const msg = `${e && e.message ? e.message : e}`;
    ok(msg.indexOf(fragment) >= 0, `${name}（消息含「${fragment}」，实际: ${msg}）`);
  }
}

/* ═══════════ 假实现 ═══════════ */

/** 假传输：记录请求，按 handler 返回响应 */
class FakeTransport {
  constructor() {
    this.requests = [];
    this.handler = () => ENGINE_TTS.OK;
  }

  async send(request) {
    this.requests.push(request);
    return this.handler(request);
  }
}

const ENGINE_TTS = {
  OK: resp({ bytes: new Uint8Array([1, 2, 3]), contentType: 'audio/mpeg' }),
  json: (text) => resp({ text, contentType: 'application/json' }),
};

function resp(parts) {
  const r = new ENGINE.TtsHttpResponse();
  r.statusCode = parts.statusCode === undefined ? 200 : parts.statusCode;
  r.ok = parts.ok === undefined ? r.statusCode >= 200 && r.statusCode < 300 : parts.ok;
  r.bytes = parts.bytes === undefined ? new Uint8Array(0) : parts.bytes;
  r.text = parts.text === undefined ? '' : parts.text;
  r.contentType = parts.contentType === undefined ? '' : parts.contentType;
  r.error = parts.error === undefined ? '' : parts.error;
  return r;
}

function httpProfile(overrides) {
  const p = new ENGINE.HttpTtsProfile();
  p.engineKey = 'httpTts:1';
  p.name = '测试源';
  p.urlTemplate = 'https://tts.test/say?text={{speakText}}&speed={{speakSpeed}}';
  const o = overrides || {};
  Object.keys(o).forEach((k) => {
    p[k] = o[k];
  });
  return p;
}

function cloudProfile(overrides) {
  const p = new ENGINE.CloudTtsProfile();
  p.engineKey = 'cloud:1';
  p.name = '测试云';
  p.baseUrl = 'https://api.test/v1/';
  p.apiKey = 'sk-test';
  p.model = 'tts-1';
  const o = overrides || {};
  Object.keys(o).forEach((k) => {
    p[k] = o[k];
  });
  return p;
}

/** 假播放器 */
class FakeSink {
  constructor() {
    this.plays = [];
    this.stops = 0;
    this.endCb = null;
    this.playError = null;
  }

  async play(data) {
    if (this.playError !== null) {
      throw this.playError;
    }
    this.plays.push(textOf(data));
  }

  stop() {
    this.stops++;
  }

  onEnd(cb) {
    this.endCb = cb;
  }

  async fireEnd() {
    if (this.endCb !== null) {
      this.endCb();
      await settle();
    }
  }
}

/** 假引擎：按文本产出可识别的音频（文本的 utf8 字节），可指定失败 */
class FakeEngine {
  constructor() {
    this.calls = [];
    this.failText = '';
    this.failError = null;
    this.delay = null;
  }

  async synthesize(text, voice, speed) {
    this.calls.push({ text, voice, speed });
    if (this.delay !== null) {
      await this.delay;
    }
    if (this.failError !== null && (this.failText === '' || text.indexOf(this.failText) >= 0)) {
      throw this.failError;
    }
    return new Uint8Array(Buffer.from(text, 'utf8')).buffer;
  }
}

/** 假章节来源：index → {title, content}；记录每次加载 */
class FakeSource {
  constructor(chapters) {
    this.chapters = chapters;
    this.loads = [];
  }

  async loadChapter(index) {
    this.loads.push(index);
    const c = this.chapters[index];
    if (c === undefined) {
      return null;
    }
    const chapter = new CTRL.ReadAloudChapter(index, c.title, c.content);
    return chapter;
  }
}

/** 假监听器 */
class FakeListener {
  constructor() {
    this.states = [];
    this.positions = [];
    this.errors = [];
    this.finishedChapters = [];
  }

  onStateChanged(state) {
    this.states.push(state);
  }

  onPositionChanged(position) {
    this.positions.push(`${position.chapterIndex}:${position.segmentIndex}`);
  }

  onError(message) {
    this.errors.push(message);
  }

  onChapterFinished(chapterIndex) {
    this.finishedChapters.push(chapterIndex);
  }
}

/* ═══════════════════════ 用例 ═══════════════════════ */

async function main() {
  console.log('\n[A] HttpTtsEngine 请求构建');
  {
    const t = new FakeTransport();
    const engine = new ENGINE.HttpTtsEngine(httpProfile(), t);
    const req = ENGINE.HttpTtsEngine.prepareRequest(httpProfile(), '你好世界', '', 1.0);
    eq(req.method, 'GET', '默认 GET');
    ok(req.url.indexOf('text=%E4%BD%A0%E5%A5%BD%E4%B8%96%E7%95%8C') > 0,
      '{{speakText}} 被百分号编码后替换: ' + req.url);
    ok(req.url.indexOf('speed=5') > 0, '1.0 倍速 → 源语速 5');

    const fast = ENGINE.HttpTtsEngine.prepareRequest(httpProfile(), '慢点说', '', 1.5);
    ok(fast.url.indexOf('speed=10') > 0, '1.5 倍速 → 源语速 10（(5+5)/10×1.5×10-5）');

    // header / body / method
    const post = ENGINE.HttpTtsEngine.prepareRequest(httpProfile({
      method: 'post',
      urlTemplate: 'https://tts.test/api?k={{speakSpeedTimes}}',
      bodyTemplate: '{"text":"{{speakText}}","voice":"{{speakVoice}}"}',
      headerText: '{"X-Token":"abc","User-Agent":"LGV"}',
    }), '带"引号"的正文', 'xiaoyun', 1.0);
    eq(post.method, 'POST', 'method 归一化为大写');
    eq(post.headers.get('X-Token'), 'abc', 'JSON header 解析');
    eq(post.headers.get('User-Agent'), 'LGV', 'JSON header 多字段');
    ok(post.url.indexOf('k=1.0') > 0, '{{speakSpeedTimes}} 替换为 1.0');
    eq(post.body, '{"text":"带"引号"的正文","voice":"xiaoyun"}',
      'body 模板不做百分号编码、原样插入');

    const multi = ENGINE.HttpTtsEngine.prepareRequest(httpProfile({
      headerText: 'X-A: 1\nX-B: 2',
    }), '字', '', 1.0);
    eq([multi.headers.get('X-A'), multi.headers.get('X-B')], ['1', '2'], '多行 header 解析');

    // 模板缺占位符 → 报错带引擎名
    throwsWith(() => ENGINE.HttpTtsEngine.prepareRequest(httpProfile({ urlTemplate: 'https://x/y' }),
      '字', '', 1), '测试源', '缺少 {{speakText}} 时抛错并带引擎名');
    throwsWith(() => ENGINE.HttpTtsEngine.prepareRequest(httpProfile({ urlTemplate: '' }),
      '字', '', 1), 'url 模板为空', '空 url 模板抛错');
    throwsWith(() => ENGINE.HttpTtsEngine.prepareRequest(httpProfile({
      headerText: '{bad json',
    }), '字', '', 1), 'header 不是合法 JSON', 'header 非法 JSON 抛错');

    // 语速换算纯函数
    eq(ENGINE.TtsTemplate.resolveSpeakSpeed(5, 1.0), 5, '源 5 + 1.0 倍 = 5');
    eq(ENGINE.TtsTemplate.resolveSpeakSpeed(5, 0.5), 0, '源 5 + 0.5 倍 = 0');
    eq(ENGINE.TtsTemplate.resolveSpeakSpeed(5, 2.0), 15, '源 5 + 2.0 倍 = 15');
    eq(ENGINE.TtsTemplate.resolveSpeakSpeed(80, 3.0), 80, '超上限钳到 80');
    eq(ENGINE.TtsTemplate.resolveSpeakSpeed(-5, 1.0), 0, '负源语速钳到 0');
    eq(ENGINE.TtsTemplate.formatMultiplier(1.25), '1.3', '倍速保留一位小数');
    eq(ENGINE.TtsTemplate.formatMultiplier(1), '1.0', '整数倍速补 .0');
    eq(ENGINE.TtsTemplate.formatInverseMultiplier(1.5), '0.67', '倍速倒数：1.5x → 0.67（两位小数）');
    eq(ENGINE.TtsTemplate.formatInverseMultiplier(0.5), '2.00', '倍速倒数：0.5x → 2.00');
    eq(ENGINE.TtsTemplate.formatInverseMultiplier(2.0), '0.50', '倍速倒数：2.0x → 0.50');
    eq(ENGINE.TtsTemplate.formatInverseMultiplier(3.0), '0.50', '倍速倒数超界钳到 0.50');
    eq(ENGINE.TtsTemplate.encodeComponent('a b+c'), 'a%20b%2Bc', '百分号编码：空格与 +');
    eq(ENGINE.TtsTemplate.replaceAll('aaa', 'a', 'b'), 'bbb', 'replaceAll 全量替换');
  }

  console.log('\n[B] HttpTtsEngine 响应解码');
  {
    // 裸音频
    const t = new FakeTransport();
    const engine = new ENGINE.HttpTtsEngine(httpProfile(), t);
    const audio = await engine.synthesize('你好', '', 1.0);
    eq(bytesOf(audio), [1, 2, 3], 'RAW：返回原始字节');
    eq(t.requests.length, 1, '发出了一次请求');
    eq(JSON.stringify(engine.info()), JSON.stringify(new ENGINE.TtsEngineInfo('httpTts:1', '测试源',
      ENGINE.TtsEngineKind.HTTP)), 'info() 带引擎标识');

    // JSON + base64（'aGVsbG8=' = hello）
    const t2 = new FakeTransport();
    t2.handler = () => ENGINE_TTS.json('{"data":"aGVsbG8="}');
    const e2 = new ENGINE.HttpTtsEngine(httpProfile(), t2);
    eq(textOf(await e2.synthesize('你好', '', 1.0)), 'hello', 'BASE64_JSON：自动识别并解码 base64');

    // data: 前缀的 base64
    eq(textOf(new Uint8Array(ENGINE.TtsBase64.decode('data:audio/mp3;base64,aGVsbG8='))), 'hello',
      'base64 解码兼容 data: 前缀');

    // 显式指定 json 字段
    const t3 = new FakeTransport();
    t3.handler = () => ENGINE_TTS.json('{"result":{"audio":"aGVsbG8="}}');
    const e3 = new ENGINE.HttpTtsEngine(httpProfile({ audioJsonField: 'result.audio',
      responseFormat: ENGINE.TtsResponseFormat.BASE64_JSON }), t3);
    eq(textOf(await e3.synthesize('字', '', 1)), 'hello', '自定义 json 字段路径');

    // 状态码
    const t4 = new FakeTransport();
    t4.handler = () => resp({ statusCode: 401, text: 'unauthorized', contentType: 'text/plain' });
    const e4 = new ENGINE.HttpTtsEngine(httpProfile(), t4);
    try {
      await e4.synthesize('字', '', 1);
      ok(false, '401 应该抛错');
    } catch (e) {
      ok(e instanceof ENGINE.TtsEngineError, '401 抛 TtsEngineError');
      ok(e.message.indexOf('测试源') >= 0 && e.message.indexOf('401') >= 0,
        '错误消息含引擎名 + 状态码: ' + e.message);
      eq(e.statusCode, 401, '错误对象带 statusCode');
      ok(e.detail.indexOf('unauthorized') >= 0, '错误对象带响应片段');
    }

    // 网络错误
    const t5 = new FakeTransport();
    t5.handler = () => resp({ ok: false, statusCode: 0, error: 'DNS 解析失败' });
    const e5 = new ENGINE.HttpTtsEngine(httpProfile(), t5);
    try {
      await e5.synthesize('字', '', 1);
      ok(false, '网络错误应该抛错');
    } catch (e) {
      ok(e.message.indexOf('网络请求失败') >= 0, '网络错误带上下文');
      ok(e.detail.indexOf('DNS') >= 0, '网络错误带底层原因');
    }

    // 空响应 / 空文本 / 缺字段
    const t6 = new FakeTransport();
    t6.handler = () => resp({ bytes: new Uint8Array(0) });
    const e6 = new ENGINE.HttpTtsEngine(httpProfile(), t6);
    try {
      await e6.synthesize('字', '', 1);
      ok(false, '空响应应该抛错');
    } catch (e) {
      ok(e.message.indexOf('响应为空') >= 0, '空响应报「响应为空」');
    }
    const t7 = new FakeTransport();
    const e7 = new ENGINE.HttpTtsEngine(httpProfile(), t7);
    try {
      await e7.synthesize('   ', '', 1);
      ok(false, '空文本应该抛错');
    } catch (e) {
      ok(e.message.indexOf('待合成文本为空') >= 0, '空文本直接报错（不发请求）');
      eq(t7.requests.length, 0, '空文本没有发出请求');
    }
    const t8 = new FakeTransport();
    t8.handler = () => ENGINE_TTS.json('{"msg":"ok"}');
    const e8 = new ENGINE.HttpTtsEngine(httpProfile(), t8);
    try {
      await e8.synthesize('字', '', 1);
      ok(false, 'JSON 缺音频字段应该抛错');
    } catch (e) {
      ok(e.message.indexOf('没有音频字段') >= 0, 'JSON 缺字段报错: ' + e.message);
    }

    // 格式判定
    eq(ENGINE.HttpTtsEngine.resolveFormat(httpProfile(), resp({ contentType: 'application/json' })),
      ENGINE.TtsResponseFormat.BASE64_JSON, 'contentType 含 json → base64');
    eq(ENGINE.HttpTtsEngine.resolveFormat(httpProfile(), resp({ bytes: new Uint8Array([1]),
      contentType: 'audio/mpeg' })), ENGINE.TtsResponseFormat.RAW, 'audio/mpeg → RAW');
    eq(ENGINE.HttpTtsEngine.resolveFormat(httpProfile({ responseFormat: ENGINE.TtsResponseFormat.RAW }),
      resp({ contentType: 'application/json' })), ENGINE.TtsResponseFormat.RAW,
      '显式 RAW 覆盖自动判定');
  }

  console.log('\n[C] CloudTtsEngine');
  {
    const openai = ENGINE.CloudTtsEngine.prepareRequest(cloudProfile(), '你好', 'alloy', 1.5);
    eq(openai.url, 'https://api.test/v1/audio/speech', 'OpenAI: url 去掉多余斜杠后拼 /audio/speech');
    eq(openai.headers.get('Authorization'), 'Bearer sk-test', 'OpenAI: Bearer 鉴权');
    eq(openai.headers.get('Content-Type'), 'application/json', 'OpenAI: JSON body');
    const body = JSON.parse(openai.body);
    eq([body.model, body.input, body.voice, body.speed, body.response_format],
      ['tts-1', '你好', 'alloy', 1.5, 'mp3'], 'OpenAI: body 字段齐全');

    const clamped = JSON.parse(ENGINE.CloudTtsEngine.prepareRequest(cloudProfile(), '字', 'v', 9).body);
    eq(clamped.speed, 4.0, 'OpenAI: speed 钳到 4.0');

    const azure = ENGINE.CloudTtsEngine.prepareRequest(cloudProfile({
      provider: ENGINE.CloudTtsProvider.AZURE_SPEECH,
    }), 'a<b&c>', 'zh-CN-XiaoxiaoNeural', 1.5);
    eq(azure.url, 'https://api.test/v1/cognitiveservices/v1', 'Azure: url');
    eq(azure.headers.get('Ocp-Apim-Subscription-Key'), 'sk-test', 'Azure: 订阅 key 头');
    ok(azure.headers.get('Content-Type').indexOf('ssml') >= 0, 'Azure: SSML content-type');
    ok(azure.body.indexOf('rate="+50%"') > 0, 'Azure: 1.5 倍 → prosody +50%');
    ok(azure.body.indexOf('a&lt;b&amp;c&gt;') > 0, 'Azure: 正文 XML 转义');

    const generic = ENGINE.CloudTtsEngine.prepareRequest(cloudProfile({
      provider: ENGINE.CloudTtsProvider.MIMO,
    }), '字', 'v1', 1.0);
    eq(generic.url, 'https://api.test/v1/tts', '通用 JSON: url');
    eq(JSON.parse(generic.body).text, '字', '通用 JSON: text 字段');

    throwsWith(() => ENGINE.CloudTtsEngine.prepareRequest(cloudProfile({ baseUrl: '' }), '字', 'v', 1),
      'baseUrl 为空', 'baseUrl 为空报错');

    // 解码
    const rawResp = new ENGINE.CloudTtsEngine(cloudProfile(), new FakeTransport());
    const fakeT = new FakeTransport();
    fakeT.handler = () => resp({ bytes: new Uint8Array([9, 9]), contentType: 'audio/mpeg' });
    eq(bytesOf(await new ENGINE.CloudTtsEngine(cloudProfile(), fakeT).synthesize('字', 'v', 1)),
      [9, 9], '云端：裸音频直接返回');

    const jsonT = new FakeTransport();
    jsonT.handler = () => ENGINE_TTS.json('{"audio_content":"aGVsbG8="}');
    eq(textOf(await new ENGINE.CloudTtsEngine(cloudProfile({
      provider: ENGINE.CloudTtsProvider.GEMINI_TTS,
    }), jsonT).synthesize('字', 'v', 1)), 'hello', '云端：JSON + base64 解码');

    const errT = new FakeTransport();
    errT.handler = () => resp({ statusCode: 500, text: 'server broke', contentType: 'text/plain' });
    try {
      await new ENGINE.CloudTtsEngine(cloudProfile(), errT).synthesize('字', 'v', 1);
      ok(false, '500 应该抛错');
    } catch (e) {
      ok(e.message.indexOf('测试云') >= 0 && e.message.indexOf('500') >= 0,
        '云端错误带引擎名 + 状态码: ' + e.message);
    }
    try {
      await new ENGINE.CloudTtsEngine(cloudProfile({ apiKey: '' }), errT).synthesize('字', 'v', 1);
      ok(false, '缺 API key 应该抛错');
    } catch (e) {
      ok(e.message.indexOf('未配置 API Key') >= 0, '缺 API key 报错');
    }
    eq(ENGINE.CloudTtsEngine.styleOf(ENGINE.CloudTtsProvider.OPENAI_SPEECH),
      ENGINE.CloudTtsRequestStyle.OPENAI_JSON, 'provider → style：OpenAI');
    eq(ENGINE.CloudTtsEngine.styleOf(ENGINE.CloudTtsProvider.AZURE_SPEECH),
      ENGINE.CloudTtsRequestStyle.AZURE_SSML, 'provider → style：Azure');
    eq(ENGINE.CloudTtsEngine.styleOf(ENGINE.CloudTtsProvider.VOLCENGINE),
      ENGINE.CloudTtsRequestStyle.GENERIC_JSON, 'provider → style：其他走通用');
    ok(rawResp !== null, 'CloudTtsEngine 可实例化');
  }

  console.log('\n[D] SpeechCache');
  {
    const store = new CACHE.MemorySpeechCacheStore();
    const c = new CACHE.SpeechCache(store);
    const spec = new CACHE.SpeechCacheKeySpec('book://1', 3, 5, 'httpTts:1', 'v1', 100, '');
    const key = c.keyOf(spec);
    eq(key.length, 16, 'key 为 16 个 hex 字符: ' + key);
    eq(key, c.keyOf(new CACHE.SpeechCacheKeySpec('book://1', 3, 5, 'httpTts:1', 'v1', 100, '')),
      '同一 spec → 同一 key（稳定）');
    ok(c.keyOf(new CACHE.SpeechCacheKeySpec('book://1', 3, 6, 'httpTts:1', 'v1', 100, '')) !== key,
      '段序号不同 → key 不同');
    ok(c.keyOf(new CACHE.SpeechCacheKeySpec('book://1', 3, 5, 'httpTts:2', 'v1', 100, '')) !== key,
      '引擎不同 → key 不同');
    ok(c.keyOf(new CACHE.SpeechCacheKeySpec('book://1', 3, 5, 'httpTts:1', 'v2', 100, '')) !== key,
      '音色不同 → key 不同');
    ok(c.keyOf(new CACHE.SpeechCacheKeySpec('book://1', 4, 5, 'httpTts:1', 'v1', 100, '')) !== key,
      '章节不同 → key 不同');
    ok(c.keyOf(new CACHE.SpeechCacheKeySpec('book://2', 3, 5, 'httpTts:1', 'v1', 100, '')) !== key,
      '书目不同 → key 不同');
    ok(c.keyOf(new CACHE.SpeechCacheKeySpec('book://1', 3, 5, 'httpTts:1', 'v1', 150, '')) !== key,
      '倍速不同 → key 不同');

    // 字段边界：长度前缀序列化，防止「把分隔符塞进字段」撞车
    const a = CACHE.SpeechCache.canonical(new CACHE.SpeechCacheKeySpec('a|1', 2, 3, 'e', 'v', 100));
    const b = CACHE.SpeechCache.canonical(new CACHE.SpeechCacheKeySpec('a', 12, 3, 'e', 'v', 100));
    ok(a !== b, 'canonical 不会因字段拼接产生歧义');
    ok(a.indexOf('2:v1') === 0, 'canonical 以「长度:版本号」开头: ' + a);
    ok(a.indexOf('3:a|1') > 0, 'canonical 每个字段带长度前缀');

    eq(c.relativePath('abcdef0123456789'), 'read_aloud_cache/ab/abcdef0123456789.audio',
      '路径按前 2 位分片');
    eq(new CACHE.SpeechCache(store, undefined, 'custom').relativePath('abcdef0123456789'),
      'custom/ab/abcdef0123456789.audio', '自定义根目录');
    eq(CACHE.SpeechCacheKeySpec.percentOf(1.5), 150, '倍速 → 整数百分比');
    eq(CACHE.SPEECH_CACHE_KEY_VERSION, 'v1', 'key 版本号常量存在');

    // 读写
    const audio = new Uint8Array([1, 2, 3, 4]).buffer;
    eq(await c.get(spec), null, '未命中返回 null');
    await c.put(spec, audio);
    eq(bytesOf(await c.get(spec)), [1, 2, 3, 4], '写入后可读出');
    eq(await c.has(spec), true, 'has 命中');
    const stats = await c.stats();
    eq([stats.entries, stats.bytes], [1, 4], '统计：1 条 4 字节');
    eq(stats.hits >= 1 && stats.misses >= 1, true, '统计命中/未命中次数');
    eq(stats.sizeText(), '4 B', '体积文案');
    await c.remove(spec);
    eq(await c.get(spec), null, '删除后不可读');
    await c.put(spec, audio);
    await c.put(new CACHE.SpeechCacheKeySpec('book://1', 3, 6, 'httpTts:1', 'v1', 100, ''), audio);
    eq(await c.clear(), 2, '清空返回删除条数');
    eq((await c.stats()).entries, 0, '清空后条目为 0');

    // 空数据不写
    eq(await c.put(spec, new ArrayBuffer(0)), key, '空音频 put 返回 key 但不落盘');
    eq((await c.stats()).entries, 0, '空音频没有产生文件');

    // 存储异常不影响调用方
    const badStore = {
      read: async () => {
        throw new Error('磁盘炸了');
      },
      write: async () => {
        throw new Error('磁盘炸了');
      },
      remove: async () => {
        throw new Error('磁盘炸了');
      },
      list: async () => {
        throw new Error('磁盘炸了');
      },
    };
    const badCache = new CACHE.SpeechCache(badStore);
    eq(await badCache.get(spec), null, '存储异常 → get 返回 null（不抛）');
    eq(await badCache.put(spec, audio), key, '存储异常 → put 仍返回 key（不抛）');
    eq(await badCache.clear(), 0, '存储异常 → clear 返回 0');
    eq((await badCache.stats()).entries, 0, '存储异常 → stats 不炸');
  }

  console.log('\n[E] ReadAloudController');
  {
    const chapters = {
      0: { title: '第一章', content: '第一句甲。第一句乙。第一句丙。' },
      1: { title: '第二章', content: '第二句甲。第二句乙。' },
      2: { title: '第三章', content: '第三句甲。' },
    };
    const cfg = () => {
      const c = new CTRL.ReadAloudControllerConfig();
      c.bookUrl = 'book://1';
      c.engineKey = 'fake:1';
      c.voice = 'v1';
      return c;
    };

    // ① 基本播放
    const sink = new FakeSink();
    const engine = new FakeEngine();
    const source = new FakeSource(chapters);
    const listener = new FakeListener();
    const ctrl = new CTRL.ReadAloudController(sink, engine, source);
    ctrl.setListener(listener);
    ctrl.setConfig(cfg());
    eq(ctrl.getState(), CTRL.ReadAloudState.IDLE, '初始 IDLE');
    eq(await ctrl.start(0), true, 'start 成功');
    eq(ctrl.getState(), CTRL.ReadAloudState.PLAYING, 'start 后 PLAYING');
    eq(sink.plays, ['第一句甲。'], '播放了第一段');
    eq(engine.calls.length, 1, '合成了一次');
    eq([engine.calls[0].voice, engine.calls[0].speed], ['v1', 1], '合成带上音色与倍速');
    eq(listener.positions[0], '0:0', '位置回调：章 0 段 0');
    eq(ctrl.getPosition().text, '第一句甲。', '当前位置文本');
    eq(ctrl.getSegments().length, 3, '切出 3 段');

    // ② 播完推进
    await sink.fireEnd();
    eq(sink.plays, ['第一句甲。', '第一句乙。'], '播完自动进第二段');
    eq(ctrl.getPosition().segmentIndex, 1, '段序号 1');

    // ③ 预取：50% 不触发，75% 触发
    ctrl.reportProgress(0.5);
    await settle();
    eq(engine.calls.length, 2, '50% 进度不预取');
    ctrl.reportProgress(0.75);
    await settle(20);
    eq(engine.calls.length, 3, '75% 进度预取下一段');
    eq(engine.calls[2].text, '第一句丙。', '预取的正是下一段');

    // ④ 预取命中：播完直接播，不再合成
    await sink.fireEnd();
    eq(sink.plays.length, 3, '第三段已播放');
    eq(engine.calls.length, 3, '预取命中 → 没有额外合成');
    eq(ctrl.getPrefetchHitCount(), 1, '预取命中计数');

    // ⑤ 暂停 / 恢复
    ctrl.pause();
    eq(ctrl.getState(), CTRL.ReadAloudState.PAUSED, 'pause → PAUSED');
    eq(sink.stops, 1, 'pause 调用了 sink.stop');
    const playsBefore = sink.plays.length;
    await sink.fireEnd();
    eq(sink.plays.length, playsBefore, 'PAUSED 状态下的 end 事件不作废位置也不推进');
    eq(await ctrl.resume(), true, 'resume 成功');
    eq(sink.plays.length, playsBefore + 1, 'resume 重放当前段');

    // ⑥ 停止
    ctrl.stop();
    eq(ctrl.getState(), CTRL.ReadAloudState.STOPPED, 'stop → STOPPED');

    // ⑦ 章节衔接：本章最后一段播完进下一章
    const sink2 = new FakeSink();
    const engine2 = new FakeEngine();
    const source2 = new FakeSource(chapters);
    const listener2 = new FakeListener();
    const ctrl2 = new CTRL.ReadAloudController(sink2, engine2, source2);
    ctrl2.setListener(listener2);
    ctrl2.setConfig(cfg());
    await ctrl2.start(0, 2); // 直接从本章最后一段开始
    eq(sink2.plays, ['第一句丙。'], '从指定段开始');
    await sink2.fireEnd();
    eq(ctrl2.getPosition().chapterIndex, 1, '自动进下一章');
    eq(sink2.plays[sink2.plays.length - 1], '第二句甲。', '播放下一章第一段');
    eq(listener2.finishedChapters, [0], '回调「本章播完」');

    // ⑧ 整本结束
    await sink2.fireEnd(); // 第二章第一段 → 第二段
    await sink2.fireEnd(); // 第二章第二段 → 进第三章
    eq(ctrl2.getPosition().chapterIndex, 2, '进第三章');
    await sink2.fireEnd(); // 第三章唯一一段 → 全书结束
    eq(ctrl2.getState(), CTRL.ReadAloudState.IDLE, '全书结束 → IDLE');
    eq(ctrl2.hasFinished(), true, 'hasFinished');
    eq(listener2.finishedChapters, [0, 1, 2], '每章播完都回调');

    // ⑨ autoNextChapter = false
    const engine3 = new FakeEngine();
    const sink3 = new FakeSink();
    const ctrl3 = new CTRL.ReadAloudController(sink3, engine3, new FakeSource(chapters));
    const c3 = cfg();
    c3.autoNextChapter = false;
    ctrl3.setConfig(c3);
    await ctrl3.start(0, 2);
    await sink3.fireEnd();
    eq(ctrl3.getState(), CTRL.ReadAloudState.IDLE, '关掉自动切章 → 本章播完即收尾');
    eq(ctrl3.hasFinished(), true, '关掉自动切章时 hasFinished 为 true');

    // ⑩ 空章节跳过
    const withEmpty = {
      0: { title: '空章', content: '   \n  ' },
      1: { title: '空章2', content: '' },
      2: { title: '有正文', content: '正文一句。' },
    };
    const source4 = new FakeSource(withEmpty);
    const ctrl4 = new CTRL.ReadAloudController(new FakeSink(), new FakeEngine(), source4);
    ctrl4.setConfig(cfg());
    eq(await ctrl4.start(0), true, '开头两章是空的也能开始');
    eq(ctrl4.getPosition().chapterIndex, 2, '自动跳过空章节到第 3 章');
    eq(source4.loads, [0, 1, 2], '依次尝试加载 0/1/2');

    // ⑪ 引擎失败：状态 PAUSED、错误带上下文、listener 收到
    const engine5 = new FakeEngine();
    engine5.failError = new ENGINE.TtsEngineError('测试源', 'HTTP 状态码 503', 503, '', 'busy');
    const sink5 = new FakeSink();
    const listener5 = new FakeListener();
    const ctrl5 = new CTRL.ReadAloudController(sink5, engine5, new FakeSource(chapters));
    ctrl5.setListener(listener5);
    ctrl5.setConfig(cfg());
    eq(await ctrl5.start(0), false, '合成失败 → start 返回 false');
    eq(ctrl5.getState(), CTRL.ReadAloudState.PAUSED, '合成失败 → PAUSED（可重试）');
    ok(ctrl5.lastError().indexOf('测试源') >= 0 && ctrl5.lastError().indexOf('503') >= 0,
      '错误文案含引擎名 + 状态码: ' + ctrl5.lastError());
    eq(listener5.errors.length, 1, 'listener 收到一次错误');
    eq(sink5.plays.length, 0, '失败时没有播放');
    // 修好引擎后 resume 能继续
    engine5.failError = null;
    eq(await ctrl5.resume(), true, '错误清除后 resume 成功');
    eq(sink5.plays, ['第一句甲。'], 'resume 播放当前段');

    // ⑫ 缓存：第二次朗读同样内容不再合成
    const sharedCache = new CACHE.SpeechCache(new CACHE.MemorySpeechCacheStore());
    const firstEngine = new FakeEngine();
    const first = new CTRL.ReadAloudController(new FakeSink(), firstEngine, new FakeSource(chapters),
      sharedCache);
    first.setConfig(cfg());
    await first.start(0);
    eq(firstEngine.calls.length, 1, '首次朗读合成 1 次');
    const secondEngine = new FakeEngine();
    const second = new CTRL.ReadAloudController(new FakeSink(), secondEngine,
      new FakeSource(chapters), sharedCache);
    second.setConfig(cfg());
    await second.start(0);
    eq(secondEngine.calls.length, 0, '同参数第二次朗读命中缓存，零合成');
    eq(second.getCacheHitCount(), 1, '缓存命中计数');
    // 换音色 → 重新合成
    const thirdEngine = new FakeEngine();
    const third = new CTRL.ReadAloudController(new FakeSink(), thirdEngine, new FakeSource(chapters),
      sharedCache);
    const c3cfg = cfg();
    c3cfg.voice = 'v2';
    third.setConfig(c3cfg);
    await third.start(0);
    eq(thirdEngine.calls.length, 1, '换音色后重新合成');

    // ⑬ next / previous / seek
    const sink6 = new FakeSink();
    const ctrl6 = new CTRL.ReadAloudController(sink6, new FakeEngine(), new FakeSource(chapters));
    ctrl6.setConfig(cfg());
    await ctrl6.start(0);
    eq(await ctrl6.next(), true, 'next 成功');
    eq(ctrl6.getPosition().segmentIndex, 1, 'next 前进一段');
    eq(await ctrl6.previous(), true, 'previous 成功');
    eq(ctrl6.getPosition().segmentIndex, 0, 'previous 回退一段');
    await ctrl6.seekToSegment(2);
    eq(ctrl6.getPosition().segmentIndex, 2, 'seekToSegment 定位');
    eq(await ctrl6.next(), true, '章末 next 进下一章');
    eq(ctrl6.getPosition().chapterIndex, 1, 'next 跨章');

    // ⑭ 代次校验：飞行中的合成结果在 stop 之后必须作废
    let releasePlay = null;
    const slowEngine = new FakeEngine();
    slowEngine.delay = new Promise((resolve) => {
      releasePlay = resolve;
    });
    const sink7 = new FakeSink();
    const ctrl7 = new CTRL.ReadAloudController(sink7, slowEngine, new FakeSource(chapters));
    ctrl7.setConfig(cfg());
    const startPromise = ctrl7.start(0);
    await settle(2);
    ctrl7.stop();
    releasePlay();
    eq(await startPromise, false, 'stop 之后 start 的合成结果作废');
    await settle();
    eq(sink7.plays.length, 0, 'stop 之后没有播放（代次校验生效）');

    // ⑮ 纯静态判定
    eq(CTRL.ReadAloudController.shouldPrefetchAt(0.7, 0.7, true, false), true, '达到阈值 + 有下段 → 预取');
    eq(CTRL.ReadAloudController.shouldPrefetchAt(0.69, 0.7, true, false), false, '未到阈值 → 不预取');
    eq(CTRL.ReadAloudController.shouldPrefetchAt(0.9, 0.7, false, false), false, '没有下段 → 不预取');
    eq(CTRL.ReadAloudController.shouldPrefetchAt(0.9, 0.7, true, true), false, '预取已在飞行 → 不重复');
    eq(CTRL.ReadAloudController.shouldPrefetchAt(0.9, 0, true, false), false, '阈值非法 → 不预取');
    eq(CTRL.ReadAloudController.progressRatioOf(500, 1000), 0.5, '进度 = 已播/总时长');
    eq(CTRL.ReadAloudController.progressRatioOf(500, 0), 0, '时长未知 → 0（不预取）');
    eq(CTRL.ReadAloudController.progressRatioOf(2000, 1000), 1, '进度钳到 1');
    eq(CTRL.ReadAloudController.clampIndex(-3, 0, 5), 0, 'clampIndex 下界');
    eq(CTRL.ReadAloudController.clampIndex(99, 0, 5), 5, 'clampIndex 上界');
    eq(CTRL.ReadAloudController.describeError(new Error('boom')), 'boom', 'describeError 取 message');
    eq(CTRL.ReadAloudController.describeError(null), '未知错误', 'describeError null 兜底');
    ok(CTRL.ReadAloudController.describeError(
      new ENGINE.TtsEngineError('云A', 'HTTP 状态码 429', 429)).indexOf('云A') === 0,
      'describeError 带引擎名');

    // ⑯ 预取失败不打断当前播放
    const engine9 = new FakeEngine();
    const sink9 = new FakeSink();
    const ctrl9 = new CTRL.ReadAloudController(sink9, engine9, new FakeSource(chapters));
    ctrl9.setConfig(cfg());
    await ctrl9.start(0);
    engine9.failError = new ENGINE.TtsEngineError('测试源', 'HTTP 状态码 500', 500);
    ctrl9.reportProgress(0.8);
    await settle(20);
    eq(ctrl9.getState(), CTRL.ReadAloudState.PLAYING, '预取失败不改变播放状态');
    eq(ctrl9.lastError(), '', '预取失败不记录错误');
    eq(ctrl9.getPrefetchHitCount(), 0, '预取失败没有命中');
    // 真播到那一段时才报错
    await sink9.fireEnd();
    eq(ctrl9.getState(), CTRL.ReadAloudState.PAUSED, '真要播时合成失败 → PAUSED');
    ok(ctrl9.lastError().indexOf('测试源') >= 0, '此时才上报引擎名: ' + ctrl9.lastError());

    // ⑰ start 到不存在的章
    const ctrl8 = new CTRL.ReadAloudController(new FakeSink(), new FakeEngine(), new FakeSource({}));
    ctrl8.setConfig(cfg());
    eq(await ctrl8.start(5), false, '章不存在 → start 返回 false');
    eq(ctrl8.getState(), CTRL.ReadAloudState.IDLE, '章不存在 → 回到 IDLE');
    eq(ctrl8.hasFinished(), true, '章不存在按整本结束处理');
  }

  // ── [F] 编码占位符 + Android 版 url,{json} 导入 ──
  console.log('\n[F] 编码占位符与 Android 版配置导入');
  const sample = 'A&B=C%D 你好';
  const once = encodeURIComponent(sample);
  const twice = encodeURIComponent(once);
  const bodyParams = new ENGINE.TtsTemplateParams();
  bodyParams.text = sample;
  bodyParams.encodeText = false;
  eq(ENGINE.TtsTemplate.apply('tex={{speakText}}', bodyParams), 'tex=' + sample,
    'POST body 原始占位符不编码');
  eq(ENGINE.TtsTemplate.apply('tex={{speakTextEncoded}}', bodyParams), 'tex=' + once,
    'POST body 单次编码占位符');
  eq(ENGINE.TtsTemplate.apply('tex={{speakTextDoubleEncoded}}', bodyParams), 'tex=' + twice,
    'POST body 双重编码占位符');
  const urlParams = new ENGINE.TtsTemplateParams();
  urlParams.text = sample;
  urlParams.encodeText = true;
  eq(ENGINE.TtsTemplate.apply('tex={{speakText}}', urlParams), 'tex=' + once,
    'GET url 原始占位符自动单次编码');
  ok(ENGINE.TtsTemplate.containsTextPlaceholder('tex={{speakTextEncoded}}'),
    '单次编码占位符通过文本占位符校验');
  ok(ENGINE.TtsTemplate.containsTextPlaceholder('tex={{speakTextDoubleEncoded}}'),
    '双重编码占位符通过文本占位符校验');

  const userCfg = 'http://tts.baidu.com/text2audio,{\n'
    + '"method": "POST",\n'
    + '"body": "tex={{java.encodeURI(java.encodeURI(speakText))}}'
    + '&spd={{(speakSpeed + 5) / 25+ 4}}&per=3&cuid=baidu_speech_demo&idx=1'
    + '&cod=2&lan=zh&ctp=1&pdt=505&vol=5&aue=6&pit=5&_res_tag_=audio"\n}';
  const parsed = IMPORT.parseAndroidTtsSource(userCfg, 5);
  eq(parsed.ok, true, '用户给出的百度配置解析成功');
  eq(parsed.method, 'POST', '识别 POST 方法');
  eq(parsed.urlTemplate, 'http://tts.baidu.com/text2audio', 'URL 模板正确');
  ok(parsed.bodyTemplate.indexOf('tex={{speakTextDoubleEncoded}}') >= 0,
    '双重 java.encodeURI → speakTextDoubleEncoded');
  ok(parsed.bodyTemplate.indexOf('&spd={{speakSpeed}}&') >= 0,
    '依赖 speakSpeed 的算术表达式直连 {{speakSpeed}}（调语速实时生效）');
  ok(parsed.bodyTemplate.indexOf('&per=3&') >= 0, '其余表单参数原样保留');
  eq(parsed.evaluatedCount, 0, '没有固化成常量的语速表达式');
  eq(parsed.speedLinkedCount, 1, '直连 1 处语速表达式');
  ok(parsed.hint.indexOf('调语速会同步生效') >= 0, '给出语速联动提示');

  const importedProfile = new ENGINE.HttpTtsProfile();
  importedProfile.name = parsed.name;
  importedProfile.urlTemplate = parsed.urlTemplate;
  importedProfile.method = parsed.method;
  importedProfile.bodyTemplate = parsed.bodyTemplate;
  importedProfile.headerText = 'Content-Type: application/x-www-form-urlencoded';
  const importedReq = ENGINE.HttpTtsEngine.prepareRequest(importedProfile, sample, '', 1.0);
  eq(importedReq.method, 'POST', '导入配置生成的请求为 POST');
  eq(importedReq.body,
    'tex=' + twice
    + '&spd=5&per=3&cuid=baidu_speech_demo&idx=1&cod=2&lan=zh&ctp=1'
    + '&pdt=505&vol=5&aue=6&pit=5&_res_tag_=audio',
    '导入配置 1.0x 生成的 body 与 Android 版等价');
  const importedFast = ENGINE.HttpTtsEngine.prepareRequest(importedProfile, sample, '', 1.5);
  ok(importedFast.body.indexOf('&spd=10&') >= 0, '导入配置 1.5x 语速联动为 spd=10');
  const importedSlow = ENGINE.HttpTtsEngine.prepareRequest(importedProfile, sample, '', 0.8);
  ok(importedSlow.body.indexOf('&spd=3&') >= 0, '导入配置 0.8x 语速联动为 spd=3');

  const plain = IMPORT.parseAndroidTtsSource('https://x.com/tts?text={{speakText}}');
  eq(plain.ok, true, '纯 URL 也能导入');
  eq(plain.method, 'GET', '无 body 默认 GET');
  eq(plain.bodyTemplate, '', '无 body 时 body 为空');
  const withHeader = IMPORT.parseAndroidTtsSource(
    'https://x.com/tts?text={{speakText}},{"method":"POST",'
    + '"body":"t={{java.encodeURI(speakText)}}&v={{2 * 5}}&r={{speakSpeed * 2}}",'
    + '"header":{"Content-Type":"application/json"},"contentType":"audio/mpeg"}');
  eq(withHeader.ok, true, '带 header/contentType 的 JSON 解析成功');
  eq(withHeader.method, 'POST', 'POST 方法识别');
  ok(withHeader.bodyTemplate.indexOf('t={{speakTextEncoded}}') >= 0, '单层 encodeURI 翻译');
  ok(withHeader.bodyTemplate.indexOf('&v=10') >= 0, '纯常量乘法表达式求值');
  ok(withHeader.bodyTemplate.indexOf('&r={{speakSpeed}}') >= 0, '含 speakSpeed 的乘法直连语速');
  ok(withHeader.headerText.indexOf('Content-Type') >= 0, 'header 对象转文本');
  eq(withHeader.contentType, 'audio/mpeg', 'contentType 提取');
  const unknown = IMPORT.parseAndroidTtsSource(
    'https://x.com/tts,{"body":"t={{unknownFunc(speakText)}}"}');
  ok(unknown.bodyTemplate.indexOf('{{unknownFunc(speakText)}}') >= 0,
    '不认识的表达式原样保留');
  eq(IMPORT.parseAndroidTtsSource('https://x.com/tts,{bad json}').ok, false,
    '坏 JSON 返回失败');
  eq(IMPORT.parseAndroidTtsSource('').ok, false, '空输入返回失败');

  // 重复 voiceId 的 DUI 合成地址：服务端直接 400，导入期必须提示而不静默选一个
  const dui = IMPORT.parseAndroidTtsSource(
    'https://dds.dui.ai/runtime/v1/synthesize?voiceId=madoufp_yubo'
    + '&text={{java.encodeURI(java.encodeURI(speakText))}}'
    + '&speed=0.9&volume=100&audioType=wav&voiceId=yukaimp');
  eq(dui.ok, true, 'DUI 地址格式可解析');
  eq(dui.urlTemplate.indexOf('text={{speakTextDoubleEncoded}}') >= 0, true,
    'DUI 双重 java.encodeURI 正确翻译');
  ok(dui.hint.indexOf('voiceId') >= 0 && dui.hint.indexOf('400') >= 0,
    '重复 voiceId 给出 400 风险提示（不静默删参数）');
  const duiLinked = IMPORT.parseAndroidTtsSource(
    'https://dds.dui.ai/runtime/v1/synthesize?voiceId=madoufp_yubo'
    + '&text={{java.encodeURI(java.encodeURI(speakText))}}'
    + '&speed={{speakSpeedInverse}}&volume=100&audioType=wav');
  ok(duiLinked.urlTemplate.indexOf('&speed={{speakSpeedInverse}}&') >= 0,
    'Android 导入保留 {{speakSpeedInverse}} 运行时占位符');
  const duiFixed = IMPORT.parseAndroidTtsSource(
    'https://dds.dui.ai/runtime/v1/synthesize?voiceId=madoufp_yubo'
    + '&text={{java.encodeURI(java.encodeURI(speakText))}}'
    + '&speed=0.9&volume=100&audioType=wav');
  eq(duiFixed.hint.indexOf('重复') >= 0, false, '去掉重复 voiceId 后不再告警');

  // DUI speed 是时长倍率（越大越慢，实测有效区间 0.5..2.0），模板用 {{speakSpeedInverse}} 联动
  const duiProfile = httpProfile({
    name: 'DUI',
    urlTemplate: 'https://dds.dui.ai/runtime/v1/synthesize?voiceId=madoufp_yubo'
      + '&text={{speakTextDoubleEncoded}}&speed={{speakSpeedInverse}}'
      + '&volume=100&audioType=wav',
  });
  const duiReq1 = ENGINE.HttpTtsEngine.prepareRequest(duiProfile, '你好世界', '', 1.0);
  ok(duiReq1.url.indexOf('&speed=1.00&') > 0, 'DUI 1.0x → speed=1.00');
  const duiReqFast = ENGINE.HttpTtsEngine.prepareRequest(duiProfile, '你好世界', '', 2.0);
  ok(duiReqFast.url.indexOf('&speed=0.50&') > 0, 'DUI 2.0x → speed=0.50（更快）');
  const duiReqSlow = ENGINE.HttpTtsEngine.prepareRequest(duiProfile, '你好世界', '', 0.5);
  ok(duiReqSlow.url.indexOf('&speed=2.00&') > 0, 'DUI 0.5x → speed=2.00（更慢）');
  const duiReqMid = ENGINE.HttpTtsEngine.prepareRequest(duiProfile, '你好%世界', '', 1.5);
  ok(duiReqMid.url.indexOf('&speed=0.67&') > 0, 'DUI 1.5x → speed=0.67');
  ok(duiReqMid.url.indexOf('text=%25E4%25BD%25A0%25E5%25A5%25BD%2525%25E4%25B8%2596%25E7%2595%258C') > 0,
    'DUI 文本双重编码（含 % 也安全）');

  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((e) => {
  console.log('测试脚本自身异常: ' + (e && e.stack ? e.stack : e));
  process.exit(2);
});
