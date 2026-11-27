
'use strict';
/**
 * build() 内的「组件属性名」静态检查（补 .compiler 的盲区）
 *
 * check.js 会把 build() 体整个清空，所以 `Text(...).fontSize('字符串')`、
 * `LoadingView({ colour: … })` 这类错误在类型检查里彻底看不见。
 * 这个脚本只做一件可控的事：把页面里 ui/ 组件的调用参数名，与组件声明的字段名对表，
 * 属性名对不上就直接报出来（属性名拼错在真机上表现为「样式/文案不生效」，最难查）。
 *
 * 用法： node test/build_props_check.js <页面.ets...>
 */
const fs = require('fs');
const path = require('path');

const ETS = path.resolve(__dirname, '../entry/src/main/ets');

function stripNoise(s) {
  let out = '';
  let i = 0;
  while (i < s.length) {
    const c = s[i];
    if (c === '/' && s[i + 1] === '/') { while (i < s.length && s[i] !== '\n') i++; continue; }
    if (c === '/' && s[i + 1] === '*') { i += 2; while (i < s.length && !(s[i] === '*' && s[i + 1] === '/')) i++; i += 2; continue; }
    if (c === '"' || c === "'" || c === '`') {
      const q = c; out += '""'; i++;
      while (i < s.length) {
        if (s[i] === '\\') { i += 2; continue; }
        if (s[i] === q) { i++; break; }
        i++;
      }
      continue;
    }
    out += c; i++;
  }
  return out;
}

/** 收集 ui/ 下各 struct 的字段名 */
function collectStructFields(dir) {
  const map = new Map();
  for (const name of fs.readdirSync(dir)) {
    if (!name.endsWith('.ets')) continue;
    const src = stripNoise(fs.readFileSync(path.join(dir, name), 'utf8'));
    const re = /export\s+struct\s+([A-Za-z_$][\w$]*)/g;
    let m;
    while ((m = re.exec(src)) !== null) {
      const open = src.indexOf('{', m.index);
      let depth = 0;
      let end = open;
      for (let i = open; i < src.length; i++) {
        if (src[i] === '{') depth++;
        else if (src[i] === '}') { depth--; if (depth === 0) { end = i; break; } }
      }
      const body = src.substring(open + 1, end);
      const fields = new Set();
      const fRe = /(?:@\w+(?:\([^)]*\))?\s+)*(?:private\s+|public\s+|protected\s+)?([A-Za-z_$][\w$]*)\??\s*[:(]/g;
      let f;
      // 只看「类字段」行：缩进 2 空格、不在方法体内
      const lines = body.split('\n');
      for (const line of lines) {
        const t = line.trim();
        if (!/^(?:@\w+(?:\([^)]*\))?\s+)*[A-Za-z_$][\w$]*\??\s*:/.test(t)) continue;
        const mm = t.match(/^(?:@\w+(?:\([^)]*\))?\s+)*([A-Za-z_$][\w$]*)\??\s*:/);
        if (mm) fields.add(mm[1]);
      }
      map.set(m[1], fields);
    }
  }
  return map;
}

/** 取 `Name({ ... })` 里第一层的 key: 名 */
function topLevelKeys(body) {
  const keys = [];
  let depth = 0;
  let i = 0;
  let expectKey = true;
  while (i < body.length) {
    const c = body[i];
    if (c === '{' || c === '(' || c === '[') { depth++; i++; continue; }
    if (c === '}' || c === ')' || c === ']') { depth--; i++; continue; }
    if (depth === 0 && /[A-Za-z_$]/.test(c) && expectKey) {
      const m = /^([A-Za-z_$][\w$]*)\s*(?::|\(|,)/.exec(body.substring(i));
      if (m) {
        keys.push(m[1]);
        // 跳过整个属性值（到同层的逗号为止）
        let j = i + m[0].length;
        let d = 0;
        while (j < body.length) {
          const cj = body[j];
          if (cj === '{' || cj === '(' || cj === '[') d++;
          else if (cj === '}' || cj === ')' || cj === ']') { if (d === 0) break; d--; }
          else if (cj === ',' && d === 0) break;
          j++;
        }
        i = j;
        if (body[i] === ',') { i++; }
        continue;
      }
    }
    i++;
  }
  return keys;
}

const structs = collectStructFields(path.join(ETS, 'ui'));
let problems = 0;
let sites = 0;
let keysSeen = 0;

for (const file of process.argv.slice(2)) {
  const src = stripNoise(fs.readFileSync(file, 'utf8'));
  for (const [name, fields] of structs) {
    const re = new RegExp('\\b' + name + '\\s*\\(\\s*\\{', 'g');
    let m;
    while ((m = re.exec(src)) !== null) {
      const open = src.indexOf('{', m.index + name.length);
      let depth = 0;
      let end = open;
      for (let i = open; i < src.length; i++) {
        if (src[i] === '{') depth++;
        else if (src[i] === '}') { depth--; if (depth === 0) { end = i; break; } }
      }
      const body = src.substring(open + 1, end);
      const keys = topLevelKeys(body);
      sites++;
      keysSeen += keys.length;
      for (const k of keys) {
        // @Builder 里透传的 `onChange: (text) => …` 之类也算 key，必须是已声明字段
        if (!fields.has(k)) {
          problems++;
          console.log(`✗ ${path.basename(file)}: ${name}({ ${k}: … }) —— ${name} 没有字段 ${k}`);
        }
      }
    }
  }
}

console.log(`  检查了 ${sites} 处组件调用 / ${keysSeen} 个属性名`);
console.log(problems === 0 ? '✓ 组件属性名全部匹配' : `✗ ${problems} 处属性名不匹配`);
process.exit(problems === 0 ? 0 : 1);
