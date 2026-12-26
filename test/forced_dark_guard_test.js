/*
 * 强制深色（应用内深色模式 = COLOR_MODE_DARK）专项配色守卫。
 *
 * 背景：
 *  强制深色会把 ApplicationContext.setColorMode(COLOR_MODE_DARK) 下发到系统层——
 *  系统半模态标题/关闭图标、玻璃材质基底、输入框默认字色全部按「深色系统」渲染。
 *  若内容区使用阅读主题色（vm.textColor 等）或冻结的色板快照，就会出现：
 *    · 浅色阅读面板 + 系统白字标题（看不清）
 *    · 深色玻璃 + 浅色阅读主题深色正文（糊成一片）
 *    · 切主题后仍驻留的旧组件沿用 defaultColors() 旧快照（半新半旧）
 *  本测试把「底字同源 + 材质赋色同源 + 色板响应式 + 组件显式传色板」钉死，纯静态扫描、不依赖真机。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');

function walk(dir, out) {
  const res = out || [];
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, ent.name);
    if (ent.isDirectory()) {
      walk(p, res);
    } else if (ent.name.endsWith('.ets')) {
      res.push(p);
    }
  }
  return res;
}

/** 注释与字符串字面量替换为等长空白（保留换行与原始索引），避免括号配对被注释/字符串里的括号干扰 */
function maskSource(raw) {
  let s = raw.replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, ' '));
  s = s.replace(/\/\/[^\n]*/g, (m) => ' '.repeat(m.length));
  s = s.replace(/'(?:\\.|[^'\\\n])*'|"(?:\\.|[^"\\\n])*"|`(?:\\.|[^`\\])*`/g,
    (m) => '"' + ' '.repeat(m.length - 2) + '"');
  return s;
}

/** 提取 Name({ ... }) 第一个参数对象字面量（含闭合大括号），按花括号配对 */
function extractCallBlocks(masked, name) {
  const blocks = [];
  const re = new RegExp('\\b' + name + '\\s*\\(\\s*\\{', 'g');
  let m;
  while ((m = re.exec(masked)) !== null) {
    const openIdx = masked.indexOf('{', m.index);
    let depth = 0;
    let closeIdx = -1;
    for (let k = openIdx; k < masked.length; k++) {
      if (masked[k] === '{') {
        depth++;
      } else if (masked[k] === '}') {
        depth--;
        if (depth === 0) {
          closeIdx = k;
          break;
        }
      }
    }
    if (closeIdx > 0) {
      blocks.push({ index: m.index, text: masked.slice(m.index, closeIdx + 1) });
    }
  }
  return blocks;
}

/** 从组件参数起点向后截取属性链，直到下一个同级组件调用或控制语句 */
function modifierChain(raw, masked, callIndex) {
  const re = /\n\s{0,32}(?:Text|Button|TextInput|TextArea|Row|Column|Image|HIcon|Divider|Blank|Toggle|Slider|Select|ListItem|ForEach|if|else)\b/;
  const tailMasked = masked.slice(callIndex);
  const m = re.exec(tailMasked.slice(20));
  const end = m ? callIndex + 20 + m.index : callIndex + 1600;
  return raw.slice(callIndex, end);
}

const allEts = walk(ETS);
const rawOf = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');
const cleanOf = (rel) => maskSource(rawOf(rel)).replace(/[ \t]+/g, ' ');

/* ─────────── [1] 通用 BottomSheet 支持阅读面板同源模式 ─────────── */
console.log('\n[1] ui/BottomSheet 阅读面板同源模式');
const bsRaw = rawOf('ui/BottomSheet.ets');
const bsClean = maskSource(bsRaw);
ok(bsClean.includes('@Prop usePanelTheme: boolean = false') &&
  bsClean.includes('@Prop panelBg: number = 0') &&
  bsClean.includes('@Prop panelFg: number = 0') &&
  bsClean.includes('@Prop panelDark: boolean = false'),
  'BottomSheet 提供可选 usePanelTheme 四参且默认关闭（其它页面不受影响）');

const smStart = bsClean.indexOf('private sheetSystemMaterial(scene: GlassScene)');
const smBlock = bsClean.slice(smStart, smStart + 900);
ok(smStart > 0 &&
  /if \(this\.usePanelTheme\) \{\s*return undefined;\s*\}/.test(smBlock) &&
  smBlock.includes('return ImmersiveMaterialConfig.materialFor(scene);'),
  'usePanelTheme 强制关闭 systemMaterial（避免 SheetPage 深底盖面板色），普通模式保留 materialFor');

const bgStart = bsClean.indexOf('private sheetBackground()');
const bgBlock = bsClean.slice(bgStart, bgStart + 400);
ok(bgBlock.includes('Md3ColorScheme.withAlpha(this.panelBg, 1)') &&
  bgBlock.includes('this.colors.surfaceContainerLow'),
  '材质关闭时阅读模式兜底不透明 panelBg、普通模式兜底 surfaceContainerLow');
ok(/if \(this\.usePanelTheme\) \{\s*this\.header\(\)/.test(bsClean) &&
  bsClean.includes('fontColor(this.usePanelTheme ? this.panelFg : this.colors.onSurface)') &&
  bsClean.includes('showClose: this.usePanelTheme ? false : this.showClose') &&
  bsClean.includes('title: this.sheetTitleOption()'),
  '阅读模式关闭系统标题/关闭图标，自绘标题与关闭按钮取 panelFg');

/* ─────────── [2] 阅读页全部浮层与阅读主题同源 ─────────── */
console.log('\n[2] ReaderPage 浮层/子控件与阅读主题同源');
const readerRaw = rawOf('pages/ReaderPage.ets');
const readerClean = maskSource(readerRaw);

const moreCalls = extractCallBlocks(readerClean, 'BottomSheet')
  .filter((b) => b.text.includes('this.moreVisible'));
ok(moreCalls.length === 1 &&
  moreCalls[0].text.includes('usePanelTheme: true') &&
  moreCalls[0].text.includes('panelBg: this.vm.panelColor()') &&
  moreCalls[0].text.includes('panelFg: this.vm.textColor()') &&
  moreCalls[0].text.includes('panelDark: this.isDarkTheme()'),
  '「更多」BottomSheet 底色/字色/深浅均取阅读主题 palette');

const srStart2 = readerClean.indexOf('private sheetRootColor()');
const srBlock2 = readerClean.slice(srStart2, srStart2 + 260);
ok(srStart2 > 0 && srBlock2.includes('return Md3ColorScheme.withAlpha(this.vm.panelColor(), 1);'),
  '主半模态根底色固定为不透明阅读 panelColor（不透系统深底/正文）');

const mainBsIdx = readerRaw.indexOf('.bindSheet($$this.sheetVisible, this.sheetContent, {');
const mainBsBlock = readerClean.slice(mainBsIdx, mainBsIdx + 1400);
ok(mainBsIdx > 0 &&
  mainBsBlock.includes('showClose: false') &&
  mainBsBlock.includes('title: undefined') &&
  /systemMaterial:\s*undefined/.test(mainBsBlock) &&
  mainBsBlock.includes('backgroundColor: Md3ColorScheme.withAlpha(this.vm.panelColor(), 1)'),
  '主 bindSheet 关闭系统标题/关闭图标与 systemMaterial，固定用不透明阅读 panelColor 实底');

ok(/sheetContent\(\)\s*\{\s*Column\(\)\s*\{\s*this\.readerSheetHeader\(\)/.test(readerClean) &&
  /fontColor\(this\.tocFg\(\)\)/.test(readerClean.slice(readerClean.indexOf('readerSheetHeader() {'))) &&
  /color: this\.tocSecondary\(\)/.test(readerClean.slice(readerClean.indexOf('readerSheetHeader() {'))),
  '主半模态自绘标题与关闭图标取 tocFg()/tocSecondary()（阅读主题色）');

const sliderCalls = extractCallBlocks(readerClean, 'AppSlider');
ok(sliderCalls.length >= 2 && sliderCalls.every((b) => b.text.includes('colors: this.readerControlColors()')),
  '朗读语速/音量 AppSlider 显式传入阅读主题派生色板');
const rccStart = readerClean.indexOf('private readerControlColors()');
const rccBlock = readerClean.slice(rccStart, rccStart + 900);
ok(rccStart > 0 &&
  rccBlock.includes('ThemeTokens.current().copy()') &&
  rccBlock.includes('sc.primary = this.vm.accentColor()') &&
  rccBlock.includes('sc.onSurfaceVariant = this.vm.secondaryColor()'),
  'readerControlColors() 克隆后覆写阅读主题 accent/secondary 色，不改全局共享色板');

const loadingCalls = extractCallBlocks(readerClean, 'LoadingView');
ok(loadingCalls.length >= 1 && loadingCalls.every((b) => b.text.includes('colors: this.readerControlColors()')),
  '阅读页加载/错误 LoadingView 显式传阅读主题派生色板（浅色阅读纸不印浅灰字）');

for (const key of ['this.eyeStart', 'this.eyeEnd']) {
  const idx = readerRaw.indexOf('TextInput({ text: ' + key);
  const chain = modifierChain(readerRaw, readerClean, idx);
  ok(idx > 0 &&
    chain.includes('.fontColor(this.vm.textColor())') &&
    chain.includes('.placeholderColor(this.vm.secondaryColor())'),
    key + ' 护眼时段输入框显式设置阅读主题字色与占位色');
}

/* ─────────── [3] 常驻浮层色板响应式（无快照冻结） ─────────── */
console.log('\n[3] 色板响应式与显式传参（全工程扫描）');
const markingClean = maskSource(rawOf('pages/MarkingSheet.ets'));
ok(/@StorageLink\(APP_COLOR_SCHEME_KEY\)\s+colors:\s*Md3ColorScheme\s*=\s*defaultColors\(\)/.test(markingClean),
  'MarkingSheet（常驻阅读页 Stack）colors 使用 @StorageLink 跟随主题实时刷新');

// 带 colors 参数的 @Component 组件：所有调用点必须显式传 colors（或 BottomSheet 的 usePanelTheme: true）
for (const comp of ['BottomSheet', 'AppSlider', 'LoadingView']) {
  const missing = [];
  let total = 0;
  for (const f of allEts) {
    if (path.basename(f) === comp + '.ets') {
      continue;
    }
    const raw = fs.readFileSync(f, 'utf8');
    const masked = maskSource(raw);
    const calls = extractCallBlocks(masked, comp);
    for (const c of calls) {
      total++;
      const hasColors = /\bcolors\s*:/.test(c.text);
      const usePanel = comp === 'BottomSheet' && /usePanelTheme\s*:\s*true/.test(c.text);
      if (!hasColors && !usePanel) {
        missing.push(path.basename(f));
      }
    }
  }
  ok(total > 0 && missing.length === 0,
    `全工程 ${comp} 调用点（共 ${total} 处）全部显式传 colors 或开启 usePanelTheme` +
    (missing.length ? '，缺失：' + missing.join(', ') : ''));
}

// @Component 内的 colors 字段必须带状态装饰器（禁止无装饰器普通字段只初始化一次）
const bareFields = [];
for (const f of allEts) {
  const raw = fs.readFileSync(f, 'utf8');
  if (!raw.includes('@Component')) {
    continue;
  }
  const masked = maskSource(raw);
  const lines = masked.split('\n');
  for (let i = 0; i < lines.length; i++) {
    if (/^\s*(?:private\s+)?colors\s*:\s*Md3ColorScheme\s*=/.test(lines[i])) {
      let prev = '';
      for (let j = i - 1; j >= 0 && j >= i - 4; j--) {
        const t = lines[j].trim();
        if (t.length > 0) {
          prev = t;
          break;
        }
      }
      const selfOrPrev = lines[i] + '\n' + prev;
      if (!/@(Prop|StorageLink|Link|State)\b/.test(selfOrPrev)) {
        bareFields.push(path.basename(f) + ':' + (i + 1));
      }
    }
  }
}
ok(bareFields.length === 0,
  '所有 @Component 内 colors 字段均带状态装饰器（无冻结快照）' +
  (bareFields.length ? '，违规：' + bareFields.join(', ') : ''));

/* ─────────── [4] 表单输入框显式字色与 dark 资源映射 ─────────── */
console.log('\n[4] 表单输入框字色显式化与资源色深色映射');
for (const rel of [
  'pages/BookSourceEditPage.ets',
  'pages/BookGroupPage.ets',
  'pages/OpdsPage.ets',
  'pages/RssPage.ets',
  'pages/TagManagePage.ets',
]) {
  const raw = rawOf(rel);
  const masked = maskSource(raw);
  const tiRe = /\bTextInput\(/g;
  let m;
  let bad = 0;
  let count = 0;
  while ((m = tiRe.exec(masked)) !== null) {
    // 只检查参数对象结束位置之后紧跟的链（modifierChain 从 TextInput 起点截）
    const chain = modifierChain(raw, masked, m.index);
    count++;
    if (!chain.includes('.fontColor(')) {
      bad++;
    }
  }
  ok(count > 0 && bad === 0, `${rel} 的 ${count} 处 TextInput 均显式设置 .fontColor` + (bad ? `（${bad} 处缺失）` : ''));
}

const baseColors = JSON.parse(fs.readFileSync(
  path.join(U.ROOT, 'entry/src/main/resources/base/element/color.json'), 'utf8'));
const darkColors = JSON.parse(fs.readFileSync(
  path.join(U.ROOT, 'entry/src/main/resources/dark/element/color.json'), 'utf8'));
const darkSet = new Set(darkColors.color.map((c) => c.name));
const unmapped = baseColors.color.map((c) => c.name).filter((n) => !darkSet.has(n));
ok(unmapped.length === 0, 'base color.json 全部颜色在 dark/element/color.json 有深色映射');

report('强制深色配色守卫');
