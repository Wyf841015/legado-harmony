/**
 * 本地书解析器（PDF / UMD / Markdown）的 Node 转译验证 —— 构建脚本
 *
 * 沿用 tools/reader-verify 的办法：
 *   ① 用 .compiler 里的 ohos-typescript 把**真实**的 .ets 转成 CJS；
 *   ② 把平台边界（文件 IO、zlib、crypto、TextEncoder/Decoder）换成同名的假模块，
 *      假模块直接转调 Node 自带的 fs / zlib / crypto / Buffer；
 *   ③ node test.js 跑断言，夹具是 fixtures/ 下的真文件（make-fixtures.py 生成 + 本机真实 PDF）。
 *
 * 这样：分块扫描、章节切分、Markdown 双通道渲染、UMD 段解析、PDF xref/CMap/内容流抽文本
 * 全部是**真代码在跑**，只有平台 API 是假的。
 *
 *   node tools/book-parser-verify/build.js && node tools/book-parser-verify/test.js
 */
const fs = require('fs');
const path = require('path');

const PROJECT = path.resolve(__dirname, '..', '..');
const SRC = path.join(PROJECT, 'entry', 'src', 'main', 'ets');
const OUT = path.join(__dirname, 'out');
const ts = require(path.join(PROJECT, '.compiler', 'node_modules', 'ohos-typescript'));

/** 参与验证的源文件（其余一律用假模块顶替） */
const REAL_FILES = [
  'book/MarkdownParser.ets',
  'book/UmdParser.ets',
  'book/PdfParser.ets',
  'core/BookChapter.ets',
  'core/BaseBook.ets',
  'utils/CjkConvert.ets',
  'utils/Codec.ets',
  'utils/StringUtils.ets'
];

/** 平台假模块：放 out/node_modules/<包名>/index.js，node 的解析器自己会找到 */
const PLATFORM_SHIMS = {
  '@kit.CoreFileKit': `
const fs = require('fs');
class File {
  constructor(fd, p) { this.fd = fd; this.path = p; }
}
module.exports = {
  fileIo: {
    OpenMode: { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2, TRUNC: 3 },
    async open(p) { return new File(fs.openSync(p, 'r'), p); },
    async read(fd, buffer, options) {
      // 与 @ohos.file.fs 一致：buffer 是 ArrayBuffer，options = { offset, length }
      const view = Buffer.from(buffer);
      const want = options && options.length ? options.length : view.length;
      const pos = options && options.offset ? options.offset : 0;
      const n = fs.readSync(fd, view, 0, Math.min(want, view.length), pos);
      return n;
    },
    async readSync(fd, buffer, options) {
      const view = Buffer.from(buffer);
      const want = options && options.length ? options.length : view.length;
      const pos = options && options.offset ? options.offset : 0;
      return fs.readSync(fd, view, 0, Math.min(want, view.length), pos);
    },
    async close(file) { try { fs.closeSync(file.fd); } catch (e) {} },
    async stat(p) {
      const st = fs.statSync(p);
      return {
        size: st.size,
        mtime: Math.floor(st.mtimeMs / 1000),
        isDirectory() { return st.isDirectory(); },
        isFile() { return st.isFile(); }
      };
    },
    async access(p) { try { fs.accessSync(p); return true; } catch (e) { return false; } },
    async mkdir(p, r) { try { fs.mkdirSync(p, { recursive: !!r }); } catch (e) {} },
    async unlink(p) { try { fs.unlinkSync(p); } catch (e) {} },
    async rmdir(p) { try { fs.rmdirSync(p); } catch (e) {} },
    async listFile(p) { return fs.readdirSync(p); }
  }
};
`,
  '@kit.ArkTS': `
const util = require('../../node-util-shim.js').util;
module.exports = { util };
`,
  '@kit.CryptoArchitectureKit': `
const nodeCrypto = require('crypto');
module.exports = {
  cryptoFramework: {
    createMd(alg) {
      const h = nodeCrypto.createHash(String(alg).toLowerCase().replace('-', ''));
      return {
        updateSync(data) { h.update(Buffer.from(data)); },
        digestSync() {
          const buf = h.digest();
          return buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.length);
        }
      };
    }
  }
};
`,
  '@kit.BasicServicesKit': `
const zlib = require('zlib');
/**
 * @ohos.zlib 的内存态替身：Zip.uncompress 用 zlib.inflateSync 实现（PDF/UMD 的块都是 zlib 包装）。
 * 输出缓冲区按 dest 大小截断；超界时按真实行为抛错（调用方靠这个错误做扩容重试）。
 */
function createZipSync() {
  return {
    async uncompress(dest, source, sourceLen) {
      const src = Buffer.from(source);
      const len = sourceLen && sourceLen > 0 ? sourceLen : src.length;
      const out = zlib.inflateSync(src.subarray(0, len));
      const destView = Buffer.from(dest);
      if (out.length > destView.length) {
        const err = new Error('output buffer too small');
        err.code = 17800007;
        throw err;
      }
      out.copy(destView);
      return { status: 0, destLen: out.length };
    }
  };
}
module.exports = {
  zlib: {
    createZipSync,
    async decompressFile() { throw new Error('not used in tests'); },
    async getOriginalSize() { return 0; }
  }
};
`,
};

/** 源码树里的假模块（按 out/ 下的相对路径落盘） */
const SOURCE_FAKES = {
  'utils/FileUtils': `
const fs = require('fs');
class FileUtils {
  static async getLength(p) {
    try { return fs.statSync(p).size; } catch (e) { return 0; }
  }
  static async readHead(p, maxBytes) {
    const fd = fs.openSync(p, 'r');
    try {
      const buf = Buffer.alloc(Math.min(maxBytes, fs.statSync(p).size));
      const n = fs.readSync(fd, buf, 0, buf.length, 0);
      return new Uint8Array(buf.subarray(0, n));
    } finally { fs.closeSync(fd); }
  }
  static async readBytes(p) {
    try { return new Uint8Array(fs.readFileSync(p)); } catch (e) { return new Uint8Array(0); }
  }
  static async exist(p) { try { fs.accessSync(p); return true; } catch (e) { return false; } }
  static async isFile(p) { try { return fs.statSync(p).isFile(); } catch (e) { return false; } }
  static getName(p) { return String(p).split('/').pop(); }
  static getPath(root, subs) { return [root].concat(subs).join('/'); }
}
module.exports = { FileUtils };
`
};

fs.rmSync(OUT, { recursive: true, force: true });

for (const rel of REAL_FILES) {
  const file = path.join(SRC, rel);
  if (!fs.existsSync(file)) {
    console.log('跳过（还不存在）：' + rel);
    continue;
  }
  const src = fs.readFileSync(file, 'utf8');
  const out = ts.transpileModule(src, {
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2020,
      experimentalDecorators: true,
      removeComments: true
    }
  }).outputText;
  const dest = path.join(OUT, rel.replace(/\.ets$/, '.js'));
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.writeFileSync(dest, out);
}

for (const rel of Object.keys(SOURCE_FAKES)) {
  const dest = path.join(OUT, rel + '.js');
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.writeFileSync(dest, SOURCE_FAKES[rel]);
}

for (const name of Object.keys(PLATFORM_SHIMS)) {
  const dir = path.join(OUT, 'node_modules', name);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'package.json'), JSON.stringify({ name, main: 'index.js' }));
  fs.writeFileSync(path.join(dir, 'index.js'), PLATFORM_SHIMS[name]);
}

// util.TextEncoder / TextDecoder 与鸿蒙声明同形（encodeInto / decodeToString）
const utilShim = `
class TextEncoder {
  encodeInto(text) {
    const buf = Buffer.from(String(text), 'utf8');
    return new Uint8Array(buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.length));
  }
}
class TextDecoder {
  constructor(charset) { this.charset = normalize(charset || 'utf-8'); }
  static create(charset) { return new TextDecoder(charset); }
  decodeToString(bytes) {
    const buf = Buffer.from(bytes.buffer ? bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length) : bytes);
    try {
      return new TextDecoderReal(this.charset).decode(buf);
    } catch (e) {
      return buf.toString('utf8');
    }
  }
  decodeWithStream(bytes) { return this.decodeToString(bytes); }
}
const TextDecoderReal = require('util').TextDecoder;
function normalize(name) {
  const n = String(name).trim().toLowerCase().replace(/[_-]/g, '');
  if (n === 'utf8' || n === 'utf-8') return 'utf-8';
  if (n === 'gbk' || n === 'gb2312' || n === 'gb18030') return 'gb18030';
  if (n === 'big5') return 'big5';
  if (n === 'utf16le' || n === 'unicode') return 'utf-16le';
  if (n === 'utf16be') return 'utf-16be';
  return 'utf-8';
}
module.exports = { util: { TextEncoder, TextDecoder } };
`;
fs.writeFileSync(path.join(OUT, 'node-util-shim.js'), utilShim);

console.log('转译完成 → ' + OUT);
console.log('真实源文件：' + REAL_FILES.filter((r) => fs.existsSync(path.join(OUT, r.replace(/\.ets$/, '.js')))).length
  + ' 个；平台假模块：' + Object.keys(PLATFORM_SHIMS).length + ' 个');
