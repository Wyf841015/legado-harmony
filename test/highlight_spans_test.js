/**
 * 正文高亮切段单测（core/HighlightSpans.ets）。
 *
 * 这段逻辑决定「正文里哪些字被染成什么样式」。错法的表现很隐蔽：
 * 高亮漂移一位、重叠规则吃掉半句、坏正则让整段空白 —— 都可能不报错，所以全量单测。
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

const H = loadEts(path.join(ETS, 'core/HighlightSpans.ets'));
const HR = loadEts(path.join(ETS, 'core/HighlightRule.ets'));

let pass = 0;
let fail = 0;
const ok = (n, c, x) => {
  if (c) {
    pass++;
    console.log(`  ✓ ${n}`);
  } else {
    fail++;
    console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`);
  }
};

function rule(pattern, opts) {
  const r = new HR.HighlightRule();
  r.pattern = pattern;
  const o = opts || {};
  if (o.enabled !== undefined) r.enabled = o.enabled;
  if (o.target !== undefined) r.targetScope = o.target;
  if (o.textColor !== undefined) r.textColor = o.textColor;
  if (o.bgColor !== undefined) r.bgColor = o.bgColor;
  if (o.weight !== undefined) r.fontWeight = o.weight;
  if (o.italic !== undefined) r.isItalic = o.italic;
  return r;
}

const join = (spans) => spans.map((s) => s.text).join('');

console.log('\n== 1. 单条规则 ==');
{
  const text = '张三说：“来了。”';
  const spans = H.splitByHighlightRules(text, [rule('来了')], false);
  ok('切成 3 段', spans.length === 3, spans.length);
  ok('拼接还原原文', join(spans) === text, join(spans));
  ok('中间段是命中段', spans[1].plain() === false && spans[1].text === '来了');
  ok('命中段带规则下标', spans[1].ruleIndex === 0);
  ok('两侧是普通段', spans[0].plain() && spans[2].plain());
  ok('无命中时单段', H.splitByHighlightRules(text, [rule('没有的词')], false).length === 1);
  ok('空规则表单段', H.splitByHighlightRules(text, [], false).length === 1);
  ok('空文本单段', H.splitByHighlightRules('', [rule('来')], false).length === 1);
}

console.log('\n== 2. 多处命中 ==');
{
  const text = '甲来了，乙也来了。';
  const spans = H.splitByHighlightRules(text, [rule('来了')], false);
  ok('两个命中段', spans.filter((s) => !s.plain()).length === 2, spans.length);
  ok('拼接还原原文', join(spans) === text);
  ok('命中文字正确',
    spans.filter((s) => !s.plain()).every((s) => s.text === '来了'));
}

console.log('\n== 3. 重叠与优先级 ==');
{
  const text = 'ABCDEF';
  // 规则 0 匹配 BCD，规则 1 匹配 CDEF —— 先到者胜，**后者的整段命中被丢弃**
  // （不切半着色：否则「张三」+「张三说」两规则会让「说」单独变色，看起来像 bug）
  const spans = H.splitByHighlightRules(text, [rule('BCD'), rule('CDEF')], false);
  ok('拼接还原原文', join(spans) === text, join(spans));
  ok('重叠的后者整体丢弃',
    spans.filter((s) => !s.plain()).length === 1, JSON.stringify(spans.map((s) => [s.text, s.ruleIndex])));
  ok('保留规则 0 的命中', spans.some((s) => s.text === 'BCD' && s.ruleIndex === 0));
  ok('规则 1 的整段不进结果', spans.every((s) => s.ruleIndex !== 1),
    JSON.stringify(spans.map((s) => [s.text, s.ruleIndex])));
  ok('被丢弃的文字仍是普通段', spans.some((s) => s.text === 'EF' && s.plain()));

  // 同起点：规则下标小的胜出
  const same = H.splitByHighlightRules('XYZ', [rule('XY'), rule('XYZ')], false);
  ok('同起点取下标小的', same.some((s) => s.text === 'XY' && s.ruleIndex === 0), JSON.stringify(same));
}

console.log('\n== 4. 作用范围 ==');
{
  const body = rule('张三', { target: HR.HIGHLIGHT_TARGET_BODY });
  const title = rule('张三', { target: HR.HIGHLIGHT_TARGET_TITLE });
  const all = rule('张三', { target: HR.HIGHLIGHT_TARGET_ALL });
  ok('正文规则在正文行生效', H.hasHighlight('张三说', [body], false) === true);
  ok('正文规则在标题行不生效', H.hasHighlight('张三说', [body], true) === false);
  ok('标题规则在标题行生效', H.hasHighlight('张三说', [title], true) === true);
  ok('标题规则在正文行不生效', H.hasHighlight('张三说', [title], false) === false);
  ok('ALL 两处都生效',
    H.hasHighlight('张三说', [all], true) && H.hasHighlight('张三说', [all], false));
  ok('ruleAppliesToLine 停用即拒绝',
    H.ruleAppliesToLine(rule('x', { enabled: false }), false) === false);
}

console.log('\n== 5. 坏数据 ==');
{
  const text = '一段正文';
  ok('非法正则跳过（不抛）', H.splitByHighlightRules(text, [rule('[未闭合')], false).length === 1);
  ok('非法正则不影响其它规则',
    H.splitByHighlightRules('一段正文', [rule('[未闭合'), rule('正文')], false).length === 2);
  ok('空 pattern 跳过', H.splitByHighlightRules(text, [rule('')], false).length === 1);
  // 零宽匹配不能死循环
  const zero = H.splitByHighlightRules('abc', [rule('(?=b)')], false);
  ok('零宽匹配不死循环', zero.length >= 1, zero.length);
  ok('零宽不破坏原文', join(zero) === 'abc', join(zero));
  ok('停用规则不生效',
    H.splitByHighlightRules(text, [rule('正文', { enabled: false })], false).length === 1);
}

console.log('\n== 6. 可见装饰判断 ==');
{
  ok('纯文字色算可见', H.hasVisibleDecoration(rule('x', { textColor: 0xFFFF0000 })) === true);
  ok('纯底色算可见', H.hasVisibleDecoration(rule('x', { bgColor: 0xFFFFFF00 })) === true);
  ok('加粗算可见', H.hasVisibleDecoration(rule('x', { weight: 700 })) === true);
  ok('斜体算可见', H.hasVisibleDecoration(rule('x', { italic: true })) === true);
  ok('什么都没设 → 不可见', H.hasVisibleDecoration(rule('x')) === false);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
