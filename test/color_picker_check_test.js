/**
 * 色块选择器的「选中勾」：必须居中、必须与色块有对比度
 *
 * 运行：node test/color_picker_check_test.js
 *
 * ## 用户报的现象
 *
 *   「预设配色被选中的色块中的对号标识未居中」
 *
 * ## 试错过程（都真机复现过，别再退回这些写法）
 *
 *   1. `HIcon('check')` → SymbolGlyph：字形自带 bearing，在 fontSize 框里不是几何居中，
 *      实测整体偏左上约 6vp；且不同系统版本字形会变，没法稳定对齐。
 *   2. `Path` + commands：Shape 类组件既不吃 Stack 的 alignContent，也不吃 position，
 *      两笔各画各的、贴着色块左上角跑。
 *   3. 两根 `rotate` 的 Column 拼勾：position 与 rotate 在 Stack 里叠加后仍有 ~5vp 漂移。
 *   4. `primary` 圆底 + `onPrimary` 勾：选 Sora 时 primary 与色块同色，
 *      圆底整个「隐形」，选中态只剩一条勾，看着像没选中。
 *
 * ## 现在的做法
 *
 *   Canvas 绘制（坐标原点 = 组件左上角，与布局无关），颜色按色块亮度取黑/白。
 *   真机像素级实测：勾中心 (499.0, 1262.0) vs 色块中心 (499.5, 1262.5)，偏移 0.5px。
 *
 * 本测试静态钉住这些约束，避免以后又换回居中不了的写法。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ETS = __ROOT + '/entry/src/main/ets';

const src = fs.readFileSync(path.join(ETS, 'ui/ColorPicker.ets'), 'utf8');

let pass = 0;
let fail = 0;
const ok = (name, cond, detail) => {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${detail ? ' → ' + detail : ''}`); }
};

console.log('\n色块选择器 · 选中勾');

/* ─────────── 1. 用 Canvas，不用会偏的组件 ─────────── */
ok('存在 SwatchCheckMark 组件', /struct SwatchCheckMark\b/.test(src));
ok('用 Canvas 绘制', /Canvas\(this\.ctx\)/.test(src));
ok('不再用 SymbolGlyph 画勾', !/HIcon\(\{\s*name:\s*'check'/.test(src));
ok('不再用 Path 画勾', !/\.commands\(/.test(src));
ok('不再用 rotate 拼勾', !/\.rotate\(\{\s*angle:\s*-?45/.test(src));

/* ─────────── 2. 绘制几何必须居中 ─────────── */
// 勾的三个归一化点：起笔 / 拐点 / 收笔（matchAll，否则 lineTo 只取到第一处）
const pts = [...src.matchAll(/(?:moveTo|lineTo)\(s \* ([\d.]+), s \* ([\d.]+)\)/g)]
  .map((m) => [parseFloat(m[1]), parseFloat(m[2])]);
ok('有三个绘制点', pts.length === 3, `实际 ${pts.length} 个`);

if (pts.length === 3) {
  const lw = src.match(/lineWidth = s \* ([\d.]+)/);
  const half = lw ? parseFloat(lw[1]) / 2 : 0.05;

  const xs = pts.map((p) => p[0]);
  const ys = pts.map((p) => p[1]);
  // 圆头线帽会把 bbox 外扩 lineWidth/2
  const cx = (Math.min(...xs) - half + Math.max(...xs) + half) / 2;
  const cy = (Math.min(...ys) - half + Math.max(...ys) + half) / 2;
  const w = Math.max(...xs) - Math.min(...xs) + half * 2;

  ok('勾的水平中心在 0.5', Math.abs(cx - 0.5) < 0.02, `cx=${cx.toFixed(3)}`);
  ok('勾的垂直中心在 0.5', Math.abs(cy - 0.5) < 0.02, `cy=${cy.toFixed(3)}`);
  ok('勾宽不超过色块 70%（再大就糊满）', w <= 0.70, `w=${w.toFixed(3)}`);
  ok('勾宽不小于色块 40%（再小就分不清）', w >= 0.40, `w=${w.toFixed(3)}`);
}

/* ─────────── 3. 颜色必须与色块有对比 ─────────── */
ok('勾色按色块亮度反选（foregroundOn）', /foregroundOn\(/.test(src));
ok('勾色不再取主题 primary', !/markColor:\s*this\.colors\.onPrimary/.test(src));
ok('不再用 primary 圆底', !/backgroundColor\(this\.colors\.primary\)[\s\S]{0,80}borderRadius/.test(src));

/* ─────────── 4. 勾不抢点击 ─────────── */
ok('勾对事件透明（不拦色块点击）', /hitTestBehavior\(HitTestMode\.None\)/.test(src));

/* ─────────── 5. 预设列表缓存（主题页切换卡顿） ─────────── */
const schemes = fs.readFileSync(path.join(ETS, 'theme/ColorScheme.ets'), 'utf8');
ok('presets() 有模块级缓存', /let PRESETS_CACHE/.test(schemes));
ok('presets() 返回缓存而非每次 new', /return PRESETS_CACHE;/.test(schemes));
ok('presets() 惰性初始化（undefined 才构造）',
  /if \(PRESETS_CACHE === undefined\)/.test(schemes));

const themePage = fs.readFileSync(path.join(ETS, 'pages/CustomThemePage.ets'), 'utf8');
ok('主题页色板取自缓存字段', /palette:\s*this\.swatchPalette/.test(themePage));
ok('主题页不再在 build 里调 schemeSwatchPalette()',
  !/palette:\s*this\.themeVm\.schemeSwatchPalette\(\)/.test(themePage));
ok('主题页预览色板有缓存字段', /@State private previewScheme/.test(themePage));
// 只看非注释行：注释里还留着「之前 previewCard 里直接写 this.preview()」的说明
const themeCode = themePage
  .split('\n')
  .filter((line) => !/^\s*(\/\/|\*|\/\*)/.test(line))
  .join('\n');
ok('主题页不再在 build 里调 preview()', !/\bthis\.preview\(\)/.test(themeCode));
ok('预览卡片读缓存的 previewScheme',
  /fontColor\(this\.previewScheme\.onPrimary\)/.test(themePage));

/* ─────────── 6. 滑块/开关跟主题走，不落系统蓝 ─────────── */
const sliderCount = (themePage.match(/Slider\(\{/g) || []).length;
const sliderColored = (themePage.match(/\.selectedColor\(this\.colors\.primary\)/g) || []).length;
ok('所有 Slider 都设了 selectedColor', sliderCount > 0 && sliderColored >= sliderCount,
  `${sliderColored}/${sliderCount}`);
const toggleCount = (themePage.match(/Toggle\(\{\s*type:\s*ToggleType\.Switch/g) || []).length;
const toggleColored = (themePage.match(/Toggle\(\{[\s\S]{0,160}?\.selectedColor\(switchSelectedColor\(this\.colors\)\)/g) || []).length;
ok('所有 Switch 都设了 selectedColor', toggleCount > 0 && toggleColored >= toggleCount,
  `${toggleColored}/${toggleCount}`);

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
