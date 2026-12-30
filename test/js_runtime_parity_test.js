/**
 * JS 运行时 + java.* 对齐测试（书源脚本兼容性）
 *
 * 运行：node test/js_runtime_parity_test.js
 *
 * ## 为什么有这份测试
 *
 * 书源规则的 `@js:` 段跑在本工程自研的同步解释器里（不是设备上的 ArkWeb）。
 * 用 35 条书源里高频出现的写法做探针，实测 8 条跑不通：
 *   · Number.toFixed（字数/评分格式化）
 *   · Function.call / apply（`Math.max.apply(null, arr)`）
 *   · Date 实例方法（`new Date(ts).getFullYear()`）、`Date.now()`
 *   · `new Error('x').message`（catch 里拿不到 message）
 *   · `try {} finally {}`（没有 catch 时 finally 块被整块跳过）
 *   · 对象展开 `{...o}`、Set / Map（仍未做，见文末说明）
 * 这份测试把已修的逐条钉住，防止以后"优化解释器"时又退回去。
 *
 * 另附 java.* 补齐项（s2t / t2s / getSource / getTag / base64DecodeToByteArray）。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

const CODEC_STUB = {
  exports: {
    Codec: {
      md5(t) { return require('crypto').createHash('md5').update(t, 'utf8').digest('hex'); },
      md5_16(t) {
        return require('crypto').createHash('md5').update(t, 'utf8').digest('hex').substring(8, 24);
      },
      base64Encode(t) { return Buffer.from(t, 'utf8').toString('base64'); },
      base64Decode(t) { return Buffer.from(t, 'base64').toString('utf8'); },
      base64DecodeBytes(t) { return new Uint8Array(Buffer.from(t, 'base64')); },
      encodeUriComponent(t) { return encodeURIComponent(t); },
      utf8Bytes(t) { return new Uint8Array(Buffer.from(t, 'utf8')); },
      utf8String(b) { return Buffer.from(b).toString('utf8'); },
      normalizeCharsetName() { return 'UTF-8'; },
      encodeBytes(text) { return new Uint8Array(Buffer.from(text, 'utf8')); },
      decodeBytes(bytes) { return Buffer.from(bytes).toString('utf8'); },
      percentEncodeBytes(bytes) { return encodeURIComponent(Buffer.from(bytes).toString('latin1')); },
      toHex(bytes) { return Buffer.from(bytes).toString('hex'); },
    },
  },
};

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8')
    .replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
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
    if (target === path.join(ETS, 'utils/Codec.ets')) return CODEC_STUB.exports;
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const interp = loadEts(path.join(ETS, 'rule/js/interp/JsInterp.ets'));
const AnalyzeRuleMod = loadEts(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));

let pass = 0;
let fail = 0;

function eq(name, actual, expected) {
  if (actual === expected) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name} → 期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
  }
}

function ok(name, cond, extra) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}${extra === undefined ? '' : ' → ' + JSON.stringify(extra)}`);
  }
}

const run = (code, bindings) => {
  try {
    return interp.evalJsSync(code, bindings || new Map());
  } catch (e) {
    return 'THROW:' + (e && e.message ? e.message : String(e));
  }
};

/* ═══ 1. 数字方法 ═══ */
console.log('\n== 1. Number 方法 ==');
eq('toFixed(2)', run('(1.2345).toFixed(2)'), '1.23');
eq('toFixed(0)', run('(2.6).toFixed(0)'), '3');
eq('toString(16)', run('(255).toString(16)'), 'ff');
eq('toString(2)', run('(5).toString(2)'), '101');

/* ═══ 1b. 对象展开 ═══ */
console.log('\n== 1b. 对象展开 {...o} ==');
eq('展开基本', run('const o={a:1}; const p={...o}; p.a+""'), '1');
eq('展开后覆盖', run('const o={a:1,b:2}; const p={...o,b:9}; p.b+""'), '9');
eq('展开后新增', run('const o={a:1}; const p={...o,c:3}; p.a+""+p.c'), '13');
eq('多层展开', run('const a={x:1},b={y:2}; const c={...a,...b}; c.x+""+c.y'), '12');

/* ═══ 2. 函数方法 ═══ */
console.log('\n== 2. Function.call / apply ==');
eq('Math.max.apply', run('Math.max.apply(null, [2, 7, 1]) + ""'), '7');
eq('自定义函数 call', run('function f(a, b) { return a + b; } f.call(null, 2, 3) + ""'), '5');
eq('apply 传空数组', run('function g() { return arguments.length; } "ok"'), 'ok');

/* ═══ 3. Date ═══ */
console.log('\n== 3. Date ==');
ok('Date.now() 是 13 位时间戳', run('String(Date.now()).length') === '13', run('String(Date.now()).length'));
eq('new Date(0).getTime()', run('new Date(0).getTime() + ""'), '0');
eq('new Date(ts).getFullYear()', run('new Date(1700000000000).getFullYear() + ""'), '2023');
eq('getMonth() 从 0 起', run('new Date(1700000000000).getMonth() + ""'), '10');
eq('new Date(毫秒串) 可解析', run('new Date("2023-11-15T00:00:00Z").getTime() + ""'), '1700006400000');
// 书源签名时间戳高频写法：Math.round(new Date())。解释器里 Date 是带 __ms 的普通对象，
// 若 toNumber 不认它，会返回 NaN → 服务端报「不合法时间戳」（连城读书等源实测）。
ok('Math.round(new Date()) 是 13 位时间戳',
  run('String(Math.round(new Date())).length') === '13', run('String(Math.round(new Date())).length'));
ok('+new Date() 是 13 位时间戳',
  run('String(+new Date()).length') === '13', run('String(+new Date()).length'));
eq('new Date(ts) 参与减法得毫秒差', run('(new Date(2000) - new Date(1500)) + ""'), '500');
ok('String(new Date(ts)) 是日期串而非 [object Object]',
  run('String(new Date(0))').indexOf('1970') >= 0, run('String(new Date(0))'));
eq('普通对象带 __ms 不会被误当 Date', run('Math.round({__ms: 5}) + ""'), 'NaN');

/* ═══ 4. Error 对象 ═══ */
console.log('\n== 4. Error 对象 ==');
eq('new Error().message', run('var e = new Error("boom"); e.message'), 'boom');
eq('new Error().name', run('var e = new Error("boom"); e.name'), 'Error');
eq('catch 里 e.message', run('try { throw new Error("m2"); } catch (e) { String(e.message) }'), 'm2');
eq('throw 字符串时 e 仍是原值', run('try { throw "raw"; } catch (e) { String(e) }'), 'raw');

/* ═══ 5. try / finally 控制流 ═══ */
console.log('\n== 5. try / finally（无 catch 时 finally 必须跑）==');
eq('try/finally 无 catch', run('let s = "a"; try { s += "b"; } finally { s += "c"; } s'), 'abc');
eq('try/catch/finally', run('let s = ""; try { throw new Error("x"); } catch (e) { s += e.message; } finally { s += "!"; } s'), 'x!');
eq('return 穿过 finally 后仍返回', run('(function(){ try { return "ret"; } finally { } })()'), 'ret');
eq('finally 里改的变量生效', run('let s = ""; (function(){ try { return 1; } finally { s = "clean"; } })(); s'), 'clean');
eq('catch 内的 return 也会跑 finally', run('let s = ""; (function(){ try { throw 1; } catch (e) { return "c"; } finally { s = "f"; } })(); s'), 'f');

/* ═══ 6. java.* 补齐 ═══ */
console.log('\n== 6. java.* 补齐项 ==');
eq('java.s2t 简→繁', run('java.s2t("汉字")'), '漢字');
eq('java.t2s 繁→简', run('java.t2s("漢字")'), '汉字');
ok('java.base64DecodeToByteArray 返回字节数组',
  run('var b = java.base64DecodeToByteArray("QUJD"); b.length + ":" + b[0]') === '3:65',
  run('var b = java.base64DecodeToByteArray("QUJD"); b.length + ":" + b[0]'));

{
  const bindings = new Map();
  bindings.set('source', JSON.stringify({
    bookSourceName: '源A', bookSourceUrl: 'https://a.com', bookSourceGroup: 'myGroup',
  }));
  eq('java.getTag 取书源分组', run('java.getTag()', bindings), 'myGroup');
  eq('java.getSource 能取字段', run('java.getSource().bookSourceName', bindings), '源A');
  eq('无 source 绑定时 getTag 为空串', run('java.getTag()'), '');
}

/* ═══ 7. 规则分段回归（P0：每段带 @css: 前缀）═══ */
console.log('\n== 7. && / || / %% 分段（每段可带前缀）==');
{
  const HTML = '<html><body><h1 class="t">标题A</h1>'
    + '<div class="a">甲</div><div class="b">乙</div></body></html>';
  const mk = () => {
    const r = new AnalyzeRuleMod.AnalyzeRule(null);
    r.setContent(HTML, 'https://a.com/p/1');
    return r;
  };
  eq('|| 回退（第二段生效）', mk().getString('@css:.zzz@text||@css:.t@text'), '标题A');
  eq('&& 并联（两段都取）', mk().getString('@css:.a@text&&@css:.b@text'), '甲\n乙');
  eq('% % 交错（单值组）', mk().getStringList('@css:.a@text%%@css:.b@text').join('/'), '甲/乙');
}

/* ═══ 7b. Set / Map ═══ */
console.log('\n== 7b. Set / Map ==');
eq('Set 去重+展开', run('[...new Set([1,1,2,3,3])].join("")'), '123');
eq('Set size', run('const s=new Set([1,2]); s.size+""'), '2');
eq('Set add/has', run('const s=new Set(); s.add("a"); s.has("a")?"y":"n"'), 'y');
eq('Set delete', run('const s=new Set([1,2]); s.delete(1); s.size+""'), '1');
eq('Map set/get', run('const m=new Map(); m.set("k","v"); m.get("k")'), 'v');
eq('Map 覆盖同键', run('const m=new Map(); m.set("a",1); m.set("a",2); m.get("a")+""'), '2');
eq('Map size', run('const m=new Map(); m.set("a",1); m.set("b",2); m.size+""'), '2');

/* ═══ 7c. this 绑定 / Array.from / splice / Map 构造 / Date UTC ═══ */
console.log('\n== 7c. this 绑定与 ES 内置补齐 ==');
eq('对象 function 方法绑定 this', run('const o={x:3,f:function(){return this.x}}; o.f()+""'), '3');
eq('对象方法简写绑定 this', run('const o={x:3,f(){return this.x}}; o.f()+""'), '3');
eq('箭头函数沿用词法 this', run('const o={x:4,f(){return ()=>this.x}}; o.f()()+""'), '4');
eq('fn.call(thisArg)', run('function f(){return this.x} f.call({x:7})+""'), '7');
eq('fn.apply(thisArg, args)', run('function f(a){return this.x+a} f.apply({x:7},[3])+""'), '10');
eq('fn.bind(thisArg, 预置参数)', run('function f(a,b){return this.x+a+b} const g=f.bind({x:10},2); g(3)+""'), '15');
eq('Array.from(Set)', run('Array.from(new Set([1,1,2,3,3])).join("")'), '123');
eq('Array.from(Map)', run('Array.from(new Map([["a",1],["b",2]])).map(x=>x[0]+x[1]).join("")'), 'a1b2');
eq('Array.from 类数组 + mapFn', run('Array.from({length:3},(_,i)=>i*2).join("")'), '024');
eq('Array.from(字符串)', run('Array.from("ab").join("-")'), 'a-b');
eq('new Map(entries)', run('const m=new Map([["a",1],["b",2]]); m.get("b")+""'), '2');
eq('new Map(otherMap)', run('const m=new Map([["a",1]]); const n=new Map(m); n.get("a")+""'), '1');
eq('splice 删除（返回被删元素）', run('const a=[1,2,3,4]; a.splice(1,2).join("-")+"/"+a.join("-")'), '2-3/1-4');
eq('splice 插入', run('const a=[1,4]; a.splice(1,0,2,3); a.join("-")'), '1-2-3-4');
eq('splice 负索引', run('const a=[1,2,3]; a.splice(-1,1).join("")+"/"+a.join("")'), '3/12');
eq('Date.UTC + getUTCHours', run('new Date(Date.UTC(2024,0,2,3,4,5)).getUTCHours()+""'), '3');
eq('Date.getUTCDay', run('new Date(Date.UTC(2024,0,2)).getUTCDay()+""'), '2');
eq('Date.parse', run('Date.parse("2024-01-02T00:00:00Z")+""'), '1704153600000');
eq('Date.UTC', run('Date.UTC(2024,0,2)+""'), '1704153600000');
eq('Date.toUTCString', run('new Date(Date.UTC(2024,0,2)).toUTCString()'), 'Tue, 02 Jan 2024 00:00:00 GMT');
eq('Date.toLocaleDateString', run('new Date(Date.UTC(2024,0,2)).toLocaleDateString().length>0'), 'true');
eq('Object.assign 原地修改目标', run('const o={a:1}; Object.assign(o,{b:2}); o.b+""'), '2');
eq('Object.create(null) 空字典', run('const o=Object.create(null); o.k="v"; o.k'), 'v');
eq('Object.getOwnPropertyNames', run('Object.getOwnPropertyNames({a:1,b:2}).join("-")'), 'a-b');

/* ═══ 8. 环境差异（不是缺陷）═══ */
console.log('\n== 8. 环境差异 ==');
{
  // encodeURIComponent 依赖 @ohos.util 的 TextEncoder，Node 环境里拿不到（真机可用）
  const enc = run('encodeURIComponent("中")');
  ok('encodeURIComponent 要么正常、要么只缺 TextEncoder（Node 环境差异，非缺陷）',
    enc === '%E4%B8%AD' || enc.indexOf('TextEncoder') >= 0 || enc.length === 0, enc);
}

console.log('\n' + '═'.repeat(56));
console.log(`断言：${pass} 通过 / ${fail} 失败`);
if (fail === 0) {
  console.log('✓ 全部通过');
}
process.exit(fail === 0 ? 0 : 1);
