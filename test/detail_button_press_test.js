/**
 * 详情页按钮组统一组件守卫（替换原 clickEffect 断言）。
 *
 * BookInfoPage 的 actionRow / cacheActionRow 已由手写 Text 按钮收口到
 * ui/AppButton.ets 统一组件层，按压态、禁用态、热区、无障碍描述由组件统一提供，
 * 因此不再校验页面里的 clickEffect，改校验语义文案、变体与 isEnabled 绑定。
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

console.log('\n[1] 详情页按钮组全部走 AppButton');
ok((detail.match(/AppButton\(\{/g) || []).length >= 7, '详情页至少 7 处 AppButton（动作组/缓存组/换源/冲突处理）');
ok(detail.includes("label: this.vm.shelfButtonText()"), '加入书架按钮保留动态文案');
ok(detail.includes("label: '开始阅读'") && detail.includes("label: '换源'"),
  '开始阅读 / 换源按钮保留');
ok(detail.includes("label: '缓存整本'") && detail.includes("label: '缓存未读'"),
  '缓存整本 / 缓存未读按钮保留');
ok(detail.includes('isEnabled: this.vm.canRead()') && detail.includes('isEnabled: this.vm.canChangeSource()'),
  '可用态仍绑定 vm.canRead() / vm.canChangeSource()');
ok(detail.includes('APP_BTN_PRIMARY') && detail.includes('APP_BTN_NEUTRAL')
  && detail.includes('APP_BTN_TONAL'),
  '主操作 / 中性 / 轻量变体语义明确');

console.log('\n[2] 负向守卫：不回退到手写样式');
ok(!/ACTION_BUTTON_HEIGHT|buttonPrimaryBg|buttonTonalBg/.test(detail),
  '旧按钮尺寸与配色辅助函数已清理');
ok(!/\.clickEffect\(/.test(detail), '不再在页面里逐个补 clickEffect（由 AppButton 统一承载）');
ok(!/stateStyles\(\{[\s\S]{0,100}scale:/.test(detail),
  '不用 stateStyles scale（编译错误 10905203）');

report();
