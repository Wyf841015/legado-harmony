/**
 * 复合赋值运算符：`&=` `|=` `^=` 曾经缺失导致整段 jsLib 解析失败。
 *
 * 背景（2026-12-07 实测）：
 *   红果短剧[官方] 的 jsLib（45KB，番茄签名算法）里有 `count &= 31`
 *   和 `state[index] ^= ...`。JsLexer 的 PUNCTUATORS 表里唯独漏了
 *   `&= |= ^=`（`&&= ||= ??= <<= >>= += -= *=` 都有），于是 `a &= b`
 *   被切成 `a` `&` `=`，parser 看到孤立的 `=` 直接报
 *   「无法解析的记号「=」」—— 整段 jsLib 解析失败，该源完全不可用。
 *
 * 注意：JsParser 的 ASSIGN_OPS 一直是全的，只有 lexer 漏。
 * 两边必须对齐，否则症状是"parser 明明支持却解析失败"，很难猜。
 *
 * 跑法：node test/js_assign_ops_test.js
 */
const __ROOT = require("path").join(__dirname, "..");
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = path.resolve(__dirname, '../entry/src/main/ets');
let pass = 0;
let fail = 0;

function ok(name, cond, detail) {
  if (cond) {
    pass += 1;
    console.log(`  ✓ ${name}`);
  } else {
    fail += 1;
    console.log(`  ✗ ${name}${detail === undefined ? '' : ' — ' + detail}`);
  }
}

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
}

const cache = new Map();
function load(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const fn = new Function('exports', 'module', 'require', transpile(file));
  const req = (spec) => {
    if (spec.startsWith('@kit.')) return {};
    const target = path.resolve(path.dirname(file), spec).replace(/\.ets$/, '') + '.ets';
    if (!fs.existsSync(target)) return {};
    return load(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

const crypto = require('crypto');
cache.set(path.join(ETS, 'utils/Codec.ets'), {
  exports: { Codec: {
    md5: (t) => crypto.createHash('md5').update(t, 'utf8').digest('hex'),
    md5_16: (t) => crypto.createHash('md5').update(t, 'utf8').digest('hex').substring(8, 24),
    md5Upper: (t) => crypto.createHash('md5').update(t, 'utf8').digest('hex').toUpperCase(),
    sha1: (t) => crypto.createHash('sha1').update(t, 'utf8').digest('hex'),
    sha256: (t) => crypto.createHash('sha256').update(t, 'utf8').digest('hex'),
    base64Encode: (t) => Buffer.from(t, 'utf8').toString('base64'),
    base64Decode: (t) => Buffer.from(t, 'base64').toString('utf8'),
    base64EncodeBytes: (b) => Buffer.from(b).toString('base64'),
    base64DecodeBytes: (t) => new Uint8Array(Buffer.from(t, 'base64')),
    utf8Bytes: (t) => new Uint8Array(Buffer.from(t, 'utf8')),
    utf8String: (b) => Buffer.from(b).toString('utf8'),
    toHex: (b) => Buffer.from(b).toString('hex'),
    toHexUpper: (b) => Buffer.from(b).toString('hex').toUpperCase(),
    fromHex: (t) => new Uint8Array(Buffer.from(t, 'hex'))
  }}
});

const J = load(path.join(ETS, 'rule/js/interp/JsInterp.ets'));

/* ═══════════ 1. 三个曾经缺失的按位复合赋值 ═══════════ */

{
  ok(J.evalJsSync('var a = 7; a &= 3; a', new Map()) === '3', '&= 按位与赋值');
  ok(J.evalJsSync('var a = 4; a |= 1; a', new Map()) === '5', '|= 按位或赋值');
  ok(J.evalJsSync('var a = 6; a ^= 3; a', new Map()) === '5', '^= 按位异或赋值');
}

/* ═══════════ 2. 不能被切坏：`&` `|` `^` 单字符仍要正常 ═══════════ */

{
  ok(J.evalJsSync('var a = 6 & 3; a', new Map()) === '2', '单个 & 仍按位与');
  ok(J.evalJsSync('var a = 4 | 1; a', new Map()) === '5', '单个 | 仍按位或');
  ok(J.evalJsSync('var a = 6 ^ 3; a', new Map()) === '5', '单个 ^ 仍按位异或');
  ok(J.evalJsSync('var a = true && false; a', new Map()) === 'false', '&& 未被 & 干扰');
  ok(J.evalJsSync('var a = false || true; a', new Map()) === 'true', '|| 未被 | 干扰');
}

/* ═══════════ 3. 已有的复合赋值不能被回归 ═══════════ */

{
  ok(J.evalJsSync('var a = 1; a += 2; a', new Map()) === '3', '+= 仍正常');
  ok(J.evalJsSync('var a = 5; a -= 2; a', new Map()) === '3', '-= 仍正常');
  ok(J.evalJsSync('var a = 3; a *= 2; a', new Map()) === '6', '*= 仍正常');
  ok(J.evalJsSync('var a = 1; a <<= 3; a', new Map()) === '8', '<<= 仍正常');
  ok(J.evalJsSync('var a = 16; a >>>= 2; a', new Map()) === '4', '>>>= 仍正常');
}

/* ═══════════ 4. 与 &&= ||= ??= 的区分（三字符优先于两字符） ═══════════ */

{
  ok(J.evalJsSync('var a = 0; a ||= 9; a', new Map()) === '9', '||= 不被 |= 吃掉');
  ok(J.evalJsSync('var a = 5; a &&= 3; a', new Map()) === '3', '&&= 不被 &= 吃掉');
  ok(J.evalJsSync('var a = null; a ??= 7; a', new Map()) === '7', '??= 不被 ?. 吃掉');
}

/* ═══════════ 5. 真实形态：源码里那种位运算累加 ═══════════ */

{
  // fanqieRotl32 里的写法：count &= 31
  const c1 = J.evalJsSync('var count = 37; count &= 31; count', new Map());
  ok(c1 === '5', 'count &= 31（红果 jsLib 的真实写法）', c1);

  // fanqieAesEncryptBlock 里的写法：state[i] ^= key[i]
  const c2 = J.evalJsSync(
    'var s = [1, 2, 3]; var k = [3, 3, 3]; for (var i = 0; i < 3; i++) s[i] ^= k[i]; s.join(",")',
    new Map());
  ok(c2 === '2,1,0', '数组元素 ^= （AES 轮密钥异或的真实写法）', c2);
}

/* ═══════════ 6. 静态核对：lexer 与 parser 运算符表必须一致 ═══════════ */

{
  const lexSrc = fs.readFileSync(path.join(ETS, 'rule/js/interp/JsLexer.ets'), 'utf8');
  const parSrc = fs.readFileSync(path.join(ETS, 'rule/js/interp/JsParser.ets'), 'utf8');
  const must = ['&=', '|=', '^='];
  for (const op of must) {
    ok(lexSrc.includes(`'${op}'`), `JsLexer 的 PUNCTUATORS 含 ${op}`, '漏了会切坏复合赋值');
  }
  const assignLine = parSrc.match(/const ASSIGN_OPS[^=]*=\s*\[([\s\S]*?)\]/);
  ok(assignLine !== null, '找到 JsParser 的 ASSIGN_OPS');
  if (assignLine !== null) {
    for (const op of must) {
      ok(assignLine[1].includes(`'${op}'`), `ASSIGN_OPS 含 ${op}`, 'parser 与 lexer 需对齐');
    }
  }
}

console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
process.exit(fail > 0 ? 1 : 0);
