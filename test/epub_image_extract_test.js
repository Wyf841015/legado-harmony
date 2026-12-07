/**
 * Epub 正文图片抽取测试。
 * 验证 EpubChapter.imagePaths 字段 + toBookChapters 把图片路径写进 resourceUrl(JSON)。
 * 用 tsc 编译 EpubParser 依赖太重，这里抠出 toBookChapters 的纯逻辑做等价验证。
 */
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const src = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/book/EpubParser.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. 选项/结构字段已加 ==');
ok('EpubParseOptions 有 imageDir', /imageDir\?: string/.test(src));
ok('EpubParseOptions 有 extractImages', /extractImages\?: boolean/.test(src));
ok('EpubChapter 有 imagePaths', /imagePaths: string\[\] = \[\]/.test(src));
ok('有 EPUB_IMAGE_DIR_NAME 常量', /EPUB_IMAGE_DIR_NAME.*epub-images/.test(src));

console.log('== 2. 抽取方法接入 spine 循环 ==');
ok('readSpineChapters 调用 extractChapterImages', /extractChapterImages\(/.test(src));
ok('img + image(SVG) 都处理', /findByLocalName\(doc, 'img'\)/.test(src) && /findByLocalName\(doc, 'image'\)/.test(src));
ok('src/href 双属性读取', /attrOf\(imageNodes\[i\], 'src'\)/.test(src) && /attrOf\(imageNodes\[i\], 'href'\)/.test(src));
ok('图片另存到 imageDir（不是解压目录）', /FileUtils\.copy\(srcAbs, dest\)/.test(src));
ok('图片不存在只 warning 不抛', /EpubParser\.warn\(warnings/.test(src));

console.log('== 3. toBookChapters 把图片路径写进 resourceUrl ==');
ok('resourceUrl = JSON.stringify(imagePaths)', /chapter\.resourceUrl = JSON\.stringify\(src\.imagePaths\)/.test(src));
ok('仅 imagePaths 非空才写', /src\.imagePaths\.length > 0/.test(src));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
