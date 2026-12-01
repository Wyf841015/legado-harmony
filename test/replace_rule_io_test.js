/**
 * 替换规则导入解析（ReplaceRuleIO）的单元测试。
 *
 * 重点覆盖「容忍旧格式」和「不把脏数据写进库」这两件事 —— 导入是破坏性操作，
 * 解析层多容错一分，用户就少一次「导进去一堆空规则」。
 */
const path = require('path');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS, STUBS } = U;

/** ReplaceRuleRow stub：只保留字段，不带 DAO 依赖 */
class ReplaceRuleRowStub {
  constructor() {
    this.id = 0;
    this.name = '';
    this.group = '';
    this.pattern = '';
    this.replacement = '';
    this.scope = '';
    this.scopeTitle = false;
    this.scopeContent = true;
    this.excludeScope = '';
    this.isRegex = true;
    this.isEnabled = true;
    this.timeoutMillisecond = 3000;
    this.sortOrder = 0;
  }
}

STUBS[path.join(ETS, 'data/dao/ReplaceRuleDao.ets')] = {
  ReplaceRuleRow: ReplaceRuleRowStub,
  REPLACE_RULE_DEFAULT_TIMEOUT: 3000,
};

const IO = loadEts(path.join(ETS, 'viewmodel/ReplaceRuleIO.ets'));
const { parseReplaceRulesJson, buildImportPreview, ReplaceRuleMergeMode, makeCopyRuleName } = IO;

function rule(name, pattern, replacement) {
  return { name: name, pattern: pattern, replacement: replacement === undefined ? '' : replacement };
}

console.log('\n== 1. 非法输入 ==');
{
  eq(parseReplaceRulesJson('').ok, false, '空串报错');
  eq(parseReplaceRulesJson('   ').ok, false, '纯空白报错');
  eq(parseReplaceRulesJson('{bad json').ok, false, '非法 JSON 报错');
  eq(parseReplaceRulesJson('{bad json').error, '不是合法的 JSON', '给出具体原因');
  eq(parseReplaceRulesJson('null').ok, false, 'null 报错');
  eq(parseReplaceRulesJson('[]').ok, false, '空数组报错');
  eq(parseReplaceRulesJson('[]').error, '文件里没有规则', '空数组给明确文案');
  eq(parseReplaceRulesJson('{}').ok, false, '空对象（缺 name/pattern）报错');
}

console.log('\n== 2. 三种输入形态 ==');
{
  const arr = parseReplaceRulesJson(JSON.stringify([rule('A', 'a', 'b'), rule('B', 'c', 'd')]));
  eq(arr.ok, true, '数组可解析');
  eq(arr.rules.length, 2, '数组两条');
  eq(arr.rules[0].name, 'A', '名字正确');
  eq(arr.rules[0].pattern, 'a', 'pattern 正确');
  eq(arr.rules[0].replacement, 'b', 'replacement 正确');

  const single = parseReplaceRulesJson(JSON.stringify(rule('单条', 'x', 'y')));
  eq(single.ok, true, '单对象可解析');
  eq(single.rules.length, 1, '单对象一条');
  eq(single.rules[0].name, '单条', '单对象名字正确');

  const wrapped = parseReplaceRulesJson(JSON.stringify({ rules: [rule('包1', 'p', 'q')] }));
  eq(wrapped.ok, true, '{rules:[...]} 可解析');
  eq(wrapped.rules.length, 1, '包装形态一条');
  eq(wrapped.rules[0].name, '包1', '包装形态名字正确');
}

console.log('\n== 3. 脏数据：跳过而不是整份失败 ==');
{
  const mixed = parseReplaceRulesJson(JSON.stringify([
    rule('好的', 'a', 'b'),
    { name: '缺pattern' },
    { pattern: '缺名字' },
    null,
    123,
    'string-item',
    rule('另一条好的', 'c', 'd'),
  ]));
  eq(mixed.ok, true, '混有脏数据仍成功');
  eq(mixed.rules.length, 2, '只保留两条合法');
  eq(mixed.skipped, 5, '跳过五条');
  eq(mixed.rules[0].name, '好的', '保留顺序不变');
  eq(mixed.rules[1].name, '另一条好的', '第二条也对');
}

console.log('\n== 4. 字段容错 ==');
{
  const r = parseReplaceRulesJson(JSON.stringify([{
    name: '容错',
    pattern: 'p',
    isRegex: '1',
    isEnabled: 'false',
    scopeTitle: 1,
    timeoutMillisecond: '5000',
    order: '7',
  }])).rules[0];
  eq(r.isRegex, true, "isRegex '1' → true");
  eq(r.isEnabled, false, "isEnabled 'false' → false");
  eq(r.scopeTitle, true, 'scopeTitle 1 → true');
  eq(r.timeoutMillisecond, 5000, "timeout 字符串 → 数字");
  eq(r.sortOrder, 7, "order 字符串 → 数字");

  const missing = parseReplaceRulesJson(JSON.stringify([rule('缺省', 'p')])).rules[0];
  eq(missing.timeoutMillisecond, 3000, 'timeout 缺失用默认值');
  eq(missing.scopeContent, true, 'scopeContent 缺失默认 true');
  eq(missing.isRegex, true, 'isRegex 缺失默认 true');
  eq(missing.isEnabled, true, 'isEnabled 缺失默认 true');

  // 上游字段是 sortOrder 时也要认
  const alt = parseReplaceRulesJson(JSON.stringify([{ name: 'S', pattern: 'p', sortOrder: 9 }])).rules[0];
  eq(alt.sortOrder, 9, 'sortOrder 也认');
}

console.log('\n== 5. id 一律不沿用文件里的值 ==');
{
  const r = parseReplaceRulesJson(JSON.stringify([{ id: 12345, name: 'X', pattern: 'p' }])).rules[0];
  eq(r.id, 0, '文件里的 id 被丢掉（避免顶掉本机无关行）');
}

console.log('\n== 6. buildImportPreview 的状态分类 ==');
{
  const existing = [new ReplaceRuleRowStub()];
  existing[0].id = 1;
  existing[0].name = '已有';
  existing[0].pattern = 'p';
  existing[0].replacement = 'r';
  existing[0].group = '';
  existing[0].isRegex = true;
  existing[0].isEnabled = true;

  const parsed = parseReplaceRulesJson(JSON.stringify([
    rule('全新', 'a', 'b'),
    { name: '已有', pattern: 'p', replacement: 'r' },
    { name: '已有', pattern: 'p', replacement: '改了' },
  ])).rules;

  const items = buildImportPreview(parsed, existing);
  eq(items.length, 3, '三条预览');
  eq(items[0].status, '新增', '库里没有 → 新增');
  eq(items[0].selected, true, '新增默认勾选');
  eq(items[1].status, '已存在', '内容一样 → 已存在');
  eq(items[1].selected, false, '已存在默认不勾');
  eq(items[2].status, '更新', '内容不同 → 更新');
  eq(items[2].selected, true, '更新默认勾选');
}

console.log('\n== 7. 库为空时全部算新增 ==');
{
  const parsed = parseReplaceRulesJson(JSON.stringify([rule('A', 'a', 'b'), rule('B', 'c', 'd')])).rules;
  const items = buildImportPreview(parsed, []);
  eq(items.every((i) => i.status === '新增'), true, '全部新增');
  eq(items.every((i) => i.selected === true), true, '全部默认勾选');
}

console.log('\n== 8. 同名处理模式：跳过 / 建副本 ==');
{
  const parsed = parseReplaceRulesJson(JSON.stringify([
    { name: '已有', pattern: '新', replacement: 'x' },   // 库里同名
    { name: '新增', pattern: 'p', replacement: 'q' },    // 库里没有
    { name: '已有', pattern: '新2', replacement: 'y' },  // 同上，测副本重名
  ])).rules;
  const existing = [
    { name: '已有', pattern: '旧', replacement: 'z', group: '', isRegex: true, isEnabled: true },
  ];

  // 跳过：同名 → 跳过且默认不勾；新增 → 仍新增且勾选
  const skipItems = buildImportPreview(parsed, existing, ReplaceRuleMergeMode.SKIP);
  eq(skipItems[0].status, '跳过', 'SKIP 模式同名 → 跳过');
  eq(skipItems[0].selected, false, '跳过默认不勾');
  eq(skipItems[1].status, '新增', 'SKIP 模式不同名 → 仍新增');
  eq(skipItems[1].selected, true, '新增仍默认勾选');

  // 副本：同名 → 副本且改名，默认勾选；副本名互不冲突
  const dupItems = buildImportPreview(parsed, existing, ReplaceRuleMergeMode.DUPLICATE);
  eq(dupItems[0].status, '副本', 'DUPLICATE 模式同名 → 副本');
  eq(dupItems[0].targetName, '已有(副本)', '副本改名加后缀');
  eq(dupItems[0].selected, true, '副本默认勾选');
  eq(dupItems[2].targetName, '已有(副本2)', '第二个副本序号递增不冲突');
  eq(dupItems[1].targetName, '新增', '不同名 targetName 等于原名');

  // 覆盖模式（默认参数向后兼容）
  const coverItems = buildImportPreview(parsed, existing);
  eq(coverItems[0].status, '更新', '默认覆盖模式同名内容不同 → 更新');
  eq(coverItems[0].targetName, '已有', '覆盖模式 targetName 等于原名');
}

console.log('\n== 9. makeCopyRuleName 冲突递增 ==');
{
  const taken = new Set(['A', 'A(副本)', 'A(副本2)']);
  const n1 = makeCopyRuleName('A', taken);
  eq(n1, 'A(副本3)', '占用两个副本后取副本3');
  const n2 = makeCopyRuleName('B', new Set());
  eq(n2, 'B(副本)', '未占用取副本');
}

// 用 ai_test_util 自带的 finish()：它按 counter.fail 决定退出码。
// 别自己读 U.passed / U.failed —— 那两个名字不存在，取到 undefined 会让
// 「失败数 > 0」永远为假，测试即便失败也显示通过。
U.finish();
