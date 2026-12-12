/**
 * P2-1/P2-2 刷新覆盖面 + 预取验证（审计）。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const refresher = read('entry/src/main/ets/net/ChapterUrlRefresher.ets');
const vm = read('entry/src/main/ets/viewmodel/ReadBookViewModel.ets');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== P2-1 looksTimeSensitive 覆盖面 ==');
ok('扩充短参数名 k/s/_tk', refresher.includes("'_tk'") && refresher.includes("'k'") && refresher.includes("'s'"));
ok('路径段特征 /auth/', refresher.includes("'/auth/'"));
ok('剥离 {} 选项段', refresher.includes("const brace: number = clean.indexOf('{')"));
ok('403/401 强制触发', vm.includes('resp.code === 403 || resp.code === 401'));

console.log('\n== P2-2 预取签名刷新 ==');
ok('预取判时效/403', /fetchRawForPrefetch[\s\S]{0,1200}looksTimeSensitive\(url\) \|\| resp\.code === 403/.test(vm));
ok('预取调 refreshChapterUrl', /fetchRawForPrefetch[\s\S]{0,1600}refreshChapterUrl\(source, base/.test(vm));
ok('预取换链重试', /fetchRawForPrefetch[\s\S]{0,2000}HttpClient\.get\(result\.url\)/.test(vm));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
