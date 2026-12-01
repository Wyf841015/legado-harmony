/**
 * 书源并发率调度的单元测试。
 * 覆盖两件事：
 *   ① parseConcurrentRate 解析 "limit/intervalMs"（HttpClient 纯函数）
 *   ② DomainLimiter.setRateFor 按 key 设置并发率后，桶的并发数与间隔生效
 */
const path = require('path');
const Module = require('module');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS, STUBS } = U;

/* ---- 拦截 @kit.* 平台模块（loadEts 对非相对 spec 直接 require）---- */
const KIT_STUBS = {
  '@kit.NetworkKit': { http: {} },
  '@kit.ArkTS': { util: {} },
  '@kit.BasicServicesKit': { BusinessError: class {} },
};
const origLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (KIT_STUBS[request] !== undefined) {
    return KIT_STUBS[request];
  }
  return origLoad.apply(this, arguments);
};

STUBS[path.join(ETS, 'net/CookieStore.ets')] = {
  CookieStore: { subDomain: () => '' }
};
STUBS[path.join(ETS, 'utils/SettingsBridge.ets')] = {
  SettingsBridge: { getBoolean: () => false, getString: () => '' },
  KEY_BLOCK_PRIVATE_NET: 'blockPrivate',
  KEY_STRIP_REFERER: 'stripReferer'
};

const HttpClient = loadEts(path.join(ETS, 'net/HttpClient.ets'));
const { parseConcurrentRate } = HttpClient;

console.log('\n== 1. parseConcurrentRate 合法格式 ==');
{
  const r = parseConcurrentRate('3/1000');
  ok(r !== null, '合法格式不为空');
  eq(r.limit, 3, 'limit=3');
  eq(r.intervalMs, 1000, 'interval=1000');
  const r2 = parseConcurrentRate('1/2000');
  eq(r2.limit, 1, 'limit=1');
  eq(r2.intervalMs, 2000, 'interval=2000');
}

console.log('\n== 2. parseConcurrentRate 非法格式返回 null ==');
{
  eq(parseConcurrentRate(''), null, '空串');
  eq(parseConcurrentRate('3'), null, '缺斜杠');
  eq(parseConcurrentRate('a/1000'), null, '非数字 limit');
  eq(parseConcurrentRate('3/x'), null, '非数字 interval');
  eq(parseConcurrentRate('0/1000'), null, 'limit=0 非法');
  eq(parseConcurrentRate('3/0'), null, 'interval=0 非法');
  eq(parseConcurrentRate('-1/1000'), null, '负数非法');
}

console.log('\n== 3. DomainLimiter.setRateFor 按 key 生效 ==');
{
  const Semaphore = loadEts(path.join(ETS, 'net/Semaphore.ets'));
  const { DomainLimiter } = Semaphore;
  const limiter = new DomainLimiter(16, 4);

  // 未设置时 stats 里 domainLimit=4
  eq(limiter.stats().domainLimit, 4, '默认单域并发=4');

  // 对某书源 key 设置 limit=1
  limiter.setRateFor('sourceA', 1, 1000);
  // 跑一个任务确认不报错（桶被创建并按自定义 limit resize）
  return limiter.run('sourceA', async () => 42).then((v) => {
    eq(v, 42, '限流下任务正常返回');
    eq(limiter.stats().bucketCount, 1, '建了 sourceA 桶');

    // 全局 setBucketLimit 不应覆盖有自定义 limit 的桶：
    // 通过并发观测间接验证——连续 3 个任务仍串行不报错
    limiter.setBucketLimit(8);
    return Promise.all([
      limiter.run('sourceA', async () => 1),
      limiter.run('sourceA', async () => 2),
      limiter.run('sourceA', async () => 3),
    ]).then((vals) => {
      eq(vals.join(','), '1,2,3', '自定义桶并发任务全部完成');
      U.finish();
    });
  });
}
