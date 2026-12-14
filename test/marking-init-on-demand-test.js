/** 划线按需初始化（修复「标记功能还在初始化」）静态验证 */
'use strict';
const fs=require('fs'),path=require('path');
const s=fs.readFileSync(path.join(__dirname,'..','entry/src/main/ets/pages/ReaderPage.ets'),'utf8');
let p=0,f=0;
const ok=(n,c)=>{console.log((c?'  ✓ ':'  ✗ ')+n);c?p++:f++;};
console.log('\n== 划线按需初始化 ==');
ok('beginMarking 改 async', s.includes('private async beginMarking(effect: string): Promise<void>'));
ok('就地 await initMarking', (()=>{const a=s.indexOf('private async beginMarking'),b=s.indexOf('private async initMarking');return a>=0&&b>a&&s.slice(a,b).includes('await this.initMarking()');})());
ok('不再提示「稍后再试」', !s.includes('标记功能还在初始化，稍后再试'));
ok('并发保护 markingInitTask', s.includes('markingInitTask: Promise<void> | null') && s.includes('await this.markingInitTask'));
ok('initMarking 幂等（create 一次）', s.includes('if (this.markingVm === null)') && s.includes('MarkingViewModel.create()'));
ok('判空收窄', s.includes('const maybeVm: MarkingViewModel | null = this.markingVm'));
console.log(`\n合计 ${p+f}: ${p} 通过 / ${f} 失败\n`);
process.exit(f>0?1:0);
