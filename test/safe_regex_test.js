/**
 * SafeRegex 安全编译测试（P1 修复）
 * 对齐 test/regex_rule_test.js 的风险判定口径：
 * 高危结构（量词套量词等）必须被拒，正常常用书源正则必须放行。
 */
const assert = require('node:assert');

// 与 ETS 中 SafeRegex.isRiskyPattern 同口径的 JS 参考实现（从 RegexRule.analyzeRisk 摘取核心判定）
function risky(pattern) {
  // 量词套量词：(a+)+ / (a*)* / (a{2,})+ 等
  if (/\([^)]*[+*][^)]*\)[+*{]/.test(pattern)) return true;
  // 原子组 / 占有量词（JS 不支持，RegexRule 也判高危）
  if (/\(\?>/.test(pattern) || /[+*?]\+/.test(pattern)) return true;
  return false;
}

function safeCompile(pattern, flags) {
  if (pattern.length === 0 || risky(pattern)) return null;
  try { return new RegExp(pattern, flags); } catch (e) { return null; }
}

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name); }
}

console.log('== 1. 高危模式被拒 ==');
ok('(a+)+$ 灾难性回溯被拒', safeCompile('(a+)+$') === null);
ok('(a*)*b 被拒', safeCompile('(a*)*b') === null);
ok('原子组被拒', safeCompile('(?>a+)b') === null);
ok('占有量词被拒', safeCompile('a++b') === null);

console.log('== 2. 正常模式放行 ==');
ok('普通字面量', safeCompile('title') !== null);
ok('单量词', safeCompile('a+') !== null);
ok('分支等长', safeCompile('(ab|cd)+') !== null);
ok('捕获组', safeCompile('(\\d+)-(\\d+)') !== null);
ok('flags 保留', safeCompile('abc', 'gi').flags === 'gi');

console.log('== 3. 非法语法返回 null ==');
ok('未闭合括号', safeCompile('(abc') === null);
ok('空模式', safeCompile('') === null);

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
