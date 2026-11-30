const __ROOT = require("path").join(__dirname, "..");
/**
 * 书单导入导出逻辑测试（BookshelfIO.ets 转译）。
 * 覆盖：serialize / parse 三形态 / 排重 / 字段映射 / 排除已有。
 */
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ROOT = path.resolve(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8');
  const out = ts.transpileModule(src, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  });
  return out.outputText;
}

function loadEts(file) {
  const code = transpile(file);
  const mod = { exports: {} };
  const fn = new Function('exports', 'module', 'require', code);
  fn(mod.exports, mod, (spec) => {
    if (spec.startsWith('.')) {
      const target = path.resolve(path.dirname(file), spec) + '.ets';
      return loadEts(target);
    }
    return {};
  });
  return mod.exports;
}

const io = loadEts(path.join(ETS, 'backup/BookshelfIO.ets'));

let pass = 0;
let fail = 0;
function ok(cond, name) {
  if (cond) { pass++; } else { fail++; console.log('  ✗ ' + name); }
}
function eq(a, b, name) { ok(a === b, `${name} (${a} !== ${b})`); }

console.log('\n═════ BookshelfIO 书单导入导出 ═════');

// 1. serialize
const items = [
  { bookUrl: 'u://1', name: '书名A', author: '作者A', origin: 'src://1', originName: '源1',
    kind: '玄幻', wordCount: '100万', customTag: '标签1' },
  { bookUrl: 'u://2', name: '书名B', author: '', origin: '', originName: '',
    kind: '', wordCount: '', customTag: '' }
];
const json = io.BookshelfIO.serialize(items);
const round = JSON.parse(json);
eq(round.length, 2, 'serialize 数组长度');
eq(round[0].bookUrl, 'u://1', 'serialize bookUrl');
eq(round[0].originName, '源1', 'serialize originName');
eq(round[1].author, '', 'serialize 空作者保留');
ok(json.includes('\n'), 'serialize 带缩进（可读）');

// 2. parse 裸数组
const r1 = io.BookshelfIO.parse(json);
eq(r1.items.length, 2, 'parse 裸数组');
eq(r1.items[0].name, '书名A', 'parse 书名');
eq(r1.failures.length, 0, 'parse 无失败');

// 3. parse {books:[...]}
const r2 = io.BookshelfIO.parse(JSON.stringify({ books: items }));
eq(r2.items.length, 2, 'parse {books:[...]}');

// 4. parse {data:[...]}
const r3 = io.BookshelfIO.parse(JSON.stringify({ data: items }));
eq(r3.items.length, 2, 'parse {data:[...]}');

// 5. 重复 bookUrl 跳过
const dup = [items[0], items[0], items[1]];
const r4 = io.BookshelfIO.parse(JSON.stringify(dup));
eq(r4.items.length, 2, '重复 URL 去重');
eq(r4.skipped, 1, '重复计数');

// 6. 非法条目
const bad = [{ bookUrl: 'u://3' }, null, 'string', items[1]];
const r5 = io.BookshelfIO.parse(JSON.stringify(bad));
eq(r5.items.length, 1, '非法条目被过滤');
eq(r5.failures.length, 3, '失败计数');

// 7. 空内容 / 坏 JSON
const r6 = io.BookshelfIO.parse('   ');
eq(r6.failures.length, 1, '空内容失败');
const r7 = io.BookshelfIO.parse('{bad json');
ok(r7.failures[0].includes('JSON 解析失败'), '坏 JSON 明确提示');

// 8. BOM 兼容
const r8 = io.BookshelfIO.parse('\uFEFF' + json);
eq(r8.items.length, 2, 'BOM 兼容');

// 9. toBook
const book = io.BookshelfIO.toBook(r1.items[0]);
eq(book.bookUrl, 'u://1', 'toBook bookUrl');
eq(book.origin, 'src://1', 'toBook origin');
const book2 = io.BookshelfIO.toBook(r1.items[1]);
eq(book2.origin, 'loc_book', 'toBook 空 origin 回落本地标记');

// 10. excludeExisting
const fresh = io.BookshelfIO.excludeExisting(r1.items, ['u://1']);
eq(fresh.length, 1, '排除已有书');
eq(fresh[0].bookUrl, 'u://2', '排除后剩余');

// 11. 回归：本地书（canUpdate=false）也必须能进书单序列化
//    真机 bug：导出书单误用 allVisibleBooksForToc() 过滤掉本地书 → 有书却提示书架为空
const localBook = { bookUrl: 'local://x', name: '本地书', author: 'a', origin: 'loc_book',
  originName: '', kind: 'txt', wordCount: '', customTag: '', canUpdate: false };
const localJson = io.BookshelfIO.serialize([localBook]);
eq(JSON.parse(localJson).length, 1, '本地书能进书单（不受 canUpdate 影响）');

console.log(`═════ ${pass} 通过 / ${fail} 失败 ═════`);
process.exit(fail > 0 ? 1 : 0);
