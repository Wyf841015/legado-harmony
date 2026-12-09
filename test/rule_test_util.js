/**
 * 规则引擎测试公共工具：把 .ets 转译后在 Node 里加载（含 ohos 侧模块的桩）。
 *
 * 为什么需要它：rule/ 下的引擎依赖 `@ohos.*`（relationalStore / pasteboard / @kit.ArkTS 等）
 * 和 ArkTS 装饰器（@Observed），Node 里直接 require 跑不起来。这里统一：
 *   · 用项目自带的 ohos-typescript 转译成 CommonJS
 *   · 给装饰器与 AppStorage / Preferences 打空桩
 *   · 按需给某个模块塞自定义桩（stub()）
 *
 * 用法：
 *   const { loadEts, stub, resetStubs, Html, node } = require('./rule_test_util');
 *   const { CssSelector } = loadEts('rule/html/CssSelector.ets');
 */
'use strict';
const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const ts = require(ROOT + '/.compiler/node_modules/ohos-typescript');

const modules = new Map();
const stubs = new Map();

// ArkTS 装饰器 / 全局对象桩（模块加载前就要就位）
globalThis.Observed = () => {};
globalThis.Trace = () => {};
globalThis.AppStorage = {
  get: () => undefined,
  set: () => {},
  delete: () => {},
};
globalThis.Preferences = {
  getPreferencesSync: () => ({ getSync: () => undefined, putSync: () => {}, flush: () => {} }),
};

/** 重定向某个 .ets 模块为自定义桩（key 用相对 ets 根的路径，如 'core/DataChangeBus.ets'） */
function stub(relPath, exportsObj) {
  stubs.set(relPath, exportsObj);
  // require 解析走 path.relative，Windows 上是反斜杠。两种写法都注册，
  // 否则同一份测试在 Linux 通过、Windows 上桩静默不生效（踩过）。
  const alt = relPath.split('/').join(path.sep);
  if (alt !== relPath) {
    stubs.set(alt, exportsObj);
  }
}

function resetStubs() {
  stubs.clear();
}

/** 加载一个 .ets 模块（相对 entry/src/main/ets），返回其 exports */
function loadEts(relPath) {
  const file = path.join(ETS, relPath);
  if (stubs.has(relPath)) {
    return stubs.get(relPath);
  }
  if (modules.has(file)) {
    return modules.get(file).exports;
  }
  if (!fs.existsSync(file)) {
    throw new Error('模块不存在: ' + relPath);
  }
  const mod = { exports: {} };
  modules.set(file, mod);
  /* ── @ohos.util 桩：让编码路径在 Node 里真跑起来 ── */
let utilStub = null;
function getUtilStub() {
  if (utilStub !== null) {
    return utilStub;
  }
  class TextEncoderShim {
    constructor(label) {
      this.encoding = label || 'utf-8';
    }
    encode(text) {
      return new Uint8Array(Buffer.from(text === undefined ? '' : String(text), 'utf8'));
    }
    /**
     * Harmony 的 TextEncoder.encodeInto(input) **只传一个参数**，返回 Uint8Array；
     * 和浏览器 Web API 的 encodeInto(input, dest) → {read, written} 不是一回事。
     * 引擎（Codec.utf8Bytes）走的是前者，这里两种都支持。
     */
    encodeInto(text, dest) {
      const b = Buffer.from(text === undefined ? '' : String(text), 'utf8');
      if (dest === undefined || dest === null) {
        return new Uint8Array(b);
      }
      const n = Math.min(b.length, dest.length);
      for (let i = 0; i < n; i++) {
        dest[i] = b[i];
      }
      return { read: n, written: n };
    }
  }
  // 引擎里会调 TextEncoder.create('gbk') 取指定编码（真机才有多编码支持）
  TextEncoderShim.create = () => new TextEncoderShim();
  class TextDecoderShim {
    constructor(label) {
      this.encoding = label || 'utf-8';
    }
    decode(buf) {
      if (buf === undefined || buf === null) {
        return '';
      }
      return Buffer.from(buf).toString('utf8');
    }
    /** Harmony 侧的名字（Codec.utf8String 用的是它） */
    decodeToString(buf) {
      return this.decode(buf);
    }
    decodeWithStream(buf) {
      return this.decode(buf);
    }
  }
  TextDecoderShim.create = () => new TextDecoderShim();
  class Base64HelperShim {
    encodeToStringSync(bytes, type) {
      const b = Buffer.from(bytes || []).toString('base64');
      // util.Type.BASIC_URL_SAFE：Codec 的 base64 编码会传这个档位
      return type === 2 ? b.split('+').join('-').split('/').join('_').split('=').join('') : b;
    }
    decodeSync(text) {
      return new Uint8Array(Buffer.from(text === undefined ? '' : String(text), 'base64'));
    }
  }
  utilStub = {
    TextEncoder: TextEncoderShim,
    TextDecoder: TextDecoderShim,
    Base64Helper: Base64HelperShim,
    // Codec 用 util.Type.BASIC / BASIC_URL_SAFE 选字符集；缺了这段，
    // 任何走到 base64Encode 的路径都会报 "reading 'BASIC'"
    Type: { BASIC: 0, MIME: 1, BASIC_URL_SAFE: 2, MIME_URL_SAFE: 3 },
  };
  return utilStub;
}

/* ── @ohos.url 桩：AnalyzeUrl 补全相对路径要用 URL/URLSearchParams ── */
let urlStub = null;
function getUrlStub() {
  if (urlStub !== null) {
    return urlStub;
  }
  urlStub = {
    URL: URL,
    URLSearchParams: URLSearchParams,
    Url: URL,
  };
  return urlStub;
}

const req = (spec) => {
    if (typeof spec === 'string' && spec.startsWith('.')) {
      const abs = path.resolve(path.dirname(file), spec);
      const withExt = abs.endsWith('.ets') ? abs : abs + '.ets';
      const rel = path.relative(ETS, withExt);
      if (stubs.has(rel)) {
        return stubs.get(rel);
      }
      if (!fs.existsSync(withExt)) {
        return {};
      }
      return loadEts(rel);
    }
    // @ohos.util / @kit.ArkTS：TextEncoder/TextDecoder/Base64Helper 用 Node 原生实现顶上。
    // 少了这块，AnalyzeUrl 的 {{key}} 编码、java.encodeURI 等路径在测试里根本跑不起来
    // （表现为 "Cannot read properties of undefined (reading 'TextEncoder')"）。
    // 注意 @kit.ArkTS 是 { util, url, ... } 的命名导出，所以要挂在 util 键上。
    if (spec === '@ohos.util') {
      return getUtilStub();
    }
    if (spec === '@kit.ArkTS') {
      return { util: getUtilStub(), url: getUrlStub() };
    }
    // @ohos.* / @kit.* 一律空桩（引擎里这些分支只在真机走到）
    return {};
  };
  const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
    },
  }).outputText;
  new Function('exports', 'module', 'require', js)(mod.exports, mod, req);
  return mod.exports;
}

/* ── 断言与计数 ── */
let pass = 0;
let fail = 0;
const failures = [];

function ok(cond, label, extra) {
  if (cond) {
    pass++;
    return true;
  }
  fail++;
  const detail = extra === undefined ? ''
    : ' -> ' + (typeof extra === 'string' ? extra : JSON.stringify(extra));
  failures.push(label + detail);
  console.log('  FAIL: ' + label + detail);
  return false;
}

function eq(actual, expected, label) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  return ok(a === e, label, `期望 ${e} 实际 ${a}`);
}

function report(title) {
  console.log(`\n═════ ${title}：${pass} 通过 / ${fail} 失败 ═════`);
  if (failures.length > 0) {
    console.log('失败清单：');
    failures.forEach((f, i) => console.log(`  ${String(i + 1).padStart(2)}. ${f}`));
  }
  process.exit(fail === 0 ? 0 : 1);
}

/* ── 常用夹具 ── */
const FIXTURE_HTML = '<html><head><title>T</title></head><body>'
  + '<div id="main" class="wrap box">'
  + '<ul class="list">'
  + '<li class="item first" data-k="a">一</li>'
  + '<li class="item" data-k="b">二<b>副</b></li>'
  + '<li class="item" data-k="c">三</li>'
  + '<li class="item last" data-k="d"></li>'
  + '</ul>'
  + '<div class="desc">简介 <b>正文</b> 结束</div>'
  + '<table><tr><td>甲</td><td>乙</td></tr><tr><td>丙</td><td>丁</td></tr></table>'
  + '<a href="https://x.com/book/12">链一</a><a href="https://x.com/book/345">链二</a>'
  + '<p>  多余   空白  </p>'
  + '<script>var payload="脚本数据";</script>'
  + '</div></body></html>';

const FIXTURE_JSON = {
  code: 0,
  data: {
    list: [
      { name: '书A', price: 12, author: '张三', tags: ['x'] },
      { name: '书B', price: 30, author: '李四' },
      { name: '书C', price: 8, author: '王五', tags: [] },
    ],
    total: 3,
  },
};

/** 解析夹具 HTML，返回根节点 */
function htmlRoot() {
  const { HtmlParser } = loadEts('rule/html/HtmlParser.ets');
  return HtmlParser.parse(FIXTURE_HTML);
}

module.exports = {
  ROOT, ETS, loadEts, stub, resetStubs,
  ok, eq, report,
  FIXTURE_HTML, FIXTURE_JSON, htmlRoot,
};
