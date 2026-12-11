/**
 * 跨设备续读单测：CrossDeviceProgress 的纯逻辑部分。
 *
 * KV 读写本身依赖真机（分布式组网 + 权限），这里只测两件可以静态判定的事：
 *   1. keyOf 稳定且能区分书名/作者 —— 撞键会把另一本书的进度套到当前书上
 *   2. shouldAdopt 的 1 秒容差 —— 两端几乎同时写时不互相拽回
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
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    if (!fs.existsSync(p)) return {};
    return loadEts(p);
  });
  return mod.exports;
}
const C = loadEts(path.join(ETS, 'utils/CrossDeviceProgress.ets'));

let pass = 0, fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`); }
}

console.log('\n== 1. keyOf 稳定且可区分 ==');
{
  const k1 = C.CrossDeviceProgress.keyOf('三体', '刘慈欣');
  const k2 = C.CrossDeviceProgress.keyOf('三体', '刘慈欣');
  ok('同书同作者 → 同一 key', k1 === k2, `${k1} / ${k2}`);
  ok('key 带前缀', k1.startsWith('p:'));
  ok('换作者 → 不同 key', k1 !== C.CrossDeviceProgress.keyOf('三体', '别人'));
  ok('换书名 → 不同 key', k1 !== C.CrossDeviceProgress.keyOf('球体', '刘慈欣'));
  ok('空作者可区分', k1 !== C.CrossDeviceProgress.keyOf('三体', ''));
  ok('特殊字符不抛错', C.CrossDeviceProgress.keyOf('书/名#1', '作\u0000者').length > 2);
  ok('分隔符防碰撞', C.CrossDeviceProgress.keyOf('AB', 'C') !== C.CrossDeviceProgress.keyOf('A', 'BC'));
}

console.log('\n== 2. shouldAdopt 的 1 秒容差 ==');
{
  const f = C.CrossDeviceProgress.shouldAdopt;
  ok('远端更新 2 秒 → 采用', f(1000, 3000));
  ok('远端更新 1 秒整 → 不采用（容差边界）', !f(1000, 2000));
  ok('远端只新 500ms → 不采用', !f(1000, 1500));
  ok('远端更旧 → 不采用', !f(3000, 1000));
  ok('时间相同 → 不采用', !f(1000, 1000));
  ok('本地为 0、远端有值 → 采用', f(0, 1));
}

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
