/**
 * AI 层测试公共设施：.ets → CommonJS 加载器 + 断言框架 + 真机依赖 stub
 *
 * 被这三份测试共用：
 *   test/ai_provider_test.js      —— AiProvider（协议 / 脱敏 / 解析 / 端到端）
 *   test/chat_session_test.js     —— ChatSession（消息 / 滑窗 / 持久化）
 *   test/ai_task_runner_test.js   —— AiTaskRunner（模板 / 变量 / 执行）
 *
 * 设计原则（见 docs/UI-layer-verification-limits.md）：
 *   · 纯逻辑一律用**真实源码**转译执行，不 stub；
 *   · 只有真机专属（@ohos.net.http）才 stub —— 而 AiProvider 的 HTTP 已经抽成
 *     AiHttpTransport 接口，所以多数用例连 stub 都不需要，直接注入假传输。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 真机依赖 stub（按绝对路径注册，与加载器同源） ═══════════ */

/**
 * net/HttpClient 的替身：记录每次请求（URL / body / header / timeout / retry），
 * 并由 test 通过 `stub.next` 决定下一次响应。这样 HttpClientTransport 这段
 * 真代码也能被测到，而不只是被绕过去。
 */
function makeHttpClientStub() {
  const calls = [];

  class HttpRequest {
    constructor(url) {
      this.url = url;
      this.method = 'GET';
      this.headers = new Map();
      this.body = '';
      this.retry = 0;
      this.useCookie = true;
      this.connectTimeout = 0;
      this.readTimeout = 0;
      this.maxRedirects = 10;
      this.charset = '';
      this.limiterKey = '';
    }
    header(name, value) { this.headers.set(name, value); return this; }
    headerAll(map) { map.forEach((v, k) => this.headers.set(k, v)); return this; }
    setMethod(m) { this.method = m; return this; }
    setBody(b) { this.body = b; return this; }
    setJson(j) {
      this.body = j;
      this.headers.set('content-type', 'application/json; charset=UTF-8');
      if (this.method === 'GET') { this.method = 'POST'; }
      return this;
    }
    setForm() { return this; }
    setCharset(c) { this.charset = c; return this; }
    setTimeout(c, r) { this.connectTimeout = c; this.readTimeout = r; return this; }
    setRetry(n) { this.retry = n; return this; }
    setMaxRedirects(n) { this.maxRedirects = n; return this; }
  }

  const RequestMethod = {
    GET: 'GET', POST: 'POST', PUT: 'PUT', DELETE: 'DELETE', HEAD: 'HEAD', PATCH: 'PATCH',
  };

  const HttpClient = {
    calls,
    /** 下一次 request() 的返回；null → 200 空对象 */
    next: null,
    async request(req) {
      calls.push(req);
      const base = HttpClient.next || { ok: true, code: 200, body: '{}', error: '', callTime: 7 };
      return {
        ok: base.ok,
        code: base.code,
        body: base.body,
        headers: new Map(),
        finalUrl: req.url,
        error: base.error || '',
        cookies: '',
        charset: 'utf-8',
        callTime: base.callTime === undefined ? 7 : base.callTime,
      };
    },
    async post(url, body, headers) { return HttpClient.request(new HttpRequest(url)); },
    async get(url) { return HttpClient.request(new HttpRequest(url)); },
  };

  return { HttpClient, HttpRequest, RequestMethod, StrResponse: {} };
}

const HTTP_STUB = makeHttpClientStub();

/** 绝对路径 → 模块替身 */
const STUBS = {};
STUBS[path.join(ETS, 'net/HttpClient.ets')] = HTTP_STUB;

/* ═══════════ 加载器 ═══════════ */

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

/* ═══════════ 断言框架 ═══════════ */

const counter = { pass: 0, fail: 0 };

function ok(cond, label, extra) {
  if (cond) {
    counter.pass++;
  } else {
    counter.fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' +
      (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}

function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

function le(actual, bound, label) {
  ok(actual <= bound, label, `期望 ≤ ${bound}，实际 ${actual}`);
}

function throws(fn, label, matcher) {
  try {
    fn();
  } catch (e) {
    if (matcher === undefined) {
      ok(true, label);
      return e;
    }
    const message = e && e.message !== undefined ? String(e.message) : '';
    ok(matcher.test(message), label, message);
    return e;
  }
  ok(false, label, '期望抛错但没有');
  return null;
}

async function throwsAsync(promiseFactory, label, matcher) {
  try {
    await promiseFactory();
  } catch (e) {
    if (matcher === undefined) {
      ok(true, label);
      return e;
    }
    const message = e && e.message !== undefined ? String(e.message) : '';
    ok(matcher.test(message), label, message);
    return e;
  }
  ok(false, label, '期望抛错但没有');
  return null;
}

/** 收尾：打印汇总并按失败数退出 */
function finish() {
  console.log(`\n═════ ${counter.pass} 通过 / ${counter.fail} 失败 ═════`);
  process.exit(counter.fail === 0 ? 0 : 1);
}

function guard(err) {
  console.log('\n测试脚本自身异常: ' + (err && err.stack ? err.stack : err));
  process.exit(2);
}

module.exports = {
  ETS, STUBS, HTTP_STUB, loadEts,
  ok, eq, le, throws, throwsAsync, finish, guard,
  counter,
};
