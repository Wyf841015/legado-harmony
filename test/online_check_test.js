/**
 * 书源在线体检（service/OnlineSourceChecker.ets）的单元测试。
 * 覆盖：配置默认值/开关、汇总统计、6 项判定的失败分支、取消。
 * 真请求链依赖 AnalyzeUrl/AnalyzeRule，已在 search_viewmodel_test 等覆盖；
 * 这里用 HTTP_STUB 验证 checkOne 对 HTTP 结果的判定口径。
 */
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS, STUBS, HTTP_STUB } = U;

/* loadEts 对非相对 spec 直接 require，需拦截 @kit.* */
const KIT_STUBS = {
  '@kit.NetworkKit': { http: {} },
  '@kit.ArkTS': { util: {} },
  '@kit.BasicServicesKit': { BusinessError: class {} },
  '@kit.ArkData': { preferences: {} },
  '@kit.AbilityKit': { common: {} },
  '@kit.ArkUI': {},
  '@kit.CoreFileKit': {},
};
const origLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (KIT_STUBS[request] !== undefined) {
    return KIT_STUBS[request];
  }
  if (typeof request === 'string' && request.startsWith('@kit.')) {
    return {};
  }
  if (typeof request === 'string' && request.endsWith('.so')) {
    return {};
  }
  return origLoad.apply(this, arguments);
};

/* 设置存储替身：内存表，默认空 → 走 OnlineCheckConfig 默认值。
   注意模块只加载一次，类引用在 loadEts 时就捕获了，
   所以「迁移用例」要改的是这张表，不能替换 STUBS。 */
const PREFS = new Map();
STUBS[path.join(ETS, 'utils/PrefsSettingsStore.ets')] = {
  PrefsSettingsStore: class {
    readString(k) { return PREFS.get(k) || ''; }
    writeString(k, v) { PREFS.set(k, v); }
  }
};

/* ai_test_util 的 HttpRequest 替身早于 limiterKey/concurrentRate 改动，补链式方法 */
HTTP_STUB.HttpRequest.prototype.setLimiterKey = function (key) {
  this.limiterKey = key;
  return this;
};
HTTP_STUB.HttpRequest.prototype.setConcurrentRate = function (rate) {
  this.concurrentRate = rate;
  return this;
};

const OC = loadEts(path.join(ETS, 'service/OnlineSourceChecker.ets'));
const {
  OnlineCheckConfig, OnlineCheckRow, OnlineCheckSummary, OnlineSourceChecker,
  OnlineCheckItem, ONLINE_CHECK_KEYS, onlineCheckLabel
} = OC;
const { BookSource } = loadEts(path.join(ETS, 'core/BookSource.ets'));

function only(mask) {
  const c = new OnlineCheckConfig();
  c.checkDomain = mask.indexOf('domain') >= 0;
  c.checkSearch = mask.indexOf('search') >= 0;
  c.checkDiscovery = mask.indexOf('discovery') >= 0;
  c.checkInfo = mask.indexOf('info') >= 0;
  c.checkCategory = mask.indexOf('category') >= 0;
  c.checkContent = mask.indexOf('content') >= 0;
  return c;
}

function sourceWith(url, name) {
  const s = new BookSource();
  s.bookSourceUrl = url;
  s.bookSourceName = name || '测试源';
  return s;
}

async function main() {
  console.log('\n== 1. 配置默认值与开关 ==');
  {
    const c = new OnlineCheckConfig();
    eq(c.timeoutSeconds, 15, '默认超时 15s');
    eq(c.threadCount, 8, '默认 8 线程（多线程全扫）');
    eq(c.quickMode, true, '默认快速模式开');
    eq(c.limit, 0, '默认 limit=0 → 全扫（不再只查 20 个）');
    eq(c.autoDisable, true, '默认体检不通过就自动禁用');
    eq(c.checkDomain, false, '域名默认关');
    eq(c.checkSearch, true, '搜索默认开');
    eq(c.checkContent, true, '正文默认开');
    eq(ONLINE_CHECK_KEYS.length, 6, '6 个检查项');
    eq(onlineCheckLabel('domain'), '域名', '中文名');
    eq(onlineCheckLabel('content'), '正文', '中文名');
    eq(c.enabled('search'), true, 'enabled(search)');
    eq(c.enabled('nope'), false, 'enabled(未知)');
    eq(c.anyEnabled(), true, 'anyEnabled');
    const none = only([]);
    eq(none.anyEnabled(), false, '全关时 anyEnabled=false');
  }

  console.log('\n== 2. 汇总统计 ==');
  {
    const s = new OnlineCheckSummary(only(['search', 'content']));
    s.total = 3;
    const r1 = new OnlineCheckRow();
    r1.sourceName = 'A';
    const i1 = new OnlineCheckItem(); i1.key = 'search'; i1.status = 'pass'; r1.items.push(i1);
    const i2 = new OnlineCheckItem(); i2.key = 'content'; i2.status = 'fail'; r1.items.push(i2);
    const r2 = new OnlineCheckRow();
    r2.sourceName = 'B';
    const i3 = new OnlineCheckItem(); i3.key = 'search'; i3.status = 'pass'; r2.items.push(i3);
    const i4 = new OnlineCheckItem(); i4.key = 'content'; i4.status = 'pass'; r2.items.push(i4);
    s.addRow(r1);
    s.addRow(r2);
    eq(s.rows.length, 2, '两行');
    eq(s.passByKey.get('search'), 2, '搜索通过 2');
    eq(s.passByKey.get('content'), 1, '正文通过 1');
    eq(s.failByKey.get('content'), 1, '正文失败 1');
    eq(r1.item('search').status, 'pass', 'item(key) 命中');
    eq(r1.item('nope'), null, 'item(key) 未命中');
    ok(s.line().indexOf('total=3') >= 0, '汇总行含 total');
    ok(r1.line(1, 3).indexOf('[ONCHECK] 1/3') >= 0, '单行摘要格式');
  }

  console.log('\n== 3. domain：HTTP 结果判定 ==');
  {
    HTTP_STUB.HttpClient.calls.length = 0;
    HTTP_STUB.HttpClient.next = { ok: true, code: 200, body: 'hello', error: '' };
    const row = await OnlineSourceChecker.checkOne(
      sourceWith('https://a.test'), only(['domain']));
    const it = row.item('domain');
    eq(it.status, 'pass', '200 → pass');
    eq(it.detail, '5B', '响应体大小');
    eq(HTTP_STUB.HttpClient.calls.length, 1, '发出 1 个请求');

    HTTP_STUB.HttpClient.calls.length = 0;
    HTTP_STUB.HttpClient.next = { ok: false, code: 503, body: '', error: 'unavailable' };
    const row2 = await OnlineSourceChecker.checkOne(
      sourceWith('https://b.test'), only(['domain']));
    eq(row2.item('domain').status, 'fail', '503 → fail');
    eq(row2.item('domain').detail, 'HTTP 503', '失败原因含状态码');

    const row3 = await OnlineSourceChecker.checkOne(
      sourceWith(''), only(['domain']));
    eq(row3.item('domain').status, 'fail', '空地址 → fail');
  }

  console.log('\n== 4. 缺规则时各 check 失败分支 ==');
  {
    const src = sourceWith('https://a.test');
    const row = await OnlineSourceChecker.checkOne(src, only(['search', 'discovery', 'category', 'content']));
    eq(row.item('search').status, 'fail', '无 searchUrl → search fail');
    eq(row.item('discovery').status, 'fail', '无 exploreUrl → discovery fail');
    eq(row.item('category').status, 'fail', '无 exploreUrl → category fail');
    eq(row.item('content').status, 'fail', '链路断 → content fail');

    src.exploreUrl = 'not-a-json-array';
    const row2 = await OnlineSourceChecker.checkOne(src, only(['discovery', 'category']));
    eq(row2.item('discovery').detail, 'exploreUrl 不是合法 JSON 数组', '非法 exploreUrl 提示');
    eq(row2.item('category').detail, 'exploreUrl 不是合法 JSON 数组', 'category 同样提示');
  }

  console.log('\n== 5. 关闭的项不出现在结果里 ==');
  {
    const row = await OnlineSourceChecker.checkOne(
      sourceWith('https://a.test'), only(['domain']));
    eq(row.items.length, 1, '只开 domain 时只有 1 项');
    eq(row.item('search'), null, 'search 未跑');
    eq(row.passCount() + row.failCount(), row.items.length, '计数守恒');
  }

  console.log('\n== 6. 取消：后续源不再启动 ==');
  {
    OnlineSourceChecker.resetCancel();
    HTTP_STUB.HttpClient.next = { ok: true, code: 200, body: 'ok', error: '' };
    const cfg = only(['domain']);
    cfg.threadCount = 1;   // 串行，便于观察取消后的停止点
    cfg.limit = 4;
    const srcs = [
      sourceWith('https://a.test', 'A'), sourceWith('https://b.test', 'B'),
      sourceWith('https://c.test', 'C'), sourceWith('https://d.test', 'D')
    ];
    const summary = await OnlineSourceChecker.check(srcs, cfg, () => {
      OnlineSourceChecker.cancel();   // 第一个源完成后取消
    });
    eq(OnlineSourceChecker.isCancelled(), true, 'cancel 置位');
    eq(summary.total, 4, 'total 仍是候选数');
    eq(summary.rows.length, 1, '取消后只完成 1 个源');
    OnlineSourceChecker.resetCancel();
    eq(OnlineSourceChecker.isCancelled(), false, 'resetCancel 复位');
  }

  console.log('\n== 7. check() 正常批量执行 ==');
  {
    HTTP_STUB.HttpClient.calls.length = 0;
    HTTP_STUB.HttpClient.next = { ok: true, code: 200, body: 'ok', error: '' };
    const cfg = only(['domain']);
    cfg.threadCount = 2;
    cfg.limit = 3;
    const srcs = [
      sourceWith('https://a.test', 'A'),
      sourceWith('https://b.test', 'B'),
      sourceWith('https://c.test', 'C'),
      sourceWith('https://d.test', 'D'),
    ];
    let progress = 0;
    const summary = await OnlineSourceChecker.check(srcs, cfg, () => { progress++; });
    eq(summary.total, 3, 'limit=3 生效');
    eq(summary.rows.length, 3, '跑了 3 个源');
    eq(summary.passByKey.get('domain'), 3, '3 个 domain 通过');
    eq(progress, 3, '进度回调 3 次');
  }
  await unavailableCases();
  await migrateCase();
  await variableStoreCase();
  await resourceCases();
}

/* ── 资源边界：桶上限 / errorRow / 大规模扫描不出未捕获拒绝 ── */
async function resourceCases() {
  console.log('\n== 9. 资源边界：限流桶上限 / 异常兜底 / 大规模扫描');

  // ① 限流桶不能无限增长（全扫几千源，每个书源 url 一个桶）
  {
    const { DomainLimiter } = loadEts(path.join(ETS, 'net/Semaphore.ets'));
    const lim = new DomainLimiter(8, 2);
    for (let i = 0; i < 3000; i++) {
      await lim.run('key' + i, async () => 1);
    }
    ok(lim.stats().bucketCount <= 2000,
      `3000 个 key 后桶数被压到 ${lim.stats().bucketCount}（上限 2000）`);
    const removed = lim.pruneIdleBuckets(100);
    ok(removed > 0 && lim.stats().bucketCount <= 100, '空闲桶可主动淘汰');
  }

  // ② 单源整体抛异常 → 兜底成失败行，不让 job reject
  {
    const src = sourceWith('https://e.test', '异常源');
    const row = OnlineSourceChecker.errorRow(src, new Error('boom'));
    eq(row.sourceUrl, 'https://e.test', 'errorRow 保留源地址');
    eq(row.items.length, ONLINE_CHECK_KEYS.length, 'errorRow 每个检查项一条');
    ok(row.failCount() === row.items.length, 'errorRow 全记失败');
    ok(OnlineSourceChecker.rowUnavailable(row), 'errorRow 判为不可用');
  }

  // ③ 大规模扫描：不抛、行数对得上、没有未捕获拒绝
  {
    const unhandled = [];
    const onUnhandled = (reason) => { unhandled.push(reason); };
    process.on('unhandledRejection', onUnhandled);
    const cfg = only('search');
    cfg.limit = 0;
    cfg.threadCount = 8;
    const srcs = [];
    for (let i = 0; i < 200; i++) {
      srcs.push(sourceWith(`https://s${i}.test`, `源${i}`));
    }
    const summary = await OnlineSourceChecker.check(srcs, cfg, null);
    eq(summary.total, 200, '全扫 200 个源');
    eq(summary.rows.length, 200, '每个源都产出一行结果');
    eq(unhandled.length, 0, '没有未捕获的 Promise 拒绝（否则整机会崩）');
    const filled = summary.rows.filter((r) => r.items.length > 0).length;
    eq(filled, 200, '每一行都有检查项（异常也被兜成失败项）');
    process.removeListener('unhandledRejection', onUnhandled);
  }
}

/* ── 共享变量表：体检不能让它无界增长 ── */
async function variableStoreCase() {
  console.log('\n== 7b. 共享变量表：容量上限 + 体检后释放');
  const { SourceVariableStore } = loadEts(path.join(ETS, 'rule/engine/SourceVariableStore.ets'));
  SourceVariableStore.clearAll();
  // 造 400 个源的变量（上限 256）
  for (let i = 0; i < 400; i++) {
    SourceVariableStore.of('https://v' + i + '.test').set('intro', 'x'.repeat(200));
  }
  ok(SourceVariableStore.size() <= 256, `变量表条目被压到 ${SourceVariableStore.size()}（上限 256）`);
  ok(SourceVariableStore.size() > 0, '仍保留最近的若干条');

  // drop 只删单条
  SourceVariableStore.of('https://keep.test').set('k', 'v');
  const before = SourceVariableStore.size();
  SourceVariableStore.drop('https://keep.test');
  eq(SourceVariableStore.size(), before - 1, 'drop 删掉一条');
  SourceVariableStore.clearAll();
  eq(SourceVariableStore.size(), 0, 'clearAll 清空');
}

/* ── 一次性迁移：老版本存过 limit=20 / threads=4 的要切成全扫 ── */
async function migrateCase() {
  console.log('\n== 8. 老配置迁移到全扫 ==');
  const saved = PREFS;
  saved.clear();
  saved.set('setting.source.onlineCheck.limit', '20');
  saved.set('setting.source.onlineCheck.threadCount', '4');
  const c = OnlineCheckConfig.load();
  eq(c.limit, 0, '老配置 limit=20 → 迁移成全扫');
  eq(c.threadCount, 8, '老配置 4 线程 → 迁移成 8 线程');
  eq(saved.get('setting.source.onlineCheck.fullScanMigrated'), '1', '迁移标记已落盘');

  // 迁移之后用户的修改要尊重：再存 30 个，重新 load 就该是 30
  saved.set('setting.source.onlineCheck.limit', '30');
  saved.set('setting.source.onlineCheck.threadCount', '12');
  const c2 = OnlineCheckConfig.load();
  eq(c2.limit, 30, '迁移后用户设的 30 保留');
  eq(c2.threadCount, 12, '迁移后用户设的 12 线程保留');
}

/* ── 不可用判定：任一开启项失败即不可用（自动禁用的判据） ── */
function rowWith(url, statuses) {
  const row = new OnlineCheckRow();
  row.sourceUrl = url;
  row.sourceName = url;
  for (const pair of statuses) {
    const it = new OnlineCheckItem();
    it.key = pair[0];
    it.status = pair[1];
    row.items.push(it);
  }
  return row;
}

async function unavailableCases() {
  console.log('\n== 6. 不可用判定 / 自动禁用候选 ==');
  ok(OnlineSourceChecker.rowUnavailable(rowWith('a', [['search', 'pass'], ['info', 'fail']])),
    '有 fail → 不可用');
  ok(!OnlineSourceChecker.rowUnavailable(rowWith('a', [['search', 'pass'], ['info', 'pass']])),
    '全 pass → 可用');
  ok(!OnlineSourceChecker.rowUnavailable(rowWith('a', [['search', 'pass'], ['info', 'skip']])),
    'skip 不算失败 → 可用（关掉的项不拖累判定）');
  ok(!OnlineSourceChecker.rowUnavailable(rowWith('a', [])), '空 items → 可用');

  const sum = new OnlineCheckSummary();
  sum.addRow(rowWith('bad', [['search', 'fail']]));
  sum.addRow(rowWith('good', [['search', 'pass']]));
  sum.addRow(rowWith('bad2', [['content', 'fail']]));
  eq(OnlineSourceChecker.unavailableUrls(sum).join(','), 'bad,bad2',
    '只挑出不可用源的 url，顺序同 rows');
}

main().then(() => U.finish(), U.guard);
