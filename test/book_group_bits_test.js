/**
 * 书架分组位掩码 / 标签自动分组单测（core/BookGroupBits.ets）。
 *
 * 位掩码错了的后果很难看：书跑到错误的组、删组时把别人的书也带走、
 * 规则把用户手动归的组冲掉。所以这里把每条语义都钉死。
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
    return loadEts(p);
  });
  return mod.exports;
}

const G = loadEts(path.join(ETS, 'core/BookGroupBits.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

console.log('\n== 1. 位值判定 ==');
{
  ok('1 是位值', G.isGroupBit(1) === true);
  ok('2/4/8 是位值', G.isGroupBit(2) && G.isGroupBit(4) && G.isGroupBit(8));
  ok('3 不是位值', G.isGroupBit(3) === false);
  ok('0 不是位值', G.isGroupBit(0) === false);
  ok('负数不是位值（内置分组）', G.isGroupBit(-1) === false && G.isGroupBit(-100) === false);
  ok('小数不是位值', G.isGroupBit(6.5) === false);
}

console.log('\n== 2. 位值分配（getUnusedId 口径）==');
{
  ok('空表给 1', G.unusedGroupBit([]) === 1);
  ok('已用 1 → 给 2', G.unusedGroupBit([1]) === 2);
  ok('已用 1,2 → 给 4', G.unusedGroupBit([1, 2]) === 4);
  ok('已用 1,4 → 给 2（补空洞）', G.unusedGroupBit([1, 4]) === 2, G.unusedGroupBit([1, 4]));
  ok('已用 1,2,4,8 → 给 16', G.unusedGroupBit([1, 2, 4, 8]) === 16);
  ok('负数内置分组被忽略', G.unusedGroupBit([-1, -2, 1]) === 2);
}

console.log('\n== 3. 掩码运算 ==');
{
  ok('hasGroupBit 命中', G.hasGroupBit(0b110, 2) === true);
  ok('hasGroupBit 未命中', G.hasGroupBit(0b110, 1) === false);
  ok('hasGroupBit 非法位值恒 false', G.hasGroupBit(7, 3) === false);
  ok('addGroupBit 幂等', G.addGroupBit(G.addGroupBit(0, 4), 4) === 4);
  ok('addGroupBit 累加', G.addGroupBit(1, 4) === 5);
  ok('addGroupBit 非法位值不变', G.addGroupBit(5, 3) === 5);
  ok('removeGroupBit 只摘目标位', G.removeGroupBit(0b111, 2) === 0b101);
  ok('removeGroupBit 未命中不变', G.removeGroupBit(0b101, 2) === 0b101);
  ok('maskOfGroups 汇总', G.maskOfGroups([{ groupId: 1 }, { groupId: 4 }, { groupId: -1 }]) === 5);
}

console.log('\n== 4. 标签拆分 ==');
{
  const t = G.splitTags('玄幻,连载中，热血', '')
  ok('中英文逗号都能拆', t.length === 3, JSON.stringify(t));
  ok('去空白', G.splitTags(' 玄幻 , 热血 ', '').join('|') === '玄幻|热血', G.splitTags(' 玄幻 , 热血 ', '').join('|'));
  ok('换行也拆', G.splitTags('玄幻\n连载', '').length === 2);
  ok('自定义标签合并', G.splitTags('玄幻', '热血').length === 2);
  ok('去重', G.splitTags('玄幻,玄幻', '').length === 1);
  ok('空输入给空数组', G.splitTags('', '').length === 0);
  ok('只有分隔符给空数组', G.splitTags(' , ，', '').length === 0);
}

console.log('\n== 5. 规则匹配（多规则全生效）==');
{
  const r1 = new G.CompiledTagRule('玄幻小说', 1, '玄幻|仙侠');
  const r2 = new G.CompiledTagRule('热血组', 2, '热血');
  const r3 = new G.CompiledTagRule('未完组', 4, '连载');
  const rules = [r1, r2, r3];

  ok('命中一条', G.matchedGroupBits(['玄幻'], rules) === 1);
  ok('命中两条 → 位或', G.matchedGroupBits(['玄幻', '连载中'], rules) === 5,
    G.matchedGroupBits(['玄幻', '连载中'], rules));
  ok('全命中', G.matchedGroupBits(['玄幻', '热血', '连载'], rules) === 7);
  ok('都不命中 → 0', G.matchedGroupBits(['言情'], rules) === 0);
  ok('空标签 → 0', G.matchedGroupBits([], rules) === 0);
  ok('空规则 → 0', G.matchedGroupBits(['玄幻'], []) === 0);

  // 匹配单元是单个标签：边界锚点规则要能生效（拼串匹配会永远不命中）
  const anchored = [new G.CompiledTagRule('精确玄幻', 8, '^玄幻$')];
  ok('锚点规则命中单标签', G.matchedGroupBits(['玄幻'], anchored) === 8);
  ok('锚点规则不被其它标签带偏', G.matchedGroupBits(['玄幻小说'], anchored) === 0,
    G.matchedGroupBits(['玄幻小说'], anchored));
}

console.log('\n== 6. 坏数据 ==');
{
  const bad = [new G.CompiledTagRule('坏组', 16, '[未闭合')];
  ok('非法正则跳过', G.matchedGroupBits(['玄幻'], bad) === 0);
  const empty = [new G.CompiledTagRule('空正则', 32, '')];
  ok('空 pattern 跳过', G.matchedGroupBits(['玄幻'], empty) === 0);
  const badBit = [new G.CompiledTagRule('坏位值', 3, '玄幻')];
  ok('位值非法跳过', G.matchedGroupBits(['玄幻'], badBit) === 0);
  // 一条坏规则不能影响好规则
  const mixed = [bad[0], new G.CompiledTagRule('好组', 64, '玄幻')];
  ok('坏规则不影响好规则', G.matchedGroupBits(['玄幻'], mixed) === 64);
}

console.log('\n== 7. 只增不减 ==');
{
  const rules = [new G.CompiledTagRule('玄幻小说', 1, '玄幻')];
  // 用户手动把书归到 8 号组，规则又命中 1 号组 → 两个都保留
  ok('手动组保留', G.autoGroupMaskFor(8, ['玄幻'], rules) === 9,
    G.autoGroupMaskFor(8, ['玄幻'], rules));
  ok('未命中时保持原值', G.autoGroupMaskFor(8, ['言情'], rules) === 8);
  ok('原本为 0 时只加命中位', G.autoGroupMaskFor(0, ['玄幻'], rules) === 1);
  ok('重复应用结果稳定（幂等）', (() => {
    const once = G.autoGroupMaskFor(0, ['玄幻'], rules);
    return G.autoGroupMaskFor(once, ['玄幻'], rules) === once;
  })());
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
