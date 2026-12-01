/**
 * 阅读记录三视图（viewmodel/ReadRecordViewModel.ets）单测。
 * 覆盖：按书/按天/按会话的聚合行、视图切换、排序与空态。
 */
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS, STUBS } = U;

const KIT_STUBS = {
  '@kit.NetworkKit': { http: {} },
  '@kit.ArkTS': { util: {} },
  '@kit.BasicServicesKit': { BusinessError: class {} },
  '@kit.ArkData': { relationalStore: {}, preferences: {} },
  '@kit.AbilityKit': { common: {} },
  '@kit.ArkUI': {},
  '@kit.CoreFileKit': {},
};
const origLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (KIT_STUBS[request] !== undefined) {
    return KIT_STUBS[request];
  }
  if (typeof request === 'string' && (request.startsWith('@kit.') || request.endsWith('.so'))) {
    return {};
  }
  return origLoad.apply(this, arguments);
};

/* ArkUI 装饰器在 Node 里没有运行时，给个空实现 */
globalThis.Observed = (target) => target;

const VM = loadEts(path.join(ETS, 'viewmodel/ReadRecordViewModel.ets'));
const {
  ReadRecordViewModel, ReadRecordRow,
  READ_RECORD_VIEW_BOOK, READ_RECORD_VIEW_DAY, READ_RECORD_VIEW_SESSION,
  READ_RECORD_VIEW_LABELS
} = VM;
const { ReadRecordDetailRow } = loadEts(path.join(ETS, 'data/dao/ReadRecordDao.ets'));
const { ReadRecordSession } = loadEts(path.join(ETS, 'core/ReadRecordSession.ets'));

function detail(date, book, time, words, last) {
  const d = new ReadRecordDetailRow();
  d.date = date; d.bookName = book; d.readTime = time;
  d.readWords = words; d.lastReadTime = last;
  return d;
}

function session(id, name, start, end, chapter, author) {
  const s = new ReadRecordSession();
  s.id = id; s.bookName = name; s.bookAuthor = author || '';
  s.startTime = start; s.endTime = end; s.words = chapter;
  return s;
}

function fakeDao(details, sessions) {
  return {
    async getAllDetails() { return details; },
    async getAllSessionsAllDevices() { return sessions; },
    async getReadRecordsSortedByLastRead() { return []; },
    async searchReadRecordsByLastRead() { return []; },
    async getTotalReadTime() { return 1234567; }
  };
}

console.log('\n== 1. 常量与行模型 ==');
{
  eq(READ_RECORD_VIEW_BOOK, 0, '按书=0');
  eq(READ_RECORD_VIEW_DAY, 1, '按天=1');
  eq(READ_RECORD_VIEW_SESSION, 2, '按会话=2');
  eq(READ_RECORD_VIEW_LABELS.length, 3, '三个标签');
  const r = new ReadRecordRow('书', '作者', 1000, 2000, '1分', '今天', 'session', 'session:1');
  eq(r.viewKind, 'session', 'viewKind 保留');
  eq(r.key, 'session:1', '显式 key 保留');
  const r2 = new ReadRecordRow('书', '作者', 1000, 2000, '1分', '今天');
  eq(r2.viewKind, 'book', '默认 viewKind=book');
  eq(r2.key, '书|作者|2000', '默认 key 规则');
}

console.log('\n== 2. 按天聚合：同日合并、按最后阅读倒序 ==');
{
  const rows = ReadRecordViewModel.rebuildDayRowsOf([
    detail('2026-11-29', 'A', 60000, 100, 1000),
    detail('2026-12-01', 'B', 120000, 200, 3000),
    detail('2026-12-01', 'C', 180000, 300, 2000)
  ]);
  eq(rows.length, 2, '两天两行');
  eq(rows[0].bookName, '12月1日', '最新日期在最前');
  eq(rows[0].bookAuthor, '2 本书 · 500 字', '书数/字数汇总');
  eq(rows[0].readTimeMs, 300000, '时长累加');
  eq(rows[0].durationText, '5 分', '时长文案');
  eq(rows[0].viewKind, 'day', 'viewKind=day');
  eq(rows[0].key, 'day:2026-12-01', 'key 带日期');
  eq(rows[1].bookName, '11月29日', '较旧日期在后');
  eq(rows[1].bookAuthor, '1 本书 · 100 字', '单行汇总');
}

console.log('\n== 3. 按会话：时长/章节/倒序 ==');
{
  const rows = ReadRecordViewModel.rebuildSessionRowsOf([
    session(1, 'A', 1000, 61000, 5, '甲'),
    session(2, 'B', 2000, 122000, 0, '乙')
  ]);
  eq(rows.length, 2, '两会话两行');
  eq(rows[0].bookName, 'B', '开始时间晚的在前');
  eq(rows[0].bookAuthor, '第 1 章', 'words+1 = 章节序号');
  eq(rows[0].readTimeMs, 120000, '时长 = end-start');
  eq(rows[0].durationText, '2 分', '时长文案');
  eq(rows[0].viewKind, 'session', 'viewKind=session');
  eq(rows[0].key, 'session:2', 'key 带会话 id');
  eq(rows[1].bookName, 'A', '另一会话');
  eq(rows[1].bookAuthor, '第 6 章', '章节换算');
}

console.log('\n== 4. 视图切换：清搜索/多选并按视图加载 ==');
async function switchTests() {
  const details = [detail('2026-12-01', 'A', 60000, 100, 3000)];
  const sessions = [session(1, 'B', 1000, 61000, 5, '')];
  const vm = new ReadRecordViewModel(fakeDao(details, sessions));
  eq(vm.viewMode, READ_RECORD_VIEW_BOOK, '默认按书');

  await vm.setViewMode(READ_RECORD_VIEW_DAY);
  eq(vm.viewMode, READ_RECORD_VIEW_DAY, '切到按天');
  eq(vm.rows.length, 1, '按天 1 行');
  eq(vm.rows[0].bookName, '12月1日', '日期行');
  eq(vm.totalCount, 1, 'totalCount 同步');
  eq(vm.isEmpty, false, '非空');
  eq(vm.totalDurationText, '20 分', '总时长独立聚合');

  await vm.setViewMode(READ_RECORD_VIEW_SESSION);
  eq(vm.viewMode, READ_RECORD_VIEW_SESSION, '切到按会话');
  eq(vm.rows[0].bookName, 'B', '会话行');
  eq(vm.rows[0].viewKind, 'session', 'viewKind 正确');

  vm.keyword = '搜索词';
  vm.isSearch = true;
  vm.isMultiSelect = true;
  vm.selectedKeys = ['x'];
  await vm.setViewMode(READ_RECORD_VIEW_BOOK);
  eq(vm.keyword, '', '切换清搜索');
  eq(vm.isMultiSelect, false, '切换清多选');
  eq(vm.selectedKeys.length, 0, '选中集合清空');

  const before = vm.rows.length;
  await vm.setViewMode(READ_RECORD_VIEW_BOOK);
  eq(vm.rows.length, before, '重复切同一视图不重载');
}

console.log('\n== 5. 空数据 ==');
async function emptyTests() {
  const vm = new ReadRecordViewModel(fakeDao([], []));
  await vm.setViewMode(READ_RECORD_VIEW_DAY);
  eq(vm.rows.length, 0, '空天视图');
  eq(vm.isEmpty, true, '空态置位');
  await vm.setViewMode(READ_RECORD_VIEW_SESSION);
  eq(vm.isEmpty, true, '空会话视图');
}

switchTests().then(emptyTests).then(() => U.finish(), U.guard);
