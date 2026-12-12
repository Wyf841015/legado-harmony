/**
 * 目录跳转参数回归：进入目录页必须带当前阅读章（chapterIndex），
 * 否则目录的「定位当前阅读」失效、点章后无法从当前章继续。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/pages', p), 'utf8');

const toc = read('TocPage.ets');
const bookInfo = read('BookInfoPage.ets');
const manga = read('MangaReaderPage.ets');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== 1. TocPage 消费 chapterIndex ==');
ok('TocParams 有 chapterIndex 字段', /class TocParams[\s\S]*?chapterIndex:\s*number/.test(toc));
ok('aboutToAppear 读 chapterIndex', toc.includes('this.currentIndex = params.chapterIndex'));
ok('openChapter 普通路径传 chapterIndex', toc.includes('chapterIndex: c.index'));
ok('returnRoute 路径写令牌', toc.includes("setOrCreate<number>('playerPendingChapterIndex'"));

console.log('\n== 2. 各入口传 chapterIndex ==');
// BookInfoPage：之前漏传，导致进目录无当前章
const tocCall = bookInfo.match(/url: 'pages\/TocPage'[\s\S]{0,200}?\}\)/);
ok('BookInfoPage 进目录带 durChapterIndex', tocCall !== null && tocCall[0].includes('chapterIndex: this.vm.durChapterIndex'));
// MangaReaderPage：之前漏 bookName
const mangaCall = manga.match(/url: 'pages\/TocPage'[\s\S]{0,200}?\}\)/);
ok('MangaReaderPage 进目录带 bookName', mangaCall !== null && mangaCall[0].includes('bookName: this.bookName'));
ok('MangaReaderPage 进目录带 chapterIndex', mangaCall !== null && mangaCall[0].includes('chapterIndex: this.chapterIndex'));

console.log('\n== 3. 目录预览跳阅读按类型 ==');
ok('BookInfoPage 预览用 readerRouteOf', bookInfo.includes('url: readerRouteOf(this.vm.bookTypeBits())'));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
