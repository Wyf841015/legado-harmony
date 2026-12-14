/** 点击出普通菜单 / 长按出划线菜单——手势分离 静态验证 */
'use strict';
const fs=require('fs'),path=require('path');
const s=fs.readFileSync(path.join(__dirname,'..','entry/src/main/ets/pages/ReaderPage.ets'),'utf8');
let p=0,f=0;
const ok=(n,c)=>{console.log((c?'  ✓ ':'  ✗ ')+n);c?p++:f++;};
console.log('\n== 手势分离 ==');
ok('lastTextSelectAt 时间戳字段', s.includes('lastTextSelectAt: number = 0'));
ok('选中文字记录时间 + 关普通菜单', (()=>{const a=s.indexOf('private onParagraphSelected'),b=s.indexOf('lastTextSelectAt = Date.now()');return a>=0&&b>a&&s.slice(a,b+400).includes('this.menuVisible = false');})());
ok('handleContentTap 抑制补发点击', s.includes('Date.now() - this.lastTextSelectAt < 600'));
ok('抑制时保留选区（不清 pickedText）', (()=>{const a=s.indexOf('this.lastTextSelectAt < 600');return !s.slice(a,a+250).includes('clearPickedText');})());
ok('普通菜单开时清残留选区', (()=>{const a=s.indexOf('this.menuVisible = !this.menuVisible');return s.slice(a,a+300).includes('this.clearPickedText()');})());
ok('clearPickedText 清时间戳', (()=>{const a=s.indexOf('private clearPickedText');return s.slice(a,a+150).includes('lastTextSelectAt = 0');})());
console.log(`\n合计 ${p+f}: ${p} 通过 / ${f} 失败\n`);
process.exit(f>0?1:0);
