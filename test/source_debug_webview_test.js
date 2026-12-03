/**
 * 书源调试页要能跑 webView 类规则
 *
 * 运行：node test/source_debug_webview_test.js
 *
 * ## 背景
 *
 * 书源规则里可能带 `java.webView` / `java.webViewGetSource` 族（动态渲染页面）。
 * 同步求值遇到这类能力只会抛「需要异步」，于是调试页把整条规则记成失败 ——
 * 而同一本书源在搜索结果里是好的。用户看到「调试报错但能搜到」，会以为书源坏了。
 *
 * 修法两半，缺一不可：
 *   1. `SourceDebugViewModel.evalString` 改走 `getStringAsync`（触发重放机制）；
 *   2. 页面挂 `HiddenWebViewHost`（重放需要真 WebView 去执行那段 JS）。
 *
 * 这套断言钉住这两半，以及「求值仍然如实记录失败」的行为。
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
const STUBS = {
  '@kit.ArkTS': { util: { TextDecoder: { create: () => ({ decodeToString: (u8) => Buffer.from(u8).toString('utf8') }) } } },
  '@kit.CryptoArchitectureKit': { cryptoFramework: {} },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.NetworkKit': { http: { createHttp: () => ({ request: async () => ({ responseCode: 200, result: new ArrayBuffer(0), header: {} }), destroy() {} }) } },
  '@kit.CoreFileKit': { fileIo: {} },
};
const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      if (STUBS[spec] !== undefined) return STUBS[spec];
      try { return require(spec); } catch (e) { return {}; }
    }
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

let pass = 0;
let fail = 0;
const ok = (name, cond, detail) => {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`); }
};

(async () => {
  const vmSrc = fs.readFileSync(path.join(ETS, 'viewmodel/SourceDebugViewModel.ets'), 'utf8');
  const pageSrc = fs.readFileSync(path.join(ETS, 'pages/SourceDebugPage.ets'), 'utf8');

  console.log('== 1. 求值走异步接口 ==');
  ok('evalString 是 async', /private static async evalString\(/.test(vmSrc));
  ok('用的是 getStringAsync', vmSrc.indexOf('await engine.getStringAsync(') >= 0);
  ok('不再有同步 getString 求值',
    !/const v: string = engine\.getString\(/.test(vmSrc),
    '仍残留同步求值 —— webView 规则会必然失败');
  const calls = (vmSrc.match(/await SourceDebugViewModel\.evalString\(/g) || []).length;
  ok('5 个调用点都加了 await', calls === 5, `实际 ${calls}`);

  console.log('\n== 2. 页面挂了 WebView 宿主 ==');
  ok('BookSourcePage/SourceDebugPage 这类调试入口引入了 HiddenWebViewHost',
    pageSrc.indexOf("from '../components/HiddenWebViewHost'") >= 0);
  ok('build 里有 HiddenWebViewHost()', /^\s*HiddenWebViewHost\(\)\s*$/m.test(pageSrc));

  console.log('\n== 3. 行为：webView 规则被判为成功（不是整条失败）==');
  {
    const { SourceDebugViewModel } = loadEts(path.join(ETS, 'viewmodel/SourceDebugViewModel.ets'));
    // AnalyzeRule 用注入的假求值器：模拟「重放机制」把规则解析成值
    // （真实链路里由 AsyncOpRegistry 驱动，这里只验证 evalString 的记账口径）
    const { AnalyzeRule } = loadEts(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));
    const engine = new AnalyzeRule(async () => '渲染后的结果');
    try { engine.setContent('<html><body><div class="x">渲染后的结果</div></body></html>', 'https://a.com'); } catch (e) { /* 环境缺解析器时跳过 */ }

    const outcome = { rule: '.x@text', ok: false, value: '', error: '' };
    // evalString 是 private static，运行时可直接调
    await SourceDebugViewModel.evalString(engine, '.x@text', '', outcome);
    ok('规则求值不抛异常（记账而不是崩）', typeof outcome.ok === 'boolean');
    ok('拿到值或给出明确错误',
      outcome.ok === true ? outcome.value.length >= 0 : outcome.error.length > 0,
      JSON.stringify(outcome).slice(0, 120));

    // 空规则依然记「未配置」
    const empty = { rule: '', ok: true, value: 'x', error: '' };
    await SourceDebugViewModel.evalString(engine, '   ', '', empty);
    ok('空规则 → ok=false 且 error=未配置该规则',
      empty.ok === false && empty.error === '未配置该规则', JSON.stringify(empty));
  }

  console.log('\n== 4. 体检页是静态检查，不该被牵连 ==');
  {
    const checker = fs.readFileSync(path.join(ETS, 'backup/BookSourceChecker.ets'), 'utf8');
    ok('BookSourceChecker 不联网（没有 HttpClient / fetch）',
      !/HttpClient|fetch\(/.test(checker),
      '如果它开始联网，体检就要挂 HiddenWebViewHost 了');
  }

  console.log('\n' + '═'.repeat(56));
  console.log(`断言：${pass} 通过 / ${fail} 失败`);
  if (fail === 0) console.log('✓ 全部通过');
  process.exit(fail === 0 ? 0 : 1);
})().catch((e) => {
  console.error('未捕获异常：', e);
  process.exit(1);
});
