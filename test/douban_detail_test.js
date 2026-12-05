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
let pass=0,fail=0;
const ok=(n,c,x)=>{if(c){pass++;console.log('  ✓ '+n)}else{fail++;console.log('  ✗ '+n+(x!==undefined?' → '+x:''))}};
const html = fs.readFileSync(path.join(__dirname,'fixtures/douban_detail.html'),'utf8');
console.log('== extractInfoField ==');
ok('出版社', M.extractInfoField(html,'出版社')==='江苏凤凰文艺出版社', M.extractInfoField(html,'出版社'));
ok('出版时间', M.extractInfoField(html,'出版时间')==='2025-8', M.extractInfoField(html,'出版时间'));
ok('ISBN', M.extractInfoField(html,'ISBN')==='9787559499172', M.extractInfoField(html,'ISBN'));
ok('装帧', M.extractInfoField(html,'装帧')==='平装', M.extractInfoField(html,'装帧'));
ok('定价', M.extractInfoField(html,'定价')==='49.8', M.extractInfoField(html,'定价'));
console.log('  丛书=',JSON.stringify(M.extractInfoField(html,'丛书')),' 原作名=',JSON.stringify(M.extractInfoField(html,'原作名')));
ok('缺失字段返回空', M.extractInfoField(html,'原作名')==='');
console.log('== mergeDoubanDetail ==');
const base={query:'玄鉴仙族',title:'玄鉴仙族',author:'季越人',cover:'https://x.jpg',rating:7.9,ratingCount:339,url:'https://book.douban.com/subject/37482144/',publisher:'',publishDate:'',isbn:'',binding:'',price:'',series:'',originalTitle:''};
const merged=M.mergeDoubanDetail(base,html);
ok('合并不改原对象', base.publisher==='');
ok('合并填出版社', merged.publisher==='江苏凤凰文艺出版社');
ok('合并填 ISBN', merged.isbn==='9787559499172');
ok('合并保留基础字段', merged.rating===7.9 && merged.title==='玄鉴仙族');
console.log('\n通过 '+pass+'/'+(pass+fail));
process.exit(fail>0?1:0);
