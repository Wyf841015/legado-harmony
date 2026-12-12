/**
 * P1-1 回归：缓存保护名单必须跨 VM 实例存活。
 *
 * 用同一个 Store 实例重建 VM，模拟进程重启后从持久化层重新读取 ——
 * 这样即使真机 Preferences 在 Node 里跑不了，也能证明「读回路径」是通的。
 * 另加静态断言锁住装配点确实换成了 PrefsCacheSettingsStore。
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
const VM = loadEts(path.join(ETS, 'viewmodel/CacheManageViewModel.ets'));

let pass = 0, fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`); }
}

console.log('\n== 1. 持久化实现存在且用同步 API ==');
const vmSrc = fs.readFileSync(path.join(ETS, 'viewmodel/CacheManageViewModel.ets'), 'utf8');
ok('PrefsCacheSettingsStore 实现 CacheSettingsStore',
  typeof VM.PrefsCacheSettingsStore === 'function');
ok('用 getPreferencesSync', vmSrc.includes('getPreferencesSync('));
ok('用 getSync / putSync / flushSync',
  vmSrc.includes('.getSync(') && vmSrc.includes('.putSync(') && vmSrc.includes('.flushSync('));
ok('写入后 flushSync（顺序）',
  vmSrc.indexOf('.putSync(key, value)') < vmSrc.indexOf('.flushSync()'));

console.log('\n== 2. 页面装配换成持久化版 ==');
const pageSrc = fs.readFileSync(path.join(ETS, 'pages/CacheManagePage.ets'), 'utf8');
ok('页面 new PrefsCacheSettingsStore', pageSrc.includes('new PrefsCacheSettingsStore('));
ok('不再装配 MemoryCacheSettingsStore', !pageSrc.includes('new MemoryCacheSettingsStore('));
ok('传入 Context', pageSrc.includes('new PrefsCacheSettingsStore(getContext(this)'));

console.log('\n== 3. 跨 VM 实例读回（模拟重启）==');
{
  const store = new VM.MemoryCacheSettingsStore();
  const stub = {
    overview: async () => ({}), listBooks: async () => [],
    clearBook: async () => ({}), clearAll: async () => ({}), autoTrim: async () => ({})
  };
  store.writeString(VM.CACHE_KEY_PROTECTED, JSON.stringify(['url-a', 'url-b']));
  store.writeString(VM.CACHE_KEY_AGE_DAYS, '90');
  store.writeString(VM.CACHE_KEY_QUOTA_MB, '512');

  const vm2 = new VM.CacheManageViewModel(stub, store);
  ok('重建后保护名单还在',
    JSON.stringify(vm2.protectedUrls) === JSON.stringify(['url-a', 'url-b']),
    JSON.stringify(vm2.protectedUrls));
  ok('重建后 ageDays=90', vm2.ageDays === 90, vm2.ageDays);
  ok('重建后 quotaMb=512', vm2.quotaMb === 512, vm2.quotaMb);

  // 反向：新实例改值后，Store 里确实落盘了（下一个实例还能读到）
  vm2.toggleProtect('url-c');
  ok('toggleProtect 写回 Store',
    JSON.parse(store.readString(VM.CACHE_KEY_PROTECTED, '[]')).includes('url-c'));
}

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
