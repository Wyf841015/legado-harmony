/**
 * 新增本地书格式（CBZ / FB2）测试 + 版权声明检查。
 */
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '..');
const E = path.join(ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(E, rel), 'utf8');

const loader = read('book/LocalBookLoader.ets');
const cbz = read('book/CbzParser.ets');
const fb2 = read('book/Fb2Parser.ets');
const imp = read('pages/ImportLocalPage.ets');
const about = read('pages/AboutPage.ets');
const notice = fs.readFileSync(path.join(ROOT, 'NOTICE.md'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. 格式识别与接入 ==');
ok('LocalBookKind 有 CBZ', /CBZ = 'CBZ'/.test(loader));
ok('LocalBookKind 有 FB2', /FB2 = 'FB2'/.test(loader));
ok('.cbz → CBZ', /\['cbz', LocalBookKind\.CBZ\]/.test(loader));
ok('.fb2 → FB2', /\['fb2', LocalBookKind\.FB2\]/.test(loader));
ok('loadToc 分派 CBZ', /case LocalBookKind\.CBZ:/.test(loader));
ok('loadToc 分派 FB2', /case LocalBookKind\.FB2:/.test(loader));
ok('loadContent 分派 FB2', /Fb2Parser\.readChapterContent/.test(loader));
ok('导入后缀含 .cbz 和 .fb2',
  imp.includes("'.cbz'") && imp.includes("'.fb2'"));

console.log('== 2. CBZ 解析要点 ==');
ok('zlib 整包解压（只认 .zip 后缀要换名）', /decompressFile/.test(cbz) && /\.zip/.test(cbz));
ok('图片后缀白名单', /CBZ_IMAGE_EXTS/.test(cbz));
ok('按目录分章', /groupByDir/.test(cbz));
ok('图片搬到持久目录（临时目录删掉）', /moveFile/.test(cbz) && /deletePath\(extractDir/.test(cbz));
ok('resourceUrl 写图片 JSON（与 EPUB/UMD 同口径）',
  /chapter\.resourceUrl = JSON\.stringify\(moved\)/.test(cbz));
ok('imageBook 恒 true', /imageBook: boolean = true/.test(cbz));

console.log('== 3. FB2 解析要点 ==');
ok('复用项目自己的 XML 树（不引外部库）', /HtmlParser\.parseXml/.test(fb2));
ok('BOM 处理', /0xFEFF/.test(fb2));
ok('剥命名空间前缀', /localName\(/.test(fb2));
ok('base64 图片解码用 base64DecodeBytes', /base64DecodeBytes/.test(fb2));
ok('section 深度优先扁平化', /collectSections/.test(fb2));
ok('章节正文排除子 section 和 title', /name === 'section' \|\| name === 'title'/.test(fb2));
ok('图片引用兼容 l:href/xlink:href/href', /l:href/.test(fb2) && /xlink:href/.test(fb2));
ok('封面取 coverpage', /coverImageId/.test(fb2));

console.log('== 4. 自然排序（运行时验证） ==');
// 复刻 CbzParser.naturalCompare
function naturalCompare(a, b) {
  let i = 0, j = 0;
  while (i < a.length && j < b.length) {
    const ca = a.charAt(i), cb = b.charAt(j);
    const da = ca >= '0' && ca <= '9', db = cb >= '0' && cb <= '9';
    if (da && db) {
      let na = 0;
      while (i < a.length && a.charAt(i) >= '0' && a.charAt(i) <= '9') { na = na * 10 + (a.charCodeAt(i) - 48); i++; }
      let nb = 0;
      while (j < b.length && b.charAt(j) >= '0' && b.charAt(j) <= '9') { nb = nb * 10 + (b.charCodeAt(j) - 48); j++; }
      if (na !== nb) return na - nb;
      continue;
    }
    if (ca !== cb) return ca < cb ? -1 : 1;
    i++; j++;
  }
  return (a.length - i) - (b.length - j);
}
const shuffled = ['page10.jpg', 'page2.jpg', 'page1.jpg', 'page20.jpg', 'page3.jpg'];
const sorted = shuffled.slice().sort(naturalCompare);
ok('page1 < page2 < page3 < page10 < page20',
  JSON.stringify(sorted) === JSON.stringify(['page1.jpg', 'page2.jpg', 'page3.jpg', 'page10.jpg', 'page20.jpg']));
ok('纯字符串排序会排错（对照组）',
  JSON.stringify(shuffled.slice().sort()) !== JSON.stringify(sorted));

console.log('== 5. 版权声明 ==');
ok('NOTICE 说明本地解析全部自研', /本地书格式解析器：全部自研，未引入第三方解析库/.test(notice));
ok('NOTICE 记录调研过但未引入的项目', /调研过但未引入的开源项目/.test(notice));
ok('NOTICE 点名无 LICENSE 项目不引入', /无 LICENSE/.test(notice));
ok('NOTICE 说明 mupdf AGPL 不引入', /AGPL/.test(notice));
ok('NOTICE 说明 pdfium 将来可引入（BSD-3 兼容）', /pdfium/.test(notice) && /BSD-3/.test(notice));
ok('关于页登记本地书解析自研', /本地书格式解析/.test(about) && /自研/.test(about));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
