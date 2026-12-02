/**
 * comic/ 核心逻辑断言测试 —— 用 ohos-typescript 把 .ets 转成 CommonJS 后真的跑一遍
 *
 * 运行：
 *   node test/comic_core_test.js
 *   ./test/run_comic_tests.sh          （类型检查 + 本文件）
 *
 * 覆盖（对应任务验收项，每项都有断言）：
 *   [1] 自然排序：page2 < page10、ch2 < ch10、前导零、纯数字、混排、与字典序的对照
 *   [2] 相对地址补全：./ ../ / 协议相对 // data: 跳过、绝对地址、查询串、基准无 scheme
 *   [3] 页序保持：HTML 文档序、JSON 数组序、纯文本行序、占位图/lazy 属性、过滤后重编号
 *   [4] 预加载窗口：由近及远、贴边裁剪、单页/双页、增量（页没变给空）
 *   [5] 失败隔离：单页失败不影响其他页、失败标记、重试次数、不 reject、并发不超上限
 *   [6] 进度换算：页码 ↔ 字符偏移往返无损、百分比、比例定位、跨章 overflow
 *   [7] 本地目录分组：子目录成章、根散图一章、章序、封面选择、隐藏文件
 *
 * 说明：被测的四个文件都是纯逻辑/可注入依赖，网络与文件系统在这里整体打桩
 * （FakeFetcher / FakeFileUtils），因此断言跑的是真代码路径，不碰真 IO。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const nodeCrypto = require('crypto');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 1. 迷你模块加载器（.ets → CommonJS） ═══════════ */

/** 假文件系统：路径 → Uint8Array；目录集合单独维护 */
const fakeFs = {
  files: new Map(),
  dirs: new Set(),
  writeCount: 0,
  failWritePaths: new Set(),
  reset() {
    this.files.clear();
    this.dirs.clear();
    this.writeCount = 0;
    this.failWritePaths.clear();
  },
};

const fileUtilsImpl = {
  getPath(root, subPaths) {
    let out = root;
    for (const p of subPaths) {
      if (out.length > 0 && !out.endsWith('/')) out += '/';
      out += p;
    }
    return out;
  },
  getName(p) {
    if (!p) return '';
    const idx = p.lastIndexOf('/');
    return idx >= 0 ? p.substring(idx + 1) : p;
  },
  getExtension(p) {
    const name = fileUtilsImpl.getName(p);
    const dot = name.lastIndexOf('.');
    if (dot < 0) return '';
    return name.substring(dot + 1).toLowerCase();
  },
  async exist(p) {
    return fakeFs.files.has(p) || fakeFs.dirs.has(p);
  },
  async isFile(p) {
    return fakeFs.files.has(p);
  },
  async isDirectory(p) {
    return fakeFs.dirs.has(p);
  },
  async makeDirs(p) {
    fakeFs.dirs.add(p);
    return true;
  },
  async writeBytes(p, data) {
    if (fakeFs.failWritePaths.has(p)) return false;
    fakeFs.files.set(p, data);
    fakeFs.writeCount++;
    return true;
  },
  async readBytes(p) {
    return fakeFs.files.get(p) || new Uint8Array(0);
  },
  async deletePath(p) {
    const had = fakeFs.files.delete(p);
    return had;
  },
  /** 列出目录下的文件（按 size 无关的字典序，故意用字典序：被测代码必须自己再自然排序） */
  async listFiles(dirPath, allowExtensions) {
    if (!fakeFs.dirs.has(dirPath)) return [];
    const out = [];
    for (const p of fakeFs.files.keys()) {
      const parent = p.substring(0, p.lastIndexOf('/')) || '/';
      if (parent !== dirPath) continue;
      const ext = fileUtilsImpl.getExtension(p);
      if (allowExtensions && !allowExtensions.includes(ext)) continue;
      out.push(p);
    }
    out.sort();
    return out;
  },
  async listDirs(dirPath) {
    if (!fakeFs.dirs.has(dirPath)) return [];
    const out = [];
    for (const d of fakeFs.dirs) {
      const parent = d.substring(0, d.lastIndexOf('/')) || '/';
      if (parent !== dirPath) continue;
      out.push(d);
    }
    out.sort();
    return out;
  },
};

/** 与真实 FileUtils.ets 的导出形状一致：具名类 FileUtils + 具名常量 BY_NAME_ASC */
const fileUtilsStub = { FileUtils: fileUtilsImpl, BY_NAME_ASC: 0 };

/** @kit.* / @ohos.* 一律给一个万能 Proxy（被调用的平台 API 在断言里不会真的求值） */
function kitStub() {
  const target = function () {
    return stub;
  };
  const stub = new Proxy(target, {
    get(t, prop) {
      if (prop === 'then' || prop === Symbol.toPrimitive || typeof prop === 'symbol') {
        return undefined;
      }
      return stub;
    },
    apply() {
      return stub;
    },
    construct() {
      return stub;
    },
  });
  return stub;
}

const moduleCache = new Map();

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

function loadEts(file) {
  if (moduleCache.has(file)) {
    return moduleCache.get(file).exports;
  }
  const mod = { exports: {} };
  moduleCache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    if (spec.startsWith('@kit.') || spec.startsWith('@ohos.') || spec.startsWith('@system.')) {
      return kitStub(spec);
    }
    if (!spec.startsWith('.')) {
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    // 文件系统整体打桩（被测的是扫描/缓存逻辑，不是 @ohos.file.fs）
    if (target === path.join(ETS, 'utils', 'FileUtils.ets')) {
      return fileUtilsStub;
    }
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

/* ═══════════ 2. 加载被测模块 ═══════════ */

const PARSER = loadEts(path.join(ETS, 'comic', 'MangaPageParser.ets'));
const STATE = loadEts(path.join(ETS, 'comic', 'MangaReaderState.ets'));
const LOADER = loadEts(path.join(ETS, 'comic', 'MangaLoader.ets'));
const SCANNER = loadEts(path.join(ETS, 'comic', 'LocalMangaScanner.ets'));
const CODEC = loadEts(path.join(ETS, 'utils', 'Codec.ets'));
const STRINGS = loadEts(path.join(ETS, 'utils', 'StringUtils.ets'));

// Codec.md5 走 @kit.CryptoArchitectureKit（Node 里是桩）→ 换成 node:crypto，语义一致
CODEC.Codec.md5 = (text) => nodeCrypto.createHash('md5').update(text, 'utf8').digest('hex');

const {
  MangaPageParser, MangaPage, MANGA_IMAGE_EXTENSIONS,
} = PARSER;
const {
  MangaReaderState, MangaReadMode, MangaReadDirection, MangaTurnResult,
  computePrefetchWindow, normalizePage, MANGA_CHARS_PER_PAGE,
} = STATE;
const {
  MangaLoader, MangaLoaderConfig, MangaPageLoad, MangaFetchResult, MANGA_DEFAULT_CONCURRENCY,
} = LOADER;
const { LocalMangaScanner, naturalCompare, naturalSort, LocalMangaScanResult } = SCANNER;

/* ═══════════ 3. 断言 mini 框架 ═══════════ */

let pass = 0;
let fail = 0;
const failures = [];

function ok(cond, name) {
  if (cond) {
    pass++;
  } else {
    fail++;
    failures.push(name);
    console.log('  ✗ ' + name);
  }
}

function eq(actual, expected, name) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    pass++;
  } else {
    fail++;
    failures.push(name);
    console.log(`  ✗ ${name}\n      实际: ${a}\n      期望: ${e}`);
  }
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

/* ═══════════ 4. 假依赖 ═══════════ */

/** 可编程的抓取器：按 url 决定成功/失败/延迟，并统计并发峰值 */
class FakeFetcher {
  constructor(opts) {
    const o = opts || {};
    this.delayMs = o.delayMs || 0;
    this.failures = o.failures || new Map(); // url → 剩余失败次数（Infinity=永远失败）
    this.codes = o.codes || new Map(); // url → 失败时的状态码
    this.calls = [];
    this.inFlight = 0;
    this.maxInFlight = 0;
    this.perUrlCalls = new Map();
  }

  async fetch(url, headers) {
    this.calls.push(url);
    this.perUrlCalls.set(url, (this.perUrlCalls.get(url) || 0) + 1);
    this.inFlight++;
    if (this.inFlight > this.maxInFlight) this.maxInFlight = this.inFlight;
    try {
      if (this.delayMs > 0) await sleep(this.delayMs);
      const remain = this.failures.get(url);
      if (remain !== undefined && remain > 0) {
        this.failures.set(url, remain - 1);
        const failed = new MangaFetchResult();
        failed.code = this.codes.get(url) !== undefined ? this.codes.get(url) : 500;
        failed.error = 'fake http ' + failed.code;
        return failed;
      }
      const result = new MangaFetchResult();
      result.ok = true;
      result.code = 200;
      result.bytes = new Uint8Array([1, 2, 3, 4]);
      result.contentType = 'image/jpeg';
      return result;
    } finally {
      this.inFlight--;
    }
  }
}

/**
 * 蓄意的「会抛异常」的抓取器：验证 ensurePage 真的 catch 了（而不是靠 fake 返回失败对象）。
 * 模拟 @ohos.net.http 抛 BusinessError 的真实情况。
 */
class ThrowingFetcher extends FakeFetcher {
  async fetch(url) {
    this.calls.push(url);
    throw new Error('socket hang up');
  }
}

/* ═══════════ 5. [1] 自然排序 ═══════════ */

function suiteNaturalSort() {
  console.log('[1] 自然排序');
  const cmp = naturalCompare;

  ok(cmp('page2.jpg', 'page10.jpg') < 0, 'page2 < page10（字典序会反过来）');
  ok('page2.jpg' < 'page10.jpg' === false, '对照：字典序确实把 page10 排在前面');
  ok(cmp('page10.jpg', 'page2.jpg') > 0, 'page10 > page2（反向）');
  ok(cmp('2.jpg', '10.jpg') < 0, '2 < 10 纯数字名');
  ok(cmp('ch2/a.png', 'ch10/a.png') < 0, 'ch2 < ch10');
  ok(cmp('vol1/ch2/p1.png', 'vol1/ch10/p1.png') < 0, 'vol1/ch2 < vol1/ch10');
  ok(cmp('vol2/ch1/p1.png', 'vol10/ch1/p1.png') < 0, 'vol2 < vol10');
  ok(cmp('p001.jpg', 'p2.jpg') > 0, '前导零：数字块长度优先 → p001 > p2（上游 AlphanumComparator 就这样）');
  ok(cmp('p1.jpg', 'p01.jpg') < 0, '同位不同长：p1 < p01（长度优先的反面）');
  ok(cmp('p007.jpg', 'p7.jpg') > 0, 'p007 > p7（数字块更长）');
  ok(cmp('a.jpg', 'a.jpg') === 0, '相同字符串为 0');
  ok(cmp('a.jpg', 'ab.jpg') !== 0, '前缀不同长度不为 0');
  ok(cmp('', 'a') < 0, '空串排最前');
  ok(cmp('图1.jpg', '图2.jpg') < 0, '中文 + 数字');
  ok(cmp('图2.jpg', '图10.jpg') < 0, '中文 + 数字：2 < 10');
  ok(cmp('1.jpg', '01.jpg') !== 0, '等值不同写法不相等');
  ok(cmp('page1.jpg', 'page1.png') < 0, '同号不同后缀按码元比较');

  eq(naturalSort(['page10.jpg', 'page2.jpg', 'page1.jpg']),
    ['page1.jpg', 'page2.jpg', 'page10.jpg'], '数组自然排序');
  eq(naturalSort(['10', '9', '2', '1']), ['1', '2', '9', '10'], '纯数字串自然排序');
  eq(naturalSort(['vol10/ch1/1.png', 'vol2/ch2/1.png', 'vol2/ch10/1.png', 'vol2/ch1/1.png']),
    ['vol2/ch1/1.png', 'vol2/ch2/1.png', 'vol2/ch10/1.png', 'vol10/ch1/1.png'], '多级路径自然排序');

  // 排序必须稳定地「可比较、反对称、传递」——显式验证 30 对
  const samples = ['p1.jpg', 'p02.jpg', 'p2.jpg', 'p10.jpg', 'p010.jpg', 'a.png', 'b.png', 'z0.png'];
  let antisym = true;
  let transitive = true;
  for (let i = 0; i < samples.length; i++) {
    for (let j = 0; j < samples.length; j++) {
      const forward = cmp(samples[i], samples[j]);
      const backward = cmp(samples[j], samples[i]);
      if ((forward === 0) !== (backward === 0)) antisym = false;
      if (forward > 0 && backward > 0) antisym = false;
      if (forward < 0 && backward < 0) antisym = false;
    }
  }
  for (let i = 0; i < samples.length; i++) {
    for (let j = 0; j < samples.length; j++) {
      for (let k = 0; k < samples.length; k++) {
        const ab = cmp(samples[i], samples[j]);
        const bc = cmp(samples[j], samples[k]);
        const ac = cmp(samples[i], samples[k]);
        if (ab < 0 && bc < 0 && ac >= 0) transitive = false;
        if (ab > 0 && bc > 0 && ac <= 0) transitive = false;
      }
    }
  }
  ok(antisym, '比较器反对称（64 对）');
  ok(transitive, '比较器传递（512 三元组）');

  // 洗牌后排序结果必须与直接排序一致（自然序与输入顺序无关）
  const shuffled = ['page10.jpg', 'page1.jpg', 'page21.jpg', 'page3.jpg', 'page2.jpg'];
  eq(naturalSort(shuffled.slice(0).reverse()), naturalSort(shuffled), '排序与输入顺序无关');
}

/* ═══════════ 6. [2] 相对地址补全 ═══════════ */

function suiteResolveUrl() {
  console.log('[2] 相对地址补全');
  const base = 'https://manga.example.com/ch/12/index.html';

  eq(MangaPageParser.resolveUrl(base, '01.jpg'),
    'https://manga.example.com/ch/12/01.jpg', '同目录相对');
  eq(MangaPageParser.resolveUrl(base, './01.jpg'),
    'https://manga.example.com/ch/12/01.jpg', './ 相对');
  eq(MangaPageParser.resolveUrl(base, '../img/01.jpg'),
    'https://manga.example.com/ch/img/01.jpg', '../ 回退一级');
  eq(MangaPageParser.resolveUrl(base, '../../01.jpg'),
    'https://manga.example.com/01.jpg', '../../ 回退两级');
  eq(MangaPageParser.resolveUrl(base, '../../../01.jpg'),
    'https://manga.example.com/01.jpg', '../../.. 越界后钳在根（不产生 /../）');
  eq(MangaPageParser.resolveUrl(base, '/cdn/01.jpg'),
    'https://manga.example.com/cdn/01.jpg', '根相对');
  eq(MangaPageParser.resolveUrl(base, '//cdn.other.com/01.jpg'),
    'https://cdn.other.com/01.jpg', '协议相对：沿用 base 的 scheme');
  eq(MangaPageParser.resolveUrl('http://a.com/x/y.html', '//cdn.other.com/1.jpg'),
    'http://cdn.other.com/1.jpg', '协议相对：base 是 http 就 http');
  eq(MangaPageParser.resolveUrl('', '//cdn.other.com/1.jpg'),
    'https://cdn.other.com/1.jpg', '协议相对且无 base → 默认 https');
  eq(MangaPageParser.resolveUrl(base, 'https://other.com/abs.jpg'),
    'https://other.com/abs.jpg', '绝对地址原样');
  eq(MangaPageParser.resolveUrl(base, 'https://other.com/abs.jpg#frag'),
    'https://other.com/abs.jpg', '绝对地址去 fragment');
  eq(MangaPageParser.resolveUrl(base, 'a.jpg?v=2'),
    'https://manga.example.com/ch/12/a.jpg?v=2', '相对 + 查询串');
  eq(MangaPageParser.resolveUrl('https://manga.example.com/ch/12/index.html?v=1', 'a.jpg'),
    'https://manga.example.com/ch/12/a.jpg', 'base 带查询串：查询串不进路径');
  eq(MangaPageParser.resolveUrl('https://manga.example.com/ch/12/index.html?v=1', '?page=2'),
    'https://manga.example.com/ch/12/index.html?page=2', '仅查询串');
  eq(MangaPageParser.resolveUrl('https://manga.example.com', 'a.jpg'),
    'https://manga.example.com/a.jpg', 'base 无路径（只有 authority）');
  eq(MangaPageParser.resolveUrl('https://manga.example.com/', 'a.jpg'),
    'https://manga.example.com/a.jpg', 'base 只有根路径');
  eq(MangaPageParser.resolveUrl(base, 'a//b.jpg'),
    'https://manga.example.com/ch/12/a/b.jpg', '多重斜杠折叠');
  eq(MangaPageParser.resolveUrl('/data/manga/ch1/index.html', '01.jpg'),
    '/data/manga/ch1/01.jpg', '本地路径 base（无 scheme）：按文件处理');
  eq(MangaPageParser.resolveUrl('/data/manga/ch1/', '01.jpg'),
    '/data/manga/ch1/01.jpg', '本地目录 base（带尾斜杠）直接拼');
  eq(MangaPageParser.resolveUrl('content://media/x', '1.jpg'), '1.jpg',
    'content:// base 不猜目录，返回原值（交给上层处理）');
  eq(MangaPageParser.resolveUrl(base, '  '), '', '空 ref → 空串');
  eq(MangaPageParser.resolveUrl(base, 'javascript:void(0)'), '', 'javascript: 丢弃');

  ok(MangaPageParser.isAbsoluteUrl('HTTP://x.com/1.jpg'), 'isAbsoluteUrl 大小写不敏感');
  ok(!MangaPageParser.isAbsoluteUrl('/x/1.jpg'), 'isAbsoluteUrl 拒绝根相对');
  ok(MangaPageParser.isDataUri('data:image/png;base64,AAA'), 'isDataUri 命中');
  ok(!MangaPageParser.isDataUri('https://x/data:1.jpg'), 'isDataUri 不误判普通地址');
  eq(MangaPageParser.schemeOf('https://x/y'), 'https:', 'schemeOf');
  eq(MangaPageParser.schemeOf('/x/y'), '', 'schemeOf 无 scheme');
}

/* ═══════════ 7. [3] 页序保持 ═══════════ */

function suitePageOrder() {
  console.log('[3] 页序保持');
  const base = 'https://m.example.com/ch/1/';

  // ① HTML：文档序 = 页序（注意第 3 张用 page10，故意乱序命名）
  const html = `<div class="comic">
    <img src="page2.jpg"><img src="page10.jpg">
    <img data-src="page1.jpg"><img src="page3.jpg">
  </div>`;
  eq(MangaPageParser.parseUrls(html, base), [
    'https://m.example.com/ch/1/page2.jpg',
    'https://m.example.com/ch/1/page10.jpg',
    'https://m.example.com/ch/1/page1.jpg',
    'https://m.example.com/ch/1/page3.jpg',
  ], 'HTML 保持文档序（不因文件名排序而重排）');

  // ② lazy 属性优先：src 是占位图时取 data-src
  const lazy = `<img src="data:image/gif;base64,R0lGOD" data-src="real1.jpg">
                <img src="images/blank.gif" data-original="real2.jpg">
                <img src="real3.jpg">`;
  eq(MangaPageParser.parseUrls(lazy, base), [
    'https://m.example.com/ch/1/real1.jpg',
    'https://m.example.com/ch/1/real2.jpg',
    'https://m.example.com/ch/1/real3.jpg',
  ], 'lazy 属性优先于占位图 src');

  // ③ data: URI 跳过 + 页序重编号连续
  const withData = `<img src="data:image/png;base64,AAA">
                    <img src="1.jpg">
                    <img src="data:image/png;base64,BBB">
                    <img src="2.jpg">`;
  const dataPages = MangaPageParser.parse(withData, base);
  eq(dataPages.map((p) => p.url), [
    'https://m.example.com/ch/1/1.jpg',
    'https://m.example.com/ch/1/2.jpg',
  ], 'data: URI 被跳过');
  eq(dataPages.map((p) => p.index), [0, 1], '跳过项后 index 重新连续编号（无洞）');

  // ④ 保留 data: 的开关
  const keepData = MangaPageParser.parse(withData, base, {
    skipDataUri: false, decodeEntities: true, acceptBareFileName: true,
  });
  eq(keepData.length, 4, 'skipDataUri=false 时 data: 也保留');
  ok(keepData[0].url.startsWith('data:image/png'), '保留的 data: 原样输出');

  // ⑤ JSON：数组序
  const jsonArray = '["b.jpg","a.jpg","c.jpg"]';
  eq(MangaPageParser.parseUrls(jsonArray, base), [
    'https://m.example.com/ch/1/b.jpg',
    'https://m.example.com/ch/1/a.jpg',
    'https://m.example.com/ch/1/c.jpg',
  ], 'JSON 数组保持数组序（不排序）');

  // ⑥ JSON：嵌套 + 对象数组
  const jsonNested = JSON.stringify({
    code: 0,
    data: { chapterName: '第1话', images: ['p10.jpg', 'p2.jpg', 'p1.jpg'] },
  });
  eq(MangaPageParser.parseUrls(jsonNested, base), [
    'https://m.example.com/ch/1/p10.jpg',
    'https://m.example.com/ch/1/p2.jpg',
    'https://m.example.com/ch/1/p1.jpg',
  ], 'JSON 容器键下的数组，保持原序');

  const jsonObjects = JSON.stringify({
    data: [{ url: 'x1.jpg' }, { url: 'x2.jpg' }, { src: 'x3.jpg' }],
  });
  eq(MangaPageParser.parseUrls(jsonObjects, base), [
    'https://m.example.com/ch/1/x1.jpg',
    'https://m.example.com/ch/1/x2.jpg',
    'https://m.example.com/ch/1/x3.jpg',
  ], 'JSON 对象数组取 url/src 键');

  // ⑦ JSON 里嵌 HTML
  const jsonHtml = JSON.stringify({ data: { content: '<img src="h1.jpg"><img src="h2.jpg">' } });
  eq(MangaPageParser.parseUrls(jsonHtml, base), [
    'https://m.example.com/ch/1/h1.jpg',
    'https://m.example.com/ch/1/h2.jpg',
  ], 'JSON 字符串里嵌 HTML 也能抽');

  // ⑧ 纯文本：一行一个
  const plain = '1.jpg\n2.jpg\r\n10.jpg\n  3.jpg  \n';
  eq(MangaPageParser.parseUrls(plain, base), [
    'https://m.example.com/ch/1/1.jpg',
    'https://m.example.com/ch/1/2.jpg',
    'https://m.example.com/ch/1/10.jpg',
    'https://m.example.com/ch/1/3.jpg',
  ], '纯文本按行序，不排序');

  // ⑨ 纯文本：裸数字（页码）被丢弃，不产生垃圾页
  eq(MangaPageParser.parseUrls('1/12\n1.jpg\n2.jpg', base).length, 2, '纯文本里的页码垃圾被丢弃');
  eq(MangaPageParser.parseUrls('共 12 页\n001.jpg\n002.jpg', base).length, 2, '中文行被丢弃');

  // ⑩ HTML 实体
  eq(MangaPageParser.parseUrls('<img src="a.jpg?x=1&amp;y=2">', base),
    ['https://m.example.com/ch/1/a.jpg?x=1&y=2'], '解 &amp; 后再补全');

  // ⑪ 单引号 / 无引号 / 大写标签 / 自闭合
  eq(MangaPageParser.parseUrls('<IMG SRC=\'q1.jpg\'><img src=q2.jpg /><Image xlink:href="q3.jpg">', base),
    ['https://m.example.com/ch/1/q1.jpg', 'https://m.example.com/ch/1/q2.jpg'], '引号/大小写/自闭合 + <Image> 不算页');

  // ⑫ srcset
  eq(MangaPageParser.parseUrls('<img srcset="s1.jpg 1x, s2.jpg 2x">', base),
    ['https://m.example.com/ch/1/s1.jpg'], 'srcset 取第一项');

  // ⑫b 普通 src 里的逗号属于查询串，不能被 srcset 逻辑截断
  eq(MangaPageParser.parseUrls('<img src="c1.jpg?size=100,200">', base),
    ['https://m.example.com/ch/1/c1.jpg?size=100,200'], 'src 查询串里的逗号保留');

  // ⑬ 空内容 / 无图
  eq(MangaPageParser.parse('', base), [], '空内容 → 空页列表');
  eq(MangaPageParser.parse('   ', base), [], '全空白 → 空页列表');
  eq(MangaPageParser.parse('<div>没有图片</div>', base), [], '无图 HTML → 空页列表');

  // ⑭ 重复地址不去重（页数必须忠实）
  eq(MangaPageParser.parseUrls('<img src="a.jpg"><img src="a.jpg">', base).length, 2,
    '同一地址出现两次 → 仍是两页（不去重）');

  // ⑮ countImages 与 parse 同口径
  eq(MangaPageParser.countImages(withData, base), 2, 'countImages 与 parse 页数一致');

  // ⑯ 页序号严格递增
  const many = MangaPageParser.parse(
    '<img src="p1.jpg"><img src="p2.jpg"><img src="p3.jpg"><img src="p4.jpg">', base);
  eq(many.map((p) => p.index), [0, 1, 2, 3], '页序号 0..n-1 连续递增');
  ok(many.every((p) => p.url.length > 0), '每页都有地址');
  ok(many[0] instanceof MangaPage, 'MangaPage 实例');
}

/* ═══════════ 8. [4] 预加载窗口 ═══════════ */

function suitePrefetchWindow() {
  console.log('[4] 预加载窗口');
  eq(computePrefetchWindow(5, 20, 2), [5, 6, 4, 7, 3], '中间页：由近及远，先 +N 后 -N');
  eq(computePrefetchWindow(0, 20, 2), [0, 1, 2], '首页：向前越界项被裁掉');
  eq(computePrefetchWindow(19, 20, 2), [19, 18, 17], '末页：向后越界项被裁掉');
  eq(computePrefetchWindow(1, 3, 2), [1, 2, 0], '小章节窗口');
  eq(computePrefetchWindow(0, 1, 2), [0], '单页章节只剩自己');
  eq(computePrefetchWindow(0, 0, 2), [], '空章节窗口为空');
  eq(computePrefetchWindow(5, 20, 0), [5], 'radius=0 只含当前页');
  eq(computePrefetchWindow(5, 20, 1).length, 3, 'radius=1 → 3 页');
  eq(computePrefetchWindow(5, 20, 2).length, 5, 'radius=2 → 5 页（默认）');
  eq(computePrefetchWindow(-3, 20, 1), [0, 1], '负页码被 clamp 到 0');
  eq(computePrefetchWindow(99, 20, 1), [19, 18], '越界页码被 clamp 到末页');
  eq(new Set(computePrefetchWindow(5, 20, 5)).size, 11, '窗口内无重复');
  ok(computePrefetchWindow(5, 20, 2).every((i) => i >= 0 && i < 20), '窗口下标都在 [0,total)');

  eq(normalizePage(-1, 10), 0, 'normalizePage 负数');
  eq(normalizePage(99, 10), 9, 'normalizePage 上越界');
  eq(normalizePage(3, 10), 3, 'normalizePage 正常');
  eq(normalizePage(3, 0), 0, 'normalizePage 空章节');
  eq(normalizePage(NaN, 10), 0, 'normalizePage NaN');

  // 与状态机联动：页变化 → 窗口移动；页没变 → 增量空
  const state = new MangaReaderState(MangaReadMode.SINGLE, MangaReadDirection.RIGHT_TO_LEFT);
  state.setChapter(20, 0);
  eq(state.prefetchDelta(1), [0, 1], '首次调用给出整窗');
  eq(state.prefetchDelta(1), [], '页没变 → 增量为空（不重复下载）');
  state.jumpTo(3);
  eq(state.prefetchDelta(1), [3, 4, 2], '翻页后新增页进窗口（由近及远：当前 → +1 → -1）');
  state.jumpTo(4);
  eq(state.prefetchDelta(1), [5], '再翻一页只新增右边缘（3、4 已在旧窗口内）');
  state.setChapter(20, 0);
  eq(state.prefetchDelta(1), [0, 1], '换章后重新给整窗');
  eq(state.prefetchWindow(2), [0, 1, 2], 'prefetchWindow 不改变内部状态');
  eq(state.prefetchDelta(2), [2], '半径变大 → 只补新页');
}

/* ═══════════ 9. [5] 失败隔离 ═══════════ */

async function suiteLoaderFailureIsolation() {
  console.log('[5] 失败隔离 / 并发 / 缓存');
  fakeFs.reset();

  const base = 'https://m.example.com/ch/1/';
  const urls = [0, 1, 2, 3, 4, 5].map((i) => base + i + '.jpg');

  // ① 单页永久失败：其余页照常成功，失败页被标记，整批不 reject
  let fetcher = new FakeFetcher({
    failures: new Map([[urls[2], Infinity]]),
    codes: new Map([[urls[2], 404]]),
    delayMs: 2,
  });
  const config = new MangaLoaderConfig('/cache/ch1', 3);
  config.retryDelayMs = 0;
  const loader = new MangaLoader(fetcher, config);
  loader.setPages(urls);
  eq(loader.pageCount, 6, 'setPages 后页数正确');

  const loads = await loader.prefetchAround(2, 5); // 半径 5 → 全 6 页
  eq(loads.length, 6, '窗口覆盖全部 6 页');
  eq(loads.map((l) => l.index), [2, 3, 1, 4, 0, 5], '返回顺序 = 窗口顺序（由近及远）');
  eq(loads.filter((l) => l.ok).length, 5, '5 页成功');
  eq(loads.filter((l) => !l.ok).length, 1, '1 页失败');
  const byIndex = new Map(loads.map((l) => [l.index, l]));
  ok(byIndex.get(2).ok === false, '失败的那页就是 404 那页');
  ok(byIndex.get(2).error.length > 0, '失败页带错误描述');
  ok(byIndex.get(0).ok === true && byIndex.get(5).ok === true, '窗口内其余页都成功');
  eq(loader.failedIndices(), [2], '失败页被标记');
  eq(loader.isFailed(2), true, 'isFailed(2)');
  eq(loader.isFailed(1), false, 'isFailed(1) 为 false');
  eq(fetcher.perUrlCalls.get(urls[2]), 1, '404 不重试（只请求一次）');
  eq(byIndex.get(0).fromCache, false, '首次不是缓存命中');
  ok(byIndex.get(0).path.length > 0, '成功页给出了缓存路径');
  eq(fakeFs.files.size, 5, '5 页落盘');

  // ② 缓存命中：换一个 loader 实例（同 cacheDir / 同 url）不再发请求
  const hitsBefore = fetcher.calls.length;
  const loader2 = new MangaLoader(fetcher, config);
  loader2.setPages(urls);
  const cached = await loader2.ensurePage(0);
  ok(cached.ok, '缓存命中可用');
  eq(cached.fromCache, true, 'fromCache 为 true');
  eq(cached.bytes, null, '命中缓存不回读字节（避免 OOM）');
  eq(fetcher.calls.length, hitsBefore, '命中缓存零网络请求');
  const cachedBytes = await loader2.readCachedBytes(0);
  eq(Array.from(cachedBytes), [1, 2, 3, 4], 'readCachedBytes 能读到真字节');

  // ③ 5xx 会重试；重试成功后不再记失败
  fakeFs.reset();
  fetcher = new FakeFetcher({ failures: new Map([[urls[1], 2]]), codes: new Map([[urls[1], 500]]) });
  const config2 = new MangaLoaderConfig('/cache/ch2', 2);
  config2.maxRetries = 2;
  config2.retryDelayMs = 0;
  const loader3 = new MangaLoader(fetcher, config2);
  loader3.setPages(urls);
  const retried = await loader3.ensurePage(1);
  ok(retried.ok, '5xx 重试后成功');
  eq(retried.attempts, 3, '尝试 3 次（首次 + 2 次重试）');
  eq(loader3.failedIndices(), [], '最终成功 → 不在失败表');

  // ④ 重试耗尽仍是失败，但只标记自己
  fakeFs.reset();
  const always500 = new FakeFetcher({ failures: new Map([[urls[3], Infinity]]), codes: new Map([[urls[3], 503]]) });
  const config3 = new MangaLoaderConfig('/cache/ch3', 2);
  config3.maxRetries = 2;
  config3.retryDelayMs = 0;
  const loader4 = new MangaLoader(always500, config3);
  loader4.setPages(urls);
  const [bad, good] = [await loader4.ensurePage(3), await loader4.ensurePage(4)];
  ok(!bad.ok, '503 重试耗尽 → 失败');
  eq(bad.attempts, 3, '3 次尝试');
  ok(good.ok, '同批另一页不受影响（失败隔离）');
  eq(loader4.failedIndices(), [3], '只标记失败页');
  const again = await loader4.retryFailed();
  eq(again.length, 1, 'retryFailed 只重试失败页');
  eq(always500.perUrlCalls.get(urls[4]), 1, '成功页没有被重试');

  // ⑤ 抓取器抛异常也不外泄
  const thrower = new ThrowingFetcher({});
  const loader5 = new MangaLoader(thrower, new MangaLoaderConfig('/cache/ch5', 2));
  loader5.setPages(urls);
  let rejected = false;
  let thrown = null;
  try {
    thrown = await loader5.ensurePage(0);
  } catch (e) {
    rejected = true;
  }
  ok(!rejected, 'ensurePage 永不 reject');
  ok(thrown !== null && thrown.ok === false, '抛异常被转成 ok=false');
  ok(thrown.error.indexOf('socket hang up') >= 0, '异常信息进 error');

  // ⑥ 并发上限：峰值 == min(并发, 任务数)
  fakeFs.reset();
  for (const concurrency of [1, 2, 3]) {
    const f = new FakeFetcher({ delayMs: 5 });
    const cfg = new MangaLoaderConfig('/cache/par' + concurrency, concurrency);
    cfg.retryDelayMs = 0;
    const l = new MangaLoader(f, cfg);
    const six = [0, 1, 2, 3, 4, 5].map((i) => base + 'par' + concurrency + '_' + i + '.jpg');
    l.setPages(six);
    await l.prefetchAround(0, 5);
    eq(f.maxInFlight, Math.min(concurrency, 6), `并发=${concurrency} 时峰值 == ${Math.min(concurrency, 6)}`);
    ok(f.maxInFlight <= concurrency, `并发=${concurrency} 时不超限`);
    eq(l.stats().peakConcurrency, Math.min(concurrency, 6), `并发=${concurrency} 统计峰值一致`);
  }

  // ⑦ 同 URL 去重：两页指向同一张图只发一次请求
  fakeFs.reset();
  const dupFetcher = new FakeFetcher({ delayMs: 3 });
  const dupLoader = new MangaLoader(dupFetcher, new MangaLoaderConfig('/cache/dup', 3));
  dupLoader.setPages([urls[0], urls[0], urls[0]]);
  const dupLoads = await Promise.all([dupLoader.ensurePage(0), dupLoader.ensurePage(1), dupLoader.ensurePage(2)]);
  eq(dupLoads.filter((l) => l.ok).length, 3, '三页都成功');
  eq(dupFetcher.calls.length, 1, '同一 URL 只发一次请求');
  eq(dupLoads.map((l) => l.index), [0, 1, 2], '每页各自带正确 index');

  // ⑧ 缓存路径：哈希稳定、后缀合法、不含路径穿越
  const p1 = loader.cachePathOf(urls[0]);
  eq(p1, loader.cachePathOf(urls[0]), '同一 url 缓存路径稳定');
  ok(p1.startsWith('/cache/ch1/'), '缓存路径在配置目录下');
  ok(/^[0-9a-f]{16}\.jpg$/.test(p1.substring('/cache/ch1/'.length)), '缓存文件名 = md5前16位 + 后缀');
  ok(loader.cachePathOf('https://x.com/a/../../etc/passwd').indexOf('..') < 0, '恶意路径不产生穿越');
  eq(loader.fileNameOf('https://x.com/a.PNG').endsWith('.png'), true, '后缀统一小写');
  eq(loader.fileNameOf('https://x.com/a').endsWith('.jpg'), true, '无后缀用 jpg 兜底');

  // ⑨ 越界页 / 空地址
  eq((await loader.ensurePage(99)).ok, false, '越界页 → ok=false');
  eq((await loader.ensurePage(-1)).ok, false, '负页码 → ok=false');
  ok((await loader.ensurePage(99)).error.length > 0, '越界页带错误描述');
  ok((await loader.ensurePage(-1)).error.length > 0, '负页码带错误描述');

  // ⑩ 写盘失败：ok 仍为 true（字节已在内存里给调用方），但 error 说明原因
  fakeFs.reset();
  const writeFailFetcher = new FakeFetcher({});
  const writeFailLoader = new MangaLoader(writeFailFetcher, new MangaLoaderConfig('/cache/wf', 1));
  writeFailLoader.setPages([urls[0]]);
  fakeFs.failWritePaths.add(writeFailLoader.cachePathOf(urls[0]));
  const wf = await writeFailLoader.ensurePage(0);
  ok(wf.ok, '写盘失败不影响本次可用');
  eq(wf.path, '', '写盘失败时 path 为空串');
  ok(wf.error.indexOf('缓存写入失败') >= 0, '写盘失败给出原因');

  // ⑪ 分页追加
  fakeFs.reset();
  const appendLoader = new MangaLoader(new FakeFetcher({}), new MangaLoaderConfig('/cache/ap', 2));
  appendLoader.setPages([urls[0]]);
  appendLoader.appendPages([urls[1], urls[2]]);
  eq(appendLoader.pageCount, 3, 'appendPages 追加页');
  eq(appendLoader.urlAt(2), urls[2], '追加后地址可取');

  // ⑫ clearCache
  fakeFs.reset();
  const clearFetcher = new FakeFetcher({});
  const clearLoader = new MangaLoader(clearFetcher, new MangaLoaderConfig('/cache/clear', 2));
  clearLoader.setPages([urls[0], urls[1]]);
  await clearLoader.prefetchAround(0, 1);
  const removed = await clearLoader.clearCache();
  eq(removed, 2, 'clearCache 删掉 2 个缓存文件');
  eq(fakeFs.files.size, 0, '缓存目录已空');

  // ⑬ 4xx/5xx 分类
  eq(MangaLoader.isRetriable(0), true, '网络层失败可重试');
  eq(MangaLoader.isRetriable(500), true, '500 可重试');
  eq(MangaLoader.isRetriable(404), false, '404 不重试');
  eq(MangaLoader.isRetriable(429), true, '429 可重试');
  eq(MangaLoader.isRetriable(408), true, '408 可重试');
  eq(MangaLoader.isRetriable(200), false, '200 不需要重试');
  eq(MANGA_DEFAULT_CONCURRENCY, 3, '默认并发 = 3');
}

/* ═══════════ 10. [6] 阅读状态 / 进度换算 ═══════════ */

function suiteReaderState() {
  console.log('[6] 阅读状态 / 进度换算');
  const state = new MangaReaderState(MangaReadMode.SINGLE, MangaReadDirection.RIGHT_TO_LEFT);
  state.setChapter(10, 0);

  eq(state.page, 0, '初始页 0');
  eq(state.total, 10, '总页数');
  eq(state.lastIndex, 9, '末页索引');
  eq(state.displayPageNumber, 1, '显示页码 1 起');
  eq(state.atFirstPage, true, '首页判定');
  eq(state.atLastPage, false, '非末页');

  // 翻页
  eq(state.turnNext().page, 1, 'turnNext → 1');
  eq(state.turnNext().moved, true, 'turnNext moved');
  state.jumpTo(9);
  const over = state.turnNext();
  eq(over.moved, false, '末页再往后 → 没动');
  eq(over.overflow, 1, '溢出示意 1（切下一章）');
  eq(over.page, 9, '溢出时页码不变');
  const under = state.turnPrevious();
  eq(under.moved, true, '末页往前 → 动');
  state.jumpTo(0);
  const under2 = state.turnPrevious();
  eq(under2.overflow, -1, '首页再往前 → 溢出 -1');
  eq(state.page, 0, '首页往前页码不变');

  // 越界定位被 clamp
  state.jumpTo(999);
  eq(state.page, 9, 'jumpTo 上越界被 clamp');
  state.jumpTo(-5);
  eq(state.page, 0, 'jumpTo 负值被 clamp');

  // 方向：RTL 时手指往左滑 = 下一页
  const rtl = new MangaReaderState(MangaReadMode.SINGLE, MangaReadDirection.RIGHT_TO_LEFT);
  rtl.setChapter(10, 3);
  eq(rtl.turnBySwipe(-100).page, 4, 'RTL：手指往左滑 → 下一页');
  eq(rtl.turnBySwipe(100).page, 3, 'RTL：手指往右滑 → 上一页');
  const ltr = new MangaReaderState(MangaReadMode.SINGLE, MangaReadDirection.LEFT_TO_RIGHT);
  ltr.setChapter(10, 3);
  eq(ltr.turnBySwipe(100).page, 4, 'LTR：手指往右滑 → 下一页');
  eq(ltr.turnBySwipe(-100).page, 3, 'LTR：手指往左滑 → 上一页');
  eq(ltr.turnBySwipe(0).moved, false, '零位移不翻页');

  // 单页/双页/滚动模式
  eq(rtl.pagesPerScreen(), 1, '单页模式一屏 1 页');
  eq(rtl.isScrollMode(), false, '单页不是滚动模式');
  const double = new MangaReaderState(MangaReadMode.DOUBLE, MangaReadDirection.RIGHT_TO_LEFT);
  double.setChapter(10, 0);
  eq(double.pagesPerScreen(), 2, '双页模式一屏 2 页');
  eq(double.spread().right, 0, 'RTL 双页：右页是较小索引');
  eq(double.spread().left, 1, 'RTL 双页：左页是较大索引');
  eq(double.spread().visibleCount, 2, '双页 visibleCount=2');
  eq(double.turnNext().page, 2, '双页翻页一次前进 2');
  double.jumpTo(8);
  const dblOver = double.turnNext();
  eq(dblOver.overflow, 1, '双页第 8 页已是最后一屏 → 溢出');
  double.jumpTo(9);
  eq(double.spread().left, -1, '双页末尾只剩一页 → 左侧 -1');
  eq(double.spread().visibleCount, 1, '末尾 visibleCount=1');
  const ltrDouble = new MangaReaderState(MangaReadMode.DOUBLE, MangaReadDirection.LEFT_TO_RIGHT);
  ltrDouble.setChapter(10, 0);
  eq(ltrDouble.spread().left, 0, 'LTR 双页：左页是较小索引');
  eq(ltrDouble.spread().right, 1, 'LTR 双页：右页是较大索引');

  for (const mode of [MangaReadMode.VERTICAL, MangaReadMode.CONTINUOUS]) {
    const scroll = new MangaReaderState(mode, MangaReadDirection.RIGHT_TO_LEFT);
    scroll.setChapter(10, 0);
    eq(scroll.isScrollMode(), true, `模式 ${mode} 是滚动模式`);
    eq(scroll.pagesPerScreen(), 1, `模式 ${mode} 一屏 1 页`);
    eq(scroll.turnNext().page, 1, `模式 ${mode} 逐页前进`);
  }

  // 奇偶侧位
  eq(rtl.pageSideOf(0), 1, 'RTL：第 0 页在右');
  eq(rtl.pageSideOf(1), 0, 'RTL：第 1 页在左');
  eq(ltr.pageSideOf(0), 0, 'LTR：第 0 页在左');

  // 进度换算：往返无损（全部 10 页）
  const prog = new MangaReaderState(MangaReadMode.SINGLE, MangaReadDirection.RIGHT_TO_LEFT);
  prog.setChapter(10, 0);
  let roundTrip = true;
  for (let p = 0; p < 10; p++) {
    prog.jumpTo(p);
    if (prog.fromCharOffset(prog.toCharOffset()) !== p) roundTrip = false;
    if (prog.toCharOffset() !== p * MANGA_CHARS_PER_PAGE) roundTrip = false;
  }
  ok(roundTrip, '页码 ↔ 字符偏移往返无损（10 页全覆盖）');
  prog.setChapter(37, 0);
  roundTrip = true;
  for (let p = 0; p < 37; p++) {
    if (prog.fromCharOffset(p * MANGA_CHARS_PER_PAGE) !== p) roundTrip = false;
  }
  ok(roundTrip, '37 页章节往返无损');

  prog.setChapter(10, 0);
  eq(prog.chapterCharCount(), 10 * MANGA_CHARS_PER_PAGE, '章字符总数 = 页数 * 每页模拟字符');
  eq(prog.progressRatio(), 0, '首页进度 0');
  eq(prog.progressPercent(), 0, '首页百分比 0');
  prog.jumpTo(5);
  eq(prog.progressPercent(), 50, '第 5/10 页 → 50%');
  eq(prog.progressRatio(), 0.5, '第 5/10 页 → 0.5');
  prog.jumpTo(9);
  eq(prog.progressPercent(), 90, '末页 → 90%（page/total 口径）');
  eq(prog.pageFromRatio(0.5), 5, '比例 0.5 → 第 5 页');
  eq(prog.pageFromRatio(1), 9, '比例 1 → 末页（不越界）');
  eq(prog.pageFromRatio(0), 0, '比例 0 → 首页');
  eq(prog.pageFromRatio(-1), 0, '比例负值被 clamp');
  eq(prog.pageFromRatio(2), 9, '比例 >1 被 clamp');
  const snapshot = prog.progress();
  eq(snapshot.page, 9, '进度快照 page');
  eq(snapshot.total, 10, '进度快照 total');
  eq(snapshot.chapterPos, 9 * MANGA_CHARS_PER_PAGE, '进度快照 chapterPos');
  eq(snapshot.ratio, 0.9, '进度快照 ratio');

  // 进度恢复：不同比例反解唯一页
  let restoreOk = true;
  for (let p = 0; p < 10; p++) {
    const restored = new MangaReaderState(MangaReadMode.SINGLE, MangaReadDirection.RIGHT_TO_LEFT);
    restored.setChapter(10, 0);
    restored.restoreFromCharOffset(p * MANGA_CHARS_PER_PAGE + 137); // 页内有偏移也应落到同一页
    if (restored.page !== p) restoreOk = false;
  }
  ok(restoreOk, 'restoreFromCharOffset 页内偏移不影响落页');

  // 空章节全部退化
  const empty = new MangaReaderState();
  empty.setChapter(0, 5);
  eq(empty.page, 0, '空章节 page=0');
  eq(empty.total, 0, '空章节 total=0');
  eq(empty.displayPageNumber, 0, '空章节显示页码 0');
  eq(empty.atLastPage, true, '空章节算末页');
  eq(empty.progressRatio(), 0, '空章节进度 0');
  eq(empty.turnNext().overflow, 1, '空章节往前溢出一致');
  eq(empty.spread().visibleCount, 0, '空章节无跨页');
  eq(empty.chapterCharCount(), 0, '空章节字符数 0');

  // 模式/方向切换
  const switching = new MangaReaderState(MangaReadMode.SINGLE, MangaReadDirection.RIGHT_TO_LEFT);
  switching.setChapter(10, 7);
  switching.setMode(MangaReadMode.DOUBLE);
  eq(switching.mode, MangaReadMode.DOUBLE, 'setMode 生效');
  eq(switching.pagesPerScreen(), 2, '切双页后一屏 2 页');
  switching.setDirection(MangaReadDirection.LEFT_TO_RIGHT);
  eq(switching.direction, MangaReadDirection.LEFT_TO_RIGHT, 'setDirection 生效');
  eq(switching.spread().left, 7, 'LTR 双页左页 = 当前页');

  // setTotal 收缩后页码不越界
  switching.setTotal(3);
  eq(switching.page, 2, 'setTotal 收缩后当前页被 clamp');
}

/* ═══════════ 11. [7] 本地目录分组 ═══════════ */

async function suiteLocalScanner() {
  console.log('[7] 本地目录分组 / 扫描');

  // ① 纯函数分组：自然序 + 子目录成章
  const paths = [
    'ch10/3.jpg', 'ch10/2.jpg', 'ch10/1.jpg',
    'ch2/1.jpg', 'ch2/2.jpg',
    'cover.jpg',
  ];
  const chapters = LocalMangaScanner.groupPagesIntoChapters('/manga/book1', 'book1', paths);
  // 章序 = 该章第一页在「全量路径自然序」里的位置（与 legado groupLocalMangaPages 同口径）。
  // 'cover.jpg' 排在 'ch2/…' 之后（'c'+'h' < 'c'+'o'），所以根散图这一章排最后。
  eq(chapters.map((c) => c.title), ['ch2', 'ch10', 'book1'], '章序 = 首章首页的自然序');
  eq(chapters[0].pages.map((p) => p.name), ['1.jpg', '2.jpg'], 'ch2 页序');
  eq(chapters[1].pages.map((p) => p.name), ['1.jpg', '2.jpg', '3.jpg'], 'ch10 页序');
  eq(chapters[2].pages.map((p) => p.name), ['cover.jpg'], '根散图自成一章（标题 = 书名）');
  eq(chapters.map((c) => c.index), [0, 1, 2], '章序号连续');
  eq(chapters[0].pages[0].path, '/manga/book1/ch2/1.jpg', '页绝对路径 = root + 相对路径');
  eq(chapters[0].pages[0].relativePath, 'ch2/1.jpg', '页相对路径保留');

  // ② page2 < page10（任务重点）
  const pageSet = ['page10.jpg', 'page2.jpg', 'page1.jpg', 'page20.jpg', 'page3.jpg'];
  const flat = LocalMangaScanner.groupPagesIntoChapters('/m', 'book', pageSet);
  eq(flat.length, 1, '根目录散图 → 1 章');
  eq(flat[0].pages.map((p) => p.name),
    ['page1.jpg', 'page2.jpg', 'page3.jpg', 'page10.jpg', 'page20.jpg'],
    '页序 = 自然序（page2 在 page10 前）');

  // ③ 多层：章内页序与章序都用自然序，且页序不错乱
  const deep = [
    'vol10/ch1/2.png', 'vol10/ch1/1.png',
    'vol2/ch1/1.png', 'vol2/ch1/10.png', 'vol2/ch1/2.png',
  ];
  const deepChapters = LocalMangaScanner.groupPagesIntoChapters('/m', 'book', deep);
  eq(deepChapters.map((c) => c.title), ['vol2/ch1', 'vol10/ch1'], '多级章序自然排序');
  eq(deepChapters[0].pages.map((p) => p.name), ['1.png', '2.png', '10.png'], '章内页序自然排序');
  eq(deepChapters[1].pages.map((p) => p.name), ['1.png', '2.png'], '第二章页序');

  // ④ 非图片项被过滤；顺序与输入顺序无关
  const mixed = ['a.txt', 'ch1/1.jpg', 'ch1/2.jpg', 'readme.md', 'ch1/10.jpg'];
  const mixedChapters = LocalMangaScanner.groupPagesIntoChapters('/m', 'book', mixed);
  eq(mixedChapters.length, 1, '非图片项被过滤（只剩 ch1 一章）');
  eq(mixedChapters[0].pages.length, 3, '3 张图');
  eq(LocalMangaScanner.groupPagesIntoChapters('/m', 'book', mixed.slice(0).reverse())[0].pages.map((p) => p.name),
    mixedChapters[0].pages.map((p) => p.name), '分组结果与输入顺序无关');

  // ⑤ 空输入
  eq(LocalMangaScanner.groupPagesIntoChapters('/m', 'book', []), [], '空列表 → 空章');
  eq(LocalMangaScanner.groupPagesIntoChapters('/m', 'book', ['a.txt']), [], '只有非图片 → 空章');

  // ⑥ 后缀判定
  ok(LocalMangaScanner.isMangaImagePath('a.JPG'), '后缀大小写不敏感');
  ok(!LocalMangaScanner.isMangaImagePath('a.txt'), 'txt 不是图片');
  ok(!LocalMangaScanner.isMangaImagePath('noext'), '无后缀不是图片');
  eq(LocalMangaScanner.extensionOf('a/b/c.PNG'), 'png', 'extensionOf 小写');
  eq(LocalMangaScanner.chapterTitleOf('book', 'ch1/a.jpg'), 'ch1', 'chapterTitleOf 取父目录');
  eq(LocalMangaScanner.chapterTitleOf('book', 'a.jpg'), 'book', 'chapterTitleOf 根散图用书名');
  eq(LocalMangaScanner.normalizeRelativePath('\\ch1\\a.jpg'), 'ch1/a.jpg', '反斜杠归一化');
  eq(LocalMangaScanner.depthOf('a/b/c.jpg'), 2, 'depthOf');

  // ⑦ 封面选择：cover.* 优先（层数最浅），否则自然序第一页
  eq(LocalMangaScanner.pickCoverPathFrom(['ch1/1.jpg', 'ch1/cover.png', 'cover.jpg']), 'cover.jpg',
    '封面：层数最浅的 cover.*');
  eq(LocalMangaScanner.pickCoverPathFrom(['ch1/1.jpg', 'ch1/2.jpg']), 'ch1/1.jpg',
    '封面：没有 cover 时用自然序第一页');
  eq(LocalMangaScanner.pickCoverPathFrom(['page10.jpg', 'page2.jpg']), 'page2.jpg',
    '封面兜底也是自然序（page2 而非 page10）');
  eq(LocalMangaScanner.pickCoverPathFrom([]), '', '无页 → 空封面');
  eq(LocalMangaScanner.pickCoverPath(deepChapters), 'vol2/ch1/1.png', 'pickCoverPath 走章列表');
  ok(LocalMangaScanner.isCoverName('ch1/Cover.JPG'), 'isCoverName 大小写不敏感');
  ok(!LocalMangaScanner.isCoverName('ch1/cover2.jpg'), 'isCoverName 拒绝 cover2');

  // ⑧ 真扫描（FakeFileUtils 提供目录树）
  fakeFs.reset();
  const root = '/manga/MyBook';
  const layout = {
    'MyBook/cover.jpg': [0],
    'MyBook/1.jpg': [1],
    'MyBook/2.jpg': [2],
    'MyBook/ch2/1.jpg': [3],
    'MyBook/ch2/2.jpg': [4],
    'MyBook/ch10/1.jpg': [5],
    'MyBook/ch10/10.jpg': [6],
    'MyBook/ch10/2.jpg': [7],
    'MyBook/.hidden/1.jpg': [8],
    'MyBook/notes.txt': [9],
  };
  fakeFs.dirs.add(root);
  for (const rel of Object.keys(layout)) {
    const full = '/manga/' + rel;
    fakeFs.files.set(full, new Uint8Array(layout[rel]));
    // 建出所有父目录
    let dir = full.substring(0, full.lastIndexOf('/'));
    while (dir.length > 1) {
      fakeFs.dirs.add(dir);
      dir = dir.substring(0, dir.lastIndexOf('/'));
    }
  }

  const result = await LocalMangaScanner.scanDirectory(root, 'MyBook');
  eq(result.error, '', '扫描无错误');
  eq(result.chapters.map((c) => c.title), ['MyBook', 'ch2', 'ch10'], '扫描章序（根 → ch2 → ch10）');
  eq(result.pageCount(), 8, '扫描总页数（hidden 与 txt 被排除）');
  eq(result.chapters[0].pages.map((p) => p.name), ['1.jpg', '2.jpg', 'cover.jpg'],
    '根章页序（自然序，cover 不是第一页但会被选成封面）');
  eq(result.chapters[2].pages.map((p) => p.name), ['1.jpg', '2.jpg', '10.jpg'],
    'ch10 页序自然排序（1,2,10 而非 1,10,2）');
  eq(LocalMangaScanner.pickCoverPath(result.chapters), 'cover.jpg', '扫描结果封面 = cover.jpg');
  eq(result.pagesOf(1).length, 2, 'pagesOf 取章页');
  eq(result.pagesOf(99), [], 'pagesOf 越界返回空');
  eq(result.chapterTitles(), ['MyBook', 'ch2', 'ch10'], 'chapterTitles');
  ok(!result.isEmpty(), '非空结果');
  ok(result.chapters.every((c) => c.pages.every((p) => p.path.startsWith(root))),
    '所有页路径都在根目录下');

  // ⑨ 隐藏目录开关
  const withHidden = await LocalMangaScanner.scanDirectory(root, 'MyBook', {
    maxDepth: 8, includeHidden: true,
  });
  eq(withHidden.pageCount(), 9, 'includeHidden=true 时多一页');

  // ⑩ 空目录 / 不存在的目录
  fakeFs.reset();
  fakeFs.dirs.add('/empty');
  const emptyResult = await LocalMangaScanner.scanDirectory('/empty', 'x');
  ok(emptyResult.error.length > 0, '空目录给出错误描述');
  ok(emptyResult.isEmpty(), '空目录 isEmpty');
  const missing = await LocalMangaScanner.scanDirectory('/nope', 'x');
  ok(missing.error.indexOf('不存在') >= 0, '目录不存在给出错误描述');
  const blank = await LocalMangaScanner.scanDirectory('', 'x');
  eq(blank.error, '漫画目录为空', '空路径直接报错');

  // ⑪ 深度上限（环形/超深结构不会无限递归）
  fakeFs.reset();
  fakeFs.dirs.add('/deep');
  let cur = '/deep';
  for (let i = 0; i < 12; i++) {
    cur = cur + '/d' + i;
    fakeFs.dirs.add(cur);
  }
  fakeFs.files.set(cur + '/1.jpg', new Uint8Array([1]));
  const capped = await LocalMangaScanner.scanDirectory('/deep', 'deep', { maxDepth: 3, includeHidden: false });
  ok(capped.isEmpty(), '超过 maxDepth 的图片不会被收到');
  const uncapped = await LocalMangaScanner.scanDirectory('/deep', 'deep', { maxDepth: 20, includeHidden: false });
  eq(uncapped.pageCount(), 1, '放深度限制后能收到');
}

/* ═══════════ 12. 主流程 ═══════════ */

async function main() {
  console.log('═══ comic/ 核心逻辑断言 ═══\n');
  suiteNaturalSort();
  suiteResolveUrl();
  suitePageOrder();
  suitePrefetchWindow();
  await suiteLoaderFailureIsolation();
  suiteReaderState();
  await suiteLocalScanner();

  console.log('');
  console.log(`═════ ${pass} 通过 / ${fail} 失败 ═════`);
  if (fail > 0) {
    console.log('失败项：');
    for (const f of failures) console.log('  · ' + f);
    process.exit(1);
  }
  console.log('✓ comic/ 核心逻辑全部通过');
}

main().catch((e) => {
  console.error('测试自身异常: ' + (e && e.stack ? e.stack : e));
  process.exit(2);
});
