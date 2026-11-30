/**
 * 书源上下文注入（java.getCookie / getHeaderMap / removeCookie）端到端单测。
 *
 * 验证的是**接线是否真的通**，不是「函数能调」：
 *   ① setSourceContext 注入后，@js 里 java.getCookie() 拿到的是那个 cookie
 *   ② java.getHeaderMap() 返回的对象能按属性名取
 *   ③ java.removeCookie('x') 只删指定名字，其余保留
 *   ④ java.clearCookie() 触发清理回调
 *   ⑤ java.deviceID() 拿得到注入的设备标识
 *   ⑥ 未注入时返回空串而不是抛错（书源拿不到上下文不该整段 JS 崩掉）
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
  const fn = new Function('exports', 'module', 'require', transpile(file));
  const req = (spec) => {
    if (spec.startsWith('@kit.')) return {};
    const target = path.resolve(path.dirname(file), spec).replace(/\.ets$/, '') + '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

// Codec / Crypto 用 node crypto 顶
const nodeCrypto = require('crypto');
cache.set(path.join(ETS, 'utils/Codec.ets'), {
  exports: { Codec: {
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
  } },
});

const { AnalyzeRule } = loadEts(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));
const { SyncJsEvaluator } = loadEts(path.join(ETS, 'rule/js/JsEvaluatorAdapter.ets'));

let pass = 0;
let fail = 0;
const failures = [];

function check(name, fn, expected) {
  let actual;
  try {
    actual = fn();
  } catch (e) {
    actual = `[抛错] ${e.message}`;
  }
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (ok) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    failures.push(`${name}  期望 ${JSON.stringify(expected)} 实际 ${JSON.stringify(actual)}`);
    console.log(`  ✗ ${name}  期望 ${JSON.stringify(expected)} 实际 ${JSON.stringify(actual)}`);
  }
}

function makeRule(cookie, headers, deviceId, onClear) {
  const r = new AnalyzeRule(new SyncJsEvaluator(false));
  r.setSourceContext(cookie, headers, deviceId, onClear);
  return r;
}

console.log('═══ 未注入时（书源不该崩）═══');
{
  const r = new AnalyzeRule(new SyncJsEvaluator(false));
  check('getCookie 返回空串', () => r.evalJS('java.getCookie()', null), '');
  check('deviceID 返回空串', () => r.evalJS('java.deviceID()', null), '');
  check('getHeaderMap 返回空对象', () => r.evalJS('"" + java.getHeaderMap()["x"]', null), 'undefined');
}

console.log('\n═══ 注入 cookie ═══');
{
  const r = makeRule('token=abc123; uid=42', new Map(), '');
  check('getCookie 拿到完整串', () => r.evalJS('java.getCookie()', null), 'token=abc123; uid=42');
  check('JS 里能截取', () => r.evalJS('java.getCookie().split("; ")[0]', null), 'token=abc123');
}

console.log('\n═══ 注入 header ═══');
{
  const h = new Map();
  h.set('Referer', 'https://example.com/');
  h.set('X-Custom', 'v1');
  const r = makeRule('', h, '');
  check('按属性名取 Referer', () => r.evalJS('java.getHeaderMap()["Referer"]', null), 'https://example.com/');
  check('按属性名取自定义头', () => r.evalJS('java.getHeaderMap()["X-Custom"]', null), 'v1');
}

console.log('\n═══ deviceID ═══');
{
  const r = makeRule('', new Map(), 'DEV-0001');
  check('拿到注入的设备号', () => r.evalJS('java.deviceID()', null), 'DEV-0001');
}

console.log('\n═══ removeCookie 只删指定项 ═══');
{
  const r = makeRule('a=1; b=2; c=3', new Map(), '');
  check('删 b 后剩 a、c', () => {
    r.evalJS('java.removeCookie("b")', null);
    return r.evalJS('java.getCookie()', null);
  }, 'a=1; c=3');
}

console.log('\n═══ clearCookie 触发清理回调 ═══');
{
  let cleared = 0;
  const r = makeRule('a=1', new Map(), '', () => { cleared++; });
  check('回调被调用一次', () => {
    r.evalJS('java.clearCookie()', null);
    return cleared;
  }, 1);
  check('清空后 getCookie 为空', () => r.evalJS('java.getCookie()', null), '');
}

console.log('\n═══ initUrl 切换基址 ═══');
{
  // 注意：getString('@href') 按上游语义**不**补全 URL（补全是 getStringAsUrl /
  // 业务层 readUrlField 的职责），所以这里验的是 baseUrl 真的被换掉了。
  const r = new AnalyzeRule(new SyncJsEvaluator(false));
  r.setContent('<a href="/x">y</a>', 'https://old.com/页');
  check('初始基址', () => r.getBaseUrl(), 'https://old.com/页');
  check('initUrl 后基址被替换', () => {
    r.evalJS('java.initUrl("https://new.com/a/b")', null);
    return r.getBaseUrl();
  }, 'https://new.com/a/b');
  check('相对链接按新基址补全（走 getStringAsUrl）', () => r.getStringAsUrl('tag.a@href'), 'https://new.com/x');
}

console.log('\n════════════════════════════');
console.log(`合计：${pass} 通过 / ${fail} 失败`);
if (failures.length) {
  console.log('\n未通过：');
  for (const f of failures) console.log('  · ' + f);
}
process.exit(fail === 0 ? 0 : 1);
