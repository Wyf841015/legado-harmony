/**
 * 目录浮层配色守卫（token 化后）
 *
 * 历史：目录曾用一套写死的冷色（亮青/亮白 + 冷蓝高亮底）绕开阅读主题，
 * 结果「App 深色 + 既白主题」时浮层材质是深色、目录字却是深色，整页看不清。
 * 现在目录配色全部取阅读主题 palette（vm.textColor / secondaryColor / accentColor），
 * 高亮底取 accent 20%（与 ReaderPalette.selectionBackground 同口径），
 * 半模态材质深浅也改成按阅读主题 isDarkTheme() —— 本测试把这条链路钉死。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const s = fs.readFileSync(path.join(__dirname, '..', 'entry/src/main/ets/pages/ReaderPage.ets'), 'utf8');
let p = 0;
let f = 0;
const ok = (n, c) => { console.log((c ? '  ✓ ' : '  ✗ ') + n); c ? p++ : f++; };

console.log('\n== 目录配色（全部走阅读主题 token）==');
ok('目录专用配色方法存在',
  s.includes('private tocFg()') && s.includes('private tocSecondary()') && s.includes('private tocAccent()'));

const i0 = s.indexOf('private tocItemColor');
const i1 = s.indexOf('正文图片块', i0);
const tocColorBlock = s.slice(i0, i1);
ok('目录前景取阅读主题正文色（vm.textColor）', /tocFg\(\): number \{\s*return this\.vm\.textColor\(\);/.test(tocColorBlock));
ok('目录次级色取阅读主题次级色（vm.secondaryColor）',
  /tocSecondary\(\): number \{\s*return this\.vm\.secondaryColor\(\);/.test(tocColorBlock));
ok('目录强调色取阅读主题强调色（vm.accentColor）',
  /tocAccent\(\): number \{\s*return this\.vm\.accentColor\(\);/.test(tocColorBlock));
ok('高亮底取 accent 20%（不用写死冷蓝）',
  /withAlpha\(this\.vm\.accentColor\(\), 0\.20\)/.test(tocColorBlock));
ok('目录配色块不再写死冷色字面量',
  !/0x3338BDF8|0x1A3370FF|0xFFECEFF4|0xFF1F2329|0xFFB0B7C3|0xFF5F6672|0xFF6CB6FF|0xFF1A73E8/.test(tocColorBlock));

const _i = s.indexOf('tocSheet() {');
const _j = s.indexOf('\n  @Builder', _i + 20);
const _b = s.slice(_i, _j > 0 ? _j : _i + 3000);
ok('当前章不再整行 opacity 淡化', !_b.includes('.opacity('));
ok('目录章节统一亮色（不按标题格式区分明暗）', _b.includes('? this.tocAccent() : this.tocFg())'));
ok('页签用 tocAccent', _b.includes('this.tocAccent()'));

console.log('\n== 面板底色与阅读主题同源 ==');
const srIdx = s.indexOf('private sheetRootColor()');
const srBlock = s.slice(srIdx, srIdx + 260);
ok('面板根底色用不透明阅读 panelColor（withAlpha alpha=1）',
  /return Md3ColorScheme\.withAlpha\(this\.vm\.panelColor\(\), 1\);/.test(srBlock));
const bsIdx = s.indexOf('.bindSheet($$this.sheetVisible, this.sheetContent, {');
const bsBlock = s.slice(bsIdx, bsIdx + 1000);
ok('主半模态关闭 systemMaterial，防系统深色底盖阅读底色',
  /systemMaterial:\s*undefined/.test(bsBlock) &&
  /backgroundColor:\s*Md3ColorScheme\.withAlpha\(this\.vm\.panelColor\(\), 1\)/.test(bsBlock));

console.log(`\n合计 ${p + f}: ${p} 通过 / ${f} 失败\n`);
process.exit(f > 0 ? 1 : 0);
