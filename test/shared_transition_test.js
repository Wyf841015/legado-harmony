/**
 * 第一层②「搜索 → 详情共享元素转场」守卫（1.0.9）。
 *
 * 为什么要测：项目是纯 router 架构（router.pushUrl），geometryTransition 只支持
 * NavDestination 之间，不能误用。共享转场靠两端同 id：搜索页封面传 bookUrl，
 * 详情页封面用 resolveBookUrl() 读同一个路由参数。Static 类型只做透明度过渡，
 * 不改几何位置，对 router 最保守。
 *
 * 静态源码守卫（项目惯例，不实际渲染 ArkUI）。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

const cover = read('ui/BookCoverView.ets');
const search = read('pages/SearchPage.ets');
const detail = read('pages/BookInfoPage.ets');

console.log('\n[1] 公共封面组件支持可选共享 id');
ok(/@Prop sharedId: string = ''/.test(cover),
  'BookCoverView 新增可选 sharedId，默认空串（其他调用方不受影响）');
ok(/\.sharedTransition\(this\.sharedId, \{ type: SharedTransitionEffectType\.Static \}\)/.test(cover),
  '封面根节点加 sharedTransition，用 Static 保守效果');

console.log('\n[2] 搜索页传 id = cell.bookUrl');
ok(/sharedId: cell\.bookUrl/.test(search),
  '搜索结果封面把 bookUrl 作为共享 id 传给 BookCoverView');
ok(/bookUrl: cell\.bookUrl/.test(search),
  'openBook 路由参数里的 bookUrl 也是 cell.bookUrl（两端 id 同源）');

console.log('\n[3] 详情页接同一个 id');
ok(/\.sharedTransition\(this\.resolveBookUrl\(\), \{ type: SharedTransitionEffectType\.Static \}\)/.test(detail),
  '详情页封面 Stack 用 resolveBookUrl() 接住共享 id');
ok(/private resolveBookUrl\(\): string/.test(detail),
  'resolveBookUrl 存在（预留字段优先，其次路由参数）');

console.log('\n[4] 负向守卫：router 架构不用 geometryTransition');
ok(!/geometryTransition\(/.test(cover) && !/geometryTransition\(/.test(search) && !/geometryTransition\(/.test(detail),
  '三处均未误用 geometryTransition（只支持 NavDestination，router 页面不支持）');
const coverShared = (cover.match(/\.sharedTransition\(/g) || []).length;
ok(coverShared === 1, '公共封面组件只在一个根节点上加转场，避免重复 id');

report();
