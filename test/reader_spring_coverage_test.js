/*
 * 第四层①「阅读菜单 / 浮层弹簧动效补全」守卫测试。
 *
 * 第一层只把「翻页自动收起朗读条」那一条路径换成了弹簧，用户主动操作的
 * FAB 三态分支、控制条头部按钮仍是硬切；本轮统一为 setAloudCollapsed，
 * 并给菜单显隐也补上弹簧。
 *
 * 负向边界必须锁死：翻页核心的 turnProgress 是 0→1 连续插值，
 * 弹簧欠阻尼过冲会越过 0/1 导致绘制越界，仍须保留 4 处 Curve.FastOutSlowIn。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const reader = fs.readFileSync(path.join(ETS, 'pages/ReaderPage.ets'), 'utf8');

console.log('\n[1] 统一折叠切换入口');
ok(/private setAloudCollapsed\(next: boolean\): void/.test(reader),
  '存在 setAloudCollapsed 统一入口');
const methodStart = reader.indexOf('private setAloudCollapsed');
const methodEnd = reader.indexOf('\n  }', methodStart);
const methodBlock = reader.slice(methodStart, methodEnd);
ok(/animateTo\(/.test(methodBlock), '统一入口用 animateTo 包住状态翻转');
ok(/curve: motionSpring\(\)/.test(methodBlock), '统一入口走弹簧曲线');
ok(/if \(this\.aloudBarCollapsed === next\)/.test(methodBlock),
  '同态切换直接返回，避免重复动画');

console.log('\n[2] 所有用户主动路径都走统一入口');
// 自动收起 1 + FAB 三态 3 + 控制条头部按钮 1 = 5 处
const callCount = (reader.match(/this\.setAloudCollapsed\(/g) || []).length;
eq(callCount, 5, '折叠切换共 5 处调用统一入口（自动收起 + FAB 三态 + 头部按钮）');
ok(/this\.setAloudCollapsed\(!this\.aloudBarCollapsed\)/.test(reader),
  '控制条头部按钮走统一入口');
ok(!/this\.aloudBarCollapsed = (true|false|!this\.aloudBarCollapsed)/.test(methodBlock),
  '统一入口内部不直接裸赋值（只经 animateTo 回调）');

console.log('\n[3] 菜单显隐弹簧');
const menuToggleIdx = reader.indexOf('this.menuVisible = !this.menuVisible');
const menuCtx = reader.slice(menuToggleIdx - 600, menuToggleIdx + 60);
ok(/animateTo\(/.test(menuCtx), '菜单显隐包在 animateTo 内');
ok(/curve: motionSpring\(\)/.test(menuCtx), '菜单显隐走弹簧曲线');

console.log('\n[4] 负向守卫：翻页连续动画不动');
eq((reader.match(/Curve\.FastOutSlowIn/g) || []).length, 4,
  '翻页 4 处 FastOutSlowIn 全部保留');
ok(!/turnProgress[\s\S]{0,300}motionSpring/.test(reader),
  'turnProgress 连续动画不掺弹簧');

report();
