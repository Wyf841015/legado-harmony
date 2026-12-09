/**
 * `java.refresh*` 的请求记录与立即生效行为。
 *
 * 上游语义（legado AnalyzeRule / BaseSource）：
 *   · refreshTocUrl()  —— 只能在 ruleToc.preUpdateJs 里调，表示「目录地址过期，
 *                          请先重拉书籍详情再拉目录」。→ 记录 'tocUrl'，由
 *                          BookInfoViewModel.loadToc 消费（重拉详情一次）。
 *   · refreshContent() —— 正文是旧内容，要求重取。→ 记录 'content'，
 *                          由 ReadBookViewModel.loadRawContent 消费（清缓存重取一次）。
 *   · refreshExplore() —— **立即生效**：清该源的发现分类缓存，不需要上层配合。
 *
 * 本测试盯住「记录是否准确」与「refreshExplore 是否真的清了缓存」，
 * 上层的消费逻辑（重拉详情 / 重取正文）由各自的 VM 测试覆盖。
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const AnalyzeRuleMod = loadEts('rule/engine/AnalyzeRule.ets');
const AdapterMod = loadEts('rule/js/JsEvaluatorAdapter.ets');
const BaseSourceMod = loadEts('core/BaseSource.ets');
const SHARED = AdapterMod.SHARED_JS_EVALUATOR;

function newRule() {
  const r = new AnalyzeRuleMod.AnalyzeRule(SHARED);
  r.setContent('<html><body>x</body></html>', 'https://a.com/1');
  return r;
}

function main() {
  console.log('\n[A] 请求记录');
  {
    const r = newRule();
    eq(r.takePendingRefreshes().length, 0, '初始为空');
    r.getString('@js:java.refreshTocUrl()');
    const kinds = r.takePendingRefreshes();
    ok(kinds.indexOf('tocUrl') >= 0, 'refreshTocUrl 记录 tocUrl', kinds);
  }
  {
    const r = newRule();
    r.getString('@js:java.refreshContent()');
    const kinds = r.takePendingRefreshes();
    ok(kinds.indexOf('content') >= 0, 'refreshContent 记录 content', kinds);
  }
  {
    const r = newRule();
    r.getString('@js:java.refreshBookInfo()');
    ok(r.takePendingRefreshes().indexOf('bookInfo') >= 0, 'refreshBookInfo 记录 bookInfo');
  }
  {
    const r = newRule();
    r.getString('@js:java.refreshBookUrl()');
    ok(r.takePendingRefreshes().indexOf('bookUrl') >= 0, 'refreshBookUrl 记录 bookUrl');
  }
  {
    // 取走即清空：同一请求不会被消费两次
    const r = newRule();
    r.getString('@js:java.refreshContent()');
    eq(r.takePendingRefreshes().length, 1, '第一次取到 1 条');
    eq(r.takePendingRefreshes().length, 0, '取走后清空');
  }
  {
    // 重复调用去重
    const r = newRule();
    r.getString('@js:java.refreshContent()');
    r.getString('@js:java.refreshContent()');
    eq(r.takePendingRefreshes().length, 1, '重复请求只记一次');
  }

  console.log('\n[B] refreshExplore 立即清分类缓存');
  {
    const key = 'https://demo.com';
    BaseSourceMod.putExploreKindsCache(key, '["玄幻","都市"]');
    eq(BaseSourceMod.getExploreKindsCache(key), '["玄幻","都市"]', '预置分类缓存');
    // sourceVarKey 是书源级变量表的 key（= 书源地址），hostRequestRefresh 用它定位源
    const r = newRule();
    r.setSourceVarKey(key);
    r.getString('@js:java.refreshExplore()');
    eq(BaseSourceMod.getExploreKindsCache(key), '', 'refreshExplore 清掉了该源的分类缓存');
    // 仍然记录到 pendingRefreshes（上层若想顺带刷新发现页也能看到）
    ok(r.takePendingRefreshes().indexOf('explore') >= 0, '同时记录 explore 请求');
  }
  {
    // 别的源的缓存不该被误清
    const a = 'https://a-demo.com';
    const b = 'https://b-demo.com';
    BaseSourceMod.putExploreKindsCache(a, 'A');
    BaseSourceMod.putExploreKindsCache(b, 'B');
    const r = newRule();
    r.setSourceVarKey(a);
    r.getString('@js:java.refreshExplore()');
    eq(BaseSourceMod.getExploreKindsCache(a), '', 'A 被清');
    eq(BaseSourceMod.getExploreKindsCache(b), 'B', 'B 不受影响');
  }

  report('refresh* 请求记录');
}

main();
