/**
 * 书源管理页行内排版断言测试
 *
 * 运行：node test/booksource_layout_test.js
 *
 * 守的是用户报的三个现象：
 *   1. 「按钮和文字排版不协调」
 *   2. 「有些文字没有显示出来」
 *   3. 「每条记录的删除按钮文字没有居中」
 *
 * 三个都是布局属性缺失 / 用错导致，没有逻辑参与，所以只能靠静态断言 +
 * 逐条核对尺寸链来防回归（真机观感仍需上机看）：
 *
 *   ① HIcon 渲染的是裸 SymbolGlyph / Path —— 直接给它 width/height
 *      **只会撑开布局，字形不会居中**。HarmonyIcon 源码里自己就写着
 *      「需要居中的场景（如圆形图标按钮）由调用方用 Stack 包裹」。
 *      行内两个权重按钮 + 多选勾选框都得用 Stack 定框。→ 现象 3 的根因
 *
 *   ② 权重数字只给了 width 没给 height，正文按自身行高排，
 *      和两侧 28×28 的方框基线对不上。→ 现象 1 的一半
 *      另外 − 用 iconSize 18、+ 用 Text fontSize 15，两个按钮字形一大一小。
 *
 *   ③ metaText（=「文本 · 权重 940 · 1 ms」）左边是分组 chip，
 *      chip 允许占 70% 宽 → metaText 只剩 30% 且带省略号被截掉。→ 现象 2 主因
 *
 *   ④ 标题栏副标题（=「启用 2549 / 共 2583（当前 120）」）没设 maxLines，
 *      标题栏宽度要扣掉右侧「调试/更多」两个按钮，一换行就被固定高度切掉。→ 现象 2 的第二个来源
 */
'use strict';

const __ROOT = require("path").join(__dirname, "..");
const fs = require('fs');
const path = require('path');

const ETS = __ROOT + '/entry/src/main/ets';
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' +
      (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}

function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

/** 取某段代码里第 n 次出现的「以 marker 开头、到下一个空行为止」的块 */
function blockAfter(src, marker, span) {
  const i = src.indexOf(marker);
  if (i < 0) {
    return '';
  }
  return src.substring(i, i + span);
}

const page = read('pages/BookSourcePage.ets');
const icon = read('ui/HarmonyIcon.ets');

/* ═══════════ 0. 前提：HIcon 确实不居中（否则本测试的前提就变了） ═══════════ */

{
  ok(icon.indexOf('需要居中的场景') >= 0,
    'HarmonyIcon 里仍明确写着「需居中的场景由调用方用 Stack 包裹」');
  // HIcon 根组件是裸 SymbolGlyph / Path，不能靠外部 width/height 居中
  const buildBody = icon.substring(icon.indexOf('build() {'), icon.indexOf('build() {') + 1400);
  ok(buildBody.indexOf('SymbolGlyph(symbolOf(') >= 0, 'HIcon 走 SymbolGlyph 渲染');
  ok(buildBody.indexOf('Path({ commands:') >= 0, 'HIcon 兜底走 Path 渲染');
  // 只看属性调用形态 .width('100%')；HIcon 的注释里本就写着「不包 width('100%') 容器」，
  // 直接搜裸字符串会命中注释造成假失败
  ok(buildBody.indexOf(".width('100%')") < 0, 'HIcon 根组件没有 .width(\'100%\') 包裹');
}

/* ═══════════ 1. 权重三连控件：两个按钮用 Stack 定框并居中 ═══════════ */

{
  // 减权重（X 图标）应包在 Stack 里
  const minus = blockAfter(page, "HIcon({ name: 'close', iconSize: WEIGHT_ICON_SIZE", 340);
  ok(minus.length > 50, '找到减权重按钮');
  ok(minus.indexOf('})') >= 0, '减权重按钮里确实用了 HIcon');
  // 往前看它是否在 Stack 内
  const minusIdx = page.indexOf("HIcon({ name: 'close', iconSize: WEIGHT_ICON_SIZE");
  const beforeMinus = page.substring(Math.max(0, minusIdx - 400), minusIdx);
  ok(beforeMinus.indexOf('Stack() {') >= 0, '减权重按钮被 Stack 包裹（修复「文字没居中」）');

  // Stack 之后必须给尺寸 + 居中
  const afterMinus = page.substring(minusIdx, minusIdx + 400);
  ok(afterMinus.indexOf(`.width(WEIGHT_BTN_SIZE)`) >= 0, '减权重按钮宽度用 WEIGHT_BTN_SIZE');
  ok(afterMinus.indexOf(`.height(WEIGHT_BTN_SIZE)`) >= 0, '减权重按钮高度用 WEIGHT_BTN_SIZE');
  ok(afterMinus.indexOf('alignContent(Alignment.Center)') >= 0, '减权重按钮 alignContent 居中');

  // 加权重（+）同样处理
  // 注意：文件里有一行注释写着「原来是 Text('+') 用 SECTION_FONT_SIZE…」，
  // 用裸 indexOf("Text('+')") 会先命中注释。这里必须对齐到真实调用（紧跟 fontSize(WEIGHT_ICON_SIZE)）。
  const plusIdx = page.indexOf("Text('+')\n                .fontSize(WEIGHT_ICON_SIZE)");
  ok(plusIdx > 0, '找到加权重按钮（按真实调用定位，不命中注释）');
  const beforePlus = page.substring(Math.max(0, plusIdx - 400), plusIdx);
  ok(beforePlus.indexOf('Stack() {') >= 0, '加权重按钮被 Stack 包裹');
  const afterPlus = page.substring(plusIdx, plusIdx + 460);
  ok(afterPlus.indexOf(`.width(WEIGHT_BTN_SIZE)`) >= 0, '加权重按钮宽度用 WEIGHT_BTN_SIZE');
  ok(afterPlus.indexOf('alignContent(Alignment.Center)') >= 0, '加权重按钮 alignContent 居中');

  // 两个按钮字号必须一致（原来 icon 18 / Text 15，一大一小）
  eq(afterPlus.indexOf('fontSize(WEIGHT_ICON_SIZE)') >= 0, true, '+ 字号与图标同为 WEIGHT_ICON_SIZE');
  ok(page.indexOf("Text('+')\n                .fontSize(SECTION_FONT_SIZE)") < 0,
    '不再用 SECTION_FONT_SIZE 画加号（和图标 18 不匹配）');

  // 常量成组存在
  for (const c of ['WEIGHT_BTN_SIZE', 'WEIGHT_ICON_SIZE', 'WEIGHT_FONT_SIZE', 'WEIGHT_TEXT_WIDTH']) {
    ok(new RegExp(`const ${c}: number = \\d+;`).test(page), `常量 ${c} 已定义`);
  }
  ok(/const WEIGHT_BTN_SIZE: number = 28;/.test(page), 'WEIGHT_BTN_SIZE = 28');
  ok(/const WEIGHT_ICON_SIZE: number = 18;/.test(page), 'WEIGHT_ICON_SIZE = 18');
  // 图标字号与按钮边长必须不同（同值会把 28 的框填满）
  ok(/const WEIGHT_ICON_SIZE: number = 18;/.test(page) && /const WEIGHT_BTN_SIZE: number = 28;/.test(page),
    '图标 18 < 按钮 28，留出内边距');
}

/* ═══════════ 2. 权重数字：必须有 height，否则与按钮垂直不齐 ═══════════ */

{
  const wIdx = page.indexOf('Text(`${row.weight}`)');
  ok(wIdx > 0, '找到权重数字');
  const wBlock = page.substring(wIdx, wIdx + 520);
  ok(wBlock.indexOf('.height(WEIGHT_BTN_SIZE)') >= 0,
    '权重数字显式给了 height(WEIGHT_BTN_SIZE)（否则基线对不齐）');
  ok(wBlock.indexOf('.width(WEIGHT_TEXT_WIDTH)') >= 0, '权重数字宽度用 WEIGHT_TEXT_WIDTH');
  ok(wBlock.indexOf('.textAlign(TextAlign.Center)') >= 0, '权重数字水平居中');
  ok(wBlock.indexOf('.maxLines(1)') >= 0, '权重数字限单行');
  // 权重范围 -100..100，4 字符；34vp @12fp 足够
  ok(/const WEIGHT_TEXT_WIDTH: number = 34;/.test(page), 'WEIGHT_TEXT_WIDTH = 34（容得下 -100）');
  ok(/const WEIGHT_FONT_SIZE: number = 12;/.test(page), 'WEIGHT_FONT_SIZE = 12');
}

/* ═══════════ 3. 多选勾选框：同一反模式，也须 Stack 定框 ═══════════ */

{
  const idx = page.indexOf("name: row.isSelected ? 'check' : 'radio'");
  ok(idx > 0, '找到多选勾选框');
  const before = page.substring(Math.max(0, idx - 300), idx);
  ok(before.indexOf('Stack() {') >= 0, '多选勾选框被 Stack 包裹');
  const after = page.substring(idx, idx + 460);
  ok(after.indexOf(`.width(WEIGHT_BTN_SIZE)`) >= 0, '多选勾选框宽度用 WEIGHT_BTN_SIZE');
  ok(after.indexOf(`.height(WEIGHT_BTN_SIZE)`) >= 0, '多选勾选框**有**高度（原来只有 width）');
  ok(after.indexOf('alignContent(Alignment.Center)') >= 0, '多选勾选框居中');
}

/* ═══════════ 4. metaText 不能被分组 chip 挤掉 ═══════════ */

{
  // chip 的宽度上限必须收紧；原来 70% 让 metaText 只剩 30% 且被省略号截断
  ok(page.indexOf("constraintSize({ maxWidth: '70%' })") < 0,
    '分组 chip 不再占 70% 宽');
  ok(page.indexOf("constraintSize({ maxWidth: '45%' })") >= 0,
    '分组 chip 收到 45%，给 metaText 留够位置');

  // 顺序必须是 chip 在前、metaText 在后，且 metaText 占剩余空间
  const chipIdx = page.indexOf("Text(row.groupText)");
  const metaIdx = page.indexOf("Text(row.metaText)");
  ok(chipIdx > 0 && metaIdx > chipIdx, '分组 chip 在前、metaText 在后');
  const metaBlock = page.substring(metaIdx, metaIdx + 320);
  ok(metaBlock.indexOf('.layoutWeight(1)') >= 0, 'metaText 吃掉剩余宽度');

  // metaText 的内容确实是「类型 · 权重 · 延迟」—— 用户说没显示出来的就是它
  const vm = read('viewmodel/BookSourceViewModel.ets');
  const metaFn = vm.substring(vm.indexOf('static metaTextOf('), vm.indexOf('static metaTextOf(') + 700);
  ok(metaFn.indexOf('权重 ${source.weight}') >= 0, 'metaText 含权重');
  ok(metaFn.indexOf('source.respondTime') >= 0, 'metaText 含响应时间');
  ok(metaFn.indexOf("parts.join(' · ')") >= 0, 'metaText 用 · 连接');
}

/* ═══════════ 5. 标题栏副标题不能被换行切掉 ═══════════ */

{
  const subIdx = page.indexOf('Text(this.vm.headerSubtitle())');
  ok(subIdx > 0, '找到副标题');
  const subBlock = page.substring(subIdx, subIdx + 420);
  ok(subBlock.indexOf('.maxLines(1)') >= 0, '副标题限单行（原来不设 maxLines 会换行被切）');
  ok(subBlock.indexOf('textOverflow({ overflow: TextOverflow.Ellipsis })') >= 0,
    '副标题超出时省略而不溢出');

  // 副标题内容确实是长串
  const vm = read('viewmodel/BookSourceViewModel.ets');
  const fn = vm.substring(vm.indexOf('headerSubtitle(): string'), vm.indexOf('headerSubtitle(): string') + 400);
  ok(fn.indexOf('启用 ${this.enabledCount} / 共 ${this.totalCount}') >= 0,
    '副标题是「启用 N / 共 M」长串，必须限行');

  // 标题栏留白收紧，把宽度让给副标题
  const titleBlock = page.substring(page.indexOf('navTitle() {'), page.indexOf('navTitle() {') + 1400);
  ok(titleBlock.indexOf('right: 4') >= 0, '标题栏右侧留白收紧');
}

/* ═══════════ 6. 反面清单：这些写法不许再出现 ═══════════ */

{
  // 本页不允许出现裸 HIcon 直接接 .width( （Button{ HIcon } 是合法例外，容器会居中）
  const lines = page.split('\n');
  const bad = [];
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].indexOf('HIcon(') < 0) {
      continue;
    }
    // 同一行已闭合且下一行直接 .width( → 裸图标被塞尺寸
    if (/HIcon\(\{[^\n]*\}\)\s*$/.test(lines[i]) && (lines[i + 1] || '').trim().startsWith('.width(')) {
      bad.push(i + 1);
    }
  }
  eq(bad.length, 0, `本页没有「裸 HIcon 直接接 .width()」的写法（命中行: ${bad.join(',') || '无'}）`);

  // 本页 magic number 28 不许再散落在权重控件里
  const weightBlock = page.substring(
    page.indexOf("HIcon({ name: 'close', iconSize: WEIGHT_ICON_SIZE"),
    page.indexOf("HIcon({ name: 'close', iconSize: WEIGHT_ICON_SIZE") + 1600);
  ok(weightBlock.indexOf('.width(28)') < 0, '权重控件里不再有魔法数字 28');
  ok(weightBlock.indexOf('.height(28)') < 0, '权重控件里不再有魔法数字 28');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
