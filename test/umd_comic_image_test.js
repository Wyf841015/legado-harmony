/**
 * UMD 漫画型图片块抽取测试。
 * 验证选项/结构字段 + JPG 魔数判定 + 漫画不报 error。
 */
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const src = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/book/UmdParser.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. 选项/结构字段 ==');
ok('UmdParseOptions 有 imageDir', /imageDir\?: string/.test(src));
ok('UmdParseOptions 有 extractImages', /extractImages\?: boolean/.test(src));
ok('UmdParseResult 有 imagePaths', /imagePaths: string\[\] = \[\]/.test(src));
ok('默认 imageDir 按 md5 隔离', /umd-images.*Codec\.md5\(bookUrl\)/.test(src));

console.log('== 2. 漫画型不再直接报错 ==');
ok('漫画判定不写 error', !/漫画型 UMD 不支持/.test(src));
ok('漫画判定设 isComic=true', /result\.isComic = true/.test(src));
ok('isComic 分支走图片保存', /if \(result\.isComic\)/.test(src));
ok('文本型仍走 inflateOrWarn', /inflateOrWarn\(/.test(src));

console.log('== 3. 图片块落盘 ==');
ok('JPG 魔数判定 FF D8', /bytes\[0\] === 0xff && bytes\[1\] === 0xd8/.test(src));
ok('写入 imageDir/pageN.jpg', /'page' \+ index \+ '\.' \+ ext/.test(src));
ok('路径写进首章 resourceUrl', /chapters\[0\]\.resourceUrl = JSON\.stringify\(result\.imagePaths\)/.test(src));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
