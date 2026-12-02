/**
 * `@js` 的对象绑定（source/book/chapter）+ `payAction` 测试
 *
 * 运行：node test/js_objects_and_payaction_test.js
 *
 * ## 背景
 *
 * `AnalyzeRule` 很早就有 `setJsObjects(sourceJson, bookJson, chapterJson)`，
 * 但**全工程零调用点** → 书源 `@js` 里写 `book.name` / `chapter.title` /
 * `source.bookSourceUrl` 一律取到 undefined。这批把三个绑定接上，并把
 * `ruleContent.payAction` 落地。
 *
 * 能力边界（断言里也体现了）：给的是只读属性快照，方法调用不可用。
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
    if (!spec.startsWith('.')) return {};   // 平台模块（@kit.*）在 Node 里给空壳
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
const { BookSource, createContentRule } = loadEts(path.join(ETS, 'core/BookSource.ets'));
const { Book } = loadEts(path.join(ETS, 'core/Book.ets'));
const { BookChapter } = loadEts(path.join(ETS, 'core/BookChapter.ets'));
const { JsObjects } = loadEts(path.join(ETS, 'rule/js/JsObjects.ets'));
const { PayAction, PayKind } = loadEts(path.join(ETS, 'rule/engine/PayAction.ets'));
// 一定要用带求值器的 analyzer：new AnalyzeRule(null) 的 evalJS 一律返回空串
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

function makeBook() {
  const b = new Book();
  b.name = '测试书名';
  b.author = '测试作者';
  b.bookUrl = 'https://a.com/book/1';
  b.origin = 'https://a.com';
  b.originName = '测试源';
  b.kind = '玄幻';
  b.tocUrl = 'https://a.com/book/1/toc';
  b.totalChapterNum = 42;
  return b;
}

function makeChapter() {
  const c = new BookChapter();
  c.url = 'https://a.com/book/1/c/3';
  c.title = '第三章 出发';
  c.bookUrl = 'https://a.com/book/1';
  c.index = 2;
  c.baseUrl = 'https://a.com';
  c.isVip = true;
  c.isPay = false;
  return c;
}

function makeSource(payAction) {
  const s = new BookSource();
  s.bookSourceUrl = 'https://a.com';
  s.bookSourceName = '测试源';
  s.bookSourceGroup = '分组甲';
  s.getContentRule().payAction = payAction === undefined ? '' : payAction;
  return s;
}

/* ═══ 1. JsObjects 快照 ═══ */
console.log('\n== 1. JsObjects 快照 ==');
{
  const srcJson = JSON.parse(JsObjects.sourceJson(makeSource()));
  eq('source.bookSourceUrl', srcJson.bookSourceUrl, 'https://a.com');
  eq('source.bookSourceName', srcJson.bookSourceName, '测试源');
  eq('source.bookSourceGroup', srcJson.bookSourceGroup, '分组甲');
  eq('source 空值 → {}', JsObjects.sourceJson(null), '{}');

  const bookJson = JSON.parse(JsObjects.bookJson(makeBook()));
  eq('book.name', bookJson.name, '测试书名');
  eq('book.kind', bookJson.kind, '玄幻');
  eq('book.totalChapterNum', bookJson.totalChapterNum, 42);
  eq('book 空值 → {}', JsObjects.bookJson(null), '{}');

  const chJson = JSON.parse(JsObjects.chapterJson(makeChapter()));
  eq('chapter.title', chJson.title, '第三章 出发');
  eq('chapter.index', chJson.index, 2);
  eq('chapter.isVip', chJson.isVip, true);
  eq('chapter.isPay', chJson.isPay, false);
  eq('chapter 空值 → {}', JsObjects.chapterJson(null), '{}');

  // 回归：调用方给的可能是测试桩/适配对象，没有 getKey() 也不能抛
  // （真实踩过：sourceJson 直接调 getKey()，把详情页整条流程带崩）
  let stubOk = true;
  let stubJson = null;
  try {
    stubJson = JSON.parse(JsObjects.sourceJson({
      bookSourceUrl: 'https://stub.com',
      bookSourceName: '桩源',
      bookSourceGroup: '桩组',
    }));
  } catch (e) {
    stubOk = false;
  }
  eq('桩对象（无 getKey）不抛异常', stubOk, true);
  eq('桩对象退回读字段：bookSourceUrl', stubJson === null ? '' : stubJson.bookSourceUrl, 'https://stub.com');
  eq('桩对象退回读字段：bookSourceName', stubJson === null ? '' : stubJson.bookSourceName, '桩源');

  let injectOk = true;
  try {
    JsObjects.inject({}, null, null, null);   // 没有 setJsObjects 的对象
  } catch (e) {
    injectOk = false;
  }
  eq('inject 对不完整对象也不抛（注入失败不能拖垮主链路）', injectOk, true);
}

/* ═══ 2. 注入后 @js 能读到（核心断言）═══ */
console.log('\n== 2. 注入后 @js 能读到对象字段 ==');
{
  // 不注入：book.name 取不到
  const bare = new AnalyzeRule(SHARED_JS_EVALUATOR);
  bare.setContent('<html></html>', 'https://a.com/book/1');
  const before = bare.evalJS('String(book.name)');
  eq('注入前 book.name 是 undefined', before, 'undefined');

  const rule = new AnalyzeRule(SHARED_JS_EVALUATOR);
  rule.setContent('<html></html>', 'https://a.com/book/1');
  JsObjects.inject(rule, makeSource(), makeBook(), makeChapter());
  eq('注入后 book.name', rule.evalJS('book.name'), '测试书名');
  eq('注入后 book.kind', rule.evalJS('book.kind'), '玄幻');
  eq('注入后 chapter.title', rule.evalJS('chapter.title'), '第三章 出发');
  eq('注入后 chapter.index 可参与运算', rule.evalJS('(chapter.index + 1) + ""'), '3');
  eq('注入后 chapter.isVip 是布尔', rule.evalJS('chapter.isVip ? "vip" : "free"'), 'vip');
  eq('注入后 source.bookSourceName', rule.evalJS('source.bookSourceName'), '测试源');
  eq('注入后 source.bookSourceUrl', rule.evalJS('source.bookSourceUrl'), 'https://a.com');
  eq('注入后 baseUrl 仍可用', rule.evalJS('baseUrl'), 'https://a.com/book/1');

  // 能力边界：方法调用不可用（JSON 里没有函数）
  const methodCall = rule.evalJS('source.getKey()');
  eq('方法调用不可用（JSON 快照的已知限制）', methodCall.length === 0 || methodCall === 'undefined', true);
}

/* ═══ 3. payAction 判定 ═══ */
console.log('\n== 3. payAction 判定（isPayable）==');
{
  const book = makeBook();
  const chapter = makeChapter();
  eq('配了 payAction + VIP 未购 → 可付', PayAction.isPayable(book, makeSource('"true"'), chapter), true);
  eq('没配 payAction → 不可付', PayAction.isPayable(book, makeSource(''), chapter), false);
  eq('书为 null → 不可付', PayAction.isPayable(null, makeSource('"true"'), chapter), false);

  const paid = makeChapter();
  paid.isPay = true;
  eq('已购买 → 不可付', PayAction.isPayable(book, makeSource('"true"'), paid), false);

  const free = makeChapter();
  free.isVip = false;
  eq('非 VIP → 不可付', PayAction.isPayable(book, makeSource('"true"'), free), false);

  const local = makeBook();
  local.origin = 'loc_book';
  eq('本地书 → 不可付', PayAction.isPayable(local, makeSource('"true"'), chapter), false);
}

/* ═══ 4. payAction 执行结果分类 ═══ */
console.log('\n== 4. payAction 执行结果 ==');
{
  const book = makeBook();
  const chapter = makeChapter();

  const open = PayAction.run(makeSource('"https://pay.a.com/ch/3"'), book, chapter);
  eq('返回绝对地址 → OPEN_URL', open.kind, PayKind.OPEN_URL);
  eq('OPEN_URL 带地址', open.url, 'https://pay.a.com/ch/3');

  const refreshed = PayAction.run(makeSource('"true"'), book, chapter);
  eq('返回 true → REFRESHED', refreshed.kind, PayKind.REFRESHED);

  const upper = PayAction.run(makeSource('"TRUE"'), book, chapter);
  eq('返回 TRUE（大写）也认', upper.kind, PayKind.REFRESHED);

  const none = PayAction.run(makeSource(''), book, chapter);
  eq('没配 → NONE', none.kind, PayKind.NONE);

  const bad = PayAction.run(makeSource('"whatever"'), book, chapter);
  eq('返回其它字符串 → FAILED', bad.kind, PayKind.FAILED);
  eq('FAILED 带可展示说明（含返回值）', bad.message.indexOf('whatever') >= 0, true);

  const empty = PayAction.run(makeSource('""'), book, chapter);
  eq('返回空 → FAILED', empty.kind, PayKind.FAILED);

  const boom = PayAction.run(makeSource('throw new Error("boom")'), book, chapter);
  eq('脚本抛错 → FAILED（不冒出异常）', boom.kind, PayKind.FAILED);

  const withPrefix = PayAction.run(makeSource('@js:"https://pay.a.com/x"'), book, chapter);
  eq('@js: 前缀被剥掉后正常执行', withPrefix.kind, PayKind.OPEN_URL);

  // payAction 里能读 chapter/book 绑定
  const useBindings = PayAction.run(
    makeSource('chapter.url + "?pay=1"'), book, chapter);
  eq('payAction 能读 chapter.url', useBindings.url, 'https://a.com/book/1/c/3?pay=1');
  const useBook = PayAction.run(makeSource('book.name === "测试书名" ? "true" : "no"'), book, chapter);
  eq('payAction 能读 book.name', useBook.kind, PayKind.REFRESHED);
}

console.log('\n' + '═'.repeat(56));
console.log(`断言：${pass} 通过 / ${fail} 失败`);
if (fail === 0) {
  console.log('✓ 全部通过');
}
process.exit(fail === 0 ? 0 : 1);
