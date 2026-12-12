/** P2-4 ChapterCache URL 校验验证 */
'use strict';
const fs = require('fs'), path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const cache = read('entry/src/main/ets/service/ChapterCache.ets');
const vm = read('entry/src/main/ets/viewmodel/ReadBookViewModel.ets');
let pass = 0, fail = 0;
function ok(n, c) { if (c) { pass++; console.log(`  ✓ ${n}`); } else { fail++; console.log(`  ✗ ${n}`); } }
console.log('\n== P2-4 缓存 URL 校验 ==');
ok('read 带 expectedUrl', /read\(bookUrl: string, index: number, expectedUrl: string = ''\)/.test(cache));
ok('readContent 带 expectedUrl', /readContent\(bookUrl: string, index: number, expectedUrl: string = ''\)/.test(cache));
ok('url 不符视为未命中', cache.includes('entry.url !== expectedUrl'));
ok('兼容旧格式无 url 头', cache.includes('entry.url.length > 0'));
ok('主阅读路径传 chapter.url', vm.includes('ChapterCache.readContent(this.bookUrl, chapter.index, chapter.url)'));
console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
