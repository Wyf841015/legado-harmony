/**
 * 标签分组匹配单测（data/dao/RuleStyleDao.ets 的 groupNameOfTags / toTagRuleSpecs）。
 *
 * 这段逻辑决定「书丢进哪个分组」，错了用户会看到书莫名跑错组，
 * 但不会报错 —— 所以按纯函数全覆盖：优先级、非法正则、空规则、标签拆分口径。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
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
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) {
      // '@kit.ArkData' 之类的系统模块在 Node 里没有实现，给个空壳
      return {};
    }
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) {
      p += '.ets';
    }
    return loadEts(p);
  });
  return mod.exports;
}

const M = loadEts(path.join(ETS, 'data/dao/RuleStyleDao.ets'));

let pass = 0;
let fail = 0;
const ok = (name, cond, extra) => {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`);
  }
};

function spec(pattern, group, order) {
  const s = new M.TagRuleSpec();
  s.pattern = pattern;
  s.groupName = group;
  s.order = order === undefined ? 0 : order;
  return s;
}

console.log('\n== 1. 基本匹配 ==');
{
  const rules = [spec('玄幻|仙侠', '玄幻小说', 0), spec('言情', '言情小说', 1)];
  ok('命中第一条', M.groupNameOfTags(['玄幻', '连载中'], rules) === '玄幻小说');
  ok('命中第二条', M.groupNameOfTags(['言情'], rules) === '言情小说');
  ok('都不命中 → 空串', M.groupNameOfTags(['科幻'], rules) === '');
  ok('空规则表 → 空串', M.groupNameOfTags(['玄幻'], []) === '');
  ok('空标签 → 空串', M.groupNameOfTags([], rules) === '');
}

console.log('\n== 2. 优先级 ==');
{
  // order 小的先匹配，即使它在数组里排后面
  const rules = [spec('玄幻', 'A组', 5), spec('玄幻', 'B组', 1)];
  ok('order 小的优先', M.groupNameOfTags(['玄幻'], rules) === 'B组',
    M.groupNameOfTags(['玄幻'], rules));
  // 原数组不被排序修改
  ok('不改原数组顺序', rules[0].groupName === 'A组');
}

console.log('\n== 3. 标签拼接口径 ==');
{
  // 上游把标签拼成 ,tag1,tag2, 再匹配：边界正则要能生效
  const rules = [spec('^,玄幻,', '精确玄幻')];
  ok('边界锚点可用', M.groupNameOfTags(['玄幻'], rules) === '精确玄幻');
  ok('非边界不误命中', M.groupNameOfTags(['非玄幻类'], rules) === '');
  const rules2 = [spec('连载', '连载组')];
  ok('子串命中', M.groupNameOfTags(['已完结', '连载中'], rules2) === '连载组');
}

console.log('\n== 4. 坏数据 ==');
{
  const rules = [spec('', '空正则组'), spec('[未闭合', '坏正则组'), spec('完结', '完结组')];
  // 空正则跳过；坏正则退化为字面子串（'][未闭合' 不在标签里）→ 不命中，继续下一条
  ok('空正则跳过、坏正则不抛', M.groupNameOfTags(['完结'], rules) === '完结组',
    M.groupNameOfTags(['完结'], rules));
  const badOnly = [spec('[未闭合', '坏组')];
  ok('只有坏正则 → 空串', M.groupNameOfTags(['完结'], badOnly) === '');
  const emptyGroup = [spec('玄幻', '   ')];
  ok('分组名为空跳过', M.groupNameOfTags(['玄幻'], emptyGroup) === '');
  const literalBad = [spec('未闭合', '字面组')];
  ok('坏正则退化为字面匹配能命中', M.groupNameOfTags(['未闭合'], literalBad) === '字面组');
}

console.log('\n== 5. toTagRuleSpecs ==');
{
  // 用真实 TagGroupRule 形状（id/pattern/groupName/order）
  const rows = [
    { id: 1, pattern: '玄幻', groupName: '玄幻小说', order: 2 },
    { id: 2, pattern: '科幻', groupName: '科幻小说', order: 1 },
  ];
  const specs = M.toTagRuleSpecs(rows);
  ok('条数一致', specs.length === 2);
  ok('字段搬运正确', specs[0].pattern === '玄幻' && specs[0].groupName === '玄幻小说'
    && specs[0].order === 2);
  ok('搬运后可直接匹配', M.groupNameOfTags(['科幻'], specs) === '科幻小说');
  ok('空输入安全', M.toTagRuleSpecs([]).length === 0);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
