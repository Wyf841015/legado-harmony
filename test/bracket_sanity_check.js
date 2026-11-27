
'use strict';
const fs = require('fs');

function stripNoise(s) {
  let out = '';
  let i = 0;
  while (i < s.length) {
    const c = s[i];
    if (c === '/' && s[i + 1] === '/') { while (i < s.length && s[i] !== '\n') i++; continue; }
    if (c === '/' && s[i + 1] === '*') { i += 2; while (i < s.length && !(s[i] === '*' && s[i + 1] === '/')) i++; i += 2; continue; }
    if (c === '"' || c === "'" || c === '`') {
      const q = c; out += c; i++;
      while (i < s.length) {
        if (s[i] === '\\') { out += s[i] + s[i + 1]; i += 2; continue; }
        if (s[i] === q) { out += q; i++; break; }
        if (q !== '`' && s[i] === '\n') break; // 未闭合的单/双引号：停在换行
        out += s[i]; i++;
      }
      continue;
    }
    out += c; i++;
  }
  return out;
}

function check(file) {
  const src = stripNoise(fs.readFileSync(file, 'utf8'));
  const stack = [];
  const pairs = { '}': '{', ')': '(', ']': '[' };
  let line = 1;
  let bad = null;
  for (let i = 0; i < src.length; i++) {
    const c = src[i];
    if (c === '\n') { line++; continue; }
    if (c === '{' || c === '(' || c === '[') stack.push({ c, line });
    else if (c === '}' || c === ')' || c === ']') {
      const top = stack.pop();
      if (!top || top.c !== pairs[c]) { bad = `第 ${line} 行遇到 ${c}，与第 ${top ? top.line + ' 行的 ' + top.c : '（空栈）'} 不匹配`; break; }
    }
  }
  if (!bad && stack.length > 0) {
    const top = stack[stack.length - 1];
    bad = `文件结束时还有未闭合的 ${top.c}（第 ${top.line} 行开始，共 ${stack.length} 层）`;
  }
  return bad;
}

let fail = 0;
for (const f of process.argv.slice(2)) {
  const bad = check(f);
  if (bad) { fail++; console.log(`✗ ${f}\n   ${bad}`); }
  else console.log(`✓ ${f}`);
}
process.exit(fail === 0 ? 0 : 1);
