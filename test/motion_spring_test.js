/**
 * 第一层①「动效换弹簧曲线」守卫（1.0.9）。
 *
 * 为什么要测：springMotion 会忽略 duration 且欠阻尼过冲。翻页核心靠 turnProgress
 * 连续插值，换弹簧会让进度越过 0/1 导致绘制越界；而状态切换型动效（布尔翻转、
 * 离散位移）过冲无害且手感更好。这条边界必须锁住，防止后续「批量替换」踩坑。
 *
 * 静态源码守卫（项目惯例，不实际加载含 curves 的模块）。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

const spring = read('theme/MotionSpring.ets');
const reader = read('pages/ReaderPage.ets');
const segment = read('ui/SegmentedControl.ets');
const bottomNav = read('ui/BottomNav.ets');

console.log('\n[1] 弹簧令牌模块');
ok(/export const MOTION_SPRING_RESPONSE: number = 0\.32/.test(spring),
  '局部弹簧 response=0.32（对齐现有 BottomSheet 手感）');
ok(/export const MOTION_SPRING_DAMPING: number = 0\.86/.test(spring),
  '局部弹簧 damping=0.86（轻微回弹）');
ok(/curves\.springMotion\(MOTION_SPRING_RESPONSE, MOTION_SPRING_DAMPING\)/.test(spring),
  '工厂函数用 curves.springMotion（项目已编译通过的命名空间）');
ok(/import \{ curves \} from '@kit\.ArkUI'/.test(spring),
  '从 @kit.ArkUI 导入 curves');
ok(!/export const .*: ICurve/.test(spring),
  '令牌模块不导出 ICurve 常量（Node 测试无 ArkUI 全局，只导出工厂函数）');

console.log('\n[2] 朗读条收起换弹簧（状态切换型，安全）');
ok(/import \{ motionSpring \} from '\.\.\/theme\/MotionSpring'/.test(reader),
  'ReaderPage 导入 motionSpring');
ok(/curve: motionSpring\(\)/.test(reader),
  '朗读条收起 animateTo 使用弹簧');
const readerFastOut = (reader.match(/Curve\.FastOutSlowIn/g) || []).length;
eq(readerFastOut, 4, '翻页核心的 4 处 FastOutSlowIn 全部保留（原 5 处减去已换的朗读条）');

console.log('\n[3] 分段指示器换弹簧（离散位移，安全）');
ok(/import \{ motionSpring \} from '\.\.\/theme\/MotionSpring'/.test(segment),
  'SegmentedControl 导入 motionSpring');
ok(/curve: motionSpring\(\)/.test(segment),
  '指示器滑动 .animation 使用弹簧');

console.log('\n[4] 负向守卫：不该换的地方保持原样');
ok(/curve: Curve\.FastOutSlowIn/.test(bottomNav),
  'BottomNav 的 opacity 反馈保持贝塞尔（弹簧过冲被 clamp，无收益且丢时长语义）');

report();
