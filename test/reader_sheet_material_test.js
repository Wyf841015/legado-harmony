/*
 * 第四层②「目录/设置半模态接 HDS 真材质」守卫测试。
 *
 * 关键约束（踩过的坑）：
 *  1. SheetOptions.systemMaterial 是 API 26 才有的字段 —— 直接给 bindSheet 传材质，
 *     不要在 builder 根组件上挂 .systemMaterial()（内容区自绘组件不在系统作用域，无效）。
 *  2. backgroundColor 默认 Color.White 会整片盖住材质 —— 材质生效时必须显式 Transparent；
 *     材质关闭/不支持时用不透明 panelColor 兜底（深色下发黑、正文重影的老坑）。
 *  3. 场景映射：目录→CHAPTER_LIST_SHEET、设置→SETTINGS_DIALOG、翻译/词典→BOTTOM_SHEET，
 *     全部走 ImmersiveMaterialConfig，尊重用户总开关与低算力降级。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const reader = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');
const sheetDts = fs.readFileSync(path.join(U.ROOT, '.compiler/types/arkui/common.d.ts'), 'utf8');

console.log('\n[1] SDK 声明与导入');
ok(/systemMaterial\?: SystemUiMaterial;/.test(sheetDts),
  'SheetOptions 声明含 systemMaterial 字段（API 26）');
ok(/import \{ ImmersiveMaterialConfig, GlassScene \} from '\.\.\/theme\/ImmersiveMaterialConfig'/.test(reader),
  'ReaderPage 导入材质配置与场景枚举');

console.log('\n[2] bindSheet 选项');
const bsIdx = reader.indexOf('.bindSheet($$this.sheetVisible, this.sheetContent, {');
const bsBlock = reader.slice(bsIdx, bsIdx + 1400);
ok(/systemMaterial:/.test(bsBlock), 'bindSheet 传 systemMaterial 选项');
ok(/backgroundColor:/.test(bsBlock) && /Color\.Transparent/.test(bsBlock),
  '材质生效时 backgroundColor 显式透明');
ok(/(0xFF000000 \| \(this\.vm\.panelColor\(\) & 0x00FFFFFF\))/.test(bsBlock),
  '材质关闭时保留不透明 panelColor 兜底');
ok(!/blurStyle:\s*BlurStyle\.NONE/.test(bsBlock),
  '移除原来写死的 BlurStyle.NONE（由系统材质接管模糊）');

console.log('\n[3] 场景映射与材质开关');
const smIdx = reader.indexOf('private sheetMaterial()');
const smBlock = reader.slice(smIdx, smIdx + 500);
ok(/GlassScene\.CHAPTER_LIST_SHEET/.test(smBlock), '目录→目录抽屉场景');
ok(/GlassScene\.SETTINGS_DIALOG/.test(smBlock), '设置→设置弹窗场景');
ok(/GlassScene\.BOTTOM_SHEET/.test(smBlock), '翻译/词典→底部面板场景');
ok(/ImmersiveMaterialConfig\.materialFor\(/.test(smBlock),
  '材质经 materialFor 组装（含用户总开关与低算力降级判断）');

const srIdx = reader.indexOf('private sheetRootColor()');
const srBlock = reader.slice(srIdx, srIdx + 400);
ok(/sheetMaterial\(\) === undefined/.test(srBlock), '根底色按材质是否生效分支');
ok(/Color\.Transparent/.test(srBlock), '材质生效时根容器透明让材质透上来');

console.log('\n[4] 目录列表与面板上方材质一致（用户反馈：下半部分实色块不好看）');
const tocIdx = reader.indexOf('tocSheet() {');
const tocBlock = reader.slice(tocIdx, tocIdx + 200);
const tocPanel = reader.slice(tocIdx, reader.indexOf('settingsSheet() {'));
const tiIdx = reader.indexOf('private tocItemColor(');
const tiBlock = reader.slice(tiIdx, tiIdx + 350);
ok(/active/.test(tiBlock) && /0x3338BDF8/.test(tiBlock) && /0x1A3370FF/.test(tiBlock),
  '当前章保留高对比 accent 高亮（选中态可辨）');
ok(/return this\.sheetRootColor\(\)/.test(tiBlock),
  '非当前章底色复用根容器策略（材质生效时透明）');
// 目录面板范围内（tocSheet 到 settingsSheet）不再有写死的不透明 panelColor 底色
ok(!/backgroundColor\(0xFF000000 \| \(this\.vm\.panelColor\(\)/.test(tocPanel),
  '目录/书签列表不再写死不透明底色（与上半部分毛玻璃分界）');
ok((tocPanel.match(/backgroundColor\(this\.sheetRootColor\(\)\)/g) || []).length >= 3,
  '列表容器与书签面板底色均走 sheetRootColor() 统一材质');

console.log('\n[5] 负向守卫');
ok(/Column\(\)/.test(tocBlock), '目录面板仍是 Column 根容器（未改结构）');
ok(!/\.systemMaterial\(/.test(tocPanel),
  '不在 builder 内部挂 .systemMaterial()（内容区非系统作用域，无效）');

report();
