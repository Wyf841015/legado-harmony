/** 目录浮层高对比配色 静态验证 */
'use strict';
const fs=require('fs'),path=require('path');
const s=fs.readFileSync(path.join(__dirname,'..','entry/src/main/ets/pages/ReaderPage.ets'),'utf8');
let p=0,f=0;
const ok=(n,c)=>{console.log((c?'  ✓ ':'  ✗ ')+n);c?p++:f++;};
console.log('\n== 目录配色 ==');
ok('目录专用配色方法存在', s.includes('private tocFg()') && s.includes('private tocSecondary()') && s.includes('private tocAccent()'));
ok('暗色高对比亮青/亮白', s.includes('0xFF6CB6FF') && s.includes('0xFFECEFF4'));
ok('高亮底带 alpha（不用 Row.opacity）', s.includes('0x3338BDF8'));
const _i=s.indexOf('tocSheet() {'),_j=s.indexOf('\n  @Builder',_i+20);
const _b=s.slice(_i,_j>0?_j:_i+3000);
ok('当前章不再整行 opacity 淡化', !_b.includes('.opacity('));
// 提取 tocSheet 块确认没有残留 vm 主题色
const i=s.indexOf('tocSheet() {'), j=s.indexOf('\n  @Builder',i+20);
const b=s.slice(i,j>0?j:i+3000);
ok('目录浮层无残留暗橙 accent', !b.includes('this.vm.accentColor()'));
ok('目录浮层无残留 secondaryColor', !b.includes('this.vm.secondaryColor()'));
ok('目录章节统一亮色（不按标题格式区分明暗）', b.includes('? this.tocAccent() : this.tocFg())'));
ok('页签用 tocAccent', b.includes('this.tocAccent()'));
ok('深浅判断用 this.isDarkTheme()（FOLLOW_APP 正确）', (s.match(/this\.isDarkTheme\(\) \? 0x/g)||[]).length >= 4);
ok('目录配色块不用 vm.isDarkTheme()', (()=>{const a=s.indexOf('private tocItemColor'),b=s.indexOf('正文图片块',a);return !s.slice(a,b).includes('vm.isDarkTheme()');})());
console.log(`\n合计 ${p+f}: ${p} 通过 / ${f} 失败\n`);
process.exit(f>0?1:0);
