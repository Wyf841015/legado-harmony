#!/usr/bin/env node
/**
 * 全量测试入口 —— 跑 test/*_test.js 并输出可信基线。
 *
 * 用法：
 *   node test/run-all.js              # 跑全部，打印汇总
 *   node test/run-all.js --quiet      # 只打印汇总与失败项
 *   node test/run-all.js --only=xxx   # 只跑文件名含 xxx 的
 *
 * 为什么要有这个脚本（而不是一行 shell for 循环）：
 *
 *   这套测试此前用 `for f in *_test.js; do ... done` 统计，判据是
 *   `[ "$F" = "0" ] || [ -z "$R" ]` —— 即**输出解析不出来也算通过**（fail-open）。
 *   而各测试文件的汇总行格式并不统一，实测至少有三种：
 *
 *       123 通过 / 0 失败
 *       通过 86 / 失败 0
 *       264 条通过 / 0 条失败
 *
 *   只匹配第一种的脚本会把另外一批当成「通过」，于是基线数字虚高；
 *   一旦其中真有失败，接手人会把它当成自己引入的回归。
 *
 *   本脚本的判据是 **fail-closed**：
 *   四种已知格式都解析；
 *     · 解析不出来的文件 → 记为 UNPARSED，**并使整体退出码非 0**；
 *     · 超时 / 崩溃 / 非 0 退出 → 记为 FAIL。
 *
 *   换句话说：只有「每个文件都明确报告了 0 失败」才算通过，
 *   「没看懂输出」永远不算通过。
 */
'use strict';

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const TEST_DIR = __dirname;
const TIMEOUT_MS = 120000;

const argv = process.argv.slice(2);
const quiet = argv.includes('--quiet');
const onlyArg = argv.find((a) => a.startsWith('--only='));
const only = onlyArg ? onlyArg.slice('--only='.length) : '';

/**
 * 从测试输出里抽出「通过 / 失败」两个数。
 *
 * 必须覆盖全部已知格式 —— 新增测试文件请沿用其中一种，
 * 否则会被本脚本判成 UNPARSED（这是刻意的，宁可报错也不要静默放过）。
 *
 * 注意第 4 种 `通过 32/32` 的口径与前面不同：斜杠后是**总数**不是失败数，
 * 所以要单独换算成「通过 / 总数-通过」。这条正则必须放在最后，
 * 否则会把 `通过 86 / 失败 0` 之类先截走。
 */
function parseCounts(out) {
  /** @type {Array<{re: RegExp, map: (m: RegExpMatchArray) => {passed: number, failed: number}}>} */
  const patterns = [
    // 123 通过 / 0 失败
    { re: /(\d+)\s*通过\s*\/\s*(\d+)\s*失败/,
      map: (m) => ({ passed: Number(m[1]), failed: Number(m[2]) }) },
    // 通过 86 / 失败 0
    { re: /通过\s*(\d+)\s*\/\s*失败\s*(\d+)/,
      map: (m) => ({ passed: Number(m[1]), failed: Number(m[2]) }) },
    // 264 条通过 / 0 条失败
    { re: /(\d+)\s*条通过\s*\/\s*(\d+)\s*条失败/,
      map: (m) => ({ passed: Number(m[1]), failed: Number(m[2]) }) },
    // 通过 53，失败 0（新测试统一格式，中文/英文逗号）
    { re: /通过\s*(\d+)[，,]\s*失败\s*(\d+)/,
      map: (m) => ({ passed: Number(m[1]), failed: Number(m[2]) }) },
    // 通过 32/32（斜杠后是总数）
    { re: /通过\s*(\d+)\s*\/\s*(\d+)(?!\s*条?\s*失败)/,
      map: (m) => ({ passed: Number(m[1]), failed: Math.max(0, Number(m[2]) - Number(m[1])) }) },
  ];
  for (const p of patterns) {
    // 取最后一处匹配：有的文件会先打进度、最后打汇总
    const all = [...out.matchAll(new RegExp(p.re.source, 'g'))];
    if (all.length > 0) {
      const m = all[all.length - 1];
      return p.map(m);
    }
  }
  return null;
}

function main() {
  const files = fs.readdirSync(TEST_DIR)
    .filter((f) => f.endsWith('_test.js'))
    .filter((f) => (only.length === 0 ? true : f.indexOf(only) >= 0))
    .sort();

  if (files.length === 0) {
    console.error('没有匹配到测试文件');
    process.exit(2);
  }

  const rows = [];
  let totalPassed = 0;
  let totalFailed = 0;

  for (const f of files) {
    const started = Date.now();
    const r = spawnSync(process.execPath, [path.join(TEST_DIR, f)], {
      encoding: 'utf8',
      timeout: TIMEOUT_MS,
      maxBuffer: 32 * 1024 * 1024,
    });
    const ms = Date.now() - started;
    const out = `${r.stdout || ''}${r.stderr || ''}`;
    const counts = parseCounts(out);

    let status;
    let passed = 0;
    let failed = 0;

    if (r.error && r.error.code === 'ETIMEDOUT') {
      status = 'TIMEOUT';
      failed = 1;
    } else if (r.status !== 0) {
      status = 'EXIT' + `${r.status}`;
      failed = 1;
    } else if (counts === null) {
      // fail-closed：看不懂输出 = 不算通过
      status = 'UNPARSED';
      failed = 1;
    } else {
      passed = counts.passed;
      failed = counts.failed;
      status = failed === 0 ? 'PASS' : 'FAIL';
    }

    totalPassed += passed;
    totalFailed += failed;
    rows.push({ file: f, status, passed, failed, ms });

    if (!quiet || status !== 'PASS') {
      const tail = status === 'PASS' ? '' : `  ← ${status}`;
      console.log(
        `${status === 'PASS' ? '✓' : '✗'} ${f.padEnd(42)} ${String(passed).padStart(5)} 通过` +
        ` / ${String(failed).padStart(3)} 失败  (${ms}ms)${tail}`
      );
      if (status === 'UNPARSED' || status.startsWith('EXIT')) {
        // 把末尾几行打出来，方便定位崩溃/解析问题
        const lines = out.trim().split('\n').slice(-6).join(' | ');
        console.log(`    输出末尾: ${lines.slice(0, 400)}`);
      }
    }
  }

  const bad = rows.filter((r) => r.status !== 'PASS');
  console.log('');
  console.log('─'.repeat(72));
  console.log(`文件数: ${rows.length}  断言: ${totalPassed} 通过 / ${totalFailed} 失败`);
  if (bad.length === 0) {
    console.log('结论: 全部通过（每个文件都明确报告了 0 失败）');
  } else {
    console.log(`结论: ${bad.length} 个文件未通过`);
    for (const b of bad) {
      console.log(`  · ${b.file}  ${b.status}`);
    }
  }
  console.log('─'.repeat(72));

  // fail-closed：任何非 PASS 都让整体失败
  process.exit(bad.length === 0 ? 0 : 1);
}

main();
