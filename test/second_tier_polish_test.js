/**
 * 1.0.9 第二梯队守卫：规范收敛 + 清单核查结论锁定。
 *
 * 第二梯队清单四项经现网代码核查，三项已完成/目标不成立，避免后续照过期手册返工：
 *   - 响应式四页（Home/Discovery/My/BookInfo）：现网均为单列表布局，无多列网格，
 *     「内部列数」无改造对象；强行加 Grid 会改交互模型，高风险低收益。
 *   - AppSlider：build() 已用系统 Slider + trackColor + showTips。
 *   - DropDownMenu：已从系统 bindMenu 迁到底部半模态 BottomSheet（鸿蒙 7 统一操作风格）。
 *   - NumberStepper：build() 已用系统 Counter；自绘 stepButton 与 −/+ 字形是死代码。
 *
 * 真正落地的规范收敛（MainTabsPage 两处机器可判定残留）：
 *   - 遮罩硬编码 0x33000000 → Md3ColorScheme.withAlpha(colors.scrim, 0.2)
 *   - 页码指示器左右 padding 11 → HMOS_GAP_CARD(12)
 *   - 两处圆角 2.5 / 10 已在 UI 全量整改中收敛到规范档 4 / 8（小圆点/胶囊），锁进守卫。
 *
 * 静态源码守卫，不动 UI 运行环境。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

const tabs = read('pages/MainTabsPage.ets');
const slider = read('ui/AppSlider.ets');
const menu = read('ui/DropDownMenu.ets');
const stepper = read('ui/NumberStepper.ets');
const seg = read('ui/SegmentedControl.ets');
const sheet = read('ui/BottomSheet.ets');

console.log('\n[1] MainTabsPage 规范收敛');
ok(!/\.backgroundColor\(0x33000000\)/.test(tabs),
  '遮罩不再硬编码 0x33000000');
ok(/\.backgroundColor\(Md3ColorScheme\.withAlpha\(this\.colors\.scrim, 0\.2\)\)/.test(tabs),
  '遮罩改用主题 scrim token + 20% 透明度（暗色主题跟随）');
ok(!/\.padding\(\{ left: 11, right: 11/.test(tabs),
  '页码指示器左右 padding 不再是魔数 11');
ok(/\.padding\(\{ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD/.test(tabs),
  '页码指示器左右 padding 改用 HMOS_GAP_CARD(12) token');
ok(/\.borderRadius\(4\)/.test(tabs) && /\.borderRadius\(8\)/.test(tabs),
  '圆角收敛到规范档 4 / 8（小圆点 / 胶囊）');

console.log('\n[1b] 底栏隐藏态入口与页码指示器');
ok(/\.opacity\(this\.dotsVisible \? 1 : 0\)/.test(tabs) && !/dotsVisible \? 1 : 0\.55/.test(tabs),
  '页码指示器恢复自动隐藏（切页闪现 DOTS_HOLD_MS 后淡出，不再常驻 0.55）');
// navHandle() 是文件最后一个 @Builder，从 build 中的调用处切到末尾即是把手整块代码
const handleBlock = tabs.slice(tabs.indexOf('navHandle()'));
ok(/\.backgroundColor\(this\.colors\.surfaceContainerHigh\)/.test(handleBlock),
  '导航把手底色与页码指示器同为 surfaceContainerHigh（MD3 token，深浅主题自动跟随）');
ok(!/primaryContainer/.test(handleBlock),
  '导航把手不再用 primaryContainer 强调底色');
ok(/iconSize: 20, color: this\.colors\.primary/.test(handleBlock),
  '导航把手图标 20vp + 主题 primary（保留辨识度且跟随换肤）');
ok(/\.border\(\{ width: 1, color: Md3ColorScheme\.withAlpha\(this\.colors\.onSurface, 0\.10\) \}\)/.test(handleBlock),
  '导航把手边框与指示器同款（onSurface 10%）');
ok(/\.shadow\(\{ radius: 12, color: Md3ColorScheme\.withAlpha\(this\.colors\.onSurface, 0\.18\)/.test(handleBlock),
  '导航把手阴影与指示器同款（radius 12 / onSurface 18%）');
const zCount = (tabs.match(/\.zIndex\(2\)/g) || []).length;
ok(zCount === 3, '遮罩/页码指示器/导航把手三浮层都 zIndex(2) 盖在 HdsTabs(zIndex=1) 之上');

console.log('\n[1c] 唤出态底栏点击回归（遮罩拆层，2026-12-11）');
// 之前全屏遮罩 zIndex(2) 带 onClick 盖住 HdsTabs bar，点 tab 变成收起导航。
// 修复：视觉层仅变暗 + hitTest(None) 穿透；点击层只覆盖内容区、避开底部胶囊。
ok(/\.hitTestBehavior\(HitTestMode\.None\)/.test(tabs),
  '唤出态视觉遮罩 hitTest=None，点击穿透到底栏');
ok(/peekClickZoneHeight\(\)/.test(tabs) && /calc\(100% - \$\{reserved\}vp\)/.test(tabs),
  '新增 peekClickZoneHeight()：点击层高度 = 屏高 - 胶囊 - 手势条');
ok(/\.zIndex\(3\)/.test(tabs),
  '点击层 zIndex(3) 高于视觉遮罩 zIndex(2)');
ok(/\.position\(\{ x: 0, y: 0 \}\)/.test(tabs),
  '点击层用 position 定位到顶部，不随 Stack 底部对齐');

console.log('\n[2] 第二梯队清单核查结论锁定（防照过期手册返工）');
ok(/\.bindSheet\(/.test(sheet),
  'BottomSheet 已用系统 bindSheet');
ok(/BottomSheet\(\{/.test(menu) && menu.indexOf('.bindMenu(') < 0,
  'DropDownMenu 已统一改为底部弹出 BottomSheet（不再用 bindMenu）');
ok(/系统组件：Slider/.test(slider) && /\.trackColor\(/.test(slider),
  'AppSlider 已用系统 Slider + trackColor，无需改');
ok(!/Counter\(\)/.test(stepper) && /this\.stepButton\(-1, STEPPER_MINUS_TEXT\)/.test(stepper) &&
  /this\.valueView\(\)/.test(stepper),
  'NumberStepper 改自绘 Row（系统 Counter 数字不居中且会裁切）');
ok(/TextInput\(\{ text: this\.inputText\(\) \}\)[\s\S]{0,500}\.textAlign\(TextAlign\.Center\)/.test(stepper) &&
  /Text\(this\.displayValue\(\)\)[\s\S]{0,300}\.textAlign\(TextAlign\.Center\)/.test(stepper),
  'NumberStepper 输入态/只读态数值文本均 textAlign(Center)');
ok(/systemSegments\(\)/.test(seg),
  'SegmentedControl 已用系统 SegmentButton');
ok(/\.bindSheet\(/.test(sheet),
  'BottomSheet 已用系统 bindSheet');

console.log('\n[3] 回归守卫');
const hmosImport = tabs.slice(tabs.indexOf('import {'), tabs.indexOf("from '../theme/HmosTokens'"));
ok(/HMOS_GAP_CARD/.test(hmosImport),
  'MainTabsPage 已导入 HMOS_GAP_CARD token（多行 import 块内）');
ok(/Md3ColorScheme/.test(tabs.split('\n').find(l => l.indexOf("from '../theme/ThemeTokens'") > 0) || ''),
  'MainTabsPage 已导入 Md3ColorScheme token');

report();
