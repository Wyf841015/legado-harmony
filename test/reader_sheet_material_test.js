/*
 * 阅读页半模态（目录/设置/翻译/词典）面板底色守卫测试。
 *
 * 历史演变：
 *  1. 最初背景写死 Color.White，深色主题看不清；
 *  2. 第四层②改为 systemMaterial + backgroundColor: Transparent；
 *  3. 真机强制深色复核（2026-12-26）发现：只要传 systemMaterial，系统 SheetPage 的
 *     backgroundColor 就被置为系统深底 #FF202224，materialColor 叠色也不提亮，
 *     结果「深底 + 浅色阅读主题深色字」。
 *  因此阅读页半模态固定使用不透明 panelColor（withAlpha(..., 1)）实底，systemMaterial 置 undefined，
 *  面板内部根容器统一走 sheetRootColor()，保证任何 App/阅读深浅组合下底字同源。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const reader = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');

console.log('\n[1] bindSheet 选项（不透明阅读面板实底）');
const bsIdx = reader.indexOf('.bindSheet($$this.sheetVisible, this.sheetContent, {');
const bsBlock = reader.slice(bsIdx, bsIdx + 1200);
ok(/systemMaterial:\s*undefined/.test(bsBlock),
  '阅读页半模态显式关闭 systemMaterial（防止系统 SheetPage 深色底覆盖阅读面板色）');
ok(/backgroundColor:\s*Md3ColorScheme\.withAlpha\(this\.vm\.panelColor\(\), 1\)/.test(bsBlock),
  'backgroundColor 使用不透明 panelColor（withAlpha 置 alpha=1，不透正文、不随系统变深）');
ok(!/Color\.Transparent/.test(bsBlock),
  '阅读页半模态不再使用 Color.Transparent 背景（避免透出系统深底或正文重影）');
ok(!/blurStyle:\s*BlurStyle\.NONE/.test(bsBlock), '不写死 BlurStyle.NONE');
ok(/showClose:\s*false/.test(bsBlock) && /title:\s*undefined/.test(bsBlock),
  '关闭系统标题与系统关闭图标（改由 readerSheetHeader 自绘阅读主题字色）');

console.log('\n[2] 根容器底色统一同源');
const srIdx = reader.indexOf('private sheetRootColor()');
const srBlock = reader.slice(srIdx, srIdx + 260);
ok(srIdx > 0 && /return Md3ColorScheme\.withAlpha\(this\.vm\.panelColor\(\), 1\);/.test(srBlock),
  'sheetRootColor() 固定返回不透明阅读 panelColor');

console.log('\n[3] 目录列表与面板底色一致');
const tocIdx = reader.indexOf('tocSheet() {');
const tocBlock = reader.slice(tocIdx, tocIdx + 200);
const tocPanel = reader.slice(tocIdx, reader.indexOf('settingsSheet() {'));
const tiIdx = reader.indexOf('private tocItemColor(');
const tiBlock = reader.slice(tiIdx, tiIdx + 350);
ok(/active/.test(tiBlock) && /withAlpha\(this\.vm\.accentColor\(\), 0\.20\)/.test(tiBlock),
  '当前章保留 accent 高亮（选中态可辨，token 派生）');
ok(/return this\.sheetRootColor\(\)/.test(tiBlock), '非当前章底色复用 sheetRootColor()');
ok(!/backgroundColor\(Md3ColorScheme\.withAlpha\(this\.vm\.panelColor\(\), 1\)\)/.test(tocPanel),
  '目录/书签列表不写死重复底色（统一走 sheetRootColor()）');
ok((tocPanel.match(/backgroundColor\(this\.sheetRootColor\(\)\)/g) || []).length >= 3,
  '列表容器与书签面板底色均走 sheetRootColor()');
ok(/Column\(\)/.test(tocBlock), '目录面板仍是 Column 根容器（未改结构）');
ok(!/\.systemMaterial\(/.test(tocPanel), '目录面板内部不挂 .systemMaterial()');

console.log('\n[4] 自绘标题栏与内容同源');
ok(reader.includes('this.readerSheetHeader()') && reader.includes('fontColor(this.tocFg())') &&
  reader.includes('color: this.tocSecondary()'),
  '自绘标题/关闭图标取 tocFg()/tocSecondary()');

report('阅读页半模态实底配色守卫');
