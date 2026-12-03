/**
 * HIcon 定框居中回归测试
 *
 * 运行：node test/hicon_frame_test.js
 *
 * 背景（真机 2026-12-02 / 12-03 两轮连续报障）：
 *   HIcon 曾经把裸 SymbolGlyph / Path 直接当根节点。调用方为了让图标可点，
 *   会给它接 .width(40).height(40)（返回按钮的 MD3 触控区）或 .width(24).height(24)
 *   加圆形底（勾选、封面色块）。结果是：
 *     · SymbolGlyph 是行内文本类组件，框被拉大后字形仍按基线排左上角 ——
 *       26 个页面的「返回」图标全部贴左上，首页齿轮、阅读目标铅笔同样跑偏；
 *     · Path 兜底分支的 .width(iconSize) 被外部 .width(40) 覆盖，24×24 坐标被拉伸。
 *
 * 修复方式：HIcon 根节点改为定死 iconSize × iconSize 的 Stack，字形在框内居中；
 * 调用方的 .width()/.height() 只放大 Stack（点击区），不再影响字形位置。
 *
 * 本测试锁住三件事，防止有人把根节点改回裸 SymbolGlyph：
 *   1. HIcon 的 build() 根节点必须是 Stack()；
 *   2. 该 Stack 必须显式 .width(this.iconSize) / .height(this.iconSize)；
 *   3. 除 HarmonyIcon.ets 外，全项目不得直接 new SymbolGlyph（否则绕过定框）。
 */
'use strict';

const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const ICON_FILE = path.join(ETS, 'ui/HarmonyIcon.ets');
const iconSrc = fs.readFileSync(ICON_FILE, 'utf8');

let pass = 0;
let fail = 0;
function ok(cond, name, extra) {
  if (cond) { pass++; } else {
    fail++;
    console.log('  ✗ ' + name + (extra !== undefined ? '  [' + extra + ']' : ''));
  }
}

/* ═══ 1. HIcon 根节点是定框 Stack ═══ */
{
  const i = iconSrc.indexOf('export struct HIcon');
  ok(i >= 0, '找到 HIcon 组件定义');
  // 只取 HIcon 结构体之后的 build()，去掉 // 注释行，避免注释里的示例干扰判断
  const body = iconSrc.slice(i);
  const stripped = body
    .split(/\r?\n/)
    .map(l => l.replace(/^\s*\/\/.*$/, ''))
    .join('\n');
  ok(/build\(\)\s*\{\s*Stack\(\)\s*\{/.test(stripped),
    'HIcon.build() 根节点是 Stack()（裸 SymbolGlyph 会贴左上）');
  ok(/\.width\(this\.iconSize\)/.test(stripped) && /\.height\(this\.iconSize\)/.test(stripped),
    '定框 Stack 显式给定 iconSize 宽高');
  // SymbolGlyph 必须留在 Stack 内部：Root 为 Stack，且 SymbolGlyph 出现在 Stack 之后
  const stackIdx = stripped.search(/Stack\(\)\s*\{/);
  const symIdx = stripped.indexOf('SymbolGlyph(');
  ok(stackIdx >= 0 && symIdx > stackIdx, 'SymbolGlyph 位于 Stack 内部');
  const pathIdx = stripped.indexOf('Path({');
  ok(pathIdx > stackIdx, 'Path 兜底分支同样位于 Stack 内部');
}

/* ═══ 2. 全项目不得直接使用 SymbolGlyph（必须走 HIcon） ═══ */
{
  const walk = (dir) => fs.readdirSync(dir, { withFileTypes: true }).flatMap(e => {
    const p = path.join(dir, e.name);
    return e.isDirectory() ? walk(p) : (e.name.endsWith('.ets') ? [p] : []);
  });
  const offenders = [];
  for (const f of walk(ETS)) {
    if (path.resolve(f) === path.resolve(ICON_FILE)) continue;
    const src = fs.readFileSync(f, 'utf8');
    const lines = src.split(/\r?\n/);
    for (let n = 0; n < lines.length; n++) {
      const t = lines[n].trim();
      if (t.startsWith('//')) continue;
      if (/SymbolGlyph\s*\(/.test(lines[n])) {
        offenders.push(path.basename(f) + ':' + (n + 1));
      }
    }
  }
  ok(offenders.length === 0,
    '无页面直接使用 SymbolGlyph（绕过 HIcon 定框）: ' + offenders.slice(0, 8).join(' | '));
}

/* ═══ 3. 裸 HIcon 接宽高的调用点存在时，定框仍然生效 ═══ */
{
  // 扫描 HIcon(...) 后是否直接接了 .width/.height —— 这些是合法用法（放大点击区），
  // 只在 HIcon 已定框的前提下安全。这里统计数量，仅作可见性提示，不判失败。
  const walk = (dir) => fs.readdirSync(dir, { withFileTypes: true }).flatMap(e => {
    const p = path.join(dir, e.name);
    return e.isDirectory() ? walk(p) : (e.name.endsWith('.ets') ? [p] : []);
  });
  let framed = 0;
  for (const f of walk(ETS)) {
    const src = fs.readFileSync(f, 'utf8');
    for (const m of src.matchAll(/HIcon\s*\(/g)) {
      let depth = 0;
      let j = m.index + m[0].length - 1;
      while (j < src.length) {
        const c = src[j];
        if (c === '(') depth++;
        else if (c === ')') { depth--; if (depth === 0) { j++; break; } }
        j++;
      }
      const after = src.slice(j, j + 400);
      if (/^\s*\.(width|height)\(/.test(after)) framed++;
    }
  }
  ok(framed > 0, 'HIcon 后接宽高的调用点仍存在（点击区依赖，属合法用法）');
  console.log(`  · 统计：${framed} 处 HIcon 由调用方指定宽高（定框后字形仍居中）`);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
