/**
 * @js 注入端到端测试：规则引擎 + 同步解释器**真的**能求值 @js 段。
 *
 * 这条链之前是断的：AnalyzeRule/AnalyzeUrl 早就定义了 JsBridgeLike / JsEvaluator 注入点，
 * 但全工程没有任何实现 → 每条含 `@js:` 的规则都被静默跳过（只记 warning），
 * 表现是"这个书源解析不出来"，而日志里只有一行 JsBridge 未注入。
 *
 * 本测试用**真 AnalyzeRule + 真解释器**跑，不用 stub 假装：
 *   ① 注入后 `@js:` 段生效（值被脚本改过）
 *   ② 未注入时确实跳过（对照组，证明测试真的在测注入而不是碰巧）
 *   ③ AnalyzeUrl 的 @js 段同样生效（搜索地址拼接场景）
 *   ④ 脚本报错时降级为空串而不是抛出去炸掉整章
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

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
      normalizeCharsetName(n) { return 'UTF-8'; },
      // AnalyzeUrl / HttpClient 里会用到字节编解码（本测试不走网络，但模块加载期会引用）
      encodeBytes(text) { return new Uint8Array(Buffer.from(text, 'utf8')); },
      decodeBytes(bytes) { return Buffer.from(bytes).toString('utf8'); },
      percentEncodeBytes(bytes) { return encodeURIComponent(Buffer.from(bytes).toString('latin1')); },
      toHex(bytes) { return Buffer.from(bytes).toString('hex'); },
    },
  },
};

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      // 设备侧模块：给最小 stub（本测试只关心规则求值，不碰 DB/网络）
      return {};
    }
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (target === path.join(ETS, 'utils/Codec.ets')) return CODEC_STUB.exports;
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const AnalyzeRuleMod = loadEts(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));
const AnalyzeUrlMod = loadEts(path.join(ETS, 'rule/engine/AnalyzeUrl.ets'));
const AdapterMod = loadEts(path.join(ETS, 'rule/js/JsEvaluatorAdapter.ets'));

const SHARED = AdapterMod.SHARED_JS_EVALUATOR;

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + JSON.stringify(x) : ''}`); }
};

const HTML = '<html><body><h1 class="title">旧标题</h1>'
  + '<div id="content">正文<span class="n">42</span></div></body></html>';

console.log('\n== 1. 适配器实现两个接口 ==');
{
  ok('有 evalJs 方法', typeof SHARED.evalJs === 'function');
  ok('同步返回字符串', typeof SHARED.evalJs('1+1', new Map()) === 'string');
  ok('求值结果正确', SHARED.evalJs('1+1', new Map()) === '2', SHARED.evalJs('1+1', new Map()));
  ok('result 缺省为空串（不会因 undefined 炸）',
    SHARED.evalJs('result.length', new Map()) === '0', SHARED.evalJs('result.length', new Map()));
}

console.log('\n== 2. AnalyzeRule 注入 @js 生效 ==');
{
  // 注入版
  const withJs = new AnalyzeRuleMod.AnalyzeRule(SHARED);
  withJs.setContent(HTML, 'https://a.com/book/1');
  const got = withJs.getString('@css:h1@text@js:result.replace("旧", "新")');
  ok('注入后 @js 改写了值', got === '新标题', got);

  // 未注入版（对照组）
  const noJs = new AnalyzeRuleMod.AnalyzeRule(null);
  noJs.setContent(HTML, 'https://a.com/book/1');
  const skipped = noJs.getString('@css:h1@text@js:result.replace("旧", "新")');
  ok('未注入时结果被跳过（与注入版不同）', skipped !== '新标题', skipped);

  // 纯 CSS 规则两种方式结果一致（证明差异只来自 @js）
  const cssOnly1 = new AnalyzeRuleMod.AnalyzeRule(SHARED);
  cssOnly1.setContent(HTML, 'https://a.com/book/1');
  const cssOnly2 = new AnalyzeRuleMod.AnalyzeRule(null);
  cssOnly2.setContent(HTML, 'https://a.com/book/1');
  ok('纯 CSS 规则两版一致',
    cssOnly1.getString('@css:h1@text') === cssOnly2.getString('@css:h1@text'),
    cssOnly1.getString('@css:h1@text'));
}

console.log('\n== 3. 注入后才能做的常见 @js 处理 ==');
{
  const rule = new AnalyzeRuleMod.AnalyzeRule(SHARED);
  rule.setContent(HTML, 'https://a.com/book/1');

  ok('去空白与换行',
    rule.getString('@css:.title@text@js:result.trim()') === '旧标题',
    rule.getString('@css:.title@text@js:result.trim()'));
  ok('字符串拼接',
    rule.getString('@css:.title@text@js:"《" + result + "》"') === '《旧标题》',
    rule.getString('@css:.title@text@js:"《" + result + "》"'));
  ok('数字运算（内嵌 span）',
    rule.getString('@css:.n@text@js:parseInt(result) * 2') === '84',
    rule.getString('@css:.n@text@js:parseInt(result) * 2'));
  ok('正则替换',
    rule.getString('@css:.title@text@js:result.replace(/旧/g, "")') === '标题',
    rule.getString('@css:.title@text@js:result.replace(/旧/g, "")'));
  ok('条件判断',
    rule.getString('@css:.title@text@js:result.indexOf("旧") > -1 ? "y" : "n"') === 'y',
    rule.getString('@css:.title@text@js:result.indexOf("旧") > -1 ? "y" : "n"'));
}

console.log('\n== 4. AnalyzeUrl 的 @js 段 ==');
{
  const params = {
    key: '小说',
    page: 1,
    baseUrl: 'https://a.com',
    jsEvaluator: SHARED,
  };
  const au = new AnalyzeUrlMod.AnalyzeUrl(
    "https://a.com/search?q={{key}}<js>result + '&p=' + page</js>", params);
  // parse() 返回 AnalyzeUrl 自身（不是字符串），拼好的地址在 .url / .ruleUrl
  au.parse();
  const url = String(au.url.length > 0 ? au.url : au.ruleUrl);
  ok('@js 段拼进了地址', url.indexOf('&p=1') > 0, url);
  ok('key 变量也被替换', url.indexOf('小说') > 0, url);

  // 未注入时 JS 段被跳过（对照）
  const auNoJs = new AnalyzeUrlMod.AnalyzeUrl(
    "https://a.com/search?q={{key}}<js>result + '&p=' + page</js>",
    { key: '小说', page: 1, baseUrl: 'https://a.com' });
  auNoJs.parse();
  const url2 = String(auNoJs.url.length > 0 ? auNoJs.url : auNoJs.ruleUrl);
  ok('未注入时不含 p 参数', url2.indexOf('&p=1') < 0, url2);
}

console.log('\n== 5. 出错降级策略 ==');
{
  const rule = new AnalyzeRuleMod.AnalyzeRule(SHARED);
  rule.setContent(HTML, 'https://a.com/b');
  // 语法错误 → 共享实例降级为空串（不抛）
  let threw = false;
  let value = '';
  try {
    value = rule.getString('@css:h1@text@js:var x = ;');
  } catch (e) {
    threw = true;
  }
  ok('共享实例不抛错', !threw);
  ok('出错时返回空串而不是原值', value === '', value);

  // 调试实例应抛（书源调试页要看真实错误）
  const DEBUG = AdapterMod.DEBUG_JS_EVALUATOR;
  let debugThrew = false;
  try {
    DEBUG.evalJs('var x = ;', new Map());
  } catch (e) {
    debugThrew = true;
  }
  ok('调试实例抛错（能看到真实原因）', debugThrew);
}

console.log('\n== 6. 变量注入（rule.put / 绑定）==');
{
  const rule = new AnalyzeRuleMod.AnalyzeRule(SHARED);
  rule.setContent(HTML, 'https://a.com/b');
  rule.put('myVar', 'V1');
  ok('put 的变量在 @js 里可见',
    rule.getString('@css:h1@text@js:result + "-" + myVar') === '旧标题-V1',
    rule.getString('@css:h1@text@js:result + "-" + myVar'));
  ok('baseUrl 在 @js 里可见',
    rule.getString('@css:h1@text@js:baseUrl').indexOf('a.com') > 0 ||
    rule.getString('@css:h1@text@js:baseUrl').indexOf('https://a.com') >= 0,
    rule.getString('@css:h1@text@js:baseUrl'));
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
