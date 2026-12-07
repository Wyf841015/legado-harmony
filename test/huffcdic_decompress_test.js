/**
 * HuffcdicDecompressor 恒等映射测试。
 * .ets 不能直接 require，用 tsc 编译到临时目录再跑。
 * 构造 HUFF 表让每个 8-bit 码映射到字典里同值单字节，验证解压输出 == 输入。
 */
const assert = require('node:assert');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const cp = require('node:child_process');

const ROOT = path.resolve(__dirname, '..');
const src = path.join(ROOT, 'entry/src/main/ets/book/HuffcdicDecompressor.ets');
const tsc = '/home/admin/.hermes/hermes-agent/node_modules/.bin/tsc';
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'huff-'));
const tsFile = path.join(tmp, 'HuffcdicDecompressor.ts');
const outDir = path.join(tmp, 'out');
fs.copyFileSync(src, tsFile);
const r = cp.spawnSync(tsc, [tsFile, '--target', 'es2020', '--module', 'commonjs', '--outDir', outDir],
  { encoding: 'utf8' });
assert.strictEqual(r.status, 0, 'tsc 编译失败: ' + r.stdout + r.stderr);
const { HuffcdicDecompressor } = require(path.join(outDir, 'HuffcdicDecompressor.js'));

function w16(a, o, v) { a[o] = (v >>> 8) & 255; a[o + 1] = v & 255; }
function w32(a, o, v) { a[o] = (v >>> 24) & 255; a[o + 1] = (v >>> 16) & 255; a[o + 2] = (v >>> 8) & 255; a[o + 3] = v & 255; }

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

// HUFF 记录：offset1=16, table1 在 16; offset2=1040, min/max 表在 1040（bit7=1 用不到）
const huff = new Uint8Array(1040 + 32 * 8);
huff[0] = 0x48; huff[1] = 0x55; huff[2] = 0x46; huff[3] = 0x46; // HUFF
w32(huff, 8, 16); w32(huff, 12, 1040);
// table1[j]: 索引 j=输入字节高8位; t1hi=2j 使 index=j; codelen=8; bit7=1
for (let j = 0; j < 256; j++) w32(huff, 16 + j * 4, ((2 * j) << 8 | 0x88) >>> 0);

// CDIC 字典：1 条记录，256 entry，每个单字节 = 自身
const dataStart = 16 + 256 * 2; // 528
const cdic = new Uint8Array(dataStart + 256 * 4);
cdic[0] = 0x43; cdic[1] = 0x44; cdic[2] = 0x49; cdic[3] = 0x43; // CDIC
w32(cdic, 4, dataStart); w32(cdic, 8, 256); w32(cdic, 12, 8);
for (let j = 0; j < 256; j++) {
  const at = dataStart + 512 + j * 4;
  w16(cdic, at, 0x8001);   // len=1, decompressed=true
  cdic[at + 2] = j;        // data = 单字节 j
  w16(cdic, dataStart + j * 2, at); // offset 表
}

console.log('== 1. 恒等映射（8 字节） ==');
const d = new HuffcdicDecompressor(huff, [cdic]);
const input = new Uint8Array([0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48]);
const out = d.decompress(input);
ok('输出 == 输入', Array.from(out).join(',') === Array.from(input).join(','));

console.log('== 2. 长输入（跨 4 字节字边界） ==');
const longInput = new Uint8Array(64);
for (let i = 0; i < longInput.length; i++) longInput[i] = i;
const d2 = new HuffcdicDecompressor(huff, [cdic]);
const longOut = d2.decompress(longInput);
ok('64 字节全部正确', Array.from(longOut).join(',') === Array.from(longInput).join(','));

console.log('== 3. 无效 HUFF 记录抛错 ==');
try {
  new HuffcdicDecompressor(new Uint8Array([1, 2, 3, 4]), []);
  ok('无效 HUFF 抛错', false);
} catch (e) {
  ok('无效 HUFF 抛错', e.message.indexOf('Invalid HUFF') >= 0);
}

fs.rmSync(tmp, { recursive: true, force: true });
console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
