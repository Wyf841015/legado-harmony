/**
 * TxtParser 超长章拆分测试（P0 大文件卡死修复）
 *
 * 语义：**一个 10MB 的超长章**（不是 20 个 512KB 的章）被拆成 20 个 ~512KB 子章，
 * 切点落在换行边界，子章首尾相接不丢字节。
 *
 * 为什么不再依赖外部文件：原版读 `/vol2/1000/DevEco/10mb-test.txt`，换机器就没有，
 * 于是 `process.exit(0)` 且不打印汇总 → 全量基线里永远是 UNPARSED（假失败）。
 * 现在自己合成 10MB 文本（无「第N章」标题 → 全书一章），并**真跑** TxtParser.parseFile，
 * 不再把 splitLongChapters 的算法在测试里抄一遍（抄一遍等于自证，实现坏了也会绿）。
 */
'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const ts = require(ROOT + '/.compiler/node_modules/ohos-typescript');
const ETS = path.join(ROOT, 'entry/src/main/ets');

/* ═══════════ 1. 迷你模块加载器 ═══════════ */

const cache = new Map();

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

function resolveEts(fromFile, spec) {
  if (!spec.startsWith('.')) {
    return null;
  }
  const abs = path.resolve(path.dirname(fromFile), spec);
  return abs.endsWith('.ets') ? abs : abs + '.ets';
}

/** fileIo = Node fs 真实现：这条链路测的就是真文件读写，不能塞空壳 */
const fileIoReal = {
  OpenMode: { READ_ONLY: 0, READ_WRITE: 1, WRITE_ONLY: 2 },
  async open(p, mode) {
    const fd = fs.openSync(p, mode === 2 ? 'w' : 'r');
    return { fd: fd, path: p };
  },
  async read(fd, buffer, options) {
    const u8 = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
    const filePos = options && options.offset !== undefined
      ? options.offset
      : (options && options.position !== undefined ? options.position : null);
    const length = options && options.length ? options.length : u8.length;
    return fs.readSync(fd, u8, 0, length, filePos);
  },
  async close(file) { fs.closeSync(file.fd); },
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
  '@ohos.file.fs': Object.assign({}, fileIoReal, { default: fileIoReal }),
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
  '@kit.AbilityKit': { common: {} },
  '@kit.CryptoArchitectureKit': { cryptoFramework: {} },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.NetworkKit': { http: {} },
  '@kit.BasicServicesKit': { BusinessError: class BusinessError extends Error {} },
  '@kit.PDFKit': { pdfService: {} },
  '@kit.ImageKit': { image: {} },
  '@kit.ArkUI': {},
};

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

/* ═══════════ 2. 断言框架 ═══════════ */

let pass = 0, fail = 0;

function ok(name, cond, extra) {
  if (cond) {
    pass++;
    console.log('  ✓ ' + name);
  } else {
    fail++;
    console.log('  ✗ ' + name + (extra === undefined ? '' : ' → ' + extra));
  }
}

/* ═══════════ 3. 合成 10MB 单章 txt ═══════════ */

const TARGET = 512 * 1024;
const MIN = 1024 * 1024;
const TOTAL = 10 * 1024 * 1024;
const LINE = '这是一段用来撑大章节的正文，不含任何章节标题特征，用来验证超长单章会被自动拆分。\n';
const LINE_BYTES = Buffer.byteLength(LINE, 'utf8');

const work = fs.mkdtempSync(path.join(os.tmpdir(), 'txtsplit-')).replace(/\\/g, '/');

function writeBigBook(file, bytes) {
  const fd = fs.openSync(file, 'w');
  const chunkLines = Math.ceil((1 << 20) / LINE_BYTES);
  const chunk = Buffer.from(LINE.repeat(chunkLines), 'utf8');
  let written = 0;
  while (written < bytes) {
    const remain = bytes - written;
    let want = Math.min(chunk.length, remain);
    if (want < chunk.length) {
      // 收尾：退到最后一个整行，保证文件以 \n 结束
      let cut = want;
      while (cut > 0 && chunk[cut - 1] !== 0x0A) {
        cut--;
      }
      want = cut > 0 ? cut : want;
    }
    fs.writeSync(fd, chunk, 0, want);
    written += want;
  }
  fs.closeSync(fd);
}

const bigPath = path.join(work, 'one-huge-chapter.txt');
writeBigBook(bigPath, TOTAL);
const size = fs.statSync(bigPath).size;

const smallPath = path.join(work, 'small.txt');
writeBigBook(smallPath, 100 * 1024);
const smallSize = fs.statSync(smallPath).size;

/* ═══════════ 4. 跑真实解析 ═══════════ */

const { TxtParser } = loadEts(path.join(ETS, 'book/TxtParser.ets'));

async function main() {
  console.log('== 0. 合成样本 ==');
  ok('10MB 单章样本就位', size >= 9 * 1024 * 1024 && size <= TOTAL, size);
  ok('样本里没有任何「第N章」标题',
    (fs.readFileSync(bigPath, 'utf8').match(/^第\d+章 /gm) || []).length === 0);

  const opts = TxtParser.defaultOptions();
  opts.bookUrl = work + '/one-huge-chapter.txt';
  opts.bookName = '超长单章';
  const r = await TxtParser.parseFile(bigPath, opts);

  console.log('== 1. 拆章触发条件 ==');
  ok('10MB 文件超过 1MB 阈值', size > MIN);
  ok('没有目录规则命中（全书一章 → 才会走到拆章）', r.usedRule === '', r.usedRule);
  ok('拆成 20 个子章', r.chapters.length === 20, r.chapters.length);
  ok('有「已自动拆成 20 段」的告警', r.warnings.some((w) => w.indexOf('已自动拆成 20 段') >= 0),
    r.warnings.join(' | '));
  ok('totalLength == 文件字节数', r.totalLength === size, `${r.totalLength} vs ${size}`);

  console.log('== 2. 子章大小 ≈ 512KB 且首尾相接 ==');
  let contiguous = true;
  let cursor = 0;
  const sizes = [];
  for (const ch of r.chapters) {
    sizes.push(ch.end - ch.start);
    if (ch.start !== cursor || ch.end <= ch.start) {
      contiguous = false;
    }
    cursor = ch.end;
  }
  ok('首章从 0 开始、末章到文件尾、中间无缝无重叠', contiguous && cursor === size, `cursor=${cursor}`);
  const maxDev = Math.max.apply(null, sizes.map((s) => Math.abs(s - TARGET) / TARGET));
  ok('每子章约 512KB（偏差 < 5%）', maxDev < 0.05, `最大偏差 ${(maxDev * 100).toFixed(2)}%`);
  ok('子章标题带 (i/20) 序号',
    r.chapters[0].title.indexOf('（1/20）') >= 0 && r.chapters[19].title.indexOf('（20/20）') >= 0,
    r.chapters[0].title + ' / ' + r.chapters[19].title);
  ok('章节序号重排为 0..19', r.chapters.every((ch, i) => ch.index === i));

  console.log('== 3. 切点落在换行边界（UTF-8 不切半字符） ==');
  const fd = fs.openSync(bigPath, 'r');
  let aligned = true;
  const badAt = [];
  for (let i = 1; i < r.chapters.length; i++) {
    const at = r.chapters[i].start;
    const prev = Buffer.alloc(1);
    fs.readSync(fd, prev, 0, 1, at - 1);
    if (prev[0] !== 0x0A) {
      aligned = false;
      badAt.push(at);
    }
  }
  fs.closeSync(fd);
  ok('全部 19 个切点都在行首', aligned, badAt.slice(0, 5).join(','));

  console.log('== 4. 子章正文可回读 ==');
  const first = await TxtParser.readChapterContent(bigPath, r.charset, r.chapters[0]);
  ok('首章正文非空', first.length > 0, first.length);
  ok('首章正文没有把标题行混进去', first.indexOf('（1/20）') < 0);

  console.log('== 5. 小文件不拆 ==');
  const so = TxtParser.defaultOptions();
  so.bookUrl = work + '/small.txt';
  so.bookName = '小样本';
  const rs = await TxtParser.parseFile(smallPath, so);
  ok('100KB 文件保持一章', rs.chapters.length === 1, rs.chapters.length);
  ok('100KB 文件覆盖全篇', rs.chapters[0].start === 0 && rs.chapters[0].end === smallSize);

  fs.rmSync(work, { recursive: true, force: true });

  console.log('== 6. CRLF 文本的目录规则选择 ==');
  const crlfPath = path.join(work, 'crlf.txt');
  fs.mkdirSync(work, { recursive: true });
  const filler = '文本正文内容，用来拉开章节之间的距离。'.repeat(80);
  const crlfBody = ['第一章 祖师问道', filler, '第二章 八戒战妖', filler,
    '第三章 角色对白', '这一段是第三章的正文。'].join('\r\n') + '\r\n';
  fs.writeFileSync(crlfPath, crlfBody, 'utf8');
  const co = TxtParser.defaultOptions();
  co.bookUrl = crlfPath;
  co.bookName = 'CRLF样本';
  const rc = await TxtParser.parseFile(crlfPath, co);
  ok('CRLF 样本命中内置目录规则', rc.usedRule.length > 0, rc.usedRule);
  ok('CRLF 样本解析出 3 章正文', rc.chapters.length === 3, rc.chapters.length);
  ok('CRLF 样本章节标题正确',
    rc.chapters.map((c) => c.title).join('|') === '第一章 祖师问道|第二章 八戒战妖|第三章 角色对白',
    rc.chapters.map((c) => c.title).join('|'));

  fs.rmSync(work, { recursive: true, force: true });
  console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
  if (fail > 0) {
    process.exit(1);
  }
}

main().catch((err) => {
  console.log('\n测试脚本自身异常: ' + (err && err.stack ? err.stack : err));
  process.exit(2);
});
