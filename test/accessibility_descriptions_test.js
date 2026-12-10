/**
 * 第一层③「无障碍描述补全」守卫（1.0.9）。
 *
 * 为什么要测：扫描发现核心页面（阅读 / 音频 / 详情）的可点击图标大多已有描述，
 * 真正的缺口在公共组件的纯图标按钮与书封语义。带可见文字的按钮不盲补 description，
 * 否则读屏会重复朗读。这里锁定「补得对」且「不回归」。
 *
 * 静态源码守卫（项目惯例）。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

const cover = read('ui/BookCoverView.ets');
const sheet = read('ui/BottomSheet.ets');
const audio = read('pages/AudioPlayPage.ets');
const floatBar = read('pages/AloudFloatPage.ets');
const reader = read('pages/ReaderPage.ets');

console.log('\n[1] 公共书封补语义');
ok(/\.accessibilityDescription\(this\.title\.length > 0 \? this\.title \+ '封面' : '书籍封面'\)/.test(cover),
  '书封读屏读出「书名封面」，无标题时兜底「书籍封面」');

console.log('\n[2] 公共浮层纯图标按钮补描述');
ok(/\.accessibilityDescription\('关闭'\)/.test(sheet),
  'BottomSheet 关闭按钮补「关闭」（纯图标，无文字可读）');

console.log('\n[3] 回归守卫：核心交互描述不被回退');
const audioDesc = (audio.match(/\.accessibilityDescription\(/g) || []).length;
ok(audioDesc >= 5, '音频播放控制条 5 个描述保留（上一章/退15/播放/进15/下一章）');
ok(/\.accessibilityDescription\(this\.playing \? '暂停朗读' : '继续朗读'\)/.test(floatBar),
  '朗读悬浮条播放/暂停描述保留');
ok(/\.accessibilityDescription\(this\.toolLabel\(id\)\)/.test(reader),
  '阅读页工具栏 toolLabel 描述保留');

console.log('\n[4] 负向守卫：不盲补带文字按钮');
const sheetDesc = (sheet.match(/\.accessibilityDescription\(/g) || []).length;
ok(sheetDesc <= 4, 'BottomSheet 描述数量克制（只补纯图标，不重复朗读已有文字）');

report();
