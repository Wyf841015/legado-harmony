/**
 * SpeechSplitter 断言测试 —— 用 ohos-typescript 把 .ets 转成 CommonJS 后真的跑一遍
 *
 * 运行：
 *   node test/readaloud_splitter_test.js
 *
 * 覆盖（对应任务验收项）：
 *   [1] 中文长句按句末标点切（。！？；）
 *   [2] 引号收尾归属本句（“…”” 不被甩到下一段）
 *   [3] 省略号 …/……/... 不拆
 *   [4] 数字小数点 / 英文缩写 / 字母.字母 不断句
 *   [5] 括号内不断句
 *   [6] 超长句降级到逗号/顿号、无标点时硬切（含最大字数）
 *   [7] 偏移量准确（text === content.substring(start, end)，且段间只隔空白）
 *   [8] 段落边界、空白 trim、空正文、代理对保护
 *
 * 不变式在 [0] 段统一校验：每个用例跑完都检查
 *   · text === content.substring(start, end)
 *   · index 连续、区间不重叠且单调递增
 *   · 相邻段之间只有空白字符（不丢字）
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 1. 迷你模块加载器（.ets → CommonJS） ═══════════ */

const cache = new Map();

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

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

const SPLITTER_FILE = path.join(ETS, 'readaloud', 'SpeechSplitter.ets');
const M = loadEts(SPLITTER_FILE);
const { SpeechSplitter, SpeechSegment, SpeechSplitterConfig } = M;

/* ═══════════ 2. 断言mini框架 ═══════════ */

let pass = 0;
let fail = 0;

function ok(cond, name) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  ✗ ' + name);
  }
}

function eq(actual, expected, name) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    pass++;
  } else {
    fail++;
    console.log(`  ✗ ${name}\n      实际: ${a}\n      期望: ${e}`);
  }
}

function texts(segs) {
  return segs.map((s) => s.text);
}

/* ═══════════ 3. 不变式校验（每个用例都跑） ═══════════ */

function isBlankOnly(s) {
  return s.trim().length === 0;
}

/**
 * 校验段列表对正文的不变式；返回 true 表示全部成立。
 * 任一不成立都记一条失败断言（便于一眼看出是哪个用例）。
 */
function checkInvariants(content, segs, label) {
  let allOk = true;
  // ① text 与区间自洽
  for (let i = 0; i < segs.length; i++) {
    const s = segs[i];
    if (content.substring(s.start, s.end) !== s.text) {
      allOk = false;
      ok(false, `${label}: text 与 [start,end) 不自洽 @#${i} (${s.start},${s.end})`);
    }
    if (s.index !== i) {
      allOk = false;
      ok(false, `${label}: index 不连续 @#${i} 实际 ${s.index}`);
    }
    if (s.end <= s.start) {
      allOk = false;
      ok(false, `${label}: 空区间 @#${i}`);
    }
    if (s.text.trim().length === 0) {
      allOk = false;
      ok(false, `${label}: 输出了纯空白段 @#${i}`);
    }
  }
  // ② 区间单调不重叠
  for (let i = 1; i < segs.length; i++) {
    if (segs[i].start < segs[i - 1].end) {
      allOk = false;
      ok(false, `${label}: 区间重叠 #${i - 1}/${i}`);
    }
  }
  // ③ 段间只会隔空白（不丢字）
  let cursor = 0;
  for (let i = 0; i < segs.length; i++) {
    const gap = content.substring(cursor, segs[i].start);
    if (!isBlankOnly(gap)) {
      allOk = false;
      ok(false, `${label}: 段间丢了非空白字符 ${JSON.stringify(gap)} @#${i}`);
    }
    cursor = segs[i].end;
  }
  const tail = content.substring(cursor);
  if (!isBlankOnly(tail)) {
    allOk = false;
    ok(false, `${label}: 正文结尾丢字 ${JSON.stringify(tail)}`);
  }
  if (allOk) {
    pass++;
  }
  return allOk;
}

/** 切分 + 自动跑不变式 */
function split(content, config) {
  const segs = SpeechSplitter.split(content, config);
  checkInvariants(content, segs, JSON.stringify(content.slice(0, 24)));
  return segs;
}

function cfg(soft, hard) {
  const c = new SpeechSplitterConfig();
  c.maxSegmentLength = soft;
  if (hard !== undefined) {
    c.hardCutLength = hard;
  }
  return c;
}

/* ═══════════════════════ 用例 ═══════════════════════ */

function main() {
  console.log('\n[1] 中文句末标点切分');
  {
    eq(texts(split('今天天气很好。我们去公园吧！')), ['今天天气很好。', '我们去公园吧！'],
      '句号 + 感叹号各成一段');
    eq(texts(split('第一句；第二句；第三句。')), ['第一句；', '第二句；', '第三句。'],
      '分号也是句末标点');
    eq(texts(split('真的吗？！不可能。')), ['真的吗？！', '不可能。'],
      '？！ 连写合并成一处切点');
    eq(texts(split('太好了！！！')), ['太好了！！！'], '连续感叹号不拆');
    eq(texts(split('苹果、香蕉、橘子。')), ['苹果、香蕉、橘子。'], '顿号不切句（不是句末标点）');
    eq(texts(split('他走了')), ['他走了'], '无句末标点 → 整段');
    eq(texts(split('这是全角．句点。')), ['这是全角．', '句点。'], '全角句点 ． 也切');
    eq(split('').length, 0, '空正文 → 无段');
    eq(split('   \n\t  ').length, 0, '纯空白正文 → 无段');
    eq(texts(split('  你好。 世界。  ')), ['你好。', '世界。'], '首尾空白被 trim');
    const seg0 = split('  你好。世界。')[0];
    eq([seg0.start, seg0.end], [2, 5], 'trim 后偏移量仍然精确');
  }

  console.log('\n[2] 引号收尾归属本句');
  {
    eq(texts(split('他说：“你好。”他走了。')), ['他说：“你好。”', '他走了。'],
      '右引号跟着句号留在本段');
    eq(texts(split('“走吧。”她说。')), ['“走吧。”', '她说。'], '引号句独立成段');
    eq(texts(split('「早」『好』。接着。')), ['「早」『好』。', '接着。'], '角括号文本不额外切');
    eq(texts(split('“他说：‘好。’然后走了。”后来。')),
      ['“他说：‘好。’', '然后走了。”', '后来。'], '嵌套引号：每处句号都切且右引号不脱离');
    eq(texts(split('她喊道“别动！”然后跑。')), ['她喊道“别动！”', '然后跑。'],
      '感叹号 + 右引号成段');
  }

  console.log('\n[3] 省略号不拆');
  {
    eq(texts(split('他犹豫了一下……然后走了。')), ['他犹豫了一下……', '然后走了。'],
      '…… 只在串结束后切一刀');
    eq(texts(split('等等…好吧。')), ['等等…', '好吧。'], '单个 … 也是句末');
    eq(texts(split('他慢慢地说...我不同意。')), ['他慢慢地说...', '我不同意。'],
      'ASCII ... 整体作为一个句末');
    eq(texts(split('嗯…？什么。')), ['嗯…？', '什么。'], '… 与 ？ 相邻合并');
    eq(SPLITTER_PROBE('a…b'), 2, 'sentenceTerminatorEnd 在 … 上返回串结束位置');
  }

  console.log('\n[4] 数字 / 英文缩写 / 域名 不断句');
  {
    eq(texts(split('圆周率是 3.14。记住它。')), ['圆周率是 3.14。', '记住它。'],
      '小数点不断句');
    eq(texts(split('版本 v1.2.3 发布了。快看。')), ['版本 v1.2.3 发布了。', '快看。'],
      '多段版本号不断句');
    eq(texts(split('Mr. Smith 来了。Dr. Wang 也在。')),
      ['Mr. Smith 来了。', 'Dr. Wang 也在。'], 'Mr./Dr. 缩写不断句');
    eq(texts(split('J. K. Rowling wrote it. Nice.')),
      ['J. K. Rowling wrote it.', 'Nice.'], '单大写字母缩写（人名首字母）不断句');
    eq(texts(split('等等, etc. 这些词后面不断。下一句。')),
      ['等等, etc. 这些词后面不断。', '下一句。'], 'etc. 不断句');
    eq(texts(split('访问 example.com 看看。很好。')),
      ['访问 example.com 看看。', '很好。'], '字母.字母（域名）不断句');
    eq(texts(split('He left. Then he came back.')),
      ['He left.', 'Then he came back.'], '英文句号正常切');
    eq(texts(split('Are you ok? I am fine.')),
      ['Are you ok?', 'I am fine.'], '英文问号正常切');
    eq(texts(split('见 http://a.com/x?page=2 页面。结束。')),
      ['见 http://a.com/x?page=2 页面。', '结束。'], '网址查询串里的 ? 不切');
    eq(texts(split('时间是 2026-11-27 那天。记住。')),
      ['时间是 2026-11-27 那天。', '记住。'], '日期连字符不干扰切句');
  }

  console.log('\n[5] 括号内不断句');
  {
    eq(texts(split('他说（这是真的。别怀疑）然后走了。后面。')),
      ['他说（这是真的。别怀疑）然后走了。', '后面。'], '圆括号内的句号不断句');
    eq(texts(split('（完）。下一句。')), ['（完）。', '下一句。'], '括号闭合后的句号正常切');
    eq(texts(split('前文【注：这里。还有这里】收尾。结束。')),
      ['前文【注：这里。还有这里】收尾。', '结束。'], '方括号同样保护');
    eq(texts(split('他说 (really. sure) 好。下一句。')),
      ['他说 (really. sure) 好。', '下一句。'], '半角括号同样保护');
    eq(texts(split('《书名。带句号》之后。结束。')),
      ['《书名。带句号》之后。', '结束。'], '书名号内不断句');
  }

  console.log('\n[6] 超长句降级 / 硬切');
  {
    // 一条长句（>20 字，多处逗号），软上限 20：应在逗号处降级切
    const long = '这是一段很长的句子，用逗号隔开很多部分，读起来需要停顿，否则一口气念不完，'
      + '而且中间没有任何句末标点，只能靠次级断点来降级切分。';
    const segs = split(long, cfg(20));
    ok(segs.length >= 4, '超长句被降级切成多段: ' + segs.length);
    ok(segs.every((s) => s.end - s.start <= 20), '每段都不超过软上限');
    ok(segs.slice(0, -1).every((s) => '，、：,:'.indexOf(s.text.slice(-1)) >= 0),
      '除最后一段外都以次级标点结尾（标点保留在左段）');
    eq(segs[segs.length - 1].text.slice(-1), '。', '最后一段保留句号');

    // 完全没有标点的长串：硬切
    const noPunct = '啊'.repeat(95);
    const hard = split(noPunct, cfg(20, 20));
    eq(hard.length, 5, '95 字无标点 → 硬切成 5 段');
    ok(hard.every((s) => s.end - s.start <= 20), '硬切每段都不超过硬上限');
    eq(hard.map((s) => s.text.length).reduce((a, b) => a + b, 0), 95, '硬切不丢字');

    // 软上限 <= 0 关闭降级
    const off = split(noPunct, cfg(0));
    eq(off.length, 1, '软上限 <= 0 时不做降级');
    eq(off[0].text.length, 95, '整段照出');

    // 硬上限小于软上限：硬切更碎（最后一段仍允许 ≤ 软上限，硬切只是「找不到断点」时的粒度）
    const tighter = split(noPunct, cfg(30, 10));
    ok(tighter.length > hard.length, `硬上限调小 → 段数变多: ${tighter.length} > ${hard.length}`);
    ok(tighter.every((s) => s.end - s.start <= 30), '仍受软上限约束');
    eq(tighter.map((s) => s.text.length).reduce((a, b) => a + b, 0), 95, '硬切不丢字');

    // 有句末标点的长段：先按句切，再对超长句降级
    const mixed = '短句。' + '这一句特别长，'.repeat(6) + '结束。';
    const mixedSegs = split(mixed, cfg(24));
    eq(mixedSegs[0].text, '短句。', '首段仍是正常短句');
    ok(mixedSegs.every((s) => s.end - s.start <= 24), '混合文本每段都受限');

    // config.effectiveHardCut 回落
    const c = new SpeechSplitterConfig();
    c.maxSegmentLength = 50;
    c.hardCutLength = 0;
    eq(c.effectiveHardCut(), 50, 'hardCutLength <= 0 回落软上限');
  }

  console.log('\n[7] 偏移量 / 段落 / 代理对');
  {
    const content = '第一段第一句。第一段第二句。\n第二段只有一句。\n\n第三段。';
    const segs = split(content);
    eq(texts(segs), ['第一段第一句。', '第一段第二句。', '第二段只有一句。', '第三段。'],
      '按段落 + 句末切分');
    eq(segs[1].start, content.indexOf('第一段第二句'), '第二段起点偏移精确');
    eq(segs[2].start, content.indexOf('第二段只有一句'), '跨段落偏移精确（含换行）');
    ok(segs.every((s) => content.substring(s.start, s.end) === s.text), '全部段可原位还原');
    eq(segs.map((s) => s.index), [0, 1, 2, 3], 'index 从 0 连续');

    // 代理对（emoji）保护：硬切不能切在两个码元中间
    const emoji = 'a' + '😀'.repeat(10);
    const emojiSegs = split(emoji, cfg(3, 3));
    ok(emojiSegs.length > 1, 'emoji 长串被切');
    const broken = emojiSegs.some((s, idx) => {
      const first = s.text.charCodeAt(0);
      return idx > 0 && first >= 0xdc00 && first <= 0xdfff;
    });
    eq(broken, false, '没有以「半个 emoji」开头的段');
    eq(emojiSegs.map((s) => s.text).join(''), emoji, 'emoji 拼回来与原文一致');

    // trim 段落缩进
    const indented = '　　（首行缩进）正文一句。下一句。';
    const indSegs = split(indented);
    eq(indSegs[0].text, '（首行缩进）正文一句。', '全角缩进空白被 trim');
    eq(indSegs[0].start, 2, '缩进 2 个全角空格 → 起点 2');

    // 段落只有空白行不影响
    const gaps = '甲。\n   \n乙。';
    eq(texts(split(gaps)), ['甲。', '乙。'], '空白行不产生段');
  }

  console.log('\n[8] 辅助 API / 默认值');
  {
    const c = new SpeechSplitterConfig();
    eq([c.maxSegmentLength, c.hardCutLength], [120, 120], '默认阈值 120/120');
    const cc = c.clone();
    cc.maxSegmentLength = 10;
    eq(c.maxSegmentLength, 120, 'clone 不影响原对象');

    eq(SpeechSplitter.isSentenceEndChar('。'), true, '。 是句末标点');
    eq(SpeechSplitter.isSentenceEndChar('.'), true, '. 是句末标点');
    eq(SpeechSplitter.isSentenceEndChar('，'), false, '， 不是句末标点');
    eq(SpeechSplitter.isSecondaryBreak('，'), true, '， 是次级断点');
    eq(SpeechSplitter.isSecondaryBreak('、'), true, '、 是次级断点');
    eq(SpeechSplitter.isSecondaryBreak('。'), false, '。 不是次级断点');
    eq(SpeechSplitter.bracketCloserOf('（'), '）', '（ 的对子是 ）');
    eq(SpeechSplitter.bracketCloserOf('【'), '】', '【 的对子是 】');
    eq(SpeechSplitter.bracketCloserOf('”'), '', '右引号不是括号左半');
    eq(SPLITTER_PROBE('你好。世界。'), 3, '句号结束位置 = 标点后一位');
    eq(SPLITTER_PROBE('3.14 好的。'), 8, '小数点被跳过，句号才切');
    eq(SpeechSplitter.hardCutEnd('abcdef', 0, 3), 3, 'hardCutEnd 正常硬切');
    eq(SpeechSplitter.hardCutEnd('abcdef', 4, 10), 6, 'hardCutEnd 不越界');

    const seg = new SpeechSegment('你好。', 10, 13, 2);
    eq(seg.length(), 3, 'SpeechSegment.length 等于区间宽度');
    eq(seg.isBlank(), false, 'SpeechSegment.isBlank');
    eq(new SpeechSegment('   ', 0, 3, 0).isBlank(), true, '纯空白段 isBlank');
    ok(seg.describe().indexOf('#2') === 0, 'describe 带序号');
  }

  console.log('\n[9] 真实章节片段（综合）');
  {
    const chapter = '　　第一章　风起\n\n'
      + '　　“你确定要这么做吗？”李三问道，声音里带着一丝犹豫。\n'
      + '　　“确定。”他回答得很干脆，3.5 秒的沉默之后又补了一句，“Mr. Wang 教过我，做事不要拖泥带水。”\n'
      + '　　李三叹了口气（他其实早就知道答案。只是不甘心罢了），转身走向门口……\n'
      + '　　门开了。风灌进来。';
    const segs = split(chapter);
    ok(segs.length >= 8, '综合章节切成 8 段以上: ' + segs.length);
    eq(segs[0].text, '第一章　风起', '标题行独立成段');
    ok(texts(segs).indexOf('“确定。”') >= 0, '“确定。” 独立成段');
    ok(segs.some((s) => s.text.indexOf('3.5 秒') >= 0 && s.text.slice(-1) === '”'),
      '含小数点的长句仍以右引号收尾');
    ok(!segs.some((s) => s.text.indexOf('他其实早就知道答案') === 0),
      '括号内没有被切开（不存在以括号内文字开头的段）');
    ok(segs.some((s) => s.text.indexOf('转身走向门口……') >= 0), '省略号在该段末尾');
    eq(segs[segs.length - 1].text, '风灌进来。', '最后一句是「风灌进来。」');
    // 全段拼接 == 原文（空白被压缩也不丢非空白字符）
    const stripBlank = (s) => s.replace(/\s+/g, '');
    eq(stripBlank(segs.map((s) => s.text).join('')), stripBlank(chapter),
      '去空白后段落拼接 == 原文（零丢字）');
  }

  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}

/** 探测 sentenceTerminatorEnd：找到第一个返回非 -1 的位置 */
function SPLITTER_PROBE(text) {
  for (let i = 0; i < text.length; i++) {
    const e = SpeechSplitter.sentenceTerminatorEnd(text, i);
    if (e >= 0) {
      return e;
    }
  }
  return -1;
}

main();
