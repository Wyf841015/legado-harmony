/**
 * @webJs 尽力求值 + checkKeyWord 接线 测试
 *
 * 运行：node test/webjs_and_checkkeyword_test.js
 *
 * ## 为什么改这两处
 *
 * ① `@webJs` 原先三处一律 warn + 返回空。上游其实是在 BackstageWebView 里跑
 *    （真 WebView + 后台线程 runBlocking + result 以 JSON 传入），鸿蒙的 AnalyzeRule
 *    是同步调用链接不上。但很多 @webJs 脚本根本不碰 DOM（作者只是借这个槽位跑 JS
 *    或做纯字符串处理），这类能在同步解释器里跑出与上游一致的结果。
 *    本测试验证：DOM-free 的能跑、依赖 DOM 的仍安全降级成空、且不抛异常。
 *
 * ② `checkKeyWord` 早在 BookSource 上实现了 getCheckKeyword（含 http / :: / ++ / --
 *    的判定），但全工程**没有调用点** —— 书源体检 (SourceSelfCheck) 仍用用户给的
 *    通用关键词去搜。有些源只对特定词出结果，用通用词校验会误判成「搜索失效」。
 *    上游的调用点在 BookSourceCheckRepository.checkSearchBranch。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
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
      normalizeCharsetName() { return 'UTF-8'; },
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

const AnalyzeRuleMod = loadEts(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));
const AdapterMod = loadEts(path.join(ETS, 'rule/js/JsEvaluatorAdapter.ets'));
const BookSourceMod = loadEts(path.join(ETS, 'core/BookSource.ets'));
const BookSourceIOMod = loadEts(path.join(ETS, 'backup/BookSourceIO.ets'));

const SHARED = AdapterMod.SHARED_JS_EVALUATOR;

let pass = 0;
let fail = 0;

function ok(name, cond, extra) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + JSON.stringify(extra) : ''}`);
  }
}

function eq(name, actual, expected) {
  ok(name, actual === expected, actual);
}

const HTML = '<html><body><h1 class="title">旧标题</h1>'
  + '<div id="content">正文<span class="n">42</span></div></body></html>';

function newRule() {
  const rule = new AnalyzeRuleMod.AnalyzeRule(SHARED);
  rule.setContent(HTML, 'https://a.com/book/1');
  return rule;
}

/* ═══════════ 1. @webJs：DOM-free 脚本能跑 ═══════════ */
console.log('\n== 1. @webJs：不依赖 DOM 的脚本 ==');
{
  const rule = newRule();
  eq('字符串处理（replace）',
    rule.getString('@css:h1@text@webJs:result.replace("旧", "新")'), '新标题');
  eq('拼装（模板串）',
    rule.getString('@css:.title@text@webJs:`《${result}》`'), '《旧标题》');
  eq('纯计算（不碰 result 也照跑）',
    rule.getString('@webJs:1 + 2 > 0 ? "yes" : "no"'), 'yes');

  // 与 @js 同一条路径 → 同一脚本结果应完全一致（证明不是"假实现"）
  const viaJs = newRule().getString('@css:h1@text@js:result.replace("旧", "新")');
  const viaWebJs = newRule().getString('@css:h1@text@webJs:result.replace("旧", "新")');
  eq('@webJs 与 @js 对同一 DOM-free 脚本结果一致', viaWebJs, viaJs);
}

/* ═══════════ 2. @webJs：多值 ═══════════ */
console.log('\n== 2. @webJs：多值（上游按 JSON 数组解析）==');
{
  const rule = newRule();
  const fromJson = rule.getStringList('@webJs:JSON.stringify(["甲", "乙"])');
  eq('JSON 数组 → 两条', fromJson.length, 2);
  eq('第一条内容', fromJson[0], '甲');
  eq('第二条内容', fromJson[1], '乙');

  const fromLines = rule.getStringList('@webJs:"a\\nb"');
  eq('非 JSON 数组 → 按行拆', fromLines.length, 2);
  eq('按行拆第一行', fromLines[0], 'a');
}

/* ═══════════ 3. @webJs：依赖 DOM 时安全降级 ═══════════ */
console.log('\n== 3. @webJs：依赖 DOM 的脚本（必须降级、不能崩）==');
{
  let threw = false;
  let docOut = null;
  let winOut = null;
  try {
    docOut = newRule().getString('@webJs:document.title');
    winOut = newRule().getString('@webJs:window.__NUXT__.data');
  } catch (e) {
    threw = true;
  }
  ok('不抛异常（降级而不是炸掉整章）', !threw);
  eq('document 取不到 → 空串', docOut, '');
  eq('window 取不到 → 空串', winOut, '');

  // 节点模式：JSON 造不出真节点，仍保持为空，且不再谎称"已跳过"以外的说法
  const nodes = newRule().getElements('@webJs:JSON.stringify([{"text":"x"}])');
  eq('节点模式仍返回空（不伪造节点）', nodes.length, 0);
}

/* ═══════════ 4. checkKeyWord 语义（对齐上游 getCheckKeyword）═══════════ */
console.log('\n== 4. checkKeyWord：什么算「干净关键字」==');
{
  const mk = (kw) => {
    const src = new BookSourceMod.BookSource();
    src.ruleSearch.checkKeyWord = kw;
    return src;
  };
  eq('空 → 用默认词', mk('').getCheckKeyword('斗破'), '斗破');
  eq('纯空白 → 用默认词', mk('   ').getCheckKeyword('斗破'), '斗破');
  eq('普通词 → 用它', mk('剑来').getCheckKeyword('斗破'), '剑来');
  eq('带空格的中文词 → 用它', mk('凡人 修仙').getCheckKeyword('斗破'), '凡人 修仙');
  eq('含 http（地址不是词）→ 回退', mk('https://a.com/s?q=1').getCheckKeyword('斗破'), '斗破');
  eq('含 :: （规则）→ 回退', mk('a::b').getCheckKeyword('斗破'), '斗破');
  eq('含 ++ → 回退', mk('a++b').getCheckKeyword('斗破'), '斗破');
  eq('含 -- → 回退', mk('a--b').getCheckKeyword('斗破'), '斗破');

  // BookSourceIO 的转发实现必须与模型层一致（两处判一遍等于两份真理）
  const src = mk('剑来');
  eq('checkKeywordOf 与 getCheckKeyword 一致',
    BookSourceIOMod.checkKeywordOf(src, '斗破'), src.getCheckKeyword('斗破'));
  eq('checkKeywordOf 对复合规则同样回退',
    BookSourceIOMod.checkKeywordOf(mk('x::y'), '斗破'), '斗破');
}

/* ═══════════ 5. 体检流程真的用上了它（静态守卫）═══════════ */
console.log('\n== 5. SourceSelfCheck 接线（防回退）==');
{
  const src = fs.readFileSync(path.join(ETS, 'service/SourceSelfCheck.ets'), 'utf8');
  ok('体检里调用了 getCheckKeyword', src.includes('getCheckKeyword(keyword)'));
  ok('搜索参数用的是解析后的 word', /key:\s*word/.test(src));
  ok('没有残留 key: keyword 的写法', !/key:\s*keyword/.test(src));
}

/* ═══════════ 6. 详情书名口径：支持搜索结果兜底（防回退）═══════════ */
console.log('\n== 6. SourceSelfCheck 详情书名兜底 ==');
{
  const src = fs.readFileSync(path.join(ETS, 'service/SourceSelfCheck.ets'), 'utf8');
  // 部分书源 ruleBookInfo.name 为空、书名塞在 intro 的 {{...}} 模板里。
  // 真实阅读会用搜索结果书名兜底，自检判定必须对齐，否则误报详情失败。
  ok('搜索段求了 ruleSearch.name 作为兜底来源', /source\.ruleSearch\.name/.test(src));
  ok('搜索兜底书名有独立变量', /searchedBookName/.test(src));
  ok('详情书名判定同时看详情规则和搜索兜底',
    /detailName\.length\s*>\s*0\s*\|\|\s*searchedBookName\.length\s*>\s*0/.test(src));
  ok('记录了书名来源 nameFrom', /nameFrom/.test(src));
  ok('SelfCheckRow 声明了 nameFrom 字段', /nameFrom:\s*string\s*=\s*''/.test(src));
}

/* ═══════════ 汇总 ═══════════ */
console.log('\n' + '═'.repeat(56));
console.log(`断言：${pass} 通过 / ${fail} 失败`);
if (fail === 0) {
  console.log('✓ 全部通过');
}
process.exit(fail === 0 ? 0 : 1);
