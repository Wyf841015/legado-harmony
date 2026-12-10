/**
 * 第二层①「按压反馈层次化」守卫（1.0.9）。
 *
 * 为什么要测：第一层把状态切换型动效换成弹簧，但高频入口的按压反馈仍是纯 opacity
 * 变淡。第二层用 ArkUI 原生 clickEffect 给三处高频入口补轻微缩放，让「按下」成为
 * 物理动作；缩放是绘制变换，不改布局也不改点击区域。
 *
 * 关键约束：不能用 stateStyles({ pressed: { scale } })——编译报 10905203。
 * 必须用 .clickEffect({ level, scale })。这条坑锁进守卫，防止后续回退踩坑。
 *
 * 静态源码守卫。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

const nav = read('ui/BottomNav.ets');
const seg = read('ui/SegmentedControl.ets');
const reader = read('pages/ReaderPage.ets');

console.log('\n[1] 三个高频入口补原生点击缩放');
ok(/\.clickEffect\(\{ level: ClickEffectLevel\.LIGHT, scale: 0\.94 \}\)/.test(nav),
  'BottomNav 用 clickEffect 缩到 0.94（底部导航最高频）');
ok(/\.clickEffect\(\{ level: ClickEffectLevel\.LIGHT, scale: 0\.96 \}\)/.test(seg),
  'SegmentedControl 用 clickEffect 缩到 0.96（分段切换）');
const readerEffects = (reader.match(/\.clickEffect\(\{ level: ClickEffectLevel\.LIGHT, scale: 0\.95 \}\)/g) || []).length;
ok(readerEffects === 2, '阅读页工具栏与更多按钮缩到 0.95');

console.log('\n[2] 回归守卫：不动既有曲线与状态语义');
ok(/curve: Curve\.FastOutSlowIn/.test(nav),
  'BottomNav 的 200ms 贝塞尔回落保留（第一层①负向守卫不回退）');
ok(/disabled: \{ opacity: 0\.4 \}/.test(nav) && /disabled: \{ opacity: 0\.4 \}/.test(seg),
  '禁用态仍是纯变淡，不加缩放（避免误读为可点）');

console.log('\n[3] 负向守卫：不走 stateStyles 的 scale 坑');
const all = nav + seg + reader;
ok(!/pressed: \{[^}]*scale:/.test(all),
  '三处都不在 stateStyles 的 pressed 里写 scale（编译错误 10905203）');

report();
