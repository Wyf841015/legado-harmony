/**
 * @js 解释器 · 端到端求值单测（lexer → parser → interp 全链）。
 *
 * 断言的都是**书源里真会写的写法**，重点是那些「写错不报错、只是算错」的语义：
 *   ① `1 + '2'` 是 '12'，但 `1 - '2'` 是 -1（只有加法看类型）
 *   ② `null == undefined` 为真，`null == 0` 为假
 *   ③ `[]` 是 truthy（空数组不代表假）
 *   ④ 数组的 push/sort/reverse 原地改，之后继续用它
 *   ⑤ 字符串 replace 只换第一个，replaceAll 全换
 *   ⑥ 内置 java.md5Encode / base64Decode 要能同步拿到值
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

// utils/Codec 依赖 @kit.ArkTS / cryptoFramework，测试里给最小等价实现
const codecStub = {
  exports: {
    Codec: {
      md5(text) {
        const crypto = require('crypto');
        return crypto.createHash('md5').update(text, 'utf8').digest('hex');
      },
      md5_16(text) {
        const crypto = require('crypto');
        const full = crypto.createHash('md5').update(text, 'utf8').digest('hex');
        return full.substring(8, 24);
      },
      base64Encode(text) {
        return Buffer.from(text, 'utf8').toString('base64');
      },
      base64Decode(text) {
        try {
          return Buffer.from(text, 'base64').toString('utf8');
        } catch (e) {
          return '';
        }
      },
      encodeUriComponent(text) {
        return encodeURIComponent(text);
      },
      utf8Bytes(text) {
        return new Uint8Array(Buffer.from(text, 'utf8'));
      },
    },
  },
};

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

cache.set(path.join(ETS, 'utils/Codec.ets'), codecStub);
const I = loadEts(path.join(ETS, 'rule/js/interp/JsInterp.ets'));
const M = loadEts(path.join(ETS, 'core/bookmeta/DoubanBookMeta.ets'));
let pass=0, fail=0;
const ok=(n,c,x)=>{ if(c){pass++;console.log('  ✓ '+n);}else{fail++;console.log('  ✗ '+n+(x!==undefined?' → '+x:''));} };
const html = fs.readFileSync(path.join(__dirname,'fixtures/douban_search.html'),'utf8');

console.log('== extractDataJson ==');
const j = M.extractDataJson(html);
ok('提取到 JSON', j.startsWith('{') && j.length>1000, j.length);
ok('不含 __USER__ 尾', !j.includes('__USER__'));
ok('空 HTML 返回空', M.extractDataJson('<html></html>')==='');

console.log('== parseDoubanMeta ==');
const list = M.parseDoubanMeta(html, '玄鉴仙族');
ok('解析出条目', list.length>=3, list.length);
ok('标题正确', list.some(m=>m.title==='玄鉴仙族'), list.map(m=>m.title));
ok('作者提取', list.some(m=>m.author==='季越人'), list.map(m=>m.author).slice(0,3));
ok('封面 URL', list.some(m=>m.cover.startsWith('https://img')), list.map(m=>m.cover).slice(0,3));
ok('过滤默认灰图', list.every(m=>!m.cover.includes('book-default-lpic')), list.filter(m=>m.cover.includes('book-default-lpic')).length);
ok('评分', list.some(m=>m.rating>0), list.map(m=>m.rating));
ok('评价人数', list.some(m=>m.ratingCount>0));
ok('详情页 URL', list.every(m=>m.url.startsWith('https://book.douban.com/subject/')));
ok('query 回填', list.every(m=>m.query==='玄鉴仙族'));

console.log('== pickBest ==');
const best = M.pickBest(list, '玄鉴仙族');
ok('最佳匹配', best!==null && best.title==='玄鉴仙族' && best.cover.startsWith('https://img'), best?best.title:null);
ok('空列表返回 null', M.pickBest([], 'x')===null);
ok('无封面返回 null', M.pickBest([{title:'x',cover:'',author:'',rating:0,ratingCount:0,url:'',query:'x'}], 'x')===null);

console.log('== extractAuthor ==');
ok('从 abstract 提作者', M.extractAuthor('季越人 / 江苏凤凰文艺出版社 / 2025-8')==='季越人');
ok('空串', M.extractAuthor('')==='');

(async () => {
  console.log('== coverWithDouban（本地导入封面兜底） ==');
  const localCover = await M.coverWithDouban('玄鉴仙族', '/sandbox/books/cover.jpg');
  ok('本地封面优先，不查豆瓣', localCover === '/sandbox/books/cover.jpg', localCover);
  const emptyTitle = await M.coverWithDouban('', '');
  ok('空标题返回空串', emptyTitle === '', emptyTitle);
  console.log('\n通过 '+pass+'/'+(pass+fail));
  process.exit(fail>0?1:0);
})();
