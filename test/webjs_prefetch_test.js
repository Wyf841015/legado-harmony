/**
 * `@webJs` 预取测试
 *
 * 运行：node test/webjs_prefetch_test.js
 *
 * ## 背景
 *
 * 规则求值是同步的，`@webJs` 必须等后台 WebView。方案是把"等 WebView"提前到解析之前：
 * 抽片段 → WebView 逐条执行 → 结果表塞进 analyzer → 同步解析时查表。
 * 拿不到就退回同步求值（DOM-free 脚本仍能跑），**不伪造 DOM**。
 *
 * 这份测试钉住三件事：
 *   1. 片段抽取（`@webJs:` / `<webJs>` / 复合规则拆段 / 去重 / 不是 webJs 就不抽）；
 *   2. 预取结果表真的被 `@webJs` 分支用上（有命中返回命中值，不跑脚本）；
 *   3. 没有命中时退回同步求值，且 DOM-free 脚本仍可用。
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

const { AnalyzeRule } = loadEts(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));
const { WebJsPrefetch } = loadEts(path.join(ETS, 'rule/engine/WebJsPrefetch.ets'));
const { SHARED_JS_EVALUATOR } = loadEts(path.join(ETS, 'rule/js/JsEvaluatorAdapter.ets'));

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

const analyzerOf = (html) => {
  const rule = new AnalyzeRule(SHARED_JS_EVALUATOR);
  rule.setContent(html, 'https://a.com/book/1');
  return rule;
};

/* ═══ 1. 片段抽取 ═══ */
console.log('\n== 1. 片段抽取 ==');
{
  eq('单条 @webJs', WebJsPrefetch.collect(['@webJs:document.querySelector(".t").innerText']),
    ['document.querySelector(".t").innerText']);
  eq('<webJs> 形式', WebJsPrefetch.collect(['<webJs>window.a + 1</webJs>']), ['window.a + 1']);
  eq('复合规则按 || 拆（第二段是 webJs）',
    WebJsPrefetch.collect(['@css:.t@text||@webJs:document.title']), ['document.title']);
  eq('复合规则按 && 拆（两段都是 webJs，含去重前的两条）',
    WebJsPrefetch.collect(['@webJs:a()&&@webJs:b()']), ['a()', 'b()']);
  eq('相同脚本去重',
    WebJsPrefetch.collect(['@webJs:x()', '@webJs:x()']), ['x()']);
  eq('不是 webJs → 空', WebJsPrefetch.collect(['@css:.t@text', '@js:1+1']), []);
  eq('空值/空串安全', WebJsPrefetch.collect([null, '', undefined]), []);
  // 引用 result 的脚本不预取（预取时还没有 result 的值）
  eq('引用 result 的脚本跳过预取',
    WebJsPrefetch.collect(['@webJs:result.replace("a","b")']), []);
  eq('result 出现在字符串里不算引用',
    WebJsPrefetch.collect(['@webJs:"result".length + ""']), ['"result".length + ""']);
  eq('resultXxx 这种前缀相同的不算引用',
    WebJsPrefetch.collect(['@webJs:resultSet.size']), ['resultSet.size']);
  eq('真正引用 result（前后是运算符/括号）→ 跳过',
    WebJsPrefetch.collect(['@webJs:(result || "").trim()']), []);
  eq('单引号里出现 result 不算引用',
    WebJsPrefetch.collect(["@webJs:'result' + 1"]), ["'result' + 1"]);

  eq('has 命中 @webJs', WebJsPrefetch.has(['@css:.t@text', '@webJs:f()']), true);
  eq('has 命中 <webJs>', WebJsPrefetch.has(['<webJs>f()</webJs>']), true);
  eq('has 未命中', WebJsPrefetch.has(['@css:.t@text']), false);
}

/* ═══ 2. 预取结果表被用上 ═══ */
console.log('\n== 2. 预取结果优先 ==');
{
  const snippet = 'document.querySelector(".t").innerText';
  const map = new Map();
  map.set(snippet, '预取到的标题');

  const rule = analyzerOf('<div class="t">静态标题</div>');
  rule.setWebJsResults(map);
  eq('命中预取 → 用预取值', rule.getString(`@webJs:${snippet}`), '预取到的标题');
  eq('未命中 → 退回同步求值（DOM-free 脚本可跑）',
    rule.getString('@webJs:1 + 1 + ""'), '2');
  eq('查看已预取的表', rule.getWebJsResults().size, 1);

  // 没有预取时，依赖 DOM 的脚本拿不到值（不伪造 document）
  const bare = analyzerOf('<div class="t">静态标题</div>');
  const domValue = bare.getString(`@webJs:${snippet}`);
  eq('没有预取 + 依赖 DOM → 空（不伪造）', domValue, '');

  // setWebJsResults(null) 等价于没预取
  const nulled = analyzerOf('<i></i>');
  nulled.setWebJsResults(null);
  eq('setWebJsResults(null) 安全', nulled.getWebJsResults().size, 0);
}

/* ═══ 3. run 在没有 WebView 宿主时安全跳过 ═══ */
console.log('\n== 3. 无 WebView 宿主时安全 ==');
{
  (async () => {
    const out = await WebJsPrefetch.run(['document.title'], 'https://a.com/book/1', new Map());
    eq('无 renderer → 空表（不抛、不等超时）', out.size, 0);

    const prepared = await WebJsPrefetch.prepare(['@css:.t@text'], 'https://a.com', new Map());
    eq('没有 webJs 的规则 → prepare 空表', prepared.size, 0);

    console.log('\n' + '═'.repeat(56));
    console.log(`断言：${pass} 通过 / ${fail} 失败`);
    if (fail === 0) {
      console.log('✓ 全部通过');
    }
    process.exit(fail === 0 ? 0 : 1);
  })().catch((e) => {
    console.error('未捕获异常：', e);
    process.exit(1);
  });
}
