/**
 * 搜索资源释放回归测试（静态断言）
 *
 * 运行：node test/search_resource_cleanup_test.js
 *
 * 背景（2026-12-07）：全量书源搜索 4000+ 源时的四个资源缺口：
 *   1. cancel() 只置标志，不销毁在飞 HTTP 请求（要等 15s/60s 超时）；
 *   2. 一次创建 4000 个 Promise + 闭包，取消后仍挂在 VM 上，页面退出也释放不了；
 *   3. 取消后队列里几千个等待者逐个空转；
 *   4. 结果数组无上限 + 排序每批重建。
 *
 * 修法：N 个 worker 循环取源（常驻 Promise 只有 N 个）、取消令牌贯穿到
 * HttpClient.perform、搜索专用短超时、结果上限 3000，并让取消时未开跑的源
 * 落「已取消」终态。本测试锁住这些结构，防止后续改回旧写法。
 */
'use strict';

const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8').replace(/\r\n/g, '\n');

const vmSrc = read('viewmodel/SearchViewModel.ets');
const urlSrc = read('rule/engine/AnalyzeUrl.ets');
const httpSrc = read('net/HttpClient.ets');

let pass = 0;
let fail = 0;
function ok(cond, name, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  ✗ ' + name + (extra !== undefined ? '  [' + extra + ']' : ''));
  }
}

/* ═══ 1. worker pool 取代 4000 个 Promise ═══ */
{
  ok(vmSrc.indexOf('class SearchWorkQueue') >= 0, '存在 SearchWorkQueue 任务队列');
  ok(vmSrc.indexOf('private async searchWorker(') >= 0, '存在 searchWorker 循环');
  // 断言原写死 `new SearchWorkQueue(runnable)`，但两阶段调度改造后
  // 实参已变成 normalSources / jsSources（代码早就变了，测试没跟上）
  ok(vmSrc.indexOf('new SearchWorkQueue(normalSources)') >= 0, 'search() 普通源阶段用 worker 队列');
  ok(vmSrc.indexOf('new SearchWorkQueue(jsSources)') >= 0, 'search() @js 阶段用 worker 队列');
  ok(vmSrc.indexOf('withPermit') < 0, '不再用 Semaphore.withPermit 逐源建 Promise');
  ok(vmSrc.indexOf('new Semaphore(') < 0, 'SearchViewModel 不再自建 Semaphore');
  ok(vmSrc.indexOf('this.peakConcurrency = workerCount') >= 0, '并发峰值按 worker 数统计');
}

/* ═══ 2. 取消令牌贯穿到 HTTP 层 ═══ */
{
  ok(vmSrc.indexOf('activeTokens: RequestCancellation[] = []') >= 0, 'VM 维护在飞令牌列表');
  ok(vmSrc.indexOf('this.activeTokens[i].cancel();') >= 0, 'cancel() 销毁所有在飞令牌');
  ok(vmSrc.indexOf('this.fetcher.fetch(this.buildRequest(source), cancellation)') >= 0,
    'fetch 调用传入取消令牌');
  // 请求结束后必须摘令牌，否则数组随源数增长
  const idx = vmSrc.indexOf('const cancellation: RequestCancellation = new RequestCancellation()');
  ok(idx >= 0, 'runOneSource 每源建令牌');
  ok(vmSrc.substring(idx, idx + 900).indexOf('this.activeTokens.splice(tokenIdx, 1)') >= 0,
    '请求结束后从令牌列表移除');
  ok(vmSrc.indexOf('cancellation?: RequestCancellation') >= 0,
    'SearchFetcher 新参数为可选（不破坏发现/详情调用方）');
}

/* ═══ 3. AnalyzeUrl → HttpClient 的传递链 ═══ */
{
  ok(urlSrc.indexOf('cancellation?: RequestCancellation') >= 0, 'AnalyzeUrlParams 接受取消令牌');
  ok(urlSrc.indexOf('private cancellation: RequestCancellation | null = null') >= 0,
    'AnalyzeUrl 保存取消令牌');
  ok(urlSrc.indexOf('req.cancellation = this.cancellation;') >= 0, 'toRequest 把令牌挂到 HttpRequest');
  ok(httpSrc.indexOf('class RequestCancellation') >= 0, 'HttpClient 提供 RequestCancellation');
  ok(httpSrc.indexOf('cancelToken.bind(request)') >= 0, 'perform 绑定令牌并在取消时 destroy');
}

/* ═══ 4. 短超时 + 结果上限 ═══ */
{
  ok(vmSrc.indexOf('SEARCH_READ_TIMEOUT: number = 20000') >= 0, '搜索读超时收紧到 20s');
  ok(vmSrc.indexOf('SEARCH_CONNECT_TIMEOUT: number = 10000') >= 0, '搜索连接超时收紧到 10s');
  ok(vmSrc.indexOf('readTimeout: SEARCH_READ_TIMEOUT') >= 0, '搜索超时传给 AnalyzeUrlParams');
  ok(vmSrc.indexOf('SEARCH_MAX_RESULTS: number = 3000') >= 0, '结果上限常量存在（下调到 3000 留内存余量）');
  ok(vmSrc.indexOf('this.results.length >= SEARCH_MAX_RESULTS') >= 0, 'mergeBooks 遵守上限');
}

/* ═══ 5. 取消的稳定性 ═══ */
{
  ok(vmSrc.indexOf('row.status === SearchSourceStatus.PENDING') >= 0,
    'cancel() 把未开跑的源标成已取消');
  ok(vmSrc.indexOf('this.activeTokens[i].cancel();') >= 0, '新一轮开始前兜底销毁遗留令牌');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
