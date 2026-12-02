/**
 * `eventListener` + `callBackJs` 事件回调测试
 *
 * 运行：node test/source_callback_test.js
 *
 * 对齐上游 SourceCallBack：
 *   · 只有 `eventListener == true` **且** `callBackJs` 非空才派发；
 *   · 脚本能读到 event / result / book / chapter；
 *   · 返回 true → 脚本接管，默认动作不执行（takeOver 返回 true）；
 *   · 脚本坏掉/抛错 → 不接管（返回 false），绝不影响 App 自身动作。
 *
 * 已知未实现：`java` 绑定（登录类能力）。脚本调 `java.login()` 会抛错 → 按"未接管"处理。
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
const { Book } = loadEts(path.join(ETS, 'core/Book.ets'));
const { BookChapter } = loadEts(path.join(ETS, 'core/BookChapter.ets'));
const { SourceCallback } = loadEts(path.join(ETS, 'rule/engine/SourceCallback.ets'));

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

function sourceWith(callBackJs, eventListener = true) {
  const s = new BookSource();
  s.bookSourceUrl = 'https://a.com';
  s.bookSourceName = '测试源';
  s.eventListener = eventListener;
  s.getContentRule().callBackJs = callBackJs === undefined ? '' : callBackJs;
  return s;
}

function makeBook() {
  const b = new Book();
  b.name = '测试书名';
  b.author = '测试作者';
  b.bookUrl = 'https://a.com/book/1';
  b.origin = 'https://a.com';
  return b;
}

function makeChapter() {
  const c = new BookChapter();
  c.url = 'https://a.com/book/1/c/1';
  c.title = '第一章';
  c.index = 0;
  return c;
}

/* ═══ 1. 启用判定 ═══ */
console.log('\n== 1. 启用判定 ==');
{
  eq('开关关 + 有脚本 → 不启用', SourceCallback.isEnabled(sourceWith('"true"', false)), false);
  eq('开关开 + 没脚本 → 不启用', SourceCallback.isEnabled(sourceWith('')), false);
  eq('开关开 + 有脚本 → 启用', SourceCallback.isEnabled(sourceWith('"true"')), true);
  eq('source 为 null → 不启用', SourceCallback.isEnabled(null), false);
  eq('开关关时不派发（返回空串）',
    SourceCallback.dispatch(SourceCallback.ADD_BOOK_SHELF, sourceWith('"true"', false), makeBook(), null), '');
}

/* ═══ 2. 绑定可见性 ═══ */
console.log('\n== 2. 脚本能读到 event / result / book / chapter ==');
{
  eq('event 可见',
    SourceCallback.dispatch(SourceCallback.START_READ, sourceWith('event'), makeBook(), makeChapter()),
    'startRead');
  eq('result 可见',
    SourceCallback.dispatch(SourceCallback.CLICK_CUSTOM_BUTTON, sourceWith('result'),
      makeBook(), makeChapter(), '自定义值'), '自定义值');
  eq('book.name 可见',
    SourceCallback.dispatch(SourceCallback.ADD_BOOK_SHELF, sourceWith('book.name'), makeBook(), null),
    '测试书名');
  eq('chapter.title 可见',
    SourceCallback.dispatch(SourceCallback.START_READ, sourceWith('chapter.title'),
      makeBook(), makeChapter()), '第一章');
  eq('按 event 分支',
    SourceCallback.dispatch(SourceCallback.DEL_BOOK_SHELF,
      sourceWith('event == "delBookShelf" ? "yes" : "no"'), makeBook(), null), 'yes');
}

/* ═══ 3. 接管语义 ═══ */
console.log('\n== 3. 返回 true 才接管 ==');
{
  const book = makeBook();
  eq('返回 "true" → 接管', SourceCallback.takeOver(SourceCallback.ADD_BOOK_SHELF,
    sourceWith('"true"'), book, null), true);
  eq('返回 TRUE → 接管', SourceCallback.takeOver(SourceCallback.ADD_BOOK_SHELF,
    sourceWith('"TRUE"'), book, null), true);
  eq('返回其它值 → 不接管', SourceCallback.takeOver(SourceCallback.ADD_BOOK_SHELF,
    sourceWith('"false"'), book, null), false);
  eq('条件表达式返回 true → 接管', SourceCallback.takeOver(SourceCallback.ADD_BOOK_SHELF,
    sourceWith('book.name == "测试书名" ? "true" : "false"'), book, null), true);
  eq('脚本抛错 → 不接管（不冒出异常）', SourceCallback.takeOver(SourceCallback.ADD_BOOK_SHELF,
    sourceWith('throw new Error("boom")'), book, null), false);
  eq('调用不存在的 java.login（本工程无 java 登录 API）→ 不接管',
    SourceCallback.takeOver(SourceCallback.ADD_BOOK_SHELF,
      sourceWith('java.login()'), book, null), false);
  eq('纯 java.put/get 的回调脚本可用',
    SourceCallback.dispatch(SourceCallback.START_READ,
      sourceWith('java.put("lastEvent", event); java.get("lastEvent")'),
      book, makeChapter()), 'startRead');
}

console.log('\n' + '═'.repeat(56));
console.log(`断言：${pass} 通过 / ${fail} 失败`);
if (fail === 0) {
  console.log('✓ 全部通过');
}
process.exit(fail === 0 ? 0 : 1);
