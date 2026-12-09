/**
 * 有声书播放修复的静态验证（AudioPlayPage.ets）。
 *
 * 这些改动都在 @Component 内（不能直接 import 到 Node），用源码断言检查关键模式存在，
 * 配合 media_url_extractor_test.js 的纯函数运行时测试。真机行为需另行验证。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const __ROOT = path.join(__dirname, '..');
const src = fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/pages/AudioPlayPage.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond, detail) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name + (detail ? ' — ' + detail : '')); }
}

console.log('\n== 1. 书源 header/cookie 透传 ==');
ok('加载书源提到抓页面之前', src.indexOf('this.requestHeaders = this.buildHeaders(source, url)') < src.indexOf('const page: StrResponse = await this.fetchChapterPage(url)'));
ok('用 getHeaderMap 取书源 header', src.includes('source.getHeaderMap(DEFAULT_SOURCE_UA, true)'));
ok('补 Cookie', src.includes('CookieStore.getCookieSync(source.getKey())'));
ok('抓页面用 requestHeaders', src.includes('HttpClient.get(pageUrl, this.requestHeaders)'));
ok('AVPlayer 用 createMediaSourceWithUrl 带 header', src.includes('media.createMediaSourceWithUrl(this.mediaUrl, headers)'));
ok('不再用无 header 的 created.url=', !src.includes('created.url = this.mediaUrl'));

console.log('\n== 2. 切章竞态（playerGeneration）==');
ok('startPlayback 递增代次', src.includes('const gen: number = ++this.playerGeneration'));
ok('迟到回调释放旧 player', src.includes('created.release().catch'));
ok('每个事件都校验代次', (src.match(/if \(gen !== this\.playerGeneration\)/g) || []).length >= 4);
ok('releasePlayer 递增代次', src.indexOf('this.playerGeneration++') > src.indexOf('private releasePlayer()'));

console.log('\n== 3. 播完自动下一章 ==');
ok('completed 调 switchChapter(1)', /completed gen=\$\{gen\}[\s\S]{0,200}switchChapter\(1\)/.test(src));

console.log('\n== 4. 断点续读末尾守卫 ==');
ok('用 p.duration 而非 this.duration 做守卫', src.includes('p.duration / 1000') && src.includes('durSec > 0 && sec >= durSec - 1'));
ok('不再用恒真的 this.duration<=0 守卫', !src.includes('this.duration <= 0 || sec < this.duration - 1'));

console.log('\n== 5. 等 initialized 再 prepare（修 idle 状态 prepare 崩溃）==');
ok('有 prepareAndPlay 方法', src.includes('private prepareAndPlay('));
ok('idle 状态不 prepare，等 stateChange',
  src.includes("state === 'idle'") && src.includes('等 initialized'));
ok('stateChange(prepared) 里调 play（不等 prepare().then）',
  src.includes("state === 'prepared' && !this.playing") &&
  src.includes("stateChange(prepared) gen=${gen} → play()"));
ok('prepare().then 里不调 play',
  !/prepare\(\)\.then\([\s\S]{0,400}p\.play\(\)/.test(src));

console.log('\n== 6. HLS m3u8 显式 MIME ==');
ok('m3u8 调 setMimeType(APPLICATION_M3U8)',
  src.includes("indexOf('.m3u8') >= 0") && src.includes('media.AVMimeTypes.APPLICATION_M3U8'));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
