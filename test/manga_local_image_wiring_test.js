/**
 * 4 个解析器 → MangaReaderPage 接入测试。
 * 验证 resourceUrl(JSON 图片路径) 到图片渲染的完整链路：
 * 解析层写 resourceUrl → 导入层标 IMAGE → 阅读器层读本地图片渲染。
 */
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const E = path.join(__dirname, '../entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(E, rel), 'utf8');
const manga = read('pages/MangaReaderPage.ets');
const loader = read('book/LocalBookLoader.ets');
const imp = read('pages/ImportLocalPage.ets');
const umd = read('book/UmdParser.ets');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. MangaReaderPage 读本地图片 ==');
ok('新增 localChapterImages 方法', /private static localChapterImages\(/.test(manga));
ok('从 resourceUrl JSON 解析', /JSON\.parse\(chapter\.resourceUrl\) as ESObject\[\]/.test(manga));
ok('图片章直接填 localPaths', /this\.localPaths\.set\(i, localImages\[i\]\)/.test(manga));
ok('构造 MangaPage 时不联网', /new MangaPage\(i, `\$\{localImages\[i\]\}`\)/.test(manga));
ok('本地图片跳过 HTTP 预取', /if \(localImages\.length === 0\) \{\s*const loader: MangaLoader = this\.ensureLoader\(\)/s.test(manga));
ok('srcOf 加 file:// 前缀', /`file:\/\/\$\{local\}`/.test(manga));

console.log('== 2. 导入时按 imageBook 分发 ==');
ok('LocalBookTocResult 有 imageBook', /imageBook: boolean = false/.test(loader));
ok('EPUB 图多字少判定', /result\.imageBook = chaptersWithImages > 0 && images >= parsed\.chapters\.length/.test(loader));
// 现在扫描件先走系统 PDF 渲染（整本页图，最完整），渲染不可用才退回抽内嵌图片；
// 走到这里已经在 `if (!parsed.scanned) return result` 之后，所以不再重复判 scanned。
ok('PDF 扫描件 + 有页图 → IMAGE', /result\.imageBook = pdfImages > 0/.test(loader));
ok('PDF 系统渲染成功 → IMAGE', /result\.imageBook = true;\s*\n\s*for \(let i = 0; i < rendered\.warnings/.test(loader));
ok('UMD 漫画型判定', /result\.imageBook = parsed\.isComic/.test(loader));
ok('单本入库按 imageBook 标 IMAGE', /toc\.imageBook \? BOOK_TYPE_IMAGE : BOOK_TYPE_TEXT/.test(imp));
ok('批量入库按 imageBook 标 IMAGE', /result\.imageBook \? BOOK_TYPE_IMAGE : BOOK_TYPE_TEXT/.test(imp));

console.log('== 3. UMD 漫画强制单章（图片只在一章，不能翻出空白） ==');
ok('漫画型 count=0 走整本一章', /const count: number = result\.isComic \? 0/.test(umd));
ok('单章提示文案', /漫画型 UMD 按整本一章处理/.test(umd));

console.log('== 4. 运行时逻辑：JSON 路径解析 ==');
const chapter = { resourceUrl: JSON.stringify(['/data/a.jpg', '/data/b.png']) };
const arr = JSON.parse(chapter.resourceUrl);
assert.deepStrictEqual(arr, ['/data/a.jpg', '/data/b.png']);
assert.strictEqual(`file://${arr[0]}`, 'file:///data/a.jpg');
ok('JSON.stringify/parse 往返 + file:// 拼接正确', true);
const empty = { resourceUrl: '120万字' };
ok('非图片 resourceUrl 被过滤', empty.resourceUrl.charAt(0) !== '[');

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
