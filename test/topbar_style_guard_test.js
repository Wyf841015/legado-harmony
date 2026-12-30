/*
 * 顶栏按钮风格统一守卫（全应用）
 *
 * 统一规范：
 *   1. 返回按钮：44vp 圆形热区 + 透明底 + 图标 22vp、onSurface
 *   2. 顶栏操作：全图标 HIconButton，44vp 圆形热区 + 透明底 + 图标 22vp
 *   3. 顶栏不再出现文字操作 / 实底按钮（全图标收敛，description 必传中文语义）
 *   4. 主操作（add / check）图标用 primary，常规图标用 onSurface
 *   5. 一级页标题前的品牌图标（navTitle）保留 primary
 *
 * 只跑本文件：node test/topbar_style_guard_test.js
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const pagesDir = path.join(ETS, 'pages');
const files = fs.readdirSync(pagesDir).filter((n) => n.endsWith('.ets'));
const read = (n) => fs.readFileSync(path.join(pagesDir, n), 'utf8').replace(/\r\n/g, '\n');

const BUILDERS = new Set(['navTitle', 'navMenus', 'topBar', 'headerBar',
  'listTopBar', 'chatTopBar', 'titleBar', 'appBar']);
const BRAND_ICONS = new Set(['home', 'bookshelf', 'discover', 'person', 'star', 'rss']);

function builderBodies(src) {
  const out = [];
  const re = /@Builder\s*\n\s*(\w+)\s*\([^)]*\)\s*\{/g;
  let m;
  while ((m = re.exec(src)) !== null) {
    if (!BUILDERS.has(m[1])) { continue; }
    let i = m.index + m[0].length;
    let depth = 1;
    while (i < src.length && depth > 0) {
      if (src[i] === '{') { depth++; } else if (src[i] === '}') { depth--; }
      i++;
    }
    out.push({ name: m[1], body: src.slice(m.index + m[0].length, i) });
  }
  return out;
}

const badBack = [];
const badIconSize = [];
const badIconColor = [];
const badTintBg = [];
const badOldSize = [];
const badCapsule = [];
const badCircleConst = [];

for (const f of files) {
  const src = read(f);
  const cm = src.match(/const CIRCLE_BTN_SIZE: number = (\d+);/);
  if (cm && cm[1] !== '44') { badCircleConst.push(`${f} CIRCLE_BTN_SIZE=${cm[1]}`); }
  // 所有返回类图标（全应用唯一一处一处排查过，不存在内容区使用 back）
  const backRe = /HIcon\(\{\s*name:\s*'back',\s*iconSize:\s*(\d+),\s*color:\s*([^}]+?)\s*\}\)/g;
  let bm;
  while ((bm = backRe.exec(src)) !== null) {
    if (bm[1] !== '22' || !bm[2].includes('this.colors.onSurface')) {
      badBack.push(`${f}:${bm[1]}/${bm[2].trim()}`);
    }
  }
  for (const { name, body } of builderBodies(src)) {
    const iconRe = /HIcon\(\{([^}]*)\}\)/g;
    let im;
    while ((im = iconRe.exec(body)) !== null) {
      const inner = im[1];
      const nm = (inner.match(/name:\s*'([^']+)'/) || [])[1] || '';
      if (nm === 'add') {
        // 主操作（新建/添加）为 primary 实心圆 → onPrimary；仅开关内联表单的次级添加按钮为透明圆钮 → onSurface
        if (!inner.includes('this.colors.onPrimary') && !inner.includes('this.colors.onSurface')) {
          badIconColor.push(`${f}.${name} add 配色非 onPrimary/onSurface`);
        }
      } else if (inner.includes('starred')) {
        if (!inner.includes('this.colors.onSurface')) { badIconColor.push(`${f}.${name} starred 未选中态非 onSurface`); }
      } else if (name === 'navTitle' && BRAND_ICONS.has(nm)) {
        if (!inner.includes('this.colors.primary')) { badIconColor.push(`${f}.${name} 品牌图标非 primary`); }
      } else if (!inner.includes('this.colors.onSurface')) {
        badIconColor.push(`${f}.${name} ${nm} 非 onSurface`);
      }
      if (!/iconSize:\s*(22|TOP_ICON_SIZE)/.test(inner)) {
        badIconSize.push(`${f}.${name} ${nm} ${inner.replace(/\s+/g, ' ').trim().slice(0, 48)}`);
      }
    }
    if (/^\s*\.backgroundColor\(this\.colors\.surfaceContainerHigh\)\s*$/m.test(body)) {
      badTintBg.push(`${f}.${name}`);
    }
    if (/\.width\(36\)|\.height\(36\)/.test(body)) { badOldSize.push(`${f}.${name}`); }
    if (/withAlpha\(this\.colors\.primary,\s*0\.12\)/.test(body)) { badCapsule.push(`${f}.${name}`); }
  }
}

ok(badBack.length === 0, '全应用返回图标统一 22vp / onSurface：' + JSON.stringify(badBack.slice(0, 5)));
ok(badIconSize.length === 0, '顶栏图标统一 22vp：' + JSON.stringify(badIconSize.slice(0, 5)));
ok(badIconColor.length === 0, '顶栏图标配色统一（onSurface / 主操作 onPrimary / 品牌图标 primary）：' + JSON.stringify(badIconColor.slice(0, 5)));
ok(badTintBg.length === 0, '顶栏图标按钮不再带 surfaceContainerHigh 底片：' + JSON.stringify(badTintBg.slice(0, 5)));
ok(badOldSize.length === 0, '顶栏按钮不再残留 36vp 尺寸：' + JSON.stringify(badOldSize.slice(0, 5)));
ok(badCapsule.length === 0, '顶栏文字操作不再带 primary 12% 胶囊底：' + JSON.stringify(badCapsule.slice(0, 5)));
ok(badCircleConst.length === 0, '各页 CIRCLE_BTN_SIZE 统一 44：' + JSON.stringify(badCircleConst));

// 重点回归：朗读页右上「语音设置」与左上「返回书籍」同色
const aloud = read('ReadAloudPage.ets');
const aloudBar = builderBodies(aloud).find((b) => b.name === 'topBar');
ok(!!aloudBar, 'ReadAloudPage 存在 topBar');
if (aloudBar) {
  ok(/HIconButton\(\{[\s\S]{0,120}name: 'book'[\s\S]{0,120}iconColor: this\.colors\.onSurface/.test(aloudBar.body)
  && /HIconButton\(\{[\s\S]{0,120}name: 'audio'[\s\S]{0,120}iconColor: this\.colors\.onSurface/.test(aloudBar.body),
  '朗读页顶栏左右图标统一走 HIconButton、同尺寸同色（onSurface）');
}

// 重点回归：语音设置页顶栏收敛到 2 个操作（更多 + 新建），标题单行不折行
const voice = read('VoiceSettingsPage.ets');
const voiceBar = builderBodies(voice).find((b) => b.name === 'navMenus');
ok(!!voiceBar, 'VoiceSettingsPage 存在 navMenus');
if (voiceBar) {
  ok(!voiceBar.body.includes('surfaceContainerHigh')
    && !/withAlpha\(this\.colors\.primary,\s*0\.12\)/.test(voiceBar.body),
    '语音设置页顶栏无底片胶囊 / 无 surfaceContainerHigh 小方块');
  ok((voiceBar.body.match(/HIconButton\(\{/g) || []).length === 2,
    '语音设置页顶栏使用公共 HIconButton，仅保留「更多 + 新建」2 个操作（标题不折行）');
  ok(voice.includes('moreActions()') && voice.includes("'朗读引擎'")
    && voice.includes("'云 TTS 引擎'") && voice.includes("'TTS 缓存'")
    && voice.includes('DropDownMenu({'),
    '引擎/云引擎/缓存入口收敛进顶栏更多底部弹出面板');
  ok(voice.includes("import { HIconButton, TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar'"),
    '语音设置页顶栏尺寸取自公共组件层');
}

// 重点回归：主题页右上角不再用看不出用途的空心圆/半圆，改为「更多」拉起底部弹出面板
const theme = read('CustomThemePage.ets');
const themeMenus = builderBodies(theme).find((b) => b.name === 'navMenus');
ok(!!themeMenus && /name: 'more'/.test(themeMenus.body)
  && /description: '预览明暗'/.test(themeMenus.body),
  '主题页右上角使用标准「更多」图标并标注「预览明暗」语义');
ok(theme.includes("title: '预览明暗'") && theme.includes('BottomSheet({')
  && !theme.includes("'circle_fill_half'") && !theme.includes("name: this.dark ? 'circle'"),
  '主题页预览明暗改为鸿蒙 7 底部半模态，不再用 circle / circle_fill_half 裸图标');
ok(/· 点击切换/.test(theme) && /setPreviewDark\(!this\.dark\)/.test(theme),
  '主题页预览卡片直接标出当前明暗状态并可一键切换');
ok(theme.includes('backgroundColor(this.previewScheme.background)')
  && theme.includes('backgroundColor(this.previewScheme.surfaceContainerLow)')
  && theme.includes("ToastHelper.short(dark ? '已切换暗色预览'"),
  '主题页预览整张卡片随 previewScheme 明暗翻转并有切换提示');

report();
