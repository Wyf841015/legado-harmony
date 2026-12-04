/**
 * 搜索结果的「已在书架」标记（书架查重）回归测试
 *
 * 运行：node test/shelf_badge_test.js
 *
 * ## 修的是什么
 *
 * 用户报：**书源搜索时很多书没在书架，却显示「已在书架」；点进去还跳到书架里另一本书**。
 *
 * 两层根因：
 *   1. 查重索引口径不对：书架列表会过滤 notShelf(1024) 与私有分组，
 *      而旧实现读 `SELECT * FROM books`，把「在库里但不在书架」的书也算进去；
 *   2. 查重键不对：旧实现除 bookUrl 外还按「书名 + 作者」命中，
 *      并且只看地址不看来源 —— 别的源的同名书、同址异源的书都会误报在架，
 *      点了就会落进书架里那本书（见 BookInfoPage 的 fromSearch 分支）。
 *
 * 这里钉住四条口径：
 *   1. 带 notShelf 位 / 私有分组的书**不参与**查重；
 *   2. bookUrl 为空的书不参与查重；
 *   3. 只认「来源 + 详情地址」，同名同作者不再算在架；
 *   4. 候选没带 origin 时才退化为纯地址匹配（兼容老数据 / 测试替身）。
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
  b.origin = fields.origin === undefined ? '' : fields.origin;
  if (fields.notShelf === true) {
    b.type = BOOK_TYPE_NOT_SHELF;
  }
  return b;
}
const candidate = (name, author, bookUrl, origin = '') => ({ name, author, bookUrl, origin });

/* ── 书架：正常书 + 三种"在库里但不算在架 / 无意义"的行 ── */
const SHELF = [
  book({ name: '剑来', author: '烽火戏诸侯', bookUrl: 'https://a.com/book/1', origin: 'https://a.com' }),
  book({ name: '诡秘之主', author: '', bookUrl: 'https://b.com/book/9', origin: 'https://b.com' }),
  // 缓存下载 / 书单里打开过但没加书架：带 notShelf 位
  book({ name: '万相之王', author: '天蚕土豆', bookUrl: 'https://c.com/book/7', origin: 'https://c.com', notShelf: true }),
  // 脏数据：地址为空
  book({ name: '无址书', author: '某人', bookUrl: '', origin: 'https://d.com' }),
  // 脏数据：书名空
  book({ name: '', author: '佚名', bookUrl: 'https://d.com/book/0', origin: 'https://d.com' }),
];

const vm = new SearchViewModel(null, { getAllBooks: async () => SHELF });

(async () => {
  await vm.loadShelfIndex();

  console.log('\n== 1. 只按「来源 + 地址」判在架 ==');
  eq('同源同址 → 在架',
    vm.isInShelf(candidate('剑来', '烽火戏诸侯', 'https://a.com/book/1', 'https://a.com')), true);
  eq('同名同作者但别源异址 → 不在架（本次修复点）',
    vm.isInShelf(candidate('剑来', '烽火戏诸侯', 'https://x.com/1', 'https://x.com')), false);
  eq('同址但来源不同 → 不在架（点进去不该跳到书架那本）',
    vm.isInShelf(candidate('剑来', '烽火戏诸侯', 'https://a.com/book/1', 'https://x.com')), false);
  eq('书架里作者为空的书，同源同址仍命中',
    vm.isInShelf(candidate('诡秘之主', '', 'https://b.com/book/9', 'https://b.com')), true);
  eq('候选没带 origin 时退化为地址匹配',
    vm.isInShelf(candidate('剑来', '烽火戏诸侯', 'https://a.com/book/1')), true);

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

  console.log('\n== 5. 查重索引取自「书架可见」口径（本次修复的第二个点）==');
  {
    // 私有分组里的书：书架列表看不到（SQL 层 PUBLIC_BOOK_FILTER 过滤），
    // 但 SELECT * FROM books 能读到。真实过滤在 SQL 里，这里用仓储替身模拟。
    const privateBook = book({ name: '私密书', author: '神秘人', bookUrl: 'https://p.com/1', origin: 'https://p.com' });
    const publicBook = book({ name: '公开书', author: '某人', bookUrl: 'https://q.com/2', origin: 'https://q.com' });

    let usedPublicMethod = false;
    const repoWithPublic = {
      // 书架可见口径：只给公开的那本
      getPublicShelfBooks: async () => { usedPublicMethod = true; return [publicBook]; },
      getAllBooks: async () => [privateBook, publicBook],
    };
    const vm2 = new SearchViewModel(null, repoWithPublic);
    await vm2.loadShelfIndex();
    eq('用了 getPublicShelfBooks 这个口径', usedPublicMethod, true);
    eq('公开书 → 在架',
      vm2.isInShelf(candidate('公开书', '某人', 'https://q.com/2', 'https://q.com')), true);
    eq('私有分组的书 → 不在架（书架上看不到）',
      vm2.isInShelf(candidate('私密书', '神秘人', 'https://p.com/1', 'https://p.com')), false);

    // 老实现 / 只有 getAllBooks 的仓储：仍要能工作（兜底）
    let usedFallback = false;
    const legacyRepo = {
      getAllBooks: async () => { usedFallback = true; return [publicBook]; },
    };
    const vm3 = new SearchViewModel(null, legacyRepo);
    await vm3.loadShelfIndex();
    eq('没有 getPublicShelfBooks → 退回 getAllBooks 不报错', usedFallback, true);
    eq('兜底路径下公开书仍判在架',
      vm3.isInShelf(candidate('公开书', '某人', 'https://q.com/2')), true);
  }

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
