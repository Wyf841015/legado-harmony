#!/usr/bin/env node
/**
 * 静态「导出但无人调用」扫描。
 *
 * 用途：找出「能力写好了、装配/调用没接」的缺口。这类问题编译能过、单测能过，
 * 只有用户实际操作才会暴露（典型例子：setSourceCache 定义了但从未被调用，
 * 导致书源登录态一重启就丢）。
 *
 * 用法：
 *   node tools/dead-code-scan.js              # 只列「完全无引用」，这是重点
 *   node tools/dead-code-scan.js --all        # 连同「仅本文件内引用」一起列
 *   node tools/dead-code-scan.js --module=core # 只看某个顶层目录
 *
 * 已知误报类别（看到不用管，也可按需往 IGNORE_PREFIXES 里加）：
 *   · theme/HmosTokens.ets、theme/ThemeTokens.ets 的设计令牌：export 给未来用是
 *     正常的，删了会破坏设计系统。
 *   · core 下各实体的 *_TABLE / *_STATUS_* / *_TYPE_* 领域常量：对齐上游枚举完整性。
 *   · service/AppLogger 的 isVerboseLogEnabled 这类「便利读取器」：真正的判定在
 *     模块内部直接读私有变量，读取器没人用属正常。
 *   · 只在 test/ 里被调用的纯函数：属于「纯函数先写好、调用方还没接」，
 *     要用 --all 才看得到，接线前得先确认是否真需要。
 *
 * 判据说明：ArkTS 没有字符串反射/动态 import 的等价能力，所以「grep 不到引用」
 * 基本可信。唯一例外是页面组件由 main_pages.json 路由注册（但那是 struct，
 * 不在本脚本的 export class/function 统计范围内）。
 */

const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const SRC = path.join(ROOT, 'entry/src/main/ets');
const TEST = path.join(ROOT, 'test');

const args = process.argv.slice(2);
const showAll = args.includes('--all');
const moduleFilter = (() => {
  const hit = args.find((a) => a.startsWith('--module='));
  return hit === undefined ? null : hit.slice('--module='.length);
})();

/** 这些前缀的 export 属于设计令牌/领域常量，无引用是正常设计，默认不报 */
const IGNORE_NAME_PREFIXES = [
  'HMOS_', 'MD3_', 'ARGB_',
];

function walkEts(dir, out) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      walkEts(full, out);
    } else if (entry.name.endsWith('.ets')) {
      out.push(full);
    }
  }
}

const PATTERNS = [
  ['fn', /^export\s+(?:async\s+)?function\s+([A-Za-z_$][\w$]*)/],
  ['class', /^export\s+(?:default\s+)?(?:abstract\s+)?class\s+([A-Za-z_$][\w$]*)/],
  ['const', /^export\s+(?:const|let)\s+([A-Za-z_$][\w$]*)/],
  ['enum', /^export\s+enum\s+([A-Za-z_$][\w$]*)/],
  ['iface', /^export\s+interface\s+([A-Za-z_$][\w$]*)/],
];

const files = [];
walkEts(SRC, files);

// 1) 收集 export 声明
const decls = [];
for (const file of files) {
  const lines = fs.readFileSync(file, 'utf8').split('\n');
  for (let i = 0; i < lines.length; i++) {
    for (const [kind, pat] of PATTERNS) {
      const m = PATTERNS_MATCH(pat, lines[i]);
      if (m !== null) {
        decls.push({ name: m, kind, file, line: i + 1 });
      }
    }
  }
}

function PATTERNS_MATCH(pat, line) {
  const m = pat.exec(line);
  return m === null ? null : m[1];
}

// 2) 建「名字 → 出现位置」索引（一次遍历，避免 N×M 次 grep）
const occurrences = new Map();
const IDENT = /\b[A-Za-z_$][\w$]*\b/g;
for (const file of files) {
  const lines = fs.readFileSync(file, 'utf8').split('\n');
  for (let i = 0; i < lines.length; i++) {
    let m;
    IDENT.lastIndex = 0;
    while ((m = IDENT.exec(lines[i])) !== null) {
      const name = m[0];
      let list = occurrences.get(name);
      if (list === undefined) {
        list = [];
        occurrences.set(name, list);
      }
      list.push({ file, line: i + 1 });
    }
  }
}

// 3) 测试目录全文（判断纯函数是否至少有单测）
let testText = '';
(function walkTest(dir) {
  if (!fs.existsSync(dir)) {
    return;
  }
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      walkTest(full);
    } else if (entry.name.endsWith('.js')) {
      testText += fs.readFileSync(full, 'utf8');
    }
  }
})(TEST);

// 4) 分类
const noRef = [];
const selfOnly = [];
for (const d of decls) {
  if (moduleFilter !== null) {
    const rel = path.relative(SRC, d.file);
    if (!rel.startsWith(moduleFilter)) {
      continue;
    }
  }
  if (IGNORE_NAME_PREFIXES.some((p) => d.name.startsWith(p))) {
    continue;
  }
  const spots = occurrences.get(d.name) || [];
  const others = spots.filter((s) => !(s.file === d.file && s.line === d.line));
  const inTest = new RegExp(`\\b${d.name.replace(/[$]/g, '\\$')}\\b`).test(testText);
  const rel = path.relative(ROOT, d.file);
  if (others.length === 0) {
    noRef.push({ ...d, rel, inTest });
  } else if (others.every((s) => s.file === d.file)) {
    selfOnly.push({ ...d, rel, count: others.length, inTest });
  }
}

function printGroup(title, rows, withTestFlag) {
  console.log(`\n${title}（${rows.length} 项）`);
  if (rows.length === 0) {
    console.log('  （无）');
    return;
  }
  rows.sort((a, b) => (a.rel + a.line).localeCompare(b.rel + b.line));
  for (const r of rows) {
    const testMark = withTestFlag ? (r.inTest ? ' [仅测试引用]' : '') : '';
    console.log(`  [${r.kind}] ${r.rel}:${r.line}  ${r.name}${testMark}`);
  }
}

printGroup('A. 完全无引用（重点：可能是未装配的能力）', noRef, true);
if (showAll) {
  printGroup('B. 仅本文件内引用（多数是模块私有常量，正常）', selfOnly, false);
}

console.log('\n说明：A 类里 design token（HMOS_/MD3_/ARGB_）已按前缀过滤。');
console.log('判定是否为真缺口，须回到代码看「该能力是否应有调用方」，不要只看本报告就动手。');
