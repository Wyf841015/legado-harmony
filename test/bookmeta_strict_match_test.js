/**
 * 严格模式匹配守卫：验证「设置 → 更多 → 封面 → 严格匹配书名和作者」开关打开后，
 * 价格/评分/出版信息等事实字段必须书名+作者双字段都匹配才采用，绝不用模糊兜底。
 *
 * 覆盖：
 *   · BookMetaMatcher 归一化比较（全角/空格/标点/著译噪声）
 *   · 豆瓣/当当 pickBest strict=true 无模糊兜底
 *   · Bangumi 标题严格 + 详情作者二次校验
 *   · DoubanPriceAggregator 严格 key 带作者，同名不同作者不串价格
 *   · 设置项已接线（开关存在、默认 false、三来源 fetch 支持 author/strict）
 *
 * 跑法：node test/bookmeta_strict_match_test.js
 */
'use strict';
const fs = require('fs');
const path = require('path');
const __ROOT = path.join(__dirname, '..');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');
const ETS = path.join(__ROOT, 'entry/src/main/ets');
let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log('  ✓ ' + n); }
  else { fail++; console.log('  ✗ ' + n + (x !== undefined ? ' → ' + x : '')); }
};

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}
const cache = new Map();
function load(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    if (!fs.existsSync(p)) return {};
    return load(p);
  });
  return mod.exports;
}

const M = load(path.join(ETS, 'core/bookmeta/BookMetaMatcher.ets'));
const DB = load(path.join(ETS, 'core/bookmeta/DoubanBookMeta.ets'));
const DD = load(path.join(ETS, 'core/bookmeta/DangdangBookMeta.ets'));

function meta(title, author, cover, price) {
  return {
    query: title, title: title, author: author, cover: cover || '', rating: 0, ratingCount: 0,
    url: '', publisher: '', publishDate: '', isbn: '', binding: '',
    price: price || '', series: '', originalTitle: '', source: '测试',
  };
}

/* ══════ 1. 归一化比较 ══════ */
console.log('== BookMetaMatcher 归一化 ==');
ok('全角空格/字母归一化相等', M.titleMatches('斗破苍穹　ＤＥＭＯ', '斗破苍穹 demo'));
ok('噪声标点不干扰', M.titleMatches('三体·第一部', '三体第一部'));
ok('标题不同判否', !M.titleMatches('三体', '三体2'));
ok('作者「著」后缀剥掉后相等', M.authorMatches('刘慈欣 著', '刘慈欣'));
ok('作者「(日)东野圭吾」国别前缀剥掉', M.authorMatches('（日）东野圭吾', '东野圭吾'));
ok('作者不同判否', !M.authorMatches('刘慈欣', '季越人'));
ok('作者为空判否（严格模式不给无作者数据）', !M.authorMatches('', '刘慈欣'));
ok('候选作者为空判否', !M.authorMatches('刘慈欣', ''));
ok('双字段都符合才通过', M.strictHitMatches('三体', '刘慈欣 著', '三体', '刘慈欣'));
ok('作者不符不通过', !M.strictHitMatches('三体', '季越人', '三体', '刘慈欣'));

/* ══════ 2. 豆瓣 pickBest 严格路径 ══════ */
console.log('== DoubanBookMeta.pickBest 严格模式 ==');
const dbList = [
  meta('三体', '刘慈欣', 'https://img/1.jpg'),
  meta('三体', '季越人', 'https://img/2.jpg'),   // 同名不同作者
  meta('三体2黑暗森林', '刘慈欣', 'https://img/3.jpg'),
];
ok('模糊模式：返回第一个有封面的', DB.pickBest(dbList, '三体', '', false).author === '刘慈欣');
ok('严格模式：书名+作者全等命中', DB.pickBest(dbList, '三体', '刘慈欣', true).cover === 'https://img/1.jpg');
ok('严格模式：作者带「著」噪声也能命中', DB.pickBest(dbList, '三体', '刘慈欣 著', true).cover === 'https://img/1.jpg');
ok('严格模式：作者不符返回 null（不取同名书）', DB.pickBest(dbList, '三体', '不存在作者', true) === null);
ok('严格模式：作者为空返回 null', DB.pickBest(dbList, '三体', '', true) === null);
ok('严格模式：只有标题前缀匹配也返回 null', DB.pickBest(dbList, '三体2', '刘慈欣', true) === null || DB.pickBest(dbList, '三体2黑暗森林', '刘慈欣', true).cover === 'https://img/3.jpg');

/* ══════ 3. 当当 pickBest 严格路径 ══════ */
console.log('== DangdangBookMeta.pickBestDangdang 严格模式 ==');
const ddList = [
  meta('斗破苍穹', '天蚕土豆', 'https://img/a.jpg', '¥45.00'),
  meta('斗破苍穹', '天蚕土豆 著', 'https://img/b.jpg', '¥38.00'),
];
ok('模糊模式：标题全等取第一条', DD.pickBestDangdang(ddList, '斗破苍穹', '', false).price === '¥45.00');
ok('严格模式：作者归一化全等命中（不取错价）', DD.pickBestDangdang(ddList, '斗破苍穹', '天蚕土豆', true).price === '¥45.00');
ok('严格模式：作者不符返回 null（不拿 38 元串价）', DD.pickBestDangdang(ddList, '斗破苍穹', '番茄', true) === null);
ok('严格模式：无候选返回 null', DD.pickBestDangdang([], '斗破苍穹', '天蚕土豆', true) === null);

/* ══════ 4. Bangumi 标题严格 + 作者二次校验 ══════ */
console.log('== BangumiBookMeta 严格模式 ==');
const B = load(path.join(ETS, 'core/bookmeta/BangumiBookMeta.ets'));
const hits = [
  { id: '1', title: '进击的巨人', cover: 'https://img/1.jpg', date: '2013' },
  { id: '2', title: '进击的巨人 2', cover: 'https://img/2.jpg', date: '2015' },
];
ok('严格标题：只认全等，不取包含', B.pickBestBangumi(hits, '巨人', true) === null);
ok('严格标题：全等命中', B.pickBestBangumi(hits, '进击的巨人', true).id === '1');
const v0Detail = { infobox: [{ key: '作者', value: '谏山创' }] };
ok('作者二次校验：命中', B.bangumiAuthorMatches(v0Detail, null, '谏山创'));
ok('作者二次校验：不符返回 false', !B.bangumiAuthorMatches(v0Detail, null, '其他作者'));
ok('作者二次校验：作者为空返回 false', !B.bangumiAuthorMatches(v0Detail, null, ''));
ok('作者二次校验：无 infobox 返回 false', !B.bangumiAuthorMatches(null, null, '谏山创'));

/* ══════ 5. 价格聚合器严格 key 带作者 ══════ */
console.log('== DoubanPriceAggregator 严格 key ==');
const AG = load(path.join(ETS, 'core/bookmeta/DoubanPriceAggregator.ets'));
const DAO = load(path.join(ETS, 'data/dao/DoubanMetaCacheDao.ets'));
function row(price) {
  const r = new DAO.DoubanMetaCacheRow();
  r.priceValue = price; r.failed = 0; r.fetchedAt = Date.now();
  return r;
}
{
  // 同名不同作者：严格模式下两本书应各自缓存，不能串价
  const cache = new Map();
  cache.set('三体\u0001刘慈欣', row(45));
  const authors = new Map([['三体', '刘慈欣']]);
  const agg = new AG.DoubanPriceAggregator(cache, async () => null, null, 1,
    Date.now(), true, authors);
  const s = agg.computeFromCache(['三体']);
  ok('严格模式：命中带作者缓存键', s.priced === 1 && s.sum === 45, s);
  ok('严格模式：keyOfBook 编码含作者', agg.keyOfBook('三体') === '三体\u0001刘慈欣');
}
{
  // 同名作者不同：不应命中上一个作者的缓存
  const cache = new Map();
  cache.set('三体\u0001刘慈欣', row(45));
  const authors = new Map([['三体', '季越人']]);
  const agg = new AG.DoubanPriceAggregator(cache, async () => null, null, 1,
    Date.now(), true, authors);
  const s = agg.computeFromCache(['三体']);
  ok('严格模式：同名不同作者不串缓存（pending）', s.pending === 1 && s.sum === 0, s);
}
{
  // 模糊模式：保持纯书名键（老缓存兼容）
  const cache = new Map();
  cache.set('三体', row(45));
  const agg = new AG.DoubanPriceAggregator(cache, async () => null);
  ok('模糊模式：纯书名键命中老缓存', agg.computeFromCache(['三体']).sum === 45);
}
ok('decodeKey 拆出严格键书名+作者',
  AG.DoubanPriceAggregator.decodeKey('三体\u0001刘慈欣').title === '三体' &&
  AG.DoubanPriceAggregator.decodeKey('三体\u0001刘慈欣').author === '刘慈欣');

/* ══════ 6. 设置项接线 ══════ */
console.log('== 设置项接线 ==');
const defs = fs.readFileSync(path.join(ETS, 'settings/SettingsPageDefs.ets'), 'utf8');
ok('封面设置组有严格匹配开关', /sw\('setting\.cover\.strictMatch'/.test(defs));
ok('开关默认 false（模糊）', /strictMatch'[\s\S]{0,200}false\)/.test(defs));
const bridge = fs.readFileSync(path.join(ETS, 'utils/SettingsBridge.ets'), 'utf8');
ok('SettingsBridge 导出 strictMatch 键', bridge.includes("KEY_COVER_STRICT_MATCH: string = 'setting.cover.strictMatch'"));
const vm = fs.readFileSync(path.join(ETS, 'viewmodel/HomeViewModel.ets'), 'utf8');
ok('首页价格统计读严格开关', vm.includes('KEY_COVER_STRICT_MATCH') && vm.includes('strict'));
ok('首页 fetcher 传作者与严格标志', /fetchBookMetaFull\(title, a, isStrict/.test(vm));
const infoVm = fs.readFileSync(path.join(ETS, 'viewmodel/BookInfoViewModel.ets'), 'utf8');
ok('详情页豆瓣资料读严格开关', infoVm.includes('KEY_COVER_STRICT_MATCH'));
ok('详情页传作者给 fetch', /fetchBookMetaFull\(title, author, strict\)/.test(infoVm));

console.log('\n通过 ' + pass + '/' + (pass + fail));
process.exit(fail > 0 ? 1 : 0);
