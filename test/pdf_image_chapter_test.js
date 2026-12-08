/**
 * PDF 扫描页图片章节兜底测试。
 */
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const src = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/book/PdfParser.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. 选项/结构字段 ==');
ok('PdfParseOptions 有 imageDir', /imageDir\?: string/.test(src));
ok('PdfParseOptions 有 extractImages', /extractImages\?: boolean/.test(src));
ok('PdfParseResult 有 pageImagePaths', /pageImagePaths: string\[\]\[\] = \[\]/.test(src));
ok('默认 imageDir 按 md5 隔离', /pdf-images.*Codec\.md5\(bookUrl\)/.test(src));

console.log('== 2. 图片提取逻辑 ==');
ok('extractPageImages 从 XObject 找图', /extractPageImages\(/.test(src));
ok('Subtype=Image 判定', /subtype\.textValue !== 'Image'/.test(src));
// 扩展名不再由 imageExtFromFilter() 单独返回，而是在「JPG/JP2 原样落盘」分支里按 filter 名分流
ok('DCTDecode → .jpg', /fname === 'DCTDecode' \? '\.jpg'/.test(src));
ok('JPXDecode → .jp2（同一分流的 else 支）',
  /fname === 'DCTDecode' \|\| fname === 'JPXDecode'/.test(src) && /: '\.jp2'/.test(src));
ok('取原始流字节（不 decodeStream）', /doc\.bytes\.subarray\(obj\.dataStart/.test(src));

console.log('== 3. 扫描件不再致命错误 ==');
ok('有图片时只 warning', /已抽取 .* 张内嵌图片作为图片章节/.test(src));
ok('无图片才写 error', /未找到可抽取的内嵌图片/.test(src));
ok('章节 resourceUrl 写图片 JSON', /ch\.resourceUrl = JSON\.stringify\(imgs\)/.test(src));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
