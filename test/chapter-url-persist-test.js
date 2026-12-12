/**
 * P1-2 章节新直链回写 DB 验证（审计 docs/BOOK-SOURCE-URL-EXPIRY-AUDIT-2026-12-13.md）。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const dao = read('entry/src/main/ets/data/dao/BookChapterDao.ets');
const repo = read('entry/src/main/ets/data/repository/ChapterRepository.ets');
const vm = read('entry/src/main/ets/viewmodel/ReadBookViewModel.ets');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== P1-2 新直链回写 DB ==');
ok('DAO 加 deleteByUrl', dao.includes('async deleteByUrl(bookUrl: string, url: string)'));
ok('删除按复合主键', dao.includes('delete from chapters where bookUrl = ? and url = ?'));
ok('Repository 加 replaceChapterUrl', repo.includes('async replaceChapterUrl(bookUrl: string, chapter: BookChapter, oldUrl: string)'));
ok('事务内删旧插新', repo.includes('deleteByUrl(bookUrl, oldUrl)') && repo.includes('insert([chapter])'));
ok('刷新成功后回写', vm.includes('this.chapterRepo.replaceChapterUrl(this.bookUrl, chapter, oldUrl)'));
ok('回写失败不影响本次阅读', vm.includes('新直链回写 DB 失败（本次会话仍可读）'));
ok('记录旧 URL 再改', vm.includes('const oldUrl: string = chapter.url;') && vm.includes('chapter.url = result.url;'));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
