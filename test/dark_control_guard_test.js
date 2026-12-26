/*
 * 深色下控件可见性守卫（书源页按钮/开关/分段控件统一配色）。
 *
 * 现场问题（深色 blue 主题 + 强制深色）：
 *   1. DropDownMenu 触发按钮用 surfaceContainerHigh(#2E3238)，与页面底色
 *      background(#0E0F11) 对比仅约 1.9:1，按钮边界几乎看不见；
 *   2. Toggle 只设 selectedColor(primary=#B7C9E1 浅蓝)，拇指留系统默认浅灰(#E5E5E5)，
 *      浅底浅点糊成一团，且未选中轨道也走系统默认色；
 *   3. SegmentedControl 用系统 SegmentButton 但不传任何颜色，选中块被系统刷成
 *      浅灰(#E5E5E5)，强制深色下像亮色残留。
 *
 * 统一修法：全部接入 theme/ThemeTokens.ets 的语义色 helper，使 56 处开关、
 * 16 处下拉触发按钮、5 处系统分段控件深浅主题同源。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8').replace(/\r\n/g, '\n');
const walk = (dir) => {
  const out = [];
  for (const name of fs.readdirSync(dir)) {
    const p = path.join(dir, name);
    if (fs.statSync(p).isDirectory()) {
      out.push(...walk(p));
    } else if (p.endsWith('.ets')) {
      out.push(path.relative(ETS, p).replace(/\\/g, '/'));
    }
  }
  return out;
};

console.log('\n[1] 开关语义色 helper');
const tokens = read('theme/ThemeTokens.ets');
ok(tokens.includes('export function switchSelectedColor(colors: Md3ColorScheme): number {\n  return colors.primaryContainer;'),
  'switchSelectedColor 取 primaryContainer（避免暗色 primary 偏亮配浅拇指）');
ok(tokens.includes('export function switchPointColor(colors: Md3ColorScheme): number {\n  return colors.onPrimaryContainer;'),
  'switchPointColor 取 onPrimaryContainer（与轨道高对比）');
ok(tokens.includes('unselectedColor: offTrack') && tokens.includes('pointColor: switchPointColor(colors)'),
  'switchStyleFor 同时给定未选中轨道与拇指色，半透明色先合成到不透明 surface');

console.log('\n[2] 全工程 Toggle 开关统一配色');
const files = walk(ETS);
let toggleCount = 0;
const badToggles = [];
for (const rel of files) {
  const src = read(rel);
  const re = /Toggle\(\{ type: ToggleType\.Switch/g;
  let m;
  while ((m = re.exec(src)) !== null) {
    toggleCount++;
    const chain = src.slice(m.index, m.index + 520);
    const sel = chain.match(/\.selectedColor\(switchSelectedColor\((.*?)\)\)/);
    const pt = chain.match(/\.switchPointColor\(switchPointColor\((.*?)\)\)/);
    const st = chain.match(/\.switchStyle\(switchStyleFor\((.*?)\)\)/);
    if (!sel || !pt || !st || sel[1] !== pt[1] || sel[1] !== st[1]) {
      badToggles.push(`${rel}:${src.slice(0, m.index).split('\n').length}`);
    }
    if ((chain.match(/\.selectedColor\(/g) || []).length !== 1) {
      badToggles.push(`${rel}:${src.slice(0, m.index).split('\n').length}(dup selectedColor)`);
    }
  }
  if (src.includes('Toggle({ type: ToggleType.Switch') &&
      !(src.includes('switchSelectedColor') && src.includes('switchPointColor') && src.includes('switchStyleFor'))) {
    badToggles.push(`${rel}(missing import)`);
  }
}
ok(toggleCount >= 50 && badToggles.length === 0,
  `全工程 ${toggleCount} 处 Toggle 均按同一色板设置 selectedColor/switchPointColor/switchStyle` +
  (badToggles.length ? '，违规：' + badToggles.join(', ') : ''));

console.log('\n[3] 下拉触发按钮与系统分段控件');
const dd = read('ui/DropDownMenu.ets');
ok(/private triggerBackground\(\): number \{\s*return this\.expanded \? this\.colors\.secondaryContainer : this\.colors\.surfaceContainerHighest;/.test(dd),
  'DropDownMenu 收起态底色升到 surfaceContainerHighest，与页面底色拉开层次');
ok(/private triggerBorderColor\(\): number \{\s*return this\.expanded\s*\? this\.colors\.secondary\s*: Md3ColorScheme\.withAlpha\(this\.colors\.onSurface, DROP_DOWN_TRIGGER_BORDER_OPACITY\);/.test(dd),
  'DropDownMenu 触发描边随 onSurface 自适应深浅主题');

const seg = read('ui/SegmentedControl.ets');
const segOpts = seg.slice(seg.indexOf('SegmentButtonOptions.tab({'), seg.indexOf('SegmentButtonOptions.tab({') + 520);
ok(segOpts.includes('backgroundColor: this.colors.surfaceContainerLow') &&
  segOpts.includes('selectedBackgroundColor: this.colors.secondaryContainer') &&
  segOpts.includes('fontColor: this.colors.onSurfaceVariant') &&
  segOpts.includes('selectedFontColor: this.colors.onSecondaryContainer'),
  '系统 SegmentButton 底色/选中底色/文字色全部显式接主题 token，不再落系统浅灰');

report('深色控件配色守卫');
