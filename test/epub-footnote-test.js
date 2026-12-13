/** B3 EPUB 脚注渲染静态验证 */
'use strict';
const fs=require('fs'),path=require('path');
const R=path.join(__dirname,'..');
const rd=p=>fs.readFileSync(path.join(R,p),'utf8');
const epub=rd('entry/src/main/ets/book/EpubParser.ets');
const loader=rd('entry/src/main/ets/book/LocalBookLoader.ets');
let p=0,f=0;
const ok=(n,c)=>{console.log((c?'  ✓ ':'  ✗ ')+n);c?p++:f++;};
console.log('\n== B3 EPUB 脚注 ==');
ok('EpubChapter.notes 字段', /notes: string\[\] = \[\]/.test(epub));
ok('isFootnote 识别 epub:type', epub.includes("'footnote'") && epub.includes("'endnote'"));
ok('class 含 footnote/note', epub.indexOf("cls.indexOf('footnote')") > 0);
ok('正文引用处 [n]', epub.includes("out.push('[' + notes.length + ']')"));
ok('注文移到 notes', /notes\.push\(text\)/.test(epub));
ok('章末显示注释', loader.includes('── 注释 ──'));
ok('原有图片提取保留', epub.includes('extractChapterImages'));
console.log(`\n合计 ${p+f}: ${p} 通过 / ${f} 失败\n`);
process.exit(f>0?1:0);
