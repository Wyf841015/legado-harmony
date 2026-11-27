/**
 * 阅读器 ViewModel 断言集（Node 直接跑真代码）
 *
 *   node tools/reader-verify/build.js && node tools/reader-verify/test.js
 *
 * 覆盖：三路章节加载链 / 上下章切换 / 卷名跳过 / 预取 / 进度保存与恢复 /
 *       滚动增量换算 / 段落切分 / 去重复标题 / 替换净化 / 繁简转换 / 重新分段 /
 *       设置读写与 clamp / 点击分区 / 目录窗口 / 主题取值。
 */
const path = require('path');

// @Observed 是 ArkUI 装饰器，Node 里没有框架，直通即可
globalThis.Observed = (target) => target;

const VM_MOD = require(path.join(__dirname, 'out', 'viewmodel', 'ReadBookViewModel.js'));
const { ReadBookViewModel, ContentSourceKind, TapZone, ReaderSettings, MemoryReaderSettingsStore, SCROLL_DELTA_SIGN } = VM_MOD;
const { Book, BOOK_TYPE_TEXT, BOOK_TYPE_LOCAL, BOOK_LOCAL_TAG } = require(path.join(__dirname, 'out', 'core', 'Book.js'));
const { BookChapter, CHINESE_CONVERT_NONE, CHINESE_CONVERT_T2S, CHINESE_CONVERT_S2T } = require(path.join(__dirname, 'out', 'core', 'BookChapter.js'));
const { ReplaceRuleRow } = require(path.join(__dirname, 'out', 'data', 'dao', 'ReplaceRuleDao.js'));

/* ═══════════ 断言框架 ═══════════ */

let pass = 0;
const failures = [];

function ok(cond, label, extra) {
  if (cond) {
    pass++;
    return;
  }
  failures.push(label + (extra === undefined ? '' : '  →  ' + extra));
}

function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

/** 让挂在微任务队列上的 fire-and-forget 逻辑（缓存回写、预取、自动保存）跑完 */
function flush() {
  return new Promise((resolve) => setTimeout(resolve, 5));
}

/* ═══════════ 夹具 ═══════════ */

function makeFixture(overrides) {
  const f = {
    store: {},
    book: null,
    chapters: [],
    source: null,
    titleRules: [],
    contentRules: [],
    cache: new Map(),
    localTexts: {},
    remoteText: '',
    httpBody: '<html><body><div id="content">网络正文</div></body></html>',
    httpFail: false,
    httpCode: 500,
    calls: [],
    progressSaves: [],
    bookUpdates: []
  };
  if (overrides !== undefined) {
    for (const k of Object.keys(overrides)) {
      f[k] = overrides[k];
    }
  }
  globalThis.__readerFake = f;
  return f;
}

function makeLocalBook() {
  const book = new Book();
  book.bookUrl = 'file:///storage/books/test.txt';
  book.name = '测试书';
  book.author = '某作者';
  book.origin = BOOK_LOCAL_TAG;
  book.originName = 'test.txt';
  book.type = BOOK_TYPE_LOCAL;
  book.charset = 'utf-8';
  book.totalChapterNum = 0;
  book.durChapterIndex = 0;
  book.durChapterPos = 0;
  return book;
}

function makeOnlineBook() {
  const book = new Book();
  book.bookUrl = 'book::1';
  book.name = '测试书';
  book.author = '某作者';
  book.origin = 'https://source.example';
  book.originName = '书源A';
  book.type = BOOK_TYPE_TEXT;
  book.durChapterIndex = 0;
  book.durChapterPos = 0;
  return book;
}

function makeChapters(bookUrl, count) {
  const out = [];
  for (let i = 0; i < count; i++) {
    const c = new BookChapter();
    c.bookUrl = bookUrl;
    c.index = i;
    c.title = i === 0 ? '第一章 起点' : `第${i + 1}章 后续`;
    c.url = `chapter/${i}.html`;
    c.baseUrl = 'https://book.example/book/1/';
    c.start = i * 1000;
    c.end = (i + 1) * 1000;
    out.push(c);
  }
  return out;
}

function makeSource(contentRule) {
  return {
    bookSourceUrl: 'https://source.example',
    bookSourceName: '书源A',
    ruleContent: {
      content: contentRule === undefined ? '#content@text' : contentRule,
      subContent: '', title: '', nextContentUrl: '', webJs: '', sourceRegex: '',
      replaceRegex: '', imageStyle: '', imageDecode: '', payAction: '', callBackJs: ''
    }
  };
}

function makeRule(fields) {
  const r = new ReplaceRuleRow();
  for (const k of Object.keys(fields)) {
    r[k] = fields[k];
  }
  return r;
}

/** 建一个已装好夹具的 ViewModel（设置存内存，不落盘） */
function newVm(store) {
  const vm = new ReadBookViewModel();
  vm.useSettingsStore(store === undefined ? new MemoryReaderSettingsStore() : store);
  return vm;
}

/* ═══════════════════ 用例 ═══════════════════ */

async function testCacheHitFirst() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 3);
  f.cache.set(book.bookUrl + '|0', '第一章 起点\n　　缓存里的正文。');
  f.localTexts[0] = '本地文件里的正文';
  const vm = newVm();
  const opened = await vm.openBook(book.bookUrl);
  await flush();
  ok(opened, '缓存命中：openBook 成功');
  eq(vm.contentSource, ContentSourceKind.CACHE, '缓存命中：contentSource = CACHE');
  eq(vm.chapterIndex, 0, '缓存命中：章节序号');
  ok(vm.paragraphs.length >= 2, '缓存命中：正文切成多段', vm.paragraphs.length);
  const localCalls = f.calls.filter((c) => c[0] === 'readLocalContent' && c[3] === 0);
  eq(localCalls.length, 0, '缓存命中：当前章不再读本地文件');
}

async function testLocalSecondRoute() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 3);
  f.localTexts[0] = '第一章 起点\n　　本地正文第一段。\n\n　　本地正文第二段。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  eq(vm.contentSource, ContentSourceKind.LOCAL, '本地书：contentSource = LOCAL');
  const localCalls = f.calls.filter((c) => c[0] === 'readLocalContent' && c[3] === 0);
  eq(localCalls.length, 1, '本地书：当前章调了一次 TxtParser');
  eq(localCalls[0][1], '/storage/books/test.txt', '本地书：file:// 前缀被剥掉');
  eq(localCalls[0][2], 'utf-8', '本地书：charset 取自 book.charset');
  ok(f.cache.has(book.bookUrl + '|0'), '本地书：正文回写进缓存');
  ok(vm.paragraphs.join('|').indexOf('本地正文第一段') >= 0, '本地书：正文进段落');
}

async function testNetworkThirdRoute() {
  const f = makeFixture({});
  const book = makeOnlineBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 3);
  f.source = makeSource('#content@text');
  f.remoteText = '第一章 起点\n　　网络正文第一段。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  eq(vm.contentSource, ContentSourceKind.NETWORK, '网络书：contentSource = NETWORK');
  const gets = f.calls.filter((c) => c[0] === 'httpGet' && c[1].indexOf('/chapter/0.html') >= 0);
  eq(gets.length, 1, '网络书：当前章请求了一次章节页');
  eq(gets[0][1], 'https://book.example/book/1/chapter/0.html', '网络书：章节 URL 补成绝对地址');
  const ruleCalls = f.calls.filter((c) => c[0] === 'analyzeGetString');
  eq(ruleCalls.length >= 1, true, '网络书：规则被执行');
  eq(ruleCalls[0][1], '#content@text', '网络书：用的是书源 ruleContent.content');
  ok(f.cache.has(book.bookUrl + '|0'), '网络书：正文回写进缓存');
}

async function testNetworkFailure() {
  const f = makeFixture({});
  const book = makeOnlineBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 3);
  f.source = makeSource('#content@text');
  f.httpFail = true;
  f.httpCode = 503;
  const vm = newVm();
  const opened = await vm.openBook(book.bookUrl);
  ok(!opened, '网络失败：openBook 返回 false');
  eq(vm.contentSource, ContentSourceKind.NONE, '网络失败：contentSource = NONE');
  eq(vm.paragraphs.length, 0, '网络失败：没有段落');
  ok(vm.errorText.indexOf('503') >= 0, '网络失败：错误文案带状态码', vm.errorText);
}

async function testNoSource() {
  const f = makeFixture({});
  const book = makeOnlineBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 3);
  f.source = null;
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  ok(vm.errorText.indexOf('书源不存在') >= 0, '缺书源：错误提示', vm.errorText);
}

async function testChapterSwitch() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 4);
  f.localTexts[0] = '第一章 起点\n　　正文 0。';
  f.localTexts[1] = '第2章 后续\n　　正文 1。';
  f.localTexts[2] = '第3章 后续\n　　正文 2。';
  f.localTexts[3] = '第4章 后续\n　　正文 3。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  ok(vm.hasNextChapter(), '切章：有下一章');
  ok(!vm.hasPrevChapter(), '切章：第一章没有上一章');
  const moved = await vm.nextChapter();
  ok(moved, '切章：nextChapter 成功');
  eq(vm.chapterIndex, 1, '切章：章节序号 +1');
  eq(vm.durChapterPos, 0, '切章：进度复位到章首');
  const saves = f.progressSaves.filter((s) => s.index === 1);
  ok(saves.length >= 1, '切章：进度已落库（index = 1）');
  const back = await vm.prevChapter();
  ok(back, '切章：prevChapter 成功');
  eq(vm.chapterIndex, 0, '切章：回到第 0 章');
  const first = await vm.prevChapter();
  ok(!first, '切章：第一章再往前返回 false');
  ok(vm.noticeText.indexOf('第一章') >= 0, '切章：给出「已经是第一章」提示', vm.noticeText);
}

async function testVolumeSkipped() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 4);
  f.chapters[1].isVolume = true;
  f.chapters[1].title = '第一卷';
  f.localTexts[0] = '第一章 起点\n　　正文 0。';
  f.localTexts[2] = '第3章 后续\n　　正文 2。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  await vm.nextChapter();
  eq(vm.chapterIndex, 2, '卷名：nextChapter 跳过 isVolume 的条目');
  eq(vm.nextReadableIndex(0, 1), 2, '卷名：nextReadableIndex 与切章一致');
}

async function testPrefetch() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 4);
  for (let i = 0; i < 4; i++) {
    f.localTexts[i] = `第${i + 1}章\n　　正文 ${i}。`;
  }
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  await flush();
  ok(f.cache.has(book.bookUrl + '|1'), '预取：当前章 +1 已进缓存');
  ok(!f.cache.has(book.bookUrl + '|2'), '预取：半径外（+2）不预取');
  eq(vm.chapterIndex, 0, '预取：不影响当前章');
}

async function testProgressSaveAndRestore() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 3);
  f.localTexts[0] = '第一章 起点\n　　第一段。\n　　第二段。\n　　第三段。';
  f.localTexts[1] = '第2章 后续\n　　正文 1。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  const charCount = vm.chapterCharCount;
  ok(charCount > 0, '进度：章内字符数 > 0');
  vm.setReadPos(Math.floor(charCount / 2));
  await vm.saveProgress(true);
  const half = vm.durChapterPos;
  eq(half, Math.floor(charCount / 2), '进度：setReadPos 写入字符偏移');
  const saved = f.progressSaves[f.progressSaves.length - 1];
  eq(saved.pos, half, '进度：落库的是字符偏移');
  eq(saved.index, 0, '进度：落库的章节序号');
  ok(saved.time > 0, '进度：落库了阅读时间');

  // 重开一本（书对象被 saveProgress 改过，等价于 DB 往返）
  const vm2 = newVm();
  await vm2.openBook(book.bookUrl);
  await flush();
  eq(vm2.durChapterPos, half, '恢复：重开后回到上次的章内偏移');
  ok(Math.abs(vm2.restoreRatio() - half / vm2.chapterCharCount) < 1e-6, '恢复：restoreRatio 与偏移一致');
  eq(vm2.restoreOffsetPercent(), (vm2.restoreRatio() * 100).toFixed(2) + '%', '恢复：initialOffset 百分比串');
}

async function testScrollProgressMath() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 3);
  f.localTexts[0] = '第一章 起点\n　　第一段。\n　　第二段。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  const total = vm.chapterCharCount;

  vm.updateScrollProgress(250, 1000, 500);
  eq(vm.durChapterPos, Math.round(0.5 * total), '滚动：半程偏移 → 半章进度');

  vm.updateScrollProgress(-100, 1000, 500);
  eq(vm.durChapterPos, 0, '滚动：负偏移被 clamp 到 0');

  vm.updateScrollProgress(99999, 1000, 500);
  eq(vm.durChapterPos, total, '滚动：越过底部被 clamp 到章末');

  vm.updateScrollProgress(10, 500, 500);
  eq(vm.durChapterPos, 0, '滚动：内容不高于视口时进度归零');

  // 增量累计：正 delta 表示向上滑（已滚距离变小）
  vm.updateScrollProgress(300, 1000, 500);
  vm.accumulateScrollDelta(100, 1000, 500);
  eq(vm.currentScrollOffset(), 200, '增量：+100 位移使偏移减 100（符号 SCROLL_DELTA_SIGN）', SCROLL_DELTA_SIGN);
  vm.accumulateScrollDelta(-1000, 1000, 500);
  eq(vm.currentScrollOffset(), 500, '增量：向下滑到顶被 clamp 到可滚动上限');
}

async function testPercentText() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 4);
  for (let i = 0; i < 4; i++) {
    f.localTexts[i] = `第${i + 1}章\n　　正文 ${i}。`;
  }
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  eq(vm.chapterPositionText(), '第 1/4 章', '百分比：章位置文案');
  eq(vm.bookPercentText(), '0.0%', '百分比：首章章首 = 0.0%');
  await vm.jumpToChapter(3);
  await flush();
  vm.setReadPos(vm.chapterCharCount);
  eq(vm.bookPercentText(), '100.0%', '百分比：末章章末 = 100.0%');
  ok(vm.bookPercent() <= 1 && vm.bookPercent() >= 0, '百分比：bookPercent 在 [0,1]');
}

async function testParagraphSplit() {
  const vm = newVm();
  const split = vm.splitParagraphs('标题\n\n　　第一段　\n\u3000\n第二段', '\u3000\u3000', true);
  eq(split.plain.length, 3, '切段：空行被丢弃');
  eq(split.plain[0], '标题', '切段：首段内容');
  eq(split.plain[1], '第一段', '切段：行尾全角空格被 trim');
  eq(split.indented[0], '标题', '切段：firstUnindented 让首段不缩进');
  eq(split.indented[1], '\u3000\u3000第一段', '切段：其余段加缩进');
  eq(split.charCount, '标题\n第一段\n第二段'.length, '切段：charCount = plain.join() 长度');

  const noIndent = vm.splitParagraphs('A\nB', '\u3000\u3000', false);
  eq(noIndent.indented[0], '\u3000\u3000A', '切段：firstUnindented=false 时首段也缩进');
}

async function testRemoveSameTitle() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 1);
  f.localTexts[0] = '测试书 第一章 起点\n　　正文。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  const chapter = f.chapters[0];

  eq(vm.removeSameTitle('第一章 起点\n正文', chapter), '正文', '去重标题：纯标题前缀');
  eq(vm.removeSameTitle('测试书 第一章 起点\n正文', chapter), '正文', '去重标题：书名 + 标题前缀');
  eq(vm.removeSameTitle('。第一章  起点\n正文', chapter), '正文', '去重标题：标点与多空格');
  eq(vm.removeSameTitle('正文开头没有标题', chapter), '正文开头没有标题', '去重标题：未命中保持原样');
  ok(vm.paragraphs.join('|').indexOf('测试书 第一章 起点') < 0, '去重标题：正文里不再重复标题');
}

async function testReplaceRules() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 1);
  f.localTexts[0] = '第一章 起点\n　　正文有广告词需要清理。\n　　另一段含【广告】标记。';
  f.contentRules = [
    makeRule({ name: '去掉广告词', pattern: '广告词', replacement: '', isRegex: false }),
    makeRule({ name: '去掉方括号广告', pattern: '【广告】', replacement: '', isRegex: true }),
    makeRule({ name: '坏正则', pattern: '([', replacement: '', isRegex: true })
  ];
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  const body = vm.paragraphs.join('|');
  ok(body.indexOf('广告词') < 0, '净化：纯文本规则生效');
  ok(body.indexOf('【广告】') < 0, '净化：正则规则生效');
  ok(vm.noticeText.indexOf('坏正则') >= 0, '净化：坏正则被跳过并提示', vm.noticeText);
  ok(body.indexOf('需要清理') >= 0, '净化：其它文字保留');
}

async function testChineseConvert() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 1);
  f.localTexts[0] = '第一章 起点\n　　這是繁體字與漢字。';
  const store = new MemoryReaderSettingsStore();
  const vm = newVm(store);
  await vm.openBook(book.bookUrl);
  await flush();
  ok(vm.paragraphs.join('|').indexOf('這是繁體字') >= 0, '繁简：默认原文保留繁体');

  await vm.setChineseConvert(CHINESE_CONVERT_T2S);
  await flush();
  const simplified = vm.paragraphs.join('|');
  ok(simplified.indexOf('这是繁体字与汉字') >= 0, '繁简：t2s 生效', simplified);
  eq(vm.chineseConvert, CHINESE_CONVERT_T2S, '繁简：档位已切换');
  ok(f.calls.some((c) => c[0] === 'cacheRead'), '繁简：切换后重新加载了正文');

  await vm.setChineseConvert(CHINESE_CONVERT_S2T);
  await flush();
  ok(vm.paragraphs.join('|').indexOf('這是繁體字') >= 0, '繁简：s2t 生效');

  await vm.setChineseConvert(CHINESE_CONVERT_NONE);
  await flush();
  eq(vm.chineseConvert, CHINESE_CONVERT_NONE, '繁简：可以切回原文');

  // 存到设置里
  const reloaded = newVm(store);
  await reloaded.loadSettings();
  eq(reloaded.chineseConvert, CHINESE_CONVERT_NONE, '繁简：档位随设置持久化');
}

async function testReSegment() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 1);
  f.localTexts[0] = '第一章 起点\n他说：\n“今天\n很好。”\n“明天见。”';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();

  const glued = vm.reSegment('他走进屋子。\n屋里很暗\n但很暖\n“你好。”他说。', '第一章 起点');
  const lines = glued.split('\n');
  eq(lines[0], '他走进屋子。', '重排：以句末标点结尾的行独立成段');
  ok(lines[1].indexOf('屋里很暗但很暖') >= 0, '重排：无句末标点的行与下一行粘合', lines[1]);
  ok(glued.indexOf('“你好。”') >= 0, '重排：引号内的内容不丢字', glued);
  ok(glued.indexOf('\n') > 0, '重排：产出多段');

  const dialogue = vm.reSegment('“你好。”“再见。”', '');
  ok(dialogue.split('\n').length >= 2, '重排：连续引号对话被拆段', dialogue);

  const fixedDot = vm.reSegment('他说.然后离开。', '');
  ok(fixedDot.indexOf('他说。') >= 0, '重排：英文句点被修正成中文句号', fixedDot);
}

async function testSettings() {
  const store = new MemoryReaderSettingsStore();
  const vm = newVm(store);
  await vm.loadSettings();
  eq(vm.fontSize, 20, '设置：默认字号 20');
  eq(vm.themeMode, 2, '设置：默认羊皮纸（PARCHMENT = 2）');

  await vm.setFontSize(100);
  eq(vm.fontSize, 40, '设置：字号上限 clamp 到 40');
  await vm.setFontSize(1);
  eq(vm.fontSize, 12, '设置：字号下限 clamp 到 12');
  await vm.setLineSpacing(9);
  eq(vm.lineSpacing, 3, '设置：行距上限 clamp 到 3');
  await vm.setParagraphSpacing(99);
  eq(vm.paragraphSpacing, 32, '设置：段距上限 clamp 到 32');
  await vm.setThemeMode(4);
  eq(vm.themeMode, 4, '设置：背景档位可切换');
  await vm.setFontFamily('serif');
  eq(vm.fontFamilyLabel(), '宋体', '设置：字体展示名');

  const restored = newVm(store);
  await restored.loadSettings();
  eq(restored.fontSize, 12, '设置：字号持久化');
  eq(restored.lineSpacing, 3, '设置：行距持久化');
  eq(restored.themeMode, 4, '设置：背景持久化');
  eq(restored.fontFamily, 'serif', '设置：字体持久化');
  ok(restored.bodyLineHeight() === Math.round(12 * 3), '设置：行高 = 字号 × 行距');
  ok(restored.isDarkTheme(), '设置：夜间档判定为深色');
  ok(restored.backgroundColor() !== restored.textColor(), '设置：前景与背景不同色');

  const bad = ReaderSettings.fromJson('{"fontSize":"大","lineSpacing":99}');
  eq(bad.fontSize, 20, '设置：脏 JSON 字段回落默认值');
  eq(bad.lineSpacing, 3, '设置：脏 JSON 数值仍被 clamp');
}

async function testTapZones() {
  const vm = newVm();
  eq(vm.tapZoneOf(0.05), TapZone.PREV, '点击：左边缘 = 上一章');
  eq(vm.tapZoneOf(0.5), TapZone.MENU, '点击：中间 = 显隐菜单');
  eq(vm.tapZoneOf(0.95), TapZone.NEXT, '点击：右边缘 = 下一章');
  eq(vm.tapZoneOf(0.3), TapZone.MENU, '点击：30% 边界归中间');
}

async function testTocHelpers() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 300);
  f.localTexts[0] = '第一章 起点\n　　正文。';
  f.localTexts[150] = '第151章 后续\n　　正文 150。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  eq(vm.tocWindow(100).length, 101, '目录：首章时窗口为 [0, 100]');
  eq(vm.tocWindowStart(100), 0, '目录：窗口起点 0');
  await vm.jumpToChapter(150);
  await flush();
  eq(vm.tocWindowStart(100), 50, '目录：窗口中章居中（起点 50）');
  eq(vm.tocWindow(100).length, 201, '目录：窗口大小 201');
  eq(vm.chapterLabelAt(150), '第151章 后续', '目录：条目展示标题');
  eq(vm.chapterLabelAt(9999), '', '目录：越界条目返回空串');
}

async function testSaveTitleAndProgress() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 2);
  f.localTexts[0] = '第一章 起点\n　　正文 0。';
  f.localTexts[1] = '第2章 后续\n　　正文 1。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  await vm.nextChapter();
  await flush();
  ok(f.bookUpdates.indexOf('第2章 后续') >= 0, '进度：章节标题变化时整行回写');
  const last = f.progressSaves[f.progressSaves.length - 1];
  eq(last.index, 1, '进度：切章后落库的是新章序号');
  eq(vm.lastReadTime > 0, true, '进度：记录了最近阅读时间');
}

async function testReloadChapter() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 2);
  f.localTexts[0] = '第一章 起点\n　　第一次正文。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  f.localTexts[0] = '第一章 起点\n　　第二次正文。';
  f.cache.delete(book.bookUrl + '|0');
  const okReload = await vm.reloadChapter();
  ok(okReload, '重载：reloadChapter 成功');
  ok(vm.paragraphs.join('|').indexOf('第二次正文') >= 0, '重载：拿到新的正文');
}

async function testErrors() {
  const f = makeFixture({});
  f.book = null;
  const vm = newVm();
  const opened = await vm.openBook('book::missing');
  ok(!opened, '异常：书不存在时返回 false');
  ok(vm.errorText.indexOf('书不存在') >= 0, '异常：给出书不存在提示', vm.errorText);

  const f2 = makeFixture({});
  const book = makeLocalBook();
  f2.book = book;
  f2.chapters = [];
  const vm2 = newVm();
  const opened2 = await vm2.openBook(book.bookUrl);
  ok(!opened2, '异常：目录为空时返回 false');
  ok(vm2.errorText.indexOf('目录为空') >= 0, '异常：给出目录为空提示', vm2.errorText);

  const vm3 = newVm();
  const opened3 = await vm3.openBook('');
  ok(!opened3, '异常：空书地址返回 false');
  eq(vm3.errorText, '缺少书籍地址', '异常：空书地址提示');
}

async function testAutoSaveThrottle() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 3);
  f.localTexts[0] = '第一章 起点\n　　第一段。\n　　第二段。';
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  const before = f.progressSaves.length;
  // 刚载完章时进度刚写过，3 秒窗口内的滚动不该再写库
  vm.updateScrollProgress(120, 1000, 500);
  await flush();
  eq(f.progressSaves.length, before, '自动保存：刚载完章后的滚动被节流');

  // 把时钟往后拨 4 秒（越过 3 秒节流窗口），滚动应触发一次自动保存
  const realNow = Date.now;
  Date.now = () => realNow() + 4000;
  try {
    vm.updateScrollProgress(240, 1000, 500);
    await flush();
  } finally {
    Date.now = realNow;
  }
  ok(f.progressSaves.length > before, '自动保存：越过节流窗口后滚动写了一次进度');
  const last = f.progressSaves[f.progressSaves.length - 1];
  eq(last.pos, Math.round(0.48 * vm.chapterCharCount), '自动保存：写的是换算后的字符偏移');
}

async function testReplaceRulePersist() {
  const f = makeFixture({});
  const book = makeLocalBook();
  f.book = book;
  f.chapters = makeChapters(book.bookUrl, 1);
  f.localTexts[0] = '第一章 起点\n　　正文有广告。';
  f.contentRules = [makeRule({ name: '去广告', pattern: '广告', replacement: '', isRegex: false })];
  const vm = newVm();
  await vm.openBook(book.bookUrl);
  await flush();
  ok(vm.paragraphs.join('|').indexOf('广告') < 0, '净化开关：默认生效');
  await vm.setReplaceRuleEnabled(false);
  await flush();
  ok(vm.paragraphs.join('|').indexOf('广告') >= 0, '净化开关：关掉后原文回来');
  eq(book.readConfigObj().useReplaceRule, false, '净化开关：回写到本书 ReadConfig');

  // 重新打开（书对象带着 readConfig）应保持关闭
  const vm2 = newVm();
  await vm2.openBook(book.bookUrl);
  await flush();
  eq(vm2.replaceRuleEnabled, false, '净化开关：重开后保持关闭');
  ok(vm2.paragraphs.join('|').indexOf('广告') >= 0, '净化开关：重开后正文未被净化');
}

/* ═══════════════════ 执行 ═══════════════════ */

async function run() {
  const cases = [
    ['缓存命中优先', testCacheHitFirst],
    ['本地书第二路', testLocalSecondRoute],
    ['网络书第三路', testNetworkThirdRoute],
    ['网络失败', testNetworkFailure],
    ['缺书源', testNoSource],
    ['上下章切换', testChapterSwitch],
    ['卷名跳过', testVolumeSkipped],
    ['上下章预取', testPrefetch],
    ['进度保存与恢复', testProgressSaveAndRestore],
    ['滚动增量换算', testScrollProgressMath],
    ['进度百分比', testPercentText],
    ['段落切分', testParagraphSplit],
    ['去重复标题', testRemoveSameTitle],
    ['替换净化', testReplaceRules],
    ['繁简转换', testChineseConvert],
    ['重新分段', testReSegment],
    ['阅读设置', testSettings],
    ['点击分区', testTapZones],
    ['目录窗口', testTocHelpers],
    ['进度与标题回写', testSaveTitleAndProgress],
    ['正文重载', testReloadChapter],
    ['错误分支', testErrors],
    ['进度自动保存节流', testAutoSaveThrottle],
    ['净化开关与落库', testReplaceRulePersist]
  ];
  for (const [name, fn] of cases) {
    try {
      await fn();
      console.log(`  ✓ ${name}`);
    } catch (e) {
      failures.push(`${name} 抛异常：${e && e.stack ? e.stack : e}`);
      console.log(`  ✗ ${name}（异常）`);
    }
  }
  console.log('');
  if (failures.length === 0) {
    console.log(`全部通过：${pass} 条断言 / ${cases.length} 组用例`);
    process.exit(0);
  }
  console.log(`失败 ${failures.length} 条（通过 ${pass} 条）：`);
  for (const f of failures) {
    console.log('  - ' + f);
  }
  process.exit(1);
}

run();
