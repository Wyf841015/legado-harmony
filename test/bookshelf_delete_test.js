/**
 * 书架「长按删除」源码级断言。
 *
 * 用户反馈「书架图书没有删除功能」：功能其实早就在（多选 → 底部操作条 → 删除），
 * 但要走「更多 → 选择模式 → 勾选 → 删除」五步，实际用起来像没有。
 * viewmodel 里的 deleteBook / pinBook / hideBook 注释还写着「长按菜单用」，一直没接。
 *
 * 这一页只能真机手点，所以这里守住：菜单挂上了、四个动作分派完整、删除用的是单本接口。
 */
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const SRC = fs.readFileSync(
  path.join(ROOT, 'entry/src/main/ets/pages/BookshelfPage.ets'), 'utf8');
const VM = fs.readFileSync(
  path.join(ROOT, 'entry/src/main/ets/viewmodel/BookshelfViewModel.ets'), 'utf8');

let pass = 0;
let fail = 0;
function ok(cond, name) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}`);
  }
}

console.log('【1】长按改为弹菜单，不再一步跳详情');
const pressFn = SRC.slice(SRC.indexOf('private onCellLongPress'), SRC.indexOf('private pinOne'));
ok(pressFn.length > 0, 'onCellLongPress 存在');
ok(/this\.showBookActions = true/.test(pressFn), '普通态长按打开操作菜单');
ok(!/router\.pushUrl/.test(pressFn), '长按里不再直接 router.pushUrl（详情收进菜单）');
ok(/if \(this\.vm\.isEditMode\)[\s\S]{0,60}toggleSelect/.test(pressFn), '编辑态长按仍是切换选中');

console.log('\n【2】四个动作都在，序号分派完整');
for (const [id, label] of [
  ['BOOK_ACT_PIN', '置顶'], ['BOOK_ACT_HIDE', '隐藏到私密书架'],
  ['BOOK_ACT_INFO', '书籍详情'], ['BOOK_ACT_DELETE', '删除'],
]) {
  ok(SRC.includes(`const ${id}: number =`), `${id} 常量已定义`);
  ok(SRC.includes(`this.actionRow(${id})`), `${id} 有渲染`);
  ok(SRC.includes(`'${label}'`), `「${label}」文案在`);
}
ok(/private bookActionLabel\(id: number\)/.test(SRC), 'bookActionLabel 存在');
ok(/private onBookAction\(id: number\)/.test(SRC), 'onBookAction 存在');
const actFn = SRC.slice(SRC.indexOf('private onBookAction'), SRC.indexOf('private bookActionLabel') > 0
  ? SRC.indexOf('private onBookAction') + 1000 : SRC.indexOf('private onBookAction') + 1000);
for (const [id, method] of [
  ['BOOK_ACT_PIN', 'pinOne'], ['BOOK_ACT_HIDE', 'hideOne'], ['BOOK_ACT_INFO', 'openBookInfoOf'],
]) {
  ok(actFn.includes(`id === ${id}`) && actFn.includes(`this.${method}(`), `${id} → ${method}()`);
}
// 删除是最后一条，走的是 else 兜底分支，不写成 `id === BOOK_ACT_DELETE`
ok(/else \{[\s\S]{0,80}this\.showDeleteOneDialog\(/.test(actFn), 'BOOK_ACT_DELETE → showDeleteOneDialog()（else 兜底）');

console.log('\n【3】删除走单本接口（不是批量）');
const delFn = SRC.slice(SRC.indexOf('private showDeleteOneDialog'), SRC.indexOf('private showDeleteOneDialog') + 1200);
ok(/this\.vm\.deleteBook\(bookUrl\)/.test(delFn), '删除调用 vm.deleteBook(bookUrl)');
ok(!/deleteSelected/.test(delFn), '单本删除没有误用 deleteSelected');
ok(/AlertDialog\.show/.test(delFn), '有二次确认');
ok(/fontColor: this\.colors\.error/.test(delFn), '删除按钮用错误色');
ok(/本地文件不受影响/.test(delFn), '确认文案说清「不删本地文件」');

console.log('\n【4】viewmodel 侧接口确实存在（不是调了个不存在的方法）');
for (const m of ['async deleteBook(', 'async pinBook(', 'async hideBook(']) {
  ok(VM.includes(m), `BookshelfViewModel ${m.trim()} 存在`);
}
ok(VM.includes('单本快捷入口（长按菜单用）'), 'viewmodel 早就为长按菜单准备好了接口');

console.log('\n【5】@Builder 没有收函数类型参数（CONVENTIONS §0）');
const builders = SRC.match(/@Builder\s*\n\s*\w+\([^)]*\)/g) || [];
const bad = builders.filter((b) => /=>|:\s*\(\s*\)/.test(b));
ok(bad.length === 0, `没有任何 @Builder 收函数参数（检查了 ${builders.length} 个）`);
if (bad.length > 0) {
  console.log('     违规：', bad);
}

console.log('\n【6】浮层挂载 + 能关掉');
// 2026-12-11：书本操作菜单从「页面内自绘浮层」迁到系统半模态（bindSheet / ui/BottomSheet）。
// 断言按新结构重写，原语义一条不丢：
//   · 浮层能显示        → 挂到 BottomSheet（系统半模态，含遮罩与动画）
//   · 有遮罩           → bindSheet 由框架提供遮罩，不再自绘 scrim
//   · 有取消入口        → 内容里仍有「取消」行 + 系统关闭按钮 showClose + onClose 回写状态
//   · 书名超长不撑破    → 原来靠自绘 Text.maxLines(1)，现在交给系统标题栏单行省略（title 传书名）
ok(/if \(this\.showBookActions\) \{\s*BottomSheet\(\{/.test(SRC), '浮层已挂到系统半模态');
ok(/this\.showBookActions = false/.test(SRC), '有地方能把它关掉');
// 锚点取「传给 BottomSheet 的 title」而非 if(showBookActions)——后者在 onBackPress 里也出现一次
// （实测取错成 onBackPress 那段，showClose/onClose 自然找不到）
const anchor = SRC.indexOf('title: this.actionBookName');
const mount = SRC.slice(anchor, anchor + 400);
ok(/showClose:\s*true/.test(mount), '有系统关闭按钮');
ok(/onClose:/.test(mount) && /this\.showBookActions = false/.test(mount), '关闭回调回写状态');
const ov = SRC.slice(SRC.indexOf('bookActionsSheetContent()'), SRC.indexOf('actionRow(id: number)'));
ok(/Text\('取消'\)/.test(ov), '内容里有取消入口');
ok(/title: this\.actionBookName/.test(SRC), '书名超长交给系统标题栏单行省略（原 maxLines(1) 语义）');

console.log('\n【7】原来的多选批量删除没被破坏');
ok(/private showDeleteConfirmDialog\(\)/.test(SRC), '批量删除对话框仍在');
ok(/private confirmDeleteNow\(\)/.test(SRC), '批量 confirmDeleteNow 仍在');
ok(/deleteSelected\(\)/.test(SRC), '批量仍用 deleteSelected');
ok(SRC.includes("'选择模式'"), '「选择模式」菜单项仍在');

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
if (fail > 0) {
  process.exit(1);
}
