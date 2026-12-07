/**
 * 首页「累计阅读书籍价格」：豆瓣定价解析 + 聚合 + 限流 + 失败重试窗口。
 *
 * 需求：把「已读书籍」逐本查豆瓣定价、求和，独立一行显示在
 *       「累计阅读 / 阅读时长」下面。
 *
 * 本测试用**假 fetcher**（不联网）验证纯逻辑：
 *   · 定价文本 → 数值（豆瓣返回 "45.00元" / "CNY 45.00" / "1,280.00元"）
 *   · 汇总：total / priced / sum / pending 四个数的口径
 *   · 首屏只算缓存（快），后台补缺失（fetchMissing）
 *   · 并发不超过上限（豆瓣会限流）
 *   · 取不到的书 7 天内不重复请求（failed 标记）
 *
 * 跑法：node test/douban_price_sum_test.js
 */
const __ROOT = require("path").join(__dirname, "..");
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = path.resolve(__dirname, '../entry/src/main/ets');
let pass = 0;
let fail = 0;

function ok(name, cond, detail) {
  if (cond) {
    pass += 1;
    console.log(`  ✓ ${name}`);
  } else {
    fail += 1;
    console.log(`  ✗ ${name}${detail === undefined ? '' : ' — ' + detail}`);
  }
}

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
}

const cache = new Map();
function load(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const fn = new Function('exports', 'module', 'require', transpile(file));
  const req = (spec) => {
    if (spec.startsWith('@kit.')) return {};
    const target = path.resolve(path.dirname(file), spec).replace(/\.ets$/, '') + '.ets';
    if (!fs.existsSync(target)) return {};
    return load(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

const BP = load(path.join(ETS, 'core/bookmeta/BookPrice.ets'));
const AG = load(path.join(ETS, 'core/bookmeta/DoubanPriceAggregator.ets'));
const DAO = load(path.join(ETS, 'data/dao/DoubanMetaCacheDao.ets'));

async function main() {

/* ═══════════ 1. 定价文本解析 ═══════════ */

{
  const cases = [
    ['45.00元', 45],
    ['CNY 45.00', 45],
    ['¥45.00', 45],
    ['45', 45],
    ['1,280.00元', 1280],
    ['  38.5 元  ', 38.5],
    ['', 0],
    ['暂无', 0],
    ['0', 0],
    // 非人民币必须整条忽略（实测《白话易经》240 台币曾被算成 240 元）
    ['平装定价:240台币', 0],
    ['240台幣', 0],
    ['新台币 320 元', 0],
    ['HK$58', 0],
    ['58港币', 0],
    ['NT$300', 0],
    ['USD 20', 0],
    ['$20.00', 0],
    ['20 美元', 0],
  ];
  for (const [text, want] of cases) {
    const got = BP.parsePriceValue(text);
    ok(`解析 "${text}" → ${want}`, got === want, `实际 ${got}`);
  }
}

/* ═══════════ 2. 金额格式化 ═══════════ */

{
  ok(BP.formatPriceSum(0) === '0.00', '合计 0 → 0.00');
  ok(BP.formatPriceSum(45) === '45.00', '合计 45 → 45.00');
  ok(BP.formatPriceSum(1234.5) === '1234.50', '合计 1234.5 → 1234.50（万元以下不加千分位）');
  ok(BP.formatPriceSum(12345.6) === '12,345.60', '合计 12345.6 → 12,345.60');
  ok(BP.formatPriceSum(-5) === '0.00', '负数兜底为 0.00');
  ok(BP.formatPriceOne(45) === '45', '单本整数不补小数');
  ok(BP.formatPriceOne(45.5) === '45.50', '单本带小数补两位');
  ok(BP.formatPriceOne(0) === '', '单本无价返回空串');
}

/* ═══════════ 3. 聚合口径（全缓存） ═══════════ */

function row(query, priceValue, failed = 0, fetchedAt = Date.now()) {
  const r = new DAO.DoubanMetaCacheRow();
  r.query = query;
  r.priceValue = priceValue;
  r.failed = failed;
  r.fetchedAt = fetchedAt;
  return r;
}

{
  const c = new Map();
  c.set('书A', row('书A', 45));
  c.set('书B', row('书B', 38.5));
  // 书C 有缓存但确认无定价（failed，且在重试窗口内）
  c.set('书C', row('书C', 0, 1, Date.now()));

  const agg = new AG.DoubanPriceAggregator(c, async () => null);
  const s = agg.computeFromCache(['书A', '书B', '书C']);

  ok(s.total === 3, 'total = 3', s.total);
  ok(s.priced === 2, 'priced = 2（书C 无定价）', s.priced);
  ok(Math.abs(s.sum - 83.5) < 1e-6, 'sum = 83.5', s.sum);
  ok(s.pending === 0, 'pending = 0（都有结论，不再联网）', s.pending);
}

/* ═══════════ 4. 去重与空白书名 ═══════════ */

{
  const c = new Map();
  c.set('书A', row('书A', 45));
  const agg = new AG.DoubanPriceAggregator(c, async () => null);
  const s = agg.computeFromCache(['书A', ' 书A ', '', '   ']);
  ok(s.total === 1, '同一本书（含首尾空格）只算一次', s.total);
  ok(s.sum === 45, '空白书名被忽略，金额不受影响', s.sum);
}

/* ═══════════ 5. 缺书 → pending，补拉后 sum 增长 ═══════════ */

{
  const c = new Map();
  c.set('已缓存', row('已缓存', 45));
  let calls = 0;
  const fetcher = async (title) => {
    calls++;
    if (title === '有两本') return { title, author: '', price: '30.00元' };
    return null; // 其余查不到
  };
  const agg = new AG.DoubanPriceAggregator(c, fetcher, null, 1, Date.now());

  const before = agg.computeFromCache(['已缓存', '有两本', '查不到']);
  ok(before.pending === 2, '两本没缓存 → pending 2', before.pending);
  ok(Math.abs(before.sum - 45) < 1e-6, '首屏只算缓存 45', before.sum);

  const progress = [];
  const after = await agg.fetchMissing(['已缓存', '有两本', '查不到'], (p) => {
    progress.push({ priced: p.priced, sum: p.sum, pending: p.pending });
  });

  ok(calls === 2, '只请求缺失的 2 本（已缓存的不重查）', calls);
  ok(after.pending === 0, '补完后 pending 归零', after.pending);
  ok(after.priced === 2, 'priced = 2（一本有价、一本确认无价）', after.priced);
  ok(Math.abs(after.sum - 75) < 1e-6, 'sum = 45 + 30 = 75', after.sum);
  ok(progress.length === 2, '每拉完一本回调一次进度', progress.length);
  ok(progress[progress.length - 1].pending === 0, '最后一次进度 pending 已归零');
}

/* ═══════════ 6. 并发上限（豆瓣限流保护） ═══════════ */

{
  let inFlight = 0;
  let peak = 0;
  const fetcher = async (title) => {
    inFlight++;
    peak = Math.max(peak, inFlight);
    await new Promise((r) => setTimeout(r, 15));
    inFlight--;
    return { title, author: '', price: '10元' };
  };
  const agg = new AG.DoubanPriceAggregator(new Map(), fetcher, null, 2, Date.now());
  const titles = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];
  const final = await agg.fetchMissing(titles, () => {});
  ok(peak <= 2, '并发不超过 2', `峰值 ${peak}`);
  ok(final.priced === 8, '8 本全部取到', final.priced);
  ok(Math.abs(final.sum - 80) < 1e-6, 'sum = 80', final.sum);
}

/* ═══════════ 7. 失败记录的重试窗口（7 天） ═══════════ */

{
  const day = 24 * 3600 * 1000;
  const now = Date.now();

  // 3 天前失败 → 窗口内，不再请求
  const c1 = new Map();
  c1.set('旧失败', row('旧失败', 0, 1, now - 3 * day));
  let calls1 = 0;
  const agg1 = new AG.DoubanPriceAggregator(c1, async () => { calls1++; return null; }, null, 1, now);
  const s1 = agg1.computeFromCache(['旧失败']);
  ok(s1.pending === 0, '7 天内失败的不算 pending');
  await agg1.fetchMissing(['旧失败'], () => {});
  ok(calls1 === 0, '7 天内的失败记录不重复请求', calls1);

  // 8 天前失败 → 过期，重新试
  const c2 = new Map();
  c2.set('久失败', row('久失败', 0, 1, now - 8 * day));
  let calls2 = 0;
  const agg2 = new AG.DoubanPriceAggregator(c2, async (t) => {
    calls2++;
    return { title: t, author: '', price: '20元' };
  }, null, 1, now);
  ok(agg2.computeFromCache(['久失败']).pending === 1, '超过 7 天的失败重新计入 pending');
  const s2 = await agg2.fetchMissing(['久失败'], () => {});
  ok(calls2 === 1, '过期后重试一次', calls2);
  ok(Math.abs(s2.sum - 20) < 1e-6, '重试成功计入金额', s2.sum);
}

/* ═══════════ 8. fetcher 抛错不能打挂整批 ═══════════ */

{
  const c = new Map();
  const agg = new AG.DoubanPriceAggregator(c, async (t) => {
    if (t === '炸') throw new Error('network');
    return { title: t, author: '', price: '15元' };
  }, null, 1, Date.now());
  const s = await agg.fetchMissing(['炸', '正常'], () => {});
  ok(Math.abs(s.sum - 15) < 1e-6, '单个请求抛错，其它书照常统计', s.sum);
  ok(s.pending === 0, '抛错的那本被标为失败，不再 pending', s.pending);
}

/* ═══════════ 9. 建表 SQL：Schema 与 Migrations 必须一致 ═══════════ */

{
  const schema = fs.readFileSync(path.join(ETS, 'data/db/Schema.ets'), 'utf8');
  const mig = fs.readFileSync(path.join(ETS, 'data/db/Migrations.ets'), 'utf8');
  const cols = ['query', 'title', 'author', 'price', 'priceValue', 'fetchedAt', 'failed'];
  ok(schema.includes('SQL_CREATE_DOUBAN_META_CACHE'), 'Schema 有建表语句');
  ok(schema.includes("TABLE_DOUBAN_META_CACHE: string = 'douban_meta_cache'"), '表名常量存在');
  ok(mig.includes('version: 3'), 'Migrations 有 v3（老库能长出新表）');
  for (const c of cols) {
    const inSchema = schema.includes('`' + c + '`');
    const inMig = mig.includes('`' + c + '`');
    ok(inSchema && inMig, `列 ${c} 两边一致`, `schema=${inSchema} mig=${inMig}`);
  }
  // 表要进 ALL_CREATE_TABLE_SQL，否则新装用户没有这张表
  ok(/ALL_CREATE_TABLE_SQL[^=]*=\s*\[\s*[\s\S]{0,120}SQL_CREATE_DOUBAN_META_CACHE/.test(schema),
    '新库建表数组包含该表', '漏了只有老库升级才有表');
}

/* ═══════════ 10. 首页接线（卡片存在 + 独立一行） ═══════════ */

{
  const page = fs.readFileSync(path.join(ETS, 'pages/HomePage.ets'), 'utf8');
  ok(page.includes('累计阅读书籍价格'), '卡片文案存在');
  ok(page.includes('priceCard()'), '卡片被渲染');
  ok(page.includes('loadPriceSum'), '首页启动价格统计');
  // 独立一行：不在那两张卡所在的 Row 里并排，而是紧跟其后的单独调用
  const idxRow = page.indexOf("this.statCard({ glyph: 'clock'");
  const idxCard = page.indexOf('this.priceCard()', idxRow);
  ok(idxRow >= 0 && idxCard > idxRow, '价格卡在「累计阅读/阅读时长」之后');
  ok(page.indexOf('this.priceCard()') > idxRow, '且不在同一 Row 内（独立一行）');

  const vm = fs.readFileSync(path.join(ETS, 'viewmodel/HomeViewModel.ets'), 'utf8');
  ok(vm.includes('observeAllReadBookNames'), 'VM 取全部已读书名');
  ok(vm.includes('fetchBookMetaFull'), '定价走豆瓣详情页（price 只在该页）');
  ok(vm.includes('onPriceUpdate'), '有进度回调（后台统计时能刷新卡片）');
}

  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
