/**
 * P1-1 正文插图签名过期自动整章刷新验证（审计 P1-1）。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const reader = read('entry/src/main/ets/pages/ReaderPage.ets');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== P1-1 正文插图签名刷新 ==');
ok('引入 looksTimeSensitive', reader.includes('looksTimeSensitive'));
ok('retryImage 判时效签名', /looksTimeSensitive\(url\).*imageRefreshRetriedChapter/.test(reader));
ok('每章限一次防死循环', reader.includes('imageRefreshRetriedChapter'));
ok('靠 chapterIndex 区分换章（不在 afterChapterLoaded 重置）', !/afterChapterLoaded\(\): void \{\s*this\.imageRefreshRetriedChapter/.test(reader));
ok('整章重抓复用 refreshCurrentChapter', reader.includes('this.vm.refreshCurrentChapter()'));
ok('重抓成功后重建分页', /refreshCurrentChapter\(\)\.then.*afterChapterLoaded/s.test(reader));
ok('清旧图片状态', reader.includes('this.imagePixels = new Map<string, image.PixelMap>()') && reader.includes('ReaderImageLoader.resetFailures()'));
ok('提示用户', reader.includes('图片链接已过期，已自动更新后重新加载'));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
