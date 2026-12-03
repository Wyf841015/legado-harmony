/**
 * 在线体检的内存压力测试（Node 侧，离线，用 HTTP stub 不真发请求）。
 *
 * 目的：验证「全扫几千个源」时体检服务本身有没有无界增长。
 * 量的是：
 *   · process.memoryUsage().heapUsed 的峰值与增量
 *   · 限流桶数量（DomainLimiter.buckets）
 *   · summary.rows 的规模
 *
 * 注意：这里**测不到** ArkUI 的组件内存（那部分靠 VM 侧的行数上限来兜，
 * 已在 book_source_viewmodel_test 里断言）。这里只测 service 层。
 *
 * 用法：node test/online_check_memory_probe.js [源数量]
 */
'use strict';
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { loadEts, ETS, STUBS, HTTP_STUB } = U;

/* @kit.* 兜底（service 依赖 HttpClient/Prefs 等） */
const origLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (typeof request === 'string' && request.startsWith('@kit.')) {
    return {};
  }
  if (typeof request === 'string' && request.endsWith('.so')) {
    return {};
  }
  return origLoad.apply(this, arguments);
};

/* 设置存储替身：全默认值，且迁移标记已置位（不干扰本测） */
const PREFS = new Map();
PREFS.set('setting.source.onlineCheck.fullScanMigrated', '1');
STUBS[path.join(ETS, 'utils/PrefsSettingsStore.ets')] = {
  PrefsSettingsStore: class {
    readString(k) { return PREFS.get(k) || ''; }
    writeString(k, v) { PREFS.set(k, v); }
  }
};

/* HTTP 链补丁（ai_test_util 的 stub 早于这些改动） */
HTTP_STUB.HttpRequest.prototype.setLimiterKey = function (key) {
  this.limiterKey = key;
  return this;
};
HTTP_STUB.HttpRequest.prototype.setConcurrentRate = function (rate) {
  this.concurrentRate = rate;
  return this;
};

const OC = loadEts(path.join(ETS, 'service/OnlineSourceChecker.ets'));
const { OnlineSourceChecker, OnlineCheckConfig } = OC;
const { BookSource } = loadEts(path.join(ETS, 'core/BookSource.ets'));
const { HttpClient } = loadEts(path.join(ETS, 'net/HttpClient.ets'));

const N = Number(process.argv[2] || 1000);

function makeSource(i) {
  const s = new BookSource();
  s.bookSourceUrl = `https://src${i}.test`;
  s.bookSourceName = `源${i}`;
  s.searchUrl = 'https://x.test/search?q={{key}}';
  s.ruleSearch.bookList = '.list';
  s.ruleSearch.bookUrl = '.url';
  s.ruleSearch.name = '.name';
  return s;
}

function mb(n) {
  return `${(n / 1024 / 1024).toFixed(1)}MB`;
}

async function main() {
  const cfg = new OnlineCheckConfig();
  cfg.checkDomain = false;
  cfg.checkSearch = true;
  cfg.checkDiscovery = false;
  cfg.checkInfo = false;
  cfg.checkCategory = false;
  cfg.checkContent = false;
  cfg.threadCount = 8;
  cfg.limit = 0;

  // 预热一轮，避免把模块初始化算进增量
  await OnlineSourceChecker.check([makeSource(0), makeSource(1)], cfg, null);
  if (global.gc) {
    global.gc();
  }
  const base = process.memoryUsage().heapUsed;
  let peak = base;

  const sources = [];
  for (let i = 0; i < N; i++) {
    sources.push(makeSource(i));
  }

  const timer = setInterval(() => {
    const used = process.memoryUsage().heapUsed;
    if (used > peak) {
      peak = used;
    }
  }, 50);

  const t0 = Date.now();
  const summary = await OnlineSourceChecker.check(sources, cfg, null);
  const elapsed = Date.now() - t0;
  clearInterval(timer);
  if (global.gc) {
    global.gc();
  }
  const after = process.memoryUsage().heapUsed;

  console.log(`\n扫描 ${N} 个源，8 线程，耗时 ${elapsed}ms`);
  console.log(`  结果行数            : ${summary.rows.length}`);
  console.log(`  堆基线              : ${mb(base)}`);
  console.log(`  堆峰值              : ${mb(peak)}  (+${mb(peak - base)})`);
  console.log(`  扫描后堆（GC 后）    : ${mb(after)}  (+${mb(after - base)})`);
  console.log(`  每源平均增量        : ${((after - base) / N / 1024).toFixed(1)}KB`);
  const stats = HttpClient.limiterStats();
  console.log(`  限流桶数            : ${stats.bucketCount}`);
  console.log(`  每源桶数            : ${(stats.bucketCount / N).toFixed(2)}`);

  const perSourceKb = (after - base) / N / 1024;
  console.log('\n判定：');
  console.log(`  · 每源堆增量 ${perSourceKb.toFixed(1)}KB ` +
    `${perSourceKb < 8 ? '→ 正常（≤8KB/源）' : '→ ⚠ 偏高，全扫 3000 源会到 ' + ((perSourceKb * 3000) / 1024).toFixed(0) + 'MB'}`);
  console.log(`  · 限流桶 ${stats.bucketCount} ${stats.bucketCount <= 2000 ? '→ 已被上限压住' : '→ ⚠ 无界增长'}`);
}

main().then(() => process.exit(0), (e) => {
  console.error(e);
  process.exit(1);
});
