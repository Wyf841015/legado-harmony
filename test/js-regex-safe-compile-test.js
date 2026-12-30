/**
 * P1-2 / P1-5 回归：用户可控正则必须全部走 safeCompile。
 *
 * 静态断言锁住 4 个修复点，行为断言验证高危正则被拒 +
 * makeRegex 的降级正则确实永不匹配。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const ts = require(path.join(ROOT, '.compiler/node_modules/ohos-typescript'));

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
}
const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    if (!fs.existsSync(p)) return {};
    return loadEts(p);
  });
  return mod.exports;
}

const read = (p) => fs.readFileSync(path.join(ETS, p), 'utf8');
const builtins = read('rule/js/interp/JsBuiltins.ets');
const interp = read('rule/js/interp/JsInterp.ets');
const cast = read('core/CastMarkup.ets');

let pass = 0, fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`); }
}

console.log('\n== 1. 修复点接线 ==');
ok('JsBuiltins 引入 safeCompile', builtins.includes("import { safeCompile } from '../../SafeRegex'"));
ok('正则方法分派走 safeCompile', builtins.includes('const compiled: RegExp | null = safeCompile(source, flags)'));
ok('makeRegex 走 safeCompile', builtins.includes('const compiled: RegExp | null = safeCompile(source, f)'));
ok('makeRegex 高危降级为永不匹配', builtins.includes('compiled !== null ? compiled : /(?!)/'));
ok('webViewGetSource 走 safeCompile', interp.includes('const re: RegExp | null = safeCompile(sourceRegex)'));
ok('CastMarkup 走 safeCompile', cast.includes('const re: RegExp | null = safeCompile(pattern)'));
ok('CastMarkup import 了守卫', cast.includes("import { safeCompile } from '../rule/SafeRegex'"));

console.log('\n== 2. 用户可控位置不再裸 new RegExp ==');
ok('JsBuiltins 正则方法处无裸构造', !builtins.includes('re = new RegExp(source, flags)'));
ok('makeRegex 无裸构造', !builtins.includes('return new RegExp(source, f)'));
ok('CastMarkup 无裸构造', !cast.includes('const re: RegExp = new RegExp(pattern)'));

console.log('\n== 3. 行为验证 ==');
{
  const S = loadEts(path.join(ETS, 'rule/SafeRegex.ets'));
  ok('高危 (a+)+$ 被拒', S.safeCompile('(a+)+$') === null);
  ok('正常正则仍可用', S.safeCompile('a+', 'g') !== null);
  const never = /(?!)/;
  ok('降级正则永不匹配', !never.test('a'.repeat(30) + '!') && !never.test(''));
  // legado Java 内联标志：真源净化链 300+ 处，JS 原生 RegExp 不认
  ok('(?i) 忽略大小写', S.safeCompile('(?i)abc').test('ABC'));
  ok('(?s) 点号匹配换行', S.safeCompile('(?s)a.b').test('a\nb'));
  ok('(?mi) 多行忽略大小写', S.safeCompile('(?mi)^x$').test('hello\nX'));
  ok('后行断言不被误翻', S.safeCompile('(?<=\\$)\\d+').test('$12'));
  ok('非捕获组不被误翻', S.safeCompile('(?:a|b)+').test('ab'));
}

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
