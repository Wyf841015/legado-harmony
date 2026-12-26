/*
 * 深色主题配色审查 —— 全量 token 化守卫测试（P1–P3 收口版）。
 *
 * 背景（深色主题「菜单看不清」的四个主根因）：
 *   A. 阅读页半模态材质深浅取 App 深浅（materialFor 内部 currentDark），
 *      而阅读主题独立于 App 深浅 → 材质底色与文字深浅错配。
 *   B. ui/BottomSheet 的 bindSheet 未传 backgroundColor，系统默认 Color.White
 *      不跟深浅，深色主题下变成「白底浅字」。
 *   C. 阅读目录配色写死冷色字面量（0xFFECEFF4 / 0xFF6CB6FF / 0x3338BDF8 …），
 *      与阅读主题色板脱节。
 *   D. HomePage.showMoreMenu 的 promptAction.Button.color 写死 '#333333'，
 *      深色系统菜单底上几乎不可见；另有散落的阴影/遮罩/亮边/角标硬编码。
 *
 * 第二轮审计补漏（P1–P3）：
 *   P1. 漫画仿真翻页纸背/高光写死米白与纯白 rgba，深色阅读主题下与页面错配；
 *   P2. 前景翻转两套标准、AloudFloatPage 阴影黑、MarkingModels 与 PresetPalettes
 *       双源、折页阴影常量、内置 Web 服务 CSS 固定深色；
 *   P3. 11 个旧页面 188 处 $r('app.color.*') 只分系统深浅、不跟随自定义主题。
 *
 * 本测试守卫：
 *   1. UI 目录去注释后不得出现任何颜色字面量（0xAARRGGBB / #RRGGBB / Color.*
 *      / 静态 rgb(a) / 命名色 / $r('app.color.*') 资源色）；
 *   2. 唯一例外 widget/pages/ContinueReadCard.ets 的本地 CARD_* 常量必须与
 *      SemanticColors.widgetPalette() 逐一同值（ArkTS 卡片不能 import 业务模块）；
 *   3. ResourceColorTokens 映射与 color.json 键集合一一对应；
 *   4. 根因 A/B/C/D 与 P1/P2/P3 的修复点不被回退。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ROOT = U.ROOT;
const ETS = path.join(ROOT, 'entry/src/main/ets');
const readEts = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');
const readRoot = (rel) => fs.readFileSync(path.join(ROOT, rel), 'utf8');

/** 去掉块注释与行注释（兼容 CRLF） */
function stripComments(src) {
  return src.replace(/\/\*[\s\S]*?\*\//g, '').split('\n')
    .map((l) => l.replace(/\/\/[^\r\n]*/g, '')).join('\n');
}

function walk(dir) {
  const out = [];
  for (const name of fs.readdirSync(dir)) {
    const p = path.join(dir, name);
    if (fs.statSync(p).isDirectory()) {
      out.push(...walk(p));
    } else if (p.endsWith('.ets')) {
      out.push(p);
    }
  }
  return out;
}

/** 颜色字面量识别（跳过动态插值模板、HTML 实体与位掩码常量） */
const UI_LITERAL_RE = /0x[0-9A-Fa-f]{8}\b|(?<!&)#[0-9A-Fa-f]{3,8}\b|\bColor\.(White|Black|Red|Green|Blue|Gray|Grey|Yellow|Orange|Pink)\b|\brgba?\([^)]*\)|\$r\('app\.color\.[A-Za-z0-9_]+'\)|['"](white|black|red|green|blue|gray|grey|yellow|orange)['"]/g;
const ALLOWED_EXACT = new Set(['0x00000000']);

console.log('\n[1] UI 目录无任何颜色字面量 / 资源色引用');
const UI_DIRS = ['pages', 'ui', 'components', 'playback', 'viewmodel', 'entryability', 'widget'];
const offenders = [];
let scanned = 0;
for (const d of UI_DIRS) {
  for (const file of walk(path.join(ETS, d))) {
    const rel = path.relative(ETS, file).replace(/\\/g, '/');
    const code = stripComments(fs.readFileSync(file, 'utf8'));
    code.split('\n').forEach((line, i) => {
      const m = line.match(UI_LITERAL_RE);
      if (!m) {
        return;
      }
      const rest = m.filter((v) => !ALLOWED_EXACT.has(v) && !(v.startsWith('rgb') && v.includes('${')));
      if (rest.length === 0) {
        return;
      }
      // 桌面卡片不能 import 业务模块：本地 CARD_* 常量允许，值一致性在 [2] 校验
      if (rel === 'widget/pages/ContinueReadCard.ets' && /^const CARD_\w+:\s*string\s*=/.test(line.trim())) {
        return;
      }
      offenders.push(`${rel}:${i + 1} ${rest.join(',')}`);
    });
    scanned++;
  }
}
eq(offenders.length, 0, `UI ${scanned} 个 ets 文件无硬编码颜色字面量 / 资源色`);
if (offenders.length > 0) {
  console.log('   违规样例（前 15）：\n   ' + offenders.slice(0, 15).join('\n   '));
}

console.log('\n[2] 派生语义色 SemanticColors 出口');
const { SemanticColors } = U.loadEts('theme/SemanticColors.ets');
const { PresetPalettes } = U.loadEts('theme/PresetPalettes.ets');
const { ThemeTokens } = U.loadEts('theme/ThemeTokens.ets');
const wp = SemanticColors.widgetPalette();
const cardSrc = readEts('widget/pages/ContinueReadCard.ets');
const cardPairs = [
  ['CARD_BG', wp.background], ['CARD_TITLE', wp.title], ['CARD_SUBTITLE', wp.subtitle],
  ['CARD_META', wp.meta], ['CARD_ACCENT', wp.accent], ['CARD_ACCENT_FG', wp.accentForeground],
];
for (const [name, val] of cardPairs) {
  const hex = '#' + (val >>> 0).toString(16).slice(2, 8).toUpperCase();
  ok(cardSrc.includes(`const ${name}: string = '${hex}';`),
    `卡片常量 ${name} 与 widgetPalette 同值 (${hex})`);
}
eq(SemanticColors.transparent(), 0, 'transparent() 为 0');
eq(SemanticColors.shadow({ scrim: 0xFF123456 }), 0x26123456, 'shadow 叠 15% alpha 保留 rgb');
eq(SemanticColors.onAccent(0xFFFFE0B2), 0x000000, '浅色强调色上的图标翻成深色');
eq(SemanticColors.onAccent(0xFF1A237E), 0xFFFFFF, '深色强调色上的图标保持白色');
eq(SemanticColors.onColor(0xFFFFFFFF), 0x000000, 'onColor 与 foregroundOn 同口径（白底黑字）');
eq(SemanticColors.onColor(0xFF000000), 0xFFFFFF, 'onColor 黑底白字');
eq(SemanticColors.glassEdge(true), 0x66FFFFFF, '深色玻璃亮边 40% 白');
eq(typeof SemanticColors.titleShadowHex({ scrim: 0xFF000000 }), 'string', 'titleShadowHex 返回字符串');
eq(SemanticColors.backPaperRgba(0xFF12110F), 'rgba(189, 188, 188, 1)', '深色纸背向白提亮 72%');
eq(SemanticColors.edgeHighlightRgba(true), 'rgba(255, 255, 255, 0.278)', '深色边缘高光 28% 白');
eq(SemanticColors.curlShadowBack(), 0x29111111, '折页背面阴影与几何标定值一致');
eq(SemanticColors.curlShadowFront(), 0x4D111111, '折页折缝阴影与几何标定值一致');
eq(SemanticColors.curlShadowFolder(), 0x73333333, '折页纸夹阴影与几何标定值一致');
eq(SemanticColors.isDarkScheme(ThemeTokens.forDark(true)), true, '深色色板判定正确');
eq(SemanticColors.isDarkScheme(ThemeTokens.forDark(false)), false, '浅色色板判定正确');
eq(PresetPalettes.capsuleBgPresets().length, 6, '胶囊底色预设 6 项');
eq(PresetPalettes.themeSeedPresets().length, 8, '主题种子预设 8 色');

console.log('\n[3] 资源色兼容映射与资源色板键集合');
const { ResourceColorTokens } = U.loadEts('theme/ResourceColorTokens.ets');
const baseKeys = JSON.parse(readRoot('entry/src/main/resources/base/element/color.json')).color.map((c) => c.name);
const darkKeys = JSON.parse(readRoot('entry/src/main/resources/dark/element/color.json')).color.map((c) => c.name);
const allKeys = [...new Set([...baseKeys, ...darkKeys])].sort();
eq(JSON.stringify([...ResourceColorTokens.NAMES].sort()), JSON.stringify(allKeys),
  `ResourceColorTokens.NAMES 覆盖全部 ${allKeys.length} 个资源键`);
const light = ThemeTokens.forDark(false), dark = ThemeTokens.forDark(true);
for (const k of allKeys) {
  ok(typeof ResourceColorTokens[k] === 'function', `ResourceColorTokens.${k} 存在`);
}
ok(ResourceColorTokens.brand(light) === light.primary && ResourceColorTokens.brand(dark) === dark.primary &&
  ResourceColorTokens.brand(light) !== ResourceColorTokens.brand(dark),
  'brand 跟随主题色板深浅而非固定资源色');
ok(ResourceColorTokens.success(light) === 0xFF236B26 && ResourceColorTokens.success(dark) === 0xFF6BCB77,
  'success 跟随主题深浅');
ok(ResourceColorTokens.overlay(light) !== ResourceColorTokens.overlay(dark),
  'overlay 跟随主题深浅');

console.log('\n[4] P1/P2/P3 回归点');
const readP1 = () => stripComments(readEts('pages/MangaReaderPage.ets'));
const reader = stripComments(readEts('pages/ReaderPage.ets'));
const overlay = stripComments(readEts('ui/PageCurlOverlay.ets'));
ok(/backPaperColor:\s*SemanticColors\.backPaperRgba\(this\.colors\.background\)/.test(readP1()),
  '漫画翻页纸背取当前主题背景派生');
ok(/edgeHighlightColor:\s*SemanticColors\.edgeHighlightRgba\(\s*SemanticColors\.isDarkScheme\(this\.colors\)\)/.test(readP1()),
  '漫画翻页边缘高光按主题深浅派生');
ok(!/rgba\(250, 246, 238/.test(readP1() + overlay),
  '漫画页与 PageCurlOverlay 默认值均无米白硬编码');
ok(/@Prop backPaperColor: string = SemanticColors\.backPaperRgba\(/.test(overlay),
  'PageCurlOverlay 纸背默认值走 SemanticColors');
ok(/private backPaperColor\(\): string \{\s*return SemanticColors\.backPaperRgba\(/.test(reader),
  '文字书纸背与漫画共用 SemanticColors.backPaperRgba');
ok(/SemanticColors\.curlShadowBack\(\)/.test(stripComments(readEts('core/PageCurlGeometry.ets'))),
  '折页阴影常量来自 SemanticColors');
ok(/MARKING_DEFAULT_COLOR: number = PresetPalettes\.MARKING_DEFAULT/.test(stripComments(readEts('core/MarkingModels.ets'))),
  '划线默认色与预设色板单一同源');
ok(/foregroundOn\(color: number\): number \{\s*return SemanticColors\.onColor\(color\);/.test(
  stripComments(readEts('theme/CustomThemeRegistry.ets'))),
  'CustomThemeRegistry.foregroundOn 委托 SemanticColors.onColor');
ok(/windowShadow\(this\.colors\)/.test(stripComments(readEts('pages/AloudFloatPage.ets'))),
  '朗读悬浮窗阴影走 SemanticColors.windowShadow');
ok(/@Prop markColor: number = SemanticColors\.onColor\(/.test(stripComments(readEts('ui/ColorPicker.ets'))),
  '取色器默认勾色走 SemanticColors.onColor');
const { webServiceCss } = U.loadEts('core/WebServiceHttp.ets');
const { Md3ColorScheme } = U.loadEts('theme/ThemeTokens.ets');
const cssLight = webServiceCss(light), cssDark = webServiceCss(dark);
ok(cssLight !== cssDark &&
  cssLight.includes(Md3ColorScheme.toRgbHex(light.background)) &&
  cssDark.includes(Md3ColorScheme.toRgbHex(dark.background)),
  '内置 Web 服务 CSS 按主题色板生成');
ok(!/#[0-9A-Fa-f]{3,8}/.test(stripComments(readEts('core/WebServiceHttp.ets'))),
  'WebServiceHttp 源码无 CSS 色值字面量');

console.log('\n[5] 根因 A/B/C/D 回归点');
const srStart = reader.indexOf('private sheetRootColor()');
ok(srStart > 0, 'ReaderPage 存在 sheetRootColor()');
const srBody = reader.slice(srStart, srStart + 260);
ok(/return Md3ColorScheme\.withAlpha\(this\.vm\.panelColor\(\), 1\);/.test(srBody) &&
  !srBody.includes('materialFor('),
  '阅读页半模态底色固定用不透明阅读 panelColor，不走 App 深浅/玻璃材质');
ok(/tocFg\(\)[\s\S]{0,80}this\.vm\.textColor\(\)/.test(reader) &&
  /tocSecondary\(\)[\s\S]{0,80}this\.vm\.secondaryColor\(\)/.test(reader) &&
  /tocAccent\(\)[\s\S]{0,80}this\.vm\.accentColor\(\)/.test(reader),
  '目录前景/次级/强调色取阅读主题色板');
ok(/Md3ColorScheme\.toRgbHex\(ThemeTokens\.current\(\)\.primary\)/.test(stripComments(readEts('pages/HomePage.ets'))),
  '首页动作菜单按钮色取主题 primary');
const bs = stripComments(readEts('ui/BottomSheet.ets'));
ok(/private sheetBackground\(\)/.test(bs) && /backgroundColor:\s*this\.sheetBackground\(\)/.test(bs),
  '通用 BottomSheet 显式设置 backgroundColor');
ok(/surfaceContainerLow/.test(bs.slice(bs.indexOf('private sheetBackground()'), bs.indexOf('private sheetBackground()') + 400)),
  'BottomSheet 无材质兜底为 surfaceContainerLow');
const rt = readEts('theme/ReaderTheme.ets');
ok(rt.includes('0xFF6E5E49'), 'PARCHMENT 次级文字已调深（5.11:1）');
ok(rt.includes('0xFF357047'), 'EYE_CARE 强调色已调深（5.08:1）');
ok(rt.includes('0xFF858585'), 'PURE_BLACK 次级文字已调亮（浮层上 5.12:1）');

console.log('\n[6] 12 处数组 bindMenu 迁移到 DropDownMenu（动作模式 token 化）');
const dd = stripComments(readEts('ui/DropDownMenu.ets'));
ok(dd.indexOf('@BuilderParam triggerSlot') >= 0, 'DropDownMenu 提供 triggerSlot 保留原触发按钮外观');
ok(dd.indexOf('private actionMenu()') < 0 && dd.indexOf('actionMenu() {') >= 0, 'DropDownMenu 实现 actionMenu 构建器');
const amBlock = dd.slice(dd.indexOf('actionMenu() {'), dd.indexOf('actionMenu() {') + 600);
ok(amBlock.includes('Text(a.title)') && amBlock.includes('.fontColor(this.actionColor(a))'),
  'actionMenu 的 Text 显式绑定主题色（onSurface / error）');
const mmStart = dd.indexOf('private menuBackgroundColor()');
ok(mmStart > 0 && dd.slice(mmStart, mmStart + 400).includes('this.colors.surfaceContainerHigh') &&
  dd.slice(mmStart, mmStart + 400).includes('ImmersiveMaterialConfig.materialFor(GlassScene.POPUP_MENU)'),
  '菜单底板无材质时兜底 surfaceContainerHigh、有材质时透明');
ok(/backgroundColor:\s*this\.menuBackgroundColor\(\)/.test(dd) &&
  (dd.match(/backgroundColor:\s*this\.menuBackgroundColor\(\)/g) || []).length === 3,
  '动作、筛选自定义触发、筛选默认三种 bindMenu 都显式传 token 化 backgroundColor');

// 12 个原 bindMenu([...]) 页面：不得残留任何 .bindMenu(，统一走 DropDownMenu 且传入 colors: this.colors
const MIGRATED_PAGES = [
  'pages/BookGroupPage.ets', 'pages/BookSourcePage.ets', 'pages/BookSourceEditPage.ets',
  'pages/BookshelfPage.ets', 'pages/BookmarkPage.ets', 'pages/HomePage.ets',
  'pages/ReadRecordPage.ets', 'pages/ReplaceRulePage.ets', 'pages/RssFavoritesPage.ets',
  'pages/RssSourceEditPage.ets', 'pages/WebViewPage.ets',
];
for (const rel of MIGRATED_PAGES) {
  const src = stripComments(readEts(rel));
  ok(!src.includes('.bindMenu('), `${rel} 已无 .bindMenu( 调用`);
  ok(src.includes('DropDownMenu({') && src.includes('colors: this.colors'),
    `${rel} 使用 DropDownMenu 并传入当前主题色板`);
}
// 整个 pages 目录不得再出现任何 .bindMenu(（菜单统一走 DropDownMenu）
const bindOffenders = [];
for (const file of walk(path.join(ETS, 'pages'))) {
  const code = stripComments(fs.readFileSync(file, 'utf8'));
  if (/\.bindMenu\(/.test(code)) {
    bindOffenders.push(path.basename(file));
  }
}
eq(bindOffenders.length, 0, 'pages/ 全目录无 .bindMenu( 残留（含 RssPage）');

// RssPage：管理动作 + 分组单选双组模型并入 DropDownMenu 筛选模式，保留自定义圆形 more 触发按钮
const rss = stripComments(readEts('pages/RssPage.ets'));
ok(rss.includes('DropDownMenu({') && rss.includes('customTrigger: true') &&
  rss.includes('showTriggerSelection: false') && rss.includes('colors: this.colors'),
  'RssPage 用 DropDownMenu 自定义触发器并关闭触发条选中回显');
ok(!rss.includes('@Builder\n  moreMenu(') && !rss.includes('MenuItemGroup({'),
  'RssPage 移除自绘 Menu()/MenuItemGroup 菜单');
ok(rss.includes("id: RSS_MORE_ID_MANAGE") && rss.includes("id: RSS_MORE_ID_REFRESH") &&
  rss.includes('id: RSS_MORE_GROUP_PREFIX + opt.group'),
  'RssPage 管理动作与分组选项 id 前缀隔离');
ok(rss.includes('this.vm.setGroup(groupKey)') && rss.includes('RSS_MORE_GROUP_PREFIX + this.currentGroupKey()'),
  'RssPage 保留分组切换逻辑与当前分组选中勾');
ok(/handleOptionTap\(o, g\)/.test(dd) && dd.includes('MenuItemGroup({ header: () =>') &&
  dd.includes('groupHeaderText(title: string)') && dd.includes('.fontColor(this.colors.onSurfaceVariant)'),
  'DropDownMenu systemMenu 分组头走 token 色、点选回传真实所属分组');
ok(dd.includes('this.customTrigger && this.hasGroups()') && dd.includes('.bindMenu(this.systemMenu'),
  'DropDownMenu 支持筛选模式自定义触发器分支');

console.log('\n[7] 阅读页「更多」BottomSheet 面板底与内容同源（强制深色不糊字）');
ok(bs.includes('@Prop usePanelTheme: boolean = false') && bs.includes('@Prop panelBg: number = 0') &&
  bs.includes('@Prop panelFg: number = 0') && bs.includes('@Prop panelDark: boolean = false'),
  'BottomSheet 提供可选 usePanelTheme/panelBg/panelFg/panelDark（默认 false 不影响其它页面）');
const smSheetStart = bs.indexOf('private sheetSystemMaterial(scene: GlassScene)');
const smSheetBlock = bs.slice(smSheetStart, smSheetStart + 800);
ok(smSheetStart > 0 && /if \(this\.usePanelTheme\) \{\s*return undefined;\s*\}/.test(smSheetBlock) &&
  smSheetBlock.includes('return ImmersiveMaterialConfig.materialFor(scene);'),
  'BottomSheet 阅读模式关闭 systemMaterial 防系统深底盖面板色（普通模式仍走 materialFor）');
const bgSheetStart = bs.indexOf('private sheetBackground()');
const bgSheetBlock = bs.slice(bgSheetStart, bgSheetStart + 400);
ok(bgSheetBlock.includes('Md3ColorScheme.withAlpha(this.panelBg, 1)') &&
  bgSheetBlock.includes('this.colors.surfaceContainerLow'),
  'BottomSheet 材质关闭时阅读模式兜底不透明 panelBg、普通模式兜底 surfaceContainerLow');
ok(/if \(this\.usePanelTheme\) \{\s*this\.header\(\)/.test(bs) &&
  bs.includes('color: this.usePanelTheme ? this.panelFg : this.colors.onSurfaceVariant') &&
  bs.includes('fontColor(this.usePanelTheme ? this.panelFg : this.colors.onSurface)'),
  '阅读模式自绘标题与关闭图标用 panelFg（不吃系统强制深色白字）');
ok(bs.includes('showClose: this.usePanelTheme ? false : this.showClose') &&
  bs.includes('title: this.sheetTitleOption()') &&
  bs.includes('systemMaterial: this.sheetSystemMaterial(GlassScene.BOTTOM_SHEET)'),
  'bindSheet 在阅读模式下关闭系统标题/关闭按钮并接 sheetSystemMaterial');
const readerClean = stripComments(reader);
const moreStart = readerClean.indexOf('show: this.moreVisible');
const moreBlock = readerClean.slice(moreStart - 30, moreStart + 600);
ok(moreBlock.includes('usePanelTheme: true') &&
  moreBlock.includes('panelBg: this.vm.panelColor()') &&
  moreBlock.includes('panelFg: this.vm.textColor()') &&
  moreBlock.includes('panelDark: this.isDarkTheme()'),
  'ReaderPage 更多 BottomSheet 底色/标题色/深浅全部传阅读主题 palette');

report();
