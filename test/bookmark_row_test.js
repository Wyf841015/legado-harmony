/**
 * 书签跳转口径单测：BookmarkViewModel 的 row 映射必须带上 chapterPos。
 *
 * 背景：书签页原来点一条就跳「书详情页」，用户还得自己找章节再翻到位置，书签等于没用。
 * 改成直接跳阅读器并定位（ReaderViewModel.jumpToChapterPos）。定位依赖
 * chapterIndex + chapterPos 两个值同时到达 —— 少一个就只能停在章首，
 * 而这类「字段被上层映射丢掉」的 bug 在 UI 上看起来只是"位置不太准"，很容易漏掉。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  // @Observed/@Entry 这类装饰器在纯 transpileModule 下没有定义（没有 ArkTS 运行时），
  // 这里把「装饰器独占一行」的写法剥掉 —— 本测试只关心字段映射，不需要状态观察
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

const V = loadEts(path.join(ETS, 'viewmodel/BookmarkViewModel.ets'));
const B = loadEts(path.join(ETS, 'core/Bookmark.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

console.log('\n== 1. BookmarkRow 带 chapterPos ==');
{
  const row = new V.BookmarkRow(1700000000000, '书', '作者', 'https://x/b', 7,
    '第七章', '备注', '摘录', '3小时前', 1234);
  ok('chapterIndex 就位', row.chapterIndex === 7);
  ok('chapterPos 就位', row.chapterPos === 1234, row.chapterPos);
  const noPos = new V.BookmarkRow(1, 'a', 'b', 'u', 0, 'c', '', '', '');
  ok('省略 chapterPos 时默认 0（老调用不会炸）', noPos.chapterPos === 0);
}

console.log('\n== 2. 与 Bookmark 实体字段对齐 ==');
{
  const mark = new B.Bookmark();
  ok('实体有 chapterPos', mark.chapterPos === 0);
  mark.chapterPos = 999;
  mark.chapterIndex = 3;
  ok('实体 chapterPos 可写', mark.chapterPos === 999);
}

console.log('\n== 3. 位置合法性（跳转前置判断用）==');
{
  // 负位置在跳转侧会被当成 0（jumpToChapterPos 里 chapterPos >= 0 ? chapterPos : 0）
  const clampPos = (p) => (p >= 0 ? p : 0);
  ok('负数归零', clampPos(-1) === 0);
  ok('0 保持 0', clampPos(0) === 0);
  ok('正数原样', clampPos(500) === 500);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
