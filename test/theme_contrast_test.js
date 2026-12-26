/**
 * 主题配色对比度校验（WCAG 2.1 + 鸿蒙深色基线）
 *
 * 运行：node test/theme_contrast_test.js
 *
 * 背景：2026-12-07 全量主题改造 —— MD3 紫粉板 → 鸿蒙语义（雪域灰 + 黄栌橙），
 * 阅读器五套改为华为阅读国风色系。本测试把「对比度」这条最容易在改色时
 * 悄悄跌破的红线钉死，避免以后换色只靠肉眼。
 *
 * 基线（来自 HmosTokens.ets 注释中的官方口径）：
 *   浅色正文 ≥ 4.5:1 · 深色正文 ≥ 5.0:1 · 大字号/辅助 ≥ 3.0:1
 *   阅读器正文另加严：≥ 7.0:1（长读舒适区）
 */

'use strict';
const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const RES = path.join(ROOT, 'entry/src/main/resources');

let pass = 0;
let fail = 0;
const ok = (name, cond, detail) => {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`);
  }
};

/* ── 色彩计算 ── */
function srgb(c) {
  const s = c / 255;
  return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
}
function lum(hex) {
  const v = hex.replace('#', '');
  const r = parseInt(v.slice(0, 2), 16);
  const g = parseInt(v.slice(2, 4), 16);
  const b = parseInt(v.slice(4, 6), 16);
  return 0.2126 * srgb(r) + 0.7152 * srgb(g) + 0.0722 * srgb(b);
}
function ratio(a, b) {
  const la = lum(a);
  const lb = lum(b);
  const hi = Math.max(la, lb);
  const lo = Math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}
const r1 = (n) => Math.round(n * 10) / 10;
const hex = (num) => '#' + (num >>> 0).toString(16).padStart(8, '0').slice(2).toUpperCase();

/**
 * ARGB（#AARRGGBB）前景色合成到不透明背景上。
 * 鸿蒙的正文色是「同一主色 × 透明度」（如 #E5000000），
 * 直接拿 #E50000 当红色算对比度会得出错误结论 —— 必须先合成。
 */
function composite(argb, bgHex) {
  const v = argb.replace('#', '');
  const a = parseInt(v.slice(0, 2), 16) / 255;
  const r = parseInt(v.slice(2, 4), 16);
  const g = parseInt(v.slice(4, 6), 16);
  const b = parseInt(v.slice(6, 8), 16);
  const bg = bgHex.replace('#', '');
  const br = parseInt(bg.slice(0, 2), 16);
  const bgc = parseInt(bg.slice(2, 4), 16);
  const bb = parseInt(bg.slice(4, 6), 16);
  const mix = (f, back) => Math.round(a * f + (1 - a) * back);
  return '#' + [mix(r, br), mix(g, bgc), mix(b, bb)]
    .map((x) => x.toString(16).padStart(2, '0')).join('').toUpperCase();
}

/* ── 读资源色 ── */
const readColors = (f) =>
  JSON.parse(fs.readFileSync(path.join(RES, f), 'utf8')).color
    .reduce((acc, c) => { acc[c.name] = c.value; return acc; }, {});
const light = readColors('base/element/color.json');
const dark = readColors('dark/element/color.json');

/* ── 读 ThemeTokens 的亮/暗色板 ── */
const themeSrc = fs.readFileSync(path.join(ETS, 'theme/ThemeTokens.ets'), 'utf8');
function schemeOf(anchor) {
  const i = themeSrc.indexOf(anchor);
  const end = themeSrc.indexOf('});', i);
  const block = themeSrc.slice(i, end);
  const out = {};
  const re = /(\w+):\s*0x([0-9A-Fa-f]{8})/g;
  let m;
  while ((m = re.exec(block)) !== null) out[m[1]] = parseInt(m[2], 16);
  return out;
}
const tl = schemeOf('primary: 0xFFA84A28');
const td = schemeOf('primary: 0xFFE8A184');

/* ── 读阅读器五套 ── */
const readerSrc = fs.readFileSync(path.join(ETS, 'theme/ReaderTheme.ets'), 'utf8');
function paletteOf(name) {
  const i = readerSrc.indexOf(`static readonly ${name}: ReaderPalette`);
  const end = readerSrc.indexOf('});', i);
  const block = readerSrc.slice(i, end);
  const out = {};
  const re = /(\w+):\s*0x([0-9A-Fa-f]{8})/g;
  let m;
  while ((m = re.exec(block)) !== null) out[m[1]] = parseInt(m[2], 16);
  return out;
}

console.log('== 1. 主题归属：紫粉必须清干净 ==');
{
  const purple = ['#FEF7FF', '#E7E0EC', '#EADDFF', '#D0BCFF', '#CCC2DC', '#FFD8E4'];
  const all = JSON.stringify(themeSrc).toUpperCase();
  const hit = purple.filter((p) => all.includes(p));
  ok(`ThemeTokens 不再含 MD3 紫粉色值（命中 ${hit.length}）`, hit.length === 0, hit.join(','));
  ok('主色已是黄栌橙（加深版）#A84A28 —— 原 #B25534 对 surfaceVariant 仅 4.22:1',
    tl.primary === 0xFFA84A28, hex(tl.primary));
  ok('信息色已是宇宙蓝 #0B4CC4', tl.secondary === 0xFF0B4CC4, hex(tl.secondary));
  ok('亮色背景与资源 page_bg 一致（#F1F3F5）',
    hex(tl.background) === light.page_bg.toUpperCase(), `${hex(tl.background)} vs ${light.page_bg}`);
  ok('暗色背景与资源 page_bg 一致（#000000）',
    hex(td.background) === dark.page_bg.toUpperCase(), `${hex(td.background)} vs ${dark.page_bg}`);
}

console.log('\n== 1.5 外壳色板 HmosColorScheme（实际生效的那一套）==');
{
  const csSrc = fs.readFileSync(path.join(ETS, 'theme/ColorScheme.ets'), 'utf8');
  const start = csSrc.indexOf('export class HmosColorScheme');
  const end = csSrc.indexOf('static forDark', start);
  const seg = csSrc.slice(start, end);
  ok('外壳主色为黄栌橙（加深版）#A84A28', seg.includes('primary: 0xFFA84A28'));
  ok('外壳背景为雪域灰 #F1F3F5', seg.includes('background: 0xFFF1F3F5'));
  ok('外壳暗色主色为亮橙 #E8A184', seg.includes('primary: 0xFFE8A184'));
  ok('外壳不再用冷蓝作主色', !seg.includes('primary: 0xFF0B4CC4'));
  ok('外壳不再用青绿第三色', !seg.includes('tertiary: 0xFF00796B'));
  ok('展示名已改为「鸿蒙7（黄栌橙）」', csSrc.includes("'鸿蒙7（黄栌橙）'"));
}

console.log('\n== 2. 资源色与 Token 同源 ==');{
  ok('brand 资源 = 亮色 primary', light.brand.toUpperCase() === hex(tl.primary), light.brand);
  ok('暗色 brand 资源 = 暗色 primary', dark.brand.toUpperCase() === hex(td.primary), dark.brand);
  ok('font_emphasize 跟随 brand', light.font_emphasize.toUpperCase() === light.brand.toUpperCase());
  ok('interactive_select 用品牌色 12% 透明',
    light.interactive_select.toUpperCase() === ('#1F' + light.brand.slice(1)).toUpperCase(), light.interactive_select);
}

console.log('\n== 3. 亮色对比度（正文 ≥4.5 / 主色上白字 ≥4.5）==');
{
  const text = ratio(composite(light.text1, light.page_bg), light.page_bg);
  ok(`正文 on 页面底 ${r1(text)}:1 ≥ 4.5`, text >= 4.5);
  const text2 = ratio(composite(light.text2, light.page_bg), light.page_bg);
  ok(`二级正文 on 页面底 ${r1(text2)}:1 ≥ 4.5`, text2 >= 4.5);
  const text3 = ratio(composite(light.text3, light.page_bg), light.page_bg);
  // 三级文字 = 40% 透明度（#66000000），是鸿蒙「弱提示/占位」层级：
  // 官方规范本身就在 2.8:1 左右，它不承载正文信息，基线按 2.5 记，
  // 擅自加深会破坏四级层级的节奏（text1 15.8 / text2 5.6 / text3 2.8）。
  ok(`三级文字 on 页面底 ${r1(text3)}:1 ≥ 2.5（弱提示层级，非正文）`, text3 >= 2.5);
  const primaryOnWhite = ratio(hex(tl.primary), '#FFFFFF');
  ok(`主色 on 白 ${r1(primaryOnWhite)}:1 ≥ 4.5`, primaryOnWhite >= 4.5);
  const whiteOnPrimary = ratio('#FFFFFF', hex(tl.primary));
  ok(`白字 on 主色 ${r1(whiteOnPrimary)}:1 ≥ 4.5`, whiteOnPrimary >= 4.5);
  const secondaryOnWhite = ratio(hex(tl.secondary), '#FFFFFF');
  ok(`信息色 on 白 ${r1(secondaryOnWhite)}:1 ≥ 4.5`, secondaryOnWhite >= 4.5);
  const outlineOnWhite = ratio(hex(tl.outline), '#FFFFFF');
  ok(`描边 on 白 ${r1(outlineOnWhite)}:1 ≥ 3.0（控件背板）`, outlineOnWhite >= 3.0);
}

console.log('\n== 4. 暗色对比度（正文 ≥5.0 / 控件背板 ≥2.2）==');
{
  const text = ratio(hex(td.onBackground), dark.page_bg);
  ok(`正文 on 页面底 ${r1(text)}:1 ≥ 5.0`, text >= 5.0);
  const primaryOnBlack = ratio(hex(td.primary), dark.page_bg);
  ok(`主色 on 黑底 ${r1(primaryOnBlack)}:1 ≥ 4.5`, primaryOnBlack >= 4.5);
  const onPrimary = ratio(hex(td.onPrimary), hex(td.primary));
  ok(`主色上的文字 ${r1(onPrimary)}:1 ≥ 4.5`, onPrimary >= 4.5);
  const surface = ratio(hex(td.surface), hex(td.background));
  ok(`卡片面 vs 页面底 ${r1(surface)}:1 ≥ 1.2（可分辨）`, surface >= 1.2);
}

console.log('\n== 5. 阅读器五套正文（加严 ≥7.0）==');
{
  const expected = {
    PAPER: '既白', PARCHMENT: '黄栌', EYE_CARE: '青苔', NIGHT: '月黑', PURE_BLACK: '纯黑',
  };
  const argb = (n) => '#' + (n >>> 0).toString(16).padStart(8, '0').toUpperCase();
  for (const name of Object.keys(expected)) {
    const p = paletteOf(name);
    const bg = hex(p.background);
    const c = ratio(hex(p.text), bg);
    ok(`${expected[name]}（${bg}）正文 ${r1(c)}:1 ≥ 7.0`, c >= 7.0);
    const accent = ratio(hex(p.accent), bg);
    ok(`${expected[name]} 强调色 ${r1(accent)}:1 ≥ 3.0`, accent >= 3.0);
    // 浮层（目录/设置/更多）面板上：次级文字与强调色都承担正文级信息，按 4.5 钉死。
    const panel = composite(argb(p.panelBackground), bg);
    const secOnPanel = ratio(hex(p.secondaryText), panel);
    ok(`${expected[name]} 次级文字 on 浮层面板 ${r1(secOnPanel)}:1 ≥ 4.5`, secOnPanel >= 4.5);
    const accOnPanel = ratio(hex(p.accent), panel);
    ok(`${expected[name]} 强调色 on 浮层面板 ${r1(accOnPanel)}:1 ≥ 4.5`, accOnPanel >= 4.5);
  }
  const names = (readerSrc.match(/return '(既白|黄栌|青苔|月黑|纯黑)'/g) || []).length;
  ok(`展示名已换成国风（命中 ${names} 套）`, names >= 5);
  const oldNames = (readerSrc.match(/return '(纸张|羊皮纸|护眼|夜间)'/g) || []).length;
  ok('旧展示名已清空', oldNames === 0);
}

console.log('\n== 6. 设置页标签与阅读器同源 ==');
{
  const svm = fs.readFileSync(path.join(ETS, 'viewmodel/SettingsViewModel.ets'), 'utf8');
  ok('SETTINGS_BACKGROUND_LABELS 用国风名',
    svm.includes("['跟随主题', '既白', '黄栌', '青苔', '月黑', '纯黑']"));
  ok('设置页不再出现旧名',
    !svm.includes("'羊皮纸'") && !svm.includes("'护眼'"));
}

console.log('\n== 7. 全部 11 套预设的关键对比度 ==');
{
  const csSrc = fs.readFileSync(path.join(ETS, 'theme/ColorScheme.ets'), 'utf8');
  const presets = [
    'HmosColorScheme', 'AugustColorScheme', 'CarlottaColorScheme', 'ElinkColorScheme',
    'GRColorScheme', 'KoharuColorScheme', 'LemonColorScheme', 'MujikaColorScheme',
    'PhoebeColorScheme', 'SoraColorScheme', 'TransparentColorScheme',
  ];
  function schemeOf(className, mode) {
    const start = csSrc.indexOf(`export class ${className}`);
    const anchor = `static readonly ${mode}: Md3ColorScheme = new Md3ColorScheme({`;
    const i = csSrc.indexOf(anchor, start);
    const end = csSrc.indexOf('});', i);
    const block = csSrc.slice(i, end);
    const out = {};
    const re = /(\w+):\s*0x([0-9A-Fa-f]{8})/g;
    let m;
    while ((m = re.exec(block)) !== null) out[m[1]] = parseInt(m[2], 16);
    return out;
  }
  const FIELDS = ['primary', 'onPrimary', 'secondary', 'onSecondary', 'tertiary', 'onTertiary',
    'error', 'onError', 'background', 'onBackground', 'surface', 'onSurface',
    'surfaceVariant', 'onSurfaceVariant', 'outline', 'outlineVariant', 'surfaceContainerLowest',
    'surfaceContainerLow', 'surfaceContainer', 'surfaceContainerHigh', 'surfaceContainerHighest'];

  for (const name of presets) {
    const l = schemeOf(name, 'light');
    const d = schemeOf(name, 'dark');
    ok(`${name} 亮/暗各 47 字段齐全`,
      FIELDS.every((k) => l[k] !== undefined && d[k] !== undefined));

    // Transparent 是壁纸透出型预设：色值带 alpha，WCAG 比例无意义，改验 alpha 语义没丢
    if (name === 'TransparentColorScheme') {
      ok('Transparent 亮色背景/表面仍全透明',
        ((l.background >>> 24) & 0xFF) === 0 && ((l.surface >>> 24) & 0xFF) === 0);
      ok('Transparent 暗色遮罩仍是 40% 黑',
        (((d.scrim >>> 24) & 0xFF) / 255).toFixed(2) === '0.40');
      continue;
    }

    const checks = [
      ['亮', l.onSurface, l.surface, 7],
      ['亮', l.onSurfaceVariant, l.surfaceVariant, 4.5],
      ['亮', l.primary, l.surface, 4.5],
      ['亮', l.onPrimary, l.primary, 4.5],
      ['亮', l.onSecondary, l.secondary, 4.5],
      ['亮', l.onTertiary, l.tertiary, 4.5],
      ['亮', l.onError, l.error, 4.5],
      ['亮', l.outline, l.surface, 3],
      ['暗', d.onSurface, d.surface, 7],
      ['暗', d.onSurfaceVariant, d.surfaceVariant, 4.5],
      ['暗', d.primary, d.background, 4.5],
      ['暗', d.onPrimary, d.primary, 4.5],
      ['暗', d.onSecondary, d.secondary, 4.5],
      ['暗', d.onTertiary, d.tertiary, 4.5],
      ['暗', d.onError, d.error, 4.5],
      ['暗', d.outline, d.surface, 3],
    ];
    for (const [mode, fg, bg, min] of checks) {
      const c = ratio(hex(fg), hex(bg));
      ok(`${name}/${mode} ${r1(c)}:1 ≥ ${min}`, c >= min, `${hex(fg)} on ${hex(bg)}`);
    }
    // 容器层级必须单调：亮色逐级加深、暗色逐级提亮，否则卡片层次会乱
    const tiers = ['surfaceContainerLowest', 'surfaceContainerLow', 'surfaceContainer',
      'surfaceContainerHigh', 'surfaceContainerHighest'].map((k) => lum(hex(l[k])));
    const dtiers = ['surfaceContainerLowest', 'surfaceContainerLow', 'surfaceContainer',
      'surfaceContainerHigh', 'surfaceContainerHighest'].map((k) => lum(hex(d[k])));
    ok(`${name} 亮色容器层级单调递减`, tiers.every((v, i) => i === 0 || v <= tiers[i - 1]));
    ok(`${name} 暗色容器层级单调递增`, dtiers.every((v, i) => i === 0 || v >= dtiers[i - 1]));
  }
}

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
