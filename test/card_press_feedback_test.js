/**
 * 第二层④守卫：列表项/卡片按压反馈
 * 搜索结果卡片 / 书架书封卡片 / 目录章节行加 clickEffect（LIGHT + 0.98），
 * 与按钮类（0.94~0.96）区分：卡片面积大，缩放更轻避免过冲。
 */
const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');

let pass = 0, fail = 0;
function ok(cond, msg) {
  if (cond) { pass++; console.log('  PASS ' + msg); }
  else { fail++; console.log('  FAIL ' + msg); }
}
function eq(a, b, msg) { ok(a === b, msg + ' -> 期望 ' + b + ' 实际 ' + a); }

console.log('\n[1] 搜索结果卡片');
const search = read('entry/src/main/ets/pages/SearchPage.ets');
const resultRow = search.slice(search.indexOf('resultRow(cell: SearchResultCell)'), search.indexOf('resultList()'));
ok(/\.clickEffect\(\{ level: ClickEffectLevel\.LIGHT, scale: 0\.98 \}\)/.test(resultRow),
  'resultRow 卡片加 clickEffect LIGHT + 0.98');
ok(resultRow.indexOf('.clickEffect') < resultRow.indexOf('.onClick'),
  'clickEffect 在卡片 onClick 之前（点击回调不受影响）');

console.log('\n[2] 书架书封卡片');
const shelf = read('entry/src/main/ets/pages/BookshelfPage.ets');
const gridStart = shelf.indexOf('Grid(this.shelfScroller) {');
const gridEnd = shelf.indexOf('columnsTemplate', gridStart);
const grid = shelf.slice(gridStart, gridEnd > 0 ? gridEnd : gridStart + 1200);
ok(/\.clickEffect\(\{ level: ClickEffectLevel\.LIGHT, scale: 0\.98 \}\)/.test(grid),
  '书架 GridItem 书封卡片加 clickEffect LIGHT + 0.98');
ok(grid.indexOf('.clickEffect') < grid.indexOf('.onClick'),
  'clickEffect 在 GridItem onClick 之前');
ok(/\.gesture\(\s*LongPressGesture/.test(grid),
  '长按多选手势保留（clickEffect 不与 LongPressGesture 冲突）');

console.log('\n[3] 目录章节行');
const toc = read('entry/src/main/ets/pages/TocPage.ets');
// 定位 openChapter 的目录行 builder（末尾含 openChapter(c) 的那个 .onClick）
const openIdx = toc.indexOf('this.openChapter(c);');
const rowStart = toc.lastIndexOf('.width(\'100%\')', openIdx);
const rowBlock = toc.slice(rowStart, openIdx + 400);
ok(/\.clickEffect\(\{ level: ClickEffectLevel\.LIGHT, scale: 0\.98 \}\)/.test(rowBlock),
  '目录章节行加 clickEffect LIGHT + 0.98');
ok(rowBlock.indexOf('.clickEffect') < rowBlock.indexOf('.onClick'),
  'clickEffect 在目录行 onClick 之前');
ok(/toggleSelect\(c\.index\)/.test(rowBlock),
  '多选态 toggleSelect 逻辑保留（按压反馈不改交互）');
ok(/LongPressGesture/.test(rowBlock),
  '长按进多选手势保留');

console.log('\n[4] 回归守卫：卡片缩放仍比按钮轻，不踩 stateStyles scale 坑');
const all = search + shelf + toc;
ok(!/pressed: \{[^}]*scale:/.test(all),
  '三处都不在 stateStyles 的 pressed 里写 scale（编译错误 10905203）');
eq((resultRow.match(/scale: 0\.98/g) || []).length >= 1, true, '搜索卡片缩放值为 0.98');

console.log('\n═════ 卡片按压反馈：' + pass + ' 通过 / ' + fail + ' 失败 ═════');
process.exit(fail > 0 ? 1 : 0);
