/**
 * 界面材质「看得见」链路断言测试
 *
 * 运行：node test/material_visibility_test.js
 *
 * 背景（用户报障）：「界面材质似乎不起作用，档位一直显示 0，且看不出效果了」
 * 真机排查出三个互不相干的原因，本测试逐条钉住：
 *
 *   1. **档位显示的是枚举值**。设置页原来把 resolveTone() 直接打进文案（`档位：0`），
 *      而 0 是 ULTRA_THIN 的枚举值、不是「没生效」，用户看到 0 就以为材质坏了。
 *      → 对外只许用中文档位名（极薄/薄/常规/厚/极厚）。
 *
 *   2. **改强度只有芯片变色，文案和模糊不动**。diagnose()/档位/预览玻璃读的都是
 *      MaterialPrefs（普通单例，不是 @State），ArkUI 不把它们算进依赖，
 *      所以必须读一个 @State 版本号（matTick）才会重算。
 *
 *   3. **材质挂在看不见的地方**。systemMaterial 只对 Navigation 标题栏等作用域生效，
 *      而标题栏背后是窗口底色、没有内容可糊 —— 档位调到极厚也跟纯色一样。
 *      真正能体现档位的是自绘玻璃（backgroundBlurStyle），
 *      所以主题页要有预览条、底部导航要跟随档位。
 */
'use strict';

const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');

const ETS = __ROOT + '/entry/src/main/ets';
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' + extra));
  }
}

const matCfg = read('theme/ImmersiveMaterialConfig.ets');
const themePage = read('pages/CustomThemePage.ets');
const bottomNav = read('ui/BottomNav.ets');
const blurSrc = read('theme/MaterialBlur.ets');

/* ═══════════ 1. 档位文案：不许出现裸枚举数字 ═══════════ */

ok(/static toneLabel\(tone: MaterialTone\): string/.test(matCfg),
  'ImmersiveMaterialConfig 提供 toneLabel()');
for (const label of ['极薄', '薄', '常规', '厚', '极厚']) {
  ok(matCfg.indexOf(`'${label}'`) >= 0, `toneLabel 覆盖「${label}」`);
}
ok(/static shiftLabel\(shift: number\): string/.test(matCfg),
  'ImmersiveMaterialConfig 提供 shiftLabel()（偏移要说成「+1 更厚」而不是 1）');
ok(!/档位：\$\{/.test(matCfg),
  'diagnose() 不再把 resolveTone() 的枚举数字拼进文案（0 会被读成「没生效」）');

/* ═══════════ 2. 设置页：文案/预览必须读 @State 才会刷新 ═══════════ */

ok(/@State private matTick: number/.test(themePage), '主题页有 matTick 版本号（@State）');
ok(/this\.matTick = this\.matTick \+ 1/.test(themePage), 'matTick 会在配置变化后自增');

// 三处读 MaterialPrefs 的渲染入口，都必须经过「读 tick」的包装方法
ok(/private matDiag\(\): string/.test(themePage), 'diagnose 文案走 matDiag() 包装');
ok(/private matToneText\(\): string/.test(themePage), '预览档位走 matToneText() 包装');
ok(/private matBlur\(\): BlurStyle/.test(themePage), '预览模糊走 matBlur() 包装');

for (const fn of ['matDiag', 'matToneText', 'matBlur', 'matGlassTint']) {
  const re = new RegExp('private ' + fn + '\\([^)]*\\)[^{]*\\{[\\s\\S]{0,320}?this\\.matTick');
  ok(re.test(themePage), `${fn}() 内部读了 this.matTick（否则改强度不刷新）`);
}

// 模板里不许再直接调 MaterialPrefs（那样不会被依赖追踪到）
ok(themePage.indexOf('ImmersiveMaterialConfig.diagnose(GlassScene.BOOKSHELF_TOP_BAR, MaterialPrefs.current())')
  < 0 || /matDiag/.test(themePage),
  '模板不再直接调 diagnose(MaterialPrefs.current())');
ok(!/@Builder[\s\S]{0,1200}?backgroundBlurStyle\(blurStyleFor\(GlassScene\.BOOKSHELF_BOTTOM_NAV, MaterialPrefs\.current\(\)\)/.test(themePage),
  '模板不再直接算 blurStyleFor(MaterialPrefs.current())（改走 matBlur()）');

/* ═══════════ 3. 预览条：材质关了要不透明，开着要能看见模糊 ═══════════ */

ok(/@Builder\s+materialPreview\(\)/.test(themePage), '主题页有材质预览条 materialPreview()');
ok(/export function glassOn\(scene: GlassScene/.test(blurSrc), 'MaterialBlur 提供 glassOn()');
ok(/\? 0\.22 : 1|matGlassTint/.test(themePage),
  '预览玻璃：材质开着用薄底（看得见模糊）/ 关掉补成不透明');
ok(/ImmersiveMaterialConfig\.tintFor\(GlassScene\.BOOKSHELF_BOTTOM_NAV, this\.dark, cfg\)/
  .test(themePage),
  '预览玻璃跟随「深色烟熏玻璃」（否则这个开关同样零反馈）');
ok(/\.backgroundColor\(this\.matGlassTint\(\)\)/.test(themePage), '材质区块里真的挂了预览条');

/* ═══════════ 4. 档位 → 毛玻璃映射 ═══════════ */

ok(/export function blurStyleOf\(tone: MaterialTone\): BlurStyle/.test(blurSrc),
  'MaterialBlur 提供 blurStyleOf()');
for (const s of ['COMPONENT_ULTRA_THIN', 'COMPONENT_THIN', 'COMPONENT_REGULAR',
  'COMPONENT_THICK', 'COMPONENT_ULTRA_THICK']) {
  ok(blurSrc.indexOf(`BlurStyle.${s}`) >= 0, `blurStyleOf 覆盖 ${s}`);
}
ok(/export function blurStyleFor\(scene: GlassScene/.test(blurSrc),
  'MaterialBlur 提供按场景取档的 blurStyleFor()');
ok(/BlurStyle\.NONE/.test(blurSrc),
  '材质关闭/不支持时返回 BlurStyle.NONE（调用方据此补不透明底）');

/* ═══════════ 5. 真正看得见的那块玻璃跟随档位 ═══════════ */

ok(/blurStyleFor\(GlassScene\.BOOKSHELF_BOTTOM_NAV, MaterialPrefs\.current\(\)\)/.test(bottomNav),
  '底部导航的模糊档跟随用户配置（原来写死 COMPONENT_THICK）');
ok(!/BlurStyle\.COMPONENT_THICK/.test(bottomNav),
  '底部导航不再写死 COMPONENT_THICK');
ok(/glassOn\(GlassScene\.BOOKSHELF_BOTTOM_NAV, MaterialPrefs\.current\(\)\) \? this\.navBackgroundAlpha\(\) : 1/
  .test(bottomNav),
  '材质关掉时底部导航补成不透明底（半透明脏底比纯色更难看）');

/* ═══════════ 6. 主题页杂项（同批真机反馈） ═══════════ */

// 「跟随系统 / 强制浅色」上方那条细线：标题块的 bottom border 横在副标题与
// 分段控件之间，卡片式布局里像没对齐的表格边框，已去掉。
ok(!/alignItems\(HorizontalAlign\.Start\)\s*\.border\(\{ width: \{ bottom: 1 \}, color: this\.colors\.outlineVariant \}\)/
  .test(themePage), '深色模式标题块不再画 1vp 分隔线');

// this.dark 是调色器预览与材质预览玻璃色的输入，进页面就得对齐真实深浅，
// 只在切档时赋值的话，重进页面（尤其深色下）预览会一直按浅色算。
const appear = themePage.slice(themePage.indexOf('aboutToAppear'),
  themePage.indexOf('private readSystemDark'));
ok(/this\.dark = this\.themeVm\.isDark\(\)/.test(appear),
  'aboutToAppear 里把 this.dark 对齐真实深浅（否则深色下预览按浅色算）');

console.log(`\n材质可见性：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
