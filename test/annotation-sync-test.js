/**
 * A2 回归：划线/笔记跨设备同步。
 * KV 读写依赖真机组网，这里锁住静态接线 + key 口径纯逻辑。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const ts = require(path.join(ROOT, '.compiler/node_modules/ohos-typescript'));

function loadEts(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  const js = ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const mod = { exports: {} };
  new Function('exports', 'module', 'require', js)(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    return fs.existsSync(p) ? loadEts(p) : {};
  });
  return mod.exports;
}
const C = loadEts(path.join(ETS, 'utils/CrossDeviceProgress.ets'));
const read = (p) => fs.readFileSync(path.join(ETS, p), 'utf8');
const vmSrc = read('viewmodel/MarkingViewModel.ets');
const pageSrc = read('pages/ReaderPage.ets');

let pass = 0, fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`); }
}

console.log('\n== 1. KV 通道 ==');
ok('annotationKeyOf 存在', typeof C.CrossDeviceProgress.annotationKeyOf === 'function');
ok('与进度键前缀不同', C.CrossDeviceProgress.keyOf('书', '作者') !==
  C.CrossDeviceProgress.annotationKeyOf('书', '作者'));
ok('键稳定', C.CrossDeviceProgress.annotationKeyOf('书', '作者') ===
  C.CrossDeviceProgress.annotationKeyOf('书', '作者'));
ok('不同书不撞键', C.CrossDeviceProgress.annotationKeyOf('书1', '') !==
  C.CrossDeviceProgress.annotationKeyOf('书2', ''));
ok('writeAnnotations 存在', typeof C.CrossDeviceProgress.writeAnnotations === 'function');
ok('readAnnotations 存在', typeof C.CrossDeviceProgress.readAnnotations === 'function');
ok('撞键校验 name', read('utils/CrossDeviceProgress.ets').includes('remoteName !== name'));

console.log('\n== 2. ViewModel ==');
ok('exportSyncJson 存在', vmSrc.includes('exportSyncJson(): string'));
ok('完整导出用 marks（含 anchorJson）', vmSrc.includes('JSON.stringify(this.marks)'));
ok('pushAnnotations 存在', vmSrc.includes('async pushAnnotations(ctx: common.Context)'));
ok('pullAnnotations 存在', vmSrc.includes('async pullAnnotations(ctx: common.Context)'));
ok('按 id 合并', vmSrc.includes('localById.get(m.id)'));
ok('本地更新则不覆盖', vmSrc.includes('local.updatedAt >= m.updatedAt'));
ok('用 shouldAdopt 判定新旧', vmSrc.includes('CrossDeviceProgress.shouldAdopt('));
ok('upsert 写回', vmSrc.includes('.upsert(...toUpsert)'));

console.log('\n== 3. 页面接线 ==');
ok('initMarking 拉取', pageSrc.includes('vm.pullAnnotations(getContext(this)'));
ok('换书重置同步标志', pageSrc.includes('this.markingSyncedBook !== this.vm.bookName'));
ok('自动保存时推送', pageSrc.includes('this.markingVm.pushAnnotations(getContext(this)'));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
