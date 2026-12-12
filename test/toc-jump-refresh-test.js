/**
 * 目录/跳章刷新稳定性回归：
 * 根因是主层 ForEach 的 key = chapterIndex*1000 + contentTick，跨章靠 chapterIndex
 * 变化碰巧重建；跳到当前章 / 同章换位置 / pages 引用未变时 key 不变 → 正文停在
 * 旧屏，表现为「跳转时灵时不灵」。修复：contentTick++ 统一进 afterChapterLoaded，
 * 所有换章入口都强制重建。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const src = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/pages/ReaderPage.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== 1. afterChapterLoaded 统一强制重建 ==');
const after = src.match(/private afterChapterLoaded\(\): void \{[\s\S]*?\n  \}/);
ok('afterChapterLoaded 存在', after !== null);
ok('内部有 contentTick++', after !== null && /this\.contentTick\+\+/.test(after[0]));
ok('在 repaginate 之后', after !== null
  && after[0].indexOf('this.repaginate') < after[0].indexOf('this.contentTick++'));

console.log('\n== 2. ForEach key 口径 ==');
ok('key 用 chapterIndex*1000 + contentTick',
  /chapterIndex \* 1000 \+ this\.contentTick/.test(src));

console.log('\n== 3. 所有换章入口都经 afterChapterLoaded ==');
// 目录点击、进度条跳、确认跳、跨设备续读、上一章/下一章、朗读切章
const calls = (src.match(/afterChapterLoaded\(\)/g) || []).length;
ok(`调用点数量 >= 9（实测 ${calls}）`, calls >= 9);
// pickChapter 里仍调用（没被误删）
const pick = src.match(/private async pickChapter[\s\S]*?\n  \}/);
ok('目录 pickChapter 调 afterChapterLoaded', pick !== null && pick[0].includes('afterChapterLoaded()'));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
