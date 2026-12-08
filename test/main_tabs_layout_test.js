/**
 * 主框架大屏导航布局：侧边竖条必须贴左、且不压内容
 *
 * 运行：node test/main_tabs_layout_test.js
 *
 * ## 用户报的现象（平板截图）
 *
 * 平板（宽 ≥600vp）上，导航竖排胶囊被画在**屏幕正中**，压住「书架是空的」和「添加」按钮。
 *
 * ## 根因
 *
 *   1. 导航容器写死 `.width('100%')`，而 Column 默认水平居中 → 64vp 的竖条落在屏幕中间；
 *   2. 这个全宽透明容器还会拦截整屏点击（透明≠不参与命中测试）；
 *   3. 内容侧预留沿用底部横条的 76vp（`HMOS_NAV_FLOAT_RESERVED`），但竖条实际占
 *      24（左边距）+ 64（宽度）= 88vp，预留不足 → 内容仍被压住。
 *
 * 本测试静态钉住这三条，避免以后再退回去。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ETS = __ROOT + '/entry/src/main/ets';

const page = fs.readFileSync(path.join(ETS, 'pages/MainTabsPage.ets'), 'utf8');
const tokens = fs.readFileSync(path.join(ETS, 'theme/HmosTokens.ets'), 'utf8');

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
ok('旧的 76vp 预留确实小于竖条实际占位（这就是压住内容的根因）',
  oldReserved < barWidth + sideMargin, `reserved=${oldReserved} < ${barWidth + sideMargin}`);

console.log('\n== 2. 导航容器不能全宽 ==');
ok('容器宽度按是否侧边导航分支', /\.width\(this\.isSideNav\(\) \?[^:]+: '100%'\)/.test(page));
ok('容器不再是写死的 width(\'100%\')',
  !/if \(this\.showBottomNav\)[\s\S]{0,700}\.width\('100%'\)[\s\S]{0,200}\.opacity\(this\.bottomNavOpacity/.test(page));
ok('容器对齐按模式分支（竖排贴左 / 横排居中）',
  /\.alignItems\(this\.isSideNav\(\) \? HorizontalAlign\.Start : HorizontalAlign\.Center\)/.test(page));

console.log('\n== 2.5 横排胶囊不得「100% 宽 + 左右 margin」溢出 ==');
const nav = fs.readFileSync(path.join(ETS, 'ui/BottomNav.ets'), 'utf8');
const hMargin = nav.match(/: \{\s*bottom: HMOS_NAV_FLOAT_BOTTOM_GAP \+ this\.barHeight\(\) \}\)/);
ok('BottomNav 横排 margin 只留 bottom gap（左右留白交给容器 padding）', hMargin !== null);
ok('BottomNav 横排 margin 不再带 left/right',
  !/:\s*\{\s*left: HMOS_NAV_FLOAT_SIDE_MARGIN,\s*right: HMOS_NAV_FLOAT_SIDE_MARGIN,/.test(nav));
const wrapPad = page.match(
  /\.padding\(this\.isSideNav\(\)\s*\? \{\} as Padding\s*: \{ left: HMOS_NAV_FLOAT_SIDE_MARGIN, right: HMOS_NAV_FLOAT_SIDE_MARGIN \} as Padding\)/);
ok('导航容器横排时用 padding 承担左右留白', wrapPad !== null);

console.log('\n== 3. 正文避让 ==');
ok('新增 sideNavReserved()', /private sideNavReserved\(\): number/.test(page));
ok('sideNavReserved 含 竖条宽 + 左边距 + 呼吸位',
  /HMOS_NAV_FLOAT_HEIGHT \+ HMOS_NAV_FLOAT_SIDE_MARGIN \+ HMOS_GAP_CARD/.test(page));
ok('正文统一走 contentPadding()', /private contentPadding\(\): Padding/.test(page));
const tabPad = (page.match(/\.padding\(this\.contentPadding\(\)\)/g) || []).length;
ok(`6 个 TabContent 都换成 contentPadding（实测 ${tabPad} 处）`, tabPad === 6);
ok('不再有「侧边导航仍用底部高度预留」的写法',
  !/\.padding\(this\.isSideNav\(\) \? \{ left: this\.navReserved\(\) \}/.test(page));

console.log('\n== 4. 隐藏底栏后的悬浮小把手 ==');
// 背景：底栏隐藏后原本没有任何切 Tab 的入口（书架/发现页关掉就卡在当前页）
ok('有悬浮小把手 navHandle()', /@Builder\s+navHandle\(\)/.test(page));
ok('把手只在「底栏隐藏且未唤出」时出现',
  /if \(!this\.showBottomNav && !this\.navPeek\) \{/.test(page));
ok('点把手走弹簧曲线', /curve: curves\.springMotion\(0\.\d+, 0\.\d+\)/.test(page));
ok('唤出态与用户设置分开存（navPeek 不落盘）', /@State private navPeek: boolean = false;/.test(page));
// 常驻挂载 + translate：卸载式实现没有上一帧，弹簧只能硬切
ok('底栏常驻挂载、靠 translate 进出', /\.translate\(this\.navOffset\(\)\)/.test(page));
ok('隐藏时不拦点击（否则屏幕下沿有死区）',
  /\.hitTestBehavior\(this\.navShown\(\) && this\.navAlpha\(\) > 0\.15/.test(page));
ok('正文留白只看用户设置（唤出不顶内容）',
  /private navReserved\(\): number \{\s*return this\.showBottomNav \? HMOS_NAV_FLOAT_RESERVED : 0;/.test(page));
ok('返回键先收唤出态', /onBackPress\(\): boolean/.test(page));

console.log('\n== 5. 隐藏底栏后左右滑动 + 首尾循环 ==');
// 背景：底栏隐藏后没有导航条，横滑是唯一自然的切页方式；
// 而 Tabs 没有 loop 属性（那是 Swiper 的），两端只会回弹，必须自己兜循环。
ok('滑动开关跟随底栏可见性（不再写死 false）',
  /\.scrollable\(!this\.showBottomNav\)/.test(page));
ok('没有残留写死的 scrollable(false)', !/\.scrollable\(false\)/.test(page));
ok('接了逐帧手势回调 onGestureSwipe', /\.onGestureSwipe\(\(index: number, extraInfo: TabsAnimationEvent\)/.test(page));
ok('有边界循环判定 tryLoopAtEdge()', /private tryLoopAtEdge\(index: number, offset: number\): void/.test(page));
ok('循环只在底栏隐藏时生效（首行守卫）',
  /tryLoopAtEdge[\s\S]{0,400}?if \(this\.showBottomNav \|\| this\.loopJumping\) \{\s*return;/.test(page));
ok('首页右拉越界 → 接到末页',
  /index === 0 && offset > threshold[\s\S]{0,120}?jumpLoopTo\(TAB_COUNT - 1\)/.test(page));
ok('末页左拉越界 → 接到首页',
  /index === TAB_COUNT - 1 && offset < -threshold[\s\S]{0,120}?jumpLoopTo\(0\)/.test(page));
ok('TAB_COUNT 与 6 个 TabContent 一致（实测 TabContent 数）',
  (page.match(/TabContent\(\) \{/g) || []).length === 6 && /const TAB_COUNT: number = 6;/.test(page));
// 5→0 若带动画会「倒着」掠过中间 4 页，与手指方向相反
ok('瞬切前先关切换动画', /jumpLoopTo[\s\S]{0,300}?this\.tabAnimMs = 0;/.test(page));
ok('切完恢复 300ms 动画', /this\.tabAnimMs = TAB_ANIM_MS;/.test(page));
ok('防边界回弹重复触发（loopJumping 锁 + 定时释放）',
  /this\.loopJumping = true;[\s\S]{0,400}?this\.loopJumping = false;/.test(page));

console.log('\n== 6. 隐藏底栏时的页码指示器 ==');
ok('有 pageDots()', /@Builder\s+pageDots\(\)/.test(page));
ok('只在「隐藏底栏且未唤出」时挂载', /if \(!this\.showBottomNav && !this\.navPeek\) \{\s*Column\(\) \{\s*this\.pageDots\(\)/.test(page));
ok('指示器不拦内容区手势', /hitTestBehavior\(HitTestMode\.None\)/.test(page));
ok('滑动时点亮、静置后淡出', /private flashDots\(\): void/.test(page) && /DOTS_HOLD_MS/.test(page));
// 60fps 下每帧都建定时器 = 每秒 60 个，改成只更新时间戳
ok('逐帧只更新时间戳，不反复建定时器',
  /this\.dotsHideAt = Date\.now\(\) \+ DOTS_HOLD_MS;/.test(page));

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
