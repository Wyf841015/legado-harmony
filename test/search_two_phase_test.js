/**
 * 两阶段搜索调度测试：@js 源后置 + 低并发。
 *
 * 运行：node test/search_two_phase_test.js
 *
 * 背景：真机反复 THREAD_BLOCK_6S，根因是同步 @js 解释器 + 同步 HTTP 占主线程。
 * 修法是把 @js 源和普通源分开调度：普通源先跑（用户先看到结果），
 * @js 源最后低并发跑（卡也只是慢，不闪退）。
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets/';
const target = ETS + 'viewmodel/SearchViewModel.ets';

let pass = 0;
let fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name + (extra ? ' -> ' + extra : '')); }
}

// ─── 1. sourceUsesJsSearch 判定函数（源码级 + 真实调用） ───
console.log('== 1. @js 源判定 ==');
const src = fs.readFileSync(target, 'utf8');
const body = ts.transpileModule(src, {
  compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
}).outputText;
// 从转译产物里抠出判定函数直接调（不加载整模块，避开 @kit 依赖）
const m = body.match(/function sourceUsesJsSearch\(source\)\s*\{[\s\S]*?\n\}/);
ok('sourceUsesJsSearch 函数存在', !!m);
if (m) {
  const fn = new Function('source', m[0] + '; return sourceUsesJsSearch(source);');
  const mk = (searchUrl, rule) => ({
    searchUrl: searchUrl || '',
    ruleSearch: Object.assign({
      checkKeyWord: '', bookList: '', name: '', author: '', intro: '', kind: '',
      lastChapter: '', bookUrl: '', coverUrl: '', wordCount: ''
    }, rule || {})
  });
  ok('普通 CSS 源 → 非 @js', fn(mk('/search?q={{key}}', { bookList: '.book-list', name: 'h3@text' })) === false);
  ok('@js: 在 searchUrl → @js', fn(mk('/api?k=@js:encodeURIComponent(key)', {})) === true);
  ok('<js> 在 bookList → @js', fn(mk('/s?q={{key}}', { bookList: '<js>result.book</js>' })) === true);
  ok('@js: 在 name 规则 → @js', fn(mk('/s?q={{key}}', { name: '@js:result.trim()' })) === true);
  ok('{{java.ajax}} → @js', fn(mk('/s?token={{java.ajax("https://x")}}', {})) === true);
  ok('{{java.post}} → @js', fn(mk('/s', { bookUrl: '@js:java.post("https://x","a=b")' })) === true);
  ok('普通 JSONPath 源 → 非 @js', fn(mk('https://api/s?q={{key}}', {
    bookList: '$.data[*]', name: '$.title', bookUrl: '$.url'
  })) === false);
}

// ─── 2. 源码级两阶段调度断言 ───
console.log('\n== 2. 两阶段调度结构 ==');
ok('分出 normalSources / jsSources',
  src.includes('const normalSources: BookSource[] = []') && src.includes('const jsSources: BookSource[] = []'));
ok('阶段 1 用正常并发 this.concurrency',
  /workerCount: number = Math\.min\(this\.concurrency, normalSources\.length\)/.test(src));
ok('阶段 2 并发 = 普通源折半（getJsPhaseConcurrency）',
  src.includes('getJsPhaseConcurrency(): number') &&
  /jsWorkers: number = Math\.min\(this\.getJsPhaseConcurrency\(\), jsSources\.length\)/.test(src));
ok('getJsPhaseConcurrency 折半且至少 1',
  /const half: number = Math\.floor\(this\.concurrency \/ 2\)/.test(src) &&
  /return half < 1 \? 1 : half/.test(src));
ok('阶段 2 在阶段 1 之后（源码顺序）',
  src.indexOf('const normalSources: BookSource[] = []') <
  src.indexOf('jsWorkers: number = Math.min(this.getJsPhaseConcurrency()'));
ok('阶段 1 暂停时不启动阶段 2',
  /jsSources\.length > 0 && !this\.paused/.test(src));
ok('pendingJsSources 供 resume 接续',
  src.includes('pendingJsSources: BookSource[] = []') && src.includes('this.pendingJsSources = jsSources'));
ok('resume 阶段 2 也用折半并发',
  /this\.jsPhaseActive \? this\.getJsPhaseConcurrency\(\) : this\.concurrency/.test(src));
ok('cancel 清空 pendingJsSources',
  /this\.pendingJsSources = \[\];\s*\n\s*this\.cancelRequested = true/.test(src));

// ── 2026-12-09 审查修复：结算代际 + 增量追加过滤 ──
ok('settle 带 runId 并在入口做代际校验',
  /private settle\(row: SearchSourceRow, elapsed: number, runId: number\): void \{[\s\S]{0,400}?if \(runId !== this\.runId\) \{\s*return;/.test(src));
ok('解析 await 之后补代际校验（防旧结果混进新轮）',
  /if \(this\.isStale\(runId\)\) \{\s*return;\s*\}\s*if \(this\.cancelRequested\)/.test(src));
ok('过滤条件抽成 passesFilter 单条判定',
  /passesFilter\(cell: SearchResultCell\): boolean \{/.test(src));
ok('filteredResults 复用 passesFilter', /if \(!this\.passesFilter\(cell\)\)/.test(src));
const pageSrc = require('fs').readFileSync(ETS + 'pages/SearchPage.ets', 'utf8');
ok('增量追加也走过滤（不再无视「仅文本/精确搜索」）',
  /for \(let i = this\.syncedResultCount; i < all\.length; i\+\+\) \{[\s\S]{0,200}?this\.vm\.passesFilter\(all\[i\]\)/.test(pageSrc));
ok('增量追加空批次不发通知', /if \(added\.length > 0\) \{[\s\S]{0,120}?appendCells/.test(pageSrc));

console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
process.exit(fail === 0 ? 0 : 1);
