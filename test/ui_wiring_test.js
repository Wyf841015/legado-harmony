/**
 * 「后端能力 → UI 入口」接线回归测试（2026-12-03 审计后补的三处）。
 *
 * 这类 bug 的共同点：**后端实现齐、编译通过、测试也绿，但界面上没有入口**，
 * 所以只能靠断言「调用链真的存在」来防回归。
 *
 * 覆盖：
 *  ① 首页恢复完成 → 显示结果明细（原来只有一句 toast，RestoreSummary 10 个字段没人读）
 *  ② 缓存页「自动清理」→ CacheManager.autoTrim（服务层一直没人调）
 *  ③ 阅读器载入正文高亮规则（ReadBookViewModel.loadHighlightRules 从没人调，
 *     highlightRules 恒为空 → 用户配的高亮规则在阅读页不生效）
 *
 * 运行：node test/ui_wiring_test.js
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');

const ETS = __ROOT + '/entry/src/main/ets';
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

let pass = 0, fail = 0;
function ok(cond, label, extra) {
  if (cond) { pass++; } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' :
      ' -> ' + (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}
function contains(haystack, needle, label) {
  ok(haystack.indexOf(needle) >= 0, label, '找不到: ' + needle);
}
function before(afterIdx, beforeIdx, label) {
  ok(beforeIdx >= 0 && afterIdx >= 0 && beforeIdx < afterIdx, label,
    `位置 ${beforeIdx} 应小于 ${afterIdx}`);
}

function main() {
  const home = read('pages/HomePage.ets');
  const cacheVm = read('viewmodel/CacheManageViewModel.ets');
  const cachePage = read('pages/CacheManagePage.ets');
  const cacheMgr = read('service/CacheManager.ets');
  const reader = read('pages/ReaderPage.ets');
  const readVm = read('viewmodel/ReadBookViewModel.ets');

  /* ═══════ ① 首页恢复明细 ═══════ */
  console.log('\n[1] 首页恢复完成显示明细');
  {
    contains(home, '@State private resultDetail: string = ', '有 resultDetail 状态');
    // 2026-12-11：迁到系统半模态后方法名改为 xxxSheetContent（内容与挂载链顺序不变）
    contains(home, 'this.resultDetailSheetContent()', '明细弹窗被挂载');
    const i = home.indexOf('private doRestore(): void {');
    ok(i > 0, '找到 doRestore');
    const body = home.slice(i, i + 1200);
    contains(body, 'this.bvm.summary !== null ? this.bvm.summary.text()', '取 RestoreSummary.text()');
    contains(body, 'this.resultDetail = detail', '写进 resultDetail');
    // 有明细走弹窗，没有才退回 toast：toast 必须落在 else 分支里
    contains(body, 'if (detail.length > 0) {', '按「有没有明细」分支');
    const elseIdx = body.indexOf('} else {', body.indexOf('if (detail.length > 0) {'));
    const toastIdx = body.indexOf("ToastHelper.short(this.bvm.toastText.length > 0 ? this.bvm.toastText : '恢复完成')");
    ok(elseIdx > 0 && toastIdx > elseIdx, 'toast 只在没有明细时兜底（在 else 分支内）',
      `else=${elseIdx} toast=${toastIdx}`);
    // 覆盖层链：明细优先于错误详情
    const rIdx = home.indexOf('this.resultDetailSheetContent()');
    const eIdx = home.indexOf('this.errorDetailSheetContent()');
    ok(rIdx > 0 && eIdx > 0 && rIdx < eIdx, '明细弹窗排在错误弹窗之前', `result=${rIdx} error=${eIdx}`);
  }

  /* ═══════ ② 缓存自动清理 ═══════ */
  console.log('\n[2] 缓存页自动清理');
  {
    contains(cacheMgr, 'static async autoTrim(', '服务层有 autoTrim');
    contains(cacheVm, 'autoTrim(maxBytes: number, maxAgeDays: number, protectBookUrls: string[])',
      'CacheStore 端口声明了 autoTrim');
    contains(cacheVm, 'return CacheManager.autoTrim(maxBytes, maxAgeDays, protectBookUrls);',
      '默认端口透传到 CacheManager.autoTrim');
    contains(cacheVm, 'async autoTrim(): Promise<void> {', 'VM 有 autoTrim 动作');
    const i = cacheVm.indexOf('async autoTrim(): Promise<void> {');
    const body = cacheVm.slice(i, i + 1400);
    contains(body, 'this.store.autoTrim(', '动作真的调用端口');
    contains(body, 'this.quotaMb > 0 ? this.quotaMb * 1024 * 1024 : 0', '配额 MB → 字节');
    contains(body, 'this.ageDays, this.protectedUrls', '带上天数与保护名单');
    contains(body, 'stillOverQuota', '清不到配额内要如实提示');
    contains(body, 'this.busy = false;', 'finally 复位 busy');
    // 页面：按钮 + 动作方法
    ok(/AppButton\(\{[\s\S]{0,160}label: '自动清理'/.test(cachePage)
      || cachePage.includes("Button('自动清理'"), '页面有自动清理按钮',
      '找不到: 自动清理按钮（AppButton 或 Button）');
    contains(cachePage, 'this.doAutoTrim()', '按钮绑定 doAutoTrim');
    contains(cachePage, 'private doAutoTrim(): void {', '有 doAutoTrim 实现');
    contains(cachePage, 'this.vm.autoTrim()', 'doAutoTrim 调 VM');
  }

  /* ═══════ ③ 阅读器高亮规则 ═══════ */
  console.log('\n[3] 阅读器载入高亮规则');
  {
    contains(readVm, 'async loadHighlightRules(): Promise<void> {', 'VM 有加载方法');
    contains(readVm, 'this.highlightRules = await dao.all();', '从 DAO 读规则');
    // ReaderPage 真的调用（原来是 0 次调用 → 高亮恒为空）
    ok((reader.match(/loadHighlightRules\(/g) || []).length >= 2,
      'ReaderPage 至少两处调用（进书 + 返回页面刷新）',
      (reader.match(/loadHighlightRules\(/g) || []).length);
    const boot = reader.slice(reader.indexOf('private async boot(): Promise<void> {'));
    contains(boot.slice(0, 2600), 'await this.vm.loadHighlightRules();',
      'boot 里进书后载入');
    const show = reader.slice(reader.indexOf('onPageShow(): void {'));
    const showEnd = show.indexOf('onPageHide(');
    const showBody = show.slice(0, showEnd > 0 ? showEnd : 2000);
    contains(showBody, 'this.vm.loadHighlightRules()', 'onPageShow 刷新（规则页返回后生效）');
    // 降级：失败不能影响阅读
    const loadBody = readVm.slice(readVm.indexOf('async loadHighlightRules(): Promise<void> {'));
    contains(loadBody.slice(0, 700), 'this.highlightRules = [];', '失败降级为空规则');
  }

  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}

main();
