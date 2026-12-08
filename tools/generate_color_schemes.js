/**
 * 生成 entry/src/main/ets/theme/ColorScheme.ets 的 11 套预设配色。
 *
 * 设计目标（2026-12-08）：
 *   · 每套保留自己的色相身份（陶土/玫瑰/水墨/橄榄/珊瑚/柠檬/莓果/暖金/天空蓝…）
 *   · 用 HSL 色阶重建 47 个 MD3 语义字段，不再逐字搬运上游的旧调色板
 *   · WCAG 硬门槛：正文 ≥7:1、主色与前景 ≥4.5:1、辅助文字 ≥4.5:1、描边 ≥3:1
 *   · HMOS 品牌锚点（primary / secondary / background / dark primary）保持不变，
 *     否则资源色 color.json 与 theme_contrast_test.js 会失配
 *   · Transparent 的 alpha 语义不能丢，沿用原块，只刷新错误色
 *
 * 用法：node tools/generate_color_schemes.js
 */
'use strict';
const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, '..');
const FILE = path.join(ROOT, 'entry/src/main/ets/theme/ColorScheme.ets');
const src = fs.readFileSync(FILE, 'utf8');

/**
 * 固定色相种子（取自重写前的上游预设，保证生成器可重复运行、结果稳定）。
 * 不要改成从当前文件反推 —— 生成一次后再生成会漂移。
 */
const SEEDS = {
  AugustColorScheme: { primary: '#8F4C37', secondary: '#77574D', tertiary: '#6B5D2F', error: '#BA1A1A' },
  CarlottaColorScheme: { primary: '#8B4A62', secondary: '#74565F', tertiary: '#7D5635', error: '#BA1A1A' },
  ElinkColorScheme: { primary: '#000000', secondary: '#000000', tertiary: '#000000', error: '#BA1A1A' },
  GRColorScheme: { primary: '#4C662B', secondary: '#586249', tertiary: '#386663', error: '#BA1A1A' },
  HmosColorScheme: { primary: '#B25534', secondary: '#0B4CC4', tertiary: '#7A5A3A', error: '#E84026' },
  KoharuColorScheme: { primary: '#8F4A4D', secondary: '#765657', tertiary: '#755A2F', error: '#BA1A1A' },
  LemonColorScheme: { primary: '#6D5E0F', secondary: '#665E40', tertiary: '#43664E', error: '#BA1A1A' },
  MujikaColorScheme: { primary: '#8E4958', secondary: '#75565C', tertiary: '#4D5C92', error: '#BA1A1A' },
  PhoebeColorScheme: { primary: '#6B5E10', secondary: '#475D92', tertiary: '#01677D', error: '#BA1A1A' },
  SoraColorScheme: { primary: '#3B608F', secondary: '#545F71', tertiary: '#6D5677', error: '#BA1A1A' },
};

/** 品牌/语义锚点：改了会影响资源色或既有不变量，不能由色阶算法接管 */
const ANCHORS = {
  HmosColorScheme: {
    lightPrimary: '#B25534', lightSecondary: '#0B4CC4', lightBackground: '#F1F3F5',
    darkPrimary: '#E8A184', darkBackground: '#000000', darkSurface: '#1A1A1A',
  },
  // 「水墨黑白」：主色必须是纯黑/纯白，否则与 Transparent 的撞色去重不变量被破坏
  ElinkColorScheme: {
    lightPrimary: '#000000', lightBackground: '#FFFFFF',
    darkPrimary: '#FFFFFF', darkBackground: '#000000',
  },
};

/* ── 色彩工具 ── */
function hexToRgb(hex) {
  const v = hex.replace('#', '');
  return [parseInt(v.slice(0, 2), 16), parseInt(v.slice(2, 4), 16), parseInt(v.slice(4, 6), 16)];
}
function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)); }
function rgbToHex(rgb) {
  return '#' + rgb.map((v) => clamp(Math.round(v), 0, 255).toString(16).padStart(2, '0')).join('').toUpperCase();
}
function hexToHsl(hex) {
  let [r, g, b] = hexToRgb(hex).map((v) => v / 255);
  const max = Math.max(r, g, b), min = Math.min(r, g, b);
  const d = max - min;
  let h = 0, s = 0;
  const l = (max + min) / 2;
  if (d !== 0) {
    s = d / (1 - Math.abs(2 * l - 1));
    switch (max) {
      case r: h = ((g - b) / d) % 6; break;
      case g: h = (b - r) / d + 2; break;
      default: h = (r - g) / d + 4;
    }
    h = (h * 60 + 360) % 360;
  }
  return { h, s, l };
}
function hslToHex(h, s, l) {
  h = ((h % 360) + 360) % 360;
  s = clamp(s, 0, 1);
  l = clamp(l, 0, 1);
  const c = (1 - Math.abs(2 * l - 1)) * s;
  const x = c * (1 - Math.abs(((h / 60) % 2) - 1));
  const m = l - c / 2;
  let rgb;
  if (h < 60) rgb = [c, x, 0];
  else if (h < 120) rgb = [x, c, 0];
  else if (h < 180) rgb = [0, c, x];
  else if (h < 240) rgb = [0, x, c];
  else if (h < 300) rgb = [x, 0, c];
  else rgb = [c, 0, x];
  return rgbToHex(rgb.map((v) => (v + m) * 255));
}
function relLum(hex) {
  const [r, g, b] = hexToRgb(hex).map((v) => {
    const s = v / 255;
    return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}
function contrast(a, b) {
  const la = relLum(a), lb = relLum(b);
  return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
}
const r1 = (n) => Math.round(n * 10) / 10;

/* ── 从原文件抽取每套的色相种子 ── */
const CLASS_NAMES = [
  'AugustColorScheme', 'CarlottaColorScheme', 'ElinkColorScheme', 'GRColorScheme',
  'HmosColorScheme', 'KoharuColorScheme', 'LemonColorScheme', 'MujikaColorScheme',
  'PhoebeColorScheme', 'SoraColorScheme',
];
function lightBlockOf(className, text = src) {
  const start = text.indexOf(`export class ${className}`);
  const light = text.indexOf('static readonly light', start);
  const dark = text.indexOf('static readonly dark', light);
  return text.slice(light, dark);
}
function seedOf(block, field) {
  const m = block.match(new RegExp(`${field}:\\s*0x([0-9A-Fa-f]{8})`));
  return '#' + m[1].slice(2).toUpperCase();
}

/** 中性色相：默认取主色色相；HMOS 是「雪域灰」，固定冷灰 */
function neutralHueOf(name, primarySeed) {
  if (name === 'HmosColorScheme') return 210;
  const c = hexToHsl(primarySeed);
  return c.s > 0.12 ? c.h : 215;
}

/** 亮色主题下作为文字/图标用时，把色相压到与白底 ≥4.5:1 的 tone */
function ensureOnWhite(seed, hslColor) {
  let color = hslToHex(hslColor.h, clamp(hslColor.s, 0, 0.92), hslColor.l);
  for (let l = 40; l >= 20 && contrast(color, '#FFFFFF') < 4.5; l -= 2) {
    color = hslToHex(hslColor.h, clamp(hslColor.s, 0, 0.92), l / 100);
  }
  return color;
}

/** 主色上的前景：白字优先，不够就用深色字 */
function pickOn(color, darkColor) {
  if (contrast('#FFFFFF', color) >= 4.5) return '#FFFFFF';
  if (contrast(darkColor, color) >= 4.5) return darkColor;
  if (contrast('#000000', color) >= 4.5) return '#000000';
  if (contrast('#FFFFFF', color) >= 4.5) return '#FFFFFF';
  return color;
}

/** 在给定底色上找满足门槛的文字色（逐级压暗/提亮） */
function pickText(base, colorFn, target, dark) {
  for (let i = 0; i <= 20; i++) {
    const l = dark ? 96 - i * 2 : 40 - i * 2;
    const color = colorFn(clamp(l, 4, 96) / 100);
    if (contrast(color, base) >= target) return color;
  }
  return colorFn(dark ? 0.96 : 0.04);
}

/**
 * 生成一套完整的 47 字段方案。
 * @param {object} seeds { primary, secondary, tertiary, error }
 * @param {boolean} dark
 * @param {object} opts { neutralHue, anchor, backgroundLight }
 */
function buildScheme(seeds, dark, opts) {
  const p = hexToHsl(seeds.primary);
  const s = hexToHsl(seeds.secondary);
  const t = hexToHsl(seeds.tertiary);
  const e = hexToHsl(seeds.error);
  const nh = opts.neutralHue;
  const ns = dark ? 0.10 : 0.08;
  const N = (l) => hslToHex(nh, ns, l / 100);
  const C = (c, l, satScale = 1) => hslToHex(c.h, clamp(c.s * satScale, 0, 0.92), l / 100);

  const anchorPrimary = dark ? opts.anchor?.darkPrimary : opts.anchor?.lightPrimary;
  // 锚点色不压暗（HMOS 品牌）；其他预设的黄/绿系 tone40 在白底上不够 4.5，必须降到达标 tone
  const primary = anchorPrimary || (dark ? C(p, 80) : ensureOnWhite(seeds.primary, { ...p, l: 40 }));
  const secondaryLight = opts.anchor?.lightSecondary || ensureOnWhite(seeds.secondary, { ...s, l: 38 });
  const tertiaryLight = ensureOnWhite(seeds.tertiary, { ...t, l: 40 });

  // Fixed 系列跨亮暗一致（MD3 语义），统一在这里算一次
  const fixed = {
    primaryFixed: C(p, 90, 0.72),
    onPrimaryFixed: C(p, 12),
    primaryFixedDim: C(p, 80, 0.82),
    onPrimaryFixedVariant: C(p, 32),
    secondaryFixed: C(s, 90, 0.65),
    onSecondaryFixed: C(s, 13),
    secondaryFixedDim: C(s, 80, 0.72),
    onSecondaryFixedVariant: C(s, 32),
    tertiaryFixed: C(t, 90, 0.65),
    onTertiaryFixed: C(t, 13),
    tertiaryFixedDim: C(t, 80, 0.72),
    onTertiaryFixedVariant: C(t, 32),
  };

  if (!dark) {
    const surface = '#FFFFFF';
    const background = opts.anchor?.lightBackground || N(96);
    const surfaceVariant = N(93);
    const onSurfaceVariant = pickText(surfaceVariant, (l) => N(l * 100), 4.5, false);
    const outline = pickText(surface, (l) => N(l * 100), 3.0, false);
    const error = seeds.error;
    return {
    primary,
    onPrimary: pickOn(primary, C(p, 12)),
    primaryContainer: C(p, 90, 0.72),
    onPrimaryContainer: C(p, 12),
    secondary: secondaryLight,
    onSecondary: pickOn(secondaryLight, C(s, 12)),
    secondaryContainer: C(s, 91, 0.65),
    onSecondaryContainer: C(s, 15),
    tertiary: tertiaryLight,
    onTertiary: pickOn(tertiaryLight, C(t, 12)),
    tertiaryContainer: C(t, 91, 0.65),
    onTertiaryContainer: C(t, 15),
    error,
    onError: pickOn(error, C(e, 12)),
      errorContainer: C(e, 92, 0.68),
      onErrorContainer: C(e, 14),
      background,
      onBackground: N(12),
      surface,
      onSurface: N(12),
      surfaceVariant,
      onSurfaceVariant,
      outline,
      outlineVariant: N(82),
      scrim: '#000000',
      inverseSurface: N(18),
      inverseOnSurface: N(96),
      inversePrimary: C(p, 80),
      ...fixed,
      surfaceDim: N(87),
      surfaceBright: N(100),
      surfaceContainerLowest: N(100),
      surfaceContainerLow: N(98),
      surfaceContainer: N(96),
      surfaceContainerHigh: N(94),
      surfaceContainerHighest: N(92),
    };
  }

  const background = opts.anchor?.darkBackground || N(6);
  const surface = opts.anchor?.darkSurface || N(11);
  const surfaceVariant = N(22);
  const onSurfaceVariant = pickText(surfaceVariant, (l) => N(l * 100), 4.5, true);
  const outline = pickText(surface, (l) => N(l * 100), 3.0, true);
  return {
    primary,
    onPrimary: C(p, 18),
    primaryContainer: C(p, 30),
    onPrimaryContainer: C(p, 92),
    secondary: C(s, 80),
    onSecondary: C(s, 18),
    secondaryContainer: C(s, 30),
    onSecondaryContainer: C(s, 90),
    tertiary: C(t, 80),
    onTertiary: C(t, 18),
    tertiaryContainer: C(t, 30),
    onTertiaryContainer: C(t, 90),
    error: C(e, 80),
    onError: C(e, 18),
    errorContainer: C(e, 30),
    onErrorContainer: C(e, 90),
    background,
    onBackground: N(90),
    surface,
    onSurface: N(90),
    surfaceVariant,
    onSurfaceVariant,
    outline,
    outlineVariant: N(30),
    scrim: '#000000',
    inverseSurface: N(90),
    inverseOnSurface: N(18),
    inversePrimary: C(p, 40),
    ...fixed,
    surfaceDim: N(6),
    surfaceBright: N(24),
    surfaceContainerLowest: N(6),
    surfaceContainerLow: N(10),
    surfaceContainer: N(14),
    surfaceContainerHigh: N(20),
    surfaceContainerHighest: N(26),
  };
}

/* ── 输出 47 字段（与原文件字段顺序一致）── */
const FIELD_COMMENTS = {
  primary: '主色（品牌/强调）', onPrimary: '主色前景',
  primaryContainer: '主色容器', onPrimaryContainer: '主色容器前景',
  secondary: '次色（信息/链接）', onSecondary: '次色前景',
  secondaryContainer: '次色容器', onSecondaryContainer: '次色容器前景',
  tertiary: '第三色（补充强调）', onTertiary: '第三色前景',
  tertiaryContainer: '第三色容器', onTertiaryContainer: '第三色容器前景',
  error: '错误/危险色', onError: '错误色前景',
  errorContainer: '错误容器', onErrorContainer: '错误容器前景',
  background: '页面背景', onBackground: '页面背景前景',
  surface: '卡片/面板底色', onSurface: '表面前景',
  surfaceVariant: '表面变体', onSurfaceVariant: '表面变体前景',
  outline: '描边', outlineVariant: '弱描边',
  scrim: '模态遮罩', inverseSurface: '反色表面',
  inverseOnSurface: '反色表面前景', inversePrimary: '反色主色',
  primaryFixed: '主色固定', onPrimaryFixed: '主色固定前景',
  primaryFixedDim: '主色固定暗', onPrimaryFixedVariant: '主色固定变体前景',
  secondaryFixed: '次色固定', onSecondaryFixed: '次色固定前景',
  secondaryFixedDim: '次色固定暗', onSecondaryFixedVariant: '次色固定变体前景',
  tertiaryFixed: '第三色固定', onTertiaryFixed: '第三色固定前景',
  tertiaryFixedDim: '第三色固定暗', onTertiaryFixedVariant: '第三色固定变体前景',
  surfaceDim: '最暗表面', surfaceBright: '最亮表面',
  surfaceContainerLowest: '容器最低', surfaceContainerLow: '容器低',
  surfaceContainer: '容器', surfaceContainerHigh: '容器高',
  surfaceContainerHighest: '容器最高',
};
const FIELDS = Object.keys(FIELD_COMMENTS);
function emitScheme(scheme, indent = '    ') {
  return FIELDS.map((k) => `${indent}${k}: 0xFF${scheme[k].replace('#', '')},  // ${FIELD_COMMENTS[k]}`).join('\n');
}

/* ── 校验 ── */
const problems = [];
function check(name, mode, scheme) {
  const bg = mode === 'light' ? scheme.surface : scheme.background;
  const rules = [
    ['正文', scheme.onSurface, bg, 7],
    ['二级正文', scheme.onSurfaceVariant, scheme.surfaceVariant, 4.5],
    ['主色 on 底', scheme.primary, bg, 4.5],
    ['主色前景', scheme.onPrimary, scheme.primary, 4.5],
    ['次色前景', scheme.onSecondary, scheme.secondary, 4.5],
    ['第三色前景', scheme.onTertiary, scheme.tertiary, 4.5],
    ['错误色前景', scheme.onError, scheme.error, 4.5],
    ['描边', scheme.outline, bg, 3],
  ];
  for (const [label, fg, back, min] of rules) {
    const c = contrast(fg, back);
    if (c < min) problems.push(`${name}/${mode} ${label} ${r1(c)}:1 < ${min}`);
  }
}

/* ── 替换 ColorScheme.ets 中每套的亮/暗块 ── */
let out = src;
for (const name of CLASS_NAMES) {
  const seeds = SEEDS[name];
  const opts = {
    neutralHue: neutralHueOf(name, seeds.primary),
    anchor: ANCHORS[name],
  };
  const l = buildScheme(seeds, false, opts);
  const d = buildScheme(seeds, true, opts);
  check(name, 'light', l);
  check(name, 'dark', d);

  const start = out.indexOf(`export class ${name}`);
  const next = out.indexOf('export class ', start + 10);
  const end = next < 0 ? out.length : next;
  let seg = out.slice(start, end);
  seg = seg.replace(
    /static readonly light: Md3ColorScheme = new Md3ColorScheme\(\{[\s\S]*?\n  \}\);/,
    `static readonly light: Md3ColorScheme = new Md3ColorScheme({\n${emitScheme(l)}\n  });`);
  seg = seg.replace(
    /static readonly dark: Md3ColorScheme = new Md3ColorScheme\(\{[\s\S]*?\n  \}\);/,
    `static readonly dark: Md3ColorScheme = new Md3ColorScheme({\n${emitScheme(d)}\n  });`);
  out = out.slice(0, start) + seg + out.slice(end);
}

/* Transparent：只把错误色更新到现代红，alpha 语义原样保留 */
out = out.replace(/(export class TransparentColorScheme[\s\S]*?)error: 0xFFCF6679/, '$1error: 0xFFFFB4AB');
out = out.replace(/(export class TransparentColorScheme[\s\S]*?)error: 0xFFBA1A1A/, '$1error: 0xFFC62828');

/* 更新文件头说明 */
out = out.replace(
  ' * 实现的 10 套预设（legado-MD3 内置配色，颜色值原样搬运，含 Transparent 的 alpha 通道）：',
  ' * 11 套预设（2026-12-08 重写为现代色阶；色相身份沿用各预设，具体色值不再逐字搬运上游）：');
out = out.replace(
  ' * 上游另有 WH、Yuuka 两套，本工程按任务范围未纳入；遇到未知名一律回退到默认 GR。',
  ' * 上游另有 WH、Yuuka 两套，本工程按任务范围未纳入；遇到未知名一律回退到默认 HMOS。\n' +
  ' * 生成方式见 tools/generate_color_schemes.js；对比度门槛见 test/theme_contrast_test.js。');

if (problems.length > 0) {
  console.error('对比度未达标：');
  problems.forEach((p) => console.error('  ✗ ' + p));
  process.exit(1);
}
fs.writeFileSync(FILE, out, 'utf8');
console.log(`已生成 ${CLASS_NAMES.length} 套预设 × 2 模式 × ${FIELDS.length} 字段，全部通过对比度门槛。`);
for (const name of CLASS_NAMES) {
  const light = lightBlockOf(name, out);
  console.log(`  ${name.padEnd(24)} primary=${seedOf(light, 'primary')}`);
}
