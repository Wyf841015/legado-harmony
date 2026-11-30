#!/usr/bin/env node
const __ROOT = require("path").join(__dirname, "..");
/**
 * 本地全量书源解析测试。
 *
 * 目的：不依赖真机，直接在 Node 里把 books.json 的每个启用源跑一遍
 * 搜索 → 详情 → 目录 → 正文，输出可归因的报告。
 *
 * 真机那套（SourceSelfCheck）有个致命限制：跑几十个源就要几分钟，
 * 上百个源时 App 会被系统回收、hilog 环形缓冲把日志冲掉。本地跑没有这些约束，
 * 而且失败原因可以直接落到 JSON 里慢慢分类。
 *
 * 网络层是打桩的：项目里的 net/HttpClient.ets 依赖鸿蒙 @kit.NetworkKit，
 * 在 Node 里换成 fetch 实现（含 gbk/big5 解码 —— 书源大量用 GBK 页面）。
 *
 * 用法：
 *   node tools/local_parse_all.js                    # 全部启用源
 *   node tools/local_parse_all.js --limit 100        # 前 100 个
 *   node tools/local_parse_all.js --concurrency 20   # 并发（默认 12）
 *   node tools/local_parse_all.js --keyword 斗破      # 搜索词
 *   node tools/local_parse_all.js --source 长佩       # 只跑名字含该串的源
 */
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ROOT = path.resolve(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const DEFAULT_BOOKS = '/home/admin/.hermes/cache/documents/native-inputs/' +
  '0f2a1564bcd9a55ae5f9ac0e409a2bb0becd3e1bbedc5128fba71f1df8377571/doc_18097089ac78_books.json';

// ───────────────────────── CLI ─────────────────────────
function argOf(name, dflt) {
  const i = process.argv.indexOf('--' + name);
  return i >= 0 && process.argv[i + 1] !== undefined ? process.argv[i + 1] : dflt;
}
const LIMIT = parseInt(argOf('limit', '0'), 10);
const CONCURRENCY = parseInt(argOf('concurrency', '12'), 10);
const KEYWORD = argOf('keyword', '斗破');
const ONLY = argOf('source', '');
const BOOKS = argOf('books', DEFAULT_BOOKS);
const OUT = argOf('out', '/vol2/1000/DevEco/selftest/local_parse_report.json');
const SOURCE_TIMEOUT_MS = parseInt(argOf('timeout', '45000'), 10);

// ───────────────────── 模块加载（ArkTS → CJS） ─────────────────────
function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      esModuleInterop: true
    }
  }).outputText;
}

const cache = new Map();
function stub(file, exports) {
  cache.set(file, { exports });
  return exports;
}

function load(file) {
  const key = path.resolve(file);
  if (cache.has(key)) return cache.get(key).exports;
  const mod = { exports: {} };
  cache.set(key, mod);
  const fn = new Function('exports', 'module', 'require', transpile(key));
  const req = (spec) => {
    if (spec.startsWith('@kit.') || spec.startsWith('@ohos.')) return {};
    const target = path.resolve(path.dirname(key), spec).replace(/\.ets$/, '') + '.ets';
    if (!fs.existsSync(target)) return {};
    return load(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

// ───────────────────────── 打桩：Codec ─────────────────────────
const crypto = require('crypto');
/** GBK/BIG5 编码（Node 无内置编码器，够用即可） */
function encodeText(text, cs) {
  const name = String(cs || 'utf-8').toLowerCase();
  if (name === 'utf-8' || name === 'utf8') return Buffer.from(text, 'utf8');
  // Node 无 GBK 编码器；书源里 encodeBytes 多用于参数编码，退回 utf-8 只会影响极少数源
  return Buffer.from(text, 'utf8');
}
function decodeBuf(buf, cs) {
  const name = String(cs || '').toLowerCase();
  for (const c of [name, 'utf-8', 'gbk', 'big5']) {
    if (!c) continue;
    try { return new TextDecoder(c, { fatal: false }).decode(buf); } catch (e) { /* next */ }
  }
  return buf.toString('utf8');
}
function detectCharsetOf(buf) {
  const head = buf.slice(0, 4096).toString('latin1');
  const m = /charset=["']?([\w-]+)/i.exec(head);
  if (m) return m[1].toLowerCase();
  try { new TextDecoder('utf-8', { fatal: true }).decode(buf); return 'utf-8'; } catch (e) { return 'gbk'; }
}


stub(path.join(ETS, 'utils/Codec.ets'), {
  Codec: {
    // 哈希
    md5: (t) => crypto.createHash('md5').update(t, 'utf8').digest('hex'),
    md5_16: (t) => crypto.createHash('md5').update(t, 'utf8').digest('hex').substring(8, 24),
    md5Upper: (t) => crypto.createHash('md5').update(t, 'utf8').digest('hex').toUpperCase(),
    md5Bytes: (b) => crypto.createHash('md5').update(Buffer.from(b)).digest('hex'),
    sha1: (t) => crypto.createHash('sha1').update(t, 'utf8').digest('hex'),
    sha256: (t) => crypto.createHash('sha256').update(t, 'utf8').digest('hex'),
    digestBytes: (algo, b) => crypto.createHash(String(algo).replace('-', '').toLowerCase())
      .update(Buffer.from(b)).digest('hex'),
    // base64
    base64Encode: (t) => Buffer.from(t, 'utf8').toString('base64'),
    base64Decode: (t) => Buffer.from(t, 'base64').toString('utf8'),
    base64EncodeBytes: (b) => Buffer.from(b).toString('base64'),
    base64DecodeBytes: (t) => new Uint8Array(Buffer.from(t, 'base64')),
    base64UrlEncode: (t) => Buffer.from(t, 'utf8').toString('base64')
      .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, ''),
    base64UrlDecode: (t) => Buffer.from(String(t).replace(/-/g, '+').replace(/_/g, '/'), 'base64').toString('utf8'),
    // 十六进制
    toHex: (b) => Buffer.from(b).toString('hex'),
    toHexUpper: (b) => Buffer.from(b).toString('hex').toUpperCase(),
    bytesToHex: (b) => Buffer.from(b).toString('hex'),
    fromHex: (t) => new Uint8Array(Buffer.from(t, 'hex')),
    isHex: (t) => /^[0-9a-fA-F]*$/.test(String(t)) && String(t).length % 2 === 0,
    // 文本编解码
    encodeBytes: (t, cs) => new Uint8Array(encodeText(String(t), cs)),
    decodeBytes: (b, cs) => decodeBuf(Buffer.from(b), cs),
    utf8Bytes: (t) => new Uint8Array(Buffer.from(t, 'utf8')),
    utf8String: (b) => Buffer.from(b).toString('utf8'),
    // URI
    encodeUri: (t) => encodeURI(String(t)),
    decodeUri: (t) => { try { return decodeURI(String(t)); } catch (e) { return String(t); } },
    encodeUriComponent: (t) => encodeURIComponent(String(t)),
    decodeUriComponent: (t) => { try { return decodeURIComponent(String(t)); } catch (e) { return String(t); } },
    percentEncode: (t) => encodeURIComponent(String(t)),
    percentDecode: (t) => { try { return decodeURIComponent(String(t)); } catch (e) { return String(t); } },
    percentEncodeBytes: (b) => Array.from(Buffer.from(b)).map((x) => '%' + x.toString(16).padStart(2, '0').toUpperCase()).join(''),
    escape: (t) => escape(String(t)),
    // 字符集识别
    normalizeCharsetName: (n) => String(n || '').toLowerCase().replace(/[^a-z0-9]/g, ''),
    detectBom: () => '',
    detectCharset: (b) => detectCharsetOf(Buffer.from(b)),
    detectCharsetName: (b) => detectCharsetOf(Buffer.from(b)),
    isValidUtf8: (b) => { try { new TextDecoder('utf-8', { fatal: true }).decode(Buffer.from(b)); return true; } catch (e) { return false; } },
    hasMultiByteUtf8: (b) => Buffer.from(b).some((x) => x > 0x7f),
    gbkPairRatio: () => 0,
    big5PairRatio: () => 0,
    looksLikeGbk: () => false,
    // 其他
    getSuffix: (u) => { const m = /\.([a-zA-Z0-9]{1,6})(?:[?#]|$)/.exec(String(u)); return m ? m[1].toLowerCase() : ''; },
    isUnexpectedSuffix: () => false,
    replaceReservedChar: (t) => String(t)
  }
});

// ───────────────────── 打桩：HttpClient（fetch 实现） ─────────────────────
const RequestMethod = { GET: 'GET', POST: 'POST', PUT: 'PUT', DELETE: 'DELETE', HEAD: 'HEAD', PATCH: 'PATCH' };
const DEFAULT_CONNECT_TIMEOUT = 15000;
const DEFAULT_READ_TIMEOUT = 60000;
const DEFAULT_MAX_REDIRECTS = 10;
const DEFAULT_RETRY = 1;
const DEFAULT_USER_AGENT = 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

class HttpRequest {
  constructor(url) {
    this.url = url || '';
    this.method = RequestMethod.GET;
    this.headers = new Map();
    this.body = '';
    this.charset = '';
    this.connectTimeout = DEFAULT_CONNECT_TIMEOUT;
    this.readTimeout = DEFAULT_READ_TIMEOUT;
    this.maxRedirects = DEFAULT_MAX_REDIRECTS;
    this.retry = DEFAULT_RETRY;
    this.useCookie = true;
    this.limiterKey = '';
    this.usingCache = false;
    this.allowPrivateNetwork = true;
  }
  header(n, v) { this.headers.set(n, v); return this; }
  headerAll(m) { if (m && m.forEach) m.forEach((v, k) => this.headers.set(k, v)); return this; }
  setMethod(m) { this.method = m; return this; }
  setBody(b) { this.body = b; return this; }
  setForm(f) {
    const parts = [];
    f.forEach((v, k) => parts.push(`${encodeURIComponent(k)}=${encodeURIComponent(v)}`));
    this.body = parts.join('&');
    if (![...this.headers.keys()].some((k) => k.toLowerCase() === 'content-type')) {
      this.headers.set('content-type', 'application/x-www-form-urlencoded');
    }
    return this;
  }
  setJson(j) { this.body = j; this.headers.set('content-type', 'application/json; charset=UTF-8'); return this; }
  setCharset(c) { this.charset = c; return this; }
  setTimeout(c, r) { this.connectTimeout = c; this.readTimeout = r; return this; }
  setMaxRedirects(n) { this.maxRedirects = n; return this; }
  setRetry(n) { this.retry = n; return this; }
  setUseCookie(b) { this.useCookie = b; return this; }
  setLimiterKey(k) { this.limiterKey = k; return this; }
  setUsingCache(b) { this.usingCache = b; return this; }
  setAllowPrivateNetwork(b) { this.allowPrivateNetwork = b; return this; }
}

/** 用检测到的字符集解码 */
function decodeBody(buf, forcedCharset, contentType) {
  const tryDecode = (cs) => {
    try {
      return { ok: true, text: new TextDecoder(cs, { fatal: false }).decode(buf) };
    } catch (e) {
      return { ok: false, text: '' };
    }
  };
  if (forcedCharset) {
    const r = tryDecode(forcedCharset);
    if (r.ok) return { text: r.text, charset: forcedCharset };
  }
  // 1) Content-Type 里声明的
  const ctMatch = /charset=["']?([\w-]+)/i.exec(contentType || '');
  if (ctMatch) {
    const r = tryDecode(ctMatch[1].toLowerCase());
    if (r.ok) return { text: r.text, charset: ctMatch[1] };
  }
  // 2) HTML meta
  const head = buf.slice(0, 4096).toString('latin1');
  const metaMatch = /charset=["']?([\w-]+)/i.exec(head);
  if (metaMatch) {
    const cs = metaMatch[1].toLowerCase();
    if (cs !== 'utf-8' && cs !== 'utf8') {
      const r = tryDecode(cs);
      if (r.ok) return { text: r.text, charset: cs };
    }
  }
  // 3) 依次试 utf-8 → gbk → big5
  for (const cs of ['utf-8', 'gbk', 'big5']) {
    try {
      const text = new TextDecoder(cs, { fatal: cs === 'utf-8' }).decode(buf);
      return { text, charset: cs };
    } catch (e) { /* 换下一个 */ }
  }
  return { text: buf.toString('utf8'), charset: 'utf-8' };
}

const HttpClient = {
  setConcurrency() {},
  limiterStats() { return { global: 0, perDomain: 0 }; },
  resolveUrl(base, rel) {
    if (!rel) return '';
    try { return new URL(rel, base).toString(); } catch (e) { return rel; }
  },
  async get(url, headers, charset) {
    const req = new HttpRequest(url);
    if (headers) req.headerAll(headers);
    if (charset) req.setCharset(charset);
    return HttpClient.request(req);
  },
  async post(url, body, headers) {
    const req = new HttpRequest(url);
    req.setMethod(RequestMethod.POST);
    req.setBody(body || '');
    if (headers) req.headerAll(headers);
    return HttpClient.request(req);
  },
  async put(url, body, headers) {
    const req = new HttpRequest(url);
    req.setMethod(RequestMethod.PUT);
    req.setBody(body || '');
    if (headers) req.headerAll(headers);
    return HttpClient.request(req);
  },
  async delete(url, headers) {
    const req = new HttpRequest(url);
    req.setMethod(RequestMethod.DELETE);
    if (headers) req.headerAll(headers);
    return HttpClient.request(req);
  },
  async getText(url, headers, charset) {
    const r = await HttpClient.get(url, headers, charset);
    return r.body;
  },
  async request(req) {
    const t0 = Date.now();
    const headers = {};
    let hasUA = false;
    req.headers.forEach((v, k) => {
      const lower = k.toLowerCase();
      if (lower === 'user-agent') hasUA = true;
      // fetch 会自动处理这几个，手动设置会报错
      if (['host', 'content-length', 'connection', 'accept-encoding'].includes(lower)) return;
      headers[k] = v;
    });
    if (!hasUA) headers['User-Agent'] = DEFAULT_USER_AGENT;
    const timeoutMs = Math.max(req.connectTimeout || 0, req.readTimeout || 0) || 20000;
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), timeoutMs);
    try {
      const resp = await fetch(req.url, {
        method: req.method,
        headers,
        body: ['GET', 'HEAD'].includes(req.method) ? undefined : (req.body || undefined),
        redirect: req.maxRedirects === 0 ? 'manual' : 'follow',
        signal: ctrl.signal
      });
      const buf = Buffer.from(await resp.arrayBuffer());
      const contentType = resp.headers.get('content-type') || '';
      const dec = decodeBody(buf, req.charset, contentType);
      const hmap = new Map();
      resp.headers.forEach((v, k) => hmap.set(k.toLowerCase(), v));
      return {
        ok: resp.status >= 200 && resp.status < 300,
        code: resp.status,
        body: dec.text,
        headers: hmap,
        finalUrl: resp.url || req.url,
        error: '',
        cookies: resp.headers.get('set-cookie') || '',
        charset: dec.charset,
        callTime: Date.now() - t0
      };
    } catch (e) {
      const msg = e.name === 'AbortError' ? `超时(${timeoutMs}ms)` : (e.cause ? String(e.cause.message || e.cause) : e.message);
      return {
        ok: false, code: 0, body: '', headers: new Map(), finalUrl: req.url,
        error: msg, cookies: '', charset: '', callTime: Date.now() - t0
      };
    } finally {
      clearTimeout(timer);
    }
  }
};

stub(path.join(ETS, 'net/HttpClient.ets'), {
  HttpClient, HttpRequest, RequestMethod,
  DEFAULT_CONNECT_TIMEOUT, DEFAULT_READ_TIMEOUT, DEFAULT_MAX_REDIRECTS,
  DEFAULT_RETRY, DEFAULT_USER_AGENT
});
stub(path.join(ETS, 'net/WebViewFetcher.ets'), {
  WebViewFetcher: {
    // AnalyzeUrl 里是 WebViewFetcher.instance().fetch(...)，桩要提供 instance()
    instance: () => ({
      hasRenderer: () => false,
      fetch: async () => ({ ok: false, html: '', error: 'Node 环境无 WebView 渲染器' })
    }),
    hasRenderer: () => false,
    fetch: async () => ({ ok: false, html: '', error: 'Node 环境无 WebView 渲染器' })
  }
});

// ───────────────────── 加载被测模块 ─────────────────────
const { RssParser, RssParseInput } = load(path.join(ETS, 'rss/RssParser.ets'));

let pass = 0;
let fail = 0;
function eq(actual, expected, label) {
  const a = JSON.stringify(actual);
  const b = JSON.stringify(expected);
  if (a === b) { pass += 1; } else {
    fail += 1;
    console.log(`✗ ${label}: 期望 ${b}，实际 ${a}`);
  }
}

// ① 基础拆分
eq(RssParser.splitSourceRules('h1@text||h2@text'), ['h1@text', 'h2@text'], '两条规则');
eq(RssParser.splitSourceRules('  a@text  ||  b@text '), ['a@text', 'b@text'], '带空白');
eq(RssParser.splitSourceRules('a@text'), ['a@text'], '单条');
eq(RssParser.splitSourceRules(''), [], '空规则');

// ② JS 块里的 || 不能拆（上游 JS_PATTERN 先定位再分段，拆错会把 JS 逻辑或当分隔符）
eq(RssParser.splitSourceRules('<js>return a || b</js>||h2@text'),
  ['<js>return a || b</js>', 'h2@text'], '<js> 块内 || 保留');
eq(RssParser.splitSourceRules('a@text||<js>x||y</js>'),
  ['a@text', '<js>x||y</js>'], '<js> 块在后');
eq(RssParser.splitSourceRules('@js:let x=a||b||h2@text'),
  ['@js:let x=a||b||h2@text'], '@js: 段内 || 保留');

// ③ 端到端：第一条规则取不到 → 第二条兜底
function mkSource(titleRule) {
  return {
    sourceName: '测试', sourceUrl: 'https://example.com', sourceIcon: '', sourceGroup: '',
    sortUrl: '分类::https://example.com/list',
    ruleArticles: '#list li', ruleTitle: titleRule, ruleLink: 'a@href',
    rulePubDate: '', ruleDescription: '', ruleImage: '', ruleContent: '', ruleNextPage: '',
    header: '', singleUrl: false, loadWithBaseUrl: true, enabled: true,
    enableJs: false, customOrder: 0, articleStyle: 0, concurrent: 0,
    variable: '', loginUrl: ''
  };
}
const body = '<ul id="list"><li><h2>兜底标题</h2><a href="/a1">link</a></li></ul>';
const input = new RssParseInput('分类', 'https://example.com/list', body);
const result = RssParser.parse(mkSource('h1@text||h2@text'), input);
eq(result.size(), 1, 'fallback 后条目数');
eq(result.items.length === 1 ? result.items[0].title : '', '兜底标题', 'fallback 标题');
eq(result.items.length === 1 ? result.items[0].link : '', 'https://example.com/a1', '链接绝对化');

// ④ 两条都取不到 → 空串，但条目仍保留（因为 link 有值）
const r2 = RssParser.parse(mkSource('h1@text||h4@text'),
  new RssParseInput('分类', 'https://example.com/list', body));
eq(r2.size(), 1, '标题全空但链接有效仍保留');
eq(r2.items[0].title, '', '标题为空串');

console.log(`规则 fallback：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
