/**
 * WebView 链路单测：webJs / webViewDelayTime / 无宿主降级。
 *
 * 重点验证两件事：
 *   ① webJs 真的被透传到渲染请求里（不是解析完就丢）
 *   ② 没有渲染宿主时**明确报错**而不是假装成功返回空 HTML
 *      —— 假装成功会让书源拿到空文档、解析出 0 条结果，比报错难查得多
 *
 * 渲染本身需要真实 ArkWeb，单测里注入一个假的 renderer 来驱动。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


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
  const fn = new Function('exports', 'module', 'require', transpile(file));
  const req = (spec) => {
    if (spec.startsWith('@kit.')) return {};
    const target = path.resolve(path.dirname(file), spec).replace(/\.ets$/, '') + '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

const { WebViewFetcher, WebViewRenderRequest } = loadEts(path.join(ETS, 'net/WebViewFetcher.ets'));

let pass = 0;
let fail = 0;
const failures = [];

function check(name, fn, expected) {
  let actual;
  try {
    actual = fn();
  } catch (e) {
    actual = `[抛错] ${e.message}`;
  }
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (ok) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    failures.push(`${name}  期望 ${JSON.stringify(expected)} 实际 ${JSON.stringify(actual)}`);
    console.log(`  ✗ ${name}  期望 ${JSON.stringify(expected)} 实际 ${JSON.stringify(actual)}`);
  }
}

async function checkAsync(name, fn, expected) {
  let actual;
  try {
    actual = await fn();
  } catch (e) {
    actual = `[抛错] ${e.message}`;
  }
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (ok) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    failures.push(`${name}  期望 ${JSON.stringify(expected)} 实际 ${JSON.stringify(actual)}`);
    console.log(`  ✗ ${name}  期望 ${JSON.stringify(expected)} 实际 ${JSON.stringify(actual)}`);
  }
}

(async () => {
  const fetcher = WebViewFetcher.instance();

  console.log('═══ 没有渲染宿主时（必须明确失败）═══');
  await checkAsync('fetch 返回 ok=false', async () => {
    const r = await fetcher.fetch('https://x.com/a', new Map());
    return r.ok;
  }, false);
  await checkAsync('错误信息说明宿主未就绪', async () => {
    const r = await fetcher.fetch('https://x.com/a', new Map());
    return r.error.indexOf('宿主未就绪') >= 0;
  }, true);
  await checkAsync('不返回假 HTML', async () => {
    const r = await fetcher.fetch('https://x.com/a', new Map());
    return r.html;
  }, '');

  console.log('\n═══ 有宿主时：js / delayMs 透传 ═══');
  {
    let captured = null;
    fetcher.registerRenderer((req) => {
      captured = req;
      // 模拟宿主：立刻完成渲染
      fetcher.resolveRender(req.requestId, '<html>rendered</html>', 'https://x.com/a', '');
    });
    await checkAsync('拿到渲染后的 HTML', async () => {
      const r = await fetcher.fetch('https://x.com/a', new Map(), 'document.body.innerHTML', 3000);
      return r.html;
    }, '<html>rendered</html>');
    check('webJs 透传到渲染请求', () => captured !== null ? captured.js : '', 'document.body.innerHTML');
    check('delayMs 透传', () => captured !== null ? captured.delayMs : -1, 3000);
    check('requestId 合法', () => captured !== null && captured.requestId > 0, true);
  }

  console.log('\n═══ 不传 js 时默认空（宿主会退回取整页 DOM）═══');
  {
    let captured2 = null;
    fetcher.registerRenderer((req) => {
      captured2 = req;
      fetcher.resolveRender(req.requestId, '<html/>', '', '');
    });
    await fetcher.fetch('https://x.com/b', new Map());
    check('js 为空串', () => captured2 !== null ? captured2.js : 'x', '');
    check('delayMs 为 0', () => captured2 !== null ? captured2.delayMs : -1, 0);
  }

  console.log('\n═══ setPendingRequest 不能丢掉 js（宿主重设 URL 时）═══');
  {
    let reqRef = null;
    fetcher.registerRenderer((req) => {
      reqRef = req;
      // 模拟宿主的做法：注册后又调 setPendingRequest 重设 URL
      fetcher.setPendingRequest(req.requestId, req.url);
    });
    await fetcher.fetch('https://x.com/c', new Map(), 'myJs()', 500);
    const after = fetcher.currentPendingRequest();
    check('重设后 js 仍在', () => after !== null ? after.js : '', 'myJs()');
    check('重设后 delayMs 仍在', () => after !== null ? after.delayMs : -1, 500);
  }

  console.log('\n═══ 渲染器抛错时不挂起 ═══');
  {
    fetcher.registerRenderer(() => {
      throw new Error('渲染器炸了');
    });
    await checkAsync('返回 ok=false', async () => {
      const r = await fetcher.fetch('https://x.com/d', new Map());
      return r.ok;
    }, false);
    await checkAsync('错误信息带上原因', async () => {
      const r = await fetcher.fetch('https://x.com/d', new Map());
      return r.error.indexOf('渲染器炸了') >= 0;
    }, true);
  }

  console.log('\n═══ 超时兜底（注入短超时）═══');
  {
    fetcher.setTimeoutMs(120);
    fetcher.registerRenderer(() => { /* 故意什么都不做，等超时 */ });
    await checkAsync('超时后 ok=false', async () => {
      const r = await fetcher.fetch('https://x.com/e', new Map());
      return r.ok;
    }, false);
    await checkAsync('错误信息含「超时」', async () => {
      const r = await fetcher.fetch('https://x.com/f', new Map());
      return r.error.indexOf('超时') >= 0;
    }, true);
    fetcher.setTimeoutMs(15000);
  }

  console.log('\n═══ 注销渲染器后回到降级 ═══');
  {
    fetcher.registerRenderer(null);
    check('hasRenderer 为 false', () => fetcher.hasRenderer(), false);
    await checkAsync('再次 fetch 明确失败', async () => {
      const r = await fetcher.fetch('https://x.com/g', new Map());
      return r.ok;
    }, false);
  }

  console.log('\n════════════════════════════');
  console.log(`合计：${pass} 通过 / ${fail} 失败`);
  if (failures.length) {
    console.log('\n未通过：');
    for (const f of failures) console.log('  · ' + f);
  }
  process.exit(fail === 0 ? 0 : 1);
})();
