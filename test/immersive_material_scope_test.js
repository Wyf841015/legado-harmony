/**
 * 沉浸光感（液态玻璃）生效范围回归测试
 *
 * 运行：node test/immersive_material_scope_test.js
 *
 * 背景（2026-12-06 复核）：用户报「液态玻璃效果不生效」。查下来不是 API 用错，
 * 而是**位置不在系统允许的范围内**：
 *   · 官方 FAQ：普通组件（Row/Column 等）的 systemMaterial 只在
 *     「Navigation / NavDestination 标题栏」或「barPosition = BarPosition.End 的
 *     Tabs 底部页签栏」里生效，写在页面内容区不生效，
 *     系统日志会打 `Material inactive: out of scope. Use component in navigation
 *     title bar or Tabbar.`；
 *   · 弹窗类接口（Toast / Popup / 菜单 / 半模态转场）和 Slider/Toggle/Select
 *     才是全页面生效；
 *   · 材质层画在 backgroundColor / backgroundBlurStyle **下面**，同节点设不透明底色
 *     会把材质整个盖住；
 *   · systemMaterial 必须排在其它样式属性**之后**；
 *   · 应用级开关是 module.json5 的 metadata（不是组件属性），
 *     值为 disable 时任何组件都不会有材质。
 *
 * 本测试锁住「已确认正确的接线」，防止后来者把它改回不生效的写法：
 *   1. module.json5 必须有 ohos.arkui.UIMaterial.state = enable；
 *   2. 所有 Navigation 标题栏（.title(this.navTitle …)）都必须带 systemMaterial；
 *   3. BottomNav 这种自绘悬浮条**不得**再挂 systemMaterial（位置不合法），
 *      改用 backgroundBlurStyle；
 *   4. Toast 必须通过 ShowToastOptions.systemMaterial 挂材质；
 *   5. systemMaterial 后面不得紧跟 backgroundColor / shadow / border / borderRadius
 *      （顺序违规会让优先级与预期不符）；
 *   6. 扩展字段：ImmersiveMaterialConfig 必须提供 diagnose()，设置页必须用它。
 */
'use strict';

const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');

let pass = 0;
let fail = 0;
function ok(cond, name, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  ✗ ' + name + (extra !== undefined ? '  [' + extra + ']' : ''));
  }
}

function read(rel) {
  return fs.readFileSync(path.join(ROOT, rel), 'utf8');
}

function walk(dir, out) {
  for (const name of fs.readdirSync(dir)) {
    const full = path.join(dir, name);
    const st = fs.statSync(full);
    if (st.isDirectory()) {
      walk(full, out);
    } else if (name.endsWith('.ets')) {
      out.push(full);
    }
  }
  return out;
}

/* ═══ 1. 应用级开关（module.json5 metadata）═══ */
const moduleJson = read('entry/src/main/module.json5');
ok(/ohos\.arkui\.UIMaterial\.state/.test(moduleJson),
  'module.json5 配了沉浸光感应用级开关 metadata');
ok(/"name"\s*:\s*"ohos\.arkui\.UIMaterial\.state"[\s\S]{0,80}?"value"\s*:\s*"enable"/.test(moduleJson),
  '应用级开关值为 enable（default 下 Dialog/Toast/菜单等都不默认带材质）');

/* ═══ 2. Navigation 标题栏全部接线 ═══ */
const etsFiles = walk(ETS, []);
const bareTitles = [];
const titles = [];
for (const f of etsFiles) {
  const src = fs.readFileSync(f, 'utf8');
  const re = /\.title\(this\.navTitle(\s*)\)/g;
  let m;
  while ((m = re.exec(src)) !== null) {
    bareTitles.push(path.relative(ROOT, f));
  }
  if (/\.title\(this\.navTitle\s*,/.test(src)) {
    titles.push(path.relative(ROOT, f));
  }
}
ok(bareTitles.length === 0,
  '没有裸调的 Navigation 标题栏（标题栏是少数能让普通组件生效的位置，必须挂材质）',
  bareTitles.join(', '));
ok(titles.length >= 5,
  '至少 5 个 Navigation 标题栏挂了 systemMaterial（书架 + 设置 + 书源 + 朗读 + TTS）',
  titles.length + ' 个');

/* ═══ 3. 自绘悬浮条不得挂材质（位置不合法）═══ */
const bottomNav = read('entry/src/main/ets/ui/BottomNav.ets');
ok(!/^\s*\.systemMaterial\(/m.test(bottomNav),
  'BottomNav 没有再挂 systemMaterial（它在页面 Stack 里，位置不在生效范围）');
// 档位不再写死：改由 theme/MaterialBlur 的 blurStyleFor(GlassScene…) 统一映射，
// 这样主题页的「强度」才真的会影响这块玻璃（原来固定 COMPONENT_THICK）。
ok(/\.backgroundBlurStyle\((BlurStyle\.|blurStyleFor\()/.test(bottomNav),
  'BottomNav 改用 backgroundBlurStyle 做玻璃（通用属性，任何位置都生效）');
// 底色不透明度由 navBackgroundAlpha() 按色板明度给（深色 0.94 / 浅色 0.62），
// 所以这里只校验「走的是 withAlpha(...) 而不是实色」。
ok(/withAlpha\(this\.colors\.surfaceContainer,/.test(bottomNav),
  'BottomNav 底色仍是半透明（不透明底会盖住模糊）');
ok(/private navBackgroundAlpha\(\): number/.test(bottomNav),
  'BottomNav 的不透明度是算出来的（深色要接近不透明才压得住文字）');

/* ═══ 4. Toast 挂材质 ═══ */
const toast = read('entry/src/main/ets/ui/ToastHelper.ets');
ok(/systemMaterial/.test(toast), 'ToastHelper 给 ShowToastOptions 设置了 systemMaterial');
ok(/GlassScene\.SNACK_BAR/.test(toast), 'ToastHelper 用 SNACK_BAR 场景（轻提示条）');

/* ═══ 5. systemMaterial 顺序：后面不得紧跟样式属性 ═══ */
const styleAfter = [];
for (const f of etsFiles) {
  const lines = fs.readFileSync(f, 'utf8').split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    if (!/\.systemMaterial\(/.test(lines[i])) {
      continue;
    }
    for (let j = i + 1; j < Math.min(i + 5, lines.length); j++) {
      if (/^\s*\.(backgroundColor|shadow|border|borderRadius)\(/.test(lines[j])) {
        styleAfter.push(path.relative(ROOT, f) + ':' + (i + 1));
        break;
      }
    }
  }
}
ok(styleAfter.length === 0,
  'systemMaterial 之后没有跟 backgroundColor/shadow/border/borderRadius（顺序违规）',
  styleAfter.join(', '));

/* ═══ 6. 诊断能力 ═══ */
const matCfg = read('entry/src/main/ets/theme/ImmersiveMaterialConfig.ets');
ok(/static diagnose\(/.test(matCfg), 'ImmersiveMaterialConfig 提供 diagnose() 说明不生效的原因');
ok(/getMaterialInfo\(\)/.test(matCfg), 'diagnose 会回读应用级状态 getMaterialInfo()');
ok(/getGlobalMaterialLevel\(\)/.test(matCfg), 'diagnose 会回读算力档位 getGlobalMaterialLevel()');
const themePage = read('entry/src/main/ets/pages/CustomThemePage.ets');
ok(/ImmersiveMaterialConfig\.diagnose\(/.test(themePage), '设置页用 diagnose() 显示真实原因（不再只判 isSupported）');

/* ═══ 7. 启动即载入用户开关 ═══ */
const ability = read('entry/src/main/ets/entryability/EntryAbility.ets');
ok(/MaterialPrefs\.load\(/.test(ability),
  'EntryAbility 启动时 load 材质配置（否则设置不持久、初始化状态随机）');

console.log('');
console.log(`沉浸光感范围：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
