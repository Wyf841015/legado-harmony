/**
 * StarDict 本地词典解析测试
 * 运行：node test/stardict_parser_test.js
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');
const ETS = __ROOT + '/entry/src/main/ets';
const srcFile = path.join(ETS, 'translate/StarDict.ets');
const code = ts.transpileModule(fs.readFileSync(srcFile, 'utf8'), {
  compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
}).outputText;
const mod = { exports: {} };
new Function('exports', 'module', 'require', code)(mod.exports, mod, () => ({}));
const S = mod.exports;

let pass = 0, fail = 0;
function ok(cond, label, extra) {
  if (cond) { pass++; console.log('  ✓ ' + label); }
  else { fail++; console.log('  ✗ ' + label + (extra === undefined ? '' : ' -> ' + JSON.stringify(extra))); }
}
function eq(a, b, label) { ok(a === b, label, { actual: a, expected: b }); }

function u32(n) {
  return [(n >>> 24) & 0xff, (n >>> 16) & 0xff, (n >>> 8) & 0xff, n & 0xff];
}
function buildIdx(entries) {
  const chunks = [];
  for (const e of entries) {
    chunks.push(Buffer.from(e.word, 'utf8'), Buffer.from([0]), Buffer.from(u32(e.offset)), Buffer.from(u32(e.size)));
  }
  return new Uint8Array(Buffer.concat(chunks));
}

console.log('== 1. .ifo 解析 ==');
const ifoText = "StarDict's dict ifo file\nversion=2.4.2\nwordcount=2\nidxfilesize=24\nbookname=测试词典\nsametypesequence=m\ndescription=测试用\n";
const info = S.StarDictInfo.parse(ifoText);
ok(info !== null, '解析 .ifo 成功');
eq(info.bookname, '测试词典', 'bookname');
eq(info.wordcount, 2, 'wordcount');
eq(info.sametypesequence, 'm', 'sametypesequence');
eq(info.idxoffsetbits, 32, '默认 32 位偏移');
ok(S.StarDictInfo.parse('not a dict') === null, '非法文本返回 null');

console.log('== 2. .idx 解析与释义提取 ==');
const dictText = 'hello\n你好，世界\n<b>world</b><br>line2\n';
const dictBytes = new Uint8Array(Buffer.from(dictText, 'utf8'));
const helloOffset = Buffer.byteLength('hello\n', 'utf8');
const helloSize = Buffer.byteLength('你好，世界\n', 'utf8');
const worldOffset = helloOffset + helloSize;
const worldSize = Buffer.byteLength('<b>world</b><br>line2\n', 'utf8');
const idx = buildIdx([
  { word: 'hello', offset: helloOffset, size: helloSize },
  { word: 'World', offset: worldOffset, size: worldSize },
]);
const entries = S.parseStarDictIdx(idx, 32);
eq(entries.length, 2, '解析出 2 条索引');
eq(entries[0].word, 'hello', '索引词头');
eq(entries[0].offset, helloOffset, '索引 offset');
eq(entries[0].size, helloSize, '索引 size');
const def = S.extractStarDictDefinition(dictBytes, entries[0]);
ok(def.includes('你好，世界'), '提取中文释义', def);
const def2 = S.extractStarDictDefinition(dictBytes, entries[1]);
ok(def2.includes('world') && def2.includes('line2') && !def2.includes('<b>'), '清理 HTML 标签并保留换行', def2);
eq(S.findStarDictEntries(entries, 'hello').length, 1, '精确查词');
eq(S.findStarDictEntries(entries, 'world').length, 1, '大小写不敏感查词');
eq(S.findStarDictEntries(entries, 'missing').length, 0, '查不到返回空');

console.log('== 3. 64 位偏移与截断 ==');
function u64(n) { return [0, 0, 0, 0, ...u32(n)]; }
const idx64 = new Uint8Array(Buffer.concat([
  Buffer.from('a', 'utf8'), Buffer.from([0]), Buffer.from(u64(123)), Buffer.from(u32(4)),
]));
const e64 = S.parseStarDictIdx(idx64, 64);
eq(e64.length, 1, '64 位 idx 可解析');
eq(e64[0].offset, 123, '64 位 offset');
const truncated = new Uint8Array(Buffer.concat([Buffer.from('ab', 'utf8'), Buffer.from([0]), Buffer.from([1, 2])]));
eq(S.parseStarDictIdx(truncated, 32).length, 0, '截断索引丢弃不抛错');

console.log('== 4. 越界释义 ==');
const badEntry = new S.StarDictIndexEntry();
badEntry.word = 'x'; badEntry.offset = 999; badEntry.size = 10;
eq(S.extractStarDictDefinition(dictBytes, badEntry), '', '越界 offset 返回空');

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail > 0 ? 1 : 0);
