/**
 * java.queryTTF / java.replaceFont 断言测试 —— 同步 JS 解释器里的字体反爬通路
 *
 * 运行：node test/js_font_replace_test.js
 * 可用环境变量 LEGADO_TEST_FONT 指定真字体；默认用系统 DejaVu。
 *
 * 为什么测这些：
 *   上游书源的字体反爬写法是
 *     var f1 = java.queryTTF(b64);                       // 页面内嵌的打乱字体
 *     var f2 = java.queryTTF("https://.../SourceHanSans.ttf");  // 基准字体
 *     result = java.replaceFont(result, f1, f2, true);
 *   本工程此前这两个函数都没暴露给 JS —— TtfDecoder 那 1,600 多行是死代码，
 *   用字体反爬的书源正文只能显示成一堆方块/PUA。
 *
 * 覆盖：
 *   [1] queryTTF：裸 base64 / data:URI 能拿到 handle；远端 URL 与乱串返回 null
 *   [2] replaceFont：同字体自映射恒等（真字形反查链路跑通）
 *   [3] filter 语义：true 删掉无轮廓字符，false 保留
 *   [4] 降级：handle 为空 / 不是 handle 时原样返回文本，绝不吞字
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

const FONT_CANDIDATES = [
  process.env.LEGADO_TEST_FONT || '',
  '/usr/share/fonts/truetype/dejavu/DejaVuSerif-Bold.ttf',
  'C:/Windows/Fonts/arial.ttf',
].filter((p) => p.length > 0);
const REAL_FONT = FONT_CANDIDATES.find((p) => {
  try {
    return fs.statSync(p).size > 1000;
  } catch (e) {
    return false;
  }
}) || '';

let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' + extra));
  }
}

function eq(actual, expected, label) {
  const same = actual === expected;
  if (same) {
    pass++;
  } else {
    fail++;
    console.log(`  FAIL: ${label} -> 期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
  }
}

/* ═══════════ 加载器（.ets → CommonJS） ═══════════ */

const cache = new Map();

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

function resolveEts(from, spec) {
  if (!spec.startsWith('.')) {
    return null;
  }
  const abs = path.resolve(path.dirname(from), spec);
  return abs.endsWith('.ets') ? abs : abs + '.ets';
}

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const m = { exports: {} };
  cache.set(file, m);
  const js = transpile(file);
  const fn = new Function('exports', 'require', 'module', '__filename', '__dirname', js);
  fn(m.exports, (spec) => {
    const r = resolveEts(file, spec);
    if (r === null || !fs.existsSync(r)) {
      return {};
    }
    return loadEts(r);
  }, m, file, path.dirname(file));
  return m.exports;
}

async function main() {
  const interp = loadEts(ETS + '/rule/js/interp/JsInterp.ets');
  ok(typeof interp.evalJsSync === 'function', '加载 JsInterp（evalJsSync 存在）');

  const run = (script) => {
    try {
      return interp.evalJsSync(script, new Map());
    } catch (e) {
      return 'ERR:' + (e && e.message ? e.message : e);
    }
  };

  /* ═══ 1. queryTTF 的取值形态 ═══ */
  console.log('\n── 1. queryTTF：能解析什么、拒绝什么 ──');
  eq(run("var f = java.queryTTF('https://example.com/a.ttf'); f == null ? 'null' : 'handle'"),
    'null', '远端 URL → null（同步取不到二进制，按失败处理）');
  eq(run("var f = java.queryTTF('not-a-font-at-all'); f == null ? 'null' : 'handle'"),
    'null', '乱串既不是 base64 也不是 URL → null');
  eq(run("var f = java.queryTTF(''); f == null ? 'null' : 'handle'"),
    'null', '空参数 → null');
  eq(run("var f = java.queryTTF('/data/local/a.ttf'); f == null ? 'null' : 'handle'"),
    'null', '本地路径 → null（解释器没有文件句柄）');

  if (REAL_FONT.length === 0) {
    console.log('  [SKIP] 未找到真字体，字体相关断言跳过（可用 LEGADO_TEST_FONT 指定）');
    finish();
    return;
  }
  const b64 = fs.readFileSync(REAL_FONT).toString('base64');
  console.log(`  （真字体 ${path.basename(REAL_FONT)}，base64 ${b64.length} 字符）`);

  eq(run(`var f = java.queryTTF('${b64}'); f == null ? 'null' : 'handle'`),
    'handle', '裸 base64 → 拿到 handle');
  eq(run(`var f = java.queryTTF('data:font/ttf;base64,${b64}'); f == null ? 'null' : 'handle'`),
    'handle', 'data:URI → 拿到 handle');
  eq(run("var f = java.queryBase64TTF('aGVsbG8='); f == null ? 'null' : 'handle'"),
    'null', 'queryBase64TTF 收到非字体字节 → null（不抛异常）');

  /* ═══ 2. 自映射恒等：字形反查链路真的跑通 ═══ */
  console.log('\n── 2. replaceFont：同字体自映射应恒等 ──');
  const same = run(`var f = java.queryTTF('${b64}'); java.replaceFont('Hello 世界', f, f, false)`);
  eq(same, 'Hello 世界', '同一字体作基准 → 文本不变（字形反查成功）');

  /* ═══ 3. filter 语义 ═══ */
  console.log('\n── 3. filter：无轮廓字符删还是留 ──');
  // DejaVu 里没有 PUA 的轮廓 → 反查不到，正好用来验证 filter 分支
  const keep = run(`var f = java.queryTTF('${b64}'); java.replaceFont('\\uE001abc', f, f, false)`);
  eq(keep, '\uE001abc', 'filter=false → 反查不到的字符保留');
  const drop = run(`var f = java.queryTTF('${b64}'); java.replaceFont('\\uE001abc', f, f, true)`);
  eq(drop, 'abc', 'filter=true → 反查不到的字符被删掉');

  /* ═══ 4. 降级：缺 handle 不能吞字 ═══ */
  console.log('\n── 4. 降级 ──');
  eq(run("java.replaceFont('原文不该变', null, null, true)"), '原文不该变',
    '两个 handle 都空 → 原样返回（上游同款）');
  eq(run(`var f = java.queryTTF('${b64}'); java.replaceFont('原文', f, null, true)`), '原文',
    '只有一个 handle → 原样返回');
  eq(run(`var f = java.queryTTF('${b64}'); java.replaceFont('原文', 'abc', 'def', true)`), '原文',
    '传进来的不是 handle → 原样返回');
  eq(run("java.replaceFont('', null, null, false)"), '', '空文本 → 空');

  /* ═══ 5. 远端字体：经注入的 HttpProvider.syncGetBytes 取字节 ═══ */
  console.log('\n── 5. 远端字体（native 同步取字节通路）──');

  // 假 HttpProvider：只实现解释器用到的四个方法，并记录调用
  const makeProvider = (bytes) => {
    const calls = [];
    return {
      calls,
      available() {
        return true;
      },
      syncGet(url) {
        calls.push(['syncGet', url]);
        return 'NOT-A-FONT';
      },
      syncPost(url) {
        calls.push(['syncPost', url]);
        return '';
      },
      syncGetBytes(url) {
        calls.push(['syncGetBytes', url]);
        return bytes;
      },
    };
  };

  if (REAL_FONT.length > 0) {
    const fontBytes = new Uint8Array(fs.readFileSync(REAL_FONT));
    const provider = makeProvider(fontBytes);
    const remote = interp.evalJsSync(
      "var f1 = java.queryTTF('https://example.com/f.ttf');"
      + "var f2 = java.queryTTF('https://example.com/f.ttf');"
      + "f1 == null ? 'null' : java.replaceFont('Hello 世界', f1, f2, false)",
      new Map(), null, provider);
    eq(remote, 'Hello 世界', '远端字体育 handle 且 replaceFont 恒等');
    ok(provider.calls.length >= 1 && provider.calls[0][0] === 'syncGetBytes',
      '远端字体走 syncGetBytes（不是文本 syncGet）', JSON.stringify(provider.calls));
    eq(provider.calls[0][1], 'https://example.com/f.ttf', '请求的正是字体地址');

    // 取不到字节 → null，不抛异常、不返回空字体
    const nullProvider = makeProvider(null);
    eq(interp.evalJsSync("var f = java.queryTTF('https://example.com/x.ttf'); f == null ? 'null' : 'handle'",
      new Map(), null, nullProvider), 'null', 'syncGetBytes 返回 null → queryTTF 返回 null');
  }

  finish();
}

function finish() {
  console.log('\n' + '═'.repeat(56));
  console.log(`断言：${pass} 通过 / ${fail} 失败`);
  if (fail === 0) {
    console.log('✓ 全部通过');
  }
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((e) => {
  console.error('测试脚本异常: ' + (e && e.stack ? e.stack : e));
  process.exit(2);
});
