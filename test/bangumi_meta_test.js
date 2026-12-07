/**
 * Bangumi 漫画元数据解析单测（纯函数，不依赖真网络）。
 * 覆盖：v0 搜索解析 / 最佳匹配 / infobox 取值 / 详情合并 / 空标题保护。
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

// 网络模块用桩替代：这些测试只验解析，不发请求
cache.set(path.join(ETS, 'net/HttpClient.ets'), {
  exports: {
    HttpClient: {
      async get() { return { ok: false, body: '' }; },
      async post() { return { ok: false, body: '' }; },
    },
  },
});

const B = loadEts(path.join(ETS, 'core/bookmeta/BangumiBookMeta.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log('  ✓ ' + n); }
  else { fail++; console.log('  ✗ ' + n + (x !== undefined ? ' → ' + x : '')); }
};

const SEARCH = JSON.stringify({
  data: [
    { id: 1, name: '進撃の巨人', name_cn: '进击的巨人',
      images: { large: 'https://img.bgm.tv/cover1.jpg', common: 'https://img.bgm.tv/c1.jpg' }, date: '2013-04-07' },
    { id: 2, name: '進撃の巨人 2', name_cn: '', images: {}, date: '' },
    { id: 3, name: '其他漫画', name_cn: '其他漫画',
      images: { large: 'https://img.bgm.tv/other.jpg' }, date: '2020-01-01' },
  ],
});

console.log('== parseBangumiSearch ==');
const hits = B.parseBangumiSearch(SEARCH, '进击的巨人');
ok('解析出 3 条', hits.length === 3, hits.length);
ok('优先中文名', hits[0].title === '进击的巨人', hits[0].title);
ok('中文名为空回退原名', hits[1].title === '進撃の巨人 2', hits[1].title);
ok('封面取 large', hits[0].cover === 'https://img.bgm.tv/cover1.jpg', hits[0].cover);
ok('日期保留', hits[0].date === '2013-04-07', hits[0].date);
ok('坏 JSON 返回空', B.parseBangumiSearch('not json', 'x').length === 0);
ok('无 data 字段返回空', B.parseBangumiSearch('{"other":1}', 'x').length === 0);

console.log('== pickBestBangumi ==');
ok('完全匹配优先', B.pickBestBangumi(hits, '进击的巨人').id === '1');
ok('包含匹配', B.pickBestBangumi(hits, '巨人').id === '1');
ok('都不匹配时取有封面的', B.pickBestBangumi(hits, '不存在的书').cover.length > 0);
ok('空列表返回 null', B.pickBestBangumi([], 'x') === null);

console.log('== bangumiInfobox ==');
const info = [
  { key: '作者', value: '谏山创' },
  { key: '出版社', value: '讲谈社' },
  { key: '定价', value: 'NTD 280' },
];
ok('按 key 取值', B.bangumiInfobox(info, ['作者']) === '谏山创');
ok('按优先级取第一个', B.bangumiInfobox(info, ['原作', '作者']) === '谏山创');
ok('取不到返回空', B.bangumiInfobox(info, ['ISBN']) === '');
ok('非数组返回空', B.bangumiInfobox(null, ['作者']) === '');

console.log('== mergeBangumiMeta ==');
const v0 = {
  name: '進撃の巨人', name_cn: '进击的巨人', date: '2013-04-07',
  images: { large: 'https://img.bgm.tv/big.jpg' },
  infobox: info,
};
const legacy = {
  rating: { score: 9.2, total: 12345 },
  infobox: [{ key: 'ISBN', value: '9784061234567' }],
};
const meta = B.mergeBangumiMeta(hits[0], v0, legacy, '进击的巨人');
ok('来源标记 Bangumi', meta.source === 'Bangumi', meta.source);
ok('书名用中文名', meta.title === '进击的巨人', meta.title);
ok('封面取 v0 大图', meta.cover === 'https://img.bgm.tv/big.jpg', meta.cover);
ok('评分来自旧接口', meta.rating === 9.2, meta.rating);
ok('评价人数', meta.ratingCount === 12345, meta.ratingCount);
ok('作者来自 infobox', meta.author === '谏山创', meta.author);
ok('出版社', meta.publisher === '讲谈社', meta.publisher);
ok('定价来自 infobox', meta.price === 'NTD 280', meta.price);
ok('ISBN 来自旧接口 infobox', meta.isbn === '9784061234567', meta.isbn);
ok('原作名', meta.originalTitle === '進撃の巨人', meta.originalTitle);
ok('详情页链接', meta.url === 'https://bgm.tv/subject/1', meta.url);
ok('query 回填', meta.query === '进击的巨人');

const fallback = B.mergeBangumiMeta(hits[0], null, null, '进击的巨人');
ok('详情全失败仍用搜索封面', fallback.cover === hits[0].cover, fallback.cover);
ok('无详情时评分 0/定价空', fallback.rating === 0 && fallback.price === '');
ok('无详情时来源仍 Bangumi', fallback.source === 'Bangumi');

console.log('== 其他 ==');
ok('条目页地址', B.bangumiSubjectUrl('42') === 'https://bgm.tv/subject/42');

(async () => {
  ok('空标题不发请求', await B.fetchBangumiMeta('') === null);
  console.log('\n通过 ' + pass + '/' + (pass + fail));
  process.exit(fail > 0 ? 1 : 0);
})();
