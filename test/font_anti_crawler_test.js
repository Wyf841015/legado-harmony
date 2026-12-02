/**
 * rule/engine/FontAntiCrawler 断言测试 —— ohos-typescript 转译后真跑
 *
 * 运行：node test/font_anti_crawler_test.js
 *
 * 覆盖：
 *   [1] needsDecode：PUA 占比阈值（2%/自定义/空/正常文本/边界）
 *   [2] fetchFontBytes：data URI、纯 base64、http 一期不支持、空参数、本地真字体、坏路径
 *   [3] 真字体冒烟：系统 DejaVu TTF → TtfDecoder.parse → buildDecodeMap(自身) → decodeText 恒等
 *   [4] ensureMap 缓存：同 spec 复用同一 Map 对象、clearCache 后重建
 *   [5] 失败降级：坏字节/空 spec/不存在文件 → null；decodeText 原样返回；makeDecoder → null
 *   [6] makeDecoder 钩子：needsDecode 短路（正常文本原样）、未映射 PUA 保留、抛错原样返回
 *
 * 说明：真正的「乱码字体 → 正常字体」跨字体映射由 TtfDecoder 的 187 条断言覆盖，
 * 这里用真字体自映射（恒等）验证适配层的获取→缓存→还原链路，不重复解析器测试。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
// 真字体路径可用环境变量 LEGADO_TEST_FONT 指定；默认 Linux DejaVu 路径仅作历史兼容。
// Windows / 无该字体的机器上，依赖真字体的断言会 SKIP，而不是把整个测试判失败。
const LEGADO_TEST_FONT_CANDIDATES = [
  process.env.LEGADO_TEST_FONT || '',
  '/usr/share/fonts/truetype/dejavu/DejaVuSerif-Bold.ttf',
  'C:/Windows/Fonts/arial.ttf',
].filter((p) => p.length > 0);
const REAL_FONT = LEGADO_TEST_FONT_CANDIDATES.find((p) => {
  try {
    return fs.statSync(p).size > 1000;
  } catch (e) {
    return false;
  }
}) || '';
const HAS_REAL_FONT = REAL_FONT.length > 0;

/* ═══════════ 1. 加载器 ═══════════ */

const cache = new Map();

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

function resolveEts(fromFile, spec) {
  if (!spec.startsWith('.')) {
    return null;
  }
  const abs = path.resolve(path.dirname(fromFile), spec);
  return abs.endsWith('.ets') ? abs : abs + '.ets';
}

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const requireShim = (spec) => {
    const stub = STUBS[spec];
    if (stub !== undefined) {
      return stub;
    }
    const resolved = resolveEts(file, spec);
    if (resolved !== null) {
      return loadEts(resolved);
    }
    return require(spec);
  };
  const fn = new Function('exports', 'require', 'module', '__filename', '__dirname', code);
  fn(mod.exports, requireShim, mod, file, path.dirname(file));
  return mod.exports;
}

/* ═══════════ 2. 真机依赖 stub ═══════════ */

const fileIoReal = {
  OpenMode: { READ_ONLY: 0, READ_WRITE: 1, WRITE_ONLY: 2 },
  async open(p, mode) {
    return { fd: fs.openSync(p, mode === 2 ? 'w' : 'r'), path: p };
  },
  async read(fd, buffer, options) {
    const u8 = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
    const filePos = options && options.offset !== undefined
      ? options.offset
      : (options && options.position !== undefined ? options.position : null);
    const length = options && options.length ? options.length : u8.length;
    return fs.readSync(fd, u8, 0, length, filePos);
  },
  async close(file) {
    fs.closeSync(file.fd);
  },
  async access(p) {
    try { fs.accessSync(p); return true; } catch (e) { return false; }
  },
  async stat(p) {
    const st = fs.statSync(p);
    return { size: st.size, isDirectory: () => st.isDirectory(), isFile: () => st.isFile() };
  },
};

const STUBS = {
  '@kit.CoreFileKit': { fileIo: fileIoReal },
  '@kit.ArkTS': {
    util: {
      TextEncoder: class {
        encode(s) { return new Uint8Array(Buffer.from(String(s), 'utf8')); }
        // ohos util.TextEncoder.encodeInto(text) 只收 1 参、直接返回 Uint8Array（与 Web 标准 2 参版不同）
        encodeInto(s) { return new Uint8Array(Buffer.from(String(s), 'utf8')); }
      },
      TextDecoder: {
        create(opts) {
          const enc = opts && opts.encoding ? opts.encoding : 'utf-8';
          return {
            decodeWithStream(u) {
              try { return Buffer.from(u).toString(enc); } catch (e) { return Buffer.from(u).toString('utf8'); }
            },
            decodeToString(u) {
              try { return Buffer.from(u).toString(enc); } catch (e) { return Buffer.from(u).toString('utf8'); }
            },
          };
        },
      },
    },
  },
  '@kit.AbilityKit': { common: {} },
  '@kit.CryptoArchitectureKit': {
    cryptoFramework: {
      createMd(alg) {
        const name = String(alg).toLowerCase().replace(/-/g, '');
        const chunks = [];
        return {
          updateSync(input) { chunks.push(Buffer.from(input.data)); },
          digestSync() {
            const h = require('crypto').createHash(name);
            for (const c of chunks) { h.update(c); }
            return { data: new Uint8Array(h.digest()) };
          },
        };
      },
    },
  },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.NetworkKit': { http: { createHttp: () => ({ request: async () => ({ responseCode: 200, result: new ArrayBuffer(0) }), destroy() {} }) } },
  '@kit.BasicServicesKit': { BusinessError: class BusinessError extends Error {} },
};

/* ═══════════ 3. 断言框架 ═══════════ */

let passed = 0;
let failed = 0;
const failures = [];

function ok(cond, label) {
  if (cond) { passed++; } else { failed++; failures.push(label); }
}

function eq(actual, expected, label) {
  if (JSON.stringify(actual) === JSON.stringify(expected)) { passed++; }
  else { failed++; failures.push(`${label}: 期望 ${JSON.stringify(expected)} 实得 ${JSON.stringify(actual)}`); }
}

/* ═══════════ 4. 被测模块 ═══════════ */

const { FontAntiCrawler, DEFAULT_MIN_PUA_RATIO } = loadEts(path.join(ETS, 'rule/engine/FontAntiCrawler.ets'));
const { TtfDecoder } = loadEts(path.join(ETS, 'rule/TtfDecoder.ets'));

/* ═══════════ [1] needsDecode ═══════════ */

function testNeedsDecode() {
  eq(DEFAULT_MIN_PUA_RATIO, 0.02, '默认 PUA 阈值 2%');
  ok(FontAntiCrawler.needsDecode('正常中文正文') === false, '正常文本 → false');
  ok(FontAntiCrawler.needsDecode('') === false, '空文本 → false');
  ok(FontAntiCrawler.needsDecode('\uE001') === true, '单个 PUA (100%) 命中默认阈值');
  const mostlyPua = '\uE001\uE002\uE003\uE004\uE005正常';
  ok(FontAntiCrawler.needsDecode(mostlyPua) === true, 'PUA 占比 >2% → true');
  ok(FontAntiCrawler.needsDecode(mostlyPua, 0.9) === false, '自定义高阈值 90% → false');
  ok(FontAntiCrawler.needsDecode('abc\uE001def', 0.05) === true, '低阈值 5% → true');
  ok(FontAntiCrawler.needsDecode('abc\uE001def', 0.2) === false, '20% 阈值边界 → false');
}

/* ═══════════ [2] fetchFontBytes ═══════════ */

async function testFetchFontBytes() {
  const bytes = new Uint8Array([0, 1, 2, 3, 255]);
  const b64 = Buffer.from(bytes).toString('base64');
  const fromDataUri = await FontAntiCrawler.fetchFontBytes('data:font/ttf;base64,' + b64);
  eq(Array.from(fromDataUri === null ? [] : fromDataUri), [0, 1, 2, 3, 255], 'data URI base64 解码');
  const fromBare = await FontAntiCrawler.fetchFontBytes(b64);
  // 纯 base64 不是 data URI 也不是路径 → null（一期刻意不猜，见文件头）
  eq(fromBare, null, '纯 base64 不猜（走 fromBase64 快捷通道）');
  eq(await FontAntiCrawler.fetchFontBytes('http://example.com/font.ttf'), null, 'http 一期不支持');
  eq(await FontAntiCrawler.fetchFontBytes('https://example.com/font.ttf'), null, 'https 一期不支持');
  eq(await FontAntiCrawler.fetchFontBytes(''), null, '空 spec → null');
  eq(await FontAntiCrawler.fetchFontBytes('/no/such/font.ttf'), null, '不存在路径 → null');
  if (HAS_REAL_FONT) {
    const real = await FontAntiCrawler.fetchFontBytes(REAL_FONT);
    ok(real !== null && real.length > 1000, `本地真字体读取（${real === null ? 0 : real.length} 字节）`);
  }
}

/* ═══════════ [3] 真字体冒烟 ═══════════ */

async function testRealFont() {
  if (!HAS_REAL_FONT) {
    return;
  }
  const parsed = TtfDecoder.parse(fs.readFileSync(REAL_FONT));
  ok(parsed.ok, '真 TTF 解析成功：' + (parsed.error || ''));
  if (!parsed.ok || parsed.decoder === null) {
    return;
  }
  const map = parsed.decoder.buildDecodeMap(parsed.decoder);
  ok(map !== null, '自映射构建成功');
  if (map === null) {
    return;
  }
  ok(map.size() > 0, `自映射非空（${map.size()} 条）`);
  eq(map.decodeText('Hello, world!', true), 'Hello, world!', '自映射 decodeText 恒等（Latin）');
  eq(map.decodeText('字体反爬测试', true), '字体反爬测试', '自映射 decodeText 恒等（CJK）');
}

/* ═══════════ [4] 缓存 ═══════════ */

async function testCache() {
  if (!HAS_REAL_FONT) {
    return;
  }
  FontAntiCrawler.clearCache();
  const m1 = await FontAntiCrawler.ensureMap(REAL_FONT, REAL_FONT);
  const m2 = await FontAntiCrawler.ensureMap(REAL_FONT, REAL_FONT);
  ok(m1 !== null, 'ensureMap 真字体成功');
  ok(m1 !== null && m1 === m2, '同 spec 复用同一 Map 对象（缓存命中）');
  FontAntiCrawler.clearCache();
  const m3 = await FontAntiCrawler.ensureMap(REAL_FONT, REAL_FONT);
  ok(m3 !== null && m3 !== m1, 'clearCache 后重建新 Map');
}

/* ═══════════ [5] 失败降级 ═══════════ */

async function testFallback() {
  eq(await FontAntiCrawler.ensureMap('', REAL_FONT), null, '空 fontSpec → null');
  eq(await FontAntiCrawler.ensureMap(REAL_FONT, ''), null, '空 refSpec → null');
  eq(await FontAntiCrawler.ensureMap('/no/such/font.ttf', REAL_FONT), null, '坏字体路径 → null');
  const badB64 = Buffer.from([1, 2, 3, 4, 5]).toString('base64');
  eq(await FontAntiCrawler.ensureMap('data:font/ttf;base64,' + badB64, REAL_FONT), null, '损坏字体字节 → null');
  eq(await FontAntiCrawler.makeDecoder('/no/such/font.ttf', REAL_FONT), null, 'makeDecoder 失败 → null');
  eq(await FontAntiCrawler.decodeText('原文 \uE001 保留', '/no/such/font.ttf', REAL_FONT),
    '原文 \uE001 保留', 'decodeText 失败 → 原样返回（含 PUA 不吞字）');
  eq(await FontAntiCrawler.decodeText('', REAL_FONT, REAL_FONT), '', 'decodeText 空文本 → 空');
}

/* ═══════════ [6] makeDecoder 钩子 ═══════════ */

async function testDecoderHook() {
  if (!HAS_REAL_FONT) {
    return;
  }
  const hook = await FontAntiCrawler.makeDecoder(REAL_FONT, REAL_FONT);
  ok(hook !== null, 'makeDecoder 真字体成功');
  if (hook === null) {
    return;
  }
  eq(hook('这是正常正文，没有 PUA 字符'), '这是正常正文，没有 PUA 字符', '无 PUA → needsDecode 短路原样');
  eq(hook('\uE001\uE002\uE003'), '\uE001\uE002\uE003', '未映射 PUA → keepUnmapped=true 保留');
  eq(hook(''), '', '空文本 → 空');

  // 钩子内部抛错时由调用方 AnalyzeRule.applyTextDecoder 兜底；这里验证钩子本身不抛
  let threw = false;
  try {
    hook('abc \uE001 def');
  } catch (e) {
    threw = true;
  }
  ok(threw === false, '钩子对未映射字符不抛异常');
}

/* ═══════════ 运行 ═══════════ */

(async () => {
  testNeedsDecode();
  await testFetchFontBytes();
  await testRealFont();
  await testCache();
  await testFallback();
  await testDecoderHook();

  console.log(`✓ 通过 ${passed} / 失败 ${failed}`);
  if (!HAS_REAL_FONT) {
    console.log('  [SKIP] 真字体相关断言已跳过：未找到字体文件。');
    console.log('          可用环境变量 LEGADO_TEST_FONT 指向任一 .ttf 后重跑以启用。');
  }
  if (failed > 0) {
    for (const f of failures) {
      console.log(`  ✗ ${f}`);
    }
    process.exit(1);
  }
})().catch((e) => {
  console.error('测试框架异常：', e);
  process.exit(1);
});
