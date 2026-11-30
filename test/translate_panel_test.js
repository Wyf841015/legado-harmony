/**
 * 翻译面板纯逻辑单测（core/TranslatePanel.ets）。
 *
 * 翻的是"整章正文"，所以两件事最容易错：
 *   · 空段没丢 → 白发请求，且拼回时行数与原文对不上（译文整体错位）
 *   · 目标语言与正文同语种还去翻 → 用户白等一圈，结果还是原文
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
    if (!fs.existsSync(p)) return {};
    return loadEts(p);
  });
  return mod.exports;
}

const T = loadEts(path.join(ETS, 'core/TranslatePanel.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

console.log('\n== 1. 目标语言下标 ==');
{
  ok('默认下标 0', T.TRANSLATE_TARGET_DEFAULT_INDEX === 0);
  ok('0 → zh', T.targetCodeAt(0) === 'zh');
  ok('2 → ja', T.targetCodeAt(2) === 'ja');
  ok('0 → 简体中文', T.targetLabelAt(0) === '简体中文');
  ok('负数夹到默认', T.targetCodeAt(-3) === 'zh');
  ok('越界夹到默认', T.targetCodeAt(99) === 'zh');
  ok('NaN 夹到默认', T.clampTargetIndex(NaN) === 0);
  ok('小数取整', T.clampTargetIndex(2.6) === 3);
  ok('代码反查下标', T.targetIndexOf('ja') === 2);
  ok('未知代码 → -1', T.targetIndexOf('xx') === -1);
  ok('代码表与文案表等长', T.TRANSLATE_TARGET_CODES.length === T.TRANSLATE_TARGET_LABELS.length);
}

console.log('\n== 2. 送翻文本 ==');
{
  ok('空段被丢掉', T.paragraphsToSource(['a', '', 'b']) === 'a\nb', T.paragraphsToSource(['a', '', 'b']));
  ok('纯空白段被丢掉', T.paragraphsToSource(['a', '   ', '\t', 'b']) === 'a\nb');
  ok('顺序保持', T.paragraphsToSource(['1', '2', '3']) === '1\n2\n3');
  ok('全空 → 空串', T.paragraphsToSource(['', '  ']) === '');
  ok('单段无换行', T.paragraphsToSource(['只有一段']) === '只有一段');
  ok('字符数不含空段', T.sourceCharCount(['你好', '', '世界']) === 4, T.sourceCharCount(['你好', '', '世界']));
  ok('字符数忽略首尾空白', T.sourceCharCount(['  ab  ']) === 2);
}

console.log('\n== 3. 该不该翻 ==');
{
  ok('太短不翻', T.shouldTranslate(['短']) === false);
  ok('空章不翻', T.shouldTranslate([]) === false);
  ok('够长才翻', T.shouldTranslate(['这是一段足够长的正文内容']) === true);
  ok('阈值边界（正好等于）', T.shouldTranslate(['x'.repeat(T.TRANSLATE_MIN_CHARS)]) === true);
  ok('阈值边界（少一个字符）',
    T.shouldTranslate(['x'.repeat(T.TRANSLATE_MIN_CHARS - 1)]) === false);
}

console.log('\n== 4. 同语种判断 ==');
{
  ok('中文正文 + 中文目标 → 不必翻', T.isSameLanguage('zh', 'zh') === true);
  ok('英文正文 + 中文目标 → 要翻', T.isSameLanguage('en', 'zh') === false);
  ok('判不出语言时照翻（不拦）', T.isSameLanguage('unknown', 'zh') === false);
  ok('空检测结果不拦', T.isSameLanguage('', 'zh') === false);
  ok('空目标不拦', T.isSameLanguage('zh', '') === false);
}

console.log('\n== 5. 结果文案 ==');
{
  ok('全成功无缓存', T.translateResultText(false, 0, 0, 3) === '完成（3 次请求）',
    T.translateResultText(false, 0, 0, 3));
  ok('全成功有缓存', T.translateResultText(false, 0, 5, 1).indexOf('命中缓存') > 0,
    T.translateResultText(false, 0, 5, 1));
  ok('部分失败如实说', T.translateResultText(true, 2, 0, 3) === '部分完成：2 段翻译失败，已保留原文');
  ok('全失败', T.translateResultText(false, 5, 0, 5) === '翻译失败：所有分段都没能翻出来');
}

console.log('\n== 6. 译文还原 ==');
{
  const lines = T.splitTranslatedLines('第一段\n第二段\n\n第三段');
  ok('丢空行', lines.length === 3, lines.length);
  ok('顺序保持', lines[0] === '第一段' && lines[2] === '第三段');
  ok('空串 → 空数组', T.splitTranslatedLines('').length === 0);
  // 行数一致是逐段对照的前提
  const src = ['原一', '原二', '原三'];
  const tr = T.splitTranslatedLines(T.paragraphsToSource(src).replace(/原/g, '译'));
  ok('送翻与还原行数一致', tr.length === src.length, tr.length);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
