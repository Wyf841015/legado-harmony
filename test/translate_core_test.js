/**
 * translate/ 核心逻辑断言测试 —— 用 ohos-typescript 把 .ets 转成 CommonJS 后真的跑一遍
 *
 * 运行：
 *   node test/translate_core_test.js
 *
 * 覆盖（对应任务验收项，每条都有断言）：
 *   [1] 分块边界：不拆断句子（长段降级到逗号、无标点才硬切）；每块 ≤ 生效上限
 *   [2] 拼回：段落数 / 行数 / 空行分隔符与原文一致；全失败时逐字还原原文
 *   [3] 并发峰值：峰值 == min(并发, 任务数)，且引擎侧观测的最大并发不超上限
 *   [4] 失败隔离：失败段保留原文，其余段照常翻；重试次数与请求次数可数
 *   [5] 去重命中：同段只请求一次；第二次调用命中缓存零请求
 *   [6] TranslateCache：LRU 淘汰顺序、往返序列化、哈希稳定、语言对隔离
 *   [7] TranslateEngine：语言识别、gtx URL 组串、gtx/彩云响应解析（用假 HttpClient）
 *   [8] DictLookup：中文 1-4 字滑窗、英文空格/连字符边界、优先级合并、单字典失败隔离
 *
 * 不变式在 [2] 组统一校验（每个用例题材都跑）：
 *   · outcome.text 的行数 === 原文（\r\n 归一化后）行数
 *   · outcome.text 的段落数 === 原文段落数
 *   · 不丢字：拼回的可见字符（去掉译文标记后）与原文一致（仅在「全部失败」用例上做严格比对）
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 1. 迷你模块加载器（.ets → CommonJS） ═══════════ */

/**
 * 假 HttpClient：TranslateEngine 里 import 的是 net/HttpClient，这里整模块替换掉。
 * 只有被测的**纯逻辑**（组 URL / 解析响应 / 语言识别）会被执行，真实网络一行都不碰。
 */
const httpLog = [];
const httpState = {
  handler: async (url, body) => ({
    ok: true, code: 200, body: '{}', headers: new Map(), finalUrl: url,
    error: '', cookies: '', charset: 'utf-8', callTime: 1,
  }),
};

const httpStub = {
  HttpClient: {
    get: async (url) => {
      httpLog.push(url);
      return await httpState.handler(url);
    },
    post: async (url, body) => {
      httpLog.push(url);
      return await httpState.handler(url, body);
    },
  },
  StrResponse: class {},
  RequestMethod: { GET: 0, POST: 1 },
  DEFAULT_USER_AGENT: 'test-agent',
};

/** @kit.* / @ohos.* 一律给一个万能 Proxy（被调用的平台 API 在断言里不会真的求值） */
function kitStub(name) {
  const target = function () {
    return stub;
  };
  const stub = new Proxy(target, {
    get(t, prop) {
      if (prop === 'then' || prop === Symbol.toPrimitive || typeof prop === 'symbol') {
        return undefined;
      }
      return stub;
    },
    apply() {
      return stub;
    },
    construct() {
      return stub;
    },
  });
  return stub;
}

const moduleCache = new Map();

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
  if (moduleCache.has(file)) {
    return moduleCache.get(file).exports;
  }
  const mod = { exports: {} };
  moduleCache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    if (spec.startsWith('@kit.') || spec.startsWith('@ohos.') || spec.startsWith('@system.')) {
      return kitStub(spec);
    }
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
    // 网络层整体替换（引擎断言只看组串与解析，不碰真网络）
    if (target === path.join(ETS, 'net', 'HttpClient.ets')) {
      return httpStub;
    }
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

/* ═══════════ 2. 加载被测模块 ═══════════ */

const BATCH = loadEts(path.join(ETS, 'translate', 'TranslateBatcher.ets'));
const CACHE = loadEts(path.join(ETS, 'translate', 'TranslateCache.ets'));
const ENGINE = loadEts(path.join(ETS, 'translate', 'TranslateEngine.ets'));
const DICT = loadEts(path.join(ETS, 'translate', 'DictLookup.ets'));
const SEM = loadEts(path.join(ETS, 'net', 'Semaphore.ets'));
const CODEC = loadEts(path.join(ETS, 'utils', 'Codec.ets'));

// @kit.ArkTS 是被 Proxy 打桩的：Codec.percentEncode 会用 TextEncoder 拿真实字节，
// 在 Node 里跑不通。这里把「URL 组件编码」换成 Node 的 encodeURIComponent ——
// 两者的保留字符集一致（RFC 3986 unreserved + !'()*），断言的是同一件事。
CODEC.Codec.encodeUriComponent = (text) => encodeURIComponent(text);

const {
  TranslateBatcher, BatchConfig, planText, assemblePlan, splitLines, normalizeNewlines,
  countLines, countParagraphs, DEFAULT_CONCURRENCY, MAX_CONCURRENCY_LIMIT,
  splitLineIntoSpans,
} = BATCH;
const { TranslateCache, hashText, cacheKeyOf } = CACHE;
const {
  detectLanguage, analyzeText, hasTranslatableText, GoogleTranslateEngine,
  CaiyunTranslateEngine, TranslateEngineRegistry, GOOGLE_MAX_CHARS_PER_REQUEST,
} = ENGINE;
const {
  DictLookup, DictEntry, DictResult, DictLookupConfig, extractWord, extractCandidates,
} = DICT;

/* ═══════════ 3. 断言 mini 框架 ═══════════ */

let pass = 0;
let fail = 0;
const failures = [];

function ok(cond, name) {
  if (cond) {
    pass++;
  } else {
    fail++;
    failures.push(name);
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
    failures.push(name);
    console.log(`  ✗ ${name}\n      实际: ${a}\n      期望: ${e}`);
  }
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

/* ═══════════ 4. 假引擎 / 假字典 ═══════════ */

class FakeEngine {
  constructor(opts) {
    const o = opts || {};
    this.name = o.name || 'fake';
    if (o.maxCharsPerRequest !== undefined) {
      this.maxCharsPerRequest = o.maxCharsPerRequest;
    }
    this.delayMs = o.delayMs || 0;
    this.transform = o.transform || ((t) => '【' + t + '】');
    this.shouldFail = o.shouldFail || (() => false);
    this.calls = [];
    this.inFlight = 0;
    this.maxInFlight = 0;
    this.attempts = new Map();
  }

  async translate(text, from, to) {
    this.calls.push(text);
    this.inFlight++;
    if (this.inFlight > this.maxInFlight) {
      this.maxInFlight = this.inFlight;
    }
    try {
      if (this.delayMs > 0) {
        await sleep(this.delayMs);
      }
      const n = (this.attempts.get(text) || 0) + 1;
      this.attempts.set(text, n);
      if (this.shouldFail(text, n)) {
        throw new Error('fake failure: ' + text.substring(0, 6));
      }
      return this.transform(text);
    } finally {
      this.inFlight--;
    }
  }

  /** 某段文本被请求了几次 */
  countOf(text) {
    return this.calls.filter((t) => t === text).length;
  }
}

/** 假字典查询器：按字典名返回条目，可指定某个字典抛错/延迟 */
class FakeDictProvider {
  constructor(byDict, opts) {
    const o = opts || {};
    this.byDict = byDict || {};
    this.throwOn = o.throwOn || [];
    this.delayMs = o.delayMs || 0;
    this.calls = [];
    this.inFlight = 0;
    this.maxInFlight = 0;
  }

  async query(word, rule) {
    this.calls.push(rule.name + ':' + word);
    this.inFlight++;
    if (this.inFlight > this.maxInFlight) {
      this.maxInFlight = this.inFlight;
    }
    try {
      if (this.delayMs > 0) {
        await sleep(this.delayMs);
      }
      if (this.throwOn.indexOf(rule.name) >= 0) {
        throw new Error('网络不通');
      }
      const defs = this.byDict[rule.name] || [];
      const out = [];
      for (const d of defs) {
        const e = new DictEntry(word, rule.name, rule.sortNumber);
        e.definitions = [d];
        out.push(e);
      }
      return out;
    } finally {
      this.inFlight--;
    }
  }
}

function makeRule(name, sortNumber, enabled) {
  const r = new (loadEts(path.join(ETS, 'core', 'DictRule.ets')).DictRule)();
  r.name = name;
  r.urlRule = 'https://dict.example.com/?q={{key}}';
  r.sortNumber = sortNumber === undefined ? 0 : sortNumber;
  r.enabled = enabled === undefined ? true : enabled;
  return r;
}

function makeBatcher(engine, cfgPatch) {
  const cfg = new BatchConfig();
  if (cfgPatch) {
    Object.keys(cfgPatch).forEach((k) => {
      cfg[k] = cfgPatch[k];
    });
  }
  return new TranslateBatcher(engine, new TranslateCache(), cfg);
}

/* ═══════════ 5. 不变式校验 ═══════════ */

/** 行数 / 段落数与原文一致 —— 每个翻译用例都跑 */
function checkStructure(original, outcome, label) {
  const norm = normalizeNewlines(original);
  ok(countLines(outcome.text) === countLines(norm),
    `${label}: 行数与原文一致（${countLines(outcome.text)} vs ${countLines(norm)}）`);
  ok(countParagraphs(outcome.text) === countParagraphs(norm),
    `${label}: 段落数与原文一致（${countParagraphs(outcome.text)} vs ${countParagraphs(norm)}）`);
}

/** 生成一段 n 句的正文（每句 12 字，句末带句号） */
function makeSentences(n, tag) {
  const t = tag || '甲乙丙丁戊己庚辛壬癸';
  const out = [];
  for (let i = 0; i < n; i++) {
    out.push(`第${i}句${t.substring(0, 8)}。`);
  }
  return out.join('');
}

/* ═══════════ 6. 用例 ═══════════ */

async function groupChunking() {
  console.log('\n[1] 分块边界（不拆断句子 / 不超上限）');
  {
    const limit = 40;
    const longLine = makeSentences(20);
    const plan = planText(longLine, limit);
    eq(plan.lines.length, 1, '长单段 → 只有 1 行');
    ok(plan.chunks.length > 1, `长单段被切成多块（${plan.chunks.length} 块）`);
    ok(plan.chunks.every((c) => c.text.length <= limit),
      '每块字符数 ≤ 上限');
    ok(plan.chunks.every((c) => c.text.length > 0), '没有空块');
    // 句子完整：除末块外，每块都以句末标点收尾
    const endsOk = plan.chunks.slice(0, -1).every((c) => /[。！？；]$/.test(c.text));
    ok(endsOk, '除末块外每块都以句末标点收尾（句子没被拆断）');
    eq(plan.chunks.map((c) => c.raw).join(''), longLine, '块区间首尾相接，正好盖满整行（不丢字不重叠）');
    eq(plan.chunks[0].start, 0, '首块从行首开始');
    eq(plan.chunks[plan.chunks.length - 1].end, longLine.length, '末块到行尾结束');
    eq(plan.chunks.map((c) => c.partIndex), plan.chunks.map((c, i) => i), 'partIndex 连续递增');
    eq(plan.chunks[0].partCount, plan.chunks.length, 'partCount 记录本行块数');
    ok(plan.splitLineCount() === 1, 'splitLineCount 统计被切开的行数');
  }

  {
    // 短段整段一块，一个标点都不拆（多句也不例外：放得下就只发一次请求）
    const line = '他说：“你好。”然后走了。';
    const plan = planText(line, 100);
    eq(plan.chunks.length, 1, '短段（< 上限）→ 整段一块（不按句拆，省配额）');
    eq(plan.chunks[0].text, line, '短段送翻文本 === 整行（不 trim 掉正文）');

    const padded = '  前面有空格的一段。  ';
    const plan2 = planText(padded, 100);
    eq(plan2.chunks.length, 1, '带首尾空格的一段仍是一块');
    eq(plan2.chunks[0].text, '前面有空格的一段。', '送翻文本去掉了首尾空白');
    eq(plan2.chunks[0].raw, padded, 'raw 保留首尾空白（失败时能原样补回）');
  }

  {
    // 单句超上限 → 降级到逗号切，切点落在逗号后
    const limit = 20;
    const runOn = '这是第一小句内容，这是第二小句内容，这是第三小句内容，这是第四小句内容收尾。';
    const plan = planText(runOn, limit);
    ok(plan.chunks.length > 1, `无句末标点的长句按次级标点降级切分（${plan.chunks.length} 块）`);
    ok(plan.chunks.every((c) => c.text.length <= limit), '降级切分后每块仍 ≤ 上限');
    const secOk = plan.chunks.slice(0, -1).every((c) => /[，、：,:]$/.test(c.text));
    ok(secOk, '降级切分的切点落在逗号/顿号/冒号之后');
    eq(plan.chunks.map((c) => c.raw).join(''), runOn, '降级切分同样不丢字');
  }

  {
    // 完全无标点 → 只能硬切（唯一允许「拆断句子」的情况）
    const limit = 25;
    const noPunct = '甲'.repeat(60);
    const plan = planText(noPunct, limit);
    ok(plan.chunks.length >= 3, `无标点长段硬切成多块（${plan.chunks.length} 块）`);
    ok(plan.chunks.every((c) => c.text.length <= limit), '硬切后每块 ≤ 上限');
    eq(plan.chunks.map((c) => c.raw).join(''), noPunct, '硬切不丢字');
  }

  {
    // 小数 / 英文缩写 / 括号内 不断句
    const line = '价值 3.14 美元。Dr. Smith 来了。';
    const plan = planText(line, 20);
    eq(plan.chunks.length, 2, '小数与缩写不被当句末 → 只切 2 段');
    eq(plan.chunks[0].text, '价值 3.14 美元。', '3.14 的小数点不断句');
    eq(plan.chunks[1].text, 'Dr. Smith 来了。', 'Dr. 缩写点不断句');
  }

  {
    // 括号内的句号不算句界：整行超上限要切，但切点只在括号外
    const line = '开头一句话。括号（内部有句号。还有内容。）结束句。' + '收尾一句。';
    const plan = planText(line, 20);
    const depthAt = (pos) => {
      let d = 0;
      for (let i = 0; i < pos; i++) {
        const ch = line.charAt(i);
        if ('（(【《'.indexOf(ch) >= 0) d++;
        if ('）)】》'.indexOf(ch) >= 0) d--;
      }
      return d;
    };
    ok(plan.chunks.length > 1, `长行被切（${plan.chunks.length} 块）`);
    ok(plan.chunks.every((c) => depthAt(c.start) === 0), '括号内部不断句（切点括号深度为 0）');
    const countOf = (s, ch) => s.split(ch).length - 1;
    ok(plan.chunks.every((c) => countOf(c.text, '（') === countOf(c.text, '）')),
      '括号不会被切成一半（每块的左右括号数相等）');
    ok(plan.chunks.some((c) => c.text.indexOf('括号（内部有句号。还有内容。）结束句。') >= 0),
      '括号整段落在同一块里（括号内的句号没有被当句界）');
  }

  {
    // 引擎上限参与「生效上限」的计算
    const engine = new FakeEngine({ maxCharsPerRequest: 30 });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 500 });
    eq(batcher.effectiveMaxChars(), 30, '生效上限 = min(配置, 引擎上限)');
    const plan = batcher.plan(makeSentences(10));
    ok(plan.chunks.every((c) => c.text.length <= 30), '按引擎上限切块');
  }

  {
    // 纯数字 / 纯符号 / 空行  不切块也不发请求
    const text = '12345\n***\n真正的正文。';
    const plan = planText(text, 100);
    eq(plan.lines.length, 3, '三行都保留（行数不变）');
    eq(plan.chunks.length, 1, '纯数字/纯符号行不产生待翻块');
    eq(plan.chunks[0].text, '真正的正文。', '只有真正文进待翻块');
  }

  {
    const plan = planText('', 100);
    eq(plan.chunks.length, 0, '空文本 → 无块');
    eq(plan.lines.length, 0, '空文本 → 无行');
  }
}

async function groupReassembly() {
  console.log('\n[2] 拼回：段落结构与原文一致');

  const original = '第一章 出发\n\n他说：“你好。”然后走了。\n\n夜很深。\n风停了。';
  {
    const engine = new FakeEngine({ transform: (t) => '[T]' + t });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 200 });
    const out = await batcher.translateText(original, 'zh', 'en');
    checkStructure(original, out, '多段正文');
    eq(out.text, '[T]第一章 出发\n\n[T]他说：“你好。”然后走了。\n\n[T]夜很深。\n[T]风停了。',
      '空行分隔符与单换行原样保留，只有正文被替换');
    eq(out.paragraphCount, 4, 'outcome.paragraphCount = 原文段落数');
    eq(out.lineCount, 4, 'outcome.lineCount = 原文行数');
    eq(out.totalChunks, 4, '四段正文 → 四个块（放得下就不按句拆）');
    eq(out.failedChunks, 0, '没有失败块');
    eq(out.partial, false, 'partial = false');
    eq(countParagraphs(out.text), countParagraphs(original), '拼回段落数与原文一致');
  }

  {
    // 全部失败 → 逐字还原原文（最强的「结构不变」断言）
    const engine = new FakeEngine({ shouldFail: () => true });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 200, maxRetries: 0, retryBaseDelayMs: 0 });
    const out = await batcher.translateText(original, 'zh', 'en');
    eq(out.text, original, '全部失败 → 拼回结果与原文逐字相同');
    eq(out.failedChunks, out.totalChunks, '所有块都算失败');
    eq(out.partial, true, 'partial = true');
    checkStructure(original, out, '全失败');
  }

  {
    // 长段落被切成多块 + 全部失败 → 仍然逐字还原（含 \r\n 归一化）
    const longText = makeSentences(15);
    const engine = new FakeEngine({ shouldFail: () => true });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 40, maxRetries: 0, retryBaseDelayMs: 0 });
    const out = await batcher.translateText(longText + '\r\n尾巴一行。', 'zh', 'en');
    eq(out.text, longText + '\n尾巴一行。', '多块长段落全失败 → 逐字还原（\\r\\n 归一成 \\n）');
    ok(out.totalChunks > 15, `确实被切成多块（${out.totalChunks} 块）`);
  }

  {
    // 按句切块后拼回：英文句间的空格不能丢（恒等翻译 → 与原文逐字相同）
    const english = 'Hello. World. Again and again.';
    const ident = new FakeEngine({ transform: (t) => t });
    const identBatcher = makeBatcher(ident, { maxCharsPerChunk: 12 });
    const identOut = await identBatcher.translateText(english, 'en', 'zh');
    ok(identOut.totalChunks > 1, `英文长句被切成多块（${identOut.totalChunks} 块）`);
    eq(identOut.text, english, '恒等翻译下多块拼回 === 原文（句间空格保留）');
  }

  {
    // 三连空行 / 行尾空格 / 只有空行的文档
    const weird = '一段。\n\n\n二段。\n\n';
    const engine = new FakeEngine({ transform: (t) => t });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 100 });
    const out = await batcher.translateText(weird, 'zh', 'en');
    eq(out.text, weird, '三连空行与行尾换行原样保留');
    checkStructure(weird, out, '三连空行');
  }

  {
    const blankDoc = '\n\n\n';
    const batcher = makeBatcher(new FakeEngine({}), { maxCharsPerChunk: 100 });
    const out = await batcher.translateText(blankDoc, 'zh', 'en');
    eq(out.text, blankDoc, '纯空白文档原样返回');
    eq(out.totalChunks, 0, '纯空白文档不发请求');
    eq(out.requestCount, 0, '纯空白文档请求数 0');
  }

  {
    const batcher = makeBatcher(new FakeEngine({}), { maxCharsPerChunk: 100 });
    const out = await batcher.translateText('', 'zh', 'en');
    eq(out.text, '', '空文本 → 空结果');
    eq(out.totalChunks, 0, '空文本 → 0 块');
    eq(out.lineCount, 0, '空文本 → 0 行');
  }

  {
    // splitLines 自身的不变式
    const samples = ['a', 'a\n', 'a\nb', 'a\n\nb', 'a\n\n\nb\n', '\n', '  \n  '];
    let allOk = true;
    for (const s of samples) {
      const back = splitLines(s).map((l) => l.text + l.sep).join('');
      if (back !== s) {
        allOk = false;
        console.log(`      拆分/拼回不一致: ${JSON.stringify(s)} → ${JSON.stringify(back)}`);
      }
    }
    ok(allOk, 'splitLines 拆分后再拼接 === 原文（7 个样例）');
    eq(countLines('a\nb\nc'), 3, 'countLines 计行数');
    eq(countParagraphs('a\n\n\nb'), 2, 'countParagraphs 只数非空行');
  }
}

async function groupConcurrency() {
  console.log('\n[3] 并发峰值');
  {
    const paras = [];
    for (let i = 0; i < 6; i++) {
      paras.push(`第${i}段正文内容。`);
    }
    const text = paras.join('\n');
    const engine = new FakeEngine({ delayMs: 8 });
    const batcher = makeBatcher(engine, { concurrency: 2, maxCharsPerChunk: 100 });
    const out = await batcher.translateText(text, 'zh', 'en');
    eq(out.requestCount, 6, '6 段 → 6 次请求');
    eq(out.peakConcurrency, 2, '批处理器统计的峰值并发 === 2');
    eq(engine.maxInFlight, 2, '引擎侧观测到的峰值并发 === 2（真的有并行，不是串行）');
    ok(out.peakConcurrency <= batcher.getConfig().effectiveConcurrency(), '峰值 ≤ 配置并发');
  }

  {
    const text = Array.from({ length: 5 }, (_, i) => `段落${i}。`).join('\n');
    const engine = new FakeEngine({ delayMs: 5 });
    const batcher = makeBatcher(engine, { concurrency: 1, maxCharsPerChunk: 100 });
    const out = await batcher.translateText(text, 'zh', 'en');
    eq(out.peakConcurrency, 1, 'concurrency=1 → 峰值 1');
    eq(engine.maxInFlight, 1, 'concurrency=1 时引擎没有并发调用');
    eq(out.requestCount, 5, '串行也把 5 段都翻了');
  }

  {
    const text = Array.from({ length: 3 }, (_, i) => `段落${i}。`).join('\n');
    const engine = new FakeEngine({ delayMs: 5 });
    const batcher = makeBatcher(engine, { concurrency: 5, maxCharsPerChunk: 100 });
    const out = await batcher.translateText(text, 'zh', 'en');
    eq(out.peakConcurrency, 3, '任务数少于并发上限 → 峰值 = 任务数');
    ok(out.peakConcurrency <= 5, '峰值不超过上限');
  }

  {
    const cfg = new BatchConfig();
    cfg.concurrency = 0;
    eq(cfg.effectiveConcurrency(), 1, '并发配置 0 → 生效 1');
    cfg.concurrency = 999;
    eq(cfg.effectiveConcurrency(), MAX_CONCURRENCY_LIMIT, `并发配置超大 → 钳到 ${MAX_CONCURRENCY_LIMIT}`);
    eq(new BatchConfig().concurrency, DEFAULT_CONCURRENCY, '默认并发是 2');
  }
}

async function groupFailureIsolation() {
  console.log('\n[4] 失败隔离（失败段保留原文）');
  {
    const text = '第一段好。\n第二段坏 BAD。\n第三段好。';
    const engine = new FakeEngine({ shouldFail: (t) => t.indexOf('BAD') >= 0 });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 100, maxRetries: 0, retryBaseDelayMs: 0 });
    const out = await batcher.translateText(text, 'zh', 'en');
    eq(out.failedChunks, 1, '只有一段失败');
    eq(out.partial, true, 'partial = true');
    eq(out.text, '【第一段好。】\n第二段坏 BAD。\n【第三段好。】',
      '失败段保留原文，其余段照常翻译（失败隔离）');
    ok(out.errors.length === 1 && out.errors[0].indexOf('fake failure') >= 0,
      'errors 里带上了失败原因');
    checkStructure(text, out, '部分失败');
  }

  {
    // 长段落里只有一块失败：该块保留原文，同段其他块照翻（块级隔离）
    const bad = '这是坏块 BAD。';
    const filler = '填充句子甲乙丙丁戊己庚辛壬癸。';
    const line = `开头好句。${filler}${filler}${bad}${filler}后面好句。`;
    const engine = new FakeEngine({
      shouldFail: (t) => t.indexOf('BAD') >= 0,
      transform: (t) => '[' + t + ']',
    });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 30, maxRetries: 0, retryBaseDelayMs: 0 });
    const out = await batcher.translateText(line, 'zh', 'en');
    ok(out.totalChunks > 3, `长段落被切成多块（${out.totalChunks} 块）`);
    eq(out.failedChunks, 1, '只有含 BAD 的那一块失败');
    ok(out.text.indexOf(bad) >= 0, '失败块保留原文');
    ok(out.text.indexOf('[开头好句。]') >= 0, '同一段的其他块照常翻译');
    ok(out.text.indexOf('[后面好句。]') >= 0, '失败块之后的块也照常翻译');
    eq(countParagraphs(out.text), 1, '段落数不变（还是 1 段）');
  }

  {
    // 重试：前 2 次失败，第 3 次成功
    const text = '会失败两次的段落。';
    const engine = new FakeEngine({
      shouldFail: (t, n) => n <= 2,
      transform: (t) => 'OK:' + t,
    });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 100, maxRetries: 2, retryBaseDelayMs: 1 });
    const out = await batcher.translateText(text, 'zh', 'en');
    eq(out.text, 'OK:会失败两次的段落。', '重试后成功 → 用成功的译文');
    eq(out.requestCount, 3, '重试到第 3 次成功 → 共 3 次请求');
    eq(out.retryCount, 2, '重试计数 = 2');
    eq(out.failedChunks, 0, '最终没有失败块');
  }

  {
    // 一直失败 + maxRetries=2 → 每段 3 次请求后放弃，保留原文
    const text = '甲段。\n乙段。';
    const engine = new FakeEngine({ shouldFail: () => true });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 100, maxRetries: 2, retryBaseDelayMs: 1 });
    const out = await batcher.translateText(text, 'zh', 'en');
    eq(out.requestCount, 6, '2 段 × (1+2) 次重试 = 6 次请求');
    eq(out.retryCount, 4, '重试次数 = 2 段 × 2 次');
    eq(out.text, text, '全部放弃 → 原文一字不差');
    eq(out.failedChunks, 2, '失败块数 = 2');
  }

  {
    // 引擎返回空串也算失败（不许把内容翻丢）
    const engine = new FakeEngine({ transform: () => '' });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 100, maxRetries: 0, retryBaseDelayMs: 0 });
    const out = await batcher.translateText('有内容的段落。', 'zh', 'en');
    eq(out.text, '有内容的段落。', '引擎返回空串 → 视为失败，保留原文');
    ok(out.errors.length > 0, '空结果也记一条错误');
  }

  {
    // 失败不影响并发限流：一段失败时其他段的峰值仍然受控
    const text = Array.from({ length: 6 }, (_, i) => `段落${i}${i === 2 ? ' BAD' : ''}。`).join('\n');
    const engine = new FakeEngine({ delayMs: 4, shouldFail: (t) => t.indexOf('BAD') >= 0 });
    const batcher = makeBatcher(engine, { concurrency: 2, maxCharsPerChunk: 100, maxRetries: 0, retryBaseDelayMs: 0 });
    const out = await batcher.translateText(text, 'zh', 'en');
    eq(out.failedChunks, 1, '只有 1 段失败');
    eq(out.peakConcurrency, 2, '有失败时并发峰值仍然 ≤ 2');
    eq(countParagraphs(out.text), 6, '失败后段落数不变');
    ok(out.text.indexOf('段落2 BAD。') >= 0, '失败段原文在结果里');
    ok(out.text.indexOf('【段落0。】') >= 0, '其他段仍然是译文');
  }
}

async function groupDedupe() {
  console.log('\n[5] 去重（相同段落只翻一次）');
  {
    const dup = '重复的一段话。';
    const text = [dup, dup, dup, '独有的一段。', dup].join('\n');
    const engine = new FakeEngine({});
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 100 });
    const out = await batcher.translateText(text, 'zh', 'en');
    eq(out.totalChunks, 5, '5 段 → 5 个块');
    eq(out.uniqueTexts, 2, '只有 2 种不同文本');
    eq(out.requestCount, 2, '只发了 2 次请求（重复段只翻一次）');
    eq(out.dedupeHits, 3, '去重命中 3 次');
    eq(engine.countOf(dup), 1, '重复段在引擎侧只被调用 1 次');
    eq(out.cacheHits, 0, '首轮没有缓存命中');
    eq(out.text.split('\n').filter((l) => l === '【' + dup + '】').length, 4,
      '重复段的 4 处全部替换成同一译文');
  }

  {
    // 第二次调用：命中缓存，零请求
    const text = '第一段。\n第二段。';
    const engine = new FakeEngine({});
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 100 });
    const first = await batcher.translateText(text, 'zh', 'en');
    eq(first.requestCount, 2, '第一次调用发 2 次请求');
    const second = await batcher.translateText(text, 'zh', 'en');
    eq(second.requestCount, 0, '第二次调用 0 次请求（全部命中缓存）');
    eq(second.cacheHits, 2, '第二次调用缓存命中 2 块');
    eq(second.text, first.text, '第二次结果与第一次一致');
    eq(second.dedupeHits, 0, '第二次没有「本次内重复」');
  }

  {
    // 换目标语言 → 缓存不命中（语言对是键的一部分）
    const engine = new FakeEngine({ transform: (t) => '[' + t + ']' });
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 100 });
    await batcher.translateText('同一段。', 'zh', 'en');
    const other = await batcher.translateText('同一段。', 'zh', 'ja');
    eq(other.requestCount, 1, '目标语言变了 → 缓存不命中，重新请求');
    eq(other.cacheHits, 0, '语言对不同的缓存互不影响');
  }

  {
    // 长段被切成多块后，块级去重仍然生效
    const engine = new FakeEngine({});
    const sentence = '同样的一句话。';
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 8 });
    const out = await batcher.translateText(sentence.repeat(6), 'zh', 'en');
    ok(out.totalChunks >= 6, `长段被切成多块（${out.totalChunks} 块）`);
    eq(out.uniqueTexts, 1, '块级去重后只剩 1 种文本');
    eq(out.requestCount, 1, '块级去重 → 只发 1 次请求');
    ok(out.dedupeHits >= 5, `块级去重命中 ${out.dedupeHits} 次`);
  }

  {
    const engine = new FakeEngine({});
    const batcher = makeBatcher(engine, { maxCharsPerChunk: 100 });
    const out = await batcher.translateText('甲。\n乙。\n丙。', 'zh', 'en');
    eq(out.dedupeHits, 0, '全不相同 → 去重命中 0');
    eq(out.uniqueTexts, out.totalChunks, 'uniqueTexts === totalChunks');
    eq(out.requestCount, 3, '全不相同 → 3 次请求');
  }
}

async function groupCache() {
  console.log('\n[6] TranslateCache（段落哈希 → 译文）');
  {
    const c = new TranslateCache(10);
    eq(c.get('hello', 'en', 'zh'), null, '未命中返回 null（不是空串）');
    ok(c.put('hello', '你好', 'en', 'zh'), 'put 成功');
    eq(c.get('hello', 'en', 'zh'), '你好', '命中返回译文');
    eq(c.get('hello', 'en', 'ja'), null, '语言对不同 → 不命中');
    eq(c.get('Hello', 'en', 'zh'), null, '大小写不同 → 不命中（按原文精确匹配）');
    eq(c.size, 1, 'size = 1');
    ok(c.has('hello', 'en', 'zh'), 'has 能判定命中');
    eq(c.put('', 'x', 'en', 'zh'), false, '空原文不入缓存');
    eq(c.put('hello', '', 'en', 'zh'), false, '空译文不入缓存');
    const st = c.stats();
    eq(st.hits, 1, '统计：命中 1 次');
    eq(st.misses, 3, '统计：未命中 3 次');
    ok(c.hitRate() > 0 && c.hitRate() < 1, '命中率在 (0,1) 之间');
  }

  {
    // LRU：写满后淘汰最久未用
    const c = new TranslateCache(3);
    c.put('a', 'A', 'en', 'zh');
    c.put('b', 'B', 'en', 'zh');
    c.put('c', 'C', 'en', 'zh');
    eq(c.size, 3, '3 条写满');
    c.put('d', 'D', 'en', 'zh');
    eq(c.size, 3, '超容量后仍是 3 条');
    eq(c.get('a', 'en', 'zh'), null, '最久未用的 a 被淘汰');
    eq(c.get('b', 'en', 'zh'), 'B', 'b 还在');
    eq(c.stats().evictions, 1, '淘汰计数 = 1');
  }

  {
    // 读操作会刷新 LRU 顺序
    const c = new TranslateCache(3);
    c.put('a', 'A', 'en', 'zh');
    c.put('b', 'B', 'en', 'zh');
    c.put('c', 'C', 'en', 'zh');
    c.get('a', 'en', 'zh');
    c.put('d', 'D', 'en', 'zh');
    eq(c.get('b', 'en', 'zh'), null, '读过 a 后，淘汰的是 b 而不是 a');
    eq(c.get('a', 'en', 'zh'), 'A', 'a 因为刚被读过而保留');
  }

  {
    // 序列化往返
    const c = new TranslateCache(10);
    c.put('第一段。', 'P1', 'zh', 'en');
    c.put('第二段。', 'P2', 'zh', 'en');
    const json = c.toJson();
    const back = TranslateCache.fromJson(json, 10);
    eq(back.size, 2, '往返后条目数不变');
    eq(back.get('第一段。', 'zh', 'en'), 'P1', '往返后仍能命中第一条');
    eq(back.get('第二段。', 'zh', 'en'), 'P2', '往返后仍能命中第二条');
    eq(TranslateCache.fromJson('', 5).size, 0, '空快照 → 空缓存');
    eq(TranslateCache.fromJson('{坏 JSON', 5).size, 0, '坏 JSON → 空缓存（不抛）');
    eq(TranslateCache.fromJson('{}', 5).size, 0, '非数组 JSON → 空缓存');
  }

  {
    // 哈希稳定性
    eq(hashText('abc').length, 16, '哈希是 16 位 hex');
    eq(hashText('abc'), hashText('abc'), '同一文本哈希稳定');
    ok(hashText('abc') !== hashText('abd'), '不同文本哈希不同');
    ok(hashText('') !== hashText(' '), '空串与空格哈希不同');
    ok(hashText('ab') !== hashText('ba'), '顺序不同哈希不同');
    ok(cacheKeyOf('x', 'en', 'zh') !== cacheKeyOf('x', 'zh', 'en'), '缓存键包含语言方向');
    const set = new Set();
    for (let i = 0; i < 500; i++) {
      set.add(hashText('段落' + i));
    }
    eq(set.size, 500, '500 段不同文本无哈希碰撞');
  }

  {
    // 容量调整 + 清空
    const c = new TranslateCache(5);
    for (let i = 0; i < 5; i++) {
      c.put('t' + i, 'v' + i, 'en', 'zh');
    }
    c.setMaxEntries(2);
    eq(c.size, 2, '缩容立即淘汰');
    eq(c.get('t0', 'en', 'zh'), null, '缩容后最旧的被淘汰');
    eq(c.get('t4', 'en', 'zh'), 'v4', '最新的还在');
    c.clear();
    eq(c.size, 0, 'clear 清空');
    eq(c.stats().hits, 0, 'clear 后统计归零');
  }
}

async function groupEngine() {
  console.log('\n[7] TranslateEngine（语言识别 / 组串 / 响应解析）');
  {
    eq(detectLanguage('这是一段中文正文。'), 'zh', '中文 → zh');
    eq(detectLanguage('Hello, this is English.'), 'en', '英文 → en');
    eq(detectLanguage('これは日本語の文章です。'), 'ja', '日文（含假名）→ ja');
    eq(detectLanguage('漢字文'), 'zh', '只有汉字（无假名）→ zh（本项目的取舍）');
    eq(detectLanguage('한국어 문장입니다'), 'ko', '韩文 → ko');
    eq(detectLanguage('Привет мир'), 'ru', '俄文 → ru');
    eq(detectLanguage('12345'), 'unknown', '纯数字 → unknown');
    eq(detectLanguage('***'), 'unknown', '纯符号 → unknown');
    eq(detectLanguage(''), 'unknown', '空串 → unknown');
    eq(detectLanguage('中文和一些 English 混排的句子，中文更多一些'), 'zh', '混排且中文占多数 → zh');
    eq(detectLanguage('这是中文 with much more English words here'), 'en', '混排且英文占多数 → en');
    const stats = analyzeText('中文abc123');
    eq([stats.han, stats.latin, stats.digit], [2, 3, 3], 'analyzeText 分类计数正确');
    eq(hasTranslatableText('12345'), false, '纯数字不值得翻');
    eq(hasTranslatableText('***'), false, '纯符号不值得翻');
    eq(hasTranslatableText('正文'), true, '有正文才值得翻');
  }

  {
    const url = GoogleTranslateEngine.buildUrl('你好', '', 'zh');
    ok(url.indexOf('client=gtx') >= 0, 'gtx URL 带 client=gtx');
    ok(url.indexOf('sl=auto') >= 0, 'from 为空 → sl=auto');
    ok(url.indexOf('tl=zh') >= 0, 'tl 用目标语言');
    ok(url.indexOf('dj=1') >= 0 && url.indexOf('dt=t') >= 0, 'gtx URL 带 dj=1&dt=t');
    ok(url.indexOf('q=%E4%BD%A0%E5%A5%BD') >= 0, '待翻文本做 URL 编码');
    const url2 = GoogleTranslateEngine.buildUrl('hi', 'en', 'ja');
    ok(url2.indexOf('sl=en') >= 0 && url2.indexOf('tl=ja') >= 0, 'from/to 正确落到 sl/tl');
    ok(GoogleTranslateEngine.buildUrl('x', 'unknown', 'en').indexOf('sl=auto') >= 0,
      'from=unknown → sl=auto');
  }

  {
    const gtx = JSON.stringify({
      sentences: [{ trans: '你好', orig: 'Hello' }, { trans: '世界', orig: 'world' }, { orig: 'x' }],
      src: 'en',
    });
    eq(GoogleTranslateEngine.parseGtxResponse(gtx), '你好世界', 'gtx 解析：拼接所有 trans，跳过无 trans 项');
    eq(GoogleTranslateEngine.parseGtxSource(gtx), 'en', 'gtx 解析：取服务端识别出的 src');
    eq(GoogleTranslateEngine.parseGtxResponse('not json'), '', 'gtx 解析：坏 JSON → 空串');
    eq(GoogleTranslateEngine.parseGtxResponse('{"sentences":[]}'), '', 'gtx 解析：空 sentences → 空串');
  }

  {
    // 用一个假 HttpClient 跑完整的 translate()，验证「组串 → 解析」闭环
    const engine = new GoogleTranslateEngine();
    httpState.handler = async (url) => ({
      ok: true, code: 200,
      body: JSON.stringify({ sentences: [{ trans: 'TRANSLATED' }], src: 'zh' }),
      headers: new Map(), finalUrl: url, error: '', cookies: '', charset: 'utf-8', callTime: 1,
    });
    httpLog.length = 0;
    const out = await engine.translate('原文', '', 'en');
    eq(out, 'TRANSLATED', 'Google 引擎：响应解析成译文');
    eq(httpLog.length, 1, 'Google 引擎：发了一次请求');
    ok(httpLog[0].indexOf('q=%E5%8E%9F%E6%96%87') >= 0, 'Google 引擎：请求 URL 带编码后的原文');

    httpState.handler = async (url) => ({
      ok: false, code: 429, body: '', headers: new Map(), finalUrl: url,
      error: 'too many', cookies: '', charset: 'utf-8', callTime: 1,
    });
    let threw = false;
    try {
      await engine.translate('原文', '', 'en');
    } catch (e) {
      threw = /429/.test(e.message);
    }
    ok(threw, 'Google 引擎：HTTP 失败 → throw（消息带状态码）');

    httpState.handler = async (url) => ({
      ok: true, code: 200, body: '{"sentences":[]}', headers: new Map(), finalUrl: url,
      error: '', cookies: '', charset: 'utf-8', callTime: 1,
    });
    threw = false;
    try {
      await engine.translate('原文', '', 'en');
    } catch (e) {
      threw = /空结果/.test(e.message);
    }
    ok(threw, 'Google 引擎：空结果 → throw（不静默丢内容）');

    threw = false;
    try {
      await engine.translate('甲'.repeat(GOOGLE_MAX_CHARS_PER_REQUEST + 1), '', 'en');
    } catch (e) {
      threw = /超限/.test(e.message);
    }
    ok(threw, 'Google 引擎：超上限直接报错（不静默截断）');
    httpState.handler = async (url) => ({
      ok: true, code: 200, body: '{}', headers: new Map(), finalUrl: url,
      error: '', cookies: '', charset: 'utf-8', callTime: 1,
    });
  }

  {
    eq(CaiyunTranslateEngine.transType('en', 'zh'), 'en2zh', '彩云 trans_type: en2zh');
    eq(CaiyunTranslateEngine.transType('', 'zh'), 'auto2zh', '彩云 trans_type: 自动 → auto2zh');
    eq(CaiyunTranslateEngine.transType('zh', 'zh'), 'auto2zh', '彩云 trans_type: 同语言 → auto2zh');
    eq(CaiyunTranslateEngine.transType('en', 'ko'), 'auto2ko', '彩云 trans_type: 不支持的语言对 → auto2ko');
    const payload = JSON.parse(CaiyunTranslateEngine.buildPayload('hi', 'en', 'zh', 7));
    eq(payload.source, ['hi'], '彩云 payload: source 是数组');
    eq(payload.trans_type, 'en2zh', '彩云 payload: trans_type 正确');
    eq(payload.detect, true, '彩云 payload: 带 detect');
    eq(CaiyunTranslateEngine.parseResponse('{"target":["你好","世界"]}'), '你好世界',
      '彩云响应解析：拼接 target');
    eq(CaiyunTranslateEngine.parseResponse('bad'), '', '彩云响应解析：坏 JSON → 空串');

    const noToken = new CaiyunTranslateEngine('');
    eq(noToken.hasToken(), false, '没配 token → hasToken()=false');
    let threw = false;
    try {
      await noToken.translate('文本', 'en', 'zh');
    } catch (e) {
      threw = /token/.test(e.message);
    }
    ok(threw, '彩云没 token → 调用时报明确错误');
  }

  {
    const reg = TranslateEngineRegistry.createDefault();
    eq(reg.names(), ['google'], '默认注册表只有 Google（无 token 不注册彩云）');
    eq(reg.getOrDefault('nope').name, 'google', '未知引擎名 → 回落默认引擎');
    eq(reg.get('google').maxCharsPerRequest, GOOGLE_MAX_CHARS_PER_REQUEST, 'Google 引擎声明了单次上限');
    const withCaiyun = TranslateEngineRegistry.createDefault('tok');
    eq(withCaiyun.names(), ['google', 'caiyun'], '给了 token → 注册彩云');
  }
}

async function groupDict() {
  console.log('\n[8] DictLookup（取词 / 多字典合并）');
  {
    const text = '他说的的确确如此';
    const pick = extractCandidates(text, 2);
    eq(pick.kind, 'cjk', '中文 → 取词方式 cjk');
    ok(pick.candidates.length > 0, '中文有候选');
    ok(pick.candidates.every((w) => w.length <= 4), '中文候选都不超过 4 字');
    ok(pick.candidates.every((w) => w.indexOf(text.charAt(2)) >= 0), '所有候选都包含被点的字');
    ok(pick.candidates.every((w) => text.indexOf(w) >= 0), '所有候选都是原文的子串');
    eq(pick.word, pick.candidates[0], '主词 = 第一个候选（最长）');
    ok(pick.word.length >= 2, '主词至少 2 字');
    const lenSet = pick.candidates.map((w) => w.length);
    ok(lenSet[0] >= lenSet[lenSet.length - 1], '候选按长度从长到短');

    const latin = extractCandidates('Well-known author', 6);
    eq(latin.kind, 'latin', '英文 → 取词方式 latin');
    eq(latin.word, 'known', '连字符是边界：点中的是 known');
    ok(latin.candidates.indexOf('Well-known') >= 0, '连写复合词也进候选');

    eq(extractWord("don't stop", 2), "don't", '撇号算词内字符');
    eq(extractWord('abc。', 3), 'abc', '点在标点上 → 回退到左侧的词');
    eq(extractWord('   ', 1), '', '纯空白 → 取不到词');
    eq(extractWord('', 0), '', '空文本 → 取不到词');
    eq(extractWord('甲', 0), '甲', '单字也能取');
    eq(extractWord('甲', 99), '甲', '越界的位置被钳回范围内');
    eq(extractWord('这是中文。后面还有', 4), '这是中文',
      '点在标点上 → 回退到左侧词，且 4 字窗口不跨标点');
    ok(extractCandidates('这是中文。后面还有', 3).candidates.every((w) => w.indexOf('。') < 0),
      '中文候选不跨标点（句号不会被拉进候选）');
  }

  {
    // 多字典合并：按 sortNumber 优先级，重复条目只留优先级最高的
    const A = makeRule('甲典', 1);
    const B = makeRule('乙典', 2);
    const C = makeRule('丙典', 3);
    const provider = new FakeDictProvider({
      '甲典': ['释义A1'],
      '乙典': ['释义B1', '释义A1'],
      '丙典': ['释义C1'],
    });
    const lookup = new DictLookup(provider, new DictLookupConfig());
    const res = await lookup.lookup('词', [C, A, B]);
    eq(res.word, '词', '结果带回查询词');
    eq(res.entries.map((e) => e.dictName + ':' + e.definitions[0]),
      ['甲典:释义A1', '乙典:释义B1', '丙典:释义C1'],
      '条目按 sortNumber 升序合并，重复释义只留高优先级那条');
    eq(res.source, '甲典,乙典,丙典', 'source 按优先级列出命中的字典');
    eq(res.sourceCount(), 3, 'sourceCount = 3');
    eq(res.countOf('乙典'), 1, 'countOf 统计单个字典的条目数');
    eq(res.isEmpty(), false, 'isEmpty = false');
    eq(provider.calls.length, 3, '三个字典都被查了一次');
  }

  {
    // 单字典失败隔离
    const A = makeRule('甲典', 1);
    const B = makeRule('乙典', 2);
    const C = makeRule('丙典', 3);
    const provider = new FakeDictProvider({ '甲典': ['释义A1'], '丙典': ['释义C1'] }, { throwOn: ['乙典'] });
    const lookup = new DictLookup(provider);
    const res = await lookup.lookup('词', [A, B, C]);
    eq(res.entries.length, 2, '失败字典不影响其他字典的条目');
    eq(res.source, '甲典,丙典', '失败字典不出现在 source 里');
    eq(res.errors.length, 1, '失败信息进 errors');
    ok(res.errors[0].indexOf('乙典') >= 0 && res.errors[0].indexOf('网络不通') >= 0,
      'errors 里带字典名与原因');
  }

  {
    // 排序/过滤规则
    const rules = [makeRule('丙', 5), makeRule('甲', 1), makeRule('乙', 1), makeRule('丁', 0, false)];
    const sorted = DictLookup.sortRules(rules);
    eq(sorted.map((r) => r.name), ['乙', '甲', '丙'],
      'sortRules: 只留 enabled，按 sortNumber 升序，同序号按名字码元序（乙 U+4E59 < 甲 U+7532）');
    eq(DictLookup.sortRules([]).length, 0, '空规则表 → 空结果');
    const lookup = new DictLookup(new FakeDictProvider({}), new DictLookupConfig());
    const res = await lookup.lookup('词', []);
    eq(res.entries.length, 0, '没有可用字典 → 空结果');
    eq(res.errors.length, 0, '没有字典不算错误');
  }

  {
    // 并发查询受配置限制
    const rules = [];
    for (let i = 0; i < 6; i++) {
      rules.push(makeRule('典' + i, i));
    }
    const provider = new FakeDictProvider({}, { delayMs: 6 });
    const cfg = new DictLookupConfig();
    cfg.concurrency = 2;
    const lookup = new DictLookup(provider, cfg);
    const t0 = Date.now();
    await lookup.lookup('词', rules);
    eq(provider.calls.length, 6, '6 个字典都查了');
    ok(provider.maxInFlight <= 2, `字典查询峰值并发 ≤ 2（实测 ${provider.maxInFlight}）`);
    ok(Date.now() - t0 >= 12, '并发受限 → 6 个任务 / 并发 2 至少排 3 轮');
  }

  {
    // 整段响应体解析（showRule 为空的分支）
    const entries = DictLookup.parseBodyEntries('某典', 3, 'apple\n苹果\n苹果树\n');
    eq(entries.length, 1, '整段响应体 → 1 条词条');
    eq(entries[0].word, 'apple', '首行短文本当词头');
    eq(entries[0].definitions, ['苹果', '苹果树'], '其余非空行当释义');
    eq(entries[0].priority, 3, '词条带上来源优先级');
    eq(DictLookup.parseBodyEntries('某典', 0, '   ').length, 0, '空白响应体 → 无词条');
    const noHead = DictLookup.parseBodyEntries('某典', 0, '只有一行很长的释义内容，没有词头行。');
    eq(noHead[0].definitions.length, 1, '单行响应体 → 当释义（不硬当词头）');
  }

  {
    // lookupAt：点击位置 → 取词 → 查词 全链路
    const rules = [makeRule('甲典', 1)];
    const provider = new FakeDictProvider({ '甲典': ['释义'] });
    const lookup = new DictLookup(provider);
    const res = await lookup.lookupAt('他的确来了', 2, rules);
    eq(res.candidates.length > 0, true, 'lookupAt 带回候选词');
    eq(res.entries.length, 1, 'lookupAt 查到词条');
    eq(provider.calls[0], '甲典:' + res.word, 'lookupAt 用取到的词查询');
    const empty = await lookup.lookupAt('。', 0, rules);
    eq(empty.word, '', '点在标点上 → 取不到词');
    eq(empty.entries.length, 0, '取不到词 → 不查字典');
    eq(provider.calls.length, 1, '取不到词时没有多余请求');
  }

  {
    // 词条上限与释义行数上限
    const rule = makeRule('大典', 1);
    const many = [];
    for (let i = 0; i < 40; i++) {
      many.push('释义' + i);
    }
    const provider = new FakeDictProvider({ '大典': many });
    const cfg = new DictLookupConfig();
    cfg.maxEntries = 5;
    const lookup = new DictLookup(provider, cfg);
    const res = await lookup.lookup('词', [rule]);
    eq(res.entries.length, 5, 'maxEntries 生效');
    eq(res.entries[0].firstDefinition(), '释义0', 'firstDefinition 取第一条释义');
    const entry = new DictEntry('w', 'd', 0);
    entry.definitions = ['x', 'y'];
    eq(entry.definitionText(' / '), 'x / y', 'definitionText 拼接释义');
    eq(entry.isSplitPart === undefined, true, 'DictEntry 不误继承翻译块的字段');
  }
}

/* ═══════════ 7. 主流程 ═══════════ */

async function main() {
  console.log('═══ translate/ 核心逻辑断言 ═══');
  await groupChunking();
  await groupReassembly();
  await groupConcurrency();
  await groupFailureIsolation();
  await groupDedupe();
  await groupCache();
  await groupEngine();
  await groupDict();

  console.log(`\n═════ ${pass} 条通过 / ${fail} 条失败 ═════`);
  if (fail > 0) {
    console.log('失败项：');
    failures.forEach((f) => console.log('  · ' + f));
    process.exit(1);
  }
  process.exit(0);
}

main().catch((e) => {
  console.error('测试崩了:', e);
  process.exit(2);
});
