/**
 * JS 求值步数上限的「重计算书源」开关。
 *
 * 背景（2026-12-07）：有的书源 jsLib 是纯 JS 实现的加密算法（番茄签名的
 * MD5+SM3+AES+XXTEA），一条搜索要 ~2000 万步。默认 20 万步上限会把它们
 * 判成死循环，报「步数超过上限」—— 源直接不可用。
 *
 * 所以做成开关：默认 20 万（保护 UI 线程），用户显式开启后放宽到 2000 万。
 * 开关状态存 preferences（PREF_JS_HEAVY_SOURCES），启动时由 EntryAbility 应用。
 *
 * 跑法：node test/js_step_limit_test.js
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

/* ═══════════ 1. 常量与取值映射 ═══════════ */

ok(J.MAX_STEPS === 200000, '默认上限 20 万', J.MAX_STEPS);
ok(J.MAX_STEPS_HEAVY === 20000000, '放宽上限 2000 万', J.MAX_STEPS_HEAVY);
ok(J.stepLimitFor(true) === J.MAX_STEPS_HEAVY, 'stepLimitFor(true) → 放宽值');
ok(J.stepLimitFor(false) === J.MAX_STEPS, 'stepLimitFor(false) → 默认值');

/* ═══════════ 2. setStepLimit 切换生效（且非法值回落默认） ═══════════ */

{
  J.setStepLimit(J.MAX_STEPS_HEAVY);
  ok(J.currentStepLimit() === J.MAX_STEPS_HEAVY, 'setStepLimit(放宽) 生效');

  J.setStepLimit(J.MAX_STEPS);
  ok(J.currentStepLimit() === J.MAX_STEPS, 'setStepLimit(默认) 生效');

  J.setStepLimit(0);
  ok(J.currentStepLimit() === J.MAX_STEPS, 'setStepLimit(0) 回落默认（不放开保护）');

  J.setStepLimit(-5);
  ok(J.currentStepLimit() === J.MAX_STEPS, 'setStepLimit(负数) 回落默认');
}

/* ═══════════ 3. 行为验证：同一段超步数脚本在两种上限下的表现 ═══════════ */

{
  // 约 30 万次迭代，必然超过 20 万步、远低于 2000 万步
  const heavy = 'var s = 0; for (var i = 0; i < 60000; i++) { s = s + 1; } s';

  J.setStepLimit(J.MAX_STEPS);
  let defaultFailed = false;
  try {
    J.evalJsSync(heavy, new Map());
  } catch (e) {
    defaultFailed = String(e && e.message || e).indexOf('步数') >= 0;
  }
  ok(defaultFailed, '默认上限下，重脚本被判超步数');

  J.setStepLimit(J.MAX_STEPS_HEAVY);
  let heavyOk = false;
  try {
    heavyOk = J.evalJsSync(heavy, new Map()) === '60000';
  } catch (e) {
    heavyOk = false;
  }
  ok(heavyOk, '放宽后同一段脚本能算完');

  // 收尾：恢复默认，避免影响同进程后续用例
  J.setStepLimit(J.MAX_STEPS);
  ok(J.currentStepLimit() === J.MAX_STEPS, '收尾恢复默认上限');
}

/* ═══════════ 4. 静态核对：四处检查点都必须用可切换上限 ═══════════ */

{
  const src = fs.readFileSync(path.join(ETS, 'rule/js/interp/JsInterp.ets'), 'utf8');
  const hits = (src.match(/>\s*gStepLimit/g) || []).length;
  ok(hits === 4, `四处步数检查点都改用 gStepLimit（实际 ${hits} 处）`, '写死 MAX_STEPS 会让开关失效');
  ok(!/>\s*MAX_STEPS\b/.test(src), '没有残留写死的 MAX_STEPS 比较');
}

/* ═══════════ 5. 设置项接线（偏好键 + 两个入口都应用） ═══════════ */

{
  const prefs = fs.readFileSync(path.join(ETS, 'utils/AppPrefs.ets'), 'utf8');
  ok(prefs.includes("PREF_JS_HEAVY_SOURCES: string = 'jsHeavySources'"), '偏好键已定义');

  const ability = fs.readFileSync(path.join(ETS, 'entryability/EntryAbility.ets'), 'utf8');
  ok(ability.includes('PREF_JS_HEAVY_SOURCES') && ability.includes('setStepLimit'),
    'EntryAbility 启动时应用开关', '只在设置页应用的话，重启后失效');

  const page = fs.readFileSync(path.join(ETS, 'pages/SettingsPage.ets'), 'utf8');
  ok(page.includes('onHeavyJsChange') && page.includes('setStepLimit'),
    '设置页切换时立即生效（不重启）');
  ok(page.includes('允许重计算书源'), '设置项文案存在');
}

console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
process.exit(fail > 0 ? 1 : 0);
