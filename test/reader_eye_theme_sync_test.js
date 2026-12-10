/*
 * 第四层③「护眼模式与主题实时联动」守卫测试。
 *
 * 修复的老 bug（都是真机上会暴露的）：
 *  1. ReaderPage 旧 isDarkTheme() 把 mode===2（PARCHMENT 暖黄浅纸）误判为深色，
 *     而真深色 NIGHT=4 / PURE_BLACK=5 反而判成浅色 —— 「跟随深色」完全失灵。
 *     现改为复用 ReaderTheme.isDark() 单一真相源。
 *  2. FOLLOW_APP=0 旧实现硬编码浅色，没读 AppStorage 的 appDarkMode，
 *     App 切深/浅后护眼不跟随。现用 @StorageProp + @Watch 实时重算。
 *  3. 护眼定时器只在手动开关打开时启动，导致「跟随深色」在主题切换后
 *     要等下一分钟定时器才生效。现统一 syncEyeTimer()。
 *  4. 深色 / 纯黑底色上再叠满强度暖色会把 AMOLED 纯黑糊成灰板，
 *     eyeOverlayColor() 在深色档位按 0.35 折减 alpha。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const reader = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');
const { ReaderTheme, ReaderThemeMode } = U.loadEts('theme/ReaderTheme.ets');
const Eye = U.loadEts('core/EyeProtection.ets');

function methodBlock(name) {
  const start = reader.indexOf('private ' + name + '(');
  if (start < 0) {
    // loadEyeSettings 等是 async 方法
    const asyncStart = reader.indexOf('private async ' + name + '(');
    if (asyncStart < 0) {
      return '';
    }
    return methodBlockFrom(asyncStart);
  }
  return methodBlockFrom(start);
}

function methodBlockFrom(start) {
  const end = reader.indexOf('\n  }', start);
  return end < 0 ? reader.slice(start, start + 800) : reader.slice(start, end);
}

console.log('\n[1] ReaderTheme.isDark() 语义（真相源）');
eq(ReaderThemeMode.FOLLOW_APP, 0, 'FOLLOW_APP 档位值');
eq(ReaderThemeMode.PARCHMENT, 2, 'PARCHMENT 档位值（旧代码误当作深色）');
eq(ReaderThemeMode.NIGHT, 4, 'NIGHT 档位值');
eq(ReaderThemeMode.PURE_BLACK, 5, 'PURE_BLACK 档位值');
eq(ReaderTheme.isDark(ReaderThemeMode.FOLLOW_APP), false, 'FOLLOW_APP 本身不判深色（由 App 深浅态决定）');
eq(ReaderTheme.isDark(ReaderThemeMode.PAPER), false, 'PAPER 浅色');
eq(ReaderTheme.isDark(ReaderThemeMode.PARCHMENT), false, 'PARCHMENT 暖黄浅纸不是深色');
eq(ReaderTheme.isDark(ReaderThemeMode.EYE_CARE), false, 'EYE_CARE 叶绿浅色不是深色');
eq(ReaderTheme.isDark(ReaderThemeMode.NIGHT), true, 'NIGHT 是深色');
eq(ReaderTheme.isDark(ReaderThemeMode.PURE_BLACK), true, 'PURE_BLACK 是深色');

console.log('\n[2] App 深浅色观察');
ok(/@StorageProp\('appDarkMode'\) @Watch\('onAppDarkChanged'\) private appDarkMode: boolean/.test(reader),
  'ReaderPage 观察 AppStorage appDarkMode 且带 Watch');
const appDarkWatch = methodBlock('onAppDarkChanged');
ok(/this\.refreshEyeActive\(\)/.test(appDarkWatch), 'App 深浅色变化立即重算护眼生效态');
ok(/this\.syncEyeTimer\(\)/.test(appDarkWatch), 'App 深浅色变化同步护眼定时器');

console.log('\n[3] isDarkTheme() 改写');
const dark = methodBlock('isDarkTheme');
ok(/ReaderTheme\.isDark\(mode as ReaderThemeMode\)/.test(dark),
  '深色判定复用 ReaderTheme.isDark() 单一真相源');
ok(/mode === ReaderThemeMode\.FOLLOW_APP/.test(dark) && /return this\.appDarkMode/.test(dark),
  'FOLLOW_APP 档位读 appDarkMode');
ok(!/mode === 2/.test(dark) && !/mode === 1/.test(dark),
  '不再残留旧枚举魔数（mode===1/2）误判');
ok(/ReaderThemeMode\.FOLLOW_APP/.test(dark) && !/\? this\.vm\.themeMode : 0/.test(dark),
  'themeMode 缺省回落到 FOLLOW_APP 枚举而不是裸 0');

console.log('\n[4] 定时器统一同步');
const sync = methodBlock('syncEyeTimer');
ok(/this\.eyeOn \|\| \(this\.eyeAutoNight && this\.isDarkTheme\(\)\)/.test(sync),
  '护眼仍可能生效时（手动开 或 跟随深色且当前深色）就启动时钟');
ok(/this\.startEyeTimer\(\)/.test(sync) && /this\.stopEyeTimer\(\)/.test(sync),
  '按条件启动/停止时钟，避免空转');
ok(/this\.syncEyeTimer\(\)/.test(methodBlock('toggleEye')), '手动开关走统一同步');
ok(/this\.syncEyeTimer\(\)/.test(methodBlock('loadEyeSettings')), '设置加载走统一同步');
ok(/this\.syncEyeTimer\(\)/.test(reader.slice(reader.indexOf('loadEyeSettings()'))),
  '设置加载后的调用点确实落到 syncEyeTimer()');

console.log('\n[5] 主题切换 / 跟随深色 Toggle 联动');
const change = methodBlock('changeTheme');
ok(/this\.vm\.setThemeMode\(mode\)/.test(change), '切主题写入 ViewModel');
ok(/this\.refreshEyeActive\(\)/.test(change) && /this\.syncEyeTimer\(\)/.test(change),
  '切主题后立即重算护眼并同步时钟');

const autoNightIdx = reader.indexOf("'跟随深色'");
ok(autoNightIdx > 0, '护眼面板存在「跟随深色」开关');
const autoNightTail = reader.slice(Math.max(0, autoNightIdx - 200), autoNightIdx + 900);
ok(/this\.refreshEyeActive\(\)/.test(autoNightTail),
  '「跟随深色」开关切换后立即重算护眼生效态');

console.log('\n[6] 深色档位护眼叠加色折减');
const overlay = methodBlock('eyeOverlayColor');
ok(/filterColorForIntensity\(this\.eyeIntensity\)/.test(overlay), '仍用强度换算叠加色');
ok(/this\.isDarkTheme\(\)/.test(overlay), '按当前主题是否深色分支');
ok(/color\.alpha \* 255 \* 0\.35/.test(overlay), '深色档位 alpha 按 0.35 折减');
ok(/return color\.toArgb\(\)/.test(overlay), '浅色档位保留原强度');

// 纯函数语义：alpha 折减公式不能把 0 强度变成可见色
const base = Eye.filterColorForIntensity(0);
eq(base.alpha, 0, '强度 0 仍是全透明（折减分支不会凭空造色）');
eq(base.toArgb() >>> 24, 0, '强度 0 的 ARGB alpha 字节为 0（RGB 白色不影响透明）');
const strong = Eye.filterColorForIntensity(80);
ok(strong.alpha > 0 && strong.alpha <= 0.55, '中高强度 alpha 落在有效区间');
const reduced = Math.round(strong.alpha * 255 * 0.35);
ok(reduced < Math.round(strong.alpha * 255), '深色折减后 alpha 确实变小');

console.log('\n[7] isEyeProtectionActive 语义不回退');
eq(Eye.isEyeProtectionActive(false, true, false, false, '22:00', '07:00', 100), false,
  '浅色主题下「跟随深色」不生效');
eq(Eye.isEyeProtectionActive(false, true, true, false, '22:00', '07:00', 100), true,
  '深色主题下「跟随深色」生效');
eq(Eye.isEyeProtectionActive(true, false, false, false, '22:00', '07:00', 100), true,
  '手动开关独立于主题生效');

report();
