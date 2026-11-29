#!/usr/bin/env node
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
const ts = require('/vol3/1000/hermes/legado-harmony/.compiler/node_modules/ohos-typescript');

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
const { AnalyzeUrl } = load(path.join(ETS, 'rule/engine/AnalyzeUrl.ets'));
const { AnalyzeRule } = load(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));
const { SyncJsEvaluator } = load(path.join(ETS, 'rule/js/JsEvaluatorAdapter.ets'));
const { SourceVariableStore } = load(path.join(ETS, 'rule/engine/SourceVariableStore.ets'));

const evaluator = new SyncJsEvaluator(false);

// ───────────────────── 单源四段解析 ─────────────────────
function parseHeaders(raw) {
  const out = new Map();
  if (!raw || !raw.trim()) return out;
  try {
    const obj = JSON.parse(raw);
    Object.keys(obj).forEach((k) => out.set(k, String(obj[k])));
  } catch (e) { /* 忽略非法 header */ }
  return out;
}

function cut(s, n) {
  const t = (s === null || s === undefined) ? '' : String(s).replace(/[\r\n\t]+/g, ' ').trim();
  return t.length > n ? t.substring(0, n) + '…' : t;
}

function makeParams(source, baseUrl) {
  return {
    key: KEYWORD,
    page: 1,
    baseUrl: baseUrl,
    headerMap: parseHeaders(source.header),
    jsEvaluator: evaluator,
    sourceJson: JSON.stringify(source)
  };
}

/** 建一个绑定好书源上下文的 AnalyzeRule */
function makeRule(source) {
  const r = new AnalyzeRule(evaluator);
  r.setRuleName(source.bookSourceName || '');
  try { r.setSourceVarKey(source.bookSourceUrl || ''); } catch (e) { /* ignore */ }
  // 上游 evalJS 里 source/book/chapter 是对象；book/chapter 在搜索阶段没有上下文，
  // 给空对象即可（比 undefined 好：属性访问不会整段抛错）
  try { r.setJsObjects(JSON.stringify(source), '{}', '{}'); } catch (e) { /* ignore */ }
  return r;
}

async function runOne(source) {
  const t0 = Date.now();
  const row = {
    name: source.bookSourceName || '',
    url: source.bookSourceUrl || '',
    weight: source.weight || 0,
    searchCount: 0, hasInfo: false, chapterCount: 0, contentLength: 0,
    failedAt: '', failReason: '', elapsedMs: 0,
    sampleBody: '', searchUrl: cut(source.searchUrl, 120)
  };

  const bail = (stage, reason) => {
    row.failedAt = stage;
    row.failReason = cut(reason, 200);
    row.elapsedMs = Date.now() - t0;
    return row;
  };

  // ── ① 搜索 ──
  let rule = null;
  let firstBookUrl = '';
  try {
    const au = new AnalyzeUrl(source.searchUrl, makeParams(source, source.bookSourceUrl));
    au.parse();
    const resp = await au.send();
    if (!resp.ok) {
      row.sampleBody = cut(resp.body, 120);
      return bail('search', `HTTP ${resp.code} ${resp.error}`);
    }
    rule = makeRule(source);
    rule.setContent(resp.body, source.bookSourceUrl);
    if (resp.finalUrl) rule.setRedirectUrl(resp.finalUrl);
    const listRule = (source.ruleSearch && source.ruleSearch.bookList || '').trim();
    if (!listRule) return bail('search', '没有 bookList 规则');
    const items = rule.getElements(listRule);
    row.searchCount = items ? items.length : 0;
    if (row.searchCount === 0) {
      row.sampleBody = cut(resp.body, 120);
      return bail('search', `bookList 命中 0 条 (body=${resp.body.length}B)`);
    }
    const rawUrl = rule.getString(source.ruleSearch.bookUrl || '', items[0]);
    firstBookUrl = rawUrl && rawUrl.trim() ? rule.getAbsoluteUrl(rawUrl.trim()) : '';
    if (!firstBookUrl) return bail('detail', '搜索结果的 bookUrl 为空');
  } catch (e) {
    return bail('search', e.message);
  }

  // ── ② 详情 ──
  let tocUrl = '';
  try {
    const au = new AnalyzeUrl(firstBookUrl, makeParams(source, firstBookUrl));
    au.parse();
    const resp = await au.send();
    if (!resp.ok) return bail('detail', `HTTP ${resp.code} ${resp.error}`);
    const r = makeRule(source);
    r.setContent(resp.body, resp.finalUrl || firstBookUrl);
    const nameRule = (source.ruleBookInfo && source.ruleBookInfo.name || '').trim();
    const bookName = nameRule ? r.getString(nameRule) : '';
    row.hasInfo = !!bookName && bookName.trim().length > 0;
    const tocRule = (source.ruleBookInfo && source.ruleBookInfo.tocUrl || '').trim();
    if (tocRule) {
      const rawToc = r.getStringAsUrl(tocRule);
      tocUrl = rawToc && rawToc.trim() ? rawToc.trim() : (resp.finalUrl || firstBookUrl);
    } else {
      tocUrl = resp.finalUrl || firstBookUrl;
    }
    if (!row.hasInfo) {
      row.sampleBody = cut(resp.body, 120);
      // 书名取不到不阻断后续，继续看目录 —— 目录能出说明只是 name 规则不匹配
    }
  } catch (e) {
    return bail('detail', e.message);
  }

  // ── ③ 目录 ──
  let firstChapterUrl = '';
  try {
    const au = new AnalyzeUrl(tocUrl, makeParams(source, tocUrl));
    au.parse();
    const resp = await au.send();
    if (!resp.ok) return bail('toc', `HTTP ${resp.code} ${resp.error}`);
    const r = makeRule(source);
    r.setContent(resp.body, resp.finalUrl || tocUrl);
    const listRule = (source.ruleToc && source.ruleToc.chapterList || '').trim();
    if (!listRule) return bail('toc', '没有 chapterList 规则');
    const chapters = r.getElements(listRule);
    row.chapterCount = chapters ? chapters.length : 0;
    if (row.chapterCount === 0) {
      row.sampleBody = cut(resp.body, 120);
      return bail('toc', `chapterList 命中 0 章 (body=${resp.body.length}B)`);
    }
    const rawCh = r.getString(source.ruleToc.chapterUrl || '', chapters[0]);
    firstChapterUrl = rawCh && rawCh.trim() ? r.getAbsoluteUrl(rawCh.trim()) : '';
    if (!firstChapterUrl) return bail('content', '章节地址为空');
  } catch (e) {
    return bail('toc', e.message);
  }

  // ── ④ 正文 ──
  try {
    const au = new AnalyzeUrl(firstChapterUrl, makeParams(source, firstChapterUrl));
    au.parse();
    const resp = await au.send();
    if (!resp.ok) return bail('content', `HTTP ${resp.code} ${resp.error}`);
    const r = makeRule(source);
    r.setContent(resp.body, resp.finalUrl || firstChapterUrl);
    const contentRule = (source.ruleContent && source.ruleContent.content || '').trim();
    if (!contentRule) return bail('content', '没有 content 规则');
    const text = r.getString(contentRule);
    row.contentLength = text ? text.trim().length : 0;
    if (row.contentLength === 0) {
      row.sampleBody = cut(resp.body, 120);
      return bail('content', `content 规则取到空 (body=${resp.body.length}B)`);
    }
  } catch (e) {
    return bail('content', e.message);
  }
  row.elapsedMs = Date.now() - t0;
  return row;
}

/** 带单源超时的包装 */
function withTimeout(promise, ms, name) {
  let timer = null;
  const timeout = new Promise((resolve) => {
    timer = setTimeout(() => {
      resolve({
        name, url: '', weight: 0, searchCount: 0, hasInfo: false,
        chapterCount: 0, contentLength: 0,
        failedAt: 'timeout', failReason: `单源超时 ${ms}ms`, elapsedMs: ms, sampleBody: '', searchUrl: ''
      });
    }, ms);
  });
  return Promise.race([promise, timeout]).finally(() => clearTimeout(timer));
}

// ───────────────────── 主流程 ─────────────────────
(async () => {
  const all = JSON.parse(fs.readFileSync(BOOKS, 'utf8'));
  let list = all.filter((s) => s.enabled && (s.searchUrl || '').trim());
  if (ONLY) list = list.filter((s) => (s.bookSourceName || '').includes(ONLY));
  // 按权重降序，与 App 内排序一致
  list.sort((a, b) => (b.weight || 0) - (a.weight || 0) ||
    (a.customOrder || 0) - (b.customOrder || 0) ||
    String(a.bookSourceName).localeCompare(String(b.bookSourceName)));
  if (LIMIT > 0) list = list.slice(0, LIMIT);

  console.log(`书源：${all.length} 条，启用且有 searchUrl ${all.filter((s) => s.enabled && (s.searchUrl || '').trim()).length} 个`);
  console.log(`本次测试：${list.length} 个 | 关键词「${KEYWORD}」| 并发 ${CONCURRENCY} | 单源超时 ${SOURCE_TIMEOUT_MS}ms`);
  console.log('');

  const rows = [];
  let done = 0;
  const tStart = Date.now();

  const queue = list.slice();
  async function worker() {
    while (queue.length > 0) {
      const src = queue.shift();
      let row;
      try {
        row = await withTimeout(runOne(src), SOURCE_TIMEOUT_MS, src.bookSourceName || '');
      } catch (e) {
        row = {
          name: src.bookSourceName || '', url: src.bookSourceUrl || '', weight: src.weight || 0,
          searchCount: 0, hasInfo: false, chapterCount: 0, contentLength: 0,
          failedAt: 'exception', failReason: cut(e.message, 200), elapsedMs: 0,
          sampleBody: '', searchUrl: ''
        };
      }
      rows.push(row);
      done += 1;
      if (done % 25 === 0 || done === list.length) {
        const el = Math.round((Date.now() - tStart) / 1000);
        const okS = rows.filter((r) => r.searchCount > 0).length;
        const okF = rows.filter((r) => r.searchCount > 0 && r.hasInfo && r.chapterCount > 0 && r.contentLength > 0).length;
        console.log(`  进度 ${done}/${list.length}  搜索成功 ${okS}  全通 ${okF}  已用 ${el}s`);
      }
      // 每 50 个落一次盘，防中途被杀丢结果
      if (done % 50 === 0) {
        try { fs.writeFileSync(OUT, JSON.stringify(rows, null, 1)); } catch (e) { /* ignore */ }
      }
    }
  }

  await Promise.all(Array.from({ length: Math.min(CONCURRENCY, list.length) }, worker));

  // ── 汇总 ──
  const total = rows.length;
  const pct = (n) => total === 0 ? '0' : (n * 100 / total).toFixed(1);
  const searchOk = rows.filter((r) => r.searchCount > 0).length;
  const detailOk = rows.filter((r) => r.hasInfo).length;
  const tocOk = rows.filter((r) => r.chapterCount > 0).length;
  const contentOk = rows.filter((r) => r.contentLength > 0).length;
  const fullOk = rows.filter((r) => r.searchCount > 0 && r.hasInfo && r.chapterCount > 0 && r.contentLength > 0).length;

  console.log('');
  console.log('══════════════════════════════════════════');
  console.log(`  总计 ${total}`);
  console.log(`  搜索≥1条  ${searchOk}  (${pct(searchOk)}%)`);
  console.log(`  详情OK    ${detailOk}  (${pct(detailOk)}%)`);
  console.log(`  目录≥1章  ${tocOk}  (${pct(tocOk)}%)`);
  console.log(`  正文>0    ${contentOk}  (${pct(contentOk)}%)`);
  console.log(`  全通      ${fullOk}  (${pct(fullOk)}%)`);
  console.log(`  总耗时    ${Math.round((Date.now() - tStart) / 1000)}s`);
  console.log('══════════════════════════════════════════');

  // 失败归因
  const cats = {};
  const bump = (k) => { cats[k] = (cats[k] || 0) + 1; };
  for (const r of rows) {
    if (r.searchCount > 0 && r.hasInfo && r.chapterCount > 0 && r.contentLength > 0) { bump('✅ 全通'); continue; }
    const why = r.failReason || '';
    if (r.failedAt === 'timeout') bump('⏱ 单源超时');
    else if (/HTTP 0 .*(Failed to resolve|resolve the host)/i.test(why)) bump('DNS 解析失败');
    else if (/HTTP 0 .*(Failed to connect|connect to the server)/i.test(why)) bump('连接失败');
    else if (/HTTP 0 .*(timeout|Operation timeout)/i.test(why)) bump('请求超时');
    else if (/HTTP 0/.test(why)) bump('其他网络错误');
    else if (/HTTP 40[13]/.test(why)) bump('403/401 拒绝访问');
    else if (/HTTP 404/.test(why)) bump('404 页面不存在');
    else if (/HTTP 5\d\d/.test(why)) bump('5xx 服务端错误');
    else if (/bookList 命中 0/.test(why)) bump('搜索解析 0 条');
    else if (/chapterList 命中 0/.test(why)) bump('目录解析 0 章');
    else if (/content 规则取到空/.test(why)) bump('正文解析为空');
    else if (/bookUrl 为空|章节地址为空/.test(why)) bump('URL 字段为空');
    else if (/没有 .* 规则/.test(why)) bump('书源缺规则');
    else bump('其他: ' + cut(why, 40));
  }
  console.log('');
  console.log('失败归因：');
  Object.entries(cats).sort((a, b) => b[1] - a[1]).forEach(([k, v]) => {
    console.log(`  ${String(v).padStart(4)}  ${k}`);
  });

  // 成功的源
  const good = rows.filter((r) => r.searchCount > 0 && r.hasInfo && r.chapterCount > 0 && r.contentLength > 0);
  if (good.length > 0) {
    console.log('');
    console.log(`全通源（${good.length} 个）：`);
    good.slice(0, 40).forEach((r) => {
      console.log(`  ${r.name} | search=${r.searchCount} toc=${r.chapterCount} content=${r.contentLength} | ${r.elapsedMs}ms`);
    });
  }

  fs.writeFileSync(OUT, JSON.stringify(rows, null, 1));
  console.log('');
  console.log(`明细已写入 ${OUT}`);
  process.exit(0);
})();
