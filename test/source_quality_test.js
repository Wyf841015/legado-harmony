/**
 * 书源搜索质量统计/排序测试
 * 运行：node test/source_quality_test.js
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');
const ETS = __ROOT + '/entry/src/main/ets';

const cache = new Map();
function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}
const STUBS = {
  [path.join(ETS, 'utils/PrefsSettingsStore.ets')]: () => ({
    PrefsSettingsStore: class PrefsSettingsStore {
      static isReady() { return false; }
      readString() { return ''; }
      writeString() {}
    },
  }),
};
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      if (spec === '@kit.ArkData' || spec === '@kit.AbilityKit') return {};
      try { return require(spec); } catch (e) { return {}; }
    }
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (STUBS[target]) return STUBS[target]();
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

let pass = 0, fail = 0;
function ok(cond, label, extra) {
  if (cond) { pass++; console.log('  ✓ ' + label); }
  else { fail++; console.log('  ✗ ' + label + (extra === undefined ? '' : ' -> ' + JSON.stringify(extra))); }
}
function eq(a, b, label) { ok(a === b, label, { actual: a, expected: b }); }

const Q = loadEts(path.join(ETS, 'service/SourceQualityStore.ets'));
const store = new Q.SourceQualityStore();

console.log('== 1. 质量分 ==');
eq(store.scoreFor('none'), 50, '无历史默认 50');
store.recordOutcome('u1', Q.QUALITY_OUTCOME_SUCCESS, 100, 1);
ok(store.scoreFor('u1') > 50, '成功后质量分 > 50', store.scoreFor('u1'));
store.recordOutcome('u1', Q.QUALITY_OUTCOME_SUCCESS, 100, 2);
ok(store.scoreFor('u1') > 90, '连续成功高质量分', store.scoreFor('u1'));

const bad = new Q.SourceQualityStore();
bad.recordOutcome('b', Q.QUALITY_OUTCOME_FAILED, 1000, 1);
bad.recordOutcome('b', Q.QUALITY_OUTCOME_FAILED, 1000, 2);
ok(!bad.shouldDefer('b'), '2 次连续失败还不熔断');
bad.recordOutcome('b', Q.QUALITY_OUTCOME_FAILED, 1000, 3);
ok(bad.shouldDefer('b'), '3 次连续失败触发软熔断');
eq(bad.scoreFor('b'), 0, '连续失败质量分为 0');
bad.recordOutcome('b', Q.QUALITY_OUTCOME_SUCCESS, 200, 4);
ok(!bad.shouldDefer('b'), '成功后解除熔断');
ok(bad.scoreFor('b') > 0, '成功后质量分恢复', bad.scoreFor('b'));
const afterSuccess = bad.get('b').consecutiveFailures;
eq(afterSuccess, 0, '连续失败计数清零');

const empties = new Q.SourceQualityStore();
empties.recordOutcome('e', Q.QUALITY_OUTCOME_EMPTY, 100, 1);
ok(empties.scoreFor('e') > 0 && empties.scoreFor('e') < 100, '无结果不当作失败，但低于成功');
ok(!empties.shouldDefer('e'), '无结果不触发熔断');

console.log('== 2. 同权重质量排序 ==');
function mk(url, weight, custom, name) {
  return { bookSourceUrl: url, weight, customOrder: custom, bookSourceName: name || url };
}
const qs = new Q.SourceQualityStore();
qs.recordOutcome('good', Q.QUALITY_OUTCOME_SUCCESS, 100, 1);
qs.recordOutcome('good', Q.QUALITY_OUTCOME_SUCCESS, 100, 2);
qs.recordOutcome('bad', Q.QUALITY_OUTCOME_FAILED, 1000, 1);
qs.recordOutcome('bad', Q.QUALITY_OUTCOME_FAILED, 1000, 2);
qs.recordOutcome('bad', Q.QUALITY_OUTCOME_FAILED, 1000, 3);
const good = mk('good', 0, 9, 'good');
const badS = mk('bad', 0, 0, 'bad');
const fresh = mk('fresh', 0, 1, 'fresh');
ok(Q.compareSourcesByQuality(good, badS, qs) < 0, '同权重高质量排在失败源前');
ok(Q.compareSourcesByQuality(fresh, badS, qs) < 0, '同权重新源排软熔断源前');
ok(Q.compareSourcesByQuality(good, fresh, qs) < 0, '有历史高质量源排在未测源前');
ok(Q.compareSourcesByQuality(mk('a', 5, 9), mk('b', 0, 0), qs) < 0, '权重仍然第一优先');

const qs2 = new Q.SourceQualityStore();
ok(Q.compareSourcesByQuality(mk('x', 0, 1, 'A'), mk('y', 0, 2, 'B'), qs2) < 0, '无历史时保持 customOrder 顺序');
eq(Q.compareSourcesByQuality(mk('x', 0, 1, 'A'), mk('y', 0, 1, 'B'), qs2) < 0, true, '无历史且 customOrder 相同按名称');

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail > 0 ? 1 : 0);
