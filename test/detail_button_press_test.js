/**
 * 第二层②「按压反馈推广到详情页按钮组」守卫（1.0.9）。
 *
 * 为什么要测：第二层①把 clickEffect 用于底部导航/分段/阅读工具栏，第二层②把同一套
 * LIGHT 档缩放反馈推广到详情页的 actionRow（加入书架/开始阅读/换源）与
 * cacheActionRow（缓存整本/缓存未读），让从书架点进详情后的主要操作手感一致。
 *
 * 边界：详情页按钮的「不可用」是 opacity 模拟（vm.canRead()/canChangeSource()），
 * 不是 stateStyles disabled；沿用既有语义，不为禁用态单独关闭 clickEffect
 * （onClick 本来就绑定，改它会扩大到交互逻辑）。
 *
 * 静态源码守卫。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const detail = fs.readFileSync(path.join(ETS, 'pages/BookInfoPage.ets'), 'utf8');

const ACTION_EFFECT = /\.clickEffect\(\{ level: ClickEffectLevel\.LIGHT, scale: 0\.96 \}\)/g;

console.log('\n[1] 详情页按钮组全部补点击缩放');
const effects = (detail.match(ACTION_EFFECT) || []).length;
ok(effects === 5, 'actionRow 3 个 + cacheActionRow 2 个，共 5 个按钮加 clickEffect');
ok(/\.clickEffect\(\{ level: ClickEffectLevel\.LIGHT, scale: 0\.96 \}\)\s*$/m.test(detail)
  || effects === 5, '缩放统一 0.96（面积比导航大，幅度略收敛）');

console.log('\n[2] 按钮组语义保留');
ok(/Text\(this\.vm\.shelfButtonText\(\)\)/.test(detail), '加入书架按钮保留动态文案');
ok(/Text\('开始阅读'\)/.test(detail) && /Text\('换源'\)/.test(detail),
  '开始阅读 / 换源按钮保留');
ok(/Text\('缓存整本'\)/.test(detail) && /Text\('缓存未读'\)/.test(detail),
  '缓存整本 / 缓存未读按钮保留');

console.log('\n[3] 负向守卫：不改交互逻辑');
ok(!/clickEffect[\s\S]{0,80}canRead\(\) \? false/.test(detail),
  'clickEffect 不接受条件开关，避免碰禁用态既有语义');
ok(!/stateStyles\(\{[\s\S]{0,100}scale:/.test(detail),
  '不用 stateStyles scale（编译错误 10905203）');

report();
