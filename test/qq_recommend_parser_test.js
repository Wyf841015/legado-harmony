/**
 * QQ 读书推荐解析器单测：用真实首页 HTML 验证 __NUXT__ 解析。
 * 复用 js_interp_test.js 的 JsInterp 加载器（前 78 行）。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const head = fs.readFileSync(path.join(__dirname, 'js_interp_test.js'), 'utf8').split('\n').slice(0, 78).join('\n');
eval(head); // 定义 __ROOT, fs, path, ts, ETS, transpile, cache, loadEts, codecStub, I

const P = loadEts(path.join(ETS, 'core/qqrecommend/QQRecommendParser.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log('  ✓ ' + n); }
  else { fail++; console.log('  ✗ ' + n + (x !== undefined ? ' → ' + x : '')); }
};

const html = fs.readFileSync('/tmp/qq_home.html', 'utf8');

console.log('\n== 1. extractNuxtExpr ==');
const expr = P.extractNuxtExpr(html);
ok('提取到 __NUXT__ 表达式', expr.startsWith('(function(') && expr.length > 10000, expr.length);
ok('无分号结尾', !expr.endsWith(';'));
ok('空 HTML 返回空串', P.extractNuxtExpr('<html></html>') === '');

console.log('\n== 2. buildExtractScript ==');
const script = P.buildExtractScript(expr);
ok('脚本含 IIFE', script.includes('var __D=(function('));
ok('脚本取 topData', script.includes('topData'));
ok('脚本取 rankData', script.includes('rankData'));
ok('脚本输出 JSON', script.endsWith('JSON.stringify(__r);'));

console.log('\n== 3. parseQQRecommend 真实数据 ==');
const t0 = Date.now();
const data = P.parseQQRecommend(html);
const elapsed = Date.now() - t0;
ok('解析成功', data !== null);
if (data) {
  ok('热门 ≥ 10 本', data.hot.length >= 10, data.hot.length);
  ok('榜单 ≥ 5 组', data.rankGroups.length >= 5, data.rankGroups.length);
  ok('资讯 ≥ 2 条', data.news.length >= 2, data.news.length);
  ok('热门含「玄鉴仙族」', data.hot.some(b => b.title === '玄鉴仙族'));
  ok('热门有作者', data.hot.every(b => b.author.length > 0));
  ok('榜单分组名带「男生精选」', data.rankGroups.some(g => g.title.includes('男生精选')));
  ok('解析耗时 < 3000ms', elapsed < 3000, elapsed);
  console.log('  样例热门:', JSON.stringify(data.hot.slice(0, 3).map(b => b.title + '/' + b.author)));
  console.log('  样例榜单:', JSON.stringify(data.rankGroups.slice(0, 3).map(g => g.title + '(' + g.books.length + ')')));
}

console.log('\n== 4. 异常容错 ==');
ok('空 HTML 返回 null', P.parseQQRecommend('<html></html>') === null);
ok('无 __NUXT__ 返回 null', P.parseQQRecommend('<html>window.__NUXT__ not here</html>') === null);
ok('残缺表达式返回 null', P.parseQQRecommend('window.__NUXT__=(function(){return 1})()') === null);

console.log(`\n通过 ${pass} / ${pass + fail}`);
process.exit(fail > 0 ? 1 : 0);
