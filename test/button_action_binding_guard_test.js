/**
 * 全应用按钮动作绑定守卫（2026-12-30）。
 *
 * 背景：顶栏全图标化改造（f363431 / 5e192c2）后，书架页顶栏「搜索」按钮在
 * Stack → HIconButton 迁移时丢失了 onTap，点击无任何反应。本守卫把「每个按钮
 * 必须绑定有效动作」固化为静态检查，防止再次回归。
 *
 * 守卫范围：
 *   1. HIconButton：非 menuTrigger 必须带非空 onTap；menuTrigger 必须位于 DropDownMenu 触发块内
 *   2. AppButton / AppChip：必须带非空 onTap（不得误写 onClick）
 *   3. HTextAction：页面层 0 调用
 *   4. DropDownMenu：动作模式每项 action 非空；筛选模式 onSelect 非空
 *   5. 手写 Button(...)：链式属性必须带 onClick / bindMenu，且 onClick 非空
 *   6. .onClick / onTap / 空箭头回调：不得为空实现（仅允许源码带「吞掉」标记的弹层防穿透）
 *   7. AppListItem：带 showArrow 的行必须绑定 onItemClick，且不得为空
 *   8. 按钮回调不得引用空方法体
 *   9. 回归锚点：书架页顶栏「搜索」按钮绑定 toggleSearch
 *
 * 只跑本文件：node test/button_action_binding_guard_test.js
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const DIRS = ['pages', 'ui', 'components'];

function skipString(code, i) {
  const q = code[i];
  if (q === "'" || q === '"') {
    i++;
    while (i < code.length) {
      if (code[i] === '\\') { i += 2; continue; }
      if (code[i] === q) return i + 1;
      i++;
    }
    return i;
  }
  i++;
  while (i < code.length) {
    if (code[i] === '\\') { i += 2; continue; }
    if (code[i] === '`') return i + 1;
    if (code[i] === '$' && code[i + 1] === '{') {
      const e = findMatching(code, i + 1, '{', '}');
      i = e < 0 ? code.length : e + 1;
      continue;
    }
    i++;
  }
  return i;
}

function findMatching(code, openIdx, open, close) {
  let depth = 0;
  for (let i = openIdx; i < code.length;) {
    const ch = code[i];
    if (ch === '/' && code[i + 1] === '/') {
      const nl = code.indexOf('\n', i);
      if (nl < 0) return -1;
      i = nl + 1;
      continue;
    }
    if (ch === '/' && code[i + 1] === '*') {
      const e = code.indexOf('*/', i + 2);
      if (e < 0) return -1;
      i = e + 2;
      continue;
    }
    if (ch === "'" || ch === '"' || ch === '`') {
      i = skipString(code, i);
      continue;
    }
    if (ch === open) depth++;
    else if (ch === close) {
      depth--;
      if (depth === 0) return i;
    }
    i++;
  }
  return -1;
}

/** 注释与字符串内容替换为空格（换行保留），下标与原文一致 */
function maskCode(src) {
  const out = src.split('');
  const blank = (from, to) => {
    for (let k = from; k < to && k < out.length; k++) {
      if (out[k] !== '\n') out[k] = ' ';
    }
  };
  let i = 0;
  while (i < src.length) {
    const c = src[i];
    const n = src[i + 1];
    if (c === '/' && n === '/') {
      const nl = src.indexOf('\n', i);
      const end = nl < 0 ? src.length : nl;
      blank(i, end);
      i = end;
      continue;
    }
    if (c === '/' && n === '*') {
      const e = src.indexOf('*/', i + 2);
      const end = e < 0 ? src.length : e + 2;
      blank(i, end);
      i = end;
      continue;
    }
    if (c === "'" || c === '"' || c === '`') {
      const end = skipString(src, i);
      blank(i, end);
      i = end;
      continue;
    }
    i++;
  }
  return out.join('');
}

function splitTopLevel(s) {
  const parts = [];
  let start = 0;
  let dCurly = 0, dSquare = 0, dParen = 0;
  for (let i = 0; i < s.length;) {
    const ch = s[i];
    if (ch === '/' && s[i + 1] === '/') {
      const nl = s.indexOf('\n', i);
      i = nl < 0 ? s.length : nl + 1;
      continue;
    }
    if (ch === '/' && s[i + 1] === '*') {
      const e = s.indexOf('*/', i + 2);
      i = e < 0 ? s.length : e + 2;
      continue;
    }
    if (ch === "'" || ch === '"' || ch === '`') {
      i = skipString(s, i);
      continue;
    }
    if (ch === '{') dCurly++;
    else if (ch === '}') dCurly--;
    else if (ch === '[') dSquare++;
    else if (ch === ']') dSquare--;
    else if (ch === '(') dParen++;
    else if (ch === ')') dParen--;
    else if (ch === ',' && dCurly === 0 && dSquare === 0 && dParen === 0) {
      parts.push(s.slice(start, i));
      start = i + 1;
    }
    i++;
  }
  parts.push(s.slice(start));
  return parts.map((p) => p.trim()).filter((p) => p.length > 0);
}

function topLevelColon(s) {
  let dCurly = 0, dSquare = 0, dParen = 0;
  for (let i = 0; i < s.length;) {
    const ch = s[i];
    if (ch === '/' && s[i + 1] === '/') {
      const nl = s.indexOf('\n', i);
      i = nl < 0 ? s.length : nl + 1;
      continue;
    }
    if (ch === '/' && s[i + 1] === '*') {
      const e = s.indexOf('*/', i + 2);
      i = e < 0 ? s.length : e + 2;
      continue;
    }
    if (ch === "'" || ch === '"' || ch === '`') { i = skipString(s, i); continue; }
    if (ch === '{') dCurly++;
    else if (ch === '}') dCurly--;
    else if (ch === '[') dSquare++;
    else if (ch === ']') dSquare--;
    else if (ch === '(') dParen++;
    else if (ch === ')') dParen--;
    else if (ch === ':' && dCurly === 0 && dSquare === 0 && dParen === 0) return i;
    i++;
  }
  return -1;
}

function parseFields(inner) {
  const map = {};
  for (const part of splitTopLevel(inner)) {
    const ci = topLevelColon(part);
    if (ci < 0) continue;
    const key = part.slice(0, ci).trim().replace(/^['"]|['"]$/g, '');
    const value = part.slice(ci + 1).trim();
    if (/^[A-Za-z_$][\w$]*$/.test(key)) map[key] = value;
  }
  return map;
}

function stripComments(s) {
  return s.replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/[^\n]*/g, '');
}

function isEmptyFn(v) {
  if (typeof v !== 'string') return false;
  const s = stripComments(v).trim();
  if (!s) return false;
  return /^(async\s+)?\([^)]*\)\s*(:\s*[^=]+?)?\s*=>\s*\{\s*\}$/.test(s)
    || /^(async\s+)?[A-Za-z_$][\w$]*\s*=>\s*\{\s*\}$/.test(s)
    || /^(async\s+)?function\s*[A-Za-z_$]*\s*\([^)]*\)\s*(:\s*[^=]+?)?\s*\{\s*\}$/.test(s);
}

function lineOf(src, idx) {
  let line = 1;
  for (let i = 0; i < idx && i < src.length; i++) if (src[i] === '\n') line++;
  return line;
}

const files = [];
for (const d of DIRS) {
  const dir = path.join(ETS, d);
  if (!fs.existsSync(dir)) continue;
  for (const n of fs.readdirSync(dir)) {
    if (n.endsWith('.ets')) files.push(path.join(dir, n));
  }
}
const perFile = files.map((file) => {
  const code = fs.readFileSync(file, 'utf8');
  return { file, base: path.basename(file), code, masked: maskCode(code) };
});

function extractCalls(code, masked, name) {
  const re = new RegExp('(?<![\\w.$])' + name + '\\s*\\(\\s*\\{', 'g');
  const out = [];
  let m;
  while ((m = re.exec(masked))) {
    const open = m.index + m[0].lastIndexOf('{');
    const close = findMatching(code, open, '{', '}');
    if (close < 0) continue;
    out.push({ start: m.index, open, close, inner: code.slice(open + 1, close), fields: parseFields(code.slice(open + 1, close)) });
  }
  return out;
}

// DropDownMenu 触发块范围（用于判定 menuTrigger 是否合法）
const triggerRanges = [];
for (const { file, code, masked } of perFile) {
  for (const call of extractCalls(code, masked, 'DropDownMenu')) {
    let j = call.close + 1;
    while (j < code.length && /\s/.test(masked[j])) j++;
    if (masked[j] === ')') j++;
    while (j < code.length && /\s/.test(masked[j])) j++;
    if (masked[j] === '{') {
      const end = findMatching(code, j, '{', '}');
      if (end > 0) triggerRanges.push({ file, start: j, end });
    }
  }
}
const inTriggerRange = (file, idx) => triggerRanges.some((r) => r.file === file && idx >= r.start && idx <= r.end);

/* ═══════════════════ [1] HIconButton ═══════════════════ */
console.log('\n[1] HIconButton 动作绑定（非 menuTrigger 必须有非空 onTap）');
const iconCalls = [];
const missingTap = [];
const emptyTap = [];
const badMenuTrigger = [];
const badIconProp = [];
for (const { file, base, code, masked } of perFile) {
  for (const call of extractCalls(code, masked, 'HIconButton')) {
    const f = call.fields;
    iconCalls.push({ base, call });
    const desc = f.description || f.name || '?';
    const isMenu = f.menuTrigger === 'true';
    if (!('onTap' in f)) {
      if (isMenu) {
        if (!inTriggerRange(file, call.start)) badMenuTrigger.push(`${base}:${lineOf(code, call.start)}`);
      } else {
        missingTap.push(`${base}:${lineOf(code, call.start)}(${desc})`);
      }
    } else if (isEmptyFn(f.onTap)) {
      if (!(isMenu && inTriggerRange(file, call.start))) {
        emptyTap.push(`${base}:${lineOf(code, call.start)}(${desc})`);
      }
    }
    if ('onClick' in f) badIconProp.push(`${base}:${lineOf(code, call.start)}`);
  }
}
ok(iconCalls.length >= 110, `HIconButton 调用点覆盖 ${iconCalls.length} 处（≥ 110）`);
ok(missingTap.length === 0, '所有非 menuTrigger 的 HIconButton 均绑定 onTap：' + JSON.stringify(missingTap));
ok(emptyTap.length === 0, 'HIconButton 不存在空实现 onTap：' + JSON.stringify(emptyTap));
ok(badMenuTrigger.length === 0, 'menuTrigger 均位于 DropDownMenu 触发块内：' + JSON.stringify(badMenuTrigger));
ok(badIconProp.length === 0, 'HIconButton 不误传 onClick 属性：' + JSON.stringify(badIconProp));

/* ═══════════════════ [2] AppButton / AppChip ═══════════════════ */
console.log('\n[2] AppButton / AppChip 动作绑定');
const appBtnCalls = [];
const appBtnBad = [];
const chipBad = [];
for (const { file, base, code, masked } of perFile) {
  for (const name of ['AppButton', 'AppChip']) {
    for (const call of extractCalls(code, masked, name)) {
      const f = call.fields;
      const label = f.label || '?';
      if (name === 'AppButton') appBtnCalls.push(call);
      const tag = `${base}:${lineOf(code, call.start)}(${label})`;
      if (!('onTap' in f) || isEmptyFn(f.onTap) || 'onClick' in f) {
        (name === 'AppButton' ? appBtnBad : chipBad).push(tag);
      }
    }
  }
}
ok(appBtnCalls.length >= 480, `AppButton 调用点覆盖 ${appBtnCalls.length} 处（≥ 480）`);
ok(appBtnBad.length === 0, '所有 AppButton 均绑定非空 onTap（且未误写 onClick）：' + JSON.stringify(appBtnBad.slice(0, 8)));
ok(chipBad.length === 0, '所有 AppChip 均绑定非空 onTap：' + JSON.stringify(chipBad.slice(0, 8)));

/* ═══════════════════ [3] HTextAction 清零 ═══════════════════ */
console.log('\n[3] HTextAction 残留清零');
const textActions = [];
for (const { base, code, masked } of perFile) {
  if (base === 'AppTopBar.ets') continue;
  for (const call of extractCalls(code, masked, 'HTextAction')) {
    textActions.push(`${base}:${lineOf(code, call.start)}`);
  }
}
ok(textActions.length === 0, '页面不再调用 HTextAction：' + JSON.stringify(textActions));

/* ═══════════════════ [4] DropDownMenu ═══════════════════ */
console.log('\n[4] DropDownMenu 菜单项动作完整');
const menuCalls = [];
const badActions = [];
const badSelect = [];
let actionItems = 0;
for (const { file, base, code, masked } of perFile) {
  for (const call of extractCalls(code, masked, 'DropDownMenu')) {
    menuCalls.push(call);
    const f = call.fields;
    if ('actions' in f) {
      const v = f.actions.trim();
      if (v.startsWith('[')) {
        const arrStart = call.inner.indexOf('[');
        const absStart = call.open + 1 + arrStart;
        const absEnd = findMatching(code, absStart, '[', ']');
        if (absEnd > 0) {
          const arrInner = code.slice(absStart + 1, absEnd);
          for (let i = 0; i < arrInner.length;) {
            if (arrInner[i] === '{') {
              const e = findMatching(arrInner, i, '{', '}');
              if (e < 0) break;
              const obj = parseFields(arrInner.slice(i + 1, e));
              actionItems++;
              if (!('action' in obj) || isEmptyFn(obj.action)) {
                badActions.push(`${base}:${lineOf(code, call.start)}#${obj.id || '?'}`);
              }
              i = e + 1;
              continue;
            }
            i++;
          }
        }
      }
    } else {
      if (!('onSelect' in f) || isEmptyFn(f.onSelect)) {
        badSelect.push(`${base}:${lineOf(code, call.start)}`);
      }
    }
  }
}
ok(menuCalls.length >= 14, `DropDownMenu 调用点覆盖 ${menuCalls.length} 处（≥ 14）`);
ok(actionItems >= 55, `动作菜单项覆盖 ${actionItems} 项（≥ 55）`);
ok(badActions.length === 0, '动作菜单每项 action 均非空：' + JSON.stringify(badActions));
ok(badSelect.length === 0, '筛选菜单均绑定非空 onSelect：' + JSON.stringify(badSelect));

/* ═══════════════════ [5] 手写 Button ═══════════════════ */
console.log('\n[5] 手写 Button(...) 链式点击绑定');
const rawButtons = [];
const rawBad = [];
const rawEmpty = [];
for (const { base, code, masked } of perFile) {
  const re = /(?<![\w.$])Button\s*\(/g;
  let m;
  while ((m = re.exec(masked))) {
    const before = masked.slice(Math.max(0, m.index - 30), m.index);
    if (/import\s*\{[^}]*$/.test(before)) continue;
    const openP = m.index + m[0].length - 1;
    const closeP = findMatching(code, openP, '(', ')');
    if (closeP < 0) continue;
    rawButtons.push(`${base}:${lineOf(code, m.index)}`);
    let j = closeP + 1;
    while (j < code.length && /\s/.test(masked[j])) j++;
    if (masked[j] === '{') {
      const e = findMatching(code, j, '{', '}');
      if (e > 0) j = e + 1;
    }
    let k = j;
    let hasClick = false;
    let hasMenu = false;
    let clickArgs = '';
    for (;;) {
      while (k < code.length && /\s/.test(masked[k])) k++;
      if (masked[k] !== '.') break;
      k++;
      const propStart = k;
      while (k < code.length && /[\w$]/.test(masked[k])) k++;
      const prop = masked.slice(propStart, k);
      if (masked[k] === '(') {
        const cp = findMatching(code, k, '(', ')');
        if (cp < 0) break;
        if (prop === 'onClick') { hasClick = true; clickArgs = code.slice(k + 1, cp); }
        if (prop === 'bindMenu') hasMenu = true;
        k = cp + 1;
      } else if (masked[k] === '<') {
        const gt = masked.indexOf('(', k);
        if (gt < 0) break;
        const cp = findMatching(code, gt, '(', ')');
        if (cp < 0) break;
        k = cp + 1;
      }
    }
    const tag = `${base}:${lineOf(code, m.index)}`;
    if (!hasClick && !hasMenu) rawBad.push(tag);
    else if (hasClick && isEmptyFn(clickArgs)) rawEmpty.push(tag);
  }
}
ok(rawButtons.length >= 10, `手写 Button 覆盖 ${rawButtons.length} 处（≥ 10）`);
ok(rawBad.length === 0, '手写 Button 均绑定 onClick/bindMenu：' + JSON.stringify(rawBad));
ok(rawEmpty.length === 0, '手写 Button 的 onClick 非空：' + JSON.stringify(rawEmpty));

/* ═══════════════════ [6] 空 onClick / 空箭头回调 ═══════════════════ */
console.log('\n[6] .onClick 与空箭头回调（仅允许带「吞掉」标记的防穿透）');
const emptyClicks = [];
for (const { base, code, masked } of perFile) {
  const re = /\.onClick\s*\(/g;
  let m;
  while ((m = re.exec(masked))) {
    const openP = m.index + m[0].length - 1;
    const closeP = findMatching(code, openP, '(', ')');
    if (closeP < 0) continue;
    if (!isEmptyFn(code.slice(openP + 1, closeP))) continue;
    const ctx = code.slice(Math.max(0, m.index - 260), m.index);
    if (/吞掉/.test(ctx)) continue;
    emptyClicks.push(`${base}:${lineOf(code, m.index)}`);
  }
}
ok(emptyClicks.length === 0, '.onClick 不存在未标记的空实现：' + JSON.stringify(emptyClicks));

const emptyTapFields = [];
const tapFieldRe = /\bonTap\s*:\s*(?:\([^)]*\)\s*(?::\s*[^=]+?)?\s*=>\s*\{\s*\}|[A-Za-z_$][\w$]*\s*=>\s*\{\s*\})/g;
for (const { file, base, code, masked } of perFile) {
  if (!file.includes(`${path.sep}pages${path.sep}`)) continue;
  let m;
  while ((m = tapFieldRe.exec(code))) {
    if (inTriggerRange(file, m.index)) continue;
    emptyTapFields.push(`${base}:${lineOf(code, m.index)}`);
  }
}
ok(emptyTapFields.length === 0, '页面 onTap 属性不存在空实现：' + JSON.stringify(emptyTapFields));

// 按钮包装 Builder 的实参不得传空箭头（如 this.topIconButton('list', '目录', true, () => {})）
const WRAPPERS = ['topIconButton', 'menuRow', 'menuItem', 'batchBtn', 'actionChip', 'choiceChip'];
const emptyWrapperArgs = [];
const emptyArrowInArgs = /\(\)\s*(:\s*[A-Za-z<>|\[\]]+\s*)?=>\s*\{\s*\}/;
for (const { base, code, masked } of perFile) {
  for (const w of WRAPPERS) {
    const re = new RegExp('this\\.' + w + '\\s*\\(', 'g');
    let m;
    while ((m = re.exec(masked))) {
      const openP = m.index + m[0].length - 1;
      const closeP = findMatching(code, openP, '(', ')');
      if (closeP < 0) continue;
      if (emptyArrowInArgs.test(code.slice(openP + 1, closeP))) {
        emptyWrapperArgs.push(`${base}:${lineOf(code, m.index)}#${w}`);
      }
    }
  }
}
ok(emptyWrapperArgs.length === 0, '按钮包装 Builder 实参不传空动作：' + JSON.stringify(emptyWrapperArgs));

/* ═══════════════════ [7] AppListItem ═══════════════════ */
console.log('\n[7] AppListItem 可点击行绑定');
const listItems = [];
const listBad = [];
for (const { base, code, masked } of perFile) {
  for (const name of ['AppListItem', 'ListItem', 'MdListItem']) {
    for (const call of extractCalls(code, masked, name)) {
      const f = call.fields;
      if (!('title' in f)) continue;
      listItems.push(call);
      if ('onItemClick' in f && isEmptyFn(f.onItemClick)) {
        listBad.push(`${base}:${lineOf(code, call.start)}(${f.title})`);
      } else if (!('onItemClick' in f) && f.showArrow === 'true') {
        listBad.push(`${base}:${lineOf(code, call.start)}(${f.title}) 带箭头缺 onItemClick`);
      }
    }
  }
}
ok(listItems.length >= 60, `AppListItem 调用点覆盖 ${listItems.length} 处（≥ 60）`);
ok(listBad.length === 0, '可点击列表行均绑定非空 onItemClick：' + JSON.stringify(listBad));

/* ═══════════════════ [8] 空方法引用 ═══════════════════ */
console.log('\n[8] 按钮回调不引用空方法体');
const emptyRefs = [];
for (const { file, base, code, masked } of perFile) {
  const methodRe = /(?:^|\n)[ \t]*(?:private\s+|public\s+|protected\s+)?(?:async\s+)?([A-Za-z_$][\w$]*)\s*\([^)]*\)\s*(?::\s*[^{]+?)?\s*\{/g;
  let m;
  while ((m = methodRe.exec(masked))) {
    const name = m[1];
    if (['if', 'for', 'while', 'switch', 'catch', 'constructor', 'build'].includes(name)) continue;
    const braceIdx = m.index + m[0].lastIndexOf('{');
    const end = findMatching(code, braceIdx, '{', '}');
    if (end < 0) continue;
    if (stripComments(code.slice(braceIdx + 1, end)).trim() !== '') continue;
    const refRe = new RegExp('(?:onTap|onClick|action|onItemClick)\\s*:[^\\n]{0,120}\\b' + name + '\\b');
    if (refRe.test(code)) emptyRefs.push(`${base}:${lineOf(code, m.index)}#${name}()`);
  }
}
ok(emptyRefs.length === 0, '按钮回调未引用空方法：' + JSON.stringify(emptyRefs));

/* ═══════════════════ [9] 回归锚点 ═══════════════════ */
console.log('\n[9] 回归锚点：书架页顶栏「搜索」按钮');
const shelf = perFile.find((p) => p.base === 'BookshelfPage.ets');
const shelfNav = shelf ? shelf.code.slice(shelf.code.indexOf('navMenus()'), shelf.code.indexOf('navMenus()') + 2200) : '';
ok(/HIconButton\(\{[\s\S]{0,220}?description:\s*'搜索'[\s\S]{0,160}?onTap:\s*\(\):\s*void\s*=>\s*\{\s*this\.toggleSearch\(\);/.test(shelfNav),
  '书架页顶栏搜索按钮绑定 toggleSearch（修复 5e192c2 迁移丢失 onTap 的回归）');

report('全应用按钮动作绑定守卫');
