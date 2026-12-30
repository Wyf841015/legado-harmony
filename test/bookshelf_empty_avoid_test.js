/**
 * 书架空态避让顶部栏守卫（pages/BookshelfPage.ets）。
 *
 * 真机回归：HdsNavigation 沉浸顶栏（标题 + bottomBuilder 分类条）覆盖在
 * NavBarContent 上方，网格/列表各自补了 120vp 顶部避让，但空态/加载态/错误态
 * 三个 LoadingView 分支漏补 —— 内容在「含顶栏的整块高度」里垂直居中，
 * 空态图标钻到分类条下面。
 *
 * 守卫口径：三态分支与 gridBody / listBody 必须共用 BODY_TOP_RESERVE，
 * 避免以后一边改了另一边漂移。纯静态源码断言，不用起模拟器。
 *
 * 运行：node test/bookshelf_empty_avoid_test.js
 */
'use strict';
const U = require('./rule_test_util');
const { ok, report } = U;

const fs = require('fs');
const path = require('path');
const src = fs.readFileSync(path.join(U.ROOT, 'entry/src/main/ets/pages/BookshelfPage.ets'), 'utf8')
  .replace(/\r\n/g, '\n');

console.log('\n[A] 顶部/底部避让常量定义');
ok(/const\s+BODY_TOP_RESERVE\s*:\s*number\s*=\s*USE_HDS_TOP_BAR\s*\?\s*HMOS_TITLE_BAR_HEIGHT\s*\+\s*TAB_HEIGHT\s*\+\s*TITLE_BAR_EXTRA_RESERVE/.test(src),
  'BODY_TOP_RESERVE = 标题栏 + 分类条 + 额外余量');
ok(/const\s+BODY_BOTTOM_RESERVE\s*:\s*number\s*=\s*USE_HDS_TOP_BAR\s*\?\s*HMOS_NAV_FLOAT_RESERVED/.test(src),
  'BODY_BOTTOM_RESERVE 避让底部悬浮导航');
ok(/const\s+TITLE_BAR_EXTRA_RESERVE\s*:\s*number\s*=\s*24/.test(src),
  'TITLE_BAR_EXTRA_RESERVE 保留实测 24vp');

console.log('\n[B] 三态 LoadingView 分支必须避让顶栏');
for (const state of ['LOADING', 'ERROR', 'EMPTY']) {
  const at = src.indexOf(`state: LoadingState.${state}`);
  ok(at >= 0, `存在 LoadingState.${state} 分支`);
  if (at < 0) {
    continue;
  }
  // 从该分支起点截到下一个 justifyContent(FlexAlign.Center) 结束
  const end = src.indexOf('.justifyContent(FlexAlign.Center)', at);
  const block = end > at ? src.slice(at, end) : '';
  ok(block.includes('padding({ top: BODY_TOP_RESERVE, bottom: BODY_BOTTOM_RESERVE })'),
    `${state} 分支带 BODY_TOP_RESERVE / BODY_BOTTOM_RESERVE`);
}

console.log('\n[C] 网格 / 列表主体共用同一顶部避让');
{
  const gridAt = src.indexOf('@Builder\n  gridBody()');
  const listAt = src.indexOf('@Builder\n  listBody()');
  ok(gridAt >= 0 && listAt >= 0, 'gridBody / listBody 均存在');
  ok(src.slice(gridAt, listAt).includes('top: BODY_TOP_RESERVE'), 'gridBody 用 BODY_TOP_RESERVE');
  ok(src.slice(listAt).includes('top: BODY_TOP_RESERVE'), 'listBody 用 BODY_TOP_RESERVE');
  ok(!src.includes('top: USE_HDS_TOP_BAR ? HMOS_TITLE_BAR_HEIGHT + TAB_HEIGHT + TITLE_BAR_EXTRA_RESERVE'),
    '不再散落手写顶部避让表达式');
}

report('书架空态避让顶部栏');
