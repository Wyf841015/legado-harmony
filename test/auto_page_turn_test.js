/**
 * 自动翻页单测（core/AutoPageTurn.ets）。
 *
 * 重点在「什么时候不该翻」——这类判断写错的后果是：用户退出阅读了还在翻、
 * 加载中连翻两页跳内容、到最后一页定时器空转。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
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

const A = loadEts(path.join(ETS, 'core/AutoPageTurn.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

const st = (o) => Object.assign(new A.AutoTurnState(), o);

console.log('\n== 1. 基本判定 ==');
{
  ok('关闭 → 等待', A.decideTurn(st({ enabled: false })) === A.AutoTurnAction.WAIT);
  ok('关闭时不因"末尾"而 STOP',
    A.decideTurn(st({ enabled: false, atChapterEnd: true })) === A.AutoTurnAction.WAIT);
  ok('开启且就绪 → 翻页',
    A.decideTurn(st({ enabled: true, ready: true })) === A.AutoTurnAction.TURN);
  ok('开启但未就绪 → 等待',
    A.decideTurn(st({ enabled: true, ready: false })) === A.AutoTurnAction.WAIT);
}

console.log('\n== 2. 章末 / 全书末尾 ==');
{
  ok('章末但还有下一章 → 翻（页面转成进下一章）',
    A.decideTurn(st({ enabled: true, ready: true, atChapterEnd: true, hasNextChapter: true }))
      === A.AutoTurnAction.TURN);
  ok('章末且是最后一章 → 停止',
    A.decideTurn(st({ enabled: true, ready: true, atChapterEnd: true, hasNextChapter: false }))
      === A.AutoTurnAction.STOP);
  ok('最后一章但没到章末 → 继续翻',
    A.decideTurn(st({ enabled: true, ready: true, atChapterEnd: false, hasNextChapter: false }))
      === A.AutoTurnAction.TURN);
  ok('未就绪 + 最后一章末尾 → 仍先等待（加载优先于停止）',
    A.decideTurn(st({ enabled: true, ready: false, atChapterEnd: true, hasNextChapter: false }))
      === A.AutoTurnAction.WAIT);
}

console.log('\n== 3. 间隔夹取 ==');
{
  ok('正常值原样', A.clampIntervalSeconds(15) === 15);
  ok('小于下限 → 下限', A.clampIntervalSeconds(1) === A.AUTO_TURN_MIN_SECONDS,
    A.clampIntervalSeconds(1));
  ok('0 → 默认 10', A.clampIntervalSeconds(0) === 10);
  ok('负数 → 默认 10', A.clampIntervalSeconds(-5) === 10);
  ok('NaN → 默认 10', A.clampIntervalSeconds(NaN) === 10);
  ok('超上限 → 上限', A.clampIntervalSeconds(9999) === A.AUTO_TURN_MAX_SECONDS);
  ok('小数取整', A.clampIntervalSeconds(12.6) === 13, A.clampIntervalSeconds(12.6));
  ok('选项值本身都合法',
    A.AUTO_TURN_INTERVAL_OPTIONS.every((v) => A.clampIntervalSeconds(v) === v));
}

console.log('\n== 4. 文案 ==');
{
  ok('关闭时只显示名字', A.autoTurnLabel(false, 10) === '自动翻页');
  ok('开启时带秒数', A.autoTurnLabel(true, 15) === '自动翻页 15s', A.autoTurnLabel(true, 15));
  ok('非法秒数也被夹取后显示',
    A.autoTurnLabel(true, 0) === '自动翻页 10s', A.autoTurnLabel(true, 0));
}

console.log('\n== 5. 状态对象默认值 ==');
{
  const s = new A.AutoTurnState();
  ok('默认关闭', s.enabled === false);
  ok('默认未就绪', s.ready === false);
  ok('默认非章末', s.atChapterEnd === false);
  ok('默认无下一章', s.hasNextChapter === false);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
