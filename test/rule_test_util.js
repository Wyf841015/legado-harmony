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
