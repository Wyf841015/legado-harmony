/**
 * 全应用按钮一致性守卫（2026-12-30）。
 *
 * 统一组件层：
 *   · ui/AppButton.ets —— 正文按钮唯一数值与交互来源（11 变体 × 3 尺寸档）
 *   · ui/AppChip.ets   —— 可选芯片唯一来源（28vp / 12fp / 胶囊 / 44vp 热区）
 *   · ui/AppTopBar.ets —— HIconButton / HTextAction 顶栏按钮唯一来源
 *
 * 守卫目标：防止新页面回退到手写 Text/Button 标准按钮、错用 scrim 作主按钮文字色、
 * 或使用与 CustomComponent 冲突的 size 属性。
 *
 * 只跑本文件：node test/button_consistency_guard_test.js
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (p) => fs.readFileSync(path.join(ETS, p), 'utf8');
const pagesDir = path.join(ETS, 'pages');
const pageFiles = fs.readdirSync(pagesDir).filter((n) => n.endsWith('.ets'));
const appButton = read('ui/AppButton.ets');
const appChip = read('ui/AppChip.ets');
const appTopBar = read('ui/AppTopBar.ets');
const allPages = pageFiles.map((n) => ({ name: n, code: fs.readFileSync(path.join(pagesDir, n), 'utf8') }));
const allApp = allPages.map((p) => p.code).join('\n');

console.log('\n[1] 统一组件层契约');
const VARIANTS = [
  'APP_BTN_PRIMARY', 'APP_BTN_SECONDARY', 'APP_BTN_DANGER', 'APP_BTN_DANGER_TONAL',
  'APP_BTN_WARN_TONAL', 'APP_BTN_NEUTRAL', 'APP_BTN_TONAL', 'APP_BTN_TEXT',
  'APP_BTN_TEXT_NEUTRAL', 'APP_BTN_TEXT_SUBTLE', 'APP_BTN_DANGER_TEXT'
];
for (const v of VARIANTS) {
  ok(appButton.includes(`export const ${v}: string`), `AppButton 导出 ${v}`);
}
ok(appButton.includes('export const APP_BTN_LG') && appButton.includes('export const APP_BTN_MD')
  && appButton.includes('export const APP_BTN_SM'), '三档尺寸常量完整（44/36/28）');
ok(/@Prop compact: boolean/.test(appButton) && /@Prop alignStart: boolean/.test(appButton),
  'compact / alignStart 布局属性存在');
ok(/@Prop bgOverride: number/.test(appButton) && /@Prop fgOverride: number/.test(appButton),
  '阅读页自定义主题色板覆盖属性存在（默认 -1 走变体）');
ok(/stateStyles\(\{/.test(appButton) && /accessibilityDescription\(/.test(appButton),
  'AppButton 内置按压/禁用反馈与无障碍描述');
ok(/@Prop selected: boolean/.test(appChip) && /HMOS_TOUCH_TARGET_MIN/.test(appChip)
  && /stateStyles\(\{/.test(appChip), 'AppChip 内置选中态、44vp 热区与按压反馈');
ok(/export struct HIconButton/.test(appTopBar) && /export struct HTextAction/.test(appTopBar),
  '顶栏 HIconButton / HTextAction 存在');

console.log('\n[2] 全应用调用覆盖');
const appBtnCalls = (allApp.match(/\bAppButton\(\{/g) || []).length;
const chipCalls = (allApp.match(/\bAppChip\(\{/g) || []).length;
ok(appBtnCalls >= 500, `正文按钮 AppButton 覆盖 ${appBtnCalls} 处（≥ 500）`);
ok(chipCalls >= 10, `可选芯片 AppChip 覆盖 ${chipCalls} 处（≥ 10）`);
const noImport = allPages.filter((p) =>
  /\bAppButton\(\{/.test(p.code) && !/from '\.\.\/ui\/AppButton'/.test(p.code));
ok(noImport.length === 0, '所有调用 AppButton 的页面均已正确导入：' + JSON.stringify(noImport.map((p) => p.name)));
const noChipImport = allPages.filter((p) =>
  /\bAppChip\(\{/.test(p.code) && !/from '\.\.\/ui\/AppChip'/.test(p.code));
ok(noChipImport.length === 0, '所有调用 AppChip 的页面均已正确导入：' + JSON.stringify(noChipImport.map((p) => p.name)));

console.log('\n[3] 负向回归守卫');
const rawBack = allPages.filter((p) =>
  /Button\(\{\s*type:\s*ButtonType\.Circle\s*\}\)\s*\{\s*HIcon\(\{\s*name:\s*'back'/.test(p.code));
ok(rawBack.length === 0, '页面不再手写圆形返回按钮（统一 HIconButton）：' + JSON.stringify(rawBack.map((p) => p.name)));
const scrimText = allPages.filter((p) =>
  /fontColor\(\s*ResourceColorTokens\.scrim\(/.test(p.code));
ok(scrimText.length === 0, '不把 scrim（黑色 40%）当按钮文字色（对比度不足）：' + JSON.stringify(scrimText.map((p) => p.name)));
const sizeProp = allPages.filter((p) =>
  /\bAppButton\(\{[\s\S]{0,400}?\bsize:/.test(p.code));
ok(sizeProp.length === 0, 'AppButton 不使用 CustomComponent 冲突属性 size（应传 sizeTier）：' + JSON.stringify(sizeProp.map((p) => p.name)));
const unknownVariants = [];
for (const p of allPages) {
  for (const m of p.code.matchAll(/\bvariant:\s*'([^']+)'/g)) {
    if (!VARIANTS.includes(m[1])) unknownVariants.push(`${p.name}:${m[1]}`);
  }
}
ok(unknownVariants.length === 0, '不存在未定义的按钮变体：' + JSON.stringify(unknownVariants.slice(0, 5)));

console.log('\n[4] 顶栏右侧操作一致性（同栏不混排实底与透明底圆钮）');
const navMenusOf = (code) => {
  const i = code.indexOf('navMenus()');
  if (i < 0) return '';
  const rest = code.slice(i);
  const j = rest.search(/\n  @Builder|\n  build\(\)/);
  return j > 0 ? rest.slice(0, j) : rest.slice(0, 6000);
};
const solidTopBar = allPages.filter((p) =>
  /backgroundColor\(this\.colors\.primary\)/.test(navMenusOf(p.code))
  || /HIconButton\(\{[\s\S]{0,240}?bgColor:\s*this\.colors\.primary/.test(p.code)
  || /HIcon\(\{\s*name:\s*'add'[\s\S]{0,400}?\.backgroundColor\(this\.colors\.primary\)/.test(p.code));
ok(solidTopBar.length === 0,
  '顶栏不出现实底主色 FAB 圆钮（统一透明底 + 主色图标）：'
  + JSON.stringify(solidTopBar.map((p) => p.name)));
const voiceNav = navMenusOf(read('pages/VoiceSettingsPage.ets'));
ok((voiceNav.match(/HIconButton\(\{/g) || []).length === 2
  && !/bgColor:/.test(voiceNav)
  && voiceNav.includes('iconColor: this.colors.onSurface')
  && voiceNav.includes('iconColor: this.colors.primary'),
  '语音设置页右上角「更多 / 新建」同为 44vp 透明底 HIconButton，仅主色图标区分层级');
const ruleNavOverflow = ['DictRulePage.ets', 'HighlightTagRulePage.ets', 'TxtTocRulePage.ets']
  .filter((name) => {
    const nav = navMenusOf(read('pages/' + name));
    return !nav.includes('Row({ space: 4 })') || /marginRight:\s*8/.test(nav);
  });
ok(ruleNavOverflow.length === 0,
  '规则管理页顶栏操作间距收紧且无重复 marginRight，避免末位 44vp 圆钮被挤出边界：'
  + JSON.stringify(ruleNavOverflow));
const aiChatCode = read('pages/AiChatPage.ets');
const aiChatStart = aiChatCode.indexOf('\n  listTopBar() {');
const aiChatNav = aiChatStart >= 0
  ? aiChatCode.slice(aiChatStart, aiChatCode.indexOf('\n  @Builder', aiChatStart))
  : '';
ok(aiChatNav.includes("name: 'add'") && aiChatNav.includes('iconColor: this.colors.primary')
  && !/backgroundColor\(this\.colors\.primary\)/.test(aiChatNav),
  'AI 对话页右上角「新建对话」与其余顶栏操作同为透明底体系');

console.log('\n[5] 全应用顶栏统一口径（全图标按钮、颜色/尺寸一致、无障碍描述齐全）');
const topBarRegionsOf = (code) => {
  const re = /@Builder\s+(\w*(?:[Mm]enu|[Tt]op[Bb]ar|[Tt]itle[Bb]ar|[Hh]eader)\w*)\s*\(\)\s*\{/g;
  const out = [];
  let m;
  while ((m = re.exec(code))) {
    if (/headerBlock|dirHeader|SheetContent|SheetHeader|readerSheetHeader/.test(m[1])) continue;
    const rest = code.slice(m.index);
    const j = rest.search(/\n  @Builder|\n  build\(\)/);
    out.push({ name: m[1], code: j > 0 ? rest.slice(0, j) : rest.slice(0, 6000) });
  }
  return out;
};
const allTopBars = allPages.flatMap((p) => topBarRegionsOf(p.code).map((r) => ({ page: p.name, ...r })));
const textMore = allTopBars.filter((r) => /Text\('更多'\)/.test(r.code));
ok(textMore.length === 0,
  '顶栏「更多」一律图标（HIconButton name: more），不再出现文字「更多」：'
  + JSON.stringify(textMore.map((r) => `${r.page}#${r.name}`)));
const solidPrimaryTop = allTopBars.filter((r) =>
  /APP_BTN_PRIMARY|backgroundColor\(this\.colors\.primary\)|backgroundColor\(this\.pressedColor\(this\.colors\.primary\)\)/.test(r.code));
ok(solidPrimaryTop.length === 0,
  '顶栏不出现实底主色文字/图标按钮（统一透明底）：'
  + JSON.stringify(solidPrimaryTop.map((r) => `${r.page}#${r.name}`)));
const rawTextActions = allTopBars.filter((r) =>
  /Button\(\)\s*\{\s*Text\(/.test(r.code) || /\bAppButton\(\{/.test(r.code));
ok(rawTextActions.length === 0,
  '顶栏操作统一走公共组件，不手写 Button 或 AppButton：'
  + JSON.stringify(rawTextActions.map((r) => `${r.page}#${r.name}`)));
// 全图标收敛：顶栏不得再出现 HTextAction（含 topTextButton 等间接封装）
const textActionTop = allTopBars.filter((r) => /\bHTextAction\(\{/.test(r.code));
ok(textActionTop.length === 0,
  '顶栏右侧操作全部为图标按钮（不再出现 HTextAction 文字动作）：'
  + JSON.stringify(textActionTop.map((r) => `${r.page}#${r.name}`)));
const textActionAny = allPages.filter((p) => /\bHTextAction\(\{/.test(p.code));
ok(textActionAny.length === 0,
  '全应用页面不再调用 HTextAction（统一 HIconButton）：'
  + JSON.stringify(textActionAny.map((p) => p.name)));
const badMoreColor = [];
const badAddColor = [];
const badCheckColor = [];
const badRegularColor = [];
const missingDesc = [];
for (const r of allTopBars) {
  for (const b of r.code.matchAll(/HIconButton\(\{([\s\S]{0,420})/g)) {
    const c = b[0];
    const n = (c.match(/name:\s*'([^']+)'/) || [])[1] || '';
    const nExpr = (c.match(/name:\s*([^,\n]+)/) || [])[1] || '';
    const col = (c.match(/iconColor:\s*([^,\n]+)/) || [])[1] || '';
    if (!/description:\s*\S/.test(c.slice(0, 260))) missingDesc.push(`${r.page}#${r.name}:${n || nExpr}`);
    if (n === 'more' && col !== 'this.colors.onSurface') badMoreColor.push(`${r.page}#${r.name}`);
    if (n === 'add' && col !== 'this.colors.primary') badAddColor.push(`${r.page}#${r.name}`);
    if (n === 'check' && col !== 'this.colors.primary') badCheckColor.push(`${r.page}#${r.name}`);
    if (n && ['search', 'refresh', 'back'].includes(n) && col !== 'this.colors.onSurface') {
      badRegularColor.push(`${r.page}#${r.name}:${n}`);
    }
  }
}
ok(badMoreColor.length === 0, '全部「更多」图标统一 onSurface 色：' + JSON.stringify(badMoreColor));
ok(badAddColor.length === 0, '全部「新建/添加」图标统一 primary 色：' + JSON.stringify(badAddColor));
ok(badCheckColor.length === 0, '全部「保存/完成」确认图标统一 primary 色：' + JSON.stringify(badCheckColor));
ok(badRegularColor.length === 0, '全部「搜索/刷新/返回」常规图标统一 onSurface 色：' + JSON.stringify(badRegularColor));
ok(missingDesc.length === 0, '全部顶栏图标按钮带无障碍描述：' + JSON.stringify(missingDesc.slice(0, 5)));

console.log('\n[6] 窄插槽控件不越界（设置页字号/首行缩进步进器）');
const settingsCode = read('pages/SettingsPage.ets');
const trailingBuilders = ['fontSizeStepper', 'indentStepper'].map((name) => {
  const start = settingsCode.indexOf(`  ${name}() {`);
  return { name, code: start >= 0 ? settingsCode.slice(start, start + 900) : '' };
});
for (const b of trailingBuilders) {
  ok(b.code.length > 0 && /NumberStepper\(\{[\s\S]*?compact:\s*true/.test(b.code),
    `${b.name} 中的 NumberStepper 开启紧凑模式（定宽数值区，不撑出页面）`);
}
const stepperCode = read('ui/NumberStepper.ets');
ok(/@Prop compact:\s*boolean\s*=\s*false/.test(stepperCode)
  && /this\.compact \? STEPPER_COMPACT_VALUE_WIDTH : '100%'/.test(stepperCode),
  'NumberStepper 紧凑模式仅收窄数值区，不影响整宽用法（TtsEnginePage）');

console.log('\n[7] DropDownMenu 图标触发区可点击（点击透传给 bindMenu）');
const topBarCode = read('ui/AppTopBar.ets');
ok(/@Prop menuTrigger:\s*boolean\s*=\s*false/.test(topBarCode)
  && /if \(this\.menuTrigger\)/.test(topBarCode),
  'HIconButton 提供 menuTrigger 模式：渲染非 Button 展示层，不消费点击');
const badMenuTriggers = [];
for (const p of allPages) {
  const re = /DropDownMenu\(\{[\s\S]*?\}\)\s*\{/g;
  let m;
  while ((m = re.exec(p.code))) {
    const tail = p.code.slice(m.index + m[0].length, m.index + m[0].length + 300);
    const hi = tail.indexOf('HIconButton({');
    if (hi < 0 || hi > 120) continue;
    const block = tail.slice(hi, hi + 220);
    if (!/menuTrigger:\s*true/.test(block)) badMenuTriggers.push(p.name);
  }
}
ok(badMenuTriggers.length === 0,
  '所有 DropDownMenu 的 HIconButton 触发区设 menuTrigger: true：'
  + JSON.stringify(badMenuTriggers));

report();
