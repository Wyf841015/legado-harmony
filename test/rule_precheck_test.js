/**
 * 书源规则预检守卫（rule/RulePrecheck.ets）。
 *
 * 预检的价值全在「不误报」：一条假阳性就会让用户不再信任整个功能。
 * 所以这里的断言重点是**三类必须为静默的合法写法**（Tailwind 简写 / 无前缀 JSONPath /
 * 字段访问链），以及**四类必须报出来的静默失效**（正则编译失败 / 回溯风险 / 选择器编译失败 /
 * JS 语法错），外加字段类别分流（纯正则 / 裸 JS / 配置串不当选择器审）。
 *
 * 运行：node test/rule_precheck_test.js
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const {
  precheckRule, precheckSource, fieldKindOf, levelLabel, maskRuleParams,
  PrecheckLevel, RuleFieldKind, RuleSectionInput
} = loadEts('rule/RulePrecheck.ets');

const ERR = PrecheckLevel.Error;
const WARN = PrecheckLevel.Warn;
const INFO = PrecheckLevel.Info;

let n = 0;
function check(rule, field = 'content') {
  n++;
  return precheckRule(rule, '正文', field, field);
}
/** 断言规则**零结论**（合法写法不该有任何提示） */
function silent(rule, label, field) {
  const issues = check(rule, field);
  ok(issues.length === 0, '静默：' + label,
    issues.map(i => `[${i.level}] ${i.message} | ${i.detail}`).join(' ;; '));
}
/** 断言规则产出指定级别的结论 */
function has(rule, level, label, field) {
  const issues = check(rule, field);
  const hit = issues.filter(i => i.level === level);
  ok(hit.length > 0, `${levelLabel(level)}：${label}`,
    issues.map(i => `[${i.level}] ${i.message}`).join(' ;; '));
  return hit;
}

console.log('[1] 合法写法必须静默（假阳性守卫）');
// 选择器
silent('.book-list > li', '后代选择器');
silent('div.item:eq(0)', 'jsoup 下标伪类');
silent('class.hover:text-primary', 'Tailwind 冒号类名简写');
silent('class. Gap_size-4s__F67Nf Gap_direction-x__RsHk8', 'Tailwind 编译产物（点后带空格）');
silent('//div[@class="x"]/a/@title', 'XPath 属性轴（不能被 firstAt 截断）');
silent('$.data.list[*].name', 'JSONPath');
silent('themeList..themeName', '无前缀 JSONPath（递归下降）');
silent('results.list.[*]', '无前缀 JSONPath（通配）');
silent('$durl', 'JSON 顶层键访问');
silent('@get:key', '取变量前缀');
silent('@get:{a}+@get:{b}', '中段 @get 参数');
// 字段访问链 / 模板串 / 占位符
silent('text', '裸字段词');
silent('a@href', '字段访问链');
silent('img@src', '字段访问链（img）');
silent('{{$.status}}连载中', '模板串');
silent('{{@@.count@em.0@text}}字', '模板串内嵌规则');
// 正则 / 翻译
silent('id.c@html##<br>', '`##` 字面替换');
silent('id.c@html##\\s+## ', '`##` 正则替换');
silent('.a@text##(\\d+)##$1', '`##` 分组替换');
silent('id.c@html##\\x{0028}##', 'Java \\x{} 码点（引擎会翻译）');
silent('id.c@html##(?i)abc##', 'Java 内联标志');
silent('id.c@html##(?:[^\\u4E00-\\u9FA5\\s]|[一二三]){4,}##', 'CJK 长否定类（analyzeRisk 不该误判）');
silent(':正文(.*?)</div>$1', '正则模式 + $N');
// JS
silent('@js:result.trim()', '@js: 前缀');
silent('<js>var a=1;return a;</js>', '<js> 标签');
silent("java.put('cid',Math.floor({{$.Id}}/1000)+1)", 'JS 段里的 {{}} 参数（必须先剥）');
silent('@css:.a@text@js:result.trim()', '选择器 + JS 链式');

console.log('\n[2] 静默失效必须报出');
has('id.c@html##(^|[。！？]++”?+)##', WARN, '占有量词 → 编译失败退化字面替换');
has('id.c@html##(a|aa)+##', WARN, '(a|aa)+ 回溯风险');
has('id.c@html##(a+)+##', WARN, '(a+)+ 量词套量词');
has('id.c@html##(\\s*&nbsp;\\s*)+##', WARN, '(\\s*&nbsp;\\s*)+ 回溯风险');
has('div:nth-child(', ERR, 'CSS 伪类括号未闭合');
has('class=tag-small smallblue', ERR, '把 Tailwind 简写写成 class= （引擎返回空）');
has('<js>var a = ;</js>', WARN, 'JS 语法错');
has('id.c@html##', INFO, '`##` 后为空（替换不生效）');
// 语义差异提示
const tr = has('text##(?<=\\d章\\h)\\d+##$1', INFO, '\\h 翻译提示');
ok(tr.some(i => i.detail.indexOf('\\h') >= 0), '\\h 提示带原文', tr.map(i => i.detail).join('|'));
const flag = has('.small@text##.*：(?i)(\\d+).*##$1', INFO, '中段内联标志提升');
ok(flag.some(i => i.detail.indexOf('内联标志') >= 0), '内联标志提示', flag.map(i => i.detail).join('|'));

console.log('\n[3] 字段类别分流（值不是选择器的字段不当 CSS 审）');
eq(fieldKindOf('content'), RuleFieldKind.Selector, 'content = Selector');
eq(fieldKindOf('bookList'), RuleFieldKind.Selector, 'bookList = Selector');
eq(fieldKindOf('init'), RuleFieldKind.Selector, 'init = Selector（混合形态，走引擎分段）');
eq(fieldKindOf('isVip'), RuleFieldKind.Selector, 'isVip = Selector');
eq(fieldKindOf('sourceRegex'), RuleFieldKind.RawRegex, 'sourceRegex = RawRegex');
eq(fieldKindOf('replaceRegex'), RuleFieldKind.RawRegex, 'replaceRegex = RawRegex');
eq(fieldKindOf('preUpdateJs'), RuleFieldKind.RawJs, 'preUpdateJs = RawJs');
eq(fieldKindOf('formatJs'), RuleFieldKind.RawJs, 'formatJs = RawJs');
eq(fieldKindOf('imageDecode'), RuleFieldKind.RawJs, 'imageDecode = RawJs');
eq(fieldKindOf('payAction'), RuleFieldKind.RawJs, 'payAction = RawJs');
eq(fieldKindOf('callBackJs'), RuleFieldKind.RawJs, 'callBackJs = RawJs');
eq(fieldKindOf('webJs'), RuleFieldKind.RawJs, 'webJs = RawJs');
eq(fieldKindOf('checkKeyWord'), RuleFieldKind.Literal, 'checkKeyWord = Literal');
eq(fieldKindOf('imageStyle'), RuleFieldKind.Literal, 'imageStyle = Literal');
eq(fieldKindOf('canReName'), RuleFieldKind.Literal, 'canReName = Literal');

// 纯正则字段：整条按正则链审，不当 CSS
silent('.*\\.(mp3|m4a).*', '纯正则（sourceRegex）', 'sourceRegex');
has('(a|aa)+', WARN, '纯正则里的回溯风险', 'sourceRegex');
// 配置串 / 关键词 / 样式串：不该报任何东西
silent('开局圣人修为，女帝成了前妻', '关键词文本', 'checkKeyWord');
silent('-https://example.com/0pWpjMzX.html', '关键词里的 URL', 'checkKeyWord');
silent('max-width:100%;height:auto;display:block;', 'CSS 样式串', 'imageStyle');
silent('1', '开关值', 'canReName');
// 裸 JS 字段
// 注意：这里的合法 JS 必须**静默** —— 预检只有不误报才有价值
silent('if(source.getVariable()<=0||book.variable==null){book.variable="";}',
  '裸 JS 合法（if + 双竖线 + 赋值）', 'preUpdateJs');
silent("title.replace(/^▫️(?![第序])/,'第'+index+'章 ')", '裸 JS 合法', 'formatJs');
// 真正语法错的裸 JS 才报 warn
has('if(source.getVariable()<=0{book.variable="";}', WARN, '裸 JS 语法错（括号未闭合）', 'preUpdateJs');
has('var a = ;', WARN, '裸 JS 语法错（缺表达式）', 'formatJs');

console.log('\n[4] 带引擎分段标记的值必须回退引擎分段（不能按字段类别硬审）');
// replaceRegex 实测 978 条里有 65 条是 <js> 形态，整条按正则审会 100% 假阳性
silent('<js>result.replace(/\\s/g,"")</js>', 'replaceRegex 里的 <js> 段', 'replaceRegex');
silent('@css:.chapterPages > a.curr + a@href', 'sourceRegex 里的 @css: 前缀', 'sourceRegex');
silent('<js>var a=1;</js>', 'webJs 里的 <js> 段', 'webJs');

console.log('\n[5] 参数剥离（maskRuleParams）');
eq(maskRuleParams('a{{$.x}}b'), 'a0b', '{{}} 剥成 0');
eq(maskRuleParams('{{a{{b}}c}}'), '0', '嵌套 {{}} 整体剥掉');
eq(maskRuleParams('@get:{k}'), '0', '@get:{} 剥成 0');
eq(maskRuleParams('@get:key'), '0', '@get:key 剥成 0');
eq(maskRuleParams('x$1y'), 'x0y', '$N 剥成 0');
eq(maskRuleParams('var a=1;'), 'var a=1;', '无参数原样返回');

console.log('\n[6] 整源预检（必填字段 + 汇总）');
function section(title, entries, required) {
  const s = new RuleSectionInput(title);
  entries.forEach(([k, v]) => { s.map.set(k, v); s.labels.set(k, k); });
  s.required = required || [];
  return s;
}
{
  const rep = precheckSource([
    section('搜索', [['bookList', '.list > li'], ['name', '.name'], ['bookUrl', 'a@href']],
      ['bookList', 'name', 'bookUrl']),
    section('详情', [['name', 'h1@text'], ['intro', 'p@html##(^|[。！？]++”?+)##']],
      ['name']),
    section('目录', [['chapterList', 'dd'], ['chapterName', 'a@text'], ['chapterUrl', 'a@href']],
      ['chapterList', 'chapterName', 'chapterUrl']),
    section('正文', [['content', '#content@html']], ['content'])
  ]);
  eq(rep.errorCount, 0, '整源无 error');
  eq(rep.warnCount, 1, '整源 1 条 warn（占有量词）');
  ok(!rep.hasError(), 'hasError() = false');
  ok(rep.hasProblem(), 'hasProblem() = true');
  ok(rep.issues.some(i => i.field === 'intro' && i.section === '详情'), '结论带段名与字段');
  ok(rep.issues.every(i => i.fieldLabel.length > 0), '结论都带字段标签');
}
{
  // 必填字段缺失
  const rep = precheckSource([
    section('正文', [['content', '']], ['content']),
    section('目录', [['chapterList', 'dd']], ['chapterList', 'chapterName', 'chapterUrl'])
  ]);
  eq(rep.warnCount, 3, '缺 3 个必填字段 = 3 条 warn');
  ok(rep.issues.filter(i => i.message.indexOf('必填') >= 0).length === 3, '必填缺失文案');
}
{
  // 选择器编译失败 = error
  const rep = precheckSource([section('正文', [['content', 'div:nth-child(']], ['content'])]);
  eq(rep.errorCount, 1, '选择器编译失败 = 1 条 error');
  ok(rep.hasError(), 'hasError() = true');
}
{
  // 空规则不产生任何结论
  const rep = precheckSource([section('正文', [], [])]);
  eq(rep.issues.length, 0, '空段零结论');
  eq(rep.errorCount + rep.warnCount + rep.infoCount, 0, '计数全 0');
}

console.log('\n[7] 级别文案');
eq(levelLabel(ERR), '失效', 'Error → 失效');
eq(levelLabel(WARN), '降级', 'Warn → 降级');
eq(levelLabel(INFO), '提示', 'Info → 提示');

console.log('\n[8] 边界');
eq(check('').length, 0, '空串零结论');
eq(check('   ').length, 0, '纯空白零结论');
eq(check(null).length, 0, 'null 零结论');
eq(check(undefined).length, 0, 'undefined 零结论');
eq(check('##').length > 0, true, '裸 `##` 有提示');
// 结论必须带可读文案与截断片段
const one = check('id.c@html##(^|[。！？]++”?+)##')[0];
ok(one.message.length > 0 && one.detail.length > 0 && one.segment.length > 0, '结论三段都不空');

report(`书源规则预检（${n} 条规则）`);
