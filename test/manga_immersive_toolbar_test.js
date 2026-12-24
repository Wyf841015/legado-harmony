/**
 * 漫画阅读页「沉浸式工具栏 + 越界翻章」测试（2026-12-08）。
 *
 * 用户报的两条体验问题：
 *   ① 底栏一直压在画面下沿，「影响观看」—— 条漫每屏本来就短，两百多 vp 被工具条吃掉；
 *   ② 一章读到底就停住了，还得去点「下一章」，长条漫连读很别扭。
 *
 * 本测试盯住四件事：
 *   ① 工具栏是**浮层**，不再是 Column 的常驻子节点（否则又变成底栏）；
 *   ② 能收起：自动收起 + 点画面切换 + 滚动收起 + 点完工具收起；
 *   ③ 越界翻章：到底再上推 → 下一章、到顶再下拉 → 上一章；
 *   ④ 反向不误触：到底下拉 / 到顶上推都是有效滚动，绝不能翻章。
 */
const fs = require('node:fs');
const path = require('node:path');

const E = path.join(__dirname, '../entry/src/main/ets');
const page = fs.readFileSync(path.join(E, 'pages/MangaReaderPage.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. 工具栏改成浮层（不再是常驻底栏） ==');
ok('图片区容器是 Stack（浮层才能叠在图片上；页漫翻页分支单独在前）',
  /} else if \(this\.pages\.length > 0\) \{[\s\S]{0,300}?if \(this\.isFlipMode\(\)\) \{[\s\S]{0,200}?\} else \{[\s\S]{0,400}?Stack\(\{ alignContent: Alignment\.Bottom \}\) \{\s*\n\s*List\(\{ scroller: this\.listScroller \}\)/
    .test(page));
ok('List 撑满 Stack（height 100%），不再给底栏让出 layoutWeight 的空间',
  /\.expandSafeArea\(\[SafeAreaType\.SYSTEM\], \[SafeAreaEdge\.BOTTOM\]\)\s*\n\s*\.width\('100%'\)\s*\n\s*\.height\('100%'\)/
    .test(page));
ok('工具栏由 toolbarVisible 条件渲染（收起时整层销毁，不占位）',
  /if \(this\.toolbarVisible\) \{\s*\n\s*this\.bottomBar\(\)/.test(page));
ok('工具栏是圆角卡片 + 左右留缝（浮层而不是通栏底栏）',
  /\.margin\(\{ left: 10, right: 10, bottom: 12 \}\)/.test(page)
  && /\.borderRadius\(HMOS_RADIUS_CARD\)/.test(page));
ok('工具栏有投影（与图片分层）', /\.shadow\(\{ radius: 20,[\s\S]{0,120}?offsetY: 4 \}\)/.test(page));
ok('显隐带过渡动画（不是硬切）',
  /\.transition\(TransitionEffect\.OPACITY\s*\n?\s*\.combine\(TransitionEffect\.translate\(\{ y: 48 \}\)\)/
    .test(page));

console.log('== 2. 能收起：四条收起路径 ==');
ok('默认展开（进页先让用户看到有菜单）', /@State private toolbarVisible: boolean = true/.test(page));
ok('自动收起定时器常量存在', /const TOOLBAR_AUTO_HIDE_MS: number = 2600/.test(page));
ok('showToolbar 会排一次自动收起', /private showToolbar\(\): void \{[\s\S]{0,200}?this\.scheduleToolbarAutoHide\(\)/.test(page));
ok('自动收起用 setTimeout 且回调里置 false',
  /this\.toolbarTimer = setTimeout\(\(\): void => \{\s*\n\s*this\.toolbarTimer = -1;\s*\n\s*this\.toolbarVisible = false;/
    .test(page));
ok('重复唤出会清掉旧定时器（否则提前收起）',
  /private clearToolbarTimer\(\): void \{[\s\S]{0,160}?clearTimeout\(this\.toolbarTimer\)/.test(page));
ok('开始滚动就收起（滚动 = 在读）',
  /\.onScrollStart\(\(\): void => \{[\s\S]{0,120}?this\.hideToolbar\(\);/.test(page));
ok('点工具项后收起', /private onMangaTool\(id: number\): void \{[\s\S]{0,200}?this\.hideToolbar\(\);/.test(page));
ok('点击画面切换显隐（toggleToolbar）',
  /private toggleToolbar\(\): void \{[\s\S]{0,220}?this\.showToolbar\(\)/.test(page));
ok('进页在 aboutToAppear 里亮一次', /aboutToAppear\(\): void \{[\s\S]{0,400}?this\.showToolbar\(\);/.test(page));
ok('离开页面清定时器（回调操作已销毁的 @State）',
  /aboutToDisappear\(\): void \{[\s\S]{0,900}?this\.clearToolbarTimer\(\);/.test(page));
ok('放大态工具栏让位（opacity + hitTest 都关）',
  /\.opacity\(this\.isAnyZoomed\(\) \? 0 : 1\)[\s\S]{0,120}?HitTestMode\.None/.test(page));

console.log('== 3. 单击 / 双击不打架 ==');
ok('单击与双击包在 Exclusive 组里',
  /GestureGroup\(GestureMode\.Exclusive,\s*\n\s*TapGesture\(\{ count: 1 \}\)[\s\S]{0,2000}?TapGesture\(\{ count: 2 \}\)/
    .test(page));
ok('单击调 toggleToolbar（九宫格中间区域）',
  /TapGesture\(\{ count: 1 \}\)\s*\n\s*\.onAction\(\(e: GestureEvent\): void => \{[\s\S]{0,900}?if \(action === 0\) \{[\s\S]{0,80}?this\.toggleToolbar\(\);/.test(page));
ok('双击仍是缩放（没被单击挤掉）',
  /TapGesture\(\{ count: 2 \}\)\s*\n\s*\.onAction\(\(\): void => \{[\s\S]{0,500}?this\.zoomScale = 2;/.test(page));

console.log('== 4. 越界翻章 ==');
ok('阈值常量存在且比一次翻页滑动更长（≥280vp）',
  /const EDGE_TURN_THRESHOLD: number = (\d+);/.test(page)
  && Number(/const EDGE_TURN_THRESHOLD: number = (\d+);/.exec(page)[1]) >= 280);
ok('List 挂了 onTouch（只看不消费，列表照常滚）',
  /\.onTouch\(\(e: TouchEvent\): void => \{\s*\n\s*this\.onReaderTouch\(e\);/.test(page));
ok('Down 记起点、清一次性锁、并记录起手是否已在边界',
  /if \(e\.type === TouchType\.Down\) \{\s*\n\s*this\.edgeTouchY = y;\s*\n\s*this\.edgeTurnFired = false;[\s\S]{0,260}?this\.edgeStartAtBottom = this\.atListBottom\(\);[\s\S]{0,120}?this\.edgeStartAtTop = this\.atListTop\(\);/
    .test(page));
ok('到底 + 上推（dy 为负）→ 下一章',
  /if \(dy <= -EDGE_TURN_THRESHOLD && this\.edgeStartAtBottom\) \{\s*\n\s*this\.edgeTurnFired = true;\s*\n\s*this\.turnChapter\(1\);/
    .test(page));
ok('到顶 + 下拉（dy 为正）→ 上一章',
  /else if \(dy >= EDGE_TURN_THRESHOLD && this\.edgeStartAtTop\) \{\s*\n\s*this\.edgeTurnFired = true;\s*\n\s*this\.turnChapter\(-1\);/
    .test(page));
ok('判定看的是「起手时是否在边界」，不是「此刻是否在边界」',
  !/dy <= -EDGE_TURN_THRESHOLD && this\.atListBottom\(\)/.test(page)
  && !/dy >= EDGE_TURN_THRESHOLD && this\.atListTop\(\)/.test(page));
ok('到底下拉 / 到顶上推不翻章（只认越界方向）',
  !/dy >= EDGE_TURN_THRESHOLD && this\.edgeStartAtBottom/.test(page)
  && !/dy <= -EDGE_TURN_THRESHOLD && this\.edgeStartAtTop/.test(page));
ok('边界用 Scroller 实时判断，不靠 onReachEnd（后者只回调一次）',
  /private atListBottom\(\): boolean \{[\s\S]{0,120}?this\.listScroller\.isAtEnd\(\)/.test(page)
  && /private atListTop\(\): boolean \{[\s\S]{0,120}?this\.listScroller\.currentOffset\(\)\.yOffset <= 1/.test(page));
ok('一次触摸只翻一次（edgeTurnFired 锁）',
  /if \(e\.type !== TouchType\.Move \|\| this\.edgeTurnFired\) \{\s*\n\s*return;/.test(page));
ok('放大 / 翻章中 / 无内容时不检测越界',
  /if \(this\.isAnyZoomed\(\) \|\| this\.turning \|\| this\.pages\.length === 0\) \{\s*\n\s*return;/.test(page));
ok('到首尾章节给提示而不是静默', /已经是最后一章了/.test(page) && /已经是第一章了/.test(page));
ok('翻章有顶部轻提示（不是只有 toast）',
  /@State private chapterHint: string = ''/.test(page)
  && /@Builder\s*\n\s*chapterHintBar\(\)/.test(page));
ok('提示条不吃触摸（不挡翻页/缩放）', /hitTestBehavior\(HitTestMode\.None\)/.test(page));

console.log('== 5. 上一章从末尾接读 ==');
ok('MangaParams 增加 toEnd', /toEnd: boolean = false;/.test(page));
ok('aboutToAppear 读 toEnd', /this\.resumeToEnd = params\.toEnd === true;/.test(page));
ok('jump 按方向设 resumeToEnd（上一章 = true）', /this\.resumeToEnd = delta < 0/.test(page));
ok('翻章前先落盘当前进度（原地换章也要先存）',
  /this\.saveProgress\(true\);[\s\S]{0,300}?this\.chapterIndex = target/.test(page));
ok('翻章原地换章，不再 replaceUrl 重建页面（避免菜单弹出/状态栏闪）',
  !/router\.replaceUrl\(\{[\s\S]{0,120}?pages\/MangaReaderPage/.test(page));
ok('末页用 ScrollAlign.END 对齐（底边贴屏，再上推就换章）',
  /wantEnd \? ScrollAlign\.END : ScrollAlign\.START/.test(page));
ok('toEnd 用完即清（避免 reload 又跳末尾）', /this\.resumeToEnd = false;/.test(page));

console.log('== 6. 不回归 ==');
ok('LazyForEach 仍在（长列表不能用 ForEach）', /LazyForEach\(this\.pageSource/.test(page));
ok('六项工具仍在', /this\.mangaTool\(MTOOL_BACK\)[\s\S]{0,200}?this\.mangaTool\(MTOOL_MORE\)/.test(page));
ok('上一章 / 下一章按钮仍在', /Text\('上一章'\)/.test(page) && /Text\('下一章'\)/.test(page));
ok('「更多」弹层仍在', /BottomSheet\(\{\s*\n\s*show: this\.moreVisible/.test(page));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
