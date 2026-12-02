/**
 * CacheManageViewModel + DownloadViewModel 断言测试 —— 真源码转译后跑一遍
 *
 * 运行：node test/cache_download_viewmodel_test.js
 *
 * 两个 VM 是普通 class（端口注入），转译后在 Node 里用 Fake 端口跑真逻辑：
 *   · CacheManageViewModel：口径换算 / 钳制 / 保护名单 / 清理汇总 —— 全部真算；
 *   · DownloadViewModel：并发钳制 / 状态文案 / 进度文本 / 失败续传决策 —— 全部真算；
 *   · service/CacheManager.ets、service/BookDownloader.ets 用类型桩（VM 只依赖类型面，
 *     逻辑全在 VM 内，桩不影响断言有效性；服务层本体由 .compiler 全量检查覆盖）。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══ 1. 迷你模块加载器 ═══ */

const cache = new Map();

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

function resolveEts(fromFile, spec) {
  if (!spec.startsWith('.')) {
    return null;
  }
  const abs = path.resolve(path.dirname(fromFile), spec);
  return abs.endsWith('.ets') ? abs : abs + '.ets';
}

const STUBS = {};

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    const target = resolveEts(file, spec);
    if (target === null) {
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    if (STUBS[target] !== undefined) {
      return STUBS[target];
    }
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

/* ═══ 2. 类型桩：service/CacheManager（VM 只用它的类型面） ═══ */

const CACHE_MANAGER_STUB = {
  CacheBookEntry: class CacheBookEntry {
    constructor() {
      this.bookUrl = '';
      this.bookName = '';
      this.sizeText = '0 B';
      this.sizeBytes = 0;
      this.chapterCount = 0;
      this.lastWriteAt = 0;
    }
  },
  CacheOverview: class CacheOverview {
    constructor() {
      this.totalBytes = 0;
      this.sizeText = '0 B';
      this.bookCount = 0;
      this.chapterCount = 0;
      this.quotaBytes = 0;
      this.quotaText = '';
      this.usagePercent = 0;
    }
  },
  ClearResult: class ClearResult {
    constructor() {
      this.removedBooks = 0;
      this.removedChapters = 0;
      this.freedBytes = 0;
      this.freedText = '0 B';
      this.bookUrls = [];
      this.stillOverQuota = false;
    }
  },
  CacheManager: class CacheManager {},
};
STUBS[path.join(ETS, 'service/CacheManager.ets')] = CACHE_MANAGER_STUB;

/* ═══ 3. 类型桩：service/BookDownloader ═══ */

const BOOK_DOWNLOADER_STUB = {
  DownloadState: { IDLE: 0, RUNNING: 1, PAUSED: 2, COMPLETED: 3, CANCELLED: 4 },
  DownloadOptions: class DownloadOptions {
    constructor() {
      this.concurrency = 3;
    }
  },
  ChapterRef: class ChapterRef {
    constructor(url, title, index) {
      this.url = url;
      this.title = title;
      this.index = index;
    }
  },
  DownloadSnapshot: class DownloadSnapshot {
    constructor() {
      this.bookUrl = '';
      this.bookName = '';
      this.state = 0;
      this.total = 0;
      this.done = 0;
      this.failed = 0;
      this.success = 0;
      this.skipped = 0;
      this.running = 0;
      this.failedIndices = [];
      this.lastError = '';
      this.startedAt = 0;
      this.finishedAt = 0;
    }
    percent() {
      return this.total > 0 ? (this.done * 100) / this.total : 0;
    }
    hasFailures() {
      return this.failed > 0;
    }
  },
  HttpChapterContentProvider: class HttpChapterContentProvider {},
  BookDownloader: class BookDownloader {},
};
STUBS[path.join(ETS, 'service/BookDownloader.ets')] = BOOK_DOWNLOADER_STUB;

/* ═══ 4. 载入被测模块（真源码） ═══ */

const CacheVM = loadEts(path.join(ETS, 'viewmodel/CacheManageViewModel.ets'));
const DownloadVM = loadEts(path.join(ETS, 'viewmodel/DownloadViewModel.ets'));

/* ═══ 5. 断言小工具 ═══ */

let passed = 0;
let failed = 0;
const failures = [];

function check(group, name, actual, expected) {
  const ok = Object.is(actual, expected);
  if (ok) {
    passed += 1;
  } else {
    failed += 1;
    failures.push(`[${group}] ${name}\n      期望: ${JSON.stringify(expected)}\n      实际: ${JSON.stringify(actual)}`);
  }
}

function checkDeep(group, name, actual, expected) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    passed += 1;
  } else {
    failed += 1;
    failures.push(`[${group}] ${name}\n      期望: ${e}\n      实际: ${a}`);
  }
}

function checkTrue(group, name, cond) {
  if (cond) {
    passed += 1;
  } else {
    failed += 1;
    failures.push(`[${group}] ${name} 期望真，实际假`);
  }
}

/* ═══ 6. Fake 端口 ═══ */

class FakeCacheStore {
  constructor(entries, overview) {
    this.entries = entries;
    this.overviewData = overview;
    this.calls = [];
    this.clearByAgeProtect = null;
  }
  async overview(quotaBytes) {
    this.calls.push(['overview', quotaBytes]);
    return this.overviewData;
  }
  async listBooks() {
    this.calls.push(['listBooks']);
    return this.entries;
  }
  async clearBook(bookUrl) {
    this.calls.push(['clearBook', bookUrl]);
    const r = new CacheVM.formatBytes ? new CACHE_MANAGER_STUB.ClearResult() : new CACHE_MANAGER_STUB.ClearResult();
    const entry = this.entries.find((e) => e.bookUrl === bookUrl);
    r.removedBooks = 1;
    r.removedChapters = entry ? entry.chapterCount : 0;
    r.freedBytes = entry ? entry.sizeBytes : 0;
    r.freedText = CacheVM.formatBytes(r.freedBytes);
    r.bookUrls = [bookUrl];
    return r;
  }
  async clearAll() {
    this.calls.push(['clearAll']);
    return new CACHE_MANAGER_STUB.ClearResult();
  }
  async clearByAge(days, protectBookUrls) {
    this.calls.push(['clearByAge', days, protectBookUrls]);
    this.clearByAgeProtect = protectBookUrls;
    const r = new CACHE_MANAGER_STUB.ClearResult();
    r.removedChapters = 5;
    r.freedBytes = 2048;
    r.freedText = CacheVM.formatBytes(2048);
    return r;
  }
  async enforceQuota(maxBytes, protectBookUrls) {
    this.calls.push(['enforceQuota', maxBytes, protectBookUrls.length]);
    const r = new CACHE_MANAGER_STUB.ClearResult();
    r.stillOverQuota = true;
    return r;
  }
}

class MapSettingsStore {
  constructor(data) {
    this.data = data || new Map();
  }
  readString(key, fallback) {
    const v = this.data.get(key);
    return v === undefined ? fallback : v;
  }
  writeString(key, value) {
    this.data.set(key, value);
  }
}

class FakeDownloader {
  constructor(snapshot) {
    this.snap = snapshot;
    this.calls = [];
    this.active = false;
    this.paused = false;
    this.failedRecord = [3, 7];
  }
  getOptions() {
    return { concurrency: 5 };
  }
  setConcurrency(n) {
    this.calls.push(['setConcurrency', n]);
  }
  snapshot() {
    this.calls.push(['snapshot']);
    return this.snap;
  }
  isActive() {
    return this.active;
  }
  isPaused() {
    return this.paused;
  }
  pause() {
    this.calls.push(['pause']);
    this.paused = true;
  }
  resumeDownload() {
    this.calls.push(['resumeDownload']);
    this.paused = false;
  }
  cancel() {
    this.calls.push(['cancel']);
    this.active = false;
  }
  async awaitCompletion() {
    return this.snap;
  }
  async start(bookUrl, chapters) {
    this.calls.push(['start', bookUrl, chapters.length]);
    return this.snap;
  }
  async startResume(bookUrl, chapters) {
    this.calls.push(['startResume', bookUrl, chapters.length]);
    return this.snap;
  }
  async loadFailedIndices(bookUrl) {
    return this.failedRecord.slice();
  }
  async clearFailedRecord(bookUrl) {
    this.calls.push(['clearFailedRecord', bookUrl]);
    this.failedRecord = [];
    return true;
  }
}

/* ═══ 7. 纯函数断言 ═══ */

check('clampPercent', 'NaN → 0', CacheVM.clampPercent(Number.NaN), 0);
check('clampPercent', '负数 → 0', CacheVM.clampPercent(-5), 0);
check('clampPercent', '150 → 100', CacheVM.clampPercent(150), 100);
check('clampPercent', '63.7 原样', CacheVM.clampPercent(63.7), 63.7);

check('normalizeAgeDays', 'NaN → 默认 30', CacheVM.normalizeAgeDays(Number.NaN), 30);
check('normalizeAgeDays', '0 → 1（下限）', CacheVM.normalizeAgeDays(0), 1);
check('normalizeAgeDays', '-3 → 1', CacheVM.normalizeAgeDays(-3), 1);
check('normalizeAgeDays', '400 → 365（上限）', CacheVM.normalizeAgeDays(400), 365);
check('normalizeAgeDays', '30.9 → 30（取整）', CacheVM.normalizeAgeDays(30.9), 30);

check('normalizeQuotaMb', 'NaN → 0', CacheVM.normalizeQuotaMb(Number.NaN), 0);
check('normalizeQuotaMb', '-1 → 0', CacheVM.normalizeQuotaMb(-1), 0);
check('normalizeQuotaMb', '100.9 → 100', CacheVM.normalizeQuotaMb(100.9), 100);
check('normalizeQuotaMb', '50000 → 40960', CacheVM.normalizeQuotaMb(50000), 40960);

check('formatBytes', '0 → "0 B"', CacheVM.formatBytes(0), '0 B');
check('formatBytes', 'NaN → "0 B"', CacheVM.formatBytes(Number.NaN), '0 B');
check('formatBytes', '999 → "999 B"', CacheVM.formatBytes(999), '999 B');
check('formatBytes', '1024 → "1.0 KB"', CacheVM.formatBytes(1024), '1.0 KB');
check('formatBytes', '1536 → "1.5 KB"', CacheVM.formatBytes(1536), '1.5 KB');
check('formatBytes', '1048576 → "1.0 MB"', CacheVM.formatBytes(1048576), '1.0 MB');
check('formatBytes', '3GB → "3.0 GB"', CacheVM.formatBytes(3 * 1024 * 1024 * 1024), '3.0 GB');

/* 设置恢复：脏 JSON / 去重 */
{
  const s = new MapSettingsStore(new Map([
    [CacheVM.CACHE_KEY_PROTECTED, '["a","b","a",5,""]'],
    [CacheVM.CACHE_KEY_AGE_DAYS, 'abc'],
    [CacheVM.CACHE_KEY_QUOTA_MB, '999'],
  ]));
  const vm = new CacheVM.CacheManageViewModel(new FakeCacheStore([], new CACHE_MANAGER_STUB.CacheOverview()), s);
  checkDeep('loadSettings', '脏 JSON 去重', vm.protectedUrls, ['a', 'b']);
  check('loadSettings', '脏数字 → 默认 30', vm.ageDays, 30);
  check('loadSettings', '999 在合法区间 → 999', vm.quotaMb, 999);
}

/* toggleProtect 落盘 */
{
  const s = new MapSettingsStore();
  const vm = new CacheVM.CacheManageViewModel(new FakeCacheStore([], new CACHE_MANAGER_STUB.CacheOverview()), s);
  vm.toggleProtect('u1');
  vm.toggleProtect('u2');
  vm.toggleProtect('u1');
  checkDeep('toggleProtect', '加→去→加去重', vm.protectedUrls, ['u2']);
  checkTrue('toggleProtect', '已写入设置', s.data.has(CacheVM.CACHE_KEY_PROTECTED));
  check('isProtected', 'u2 受保护', vm.isProtected('u2'), true);
  vm.toggleProtect('u2');
  check('isProtected', '取消后不受保护', vm.isProtected('u2'), false);
}

/* buildRows：搜索 / 仅未保护 / 排序 */
function entry(url, name, sizeBytes, chapters, lastWriteAt) {
  const e = new CACHE_MANAGER_STUB.CacheBookEntry();
  e.bookUrl = url;
  e.bookName = name;
  e.sizeBytes = sizeBytes;
  e.sizeText = CacheVM.formatBytes(sizeBytes);
  e.chapterCount = chapters;
  e.lastWriteAt = lastWriteAt;
  return e;
}
{
  const store = new FakeCacheStore([
    entry('u1', '斗破苍穹', 1024, 10, 100),
    entry('u2', '凡人修仙传', 2048, 20, 300),
    entry('u3', '斗罗大陆', 4096, 30, 200),
  ], new CACHE_MANAGER_STUB.CacheOverview());
  const vm = new CacheVM.CacheManageViewModel(store, new MapSettingsStore());
  vm.toggleProtect('u2');
  vm.setRawEntries(store.entries);
  vm.refilter();
  check('buildRows', '默认按 lastWriteAt 倒序', vm.rows.map((r) => r.bookUrl).join(','), 'u2,u3,u1');
  vm.setSearchText('斗');
  check('buildRows', '搜索命中 2 本', vm.rows.length, 2);
  vm.setSearchText('');
  vm.setOnlyUnprotected(true);
  check('buildRows', '仅未保护排除 u2', vm.rows.map((r) => r.bookUrl).join(','), 'u3,u1');
}

/* clearBook：受保护拒绝 + clearAll + clearByAge + enforceQuota + refresh 错误路径
 * （全部放同一个 IIFE 顺序执行：并发 IIFE 会交错共享微任务时序，断言不可靠） */
(async () => {
  {
    const store = new FakeCacheStore([
      entry('u1', '书一', 1024, 10, 1),
      entry('u2', '书二', 2048, 20, 2),
    ], new CACHE_MANAGER_STUB.CacheOverview());
    const vm = new CacheVM.CacheManageViewModel(store, new MapSettingsStore());
    vm.toggleProtect('u1');
    await vm.refresh();
    await vm.clearBook('u1');
    checkTrue('clearBook', '受保护的书没有发起清理',
      !store.calls.some((c) => c[0] === 'clearBook'));
    checkTrue('clearBook', '给出拒绝提示', vm.toastText.indexOf('保护') >= 0);
    await vm.clearBook('u2');
    check('clearBook', '释放文本来自 freedBytes', vm.lastClear.freedText, '2.0 KB');
    checkTrue('clearBook', '清理后刷新了总览',
      store.calls.filter((c) => c[0] === 'overview').length >= 2);
  }

  /* clearAll：跳过保护书并汇总 */
  {
    const store = new FakeCacheStore([
      entry('u1', '书一', 1024, 10, 1),
      entry('u2', '书二', 2048, 20, 2),
    ], new CACHE_MANAGER_STUB.CacheOverview());
    const vm = new CacheVM.CacheManageViewModel(store, new MapSettingsStore());
    vm.toggleProtect('u1');
    await vm.refresh();
    await vm.clearAll();
    const cleared = store.calls.filter((c) => c[0] === 'clearBook').map((c) => c[1]);
    checkDeep('clearAll', '只清未保护的书', cleared, ['u2']);
    check('clearAll', '汇总 freedBytes', vm.lastClear.freedText, '2.0 KB');
  }

  /* clearByAge：保护名单透传 */
  {
    const store = new FakeCacheStore([], new CACHE_MANAGER_STUB.CacheOverview());
    const vm = new CacheVM.CacheManageViewModel(store, new MapSettingsStore());
    vm.toggleProtect('p1');
    vm.setAgeDays(15);
    await vm.clearByAge();
    const byAge = store.calls.filter((c) => c[0] === 'clearByAge')[0];
    checkDeep('clearByAge', '天数+名单透传', byAge ? byAge.slice(1) : [], [15, ['p1']]);
  }

  /* enforceQuota：0 配额 no-op */
  {
    const store = new FakeCacheStore([], new CACHE_MANAGER_STUB.CacheOverview());
    const vm = new CacheVM.CacheManageViewModel(store, new MapSettingsStore());
    await vm.enforceQuota();
    check('enforceQuota', '0 配额不发起请求', store.calls.length, 0);
    vm.setQuotaMb(100);
    await vm.enforceQuota();
    check('enforceQuota', '配额字节数换算', store.calls[0][1], 100 * 1024 * 1024);
  }

  /* refresh：错误路径 */
  {
    const store = new FakeCacheStore([], new CACHE_MANAGER_STUB.CacheOverview());
    const vm = new CacheVM.CacheManageViewModel(store, new MapSettingsStore());
    store.listBooks = async () => { throw new Error('boom'); };
    await vm.refresh();
    checkTrue('refresh', '错误落到 errorText', vm.errorText.indexOf('boom') >= 0);
    check('refresh', 'busy 复位', vm.busy, false);
  }
})();

/* ═══ 8. DownloadViewModel 纯函数 ═══ */

check('normalizeConcurrency', 'NaN → 3', DownloadVM.normalizeConcurrency(Number.NaN), 3);
check('normalizeConcurrency', '0 → 1', DownloadVM.normalizeConcurrency(0), 1);
check('normalizeConcurrency', '33 → 32', DownloadVM.normalizeConcurrency(33), 32);
check('normalizeConcurrency', '5 原样', DownloadVM.normalizeConcurrency(5), 5);
check('normalizeConcurrency', '自定义兜底 8', DownloadVM.normalizeConcurrency(Number.NaN, 8), 8);

check('downloadStateLabel', 'IDLE', DownloadVM.downloadStateLabel(0), '空闲');
check('downloadStateLabel', 'RUNNING', DownloadVM.downloadStateLabel(1), '下载中');
check('downloadStateLabel', 'PAUSED', DownloadVM.downloadStateLabel(2), '已暂停');
check('downloadStateLabel', 'COMPLETED', DownloadVM.downloadStateLabel(3), '已完成');
check('downloadStateLabel', 'CANCELLED', DownloadVM.downloadStateLabel(4), '已取消');

check('progressText', '0/0 → 0% (0/0)', DownloadVM.progressText(0, 0), '0% (0/0)');
check('progressText', '50/100', DownloadVM.progressText(50, 100), '50% (50/100)');
check('progressText', '120/100 → 100% 封顶', DownloadVM.progressText(120, 100), '100% (120/100)');
check('progressText', 'NaN 分母 → 0%', DownloadVM.progressText(5, Number.NaN), '0% (5/0)');

check('failedIndicesText', '空 → 无', DownloadVM.failedIndicesText([]), '无');
check('failedIndicesText', '序号 1 基显示', DownloadVM.failedIndicesText([0, 3]), '1、4');
check('failedIndicesText', '超过 12 截尾',
  DownloadVM.failedIndicesText([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
  '1、2、3、4、5、6、7、8、9、10、11、12 等 13 章');

check('clampProgress', 'NaN → 0', DownloadVM.clampProgress(Number.NaN), 0);
check('clampProgress', '150 → 100', DownloadVM.clampProgress(150), 100);
check('clampProgress', '42.9 → 42', DownloadVM.clampProgress(42.9), 42);

/* ═══ 9. DownloadViewModel 行为（Fake 端口） ═══ */

function snap(bookUrl, state, total, done, failed, failedIndices) {
  const s = new BOOK_DOWNLOADER_STUB.DownloadSnapshot();
  s.bookUrl = bookUrl;
  s.bookName = '测试书';
  s.state = state;
  s.total = total;
  s.done = done;
  s.failed = failed;
  s.success = done - failed;
  s.skipped = 0;
  s.running = 1;
  s.failedIndices = failedIndices || [];
  return s;
}

(async () => {
  {
    const dl = new FakeDownloader(snap('u1', 1, 100, 60, 2, [3, 7]));
    const vm = new DownloadVM.DownloadViewModel(dl);
    check('applySnapshot', '状态文案', vm.stateLabel, '下载中');
    check('applySnapshot', '进度文本', vm.progressText, '60% (60/100)');
    check('applySnapshot', '失败序号文本', vm.failedText, '4、8');
    check('applySnapshot', '初始并发取自端口', vm.concurrency, 5);
    vm.refresh();
    checkTrue('refresh', '快照转发', dl.calls.some((c) => c[0] === 'snapshot'));
    vm.setConcurrency(0);
    check('setConcurrency', '0 钳到 1', vm.concurrency, 1);
    checkTrue('setConcurrency', '转发到端口', dl.calls.some((c) => c[0] === 'setConcurrency' && c[1] === 1));
    vm.setConcurrency(Number.NaN);
    check('setConcurrency', 'NaN 回退默认 3', vm.concurrency, 3);
  }

  /* start / busy 拦截 */
  {
    const dl = new FakeDownloader(snap('u1', 3, 10, 10, 0, []));
    const vm = new DownloadVM.DownloadViewModel(dl);
    const ch = [new BOOK_DOWNLOADER_STUB.ChapterRef('c1', '一', 0)];
    vm.setChapters(ch);
    await vm.start('u1', '测试书');
    checkTrue('start', '发起 start', dl.calls.some((c) => c[0] === 'start' && c[1] === 'u1' && c[2] === 1));
    check('start', '完成后状态文案', vm.stateLabel, '已完成');
    await vm.start('u1', '测试书');
    check('start', 'busy=false 时可重复发起',
      dl.calls.filter((c) => c[0] === 'start').length, 2);
    vm.busy = true;
    await vm.start('u1', '测试书');
    check('start', 'busy 拦截第三次', dl.calls.filter((c) => c[0] === 'start').length, 2);
    vm.busy = false;
    await vm.start('', []);
    check('start', '空 bookUrl 拒绝', dl.calls.filter((c) => c[0] === 'start').length, 2);
  }

  /* pause / resume / cancel 守卫（cancel 复测前重置 active，避免前置状态泄漏） */
  {
    const dl = new FakeDownloader(snap('u1', 0, 0, 0, 0, []));
    const vm = new DownloadVM.DownloadViewModel(dl);
    vm.pause();
    check('pause', '非 active 不发起 pause', dl.calls.filter((c) => c[0] === 'pause').length, 0);
    dl.active = true;
    vm.pause();
    check('pause', 'active 才发起', dl.calls.filter((c) => c[0] === 'pause').length, 1);
    check('pause', '端口 isPaused 转发', vm.downloaderPaused(), true);
    check('pausedLabel', '暂停中按钮文案', vm.pausedLabel(), '继续');
    vm.resume();
    check('resume', 'paused 才发起', dl.calls.filter((c) => c[0] === 'resumeDownload').length, 1);
    vm.resume();
    check('resume', '非 paused 不重复发起', dl.calls.filter((c) => c[0] === 'resumeDownload').length, 1);
    dl.active = false;
    vm.cancel();
    check('cancel', '非 active 不发起 cancel', dl.calls.filter((c) => c[0] === 'cancel').length, 0);
    dl.active = true;
    vm.cancel();
    check('cancel', 'active 才发起', dl.calls.filter((c) => c[0] === 'cancel').length, 1);
  }

  /* retryFailed：无失败 → 提示；有失败 → startResume 收到失败章节 + 成功后清记录 */
  {
    const dl = new FakeDownloader(snap('u1', 3, 10, 10, 2, [0, 2]));
    // startResume 返回全新成功快照（真实服务层续传后失败归零；Fake 的 snap 是共享引用）
    dl.startResume = async (bookUrl, chapters) => {
      dl.calls.push(['startResume', bookUrl, chapters.length]);
      return snap('u1', 3, 10, 12, 0, []);
    };
    const vm = new DownloadVM.DownloadViewModel(dl);
    const ch = [
      new BOOK_DOWNLOADER_STUB.ChapterRef('c1', '一', 0),
      new BOOK_DOWNLOADER_STUB.ChapterRef('c2', '二', 1),
      new BOOK_DOWNLOADER_STUB.ChapterRef('c3', '三', 2),
    ];
    vm.setChapters(ch);
    await vm.retryFailed('u1');
    const resume = dl.calls.find((c) => c[0] === 'startResume');
    checkTrue('retryFailed', '发起 startResume', resume !== undefined);
    check('retryFailed', '只重下失败的 2 章', resume ? resume[2] : -1, 2);
    check('retryFailed', '成功后续传提示', vm.toastText, '续传完成');
    checkTrue('retryFailed', '成功后清失败记录',
      dl.calls.some((c) => c[0] === 'clearFailedRecord' && c[1] === 'u1'));
  }
  {
    const dl = new FakeDownloader(snap('u1', 3, 10, 10, 0, []));
    dl.failedRecord = [];
    const vm = new DownloadVM.DownloadViewModel(dl);
    await vm.retryFailed('u1');
    check('retryFailed', '无失败记录直接提示', vm.toastText, '没有可续传的失败章节');
    checkTrue('retryFailed', '不发 startResume', !dl.calls.some((c) => c[0] === 'startResume'));
  }

  /* clearFailed：UI 立即归零 */
  {
    const dl = new FakeDownloader(snap('u1', 3, 10, 10, 2, [1]));
    const vm = new DownloadVM.DownloadViewModel(dl);
    await vm.clearFailed('u1');
    check('clearFailed', 'failedIndices 归零', vm.failedIndices.length, 0);
    check('clearFailed', 'failedText 归零', vm.failedText, '无');
  }
})();

/* ═══ 10. 汇总 ═══ */

setTimeout(() => {
  process.stdout.write(`\n通过 ${passed} / 失败 ${failed}\n`);
  if (failures.length > 0) {
    process.stdout.write('\n失败明细:\n' + failures.map((f) => '  ✗ ' + f).join('\n') + '\n');
    process.exit(1);
  }
  process.exit(0);
}, 200);
