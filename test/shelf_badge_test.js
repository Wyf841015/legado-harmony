/**
 * 搜索结果的「已在书架」标记（书架查重）回归测试
 *
 * 运行：node test/shelf_badge_test.js
 *
 * ## 修的是什么
 *
 * 用户报：**书源搜索时很多书没在书架，却显示「已在书架」**。
 *
 * 根因不是匹配算法，是**查重索引的数据口径不对**：书架列表会把带 notShelf 位(1024)
 * 的书过滤掉（`BookDao.filterNotShelfItem`），而 `SearchViewModel.loadShelfIndex()`
 * 读的是 `SELECT * FROM books`（`getAllBooks`），把那些「在库里但不在书架」的书
 * （缓存下载、从书单/发现打开过但没加进书架的）也算进了查重集合。
 *
 * 这里钉住三条口径：
 *   1. 带 notShelf 位的书**不参与**查重；
 *   2. bookUrl 为空的书不参与按地址查重（否则会跟所有空地址候选互相命中）；
 *   3. 书名解析不出来的行不参与「同名同作者」查重（空键会误命中一片）。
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
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      try { return require(spec); } catch (e) { return {}; }
    }
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const { SearchViewModel } = loadEts(path.join(ETS, 'viewmodel/SearchViewModel.ets'));
const { Book, BOOK_TYPE_NOT_SHELF } = loadEts(path.join(ETS, 'core/Book.ets'));

let pass = 0;
let fail = 0;
const eq = (name, actual, expected) => {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name} → 期望 ${e}，实际 ${a}`);
  }
};

function book(fields) {
  const b = new Book();
  b.name = fields.name === undefined ? '' : fields.name;
  b.author = fields.author === undefined ? '' : fields.author;
  b.bookUrl = fields.bookUrl === undefined ? '' : fields.bookUrl;
  b.origin = fields.origin === undefined ? 'https://a.com' : fields.origin;
  if (fields.notShelf === true) {
    b.type = BOOK_TYPE_NOT_SHELF;
  }
  return b;
}
const candidate = (name, author, bookUrl) => ({ name, author, bookUrl });

/* ── 书架：正常书 + 三种"在库里但不算在架 / 无意义"的行 ── */
const SHELF = [
  book({ name: '剑来', author: '烽火戏诸侯', bookUrl: 'https://a.com/book/1' }),
  book({ name: '诡秘之主', author: '', bookUrl: 'https://b.com/book/9' }),
  // 缓存下载 / 书单里打开过但没加书架：带 notShelf 位
  book({ name: '万相之王', author: '天蚕土豆', bookUrl: 'https://c.com/book/7', notShelf: true }),
  // 脏数据：地址为空
  book({ name: '无址书', author: '某人', bookUrl: '' }),
  // 脏数据：书名空（键会退化成 '\u0001<author>'）
  book({ name: '', author: '佚名', bookUrl: 'https://d.com/book/0' }),
];

const vm = new SearchViewModel(null, { getAllBooks: async () => SHELF });

(async () => {
  await vm.loadShelfIndex();

  console.log('\n== 1. 正常书照旧判在架 ==');
  eq('同源同书 → 在架', vm.isInShelf(candidate('剑来', '烽火戏诸侯', 'https://a.com/book/1')), true);
  eq('别源同书（名+作者命中）→ 在架', vm.isInShelf(candidate('剑来', '烽火戏诸侯', 'https://x.com/1')), true);
  eq('书架里作者为空的书，同书同作者也命中',
    vm.isInShelf(candidate('诡秘之主', '', 'https://y.com/2')), true);

  console.log('\n== 2. notShelf 的书不该算「已在书架」（本次修复点）==');
  eq('与 notShelf 书同源同址 → 不在架',
    vm.isInShelf(candidate('万相之王', '天蚕土豆', 'https://c.com/book/7')), false);
  eq('与 notShelf 书同名同作者（别的源）→ 不在架',
    vm.isInShelf(candidate('万相之王', '天蚕土豆', 'https://z.com/9')), false);
  eq('查重索引里确实不含它',
    vm.shelfUrls.has('https://c.com/book/7'), false);

  console.log('\n== 3. 空值不互相命中 ==');
  eq('候选 bookUrl 为空 → 不因库里也有空地址而判在架',
    vm.isInShelf(candidate('另一本书', '另一作者', '')), false);
  eq('候选书名空、作者与库中空名行相同 → 不判在架',
    vm.isInShelf(candidate('', '佚名', 'https://q.com/1')), false);
  eq('候选书名空、作者空 → 不判在架',
    vm.isInShelf(candidate('', '', '')), false);

  console.log('\n== 4. 完全无关的书 ==');
  eq('书名作者地址都不同 → 不在架',
    vm.isInShelf(candidate('宿命之环', '爱潜水的乌贼', 'https://n.com/3')), false);

  console.log('\n' + '═'.repeat(56));
  console.log(`断言：${pass} 通过 / ${fail} 失败`);
  if (fail === 0) {
    console.log('✓ 全部通过');
  }
  process.exit(fail === 0 ? 0 : 1);
})().catch((e) => {
  console.error('未捕获异常：', e);
  process.exit(1);
});
