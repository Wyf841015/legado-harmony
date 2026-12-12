/**
 * P1-3 离线整书缓存签名刷新验证（审计 P1-3）。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const dl = read('entry/src/main/ets/service/BookDownloader.ets');
const toc = read('entry/src/main/ets/pages/TocPage.ets');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== P1-3 离线缓存签名刷新 ==');
ok('ChapterRef 带 baseUrl', /baseUrl\?: string/.test(dl));
ok('Provider 有 urlRefresher 字段', dl.includes('private urlRefresher'));
ok('Provider 有 setUrlRefresher', dl.includes('setUrlRefresher(fn:'));
ok('失败时判时效签名', dl.includes('looksTimeSensitive(chapter.url)'));
ok('换链后重试一次', dl.includes('req.url = fresh') && dl.includes('resp = await HttpClient.request(req)'));
ok('TocPage 注入 refresher', toc.includes('provider.setUrlRefresher('));
ok('TocPage 用 refreshChapterUrl', toc.includes('refreshChapterUrl(this.sourceEntity'));
ok('TocChapterRef 带 baseUrl', /class TocChapterRef[\s\S]*baseUrl: string = ''/.test(toc));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
