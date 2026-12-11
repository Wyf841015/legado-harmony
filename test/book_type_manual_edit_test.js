/**
 * 书籍详情「编辑 → 数据类型」单测。
 *
 * 背景：书源把漫画标成 TEXT(8) 后，详情页刷新虽然会按当前书源重设类型，
 * 但对已经入库、源又失效/换过的书不生效。给用户一个手工入口。
 *
 * 关键约束：修正时不能整字段覆盖 type —— local / notShelf 等附加位必须保留，
 * 只清掉「可由书源推导」的 text|image|audio|video|webFile。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return require(path.join(ROOT, '.compiler/node_modules/ohos-typescript')).transpileModule(src, {
    compilerOptions: { target: 9, module: 1 },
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

const B = loadEts(path.join(ETS, 'core/Book.ets'));
const edit = fs.readFileSync(path.join(ETS, 'pages/BookInfoEditPage.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`); }
}

console.log('\n== 1. 编辑页接线 ==');
ok('引入 BOOK_TYPE_TEXT / IMAGE', edit.includes('BOOK_TYPE_TEXT') && edit.includes('BOOK_TYPE_IMAGE'));
ok('有 fIsComic 状态', edit.includes('fIsComic: boolean'));
ok('加载时读 book.isImage()', edit.includes('this.fIsComic = b.isImage()'));
ok('保存时 removeAllBookType + addType', edit.includes('b.removeAllBookType()') && edit.includes('b.addType('));
ok('UI 有文字/漫画两个按钮', edit.includes("Button('文字')") && edit.includes("Button('漫画')"));

console.log('\n== 2. 类型位修正语义 ==');
{
  const TEXT = B.BOOK_TYPE_TEXT, IMAGE = B.BOOK_TYPE_IMAGE;
  const LOCAL = B.BOOK_TYPE_LOCAL, NOT_SHELF = B.BOOK_TYPE_NOT_SHELF;
  const book = new B.Book();
  book.type = TEXT | LOCAL | NOT_SHELF;
  ok('起点：文字 + local + notShelf', book.isType(TEXT) && book.isLocal() && book.isType(NOT_SHELF));

  // 用户在编辑页选「漫画」
  book.removeAllBookType();
  book.addType(IMAGE);
  ok('改成漫画', book.isImage(), book.type);
  ok('local 位保留', book.isType(LOCAL), book.type);
  ok('notShelf 位保留', book.isType(NOT_SHELF), book.type);
  ok('TEXT 位已清掉', !book.isType(TEXT), book.type);

  // 再改回文字
  book.removeAllBookType();
  book.addType(TEXT);
  ok('能改回文字', book.isType(TEXT) && !book.isImage(), book.type);
  ok('往返后附加位仍在', book.isType(LOCAL) && book.isType(NOT_SHELF), book.type);
}

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
