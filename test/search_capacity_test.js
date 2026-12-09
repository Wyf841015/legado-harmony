/**
 * 搜索并发自适应：按设备能力算线程数
 *
 * 运行：node test/search_capacity_test.js
 *
 * ## 背景
 *
 * 全量书源搜索一次要打几千个站点。固定 6 并发对小内存设备偏重、对大屏设备偏轻；
 * HarmonyOS 又不给应用 CPU 核数（/proc/cpuinfo 在沙箱外，真机实测 Permission denied），
 * 系统真正开放的信号是 `deviceInfo.performanceClass`（HIGH/MEDIUM/LOW）与设备类型。
 *
 * 这里钉住：
 *   1. 三档性能等级 → 12 / 8 / 4；
 *   2. 设备类型修正：2in1/PC +4、平板 +2、手表封顶 3、车机/电视封顶 6；
 *   3. 结果永远夹在 [3, 24]，探不到能力时给 6（历史默认值）；
 *   4. 探测函数在测试环境（没有 deviceInfo）里不能抛。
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

const cap = loadEts(path.join(ETS, 'service/SearchCapacity.ets'));

let pass = 0;
let fail = 0;
const ok = (name, cond, detail) => {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`); }
};
const eq = (name, actual, expected) => ok(name, actual === expected, `实际 ${actual}`);

console.log('== 1. 性能等级 → 并发（按机型）==');
{
  eq('HIGH + 手机', cap.concurrencyForTier('high', 'phone'), 12);
  eq('MEDIUM + 手机', cap.concurrencyForTier('medium', 'phone'), 8);
  eq('LOW + 手机', cap.concurrencyForTier('low', 'phone'), 4);
  eq('探测不到 + 手机 = 默认 6', cap.concurrencyForTier('unknown', 'phone'), 6);
}

console.log('\n== 2. 设备类型修正 ==');
{
  eq('HIGH + 2in1 = 16', cap.concurrencyForTier('high', '2in1'), 16);
  ok('HIGH + 平板比手机高', cap.concurrencyForTier('high', 'tablet') > cap.concurrencyForTier('high', 'phone'));
  eq('HIGH + 手表封顶 3', cap.concurrencyForTier('high', 'wearable'), 3);
  eq('HIGH + 电视封顶 6', cap.concurrencyForTier('high', 'tv'), 6);
  eq('HIGH + 车机封顶 6', cap.concurrencyForTier('high', 'car'), 6);
}

console.log('\n== 3. 永远落在 [3, 24] ==');
{
  const tiers = ['high', 'medium', 'low', 'unknown', ''];
  const devices = ['phone', 'tablet', '2in1', 'pc', 'tv', 'car', 'wearable', 'unknown', ''];
  let allInRange = true;
  let minSeen = 999;
  let maxSeen = -1;
  for (const t of tiers) {
    for (const d of devices) {
      const n = cap.concurrencyForTier(t, d);
      if (n < cap.SEARCH_CONCURRENCY_MIN || n > cap.SEARCH_CONCURRENCY_MAX) allInRange = false;
      minSeen = Math.min(minSeen, n);
      maxSeen = Math.max(maxSeen, n);
    }
  }
  ok(`全部组合都在 [${cap.SEARCH_CONCURRENCY_MIN}, ${cap.SEARCH_CONCURRENCY_MAX}]（实测 ${minSeen}~${maxSeen}）`, allInRange);
}

console.log('\n== 4. 真机探测函数在无 deviceInfo 环境不抛 ==');
{
  let threw = false;
  let result = null;
  try {
    result = cap.deviceSearchCapacity();
  } catch (e) {
    threw = true;
  }
  ok('不抛异常', !threw);
  ok('返回对象有并发数', result !== null && typeof result.concurrency === 'number');
  ok('并发在合法区间',
    result !== null && result.concurrency >= cap.SEARCH_CONCURRENCY_MIN && result.concurrency <= cap.SEARCH_CONCURRENCY_MAX);
  ok('带可读的判定说明', result !== null && result.reason.length > 0, result === null ? '' : result.reason);
}

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
