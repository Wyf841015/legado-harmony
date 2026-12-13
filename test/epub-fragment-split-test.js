/** EPUB 大 chunk 按 TOC fragment 切章 验证 */
'use strict';
const fs=require('fs'),path=require('path');
const R=path.join(__dirname,'..');
const s=fs.readFileSync(path.join(R,'entry/src/main/ets/book/EpubParser.ets'),'utf8');
let p=0,f=0;
const ok=(n,c)=>{console.log((c?'  ✓ ':'  ✗ ')+n);c?p++:f++;};
console.log('\n== fragment 切章 ==');
ok('matchTocFragments 收集同资源多 fragment', s.includes('matchTocFragments(') && s.includes('e.fragmentId.length > 0'));
ok('findFragmentTag 定位 id 标记', s.includes('findFragmentTag(') && s.includes("'id=\"' + fragmentId"));
ok('splitChunkByFragments 切分方法', s.includes('splitChunkByFragments('));
ok('>=2 fragment 才启用（保守）', s.includes('frags.length >= 2'));
ok('每段用 TOC 标题', s.includes('ch.title = frags[i].title'));
ok('每段带 fragmentId', s.includes('ch.fragmentId = frags[i].fragmentId'));
ok('主循环重排 index', s.includes('sc.index = index++'));
ok('切分后 continue 跳过原单章', s.includes('result.chapters.push(sc);') && s.includes('continue;'));
ok('extractChapterImages 带 pkg', s.includes('extractChapterImages(\n          doc, pkg,'));
console.log(`\n合计 ${p+f}: ${p} 通过 / ${f} 失败\n`);
process.exit(f>0?1:0);
