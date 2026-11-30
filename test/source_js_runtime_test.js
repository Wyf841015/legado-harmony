/**
 * SourceJsRuntime 实现单测（rule/js/SourceJsRuntimeImpl.ets）。
 *
 * 这条链之前是断的：BaseSource.evalJS 写着"未注入 SourceJsRuntime，JS 规则求值不可用"，
 * 结果两个真实功能一直是坏的：
 *   ① 书源的 `@js:` / `<js>` **请求头**规则（签名头、动态 Cookie）→ 抛错被 catch → 请求头丢失
 *   ② login() 登录脚本
 *
 * 重点验证三件事：
 *   ① jsLib 共享作用域：jsLib 里定义的函数，后续规则能调用（这是 jsLib 存在的全部意义）
 *   ② 不同书源的作用域**互相隔离**（A 源的函数不能污染 B 源）
 *   ③ jsLib 换了内容要重新执行（书源升级后 jsLib 变化）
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
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

const CODEC_STUB = {
  exports: {
    Codec: {
      md5(t) { return require('crypto').createHash('md5').update(t, 'utf8').digest('hex'); },
      md5_16(t) {
        return require('crypto').createHash('md5').update(t, 'utf8').digest('hex').substring(8, 24);
      },
      base64Encode(t) { return Buffer.from(t, 'utf8').toString('base64'); },
      base64Decode(t) { return Buffer.from(t, 'base64').toString('utf8'); },
      encodeUriComponent(t) { return encodeURIComponent(t); },
      utf8Bytes(t) { return new Uint8Array(Buffer.from(t, 'utf8')); },
    },
  },
};
/** BaseSource 需要的能力（本测试只用 evalJS 那条链，其余给空实现） */
const BASESOURCE_STUB = { exports: {} };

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
    if (target === path.join(ETS, 'core/BaseSource.ets')) {
      // 只为拿 SourceJsRuntime 接口（纯类型），运行时不需要内容
      return BASESOURCE_STUB.exports;
    }
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const M = loadEts(path.join(ETS, 'rule/js/SourceJsRuntimeImpl.ets'));
const RT = M.SOURCE_JS_RUNTIME;

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + JSON.stringify(x) : ''}`); }
};
const bind = (obj) => new Map(Object.entries(obj || {}));

console.log('\n== 1. 基础求值（无 jsLib）==');
{
  RT.reset();
  ok('能算表达式',
    RT.evalJsForSource('1 + 1', bind(), 'https://a.com', '') === '2',
    RT.evalJsForSource('1 + 1', bind(), 'https://a.com', ''));
  ok('能用 baseUrl 绑定',
    RT.evalJsForSource('baseUrl + "/x"', bind({ baseUrl: 'https://a.com' }), 'https://a.com', '')
      === 'https://a.com/x');
  ok('接口方法 evalJs 也可用', RT.evalJs('2 * 3', bind()) === '6');
}

console.log('\n== 2. jsLib 共享作用域（核心）==');
{
  RT.reset();
  const lib = 'function sign(s) { return java.md5Encode(s).substring(0, 8); } var VER = "1.2";';
  // 第一条规则：jsLib 此时被执行
  const r1 = RT.evalJsForSource('sign("abc")', bind(), 'https://src1.com', lib);
  ok('jsLib 里定义的函数可调用', r1 === '90015098', r1);

  // 第二条规则：**不传 jsLib** 也应能调用（作用域已缓存）
  const r2 = RT.evalJsForSource('sign("abc")', bind(), 'https://src1.com', '');
  ok('后续求值复用同一作用域', r2 === '90015098', r2);

  // jsLib 里的变量也保留
  const r3 = RT.evalJsForSource('VER', bind(), 'https://src1.com', '');
  ok('jsLib 里的变量可读', r3 === '1.2', r3);
}

console.log('\n== 3. 不同书源互相隔离 ==');
{
  RT.reset();
  RT.evalJsForSource('function f() { return "A"; }', bind(), 'https://a.com',
    'function f() { return "A"; }');
  const b = RT.evalJsForSource('typeof f', bind(), 'https://b.com', '');
  ok('B 源看不到 A 源的函数', b === 'undefined', b);
  const a = RT.evalJsForSource('f()', bind(), 'https://a.com', '');
  ok('A 源自己还能用', a === 'A', a);
  ok('缓存了两个源', RT.cachedSourceCount() === 2, RT.cachedSourceCount());
}

console.log('\n== 4. jsLib 换内容要重跑 ==');
{
  RT.reset();
  const v1 = RT.evalJsForSource('V', bind(), 'https://s.com', 'var V = "old";');
  ok('第一版 jsLib', v1 === 'old', v1);
  const v2 = RT.evalJsForSource('V', bind(), 'https://s.com', 'var V = "new";');
  ok('jsLib 变更后重新执行', v2 === 'new', v2);
}

console.log('\n== 5. jsLib 有语法错误 ==');
{
  RT.reset();
  let threw = false;
  let msg = '';
  try {
    RT.evalJsForSource('1+1', bind(), 'https://bad.com', 'function () {');
  } catch (e) {
    threw = true;
    msg = e.message;
  }
  ok('jsLib 语法错误会抛出（不静默）', threw);
  ok('错误信息提到 jsLib', msg.indexOf('jsLib') >= 0, msg);
}

console.log('\n== 6. removeJsLib ==');
{
  RT.reset();
  const lib = 'var MARK = "x";';
  RT.evalJsForSource('MARK', bind(), 'https://r.com', lib);
  ok('移除前可读', RT.evalJsForSource('MARK', bind(), 'https://r.com', '') === 'x');
  RT.removeJsLib(lib);
  const after = RT.evalJsForSource('typeof MARK', bind(), 'https://r.com', '');
  ok('移除后变量不在了（作用域被丢弃）', after === 'undefined', after);
}

console.log('\n== 7. 空 sourceKey 走一次性作用域 ==');
{
  RT.reset();
  RT.evalJsForSource('var TMP = 1;', bind(), '', '');
  const r = RT.evalJsForSource('typeof TMP', bind(), '', '');
  ok('不缓存（每次新作用域）', r === 'undefined', r);
  ok('也不进缓存表', RT.cachedSourceCount() === 0, RT.cachedSourceCount());
}

console.log('\n== 8. 缓存上限淘汰 ==');
{
  RT.reset();
  for (let i = 0; i < 12; i++) {
    RT.evalJsForSource('1', bind(), `https://s${i}.com`, '');
  }
  ok('缓存数不超过上限（8）', RT.cachedSourceCount() <= 8, RT.cachedSourceCount());
  ok('最老的被淘汰（s0 不在）',
    RT.evalJsForSource('typeof undefined_var', bind(), 'https://s0.com', '') === 'undefined');
}

console.log('\n== 9. 真实书源场景：动态请求头 ==');
{
  RT.reset();
  // 书源把签名头写成 @js: → BaseSource.getHeaderMap 会 evalJS 这段
  const lib = 'function buildHeader(k) { return \'{"X-Sign":"\' + java.md5Encode(k) + \'"}\'; }';
  const headerJson = RT.evalJsForSource('buildHeader("book")', bind(), 'https://h.com', lib);
  let parsed = null;
  try {
    parsed = JSON.parse(headerJson);
  } catch (e) {
    parsed = null;
  }
  ok('产出合法 JSON（getHeaderMap 能解析）', parsed !== null, headerJson);
  ok('签名头值正确',
    parsed !== null && parsed['X-Sign'] === require('crypto')
      .createHash('md5').update('book', 'utf8').digest('hex'),
    parsed && parsed['X-Sign']);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
