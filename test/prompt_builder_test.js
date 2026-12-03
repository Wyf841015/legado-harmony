/**
 * PromptBuilder 断言测试 —— 用 ohos-typescript 把 .ets 转成 CommonJS 后真的跑一遍
 *
 * 运行：
 *   node test/prompt_builder_test.js
 *
 * 为什么这样测（见 docs/UI-layer-verification-limits.md）：
 *   `.compiler` 只能证明「类型对」，证明不了「预算算得对、截断顺序对」。
 *   PromptBuilder 是零 import 的纯逻辑模块，可以直接转译执行，断言真值。
 *
 * 被测对象：entry/src/main/ets/ai/PromptBuilder.ets（真实源码，无 stub）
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

function resolveEts(fromFile, spec) {
  if (!spec.startsWith('.')) {
    return null;
  }
  const abs = path.resolve(path.dirname(fromFile), spec);
  return abs.endsWith('.ets') ? abs : abs + '.ets';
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
    const target = resolveEts(file, spec);
    if (target === null) {
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

/* ═══════════ 2. 断言框架 ═══════════ */
let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' +
      (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}

function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

function le(actual, bound, label) {
  ok(actual <= bound, label, `期望 ≤ ${bound}，实际 ${actual}`);
}

function assert(cond, label, extra) {
  ok(cond, label, extra);
}

/* ═══════════ 3. 载入被测模块 ═══════════ */

const PB_FILE = path.join(ETS, 'ai/PromptBuilder.ets');
const M = loadEts(PB_FILE);
const {
  PromptBuilder, PromptVars, PromptBudget, PromptBuildRequest, PromptBuildResult,
  PromptMessage, ChatRole, chatRoleFrom,
  CONTENT_SLOT, TRUNCATION_MARKER, TOKENS_PER_MESSAGE_OVERHEAD,
  KNOWN_PLACEHOLDERS, PLACEHOLDER_CONTENT, PLACEHOLDER_QUESTION,
} = M;

console.log('载入模块：PromptBuilder ' + (typeof PromptBuilder === 'function' ? 'OK' : 'FAIL') +
  ' / PromptVars ' + (typeof PromptVars === 'function' ? 'OK' : 'FAIL'));

/* ═══════════ 工具 ═══════════ */

/** n 个汉字（每个 1 token） */
function cjk(n, ch) {
  return (ch || '字').repeat(n);
}

/** n 个拉丁字符（每 4 个 1 token） */
function latin(n) {
  return 'a'.repeat(n);
}

/** 构造一条历史消息 */
function hist(role, content) {
  return new PromptMessage(role, content);
}

function budgetOf(maxPromptTokens, extra) {
  const b = new PromptBudget();
  b.maxPromptTokens = maxPromptTokens;
  if (extra) {
    Object.assign(b, extra);
  }
  return b;
}

/** 跑一次 assemble，返回结果 */
function runAssemble(opts) {
  const req = new PromptBuildRequest();
  req.template = opts.template;
  req.vars = opts.vars;
  req.history = opts.history || [];
  req.systemPrompt = opts.systemPrompt || '';
  req.budget = budgetOf(opts.maxPromptTokens, opts.budgetExtra);
  return PromptBuilder.assemble(req);
}

async function main() {

/* ═══════════════════════ 测试 1：token 估算 ═══════════════════════ */
console.log('\n[1] token 估算：中文 1 字 1 token / 英文 4 字 1 token');
{
  eq(PromptBuilder.estimateTokens(''), 0, '空串 0 token');
  eq(PromptBuilder.estimateTokens('你'), 1, '单个汉字 1 token');
  eq(PromptBuilder.estimateTokens('你好世界'), 4, '四个汉字 4 token');
  eq(PromptBuilder.estimateTokens('abcd'), 1, '4 个拉丁字符 1 token');
  eq(PromptBuilder.estimateTokens('abcde'), 2, '5 个拉丁字符向上取整 2 token');
  eq(PromptBuilder.estimateTokens('abcdefgh'), 2, '8 个拉丁字符 2 token');
  eq(PromptBuilder.estimateTokens('你好abc'), 3, '2 汉字 + 3 拉丁 = ceil(2.75) = 3');
  eq(PromptBuilder.estimateTokens('你好abcd'), 3, '2 汉字 + 4 拉丁 = 3');
  eq(PromptBuilder.estimateTokens('，'), 1, '中文逗号（U+FF0C 全角）算 1 token');
  eq(PromptBuilder.estimateTokens('，。！'), 3, '三个全角标点 3 token');
  eq(PromptBuilder.estimateTokens('。'), 1, '句号（U+3002 CJK 标点）1 token');
  eq(PromptBuilder.estimateTokens('\n'), 1, '单个换行 ceil(0.25) = 1');
  eq(PromptBuilder.estimateTokens('\n\n\n\n'), 1, '四个换行 1 token');
  // 混排逐项核对：'中文 mixed 混排测试 ab' = 6 汉字 + 9 个非 CJK 码元 → ceil(6 + 9/4) = 9
  const mixed = '中文 mixed 混排测试 ab';
  eq(PromptBuilder.estimateTokens(mixed), 9, '混排：6 汉字 + 9 半角 = ceil(6 + 2.25) = 9');
  ok(PromptBuilder.estimateTokens(mixed) >= 6, '混排 token 不小于汉字数');
  ok(PromptBuilder.estimateTokens(mixed) <= mixed.length, '混排 token 不超过码元数');

  // 中日韩范围判定
  eq(PromptBuilder.isCjkCode(0x4e00), true, 'U+4E00 汉字');
  eq(PromptBuilder.isCjkCode(0x9fff), true, 'U+9FFF 汉字上界');
  eq(PromptBuilder.isCjkCode(0x3400), true, 'U+3400 扩展 A');
  eq(PromptBuilder.isCjkCode(0x3042), true, 'U+3042 平假名');
  eq(PromptBuilder.isCjkCode(0xff21), true, 'U+FF21 全角 A');
  eq(PromptBuilder.isCjkCode(0x0041), false, 'U+0041 半角 A 不算 CJK');
  eq(PromptBuilder.isCjkCode(0x0020), false, '空格不算 CJK');
  eq(PromptBuilder.isCjkCode(0x0e01), false, '泰文不算 CJK');
}

/* ═══════════════════════ 测试 2：消息 token（含固定开销） ═══════════════════════ */
console.log('\n[2] 消息级 token：内容 + 固定开销');
{
  eq(TOKENS_PER_MESSAGE_OVERHEAD, 4, '每条消息固定开销 4');
  eq(PromptBuilder.estimateMessageTokens(hist(ChatRole.USER, '')), 4, '空内容消息 = 4');
  eq(PromptBuilder.estimateMessageTokens(hist(ChatRole.USER, '你好')), 6, '2 字消息 = 2 + 4');
  const list = [
    hist(ChatRole.SYSTEM, 'abc'), // 1 + 4
    hist(ChatRole.USER, '你好'),   // 2 + 4
    hist(ChatRole.ASSISTANT, ''),  // 0 + 4
  ];
  eq(PromptBuilder.estimateMessagesTokens(list), 15, '三条消息 = 5 + 6 + 4 = 15');
  eq(PromptBuilder.estimateMessagesTokens([]), 0, '空列表 0 token');
}

/* ═══════════════════════ 测试 3：truncateToTokens 精度 ═══════════════════════ */
console.log('\n[3] truncateToTokens：最大可行前缀');
{
  eq(PromptBuilder.truncateToTokens('', 10), '', '空串');
  eq(PromptBuilder.truncateToTokens('你好世界', 0), '', '预算 0 → 空串');
  eq(PromptBuilder.truncateToTokens('你好世界', -5), '', '负预算 → 空串');
  eq(PromptBuilder.truncateToTokens('你好世界', 2), '你好', '2 token → 2 个汉字');
  eq(PromptBuilder.truncateToTokens('你好世界', 100), '你好世界', '预算足够 → 原样');
  eq(PromptBuilder.truncateToTokens('abcdefgh', 1), 'abcd', '1 token → 4 个拉丁字符');
  eq(PromptBuilder.truncateToTokens('abcdefgh', 2), 'abcdefgh', '2 token → 全部 8 字符');
  eq(PromptBuilder.estimateTokens(PromptBuilder.truncateToTokens('你好世界', 3)), 3,
    '截断结果 token 数正好等于预算');
  le(PromptBuilder.estimateTokens(PromptBuilder.truncateToTokens(cjk(500), 137)), 137,
    '截断结果不超预算');
  ok(PromptBuilder.truncateToTokens(cjk(500), 137).length >= 136,
    '截断结果尽量贴近预算（≥136 字）', PromptBuilder.truncateToTokens(cjk(500), 137).length);

  // 代理对不切半
  const emoji = 'ab😀cd';
  const cut = PromptBuilder.truncateToTokens(emoji, 1); // 1 token = 4 码元，但第 4 位可能切在高位代理
  ok(cut.length <= 4, 'emoji 截断长度受限', cut.length);
  eq(PromptBuilder.safePrefix('ab😀cd', 3), 'ab', 'safePrefix 退掉半个代理对');
  eq(PromptBuilder.safePrefix('abcd', 2), 'ab', 'safePrefix 普通截断');
  eq(PromptBuilder.safePrefix('abc', 99), 'abc', 'safePrefix 超长回退到全长');
}

/* ═══════════════════════ 测试 4：占位符识别 ═══════════════════════ */
console.log('\n[4] 占位符：规范化 / 列举 / 判定');
{
  eq(PromptBuilder.normalizeName(' Content '), 'content', '去空白 + 小写');
  eq(PromptBuilder.normalizeName('Book_Name'), 'bookname', '去下划线');
  eq(PromptBuilder.normalizeName('book-name'), 'bookname', '去连字符');
  eq(PromptBuilder.normalizeName('QUESTION'), 'question', '大写转小写');

  const tpl = '《{{title}}》{{ content }}问：{{question}} 再问：{{Question}} 未知：{{fooBar}}';
  const names = PromptBuilder.listPlaceholders(tpl);
  eq(names.length, 4, '去重后 4 个占位符', names);
  eq(names[0], 'title', '第一个是 title');
  eq(names[1], 'content', '第二个是 content');
  eq(names[2], 'question', '第三个是 question');
  eq(names[3], 'foobar', '第四个是未知的 foobar');

  eq(PromptBuilder.hasPlaceholder(tpl, 'content'), true, 'hasPlaceholder content');
  eq(PromptBuilder.hasPlaceholder(tpl, 'Content'), true, 'hasPlaceholder 大小写无关');
  eq(PromptBuilder.hasPlaceholder(tpl, 'question'), true, 'hasPlaceholder question');
  eq(PromptBuilder.hasPlaceholder(tpl, 'author'), false, 'hasPlaceholder 缺失项 false');
  eq(PromptBuilder.hasPlaceholder(tpl, 'fooBar'), false, '未知占位符不算命中');
  eq(PromptBuilder.hasPlaceholder('{{text}}', 'content'), true, '别名 text 命中 content');
  eq(PromptBuilder.hasPlaceholder('{{ask}}', 'question'), true, '别名 ask 命中 question');
  eq(PromptBuilder.hasPlaceholder('{{Book}}', 'bookname'), true, '别名 book 命中 bookname');
  eq(PromptBuilder.hasPlaceholder('{{chapterTitle}}', 'chapter'), true, '别名 chapterTitle 命中 chapter');
  eq(PromptBuilder.isKnownPlaceholder('summary'), true, 'isKnownPlaceholder summary');
  eq(PromptBuilder.isKnownPlaceholder('nonsense'), false, 'isKnownPlaceholder 未知名 false');
  eq(PromptBuilder.canonicalName('TEXT'), 'content', 'canonicalName 别名归一');
  eq(PromptBuilder.canonicalName('unknown'), 'unknown', 'canonicalName 未知名原样');
  eq(KNOWN_PLACEHOLDERS.length, 8, '已知占位符 8 个');
}

/* ═══════════════════════ 测试 5：占位符替换 ═══════════════════════ */
console.log('\n[5] 占位符替换：全量 / 别名 / 缺失 / 未知 / 重复');
{
  const vars = new PromptVars();
  vars.content = '正文内容';
  vars.title = '书名';
  vars.author = '作者名';
  vars.chapter = '第 3 章';
  vars.question = '为什么？';
  vars.bookName = '书名别名';
  vars.summary = '前情';
  vars.instruction = '指令';

  eq(PromptBuilder.replacePlaceholders(
    '{{content}}|{{title}}|{{author}}|{{chapter}}|{{question}}', vars),
    '正文内容|书名|作者名|第 3 章|为什么？', '五个主占位符全替换');
  eq(PromptBuilder.replacePlaceholders('{{bookName}}', vars), '书名别名', '驼峰 bookName 命中');
  eq(PromptBuilder.replacePlaceholders('{{summary}}', vars), '前情', 'summary 命中');
  eq(PromptBuilder.replacePlaceholders('{{instruction}}', vars), '指令', 'instruction 命中');
  eq(PromptBuilder.replacePlaceholders('{{ content }}', vars), '正文内容', '占位符内空格');
  eq(PromptBuilder.replacePlaceholders('{{   content   }}', vars), '正文内容', '占位符内多空格');
  eq(PromptBuilder.replacePlaceholders('{{CONTENT}}', vars), '正文内容', '大写占位符');
  eq(PromptBuilder.replacePlaceholders('{{text}}', vars), '正文内容', '别名 text');
  eq(PromptBuilder.replacePlaceholders('{{ask}}', vars), '为什么？', '别名 ask');
  eq(PromptBuilder.replacePlaceholders('{{标题}}', vars), '{{标题}}', '非 ASCII 名字保持原样');
  eq(PromptBuilder.replacePlaceholders('{{fooBar}}', vars), '{{fooBar}}', '未知占位符原样保留');

  const partial = new PromptVars();
  partial.content = '只有正文';
  eq(PromptBuilder.replacePlaceholders('[{{title}}][{{author}}]', partial), '[][]',
    '已知但未赋值 → 空串（不把 {{title}} 喂给模型）');

  eq(PromptBuilder.replacePlaceholders('{{content}}-{{content}}', vars), '正文内容-正文内容',
    '重复占位符全部替换');
  eq(PromptBuilder.replacePlaceholders('没有占位符', vars), '没有占位符', '无占位符原样');
  eq(PromptBuilder.replacePlaceholders('', vars), '', '空模板');
  eq(PromptBuilder.replacePlaceholders('{{content}}{{content}}{{title}}', vars), '正文内容正文内容书名',
    '相邻占位符');

  const unknown = PromptBuilder.findUnknownPlaceholders('{{content}}{{wat}}{{nope}}', vars);
  eq(unknown.length, 2, '两个未知占位符', unknown);
  eq(unknown[0], 'wat', '未知 1');
  eq(unknown[1], 'nope', '未知 2');

  // withContent / copy 不污染原对象
  const copy = vars.withContent('新正文');
  eq(copy.content, '新正文', 'withContent 副本生效');
  eq(vars.content, '正文内容', 'withContent 不改原对象');
  eq(vars.withQuestion('新问题').question, '新问题', 'withQuestion 副本生效');
  eq(vars.question, '为什么？', 'withQuestion 不改原对象');
}

/* ═══════════════════════ 测试 6：组装骨架（预算充足） ═══════════════════════ */
console.log('\n[6] assemble：预算充足时不丢任何东西');
{
  const vars = new PromptVars();
  vars.title = '测试书';
  vars.content = cjk(10);
  vars.question = '这本书讲了什么？';

  const r = runAssemble({
    template: '《{{title}}》正文：{{content}}\n问：{{question}}',
    vars: vars,
    history: [
      hist(ChatRole.USER, '第一个问题'),
      hist(ChatRole.ASSISTANT, '第一个回答'),
    ],
    systemPrompt: '你是阅读助手',
    maxPromptTokens: 10000,
  });

  eq(r.messages.length, 4, 'system + 2 历史 + 1 当前 = 4 条');
  eq(r.messages[0].role, ChatRole.SYSTEM, '第一条是 system');
  eq(r.messages[0].content, '你是阅读助手', 'system 内容');
  eq(r.messages[1].role, ChatRole.USER, '历史 1 role');
  eq(r.messages[1].content, '第一个问题', '历史 1 内容');
  eq(r.messages[2].role, ChatRole.ASSISTANT, '历史 2 role');
  eq(r.messages[3].role, ChatRole.USER, '最后一条是 user');
  ok(r.userContent.indexOf('《测试书》') === 0, '用户消息以书名开头', r.userContent);
  ok(r.userContent.indexOf(cjk(10)) >= 0, '正文已注入');
  ok(r.userContent.indexOf('这本书讲了什么？') >= 0, '问题已注入');
  eq(r.complete, true, 'complete = true');
  eq(r.droppedHistoryCount, 0, '没丢历史');
  eq(r.contentTruncated, false, '没截正文');
  eq(r.contentDropped, false, '没丢正文');
  eq(r.overBudget, false, '没超预算');
  eq(r.budgetTokens, 10000, '预算回填');
  ok(r.estimatedTokens > 0, 'token 估算 > 0', r.estimatedTokens);
  le(r.estimatedTokens, 10000, '不超预算');
  eq(r.estimatedTokens, PromptBuilder.estimateMessagesTokens(r.messages), '估算与消息列表一致');
  eq(r.notes.length, 0, '无诊断信息');
}

/* ═══════════════════════ 测试 7：截断优先级①——先删最旧历史 ═══════════════════════ */
console.log('\n[7] 截断优先级①：超预算先删最旧历史，正文与问题不动');
{
  const content = cjk(100);              // 100 token
  const question = '为什么主角要离开？';   // 9 token
  const big = latin(400);                // 100 token/条 + 4 开销 = 104
  const history = [
    hist(ChatRole.USER, '1' + big),
    hist(ChatRole.ASSISTANT, '2' + big),
    hist(ChatRole.USER, '3' + big),
    hist(ChatRole.ASSISTANT, '4' + big),
  ];
  const mk = (maxTokens) => {
    const vars = new PromptVars();
    vars.content = content;
    vars.question = question;
    return runAssemble({
      template: '正文：{{content}}\n问：{{question}}',
      vars: vars,
      history: history,
      maxPromptTokens: maxTokens,
    });
  };

  // 先跑一次不限预算，拿到「完整」占用 T
  const full = mk(0);
  const T = full.estimatedTokens;
  eq(full.complete, true, '不限预算 → complete');
  eq(full.messages.length, 5, '4 历史 + 1 当前 = 5 条');

  // 每条历史精确占用
  const perHistory = PromptBuilder.estimateMessageTokens(history[0]);
  eq(perHistory, 105, '每条历史 105 token（401 半角 = ceil(100.25) + 4 开销）');
  eq(perHistory, PromptBuilder.estimateTokens(history[0].content) + 4, '历史占用 = 内容 + 开销');

  // 差 1 token：只删最旧 1 条
  const r1 = mk(T - 1);
  eq(r1.droppedHistoryCount, 1, '超 1 token → 只删最旧 1 条');
  eq(r1.contentTruncated, false, '正文未被截断（优先删历史）');
  eq(r1.contentDropped, false, '正文未被丢弃');
  ok(r1.userContent.indexOf(content) >= 0, '正文全文仍在');
  ok(r1.userContent.indexOf(question) >= 0, '问题仍在');
  eq(r1.messages[0].content, '2' + big, '留下的是第 2 条历史（最旧的已删）');
  le(r1.estimatedTokens, T - 1, '删完不超预算');
  eq(r1.complete, false, 'complete = false');

  // 少一条历史的预算：正好删 1 条
  const r2 = mk(T - perHistory);
  eq(r2.droppedHistoryCount, 1, '预算正好少一条 → 删 1 条');
  eq(r2.contentTruncated, false, '正文仍不截断');

  // 少两条
  const r3 = mk(T - 2 * perHistory);
  eq(r3.droppedHistoryCount, 2, '预算少两条 → 删 2 条');
  eq(r3.messages.length, 3, '2 条历史 + 当前 = 3 条');
  eq(r3.messages[0].content, '3' + big, '留下第 3、4 条（从最旧端删）');
  eq(r3.messages[1].content, '4' + big, '最新一条历史仍在');
  eq(r3.contentTruncated, false, '正文仍不截断');
  ok(r3.userContent.indexOf(content) >= 0, '正文全文仍在（优先级①先删历史）');

  // 少三条
  const r4 = mk(T - 3 * perHistory);
  eq(r4.droppedHistoryCount, 3, '预算少三条 → 删 3 条');
  eq(r4.contentTruncated, false, '正文仍不截断');
  le(r4.estimatedTokens, T - 3 * perHistory, '不超预算');
}

/* ═══════════════════════ 测试 8：截断优先级②——再缩书正文 ═══════════════════════ */
console.log('\n[8] 截断优先级②：历史删光后仍超 → 缩正文（保留头部 + 提示语）');
{
  const content = cjk(400);              // 400 token
  const question = '总结这一章';          // 5 token
  const history = [
    hist(ChatRole.USER, cjk(50)),        // 54
    hist(ChatRole.ASSISTANT, cjk(50)),   // 54
  ];
  const mk = (maxTokens, budgetExtra) => {
    const vars = new PromptVars();
    vars.content = content;
    vars.question = question;
    return runAssemble({
      template: '正文：{{content}}\n问：{{question}}',
      vars: vars,
      history: history,
      maxPromptTokens: maxTokens,
      budgetExtra: budgetExtra,
    });
  };

  const T = mk(0).estimatedTokens;

  // 只够 history 全删 + 部分正文：预算 = T - 2*54 - 100
  const r = mk(T - 108 - 100);
  eq(r.droppedHistoryCount, 2, '历史全删');
  eq(r.contentTruncated, true, '正文被截断');
  eq(r.contentDropped, false, '正文未被整块丢弃');
  le(r.estimatedTokens, T - 208, '截断后不超预算');
  const injected = r.userContent.substring(r.userContent.indexOf('正文：') + 3);
  ok(injected.length < content.length, '注入的正文变短', injected.length);
  ok(injected.length > 50, '没被砍光，保留了一大段', injected.length);
  ok(r.userContent.indexOf(TRUNCATION_MARKER) > 0, '带截断提示语');
  ok(r.userContent.endsWith(question), '问题完整落在末尾（不被截断）');
  eq(r.notes.length >= 2, true, '有诊断信息', r.notes);
  ok(r.notes.join('|').indexOf('正文已截断') >= 0, '诊断里写明正文已截断', r.notes);

  // 正文只留一点
  const r2 = mk(T - 108 - 380);
  eq(r2.droppedHistoryCount, 2, '历史仍全删');
  eq(r2.contentTruncated, true, '正文被截断');
  ok(r2.userContent.endsWith(question), '问题仍完整');
  le(r2.estimatedTokens, T - 488, '更小预算也不超');

  // 逐级收紧，正文注入量必须单调不增
  let prevLen = Infinity;
  for (let budget = T; budget >= 60; budget -= 20) {
    const one = mk(budget);
    const body = one.userContent.indexOf('问：') > 0
      ? one.userContent.substring(one.userContent.indexOf('正文：') + 3, one.userContent.indexOf('\n问：'))
      : '';
    ok(body.length <= prevLen || prevLen === Infinity, '正文长度随预算收紧单调不增', budget);
    prevLen = body.length;
    if (!one.overBudget) {
      le(one.estimatedTokens, budget, '不超预算 @' + budget);
      ok(one.userContent.endsWith(question), '问题始终完整 @' + budget);
    }
  }
}

/* ═══════════════════════ 测试 9：正文整块丢弃 / 问题永不截断 ═══════════════════════ */
console.log('\n[9] 预算极紧：正文丢弃，问题一个字都不少');
{
  const content = cjk(300);
  const question = '这段话的核心观点是什么？';
  const mk = (maxTokens, extra) => {
    const vars = new PromptVars();
    vars.content = content;
    vars.question = question;
    return runAssemble({
      template: '正文：{{content}}\n问：{{question}}',
      vars: vars,
      history: [],
      maxPromptTokens: maxTokens,
      budgetExtra: extra,
    });
  };

  // 固定部分（模板去正文 + 问题）的占用
  const fixedOnly = mk(10000);
  const fixedTokens = fixedOnly.estimatedTokens - PromptBuilder.estimateTokens(content);
  ok(fixedTokens > 0, '固定部分占用 > 0', fixedTokens);

  // 预算 = 固定部分：正文放不下一个字 → 整块丢弃
  const r = mk(fixedTokens);
  eq(r.contentDropped, true, '预算刚好等于固定部分 → 正文整块丢弃');
  eq(r.contentTruncated, true, 'contentTruncated 也置位');
  eq(r.overBudget, false, '不算超预算（固定部分正好装下）');
  ok(r.userContent.indexOf(question) >= 0, '问题完整保留');
  eq(r.userContent.endsWith(question), true, '问题在末尾且完整');
  le(r.estimatedTokens, fixedTokens, '不超预算');
  ok(r.userContent.indexOf('正文：') === 0, '模板骨架仍在');

  // 预算比固定部分还小 → overBudget，但问题仍完整
  const r2 = mk(5);
  eq(r2.overBudget, true, '预算装不下固定部分 → overBudget');
  eq(r2.contentDropped, true, '正文丢弃');
  ok(r2.userContent.indexOf(question) >= 0, '超预算也不截问题');
  eq(r2.messages.length >= 1, true, '至少还有一条消息');
  ok(r2.notes.join('|').indexOf('问题未被截断') >= 0, '诊断写明问题未被截断', r2.notes);

  // 禁止丢弃正文：宁可超预算也保留全文
  const r3 = mk(5, { allowDropContent: false });
  eq(r3.contentDropped, false, 'allowDropContent=false → 不丢正文');
  eq(r3.overBudget, true, '于是超预算');
  ok(r3.userContent.indexOf(content) >= 0, '正文全文保留');
  ok(r3.userContent.indexOf(question) >= 0, '问题仍在');
}

/* ═══════════════════════ 测试 10：minHistoryKeep 保护最新 N 条 ═══════════════════════ */
console.log('\n[10] minHistoryKeep：预算再紧也保留最近 N 条历史');
{
  const content = cjk(200);
  const history = [
    hist(ChatRole.USER, cjk(40)),
    hist(ChatRole.ASSISTANT, cjk(40)),
    hist(ChatRole.USER, cjk(40)),
  ];
  const mk = (maxTokens, keep) => {
    const vars = new PromptVars();
    vars.content = content;
    vars.question = '继续';
    return runAssemble({
      template: '{{content}}|{{question}}',
      vars: vars,
      history: history,
      maxPromptTokens: maxTokens,
      budgetExtra: { minHistoryKeep: keep },
    });
  };

  const tight = 120;
  const r0 = mk(tight, 0);
  eq(r0.droppedHistoryCount, 3, 'keep=0 → 三条全删');

  const r1 = mk(tight, 1);
  eq(r1.droppedHistoryCount, 2, 'keep=1 → 只删前两条');
  eq(r1.messages[0].content, history[2].content, '最新一条被保护');
  eq(r1.messages.length, 2, '1 条历史 + 当前');

  const r3 = mk(tight, 3);
  eq(r3.droppedHistoryCount, 0, 'keep=3 → 一条都不删');
  eq(r3.overBudget, true, '于是超预算（把决定权交回调用方）');
  eq(r3.contentDropped, true, '超预算时正文先丢');
  eq(r3.messages.length, 4, '3 条历史 + 当前全在');
}

/* ═══════════════════════ 测试 11：system 永不删 ═══════════════════════ */
console.log('\n[11] system 消息：历史里的 system 永不被预算删除');
{
  const history = [
    hist(ChatRole.SYSTEM, '你是严格的编辑'),
    hist(ChatRole.USER, cjk(100)),
    hist(ChatRole.ASSISTANT, cjk(100)),
    hist(ChatRole.USER, cjk(100)),
  ];
  const vars = new PromptVars();
  vars.content = cjk(300);
  vars.question = '说说看';
  const r = runAssemble({
    template: '{{content}}|{{question}}',
    vars: vars,
    history: history,
    systemPrompt: '你是阅读助手',
    maxPromptTokens: 25,
  });

  eq(r.messages[0].role, ChatRole.SYSTEM, '配置的 system 在最前');
  eq(r.messages[0].content, '你是阅读助手', '配置的 system 内容');
  eq(r.messages[1].role, ChatRole.SYSTEM, '历史里的 system 保留在第 2 位');
  eq(r.messages[1].content, '你是严格的编辑', '历史 system 内容不变');
  eq(r.droppedHistoryCount, 3, '只删了 3 条非 system 历史');
  eq(r.messages.length, 3, '2 条 system + 当前');
  eq(r.overBudget, true, 'system 撑爆预算时如实报告');
}

/* ═══════════════════════ 测试 12：边界——空历史 / 空内容 / 空模板 ═══════════════════════ */
console.log('\n[12] 边界：空历史 / 空内容 / 空问题 / 空模板 / 空 system');
{
  // 空历史
  const v1 = new PromptVars();
  v1.content = '正文';
  v1.question = '问题';
  const r1 = runAssemble({ template: '{{content}}|{{question}}', vars: v1, history: [], maxPromptTokens: 1000 });
  eq(r1.messages.length, 1, '空历史 → 只有当前 user 一条');
  eq(r1.droppedHistoryCount, 0, '没历史可删');
  eq(r1.complete, true, 'complete');
  eq(r1.systemPrompt, '', '无 system');

  // 空内容
  const v2 = new PromptVars();
  v2.question = '问题';
  const r2 = runAssemble({ template: '正文：{{content}}\n问：{{question}}', vars: v2, history: [], maxPromptTokens: 50 });
  eq(r2.contentTruncated, false, '空内容不算截断');
  eq(r2.contentDropped, false, '空内容不算丢弃');
  eq(r2.userContent, '正文：\n问：问题', '空内容渲染为空串');
  eq(r2.complete, true, '空内容 + 够预算 → complete');

  // 空问题 + 空内容
  const r3 = runAssemble({ template: '固定提示', vars: new PromptVars(), history: [], maxPromptTokens: 50 });
  eq(r3.userContent, '固定提示', '纯静态模板');
  eq(r3.messages.length, 1, '1 条消息');
  eq(r3.complete, true, 'complete');

  // 空模板
  const v4 = new PromptVars();
  v4.content = '正文';
  const r4 = runAssemble({ template: '', vars: v4, history: [], maxPromptTokens: 50 });
  eq(r4.userContent, '', '空模板 → 空用户消息');
  ok(r4.notes.join('|').indexOf('没有 {{content}} 占位符') >= 0, '提示正文未注入', r4.notes);
  eq(r4.contentTruncated, false, '无插槽不做正文截断');

  // 空历史 + 极小预算 + 空内容 → 不该崩，也不该 overBudget
  const r5 = runAssemble({ template: '', vars: new PromptVars(), history: [], maxPromptTokens: 1 });
  eq(r5.estimatedTokens, 4, '空消息仍有 4 token 开销');
  eq(r5.overBudget, true, '4 开销 > 1 预算 → 如实报告 overBudget');
  eq(r5.messages.length, 1, '仍产出 1 条消息（不崩）');

  // 无 {{question}} 时补一条 user
  const v6 = new PromptVars();
  v6.content = '正文段';
  v6.question = '你的看法？';
  const r6 = runAssemble({ template: '只读这段：{{content}}', vars: v6, history: [], maxPromptTokens: 1000 });
  eq(r6.messages.length, 2, '模板无 {{question}} → 补一条 user');
  eq(r6.messages[1].content, '你的看法？', '补的问题是原文');
  eq(r6.userContent, '你的看法？', 'userContent 取最后一条');

  // 关掉补问题
  const r7 = runAssemble({
    template: '只读这段：{{content}}', vars: v6, history: [], maxPromptTokens: 1000,
    budgetExtra: { appendQuestionIfMissing: false },
  });
  eq(r7.messages.length, 1, '关闭补问题 → 只有 1 条');

  // 模板里有 {{question}} 就不重复补
  const r8 = runAssemble({ template: '{{content}}/{{question}}', vars: v6, history: [], maxPromptTokens: 1000 });
  eq(r8.messages.length, 1, '模板已有 {{question}} → 不补第二条');
  eq(r8.userContent, '正文段/你的看法？', '问题内联在模板里');

  // 边界：maxPromptTokens = 0 → 不限制
  const v9 = new PromptVars();
  v9.content = cjk(5000);
  v9.question = '很长吗';
  const r9 = runAssemble({
    template: '{{content}}|{{question}}', vars: v9,
    history: [hist(ChatRole.USER, cjk(100))], maxPromptTokens: 0,
  });
  eq(r9.complete, true, '预算 0 = 不限 → complete');
  eq(r9.contentTruncated, false, '不限预算不截正文');
  eq(r9.droppedHistoryCount, 0, '不限预算不删历史');

  // 边界：负数预算同样视为不限
  const r10 = runAssemble({
    template: '{{content}}|{{question}}', vars: v9,
    history: [hist(ChatRole.USER, cjk(100))], maxPromptTokens: -1,
  });
  eq(r10.complete, true, '负数预算 = 不限');
}

/* ═══════════════════════ 测试 13：includeHistory=false ═══════════════════════ */
console.log('\n[13] includeHistory=false：一条历史都不发');
{
  const vars = new PromptVars();
  vars.content = '正文';
  vars.question = '问题';
  const history = [
    hist(ChatRole.USER, '旧问题'),
    hist(ChatRole.ASSISTANT, '旧回答'),
  ];
  const r = runAssemble({
    template: '{{content}}|{{question}}', vars: vars, history: history,
    maxPromptTokens: 1000, budgetExtra: { includeHistory: false },
  });
  eq(r.messages.length, 1, '只有当前 user');
  eq(r.droppedHistoryCount, 2, '两条历史都算丢弃');
  eq(r.complete, false, '有丢弃 → complete = false');
  ok(r.notes.join('|').indexOf('按配置不带历史') >= 0, '诊断写明按配置丢弃', r.notes);
}

/* ═══════════════════════ 测试 14：assembleChat 便捷入口 ═══════════════════════ */
console.log('\n[14] assembleChat：纯聊天（system + 历史 + 问题）');
{
  const history = [
    hist(ChatRole.USER, cjk(30)),
    hist(ChatRole.ASSISTANT, cjk(30)),
  ];
  const budget = budgetOf(1000);
  const r = PromptBuilder.assembleChat(history, '当前提问', '你是助手', budget);

  eq(r.messages.length, 4, 'system + 2 历史 + 当前');
  eq(r.messages[0].content, '你是助手', 'system');
  eq(r.messages[3].content, '当前提问', '当前问题');
  eq(r.userContent, '当前提问', 'userContent');
  eq(r.complete, true, 'complete');

  const tight = budgetOf(20);
  const r2 = PromptBuilder.assembleChat(history, '当前提问', '你是助手', tight);
  eq(r2.droppedHistoryCount, 2, '紧预算先删历史');
  eq(r2.contentTruncated, false, '无正文可截');
  eq(r2.messages[r2.messages.length - 1].content, '当前提问', '问题永不截断');
  ok(r2.overBudget || r2.estimatedTokens <= 20, '紧预算要么装下要么如实报告');
}

/* ═══════════════════════ 测试 15：全局不变量 ═══════════════════════ */
console.log('\n[15] 不变量：不超预算 / 问题永不截断 / 消息顺序合法');
{
  const question = '问题必须完整保留，一个字都不能少，包括标点！';
  const cases = [
    { maxTokens: 5, historyLen: 0, contentLen: 0 },
    { maxTokens: 5, historyLen: 3, contentLen: 100 },
    { maxTokens: 40, historyLen: 2, contentLen: 300 },
    { maxTokens: 200, historyLen: 4, contentLen: 800 },
    { maxTokens: 5000, historyLen: 4, contentLen: 2000 },
    { maxTokens: 0, historyLen: 4, contentLen: 2000 },
  ];
  for (let i = 0; i < cases.length; i++) {
    const c = cases[i];
    const vars = new PromptVars();
    vars.content = cjk(c.contentLen);
    vars.question = question;
    const history = [];
    for (let k = 0; k < c.historyLen; k++) {
      history.push(hist(k % 2 === 0 ? ChatRole.USER : ChatRole.ASSISTANT, cjk(60)));
    }
    const r = runAssemble({
      template: '正文：{{content}}\n问：{{question}}',
      vars: vars, history: history, systemPrompt: '系统约束', maxPromptTokens: c.maxTokens,
    });

    ok(r.userContent.indexOf(question) >= 0, '问题完整 @case' + i);
    ok(r.userContent.endsWith(question), '问题在末尾 @case' + i);
    if (c.maxTokens > 0 && !r.overBudget) {
      le(r.estimatedTokens, c.maxTokens, '不超预算 @case' + i);
    }
    eq(r.estimatedTokens, PromptBuilder.estimateMessagesTokens(r.messages), '估算一致 @case' + i);
    // system 只允许出现在开头
    let sawNonSystem = false;
    let systemAtHeadOnly = true;
    for (let m = 0; m < r.messages.length; m++) {
      if (r.messages[m].role === ChatRole.SYSTEM) {
        if (sawNonSystem) {
          systemAtHeadOnly = false;
        }
      } else {
        sawNonSystem = true;
      }
    }
    eq(systemAtHeadOnly, true, 'system 只在开头 @case' + i);
    ok(r.messages.length >= 1, '至少一条消息 @case' + i);
    ok(r.messages[r.messages.length - 1].role === ChatRole.USER, '最后一条是 user @case' + i);
  }
}

/* ═══════════════════════ 测试 16：角色解析 ═══════════════════════ */
console.log('\n[16] ChatRole / chatRoleFrom');
{
  eq(chatRoleFrom('system'), ChatRole.SYSTEM, 'system');
  eq(chatRoleFrom('SYSTEM'), ChatRole.SYSTEM, 'SYSTEM 大写');
  eq(chatRoleFrom('assistant'), ChatRole.ASSISTANT, 'assistant');
  eq(chatRoleFrom('user'), ChatRole.USER, 'user');
  eq(chatRoleFrom('tool'), ChatRole.TOOL, 'tool 角色（工具调用回灌）已识别');
  eq(chatRoleFrom('TOOL'), ChatRole.TOOL, 'tool 角色大小写不敏感');
  eq(chatRoleFrom('whatever'), ChatRole.USER, '未知角色回落 user');
  eq(chatRoleFrom(''), ChatRole.USER, '空串回落 user');
  eq(PromptMessage.system('x').isSystem(), true, 'system 工厂');
  eq(PromptMessage.user('x').isSystem(), false, 'user 工厂');
  eq(PromptMessage.assistant('x').role, ChatRole.ASSISTANT, 'assistant 工厂');
  eq(PromptMessage.tool('r', 'call_1').role, ChatRole.TOOL, 'tool 工厂');
  eq(PromptMessage.tool('r', 'call_1').toolCallId, 'call_1', 'tool 工厂带 toolCallId');
  eq(PromptMessage.assistantWithTools('[]').toolCallsJson, '[]', 'assistantWithTools 工厂');
  eq(ChatRole.SYSTEM, 'system', '枚举字面值对齐 OpenAI 协议');
  eq(ChatRole.USER, 'user', 'user 字面值');
  eq(ChatRole.ASSISTANT, 'assistant', 'assistant 字面值');
  eq(ChatRole.TOOL, 'tool', 'tool 字面值');
}

/* ═══════════════════════ 测试 17：正文插槽哨兵不泄漏 ═══════════════════════ */
console.log('\n[17] CONTENT_SLOT 哨兵不出现在最终结果里');
{
  const vars = new PromptVars();
  vars.content = '真正文';
  vars.question = '问';
  const r = runAssemble({ template: '{{content}}|{{question}}', vars: vars, history: [], maxPromptTokens: 1000 });
  eq(r.userContent.indexOf(CONTENT_SLOT), -1, '哨兵不泄漏');
  eq(r.userContent, '真正文|问', '渲染正确');
  // 正文本身含花括号也不该被当占位符
  const v2 = new PromptVars();
  v2.content = '代码：{{notAPlaceholder}}';
  v2.question = 'q';
  const r2 = runAssemble({ template: '{{content}}|{{question}}', vars: v2, history: [], maxPromptTokens: 1000 });
  eq(r2.userContent, '代码：{{notAPlaceholder}}|q', '正文里的花括号不被二次替换');
}

}

main().then(() => {
  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}, (err) => {
  console.log('\n测试脚本自身异常: ' + (err && err.stack ? err.stack : err));
  process.exit(2);
});
