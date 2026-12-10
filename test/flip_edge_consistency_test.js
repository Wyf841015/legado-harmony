/**
 * 第一层④「过界回弹与离手减速一致性核对」守卫（1.0.9）。
 *
 * 核对结论：两个阅读器是不同交互模型，阈值口径不同但各自自洽——
 *   · 文字 ReaderPage：横向翻页，进度 0.35 或甩速 900 提交；提交/回弹都按
 *     「剩余距离」算时长（120~320ms），快甩短、慢拖长，手感一致。
 *   · 漫画 MangaReaderPage：纵向越界翻章，必须「起手就在边界」+ 位移 280vp，
 *     否则一次从中间甩到底的滑动会被误判成翻章（历史真机 bug）。
 * 共同红线：翻页是连续进度动画，回弹必须保留贝塞尔；换弹簧会过冲越过 0/1。
 *
 * 静态源码守卫，锁定参数不被后续「批量统一手感」误改。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, eq, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

const reader = read('pages/ReaderPage.ets');
const manga = read('pages/MangaReaderPage.ets');

console.log('\n[1] 文字翻阅：提交/回弹同一口径');
ok(/this\.turnProgress >= 0\.35 \|\| velocityCommits/.test(reader),
  '普通翻页：进度 0.35 或甩速达标才提交');
ok(/ratio >= 0\.35 \|\| velocityCommits/.test(reader),
  '仿真卷曲：ratio 0.35 或甩速达标才提交（两模式口径一致）');
const speedGuards = (reader.match(/velocityX <= -900 : [\s\S]{0,40}>= 900/g) || []).length
  + (reader.match(/velocityX <= -900 : [\s\S]{0,45}>= 900/g) || []).length;
ok(speedGuards >= 1, '甩速阈值 900 双向判定存在（左右翻页对称）');

console.log('\n[2] 离手减速：按剩余距离算时长');
ok(/Math\.max\(120, Math\.round\(320 \* ratio\)\)/.test(reader),
  'turnDuration 按剩余距离插值：120~320ms，快甩短慢拖长');
const flipCurves = (reader.match(/curve: Curve\.FastOutSlowIn/g) || []).length;
eq(flipCurves, 4, '翻页核心 4 处贝塞尔保留（连续进度不能用弹簧，过冲会越 0/1）');
ok(!/curve: motionSpring\(\)[\s\S]{0,120}turnProgress = 1/.test(reader),
  '提交动画没有误用弹簧');

console.log('\n[3] 漫画越界翻章：起手门槛');
ok(/const EDGE_TURN_THRESHOLD: number = 280/.test(manga),
  '越界位移门槛 280vp（>1/3 屏，避免甩到底误翻章）');
ok(/this\.edgeStartAtBottom = this\.atListBottom\(\)/.test(manga)
  && /this\.edgeStartAtTop = this\.atListTop\(\)/.test(manga),
  '按下瞬间记录起手是否贴边（硬前提）');
ok(/dy <= -EDGE_TURN_THRESHOLD && this\.edgeStartAtBottom/.test(manga)
  && /dy >= EDGE_TURN_THRESHOLD && this\.edgeStartAtTop/.test(manga),
  '只有「起手贴边 + 继续推够距离」才翻章');
ok(/showChapterHint\('已经是最后一章了'\)/.test(manga)
  && /showChapterHint\('已经是第一章了'\)/.test(manga),
  '首尾章越界给明确提示，不做无意义动画');

report();
