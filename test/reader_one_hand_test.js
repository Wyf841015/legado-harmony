/**
 * 阅读页单手模式 —— 源码级回归断言
 *
 * 用户约定：
 *   1. 点屏幕「上、左、右、下」都翻下一页，只有中间区域弹菜单；
 *   2. 返回上一页需右滑；
 *   3. 入口在阅读页「更多」菜单第一项，是一个开关。
 *
 * 运行：node test/reader_one_hand_test.js
 */
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const ETS = path.resolve(__dirname, '..', 'entry/src/main/ets');

function read(rel) {
  return fs.readFileSync(path.join(ETS, rel), 'utf8');
}

const reader = read('pages/ReaderPage.ets');
const vm = read('viewmodel/ReadBookViewModel.ets');
const bridge = read('utils/SettingsBridge.ets');

let pass = 0;
let fail = 0;
function ok(cond, name, detail) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`);
  }
}

console.log('【1】点击分区：中间弹菜单，其余（上/下/左/右）全部下一页');
ok(/TAP_ZONE_CENTER_MIN_RATIO: number = 0\.3;/.test(vm), '中央区域下限常量 0.3');
ok(/TAP_ZONE_CENTER_MAX_RATIO: number = 0\.7;/.test(vm), '中央区域上限常量 0.7');
const oneHandFn = vm.slice(vm.indexOf('tapZoneForOneHand('), vm.indexOf('tapZoneForOneHand(') + 600);
ok(oneHandFn.includes('inX') && oneHandFn.includes('inY'), '同时判断横向与纵向是否落在中央区域');
ok(oneHandFn.includes('return inX && inY ? TapZone.MENU : TapZone.NEXT;'),
  '中央返回 MENU，其余一律 NEXT（不再返回 PREV）');
ok(!oneHandFn.includes('TapZone.PREV'), '单手模式点击不产生上一页（上一页只走右滑）');
ok(oneHandFn.includes('yRatio < 0'), '缺纵坐标时退化为只按横向判断中央区');

console.log('\n【2】阅读页点击分派接入单手模式');
const tapFn = reader.slice(reader.indexOf('private handleContentTap('),
  reader.indexOf('private handleContentTap(') + 1600);
ok(tapFn.includes('if (this.oneHandOn)'), 'handleContentTap 按单手模式开关分流');
ok(tapFn.includes('this.vm.tapZoneForOneHand(x / safeWidth, yRatio)'), '开启时调用 tapZoneForOneHand');
ok(tapFn.includes('this.vm.tapZoneOf(x / safeWidth)'), '关闭时保留原左/中/右三分区（不回归）');
ok(tapFn.includes('y >= 0 ? y / safeHeight : -1'), '把点击纵坐标换算成比例传入');
ok(tapFn.includes('this.viewportHeight > 0 ? this.viewportHeight : FALLBACK_VIEWPORT_HEIGHT'),
  '视口高度缺失时用兜底值，避免除零');

console.log('\n【3】上一页靠右滑');
ok(reader.includes('PanGesture({ direction: PanDirection.Horizontal, distance: 6 })'),
  '横向滑动手势仍在（右滑上一页）');
const dragEnd = reader.slice(reader.indexOf('private onTurnDragEnd('),
  reader.indexOf('private onTurnDragEnd(') + 1400);
ok(dragEnd.includes('if (this.pageFlip === PageFlipMode.SCROLL)'), '滚动模式单独分支');
ok(dragEnd.includes('this.oneHandOn && velocityX >= 900'), '滚动模式单手右滑（正向甩动）触发回退');
ok(dragEnd.includes('this.scrollBackOneScreen()'), '回退走 scrollBackOneScreen');
const scrollBack = reader.slice(reader.indexOf('private scrollBackOneScreen('),
  reader.indexOf('private scrollBackOneScreen(') + 500);
ok(scrollBack.includes('this.currentOffsetY() - step'), '回退目标为当前偏移减一屏');
ok(scrollBack.includes('this.pageScroller.scrollTo({ xOffset: 0, yOffset: target })'),
  '用 scrollTo 回到上一屏位置');

console.log('\n【4】「更多」菜单第一项是单手模式开关');
const sheet = reader.slice(reader.indexOf('moreSheetContent()'), reader.indexOf('moreSheetContent()') + 900);
const firstRowAt = sheet.indexOf('this.oneHandRow()');
const groupsAt = sheet.indexOf('this.actions.moreMenuGrouped()');
ok(firstRowAt >= 0, 'moreSheetContent 渲染 oneHandRow');
ok(firstRowAt >= 0 && groupsAt > firstRowAt, '单手模式在动作分组之前（第一项）');
const row = reader.slice(reader.indexOf('oneHandRow()'), reader.indexOf('oneHandRow()') + 1600);
ok(row.includes("Text('单手模式')"), '行标题为「单手模式」');
ok(row.includes("'点任意处翻下一页，中间弹菜单；右滑回上一页'"), '副标题说明点击与右滑规则');
ok(row.includes('Toggle({ type: ToggleType.Switch, isOn: this.oneHandOn })'), '右侧是开关');
ok(row.includes('.hitTestBehavior(HitTestMode.None)'), '开关自身不吃触摸，整行点击统一分发（防双触发）');
ok(row.includes('this.toggleOneHand(!this.oneHandOn)'), '点整行切换单手模式');
ok(row.includes(".accessibilityDescription('单手模式开关')"), '有无障碍描述');

console.log('\n【5】状态与持久化');
ok(/@State private oneHandOn: boolean = false;/.test(reader), '默认关闭');
ok(reader.includes("AppPrefs.getNumber(ctx, 'reader.oneHand.b', 0)"), '进入阅读页读取开关');
ok(reader.includes("AppPrefs.setNumber(getContext(this), 'reader.oneHand.b', on ? 1 : 0)"),
  '切换时落盘 reader.oneHand.b');
ok(/KEY_READER_ONE_HAND: string = 'reader\.oneHand';/.test(bridge), 'SettingsBridge 定义单手模式键');
ok(reader.includes("SettingsBridge.notify(KEY_READER_ONE_HAND + '.b', on ? '1' : '0')"),
  '切换时广播给全局设置');
ok(reader.includes("import { KEY_READER_ONE_HAND } from '../utils/SettingsBridge';"),
  'ReaderPage 引入单手模式键常量');
const toggle = reader.slice(reader.indexOf('private toggleOneHand('),
  reader.indexOf('private toggleOneHand(') + 700);
ok(toggle.includes('this.oneHandOn = on;'), 'toggleOneHand 更新状态');
ok(toggle.includes('已开启单手模式'), '开启有明确提示');
ok(toggle.includes('已关闭单手模式'), '关闭有明确提示');

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail === 0 ? 0 : 1);
