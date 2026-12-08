/**
 * 漫画元数据三级链单测（Bangumi → 当当 → 豆瓣）。
 * 覆盖：字段级互补规则 / 何时才去当当 / 两级失败返回 null / coverOnly 透传 / 空标题保护。
 * 不发真网络：两个取数模块都用桩替代。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const __ROOT = path.join(__dirname, '..');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');
const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    if (!fs.existsSync(p)) return {};
    return loadEts(p);
  });
  return mod.exports;
}

// ── 两个取数模块的桩：记录调用，行为由测试逐例设定 ──
const calls = { bangumi: [], dangdang: [] };
let bangumiImpl = async () => null;
let dangdangImpl = async () => null;

cache.set(path.join(ETS, 'core/bookmeta/BangumiBookMeta.ets'), {
  exports: {
    fetchBangumiMeta: async (title, coverOnly) => {
      calls.bangumi.push({ title, coverOnly });
      return await bangumiImpl(title, coverOnly);
    },
  },
});
cache.set(path.join(ETS, 'core/bookmeta/DangdangBookMeta.ets'), {
  exports: {
    fetchDangdangMeta: async (title) => {
      calls.dangdang.push({ title });
      return await dangdangImpl(title);
    },
  },
});

const M = loadEts(path.join(ETS, 'core/bookmeta/MangaMetaChain.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log('  ✓ ' + n); }
  else { fail++; console.log('  ✗ ' + n + (x !== undefined ? ' → ' + x : '')); }
};

/** 造一条 BookMeta，缺省字段全空 */
function meta(over) {
  return Object.assign({
    query: '进击的巨人', title: '', author: '', cover: '', rating: 0, ratingCount: 0,
    url: '', publisher: '', publishDate: '', isbn: '', binding: '', price: '',
    series: '', originalTitle: '', source: 'Bangumi',
  }, over || {});
}

console.log('== mergeMangaMeta（Bangumi 优先，当当补缺） ==');
{
  const base = meta({ title: '进击的巨人', cover: 'https://img.bgm.tv/a.jpg', rating: 9.2, ratingCount: 100, price: '' });
  const extra = meta({ source: '当当', cover: 'https://dd.com/b.jpg', rating: 8.0, ratingCount: 5,
    price: '¥45.00', author: '谏山创', publisher: '讲谈社', publishDate: '2013-04-07',
    isbn: '9784061234567', binding: '平装', series: '巨人系列' });
  const out = M.mergeMangaMeta(base, extra);
  ok('已有封面不被覆盖', out.cover === 'https://img.bgm.tv/a.jpg', out.cover);
  ok('已有评分不被覆盖', out.rating === 9.2, out.rating);
  ok('已有评分人数不被覆盖', out.ratingCount === 100, out.ratingCount);
  ok('来源保持 Bangumi', out.source === 'Bangumi', out.source);
  ok('缺的定价由当当补', out.price === '¥45.00', out.price);
  ok('缺的作者由当当补', out.author === '谏山创', out.author);
  ok('缺的出版社由当当补', out.publisher === '讲谈社', out.publisher);
  ok('缺的出版时间由当当补', out.publishDate === '2013-04-07', out.publishDate);
  ok('缺的 ISBN 由当当补', out.isbn === '9784061234567', out.isbn);
  ok('缺的装帧由当当补', out.binding === '平装', out.binding);
  ok('缺的丛书由当当补', out.series === '巨人系列', out.series);
}
{
  const base = meta({ title: 'A', price: '¥30.00', cover: 'https://img.bgm.tv/a.jpg' });
  const extra = meta({ source: '当当', price: '¥99.00', cover: 'https://dd.com/b.jpg' });
  const out = M.mergeMangaMeta(base, extra);
  ok('定价已有时不当当覆盖', out.price === '¥30.00', out.price);
}
{
  const base = meta({ title: 'A', rating: 0, ratingCount: 0 });
  const extra = meta({ source: '当当', rating: 7.5, ratingCount: 42 });
  const out = M.mergeMangaMeta(base, extra);
  ok('评分 0 时补评分', out.rating === 7.5, out.rating);
  ok('评分 0 时连带补人数', out.ratingCount === 42, out.ratingCount);
}

function reset() {
  calls.bangumi.length = 0;
  calls.dangdang.length = 0;
  bangumiImpl = async () => null;
  dangdangImpl = async () => null;
}

(async () => {
  console.log('== fetchMangaMeta ==');

  reset();
  ok('空标题直接返回 null', await M.fetchMangaMeta('   ') === null);
  ok('空标题不发任何请求', calls.bangumi.length === 0 && calls.dangdang.length === 0);

  reset();
  bangumiImpl = async () => meta({ title: '进击的巨人', cover: 'https://img.bgm.tv/a.jpg', price: '¥45.00' });
  const full = await M.fetchMangaMeta('进击的巨人');
  ok('Bangumi 字段齐时直接用', full !== null && full.price === '¥45.00');
  ok('Bangumi 字段齐时不再请求当当', calls.dangdang.length === 0, calls.dangdang.length);

  reset();
  bangumiImpl = async () => meta({ title: '进击的巨人', cover: 'https://img.bgm.tv/a.jpg', price: '' });
  dangdangImpl = async () => meta({ source: '当当', price: '¥45.00' });
  const priced = await M.fetchMangaMeta('进击的巨人');
  ok('Bangumi 缺定价时去当当', calls.dangdang.length === 1, calls.dangdang.length);
  ok('当当补上定价', priced.price === '¥45.00', priced.price);
  ok('封面仍取 Bangumi', priced.cover === 'https://img.bgm.tv/a.jpg', priced.cover);

  reset();
  bangumiImpl = async () => meta({ title: '进击的巨人', cover: '', price: '¥45.00' });
  dangdangImpl = async () => meta({ source: '当当', cover: 'https://dd.com/b.jpg' });
  const covered = await M.fetchMangaMeta('进击的巨人');
  ok('Bangumi 缺封面时去当当', calls.dangdang.length === 1, calls.dangdang.length);
  ok('当当补上封面', covered.cover === 'https://dd.com/b.jpg', covered.cover);

  reset();
  bangumiImpl = async () => null;
  dangdangImpl = async () => meta({ source: '当当', price: '¥45.00' });
  const ddOnly = await M.fetchMangaMeta('进击的巨人');
  ok('Bangumi 无条目时整体用当当', ddOnly !== null && ddOnly.source === '当当', ddOnly && ddOnly.source);

  reset();
  ok('两级都失败返回 null', await M.fetchMangaMeta('进击的巨人') === null);

  reset();
  bangumiImpl = async () => { throw new Error('网络炸了'); };
  dangdangImpl = async () => meta({ source: '当当', price: '¥45.00' });
  const threw = await M.fetchMangaMeta('进击的巨人');
  ok('Bangumi 抛错仍降级到当当', threw !== null && threw.source === '当当');

  reset();
  bangumiImpl = async () => meta({ title: '进击的巨人', cover: 'https://img.bgm.tv/a.jpg', price: '' });
  dangdangImpl = async () => { throw new Error('当当也炸了'); };
  const ddThrew = await M.fetchMangaMeta('进击的巨人');
  ok('当当抛错时保留 Bangumi 结果', ddThrew !== null && ddThrew.title === '进击的巨人');
  ok('当当抛错时定价留空不伪造', ddThrew.price === '', ddThrew.price);

  reset();
  bangumiImpl = async () => meta({ title: '进击的巨人', cover: 'https://img.bgm.tv/a.jpg', price: '¥45.00' });
  await M.fetchMangaMeta('进击的巨人', true);
  ok('coverOnly 透传给 Bangumi', calls.bangumi[0].coverOnly === true, calls.bangumi[0].coverOnly);

  reset();
  bangumiImpl = async () => meta({ title: '进击的巨人', cover: 'https://img.bgm.tv/a.jpg', price: '' });
  dangdangImpl = async () => meta({ source: '当当', cover: 'https://dd.com/b.jpg', price: '¥45.00' });
  const co = await M.fetchMangaMeta('进击的巨人', true);
  ok('coverOnly 下 Bangumi 有封面就不请求当当', calls.dangdang.length === 0, calls.dangdang.length);
  ok('coverOnly 下封面取 Bangumi', co.cover === 'https://img.bgm.tv/a.jpg', co.cover);

  reset();
  bangumiImpl = async () => meta({ title: '进击的巨人', cover: '', price: '' });
  dangdangImpl = async () => meta({ source: '当当', cover: 'https://dd.com/b.jpg' });
  const coFallback = await M.fetchMangaMeta('进击的巨人', true);
  ok('coverOnly 下 Bangumi 缺封面仍由当当兜底', coFallback.cover === 'https://dd.com/b.jpg', coFallback.cover);

  reset();
  bangumiImpl = async () => meta({ title: '进击的巨人', cover: 'https://img.bgm.tv/a.jpg', price: '' });
  await M.fetchMangaMeta('进击的巨人', false);
  ok('非 coverOnly 时缺定价仍去当当', calls.dangdang.length === 1, calls.dangdang.length);

  reset();
  bangumiImpl = async () => meta({ title: '进击的巨人', cover: 'https://img.bgm.tv/a.jpg', price: '¥45.00' });
  await M.fetchMangaMeta('  进击的巨人  ');
  ok('书名去首尾空格再查', calls.bangumi[0].title === '进击的巨人', calls.bangumi[0].title);

  console.log('\n通过 ' + pass + '/' + (pass + fail));
  process.exit(fail > 0 ? 1 : 0);
})();
