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
 *   ① HIcon 早期渲染的是裸 SymbolGlyph / Path —— 直接给它 width/height
 *      只会撑开布局，字形不会居中。2026-12-03 已在 HIcon 内部改为一层定死
 *      iconSize 的 Stack（字形居中），此处保留行内 Stack 只为显式给定点击区尺寸。
 *      权重按钮 + 多选勾选框仍断言 Stack 定框。→ 现象 3 的根因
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
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8').replace(/\r\n/g, '\n');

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

/* ═══════════ 0. 前提：HIcon 自己定框居中（调用方再给宽高也安全） ═══════════ */

{
  // 2026-12-03 变更：HIcon 根节点从裸 SymbolGlyph 改为定死 iconSize 的 Stack，
  // 字形在框内居中。调用方再给 .width()/.height()（撑点击区、加圆形底）只放大
  // 这层 Stack，不会再让图标贴左上。原断言「由调用方用 Stack 包裹」已作废。
  const rawBuild = icon.substring(icon.indexOf('export struct HIcon'));
  // 剥掉 // 注释行再断言：HIcon 的注释里就写着「没有 .width('100%') 撑满父 Row」，
  // 直接搜裸字符串会命中注释造成假失败
  const buildBody = rawBuild
    .split('\n')
    .map(l => l.replace(/^\s*\/\/.*$/, ''))
    .join('\n');
  ok(/build\(\)\s*\{\s*Stack\(\)\s*\{/.test(buildBody), 'HIcon 根节点是定框 Stack');
  ok(buildBody.indexOf('.width(this.iconSize)') >= 0 &&
    buildBody.indexOf('.height(this.iconSize)') >= 0,
    'HIcon 定框 Stack 显式给定 iconSize 宽高');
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
    // 只有「独占一行 + 下一行 .width( + 再下一行没有 .height(」才算裸图标被塞尺寸；
    // 给了 height 的（如拖拽把手）字形不会被拉伸，属合法写法。
    const nextLine = (lines[i + 1] || '').trim();
    const afterNext = (lines[i + 2] || '').trim();
    if (/HIcon\(\{[^\n]*\}\)\s*$/.test(lines[i]) && nextLine.startsWith('.width(')
      && !afterNext.startsWith('.height(')) {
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

/* ═══════════ 7. 筛选区必须两排（一排会把标签全截断） ═══════════ */

{
  const fbStart = page.indexOf('filterBar() {');
  ok(fbStart > 0, '找到 filterBar');
  const fbEnd = page.indexOf('脏分组提示条', fbStart);
  const fb = page.substring(fbStart, fbEnd > 0 ? fbEnd : fbStart + 3200);

  // 两个组件内部都是 layoutWeight 等分 + Ellipsis：宽度不够就必然截字
  const seg = read('ui/SegmentedControl.ets');
  ok(seg.indexOf('textOverflow({ overflow: TextOverflow.Ellipsis })') >= 0,
    'SegmentedControl 内部会用 Ellipsis 截字（所以宽度不足必然显示不全）');
  const menu = read('ui/DropDownMenu.ets');
  ok(menu.indexOf('textOverflow({ overflow: TextOverflow.Ellipsis })') >= 0,
    'DropDownMenu 触发条同样会 Ellipsis 截字');

  // 分段控件必须独占一排：它自己那排里不能还有别的控件抢宽度
  const segIdx = fb.indexOf('SegmentedControl({');
  ok(segIdx > 0, '第一排有 SegmentedControl');
  const segRowStart = fb.lastIndexOf('Row', segIdx);
  const segRowEnd = fb.indexOf('Row({ space: 8 })');
  const segRow = fb.substring(segRowStart, segRowEnd);
  ok(segRow.indexOf('DropDownMenu({') < 0,
    '第一排只有分段控件（不再和两个下拉挤同一排）');

  // 两个下拉在第二排，各占一半
  const dropRow = fb.substring(segRowEnd, fb.length);
  eq((dropRow.match(/DropDownMenu\(\{/g) || []).length, 2, '第二排有两个下拉');
  ok(dropRow.indexOf('.layoutWeight(1)') >= 0, '两个下拉仍按 layoutWeight 等分');

  // 文案长度核对：三选项各 2-3 字，排序最长 6 字
  const vm = read('viewmodel/BookSourceViewModel.ets');
  ok(vm.indexOf("['全部', '已启用', '已禁用']") >= 0, '状态标签是「全部/已启用/已禁用」');
  const sortFn = vm.substring(vm.indexOf('static sortLabel('), vm.indexOf('static sortLabel(') + 600);
  let maxLen = 0;
  for (const m of sortFn.matchAll(/return '([^']+)';/g)) {
    maxLen = Math.max(maxLen, m[1].length);
  }
  eq(maxLen, 6, '排序文案最长 6 个字（权重从高到低 / 权重从低到高）');

  // 反面：分段控件与下拉不得同处一个 Row。
  // 不能用「SegmentedControl … DropDownMenu」的宽松正则 —— 它会跨越两排之间的
  // 收尾括号误报（第一版就是这么假失败的）。这里做真正的花括号配对，
  // 取出包住分段控件的那个 Row 的完整范围再判断。
  const rowBlockContaining = (src, needle) => {
    const i = src.indexOf(needle);
    if (i < 0) {
      return '';
    }
    const rowStart = src.lastIndexOf('Row', i);
    if (rowStart < 0) {
      return '';
    }
    let depth = 0;
    let started = false;
    for (let j = rowStart; j < src.length; j++) {
      const c = src[j];
      if (c === '{') {
        depth++;
        started = true;
      } else if (c === '}') {
        depth--;
        if (started && depth === 0) {
          return src.substring(rowStart, j + 1);
        }
      }
    }
    return src.substring(rowStart);
  };

  const segRowBlock = rowBlockContaining(fb, 'SegmentedControl({');
  ok(segRowBlock.length > 100, '成功取出包住分段控件的 Row');
  ok(segRowBlock.indexOf('DropDownMenu({') < 0,
    '包住分段控件的那个 Row 里没有下拉（确实拆成两排了）');

  const dropRowBlock = rowBlockContaining(fb, 'DropDownMenu({');
  ok(dropRowBlock.indexOf('SegmentedControl({') < 0,
    '包住下拉的那个 Row 里没有分段控件');
}

/* ═══ 多选操作可用性（2026-12-09）═══
 * 用户报「书源管理中无法多选操作」。两个根因：
 *   ① 进多选态此前只有长按行 400ms 一条路，顶栏/菜单里没有明确入口，
 *      且长按会与拖拽把手/点击抢手势 → 用户根本进不去多选。
 *   ② 勾选框 onClick 只调 vm.toggleSelect()，没通知 LazyForEach 数据源，
 *      图标不刷新 → 点了像没反应。
 */
console.log('\n== 多选入口与勾选刷新 ==');
{
  const page = read('pages/BookSourcePage.ets');

  // ① 菜单里要有明确的进多选入口（不能只靠长按）；已迁移到 DropDownMenu 的 title 字段
  ok(/(?:value|title):\s*'多选书源'/.test(page), '更多菜单里有「多选书源」入口');
  const menuEntry = page.substring(page.search(/(?:value|title):\s*'多选书源'/));
  ok(menuEntry.substring(0, 260).indexOf('enterEditMode()') >= 0,
    '多选入口调用 enterEditMode()');

  // ② 勾选框点击后必须通知数据源刷新（与整行点击/长按同口径）
  const cbAt = page.indexOf("accessibilityDescription('筛选')");
  ok(cbAt >= 0, '找到多选勾选框');
  const cbBlock = page.substring(cbAt, cbAt + 320);
  ok(cbBlock.indexOf('toggleSelect(') >= 0, '勾选框调用 toggleSelect');
  ok(cbBlock.indexOf('notifyRowChanged(') >= 0, '勾选框点击后通知行刷新');

  // 整行点击/长按本就正确，防回退
  const rowClick = page.substring(page.indexOf('private onRowClick('),
    page.indexOf('private onRowLongPress('));
  ok(rowClick.indexOf('notifyRowChanged(') >= 0, '整行点击仍通知行刷新');
}

console.log('\n== 删除后列表刷新（2026-12-09）==');
{
  /* 用户报「多选删除后列表不更新」。
   * 根因：批量删除走的是 vm.deleteSelected() → rebuildVisible()，它把 vm.rows
   * 整体换成一个新数组；而 LazyForEach 只认 rowSource。页面若不在成功回调里
   * 调 syncRows()，数据源仍持有删除前的旧数组 —— 顶部计数变了、列表一动不动。
   * 删除改变了数组长度，绝不能只做 notifyRowChanged 单行刷新。 */
  const page = read('pages/BookSourcePage.ets');

  const fnBody = (name, span) => {
    const at = page.indexOf(name);
    ok(at >= 0, `找到 ${name}`);
    return page.substring(at, at + span);
  };

  const batch = fnBody('private deleteSelected(): void {', 520);
  ok(batch.indexOf('vm.deleteSelected()') >= 0, '批量删除调用 vm.deleteSelected()');
  ok(batch.indexOf('this.syncRows()') >= 0, '批量删除成功后同步 LazyForEach 数据源');

  const single = fnBody('private deleteOne(url: string): void {', 520);
  ok(single.indexOf('this.syncRows()') >= 0, '单条删除成功后同步数据源');

  // 分组清理 / 分组批量改 / 权重修改同样会重建 rows，统一防回退
  ok(fnBody('private cleanGroups(): void {', 460).indexOf('this.syncRows()') >= 0,
    '脏分组清理后同步数据源');
  ok(fnBody('private confirmGroupDialog(): void {', 460).indexOf('this.syncRows()') >= 0,
    '分组批量改后同步数据源');
  ok(fnBody('private confirmWeightDialog(): void {', 460).indexOf('this.syncRows()') >= 0,
    '权重修改后同步数据源');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
