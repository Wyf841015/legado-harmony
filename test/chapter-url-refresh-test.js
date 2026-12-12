/**
 * 章节直链时效过期自动更新（文字 + 漫画）接线验证。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const refresher = read('entry/src/main/ets/net/ChapterUrlRefresher.ets');
const reader = read('entry/src/main/ets/viewmodel/ReadBookViewModel.ets');
const manga = read('entry/src/main/ets/pages/MangaReaderPage.ets');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== 1. 重解析模块 ==');
ok('有时效参数判定', /looksTimeSensitive/.test(refresher) && refresher.includes('timestamp'));
ok('用 baseUrl 重请求目录', refresher.includes('HttpClient.get(tocBaseUrl'));
ok('按 index/标题对齐章节', refresher.includes('chapterIndex < chapters.length') && refresher.includes('chapters[i].title === chapterTitle'));
ok('返回新绝对 URL', refresher.includes('fresh.getAbsoluteURL()'));

console.log('\n== 2. 文字书接入 ==');
ok('引入重解析', reader.includes('ChapterUrlRefresher'));
ok('失败时重试', reader.includes('retryWithFreshChapterUrl'));
ok('isRetry 防死循环', /readNetworkContent\(chapter: BookChapter, isRetry/.test(reader));
ok('只对时效 URL 触发', (reader.match(/looksTimeSensitive\(url\)/g) || []).length >= 2);
ok('清旧缓存再重试', reader.includes('ChapterCache.removeChapter'));

console.log('\n== 3. 漫画接入 ==');
ok('引入重解析', manga.includes('ChapterUrlRefresher'));
ok('失败时重试', manga.includes('retryMangaWithFreshUrl'));
ok('isRetry 防死循环', /fetchContentForManga\(isRetry/.test(manga));
ok('只对时效 URL 触发', (manga.match(/looksTimeSensitive\(url\)/g) || []).length >= 2);

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
console.log('\n== 4. 漫画图片签名过期自动刷新 ==');
ok('onError 检测时效图片', manga.includes('looksTimeSensitive(p.url)'));
ok('每章只刷新一次防死循环', manga.includes('imageRefreshRetried'));
ok('换章时重置标志', manga.includes('this.imageRefreshRetried = false'));
ok('清缓存后重抓正文', manga.includes('ChapterCache.removeChapter(this.bookUrl, this.chapterIndex)'));
ok('刷新后重解析图片', manga.includes('MangaPageParser.parse(fresh, this.currentBaseUrl)'));

console.log(`\n合计（含图片刷新） ${pass + fail} 项\n`);

process.exit(fail > 0 ? 1 : 0);
