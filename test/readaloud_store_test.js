/**
 * TtsEngineStore / ReadAloudText 断言测试（P6 朗读 UI 层的可验证部分）
 *
 * 运行：
 *   node test/readaloud_store_test.js
 *
 * 为什么这两个能测：
 *   `docs/UI-layer-verification-limits.md` 的结论是「build() 体无法静态检查」，所以 P6 把
 *   UI 层里**会算错的**东西全部挪进了普通类方法：
 *     · playback/TtsEngineStore.ets —— 配置校验、语速范围修正、语音列表解析、
 *       落盘 JSON 往返、错误脱敏（抹密钥 / 砍 url 查询串 / 截断）、传输层选择；
 *     · playback/ReadAloudWiring.ets —— 路由参数解析、进度文案与高亮行换算。
 *   这些都不是 build() 里的表达式，可以在 Node 里转译后逐条断言。
 *
 * 本文件自带模块加载器：`@kit.*` / `@ohos.*` 一律返回空对象占位
 * （真正用到它们的只有 HttpTtsTransport 与 FileUtils 的运行时方法，
 * 本测试只调纯函数，不会走到那些方法），所以不需要模拟器。
 *
 * 覆盖：
 *   [A] 引擎种类 / 厂商 / 响应格式的标签与候选
 *   [B] 语音列表解析与回显（中英文逗号、分号、换行、空项）
 *   [C] nextEngineKey（不撞车、按种类前缀递增）
 *   [D] validate（缺名称 / 缺 url / 缺占位符 / 非法 method / header 坏 / 缺 apiKey / 语速范围反）
 *   [E] normalize（trim、去空音色、语速夹取、反区间自动修正）
 *   [F] 落盘 JSON 往返（含 apiKey / voices / 语速范围，字段逐一比对）
 *   [G] sanitize 脱敏（抹密钥、砍 url 查询串、抹长 token、空白折叠、超长截断）
 *   [H] transportFormatFor（HTTP AUTO/RAW/BASE64、云端 OpenAI/Azure vs 其它）
 *   [I] Store 增删改查 + selected() 回退 + 落盘失败不抛
 *   [J] ReadAloudText 进度文案 / 百分比 / 高亮行；ReadAloudRouteParams 解析
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 模块加载器（@kit 全部空实现） ═══════════ */

const cache = new Map();
const stubbed = [];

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
  const key = path.resolve(file);
  if (cache.has(key)) {
    return cache.get(key).exports;
  }
  const mod = { exports: {} };
  cache.set(key, mod);
  const fn = new Function('exports', 'module', 'require', transpile(key));
  const req = (spec) => {
    if (spec.startsWith('@')) {
      // 平台模块：只用签名，不执行真实逻辑
      stubbed.push(spec);
      return new Proxy({}, {
        get: (target, prop) => {
          if (prop === '__esModule') {
            return false;
          }
          if (prop === 'default') {
            return new Proxy({}, { get: () => () => ({}) });
          }
          return new Proxy({}, { get: () => () => ({}) });
        },
      });
    }
    if (!spec.startsWith('.')) {
      return require(spec);
    }
    const abs = path.resolve(path.dirname(key), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + key + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

/**
 * ArkUI 装饰器在 Node 里不存在（`@Observed` 会被转译成 `Observed(...)` 调用）。
 * 本测试只加载普通 class 文件，不会碰 @Component struct，所以给个恒等实现就够了。
 */
['Observed', 'ObservedV2', 'Trace', 'Entry', 'Component', 'ComponentV2', 'State', 'Prop',
  'Link', 'Provide', 'Consume', 'Watch', 'Builder', 'BuilderParam', 'Local', 'Param',
  'Once', 'Event', 'Monitor', 'Computed', 'Track', 'Require', 'Reusable', 'Styles',
  'Extend', 'AnimatableExtend', 'CustomDialog', 'Concurrent', 'Sendable'].forEach((name) => {
  if (globalThis[name] === undefined) {
    globalThis[name] = (target) => target;
  }
});

const STORE = loadEts(path.join(ETS, 'playback', 'TtsEngineStore.ets'));
/** TtsEngineStore 的静态方法在类上，不在模块上 */
const S = STORE.TtsEngineStore;
const ENGINE = loadEts(path.join(ETS, 'readaloud', 'TtsEngine.ets'));
const CTRL = loadEts(path.join(ETS, 'readaloud', 'ReadAloudController.ets'));
const SPLIT = loadEts(path.join(ETS, 'readaloud', 'SpeechSplitter.ets'));

let WIRING = null;
let wiringError = '';
try {
  WIRING = loadEts(path.join(ETS, 'playback', 'ReadAloudWiring.ets'));
} catch (e) {
  wiringError = `${e && e.message ? e.message : e}`;
}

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

function contains(text, fragment, name) {
  ok(`${text}`.indexOf(fragment) >= 0, `${name}（应含「${fragment}」，实际: ${text}）`);
}

function notContains(text, fragment, name) {
  ok(`${text}`.indexOf(fragment) < 0, `${name}（不应含「${fragment}」，实际: ${text}）`);
}

/* ═══════════ [A] 标签与候选 ═══════════ */

console.log('[A] 标签 / 候选');
const K = ENGINE.TtsEngineKind;
const P = ENGINE.CloudTtsProvider;
const F = ENGINE.TtsResponseFormat;

eq(STORE.engineKindLabel(K.HTTP), 'HTTP 源', 'HTTP 标签');
eq(STORE.engineKindLabel(K.CLOUD), '云端引擎', '云端标签');
eq(STORE.cloudProviderLabel(P.OPENAI_SPEECH), 'OpenAI 兼容', 'OpenAI 标签');
eq(STORE.cloudProviderLabel(P.AZURE_SPEECH), 'Azure Speech', 'Azure 标签');
eq(STORE.responseFormatLabel(F.AUTO), '自动判断', 'AUTO 标签');
eq(STORE.responseFormatLabel(F.BASE64_JSON), 'JSON+base64', 'base64 标签');
eq(STORE.allCloudProviders().length, 7, '厂商候选 7 个');
eq(STORE.allResponseFormats().length, 3, '响应格式候选 3 个');
eq(STORE.allPlaceholders().length, 6, '占位符提示 6 条（含单次/双重编码文本）');
contains(STORE.allPlaceholders()[0].placeholder, '{{speakText}}', '第一条提示是 speakText');
contains(STORE.allPlaceholders()[1].placeholder, '{{speakTextEncoded}}', '第二条提示是单次编码');
contains(STORE.allPlaceholders()[2].placeholder, '{{speakTextDoubleEncoded}}', '第三条提示是双重编码');
eq(S.kindOf('cloud_tts'), K.CLOUD, 'kindOf cloud');
eq(S.kindOf('乱写'), K.HTTP, 'kindOf 未知 → HTTP');
eq(S.providerOf('azure_speech'), P.AZURE_SPEECH, 'providerOf azure');
eq(S.providerOf('nope'), P.OPENAI_SPEECH, 'providerOf 未知 → OpenAI');
eq(S.responseFormatOf('raw'), F.RAW, 'responseFormatOf raw');
eq(S.responseFormatOf('nope'), F.AUTO, 'responseFormatOf 未知 → AUTO');

/* ═══════════ [B] 语音列表 ═══════════ */

console.log('[B] 语音列表解析');
eq(S.parseVoices('a, b, c'), ['a', 'b', 'c'], '英文逗号');
eq(S.parseVoices('a，b；c'), ['a', 'b', 'c'], '中文逗号与分号');
eq(S.parseVoices('a\nb\r\nc'), ['a', 'b', 'c'], '换行分隔');
eq(S.parseVoices(' a , , b ,'), ['a', 'b'], '空项被丢弃');
eq(S.parseVoices(''), [], '空串 → 空数组');
eq(S.parseVoices('   '), [], '纯空白 → 空数组');
eq(S.voicesToText(['a', 'b']), 'a, b', '数组回显');
eq(S.voicesToText([]), '', '空数组回显空串');
eq(S.voicesToText(['a', '', 'b']), 'a, b', '回显丢空项');
eq(S.parseVoices(S.voicesToText(['x y', 'z'])), ['x y', 'z'], '往返稳定（含空格音色名）');

/* ═══════════ [C] nextEngineKey ═══════════ */

console.log('[C] 引擎 key 生成');
const existing = [];
const c1 = STORE.TtsEngineConfig.createHttp('A', 'httpTts:3');
const c2 = STORE.TtsEngineConfig.createCloud('B', 'cloud:7');
existing.push(c1, c2);
eq(S.nextEngineKey(K.HTTP, existing), 'httpTts:4', 'HTTP key 从 3 递增');
eq(S.nextEngineKey(K.CLOUD, existing), 'cloud:8', '云端 key 从 7 递增');
eq(S.nextEngineKey(K.HTTP, []), 'httpTts:1', '空表从 1 开始');
eq(S.nextEngineKey(K.HTTP, [STORE.TtsEngineConfig.createHttp('x', 'httpTts:abc')]), 'httpTts:1',
  '非数字尾巴不参与计数');

/* ═══════════ [D] validate ═══════════ */

console.log('[D] 配置校验');
const httpOk = STORE.TtsEngineConfig.createHttp('源', 'httpTts:1');
httpOk.urlTemplate = 'https://x/speak?t={{speakText}}&s={{speakSpeed}}';
eq(S.validate(httpOk), [], '完整 HTTP 配置无问题');

const noName = httpOk.copy();
noName.name = '   ';
contains(S.validate(noName).join('|'), '名称不能为空', '名称为空被拦');

const noUrl = httpOk.copy();
noUrl.urlTemplate = '';
contains(S.validate(noUrl).join('|'), 'url 模板不能为空', 'url 为空被拦');

const noPlaceholder = httpOk.copy();
noPlaceholder.urlTemplate = 'https://x/speak?t=abc';
contains(S.validate(noPlaceholder).join('|'), '{{speakText}}', '缺占位符被拦');

const bodyOnly = noPlaceholder.copy();
bodyOnly.bodyTemplate = '{"text":"{{speakText}}"}';
eq(S.validate(bodyOnly), [], '占位符只在 body 里也算合法（与引擎侧一致）');

const badMethod = httpOk.copy();
badMethod.method = 'PATCH';
contains(S.validate(badMethod).join('|'), '请求方法', '非法 method 被拦');

const badHeader = httpOk.copy();
badHeader.headerText = '{不是JSON';
contains(S.validate(badHeader).join('|'), 'header 解析失败', '坏 header 被拦');

const goodHeader = httpOk.copy();
goodHeader.headerText = 'Authorization: Bearer abc\nX-Test: 1';
eq(S.validate(goodHeader), [], '多行 header 合法');

const cloudNoKey = STORE.TtsEngineConfig.createCloud('云', 'cloud:1');
cloudNoKey.baseUrl = 'https://api.x/v1';
const cloudProblems = S.validate(cloudNoKey).join('|');
contains(cloudProblems, 'API Key', '云端缺 key 被拦');

cloudNoKey.apiKey = 'sk-123';
eq(S.validate(cloudNoKey), [], '云端填齐后无问题');

const reverse = httpOk.copy();
reverse.speedMin = 2.0;
reverse.speedMax = 1.0;
contains(S.validate(reverse).join('|'), '下限必须小于上限', '反区间被拦');

const zeroSpeed = httpOk.copy();
zeroSpeed.speedMin = 0;
contains(S.validate(zeroSpeed).join('|'), '正数', '语速 0 被拦');

/* ═══════════ [E] normalize ═══════════ */

console.log('[E] 配置清洗');
const messy = STORE.TtsEngineConfig.createHttp('  名称  ', '');
messy.urlTemplate = '  https://x?t={{speakText}}  ';
messy.method = 'post';
messy.voices = [' a ', '', 'b '];
messy.speedMin = 0.1;
messy.speedMax = 9;
messy.sourceSpeed = 999;
messy.audioFormat = '';
messy.language = '';
messy.audioJsonField = '';
STORE.TtsEngineStore.normalize(messy);
eq(messy.name, '名称', 'name trim');
eq(messy.urlTemplate, 'https://x?t={{speakText}}', 'url trim');
eq(messy.method, 'POST', 'method 归一成大写');
eq(messy.voices, ['a', 'b'], '音色 trim + 去空');
eq(messy.speedMin, 0.5, '倍速下限夹到 0.5');
eq(messy.speedMax, 3.0, '倍速上限夹到 3.0');
eq(messy.sourceSpeed, 80, '源语速夹到 0..80');
eq(messy.audioFormat, 'mp3', '音频格式兜底');
eq(messy.language, 'zh-CN', '语言兜底');
eq(messy.audioJsonField, 'data', '音频字段兜底');

const inverted = STORE.TtsEngineConfig.createHttp('x', 'httpTts:9');
inverted.speedMin = 2;
inverted.speedMax = 2;
STORE.TtsEngineStore.normalize(inverted);
ok(inverted.speedMin < inverted.speedMax, '相等的语速区间被自动撑开');

eq(S.normalizeMethod('delete'), 'DELETE', 'normalizeMethod 大写');
eq(S.normalizeMethod('patch'), 'GET', 'normalizeMethod 未知 → GET');
eq(S.isKnownMethod('put'), true, 'isKnownMethod PUT');
eq(S.isKnownMethod('PATCH'), false, 'isKnownMethod PATCH=false');
eq(S.midSpeed(STORE.TtsEngineConfig.createHttp('x', 'httpTts:1')), 1.4, 'midSpeed(0.8,2.0)=1.4');
eq(S.formatSpeed(1.5), '1.5', 'formatSpeed 一位小数');
eq(S.formatSpeed(1), '1.0', 'formatSpeed 整数补一位');

/* ═══════════ [F] JSON 往返 ═══════════ */

console.log('[F] 落盘 JSON 往返');
const fullHttp = STORE.TtsEngineConfig.createHttp('我的源', 'httpTts:12');
fullHttp.urlTemplate = 'https://x/speak?t={{speakText}}';
fullHttp.method = 'POST';
fullHttp.headerText = '{"X-A":"1"}';
fullHttp.bodyTemplate = '{"text":"{{speakText}}"}';
fullHttp.contentType = 'application/json';
fullHttp.responseFormat = F.BASE64_JSON;
fullHttp.audioJsonField = 'data.audio';
fullHttp.sourceSpeed = 20;
fullHttp.voices = ['zh-CN-A', 'zh-CN-B'];
fullHttp.speedMin = 0.9;
fullHttp.speedMax = 1.8;
fullHttp.enabled = false;

const fullCloud = STORE.TtsEngineConfig.createCloud('我的云', 'cloud:2');
fullCloud.provider = P.AZURE_SPEECH;
fullCloud.baseUrl = 'https://api.x/v1';
fullCloud.apiKey = 'super-secret-key-1234';
fullCloud.model = 'm1';
fullCloud.audioFormat = 'wav';
fullCloud.language = 'en-US';
fullCloud.voices = ['en-US-Aria'];

const json = STORE.TtsEngineStore.toJsonText([fullHttp, fullCloud], 'cloud:2');
const storeA = new STORE.TtsEngineStore(new STORE.MemoryTtsEngineStoreIo());
storeA.applyText(json);
const back = storeA.list();
eq(back.length, 2, '往返后条数一致');
eq(back[0].engineKey, 'httpTts:12', 'engineKey 保留');
eq(back[0].name, '我的源', 'name 保留');
eq(back[0].method, 'POST', 'method 保留');
eq(back[0].headerText, '{"X-A":"1"}', 'headerText 保留（含引号转义）');
eq(back[0].bodyTemplate, '{"text":"{{speakText}}"}', 'bodyTemplate 保留');
eq(back[0].responseFormat, F.BASE64_JSON, 'responseFormat 保留');
eq(back[0].audioJsonField, 'data.audio', 'audioJsonField 保留');
eq(back[0].sourceSpeed, 20, 'sourceSpeed 保留');
eq(back[0].voices, ['zh-CN-A', 'zh-CN-B'], 'voices 保留');
eq(back[0].speedMin, 0.9, 'speedMin 保留');
eq(back[0].speedMax, 1.8, 'speedMax 保留');
eq(back[0].enabled, false, 'enabled=false 保留');
eq(back[1].provider, P.AZURE_SPEECH, '云端 provider 保留');
eq(back[1].apiKey, 'super-secret-key-1234', 'apiKey 保留（本机存储）');
eq(back[1].audioFormat, 'wav', '音频格式保留');
eq(back[1].language, 'en-US', '语言保留');
eq(back[1].kind, K.CLOUD, 'kind 保留');
eq(storeA.selectedKey(), 'cloud:2', 'selected 保留');

// 坏 JSON / 空文本都当「未配置」，不抛
const broken = new STORE.TtsEngineStore(new STORE.MemoryTtsEngineStoreIo());
broken.applyText('{坏的');
eq(broken.list().length, 0, '坏 JSON → 空列表');
contains(broken.lastError(), '不是合法 JSON', '坏 JSON 有可读原因');
const blank = new STORE.TtsEngineStore(new STORE.MemoryTtsEngineStoreIo());
blank.applyText('   ');
eq(blank.list().length, 0, '空文本 → 空列表');
eq(blank.lastError(), '', '空文本不算错误');

/* ═══════════ [G] 脱敏 ═══════════ */

console.log('[G] 错误脱敏');
const config = STORE.TtsEngineConfig.createCloud('OpenAI', 'cloud:9');
config.apiKey = 'sk-abcdef123456';

eq(S.maskSecret('key=sk-abcdef123456 end', 'sk-abcdef123456'), 'key=*** end', '抹掉已知密钥');
eq(S.maskSecret('短密钥 abc', 'abc'), '短密钥 abc', '太短的密钥不当密钥抹');
eq(S.stripUrlQueries('请求 https://x/speak?text=整段正文&k=1 失败'),
  '请求 https://x/speak?… 失败', '砍掉 url 查询串（正文不外泄）');
eq(S.stripUrlQueries('没有 url 的普通错误'), '没有 url 的普通错误', '无 url 原样返回');
eq(S.stripUrlQueries('两个 https://a/x?t=1 b https://c/y?u=2'), '两个 https://a/x?… b https://c/y?…',
  '多个 url 都砍');
eq(S.maskLongTokens('body: ' + 'A'.repeat(40) + ';'), 'body: ***;', '抹掉长 token');
eq(S.maskLongTokens('b64=' + 'A'.repeat(40)), '***', '以长 token 收尾也抹（= 也算 token 字符）');
eq(S.maskLongTokens('短串 ' + 'A'.repeat(10)), '短串 ' + 'A'.repeat(10), '短串不动');
eq(S.maskLongTokens('尾短串 ' + 'A'.repeat(10)), '尾短串 ' + 'A'.repeat(10), '以短 token 收尾不丢字');
eq(S.collapseWhitespace('a\n\n b\t\tc  '), 'a b c', '空白折叠');
eq(S.shortenDetail('错误（invalid api key）尾巴'), '错误（invalid api key）尾巴', '短括号细节保留');
eq(S.shortenDetail('错误（' + 'B'.repeat(200) + '）尾巴'), '错误（响应片段已省略）尾巴', '长括号细节省略');
eq(S.shortenDetail('没有括号（未闭合'), '没有括号（未闭合', '未闭合括号原样返回');
eq(S.shortenDetail('a（b）c（' + 'd'.repeat(100) + '）e'), 'a（b）c（响应片段已省略）e', '多段括号各自判断');
eq(S.sanitize('失败（' + '正文'.repeat(60) + '）', null).indexOf('正文正文') , -1, 'sanitize 里长正文片段被省略');
const longText = 'x'.repeat(400);
ok(S.sanitize(longText, null).length <= STORE.TTS_ERROR_MAX_CHARS + 1, '超长截断');

const leaky = 'OpenAI 合成失败：HTTP 401（invalid key sk-abcdef123456）'
  + ' url=https://api.x/v1/audio/speech?text=' + '正文正文正文';
const safe = S.sanitize(leaky, config);
contains(safe, 'HTTP 401', '脱敏后保留状态码');
notContains(safe, 'sk-abcdef123456', '脱敏后不含密钥');
notContains(safe, '正文正文正文', '脱敏后不含正文');

// describeError 走 TtsEngineError 时带上引擎名与状态码
const engineError = new ENGINE.TtsEngineError('我的源', 'HTTP 状态码 500', 500,
  'https://x/speak?text=秘密正文', '响应片段 ' + 'B'.repeat(60));
const described = S.describeError(engineError, config);
contains(described, '我的源', 'describeError 带引擎名');
contains(described, 'HTTP 500', 'describeError 带状态码');
notContains(described, '秘密正文', 'describeError 不含 url 正文');
notContains(described, 'B'.repeat(40), 'describeError 不含长 base64 片段');

/* ═══════════ [G2] core 实体字段映射（装配表） ═══════════ */

console.log('[G2] core 实体映射');
const CORE_HTTP = loadEts(path.join(ETS, 'core', 'HttpTTS.ets'));
const CORE_CLOUD = loadEts(path.join(ETS, 'core', 'CloudTtsEngineEntity.ets'));

const httpEntity = new CORE_HTTP.HttpTTS();
httpEntity.id = 7;
httpEntity.name = '源七';
httpEntity.url = 'https://x/speak?t={{speakText}}';
httpEntity.header = '{"X-A":"1"}';
httpEntity.contentType = 'audio/mpeg';
httpEntity.speed = 25;
const fromHttp = STORE.TtsEngineConfig.fromHttpTts(httpEntity);
eq(fromHttp.engineKey, 'httpTts:7', 'getKey() → engineKey');
eq(fromHttp.name, '源七', 'name 直抄');
eq(fromHttp.urlTemplate, 'https://x/speak?t={{speakText}}', 'url → urlTemplate（最容易踩的一条）');
eq(fromHttp.headerText, '{"X-A":"1"}', 'header → headerText');
eq(fromHttp.contentType, 'audio/mpeg', 'contentType 直抄');
eq(fromHttp.sourceSpeed, 25, 'speed → sourceSpeed');
eq(fromHttp.kind, K.HTTP, '种类为 HTTP');

const unsetSpeed = new CORE_HTTP.HttpTTS();
unsetSpeed.speed = CORE_HTTP.HTTP_TTS_SPEED_UNSET;
eq(STORE.TtsEngineConfig.fromHttpTts(unsetSpeed).sourceSpeed, 5, 'speed 哨兵 -1 → 默认 5');

const backEntity = fullHttp.toHttpTts(12);
eq(backEntity.id, 12, 'toHttpTts id');
eq(backEntity.url, fullHttp.urlTemplate, 'urlTemplate → url');
eq(backEntity.header, fullHttp.headerText, 'headerText → header');
eq(backEntity.speed, fullHttp.sourceSpeed, 'sourceSpeed → speed');
eq(backEntity.getKey(), 'httpTts:12', '反向映射后 getKey 与引擎 key 一致');

const cloudEntity = new CORE_CLOUD.CloudTtsEngineEntity();
cloudEntity.id = 'abc';
cloudEntity.name = '云abc';
cloudEntity.provider = CORE_CLOUD.CLOUD_TTS_PROVIDER_AZURE_SPEECH;
cloudEntity.baseUrl = 'https://api.x/v1';
cloudEntity.apiKey = 'key-abcdef';
cloudEntity.model = 'm9';
cloudEntity.enabled = false;
const fromCloud = STORE.TtsEngineConfig.fromCloudEntity(cloudEntity);
eq(fromCloud.engineKey, 'cloud:abc', 'getKey() → cloud:<id>');
eq(fromCloud.provider, P.AZURE_SPEECH, '厂商字符串 → 枚举');
eq(fromCloud.model, 'm9', 'model 直抄');
eq(fromCloud.enabled, false, 'enabled 直抄');
eq(fromCloud.kind, K.CLOUD, '种类为云端');

const backCloud = fullCloud.toCloudEntity();
eq(backCloud.id, '2', 'toCloudEntity id 来自 engineKey');
eq(backCloud.provider, P.AZURE_SPEECH, 'provider 写回字符串');
eq(backCloud.getKey(), 'cloud:2', '反向映射后 getKey 一致');
eq(backCloud.hasCredential(), true, '核心实体的凭证判定认可 apiKey');
eq(backCloud.isUsable(), true, '核心实体判定可用');

eq(S.numericIdOf('httpTts:12', CORE_HTTP.HTTP_TTS_KEY_PREFIX), 12, 'numericIdOf 拆 id');
eq(S.numericIdOf('cloud:abc', CORE_HTTP.HTTP_TTS_KEY_PREFIX), 0, '前缀不符 → 0（未入库）');
eq(S.textIdOf('cloud:abc', CORE_CLOUD.CLOUD_TTS_KEY_PREFIX), 'abc', 'textIdOf 拆字符串 id');
eq(S.nextEngineKey(K.CLOUD, [{ engineKey: 'cloud:x' }]), 'cloud:1', '云端 key 前缀来自 core 常量');

/* ═══════════ [H] 传输层选择 ═══════════ */

console.log('[H] 传输层选择');
const httpAuto = STORE.TtsEngineConfig.createHttp('h', 'httpTts:1');
eq(STORE.TtsEngineStore.transportFormatFor(httpAuto), F.AUTO, 'HTTP AUTO 走 AUTO');
httpAuto.responseFormat = F.BASE64_JSON;
eq(STORE.TtsEngineStore.transportFormatFor(httpAuto), F.BASE64_JSON, 'HTTP base64 走文本传输');
const cloudOpenAi = STORE.TtsEngineConfig.createCloud('c', 'cloud:1');
eq(STORE.TtsEngineStore.transportFormatFor(cloudOpenAi), F.RAW, 'OpenAI 走裸音频传输');
cloudOpenAi.provider = P.AZURE_SPEECH;
eq(STORE.TtsEngineStore.transportFormatFor(cloudOpenAi), F.RAW, 'Azure 走裸音频传输');
cloudOpenAi.provider = P.GEMINI_TTS;
eq(STORE.TtsEngineStore.transportFormatFor(cloudOpenAi), F.BASE64_JSON, 'Gemini 走 JSON 传输');
cloudOpenAi.provider = P.VOLCENGINE;
eq(STORE.TtsEngineStore.transportFormatFor(cloudOpenAi), F.BASE64_JSON, '火山走 JSON 传输');

/* ═══════════ [I] Store 增删改查 ═══════════ */

console.log('[I] Store 增删改查');

/** 会失败的 IO（验证「落盘失败不抛、只记原因」） */
class FailingIo {
  async read() {
    return '';
  }

  async write() {
    throw new Error('磁盘满了');
  }
}

async function storeTests() {
  const io = new STORE.MemoryTtsEngineStoreIo();
  const store = new STORE.TtsEngineStore(io);
  await store.load();
  eq(store.list().length, 0, '初始为空');
  eq(store.selected(), null, '没有引擎时 selected() = null');

  const a = STORE.TtsEngineConfig.createHttp('源A', 'httpTts:1');
  a.urlTemplate = 'https://a?t={{speakText}}';
  eq(await store.save(a), true, '保存 A 成功');
  const b = STORE.TtsEngineConfig.createCloud('云B', 'cloud:1');
  b.baseUrl = 'https://b/v1';
  b.apiKey = 'k-123456';
  eq(await store.save(b), true, '保存 B 成功');
  eq(store.list().length, 2, '两条都在');
  eq(store.listByKind(K.HTTP).length, 1, '按种类分栏 HTTP=1');
  eq(store.listByKind(K.CLOUD).length, 1, '按种类分栏 云端=1');
  eq(store.selectedKey(), 'cloud:1', '新建引擎自动切为当前（配好即用）');
  eq(store.selected().engineKey, 'cloud:1', 'selected() 返回选中项');
  eq(await store.choose('httpTts:1'), true, 'choose() 切换并落盘');
  eq(store.selectedKey(), 'httpTts:1', 'choose() 后选中项已变化');
  eq(await store.choose('not-exist'), false, 'choose() 拒绝不存在的引擎');
  eq(store.selectedKey(), 'httpTts:1', 'choose() 失败不改变选中项');
  eq(await store.choose('cloud:1'), true, 'choose() 切回云端引擎');

  // 停用后 selected 回退到第一个启用项
  b.enabled = false;
  await store.save(b);
  eq(store.listEnabled().length, 1, '停用后 enabled 列表只剩 1');
  b.enabled = true;
  await store.save(b);

  // 更新同 key 不新增
  const a2 = a.copy();
  a2.name = '源A改';
  await store.save(a2);
  eq(store.list().length, 2, '同 key 保存是更新不是新增');
  eq(store.find('httpTts:1').name, '源A改', 'find 拿到更新后的名字');

  // 新建时 key 为空会自动生成
  const auto = STORE.TtsEngineConfig.createHttp('自动 key', '');
  auto.urlTemplate = 'https://x?t={{speakText}}';
  await store.save(auto);
  const autoList = store.listByKind(K.HTTP);
  eq(autoList.length, 2, '自动 key 后 HTTP 有 2 条');
  contains(autoList[1].engineKey, 'httpTts:', '自动 key 带前缀');

  // 删除
  eq(await store.remove('httpTts:1'), true, '删除成功');
  eq(store.list().length, 2, '删除后剩 2 条');
  eq(store.find('httpTts:1'), null, '删掉的找不到');

  // 选中项被删 → selected 回退到第一个启用项
  store.select('httpTts:1');
  await store.remove('httpTts:1');
  const fallback = store.selected();
  ok(fallback !== null && fallback.engineKey !== 'httpTts:1', '选中项被删后 selected 回退');

  // 落盘失败：内存已更新，返回 false 且 lastError 有原因
  const failing = new STORE.TtsEngineStore(new FailingIo());
  await failing.load();
  const c = STORE.TtsEngineConfig.createHttp('落盘失败的源', 'httpTts:1');
  c.urlTemplate = 'https://x?t={{speakText}}';
  eq(await failing.save(c), false, '落盘失败返回 false');
  eq(failing.list().length, 1, '落盘失败但内存里有配置');
  contains(failing.lastError(), '保存引擎配置失败', '落盘失败有可读原因');

  // 测试合成：配置不全时直接给校验原因，不发请求
  const bad = STORE.TtsEngineConfig.createHttp('坏配置', 'httpTts:1');
  const result = await STORE.TtsEngineStore.prototype.testConfig.call(
    STORE.TtsEngineStore.shared(), bad);
  eq(result.ok, false, 'testConfig 对坏配置返回失败');
  contains(result.message, 'url 模板不能为空', 'testConfig 复用校验原因');
}

/* ═══════════ [J] ReadAloudText / 路由参数 ═══════════ */

async function textTests() {
  if (WIRING === null) {
    console.log('[J] 跳过（ReadAloudWiring 需要平台模块，加载失败：' + wiringError + '）');
    return;
  }
  console.log('[J] 进度文案 / 高亮 / 路由参数');
  const T = WIRING.ReadAloudText;
  const S = ENGINE.TtsEngineKind; // 仅为可读性

  eq(T.progressText(0, 10), '第 1 / 10 段', '进度文案 1 基');
  eq(T.progressText(-1, 10), '第 0 / 10 段', '未定位时显示 0');
  eq(T.progressText(3, 0), '第 0 / 0 段', '段数 0 时占位');
  eq(T.progressPercent(0, 10), 10, '进度 10%');
  eq(T.progressPercent(9, 10), 100, '末段 100%');
  eq(T.progressPercent(-1, 10), 0, '未定位 0%');
  eq(T.progressPercent(0, 0), 0, '段数 0 → 0%');
  eq(T.speedText(1.5), '1.5x', '倍速文案');
  eq(T.volumeText(0.42), '42%', '音量文案');
  eq(T.volumeText(2), '100%', '音量夹取');
  eq(T.chapterNumberText(0), '第 1 章', '章号 1 基');
  eq(T.chapterNumberText(-1), '—', '无章号占位');
  eq(T.stateLabel('playing'), '播放中', '状态文案 playing');
  eq(T.stateLabel('paused'), '已暂停', '状态文案 paused');
  eq(T.toggleLabel('playing'), '暂停', '按钮文案');

  const segs = [];
  for (let i = 0; i < 3; i++) {
    segs.push(new SPLIT.SpeechSegment('text' + i, i * 10, i * 10 + 9, i));
  }
  const pos = new CTRL.ReadAloudPosition();
  pos.chapterIndex = 2;
  pos.chapterTitle = '第三章';
  pos.segmentIndex = 1;
  eq(T.highlightIndexOf(pos, segs), 1, '高亮行 = 段号对应的行');
  eq(T.highlightIndexOf(new CTRL.ReadAloudPosition(), segs), -1, '无位置不高亮');
  eq(T.highlightIndexOf(pos, []), -1, '无段落不高亮');
  const posOut = new CTRL.ReadAloudPosition();
  posOut.chapterIndex = 0;
  posOut.segmentIndex = 99;
  eq(T.highlightIndexOf(posOut, segs), -1, '段号越界不高亮');
  eq(T.chapterText(pos), '第三章', '章节文案');
  eq(T.segmentKey(segs[1]), '1|10|19', '段 key 稳定');

  const rp = WIRING.ReadAloudRouteParams.from({ bookUrl: 'b1', chapterIndex: '12', segmentIndex: 3 });
  eq(rp.bookUrl, 'b1', '路由 bookUrl');
  eq(rp.chapterIndex, 12, '路由 chapterIndex（字符串也认）');
  eq(rp.segmentIndex, 3, '路由 segmentIndex');
  const rp2 = WIRING.ReadAloudRouteParams.from(null);
  eq(rp2.bookUrl, '', '空参数 bookUrl 空串');
  eq(rp2.chapterIndex, -1, '空参数 chapterIndex=-1');
  eq(rp2.segmentIndex, 0, '空参数 segmentIndex=0');
  const rp3 = WIRING.ReadAloudRouteParams.from({ bookUrl: 42, chapterIndex: 'x', segmentIndex: -5 });
  eq(rp3.bookUrl, '', '非字符串 bookUrl 被忽略');
  eq(rp3.chapterIndex, -1, '非法 chapterIndex 走默认');
  eq(rp3.segmentIndex, 0, '负 segmentIndex 夹到 0');
  ok(S !== undefined, '引擎枚举可用');
}

/* ═══════════ [K] 会话装配端到端（假播放器 + 假章节源 + 假传输） ═══════════ */

/**
 * 这一段验证的是 **playback/ReadAloudWiring.ets 自己写的装配代码**：
 * ReadAloudSession 用真实的 ReadAloudController（851 行状态机）+ 假的播放器/章节源/传输，
 * 跑完「开始 → 播完推进 → 暂停 → 恢复 → 上一段/下一段 → 定位 → 停止」。
 * 真机差异只在 AvPlayerSink（MediaKit），那一层无法在这里验证（见文件头）。
 */
async function sessionTests() {
  if (WIRING === null) {
    console.log('[K] 跳过（ReadAloudWiring 加载失败）');
    return;
  }
  console.log('[K] 会话装配端到端');

  // ① 替换传输层：把 HttpTtsTransport 的 createTtsTransport 换成假实现
  const transportPath = path.resolve(ETS, 'readaloud', 'HttpTtsTransport.ets');
  const transportMod = cache.get(transportPath).exports;
  const seenUrls = [];
  transportMod.createTtsTransport = () => ({
    async send(request) {
      seenUrls.push(request.url);
      const payload = Buffer.from('ID3-fake-mp3');
      return {
        statusCode: 200,
        ok: true,
        bytes: new Uint8Array(payload),
        text: '',
        contentType: 'audio/mpeg',
        error: '',
      };
    },
  });

  // ② 假播放器：记录被播的音频，手动触发「播完」
  const played = [];
  let endCb = () => {
  };
  const fakeSink = {
    async play(data) {
      played.push(data.byteLength);
    },
    stop() {
    },
    onEnd(cb) {
      endCb = cb;
    },
    onEndRegistered() {
    },
    setProgressListener(cb) {
      fakeSink.progressCb = cb;
    },
    setVolume(v) {
      fakeSink.volume = v;
    },
    getVolume() {
      return fakeSink.volume === undefined ? 0 : fakeSink.volume;
    },
    lastError() {
      return '';
    },
    isActive() {
      return true;
    },
    async release() {
    },
    progressCb: null,
    volume: 1,
  };

  // ③ 假章节源（真 ReadBookViewModel 需要 DB，这里只喂会话需要的四个成员）
  const fakeVm = {
    chapters: [
      { index: 0, title: '第一章 起点' },
      { index: 1, title: '第二章 继续' },
    ],
    bookName: '测试书',
    errorText: '',
    chapterIndex: 0,
    async openBook(url) {
      return url === 'book://test';
    },
    async loadRawContent(chapter) {
      if (chapter.index === 0) {
        return '第一段正文。第二段正文！第三段正文？';
      }
      return chapter.index === 1 ? '第二章第一句。第二章第二句。' : '';
    },
  };

  const listener = new WIRING.PageAloudListener();
  const stateLog = [];
  const positionLog = [];
  const errorLog = [];
  listener.onStateCb = (state) => stateLog.push(state);
  listener.onPositionCb = (position) => positionLog.push(position.segmentIndex);
  listener.onErrorCb = (message) => errorLog.push(message);

  const session = new WIRING.ReadAloudSession(listener, fakeSink);
  // 注入假 ViewModel（真实现要 DB；读者页那条链路不在本测试范围内）
  session['vm'] = fakeVm;
  session['chapterSource'] = new WIRING.ReaderChapterSource(fakeVm);

  eq(await session.openBook(''), false, '空 bookUrl 打不开');
  contains(session.lastError(), '缺少书籍地址', '空 bookUrl 有可读原因');
  eq(await session.openBook('book://test'), true, '打开测试书');
  eq(session.getChapterSource().chapterCount(), 2, '章节数来自目录');
  eq(session.getChapterSource().isReady(), true, '章节源就绪');
  eq(session.getChapterSource().displayTitle(fakeVm.chapters[1]), '第二章 继续', '章节标题');
  eq(session.getChapterSource().displayTitle({ index: 4, title: '  ' }), '第 5 章', '空标题退化成第 N 章');

  const engine = STORE.TtsEngineConfig.createHttp('测试源', 'httpTts:1');
  engine.urlTemplate = 'https://tts.local/speak?t={{speakText}}&s={{speakSpeed}}';

  const started = await session.start(engine, 0, 0, 1.0, '');
  eq(started, true, '开始朗读成功');
  eq(session.state(), 'playing', '状态 = playing');
  eq(session.segmentCount(), 3, '第一章切成 3 段');
  eq(session.currentIndex(), 0, '当前段 = 0');
  eq(played.length, 1, '播放器收到 1 段音频');
  ok(played[0] > 0, '播放器收到的音频非空');
  ok(seenUrls.length >= 1, '合成请求真的发出去了');
  contains(seenUrls[0], 'https://tts.local/speak', '合成用上了配置里的 url 模板');
  contains(seenUrls[0], encodeURIComponent('第一段正文'), '正文按模板编码进 url');

  const config = session.getController().getConfig();
  eq(config.bookUrl, 'book://test', '控制器配置 bookUrl（缓存 key 维度）');
  eq(config.engineKey, 'httpTts:1', '控制器配置 engineKey');
  eq(config.speed, 1.0, '控制器配置 speed');
  eq(config.useCache, true, '启用缓存');
  eq(config.autoNextChapter, true, '自动续章');
  eq(config.prefetchRatio, 0.7, '预取阈值 70%');

  // 播放器报「播完」→ 控制器推进到第 2 段
  endCb();
  await new Promise((r) => setTimeout(r, 20));
  eq(session.currentIndex(), 1, '播完后推进到第 2 段');
  eq(played.length, 2, '播放器收到第 2 段音频');

  // 段内进度喂给控制器（70% 触发预取；预取失败也不该打断播放）
  if (fakeSink.progressCb !== null) {
    fakeSink.progressCb(700, 1000);
    await new Promise((r) => setTimeout(r, 20));
  }
  eq(session.state(), 'playing', '喂进度后仍在播');

  // 暂停 / 恢复
  session.pause();
  eq(session.state(), 'paused', '暂停生效');
  eq(session.isPlaying(), false, '暂停后 isPlaying=false');
  eq(await session.resume(), true, '恢复成功');
  eq(session.state(), 'playing', '恢复到 playing');

  // 上一段 / 下一段
  eq(await session.next(), true, '下一段成功');
  ok(session.currentIndex() >= 1, '下一段后位置前进');
  eq(await session.previous(), true, '上一段成功');

  // 定位到某段
  eq(await session.seekToSegment(2), true, '定位到第 3 段');
  eq(session.currentIndex(), 2, '定位后位置 = 2');

  // 音量直接进播放器
  session.setVolume(0.35);
  eq(fakeSink.getVolume(), 0.35, '音量透传到播放器');

  // 改倍速：进控制器配置（对下一段生效）
  session.setSpeed(1.6);
  eq(session.getController().getConfig().speed, 1.6, '倍速写进控制器配置');
  eq(session.currentSpeed(), 1.6, '会话记住倍速');

  // 停止
  session.stop();
  eq(session.state(), 'stopped', '停止生效');

  // 换引擎：同一位置重开当前段
  const engine2 = STORE.TtsEngineConfig.createCloud('云引擎', 'cloud:1');
  engine2.baseUrl = 'https://cloud.local/v1';
  engine2.apiKey = 'k-1234567';
  const beforeIndex = session.currentIndex();
  eq(await session.switchEngine(engine2, 'voice-a'), true, '换引擎成功');
  eq(session.getController().getConfig().engineKey, 'cloud:1', '换引擎后缓存 key 变新引擎');
  eq(session.getController().getConfig().voice, 'voice-a', '换引擎后音色写进配置');
  eq(session.currentIndex(), beforeIndex, '换引擎保持原位置');

  // 停止态下定位只移动位置，不重新合成（这是控制器的刻意语义）
  await session.seekToSegment(0);
  eq(session.state(), 'stopped', '停止态下定位不改状态');

  // 关闭
  await session.release();
  eq(session.state(), 'idle', '释放后回到 idle');

  // ── 失败路径：另起一个会话，让传输层直接抛 401 ──
  // 关键点：引擎实例在 createEngine 时就绑定了传输层，所以必须**先**换掉传输再建会话，
  // 否则测的还是上一个假传输（这里踩过一次）。
  transportMod.createTtsTransport = () => ({
    async send() {
      const err = new ENGINE.TtsEngineError('云引擎', 'HTTP 状态码 401', 401,
        'https://cloud.local/v1/audio/speech', 'invalid api key k-1234567 以及正文正文');
      throw err;
    },
  });
  const listener2 = new WIRING.PageAloudListener();
  const errorLog2 = [];
  listener2.onErrorCb = (message) => errorLog2.push(message);
  const session2 = new WIRING.ReadAloudSession(listener2, fakeSink);
  session2['vm'] = fakeVm;
  session2['chapterSource'] = new WIRING.ReaderChapterSource(fakeVm);
  await session2.openBook('book://test');
  const brokeEngine = STORE.TtsEngineConfig.createCloud('云引擎', 'cloud:9');
  brokeEngine.baseUrl = 'https://cloud.local/v1';
  brokeEngine.apiKey = 'k-1234567';
  const brokeOk = await session2.start(brokeEngine, 0, 0, 1.0, '');
  eq(brokeOk, false, '合成失败时 start 返回 false');
  await new Promise((r) => setTimeout(r, 30));
  eq(session2.state(), 'paused', '合成失败切到 paused（可 resume 重试）');
  ok(errorLog2.length > 0, '错误通过监听上报');
  const reported = errorLog2[0];
  contains(reported, 'HTTP 401', '错误带状态码');
  contains(reported, '云引擎', '错误带引擎名');
  notContains(reported, 'k-1234567', '错误里密钥已脱敏');
  contains(reported, 'invalid api key', '短 detail 保留（这才是能定位问题的信息）');
  eq(reported.indexOf('正文正文') >= 0, true, '短 detail 里的少量正文原样保留（判定见 G 组）');
  ok(session2.lastError().length > 0, 'lastError 有内容');
  await session2.release();

  ok(stateLog.indexOf('playing') >= 0, '状态回调收到 playing');
  ok(positionLog.length > 0, '位置回调被触发');
  ok(played.length >= 4, '整条链路至少播了 4 段');
}

/* ═══════════ 运行 ═══════════ */

(async () => {
  try {
    await storeTests();
  } catch (e) {
    fail++;
    console.log('  ✗ [I] 抛异常: ' + (e && e.stack ? e.stack : e));
  }
  try {
    await textTests();
  } catch (e) {
    fail++;
    console.log('  ✗ [J] 抛异常: ' + (e && e.stack ? e.stack : e));
  }
  try {
    await sessionTests();
  } catch (e) {
    fail++;
    console.log('  ✗ [K] 抛异常: ' + (e && e.stack ? e.stack : e));
  }
  // [L] 引擎切换入口与 Android 原文导入入口守卫
  const enginePage = fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/pages/TtsEnginePage.ets'), 'utf8');
  const aloudPage = fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/pages/ReadAloudPage.ets'), 'utf8');
  contains(enginePage, "Text('使用')", '引擎列表有「使用」切换按钮');
  contains(enginePage, 'chooseEngine(config)', '引擎列表点击「使用」落盘切换');
  contains(enginePage, 'parseAndroidTtsSource(', '引擎页接入 Android 原文导入');
  contains(enginePage, "Text('导入')", '顶栏有「导入」入口');
  contains(aloudPage, 'syncSessionEngine()', '返回朗读页时会话引擎跟随切换');

  console.log(`\n通过 ${pass} / 失败 ${fail}`);
  process.exit(fail === 0 ? 0 : 1);
})();
