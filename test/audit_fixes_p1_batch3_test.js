/**
 * 2026-12-09 代码审查 P1 修复回归测试（第三批）。
 *
 * 覆盖四项：
 *   1. JS 解释器：脚本自己声明的 book/chapter/source 变量能正常调用方法
 *      （以前方法调用被无条件劫持到宿主分派表，未列名的方法静默返回空串）
 *   2. SourceCacheStore：内存条目上限 + 淘汰，落盘失败必须自己重排重试
 *   3. 预取路径遇到 refreshContent 不得写缓存（否则重取机制只对跳读生效）
 *   4. 占位章自愈后不得提前 return（否则替换规则不加载、进度回到第 1 章）
 *
 * 纯静态断言（不需要 ArkTS 运行时）。
 */
'use strict';
const fs = require('fs');
const path = require('path');

const __ROOT = path.resolve(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(__ROOT, rel), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}`);
  }
}

// ─────────────────────────────────────────────────────────────
console.log('== 1. JS 解释器：shadow 变量不被宿主分派劫持 ==');
// ─────────────────────────────────────────────────────────────
const interp = read('entry/src/main/ets/rule/js/interp/JsInterp.ets');

ok('拦截前三方标识符前先检查对象自己有没有该方法',
  /ident === 'source' \|\| ident === 'book' \|\| ident === 'chapter'\) \{[\s\S]{0,900}?bound\.obj\.get\(calleeNode\.text\)/.test(interp));
ok('对象自带该方法时不走宿主分派（改走正常求值）',
  /ownFunction: boolean = false;[\s\S]{0,300}?if \(!ownFunction\) \{\s*return this\.callObjectBinding\(ident, calleeNode\.text, args\);/.test(interp));
ok('宿主分派兜底仍在（未注入时 source.getKey() 可用）',
  interp.includes('return this.callObjectBinding(ident, calleeNode.text, args);'));
ok('HOST_OBJECT_METHODS 未被删除',
  interp.includes('const HOST_OBJECT_METHODS: string[] = ['));

// ─────────────────────────────────────────────────────────────
console.log('\n== 2. SourceCacheStore：上限 + 落盘失败重试 ==');
// ─────────────────────────────────────────────────────────────
const cache = read('entry/src/main/ets/rule/engine/SourceCacheStore.ets');

ok('有条目数上限常量', cache.includes('const MAX_ENTRIES: number ='));
ok('有单值上限常量', cache.includes('const MAX_VALUE_CHARS: number ='));
ok('写入前检查单值上限', /if \(value\.length > MAX_VALUE_CHARS\) \{[\s\S]{0,200}?return;/.test(cache));
ok('超上限时按写入序淘汰', /private static evictIfNeeded\(keepKey: string\): void/.test(cache) &&
  cache.includes('mem.size > MAX_ENTRIES'));
ok('淘汰的键同步标记删除（否则下次启动又被读回来）',
  /mem\.delete\(k\);[\s\S]{0,120}?SourceCacheStore\.dirty\.set\(k, ''\)/.test(cache));
ok('落盘失败后自己重排一次（书源不再写新键也会重试）',
  /catch \(e\) \{[\s\S]{0,700}?SourceCacheStore\.scheduleFlush\(FLUSH_DELAY_MS \* SourceCacheStore\.flushRetry\)/.test(cache));
ok('重试有次数上限', cache.includes('MAX_FLUSH_RETRY') && cache.includes('SourceCacheStore.flushRetry < MAX_FLUSH_RETRY'));
ok('成功后重试计数归零', /SourceCacheStore\.flushRetry = 0;/.test(cache));
ok('scheduleFlush 支持自定义延迟（退避）',
  cache.includes('private static scheduleFlush(delayMs: number = FLUSH_DELAY_MS)'));

// ─────────────────────────────────────────────────────────────
console.log('\n== 2b. AppPrefs.setBatch 不再整批连坐 ==');
// ─────────────────────────────────────────────────────────────
const prefs = read('entry/src/main/ets/utils/AppPrefs.ets');
const setBatch = prefs.slice(prefs.indexOf('static async setBatch'), prefs.indexOf('static async setBatch') + 2200);
ok('逐条 catch 容错（单条失败不整批回滚）', setBatch.includes('.catch((raw: ESObject): void => {'));
ok('分批并行（保留吞吐）', setBatch.includes('const BATCH_SIZE: number ='));
ok('部分失败记日志', setBatch.includes('setBatch 部分失败'));
ok('throw 只抛 Error（arkts-limited-throw）', setBatch.includes('throw new Error('));

// ─────────────────────────────────────────────────────────────
console.log('\n== 3. 预取遇到 refreshContent 不写缓存 ==');
// ─────────────────────────────────────────────────────────────
const rbv = read('entry/src/main/ets/viewmodel/ReadBookViewModel.ets');
const prefetchFn = rbv.slice(rbv.indexOf('private async fetchRawForPrefetch'),
  rbv.indexOf('private async fetchRawForPrefetch') + 2400);

ok('预取路径也读 refresh 请求', prefetchFn.includes('takePendingRefreshes()'));
ok('要求刷新时返回空串（prefetchChapter 就不会写缓存）',
  /pending\.indexOf\('content'\) >= 0\) \{\s*return '';/.test(prefetchFn));
ok('prefetchChapter 仍是 text.length > 0 才写', /if \(text\.length > 0\) \{[\s\S]{0,200}?ChapterCache\.write/.test(rbv));

// ─────────────────────────────────────────────────────────────
console.log('\n== 4. 占位章自愈不再提前 return ==');
// ─────────────────────────────────────────────────────────────
ok('用 tocRefreshed 标志而非直接 return', rbv.includes('let tocRefreshed: boolean = false;') &&
  rbv.includes('tocRefreshed = refreshed && this.chapters.length > list.length;'));
ok('重拉成功后不再覆盖成旧占位表', /if \(!tocRefreshed\) \{\s*this\.chapters = list;/.test(rbv));
ok('替换规则加载仍在收尾里（267 行附近 loadReplaceRules 唯一调用）',
  (rbv.match(/await this\.loadReplaceRules\(\)/g) || []).length === 1);
ok('阅读进度定位仍在收尾里',
  rbv.includes('const index: number = this.clampIndex(book.durChapterIndex);') &&
  rbv.includes('this.pendingRestorePos = book.durChapterPos;'));
// 自愈内部 loadChapter(0) 会 saveProgress(true) 把 book 进度写成第 1 章，
// 必须自愈前先存、成功后还原，否则真机实测每次打开都回第 1 章。
ok('占位章自愈前保存真实进度', /const healIndex: number = book\.durChapterIndex;[\s\S]{0,120}?const healPos: number = book\.durChapterPos;/.test(rbv));
ok('自愈成功后还原进度（不被 saveProgress 的 0 覆盖）',
  /if \(tocRefreshed\) \{\s*book\.durChapterIndex = healIndex;\s*book\.durChapterPos = healPos;\s*\}/.test(rbv));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
