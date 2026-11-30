/**
 * 听书音频下载：完成判定与 files 解析单测
 * （data/dao/ReadAloudAudioDownloadDao.ets 的 splitFiles / isDownloadComplete）。
 *
 * 这段逻辑决定目录上「音频已下载」角标亮不亮、以及再次点下载时跳不跳过。
 * 判错的后果：角标亮了但播放还要现合成（用户以为存好了，断网才发现没存）。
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
    if (!fs.existsSync(p)) return {};   // 依赖的系统/播放侧模块，本测试用不到
    return loadEts(p);
  });
  return mod.exports;
}

const D = loadEts(path.join(ETS, 'data/dao/ReadAloudAudioDownloadDao.ets'));
const E = loadEts(path.join(ETS, 'core/ReadAloudAudioDownload.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

function row(files, expected) {
  const r = new E.ReadAloudAudioDownload();
  r.bookUrl = 'https://a.com/b';
  r.chapterIndex = 3;
  r.title = '第三章';
  r.files = files;
  r.expectedSentenceCount = expected;
  return r;
}

console.log('\n== 1. files 解析 ==');
{
  ok('单文件', D.splitFiles('a/x.audio').length === 1);
  ok('多文件', D.splitFiles('a,b,c').length === 3);
  ok('按序返回', D.splitFiles('a,b').join('|') === 'a|b');
  ok('空串 → 空数组', D.splitFiles('').length === 0);
  ok('多余逗号被忽略', D.splitFiles('a,,b,').length === 2, D.splitFiles('a,,b,').length);
  ok('空白项被忽略', D.splitFiles(' a , b ').join('|') === 'a|b');
  ok('只���逗号 → 空数组', D.splitFiles(',,,').length === 0);
}

console.log('\n== 2. 完成判定 ==');
{
  // 正常：文件数与预期句数一致
  ok('数量一致 → 完成', D.isDownloadComplete(row('a,b,c', 3)) === true);
  // 半套：中途失败留下 2 个文件，预期 3
  ok('少了 → 未完成', D.isDownloadComplete(row('a,b', 3)) === false);
  ok('多了 → 未完成（预期句数变了）', D.isDownloadComplete(row('a,b,c,d', 3)) === false);
  ok('没有文件 → 未完成', D.isDownloadComplete(row('', 3)) === false);
  ok('只有逗号 → 未完成', D.isDownloadComplete(row(',,', 3)) === false);
  // 老记录：句数未知（-1）→ 只要非空就算完成（不能一律判失败）
  ok('句数未知 + 有文件 → 完成', D.isDownloadComplete(row('a,b', -1)) === true);
  ok('句数未知 + 无文件 → 未完成', D.isDownloadComplete(row('', -1)) === false);
  // 预期 0 句（空章）
  ok('预期 0 句 + 无文件 → 未完成', D.isDownloadComplete(row('', 0)) === false);
  ok('预期 0 句 + 有文件 → 未完成（数量不符）', D.isDownloadComplete(row('a', 0)) === false);
}

console.log('\n== 3. 实体常量 ==');
{
  ok('未设置常量是负数', E.READ_ALOUD_EXPECTED_COUNT_UNSET < 0, E.READ_ALOUD_EXPECTED_COUNT_UNSET);
  const r = new E.ReadAloudAudioDownload();
  ok('默认句数是未设置', r.expectedSentenceCount === E.READ_ALOUD_EXPECTED_COUNT_UNSET);
  ok('默认 files 为空串', r.files === '');
}

console.log('\n== 4. 进度对象 ==');
{
  const p = new D.ChapterAudioProgress(3, 5, 10);
  ok('百分比', p.percent() === 50, p.percent());
  ok('total 为 0 时不除零', new D.ChapterAudioProgress(0, 0, 0).percent() === 0);
  ok('超过 100 被夹住', new D.ChapterAudioProgress(0, 12, 10).percent() === 100);

  const res = new D.AudioDownloadResult();
  res.total = 4;
  res.saved = 4;
  res.failed = 0;
  ok('全部成功 → complete', res.complete() === true);
  res.failed = 1;
  ok('有失败 → 不算 complete', res.complete() === false);
  const empty = new D.AudioDownloadResult();
  ok('空结果不算 complete', empty.complete() === false);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
