/**
 * 有声书播放修复的静态验证。
 *
 * 播放引擎逻辑已从 AudioPlayPage 移到 AudioSession.ets（全局会话），
 * 所以这些断言检查 AudioSession.ets；页面 UI 断言检查 AudioPlayPage.ets。
 * 这些改动都在 @Component/@class 内（不能直接 import 到 Node），用源码断言
 * 检查关键模式存在，配合 media_url_extractor_test.js 的纯函数运行时测试。
 * 真机行为需另行验证。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const __ROOT = path.join(__dirname, '..');
const page = fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/pages/AudioPlayPage.ets'), 'utf8');
const bridge = fs.readFileSync(
  path.join(__ROOT, 'entry/src/main/ets/playback/MediaSessionBridge.ets'), 'utf8');
const session = fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/playback/AudioSession.ets'), 'utf8');
const refresher = fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/net/AudioUrlRefresher.ets'), 'utf8');
const overlay = fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/ui/AudioFloatOverlay.ets'), 'utf8');
const ability = fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/entryability/EntryAbility.ets'), 'utf8');
const toc = fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/pages/TocPage.ets'), 'utf8');
const aloud = fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/pages/ReadAloudPage.ets'), 'utf8');
const src = page + '\n' + session + '\n' + overlay + '\n' + ability;

let pass = 0, fail = 0;
function ok(name, cond, detail) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name + (detail ? ' — ' + detail : '')); }
}

console.log('\n== 1. 书源 header/cookie 透传 ==');
ok('加载书源提到抓页面之前', session.indexOf('this.requestHeaders = this.buildHeaders(source, url)') < session.indexOf('const page: StrResponse = await this.fetchChapterPage(url)'));
ok('用 getHeaderMap 取书源 header', session.includes('source.getHeaderMap(DEFAULT_SOURCE_UA, true)'));
ok('补 Cookie', session.includes('CookieStore.getCookieSync(source.getKey())'));
ok('抓页面用 requestHeaders', session.includes('HttpClient.get(pageUrl, this.requestHeaders)'));
ok('AVPlayer 用 createMediaSourceWithUrl 带 header', session.includes('media.createMediaSourceWithUrl(this.mediaUrl, headers)'));
ok('不再用无 header 的 created.url=', !src.includes('created.url = this.mediaUrl'));

console.log('\n== 2. 切章竞态（generation）==');
/* ═══ 容器格式识别：动态接口必须探测 Content-Type，否则 AVPlayer 只吐 CONTAINER_ERR ═══ */

ok('起播前对无扩展名地址探测 Content-Type',
  session.includes('private async probeContentType(url: string): Promise<string>')
  && session.includes('req.method = RequestMethod.HEAD'));

ok('探测使用 HEAD 只看响应头（不读 body）',
  /const resp: StrResponse = await HttpClient\.request\(req\)/.test(session)
  && /HttpClient\.headerOf\(resp\.headers, 'content-type'\)/.test(session));

ok('HLS 的 Content-Type 覆盖 apple mpegurl 系列',
  session.includes('application/vnd.apple.mpegurl')
  && session.includes('application/x-mpegurl')
  && session.includes('private static isHlsContentType(contentType: string): boolean'));

ok('URL 带媒体扩展名时走快速路径（不额外往返）',
  /if \(looksLikeMediaUrl\(this\.mediaUrl\)\) \{\s*this\.createPlayer\(gen\);\s*return;/.test(session));

ok('探测结果是网页时给可读提示而不是抛 AV 错误码',
  /contentType\.indexOf\('text\/html'\) >= 0/.test(session)
  && session.includes('这个地址返回的是网页不是音频'));

ok('探测失败不阻断起播（catch 里仍建 player）',
  /探测异常，按原样尝试[\s\S]{0,120}?this\.createPlayer\(gen\)/.test(session));

ok('setMimeType 判定是「URL 字面 || Content-Type」并集',
  /this\.mediaUrl\.toLowerCase\(\)\.indexOf\('\.m3u8'\) >= 0\s*\|\|\s*AudioSession\.isHlsContentType\(this\.detectedContentType\)/.test(session));

ok('createPlayer 仍保留旧 player 释放与代次校验',
  session.includes('private createPlayer(gen: number): void')
  && /if \(gen !== this\.generation \|\| this\.released\)/.test(session)
  && session.includes('this.releasePlayerQuiet();'));

ok('startPlayback 递增代次', session.includes('const gen: number = ++this.generation'));
ok('迟到回调释放旧 player', session.includes('created.release().catch'));
ok('每个事件都校验代次', (session.match(/if \(gen !== this\.generation\)/g) || []).length >= 4);
ok('releasePlayer 递增代次', session.indexOf('this.generation++') > session.indexOf('private releasePlayer()'));

console.log('\n== 3. 播完自动下一章 ==');
ok('completed 调 switchChapter(1)', /completed[\s\S]{0,120}this\.switchChapter\(1\)/.test(session));

console.log('\n== 4. 断点续读末尾守卫 ==');
ok('用 p.duration 而非 this.duration 做守卫', session.includes('p.duration / 1000') && session.includes('durSec > 0 && sec >= durSec - 1'));
ok('不再用恒真的 this.duration<=0 守卫', !session.includes('this.duration <= 0 || sec < this.duration - 1'));

console.log('\n== 5. 等 initialized 再 prepare（修 idle 状态 prepare 崩溃）==');
ok('有 prepareAndPlay 方法', session.includes('private prepareAndPlay('));
ok('idle 状态不 prepare', session.includes("state === 'idle'"));
ok('stateChange(prepared) 里调 play（不等 prepare().then）',
  session.includes("state === 'prepared' && !this._playing"));
ok('prepare().then 里不调 play',
  !/prepare\(\)\.then\([\s\S]{0,400}p\.play\(\)/.test(session));

console.log('\n== 6. HLS m3u8 显式 MIME ==');
ok('m3u8 调 setMimeType(APPLICATION_M3U8)',
  session.includes("indexOf('.m3u8') >= 0") && session.includes('media.AVMimeTypes.APPLICATION_M3U8'));

console.log('\n== 7. 会话脱离页面存活 + 浮动条 ==');
ok('AudioSessionHolder 全局持有', page.includes('AudioSessionHolder.get()') && page.includes('AudioSessionHolder.set('));
ok('页面 detach 不 release（且带令牌，不误清别人绑的观察者）',
  page.includes('this.session.detach(this.observerToken)') &&
  session.includes('detach(token: number = -1)') &&
  session.includes('if (token >= 0 && token !== this.attachToken)'));
ok('浮动条浮层挂载', src.includes('AudioFloatOverlay.attach('));
ok('浮动条抑制控制', page.includes('AudioFloatOverlay.setSuppressed('));
ok('浮层轮询会话', src.includes('AudioSessionHolder.get() !== null'));

console.log('\n== 8. 播放页目录按钮（快速调取目录并切章播放）==');
ok('音频播放页有目录按钮', page.includes("accessibilityDescription('书籍目录')") &&
  page.includes("url: 'pages/TocPage'"));
ok('音频目录回跳播放页', page.includes("returnRoute: 'pages/AudioPlayPage'"));
ok('朗读页有目录按钮', aloud.includes("returnRoute: 'pages/ReadAloudPage'"));
ok('目录页记录来源播放页',
  toc.includes('returnRoute: string') && toc.includes('this.returnRoute = params.returnRoute'));
ok('AudioSession 支持跳指定章', session.includes('switchToChapter(target: number)'));
ok('目录点章用 back 而非 push（消除多层栈）', toc.includes('router.back();') &&
  toc.includes("AppStorage.setOrCreate<number>('playerPendingChapterIndex'"));
ok('音频页 onPageShow 消费待切章', page.includes('onPageShow(): void') &&
  page.includes("AppStorage.get<number>('playerPendingChapterIndex')"));
ok('音频接入实况窗(MediaSession)', session.includes('setupMediaSession') &&
  session.includes('new MediaSessionHooks()'));
ok('实况窗播控指向全局会话', session.includes('AudioSessionHolder.get()') &&
  session.includes('hooks.onNext'));
ok('后台保活（MediaSessionBridge.start 含长时任务）',
  fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/playback/MediaSessionBridge.ets'), 'utf8')
    .includes('startBackgroundRunning'));
ok('退出不销毁会话（onBackPress 返回 true）', page.includes('return true;') &&
  page.includes('onBackPress(): boolean'));
ok('封面传给实况窗', session.includes('loadCover(this.loadedCoverUrl)') &&
  session.includes('cover,') && session.includes('lastMediaCover'));
ok('朗读页启动踢掉音频（互斥，等实况窗撤干净）', aloud.includes('AudioSessionHolder.has()') &&
  aloud.includes('await AudioSessionHolder.releaseAsync()'));
ok('音频侧等朗读实况窗撤干净再建自己', page.includes('AloudSessionHolder.release().then') &&
  page.includes('this.attachSession(ctx)'));
ok('统一共享 AVSession（不再各 new 一个）', session.includes('MediaSessionBridge.shared()') &&
  !session.includes('new MediaSessionBridge()'));
ok('朗读 release 时撤实况窗', fs.readFileSync(
  path.join(__ROOT, 'entry/src/main/ets/playback/AloudSessionHolder.ets'), 'utf8')
  .includes('destroy(MediaSessionBridge.TAG_ALOUD)'));
ok('destroy 带归属校验（不拆对方会话）', bridge.includes('onlyOwner: string') &&
  bridge.includes('this.owner !== onlyOwner'));
ok('迟到的 destroy 收尾不停新会话的长时任务', bridge.includes('myEpoch === this.epoch'));
ok('start 记录归属与代际', bridge.includes('this.owner = tag;') && bridge.includes('this.epoch++;'));
ok('重建后清去重标记重推元数据', session.includes("this.lastMediaChapter = '';") &&
  session.includes('await this.syncMedia();'));
ok('音频页启动踢掉朗读（互斥）', page.includes('AloudSessionHolder.has()') &&
  page.includes('AloudSessionHolder.release()'));
ok('音频胶囊在朗读活跃时让位', overlay.includes('AloudSessionHolder.get() !== null') &&
  overlay.includes('!aloudActive'));
ok('会话被互斥释放后自愈重建',
  page.includes('this.session.isReleased()') && aloud.includes('this.session.isReleased()'));
ok('续听章节在建会话前定好（不先播第1章再跳）',
  /getNumber\(ctx, 'audioLastChapter_'[\s\S]{0,400}?this\.createSession\(\);/.test(page) &&
  !/switchToChapter\(last\)/.test(page));
ok('复用会话时未传章节则以会话实时进度为准',
  page.includes('const explicit: boolean = wantChapter >= 0 || this.hasChapterParam') &&
  page.includes('if (explicit && this.chapterIndex !== sessionIndex)'));

// ── 审查修复（2026-12-09 第二批）──
ok('目录回跳令牌先取后删（不残留）',
  /const pendingTs: number \| undefined = AppStorage\.get<number>\('playerPendingTs'\);[\s\S]{0,400}?AppStorage\.delete\('playerPendingChapterIndex'\)/.test(page) &&
  !/if \(pending !== undefined && pending >= 0 && pendingBook === this\.bookUrl && this\.session !== null\)/.test(page));
ok('令牌带目标路由 + 时效校验',
  page.includes("'playerPendingTarget'") && page.includes("'playerPendingTs'") &&
  page.includes('Date.now() - pendingTs < 60000'));
ok('会话未就绪时挂起待切章节（不丢用户点击）',
  page.includes('this.pendingChapterAfterBoot = pending as number') &&
  page.includes('private pendingChapterAfterBoot: number = -1'));
ok('错误态下一章绕过 prepared 守卫',
  page.includes('private switchChapter(delta: number, force: boolean = false)') &&
  page.includes('this.switchChapter(1, true); // force'));
ok('切章意图序号（防并发覆盖）',
  session.includes('const seq: number = ++this.switchSeq;') &&
  session.includes('if (seq !== this.switchSeq || this.released)'));
ok('boot 单飞 + 全出口释放',
  session.includes('if (this.booting) {') && session.includes('this.booting = false;') &&
  session.includes('} finally {'));
ok('用户意图与引擎状态分离（wantPlay）',
  session.includes('private wantPlay: boolean = true;') &&
  /this\.wantPlay = false;[\s\S]{0,200}?this\.notifyState\('paused'\)/.test(session));
ok('toggle 按 player.state 分流（idle 不硬调 play）',
  session.includes("const state: string = p.state;") &&
  session.includes("if (state === 'prepared' || state === 'paused' || state === 'completed')"));
ok('play/pause 异步捕获并回滚状态',
  session.includes('private async doPlay(p: media.AVPlayer)') &&
  session.includes('private async doPause(p: media.AVPlayer)') &&
  /catch \(e\) \{[\s\S]{0,200}?this\._playing = false;/.test(session));
ok('prepared 分支按意图决定是否自动播',
  /if \(this\.wantPlay\) \{\s*void this\.doPlay\(p\);/.test(session));
ok('skipBy 有 duration 守卫（避免 seek(0) 打回开头）',
  /if \(this\.duration <= 0\) \{[\s\S]{0,120}?return;/.test(session));
ok('seek 失败回滚进度',
  /catch \(e\) \{[\s\S]{0,200}?this\.seconds = prev;/.test(session));
ok('startPlayback 覆盖前释放旧 player',
  session.includes('this.releasePlayerQuiet();') &&
  session.includes('private releasePlayerQuiet(): void'));
ok('记住最后章节续播（AppPrefs 落盘）',
  session.includes("'audioLastChapter_'") && page.includes('getNumber(ctx') &&
  page.includes('hasChapterParam'));
ok('朗读页 onPageShow 消费待切章', aloud.includes('switchToChapterIndex(pending)') &&
  aloud.includes("AppStorage.get<number>('playerPendingChapterIndex')"));

console.log('\n== 音频书参与书架「最近阅读」排序（2026-12-10）==');
ok('AudioSession 有独立的书架进度落库方法',
  session.includes('private persistShelfProgress(): void'));
ok('落库复用 updateVideoPlayProgress（写全 index/pos/title/time）',
  /repo\.updateVideoPlayProgress\(this\.bookUrl, this\.chapterIndex, Math\.floor\(this\.seconds\)/.test(session));
ok('切章立即落库（seconds=0 时 persistPosition 会跳过）',
  /AppPrefs\.setNumber\(this\.context, 'audioLastChapter_'[\s\S]{0,300}?this\.persistShelfProgress\(\);/.test(session));
ok('播放进度落盘时同步写库（AppPrefs 之后）',
  /AppPrefs\.setNumber\(ctx, 'audioLastChapter_'[\s\S]{0,300}?this\.persistShelfProgress\(\);/.test(session));
ok('落库失败只告警不影响播放',
  /updateVideoPlayProgress\([\s\S]{0,300}?\.catch\(\(e: Error\): void =>/.test(session));
ok('高频进度写不广播 DataChangeBus',
  !/persistShelfProgress\([\s\S]{0,600}?DataChangeBus\.bump/.test(session));
ok('书架排序确有 durChapterTime 字段可读',
  fs.readFileSync(path.join(__ROOT, 'entry/src/main/ets/data/dao/BookDao.ets'), 'utf8')
    .includes('durChapterTime = ? where bookUrl = ?'));

console.log('\n== 签名过期自动重解析（2026-12-10 喜马拉雅 audiopay 403）==');
ok('存在独立的 AudioUrlRefresher',
  refresher.includes('export async function refreshAudioUrl'));
ok('重解析用 chapter.baseUrl（目录接口）重新请求',
  refresher.includes('HttpClient.get(tocBaseUrl, headers)'));
ok('复用 ruleToc 解析（buildAnalyzer + parseChapters）',
  refresher.includes('BookInfoViewModel.buildAnalyzer') &&
  refresher.includes('BookInfoViewModel.parseChapters'));
ok('按 index 对齐章节，标题做兜底',
  refresher.includes('chapterIndex < chapters.length') &&
  refresher.includes('chapters[i].title === chapterTitle'));
ok('重解析结果必须是媒体直链才采用',
  refresher.includes('looksLikeMediaUrl(fresh.url)'));
ok('重解析异常/失败返回空串，不掩盖原错误',
  /catch \(e\)[\s\S]{0,120}new AudioRefreshResult\('',/.test(refresher));
ok('AudioSession 在 player error 时疑似过期就重解析',
  session.includes('isExpiredLinkError(msg)') &&
  session.includes('this.retryWithFreshUrl(gen)'));
ok('只对媒体直链触发重解析（动态接口/网页不走）',
  /looksLikeMediaUrl\(this\.mediaUrl\)\s*&&\s*AudioSession\.isExpiredLinkError/.test(session));
ok('有单次重试标志，防无限重播',
  session.includes('private urlRefreshed: boolean = false') &&
  session.includes('if (this.urlRefreshed || gen !== this.generation'));
ok('保存了 source 与目录地址供重解析',
  session.includes('this.currentSource = source') &&
  session.includes('this.tocBaseUrl = chapter.baseUrl'));
ok('重解析失败时给页面可读提示，不留白屏',
  session.includes('obs0.onError') && session.includes('obs1.onError'));
ok('容器错误识别覆盖 CONTAINER_ERR / unsupported format / 403',
  session.includes('container_err') && session.includes('unsupported format') &&
  session.includes('403'));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
