/**
 * `##` 替换守卫键 + 正则风险分析 + 审计口径回归测试。
 *
 * 背景（真实书源语料 4367 源 / 12125 条 `##` 正则的静态体检暴露的三类问题）：
 *   [A] AnalyzeRule.applyReplace 的守卫键只取 `##` **之前**的查询串，
 *       同一查询串下多条不同 `##` 替换共用一个键 —— 一条被判高风险/失败后，
 *       同查询串的其它正常替换被连带停用（正文被静默改错）。
 *   [B] RegexRule.analyzeRisk 的 `c === '\\'` 分支排在 `if (inClass)` 之前，
 *       字符类内的转义（`[^\u4E00-\u9FA5\s]`）被 bumpAtom 计入原子数 →
 *       分支原子数虚高 → 等长分支被误判成「或分支长度不一」→ 整条替换降级保留原文。
 *       同时 `\u4E00` 只前进 2 字符，剩下 `4E00` 被当 4 个字面量原子。
 *   [C] 审计脚本把 `##` 段当选择器按 `&&`/`||`/`%%` 切碎、把 Tailwind `class. `（点后空格）
 *       和无前缀 JSONPath 判成编译失败 —— 引擎实测这些规则全部正常，属假阳性。
 *
 * 运行：node test/regex_replace_guard_test.js
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, report } = U;

const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');
const regexMod = loadEts('rule/RegexRule.ets');
const { RegexRule, RegexReplaceRule } = regexMod;

function analyzer(html) {
  const a = new AnalyzeRule(new SyncJsEvaluator(false));
  a.setContent(html, 'https://x.com/1');
  return a;
}

/* ═══════════ [A] 守卫键：同查询串的多条 `##` 替换互不牵连 ═══════════ */
console.log('\n[A] `##` 替换守卫键');
{
  const HTML = '<html><body><div id="c">甲 乙<br>丙</div></body></html>';
  // 高风险正则（量词套量词）→ preflight 降级 → 旧实现会 guard.disable('analyze:id.c@html')
  const RISKY = 'id.c@html##(\\s*&nbsp;\\s*)+|阅读网址：.*';
  const NORMAL = 'id.c@html##<br>';

  const a = analyzer(HTML);
  const riskyOut = a.getString(RISKY);
  ok(riskyOut.indexOf('<br>') >= 0, '高风险正则降级保留原文（不吞字）');
  const after = a.getString(NORMAL);
  ok(after === '<div id="c">甲 乙丙</div>',
    '同查询串的正常替换不被连带停用', after);

  // 反向顺序：先正常、后风险，同样互不影响
  const b = analyzer(HTML);
  ok(b.getString(NORMAL) === '<div id="c">甲 乙丙</div>', '先跑正常替换');
  ok(b.getString(RISKY).indexOf('<br>') >= 0, '后跑高风险替换仍按降级处理');

  // 不同 replacement 也算不同规则
  const c = analyzer('<html><body><div id="c">甲<br>乙<br>丙</div></body></html>');
  c.getString('id.c@html##(\\s*&nbsp;\\s*)+');        // 触发停用（key 含 replaceRegex）
  ok(c.getString('id.c@html##<br>##-') === '<div id="c">甲-乙-丙</div>',
    '同查询串不同 replacement 不受牵连', c.getString('id.c@html##<br>##-'));

  // 新实例不受历史影响（对照：证明旧 bug 只会出现在同实例复用上）
  const d = analyzer(HTML);
  ok(d.getString(NORMAL) === '<div id="c">甲 乙丙</div>', '新实例正常替换');
}

/* ═══════════ [B] 风险分析：字符类内转义不再误计原子 ═══════════ */
console.log('\n[B] 正则风险分析');
{
  // 语料里 13 条同形状：长 CJK 否定类 + 中文数字类，两个分支各 1 个原子 → 等长 → 安全
  const CJK = '(?:[^\\u4E00-\\u9FA5\\s！？。”」]|[一二三四五六七八九零壹贰叁肆伍陆柒捌玖点丶]){4,}';
  ok(RegexRule.analyzeRisk(CJK).risky === false, 'CJK 长否定类量化组不误判');
  ok(RegexRule.analyzeRisk('(?:[^abc]|[def]){4,}').risky === false, '等长分支量化组判安全');
  ok(RegexRule.analyzeRisk('(?:a|b)+').risky === false, '(?:a|b)+ 判安全');

  // 真实 ReDoS 形状必须仍然被拦
  ok(RegexRule.analyzeRisk('(a|aa)+').risky === true, '(a|aa)+ 仍判风险（分支长度不一）');
  ok(RegexRule.analyzeRisk('(a+)+').risky === true, '(a+)+ 仍判风险（量词套量词）');
  ok(RegexRule.analyzeRisk('(a*)*b').risky === true, '(a*)*b 仍判风险');
  ok(RegexRule.analyzeRisk('(\\s*&nbsp;\\s*)+').risky === true, '(\\s*&nbsp;\\s*)+ 仍判风险');
  ok(RegexRule.analyzeRisk('(\\n.*)+').risky === true, '(\\n.*)+ 仍判风险');
  ok(RegexRule.analyzeRisk('([\\w\\d][\\/_\\-\\.]*)+').risky === true, '字符类后接无界量词仍判风险');

  // 转义序列整体跳过：\u4E00 / \x41 / \cA / \p{L} / \u{1F600}
  ok(RegexRule.analyzeRisk('\\u4E00+').risky === false, '\\u4E00+ 正常');
  ok(RegexRule.analyzeRisk('\\x41+').risky === false, '\\x41+ 正常');
  ok(RegexRule.analyzeRisk('\\p{L}+').risky === false, '\\p{L}+ 正常');
  ok(RegexRule.analyzeRisk('\\u{1F600}+').risky === false, '\\u{1F600}+ 正常');
  // 分支长度确实不一（转义仍各算 1 原子）→ 必须判风险
  ok(RegexRule.analyzeRisk('(a|\\u4E00\\u4E00)+').risky === true, '分支长度不一（含转义）仍判风险');

  // 字符类内的转义不再额外计数：`[\s\d]` 整体是 1 个原子
  ok(RegexRule.analyzeRisk('(?:[\\s\\d]|[abc]){4,}').risky === false,
    '字符类内多个转义仍只算 1 个原子');

  // 降级行为：判风险的规则保留原文，不吞字。
  // 直接走 RegexRule.replaceByRule（引擎对 @text/@html 会先解码实体，
  // `&nbsp;` 已变成 U+00A0，测不出字面匹配，所以这里喂原始串）
  const rule = new RegexReplaceRule();
  rule.query = 'id.c@text';
  rule.match = '(\\s*&nbsp;\\s*)+';
  rule.replacement = '';
  const outcome = RegexRule.replaceByRule('甲&nbsp;&nbsp;乙', rule, false);
  ok(outcome.degraded === true, '高风险正则返回 degraded');
  ok(outcome.value === '甲&nbsp;&nbsp;乙', '降级保留原文（不吞字）', outcome.value);
}

/* ═══════════ [B2] Java 语法翻译：\x{...} 与中段内联标志 ═══════════ */
console.log('\n[B2] Java 语法翻译');
{
  // `\x{...}`：JS 只认 \xHH / \uHHHH，不翻译则整条 ## 退化为字面串替换
  ok(RegexRule.translatePattern('[（）\\x{0028}-\\x{052f}]').valid === true,
    '\\x{0028} 字符类内可编译');
  ok(RegexRule.translatePattern('[（）\\x{0028}-\\x{052f}]').source === '[（）\\u0028-\\u052F]',
    '\\x{0028} → \\u0028', RegexRule.translatePattern('[（）\\x{0028}-\\x{052f}]').source);
  ok(RegexRule.translatePattern('\\x{41}').source === '\\u0041', '\\x{41} → \\u0041');
  ok(RegexRule.translatePattern('\\x{1F600}').source === '\\uD83D\\uDE00',
    '超 BMP 码点 → UTF-16 代理对', RegexRule.translatePattern('\\x{1F600}').source);
  // 非法十六进制不翻译，模式原样保留（JS 非 unicode 模式下 `\x{zz}` 退化为字面 `x{zz}`，
  // 语义与 Java 的「编译报错」不同，但原模式本身就是非法 Java 正则，不做静默改写）
  const bad = RegexRule.translatePattern('\\x{zz}');
  ok(bad.source === '\\x{zz}', '非法十六进制原样保留、不翻译', bad.source);
  ok(bad.issues.some((s) => s.indexOf('不是合法十六进制') >= 0), '非法十六进制有 issue 标注', bad.issues);
  ok(RegexRule.translatePattern('\\x{1234567}').source === '\\x{1234567}', '超 6 位十六进制不翻译');

  // 真实语料规则：之前整条降级，现在可编译
  const real = '(?:[（）\\x{0028}-\\x{052f}\\x{2000}-\\x{4dff}\\x{ac00}-\\x{ffe0}乄卍卐壹贰叁]{4,}|[三③])';
  ok(RegexRule.translatePattern(real).valid === true, '语料中的 \\x{} 净化规则可编译');

  // 中段内联标志：Java 可在任意位置，JS 直接语法错
  const mid = RegexRule.translatePattern('.*：(?i)(\\d+).*');
  ok(mid.valid === true, '中段 (?i) 可编译');
  ok(mid.flags.indexOf('i') >= 0, '中段 (?i) 提升为全局 flag', mid.flags);
  ok(mid.source.indexOf('(?i)') < 0, '中段 (?i) 已从模式里剥掉', mid.source);
  const mixed = RegexRule.translatePattern('a(?i)b(?s)c');
  ok(mixed.valid === true && mixed.flags.indexOf('i') >= 0 && mixed.flags.indexOf('s') >= 0,
    '中段多标志合并', mixed.flags);

  // 开头标志不受影响（原有行为）
  const head = RegexRule.translatePattern('(?i)abc');
  ok(head.valid === true && head.source === 'abc' && head.flags === 'i', '开头 (?i) 行为不变');

  // 占有量词：故意不翻译（改写会偏移 $N 编号），保持编译失败 → 字面兜底
  ok(RegexRule.translatePattern('[。！？]++').valid === false,
    '占有量词保持编译失败（不静默改替换串编号）');
  ok(RegexRule.translatePattern('(a|aa)++').valid === false, '组占有量词同样保持失败');
}

/* ═══════════ [C] 审计口径：`##` 段 / Tailwind / 无前缀 JSONPath ═══════════ */
console.log('\n[C] 审计口径（引擎实测为准）');
{
  // `##` 段内的 | / || 属正则语义，不是元素级组合符
  const a = analyzer('<html><body><div id="details">更新时间：2024 手机阅读</div></body></html>');
  const v = a.getString('id.details@text##.*更新时间：|\\|| |手机阅读.*');
  ok(v === '2024', '`##` 段含 | / || 的规则引擎正常求值', v);

  // 非法 `##` 正则 → 退化为字面串替换（legado 兜底），不抛不吞
  const b = analyzer('<html><body><div id="x">前言+笔趣阁+ m.biqugev.com}}尾</div></body></html>');
  const v2 = b.getString('id.x@text##+笔趣阁+ m.biqugev.com}}');
  ok(v2 === '前言尾', '非法正则退化为字面替换', v2);

  // Tailwind 编译产物：`class. ` 点后带空格
  const c = analyzer('<html><body><div class="Gap_size-4s__F67Nf Gap_direction-x__RsHk8">TW</div></body></html>');
  const v3 = c.getString('class. Gap_size-4s__F67Nf Gap_direction-x__RsHk8@text');
  ok(v3 === 'TW', 'Tailwind `class. `（点后空格）引擎正常取值', v3);

  // 无前缀 JSONPath：内容是 JSON 时走 Json 模式
  const json = '{"themeList":[{"themeName":"玄幻","statusValue":1}],"authors":[{"name":"张三"}],'
    + '"results":{"list":[{"id":1}]},"categoryNames":[{"className":"A"}],"category_tag":{"x":{"y":"Z"}}}';
  const d = new AnalyzeRule(new SyncJsEvaluator(false));
  d.setContent(json, 'https://x.com/1');
  ok(d.getString('themeList..themeName') === '玄幻', 'themeList..themeName 正常');
  ok(d.getString('authors..name') === '张三', 'authors..name 正常');
  ok(d.getString('categoryNames.[*].className') === 'A', 'categoryNames.[*].className 正常');
  ok(d.getString('category_tag.*.*') === 'Z', 'category_tag.*.* 正常');

  // 模板串 `{{}}` 正常（审计曾误判）。
  // 规则里的 `\n` 是字面反斜杠+n（书源就是这么写的），引擎按字面保留，不做转义。
  const e = new AnalyzeRule(new SyncJsEvaluator(false));
  e.setContent('{"updated":"2024","cat":"玄幻","zt":"连载"}', 'https://x.com/1');
  const tpl = e.getString('{{$.updated}}\\n{{$.cat}}\\n{{$.zt}}');
  ok(tpl === '2024\\n玄幻\\n连载', '`{{}}` 模板串按字面拼接', tpl);
  const tplNl = e.getString('{{$.updated}}\n{{$.cat}}\n{{$.zt}}');
  ok(tplNl === '2024\n玄幻\n连载', '`{{}}` 模板串含真换行时正常', tplNl);
}

report('`##` 守卫键 / 正则风险 / 审计口径');
