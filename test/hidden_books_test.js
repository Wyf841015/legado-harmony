/**
 * 「隐藏书」必须真隐藏、且可逆
 *
 * 运行：node test/hidden_books_test.js
 *
 * ## 修的是什么
 *
 * `BookshelfViewModel` 的注释写着「隐藏后从公开书架消失（本地立即移除，不再 queryShelf）」——
 * 也就是隐藏只改了当次会话的内存列表：
 *   · `flowBookShelf*` 的 SQL 里**没有** `isPrivate = 0`，重启后书又回到书架；
 *   · `readShelfItem` 根本不读 `isPrivate` 列，书架侧看不见这个标记；
 *   · `getHiddenBookUrls()` 全工程零调用，`hideBook(url, false)` 没有任何 UI 入口 ——
 *     隐藏是单向的，藏起来的书再也找不回来（Toast 还指向一个实际跳「缓存管理」的菜单）。
 *
 * ## 这套断言
 *
 * 1. 书架 SQL 口径：`SHELF_VISIBLE_FILTER` = 公开分组 + `isPrivate = 0`，
 *    且书架列表/计数/预览全走它（不再有裸 `PUBLIC_BOOK_FILTER` 漏网）；
 * 2. VM 行为：能列出隐藏书、能把书放回书架（并发起重新查库）。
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
const STUBS = {
  '@kit.ArkTS': { util: { TextDecoder: { create: () => ({ decodeToString: (u8) => Buffer.from(u8).toString('utf8') }) } } },
  '@kit.CryptoArchitectureKit': { cryptoFramework: {} },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.NetworkKit': { http: { createHttp: () => ({ request: async () => ({ responseCode: 200, result: new ArrayBuffer(0), header: {} }), destroy() {} }) } },
};
const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      if (STUBS[spec] !== undefined) return STUBS[spec];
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

let pass = 0;
let fail = 0;
const ok = (name, cond, detail) => {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`); }
};

(async () => {
console.log('== 1. 书架 SQL 口径（DAO 源码级断言）==');
{
  const dao = fs.readFileSync(path.join(ETS, 'data/dao/BookDao.ets'), 'utf8');

  ok('定义了 SHELF_VISIBLE_FILTER',
    /const SHELF_VISIBLE_FILTER: string =\s*\n?\s*PUBLIC_BOOK_FILTER \+ ' AND COALESCE\(isPrivate, 0\) = 0'/.test(dao));
  ok('定义了 HIDDEN_BOOK_FILTER',
    /const HIDDEN_BOOK_FILTER: string = 'COALESCE\(isPrivate, 0\) = 1'/.test(dao));
  ok('有 flowHiddenBooks()', /async flowHiddenBooks\(\)/.test(dao));

  // 书架投影 / 计数 / 预览 一律走可见口径
  const visibleUses = (dao.match(/SHELF_VISIBLE_FILTER/g) || []).length;
  ok('SHELF_VISIBLE_FILTER 覆盖 50+ 处', visibleUses >= 50, `实际 ${visibleUses}`);

  // 除了常量定义处，不应再有裸 PUBLIC_BOOK_FILTER 出现在 SQL 里
  const lines = dao.split('\n');
  const badLines = [];
  for (let i = 0; i < lines.length; i++) {
    const l = lines[i];
    if (l.indexOf('PUBLIC_BOOK_FILTER') < 0) continue;
    const t = l.trim();
    if (t.startsWith('*') || t.startsWith('//') || t.startsWith('/*')) continue;
    if (t.startsWith('const PUBLIC_BOOK_FILTER')) continue;
    if (t.startsWith('const SHELF_VISIBLE_FILTER')) continue;
    if (t.indexOf("PUBLIC_BOOK_FILTER + ' AND COALESCE") >= 0) continue;
    badLines.push(`${i + 1}: ${t}`);
  }
  ok('没有漏网的裸 PUBLIC_BOOK_FILTER SQL', badLines.length === 0, badLines.slice(0, 3).join(' | '));
}

console.log('\n== 2. VM：列出隐藏书 / 放回书架 ==');
{
  const { BookshelfViewModel } = loadEts(path.join(ETS, 'viewmodel/BookshelfViewModel.ets'));

  const hidden = [
    { bookUrl: 'https://a.com/1', name: '藏起来的书甲', author: '某人' },
    { bookUrl: 'https://a.com/2', name: '藏起来的书乙', author: '' },
  ];
  const calls = [];
  const repo = {
    getHiddenBooks: async () => hidden.slice(),
    setBooksHidden: async (urls, isHidden) => { calls.push({ urls: urls.slice(), isHidden }); },
    queryShelf: async () => [],
    getSystemGroupCounts: async () => [],
    getAllRecords: async () => [],
  };

  const vm = new BookshelfViewModel(repo);
  const n = await vm.loadHiddenBooks();
  ok('拉到 2 本隐藏书', n === 2, `实际 ${n}`);
  ok('列表里是那两本', vm.hiddenBooks.length === 2 && vm.hiddenBooks[0].name === '藏起来的书甲');

  const done = await vm.unhideBook('https://a.com/1');
  ok('取消隐藏返回 true', done === true);
  ok('调用 setBooksHidden(urls, false)',
    calls.length === 1 && calls[0].isHidden === false &&
    calls[0].urls[0] === 'https://a.com/1',
    JSON.stringify(calls));
  ok('本地隐藏列表只剩 1 本', vm.hiddenBooks.length === 1 && vm.hiddenBooks[0].bookUrl === 'https://a.com/2');

  // 空 url 不该发请求
  const before = calls.length;
  const nope = await vm.unhideBook('');
  ok('空 bookUrl 直接返回 false', nope === false && calls.length === before);
}

console.log('\n== 3. VM：仓储不可用 / 读取失败时不炸 ==');
{
  const { BookshelfViewModel } = loadEts(path.join(ETS, 'viewmodel/BookshelfViewModel.ets'));
  const badRepo = { getHiddenBooks: async () => { throw new Error('db closed'); } };
  const vm = new BookshelfViewModel(badRepo);
  const n = await vm.loadHiddenBooks();
  ok('读取失败返回 0', n === 0);
  ok('列表为空而不是残留旧值', vm.hiddenBooks.length === 0);
}

console.log('\n== 4. 书架页有可逆入口（UI 源码级断言）==');
{
  const page = fs.readFileSync(path.join(ETS, 'pages/BookshelfPage.ets'), 'utf8');
  ok('菜单里有「显示隐藏的书」', page.indexOf('显示隐藏的书') >= 0);
  ok('有 openHiddenBooks()', /private openHiddenBooks\(\)/.test(page));
  // 2026-12-11：迁到系统半模态后方法名改为 hiddenBooksSheetContent（内容不变）
  ok('有 hiddenBooksSheetContent 面板', /hiddenBooksSheetContent\(\)/.test(page));
  ok('隐藏后的 Toast 指向真实入口',
    page.indexOf('书架菜单「显示隐藏的书」') >= 0,
    '仍指向不存在的「书架管理」');
  ok('原来名不符实的「书架管理 → CacheManagePage」已改名为缓存管理',
    page.indexOf("{ value: '书架管理'") < 0);
}

console.log('\n' + '═'.repeat(56));
console.log(`断言：${pass} 通过 / ${fail} 失败`);
if (fail === 0) console.log('✓ 全部通过');
process.exit(fail === 0 ? 0 : 1);

})().catch((e) => {
  console.error('未捕获异常：', e);
  process.exit(1);
});
