/**
 * 查词面板纯逻辑单测（core/DictPanel.ets）。
 *
 * 这条链的价值在于"它原来完全没接"：DictLookup(668 行) + RuleDictQuery(92 行) 早就在
 * 仓库里，但没有任何 UI 消费方 —— 读者选中一个字查不到词。接的时候有三处容易出错且
 * 界面上看不出来，所以每条都钉住：
 *   ① 选中范围只有半个词（英文 1~2 字母）时要扩展成完整词
 *   ② 没启用字典 ≠ 没查到释义（前者提示去开字典，后者才说词不存在）
 *   ③ 释义里的 &nbsp; / HTML 实体要洗掉，否则面板里会出现一堆占位符
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}

/** DictLookup 依赖 3 个 kit 模块，测试里给最小 stub（本测试不碰网络/编码） */
const KIT_STUB = {};

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) return KIT_STUB;
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const D = loadEts(path.join(ETS, 'core/DictPanel.ets'));
const L = loadEts(path.join(ETS, 'translate/DictLookup.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + JSON.stringify(x) : ''}`); }
};

console.log('\n== 1. 释义行清洗 ==');
{
  ok('去 &nbsp;', D.cleanDictLines(['a&nbsp;&nbsp;b'])[0] === 'a b', D.cleanDictLines(['a&nbsp;b']));
  ok('去 HTML 实体', D.cleanDictLines(['&lt;词&gt; &amp; &quot;x&quot;'])[0] === '<词> & "x"',
    D.cleanDictLines(['&lt;词&gt; &amp; &quot;x&quot;'])[0]);
  ok('压缩空白', D.cleanDictLines(['  a    b  '])[0] === 'a b');
  ok('丢空行', D.cleanDictLines(['a', '', '   ', 'b']).length === 2, D.cleanDictLines(['a', '', '   ', 'b']));
  ok('全空返回空数组', D.cleanDictLines([]).length === 0);
  ok('null 元素不抛', D.cleanDictLines([null, 'x']).length === 1, D.cleanDictLines([null, 'x']));
}

console.log('\n== 2. DictResult → 面板状态 ==');
{
  const r1 = new L.DictResult('apple');
  const e1 = new L.DictEntry('apple', '有道', 1);
  e1.definitions = ['n. 苹果'];
  const e2 = new L.DictEntry('apple', '汉典', 2);
  e2.definitions = ['苹果树'];
  r1.entries = [e1, e2];
  r1.source = '有道,汉典';

  const s1 = D.toPanelState(r1, 2);
  ok('词条数正确', s1.entries.length === 2, s1.entries.length);
  ok('来源名去重', s1.sourceNames.length === 2, s1.sourceNames);
  ok('摘要含条数与来源', s1.summary() === '2 条释义 / 2 个来源', s1.summary());
  ok('hasEntries 正确', s1.hasEntries() === true);
  ok('释义行已清洗', s1.entries[0].lines[0] === 'n. 苹果', s1.entries[0].lines[0]);

  // 空内容词条要被丢掉（isEmpty 的 entry 不该占位）
  const r2 = new L.DictResult('x');
  const empty = new L.DictEntry('x', '空字典', 1);
  r2.entries = [empty];
  const s2 = D.toPanelState(r2, 1);
  ok('空词条被过滤', s2.entries.length === 0, s2.entries.length);
  ok('无结果摘要', s2.summary() === '没有查到释义', s2.summary());
}

console.log('\n== 3. 没启用字典 ≠ 没查到 ==');
{
  const r = new L.DictResult('word');
  const s = D.toPanelState(r, 0);
  ok('noDictionary 标记', s.noDictionary === true);
  ok('摘要提示去启用字典', s.summary() === '还没有启用任何字典', s.summary());
  ok('不显示成"没查到"', s.summary().indexOf('没有查到') < 0);
}

console.log('\n== 4. 全部字典失败 ==');
{
  const r = new L.DictResult('word');
  r.errors = ['有道：HTTP 500', '汉典：超时'];
  const s = D.toPanelState(r, 2);
  ok('摘要说全部失败', s.summary() === '全部字典查询失败', s.summary());
  ok('错误信息保留', s.errors.length === 2);
}

console.log('\n== 5. 选中范围 → 词 ==');
{
  const text = '这是一段包含 keyword 的正文。';
  // 选中完整 "keyword"
  const at = text.indexOf('keyword');
  const p1 = D.resolveWord(text, at, at + 7);
  ok('完整选中直接用', p1.word === 'keyword', p1.word);

  // 选中只有 2 个字母 "ke" → 也要扩展成完整词
  const p2 = D.resolveWord(text, at, at + 2);
  ok('半个词被扩展成完整词', p2.word === 'keyword', p2.word);

  // 中文：光标落在中间（start==end）→ 应取到中文词
  const cn = '天气很好今天出门散步';
  const p3 = D.resolveWord(cn, 2, 2);
  ok('中文能取到词（非空）', p3.word.length > 0, p3.word);

  // 空段
  const p4 = D.resolveWord('', 0, 0);
  ok('空段返回空词', p4.word === '', p4.word);

  // 选择范围倒过来（end < start）
  const p5 = D.resolveWord(text, at + 7, at);
  ok('范围倒置也能取词', p5.word === 'keyword', p5.word);

  // 越界不崩
  const p6 = D.resolveWord(text, 0, 99999);
  ok('越界不崩', p6.word.length > 0, p6.word);

  // 选中带空白 → 裁掉
  const p7 = D.resolveWord('  hello world  ', 0, 7);
  ok('选中首尾空白被裁', p7.word === 'hello', p7.word);
}

console.log('\n== 6. 候选词透传 ==');
{
  const r = new L.DictResult('apple');
  r.candidates = ['apple', 'app', 'ple'];
  const s = D.toPanelState(r, 1);
  ok('候选词带到面板（可换词重查）', s.candidates.length === 3, s.candidates);
  ok('loading 默认 false', s.loading === false);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
