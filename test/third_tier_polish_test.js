/**
 * 1.0.9 第三梯队守卫：Typography 阶梯（规范收敛）。
 *
 * 第三梯队清单原文：字号 13 档压到 ≤8 档建 typography 阶梯；
 * 圆角 2.5/10/18/40、间距 11、硬编码 0x33000000 归入 token。
 * 其中间距 11 / 0x33000000 已在第二梯队处理，18 已随 44vp 热区改掉、
 * 2.5/10 在 UI 全量整改中收敛到 4/8、40 收敛到 32——剩余核心项就是字号阶梯。
 *
 * 落地：新建 theme/Typography.ets（8 档，映射到官方 HMOS_FONT_*，不新增数值），
 * 把 19 个文件 / 74 处本地字号常量的随手值（11/13/15/22）归并为阶梯引用。
 *
 * 静态源码守卫，不动 UI 运行环境。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { ok, report } = U;

const ETS = path.join(U.ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

const typo = read('theme/Typography.ets');

console.log('\n[1] Typography 阶梯：8 档映射到官方 token');
const tierNames = ['TYPO_DISPLAY', 'TYPO_TITLE', 'TYPO_TITLE_S', 'TYPO_SUBTITLE',
  'TYPO_BODY_L', 'TYPO_BODY', 'TYPO_CAPTION', 'TYPO_META'];
const declared = [...typo.matchAll(/^export const (TYPO_\w+): number = (HMOS_FONT_\w+);/gm)];
ok(declared.length === 8, `阶梯恰好 8 档（实测 ${declared.length} 档）`);
for (const [, name, src] of declared) {
  ok(tierNames.indexOf(name) >= 0, `${name} 在 8 档命名内`);
  ok(/^HMOS_FONT_(DISPLAY_S|TITLE_M|TITLE_S|SUBTITLE_L|BODY_L|BODY_M|BODY_S|CAPTION_M)$/.test(src),
    `${name} 映射到官方 HMOS_FONT token（${src}）`);
}
ok(!/export const TYPO_\w+: number = \d+;/.test(typo),
  '阶梯不新增裸数值（全部是官方 token 别名）');
ok(/COVER_INITIAL|图形化文字|豁免/.test(typo),
  '文档声明图形化文字（封面首字母）豁免');

console.log('\n[2] 本地字号常量随手值清零');
// 递归收集所有 .ets 源码
const sources = [];
(function walk(dir) {
  for (const e of fs.readdirSync(dir)) {
    const p = path.join(dir, e);
    if (fs.statSync(p).isDirectory()) walk(p);
    else if (e.endsWith('.ets')) sources.push({ rel: path.relative(ETS, p).replace(/\\/g, '/'), src: fs.readFileSync(p, 'utf8') });
  }
})(ETS);
const casual = [];
for (const f of sources) {
  for (const m of f.src.matchAll(/^const (\w+_FONT_SIZE): number = (\d+);/gm)) {
    // 豁免：封面首字母 / 加载表情 / 加减号字形（图形化文字）
    if (/COVER_INITIAL|LOADING_FACE|WEIGHT_ICON|WEIGHT_FONT/.test(m[1])) continue;
    if (['11', '13', '15', '22'].indexOf(m[2]) >= 0) casual.push(`${f.rel}:${m[1]}=${m[2]}`);
  }
}
ok(casual.length === 0,
  `本地字号常量无 11/13/15/22 随手值（残留 ${casual.length} 处${casual.length ? ': ' + casual.slice(0, 3).join(', ') : ''}）`);

console.log('\n[3] 关键组件/页面已引用阶梯');
const keyFiles = ['ui/ListItem.ets', 'ui/SearchBar.ets', 'ui/DropDownMenu.ets',
  'ui/BottomSheet.ets', 'ui/SegmentedControl.ets', 'pages/BookInfoPage.ets',
  'pages/BookshelfPage.ets', 'pages/BookSourcePage.ets', 'pages/SettingsPage.ets'];
for (const rel of keyFiles) {
  const src = read(rel);
  ok(/from '\.\.\/theme\/Typography'/.test(src) && /TYPO_\w+/.test(src),
    `${rel} 引用 Typography 阶梯`);
}
// import 必须在文件顶部（import 区），不能落进块注释
for (const f of sources.filter(f => /from '\.\.\/theme\/Typography'/.test(f.src))) {
  if (f.rel === 'theme/Typography.ets') continue;
  const ln = f.src.slice(0, f.src.indexOf("from '../theme/Typography'")).split('\n').length;
  ok(ln <= 60, `${f.rel} 的 Typography import 在顶部 import 区（第 ${ln} 行）`);
}

console.log('\n[4] 圆角/间距/遮罩残留核查');
const all = sources.map(f => f.src).join('\n');
ok(!/\.backgroundColor\(0x33000000\)/.test(all), '无硬编码 0x33000000 遮罩色');
ok(!/\.padding\(\{[^}]*\b11\b/.test(all), '无 padding 11 随手间距');
ok(!/\.borderRadius\(18\)/.test(all), '无 borderRadius(18) 随手圆角');
// 2.5 / 10 / 40 已随 UI 全量整改收敛到规范档（4 / 8 / 32）
ok(!/\.borderRadius\(2\.5\)/.test(all) && !/\.borderRadius\(10\)/.test(all)
  && !/\.borderRadius\(40\)/.test(all),
  '圆角 2.5 / 10 / 40 已收敛到规范档（4 / 8 / 32）');

console.log('\n[5] 书封未读角标不溢出（字号收敛回归）');
const shelf = read('pages/BookshelfPage.ets');
ok(/\.fontSize\(TYPO_META\)/.test(shelf),
  '角标字号用 TYPO_META(10fp)，不再用 CELL_META(12fp) 撑宽 4 位数');
ok(/\.position\(\{ x: '100%', y: 0 \}\)/.test(shelf) &&
  /\.translate\(\{ x: '-100%', y: 4 \}\)/.test(shelf) &&
  /\.offset\(\{ x: -4, y: 0 \}\)/.test(shelf),
  '角标定位：position 100% + translate -100% 贴右边缘，offset x:-4 固定内缩 4vp');

report();
