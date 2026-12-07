/**
 * 拆分后进度迁移映射测试
 * 旧目录 1 章（全文 10MB）→ 拆成 20 子章，旧进度按字符比例映射到新章。
 */
let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

const TOTAL = 10 * 1024 * 1024;
const TARGET = 512 * 1024;
const COUNT = Math.max(2, Math.ceil(TOTAL / TARGET)); // 20
const BPC = 3; // UTF-8 中文
const oldChars = Math.floor(TOTAL / BPC);

// 模拟 splitLongChapters 的字节区间
const chapters = [];
for (let i = 0; i < COUNT; i++) {
  chapters.push({ start: Math.floor(TOTAL * i / COUNT), end: Math.floor(TOTAL * (i + 1) / COUNT) });
}
// 模拟 openBook 的迁移算法
function migrate(oldPos) {
  const ratio = Math.max(0, Math.min(1, oldPos / oldChars));
  const targetByte = 0 + ratio * TOTAL;
  // 与真代码一致：targetByte 等于最后一章 end 时显式钳到最后一章
  let idx = targetByte >= chapters[COUNT - 1].end ? COUNT - 1 : 0;
  for (let k = 0; k < chapters.length; k++) {
    if (targetByte >= chapters[k].start && targetByte < chapters[k].end) { idx = k; break; }
  }
  const sub = chapters[idx];
  const subBytes = sub.end - sub.start;
  const newPos = Math.floor(((targetByte - sub.start) / subBytes) * (subBytes / BPC));
  return { idx, newPos };
}

console.log('== 1. 开头位置 ==');
let r = migrate(0);
ok('旧 pos=0 → 新章 0 开头', r.idx === 0 && r.newPos === 0);

console.log('== 2. 中间位置 ==');
r = migrate(Math.floor(oldChars * 0.57));
ok('旧 pos=57% → 新章 11（0-based）', r.idx === 11);
ok('段内位置在章中间(±20%)', Math.abs(r.newPos / (TARGET / BPC) - 0.4) < 0.2);

console.log('== 3. 接近末尾 ==');
r = migrate(Math.floor(oldChars * 0.95));
ok('旧 pos=95% → 新章 18（0-based）', r.idx === 18);
ok('段内位置在 95% 附近(±10%)', Math.abs(r.newPos / (TARGET / BPC) - 0.95) < 0.1);

console.log('== 4. 边界不越界 ==');
ok('超大 pos 被夹到最后一章', migrate(oldChars * 2).idx === COUNT - 1);
ok('负数 pos 被夹到章 0', migrate(-100).idx === 0);

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
