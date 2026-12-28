/**
 * 播放/朗读浮动控制栏 · 对齐底部导航栏样式守卫。
 *
 * 规范来源：MainTabsPage 的 HdsTabs 悬浮胶囊 + 第二梯队的浮层 token：
 *   · 高度 = 导航栏 barHeight = 56（HDS_BAR_H），不再是旧的 52
 *   · 底色 = surfaceContainerHigh（主题 token）
 *   · 边框 = onSurface 10% 描边
 *   · 阴影 = radius12 / onSurface 18% / offsetY3（不再是纯黑 radius16）
 *
 * 两个浮动栏（音频 AudioFloatBar / 朗读 AloudFloatBar）必须一致，
 * 否则同一台设备上「听书」和「朗读」两种浮层会长得不一样。
 *
 * 跑法：node test/float_bar_nav_style_test.js
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ETS = path.join(__dirname, '../entry/src/main/ets');
let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log('  ✓ ' + n); }
  else { fail++; console.log('  ✗ ' + n + (x !== undefined ? ' → ' + x : '')); }
};

const audio = fs.readFileSync(path.join(ETS, 'ui/AudioFloatBar.ets'), 'utf8');
const aloud = fs.readFileSync(path.join(ETS, 'ui/AloudFloatBar.ets'), 'utf8');
const nav = fs.readFileSync(path.join(ETS, 'pages/MainTabsPage.ets'), 'utf8');

console.log('== 高度与导航栏一致 ==');
ok('导航栏 barHeight 基准是 56', /const HDS_BAR_H: number = 56;/.test(nav));
ok('音频浮动栏 CAPSULE_H = 56', /const CAPSULE_H: number = 56;/.test(audio));
ok('朗读浮动栏 CAPSULE_H = 56', /const CAPSULE_H: number = 56;/.test(aloud));
ok('音频浮动栏高度用 CAPSULE_H（非写死）', /\.height\(CAPSULE_H\)/.test(audio));
ok('朗读浮动栏高度用 CAPSULE_H（非写死）', /\.height\(CAPSULE_H\)/.test(aloud));
ok('收起态宽 = 封面40 + 两侧留白8×2 = 56（正圆）',
  /const COLLAPSED_W: number = COVER_SIZE \+ PAD \* 2;/.test(audio) &&
  /const COVER_SIZE: number = 40;/.test(audio) && /const PAD: number = 8;/.test(audio));

console.log('== 底色 token ==');
ok('音频底色用 surfaceContainerHigh', /surfaceContainerHigh/.test(audio));
ok('朗读底色用 surfaceContainerHigh', /surfaceContainerHigh/.test(aloud));
ok('音频不再用旧的 0.72 底色', !/0\.72\)/.test(audio));
ok('朗读不再用旧的 0.72 底色', !/0\.72\)/.test(aloud));
ok('两栏都保留背景模糊（自绘无系统材质，档位随材质设置）',
  /\.backgroundBlurStyle\(blurStyleFor\(GlassScene\.TTS_PLAYER_BAR, MaterialPrefs\.current\(\)\)/.test(audio) &&
  /\.backgroundBlurStyle\(blurStyleFor\(GlassScene\.TTS_PLAYER_BAR, MaterialPrefs\.current\(\)\)/.test(aloud));

console.log('== 边框与阴影同导航栏浮层 ==');
const navBorder = /\.border\(\{ width: 1, color: Md3ColorScheme\.withAlpha\(this\.colors\.onSurface, 0\.10\) \}\)/.test(nav);
const navShadow = /\.shadow\(\{ radius: 12, color: Md3ColorScheme\.withAlpha\(this\.colors\.onSurface, 0\.18\), offsetX: 0, offsetY: 3 \}\)/.test(nav);
ok('导航栏浮层有 onSurface 10% 边框（样式基准存在）', navBorder);
ok('导航栏浮层有 radius12/onSurface18%/offsetY3 阴影', navShadow);
const borderRe = /\.border\(\{ width: 1, color: this\.barEdgeColor\(\) \}\)/;
const shadowRe = /\.shadow\(\{ radius: 8, color: SemanticColors\.floatShadow\(this\.colors\), offsetX: 0, offsetY: 2 \}\)/;
ok('音频浮动栏用主题化亮边（不画 10% 灰边）', borderRe.test(audio));
ok('朗读浮动栏用主题化亮边（不画 10% 灰边）', borderRe.test(aloud));
ok('音频浮动栏只留极轻阴影', shadowRe.test(audio));
ok('朗读浮动栏只留极轻阴影', shadowRe.test(aloud));
ok('音频不再用纯黑 radius16 阴影', !/0x000000, 0\.2\), offsetX: 0, offsetY: 4/.test(audio));
ok('朗读不再用纯黑 radius16 阴影', !/0x000000, 0\.2\), offsetX: 0, offsetY: 4/.test(aloud));

console.log('== 两栏样式一致性 ==');
// 抽出两栏的容器样式块比对（高度/圆角/底色/边框/阴影应逐字一致）
const styleLines = (src) => src.split('\n').filter((l) =>
  /\.height\(CAPSULE_H\)|\.borderRadius\(CAPSULE_H \/ 2\)|\.borderRadius\(this\.capsuleRadius\(\)\)|\.backgroundColor\(this\.barBackground\(\)\)/.test(l) ||
  borderRe.test(l) || shadowRe.test(l) || /backgroundBlurStyle/.test(l)
).map((l) => l.trim().replace('.borderRadius(this.capsuleRadius())', '.borderRadius(CAPSULE_H / 2)'));
const aStyle = styleLines(audio);
const lStyle = styleLines(aloud);
ok('两栏容器样式行数一致', aStyle.length === lStyle.length, `${aStyle.length} vs ${lStyle.length}`);
ok('两栏容器样式逐行一致', aStyle.join('|') === lStyle.join('|'));
const centeredRe = /\.justifyContent\(this\.expanded \? FlexAlign\.Start : FlexAlign\.Center\)/;
ok('两栏收起态封面主轴居中、展开态左对齐',
  centeredRe.test(audio) && centeredRe.test(aloud));

console.log('\n通过 ' + pass + '/' + (pass + fail));
process.exit(fail > 0 ? 1 : 0);
