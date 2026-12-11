/**
 * 划线导出单测：MarkingViewModel 的 exportJson / exportMarkdown。
 *
 * 背景：划线原文不在 book_marks 表里（只存 anchorJson），是 rebuildRows()
 * 解析锚点后放进 MarkingRow.fullText 的。导出必须取 rows 而不是 marks，
 * 否则导出的文件里只有位置没有原文 —— 用户拿到的是一个没法用的空壳。
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');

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

const V = loadEts(path.join(ETS, 'viewmodel/MarkingViewModel.ets'));

let pass = 0, fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`); }
}
function row(chapter, index, text, note, enabled) {
  const r = new V.MarkingRow();
  r.chapterName = chapter;
  r.chapterIndex = index;
  r.chapterPosition = 100 + index;
  r.fullText = text;
  r.note = note;
  r.enabled = enabled;
  r.effect = 'solid';
  r.displayColor = 4294901760;
  r.createdAt = 1700000000000 + index;
  return r;
}

console.log('\n== 1. 空列表 ==');
{
  const vm = new V.MarkingViewModel();
  vm.bookName = '书';
  vm.bookAuthor = '';
  vm.rows = [];
  ok('JSON 是空数组', vm.exportJson() === '[\n\n]');
  ok('Markdown 只有标题', vm.exportMarkdown().startsWith('# 书 · 未知作者 划线'));
}

console.log('\n== 2. 原文与备注都在 ==');
{
  const vm = new V.MarkingViewModel();
  vm.bookName = '测试书';
  vm.bookAuthor = '某作者';
  vm.rows = [
    row('第一章', 0, '这是第一段原文', '这是备注', true),
    row('第二章', 1, '这是第二段原文', '', true),
  ];
  const jsonText = vm.exportJson();
  let arr;
  try { arr = JSON.parse(jsonText); } catch (e) { arr = null; }
  ok('JSON 可解析', Array.isArray(arr), jsonText);
  ok('JSON 有 2 条', arr !== null && arr.length === 2, arr && arr.length);
  ok('JSON 带原文', arr !== null && arr[0].text === '这是第一段原文', arr && arr[0].text);
  ok('JSON 带备注', arr !== null && arr[0].note === '这是备注');
  ok('JSON 带书名作者', arr !== null && arr[0].bookName === '测试书' && arr[0].bookAuthor === '某作者');
  const md = vm.exportMarkdown();
  ok('Markdown 标题含书名作者', md.startsWith('# 测试书 · 某作者 划线'));
  ok('Markdown 按章分组', md.includes('## 第一章') && md.includes('## 第二章'));
  ok('Markdown 带原文', md.includes('- 这是第一段原文') && md.includes('- 这是第二段原文'));
  ok('Markdown 备注用引用块', md.includes('  > 这是备注'));
}

console.log('\n== 3. 禁用的标记不导出 ==');
{
  const vm = new V.MarkingViewModel();
  vm.bookName = '书';
  vm.bookAuthor = '作者';
  vm.rows = [row('第一章', 0, '有效', '', true), row('第一章', 1, '已禁用', '', false)];
  ok('JSON 不按 enabled 过滤（保留全部字段）', vm.exportJson().includes('已禁用'));
  const md = vm.exportMarkdown();
  ok('Markdown 跳过禁用项', !md.includes('已禁用') && md.includes('- 有效'));
}

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
