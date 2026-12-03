/**
 * 订阅页网页里「一键导入」→ 在线导入页的类型识别
 *
 * 运行：node test/online_import_type_test.js
 *
 * ## 背景（用户实测）
 *
 * 书源分享地址 `https://shuyuan-api.yiove.com/import/book-source/<uuid>`，
 * 在**订阅页的网页里点「一键导入」**时，本项目提示「无法识别导入这个类型」。
 *
 * 逐段查下来有三处口径缺口：
 *   1. `parseImportUri` 只认 `legado://` / `yuedu://` 深链，**裸 http(s) 地址**
 *      直接返回空 intent（srcUrl 为空）→ 导入页只能报「缺少 src 参数」；
 *   2. 深链 path 不认识（分享站自己起的 `/booksource`、`/book-source` 之类）时
 *      `kind` 是 unknown，导入页**直接判不支持**，压根不去下载看内容；
 *   3. 有的入口把地址塞在 `text` 参数里（不是 `url`），旧的 rawText 分支只按
 *      JSON 嗅探 → unknown → 「无法识别这个导入类型」。
 *
 * 这里把「地址 → 类型」这一段钉住（纯逻辑，不联网）。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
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
// Codec.percentDecode 用 util.TextDecoder 解 %XX；Node 里 @kit.ArkTS 加载不到，
// 不垫 shim 的话 safeDecode 会吞异常、把 src 原样返回（测试会假红）。
const STUBS = {
  '@kit.ArkTS': {
    util: {
      TextDecoder: {
        create(opts) {
          const enc = opts && opts.encoding ? opts.encoding : 'utf-8';
          const decode = (u8) => {
            try { return Buffer.from(u8).toString(enc); } catch (e) { return Buffer.from(u8).toString('utf8'); }
          };
          return { decodeWithStream: decode, decodeToString: decode };
        },
      },
    },
  },
  '@kit.CryptoArchitectureKit': { cryptoFramework: {} },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.NetworkKit': { http: { createHttp: () => ({ request: async () => ({ responseCode: 200, result: new ArrayBuffer(0), header: {} }), destroy() {} }) } },
};

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      if (STUBS[spec] !== undefined) return STUBS[spec];
      try { return require(spec); } catch (e) { return {}; }
    }
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const q = loadEts(path.join(ETS, 'core/QrImport.ets'));

let pass = 0;
let fail = 0;
const eq = (name, actual, expected) => {
  if (actual === expected) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name} → 期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`); }
};

const SRC = 'https://shuyuan-api.yiove.com/import/book-source/c7120e4a-5231-47d6-a50b-43db2d426a47';
const ENC = encodeURIComponent(SRC);

console.log('== 1. 裸地址也要被认成导入源（本次修复点 1）==');
{
  const it = q.parseImportUri(SRC);
  eq('srcUrl 就是这条地址', it.srcUrl, SRC);
  eq('类型为 determine（下载后嗅探）', it.kind, q.KIND_DETERMINE);
  eq('不是深链', it.fromScheme, false);
  eq('determine 属于「支持」的类型', q.isKindSupported(it.kind), true);
}

console.log('\n== 2. 深链 path 不认识但带 src → 不能判死（修复点 2 的前提）==');
{
  // 分享站可能把 path 起成自己的名字；parseImportUri 给 unknown，导入页据此改判 determine
  const weird = 'legado://import/booksource-share?src=' + ENC;
  const it = q.parseImportUri(weird);
  eq('拿到 srcUrl（且已 URL 解码）', it.srcUrl, SRC);
  eq('path 不认识 → determine（下载后嗅探，不是判死）', it.kind, q.KIND_DETERMINE);

  // 真正会落到 unknown 的形态：连 import 段都没有
  eq('unknown 本身不受支持', q.isKindSupported(q.KIND_UNKNOWN), false);
  eq('但地址在 → 导入页应改判 determine', q.isKindSupported(q.KIND_DETERMINE), true);

  const other = 'legado://booksource?src=' + ENC; // 没有 import 段
  const it2 = q.parseImportUri(other);
  eq('缺 import 段也能拿到 srcUrl', it2.srcUrl, SRC);
  eq('缺 import 段 → unknown，交给导入页兜底成 determine', it2.kind, q.KIND_UNKNOWN);
}

console.log('\n== 3. 已知深链不能被改坏 ==');
{
  const it = q.parseImportUri('legado://import/bookSource?src=' + ENC);
  eq('bookSource 深链仍是 bookSource', it.kind, q.KIND_BOOK_SOURCE);
  eq('srcUrl 正确', it.srcUrl, SRC);
  const it2 = q.parseImportUri('yuedu://import/rssSource?src=' + ENC);
  eq('yuedu 订阅深链是 rssSource', it2.kind, q.KIND_RSS_SOURCE);
}

console.log('\n== 4. 嗅探：书源 JSON 要认成 bookSource ==');
{
  const bookSourceJson = JSON.stringify([{
    bookSourceUrl: 'https://www.mg1050.cc/book',
    bookSourceName: '芒果书城',
    searchUrl: 'https://www.mg1050.cc/search?q={{key}}',
  }]);
  eq('按 JSON 字段嗅探 = bookSource',
    q.kindOfJsonContent(bookSourceJson), q.KIND_BOOK_SOURCE);
  eq('Content-Type 为 application/json 时也靠 JSON 字段定类型',
    q.determineImportKind('application/json', bookSourceJson), q.KIND_BOOK_SOURCE);

  const rssJson = JSON.stringify([{ sourceUrl: 'https://a.com/rss', sourceName: '站A' }]);
  eq('订阅源 JSON = rssSource', q.kindOfJsonContent(rssJson), q.KIND_RSS_SOURCE);
}

console.log('\n== 5. 非导入内容仍然要说「不认识」==');
{
  eq('纯文字 → unknown', q.kindOfJsonContent('这不是 JSON'), q.KIND_UNKNOWN);
  eq('空串 → unknown', q.kindOfJsonContent(''), q.KIND_UNKNOWN);
  eq('looksLikeHttpUrl 认这条地址', q.looksLikeHttpUrl(SRC), true);
  eq('looksLikeHttpUrl 不认中文文本', q.looksLikeHttpUrl('这不是地址'), false);
}

console.log('\n' + '═'.repeat(56));
console.log(`断言：${pass} 通过 / ${fail} 失败`);
if (fail === 0) console.log('✓ 全部通过');
process.exit(fail === 0 ? 0 : 1);
