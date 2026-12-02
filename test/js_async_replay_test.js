/**
 * 异步解释器（重放机制）测试
 *
 * 运行：node test/js_async_replay_test.js
 *
 * ## 这套机制在测什么
 *
 * 规则求值是同步的，`java.webView` 这类必须等异步能力。实现是"重放"：
 *   同步求值跑到 webView → 抛 `JsAsyncPendingError` → 驱动层 await 真正执行
 *   → 结果进 `JsAsyncCache` → 整段规则**从头再来**，这次命中缓存继续往下。
 *
 * 这份测试钉的是机制本身（不需要平台能力，纯逻辑可跑）：
 *   1. 同步入口碰到异步调用 → **明确报错**（不是静默返回空）；
 *   2. 有缓存命中 → 直接用缓存值（重放的第二次就会走到这里）；
 *   3. 未命中 → 抛出携带着操作描述的 pending 信号（驱动层靠它去执行）；
 *   4. 重放模式下 `ajax` 也走缓存 —— 否则"重放 3 次 = 请求 3 次"；
 *   5. `AnalyzeRule.getStringAsync` 真的会驱动重放，并在多轮后拿到结果；
 *   6. 规则里没有异步调用时，`getStringAsync` 与 `getString` 结果一致。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) return {};
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const interp = loadEts(path.join(ETS, 'rule/js/interp/JsInterp.ets'));
const asyncOp = loadEts(path.join(ETS, 'rule/js/interp/JsAsyncOp.ets'));
const host = loadEts(path.join(ETS, 'rule/js/AsyncOpHost.ets'));
const { AnalyzeRule } = loadEts(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));

const { JsAsyncOp, JsAsyncCache, JsAsyncPendingError } = asyncOp;

let pass = 0;
let fail = 0;
const eq = (name, actual, expected) => {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name} → 期望 ${e}，实际 ${a}`);
  }
};
const throwsWith = (name, fn, needle) => {
  try {
    fn();
    fail++;
    console.log(`  ✗ ${name} → 没有抛错`);
  } catch (e) {
    if (`${e.message}`.indexOf(needle) >= 0) {
      pass++;
      console.log(`  ✓ ${name}`);
    } else {
      fail++;
      console.log(`  ✗ ${name} → 抛了但信息不含「${needle}」：${e.message}`);
    }
  }
};

/** 假 HTTP：记录调用次数 */
class FakeHttp {
  constructor() {
    this.calls = [];
  }
  available() {
    return true;
  }
  syncGet(url, headers, timeoutMs) {
    this.calls.push(url);
    return `body-of-${url}`;
  }
  syncGetBytes(url, headers, timeoutMs) {
    this.calls.push(url);
    return new Uint8Array(0);
  }
  syncPost(url, body, headers, timeoutMs) {
    this.calls.push(url);
    return `posted-${url}`;
  }
}

const WEBVIEW_JS = 'document.querySelector("#t").innerText';
const WEBVIEW_URL = 'https://a.com/page';
const opKey = new JsAsyncOp('webView', WEBVIEW_URL, WEBVIEW_JS, '', '', '').key;

/* ═══ 1. 同步入口：明确报错 ═══ */
console.log('\n== 1. 同步入口碰到异步调用 ==');
{
  throwsWith('java.webView 在同步入口明确报错（提示异步入口）',
    () => interp.evalJsSync(`java.webView("", "${WEBVIEW_URL}", '${WEBVIEW_JS}')`, new Map()),
    '异步入口');
  throwsWith('java.startBrowserAwait 同样明确报错',
    () => interp.evalJsSync('java.startBrowserAwait("https://a.com/login", "登录")', new Map()),
    '异步入口');
}

/* ═══ 2. 缓存命中：直接用 ═══ */
console.log('\n== 2. 重放第二轮：缓存命中 ==');
{
  const c = new JsAsyncCache();
  c.put(opKey, '缓存的标题');
  eq('webView 命中缓存返回值',
    interp.evalJsSync(`java.webView("", "${WEBVIEW_URL}", '${WEBVIEW_JS}')`, new Map(),
      null, null, null, c), '缓存的标题');

  // webViewGetSource：先拿页面（缓存），再按 sourceRegex 提取
  const c2 = new JsAsyncCache();
  const srcOp = new JsAsyncOp('webViewSource', WEBVIEW_URL, '', '', '', '<a href="(.*?)"');
  c2.put(srcOp.key, '<a href="https://a.com/real">链接</a>');
  eq('webViewGetSource 命中缓存 + 正则提取',
    interp.evalJsSync(`java.webViewGetSource("", "${WEBVIEW_URL}", "", '<a href="(.*?)"')`,
      new Map(), null, null, null, c2), 'https://a.com/real');

  // webViewGetOverrideUrl：返回跳转后的地址
  const c3 = new JsAsyncCache();
  const ovOp = new JsAsyncOp('webViewOverrideUrl', WEBVIEW_URL, '', '', '', '');
  c3.put(ovOp.key, 'https://a.com/final');
  eq('webViewGetOverrideUrl 命中缓存',
    interp.evalJsSync(`java.webViewGetOverrideUrl("", "${WEBVIEW_URL}", "")`,
      new Map(), null, null, null, c3), 'https://a.com/final');
}

/* ═══ 3. 未命中：抛 pending 且带操作描述 ═══ */
console.log('\n== 3. 未命中抛出 pending 信号 ==');
{
  const c = new JsAsyncCache();
  try {
    interp.evalJsSync(`java.webView("", "${WEBVIEW_URL}", '${WEBVIEW_JS}')`, new Map(),
      null, null, null, c);
    fail++;
    console.log('  ✗ 未命中时没有抛 pending');
  } catch (e) {
    if (e instanceof JsAsyncPendingError) {
      eq('pending.kind', e.op.kind, 'webView');
      eq('pending.url', e.op.url, WEBVIEW_URL);
      eq('pending.js', e.op.js, WEBVIEW_JS);
      pass++;
      console.log('  ✓ 未命中时抛 JsAsyncPendingError 并携带完整操作');
    } else {
      fail++;
      console.log('  ✗ 抛的不是 JsAsyncPendingError：' + e.message);
    }
  }
}

/* ═══ 4. 重放模式下 ajax 去重 ═══ */
console.log('\n== 4. 重放模式下 ajax 只请求一次 ==');
{
  const http = new FakeHttp();
  const c = new JsAsyncCache();
  // 同一 URL 调两次：第一次真发，第二次命中缓存
  const out = interp.evalJsSync('java.ajax("https://a.com/api") + "|" + java.ajax("https://a.com/api")',
    new Map(), null, http, null, c);
  eq('两次 ajax 结果一致', out, 'body-of-https://a.com/api|body-of-https://a.com/api');
  eq('HTTP 只真的请求一次', http.calls.length, 1);

  // 对照：没有重放缓存时不去重（保持原有语义）
  const http2 = new FakeHttp();
  interp.evalJsSync('java.ajax("https://a.com/api") + java.ajax("https://a.com/api")',
    new Map(), null, http2, null, null);
  eq('非重放模式仍按原语义发两次', http2.calls.length, 2);
}

/* ═══ 5. AnalyzeRule 的重放驱动 ═══ */
console.log('\n== 5. getStringAsync 驱动重放 ==');
{
  let resolveCalls = 0;
  let evalCalls = 0;
  // 假解析器：把操作解析成固定文本
  host.AsyncOpRegistry.register({
    async resolve(op) {
      resolveCalls++;
      return 'RESOLVED';
    },
  });

  // 假桥：模拟解释器的契约 —— 有缓存就返回，没缓存抛 pending
  const fakeBridge = {
    replayCache: null,
    setReplayCache(c) {
      this.replayCache = c;
    },
    evalJs(script, bindings, ruleHost, sharedVars) {
      evalCalls++;
      const op = new JsAsyncOp('webView', WEBVIEW_URL, WEBVIEW_JS, '', '', '');
      if (this.replayCache !== null) {
        const hit = this.replayCache.get(op.key);
        if (hit !== undefined) {
          return hit;
        }
      }
      throw new JsAsyncPendingError(op);
    },
  };

  const rule = new AnalyzeRule(fakeBridge);
  rule.setContent('<html><body>x</body></html>', 'https://a.com/book/1');

  (async () => {
    const value = await rule.getStringAsync('@js:java.webView("", "' + WEBVIEW_URL + '", "' + WEBVIEW_JS + '")');
    eq('异步规则最终拿到解析结果', value, 'RESOLVED');
    eq('解析器被调用一次', resolveCalls, 1);
    eq('规则求值被重放（第 1 轮抛 pending，第 2 轮命中缓存）', evalCalls, 2);
    eq('重放结束后缓存已清空（不影响下次求值）', fakeBridge.replayCache, null);

    // 6. 没有异步调用时，getStringAsync 与 getString 一致
    const plain = new AnalyzeRule(null);
    plain.setContent('<div class="n">标题A</div>', 'https://a.com/x');
    const syncVal = plain.getString('@css:.n@text');
    const asyncVal = await plain.getStringAsync('@css:.n@text');
    eq('普通规则：同步与异步结果一致', asyncVal, syncVal);
    eq('普通规则结果正确', syncVal, '标题A');

    console.log('\n' + '═'.repeat(56));
    console.log(`断言：${pass} 通过 / ${fail} 失败`);
    if (fail === 0) {
      console.log('✓ 全部通过');
    }
    process.exit(fail === 0 ? 0 : 1);
  })().catch((e) => {
    console.error('未捕获异常：', e);
    process.exit(1);
  });
}
