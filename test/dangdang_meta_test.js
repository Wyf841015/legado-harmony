/**
 * 当当元数据解析单测：用真实搜索页片段验证书名/封面/定价/作者/出版社提取。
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

cache.set(path.join(ETS, 'net/HttpClient.ets'), {
  exports: { HttpClient: { async get() { return { ok: false, body: '' }; } } },
});

const D = loadEts(path.join(ETS, 'core/bookmeta/DangdangBookMeta.ets'));
let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log('  ✓ ' + n); }
  else { fail++; console.log('  ✗ ' + n + (x !== undefined ? ' → ' + x : '')); }
};

const html = fs.readFileSync(path.join(__dirname, 'fixtures/dangdang_search.html'), 'utf8');
const list = D.parseDangdangMeta(html, '一人之下');

console.log('== parseDangdangMeta（真实页面片段） ==');
ok('解析出商品', list.length === 3, list.length);
ok('来源标记当当', list.every(m => m.source === '当当'));
ok('书名取冒号前', list[0].title === '一人之下', list[0].title);
ok('封面补 https', list[0].cover.startsWith('https://img'), list[0].cover);
ok('定价取「定价」不是现价', list[0].price === '¥59.80', list[0].price);
ok('作者提取', list[0].author === '米二', list[0].author);
ok('出版社提取', list[0].publisher.length > 0, list[0].publisher);
ok('出版日期', /^\d{4}-\d{2}-\d{2}$/.test(list[0].publishDate), list[0].publishDate);
ok('详情页链接补 https', list[0].url.startsWith('https://product.dangdang.com/'), list[0].url);
ok('query 回填', list.every(m => m.query === '一人之下'));
ok('无 bigimg 区返回空', D.parseDangdangMeta('<html></html>', 'x').length === 0);

console.log('== pickBestDangdang ==');
const best = D.pickBestDangdang(list, '一人之下');
ok('完全匹配优先', best !== null && best.title === '一人之下', best && best.title);
ok('包含匹配', D.pickBestDangdang(list, '一人').title === '一人之下');
ok('空列表返回 null', D.pickBestDangdang([], 'x') === null);

console.log('== 地址 ==');
ok('搜索地址带编码', D.dangdangSearchUrl('一人之下').endsWith(encodeURIComponent('一人之下')));

(async () => {
  ok('空标题不发请求', await D.fetchDangdangMeta('') === null);
  console.log('\n通过 ' + pass + '/' + (pass + fail));
  process.exit(fail > 0 ? 1 : 0);
})();
