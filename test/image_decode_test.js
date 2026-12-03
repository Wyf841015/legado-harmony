/**
 * 图片字节二次解密（ImageDecode）测试
 *
 * 运行：node test/image_decode_test.js
 *
 * 对齐上游 `ImageUtils.decode` / `skipDecode`：
 *   · 没配脚本 → 不解密（skipDecode=true），evalDecode 返回 null；
 *   · 脚本报错 / 返回空 → 返回 null（调用方退回原始字节，绝不能把整页拖垮）；
 *   · 脚本返回 base64 → 解成字节。
 *
 * 与上游的差异（已在实现文件里写明）：字节进出 JS 走 base64，而不是 InputStream/ByteArray。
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
      base64Encode(t) { return Buffer.from(t, 'utf8').toString('base64'); },
      base64Decode(t) { return Buffer.from(t, 'base64').toString('utf8'); },
      base64EncodeBytes(b) { return Buffer.from(b).toString('base64'); },
      base64DecodeBytes(t) { return new Uint8Array(Buffer.from(t, 'base64')); },
      utf8Bytes(t) { return new Uint8Array(Buffer.from(t, 'utf8')); },
      utf8String(b) { return Buffer.from(b).toString('utf8'); },
      encodeUriComponent(t) { return encodeURIComponent(t); },
      toHex(b) { return Buffer.from(b).toString('hex'); },
    },
  },
};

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

const { BookSource } = loadEts(path.join(ETS, 'core/BookSource.ets'));
const { ImageDecode } = loadEts(path.join(ETS, 'rule/js/ImageDecode.ets'));

let pass = 0;
let fail = 0;
const eq = (name, actual, expected) => {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name} → 期望 ${e}，实际 ${a}`);
  }
};

const bytesOf = (s) => new Uint8Array(Buffer.from(s, 'latin1'));
const textOf = (b) => (b === null ? null : Buffer.from(b).toString('latin1'));

function sourceWith(coverJs, contentJs) {
  const source = new BookSource();
  source.bookSourceUrl = 'https://a.com';
  source.bookSourceName = '测试源';
  source.coverDecodeJs = coverJs === undefined ? '' : coverJs;
  source.getContentRule().imageDecode = contentJs === undefined ? '' : contentJs;
  return source;
}

/* ═══ 1. 规则取值与 skipDecode ═══ */
console.log('\n== 1. 规则取值 ==');
{
  eq('没配 → skipDecode 为 true', ImageDecode.skipDecode(sourceWith('', ''), true), true);
  eq('没配 → evalDecode 返回 null',
    ImageDecode.evalDecode(sourceWith('', ''), true, 'https://a.com/1.jpg', bytesOf('abc')), null);
  eq('source 为 null → skipDecode true', ImageDecode.skipDecode(null, true), true);
  eq('source 为 null → evalDecode null',
    ImageDecode.evalDecode(null, false, 'x', bytesOf('abc')), null);

  eq('封面脚本 → 取 coverDecodeJs',
    ImageDecode.ruleJsOf(sourceWith('return 1', 'return 2'), true), 'return 1');
  eq('正文脚本 → 取 contentRule.imageDecode',
    ImageDecode.ruleJsOf(sourceWith('return 1', 'return 2'), false), 'return 2');
  eq('@js: 前缀被剥掉',
    ImageDecode.ruleJsOf(sourceWith('@js: return 3', ''), true), 'return 3');
}

/* ═══ 2. 脚本执行 ═══ */
console.log('\n== 2. 脚本执行 ==');
{
  const src = 'https://a.com/c.jpg';
  const original = bytesOf('ORIGINAL')

  eq('脚本返回常量 base64 → 解成对应字节',
    textOf(ImageDecode.evalDecode(sourceWith('"QUJD"', ''), true, src, original)), 'ABC');
  eq('脚本原样回传 result（base64 进、base64 出）→ 字节不变',
    textOf(ImageDecode.evalDecode(sourceWith('result', ''), true, src, original)), 'ORIGINAL');
  // src 绑定可读：base64Encode(src) 再被 decode 回来，应当逐字等于 src
  eq('脚本里能读 src 绑定',
    textOf(ImageDecode.evalDecode(sourceWith('java.base64Encode(src)', ''), true, 'hello',
      original)), 'hello');
  eq('脚本返回空串 → null（调用方用原始字节）',
    ImageDecode.evalDecode(sourceWith('""', ''), true, src, original), null);
  eq('脚本抛错 → null',
    ImageDecode.evalDecode(sourceWith('throw new Error("boom")', ''), true, src, original), null);
  eq('原始字节为空 → null',
    ImageDecode.evalDecode(sourceWith('result', ''), true, src, new Uint8Array(0)), null);
  eq('正文图走 contentRule.imageDecode（同一机制）',
    textOf(ImageDecode.evalDecode(sourceWith('', '"WFla"'), false, src, original)), 'XYZ');
}

console.log('\n' + '═'.repeat(56));
console.log(`断言：${pass} 通过 / ${fail} 失败`);
if (fail === 0) {
  console.log('✓ 全部通过');
}
process.exit(fail === 0 ? 0 : 1);
