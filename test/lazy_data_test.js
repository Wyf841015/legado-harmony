/**
 * ArrayDataSource（LazyForEach 数据源）单测。
 *
 * 这块出错的表现都在真机上：列表空白、滚动中内容错位、勾选点了不动、退出页面后回调仍在跑。
 * 所以把能断言的都钉住：
 *   ① 总数为 0 / 越界取数不能抛（框架在数据收缩的同一帧仍会按旧索引取）
 *   ② setItems 完全相同（引用一致）时**不派发** —— 否则定时刷新会把滚动位置冲回顶部
 *   ③ 原地改了字段后 setItems 不派发（这是有意的），要刷新必须调 notifyItemChanged
 *   ④ 监听器注册去重、注销彻底（页面卸载后不泄漏）
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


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
const L = (() => {
  const mod = { exports: {} };
  new Function('exports', 'module', 'require', transpile(path.join(ETS, 'ui/LazyData.ets')))(mod.exports, mod, () => ({}));
  return mod.exports;
})();

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + JSON.stringify(x) : ''}`); }
};

/** 记录派发次数的假监听器 */
function mkListener() {
  return {
    reloaded: 0, added: 0, moved: 0, deleted: 0, changed: [],
    onDataReloaded() { this.reloaded++; },
    onDataAdd() { this.added++; },
    onDataMove() { this.moved++; },
    onDataDelete() { this.deleted++; },
    onDataChange(i) { this.changed.push(i); },
  };
}

console.log('\n== 1. 基本取数 ==');
{
  const rows = [{ id: 1 }, { id: 2 }, { id: 3 }];
  const ds = new L.ArrayDataSource(rows);
  ok('totalCount', ds.totalCount() === 3);
  ok('getData(1)', ds.getData(1).id === 2);
  ok('snapshot 是副本', ds.snapshot() !== rows && ds.snapshot().length === 3);

  const empty = new L.ArrayDataSource();
  ok('空数据 totalCount 0', empty.totalCount() === 0);
  ok('空数据 getData 不抛', (() => { try { empty.getData(0); return true; } catch (e) { return false; } })());

  // 越界必须给兜底，不能 undefined（框架数据收缩那一帧会按旧索引取）
  const withFallback = new L.ArrayDataSource([{ id: 1 }], () => ({ id: -1 }));
  ok('越界走兜底', withFallback.getData(99).id === -1);
  ok('负数索引走兜底', withFallback.getData(-5).id === -1);
  const noFallback = new L.ArrayDataSource([{ id: 1 }, { id: 2 }]);
  ok('无兜底时越界不抛', (() => { try { noFallback.getData(99); return true; } catch (e) { return false; } })());
}

console.log('\n== 2. setItems 的同值短路（防定时刷新冲掉滚动位置）==');
{
  const rows = [{ id: 1 }, { id: 2 }];
  const ds = new L.ArrayDataSource(rows);
  const l = mkListener();
  ds.registerDataChangeListener(l);

  ds.setItems(rows);                 // 同一个数组
  ok('同一数组不派发', l.reloaded === 0, l.reloaded);

  ds.setItems(rows.slice());         // 新数组，但元素引用相同
  ok('元素引用相同也不派发（内容没变）', l.reloaded === 0, l.reloaded);

  ds.setItems([{ id: 1 }, { id: 2 }]); // 新元素 → 真的变了
  ok('内容变化才派发', l.reloaded === 1, l.reloaded);

  ds.setItems([{ id: 1 }]);
  ok('长度变化派发', l.reloaded === 2, l.reloaded);
}

console.log('\n== 3. 原地改字段后必须手动 notifyItemChanged ==');
{
  const rows = [{ id: 1, checked: false }, { id: 2, checked: false }];
  const ds = new L.ArrayDataSource(rows);
  const l = mkListener();
  ds.registerDataChangeListener(l);

  rows[0].checked = true;
  ds.setItems(rows);
  ok('原地改字段 setItems 不派发（预期行为）', l.reloaded === 0, l.reloaded);

  ds.notifyItemChanged(0);
  ok('notifyItemChanged 派发到具体索引', l.changed.length === 1 && l.changed[0] === 0, l.changed);

  ds.notifyItemChanged(99);
  ok('越界索引不派发', l.changed.length === 1, l.changed);

  ds.reload();
  ok('reload 强制整体派发', l.reloaded === 1, l.reloaded);
}

console.log('\n== 3b. replaceItem 真换数据（勾选/开关刷新的根因）==');
{
  const rows = [{ id: 1, checked: false }, { id: 2, checked: false }];
  const ds = new L.ArrayDataSource(rows);
  const l = mkListener();
  ds.registerDataChangeListener(l);

  // 模拟 VM 换掉数组里的对象（源码里是 replaceRowAt 做了 rows.slice()）
  const next = rows.slice();
  next[0] = { id: 1, checked: true };
  ds.replaceItem(0, next[0]);
  ok('replaceItem 后 getData 拿到新对象', ds.getData(0).checked === true);
  ok('replaceItem 不误伤其它行', ds.getData(1).checked === false);
  ok('replaceItem 派发到具体索引', l.changed.length === 1 && l.changed[0] === 0, l.changed);
  ok('replaceItem 不整体重载', l.reloaded === 0, l.reloaded);
  ok('replaceItem 内部换成新数组', ds.snapshot() !== rows, '仍指向旧数组引用');

  ds.replaceItem(99, { id: 99 });
  ok('replaceItem 越界不派发', l.changed.length === 1, l.changed);
}

console.log('\n== 4. 监听器生命周期 ==');
{
  const ds = new L.ArrayDataSource([{ id: 1 }]);
  const l1 = mkListener();
  const l2 = mkListener();
  ds.registerDataChangeListener(l1);
  ds.registerDataChangeListener(l1);   // 重复注册
  ok('重复注册去重', ds.listenerCount() === 1, ds.listenerCount());

  ds.registerDataChangeListener(l2);
  ok('注册两个', ds.listenerCount() === 2);

  ds.setItems([{ id: 1 }, { id: 2 }]);
  ok('两个都收到', l1.reloaded === 1 && l2.reloaded === 1, `${l1.reloaded}/${l2.reloaded}`);

  ds.unregisterDataChangeListener(l1);
  ok('注销后计数减少', ds.listenerCount() === 1);
  ds.setItems([{ id: 3 }]);
  ok('注销后不再收到', l1.reloaded === 1 && l2.reloaded === 2, `${l1.reloaded}/${l2.reloaded}`);

  ds.unregisterDataChangeListener(l1);  // 重复注销
  ok('重复注销安全', ds.listenerCount() === 1);
}

console.log('\n== 5. 骨架约定（防止页面改造时漏掉同步）==');
{
  // BookSourcePage 已改成 LazyForEach：必须有数据源、必须所有改动路径都同步
  const page = fs.readFileSync(path.join(ETS, 'pages/BookSourcePage.ets'), 'utf8');
  ok('用 LazyForEach', page.indexOf('LazyForEach(this.rowSource') >= 0);
  ok('有 rowSource 字段', page.indexOf('private rowSource: ArrayDataSource<SourceRow>') >= 0);
  ok('有 syncRows', page.indexOf('private syncRows()') >= 0);
  ok('加载后同步', page.indexOf('this.syncRows();') >= 0);
  ok('行级用 notifyRowChanged', page.indexOf('private notifyRowChanged(') >= 0);
  // 书源多选/开关的真实根因：只 notify 不 replace，getData 仍返回旧对象
  ok('notifyRowChanged 里把新 row 写进数据源',
    /private notifyRowChanged[\s\S]{0,1200}rowSource\.replaceItem\(/.test(page));
  // 改权重在权重排序下会重排 + 换 rows 引用：此时按「新数组下标」写旧数组
  // 会把这一行塞进别的书源槽位（列表出现重复行、点它操作的是别的源）。
  // 所以必须先判结构，变了就整表重载。
  ok('notifyRowChanged 先判结构变化',
    /private notifyRowChanged[\s\S]{0,400}!this\.sameRowOrder\(\)[\s\S]{0,120}this\.syncRows\(\)/.test(page));
  ok('有 sameRowOrder 实现（长度 + 顺序）',
    /private sameRowOrder\(\): boolean \{[\s\S]{0,400}items\.length !== rows\.length[\s\S]{0,300}bookSourceUrl !== rows\[i\]\.bookSourceUrl/.test(page));
  ok('排序后同步', /setSortMode[\s\S]{0,120}this\.syncRows\(\)/.test(page));
  ok('筛选后同步', /setStateFilterIndex[\s\S]{0,120}this\.syncRows\(\)/.test(page));
  ok('启用切换后刷该行', /setEnabled[\s\S]{0,400}notifyRowChanged/.test(page));
  ok('key 函数不用下标', page.indexOf('(row: SourceRow) => `${row.bookSourceUrl}') >= 0);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
