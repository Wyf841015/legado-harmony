/**
 * 漫画 / PDF 阅读页底栏工具测试（2026-12-08）。
 *
 * 用户报的问题：读漫画或 PDF 时底栏只有「上一章 / 下一章」，没有目录、书签、分享
 * 这些文字书里都有的入口 —— 想换章只能退回书架重新找书，PDF 甚至没法跳页。
 *
 * 本测试盯住三件事：
 *   ① 底栏工具行确实存在，且六项都在（返回/目录/书签/分享/设置/更多）
 *   ② 每项都接到**真实能力**上（TocPage / BookmarkDao / ShareKit / SettingsMangaPage），
 *      不做点了没反应的假按钮
 *   ③ 书签能真正跳回原页：写进去的是页序号，读回来要落到 resumePage
 */
const fs = require('node:fs');
const path = require('node:path');

const E = path.join(__dirname, '../entry/src/main/ets');
const page = fs.readFileSync(path.join(E, 'pages/MangaReaderPage.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. 底栏工具行（六项与文字阅读页对齐） ==');
ok('定义了工具序号常量 MTOOL_TOC / BOOKMARK / SHARE / SETTINGS / MORE',
  /const MTOOL_TOC: number = 1/.test(page) && /const MTOOL_BOOKMARK: number = 2/.test(page)
  && /const MTOOL_SHARE: number = 3/.test(page) && /const MTOOL_SETTINGS: number = 4/.test(page)
  && /const MTOOL_MORE: number = 5/.test(page));
ok('底栏依次渲染六项工具',
  /this\.mangaTool\(MTOOL_BACK\)[\s\S]{0,200}?this\.mangaTool\(MTOOL_TOC\)[\s\S]{0,200}?this\.mangaTool\(MTOOL_BOOKMARK\)[\s\S]{0,200}?this\.mangaTool\(MTOOL_SHARE\)[\s\S]{0,200}?this\.mangaTool\(MTOOL_SETTINGS\)[\s\S]{0,200}?this\.mangaTool\(MTOOL_MORE\)/
    .test(page));
ok('工具项带文字标签（不是只有图标，认不出）',
  /private toolLabelOf\(id: number\): string/.test(page)
  && /return '目录'/.test(page) && /return '书签'/.test(page) && /return '分享'/.test(page));
ok('工具项有无障碍描述 + 按压反馈',
  /accessibilityDescription\(this\.toolLabelOf\(id\)\)/.test(page)
  && /stateStyles\(\{ pressed: \{ opacity: 0\.6 \} \}\)/.test(page));
ok('上一章 / 下一章仍在（翻章不退化）',
  /Text\('上一章'\)/.test(page) && /Text\('下一章'\)/.test(page));

console.log('== 2. 目录 / 书签 / 分享 / 设置 接到真实能力 ==');
ok('目录跳 TocPage 并带 bookUrl + chapterIndex',
  /url: 'pages\/TocPage',\s*\n\s*params: \{ bookUrl: this\.bookUrl, chapterIndex: this\.chapterIndex(?:, bookName: this\.bookName)? \}/.test(page));
ok('书签写 BookmarkDao（不是只弹 Toast）',
  /new BookmarkDao\(store\)/.test(page) && /await dao\.insert\(mark\)/.test(page));
ok('分享走系统 Share Kit（与文字阅读页同一套）',
  /new systemShare\.SharedData\(\{/.test(page)
  && /utd: utd\.UniformDataType\.TEXT/.test(page)
  && /new systemShare\.ShareController\(data\)/.test(page));
ok('分享面板不可用时降级复制到剪贴板',
  /controller\.show\(ctx[\s\S]{0,400}?this\.copyChapterLink\(/.test(page)
  && /pasteboard\.getSystemPasteboard\(\)/.test(page));
ok('设置跳漫画设置页', /url: 'pages\/SettingsMangaPage'/.test(page));
ok('返回先落盘进度再退出', /private leaveReader\(\): void \{\s*\n\s*this\.saveProgress\(true\);\s*\n\s*router\.back\(\);/.test(page));

console.log('== 3. 更多菜单：四项都可用，没有假开关 ==');
ok('更多用 BottomSheet 承载（项目里 bindSheet 真机点不动）',
  /BottomSheet\(\{[\s\S]{0,200}?show: this\.moreVisible/.test(page));
ok('更多项：重新解析 / 书籍详情 / 全部书签 / 清理本章缓存',
  /id: 'reload'/.test(page) && /id: 'bookinfo'/.test(page)
  && /id: 'bookmarks'/.test(page) && /id: 'clear'/.test(page));
ok('清理缓存是破坏性项（destructive 标红）',
  /id: 'clear'[\s\S]{0,120}?destructive: true/.test(page));
ok('清理走 FileUtils.deletePath 后重新加载',
  /await FileUtils\.deletePath\(dir, true\)/.test(page) && /本章缓存已清理[\s\S]{0,120}?await this\.load\(\)/.test(page));

console.log('== 4. 书签能跳回原页（页序号口径） ==');
ok('MangaParams 增加 chapterPos', /class MangaParams \{[\s\S]{0,400}?chapterPos: number = 0/.test(page));
ok('aboutToAppear 读 chapterPos 落到 resumePage',
  /params\.chapterPos !== undefined && params\.chapterPos > 0[\s\S]{0,120}?this\.resumePage = params\.chapterPos/.test(page));
ok('书签 chapterPos 存当前屏首页（visibleStart），不是字符偏移',
  /mark\.chapterPos = this\.visibleStart/.test(page));
ok('书签摘录写「第 N 页」（漫画没有正文）', /mark\.bookText = `第 \$\{this\.visibleStart \+ 1\} 页`/.test(page));

console.log('== 5. 书名/作者在进页时必查（书签按书名+作者关联） ==');
ok('无条件查 books 表拿书名',
  /const book: Book \| null = await this\.bookDao\.getBook\(this\.bookUrl\);/.test(page));
ok('书名/作者赋给 @State',
  /this\.bookName = book\.name;[\s\S]{0,60}?this\.bookAuthor = book\.author;/.test(page));
ok('书名缺失时拒绝加书签（不写脏数据）',
  /this\.bookName\.length === 0[\s\S]{0,160}?return;/.test(page));
ok('书签防连点', /private bookmarkBusy: boolean = false/.test(page));

console.log('== 6. 布局不回归 ==');
ok('工具行在放大态一起让位（opacity + hitTest 都关）',
  /\.opacity\(this\.isAnyZoomed\(\) \? 0 : 1\)[\s\S]{0,120}?HitTestMode\.None/.test(page));
ok('页面根改为 Stack（承载更多弹层）', /build\(\) \{\s*\n\s*Stack\(\) \{\s*\n\s*Navigation\(\)/.test(page));
ok('LazyForEach 仍在（长列表不能用 ForEach）', /LazyForEach\(this\.pageSource/.test(page));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
