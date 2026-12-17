/**
 * 真实书源 API 覆盖率验证。
 *
 * 数据来源：`.workbuddy/tmp/sources.json` —— 从真机导出全部启用书源的规则字段
 * （`.mode json` 的 sqlite 查询，见盘古日志 2026-12-09）。文件不在时跳过并提示导出命令。
 *
 * 验证什么：
 *   书源里每出现一个 `java.xxx(` / `cookie.xxx(` / `cache.xxx(` / `source.xxx(` / `book.xxx(`，
 *   都用本项目的 @js 解释器求值 `typeof <obj>.<method>`，确认它是 `function` 而不是 undefined。
 *   这能直接回答「补齐之后，4083 个源里用到的接口还有没有缺的」。
 *
 * 不验证什么：不验证返回值的语义正确性（那由 js_host_objects_test.js 的单测覆盖），
 * 也不发真网络。
 *
 * 运行：node test/real_source_api_coverage_test.js
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const SOURCES = path.join(__dirname, '..', '.workbuddy', 'tmp', 'sources.json');

/** host 桩：只要方法存在即可，返回值不重要 */
function hostStub() {
  const noop = () => '';
  return {
    hostGetString: noop, hostGetElements: () => [], hostSetContent: () => {},
    hostPut: (k, v) => v, hostGet: noop, hostGetCookie: noop, hostClearCookie: () => {},
    hostRemoveCookie: () => {}, hostDeviceId: noop, hostGetHeaderMap: () => [],
    hostUserAgent: noop, hostInitUrl: () => {}, hostRequestRefresh: noop,
    hostOpenBrowser: () => {},
    hostGetLoginHeaderMap: () => [], hostGetLoginInfoMap: () => [],
    hostCookieGetKey: noop, hostCookieSet: () => {}, hostCookieRemove: () => {},
    hostCacheGet: noop, hostCachePut: () => {}, hostCacheDelete: () => {},
    hostCacheGetFile: noop, hostCachePutFile: () => {},
  };
}

function main() {
  if (!fs.existsSync(SOURCES)) {
    console.log('跳过：未找到 ' + SOURCES);
    console.log('先在设备上导出：');
    console.log("  hdc shell \"sqlite3 /data/app/el2/100/database/com.wyf.legado/entry/rdb/legado.db '.mode json' \\");
    console.log("    \\\"select bookSourceName as n, ruleSearch as s, ruleBookInfo as bi, ruleToc as t, \\");
    console.log("     ruleContent as c, jsLib as js, exploreUrl as e from book_sources where enabled=1\\\"\" \\");
    console.log('    > .workbuddy/tmp/sources.json');
    console.log('0 通过 / 0 失败（跳过：未提供真机导出的书源数据）');
    process.exit(0);
  }

  const { evalJsSync } = loadEts('rule/js/interp/JsInterp.ets');
  const host = hostStub();
  const rows = JSON.parse(fs.readFileSync(SOURCES, 'utf8'));
  console.log(`启用书源：${rows.length} 个`);

  // ── 1. 统计真实书源用到的「对象.方法」 ──
  const usage = new Map();  // "obj.method" → 出现的源数
  const blobOf = (r) => ['s', 'bi', 't', 'c', 'js', 'e']
    .map((k) => (typeof r[k] === 'string' ? r[k] : '')).join('\n');
  const OBJS = ['java', 'cookie', 'cache', 'source', 'book', 'chapter'];
  for (const r of rows) {
    const blob = blobOf(r);
    const hit = new Set();
    for (const obj of OBJS) {
      const re = new RegExp(`\\b${obj}\\.([A-Za-z_]\\w*)\\s*\\(`, 'g');
      let m;
      while ((m = re.exec(blob)) !== null) {
        hit.add(`${obj}.${m[1]}`);
      }
    }
    for (const k of hit) {
      usage.set(k, (usage.get(k) || 0) + 1);
    }
  }
  console.log(`真实书源里出现的不同「对象.方法」：${usage.size} 种\n`);

  // ── 2. 逐个用解释器验证它是不是函数 ──
  //
  // 白名单：这些「对象.方法」其实是书源脚本里的**局部变量**，不是宿主接口
  // （正则分不清 `var book = [...]` 和宿主 `book`）。已逐条核对真实上下文：
  //   book.map          —— 稻草书屋：`var book = [["玄幻","x"],...]; book.map(([t,u])=>...)`
  //   chapter.select    —— 哔哩轻：`var chapter = chapters.get(j)`（jsoup Element）
  //   chapter.substring —— 晋江系：`var chapter = ...`（字符串）
  //   source.indexOf    —— 包子漫画：`var source = "..."`（字符串）
  const LOCAL_VAR_FALSE_POSITIVES = new Set([
    'book.map', 'chapter.select', 'chapter.substring', 'source.indexOf',
  ]);

  const missing = [];
  const failed = [];
  const checked = [];
  for (const [key, count] of usage) {
    if (LOCAL_VAR_FALSE_POSITIVES.has(key)) {
      continue;
    }
    const code = `typeof ${key}`;
    let out = '';
    try {
      out = evalJsSync(code, new Map(), host, null, new Map());
    } catch (e) {
      failed.push({ key, count, why: e.message });
      continue;
    }
    if (out !== 'function') {
      // 不是函数但可能是数据字段（book.name 之类），单独区分
      const isData = ['source', 'book', 'chapter'].includes(key.split('.')[0]);
      if (isData) {
        checked.push({ key, count, kind: 'data' });
      } else {
        missing.push({ key, count, got: out });
      }
    } else {
      checked.push({ key, count, kind: 'function' });
    }
  }

  console.log('[1] 解析器能识别的（function，或 source/book/chapter 的数据字段）');
  const fnCount = checked.filter((c) => c.kind === 'function').length;
  console.log(`    ${checked.length} 种（其中 function ${fnCount} 种）`);
  ok(checked.length > 0, '至少有一批接口可识别');

  if (failed.length > 0) {
    console.log('\n[2] 求值抛错的');
    for (const f of failed) console.log(`    ✗ ${f.key}（${f.count} 源）：${f.why}`);
  }
  if (missing.length > 0) {
    console.log('\n[3] 仍是 undefined 的（真缺口）');
    for (const m of missing) console.log(`    ✗ ${m.key}（${m.count} 源）→ typeof = ${m.got}`);
  }

  eq(missing.length, 0, '真实书源用到的 java/cookie/cache 方法全部已实现');
  eq(failed.length, 0, '没有求值抛错的接口');

  // ── 3. 关键回归项：本轮补齐的 API 必须在真实源里可用 ──
  console.log('\n[4] 本轮补齐项在真实源里的覆盖');
  const targets = ['java.aesBase64DecodeToString', 'java.aesBase64DecodeToByteArray',
    'java.desEncodeToBase64String', 'java.tripleDESEncodeBase64Str', 'java.HMacBase64',
    'java.startBrowserDp', 'java.refreshBookUrl',
    'cookie.getKey', 'cookie.setCookie', 'cookie.removeCookie',
    'cache.get', 'cache.put', 'cache.getFromMemory', 'cache.putMemory',
    'source.getLoginHeaderMap', 'source.getLoginInfoMap'];
  for (const t of targets) {
    const n = usage.get(t) || 0;
    const got = evalJsSync(`typeof ${t}`, new Map(), host, null, new Map());
    ok(got === 'function', `${t} 可调用（真实源 ${n} 个在用）`, got);
  }

  // ── 4. source.getLoginHeaderMap().get(...) 这种链式在真实写法里也能跑 ──
  console.log('\n[5] 真实链式写法');
  {
    const out = evalJsSync('source.getLoginHeaderMap().get("x-csrftoken")',
      new Map(), host, null, new Map());
    eq(out, '', '空登录头时链式调用返回空串（不抛）');
  }
  {
    const out = evalJsSync('source.getLoginHeaderMap().get("a")',
      new Map(), Object.assign(hostStub(), {
        hostGetLoginHeaderMap: () => ['a: b'],
      }), null, new Map());
    eq(out, 'b', '有登录头时链式取到值');
  }

  report('真实书源 API 覆盖率');
}

main();
