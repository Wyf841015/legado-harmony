/**
 * 缓存维护纯逻辑单测（core/CacheMaintenance.ets）。
 *
 * 这是"会删文件"的功能，判断口径错一次就是删掉用户还在读的书缓存。所以重点钉住：
 *   ① 书架里还在的书**绝不能**被判成孤儿
 *   ② bookUrl 为空（meta 损坏）的不能算孤儿 —— 无法判断归属时宁可留着
 *   ③ 勾选/删除列表只取勾上的、且 url 非空
 *   ④ 确认文案要写清数量与占用（用户点删除前必须知道删多少）
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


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
    if (!spec.startsWith('.')) return {};
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};   // ChapterCache 依赖设备侧模块，本测试只要类型
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const M = loadEts(path.join(ETS, 'core/CacheMaintenance.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + JSON.stringify(x) : ''}`); }
};

/** 造一条缓存条目（对齐 service/ChapterCache.BookCacheEntry 字段） */
const entry = (bookUrl, bookName, bytes, chapters, dirName) => ({
  bookUrl,
  bookName,
  dirName: dirName === undefined ? `dir_${bookName}` : dirName,
  chapterCount: chapters,
  bytes,
  lastWriteAt: 0,
  lastReadAt: 0,
});

console.log('\n== 1. 分类：孤儿 / 保留 / 无法判断 ==');
{
  const entries = [
    entry('https://a.com/book/1', '书A', 1000, 10),
    entry('https://a.com/book/2', '书B', 2000, 20),
    entry('https://a.com/book/3', '已删的书C', 5000, 50),
    entry('', '', 300, 3, 'orphan_dir_no_meta'),
  ];
  const shelf = ['https://a.com/book/1', 'https://a.com/book/2'];
  const r = M.classifyCacheEntries(entries, shelf);

  ok('孤儿 1 本（书C）', r.orphans.length === 1, r.orphans.length);
  ok('孤儿是书C', r.orphans[0].bookName === '已删的书C', r.orphans[0].bookName);
  ok('保留 2 本', r.keptCount === 2, r.keptCount);
  ok('无法判断 1 本（meta 缺失）', r.unknown.length === 1, r.unknown.length);
  ok('无法判断的不算孤儿', r.orphans.every((o) => o.bookUrl.length > 0));
  ok('总书数 4', r.totalBooks === 4, r.totalBooks);
  ok('总字节累加', r.totalBytes === 8300, r.totalBytes);
  ok('孤儿字节只算孤儿', r.orphanBytes() === 5000, r.orphanBytes());
  ok('孤儿章节只算孤儿', r.orphanChapters() === 50, r.orphanChapters());
}

console.log('\n== 2. 书架里还在的书绝不误删 ==');
{
  const entries = [entry('u1', '在读的书', 100, 1)];
  const r = M.classifyCacheEntries(entries, ['u1', 'u2', 'u3']);
  ok('没有孤儿', r.hasOrphans() === false);
  ok('保留数 1', r.keptCount === 1);
  ok('摘要说明都有对应书籍', r.summary().indexOf('没有孤立缓存') > 0, r.summary());
}

console.log('\n== 3. 空缓存 / 全空书架 ==');
{
  const r0 = M.classifyCacheEntries([], []);
  ok('空缓存摘要', r0.summary() === '还没有任何章节缓存', r0.summary());
  ok('空缓存没孤儿', r0.hasOrphans() === false);

  // 书架空但缓存有内容 → 全是孤儿
  const r1 = M.classifyCacheEntries([entry('u1', 'x', 10, 1), entry('u2', 'y', 20, 2)], []);
  ok('书架空时缓存全成孤儿', r1.orphans.length === 2, r1.orphans.length);
  ok('摘要提示占多少', r1.summary().indexOf('占') > 0, r1.summary());
}

console.log('\n== 4. 排序（大的在前）==');
{
  const entries = [
    entry('u1', '小', 100, 1),
    entry('u2', '大', 9000, 5),
    entry('u3', '中', 1000, 3),
  ];
  const r = M.classifyCacheEntries(entries, []);
  ok('孤儿按字节降序', r.orphans[0].bookName === '大' && r.orphans[2].bookName === '小',
    r.orphans.map((o) => o.bookName).join(','));
}

console.log('\n== 5. 勾选与删除列表 ==');
{
  const r = M.classifyCacheEntries([
    entry('u1', 'a', 10, 1), entry('u2', 'b', 20, 2), entry('u3', 'c', 30, 3),
  ], []);
  ok('默认都没勾', M.selectedUrls(r.orphans).length === 0);
  M.setAllSelected(r.orphans, true);
  ok('全选后 3 个', M.selectedUrls(r.orphans).length === 3, M.selectedUrls(r.orphans));
  r.orphans[0].selected = false;
  ok('取消一个后 2 个', M.selectedUrls(r.orphans).length === 2, M.selectedUrls(r.orphans));
  ok('全不选', M.setAllSelected(r.orphans, false).every((o) => !o.selected));

  // toggleRow / toggleAllRows 必须返回**新对象**（@State 靠引用变化重渲染）
  const r2 = M.classifyCacheEntries([entry('v1','x',10,1), entry('v2','y',20,2)], []);
  const after = M.toggleRow(r2, 1, true);
  ok('toggleRow 返回新对象', after !== r2);
  ok('toggleRow 只勾目标行', after.orphans[1].selected === true && after.orphans[0].selected === false,
    after.orphans.map((o) => o.selected).join(','));
  ok('原对象未被改动', r2.orphans[1].selected === false);
  ok('toggleRow 保留统计字段', after.totalBooks === r2.totalBooks && after.totalBytes === r2.totalBytes);
  const all = M.toggleAllRows(r2, true);
  ok('toggleAllRows 返回新对象', all !== r2);
  ok('toggleAllRows 全勾', M.selectedUrls(all.orphans).length === 2, M.selectedUrls(all.orphans).length);
  ok('全选按钮文案用的判定正确',
    M.selectedUrls(all.orphans).length === all.orphans.length);
}

console.log('\n== 6. 确认文案 ==');
{
  const r = M.classifyCacheEntries([entry('u1', 'a', 2048, 7), entry('u2', 'b', 1024, 3)], []);
  ok('没勾选时提示', M.confirmText(r.orphans) === '还没有勾选任何书', M.confirmText(r.orphans));
  M.setAllSelected(r.orphans, true);
  const text = M.confirmText(r.orphans);
  ok('含书数', text.indexOf('2 本书') > 0, text);
  ok('含章节数', text.indexOf('10 章') > 0, text);
  ok('含占用', text.indexOf('KB') > 0, text);
  ok('说明不影响在读的书', text.indexOf('不影响') > 0, text);
}

console.log('\n== 7. 删除结果文案 ==');
{
  ok('全部成功', M.deleteSummary(3, 4096, 0) === '已清理 3 本，释放 4 KB',
    M.deleteSummary(3, 4096, 0));
  ok('有失败时如实说', M.deleteSummary(2, 1024, 1).indexOf('1 本失败') > 0,
    M.deleteSummary(2, 1024, 1));
}

console.log('\n== 8. 字节格式化 ==');
{
  ok('小于 1KB 用 B', M.formatBytes(300) === '300 B', M.formatBytes(300));
  ok('KB', M.formatBytes(2048) === '2 KB', M.formatBytes(2048));
  ok('MB', M.formatBytes(5 * 1024 * 1024) === '5 MB', M.formatBytes(5 * 1024 * 1024));
  ok('GB', M.formatBytes(3 * 1024 * 1024 * 1024) === '3 GB', M.formatBytes(3 * 1024 * 1024 * 1024));
  ok('一位小数', M.formatBytes(1536) === '1.5 KB', M.formatBytes(1536));
  ok('负数按 0', M.formatBytes(-5) === '0 B', M.formatBytes(-5));
  ok('NaN 按 0', M.formatBytes(NaN) === '0 B', M.formatBytes(NaN));
}

console.log('\n== 9. 显示名兜底 ==');
{
  const r = M.classifyCacheEntries([entry('u1', '', 10, 1, 'dir_xyz')], []);
  ok('书名为空退回目录名', r.orphans[0].displayName() === 'dir_xyz', r.orphans[0].displayName());
  const r2 = M.classifyCacheEntries([entry('u2', '有名', 10, 1, 'd')], []);
  ok('有书名用书名', r2.orphans[0].displayName() === '有名');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
