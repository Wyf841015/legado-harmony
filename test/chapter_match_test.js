/**
 * 章节进度匹配（utils/ChapterMatch.ets）单测。
 *
 * 换源把旧目录的「读到第几章」搬到新目录，靠的就是这套匹配：
 * 认错了 = 用户打开书直接跳到无关剧情；认不出 = 至少按比例落点，不能跑出目录外。
 *
 * 运行：node test/chapter_match_test.js
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');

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
    return loadEts(p);
  });
  return mod.exports;
}

const M = loadEts(path.join(ETS, 'utils/ChapterMatch.ets')).ChapterMatch;

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

/** 生成一类目录：第 N 章 + 给定标题 */
const toc = (titles) => titles;
const numbered = (from, count, suffix) => {
  const out = [];
  for (let i = 0; i < count; i++) out.push(`第${from + i}章 ${suffix}${from + i}`);
  return out;
};

console.log('\n== 1. 章节号提取 ==');
{
  ok('第3章 → 3', M.chapterNumber('第3章 风起') === 3);
  ok('第三章 → 3', M.chapterNumber('第三章 风起') === 3);
  ok('第一百二十八章 → 128', M.chapterNumber('第一百二十八章 破阵') === 128, M.chapterNumber('第一百二十八章 破阵'));
  ok('第 12 节（带空格）→ 12', M.chapterNumber('第 12 节 收网') === 12);
  ok('12、标题 → 12', M.chapterNumber('12、开局') === 12);
  ok('12. 标题 → 12', M.chapterNumber('12. 开局') === 12);
  ok('无编号 → -1', M.chapterNumber('序章 雪夜') === -1);
  ok('空串 → -1', M.chapterNumber('') === -1);
}

console.log('\n== 2. 章节名归一 ==');
{
  ok('第N章被剥掉', M.pureChapterName('第3章 风起') === '风起', M.pureChapterName('第3章 风起'));
  ok('方括号噪声被剥掉', M.pureChapterName('第3章 风起（求月票）') === '风起', M.pureChapterName('第3章 风起（求月票）'));
  ok('两源标题归一后相同', M.jaccard(M.pureChapterName('第3章 风起'), M.pureChapterName('第三章：风起')) === 1,
    M.jaccard(M.pureChapterName('第3章 风起'), M.pureChapterName('第三章：风起')));
}

console.log('\n== 3. Jaccard ==');
{
  ok('完全相同 = 1', M.jaccard('风起', '风起') === 1);
  ok('无交集 = 0', M.jaccard('风起', '云涌') === 0);
  ok('空串 = 0', M.jaccard('', '风起') === 0);
  const part = M.jaccard('风起云涌', '风起云');
  ok('部分重合在 (0,1) 之间', part > 0 && part < 1, part);
}

console.log('\n== 4. 同名目录，序号直接对应 ==');
{
  const titles = numbered(1, 100, '标题');
  ok('读到第 40 章 → 39', M.matchIndex(39, '第40章 标题40', titles, 100) === 39);
  ok('第 0 章恒为 0', M.matchIndex(0, '第1章 标题1', titles, 100) === 0);
}

console.log('\n== 5. 新源多出「前言/卷」等章节，序号整体后移 ==');
{
  const titles = ['前言', '作品相关'].concat(numbered(1, 100, '标题'));
  const hit = M.matchIndex(39, '第40章 标题40', titles, 100);
  ok('按章节名找到第40章（新目录 index 41）', hit === 41, hit);
}

console.log('\n== 6. 新源标题被改写，只能靠章节号认 ==');
{
  const titles = [];
  for (let i = 1; i <= 100; i++) titles.push(`第${i}章 完全不同的标题${i}`);
  const hit = M.matchIndex(59, '第60章 原本的标题', titles, 100);
  ok('第60章 → index 59', hit === 59, hit);
}

console.log('\n== 7. 目录被删章（新目录更短） ==');
{
  const titles = numbered(1, 80, '标题');
  const hit = M.matchIndex(79, '第80章 标题80', titles, 100);
  ok('结果不越界', hit >= 0 && hit <= 79, hit);
  ok('认到第80章 → index 79', hit === 79, hit);
}

console.log('\n== 8. 极端输入 ==');
{
  ok('新目录为空 → 原样返回旧序号', M.matchIndex(33, '第34章 x', [], 100) === 33);
  ok('旧序号为负 → 0', M.matchIndex(-5, '第1章 x', numbered(1, 10, 'x'), 10) === 0);
  ok('旧标题为空 → 按比例估算', M.matchIndex(50, '', numbered(1, 100, '标题'), 100) === 50,
    M.matchIndex(50, '', numbered(1, 100, '标题'), 100));
  ok('旧总章数未知也能在窗口内认名',
    M.matchIndex(9, '第10章 标题10', numbered(1, 100, '标题'), 0) === 9,
    M.matchIndex(9, '第10章 标题10', numbered(1, 100, '标题'), 0));
  ok('名字与编号都对不上 → 不越界',
    (() => {
      const t = [];
      for (let i = 1; i <= 30; i++) t.push(`卷${i} 无名`);
      const h = M.matchIndex(500, '第501章 旧标题', t, 1000);
      return h >= 0 && h <= 29;
    })());
}

console.log(`\n结果: ${pass} 通过 / ${fail} 失败`);
process.exit(fail > 0 ? 1 : 0);
