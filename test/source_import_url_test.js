/**
 * 书源「网络导入」的容错与报错（URL 分支）
 *
 * 运行：node test/source_import_url_test.js
 *
 * ## 背景
 *
 * 用户报：`https://shuyuan-api.yiove.com/import/book-source/<uuid>` 这类书源分享地址，
 * 上游 legado 能导入，本项目不行。
 *
 * 实测那条 URL 直出 JSON（45KB 数组，1 个书源），本项目的解析器跑它 **1 源 0 失败**，
 * 所以问题不在解析，而在取回：
 *   · 老实现用 `HttpClient.getText`，`!resp.ok` 时直接返回 ''，HTTP 码/超时原因全丢，
 *     最后只能报「网络书源内容为空」——用户看不出是 403、404 还是超时；
 *   · 分享站还会把 JSON 包在 HTML/JS 变量里，直出 JSON 之外要有剥壳能力。
 *
 * 这里钉住三件事：
 *   1. 直出 JSON → 正常解析；
 *   2. HTML 包裹的 JSON → 抠出来照样解析；
 *   3. 取不回 / 响应里没有 JSON → 报错要带上具体原因（HTTP 码、响应开头），
 *      不能只说「内容为空」。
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
    if (!spec.startsWith('.')) {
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

const io = loadEts(path.join(ETS, 'backup/BookSourceIO.ets'));

let pass = 0;
let fail = 0;
const ok = (name, cond, detail) => {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`); }
};

const SOURCE_JSON = JSON.stringify([{
  bookSourceUrl: 'https://www.mg1050.cc/book',
  bookSourceName: '测试书源',
  bookSourceGroup: '测试',
  searchUrl: 'https://www.mg1050.cc/search?q={{key}}',
  ruleSearch: { bookList: '.list li', name: '.title@text', bookUrl: 'a@href' },
}]);

const firstFailure = (r) => (r.failures.length > 0 ? r.failures[0].message : '');

(async () => {
  console.log('== 1. 直出 JSON（实测 yiove 分享站就是这种）==');
  {
    const r = await io.importBookSourcesFromInput('https://share.example/a.json', async () => SOURCE_JSON);
    ok('解析出 1 个书源', r.sources.length === 1, `实际 ${r.sources.length}`);
    ok('无失败', r.failures.length === 0, firstFailure(r));
    ok('书源名对得上', r.sources[0].bookSourceName === '测试书源');
  }

  console.log('\n== 2. JSON 包在 HTML 里（<pre> / JS 变量）==');
  {
    const wrapped = '<!doctype html><html><body><pre>' + SOURCE_JSON + '</pre></body></html>';
    const r = await io.importBookSourcesFromInput('https://share.example/b.html', async () => wrapped);
    ok('照样解析出 1 个书源', r.sources.length === 1, `实际 ${r.sources.length}`);
    ok('无失败', r.failures.length === 0, firstFailure(r));

    const inVar = 'window.__DATA__ = ' + SOURCE_JSON + ';\nconsole.log(1);';
    const r2 = await io.importBookSourcesFromInput('https://share.example/c.js', async () => inVar);
    ok('JS 变量里的 JSON 也能抠出来', r2.sources.length === 1, `实际 ${r2.sources.length}`);
  }

  console.log('\n== 3. 取不回时的报错要能定位（本次修复点）==');
  {
    const r = await io.importBookSourcesFromInput('https://share.example/404', async () => {
      throw new Error('HTTP 404');
    });
    ok('书源数为 0', r.sources.length === 0);
    ok('报错带上 HTTP 码', /HTTP 404/.test(firstFailure(r)), firstFailure(r));
    ok('不是笼统的「内容为空」', !/内容为空/.test(firstFailure(r)), firstFailure(r));

    const r2 = await io.importBookSourcesFromInput('https://share.example/timeout', async () => {
      throw new Error('连接超时');
    });
    ok('超时原因可见', /连接超时/.test(firstFailure(r2)), firstFailure(r2));
  }

  console.log('\n== 4. 返回 0 字节 / 纯 HTML 无 JSON ==');
  {
    const r = await io.importBookSourcesFromInput('https://share.example/empty', async () => '');
    ok('0 字节说清楚是 0 字节', /0 字节/.test(firstFailure(r)), firstFailure(r));

    const html = '<html><body><h1>403 Forbidden</h1></body></html>';
    const r2 = await io.importBookSourcesFromInput('https://share.example/403', async () => html);
    ok('无 JSON 时带上响应开头', /403 Forbidden/.test(firstFailure(r2)), firstFailure(r2));
    ok('提示「找不到 JSON」', /找不到 JSON/.test(firstFailure(r2)), firstFailure(r2));
  }

  console.log('\n== 5. 原来的分支没被破坏 ==');
  {
    const r1 = await io.importBookSourcesFromInput(SOURCE_JSON);
    ok('裸 JSON 文本仍可直接解析', r1.sources.length === 1);
    const r2 = await io.importBookSourcesFromInput('   ');
    ok('空白输入仍报「导入内容为空」', /导入内容为空/.test(firstFailure(r2)), firstFailure(r2));
  }

  console.log('\n' + '═'.repeat(56));
  console.log(`断言：${pass} 通过 / ${fail} 失败`);
  if (fail === 0) console.log('✓ 全部通过');
  process.exit(fail === 0 ? 0 : 1);
})().catch((e) => {
  console.error('未捕获异常：', e);
  process.exit(1);
});
