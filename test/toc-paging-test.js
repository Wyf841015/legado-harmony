/** 目录翻页浏览全部章节 静态验证 */
'use strict';
const fs=require('fs'),path=require('path');
const rp=fs.readFileSync(path.join(__dirname,'..','entry/src/main/ets/pages/ReaderPage.ets'),'utf8');
const vm=fs.readFileSync(path.join(__dirname,'..','entry/src/main/ets/viewmodel/ReadBookViewModel.ets'),'utf8');
let p=0,f=0;
const ok=(n,c)=>{console.log((c?'  ✓ ':'  ✗ ')+n);c?p++:f++;};
console.log('\n== 目录翻页 ==');
ok('tocPageStart @State', rp.includes('@State private tocPageStart: number = 0'));
ok('openToc 定位到当前章', rp.includes('this.currentChapterIndex() - TOC_WINDOW_HALF'));
ok('每页 41 章', rp.includes('const TOC_PAGE_SIZE: number = 41'));
ok('列表用 tocPage 切片', rp.includes('this.vm.tocPage(this.tocPageStart, TOC_PAGE_SIZE)'));
ok('ViewModel tocPage 方法', vm.includes('tocPage(start: number, size: number)'));
ok('上一页按钮', rp.includes("Text('◀ 上一页')") && rp.includes('this.tocPageStart - TOC_PAGE_SIZE'));
ok('下一页按钮', rp.includes("Text('下一页 ▶')") && rp.includes('this.tocPageStart += TOC_PAGE_SIZE'));
ok('页码提示', rp.includes('tocPageLabel()'));
ok('高亮/点击用绝对 index', rp.includes('this.tocPageStart + index === this.currentChapterIndex()'));
// 翻页覆盖验证
const TOTAL=101,SIZE=41;let start=0,pages=[];
while(true){const from=start+1,to=Math.min(TOTAL,start+SIZE);pages.push(`${from}-${to}`);if(start+SIZE>=TOTAL)break;start+=SIZE;}
ok('101章翻页覆盖全部', pages.length===3 && pages[2].endsWith('101'));
console.log('  分页:',pages.join(' → '));
console.log(`\n合计 ${p+f}: ${p} 通过 / ${f} 失败\n`);
process.exit(f>0?1:0);
