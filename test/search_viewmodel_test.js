/**
 * SearchViewModel 断言测试 —— 用 ohos-typescript 把 .ets 转成 CommonJS 后真的跑一遍
 *
 * 运行：
 *   node test/search_viewmodel_test.js
 *
 * 覆盖（对应任务验收项）：
 *   [1] 单源请求链：AnalyzeUrl 拼 URL/发请求 → AnalyzeRule 解析 ruleSearch → SearchBook 字段
 *   [2] 并发限流峰值：12 源 / 默认 6 并发 → fetch 内观测到的最大在飞数恰好 6
 *   [3] 逐步返回：每次单源结束推一次快照，回调次数 = 源数，且先到先推
 *   [4] 归并去重：同名同作者合成一条，originCount 累加，空字段由后续源补齐
 *   [5] 取消语义：中途 cancel 只置标志位，不抛异常，Promise 正常 resolve 为 CANCELLED
 *   [6] 错误隔离：单源抛异常/HTTP 失败/空响应/无匹配 各自落状态，不影响其他源
 *   [7] 状态机：IDLE → SEARCHING → FINISHED/CANCELLED
 *   [8] 关键字历史：usage 累加、最近优先、热词排序、清空
 *   [9] 分组过滤 + 权重排序 / 空关键字 / 无仓储 / 加入书架
 *
 * 依赖处理：
 *   · core/*、net/Semaphore、utils/*、rule/engine/*（AnalyzeUrl + AnalyzeRule 全链）、
 *     data/repository/* 用**真实源码**转译 —— 请求链与解析必须测真的；
 *   · 只有真机才有的部分用 stub：@kit.ArkData / @kit.ArkTS / @kit.CryptoArchitectureKit /
 *     DbProvider / net/HttpClient（这一层被换成可控的假网络，用来断言真实拼出来的 URL）；
 *   · 并发/取消/隔离这几项不需要网络语义，直接用注入的假 SearchFetcher。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 1. 迷你模块加载器（.ets → CommonJS） ═══════════ */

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

function resolveEts(fromFile, spec) {
  if (!spec.startsWith('.')) {
    return null;
  }
  const abs = path.resolve(path.dirname(fromFile), spec);
  return abs.endsWith('.ets') ? abs : abs + '.ets';
}

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    const target = resolveEts(file, spec);
    if (target === null) {
      if (STUBS[spec] !== undefined) {
        return STUBS[spec];
      }
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    if (STUBS[target] !== undefined) {
      return STUBS[target];
    }
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

/* ═══════════ 2. 假网络（替代 net/HttpClient） ═══════════ */

/** 假 HttpClient：记录每次请求，按 handler 返回 StrResponse */
const HTTP = {
  /** (req) => { ok, code, body, error, finalUrl, callTime } */
  handler: () => ({ ok: true, body: '', code: 200, error: '', finalUrl: '', callTime: 1 }),
  requests: [],
  reset() {
    this.requests = [];
  },
};

const HTTP_STUB = (() => {
  class HttpRequest {
    constructor(url) {
      this.url = url;
      this.method = 0;
      this.headers = {};
      this.body = '';
      this.retry = 0;
      this.useCookie = true;
      this.limiterKey = '';
      this.charset = '';
      this.timeout = null;
    }

    setMethod(m) { this.method = m; return this; }

    setRetry(n) { this.retry = n; return this; }

    setUseCookie(b) { this.useCookie = b; return this; }

    setLimiterKey(k) { this.limiterKey = k; return this; }

    setCharset(c) { this.charset = c; return this; }

    setTimeout(connect, read) { this.timeout = [connect, read]; return this; }

    setBody(b) { this.body = b; return this; }

    header(name, value) { this.headers[name] = value; return this; }

    headerAll(map) {
      if (map && typeof map.forEach === 'function') {
        map.forEach((v, k) => {
          this.headers[k] = v;
        });
      }
      return this;
    }
  }

  const RequestMethod = { GET: 0, POST: 1, HEAD: 2, PUT: 3, DELETE: 4, PATCH: 5 };

  // 与 HttpClient.ets 同形的最小桩：搜索会为每源建令牌，取消时调 cancel()
  class RequestCancellation {
    constructor() { this.cancelled = false; }
    bind() {}
    unbind() {}
    cancel() { this.cancelled = true; }
    static isCancelled(token) { return token !== null && token !== undefined && token.cancelled === true; }
  }

  class HttpClient {
    static async request(req) {
      HTTP.requests.push(req);
      const raw = HTTP.handler(req) || {};
      return {
        ok: raw.ok !== false,
        code: raw.code === undefined ? 200 : raw.code,
        body: raw.body === undefined ? '' : raw.body,
        headers: new Map(),
        finalUrl: raw.finalUrl === undefined ? req.url : raw.finalUrl,
        error: raw.error === undefined ? '' : raw.error,
        cookies: '',
        charset: 'utf-8',
        callTime: raw.callTime === undefined ? 1 : raw.callTime,
      };
    }
  }

  return {
    HttpRequest,
    HttpClient,
    RequestCancellation,
    RequestMethod,
    DEFAULT_USER_AGENT: 'Mozilla/5.0 (LegadoTest)',
    DEFAULT_CONNECT_TIMEOUT: 15000,
    DEFAULT_READ_TIMEOUT: 60000,
  };
})();

/**
 * @kit.ArkTS 的 util 桩：鸿蒙签名与 WHATWG 不同
 *   · TextEncoder.encodeInto(text) → Uint8Array（单参，不写 dest）
 *   · TextDecoder.create(name, options) + decodeToString(bytes)
 */
const UTIL_STUB = (() => {
  class TextEncoder {
    constructor(encoding) {
      this.encoding = encoding === undefined ? 'utf-8' : encoding;
    }

    static create(encoding) {
      return new TextEncoder(encoding);
    }

    encodeInto(text) {
      return new Uint8Array(Buffer.from(text === undefined ? '' : text, 'utf8'));
    }

    encode(text) {
      return this.encodeInto(text);
    }
  }

  class TextDecoder {
    constructor(encoding) {
      this.encoding = encoding === undefined ? 'utf-8' : encoding;
    }

    static create(encoding) {
      return new TextDecoder(encoding);
    }

    decodeToString(bytes) {
      return Buffer.from(bytes === undefined ? new Uint8Array(0) : bytes).toString('utf8');
    }
  }

  return { util: { TextEncoder, TextDecoder } };
})();

const STUBS = {
  // 原生同步 HTTP（utils/SyncHttp 通过 import entry from 'libentry.so' 引入）。
  // 单测不需要真网络，给个空实现即可；java.ajax 在测试里会明确降级返回空串。
  'libentry.so': {
    default: {
      probeLibraries() { return '[stub] no native'; },
      curlAvailable() { return false; },
      syncRequest() { return '[synchttp] 单测环境未启用'; }
    }
  },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.ArkTS': UTIL_STUB,
  '@kit.CryptoArchitectureKit': { cryptoFramework: {} },
  [path.join(ETS, 'data/db/DbProvider.ets')]: {
    DbProvider: class DbProvider {
      static getStore() {
        throw new Error('STUB: 测试里没有真实 RdbStore');
      }

      static async awaitStore() {
        throw new Error('STUB: 测试里没有真实 RdbStore');
      }
    },
  },
  [path.join(ETS, 'net/HttpClient.ets')]: HTTP_STUB,
};

/* ═══════════ 3. 装饰器等 ArkUI 全局 ═══════════ */
globalThis.Observed = (target) => target;
globalThis.AppStorage = { get: () => undefined, set: () => true };

/* ═══════════ 4. 断言框架 ═══════════ */
let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' +
      (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}

function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/* ═══════════ 5. 载入被测模块 ═══════════ */
const VM_FILE = path.join(ETS, 'viewmodel/SearchViewModel.ets');
const vmMod = loadEts(VM_FILE);
const sourceMod = loadEts(path.join(ETS, 'core/BookSource.ets'));
const bookMod = loadEts(path.join(ETS, 'core/Book.ets'));
const keywordMod = loadEts(path.join(ETS, 'core/SearchKeyword.ets'));

const {
  SearchViewModel, SearchState, SearchSourceStatus, SearchResponse,
  AnalyzeUrlFetcher, MemorySearchKeywordStore, NoopSearchListener,
  SEARCH_DEFAULT_CONCURRENCY, SEARCH_MAX_CONCURRENCY, SEARCH_HISTORY_MAX,
  mergeKeyOf, bookTypeOfSourceType, compareSourceOrder, describeError,
  SearchResultCell, searchRelevanceScore,
} = vmMod;
const { BookSource, createSearchRule } = sourceMod;
const {
  Book, BOOK_TYPE_TEXT, BOOK_TYPE_AUDIO, BOOK_TYPE_IMAGE, BOOK_TYPE_VIDEO, BOOK_TYPE_WEB_FILE
} = bookMod;
const { SearchKeyword } = keywordMod;

/* ═══════════ 6. 测试夹具 ═══════════ */

/** 一页搜索结果 HTML（结构与 ruleSearchOf() 的选择器对应） */
function searchHtml(books) {
  const items = books.map((b) => '  <li class="book">'
    + `<a class="name" href="${b.href === undefined ? '/book/' + encodeURIComponent(b.name) : b.href}">${b.name}</a>`
    + `<span class="author">${b.author === undefined ? '' : b.author}</span>`
    + `<span class="kind">${b.kind === undefined ? '' : b.kind}</span>`
    + `<span class="words">${b.words === undefined ? '' : b.words}</span>`
    + `<span class="last">${b.last === undefined ? '' : b.last}</span>`
    + `<p class="intro">${b.intro === undefined ? '' : b.intro}</p>`
    + `<img class="cover" src="${b.cover === undefined ? '' : b.cover}"/>`
    + '</li>').join('\n');
  return `<html><body><ul class="book-list">\n${items}\n</ul></body></html>`;
}

/** CSS 版 ruleSearch（.name@text / .name@href 是 legado 的标准写法） */
function ruleSearchOf() {
  const r = createSearchRule();
  r.bookList = '.book-list .book';
  r.name = '.name@text';
  r.author = '.author@text';
  r.kind = '.kind@text';
  r.wordCount = '.words@text';
  r.lastChapter = '.last@text';
  r.intro = '.intro@text';
  r.coverUrl = '.cover@src';
  r.bookUrl = '.name@href';
  return r;
}

function makeSource(url, name, opts) {
  const o = opts === undefined ? {} : opts;
  const s = new BookSource();
  s.bookSourceUrl = url;
  s.bookSourceName = name;
  s.enabled = o.enabled === undefined ? true : o.enabled;
  s.searchUrl = o.searchUrl === undefined ? (url + '/search?q={{key}}') : o.searchUrl;
  s.ruleSearch = o.rule === undefined ? ruleSearchOf() : o.rule;
  s.weight = o.weight === undefined ? 0 : o.weight;
  s.customOrder = o.customOrder === undefined ? 0 : o.customOrder;
  s.bookSourceType = o.sourceType === undefined ? 0 : o.sourceType;
  s.header = o.header === undefined ? '' : o.header;
  s.bookSourceGroup = o.group === undefined ? '' : o.group;
  return s;
}

/** 假书源仓储 */
function fakeSourceRepo(sources) {
  return { getEnabledSources: async () => sources };
}

/** 假书籍仓储（查重 + 加入书架） */
function fakeBookRepo(shelfBooks) {
  const state = { added: [] };
  return {
    state,
    getAllBooks: async () => (shelfBooks === undefined ? [] : shelfBooks),
    addSearchBook: async (searchBook, chapters, groupId) => {
      state.added.push({ searchBook, chapters, groupId });
      return searchBook.toBook();
    },
  };
}

/**
 * 假 fetcher：记录调用顺序、统计在飞峰值；按 sourceUrl 分发剧本。
 * 剧本项：{ delayMs, body, ok, error, throwError, finalUrl, elapsedMs }
 */
function fakeFetcher(plan) {
  const state = { calls: [], order: [], inFlight: 0, maxInFlight: 0 };
  const fetcher = {
    fetch: async (req) => {
      state.calls.push(req);
      state.order.push(req.sourceUrl);
      state.inFlight++;
      if (state.inFlight > state.maxInFlight) {
        state.maxInFlight = state.inFlight;
      }
      const item = plan[req.sourceUrl] === undefined ? { body: '' } : plan[req.sourceUrl];
      try {
        const delay = item.delayMs === undefined ? 0 : item.delayMs;
        if (delay > 0) {
          await sleep(delay);
        }
        if (item.throwError !== undefined) {
          throw new Error(item.throwError);
        }
        const resp = new SearchResponse();
        resp.ok = item.ok === undefined ? true : item.ok;
        resp.body = item.body === undefined ? '' : item.body;
        resp.finalUrl = item.finalUrl === undefined ? req.ruleUrl : item.finalUrl;
        resp.error = item.error === undefined ? '' : item.error;
        resp.elapsedMs = item.elapsedMs === undefined ? delay : item.elapsedMs;
        return resp;
      } finally {
        state.inFlight--;
      }
    },
  };
  return { fetcher, state };
}

/** 记录所有回调的 listener */
function recordingListener() {
  const log = {
    states: [], settled: [], snapshots: [], finished: [],
  };
  const listener = {
    onStateChanged: (state) => {
      log.states.push(state);
    },
    onSourceSettled: (row) => {
      log.settled.push(row.name);
    },
    onResultsChanged: (snapshot) => {
      log.snapshots.push({ finished: snapshot.finished, total: snapshot.total, count: snapshot.resultCount });
    },
    onSearchFinished: (summary) => {
      log.finished.push(summary);
    },
  };
  return { listener, log };
}

/** 造 N 个源，每个返回一本不同的书 */
function manySources(n) {
  const sources = [];
  const plan = {};
  for (let i = 0; i < n; i++) {
    const url = `http://s${i}.test`;
    sources.push(makeSource(url, `源${i}`));
    plan[url] = {
      body: searchHtml([{ name: `书${i}`, author: `作者${i}` }]),
      delayMs: 10,
    };
  }
  return { sources, plan };
}

async function main() {

/* ═══════════ 静态守卫：新一轮搜索必须先清 UI 旧结果（V9 串台） ═══════════ */
{
  const pageSrc = fs.readFileSync(path.join(ETS, 'pages/SearchPage.ets'), 'utf8');
  const doSearchBody = pageSrc.slice(pageSrc.indexOf('private doSearch('),
    pageSrc.indexOf('private handleQueryChange('));
  const searchCall = doSearchBody.indexOf('this.vm.search(');
  const syncCall = doSearchBody.lastIndexOf('this.syncResults()');
  ok('doSearch 在 vm.search 之后同步空结果（清掉上一轮的书）',
    searchCall >= 0 && syncCall > searchCall);
}

/* ═══════════════════════ 测试 1：单源请求链（AnalyzeUrl → AnalyzeRule → SearchBook） ═══════════════════════ */
console.log('\n[1] 单源请求链：URL 拼装 / 请求头 / ruleSearch 解析');
{
  HTTP.reset();
  HTTP.handler = (req) => ({
    ok: true,
    body: searchHtml([
      {
        name: '斗破苍穹', author: '天蚕土豆', kind: '玄幻', words: '532万字',
        last: '第1648章 大结局', intro: '这里是简介', cover: '/img/1.jpg', href: '/book/1',
      },
      {
        name: '武动乾坤', author: '天蚕土豆', kind: '玄幻', words: '300万字',
        last: '第1000章', intro: '', cover: '', href: 'http://s0.test/book/2',
      },
    ]),
    callTime: 42,
  });

  const source = makeSource('http://s0.test', '测试源', {
    searchUrl: 'http://s0.test/search?q={{key}}&p={{page}}',
    header: '{"X-Test":"yes"}',
    weight: 5,
    customOrder: 3,
  });
  const vm = new SearchViewModel(fakeSourceRepo([source]), null);

  const summary = await vm.search('斗破苍穹');

  eq(HTTP.requests.length, 1, '真的发出了 1 次请求');
  const req = HTTP.requests[0];
  const encoded = encodeURIComponent('斗破苍穹');
  ok(req.url.indexOf(encoded) >= 0, 'URL 里的 {{key}} 已按 query 规则编码',
    req.url + ' 应含 ' + encoded);
  ok(req.url.indexOf('p=1') >= 0, '{{page}} 替换成 1', req.url);
  ok(req.url.startsWith('http://s0.test/search'), '请求地址来自书源 searchUrl', req.url);
  eq(req.headers['X-Test'], 'yes', '源级 header 生效');
  ok(typeof req.headers['User-Agent'] === 'string', '自动补 UA');
  eq(req.limiterKey, 'http://s0.test', '同书源共用一个限流桶');

  eq(summary.state, SearchState.FINISHED, '搜完状态 FINISHED');
  eq(summary.totalSources, 1, '1 个源');
  eq(summary.succeeded, 1, '1 个源成功');
  eq(summary.rawBooks, 2, '原始 2 条');
  eq(summary.totalBooks, 2, '去重后 2 条');

  eq(vm.results.length, 2, '2 条结果');
  const c0 = vm.results[0];
  eq(c0.name, '斗破苍穹', '书名');
  eq(c0.author, '天蚕土豆', '作者');
  eq(c0.kind, '玄幻', '分类');
  eq(c0.wordCount, '532万字', '字数');
  eq(c0.latestChapterTitle, '第1648章 大结局', '最新章节');
  eq(c0.intro, '这里是简介', '简介');
  eq(c0.bookUrl, 'http://s0.test/book/1', '相对 bookUrl 已补成绝对地址');
  eq(c0.coverUrl, 'http://s0.test/img/1.jpg', '相对 coverUrl 已补成绝对地址');
  eq(c0.origin, 'http://s0.test', '来源地址');
  eq(c0.originName, '测试源', '来源名');
  eq(c0.originCount, 1, '单源命中数为 1');
  eq(c0.originOrder, 3, '书源 customOrder 透传');
  eq(c0.inShelf, false, '不在书架');
  eq(c0.subtitle(), '天蚕土豆 · 玄幻 · 532万字', '副标题拼装');
  eq(c0.originBadge(), '测试源', '单源徽标显示源名');
  eq(vm.results[1].bookUrl, 'http://s0.test/book/2', '已是绝对地址时不再改写');
  eq(vm.results[1].coverUrl, '', '空封面保持空串');

  const raw = vm.findSearchBook(c0);
  ok(raw !== null, '能取到原始 SearchBook');
  eq(raw.origin, 'http://s0.test', 'SearchBook.origin');
  eq(raw.newsOrigin === undefined, true, 'SearchBook 无多余字段');
  eq(raw.type, BOOK_TYPE_TEXT, '文本源 → 文本类型');
  eq(raw.originList.length, 1, 'SearchBook.originList 初始化');
}

/* ═══════════════════════ 测试 2：并发限流峰值 ═══════════════════════ */
console.log('\n[1b] 书名/作者取到 innerHTML 时剥成纯文本');
{
  // 真实场景：5Sing 等源把 name 规则写成 `.name`（取 innerHTML）而不是 `.name@text`，
  // 书名就会变成 `<em class="keyword">test</em> 54sai`（真机实测）。
  HTTP.reset();
  HTTP.handler = () => ({
    ok: true,
    body: '<html><body><ul class="book-list">'
      + '<li class="book"><a class="name" href="/book/9"><em class="keyword">斗罗</em>大陆</a>'
      + '<span class="author"><b>唐家三少</b></span>'
      + '<span class="kind">玄幻&nbsp;小说</span>'
      + '<span class="words">300<em>万</em>字</span>'
      + '<p class="intro">简介&#8226;带实体</p>'
      + '<img class="cover" src="/img/9.jpg"/></li>'
      + '</ul></body></html>',
    callTime: 12,
  });
  const rule = ruleSearchOf();
  rule.name = '.name';        // 故意不带 @text
  rule.author = '.author';
  rule.kind = '.kind';
  rule.wordCount = '.words';
  rule.intro = '.intro';
  const vm = new SearchViewModel(
    fakeSourceRepo([makeSource('http://s0.test', '标签源', { rule })]), null);
  await vm.search('斗罗');

  eq(vm.results.length, 1, '仍解析出 1 条');
  const hb = vm.results[0];
  eq(hb.name, '斗罗大陆', '书名剥掉 <em> 标签');
  eq(hb.author, '唐家三少', '作者剥掉 <b> 标签');
  eq(hb.kind, '玄幻 小说', '书名里的 &nbsp; 解成空格');
  eq(hb.wordCount, '300万字', '字数里的内联标签被剥掉');
  ok(hb.intro.indexOf('<') < 0 && hb.intro.indexOf('>') < 0, '简介不含尖括号', hb.intro);
  ok(hb.intro.indexOf('•') >= 0, '数字实体 &#8226; 被解码', hb.intro);
}

console.log('\n[2] 并发限流：12 源 / 默认 6 并发');
{
  const { sources, plan } = manySources(12);
  for (const url of Object.keys(plan)) {
    plan[url].delayMs = 25;
  }
  const { fetcher, state } = fakeFetcher(plan);
  const vm = new SearchViewModel(fakeSourceRepo(sources), null);
  vm.setFetcher(fetcher);

  eq(vm.getConcurrency(), SEARCH_DEFAULT_CONCURRENCY, `默认并发 ${SEARCH_DEFAULT_CONCURRENCY}`);

  const summary = await vm.search('任意');

  eq(state.calls.length, 12, '12 个源都发了请求');
  eq(state.maxInFlight, SEARCH_DEFAULT_CONCURRENCY, `fetch 内观测到的最大并发恰好 ${SEARCH_DEFAULT_CONCURRENCY}`);
  ok(state.maxInFlight <= SEARCH_DEFAULT_CONCURRENCY, '没有超过限流上限');
  eq(vm.peakConcurrency, SEARCH_DEFAULT_CONCURRENCY, 'VM 报告的并发峰值 = 默认并发');
  eq(summary.succeeded, 12, '12 源全成功');
  eq(summary.totalBooks, 12, '12 条结果');
  eq(vm.finishedSources, 12, '完成源数 12');
  eq(vm.runningSources, 0, '收尾后无在飞任务');

  // 调大并发：上限生效
  const b = manySources(12);
  for (const url of Object.keys(b.plan)) {
    b.plan[url].delayMs = 20;
  }
  const f2 = fakeFetcher(b.plan);
  const vm2 = new SearchViewModel(fakeSourceRepo(b.sources), null);
  vm2.setFetcher(f2.fetcher);
  vm2.setConcurrency(100);
  eq(vm2.getConcurrency(), SEARCH_MAX_CONCURRENCY, '并发被 clamp 到上限');
  await vm2.search('任意');
  eq(f2.state.maxInFlight, 12, '放开后 12 个源同时飞（未超上限）');
  ok(f2.state.maxInFlight <= SEARCH_MAX_CONCURRENCY, '峰值不超过 clamp 后的上限');

  // 调小并发：串行
  const c = manySources(4);
  const f3 = fakeFetcher(c.plan);
  const vm3 = new SearchViewModel(fakeSourceRepo(c.sources), null);
  vm3.setFetcher(f3.fetcher);
  vm3.setConcurrency(1);
  await vm3.search('任意');
  eq(f3.state.maxInFlight, 1, '并发 1 时严格串行');
  eq(vm3.results.length, 4, '串行也拿到全部 4 条');
}

/* ═══════════════════════ 测试 3：逐步返回（先回先推） ═══════════════════════ */
console.log('\n[3] 逐步返回：回调次数与到达顺序');
{
  const plan = {};
  const sources = [];
  // 故意让「后面的源」先返回，验证不是按发起顺序批量推
  const delays = [60, 10, 40, 20];
  for (let i = 0; i < 4; i++) {
    const url = `http://p${i}.test`;
    sources.push(makeSource(url, `源${i}`));
    plan[url] = { delayMs: delays[i], body: searchHtml([{ name: `书${i}`, author: '同一作者' }]) };
  }
  const { fetcher } = fakeFetcher(plan);
  const vm = new SearchViewModel(fakeSourceRepo(sources), null);
  vm.setFetcher(fetcher);
  const rec = recordingListener();
  vm.setListener(rec.listener);

  const summary = await vm.search('关键词');

  eq(rec.log.settled.length, 4, 'onSourceSettled 每源一次（共 4 次）');
  eq(rec.log.snapshots.length, 4, 'onResultsChanged 每源一次（共 4 次）');
  eq(rec.log.finished.length, 1, 'onSearchFinished 只一次');
  eq(rec.log.settled[0], '源1', '最先返回的是延迟最小的源1');
  eq(rec.log.settled[3], '源0', '最后返回的是延迟最大的源0');
  eq(rec.log.snapshots[0].count, 1, '首次回调只有 1 条结果（不是等全部）');
  eq(rec.log.snapshots[1].count, 2, '第二次回调 2 条');
  eq(rec.log.snapshots[3].count, 4, '最后一次 4 条');
  eq(rec.log.snapshots[0].finished, 1, '快照里已完成源数递增');
  eq(rec.log.snapshots[3].finished, 4, '最后一次已完成 4 源');
  eq(rec.log.snapshots[3].total, 4, '总数 4');
  eq(rec.log.finished[0].state, SearchState.FINISHED, '收尾汇总状态');
  eq(rec.log.states.length, 2, '状态回调：SEARCHING + FINISHED');
  eq(rec.log.states[0], SearchState.SEARCHING, '先 SEARCHING');
  eq(rec.log.states[1], SearchState.FINISHED, '后 FINISHED');
  eq(summary.totalBooks, 4, '4 条结果（作者相同但书名不同 → 不合并）');
}

/* ═══════════════════════ 测试 4：归并去重 ═══════════════════════ */
console.log('\n[4] 归并去重：同名同作者合一条');
{
  const plan = {
    'http://m0.test': {
      delayMs: 1,
      body: searchHtml([{ name: '诡秘之主', author: '爱潜水的乌贼', kind: '', intro: '', cover: '/c0.jpg', last: '第1章' }]),
    },
    'http://m1.test': {
      delayMs: 5,
      body: searchHtml([{ name: '诡秘之主', author: '爱潜水的乌贼', kind: '克苏鲁', intro: '简介来自源1', cover: '', last: '' }]),
    },
    'http://m2.test': {
      delayMs: 9,
      body: searchHtml([
        { name: '诡秘之主', author: '爱潜水的乌贼', kind: '玄疑', intro: '另一个简介', cover: '/c2.jpg' },
        { name: '诡秘之主2', author: '爱潜水的乌贼' },
      ]),
    },
  };
  const sources = [
    makeSource('http://m0.test', '源M0', { weight: 10 }),
    makeSource('http://m1.test', '源M1', { weight: 5 }),
    makeSource('http://m2.test', '源M2', { weight: 1 }),
  ];
  const { fetcher } = fakeFetcher(plan);
  const vm = new SearchViewModel(fakeSourceRepo(sources), null);
  vm.setFetcher(fetcher);

  const summary = await vm.search('诡秘之主');

  eq(vm.results.length, 2, '3 源 4 条原始结果 → 去重后 2 条');
  eq(summary.rawBooks, 4, '原始 4 条');
  eq(summary.totalBooks, 2, '去重后 2 条');
  const cell = vm.results[0];
  eq(cell.name, '诡秘之主', '第一条是诡秘之主');
  eq(cell.originCount, 3, '3 个来源命中');
  eq(cell.originBadge(), '3 源', '多源徽标显示 N 源');
  eq(cell.origins.length, 3, 'origins 记录 3 个地址');
  eq(cell.origins[0], 'http://m0.test', '首元素是权重最高的源');
  eq(cell.originListText().split('、').length, 3, '来源名逗号拼接 3 个');
  eq(cell.kind, '克苏鲁', '空分类由后续源补齐（取先到的非空值）');
  eq(cell.intro, '简介来自源1', '空简介由后续源补齐');
  eq(cell.coverUrl, 'http://m0.test/c0.jpg', '封面取首个非空');
  eq(cell.latestChapterTitle, '第1章', '最新章节取首个非空');
  eq(cell.bookUrl, 'http://m0.test/book/' + encodeURIComponent('诡秘之主'), 'bookUrl 保持首个来源');
  eq(vm.results[1].name, '诡秘之主2', '书名不同不合并');
  eq(vm.results[1].originCount, 1, '新书来源数 1');
  eq(vm.results[1].originNames[0], '源M2', '新书来源名');

  // 每个命中源都要带自己的详情地址（详情页换源弹窗靠它直接切源，不用重搜）
  eq(cell.sources.length, 3, 'sources 明细 3 条');
  eq(cell.sources[0].origin, 'http://m0.test', '明细首个来源地址');
  eq(cell.sources[1].originName, '源M1', '明细里带来源名');
  eq(cell.sources[1].bookUrl.indexOf('http://m1.test/book/'), 0,
    '明细里每个源是**自己**的详情地址（不是代表源的）');
  ok(cell.sources[1].bookUrl !== cell.bookUrl, '非代表源的地址与 cell.bookUrl 不同');
  eq(cell.sources[1].name, '诡秘之主', '明细带该源的书名');
  const json = SearchResultCell.sourcesJson(cell.sources);
  const back = JSON.parse(json);
  eq(back.length, 3, 'sourcesJson 输出 3 条');
  eq(back[2].origin, 'http://m2.test', 'JSON 里来源地址正确');
  eq(back[2].bookUrl, cell.sources[2].bookUrl, 'JSON 里详情地址正确');
  eq(SearchResultCell.sourcesJson([]), '', '空来源不给详情页传参数');

  // mergeKey 的规范化：空白/大小写不影响归并
  eq(mergeKeyOf('诡秘 之主', '爱潜水的乌贼'), mergeKeyOf('诡秘之主', '爱潜水的乌贼'), '空白归一');
  ok(mergeKeyOf('A', 'B') !== mergeKeyOf('A', 'C'), '作者不同则键不同');
  ok(mergeKeyOf('Abc', 'x') === mergeKeyOf('abc', 'x'), '大小写归一');
}

/* ═══════════════════════ 测试 5：取消语义 ═══════════════════════ */
console.log('\n[5] 取消：置标志位，不抛异常');
{
  const plan = {};
  const sources = [];
  for (let i = 0; i < 6; i++) {
    const url = `http://c${i}.test`;
    sources.push(makeSource(url, `源C${i}`));
    plan[url] = { delayMs: i === 0 ? 1 : 40, body: searchHtml([{ name: `书C${i}`, author: 'A' }]) };
  }
  const { fetcher, state } = fakeFetcher(plan);
  const vm = new SearchViewModel(fakeSourceRepo(sources), null);
  vm.setFetcher(fetcher);
  vm.setConcurrency(1); // 串行：便于精确控制「取消时只完成 1 个源」
  const rec = recordingListener();
  vm.setListener(rec.listener);

  let thrown = null;
  let summary = null;
  const running = vm.search('取消测试').catch((e) => {
    thrown = e;
    return null;
  });
  // 等第一个源完成后再取消
  for (let i = 0; i < 200 && vm.finishedSources === 0; i++) {
    await sleep(5);
  }
  eq(vm.finishedSources, 1, '取消前已完成 1 个源');
  eq(vm.state, SearchState.SEARCHING, '取消前是 SEARCHING');
  vm.cancel();
  eq(vm.state, SearchState.CANCELLED, 'cancel 后立刻变 CANCELLED');
  summary = await running;

  eq(thrown, null, '取消不抛异常');
  ok(summary !== null, 'search() 正常 resolve');
  eq(summary.state, SearchState.CANCELLED, '汇总状态 CANCELLED');
  eq(vm.state, SearchState.CANCELLED, 'VM 状态 CANCELLED');
  ok(state.calls.length <= 2, '取消后几乎立刻停手（串行下最多 1 个在飞 + 1 个已出队）：' + state.calls.length);
  ok(state.calls.length < 6, '取消后没有再请求剩余源');
  eq(vm.results.length, 1, '已返回的结果保留');
  eq(vm.finishedSources, 6, '全部源都被结算（成功的 + 跳过的）');
  let skipped = 0;
  let cancelledRows = 0;
  for (const row of vm.sources) {
    if (row.status === SearchSourceStatus.SKIPPED) {
      skipped++;
      if (row.error === '已取消') {
        cancelledRows++;
      }
    }
  }
  eq(skipped + vm.successCount, 6, '每个源都落到 SUCCESS 或 SKIPPED');
  ok(skipped >= 4, '至少 4 个源被跳过：' + skipped);
  eq(cancelledRows, skipped, 'SKIPPED 原因都是「已取消」');
  eq(rec.log.finished.length, 1, '取消也只收尾一次');
  eq(rec.log.finished[0].state, SearchState.CANCELLED, '收尾回调状态 CANCELLED');
  eq(vm.shouldShowEmpty(), false, '有结果时不画空态');
  eq(vm.emptyText(), '已取消搜索', '取消态的文案');

  // 取消之后还能继续搜
  state.calls.length = 0;
  plan['http://c0.test'].delayMs = 1;
  const vm2Summary = await vm.search('第二轮');
  eq(vm2Summary.state, SearchState.FINISHED, '新一轮搜索正常完成');
  eq(vm2Summary.totalSources, 6, '新一轮重新统计源数');

  // IDLE 状态下 cancel 无副作用
  const idleVm = new SearchViewModel(fakeSourceRepo([]), null);
  idleVm.cancel();
  eq(idleVm.state, SearchState.IDLE, 'IDLE 时 cancel 不改状态');
}

/* ═══════════════════════ 测试 6：错误隔离 ═══════════════════════ */
console.log('\n[6] 错误隔离：单源失败不拖垮其他源');
{
  const plan = {
    'http://e0.test': { throwError: '连接被重置' },
    'http://e1.test': { ok: false, error: 'HTTP 503' },
    'http://e2.test': { body: '   ' },
    'http://e3.test': { body: '<html><body><p>没有匹配项</p></body></html>' },
    'http://e4.test': { body: searchHtml([{ name: '好书', author: '好作者' }]) },
    'http://e5.test': { body: searchHtml([{ name: '另一本', author: '另一作者' }]) },
  };
  const sources = Object.keys(plan).map((url, i) => makeSource(url, `源E${i}`));
  const { fetcher } = fakeFetcher(plan);
  const vm = new SearchViewModel(fakeSourceRepo(sources), null);
  vm.setFetcher(fetcher);

  const summary = await vm.search('隔离');

  eq(summary.state, SearchState.FINISHED, '整体仍然成功收尾');
  eq(summary.totalSources, 6, '6 个源');
  eq(summary.succeeded, 2, '2 个源成功');
  eq(summary.failed, 3, '3 个源失败');
  eq(summary.empty, 1, '1 个源无结果（解析不到书）');
  eq(vm.failedCount, 3, 'VM 失败计数');
  eq(vm.failedSources.length, 3, 'failedSources 记录 3 个');
  ok(vm.failedSources.indexOf('源E0') >= 0, '抛异常的源进 failedSources');
  ok(vm.failedSources.indexOf('源E1') >= 0, 'HTTP 失败的源进 failedSources');
  ok(vm.failedSources.indexOf('源E2') >= 0, '空响应的源进 failedSources');
  eq(vm.results.length, 2, '两个好源的结果都在');
  const byName = {};
  for (const c of vm.results) {
    byName[c.name] = c;
  }
  ok(byName['好书'] !== undefined, '好书在结果里');
  ok(byName['另一本'] !== undefined, '另一本在结果里');
  // 每源状态文案
  const row0 = vm.sources.filter((r) => r.name === '源E0')[0];
  eq(row0.status, SearchSourceStatus.FAILED, '源E0 FAILED');
  eq(row0.statusText(), '失败', '失败状态文案');
  ok(row0.detailText().indexOf('连接被重置') >= 0, '失败原因冒到 UI：' + row0.detailText());
  const row3 = vm.sources.filter((r) => r.name === '源E3')[0];
  eq(row3.status, SearchSourceStatus.EMPTY, '无匹配 → EMPTY');
  eq(row3.detailText().indexOf('无结果'), 0, 'EMPTY 文案');

  // 全部失败时的空态文案
  const allBad = fakeFetcher({
    'http://x.test': { ok: false, error: 'boom' },
  });
  const vmBad = new SearchViewModel(fakeSourceRepo([makeSource('http://x.test', '坏源')]), null);
  vmBad.setFetcher(allBad.fetcher);
  await vmBad.search('全失败');
  eq(vmBad.shouldShowEmpty(), true, '全失败画空态');
  eq(vmBad.emptyText(), '全部书源都搜索失败了', '全失败文案');
}

/* ═══════════════════════ 测试 7：状态机 / 文案 / 无源 ═══════════════════════ */
console.log('\n[7] 状态机 / 文案 / 边界');
{
  const { sources, plan } = manySources(2);
  const { fetcher } = fakeFetcher(plan);
  const vm = new SearchViewModel(fakeSourceRepo(sources), null);
  vm.setFetcher(fetcher);

  eq(vm.state, SearchState.IDLE, '初始 IDLE');
  eq(vm.stateText(), '', 'IDLE 无文案');
  eq(vm.isSearching(), false, '初始不在搜索');
  eq(vm.shouldShowLoading(), false, 'IDLE 不画加载');
  eq(vm.shouldShowEmpty(), false, 'IDLE 不画空态');
  eq(vm.progressText(), '', 'IDLE 无进度');

  await vm.search('两源');
  eq(vm.stateText(), '搜索完成', 'FINISHED 文案');
  eq(vm.progressText(), '2/2 源 · 2 本', '进度文案');
  eq(vm.isSearching(), false, '结束后不在搜索');
  eq(vm.shouldShowLoading(), false, '结束后不画加载');
  eq(vm.getLastSummary().summaryText().indexOf('2 源') >= 0, true, '汇总文案含源数：' + vm.getLastSummary().summaryText());

  vm.reset();
  eq(vm.state, SearchState.IDLE, 'reset 回 IDLE');
  eq(vm.results.length, 0, 'reset 清空结果');
  eq(vm.totalSources, 0, 'reset 清空源数');

  // 无书源
  const emptyVm = new SearchViewModel(fakeSourceRepo([]), null);
  const emptySummary = await emptyVm.search('没源');
  eq(emptySummary.state, SearchState.FINISHED, '没有书源也正常收尾');
  eq(emptyVm.emptyText(), '没有启用的书源', '无源文案');
  eq(emptyVm.shouldShowEmpty(), true, '无源且有错误文案 → 画错误/空态');

  // 仓储为 null
  const nullVm = new SearchViewModel(null, null);
  const nullSummary = await nullVm.search('无仓储');
  eq(nullSummary.state, SearchState.FINISHED, '无仓储也是 FINISHED（错误态）');
  eq(nullVm.errorText, '书源仓储不可用（数据库未初始化）', '无仓储错误文案');
  eq(nullVm.emptyText(), '书源仓储不可用（数据库未初始化）', 'emptyText 回落到错误文案');

  // 空关键字
  const blankVm = new SearchViewModel(fakeSourceRepo(sources), null);
  const blankSummary = await blankVm.search('   ');
  eq(blankSummary.state, SearchState.IDLE, '空关键字 → IDLE');
  eq(blankVm.errorText, '请输入搜索关键字', '空关键字提示');
  eq(blankVm.state, SearchState.IDLE, '状态仍是 IDLE');
}

/* ═══════════════════════ 测试 8：分组过滤 / 权重排序 / 缺搜索地址 ═══════════════════════ */
console.log('\n[8] 分组过滤 / 权重排序 / 缺搜索地址');
{
  const plan = {};
  const mk = (url, name, group, weight, order, searchUrl) => {
    plan[url] = { body: searchHtml([{ name: '书' + name, author: 'A' }]) };
    return makeSource(url, name, { group, weight, customOrder: order, searchUrl });
  };
  const sources = [
    mk('http://g0.test', '低权重', '玄幻', 1, 0, 'http://g0.test/s?q={{key}}'),
    mk('http://g1.test', '高权重', '玄幻,都市', 9, 5, 'http://g1.test/s?q={{key}}'),
    mk('http://g2.test', '都市源', '都市', 5, 1, 'http://g2.test/s?q={{key}}'),
    mk('http://g3.test', '被禁用', '玄幻', 99, 0, 'http://g3.test/s?q={{key}}'),
    mk('http://g4.test', '无搜索地址', '玄幻', 50, 0, ''),
  ];
  sources[3].enabled = false;
  const { fetcher, state } = fakeFetcher(plan);

  // 并发 1 才能观测到「发起顺序」
  const vm = new SearchViewModel(fakeSourceRepo(sources), null);
  vm.setFetcher(fetcher);
  vm.setConcurrency(1);
  const summary = await vm.search('排序', '玄幻');

  eq(summary.totalSources, 3, '分组「玄幻」里 3 个源（禁用 / 其他分组被排除）');
  eq(state.order.length, 2, '只有 2 个源真的发了请求（无搜索地址的被跳过）');
  const realOrder = state.order;
  eq(realOrder.length, 2, '实际请求 2 次（无搜索地址的源不占并发槽）');
  eq(realOrder[0], 'http://g1.test', '权重高的先跑');
  eq(realOrder[1], 'http://g0.test', '权重低的后跑');
  const skippedRow = vm.sources.filter((r) => r.name === '无搜索地址')[0];
  eq(skippedRow.status, SearchSourceStatus.SKIPPED, '无搜索地址 → SKIPPED');
  eq(skippedRow.detailText(), '缺少搜索地址', '跳过原因');
  eq(summary.skipped, 1, '汇总里跳过 1 个');
  eq(vm.finishedSources, 3, '完成数把跳过也算进去');

  // 不传分组 = 全部启用源
  const vm2 = new SearchViewModel(fakeSourceRepo(sources), null);
  const f2 = fakeFetcher(plan);
  vm2.setFetcher(f2.fetcher);
  const s2 = await vm2.search('全部');
  eq(s2.totalSources, 4, '不传分组时含全部启用源（禁用的那个不算）');

  // 分组不存在
  const vm3 = new SearchViewModel(fakeSourceRepo(sources), null);
  vm3.setFetcher(fakeFetcher(plan).fetcher);
  await vm3.search('空分组', '不存在的组');
  eq(vm3.totalSources, 0, '分组里没有源');
  eq(vm3.errorText, '分组「不存在的组」里没有启用的书源', '分组为空文案');

  // 排序函数本身
  const a = makeSource('http://a.test', '甲', { weight: 5, customOrder: 2 });
  const b = makeSource('http://b.test', '乙', { weight: 5, customOrder: 1 });
  const c = makeSource('http://c.test', '丙', { weight: 9 });
  ok(compareSourceOrder(c, a) < 0, '权重高的排前面');
  ok(compareSourceOrder(a, b) > 0, '同权重时 customOrder 小的排前面');
}

/* ═══════════════════════ 测试 9：书架查重 / 加入书架 / 类型映射 ═══════════════════════ */
console.log('\n[9] 书架查重 / 加入书架 / 类型映射');
{
  const plan = {
    'http://d0.test': { body: searchHtml([{ name: '已在架', author: '甲', href: 'http://d0.test/b/1' }]) },
    'http://d1.test': { body: searchHtml([{ name: '同名异址', author: '乙', href: 'http://d1.test/b/2' }]) },
    'http://d2.test': { body: searchHtml([{ name: '新书', author: '丙', href: 'http://d2.test/b/3' }]) },
  };
  const shelf0 = new Book();
  shelf0.name = '已在架';
  shelf0.author = '甲';
  shelf0.bookUrl = 'http://d0.test/b/1';
  shelf0.origin = 'http://d0.test';
  const shelf1 = new Book();
  shelf1.name = '同名异址';
  shelf1.author = '乙';
  shelf1.bookUrl = 'http://other.test/x';
  shelf1.origin = 'http://other.test';
  const shelf2 = new Book();
  shelf2.name = '撞址异源';
  shelf2.author = '丁';
  shelf2.bookUrl = 'http://d2.test/b/3'; // 和「新书」同址，但来源不同
  shelf2.origin = 'http://legacy.test';

  const bookRepo = fakeBookRepo([shelf0, shelf1, shelf2]);
  const sources = [
    makeSource('http://d0.test', '源D0', { sourceType: 0 }),
    makeSource('http://d1.test', '源D1', { sourceType: 1 }),
    makeSource('http://d2.test', '源D2', { sourceType: 4 }),
  ];
  const { fetcher } = fakeFetcher(plan);
  const vm = new SearchViewModel(fakeSourceRepo(sources), bookRepo);
  vm.setFetcher(fetcher);
  await vm.search('查重');

  const byName = {};
  for (const c of vm.results) {
    byName[c.name] = c;
  }
  eq(byName['已在架'].inShelf, true, '同源同址命中书架');
  eq(byName['同名异址'].inShelf, false, '同名同作者但异源异址不算在架');
  eq(byName['新书'].inShelf, false, '同址异源不算在架');

  const added = await vm.addToShelf(byName['新书'], 7);
  eq(added, true, '加入书架成功');
  eq(bookRepo.state.added.length, 1, '仓储被调用 1 次');
  eq(bookRepo.state.added[0].searchBook.name, '新书', '传的是原始 SearchBook');
  eq(bookRepo.state.added[0].groupId, 7, '分组透传');
  eq(byName['新书'].inShelf, true, '加入后标记为在架');

  // 仓储不可用
  const noRepoVm = new SearchViewModel(fakeSourceRepo([]), null);
  const ok2 = await noRepoVm.addToShelf(byName['新书'], 0);
  eq(ok2, false, '无书籍仓储时返回 false');
  eq(noRepoVm.errorText, '书籍仓储不可用（数据库未初始化）', '无仓储文案');

  // 类型映射（对齐上游 BookSource.getBookType()）
  eq(bookTypeOfSourceType(0), BOOK_TYPE_TEXT, '文本源 → TEXT');
  eq(bookTypeOfSourceType(1), BOOK_TYPE_AUDIO, '音频源 → AUDIO');
  eq(bookTypeOfSourceType(2), BOOK_TYPE_IMAGE, '图片源 → IMAGE（漫画走漫画阅读器）');
  eq(bookTypeOfSourceType(3), BOOK_TYPE_TEXT | BOOK_TYPE_WEB_FILE,
    '文件源 → TEXT|WEB_FILE（上游是 text or webFile，只给 webFile 会被判成非文本）');
  eq(bookTypeOfSourceType(4), BOOK_TYPE_VIDEO, '视频源 → VIDEO');
  eq(bookTypeOfSourceType(99), BOOK_TYPE_TEXT, '未知类型 → TEXT');
  eq(vm.sources.length, 3, '3 个源行');
}

/* ═══════════════════════ 测试 10：关键字历史 ═══════════════════════ */
console.log('\n[10] 关键字历史 / 热词');
{
  const store = new MemorySearchKeywordStore();
  const vm = new SearchViewModel(fakeSourceRepo([]), null);
  vm.setKeywordStore(store);
  await vm.loadHistory();
  eq(vm.historyWords.length, 0, '初始无历史');
  eq(vm.hotWords.length > 0, true, '无历史时热词用内置词条');
  eq(vm.hotWords[0], '诡秘之主', '内置热词首项');

  await vm.saveKeyword('  甲  ');
  eq(vm.historyWords[0], '甲', '关键字 trim 后入库');
  await sleep(3);
  await vm.saveKeyword('乙');
  eq(vm.historyWords[0], '乙', '最近使用的排最前');
  await sleep(3);
  await vm.saveKeyword('甲');
  eq(vm.historyWords[0], '甲', '再次使用后回到最前');
  await sleep(3);
  await vm.saveKeyword('甲');
  eq(vm.historyWords.length, 2, '去重，不会重复记');
  await vm.saveKeyword('   ');
  eq(vm.historyWords.length, 2, '空关键字不入库');

  const rows = await store.loadAll();
  let jia = null;
  for (const r of rows) {
    if (r.word === '甲') {
      jia = r;
    }
  }
  ok(jia !== null, 'SearchKeyword 记录存在');
  eq(jia.usage, 3, 'usage 累加（首次 1 + 复用 2 次）');
  ok(jia.lastUseTime > 0, 'lastUseTime 有值');

  eq(vm.hotWords[0], '甲', '热词按 usage 排序，甲最多');
  eq(vm.hotWords.length <= 10, true, '热词数量受上限约束');

  await vm.clearHistory();
  eq(vm.historyWords.length, 0, '清空历史');
  eq(vm.hotWords[0], '诡秘之主', '清空后热词回到内置词条');

  // 搜索会自动记历史
  const plan = { 'http://h.test': { body: searchHtml([{ name: '书', author: 'A' }]) } };
  const vm2 = new SearchViewModel(fakeSourceRepo([makeSource('http://h.test', '源H')]), null);
  vm2.setFetcher(fakeFetcher(plan).fetcher);
  vm2.setKeywordStore(store);
  await vm2.search('自动记录');
  eq(vm2.historyWords[0], '自动记录', '搜索完自动写历史');
  const rows2 = await store.loadAll();
  eq(rows2.filter((r) => r.word === '自动记录').length, 1, '同一关键字只有一条记录');

  // 存储异常不影响搜索
  const badStore = {
    loadAll: async () => { throw new Error('存储炸了'); },
    upsert: async () => { throw new Error('存储炸了'); },
    clear: async () => { throw new Error('存储炸了'); },
  };
  const vm3 = new SearchViewModel(fakeSourceRepo([makeSource('http://h.test', '源H')]), null);
  vm3.setFetcher(fakeFetcher(plan).fetcher);
  vm3.setKeywordStore(badStore);
  const s3 = await vm3.search('存储炸了也要能搜');
  eq(s3.state, SearchState.FINISHED, '历史存储异常不影响搜索');
  eq(vm3.results.length, 1, '结果照常返回');

  eq(SEARCH_HISTORY_MAX > 0, true, '历史上限常量存在');
}

/* ═══════════════════════ 测试 11：listener 可省略 / Noop / 空快照 ═══════════════════════ */
console.log('\n[11] listener 可选 / 其他小逻辑');
{
  const plan = { 'http://n.test': { body: searchHtml([{ name: '书N', author: 'A' }]) } };
  const vm = new SearchViewModel(fakeSourceRepo([makeSource('http://n.test', '源N')]), null);
  vm.setFetcher(fakeFetcher(plan).fetcher);
  const noop = new NoopSearchListener();
  noop.onStateChanged(1);
  noop.onSourceSettled(null);
  noop.onResultsChanged(null);
  noop.onSearchFinished(null);
  ok(true, 'NoopSearchListener 可调用');
  vm.setListener(noop);
  const s = await vm.search('无声');
  eq(s.state, SearchState.FINISHED, '挂了 noop listener 也正常');
  vm.setListener(null);
  const s2 = await vm.search('无 listener');
  eq(s2.state, SearchState.FINISHED, 'listener 为 null 也正常');

  eq(describeError(new Error('boom')), 'boom', 'describeError 取 message');
  eq(describeError('字符串错误'), '字符串错误', 'describeError 兜底');
  eq(describeError(null), '未知错误', 'describeError null');

  // 结果行的其他派生文案
  const cell = vm.results[0];
  cell.latestChapterTitle = '';
  eq(cell.lastChapterText(), '无最新章节', '无最新章节文案');
  eq(cell.coverInitial(), '书', '封面占位字');
  cell.author = '';
  eq(cell.subtitle().indexOf('未知作者'), 0, '缺作者时显示未知作者');
  eq(cell.mergeKey(), mergeKeyOf(cell.name, ''), 'mergeKey 与 author 一致');
}

/* ═══════════════════════ 测试 12：UI 刷新节流（THREAD_BLOCK_6S 回归） ═══════════════════════ */
console.log('\n[12] UI 刷新节流：逐源快照不变 / 数组提交按批');
{
  const N = 30;
  const { sources, plan } = manySources(N);
  for (const url of Object.keys(plan)) {
    plan[url].delayMs = 2;
  }
  const { fetcher } = fakeFetcher(plan);
  const vm = new SearchViewModel(fakeSourceRepo(sources), null);
  vm.setFetcher(fetcher);

  // hook 住「把数组交给 @Observed」的动作，统计它被触发了几次
  const realFlush = vm.flushUiArrays.bind(vm);
  let flushCalls = 0;
  vm.flushUiArrays = () => {
    flushCalls = flushCalls + 1;
    realFlush();
  };

  const rec = recordingListener();
  vm.setListener(rec.listener);
  const summary = await vm.search('节流');

  eq(summary.state, SearchState.FINISHED, '全源结束');
  eq(summary.totalBooks, N, '结果完整');
  eq(vm.results.length, N, '结果数组完整');
  eq(rec.log.settled.length, N, 'onSourceSettled 仍每源一次');
  eq(rec.log.snapshots.length, N, 'onResultsChanged 仍每源一次（逐步返回语义不变）');
  eq(rec.log.snapshots[N - 1].count, N, '最后一次快照含全部结果');
  ok(flushCalls >= 1, '至少提交一次（收尾强制 flush）');
  ok(flushCalls <= Math.ceil(N / SearchViewModel.UI_FLUSH_EVERY) + 2,
    `数组提交被节流：${N} 源只提交 ${flushCalls} 次（阈值 ${SearchViewModel.UI_FLUSH_EVERY}）`);
  eq(vm.finishedSources, N, '完成计数准确');
}

/* ═══════════════════════ 测试 13：取消时密集结算不触发 O(n²) 全表重算 ═══════════════════════ */
console.log('\n[13] 取消时几千源密集结算：计数对账 + 提交按批');
{
  const N = 800;
  const { sources, plan } = manySources(N);
  for (const url of Object.keys(plan)) {
    plan[url].delayMs = 8;
  }
  const { fetcher } = fakeFetcher(plan);
  const vm = new SearchViewModel(fakeSourceRepo(sources), null);
  vm.setFetcher(fetcher);

  const realFlush = vm.flushUiArrays.bind(vm);
  let flushCalls = 0;
  vm.flushUiArrays = () => {
    flushCalls = flushCalls + 1;
    realFlush();
  };

  const task = vm.search('密集取消');
  // 让起跑后再取消：所有在飞源会在几毫秒内密集结算为 SKIPPED
  await new Promise((resolve) => setTimeout(resolve, 30));
  vm.cancel();
  const summary = await task;

  eq(summary.state, SearchState.CANCELLED, '取消态汇总');
  eq(vm.finishedSources, N, '全部源都被结算（含跳过的）');
  eq(vm.runningSources, 0, '收尾无在飞');
  eq(vm.successCount + skippedCount(vm), N, '成功 + 跳过 = 全部源');
  ok(flushCalls <= Math.ceil(N / SearchViewModel.UI_FLUSH_EVERY) + 4,
    `密集结算提交仍按批：${N} 源只提交 ${flushCalls} 次`);
  ok(flushCalls >= 1, '至少一次提交');
}

function skippedCount(vm) {
  let n = 0;
  for (const row of vm.sources) {
    if (row.status === SearchSourceStatus.SKIPPED) {
      n = n + 1;
    }
  }
  return n;
}

console.log('\n[14] 结果相关度排序：越贴近关键字越靠前');
{
  // 分数分档本身
  ok(searchRelevanceScore('斗破苍穹', '', '斗破苍穹') === 1000, '完全相等 = 1000');
  ok(searchRelevanceScore('斗破苍穹外传', '', '斗破苍穹') > searchRelevanceScore('新斗破苍穹', '', '斗破苍穹'),
    '前缀匹配高于中段包含');
  ok(searchRelevanceScore('斗破苍穹', '', '斗破') > searchRelevanceScore('斗破苍穹外传', '', '斗破'),
    '同样的前缀匹配，书名越短越靠前');
  ok(searchRelevanceScore('斗破苍穹', '天蚕土豆', '天蚕土豆') > 0, '作者命中也有分');
  ok(searchRelevanceScore('武动乾坤', '天蚕土豆', '斗破') === 0, '完全无关 = 0');
  ok(searchRelevanceScore('斗破苍穹（精校版）', '', '斗破苍穹') >= 700,
    '书名号/括号/空格不挡前缀匹配');
  ok(searchRelevanceScore('斗破苍穹', '', '斗苍') > 0, '有序子序列也能命中（斗苍）');

  // 列表排序：results 的原始顺序故意是乱的
  const mk = (name, author, count) => {
    const c = new SearchResultCell();
    c.name = name;
    c.author = author === undefined ? '' : author;
    c.originCount = count === undefined ? 1 : count;
    c.bookType = 8;
    return c;
  };
  const vm2 = new SearchViewModel(fakeSourceRepo([]), null);
  vm2.results = [
    mk('武动乾坤', '天蚕土豆'),
    mk('新斗破苍穹', '某人'),
    mk('斗破苍穹外传', '某人'),
    mk('斗破苍穹', '天蚕土豆'),
  ];
  vm2.keyword = '斗破苍穹';
  const names = vm2.filteredResults().map((c) => c.name);
  eq(names[0], '斗破苍穹', '完全匹配排第一');
  eq(names[1], '斗破苍穹外传', '前缀匹配排第二');
  eq(names[2], '新斗破苍穹', '包含匹配排第三');
  eq(names[3], '武动乾坤', '无关的排最后');
  eq(vm2.results[0].name, '武动乾坤', '不重排 results 本身（cellIndex 依赖下标）');

  // 同分时来源多的优先（可用性更高），不能用原始书名长度二次排序
  const vm3 = new SearchViewModel(fakeSourceRepo([]), null);
  vm3.results = [mk('斗破天地', '某人', 1), mk('斗破苍穹', '天蚕土豆', 3)];
  vm3.keyword = '斗破';
  eq(vm3.filteredResults()[0].name, '斗破苍穹', '同分同长度时来源多的排前面');

  // 类型筛选 / 精确搜索仍然生效
  vm2.typeFilter = 8;
  eq(vm2.filteredResults().length, 4, '类型筛选（全部文本）不误杀');
  vm2.precisionSearch = true;
  const precise = vm2.filteredResults().map((c) => c.name);
  eq(precise.length, 1, '精确搜索只留完全同名');
  eq(precise[0], '斗破苍穹', '精确搜索命中目标书');
}

/* ═══════════ bookList 前导 `-`（倒序） / `+`（正序） ═══════════ */
console.log('\n[前缀] bookList 前导 - / + 控制符');
{
  const html = searchHtml([
    { name: '书甲', href: '/book/1' },
    { name: '书乙', href: '/book/2' },
    { name: '书丙', href: '/book/3' },
  ]);
  HTTP.reset();
  HTTP.handler = () => ({ ok: true, body: html, callTime: 10 });
  for (const [prefix, first] of [['', '书甲'], ['-', '书丙'], ['+', '书甲']]) {
    const rule = ruleSearchOf();
    rule.bookList = prefix + '.book-list .book';
    const vm = new SearchViewModel(
      fakeSourceRepo([makeSource('http://prefix.test', '前缀源', { rule })]), null);
    await vm.search('书');
    eq(vm.results.length, 3, 'bookList 前缀 "' + prefix + '" 解析出 3 条');
    eq(vm.results[0].name, first, 'bookList 前缀 "' + prefix + '" 首条顺序');
  }
}

}

main().then(() => {
  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}, (err) => {
  console.log('\n测试脚本自身异常: ' + (err && err.stack ? err.stack : err));
  process.exit(2);
});
