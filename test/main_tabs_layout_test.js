/**
 * 主框架导航布局守卫（2026-12-10 起：单套 HdsTabs 架构）
 *
 * 运行：node test/main_tabs_layout_test.js
 *
 * ## 架构变更背景
 *
 * 旧实现是「系统 Tabs(空壳 TabContent) + 自绘 HdsBottomNav(空壳 TabContent)」双层，
 * 空壳 TabContent 会绘制背景色 → 胶囊导航栏下方多出一条白底长方形。
 * 按用户要求照 lxmusic 改为**单个全屏 HdsTabs 直接承载 6 个真实页面**：
 *   - barOverlap(true) 悬浮胶囊浮在内容之上，内容铺满到屏幕底；
 *   - 各页自己用 Scroll 内容底部 padding 避让胶囊（HMOS_NAV_FLOAT_RESERVED）；
 *   - 底栏显隐靠 barHeight 在「胶囊高度 / 0」之间切换；
 *   - 循环切页放弃（HdsTabs 没有 onGestureSwipe，到边界就停）。
 *
 * 本测试钉住新架构的关键约束，并保留仍有效的侧边导航避让 / 页码指示器断言。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ETS = __ROOT + '/entry/src/main/ets';

const page = fs.readFileSync(path.join(ETS, 'pages/MainTabsPage.ets'), 'utf8');
const tokens = fs.readFileSync(path.join(ETS, 'theme/HmosTokens.ets'), 'utf8');
const bottomNav = fs.readFileSync(path.join(ETS, 'ui/BottomNav.ets'), 'utf8');

let pass = 0;
let fail = 0;
const ok = (name, cond, detail) => {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`); }
};

const tokenValue = (name) => {
  const m = tokens.match(new RegExp(`export const ${name}: number = (\\d+);`));
  return m === null ? -1 : Number(m[1]);
};

console.log('== 1. 尺寸口径 ==');
const barWidth = tokenValue('HMOS_NAV_FLOAT_HEIGHT');
const sideMargin = tokenValue('HMOS_NAV_FLOAT_SIDE_MARGIN');
const gapCard = tokenValue('HMOS_GAP_CARD');
const oldReserved = tokenValue('HMOS_NAV_FLOAT_RESERVED');
ok('竖条宽度/边距/间距常量存在', barWidth > 0 && sideMargin > 0 && gapCard >= 0,
  `width=${barWidth} margin=${sideMargin} gap=${gapCard}`);
ok('旧的 76vp 预留确实小于竖条实际占位（侧边导航压内容的根因）',
  oldReserved < barWidth + sideMargin, `reserved=${oldReserved} < ${barWidth + sideMargin}`);

console.log('\n== 2. 单套 HdsTabs（不再双层空壳） ==');
ok('用 HdsTabs 直接承载页面', /HdsTabs\(\{ index: this\.activeTab, controller: this\.controller \}\)/.test(page));
ok('6 个真实页面作为 TabContent（实测数）',
  (page.match(/TabContent\(\) \{/g) || []).length === 6);
ok('bar 悬浮在内容之上 barOverlap(true)', /\.barOverlap\(true\)/.test(page));
ok('barPosition=End', /\.barPosition\(BarPosition\.End\)/.test(page));
ok('barMode=Fixed', /\.barMode\(BarMode\.Fixed\)/.test(page));
ok('不残留旧的空壳 HdsBottomNav 叠加层', !/HdsBottomNav\(\)/.test(page));
ok('不再声明会造成额外底衬的 barWidth/barSideMargin/gradientMask',
  !/\.barWidth\(|\.barSideMargin\(|\.gradientMask\(/.test(page));
ok('HdsTabs 高度铺满', /HdsTabs\([\s\S]{0,900}\.height\('100%'\)/.test(page));
ok('底栏显隐靠 barHeight 切换（HdsTabs 的 bar 无法 translate）',
  /\.barHeight\(this\.navShown\(\) \? HDS_BAR_H : 0\)/.test(page));
ok('横排始终可滑动切页', /\.scrollable\(true\)/.test(page) && !/\.scrollable\(false\)/.test(page));

console.log('\n== 2.5 放弃循环切页 ==');
ok('不残留 onGestureSwipe（HdsTabs 不支持）', !/\.onGestureSwipe\(/.test(page));
ok('不残留 tryLoopAtEdge / jumpLoopTo', !/tryLoopAtEdge|jumpLoopTo/.test(page));
ok('不残留循环锁 loopJumping / 动画时长 tabAnimMs', !/loopJumping|tabAnimMs|TAB_ANIM_MS/.test(page));

console.log('\n== 3. 正文避让 ==');
ok('新增 sideNavReserved()', /private sideNavReserved\(\): number/.test(page));
ok('sideNavReserved 含 竖条宽 + 左边距 + 呼吸位',
  /HMOS_NAV_FLOAT_HEIGHT \+ HMOS_NAV_FLOAT_SIDE_MARGIN \+ HMOS_GAP_CARD/.test(page));
ok('正文统一走 contentPadding()', /private contentPadding\(\): Padding/.test(page));
const tabPad = (page.match(/\.padding\(this\.contentPadding\(\)\)/g) || []).length;
ok(`6 个 TabContent 都用 contentPadding（实测 ${tabPad} 处）`, tabPad === 6);
// 横排下内容铺满到屏幕底：contentPadding 只处理侧边，不设 bottom（胶囊避让交给各页 Scroll）
ok('横排 contentPadding 不设 bottom（内容铺满，胶囊浮其上）',
  !/private contentPadding\(\): Padding \{[\s\S]{0,240}?pad\.bottom\s*=/.test(page));
ok('BottomNav 内置分组常量仍供页签文案使用', /TAB_KEY_|tabDefOf/.test(bottomNav) || /tabDefOf/.test(page));

console.log('\n== 4. 隐藏底栏后的悬浮小把手 ==');
ok('有悬浮小把手 navHandle()', /@Builder\s+navHandle\(\)/.test(page));
ok('把手只在「底栏隐藏且未唤出」时出现',
  /if \(!this\.showBottomNav && !this\.navPeek\)[\s\S]{0,120}?this\.navHandle\(\)/.test(page));
ok('唤出态与用户设置分开存（navPeek 不落盘）', /@State private navPeek: boolean = false;/.test(page));
ok('返回键先收唤出态', /onBackPress\(\): boolean/.test(page));

console.log('\n== 5. 隐藏底栏时的页码指示器 ==');
ok('有 pageDots()', /@Builder\s+pageDots\(\)|pageDots\(\) \{/.test(page));
ok('只在「隐藏底栏且未唤出」时挂载', /if \(!this\.showBottomNav && !this\.navPeek\) \{[\s\S]{0,120}?this\.pageDots\(\)/.test(page));
ok('指示器不拦内容区手势', /hitTestBehavior\(HitTestMode\.None\)/.test(page));
ok('滑动时点亮、静置后淡出', /private flashDots\(\): void/.test(page) && /DOTS_HOLD_MS/.test(page));
ok('逐帧只更新时间戳，不反复建定时器',
  /this\.dotsHideAt = Date\.now\(\) \+ DOTS_HOLD_MS;/.test(page));

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
