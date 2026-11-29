/**
 * 章末换章判定源码断言。
 *
 * 用户报「阅读 1 章结束后，翻页似乎不会跳下一章」。根因：
 *   - atChapterEnd 只在 Scroll.onReachEnd 里置位，翻页动画（COVER/SLIDE/CURL）下
 *     scrollTo 到章末时它不一定回调；
 *   - commitTurn() 又无条件把 atChapterEnd 清零 → 章末永远换不了章。
 * 修法：按滚动位置主动判定章末，覆盖「滑动翻页 / 点击翻页 / 章内下翻」三条路径。
 */
const fs = require('node:fs');
const path = require('node:path');
const SRC = fs.readFileSync(
  path.join(__dirname, '..', 'entry/src/main/ets/pages/ReaderPage.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(cond, name) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('【1】统一章末判定函数');
ok(/private isChapterEndTarget\(target: number\): boolean \{/.test(SRC), 'isChapterEndTarget 已抽出');
ok(/const idx: number = Math\.round\(target \/ this\.viewportHeight\);/.test(SRC),
  '章末判定按页号折算（不再依赖渲染后回填的 contentHeight）');
ok(/return idx >= this\.pages\.length - 1;/.test(SRC),
  '页号 >= 最后一页即章末');
ok(/if \(this\.chapterTurning\) \{\s*\n\s*return;/.test(SRC), 'goNext/goPrev 都有换章防重入闸');
ok(/this\.chapterTurning = true;/.test(SRC), '进入换章前置位');
ok(/this\.chapterTurning = false;/.test(SRC), '换章结束（含异常）复位');

console.log('\n【2】三条翻页路径都接了章末判定');
const commitFn = SRC.slice(SRC.indexOf('private commitTurn()'), SRC.indexOf('private commitTurn()') + 900);
ok(/const forward: boolean = this\.turnDir > 0/.test(commitFn), 'commitTurn 先保存方向（清零前）');
ok(/if \(forward && this\.isChapterEndTarget\(target\)\) \{[\s\S]{0,60}this\.goNext\(\)/.test(commitFn),
  '滑动翻页到章末 → goNext()');
ok(/this\.atChapterEnd = false;/.test(commitFn), 'commitTurn 仍会清零 atChapterEnd（状态卫生）');

const startFn = SRC.slice(SRC.indexOf('private startTurn('), SRC.indexOf('private startTurn(') + 900);
ok(/if \(forward && this\.isChapterEndTarget\(target\)\) \{[\s\S]{0,100}return false/.test(startFn),
  '点击翻页到章末 → startTurn 返回 false，交给上层换章');

const fwdFn = SRC.slice(SRC.indexOf('private turnPageForward()'), SRC.indexOf('private turnPageForward()') + 1100);
ok(/const target: number = offsetY \+ this\.viewportHeight;/.test(fwdFn), '章内下翻算出目标 offset');
ok(/if \(this\.isChapterEndTarget\(target\)\) \{[\s\S]{0,90}this\.goNext\(\)/.test(fwdFn),
  '章内下翻越界 → goNext() 兜底');

console.log('\n【3】没有破坏原有翻页语义');
ok(/if \(this\.atChapterEnd\) \{[\s\S]{0,80}this\.goNext\(\);/.test(SRC), 'onReachEnd 那条路仍保留');
ok(/private async goNext\(\): Promise<void>/.test(SRC), 'goNext 仍是 async 换章');
ok(/this\.atChapterEnd = false;\s*await this\.vm\.nextChapter\(\)/.test(SRC), 'goNext 先清标志再换章');
ok(/this\.gotoPageOffset\(target\);/.test(SRC), 'commitTurn 改走 gotoPageOffset（真分页后不再用 scrollTo）');
ok(!/console\.info\('\[TURN\] after scroll/.test(SRC), '诊断日志已移除');

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
