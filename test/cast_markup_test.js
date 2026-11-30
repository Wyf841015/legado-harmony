/**
 * 多角色朗读纯逻辑单测（core/CastMarkup.ets）。
 *
 * 覆盖两块最容易错、又最难在真机看出来的逻辑：
 *   ① 引号扫描与序号口径（一个残缺引号就会让后面所有分配错位）
 *   ② 标记注入的边界（越界序号、名字非法、同一句重复分配、重复调用幂等）
 *   ③ 按角色取音色的三级回退（完整身份 → 同名任意池 → 默认音色）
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

const M = loadEts(path.join(ETS, 'core/CastMarkup.ets'));
const CS = loadEts(path.join(ETS, 'core/CastSyntax.ets'));
const CRA = loadEts(path.join(ETS, 'core/ChapterRoleAssignment.ets'));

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

const cfg = new CS.CastSyntaxConfig();

function assign(ordinal, name, pool) {
  const a = new CRA.ChapterRoleAssignment();
  a.bookUrl = 'https://x/book';
  a.chapterIndex = 3;
  a.quoteOrdinal = ordinal;
  a.characterName = name;
  a.voicePoolLabel = pool;
  return a;
}

console.log('\n== 1. 引号扫描 ==');
{
  const spans = M.findQuoteSpans('他说：“来了。”她答：「走。」');
  // 这句里只有 1 对弯引号 + 1 对直角引号（注释早先写错成 3 对）
  ok('弯引号一对 + 直角引号一对', spans.length === 2, spans.length);
  ok('序号从 1 起且连续', spans[0].ordinal === 1 && spans[1].ordinal === 2,
    JSON.stringify(spans.map((s2) => s2.ordinal)));
  ok('区间包含引号本身',
    '他说：“来了。”'.substring(spans[0].start, spans[0].end) === '“来了。”',
    '他说：“来了。”'.substring(spans[0].start, spans[0].end));
  ok('直引号也认', M.findQuoteSpans('he said "hi" ok').length === 1);
  ok('单引号也认', M.findQuoteSpans("it's 'x' y").length >= 1);

  // 残缺引号不计入序号（关键：否则后面全部错位）
  const halfPair = M.findQuoteSpans('开头“有开无闭 然后「正常」');
  ok('残缺引号不计数', halfPair.length === 1 && halfPair[0].ordinal === 1,
    JSON.stringify(halfPair.map((s2) => s2.ordinal)));

  ok('无引号返回空', M.findQuoteSpans('没有引号的正文').length === 0);
  ok('空串返回空', M.findQuoteSpans('').length === 0);
}

console.log('\n== 2. 标记注入 ==');
{
  const content = '张三说：“来了。”李四答：「走了。」';
  const r1 = M.injectRoleMarkers(content, [assign(1, '张三', '男青年')], cfg);
  ok('第 1 句注入', r1.text.indexOf('<<张三（男青年）>>“来了。”') >= 0, r1.text);
  ok('计数 1', r1.injected === 1 && r1.skipped === 0);

  const r2 = M.injectRoleMarkers(content, [assign(1, '张三', '男青年'), assign(2, '李四', '老者')], cfg);
  ok('两处都注入', r2.injected === 2, `${r2.injected}`);
  ok('顺序与正文一致',
    r2.text.indexOf('<<张三（男青年）>>') < r2.text.indexOf('<<李四（老者）>>'), r2.text);

  // 越界序号
  const r3 = M.injectRoleMarkers(content, [assign(9, '王五', '')], cfg);
  ok('越界序号跳过', r3.injected === 0 && r3.skipped === 1);
  ok('越界不改正文', r3.text === content);

  // 名字非法
  const r4 = M.injectRoleMarkers(content, [assign(1, '张<三', '')], cfg);
  ok('非法名字跳过', r4.injected === 0 && r4.skipped === 1);

  // 同一句重复分配：后者覆盖
  const r5 = M.injectRoleMarkers(content, [assign(1, '甲', ''), assign(1, '乙', '')], cfg);
  ok('同一句只注入一处', r5.injected === 1, `${r5.injected}`);
  ok('后者覆盖前者', r5.text.indexOf('<<乙>>') >= 0 && r5.text.indexOf('<<甲>>') < 0, r5.text);

  // 幂等：对已注入的正文再注入一次不应叠加
  const again = M.injectRoleMarkers(r1.text, [assign(1, '张三', '男青年')], cfg);
  ok('重复注入幂等', again.text === r1.text, again.text);
  ok('幂等时不计注入', again.injected === 0, `${again.injected}`);

  // 无分配 / 无引号
  ok('无分配原样返回', M.injectRoleMarkers(content, [], cfg).text === content);
  const noQuote = '没有引号的正文';
  const r6 = M.injectRoleMarkers(noQuote, [assign(1, '张三', '')], cfg);
  ok('无引号时跳过', r6.text === noQuote && r6.skipped === 1);

  // 自定义符号
  const custom = new CS.CastSyntaxConfig('[[', ']]', '【', '】');
  const r7 = M.injectRoleMarkers(content, [assign(1, '张三', '男青年')], custom);
  ok('自定义符号注入', r7.text.indexOf('[[张三【男青年】]]“来了。”') >= 0, r7.text);
}

console.log('\n== 3. 按角色取音色 ==');
{
  const bindings = [
    new M.CastVoiceBinding('张三', '男青年', 'voice-1', ''),
    new M.CastVoiceBinding('张三', '老年', 'voice-2', ''),
    new M.CastVoiceBinding('李四', '男青年', '', ''),   // 建了角色但没选音色
  ];
  const p1 = M.resolveCastVoice(bindings, '张三', '男青年', 'narrator');
  ok('完整身份命中', p1.voiceId === 'voice-1' && p1.match === M.CastVoiceMatch.EXACT, p1.voiceId);
  const p2 = M.resolveCastVoice(bindings, '张三', '老年', 'narrator');
  ok('换池命中对应音色', p2.voiceId === 'voice-2' && p2.match === M.CastVoiceMatch.EXACT);
  const p3 = M.resolveCastVoice(bindings, '张三', '未知池', 'narrator');
  ok('池对不上 → 同名回退', p3.voiceId === 'voice-1' && p3.match === M.CastVoiceMatch.NAME);
  const p4 = M.resolveCastVoice(bindings, '李四', '男青年', 'narrator');
  ok('没绑音色的角色 → 默认音色', p4.voiceId === 'narrator' && p4.match === M.CastVoiceMatch.NONE);
  const p5 = M.resolveCastVoice(bindings, '王五', '', 'narrator');
  ok('没有这个角色 → 默认音色', p5.voiceId === 'narrator' && p5.match === M.CastVoiceMatch.NONE);
  const p6 = M.resolveCastVoice(bindings, '', '', 'narrator');
  ok('无角色名 → 默认音色', p6.voiceId === 'narrator');
  const p7 = M.resolveCastVoice([], '张三', '', 'narrator');
  ok('空绑定表 → 默认音色', p7.voiceId === 'narrator');
  ok('名字前后空白容忍',
    M.resolveCastVoice(bindings, '  张三  ', ' 男青年 ', 'narrator').voiceId === 'voice-1');
  ok('变声器一并带出', (() => {
    const b = [new M.CastVoiceBinding('甲', '', 'v', 'robot')];
    return M.resolveCastVoice(b, '甲', '', 'narrator').voiceEffect === 'robot';
  })());
}

console.log('\n== 4. 正则规则 → 分配 ==');
{
  const content = '张三说：“来了。”李四答：「走了。」旁白：“夜深了。”';
  const rules = [
    (() => { const r = new M.CastRuleSpec(); r.name = '张三'; r.pattern = '张三'; r.useRegex = false; r.poolLabel = '男青年'; r.order = 1; return r; })(),
    (() => { const r = new M.CastRuleSpec(); r.name = '李四'; r.pattern = '李四'; r.useRegex = false; r.poolLabel = '老者'; r.order = 2; return r; })(),
  ];
  const rows = M.assignRolesByRules(content, rules, 'https://x/book');
  ok('两条规则各命中一句', rows.length === 2, rows.length);
  ok('第一句归张三', rows[0].quoteOrdinal === 1 && rows[0].characterName === '张三'
    && rows[0].voicePoolLabel === '男青年', JSON.stringify(rows[0]));
  ok('第二句归李四', rows[1].quoteOrdinal === 2 && rows[1].characterName === '李四', JSON.stringify(rows[1]));
  ok('没命中的引号不产生分配', rows.every((r) => r.quoteOrdinal !== 3));

  // order 决定优先级：同一句都命中时取 order 小的
  const both = [
    (() => { const r = new M.CastRuleSpec(); r.name = '甲'; r.pattern = '说'; r.useRegex = false; r.order = 5; return r; })(),
    (() => { const r = new M.CastRuleSpec(); r.name = '乙'; r.pattern = '说'; r.useRegex = false; r.order = 1; return r; })(),
  ];
  const rows2 = M.assignRolesByRules(content, both, '');
  ok('order 小的优先', rows2[0].characterName === '乙', rows2[0].characterName);

  // 正则模式
  const regexRule = (() => {
    const r = new M.CastRuleSpec();
    r.name = '张三';
    r.pattern = '张三.{0,3}说';
    r.useRegex = true;
    return r;
  })();
  ok('正则命中', M.assignRolesByRules(content, [regexRule], '').length === 1);

  // 非法正则：退化成字面子串，不抛
  const badRegex = (() => {
    const r = new M.CastRuleSpec();
    r.name = '张三';
    r.pattern = '张(三';   // 非法
    r.useRegex = true;
    return r;
  })();
  ok('非法正则不抛且不命中', M.assignRolesByRules(content, [badRegex], '').length === 0);

  // scope / excludeScope
  const scoped = (() => {
    const r = new M.CastRuleSpec();
    r.name = '张三'; r.pattern = '张三'; r.useRegex = false;
    r.scope = 'book'; r.excludeScope = 'evil';
    return r;
  })();
  ok('scope 命中时生效', M.assignRolesByRules(content, [scoped], 'https://x/book').length === 1);
  ok('scope 不命中时跳过', M.assignRolesByRules(content, [scoped], 'https://other/y').length === 0);
  ok('excludeScope 生效',
    M.assignRolesByRules(content, [scoped], 'https://x/book/evil').length === 0);

  // 停用 / 无名字的规则
  const disabled = (() => { const r = new M.CastRuleSpec(); r.name = '张三'; r.pattern = '张三'; r.useRegex = false; r.enabled = false; return r; })();
  ok('停用规则不生效', M.assignRolesByRules(content, [disabled], '').length === 0);
  const noName = (() => { const r = new M.CastRuleSpec(); r.name = '  '; r.pattern = '张三'; r.useRegex = false; return r; })();
  ok('无角色名的规则不产生分配', M.assignRolesByRules(content, [noName], '').length === 0);
  ok('空规则表返回空', M.assignRolesByRules(content, [], '').length === 0);
  ok('空正文返回空', M.assignRolesByRules('', rules, '').length === 0);

  // 生成的分配能直接喂给注入
  const injected = M.injectRoleMarkers(content, rows, cfg);
  ok('规则分配可注入', injected.injected === 2
    && injected.text.indexOf('<<张三（男青年）>>“来了。”') >= 0, injected.text);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
