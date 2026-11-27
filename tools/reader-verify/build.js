/**
 * 阅读器 ViewModel 的 Node 转译验证 —— 构建脚本
 *
 * 做法（沿用本工程 data/dao 那套验证办法）：
 *   ① 用 .compiler 里的 ohos-typescript 把**真实**的 .ets 转成 CJS；
 *   ② 把不需要验证的外部依赖（DB / 缓存 / 网络 / 本地文件）换成同路径的假模块，
 *      假模块从 globalThis.__readerFake 读测试夹具，并记录调用序列；
 *   ③ node test.js 跑断言。
 *
 * 这样 ReadBookViewModel 的全部业务逻辑（三路加载链、进度换算、段落切分、
 * 替换净化、繁简转换、点击分区）都是**真代码在跑**，只有 IO 边界是假的。
 *
 *   node tools/reader-verify/build.js && node tools/reader-verify/test.js
 */
const fs = require('fs');
const path = require('path');

const PROJECT = path.resolve(__dirname, '..', '..');
const SRC = path.join(PROJECT, 'entry', 'src', 'main', 'ets');
const OUT = path.join(__dirname, 'out');
const ts = require(path.join(PROJECT, '.compiler', 'node_modules', 'ohos-typescript'));

/** 真正参与验证的源文件（其余一律用假模块顶替） */
const REAL_FILES = [
  'viewmodel/ReadBookViewModel.ets',
  'core/ReadConfig.ets',
  'core/BaseBook.ets',
  'core/Book.ets',
  'core/BookChapter.ets',
  'core/BaseSource.ets',
  'core/BookSource.ets',
  'utils/CjkConvert.ets',
  'theme/ThemeTokens.ets',
  'theme/ColorScheme.ets',
  'theme/ReaderTheme.ets'
];

/** 假模块：从 globalThis.__readerFake 取夹具，记录调用 */
const FAKE_MODULES = {
  'data/db/DbProvider.js': `
/** 假 DbProvider：测试不需要真库 */
class DbProvider {
  static isInitialized() { return true; }
  static getStore() { return globalThis.__readerFake.store; }
}
module.exports = { DbProvider };
`,
  'data/repository/BookRepository.js': `
class BookRepository {
  constructor(store) { this.store = store; }
  async getBook(bookUrl) {
    const f = globalThis.__readerFake;
    f.calls.push(['getBook', bookUrl]);
    return f.book !== null && f.book.bookUrl === bookUrl ? f.book : null;
  }
  async updateReadProgress(bookUrl, index, pos, time) {
    const f = globalThis.__readerFake;
    f.calls.push(['updateReadProgress', bookUrl, index, pos, time]);
    f.progressSaves.push({ bookUrl, index, pos, time });
  }
  async updateBook(book) {
    const f = globalThis.__readerFake;
    f.calls.push(['updateBook', book.bookUrl, book.durChapterTitle]);
    f.bookUpdates.push(book.durChapterTitle);
  }
}
module.exports = { BookRepository };
`,
  'data/repository/ChapterRepository.js': `
class ChapterRepository {
  constructor(store) { this.store = store; }
  async getChapterList(bookUrl) {
    const f = globalThis.__readerFake;
    f.calls.push(['getChapterList', bookUrl]);
    return f.chapters;
  }
}
module.exports = { ChapterRepository };
`,
  'data/repository/BookSourceRepository.js': `
class BookSourceRepository {
  constructor(store) { this.store = store; }
  async getSource(sourceUrl) {
    const f = globalThis.__readerFake;
    f.calls.push(['getSource', sourceUrl]);
    return f.source;
  }
}
module.exports = { BookSourceRepository };
`,
  'data/dao/ReplaceRuleDao.js': `
/** 与真实 DAO 同形的规则行（字段名与替换逻辑一致） */
class ReplaceRuleRow {
  constructor() {
    this.id = 0; this.name = ''; this.group = ''; this.pattern = ''; this.replacement = '';
    this.scope = ''; this.scopeTitle = false; this.scopeContent = true; this.excludeScope = '';
    this.isEnabled = true; this.isRegex = true; this.timeoutMillisecond = 3000;
    this.sortOrder = -2147483648;
  }
}
class ReplaceRuleDao {
  constructor(store) { this.store = store; }
  async findEnabledByTitleScope(bookName, bookOrigin) {
    const f = globalThis.__readerFake;
    f.calls.push(['findEnabledByTitleScope', bookName, bookOrigin]);
    return f.titleRules;
  }
  async findEnabledByContentScope(bookName, bookOrigin) {
    const f = globalThis.__readerFake;
    f.calls.push(['findEnabledByContentScope', bookName, bookOrigin]);
    return f.contentRules;
  }
}
module.exports = { ReplaceRuleDao, ReplaceRuleRow };
`,
  'service/ChapterCache.js': `
/** 内存版章节缓存（真缓存的行为口径：空正文不算命中、写成功才可读） */
class ChapterCache {
  static rootDir() { return '/fake/cache'; }
  static isReady() { return true; }
  static async has(bookUrl, index) {
    const store = globalThis.__readerFake.cache;
    return store.has(bookUrl + '|' + index);
  }
  static async read(bookUrl, index) {
    const store = globalThis.__readerFake.cache;
    const v = store.get(bookUrl + '|' + index);
    return v === undefined ? null : { bookUrl, index, content: v, title: '', url: '', charset: 'utf-8', savedAt: 0, bookName: '' };
  }
  static async readContent(bookUrl, index) {
    const store = globalThis.__readerFake.cache;
    const v = store.get(bookUrl + '|' + index);
    globalThis.__readerFake.calls.push(['cacheRead', bookUrl, index, v === undefined ? 'miss' : 'hit']);
    return v === undefined ? '' : v;
  }
  static async write(bookUrl, index, title, url, content) {
    const f = globalThis.__readerFake;
    f.calls.push(['cacheWrite', bookUrl, index]);
    if (content === null || content === undefined || content.length === 0) {
      return false;
    }
    f.cache.set(bookUrl + '|' + index, content);
    return true;
  }
}
module.exports = { ChapterCache };
`,
  'book/TxtParser.js': `
class TxtParser {
  static async readChapterContent(filePath, charset, chapter) {
    const f = globalThis.__readerFake;
    f.calls.push(['readLocalContent', filePath, charset, chapter.index]);
    const text = f.localTexts[chapter.index];
    return text === undefined ? '' : text;
  }
}
module.exports = { TxtParser };
`,
  'rule/engine/AnalyzeRule.js': `
class AnalyzeRule {
  constructor() { this.rule = ''; this.url = ''; }
  setVariableStore(store) { return this; }
  setContent(content, baseUrl) { this.content = content; this.url = baseUrl; globalThis.__readerFake.calls.push(['analyzeSetContent', baseUrl]); return this; }
  getString(rule) {
    globalThis.__readerFake.calls.push(['analyzeGetString', rule]);
    return globalThis.__readerFake.remoteText;
  }
}
module.exports = { AnalyzeRule };
`,
  'net/HttpClient.js': `
class HttpClient {
  static async get(url) {
    const f = globalThis.__readerFake;
    f.calls.push(['httpGet', url]);
    if (f.httpFail) {
      return { ok: false, code: f.httpCode || 500, body: '', headers: new Map(), finalUrl: url, error: 'boom', cookies: '', charset: 'utf-8', callTime: 1 };
    }
    return { ok: true, code: 200, body: f.httpBody || '<html><body>chapter</body></html>', headers: new Map(), finalUrl: url, error: '', cookies: '', charset: 'utf-8', callTime: 1 };
  }
}
module.exports = { HttpClient };
`,
  'utils/FileUtils.js': `
class FileUtils {
  static filesDir() { return ''; }
  static getPath(root, subs) { return [root].concat(subs).join('/'); }
  static async exist(p) { return false; }
  static async readText(p, charset) { return ''; }
  static async writeTextAtomic(p, text, charset) { return true; }
}
module.exports = { FileUtils };
`
};

fs.rmSync(OUT, { recursive: true, force: true });

for (const rel of REAL_FILES) {
  const src = fs.readFileSync(path.join(SRC, rel), 'utf8');
  const out = ts.transpileModule(src, {
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2020,
      experimentalDecorators: true,
      removeComments: false
    }
  }).outputText;
  const dest = path.join(OUT, rel.replace(/\.ets$/, '.js'));
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.writeFileSync(dest, out);
}

for (const rel of Object.keys(FAKE_MODULES)) {
  const dest = path.join(OUT, rel);
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.writeFileSync(dest, FAKE_MODULES[rel]);
}

console.log(`已转译 ${REAL_FILES.length} 个真实源文件，写入 ${Object.keys(FAKE_MODULES).length} 个假模块 → ${OUT}`);
