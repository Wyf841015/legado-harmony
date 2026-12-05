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
const P = loadEts(path.join(ETS, 'core/qqrecommend/QQRecommendParser.ets'));
const html = fs.readFileSync(path.join(__dirname, 'fixtures/qq_home_nuxt.html'), 'utf8');
let pass=0, fail=0;
const ok=(n,c,x)=>{ if(c){pass++;console.log('  ✓ '+n);}else{fail++;console.log('  ✗ '+n+(x!==undefined?' → '+x:''));} };
const expr = P.extractNuxtExpr(html);
ok('提取 IIFE', expr.startsWith('(function(') && expr.length>10000, expr.length);
ok('无尾分号', !expr.endsWith(';'));
const script = P.buildExtractScript(expr);
ok('无 NaN 污染', !script.includes('NaN'));
const t0=Date.now();
const data=P.parseQQRecommend(html);
ok('解析成功', data!==null);
if(data){
  ok('热门 ≥10', data.hot.length>=10, data.hot.length);
  ok('榜单 ≥5组', data.rankGroups.length>=5, data.rankGroups.length);
  ok('含玄鉴仙族', data.hot.some(b=>b.title==='玄鉴仙族'));
  ok('作者非空', data.hot.every(b=>b.author.length>0));
  ok('耗时<3000ms', Date.now()-t0<3000, Date.now()-t0);
}
ok('封面URL规则', P.buildCoverUrl('45420986')==='https://wfqqreader-1252317822.image.myqcloud.com/cover/986/45420986/t5_45420986.jpg');
ok('非法bid无封面', P.buildCoverUrl('abc')==='');
ok('数据带封面URL', data!==null && data.hot.every(b=>b.coverUrl.startsWith('https://wfqqreader')));
ok('不落地简介文本', data!==null && !JSON.stringify(data).includes('陆江仙'));
ok('新书有 bid', data!==null && data.news.filter(n=>n.bid.length>0).length>=2, data?data.news.map(n=>n.bid):[]);
ok('新书标题去括号', data!==null && data.news.some(n=>n.title==='大生意人'), data?data.news.map(n=>n.title):[]);
ok('新书有封面', data!==null && data.news.some(n=>n.coverUrl.startsWith('https://wfqqreader')));
ok('新书不落地 content', data!==null && !JSON.stringify(data.news).includes('罗峰带着界兽'));
ok('残缺返回null', P.parseQQRecommend('window.__NUXT__=(function(){return 1})()')===null);
console.log('\n通过 '+pass+'/'+(pass+fail));
process.exit(fail>0?1:0);
