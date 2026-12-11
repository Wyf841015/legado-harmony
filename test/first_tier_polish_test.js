/**
 * 1.0.9 第一梯队守卫：共享组件动效 + 热区 44vp 基线。
 *
 * 落地四项中，SegmentedControl（系统 SegmentButton）、BottomSheet（bindSheet+弹簧）
 * 已在更早批次完成鸿蒙 7 化，HdsBottomNav 是已停用的隔离试验组件（现网为
 * MainTabsPage 单套 HdsTabs），因此本守卫只锁真正改动的四处：
 *   1. ui/ListItem 加原生 clickEffect（LIGHT + 0.98，列表项面积大、缩放更轻）
 *   2. AudioPlayPage「下一章」按钮 40 → 44vp
 *   3. BookshelfPage「书源搜索」按钮 36 → 44vp（圆角同步半高）
 *   4. MyPage 赞助渠道分段按钮 38 → 44vp（圆角同步半高）
 *
 * 全部为静态源码守卫，不动 UI 运行环境。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

const listItem = read('ui/ListItem.ets');
const audio = read('pages/AudioPlayPage.ets');
const shelf = read('pages/BookshelfPage.ets');
const mine = read('pages/MyPage.ets');

console.log('\n[1] ListItem 原生按压缩放');
ok(/\.clickEffect\(\{ level: ClickEffectLevel\.LIGHT, scale: 0\.98 \}\)/.test(listItem),
  'ListItem 加 clickEffect LIGHT + 0.98（列表项大面积、缩放更轻）');
ok(!/pressed: \{[^}]*scale:/.test(listItem),
  'ListItem 不在 stateStyles 的 pressed 里写 scale（编译错误 10905203）');
ok(/\.gesture\(\s*LongPressGesture/.test(listItem),
  '长按手势保留（clickEffect 不与 LongPressGesture 冲突）');
ok(listItem.indexOf('.clickEffect') < listItem.indexOf('.onClick'),
  'clickEffect 在 onClick 之前');

console.log('\n[2] 三处热区补足 44vp');
// 用 token 而非魔数，避免后续被改回小尺寸
const touchToken = /MD3_TOUCH_TARGET_MIN/;
const audioBtn = audio.slice(audio.indexOf("Button('下一章')"), audio.indexOf("Button('下一章')") + 300);
ok(touchToken.test(audioBtn) && !/\.height\(40\)/.test(audioBtn),
  'AudioPlayPage「下一章」按钮用 44vp token（原 40vp 已清除）');

const searchBtn = shelf.slice(shelf.indexOf("Text('书源搜索')"), shelf.indexOf("Text('书源搜索')") + 320);
ok(touchToken.test(searchBtn) && !/\.height\(36\)/.test(searchBtn),
  'BookshelfPage「书源搜索」按钮用 44vp token（原 36vp 已清除）');
ok(/\.borderRadius\(MD3_TOUCH_TARGET_MIN \/ 2\)/.test(searchBtn),
  '书源搜索圆角同步为半高，保持胶囊造型');

const sponsorTab = mine.slice(mine.indexOf('@Builder'), mine.indexOf('sponsorTab(label'));
const sponsorBody = mine.slice(mine.indexOf('sponsorTab(label'), mine.indexOf('sponsorTab(label') + 520);
ok(touchToken.test(sponsorBody) && !/\.height\(38\)/.test(sponsorBody),
  'MyPage 赞助渠道分段按钮用 44vp token（原 38vp 已清除）');
ok(/\.borderRadius\(MD3_TOUCH_TARGET_MIN \/ 2\)/.test(sponsorBody),
  '赞助渠道圆角同步为半高，保持胶囊造型');
ok(/MD3_TOUCH_TARGET_MIN/.test(mine.split('\n').find(l => l.indexOf("from '../theme/ThemeTokens'") > 0) || ''),
  'MyPage 已导入 MD3_TOUCH_TARGET_MIN token');

console.log('\n[3] 回归守卫：搜索栏布局不被热区改动破坏');
const floating = shelf.slice(shelf.indexOf('SEARCH_FLOATING_TOP'), shelf.indexOf('SEARCH_FLOATING_TOP') + 60);
ok(floating.length > 0, '书架搜索栏浮层常量仍在');
ok(/const SEARCH_BAR_RESERVE: number = 60/.test(shelf),
  '搜索栏避让高度常量 60vp 保留（44vp 按钮 + padding 仍在其内）');

report();
