/**
 * 远程书库纯逻辑单测（viewmodel/RemoteBookViewModel.ets）。
 *
 * 目录路径拼接 / 上一级 / 扩展名过滤 / 排序 这几处写错，表现就是
 * 「点了目录进不去」「书籍显示成不可导入」「目录混在文件里」。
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
      experimentalDecorators: true,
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

const R = loadEts(path.join(ETS, 'viewmodel/RemoteBookViewModel.ets'));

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

console.log('\n== 1. 扩展名判定 ==');
{
  ok('.txt', R.isBookFile('a.txt') === true);
  ok('.EPUB 大写', R.isBookFile('a.EPUB') === true);
  ok('.pdf', R.isBookFile('x.pdf') === true);
  ok('.jpg 不是书', R.isBookFile('cover.jpg') === false);
  ok('无扩展名不是书', R.isBookFile('README') === false);
  ok('baseNameOf 去扩展名', R.baseNameOf('旧书.txt') === '旧书', R.baseNameOf('旧书.txt'));
  ok('baseNameOf 无扩展名原样', R.baseNameOf('README') === 'README');
}

console.log('\n== 2. 路径规范化 ==');
{
  ok('去首尾斜杠', R.normalizeDir('/a/b/') === 'a/b', R.normalizeDir('/a/b/'));
  ok('去重复斜杠与 .', R.normalizeDir('a//b/./c') === 'a/b/c', R.normalizeDir('a//b/./c'));
  ok('.. 回退一级', R.normalizeDir('a/b/../c') === 'a/c', R.normalizeDir('a/b/../c'));
  ok('根处 .. 不越界', R.normalizeDir('..') === '', JSON.stringify(R.normalizeDir('..')));
  ok('空串是根', R.normalizeDir('') === '');
}

console.log('\n== 3. 进入子目录 / 上一级 ==');
{
  ok('根 + 子目录', R.joinDir('', '书库') === '书库', R.joinDir('', '书库'));
  ok('子目录 + 子目录', R.joinDir('书库', '小说') === '书库/小说', R.joinDir('书库', '小说'));
  ok('父 + 空', R.joinDir('a/b', '') === 'a/b');
  ok('上一级', R.parentDir('a/b/c') === 'a/b', R.parentDir('a/b/c'));
  ok('一级的上一级是根', R.parentDir('a') === '', JSON.stringify(R.parentDir('a')));
  ok('根的上一级还是根', R.parentDir('') === '');
  ok('面包屑', JSON.stringify(R.breadcrumbsOf('a/b/c')) === JSON.stringify(['a', 'a/b', 'a/b/c']),
    JSON.stringify(R.breadcrumbsOf('a/b/c')));
  ok('根面包屑为空', R.breadcrumbsOf('').length === 0);
}

console.log('\n== 4. 尺寸格式化 ==');
{
  ok('0', R.formatBytes(0) === '0 B', R.formatBytes(0));
  ok('512', R.formatBytes(512) === '512 B');
  ok('2 KB', R.formatBytes(2048) === '2.0 KB', R.formatBytes(2048));
  ok('1.5 MB', R.formatBytes(1572864) === '1.5 MB', R.formatBytes(1572864));
  ok('2.00 GB', R.formatBytes(2147483648) === '2.00 GB', R.formatBytes(2147483648));
  ok('负数回落 0 B', R.formatBytes(-5) === '0 B');
}

console.log('\n== 5. 行对象与排序 ==');
{
  const rows = [
    new R.RemoteEntryRow('b.txt', 'b.txt', false, 2048),
    new R.RemoteEntryRow('子目录', '子目录', true, 0),
    new R.RemoteEntryRow('a.epub', 'a.epub', false, 100),
    new R.RemoteEntryRow('cover.jpg', 'cover.jpg', false, 50),
  ];
  const sorted = R.sortEntries(rows);
  ok('目录排第一', sorted[0].isDir === true && sorted[0].name === '子目录', sorted[0].name);
  ok('文件按名字排序', sorted[1].name === 'a.epub' && sorted[2].name === 'b.txt', sorted[1].name);
  ok('非书籍文件 importable=false',
    sorted.filter((r) => r.name === 'cover.jpg')[0].importable === false);
  ok('书籍文件 importable=true',
    sorted.filter((r) => r.name === 'a.epub')[0].importable === true);
  ok('目录 sizeText 为 —', sorted[0].sizeText === '—', sorted[0].sizeText);
  ok('文件 sizeText 有单位', sorted[1].sizeText.indexOf('B') > 0, sorted[1].sizeText);
  ok('排序不改原数组', rows[0].name === 'b.txt', rows[0].name);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
