/**
 * book/LocalBookLoader 断言测试 —— ohos-typescript 转译后真跑（含真实文件 IO 整链）
 *
 * 运行：node test/local_book_loader_test.js
 *
 * 覆盖：
 *   [1] detectKind：扩展名映射、大小写、URL query/锚点剥离、无扩展名、未知格式
 *   [2] kindLabel / isSupported
 *   [3] TXT 整链：合成多章 txt → loadToc（真跑 TxtParser）→ loadContent 字节区间回读
 *   [4] Markdown 整链：合成 md → loadToc → loadContent
 *   [5] 未知格式：loadToc 不抛异常 error 非空；loadContent 抛 LocalBookLoadError
 *   [6] LocalBookTocResult 默认值（未解析时字段形态）
 *
 * 设计：@kit.CoreFileKit 的 fileIo 用 Node fs 真实现（open/read/close/OpenMode），
 * TXT 与 Markdown 的整链跑的是真实文件读写（/tmp 下合成书），不是绕过 IO 的假链路。
 * EPUB/MOBI/PDF/UMD 整链涉及 zip/PDB 容器合成，已有各自解析器测试覆盖，此处不重复。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const os = require('os');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 1. 迷你模块加载器 ═══════════ */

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

/* ═══════════ 2. 真机依赖 stub（fileIo = Node fs 真实现） ═══════════ */

/** Node fs 包装的 fileIo：open 返回 {fd}，read(fd, buffer, options) 按 offset/length 读 */
const fileIoReal = {
  OpenMode: { READ_ONLY: 0, READ_WRITE: 1, WRITE_ONLY: 2 },
  async open(filePath, mode) {
    const flags = mode === 2 ? 'w' : 'r';
    const fd = fs.openSync(filePath, flags);
    return { fd: fd, path: filePath };
  },
  async read(fd, buffer, options) {
    // 调用方可能传 ArrayBuffer（ohos fileIo 口径）或 TypedArray；Node readSync 只收 TypedArray
    const u8 = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
    // ohos ReadOptions.offset = 文件内读取位置（不是 buffer 内偏移！）；position 同义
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
    try {
      fs.accessSync(p);
      return true;
    } catch (e) {
      return false;
    }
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
      TextDecoder: {
        // ohos 口径 util.TextDecoder.create({ encoding }) → 实例 decodeWithStream/decodeToString
        create(opts) {
          const enc = opts && opts.encoding ? opts.encoding : 'utf-8';
          return {
            decodeWithStream(u8) {
              try { return Buffer.from(u8).toString(enc); } catch (e) { return Buffer.from(u8).toString('utf8'); }
            },
            decodeToString(u8) {
              try { return Buffer.from(u8).toString(enc); } catch (e) { return Buffer.from(u8).toString('utf8'); }
            },
          };
        },
      },
    },
  },
  '@kit.AbilityKit': { common: {} },
  '@kit.CryptoArchitectureKit': { cryptoFramework: {} },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.NetworkKit': { http: { createHttp: () => ({ request: async () => ({ responseCode: 200, result: new ArrayBuffer(0) }), destroy() {} }) } },
  '@kit.BasicServicesKit': { BusinessError: class BusinessError extends Error {} },
  // CbzParser 用 `import fs from '@ohos.file.fs'`（default 导出），与 @kit.CoreFileKit 同一套实现
  '@ohos.file.fs': Object.assign({}, fileIoReal, { default: fileIoReal }),
  // PdfRenderService 只在方法体里用这两者，导入期不执行，给空对象即可
  '@kit.PDFKit': { pdfService: {} },
  '@kit.ImageKit': { image: {} },
};

/* ═══════════ 3. 断言框架 ═══════════ */

let passed = 0;
let failed = 0;
const failures = [];

function ok(cond, label) {
  if (cond) {
    passed++;
  } else {
    failed++;
    failures.push(label);
  }
}

function eq(actual, expected, label) {
  const a = JSON.stringify(actual);
  const b = JSON.stringify(expected);
  if (a === b) {
    passed++;
  } else {
    failed++;
    failures.push(`${label}: 期望 ${b} 实得 ${a}`);
  }
}

/* ═══════════ 4. 被测模块 ═══════════ */

const { LocalBookLoader, LocalBookKind, LocalBookTocResult, LocalBookLoadError } =
  loadEts(path.join(ETS, 'book/LocalBookLoader.ets'));
const { Book } = loadEts(path.join(ETS, 'core/Book.ets'));
const { BookChapter } = loadEts(path.join(ETS, 'core/BookChapter.ets'));

/* ═══════════ [1] detectKind ═══════════ */

function testDetectKind() {
  eq(LocalBookLoader.detectKind('/books/novel.txt'), LocalBookKind.TXT, 'txt → TXT');
  eq(LocalBookLoader.detectKind('/books/BOOK.TXT'), LocalBookKind.TXT, 'TXT 大写 → TXT');
  eq(LocalBookLoader.detectKind('/books/book.epub'), LocalBookKind.EPUB, 'epub → EPUB');
  eq(LocalBookLoader.detectKind('/books/book.mobi'), LocalBookKind.MOBI, 'mobi → MOBI');
  eq(LocalBookLoader.detectKind('/books/book.prc'), LocalBookKind.MOBI, 'prc → MOBI');
  eq(LocalBookLoader.detectKind('/books/book.azw3'), LocalBookKind.MOBI, 'azw3 → MOBI');
  eq(LocalBookLoader.detectKind('/books/doc.pdf'), LocalBookKind.PDF, 'pdf → PDF');
  eq(LocalBookLoader.detectKind('/books/book.umd'), LocalBookKind.UMD, 'umd → UMD');
  eq(LocalBookLoader.detectKind('/notes/a.md'), LocalBookKind.MARKDOWN, 'md → MARKDOWN');
  eq(LocalBookLoader.detectKind('/notes/a.markdown'), LocalBookKind.MARKDOWN, 'markdown → MARKDOWN');
  eq(LocalBookLoader.detectKind('/books/x.txt?st=abc&v=2'), LocalBookKind.TXT, 'URL query 剥离');
  eq(LocalBookLoader.detectKind('/books/x.epub#toc'), LocalBookKind.EPUB, '锚点剥离');
  eq(LocalBookLoader.detectKind('/books/noext'), LocalBookKind.UNKNOWN, '无扩展名 → UNKNOWN');
  eq(LocalBookLoader.detectKind('/books/x.exe'), LocalBookKind.UNKNOWN, '无关扩展名 → UNKNOWN');
  eq(LocalBookLoader.detectKind('/books/x.rar'), LocalBookKind.UNKNOWN, 'rar → UNKNOWN（一期不支持）');
}

/* ═══════════ [2] kindLabel / isSupported ═══════════ */

function testKindMeta() {
  eq(LocalBookLoader.kindLabel(LocalBookKind.TXT), 'TXT 文本', 'TXT 标签');
  eq(LocalBookLoader.kindLabel(LocalBookKind.EPUB), 'EPUB 电子书', 'EPUB 标签');
  eq(LocalBookLoader.kindLabel(LocalBookKind.MARKDOWN), 'Markdown 文档', 'MD 标签');
  eq(LocalBookLoader.kindLabel(LocalBookKind.UNKNOWN), '未知格式', 'UNKNOWN 标签');
  ok(LocalBookLoader.isSupported('/a/b.txt') === true, 'isSupported txt');
  ok(LocalBookLoader.isSupported('/a/b.abc') === false, 'isSupported 未知');
}

/* ═══════════ [3] TXT 整链 ═══════════ */

const TXT_CHAPTER_BODY = '这一章的正文段落讲述故事的发展经过，人物在情节里推进，背景细节逐步展开，让文本体量达到足够长度以满足章节间隔阈值的要求。'.repeat(30);

const TXT_BOOK = [
  '书名测试：整链加载器',
  '',
  '第一章 开端',
  TXT_CHAPTER_BODY,
  '',
  '第二章 转折',
  TXT_CHAPTER_BODY,
  '',
  '第三章 结局',
  TXT_CHAPTER_BODY,
].join('\n');

async function testTxtPipeline() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lbl-txt-'));
  const txtPath = path.join(dir, 'novel.txt');
  fs.writeFileSync(txtPath, TXT_BOOK, 'utf8');

  const toc = await LocalBookLoader.loadToc(txtPath);
  eq(toc.kind, LocalBookKind.TXT, 'TXT loadToc kind');
  eq(toc.error, '', 'TXT loadToc 无错误');
  if (toc.error.length > 0 || toc.chapters.length !== 3) {
    console.log('  [诊断] TXT warnings:', JSON.stringify(toc.warnings), 'chapters:', toc.chapters.length,
      'chapters[0]:', toc.chapters[0] ? `${toc.chapters[0].title}(${toc.chapters[0].start}-${toc.chapters[0].end})` : '无');
  }
  ok(toc.chapters.length >= 3, `TXT 目录章节数 ≥3（实得 ${toc.chapters.length}）`);
  ok(toc.charset.length > 0, 'TXT 探测出字符集');
  const first = toc.chapters.find((c) => c.title.indexOf('第一章') >= 0);
  const last = toc.chapters[toc.chapters.length - 1];
  ok(first !== undefined, 'TXT「第一章」章存在');
  if (first === undefined) {
    return;
  }
  ok(first.start >= 0 && first.end > first.start, 'TXT 章节字节区间语义（end > start）');

  const book = new Book();
  book.bookUrl = txtPath;
  book.charset = toc.charset;
  const content = await LocalBookLoader.loadContent(book, first);
  // 章节区间只覆盖正文（标题行在 start 之前），查正文特征句
  ok(content.indexOf('这一章的正文段落') >= 0, `TXT 第一章正文（实得 ${content.length} 字符）`);
  ok(content.indexOf('第二章') < 0, 'TXT 第一章不串第二章正文');

  const lastContent = await LocalBookLoader.loadContent(book, last);
  ok(lastContent.indexOf('结局') >= 0 || lastContent.indexOf(TXT_CHAPTER_BODY.slice(0, 20)) >= 0,
    `TXT 最后一章正文正确（实得 ${lastContent.length} 字符）`);

  fs.rmSync(dir, { recursive: true, force: true });
}

/* ═══════════ [4] Markdown 整链 ═══════════ */

const MD_BOOK = [
  '# 主标题',
  '',
  '导语部分，作为书籍简介。',
  '',
  '## 第一节',
  '',
  '第一节的内容段落。',
  '',
  '## 第二节',
  '',
  '第二节的内容段落，验证章节切分。',
].join('\n');

async function testMarkdownPipeline() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lbl-md-'));
  const mdPath = path.join(dir, 'notes.md');
  fs.writeFileSync(mdPath, MD_BOOK, 'utf8');

  const toc = await LocalBookLoader.loadToc(mdPath);
  eq(toc.kind, LocalBookKind.MARKDOWN, 'MD loadToc kind');
  eq(toc.error, '', 'MD loadToc 无错误');
  if (toc.error.length > 0) {
    console.log('  [诊断] MD error:', toc.error, 'warnings:', JSON.stringify(toc.warnings));
  }
  ok(toc.chapters.length >= 2, `MD 目录章节数 ≥2（实得 ${toc.chapters.length}）`);

  const book = new Book();
  book.bookUrl = mdPath;
  const first = toc.chapters.find((c) => c.title.indexOf('第一节') >= 0);
  ok(first !== undefined, 'MD「第一节」章存在');
  if (first === undefined) {
    return;
  }
  const content = await LocalBookLoader.loadContent(book, first);
  if (content.indexOf('第一节的内容段落') < 0) {
    console.log('  [诊断] MD 第一章内容实得:', JSON.stringify(content));
  }
  ok(content.indexOf('第一节的内容段落') >= 0, `MD 第一章正文（实得 ${content.length} 字符）`);
  ok(content.indexOf('第二节的内容段落') < 0, 'MD 第一章不串第二章');

  fs.rmSync(dir, { recursive: true, force: true });
}

/* ═══════════ [5] 未知格式 ═══════════ */

async function testUnknown() {
  const toc = await LocalBookLoader.loadToc('/books/mystery.xyz');
  eq(toc.kind, LocalBookKind.UNKNOWN, 'loadToc UNKNOWN kind');
  ok(toc.error.length > 0, 'loadToc UNKNOWN error 非空');
  ok(toc.chapters.length === 0, 'loadToc UNKNOWN 无章节');

  const book = new Book();
  book.bookUrl = '/books/mystery.xyz';
  let thrown = null;
  try {
    await LocalBookLoader.loadContent(book, new BookChapter('任意'));
  } catch (e) {
    thrown = e;
  }
  ok(thrown !== null, 'loadContent UNKNOWN 抛异常');
  ok(thrown !== null && thrown instanceof LocalBookLoadError, '抛的是 LocalBookLoadError');
  ok(thrown !== null && thrown.kind === LocalBookKind.UNKNOWN, '错误带 kind');
}

/* ═══════════ [6] LocalBookTocResult 默认值 ═══════════ */

function testTocResultDefaults() {
  const r = new LocalBookTocResult();
  eq(r.kind, LocalBookKind.UNKNOWN, '默认 kind');
  eq(r.chapters.length, 0, '默认 chapters 空');
  eq(r.title, '', '默认 title 空');
  eq(r.author, '', '默认 author 空');
  eq(r.charset, '', '默认 charset 空');
  eq(r.coverPath, '', '默认 coverPath 空');
  eq(r.error, '', '默认 error 空');
  ok(Array.isArray(r.warnings), 'warnings 是数组');
}

/* ═══════════ 运行 ═══════════ */

(async () => {
  testDetectKind();
  testKindMeta();
  testTocResultDefaults();
  await testTxtPipeline();
  await testMarkdownPipeline();
  await testUnknown();

  console.log(`✓ 通过 ${passed} / 失败 ${failed}`);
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
