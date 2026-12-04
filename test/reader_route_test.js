/**
 * 阅读入口路由决策测试（utils/ReaderRoute.ets）。
 *
 * 为什么要测：书架/详情/目录/书签/阅读记录/搜索结果 六个入口都靠这一个函数选页。
 * 历史上只有目录页按类型分发，其余一律跳文字阅读器 —— 漫画书点进去只显示图片地址。
 * 这次统一了，必须锁住「图片优先」和「每个类型都进对的页」。
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const { Book, BOOK_TYPE_TEXT, BOOK_TYPE_IMAGE, BOOK_TYPE_AUDIO, BOOK_TYPE_VIDEO,
  BOOK_TYPE_WEB_FILE, BOOK_TYPE_LOCAL, BOOK_TYPE_NOT_SHELF, ALL_BOOK_TYPE } =
  loadEts('core/Book.ets');
const R = loadEts('utils/ReaderRoute.ets');

console.log('\n[1] 纯函数：类型位 → 路由');
eq(R.readerRouteOf(BOOK_TYPE_TEXT), 'pages/ReaderPage', '文本 → 文字阅读器');
eq(R.readerRouteOf(BOOK_TYPE_IMAGE), 'pages/MangaReaderPage', '图片 → 漫画阅读器');
eq(R.readerRouteOf(BOOK_TYPE_AUDIO), 'pages/AudioPlayPage', '音频 → 音频播放页');
eq(R.readerRouteOf(BOOK_TYPE_VIDEO), 'pages/VideoPlayPage', '视频 → 视频播放页');
eq(R.readerRouteOf(0), 'pages/ReaderPage', 'type=0（老数据/未上架）→ 文字阅读器');

console.log('\n[2] 位组合：不能因为「或」上别的位就走错页');
eq(R.readerRouteOf(BOOK_TYPE_TEXT | BOOK_TYPE_WEB_FILE), 'pages/ReaderPage',
  'file 源（text|webFile）→ 文字阅读器，不是视频/音频');
eq(R.readerRouteOf(BOOK_TYPE_LOCAL | BOOK_TYPE_TEXT), 'pages/ReaderPage',
  '本地文本 → 文字阅读器');
eq(R.readerRouteOf(BOOK_TYPE_IMAGE | BOOK_TYPE_NOT_SHELF), 'pages/MangaReaderPage',
  '未上架位不影响判定');
eq(R.readerRouteOf(BOOK_TYPE_LOCAL | BOOK_TYPE_IMAGE), 'pages/MangaReaderPage',
  '本地 PDF（local|image）→ 漫画阅读器');
// 图片优先：上游允许一位多类型，图片地址喂给文字/音频播放器必然空白
eq(R.readerRouteOf(BOOK_TYPE_IMAGE | BOOK_TYPE_AUDIO), 'pages/MangaReaderPage',
  '图片+音频同时置位 → 图片优先');
eq(R.readerRouteOf(BOOK_TYPE_IMAGE | BOOK_TYPE_VIDEO), 'pages/MangaReaderPage',
  '图片+视频同时置位 → 图片优先');
eq(R.readerRouteOf(BOOK_TYPE_VIDEO | BOOK_TYPE_AUDIO), 'pages/VideoPlayPage',
  '视频+音频 → 视频优先');

console.log('\n[3] 书架卡片重载（布尔标记）');
eq(R.readerRouteOfFlags(false, false, false), 'pages/ReaderPage', '全 false → 文字');
eq(R.readerRouteOfFlags(true, false, false), 'pages/MangaReaderPage', 'isImage → 漫画');
eq(R.readerRouteOfFlags(false, true, false), 'pages/VideoPlayPage', 'isVideo → 视频');
eq(R.readerRouteOfFlags(false, false, true), 'pages/AudioPlayPage', 'isAudio → 音频');
eq(R.readerRouteOfFlags(true, true, true), 'pages/MangaReaderPage', '三个都 true → 图片优先');

console.log('\n[4] 与 Book 的类型位常量一致（防止常量漂移）');
// ReaderRoute 为了不拖依赖内联了位值，这里核对它们与 core/Book 一致
{
  const probe = (type) => R.readerRouteOf(type);
  eq(probe(64), R.readerRouteOf(BOOK_TYPE_IMAGE), '内联 64 === BOOK_TYPE_IMAGE');
  eq(probe(32), R.readerRouteOf(BOOK_TYPE_AUDIO), '内联 32 === BOOK_TYPE_AUDIO');
  eq(probe(4), R.readerRouteOf(BOOK_TYPE_VIDEO), '内联 4 === BOOK_TYPE_VIDEO');
  ok(ALL_BOOK_TYPE === (BOOK_TYPE_TEXT | BOOK_TYPE_IMAGE | BOOK_TYPE_AUDIO
    | BOOK_TYPE_VIDEO | BOOK_TYPE_WEB_FILE), 'ALL_BOOK_TYPE = 全部可转换类型');
}

console.log('\n[5] Book.addType / removeAllBookType（上游 BookExtensions 语义）');
{
  const b = new Book();
  b.type = BOOK_TYPE_TEXT | BOOK_TYPE_NOT_SHELF;
  b.removeAllBookType();
  eq(b.type, BOOK_TYPE_NOT_SHELF, 'removeAllBookType 清掉可转换类型，保留 NOT_SHELF');
  b.addType(BOOK_TYPE_IMAGE);
  eq(b.type, BOOK_TYPE_IMAGE | BOOK_TYPE_NOT_SHELF, 'addType 是 or');
  b.removeAllBookType();
  b.addType(BOOK_TYPE_TEXT);
  eq(b.type, BOOK_TYPE_TEXT | BOOK_TYPE_NOT_SHELF, '可以来回切（历史书纠正靠这个）');
  ok((b.type & BOOK_TYPE_IMAGE) === 0, '旧的 IMAGE 位确实清掉了');
}

report('阅读入口路由决策');
