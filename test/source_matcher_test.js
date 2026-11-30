/**
 * 按书籍链接匹配书源 —— 纯逻辑单测（core/SourceMatcher.ets）。
 *
 * 这块判断错的后果：
 *   · 匹配漏了 → 用户扫码加书得到「没有找到书源」，明明有源能用
 *   · 后缀没剥 → 带着 `,{...}` 去请求，站点必然 404，用户以为链接坏了
 *   · 坏正则崩了 → 一条写错规则的源会让所有源都匹配不上
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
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
  const req = (spec) => {
    if (!spec.startsWith('.')) return {};
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const M = loadEts(path.join(ETS, 'core/SourceMatcher.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + JSON.stringify(x) : ''}`); }
};

/** 造一个书源（只需匹配用到的字段） */
const src = (url, name, pattern) => ({
  bookSourceUrl: url,
  bookSourceName: name,
  bookUrlPattern: pattern === undefined ? '' : pattern,
});

console.log('\n== 1. 剥掉 ,{...} 元信息后缀 ==');
{
  const url = 'https://www.a.com/book/123,{"origin":"https://www.a.com"}';
  ok('剥干净', M.stripUrlOption(url) === 'https://www.a.com/book/123', M.stripUrlOption(url));
  ok('无后缀原样返回', M.stripUrlOption('https://a.com/b') === 'https://a.com/b');
  ok('空输入', M.stripUrlOption('') === '');
  // 只有「后接 {」的逗号才算分隔（URL 里普通逗号不能切）
  const withComma = 'https://a.com/book,1,2';
  ok('普通逗号不切', M.stripUrlOption(withComma) === withComma, M.stripUrlOption(withComma));
}

console.log('\n== 2. 从后缀取 origin ==');
{
  ok('标准 JSON', M.extractOriginOption('https://a.com/b,{"origin":"https://a.com"}') === 'https://a.com');
  ok('带其他字段', M.extractOriginOption('https://a.com/b,{"origin":"https://x.com","name":"书"}') === 'https://x.com');
  ok('编码过的 JSON', M.extractOriginOption('https://a.com/b,%7B%22origin%22%3A%22https%3A%2F%2Fx.com%22%7D') === 'https://x.com',
    M.extractOriginOption('https://a.com/b,%7B%22origin%22%3A%22https%3A%2F%2Fx.com%22%7D'));
  ok('残缺 JSON 正则兜底',
    M.extractOriginOption('https://a.com/b,{"origin":"https://y.com",') === 'https://y.com',
    M.extractOriginOption('https://a.com/b,{"origin":"https://y.com",'));
  ok('没有后缀返回空', M.extractOriginOption('https://a.com/b') === '');
  ok('没有 origin 字段返回空', M.extractOriginOption('https://a.com/b,{"x":1}') === '');
}

console.log('\n== 3. baseUrl / sameHost ==');
{
  ok('取 base', M.baseUrlOf('https://www.a.com/book/1') === 'https://www.a.com');
  ok('带端口', M.baseUrlOf('http://a.com:8080/b') === 'http://a.com:8080');
  ok('带查询串', M.baseUrlOf('https://a.com/b?x=1') === 'https://a.com');
  ok('先剥后缀', M.baseUrlOf('https://a.com/b,{"origin":"https://z.com"}') === 'https://a.com');
  ok('非 http 返回空', M.baseUrlOf('ftp://a.com/b') === '');
  ok('sameHost 相同', M.sameHost('https://a.com/x', 'https://a.com/y') === true);
  ok('sameHost 不同 host', M.sameHost('https://a.com/x', 'https://b.com/y') === false);
  ok('sameHost 大小写不敏感', M.sameHost('https://A.COM/x', 'https://a.com/y') === true);
}

console.log('\n== 4. 三段匹配：① 后缀指定优先 ==');
{
  const sources = [
    src('https://a.com', 'A源'),
    src('https://b.com', 'B源'),
  ];
  const r = M.matchSourceForUrl(sources, 'https://b.com/book/9,{"origin":"https://a.com"}');
  ok('用后缀指定的源（不是 host 匹配的）', r.source.bookSourceName === 'A源', r.source.bookSourceName);
  ok('how=origin-option', r.how === M.MATCH_BY_ORIGIN_OPTION, r.how);
  ok('realBookUrl 已剥后缀', r.realBookUrl === 'https://b.com/book/9', r.realBookUrl);
  ok('describe 可读', r.describe().indexOf('A源') > 0, r.describe());
}

console.log('\n== 5. ② 按 host 匹配 ==');
{
  const sources = [src('https://a.com', 'A源'), src('https://c.com', 'C源')];
  const r = M.matchSourceForUrl(sources, 'https://c.com/book/1');
  ok('匹配到 C源', r.source.bookSourceName === 'C源', r.source.bookSourceName);
  ok('how=host', r.how === M.MATCH_BY_HOST, r.how);

  // 后缀指了不存在的源 → 退回 host 匹配
  const r2 = M.matchSourceForUrl(sources, 'https://c.com/book/1,{"origin":"https://gone.com"}');
  ok('后缀源不存在时退回 host', r2.source.bookSourceName === 'C源' && r2.how === M.MATCH_BY_HOST,
    `${r2.source === null ? 'null' : r2.source.bookSourceName}/${r2.how}`);
}

console.log('\n== 6. ③ 按 bookUrlPattern 匹配（换域名的同站源）==');
{
  const sources = [
    src('https://newsite.com', '换域名源', 'https?://(www\\.)?oldsite\\.com/book/\\d+'),
    src('https://other.com', '无关源', 'https://other\\.com/\\d+'),
  ];
  const r = M.matchSourceForUrl(sources, 'https://www.oldsite.com/book/456');
  ok('pattern 命中换域名源', r.source.bookSourceName === '换域名源', r.source.bookSourceName);
  ok('how=pattern', r.how === M.MATCH_BY_PATTERN, r.how);

  const none = M.matchSourceForUrl(sources, 'https://unknown.com/1');
  ok('都不匹配 → null', none.source === null, none.source);
  ok('how=none', none.how === M.MATCH_NONE);
  ok('describe 说没找到', none.describe().indexOf('没有找到') === 0, none.describe());
}

console.log('\n== 7. 坏正则不能拖垮匹配 ==');
{
  const sources = [
    src('https://a.com', '坏正则源', 'https://a.com/[unclosed'),
    src('https://a.com2', '好源', ''),
  ];
  // 坏正则源在 host 阶段就会命中，所以换到 pattern 阶段验证：让它 host 不同
  const sources2 = [
    src('https://x.com', '坏正则源', '((((('),
    src('https://y.com', '好正则源', 'https://target\\.com/\\d+'),
  ];
  ok('坏正则不抛、继续找下一个',
    M.matchSourceForUrl(sources2, 'https://target.com/7').source.bookSourceName === '好正则源',
    String(M.matchSourceForUrl(sources2, 'https://target.com/7').source));
  ok('matchesPattern 坏正则返回 false', M.matchesPattern('https://a.com/1', '(((((') === false);
  ok('matchesPattern 空 pattern false', M.matchesPattern('https://a.com/1', '') === false);
  ok('第一组：host 命中优先于 pattern', M.matchSourceForUrl(sources, 'https://a.com/1').how === M.MATCH_BY_HOST);
}

console.log('\n== 8. 边界 ==');
{
  const sources = [src('https://a.com', 'A源')];
  ok('空 URL → 无匹配', M.matchSourceForUrl(sources, '').source === null);
  ok('空 URL realBookUrl 为空', M.matchSourceForUrl(sources, '').realBookUrl === '');
  ok('null 安全', M.matchSourceForUrl(sources, null).source === null);
  ok('空书源列表 → 无匹配', M.matchSourceForUrl([], 'https://a.com/1').source === null);
  ok('非 http 地址不匹配 host', M.matchSourceForUrl(sources, 'ftp://a.com/1').how !== M.MATCH_BY_HOST);

  ok('looksLikeBookUrl https', M.looksLikeBookUrl('https://a.com/1', ) === true);
  ok('looksLikeBookUrl 带后缀', M.looksLikeBookUrl('https://a.com/1,{"origin":"x"}') === true);
  ok('looksLikeBookUrl 非网址', M.looksLikeBookUrl('这本书') === false);
  ok('looksLikeBookUrl 空', M.looksLikeBookUrl('') === false);
}

console.log('\n== 9. 端到端：分享链接 → 匹配 + 真实地址 ==');
{
  const sources = [
    src('https://www.qidian.com', '起点源'),
    src('https://m.qidian.com', '起点手机源', 'https://m\\.qidian\\.com/info/\\d+'),
  ];
  const shared = 'https://m.qidian.com/info/123456,{"origin":"https://m.qidian.com","name":"某书"}';
  const r = M.matchSourceForUrl(sources, shared);
  ok('批量匹配到手机源', r.source.bookSourceName === '起点手机源', r.source.bookSourceName);
  ok('how=origin-option（后缀优先）', r.how === M.MATCH_BY_ORIGIN_OPTION, r.how);
  ok('真实地址可请求', r.realBookUrl === 'https://m.qidian.com/info/123456', r.realBookUrl);
  ok('真实地址不含 {', r.realBookUrl.indexOf('{') < 0);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
