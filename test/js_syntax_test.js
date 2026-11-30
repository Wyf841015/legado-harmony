/**
 * @js 解释器 · 语法覆盖探测
 *
 * 目的不是「跑通就完事」，而是把「书源真会写、但我们可能不支持」的语法逐个试一遍，
 * 明确区分三种状态：
 *   ✓ 支持        —— 结果正确
 *   ⚠ 静默算错    —— 能跑但值不对（最危险，书源无从察觉）
 *   ✗ 明确抛错    —— 至少调用方能看到
 *
 * 这几种语法的实测使用率（1735 个书源统计）：
 *   可选链 ?.     34 源
 *   解构          18 源
 *   switch         7 源
 *   for...of       6 源
 *   空值合并 ??    6 源
 *   do-while       1 源
 *   class          3 源
 *
 * 运行：node test/js_syntax_test.js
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
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    if (spec.startsWith('@kit.')) return {};
    if (spec === '../../../utils/Codec' || spec.endsWith('/utils/Codec')) {
      return loadEts(path.join(ETS, 'utils/Codec.ets'));
    }
    if (spec === '../../../utils/Crypto' || spec.endsWith('/utils/Crypto')) {
      return loadEts(path.join(ETS, 'utils/Crypto.ets'));
    }
    let target = path.resolve(path.dirname(file), spec);
    target = target.endsWith('.ets') ? target : target + '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

// Codec / Crypto 依赖 @kit.ArkTS 与 cryptoFramework：测试里用 node crypto 顶
const nodeCrypto = require('crypto');
const codecStub = {
  Codec: {
    md5: (t) => nodeCrypto.createHash('md5').update(t, 'utf8').digest('hex'),
    md5_16: (t) => nodeCrypto.createHash('md5').update(t, 'utf8').digest('hex').substring(8, 24),
    md5Upper: (t) => nodeCrypto.createHash('md5').update(t, 'utf8').digest('hex').toUpperCase(),
    sha1: (t) => nodeCrypto.createHash('sha1').update(t, 'utf8').digest('hex'),
    sha256: (t) => nodeCrypto.createHash('sha256').update(t, 'utf8').digest('hex'),
    base64Encode: (t) => Buffer.from(t, 'utf8').toString('base64'),
    base64Decode: (t) => Buffer.from(t, 'base64').toString('utf8'),
    base64EncodeBytes: (b) => Buffer.from(b).toString('base64'),
    base64DecodeBytes: (t) => new Uint8Array(Buffer.from(t, 'base64')),
    utf8Bytes: (t) => new Uint8Array(Buffer.from(t, 'utf8')),
    utf8String: (b) => Buffer.from(b).toString('utf8'),
    toHex: (b) => Buffer.from(b).toString('hex'),
    toHexUpper: (b) => Buffer.from(b).toString('hex').toUpperCase(),
    fromHex: (t) => new Uint8Array(Buffer.from(t, 'hex')),
  },
};
cache.set(path.join(ETS, 'utils/Codec.ets'), { exports: codecStub });

const interpMod = loadEts(path.join(ETS, 'rule/js/interp/JsInterp.ets'));
const evalJsSync = interpMod.evalJsSync;

let pass = 0;
let fail = 0;
const failures = [];

function check(name, script, expected) {
  let actual;
  try {
    actual = evalJsSync(script, new Map());
  } catch (e) {
    actual = `[抛错] ${e.message}`;
  }
  const ok = actual === expected;
  if (ok) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    failures.push(`${name}\n      期望: ${JSON.stringify(expected)}\n      实际: ${JSON.stringify(actual)}`);
    console.log(`  ✗ ${name}  期望 ${JSON.stringify(expected)} 实际 ${JSON.stringify(actual)}`);
  }
}

console.log('═══ 可选链 ?. ═══');
check('对象存在属性', 'var o={a:{b:1}}; o?.a?.b', '1');
check('中途为 null 返回 undefined（空串）', 'var o=null; o?.a?.b', '');
check('不可选链时属性缺失', 'var o={}; ""+o.a', 'undefined');

console.log('\n═══ 空值合并 ?? ═══');
check('左为 null 取右', 'var a=null; a ?? "x"', 'x');
check('左为 undefined 取右', 'var a; a ?? "y"', 'y');
check('左为 0 不取右（0 不是 nullish）', 'var a=0; a ?? 9', '0');
check('左为空串不取右', 'var a=""; a ?? "z"', '');

console.log('\n═══ switch ═══');
check('命中 case', 'var x=2; var r=""; switch(x){ case 1: r="a"; break; case 2: r="b"; break; default: r="c"; } r', 'b');
check('走 default', 'var x=9; var r=""; switch(x){ case 1: r="a"; break; default: r="c"; } r', 'c');
check('fallthrough', 'var x=1; var r=""; switch(x){ case 1: r+="a"; case 2: r+="b"; break; } r', 'ab');

console.log('\n═══ for...of ═══');
check('遍历数组', 'var s=""; for (var v of [1,2,3]) { s+=v; } s', '123');
check('遍历字符串', 'var s=""; for (var c of "ab") { s+=c+"-"; } s', 'a-b-');

console.log('\n═══ 解构赋值 ═══');
check('对象解构', 'var {a,b} = {a:1,b:2}; ""+a+b', '12');
check('数组解构', 'var [x,y] = [3,4]; ""+x+y', '34');
check('带默认值', 'var {a=7} = {}; ""+a', '7');

console.log('\n═══ do-while ═══');
check('至少执行一次', 'var i=0; var s=""; do { s+=i; i++; } while(i<3); s', '012');

console.log('\n═══ class ═══');
check('定义与实例化', 'class A { constructor(){ this.v=5; } get(){ return this.v; } } var a=new A(); ""+a.get()', '5');

console.log('\n════════════════════════════');
console.log(`合计：${pass} 通过 / ${fail} 失败`);
if (failures.length) {
  console.log('\n未通过的语法：');
  for (const f of failures) console.log('  · ' + f);
}
process.exit(fail === 0 ? 0 : 1);
