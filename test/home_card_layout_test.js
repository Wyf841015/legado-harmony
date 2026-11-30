/**
 * 首页卡片布局单测（viewmodel/HomeCardLayout.ets）。
 *
 * 纯逻辑（encode/decode/move/visible），不碰 UI 与 preferences ——
 * 脏数据回落、增补缺项、移动边界这几条都是「一旦写错首页就空/乱」的地方。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  fn(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) {
      // @kit.* 在本机跑不了，给个空壳（被测代码不碰这些 API）
      return {};
    }
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) {
      p = p + '.ets';
    }
    return loadEts(p);
  });
  return mod.exports;
}

const mod = loadEts(path.join(ETS, 'viewmodel/HomeCardLayout.ets'));
const { HomeCardLayout, defaultHomeLayout, HOME_CARD_COUNT } = mod;

let pass = 0;
let fail = 0;
function ok(name, cond, extra) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`);
  }
}

console.log('\n== 1. 默认布局 ==');
{
  const d = defaultHomeLayout();
  ok('默认全显示', d.visible.every((v) => v === true), JSON.stringify(d.visible));
  ok('默认顺序 0..3', JSON.stringify(d.order) === JSON.stringify([0, 1, 2, 3]), JSON.stringify(d.order));
  ok('卡片数 4', HOME_CARD_COUNT === 4);
}

console.log('\n== 2. 编码 / 解码往返 ==');
{
  const l = new HomeCardLayout([2, 0, 3, 1], [true, false, true, false]);
  const text = l.encode();
  ok('编码形态 `顺序|显隐`', text === '2,0,3,1|1010', text);
  const back = HomeCardLayout.decode(text);
  ok('顺序往返一致', JSON.stringify(back.order) === JSON.stringify([2, 0, 3, 1]), JSON.stringify(back.order));
  ok('显隐往返一致', JSON.stringify(back.visible) === JSON.stringify([true, false, true, false]),
    JSON.stringify(back.visible));
}

console.log('\n== 3. 脏数据回落 ==');
{
  const cases = ['', 'garbage', '0,1', '0,1,2,3', '||', '9,9,9,9|1111', '0,0,0,0|1111'];
  for (const c of cases) {
    const l = HomeCardLayout.decode(c);
    const complete = l.order.length === HOME_CARD_COUNT
      && new Set(l.order).size === HOME_CARD_COUNT
      && l.order.every((n) => n >= 0 && n < HOME_CARD_COUNT);
    ok(`decode("${c}") 仍得到完整 4 张卡片`, complete, JSON.stringify(l.order));
  }
}

console.log('\n== 4. 缺项补齐 ==');
{
  const l = HomeCardLayout.decode('1,0|10');
  ok('缺失的 2/3 补在末尾', JSON.stringify(l.order) === JSON.stringify([1, 0, 2, 3]), JSON.stringify(l.order));
  ok('补齐项默认显示', l.isVisible(2) === true && l.isVisible(3) === true);
}

console.log('\n== 5. 上移/下移边界 ==');
{
  const l = defaultHomeLayout();
  ok('首项上移无效', l.moveUp(0) === false);
  ok('末项下移无效', l.moveDown(3) === false);
  ok('中间项上移生效', l.moveUp(2) === true);
  ok('上移后顺序 0,2,1,3', JSON.stringify(l.order) === JSON.stringify([0, 2, 1, 3]), JSON.stringify(l.order));
  ok('下移回原位', l.moveDown(2) === true && JSON.stringify(l.order) === JSON.stringify([0, 1, 2, 3]),
    JSON.stringify(l.order));
}

console.log('\n== 6. 显隐切换与 clone 隔离 ==');
{
  const l = defaultHomeLayout();
  l.setVisible(1, false);
  ok('隐藏后 isVisible=false', l.isVisible(1) === false);
  const c = l.clone();
  c.setVisible(1, true);
  ok('clone 修改不影响源对象', l.isVisible(1) === false, '源被改了');
  c.moveUp(3);
  ok('clone 顺序独立', JSON.stringify(l.order) === JSON.stringify([0, 1, 2, 3]), JSON.stringify(l.order));
  ok('未知 id 的 isVisible 兜底为 true', l.isVisible(99) === true);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
