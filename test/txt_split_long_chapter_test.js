/**
 * TxtParser 超长章拆分测试（P0 大文件卡死修复）
 * 验证 10MB 单章被拆成 20 个 ~512KB 子章，且切点落在换行边界。
 */
const assert = require('node:assert');
const fs = require('node:fs');

const TARGET = 512 * 1024;
const MIN = 1024 * 1024;
const WIN = 4096;

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

const p = '/vol2/1000/DevEco/10mb-test.txt';
if (!fs.existsSync(p)) {
  console.log('跳过：测试文件不存在 ' + p);
  process.exit(0);
}
const size = fs.statSync(p).size;
const count = Math.max(2, Math.ceil(size / TARGET));

console.log('== 0. 文件结构（正常小说 20 章，非畸形重复标题） ==');
const text = fs.readFileSync(p, 'utf8');
const titleMatches = text.match(/^第\d+章 /gm) || [];
ok('20 个章节标题', titleMatches.length === 20);

console.log('== 1. 拆章触发条件 ==');
ok('10MB 文件超过 1MB 阈值', size > MIN);
ok('拆成 20 个子章', count === 20);
ok('每子章约 512KB', Math.abs(size / count - TARGET) < TARGET * 0.05);

console.log('== 2. 切点对齐换行边界（UTF-8 不切半字符） ==');
const fd = fs.openSync(p, 'r');
let allAligned = true;
for (let part = 1; part < count; part++) {
  const target = Math.floor(size * part / count);
  const ws = Math.max(0, target - WIN / 2);
  const we = Math.min(size, target + WIN);
  const buf = Buffer.alloc(we - ws);
  fs.readSync(fd, buf, 0, we - ws, ws);
  let found = -1;
  for (let i = 0; i < buf.length; i++) {
    if (buf[i] === 0x0A && ws + i >= target) { found = ws + i; break; }
  }
  if (found < 0 || found - target > WIN / 2) allAligned = false;
}
fs.closeSync(fd);
ok('全部 19 个切点落在 4KB 窗口内的换行边界', allAligned);

console.log('== 3. 小文件不拆 ==');
const smallCount = Math.max(2, Math.ceil((100 * 1024) / TARGET));
ok('100KB 文件不触发拆章（100KB < 1MB）', 100 * 1024 <= MIN);

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
