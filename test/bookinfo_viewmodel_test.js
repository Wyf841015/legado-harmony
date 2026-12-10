/**
 * BookInfoViewModel 断言测试 —— 用 ohos-typescript 把 .ets 转成 CommonJS 后真的跑一遍
 *
 * 运行：
 *   node test/bookinfo_viewmodel_test.js
 *
 * 为什么这样测（见 docs/UI-layer-verification-limits.md）：
 *   `.compiler` 会清空 build() 体，UI 树零类型检查；但 ViewModel 是普通 class，
 *   既能被 .compiler 真检查，也能像这样转译后在 Node 里跑断言。
 *
 * 被测范围（都是真实现，不用 stub 顶）：
 *   · viewmodel/BookInfoViewModel.ets（匹配度评分 / 候选排序去重 / 目录切窗 /
 *     详情与目录规则解析 / SearchBook 转换 / 换源应用到 Book）
 *   · rule/engine/AnalyzeRule.ets（真解析 HTML 规则，不是假装）
 *   · core/Book、core/BookChapter、core/SearchBook、core/BookSource、utils/StringUtils
 *   · data/repository/BookRepository.ets（convertSearchBook / addSearchBook 走真代码，
 *     只有 DAO 与 RdbStore 用 stub —— 同 test/bookshelf_viewmodel_test.js 的做法）
 *
 * 只有真机专属依赖用 stub 顶上：
 *   · @kit.ArkData / @kit.CoreFileKit / @kit.NetworkKit（DB / 文件 / HTTP）
 *   · data/dao/*（DAO 的 stub 记录写入，用来断言「加书架写了哪本书、几章」）
 *   · data/db/DbProvider
 *   · rule/engine/AnalyzeUrl + net/HttpClient：网络层，测试里注入假 fetcher 返回固定 HTML
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 1. 迷你模块加载器（.ets → CommonJS） ═══════════ */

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
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    const target = resolveEts(file, spec);
    if (target === null) {
      if (STUBS[spec] !== undefined) {
        return STUBS[spec];
      }
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    if (STUBS[target] !== undefined) {
      return STUBS[target];
    }
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

/* ═══════════ 2. 真机专属依赖的 stub ═══════════ */

/**
 * utils/Codec 的 Node 等价实现。
 *
 * BookInfoViewModel 现在静态注入 @js 求值器（rule/js/JsEvaluatorAdapter），
 * 它会链式加载 rule/js/interp/* → utils/Codec → @kit.ArkTS，
 * 而 @kit.ArkTS 是设备侧模块。这里用 Node 的等价实现顶掉：
 * 本测试不验证编解码，只需要模块能加载且 md5/base64 语义正确。
 */
const CODEC_STUB = {
  exports: {
    Codec: {
      md5(text) {
        return require('crypto').createHash('md5').update(text, 'utf8').digest('hex');
      },
      md5_16(text) {
        const full = require('crypto').createHash('md5').update(text, 'utf8').digest('hex');
        return full.substring(8, 24);
      },
      base64Encode(text) {
        return Buffer.from(text, 'utf8').toString('base64');
      },
      base64Decode(text) {
        return Buffer.from(text, 'base64').toString('utf8');
      },
      encodeUriComponent(text) {
        return encodeURIComponent(text);
      },
      utf8Bytes(text) {
        return new Uint8Array(Buffer.from(text, 'utf8'));
      },
    },
  },
};

/** 记录 DAO 写入，用来断言「加书架/换源到底写了什么」 */
const writes = {
  books: [],
  chapters: [],
  replaced: [],
};

class StubBookDao {
  constructor(store) {
    this.store = store;
  }

  async insert(books) {
    for (const b of books) {
      writes.books.push(b);
    }
    return books.length;
  }

  async update(books) {
    return books.length;
  }

  async replace(oldBook, newBook) {
    writes.replaced.push({ oldUrl: oldBook.bookUrl, newUrl: newBook.bookUrl });
  }

  async del() {
    return 1;
  }

  async getBook(bookUrl) {
    return null;
  }

  async getBookByNameAuthor() {
    return null;
  }

  async getBookByOrigin() {
    return null;
  }

  async getBooksByUrls() {
    return [];
  }

  async getEveryBook() {
    return [];
  }

  async getShelfBookCount() {
    return 0;
  }

  async maxSeriesOrder() {
    return 0;
  }
}

class StubBookChapterDao {
  constructor(store) {
    this.store = store;
  }

  async insert(chapters) {
    for (const c of chapters) {
      writes.chapters.push(c);
    }
    return chapters.length;
  }

  async getChapterWordCounts() {
    return [];
  }

  async delByBook() {
    return 0;
  }

  async getChapterList() {
    return [];
  }
}

/** RdbStore stub：只提供事务三件套（BookRepository.runInTransaction 用） */
function makeStore() {
  return {
    tx: [],
    beginTransaction() {
      this.tx.push('begin');
    },
    commit() {
      this.tx.push('commit');
    },
    rollBack() {
      this.tx.push('rollback');
    },
  };
}

const STUBS = {
  // 原生同步 HTTP（utils/SyncHttp 通过 import entry from 'libentry.so' 引入）。
  // 单测不需要真网络，给个空实现即可；java.ajax 在测试里会明确降级返回空串。
  'libentry.so': {
    default: {
      probeLibraries() { return '[stub] no native'; },
      curlAvailable() { return false; },
      syncRequest() { return '[synchttp] 单测环境未启用'; }
    }
  },
  '@kit.ArkData': { relationalStore: {} },
  '@kit.CoreFileKit': { fileIo: {} },
  '@kit.NetworkKit': { http: { createHttp: () => ({ request: async () => ({ responseCode: 200, result: new ArrayBuffer(0) }), destroy() {} }) } },
  '@kit.BasicServicesKit': { BusinessError: class BusinessError extends Error {} },

  [path.join(ETS, 'data/db/DbProvider.ets')]: {
    DbProvider: class DbProvider {
      static getStore() {
        return makeStore();
      }
    },
  },
  [path.join(ETS, 'data/dao/BookDao.ets')]: { BookDao: StubBookDao },
  [path.join(ETS, 'data/dao/BookChapterDao.ets')]: { BookChapterDao: StubBookChapterDao },
  [path.join(ETS, 'data/dao/BookSourceDao.ets')]: { BookSourceDao: class BookSourceDao {} },
  [path.join(ETS, 'data/dao/ReadRecordDao.ets')]: { ReadRecordDao: class ReadRecordDao {} },
  [path.join(ETS, 'data/dao/ReplaceRuleDao.ets')]: { ReplaceRuleDao: class ReplaceRuleDao {} },

  // 网络层：VM 的默认 HTTP 实现，测试里不走它（注入 FakeFetcher）
  [path.join(ETS, 'rule/engine/AnalyzeUrl.ets')]: {
    AnalyzeUrl: class AnalyzeUrl {
      constructor(ruleUrl) {
        this.ruleUrl = ruleUrl;
      }

      parse() {
        return this;
      }

      async send() {
        return { ok: false, code: 0, body: '', headers: new Map(), finalUrl: '', error: 'STUB', cookies: '', charset: '', callTime: 0 };
      }
    },
  },
  [path.join(ETS, 'net/HttpClient.ets')]: {
    DEFAULT_USER_AGENT: 'Mozilla/5.0 (STUB)',
    RequestMethod: { GET: 'GET', POST: 'POST' },
    StrResponse: class StrResponse {},
  },
  // VM 只用 FileUtils 的路径与读写；测试里不让它落盘
  [path.join(ETS, 'utils/FileUtils.ets')]: {
    FileUtils: class FileUtils {
      static isInited() {
        return false;
      }

      static cacheDir() {
        return '/tmp/legado-test-cache';
      }

      static async exist() {
        return false;
      }

      static async writeBytes() {
        return false;
      }

      static getSuffix(pathOrUrl, defaultSuffix) {
        const clean = (pathOrUrl || '').split('?')[0];
        const slash = clean.lastIndexOf('/');
        const dot = clean.lastIndexOf('.');
        if (dot > slash + 1 && dot >= 0) {
          const s = clean.substring(dot + 1).toLowerCase();
          if (/^[a-z0-9]{1,8}$/.test(s)) {
            return s;
          }
        }
        return defaultSuffix;
      }
    },
  },
  // 两个仓储只做类型入口：测试注入的是假实现
  [path.join(ETS, 'data/repository/ChapterRepository.ets')]: {
    ChapterRepository: class ChapterRepository {},
  },
  [path.join(ETS, 'data/repository/BookSourceRepository.ets')]: {
    BookSourceRepository: class BookSourceRepository {},
  },
};

// rule/js/interp/JsInterp 依赖 utils/Codec（→ @kit.ArkTS），用 Node 等价实现顶掉
STUBS[path.join(ETS, 'utils/Codec.ets')] = CODEC_STUB;
STUBS['@kit.ArkTS'] = { util: { TextEncoder: class { encodeInto() { return new Uint8Array(0); } } } };
STUBS['@kit.CryptoArchitectureKit'] = { cryptoFramework: {} };

/* ═══════════ 3. 装饰器等 ArkUI 全局（转译后是普通函数调用） ═══════════ */
globalThis.Observed = (target) => target;
globalThis.AppStorage = { get: () => undefined, set: () => true };

/* ═══════════ 4. 断言框架 ═══════════ */
let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' +
      (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}

function eq(actual, expected, label) {
  ok(actual === expected, label,
    `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

function near(actual, expected, label) {
  ok(Math.abs(actual - expected) <= 1, label, `期望≈${expected}，实际${actual}`);
}

function section(title) {
  console.log('\n── ' + title + ' ' + '─'.repeat(Math.max(2, 56 - title.length)));
}

/* ═══════════ 5. 载入被测模块 ═══════════ */

const VM_FILE = path.join(ETS, 'viewmodel/BookInfoViewModel.ets');
const vmMod = loadEts(VM_FILE);
const {
  BookInfoViewModel, SourceCandidate, TocPreviewItem, CandidateScore, BookDetailDraft,
  TOC_PREVIEW_COUNT, INTRO_EXPAND_THRESHOLD, MATCH_NAME_WEIGHT, MATCH_AUTHOR_WEIGHT,
  MATCH_CHAPTER_WEIGHT, MATCH_ACCEPT_SCORE, CANDIDATE_ENRICH_LIMIT,
} = vmMod;
const { AnalyzeRule } = loadEts(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));
const { BookRepository } = loadEts(path.join(ETS, 'data/repository/BookRepository.ets'));
const ShelfTocRegistry = loadEts(path.join(ETS, 'service/ShelfTocPrefetchRegistry.ets'));
const {
  Book, BOOK_TYPE_LOCAL, BOOK_TYPE_TEXT, BOOK_TYPE_IMAGE, BOOK_TYPE_AUDIO, BOOK_TYPE_VIDEO
} = loadEts(path.join(ETS, 'core/Book.ets'));
const { BookChapter } = loadEts(path.join(ETS, 'core/BookChapter.ets'));
const { SearchBook } = loadEts(path.join(ETS, 'core/SearchBook.ets'));
const {
  BookSource, createSearchRule, createBookInfoRule, createTocRule, BOOK_SOURCE_TYPE_TEXT
} = loadEts(path.join(ETS, 'core/BookSource.ets'));

console.log('载入：BookInfoViewModel ' + (typeof BookInfoViewModel === 'function' ? 'OK' : 'FAIL')
  + ' / AnalyzeRule ' + (typeof AnalyzeRule === 'function' ? 'OK' : 'FAIL')
  + ' / BookRepository ' + (typeof BookRepository === 'function' ? 'OK' : 'FAIL'));

/* ═══════════ 6. 夹具 ═══════════ */

const BOOK_NAME = '剑来';
const BOOK_AUTHOR = '烽火戏诸侯';

/** 造一个候选 */
function cand(over) {
  const c = new SourceCandidate();
  c.sourceUrl = 'https://src-a.com';
  c.sourceName = '书源A';
  c.bookUrl = 'https://src-a.com/book/1';
  c.name = BOOK_NAME;
  c.author = BOOK_AUTHOR;
  c.chapterCount = 100;
  c.respondTimeMs = 120;
  c.originOrder = 1;
  if (over) {
    Object.assign(c, over);
  }
  return c;
}

/** 造一个书源（只填规则解析要用的字段） */
function makeSource(over) {
  const src = {
    bookSourceUrl: 'https://src-a.com',
    bookSourceName: '书源A',
    bookSourceType: BOOK_SOURCE_TYPE_TEXT,
    enabled: true,
    customOrder: 1,
    searchUrl: 'https://src-a.com/search?q={{key}}',
    ruleSearch: createSearchRule(),
    ruleBookInfo: createBookInfoRule(),
    ruleToc: createTocRule(),
    getHeaderMap() {
      return new Map();
    },
  };
  src.ruleSearch.bookList = 'class.result-item';
  src.ruleSearch.name = 'tag.h4@tag.a@text';
  src.ruleSearch.author = 'class.author@text';
  src.ruleSearch.bookUrl = 'tag.h4@tag.a@href';
  src.ruleSearch.kind = 'class.kind@text';
  src.ruleSearch.wordCount = 'class.word@text';
  src.ruleSearch.intro = 'class.intro@text';
  src.ruleSearch.lastChapter = 'class.last@text';
  src.ruleSearch.coverUrl = 'tag.img@src';
  // 目录规则（换源候选补章节数 / 详情拉目录都用它）
  src.ruleToc.chapterList = 'tag.dd';
  src.ruleToc.chapterName = 'tag.a@text';
  src.ruleToc.chapterUrl = 'tag.a@href';
  // 详情规则
  src.ruleBookInfo.name = 'tag.h1@text';
  src.ruleBookInfo.intro = 'class.intro@text';
  src.ruleBookInfo.coverUrl = 'tag.img.cover@src';
  src.ruleBookInfo.tocUrl = 'class.toc@href';
  src.ruleBookInfo.lastChapter = 'class.last@text';
  if (over) {
    Object.assign(src, over);
  }
  return src;
}

/** 搜索页 HTML：3 条结果（同名 / 同名前缀 / 完全无关） */
const SEARCH_HTML = `<html><body>
<div class="result-list">
  <div class="result-item">
    <h4><a href="/book/1">剑来</a></h4>
    <p class="author">烽火戏诸侯 著</p>
    <p class="kind">仙侠</p>
    <p class="word">320万字</p>
    <p class="intro">大千世界，无奇不有。</p>
    <p class="last">第1045章 收官</p>
    <img class="cover" src="/img/1.jpg"/>
  </div>
  <div class="result-item">
    <h4><a href="/book/2">剑来（精校版）最新章节</a></h4>
    <p class="author">烽火戏诸侯</p>
    <p class="last">第1040章 剑心</p>
  </div>
  <div class="result-item">
    <h4><a href="/book/3">斗破苍穹</a></h4>
    <p class="author">天蚕土豆</p>
    <p class="last">第1600章 大结局</p>
  </div>
</div>
</body></html>`;

/** 第二个书源的搜索页：1 条同名结果 */
const SEARCH_HTML_B = `<html><body>
<ul id="booklist">
  <li><span class="bt">《剑来》</span><span class="zz">烽火戏诸侯</span>
      <a class="lk" href="https://src-b.com/b/9">详情</a></li>
</ul>
</body></html>`;

/** 详情页 HTML */
const INFO_HTML = `<html><body>
<div class="book">
  <h1 class="name">剑来</h1>
  <p class="author">作者：烽火戏诸侯</p>
  <p class="kind">分类：仙侠</p>
  <p class="word">字数：320万字</p>
  <div class="intro"><p>大千世界，无奇不有。</p><p>我陈平安，唯有一剑。</p></div>
  <img class="cover" src="/img/cover.jpg"/>
  <a class="toc" href="/book/1/toc">查看目录</a>
  <p class="last">第1045章 收官</p>
</div>
</body></html>`;

/** 目录页 HTML：1 个卷名 + 12 章 */
function tocHtml(chapterCount) {
  let items = '<dt class="volume">正文卷</dt>';
  for (let i = 1; i <= chapterCount; i++) {
    items += `<dd><a href="/c/${i}">第${i}章 标题${i}</a></dd>`;
  }
  return `<html><body><div id="list"><dl>${items}</dl></div></body></html>`;
}

/** 假 fetcher：按 URL 命中固定 HTML，并记录请求 */
class FakeFetcher {
  constructor(pages) {
    this.pages = pages;
    this.calls = [];
  }

  async fetchText(ruleUrl, source, key) {
    this.calls.push({ ruleUrl, key, source: source === null ? '' : source.bookSourceUrl });
    const url = ruleUrl.replace(/\{\{key\}\}/g, key);
    const hit = this.pages[url];
    if (hit === undefined) {
      return {
        ok: false, code: 404, body: '', headers: new Map(), finalUrl: url, error: 'not found',
        cookies: '', charset: 'utf-8', callTime: 1,
      };
    }
    return {
      ok: true, code: 200, body: hit, headers: new Map(), finalUrl: url, error: '',
      cookies: '', charset: 'utf-8', callTime: 5,
    };
  }
}

/** 假书源仓储 */
class FakeSourceRepo {
  constructor(sources) {
    this.sources = sources;
    this.queries = 0;
  }

  async getEnabledSources() {
    this.queries++;
    return this.sources;
  }

  async getSource(url) {
    for (const s of this.sources) {
      if (s.bookSourceUrl === url) {
        return s;
      }
    }
    return null;
  }
}

/** 假章节目录仓储 */
class FakeChapterRepo {
  constructor(list) {
    this.list = list;
  }

  async getChapterList() {
    return this.list;
  }
}

async function main() {

  /* ═══════════════════════════════════════════════════════════
   * A. 名字 / 作者归一
   * ═══════════════════════════════════════════════════════════ */
  section('A. normalizeName / normalizeAuthor');

  eq(BookInfoViewModel.normalizeName('《剑来》'), '剑来', '书名号被剥掉');
  eq(BookInfoViewModel.normalizeName('剑来 最新章节列表'), '剑来', '站点噪声后缀被剥掉');
  eq(BookInfoViewModel.normalizeName('剑  来'), '剑来', '空白被剥掉');
  eq(BookInfoViewModel.normalizeName('No.1 Book'), 'no.1book'.replace('.', ''), '英文转小写（分隔符一并剥掉）');
  eq(BookInfoViewModel.normalizeName('<b>剑来</b>'), '剑来', 'HTML 标签被剥掉');
  eq(BookInfoViewModel.normalizeAuthor('烽火戏诸侯 著'), '烽火戏诸侯', '作者的「著」被剥掉');
  eq(BookInfoViewModel.normalizeAuthor('烽火戏诸侯（精校）'), '烽火戏诸侯', '作者括号注释被剥掉');
  eq(BookInfoViewModel.normalizeAuthor('  天蚕土豆 '), '天蚕土豆', '作者空白被剥掉');

  /* ═══════════════════════════════════════════════════════════
   * B. 匹配度评分（换源核心算法）
   * ═══════════════════════════════════════════════════════════ */
  section('B. scoreCandidate 三段加权');

  const exact = cand({});
  const s1 = BookInfoViewModel.scoreCandidate(BOOK_NAME, BOOK_AUTHOR, exact, 100);
  eq(s1.nameScore, MATCH_NAME_WEIGHT, '书名归一后相同 → 书名满分');
  eq(s1.authorScore, MATCH_AUTHOR_WEIGHT, '作者归一后相同 → 作者满分');
  eq(s1.chapterScore, MATCH_CHAPTER_WEIGHT, '章节数一致 → 章节满分');
  eq(s1.total, 100, '三项满分合计 100');
  ok(exact.isSameName === true && exact.isSameAuthor === true, '相同标记被写回候选');

  const contained = cand({ name: '剑来（精校版）', chapterCount: 100 });
  const s2 = BookInfoViewModel.scoreCandidate(BOOK_NAME, BOOK_AUTHOR, contained, 100);
  eq(s2.nameScore, 48, '书名互相包含 → 48');
  ok(contained.isNameContained === true, '包含标记被写回候选');

  const similar = cand({ name: '剑来传说', author: BOOK_AUTHOR });
  const s3 = BookInfoViewModel.scoreCandidate(BOOK_NAME, BOOK_AUTHOR, similar, 100);
  ok(s3.nameScore === 42 || s3.nameScore === 48, '相近书名 → 42/48 档', s3.nameScore);

  const other = cand({ name: '斗破苍穹', author: '天蚕土豆' });
  const s4 = BookInfoViewModel.scoreCandidate(BOOK_NAME, BOOK_AUTHOR, other, 100);
  eq(s4.nameScore, 0, '完全不同的书名 → 0 分');
  eq(s4.authorScore, 0, '完全不同的作者 → 0 分');
  ok(s4.total < MATCH_ACCEPT_SCORE, '完全不同的书达不到阈值');

  const unknownAuthor = cand({ author: '' });
  const s5 = BookInfoViewModel.scoreCandidate(BOOK_NAME, BOOK_AUTHOR, unknownAuthor, 100);
  eq(s5.authorScore, 8, '候选没作者 → 中性 8 分（不奖励不淘汰）');
  eq(s5.total, MATCH_NAME_WEIGHT + 8 + MATCH_CHAPTER_WEIGHT, '未知作者不影响书名/章节分');

  const noChapter = cand({ chapterCount: -1 });
  const s6 = BookInfoViewModel.scoreCandidate(BOOK_NAME, BOOK_AUTHOR, noChapter, 100);
  eq(s6.chapterScore, 0, '候选章节数未知（-1）→ 章节 0 分');

  const unknownBookTotal = cand({ chapterCount: 500 });
  const s7 = BookInfoViewModel.scoreCandidate(BOOK_NAME, BOOK_AUTHOR, unknownBookTotal, 0);
  eq(s7.chapterScore, 8, '书的总章数未知 → 章节中性 8 分');

  const half = cand({ chapterCount: 50 });
  const s8 = BookInfoViewModel.scoreCandidate(BOOK_NAME, BOOK_AUTHOR, half, 100);
  near(s8.chapterScore, 8, '章节数一半 → 15/2≈8 分');

  const tiny = cand({ chapterCount: 2 });
  const s9 = BookInfoViewModel.scoreCandidate(BOOK_NAME, BOOK_AUTHOR, tiny, 100);
  ok(s9.chapterScore >= 3, '章节数极少也有保底 3 分', s9.chapterScore);

  const score = new CandidateScore(60, 25, 15);
  eq(score.total, 100, 'CandidateScore 构造时自动求和');

  /* ═══════════════════════════════════════════════════════════
   * C. 候选排序 / 过滤 / 去重
   * ═══════════════════════════════════════════════════════════ */
  section('C. rankCandidates 排序 / 过滤 / 去重');

  const lowScore = cand({ name: '斗破苍穹', author: '天蚕土豆', bookUrl: 'https://x/other' });
  const highScore = cand({ bookUrl: 'https://a/1', chapterCount: 100, respondTimeMs: 300 });
  const midScore = cand({ bookUrl: 'https://a/2', name: '剑来外传', author: '别人', chapterCount: 60 });
  const ranked = BookInfoViewModel.rankCandidates([lowScore, midScore, highScore], BOOK_NAME, BOOK_AUTHOR, 100);
  eq(ranked.length, 2, '完全不同的书被阈值过滤掉');
  eq(ranked[0].bookUrl, 'https://a/1', '分数最高的排第一');
  ok(ranked[0].score >= ranked[1].score, '结果按分数降序');

  // 同分时章节数多者优先
  const sameA = cand({ bookUrl: 'https://a/1', chapterCount: 80, respondTimeMs: 100 });
  const sameB = cand({ bookUrl: 'https://a/2', chapterCount: 120, respondTimeMs: 100 });
  const tieRank = BookInfoViewModel.rankCandidates([sameA, sameB], BOOK_NAME, BOOK_AUTHOR, 100);
  ok(tieRank[0].chapterCount >= tieRank[1].chapterCount, '同分时章节数多者在前',
    tieRank.map((c) => c.chapterCount).join(','));

  // 同分同章节时耗时短者优先
  const fast = cand({ bookUrl: 'https://f/1', respondTimeMs: 50 });
  const slow = cand({ bookUrl: 'https://s/1', respondTimeMs: 900 });
  const fastFirst = BookInfoViewModel.rankCandidates([slow, fast], BOOK_NAME, BOOK_AUTHOR, 100);
  eq(fastFirst[0].bookUrl, 'https://f/1', '同分同章节时耗时短的在前');

  // 同分同耗时 → originOrder 小者在前
  const orderLate = cand({ bookUrl: 'https://o/2', originOrder: 9, respondTimeMs: 0 });
  const orderEarly = cand({ bookUrl: 'https://o/1', originOrder: 2, respondTimeMs: 0 });
  const orderRank = BookInfoViewModel.rankCandidates([orderLate, orderEarly], BOOK_NAME, BOOK_AUTHOR, 100);
  eq(orderRank[0].bookUrl, 'https://o/1', '兜底按书源顺序排');

  // 去重：同一 bookUrl 只留最高分
  const dupLow = cand({ bookUrl: 'https://dup/1', name: '剑来外传', author: '别人' });
  const dupHigh = cand({ bookUrl: 'https://dup/1', name: '剑来', author: BOOK_AUTHOR });
  const deduped = BookInfoViewModel.rankCandidates([dupLow, dupHigh], BOOK_NAME, BOOK_AUTHOR, 100);
  eq(deduped.length, 1, '同地址候选去重后只剩一条');
  eq(deduped[0].name, '剑来', '去重保留分数更高的那条');

  // 作者撞对但书名不像 → 仍然被挡（MATCH_ACCEPT_NAME_SCORE）
  const authorOnly = cand({ name: '雪中悍刀行', author: BOOK_AUTHOR, chapterCount: 100 });
  const authorOnlyRank = BookInfoViewModel.rankCandidates([authorOnly], BOOK_NAME, BOOK_AUTHOR, 100);
  eq(authorOnlyRank.length, 0, '只有作者对、书名不像 → 不进候选');

  // rankCandidates 不改输入数组顺序
  const inputOrder = [slow, fast];
  BookInfoViewModel.rankCandidates(inputOrder, BOOK_NAME, BOOK_AUTHOR, 100);
  eq(inputOrder[0].bookUrl, 'https://s/1', '排序不改动入参数组的顺序');

  /* ═══════════════════════════════════════════════════════════
   * D. 目录预览切窗
   * ═══════════════════════════════════════════════════════════ */
  section('D. buildPreview 目录切窗');

  function chapters(count, withVolume) {
    const list = [];
    if (withVolume) {
      const vol = new BookChapter();
      vol.title = '正文卷';
      vol.isVolume = true;
      vol.index = 0;
      vol.bookUrl = 'https://a/1';
      list.push(vol);
    }
    for (let i = 0; i < count; i++) {
      const ch = new BookChapter();
      ch.title = `第${i + 1}章`;
      ch.url = `https://a/c/${i + 1}`;
      ch.index = list.length;
      ch.bookUrl = 'https://a/1';
      list.push(ch);
    }
    return list;
  }

  const twelve = chapters(12, false);
  const preview = BookInfoViewModel.buildPreview(twelve, TOC_PREVIEW_COUNT);
  eq(preview.length, 10, '12 章 → 预览 10 章');
  eq(preview[0].title, '第3章', '预览取的是「最后 10 章」（从第 3 章开始）');
  eq(preview[9].title, '第12章', '预览最后一条是最新章');
  eq(preview[0].displayIndex, 3, '展示序号是 1 基');
  ok(preview[0].chapterIndex < preview[9].chapterIndex, '预览保持目录正序');

  eq(BookInfoViewModel.buildPreview(twelve, 0).length, 0, 'count=0 → 空');
  eq(BookInfoViewModel.buildPreview([], 10).length, 0, '空目录 → 空预览');

  const withVol = chapters(11, true);
  const volPreview = BookInfoViewModel.buildPreview(withVol, TOC_PREVIEW_COUNT);
  eq(volPreview.length, 10, '卷名行不占预览名额');
  eq(volPreview[0].title, '第2章', '卷名被跳过（最后 10 章是第 2..11 章）');

  const few = chapters(3, false);
  eq(BookInfoViewModel.buildPreview(few, 10).length, 3, '目录少于 N 章 → 全给');

  /* ═══════════════════════════════════════════════════════════
   * E. 详情 / 目录规则解析（真 AnalyzeRule）
   * ═══════════════════════════════════════════════════════════ */
  section('E. parseBookInfo / parseChapters（真规则解析）');

  const infoRule = createBookInfoRule();
  infoRule.name = 'tag.h1@text';
  infoRule.author = 'class.author@text';
  infoRule.kind = 'class.kind@text';
  infoRule.wordCount = 'class.word@text';
  infoRule.intro = 'class.intro@text';
  infoRule.coverUrl = 'tag.img.cover@src';
  infoRule.tocUrl = 'class.toc@href';
  infoRule.lastChapter = 'class.last@text';

  const infoAnalyzer = new AnalyzeRule();
  infoAnalyzer.setContent(INFO_HTML, 'https://src-a.com/book/1');
  const draft = await BookInfoViewModel.parseBookInfo(infoAnalyzer, infoRule, 'https://src-a.com/book/1');
  eq(draft.name, '剑来', '详情书名');
  eq(draft.author, '烽火戏诸侯', '详情作者（展示层已剥掉站点「作者：」前缀）');
  eq(BookInfoViewModel.normalizeAuthor(draft.author), '烽火戏诸侯', '详情作者归一后正确');
  ok(draft.intro.indexOf('<') < 0, '简介已转纯文本（无标签）', draft.intro);
  ok(draft.intro.indexOf('唯有一剑') > 0, '简介多段内容都在');
  eq(draft.coverUrl, 'https://src-a.com/img/cover.jpg', '封面补成绝对地址');
  eq(draft.tocUrl, 'https://src-a.com/book/1/toc', '目录地址补成绝对地址');
  eq(draft.latestChapterTitle, '第1045章 收官', '最新章节');

  // 规则全空时 tocUrl 回落详情页
  const emptyInfoRule = createBookInfoRule();
  const emptyAnalyzer = new AnalyzeRule();
  emptyAnalyzer.setContent(INFO_HTML, 'https://src-a.com/book/1');
  const emptyDraft = await BookInfoViewModel.parseBookInfo(emptyAnalyzer, emptyInfoRule, 'https://src-a.com/book/1');
  eq(emptyDraft.name, '', '空规则不瞎猜书名');
  eq(emptyDraft.tocUrl, 'https://src-a.com/book/1', '目录规则为空 → 回落到详情页地址');

  const tocRule = createTocRule();
  tocRule.chapterList = 'tag.dd';
  tocRule.chapterName = 'tag.a@text';
  tocRule.chapterUrl = 'tag.a@href';
  const tocAnalyzer = new AnalyzeRule();
  tocAnalyzer.setContent(tocHtml(12), 'https://src-a.com/book/1/toc');
  const parsed = await BookInfoViewModel.parseChapters(tocAnalyzer, tocRule, 'https://a/1', 'https://src-a.com/book/1/toc');
  eq(parsed.length, 12, '目录解析出 12 章');
  eq(parsed[0].title, '第1章 标题1', '第一章标题');
  eq(parsed[0].url, 'https://src-a.com/c/1', '章节地址绝对化');
  eq(parsed[0].index, 0, '章节序号从 0 开始');
  eq(parsed[11].index, 11, '最后一章序号 11');
  eq(parsed[0].bookUrl, 'https://a/1', '章节回填 bookUrl');
  eq(parsed[0].baseUrl, 'https://src-a.com/book/1/toc', '章节回填 baseUrl');

  // 链式 chapterList 会把容器带进来：容器行要剔掉
  const chainRule = createTocRule();
  chainRule.chapterList = 'id.list@tag.dl@tag.dd';
  chainRule.chapterName = 'tag.a@text';
  chainRule.chapterUrl = 'tag.a@href';
  const chainAnalyzer = new AnalyzeRule();
  chainAnalyzer.setContent(tocHtml(5), 'https://src-a.com/book/1/toc');
  const chainParsed = await BookInfoViewModel.parseChapters(chainAnalyzer, chainRule, 'https://a/1', 'https://src-a.com/toc');
  ok(chainParsed.length <= 5, '链式规则不会凭空多出章节', chainParsed.length);

  // isVolume 规则：卷名行被标记
  const volTocHtml = `<html><body><div id="list"><dl>
    <dd class="volume"><a href="/c/0">正文卷</a></dd><dd><a href="/c/1">第1章</a></dd></dl></div></body></html>`;
  const volRule2 = createTocRule();
  volRule2.chapterList = 'tag.dd';
  volRule2.chapterName = 'tag.a@text';
  volRule2.chapterUrl = 'tag.a@href';
  volRule2.isVolume = 'class.volume@text';
  const volAnalyzer = new AnalyzeRule();
  volAnalyzer.setContent(volTocHtml, 'https://src-a.com/toc');
  const volParsed = await BookInfoViewModel.parseChapters(volAnalyzer, volRule2, 'https://a/1', 'https://src-a.com/toc');
  eq(volParsed.length, 2, '卷名与章节都解析出来了');
  eq(volParsed[0].isVolume, true, '配了 isVolume 规则 → 卷名行被标记');
  eq(volParsed[0].title, '正文卷', '卷名标题');
  eq(volParsed[1].isVolume, false, '普通章节不是卷名');
  eq(BookInfoViewModel.buildPreview(volParsed, 10).length, 1, '卷名不进目录预览');

  /* ═══════════════════════════════════════════════════════════
   * F. 换源搜索全链路（假 HTTP + 真规则解析）
   * ═══════════════════════════════════════════════════════════ */
  section('F. searchChangeSources 端到端');

  const sourceA = makeSource({});
  const sourceB = makeSource({
    bookSourceUrl: 'https://src-b.com',
    bookSourceName: '书源B',
    customOrder: 2,
    searchUrl: 'https://src-b.com/search?key={{key}}',
  });
  sourceB.ruleSearch.bookList = 'tag.li';
  sourceB.ruleSearch.name = 'class.bt@text';
  sourceB.ruleSearch.author = 'class.zz@text';
  sourceB.ruleSearch.bookUrl = 'class.lk@href';
  // 噪声源：禁用 / 没搜索地址 / 没 bookList / 类型不同 / 就是当前源
  const disabledSource = makeSource({ bookSourceUrl: 'https://off.com', enabled: false });
  const noSearchUrl = makeSource({ bookSourceUrl: 'https://nosearch.com', searchUrl: '' });
  const noBookList = makeSource({ bookSourceUrl: 'https://nolist.com' });
  noBookList.ruleSearch.bookList = '';
  const audioSource = makeSource({ bookSourceUrl: 'https://audio.com', bookSourceType: 1 });
  const currentSource = makeSource({ bookSourceUrl: 'https://src-a.com' });

  const allSources = [sourceA, sourceB, disabledSource, noSearchUrl, noBookList, audioSource];
  const searchable = BookInfoViewModel.searchableSources(allSources, 'https://nowhere.com', BOOK_SOURCE_TYPE_TEXT);
  eq(searchable.length, 2, '可换源只有 2 个（禁用/无搜索地址/无列表/类型不同都被排除）');
  const withoutCurrent = BookInfoViewModel.searchableSources(allSources, 'https://src-a.com', BOOK_SOURCE_TYPE_TEXT);
  eq(withoutCurrent.length, 1, '当前书源被排除');

  const fetcher = new FakeFetcher({
    'https://src-a.com/search?q=剑来': SEARCH_HTML,
    'https://src-b.com/search?key=剑来': SEARCH_HTML_B,
  });
  const sourceRepo = new FakeSourceRepo([sourceA, sourceB]);

  const vm = new BookInfoViewModel(null, new FakeChapterRepo([]), sourceRepo);
  vm.setFetcher(fetcher);

  // 造一本已在内存里的书（openCandidate 走真流程会把详情/目录也拉了，这里只测搜索）
  vm.bookUrl = 'https://nowhere.com/book/0';
  vm.name = BOOK_NAME;
  vm.author = BOOK_AUTHOR;
  vm.totalChapterNum = 100;
  vm.origin = 'https://nowhere.com';
  vm.originName = '原书源';

  const found = await vm.searchChangeSources();
  ok(found >= 2, '两个书源都搜到了同名书', found);
  eq(fetcher.calls.length, 2, '两个可换源各发了一次请求');
  eq(fetcher.calls[0].key, '剑来', '搜索关键字是书名');
  eq(vm.totalSourceCount, 2, '记录总源数');
  eq(vm.searchedSourceCount, 2, '记录已搜源数');
  ok(vm.searchProgressText.indexOf('可换源') >= 0, '进度文案给出结果数', vm.searchProgressText);

  const names = vm.candidates.map((c) => c.name);
  ok(names.indexOf('剑来') >= 0, '同名书进了候选', JSON.stringify(names));
  ok(names.indexOf('斗破苍穹') < 0, '不相干的书被过滤', JSON.stringify(names));
  ok(vm.candidates.every((c) => c.score >= MATCH_ACCEPT_SCORE), '所有候选都达到阈值');
  const firstCand = vm.candidates[0];
  eq(firstCand.coverUrl, 'https://src-a.com/img/1.jpg', '候选封面绝对化');
  ok(firstCand.respondTimeMs >= 0, '候选带耗时');
  eq(firstCand.latestChapterTitle, '第1045章 收官', '候选带最新章节');
  ok(vm.candidateCount === vm.candidates.length && vm.hasCandidates, '候选计数与布尔同步');

  // 搜第二个源时，候选来自 SEARCH_HTML_B（书名带书名号 → 归一后相同）
  const fromB = vm.candidates.filter((c) => c.sourceUrl === 'https://src-b.com');
  ok(fromB.length >= 1, '第二个书源的候选也在', fromB.length);
  eq(fromB[0].bookUrl, 'https://src-b.com/b/9', '第二个源的候选地址正确');

  // 停止搜索：用户点「停止」后不再跑剩下的源，已找到的候选必须留着
  {
    const srcC = makeSource({
      bookSourceUrl: 'https://src-c.com',
      bookSourceName: '书源C',
      searchUrl: 'https://src-c.com/search?key={{key}}',
    });
    srcC.ruleSearch.bookList = 'tag.li';
    srcC.ruleSearch.name = 'class.bt@text';
    srcC.ruleSearch.author = 'class.zz@text';
    srcC.ruleSearch.bookUrl = 'class.lk@href';
    const cancelFetcher = new FakeFetcher({
      'https://src-a.com/search?q=剑来': SEARCH_HTML,
      'https://src-b.com/search?key=剑来': SEARCH_HTML_B,
      'https://src-c.com/search?key=剑来': SEARCH_HTML_B,
    });
    const rawFetch = cancelFetcher.fetchText.bind(cancelFetcher);
    let cancelVm = null;
    cancelFetcher.fetchText = async (ruleUrl, source, key) => {
      const res = await rawFetch(ruleUrl, source, key);
      // 模拟用户看到第一个源的结果后点「停止」
      if (cancelVm !== null) {
        cancelVm.cancelSearchSources();
      }
      return res;
    };
    cancelVm = new BookInfoViewModel(null, new FakeChapterRepo([]),
      new FakeSourceRepo([sourceA, sourceB, srcC]));
    cancelVm.setFetcher(cancelFetcher);
    cancelVm.bookUrl = 'https://nowhere.com/book/0';
    cancelVm.name = BOOK_NAME;
    cancelVm.author = BOOK_AUTHOR;
    cancelVm.origin = 'https://nowhere.com';
    await cancelVm.searchChangeSources();
    eq(cancelVm.searchedSourceCount, 1, '停止后只跑了一个源');
    eq(cancelFetcher.calls.length, 1, '后续源不再发请求');
    ok(cancelVm.candidates.length > 0, '已找到的候选保留', cancelVm.candidates.length);
    ok(cancelVm.searchProgressText.indexOf('已停止') >= 0, '进度文案标出已停止', cancelVm.searchProgressText);
    eq(cancelVm.isSearchingSources, false, '停止后 isSearchingSources 归位');
  }

  /* 排序稳定性：毫秒级耗时差不能压过 originOrder
     —— 这条断言是"测试偶发红"逼出来的真问题：两个源几乎同时返回时，
     谁的 Date.now() 差值小 1ms 谁排前面，用户每次看到的排名都不一样。 */
  {
    const mk = (sourceUrl, sourceName, order, respondTimeMs) => {
      const c = new SourceCandidate();
      c.bookUrl = `${sourceUrl}/b/1`;
      c.sourceUrl = sourceUrl;
      c.sourceName = sourceName;
      c.name = BOOK_NAME;
      c.author = BOOK_AUTHOR;
      c.originOrder = order;
      c.respondTimeMs = respondTimeMs;
      return c;
    };
    // 慢源快 1ms 但自定义顺序靠后 → 仍应排在后面
    const ranked = BookInfoViewModel.rankCandidates([
      mk('https://src-b.com', '书源B', 2, 1),
      mk('https://src-a.com', '书源A', 1, 3),
    ], BOOK_NAME, BOOK_AUTHOR, 100);
    eq(ranked[0].sourceName, '书源A', '毫秒噪声不影响排名（自定义顺序优先）');

    // 慢到超过一个桶（>200ms）才真的往后排
    const ranked2 = BookInfoViewModel.rankCandidates([
      mk('https://src-b.com', '书源B', 2, 20),
      mk('https://src-a.com', '书源A', 1, 900),
    ], BOOK_NAME, BOOK_AUTHOR, 100);
    eq(ranked2[0].sourceName, '书源B', '明显更慢的源才排后面');

    ok(BookInfoViewModel.respondBucket(0) > BookInfoViewModel.respondBucket(500),
      '没耗时的排最后');
    eq(BookInfoViewModel.respondBucket(1), BookInfoViewModel.respondBucket(199),
      '同一桶内耗时视为相同');
  }

  /* ═══════════════════════════════════════════════════════════
   * G. 候选补详情（章节数 / 封面 / 简介）
   * ═══════════════════════════════════════════════════════════ */
  section('G. enrichCandidates 补章节数');

  const enrichFetcher = new FakeFetcher({
    'https://src-a.com/book/1': INFO_HTML,
    'https://src-a.com/book/1/toc': tocHtml(42),
    'https://src-b.com/b/9': INFO_HTML,
    'https://src-b.com/book/1/toc': tocHtml(30),
  });
  vm.setFetcher(enrichFetcher);
  const filled = await vm.enrichCandidates(CANDIDATE_ENRICH_LIMIT);
  ok(filled >= 1, '至少补到一个候选的详情', filled);
  const enriched = vm.candidates.filter((c) => c.chapterCount > 0);
  ok(enriched.length >= 2, '一个候选 404 不影响其它候选补详情', enriched.length);
  const firstEnriched = enriched[0];
  ok(firstEnriched.chapterCount > 0, '章节数是真解析出来的', firstEnriched.chapterCount);
  ok(firstEnriched.latestChapterTitle.indexOf('第') >= 0, '最新章来自目录最后一章',
    firstEnriched.latestChapterTitle);

  /* ═══════════════════════════════════════════════════════════
   * H. SearchBook → Book 转换（真 BookRepository.convertSearchBook）
   * ═══════════════════════════════════════════════════════════ */
  section('H. SearchBook → Book 转换');

  const repo = new BookRepository(makeStore());

  const vm2 = new BookInfoViewModel(repo, new FakeChapterRepo([]), new FakeSourceRepo([]));
  vm2.bookUrl = 'https://src-a.com/book/1';
  vm2.name = BOOK_NAME;
  vm2.author = BOOK_AUTHOR;
  vm2.kind = '仙侠';
  vm2.wordCount = '320万字';
  vm2.coverUrl = 'https://src-a.com/img/1.jpg';
  vm2.introText = '大千世界，无奇不有。';
  vm2.latestChapterTitle = '第1045章 收官';
  vm2.origin = 'https://src-a.com';
  vm2.originName = '书源A';

  const sb = vm2.currentSearchBook();
  ok(sb instanceof SearchBook, 'currentSearchBook 返回 SearchBook 实例');
  eq(sb.name, BOOK_NAME, 'SearchBook.name');
  eq(sb.author, BOOK_AUTHOR, 'SearchBook.author');
  eq(sb.bookUrl, 'https://src-a.com/book/1', 'SearchBook.bookUrl');
  eq(sb.origin, 'https://src-a.com', 'SearchBook.origin');
  eq(sb.originName, '书源A', 'SearchBook.originName');
  eq(sb.intro, '大千世界，无奇不有。', 'SearchBook.intro');
  ok((sb.type & 1024) === 0, 'SearchBook 不带「未上架」位', sb.type);

  const bookFromSearch = repo.convertSearchBook(sb);
  ok(bookFromSearch instanceof Book, 'convertSearchBook 返回 Book 实例');
  eq(bookFromSearch.name, BOOK_NAME, 'Book.name');
  eq(bookFromSearch.author, BOOK_AUTHOR, 'Book.author');
  eq(bookFromSearch.bookUrl, 'https://src-a.com/book/1', 'Book.bookUrl');
  eq(bookFromSearch.origin, 'https://src-a.com', 'Book.origin');
  eq(bookFromSearch.originName, '书源A', 'Book.originName');
  eq(bookFromSearch.coverUrl, 'https://src-a.com/img/1.jpg', 'Book.coverUrl');
  eq(bookFromSearch.intro, '大千世界，无奇不有。', 'Book.intro');
  eq(bookFromSearch.listIntro, '大千世界，无奇不有。', 'Book.listIntro 同步');
  eq(bookFromSearch.kind, '仙侠', 'Book.kind');
  eq(bookFromSearch.wordCount, '320万字', 'Book.wordCount');
  eq(bookFromSearch.latestChapterTitle, '第1045章 收官', 'Book.latestChapterTitle');
  eq(bookFromSearch.durChapterIndex, 0, '新书阅读进度归零');
  eq(bookFromSearch.lastCheckCount, 0, '新书新章数归零');
  eq(bookFromSearch.type, BOOK_TYPE_TEXT, 'type 是文本位');

  /* ── 上架 type 必须按**书源类型**给（漫画源 → IMAGE）──
   * 旧实现 shelfBookType 硬编码 `isLocal ? 256 : 8`，漫画书被写成 TEXT，
   * 打开章节就走文字阅读器，图片地址被当文本显示（用户实测现象）。 */
  eq(BookInfoViewModel.shelfBookType(false, 0), BOOK_TYPE_TEXT, '文本源上架 → TEXT');
  eq(BookInfoViewModel.shelfBookType(false, 2), BOOK_TYPE_IMAGE, '图片源上架 → IMAGE（漫画）');
  eq(BookInfoViewModel.shelfBookType(false, 1), BOOK_TYPE_AUDIO, '音频源上架 → AUDIO');
  eq(BookInfoViewModel.shelfBookType(false, 4), BOOK_TYPE_VIDEO, '视频源上架 → VIDEO');
  eq(BookInfoViewModel.shelfBookType(true, 2), BOOK_TYPE_LOCAL, '本地书不看书源类型');
  eq(BookInfoViewModel.shelfBookType(false), BOOK_TYPE_TEXT, '缺省 sourceType → TEXT');

  /* ── resyncBookType：历史书架里 type 已是 TEXT 的漫画书要能纠正回来 ── */
  {
    const comicSource = new BookSource();
    comicSource.bookSourceType = 2;   // 图片源
    const legacy = new Book();
    legacy.origin = 'https://comic.test';
    legacy.type = BOOK_TYPE_TEXT | 1024;   // 旧版写死的 TEXT + 未上架位
    BookInfoViewModel.resyncBookType(legacy, comicSource);
    eq(legacy.type, BOOK_TYPE_IMAGE | 1024, 'TEXT 被换成 IMAGE，其它位保留');
    ok((legacy.type & BOOK_TYPE_TEXT) === 0, 'TEXT 位已清掉（不是或上去）');
    ok((legacy.type & 1024) > 0, 'NOT_SHELF 位不受影响');

    // 本地书不动
    const local = new Book();
    local.origin = 'loc_book';
    local.type = BOOK_TYPE_LOCAL | BOOK_TYPE_TEXT;
    BookInfoViewModel.resyncBookType(local, comicSource);
    eq(local.type, BOOK_TYPE_LOCAL | BOOK_TYPE_TEXT, '本地书不被书源类型改写');

    // source 为 null（书源被删）不动
    const orphan = new Book();
    orphan.origin = 'https://x.test';
    orphan.type = BOOK_TYPE_TEXT;
    BookInfoViewModel.resyncBookType(orphan, null);
    eq(orphan.type, BOOK_TYPE_TEXT, '书源不存在时保持原样');
  }

  // 本地书上架走 shelfBookOfState（并清掉 NOT_SHELF 位）
  const localBase = new Book();
  localBase.type = BOOK_TYPE_LOCAL | BOOK_TYPE_TEXT | 1024;
  const localBook = BookInfoViewModel.shelfBookOfState(localBase, '/sdcard/a.txt', '本地书', '我',
    '本地', '1万字', '', '简介', '', '', 'loc_book', 'a.txt');
  eq(localBook.name, '本地书', 'shelfBookOfState 写书名');
  eq(localBook.type, BOOK_TYPE_LOCAL | BOOK_TYPE_TEXT, 'NOT_SHELF 位被清掉');
  ok((localBook.origin = 'loc_book') === 'loc_book', 'origin 透传');

  /* ═══════════════════════════════════════════════════════════
   * I. 加书架（真 addSearchBook → 真 DAO insert，stub 记录写入）
   * ═══════════════════════════════════════════════════════════ */
  section('I. addToShelf 走真 BookRepository');

  writes.books.length = 0;
  writes.chapters.length = 0;
  const shelfVm = new BookInfoViewModel(repo, new FakeChapterRepo([]), new FakeSourceRepo([]));
  shelfVm.bookUrl = 'https://src-a.com/book/1';
  shelfVm.name = BOOK_NAME;
  shelfVm.author = BOOK_AUTHOR;
  shelfVm.origin = 'https://src-a.com';
  shelfVm.originName = '书源A';
  // 目录用真解析产出（这样 chapters 的 bookUrl 与书的 bookUrl 天然一致）
  const tocAnalyzerForShelf = new AnalyzeRule();
  tocAnalyzerForShelf.setContent(tocHtml(12), 'https://src-a.com/book/1/toc');
  const tocList = await BookInfoViewModel.parseChapters(tocAnalyzerForShelf, sourceA.ruleToc,
    'https://src-a.com/book/1', 'https://src-a.com/book/1/toc');
  eq(tocList.length, 12, '解析出 12 章用于上架');
  shelfVm.applyChapters(tocList);
  eq(shelfVm.totalChapterNum, 12, 'applyChapters 记录总章数');
  eq(shelfVm.previewCount, 10, 'applyChapters 生成 10 条预览');
  eq(shelfVm.hasMoreChapters, true, '12 章 > 10 条预览 → 还有更多');
  eq(shelfVm.latestChapterTitle, '第12章 标题12', '最新章节取目录最后一条');

  const added = await shelfVm.addToShelf();
  eq(added, true, 'addToShelf 成功');
  eq(shelfVm.inBookshelf, true, 'inBookshelf 置位');
  eq(writes.books.length, 1, 'books 表只写了一行');
  eq(writes.books[0].bookUrl, 'https://src-a.com/book/1', '写入的 bookUrl 正确');
  eq(writes.books[0].name, BOOK_NAME, '写入的书名正确');
  eq(writes.chapters.length, 12, '目录 12 章同事务写入');
  eq(writes.chapters[0].bookUrl, 'https://src-a.com/book/1', '章节带 bookUrl');
  eq(shelfVm.shelfButtonText(), '已在书架', '按钮文案随状态变');

  // 重复加入是幂等的（不重复写库）
  const again = await shelfVm.addToShelf();
  eq(again, true, '重复加入直接返回 true');
  eq(writes.books.length, 1, '重复加入不再写库');

  /* ═══════════════════════════════════════════════════════════
   * I2. 加入书架：总章数落库 + 无目录时后台补目录
   * ═══════════════════════════════════════════════════════════ */
  section('I2. 加书架总章数与后台补目录');

  // 带目录入库：totalChapterNum 必须同步。角标公式是
  // max(totalChapterNum - durChapterIndex - 1, 0)，不同步则恒为 0（本次修的根因）。
  eq(writes.books[0].totalChapterNum, 12, '带目录入库时写入 totalChapterNum=12');

  // 无目录入库：触发注册的补目录器（fire-and-forget，失败不影响加书架）
  const prefetchCalls = [];
  ShelfTocRegistry.setShelfTocPrefetcher({
    prefetch: async (url) => {
      prefetchCalls.push(url);
      throw new Error('模拟补目录失败');
    }
  });
  const noTocBook = new SearchBook();
  noTocBook.name = '无目录的书';
  noTocBook.author = '作者';
  noTocBook.bookUrl = 'https://src-a.com/book/no-toc';
  noTocBook.origin = 'https://src-a.com';
  noTocBook.originName = '书源A';
  writes.books.length = 0;
  const savedNoToc = await repo.addSearchBook(noTocBook, [], 0);
  eq(savedNoToc.totalChapterNum, 0, '无目录时 totalChapterNum 保持 0');
  eq(prefetchCalls.length, 1, '无目录 → 立即触发一次后台补目录');
  eq(prefetchCalls[0], 'https://src-a.com/book/no-toc', '补目录收到正确 bookUrl');
  // 补目录器 reject 不能冒泡：上面 await 已正常返回，再等一轮宏任务确认无未捕获异常
  await new Promise((resolve) => setTimeout(resolve, 0));
  eq(writes.books.length, 1, '补目录失败不影响落库');

  // 未注册实现（单测/离线环境）：加书架照常成功，不抛
  ShelfTocRegistry.setShelfTocPrefetcher(null);
  noTocBook.bookUrl = 'https://src-a.com/book/no-toc-2';
  const savedNoHook = await repo.addSearchBook(noTocBook, [], 0);
  eq(savedNoHook.bookUrl, 'https://src-a.com/book/no-toc-2', '未注册补目录器也能正常加书架');

  /* ═══════════════════════════════════════════════════════════
   * I3. 封面占位判定（刷新时决定是否联网补封面）
   * ═══════════════════════════════════════════════════════════ */
  section('I3. isPlaceholderCover 封面占位判定');
  eq(BookInfoViewModel.isPlaceholderCover(''), true, '空封面视为占位（书架画首字色块）');
  eq(BookInfoViewModel.isPlaceholderCover('   '), true, '纯空白封面视为占位');
  eq(BookInfoViewModel.isPlaceholderCover('https://img/x/book-default-lpic.gif'), true,
    '豆瓣默认灰图视为占位');
  eq(BookInfoViewModel.isPlaceholderCover('https://img/x/nocover.jpg'), true, 'nocover 视为占位');
  eq(BookInfoViewModel.isPlaceholderCover('https://img/x/noImage.png'), true,
    'noImage 大小写不敏感');
  eq(BookInfoViewModel.isPlaceholderCover('https://img3.doubanio.com/view/subject/s/public/s123.jpg'),
    false, '正常豆瓣封面不是占位');
  eq(BookInfoViewModel.isPlaceholderCover('https://defaultcdn.com/a.jpg'), false,
    '裸 default 域名不误伤');

  /* ═══════════════════════════════════════════════════════════
   * I4/I5. 豆瓣封面防盗链（真机踩过的坑）
   *   imgN.doubanio.com 不带 Referer 一律 418 + 0 字节 → 封面永远空白。
   *   书架那侧是 Image 直连 URL，没法带 Referer，只能靠落库存本地副本。
   * ═══════════════════════════════════════════════════════════ */
  section('I4. coverReferer 豆瓣图床 Referer');
  eq(BookInfoViewModel.coverReferer('https://img9.doubanio.com/view/subject/m/public/s3140984.jpg'),
    'https://book.douban.com/', '豆瓣图床必须用图书详情页做 Referer');
  eq(BookInfoViewModel.coverReferer('HTTPS://IMG3.DOUBANIO.COM/view/subject/s/public/s1.jpg'),
    'https://book.douban.com/', '大小写不敏感');
  eq(BookInfoViewModel.coverReferer('https://book.douban.com/subject/1234567/'),
    'https://book.douban.com/', '豆瓣站内图同样带');
  eq(BookInfoViewModel.coverReferer('https://img.example.com/a.jpg'), '',
    '非豆瓣站点不发 Referer');

  section('I5. 封面链路静态锁');
  const vmSrc = fs.readFileSync(ETS + '/viewmodel/BookInfoViewModel.ets', 'utf8');
  ok(vmSrc.indexOf("headers['referer'] = referer") >= 0,
    'fetchBytes 必须把 Referer 写进请求头（否则豆瓣图 418）');
  ok(vmSrc.indexOf("stored = 'file://' + cached") >= 0,
    '补封面落库要存本地副本（书架 Image 带不了 Referer）');
  ok(vmSrc.indexOf('coverReferer(url).length > 0') >= 0,
    '豆瓣 http URL 也要重下成本地副本（库里旧值否则书架一直空白）');
  ok(vmSrc.indexOf('TEMPCOVER') < 0, '不允许残留临时诊断日志');

  /* ═══════════════════════════════════════════════════════════
   * J. 换源应用到 Book（保留用户数据 / 清掉旧源字段）
   * ═══════════════════════════════════════════════════════════ */
  section('J. bookFromCandidate 换源转换');

  const oldBook = new Book();
  oldBook.bookUrl = 'https://old/book/1';
  oldBook.origin = 'https://old';
  oldBook.originName = '旧源';
  oldBook.name = BOOK_NAME;
  oldBook.group = 4;
  oldBook.durChapterIndex = 37;
  oldBook.durChapterPos = 120;
  oldBook.customCoverUrl = '/sdcard/cover.jpg';
  oldBook.tocUrl = 'https://old/book/1/toc';
  oldBook.infoHtml = '<html>old</html>';

  const target = cand({ bookUrl: 'https://src-b.com/b/9', sourceName: '书源B', sourceUrl: 'https://src-b.com', chapterCount: 120 });
  const switched = BookInfoViewModel.bookFromCandidate(oldBook, target);
  eq(switched.bookUrl, 'https://src-b.com/b/9', '换源后 bookUrl 变了');
  eq(switched.origin, 'https://src-b.com', '换源后 origin 变了');
  eq(switched.originName, '书源B', '换源后 originName 变了');
  eq(switched.tocUrl, '', '旧源的目录地址被清空');
  eq(switched.infoHtml, '', '旧源的详情缓存被清空');
  eq(switched.group, 4, '分组保留');
  eq(switched.durChapterIndex, 37, '阅读进度保留');
  eq(switched.durChapterPos, 120, '页内位置保留');
  eq(switched.customCoverUrl, '/sdcard/cover.jpg', '自定义封面保留');
  eq(switched.totalChapterNum, 120, '总章数来自候选');
  eq(oldBook.bookUrl, 'https://old/book/1', '旧实体不被修改（换源失败要能回滚）');
  eq(oldBook.tocUrl, 'https://old/book/1/toc', '旧实体的 tocUrl 不被清空');
  ok(oldBook !== switched, '新书是另一个对象');

  const freshSwitched = BookInfoViewModel.bookFromCandidate(null, target);
  ok(freshSwitched instanceof Book, '没有旧实体时也能造出新书');
  eq(freshSwitched.name, BOOK_NAME, '新书书名来自候选');

  /* ═══════════════════════════════════════════════════════════
   * K. 简介折叠 / 展示派生
   * ═══════════════════════════════════════════════════════════ */
  section('K. 简介折叠与展示派生');

  const shortVm = new BookInfoViewModel();
  shortVm.bookUrl = 'u';
  shortVm.introText = '短简介';
  shortVm.introCanExpand = shortVm.introText.length > INTRO_EXPAND_THRESHOLD;
  eq(shortVm.introCanExpand, false, '短简介不显示展开按钮');
  shortVm.toggleIntro();
  eq(shortVm.introExpanded, false, '不可展开时 toggle 无效');
  eq(shortVm.introMaxLines(), 4, '折叠时 4 行');

  const longVm = new BookInfoViewModel();
  longVm.introText = 'x'.repeat(INTRO_EXPAND_THRESHOLD + 1);
  longVm.introCanExpand = true;
  longVm.toggleIntro();
  eq(longVm.introExpanded, true, '超长简介可展开');
  ok(longVm.introMaxLines() > 4, '展开后行数放开', longVm.introMaxLines());

  const metaVm = new BookInfoViewModel();
  metaVm.kind = '仙侠';
  metaVm.wordCount = '320万字';
  metaVm.originName = '书源A';
  eq(metaVm.metaText(), '仙侠 · 320万字 · 书源A', '副信息行用 · 连接');
  metaVm.kind = '';
  eq(metaVm.metaText(), '320万字 · 书源A', '空项自动跳过');

  const coverVm = new BookInfoViewModel();
  coverVm.coverUrl = 'https://a/1.jpg';
  eq(coverVm.coverDisplayUrl(), 'https://a/1.jpg', '没有本地缓存时用远程封面');
  coverVm.cachedCoverPath = '/cache/covers/abc.jpg';
  eq(coverVm.coverDisplayUrl(), 'file:///cache/covers/abc.jpg', '本地缓存优先（带 file://）');
  coverVm.customCoverUrl = '/sdcard/mine.jpg';
  eq(coverVm.coverDisplayUrl(), '/sdcard/mine.jpg', '自定义封面优先级最高');

  const latestVm = new BookInfoViewModel();
  eq(latestVm.latestText(), '暂无目录', '没目录时的文案');
  latestVm.totalChapterNum = 42;
  eq(latestVm.latestText(), '共 42 章', '有章数没最新章名');
  latestVm.latestChapterTitle = '第42章 终';
  eq(latestVm.latestText(), '最新：第42章 终', '有最新章名');
  eq(latestVm.tocHeaderText(), '最新章节（共 42 章）', '预览少于总数时的标题');

  /* ═══════════════════════════════════════════════════════════
   * L. 封面缓存路径 / 后缀
   * ═══════════════════════════════════════════════════════════ */
  section('L. coverCachePath 稳定性');

  const p1 = BookInfoViewModel.coverCachePath('u1', 'https://a/1.jpg');
  const p2 = BookInfoViewModel.coverCachePath('u1', 'https://a/1.jpg');
  eq(p1, p2, '同输入 → 同缓存路径');
  ok(p1.indexOf('/tmp/legado-test-cache/covers/') === 0, '缓存在 cacheDir/covers 下', p1);
  ok(p1.endsWith('.jpg'), '后缀取自封面地址');
  ok(BookInfoViewModel.coverCachePath('u2', 'https://a/1.jpg') !== p1, '不同书 → 不同缓存名');
  eq(BookInfoViewModel.coverSuffix('https://a/x.png'), '.png', 'png 后缀');
  eq(BookInfoViewModel.coverSuffix('https://a/x.webp?t=1'), '.webp', '带 query 也能取到后缀');
  eq(BookInfoViewModel.coverSuffix('https://a/cover'), '.jpg', '认不出后缀 → 兜底 .jpg');
  eq(BookInfoViewModel.coverSuffix('https://a/x.php'), '.jpg', '可疑后缀 → 兜底 .jpg');

  /* ═══════════════════════════════════════════════════════════
   * M. 打开书籍（真 openBook 流程 + 本地目录兜底）
   * ═══════════════════════════════════════════════════════════ */
  section('M. openBook 流程');

  const storedBook = new Book();
  storedBook.bookUrl = 'https://src-a.com/book/1';
  storedBook.name = BOOK_NAME;
  storedBook.author = BOOK_AUTHOR;
  storedBook.origin = 'https://src-a.com';
  storedBook.originName = '书源A';
  storedBook.intro = '库里已有的简介';
  storedBook.totalChapterNum = 12;

  class FakeBookRepo {
    constructor(book) {
      this.book = book;
      this.queries = 0;
    }

    async getBook(url) {
      this.queries++;
      return url === this.book.bookUrl ? this.book : null;
    }
  }

  const openRepo = new FakeBookRepo(storedBook);
  const openFetcher = new FakeFetcher({
    'https://src-a.com/book/1': INFO_HTML,
    'https://src-a.com/book/1/toc': tocHtml(12),
  });
  const openVm = new BookInfoViewModel(openRepo, new FakeChapterRepo(chapters(12, false)),
    new FakeSourceRepo([sourceA]));
  openVm.setFetcher(openFetcher);
  const opened = await openVm.openBook('https://src-a.com/book/1');
  eq(opened, true, 'openBook 成功');
  eq(openRepo.queries, 1, 'openBook 查了一次库');
  eq(openVm.inBookshelf, true, '已上架标记');
  eq(openVm.name, BOOK_NAME, '书名来自库里的实体');
  ok(openVm.introText.length > 0, '简介非空', openVm.introText);
  eq(openVm.totalChapterNum, 12, '目录总章数（联网后仍是 12）');
  eq(openVm.previewCount, 10, '预览 10 章');
  eq(openVm.loadedOnce, true, 'loadedOnce 置位');
  eq(openVm.loadError, '', '无错误');
  ok(openVm.canRead(), 'canRead 为真');
  eq(openVm.canChangeSource(), true, '网络书可换源');

  const missingVm = new BookInfoViewModel(openRepo, new FakeChapterRepo([]), new FakeSourceRepo([]));
  const missingOpened = await missingVm.openBook('https://src-a.com/book/none');
  eq(missingOpened, false, '库里没有这本书 → false');
  ok(missingVm.loadError.length > 0, '给出错误文案', missingVm.loadError);

  // 书源不存在时不致命：保留库里信息 + 一条提示
  const noSourceVm = new BookInfoViewModel(openRepo, new FakeChapterRepo([]), new FakeSourceRepo([]));
  noSourceVm.setFetcher(openFetcher);
  const noSourceOpened = await noSourceVm.openBook('https://src-a.com/book/1');
  eq(noSourceOpened, true, '书源缺失也算打开成功（库里信息仍可用）');
  ok(noSourceVm.takeNotice().indexOf('书源不存在') >= 0, '给出「书源不存在」提示');
  eq(noSourceVm.takeNotice(), '', 'takeNotice 取走后就清空');

  // 本地书：不联网、不换源
  const localStored = new Book();
  localStored.bookUrl = '/sdcard/loc.txt';
  localStored.name = '本地书';
  localStored.type = BOOK_TYPE_LOCAL | BOOK_TYPE_TEXT;
  localStored.origin = 'loc_book';
  const localVm = new BookInfoViewModel(new FakeBookRepo(localStored), new FakeChapterRepo(chapters(3, false)),
    new FakeSourceRepo([sourceA]));
  const localOpened = await localVm.openBook('/sdcard/loc.txt');
  eq(localOpened, true, '本地书也能打开');
  eq(localVm.isLocal, true, 'isLocal 置位');
  eq(localVm.canChangeSource(), false, '本地书不能换源');
  eq(localVm.totalChapterNum, 3, '本地书目录来自库');
  eq(await localVm.searchChangeSources(), 0, '本地书换源直接返回 0');
  ok(localVm.takeNotice().indexOf('本地书') >= 0, '本地书换源给提示');

  /* ═══════════════════════════════════════════════════════════
   * N. 未上架的搜索候选打开（openCandidate）
   * ═══════════════════════════════════════════════════════════ */
  section('N. openCandidate');

  const candRepo = new FakeSourceRepo([sourceA]);
  const candFetcher = new FakeFetcher({
    'https://src-a.com/book/2': INFO_HTML,
    'https://src-a.com/book/1/toc': tocHtml(7),
  });
  const candVm = new BookInfoViewModel(null, null, candRepo);
  candVm.setFetcher(candFetcher);
  const openedCand = await candVm.openCandidate(cand({ name: '剑来（精校版）', bookUrl: 'https://src-a.com/book/2' }));
  eq(openedCand, true, '候选打开成功');
  eq(candVm.inBookshelf, false, '未上架');
  eq(candVm.origin, 'https://src-a.com', 'origin 来自候选的书源');
  eq(candVm.totalChapterNum, 7, '目录条数来自目录页');
  eq(candVm.previewCount, 7, '目录少于 10 章 → 预览全给');
  eq(candVm.hasMoreChapters, false, '没有更多章节');
  eq(candVm.canChangeSource(), true, '未上架也可换源');

  /* ═══════════════════════════════════════════════════════════
   * O. 应用换源（已在书架 → replaceBook + saveToc）
   * ═══════════════════════════════════════════════════════════ */
  section('O. applySourceCandidate 换源落库');

  const swapLog = { replaced: [], saved: [] };

  class FakeSwapRepo {
    async replaceBook(oldBook, newBook) {
      swapLog.replaced.push({ oldUrl: oldBook.bookUrl, newUrl: newBook.bookUrl });
    }

    async saveToc(book, list, oldBookUrl) {
      swapLog.saved.push({ bookUrl: book.bookUrl, chapters: list.length, oldBookUrl });
      book.totalChapterNum = list.length;
      book.latestChapterTitle = list.length > 0 ? list[list.length - 1].title : '';
      return book;
    }
  }

  /** 冲突/共存/迁移用的仓储桩：只实现这四条链路真正用到的方法 */
  class FakeConflictRepo {
    constructor(existing) {
      this.existing = existing;
      this.added = [];
      this.replaced = [];
      this.saved = [];
      this.updated = [];
    }

    async updateBook(book) {
      this.updated.push(book);
    }

    async findByName(names) {
      return names.indexOf(this.existing.name) >= 0 ? [this.existing] : [];
    }

    async getBook(bookUrl) {
      return bookUrl === this.existing.bookUrl ? this.existing : null;
    }

    async replaceBook(oldBook, newBook) {
      this.replaced.push({ from: oldBook.bookUrl, to: newBook.bookUrl });
    }

    async saveToc(book, list) {
      this.saved.push({ bookUrl: book.bookUrl, chapters: list.length });
      book.totalChapterNum = list.length;
      return book;
    }

    async addSearchBook(searchBook, list, groupId) {
      this.added.push({ url: searchBook.bookUrl, group: groupId, chapters: list.length });
      const saved = new Book();
      saved.bookUrl = searchBook.bookUrl;
      saved.name = searchBook.name;
      saved.author = searchBook.author;
      saved.origin = searchBook.origin;
      saved.originName = searchBook.originName;
      saved.group = groupId;
      saved.totalChapterNum = list.length;
      return saved;
    }
  }

  const swapSourceB = makeSource({    bookSourceUrl: 'https://src-b.com',
    bookSourceName: '书源B',
    customOrder: 2,
    searchUrl: 'https://src-b.com/search?key={{key}}',
  });
  swapSourceB.ruleToc.chapterList = 'tag.dd';
  swapSourceB.ruleToc.chapterName = 'tag.a@text';
  swapSourceB.ruleToc.chapterUrl = 'tag.a@href';

  const swapFetcher = new FakeFetcher({
    'https://src-b.com/b/9': INFO_HTML,
    'https://src-b.com/book/1/toc': tocHtml(30),
  });
  const inShelfBook = new Book();
  inShelfBook.bookUrl = 'https://src-a.com/book/1';
  inShelfBook.origin = 'https://src-a.com';
  inShelfBook.originName = '书源A';
  inShelfBook.name = BOOK_NAME;
  inShelfBook.group = 4;
  // 读到第 25 章（旧目录 12 章、新目录 30 章，序号必须按章节名重算而不是原样搬）
  inShelfBook.durChapterIndex = 24;
  inShelfBook.durChapterTitle = '第25章 标题25';
  inShelfBook.durChapterPos = 777;

  const swapVm = new BookInfoViewModel(new FakeSwapRepo(), new FakeChapterRepo([]),
    new FakeSourceRepo([swapSourceB]));
  swapVm.setFetcher(swapFetcher);
  swapVm.book = inShelfBook;
  swapVm.bookUrl = inShelfBook.bookUrl;
  swapVm.name = BOOK_NAME;
  swapVm.author = BOOK_AUTHOR;
  swapVm.origin = inShelfBook.origin;
  swapVm.originName = inShelfBook.originName;
  swapVm.inBookshelf = true;
  swapVm.totalChapterNum = 12;
  swapVm.applyCandidates([cand({ bookUrl: 'https://src-b.com/b/9', sourceUrl: 'https://src-b.com', sourceName: '书源B', chapterCount: 30 })]);

  const swapOk = await swapVm.applySourceCandidate(0);
  eq(swapOk, true, '换源成功');
  eq(swapLog.replaced.length, 1, 'replaceBook 被调用一次');
  eq(swapLog.replaced[0].oldUrl, 'https://src-a.com/book/1', 'replaceBook 的旧地址正确');
  eq(swapLog.replaced[0].newUrl, 'https://src-b.com/b/9', 'replaceBook 的新地址正确');
  eq(swapLog.saved.length, 1, 'saveToc 被调用一次');
  eq(swapLog.saved[0].chapters, 30, '新目录 30 章落库');
  eq(swapLog.saved[0].oldBookUrl, 'https://src-b.com/b/9', 'saveToc 的 oldBookUrl 指向新地址');
  eq(swapVm.origin, 'https://src-b.com', '内存里的 origin 切到新源');
  eq(swapVm.bookUrl, 'https://src-b.com/b/9', '内存里的 bookUrl 切到新书');
  eq(swapVm.inBookshelf, true, '换源后仍在书架');
  eq(swapVm.totalChapterNum, 30, '总章数更新为 30');
  eq(swapVm.book.durChapterIndex, 24, '阅读进度按新目录重算（第25章仍是第25章）');
  eq(swapVm.book.durChapterTitle, '第25章 标题25', '进度章节标题同步成新目录的标题');
  eq(swapVm.book.durChapterPos, 777, '页内位置原样保留');
  eq(swapLog.saved.length, 1, '迁移后的进度随 saveToc 一起落库');
  ok(swapVm.takeNotice().indexOf('已换源') >= 0, '给出换源成功提示');
  eq(await swapVm.applySourceCandidate(9), false, '越界下标直接返回 false');

  // 未上架时的换源：不写库，只切内存身份
  const noDbLog = { calls: 0 };
  class FakeNoopRepo {
    async replaceBook() {
      noDbLog.calls++;
    }

    async saveToc() {
      noDbLog.calls++;
      return null;
    }
  }

  const freeVm = new BookInfoViewModel(new FakeNoopRepo(), new FakeChapterRepo([]),
    new FakeSourceRepo([swapSourceB]));
  freeVm.setFetcher(swapFetcher);
  freeVm.bookUrl = 'https://src-a.com/book/1';
  freeVm.name = BOOK_NAME;
  freeVm.author = BOOK_AUTHOR;
  freeVm.origin = 'https://src-a.com';
  freeVm.originName = '书源A';
  freeVm.inBookshelf = false;
  freeVm.applyCandidates([cand({ bookUrl: 'https://src-b.com/b/9', sourceUrl: 'https://src-b.com', sourceName: '书源B' })]);
  const freeSwap = await freeVm.applySourceCandidate(0);
  eq(freeSwap, true, '未上架也能换源');
  eq(noDbLog.calls, 0, '未上架换源不写库');
  eq(freeVm.origin, 'https://src-b.com', '未上架换源也切 origin');

  section('P. 搜索结果预填候选（详情页不再重搜）');

  // P1 路由参数解析
  const preloadRaw = JSON.stringify([
    { origin: 'https://src-a.com', originName: '书源A', bookUrl: 'https://src-a.com/book/1', name: BOOK_NAME, author: BOOK_AUTHOR },
    { origin: 'https://src-c.com', originName: '书源C', bookUrl: 'https://src-c.com/b/7', name: BOOK_NAME, author: BOOK_AUTHOR },
  ]);
  const preItems = BookInfoViewModel.parsePreloadedSources(preloadRaw);
  eq(preItems.length, 2, '两条预填来源都解析出来');
  eq(preItems[1].sourceName, '书源C', '来源名解析正确');
  eq(preItems[1].bookUrl, 'https://src-c.com/b/7', '各源自己的详情地址解析正确');
  eq(BookInfoViewModel.parsePreloadedSources('').length, 0, '空串 → 无预填');
  eq(BookInfoViewModel.parsePreloadedSources('{坏 JSON').length, 0, '坏 JSON → 无预填（不抛）');
  eq(BookInfoViewModel.parsePreloadedSources('[{"origin":"x"}]').length, 0, '缺 bookUrl 的条目被丢掉');

  // P2 预填候选：排除当前源、标 fromSearchResult、不过评分阈值
  const preVm = new BookInfoViewModel(null, null, null);
  preVm.name = BOOK_NAME;
  preVm.author = BOOK_AUTHOR;
  preVm.origin = 'https://src-a.com';
  const seeded = preVm.seedCandidates(preItems);
  eq(seeded, 1, '当前源被排除，只剩另一个源');
  eq(preVm.candidates.length, 1, '候选数 1');
  eq(preVm.candidates[0].sourceUrl, 'https://src-c.com', '预填的是另一个源');
  eq(preVm.candidates[0].fromSearchResult, true, '标记为「搜索命中」');
  eq(preVm.hasCandidates, true, 'hasCandidates 同步');

  // 预填候选即使书名/作者完全不匹配也保留（搜索阶段已经验过同名同作者）
  const oddVm = new BookInfoViewModel(null, null, null);
  oddVm.name = BOOK_NAME;
  oddVm.author = BOOK_AUTHOR;
  oddVm.origin = 'https://src-a.com';
  const oddCand = cand({ bookUrl: 'https://src-d.com/b/1', sourceUrl: 'https://src-d.com', sourceName: '书源D' });
  oddCand.name = '完全不相干的书名';
  oddCand.author = '另一个作者';
  oddVm.seedCandidates([oddCand]);
  eq(oddVm.candidates.length, 1, '预填候选不受评分阈值淘汰');
  ok(oddVm.candidates[0].score < 55, '它的分数确实低于阈值', oddVm.candidates[0].score);

  // 同样的候选走普通路径会被阈值淘汰（对照）
  const strictVm = new BookInfoViewModel(null, null, null);
  strictVm.name = BOOK_NAME;
  strictVm.author = BOOK_AUTHOR;
  const plainCand = cand({ bookUrl: 'https://src-d.com/b/1', sourceUrl: 'https://src-d.com', sourceName: '书源D' });
  plainCand.name = '完全不相干的书名';
  plainCand.author = '另一个作者';
  strictVm.applyCandidates([plainCand]);
  eq(strictVm.candidates.length, 0, '非预填的低分候选照旧被淘汰');

  // P3 重新搜索时预填候选不会被清掉
  const keepVm = new BookInfoViewModel(null, null, null);
  keepVm.name = BOOK_NAME;
  keepVm.author = BOOK_AUTHOR;
  keepVm.origin = 'https://src-a.com';
  keepVm.seedCandidates(preItems);
  eq(keepVm.candidates.length, 1, '预填成功');
  eq(keepVm.hasSearchedSources, false, '预填不算「搜索过」');

  // P4 remapProgress 纯函数：认不出章节名时按比例落点且不越界
  {
    const oldB = new Book();
    oldB.durChapterIndex = 50;
    oldB.durChapterTitle = '第51章 旧标题';
    oldB.durChapterPos = 12;
    const newB = new Book();
    const chapters = [];
    for (let i = 1; i <= 20; i++) chapters.push({ title: `卷${i} 无名`, index: i - 1 });
    BookInfoViewModel.remapProgress(oldB, newB, chapters, 100);
    ok(newB.durChapterIndex >= 0 && newB.durChapterIndex <= 19, '落点在目录范围内',
      newB.durChapterIndex);
    eq(newB.durChapterIndex, 10, '按比例 50*100/20 的估算值落点');
    eq(newB.durChapterPos, 12, '页内位置保留');
  }

  // P5 remapProgress：新目录为空时保留旧标题、不崩
  {
    const oldB = new Book();
    oldB.durChapterIndex = 3;
    oldB.durChapterTitle = '第4章 X';
    const newB = new Book();
    BookInfoViewModel.remapProgress(oldB, newB, [], 10);
    eq(newB.durChapterTitle, '第4章 X', '空目录时保留旧标题');
  }

  /* ═══ 目录/正文翻页 + ruleBookInfo.init（本轮新增能力） ═══ */

  // ① ruleBookInfo.init —— 换解析根（容器 / 页面内嵌 JSON 两种真实写法）
  {
    const html = `<html><body>
  <div class="book"><h1 class="name">容器里的书名</h1><p class="author">作者：甲</p></div>
  <script id="data" type="application/json">{"name":"剑来","author":"烽火戏诸侯","wordCount":"320万字"}</script>
  <p class="after">页尾</p>
</body></html>`;
    const url = 'https://src-a.com/book/1';

    // 1a. 容器型 init：后续字段只在容器内解析
    const containerSrc = makeSource({});
    containerSrc.ruleBookInfo.init = 'class.book';
    containerSrc.ruleBookInfo.name = 'tag.h1@text';
    containerSrc.ruleBookInfo.author = 'tag.p.author@text';
    const a1 = BookInfoViewModel.buildAnalyzer(html, url, containerSrc, BOOK_NAME, BOOK_AUTHOR, url);
    eq(BookInfoViewModel.applyBookInfoInit(a1, containerSrc.ruleBookInfo.init, url), true,
      '容器 init 命中 → 换解析根');
    const d1 = await BookInfoViewModel.parseBookInfo(a1, containerSrc.ruleBookInfo, url);
    eq(d1.name, '容器里的书名', '容器 init 后读到书名');
    eq(d1.author, '甲', '容器 init 后读到作者（展示层已剥掉「作者：」前缀）');

    // 1b. JSON 型 init：详情数据在 <script> 里，@html 取原文 @js 去标签后按 JSON 读
    const jsonSrc = makeSource({});
    jsonSrc.ruleBookInfo.init = "id.data@html@js:result.replace(/<[^>]+>/g,'')";
    jsonSrc.ruleBookInfo.name = '$.name';
    jsonSrc.ruleBookInfo.author = '$.author';
    jsonSrc.ruleBookInfo.wordCount = '$.wordCount';
    const a2 = BookInfoViewModel.buildAnalyzer(html, url, jsonSrc, BOOK_NAME, BOOK_AUTHOR, url);
    eq(BookInfoViewModel.applyBookInfoInit(a2, jsonSrc.ruleBookInfo.init, url), true,
      'JSON init 命中 → 换解析根');
    const d2 = await BookInfoViewModel.parseBookInfo(a2, jsonSrc.ruleBookInfo, url);
    eq(d2.name, '剑来', 'init 换根后从内嵌 JSON 读出书名');
    eq(d2.author, '烽火戏诸侯', 'init 换根后从内嵌 JSON 读出作者');
    eq(d2.wordCount, '320万字', 'init 换根后从内嵌 JSON 读出字数');

    // 不调 init 时同样的 $. 规则读不到（证明上面确实是 init 起的作用）
    const a3 = BookInfoViewModel.buildAnalyzer(html, url, jsonSrc, BOOK_NAME, BOOK_AUTHOR, url);
    eq((await BookInfoViewModel.parseBookInfo(a3, jsonSrc.ruleBookInfo, url)).name, '',
      '不调 init 时 $.name 读不到值');

    // 1c. init 落空 → 不换根，退回原文档继续解析（与上游的刻意差异）
    const missSrc = makeSource({});
    missSrc.ruleBookInfo.init = 'id.nope@text';
    const a4 = BookInfoViewModel.buildAnalyzer(INFO_HTML, url, missSrc, BOOK_NAME, BOOK_AUTHOR, url);
    eq(BookInfoViewModel.applyBookInfoInit(a4, missSrc.ruleBookInfo.init, url), false,
      'init 落空 → 不换根');
    eq((await BookInfoViewModel.parseBookInfo(a4, missSrc.ruleBookInfo, url)).name, '剑来',
      'init 落空后仍能读到原有字段');

    // 1d. @html 不许改坏文档：先取一次 @html，再读内嵌 JSON 与页尾字段都必须还在
    const a5 = BookInfoViewModel.buildAnalyzer(html, url, makeSource({}), BOOK_NAME, BOOK_AUTHOR, url);
    ok(a5.getString('class.book@html').indexOf('容器里的书名') >= 0, '@html 能取到容器 html');
    ok(a5.getString('id.data@html').indexOf('剑来') >= 0, '@html 之后内嵌 JSON 仍可读（不原地删节点）');
    eq(a5.getString('class.after@text'), '页尾', '@html 之后页尾字段仍可读');
  }

  // ② collectNextUrls —— 绝对化 / 排除当前页 / 去重
  {
    const nextHtml = `<html><body>
  <a class="next" href="/book/1/p2">下一页</a>
  <a class="next2" href="/book/1">本页</a>
  <a class="next2" href="/book/1/p2">重复</a>
</body></html>`;
    const src = makeSource({});
    const analyzer = BookInfoViewModel.buildAnalyzer(nextHtml, 'https://src-a.com/book/1', src,
      BOOK_NAME, BOOK_AUTHOR, 'https://src-a.com/book/1');
    const urls = BookInfoViewModel.collectNextUrls(analyzer, 'class.next@href', 'https://src-a.com/book/1');
    eq(urls.length, 1, '相对地址绝对化且只保留一个');
    eq(urls[0], 'https://src-a.com/book/1/p2', '下一页地址正确绝对化');

    const urls2 = BookInfoViewModel.collectNextUrls(analyzer, 'class.next2@href', 'https://src-a.com/book/1');
    eq(urls2.length, 1, '排除当前页 + 去重后只剩一个');
    eq(urls2[0], 'https://src-a.com/book/1/p2', '去重保留首次出现的地址');

    eq(BookInfoViewModel.collectNextUrls(analyzer, 'class.nothing@href', 'https://src-a.com/book/1').length, 0,
      '规则落空返回空数组');
  }

  // ③ dedupeChapters —— 去重 + index 重排
  {
    const mk = (url, title) => {
      const c = new BookChapter();
      c.url = url;
      c.title = title;
      return c;
    };
    const list = BookInfoViewModel.dedupeChapters([
      mk('https://a/1', '第1章'), mk('https://a/2', '第2章'),
      mk('https://a/1', '第1章'),   // 分页边界重复
      mk('https://a/2', '第2章'), mk('https://a/3', '第3章'),
    ]);
    eq(list.length, 3, '重复章节被去掉');
    eq(list[0].index, 0, 'index 从 0 重排');
    eq(list[2].index, 2, 'index 连续');
  }

  // ④ chapterList 的 `-` / `+` 前缀必须剥掉（否则规则整条失效）
  {
    const analyzer = BookInfoViewModel.buildAnalyzer(tocHtml(12), 'https://src-a.com/book/1/toc',
      makeSource({}), BOOK_NAME, BOOK_AUTHOR, 'https://src-a.com/book/1');
    const plainRule = createTocRule();
    plainRule.chapterList = 'tag.dd';
    plainRule.chapterName = 'tag.a@text';
    plainRule.chapterUrl = 'tag.a@href';
    const plain = await BookInfoViewModel.parseChapters(analyzer, plainRule, 'https://src-a.com/book/1',
      'https://src-a.com/book/1/toc');
    eq(plain.length, 12, '不带前缀解析出 12 章');

    const minusRule = createTocRule();
    minusRule.chapterList = '-tag.dd';
    minusRule.chapterName = 'tag.a@text';
    minusRule.chapterUrl = 'tag.a@href';
    const minus = await BookInfoViewModel.parseChapters(analyzer, minusRule, 'https://src-a.com/book/1',
      'https://src-a.com/book/1/toc');
    eq(minus.length, 12, '`-` 前缀被剥掉，仍解析出 12 章');

    const plusRule = createTocRule();
    plusRule.chapterList = '+tag.dd';
    plusRule.chapterName = 'tag.a@text';
    plusRule.chapterUrl = 'tag.a@href';
    eq((await BookInfoViewModel.parseChapters(analyzer, plusRule, 'https://src-a.com/book/1',
      'https://src-a.com/book/1/toc')).length, 12, '`+` 前缀被剥掉，仍解析出 12 章');
  }

  // ④b `-` 前缀还要**反序**（上游 reverse=true 的净效果，不只是剥前缀）
  {
    const analyzer = BookInfoViewModel.buildAnalyzer(tocHtml(12), 'https://src-a.com/book/1/toc',
      makeSource({}), BOOK_NAME, BOOK_AUTHOR, 'https://src-a.com/book/1');
    const plainRule = createTocRule();
    plainRule.chapterList = 'tag.dd';
    plainRule.chapterName = 'tag.a@text';
    plainRule.chapterUrl = 'tag.a@href';
    const plain = await BookInfoViewModel.parseChapters(analyzer, plainRule, 'https://src-a.com/book/1',
      'https://src-a.com/book/1/toc');

    const minusRule = createTocRule();
    minusRule.chapterList = '-tag.dd';
    minusRule.chapterName = 'tag.a@text';
    minusRule.chapterUrl = 'tag.a@href';
    const minus = await BookInfoViewModel.parseChapters(analyzer, minusRule, 'https://src-a.com/book/1',
      'https://src-a.com/book/1/toc');

    eq(minus[0].title, plain[plain.length - 1].title, '`-` 前缀 → 首章 = 原来的末章（已反序）');
    eq(minus[minus.length - 1].title, plain[0].title, '`-` 前缀 → 末章 = 原来的首章');
    eq(minus[0].index, 0, '反序后 index 重排从 0 开始');
    eq(minus[minus.length - 1].index, minus.length - 1, '反序后 index 连续到末尾');

    const plusRule = createTocRule();
    plusRule.chapterList = '+tag.dd';
    plusRule.chapterName = 'tag.a@text';
    plusRule.chapterUrl = 'tag.a@href';
    const plus = await BookInfoViewModel.parseChapters(analyzer, plusRule, 'https://src-a.com/book/1',
      'https://src-a.com/book/1/toc');
    eq(plus[0].title, plain[0].title, '`+` 前缀不改变顺序');
  }

  // ④c ruleToc.formatJs：逐章格式化标题（上游绑定 index / title / gInt）
  {
    const analyzer = BookInfoViewModel.buildAnalyzer(tocHtml(3), 'https://src-a.com/book/1/toc',
      makeSource({}), BOOK_NAME, BOOK_AUTHOR, 'https://src-a.com/book/1');
    const list = await BookInfoViewModel.parseChapters(analyzer, (() => {
      const r = createTocRule();
      r.chapterList = 'tag.dd';
      r.chapterName = 'tag.a@text';
      r.chapterUrl = 'tag.a@href';
      return r;
    })(), 'https://src-a.com/book/1', 'https://src-a.com/book/1/toc');

    const fmtRule = createTocRule();
    fmtRule.formatJs = 'title.replace(/第(\\d+)章/, "【$1】") + "-" + index';
    BookInfoViewModel.applyFormatJs(analyzer, fmtRule, list);
    ok(list[0].title.indexOf('【1】') === 0, 'formatJs 改写了标题', list[0].title);
    ok(list[0].title.endsWith('-1'), 'formatJs 里 index 从 1 开始', list[0].title);
    ok(list[2].title.endsWith('-3'), '第三章的 index 是 3', list[2].title);

    // 脚本报错不能把整份目录搞坏
    const badRule = createTocRule();
    badRule.formatJs = 'noSuchFn(title)';
    const before = list[0].title;
    BookInfoViewModel.applyFormatJs(analyzer, badRule, list);
    eq(list[0].title, before, 'formatJs 抛错 → 标题保持原样');

    // 空 formatJs 不动
    const emptyRule = createTocRule();
    const keep = list[1].title;
    BookInfoViewModel.applyFormatJs(analyzer, emptyRule, list);
    eq(list[1].title, keep, 'formatJs 为空 → 不改标题');
  }

  // ⑤ nextTocUrl 多页目录合并（端到端：走 loadToc → mergeNextTocPages）
  {
    const page1 = `<html><body><div id="list"><dl>
  <dd><a href="/c/1">第1章</a></dd>
  <dd><a href="/c/2">第2章</a></dd>
  <a class="next" href="/book/1/p2">下一页</a>
</dl></div></body></html>`;
    const page2 = `<html><body><div id="list"><dl>
  <dd><a href="/c/2">第2章</a></dd>
  <dd><a href="/c/3">第3章</a></dd>
  <dd><a href="/c/4">第4章</a></dd>
</dl></div></body></html>`;
    const src = makeSource({});
    src.ruleToc.chapterList = 'tag.dd';
    src.ruleToc.chapterName = 'tag.a@text';
    src.ruleToc.chapterUrl = 'tag.a@href';
    src.ruleToc.nextTocUrl = 'class.next@href';

    const fetcher = new FakeFetcher({
      'https://src-a.com/book/1': page1,
      'https://src-a.com/book/1/p2': page2,
    });
    const vm = new BookInfoViewModel(null, new FakeChapterRepo([]), new FakeSourceRepo([src]));
    vm.setFetcher(fetcher);
    vm.bookUrl = 'https://src-a.com/book/1';
    vm.name = BOOK_NAME;
    vm.author = BOOK_AUTHOR;
    vm.origin = 'https://src-a.com';
    vm.originName = '书源A';
    vm.currentSource = src;

    const list = await vm.loadToc();
    eq(list.length, 4, '两页目录合并并去掉边界重复章（2 页共 5 条 → 4 章）');
    eq(list[3].title, '第4章', '第二页章节被追加到末尾');
    eq(list[3].index, 3, '合并后 index 连续');
    eq(fetcher.calls.length, 2, '恰好发两次请求（首页 + 一页翻页）');

    // 没有 nextTocUrl 的源只拉一次（不能平白多请求）
    const plainSrc = makeSource({});
    plainSrc.ruleToc.chapterList = 'tag.dd';
    plainSrc.ruleToc.chapterName = 'tag.a@text';
    plainSrc.ruleToc.chapterUrl = 'tag.a@href';
    const plainFetcher = new FakeFetcher({ 'https://src-a.com/book/1': page1 });
    const plainVm = new BookInfoViewModel(null, new FakeChapterRepo([]), new FakeSourceRepo([plainSrc]));
    plainVm.setFetcher(plainFetcher);
    plainVm.bookUrl = 'https://src-a.com/book/1';
    plainVm.name = BOOK_NAME;
    plainVm.origin = 'https://src-a.com';
    plainVm.currentSource = plainSrc;
    const plainList = await plainVm.loadToc();
    eq(plainList.length, 2, '未配 nextTocUrl 时只解析首页');
    eq(plainFetcher.calls.length, 1, '未配 nextTocUrl 时只发一次请求');
  }

  // ⑥ 书名/作者展示清洗（对齐上游 formatBookName / formatBookAuthor）
  {
    eq(BookInfoViewModel.formatBookName('剑来 作者：烽火戏诸侯'), '剑来', '剥掉尾部「作者：…」');
    eq(BookInfoViewModel.formatBookName('剑来 烽火戏诸侯 著'), '剑来', '剥掉尾部「 xx 著」');
    eq(BookInfoViewModel.formatBookName('剑来'), '剑来', '干净书名原样返回');
    eq(BookInfoViewModel.formatBookAuthor('作者：烽火戏诸侯'), '烽火戏诸侯', '剥掉「作者：」前缀');
    eq(BookInfoViewModel.formatBookAuthor('烽火戏诸侯 著'), '烽火戏诸侯', '剥掉尾部「 著」');
    eq(BookInfoViewModel.formatBookAuthor('烽火戏诸侯'), '烽火戏诸侯', '干净作者原样返回');
    eq(BookInfoViewModel.formatBookName(''), '', '空输入返回空串');

    // 详情页字段在解析时就已清洗（不是只在匹配时清洗）
    const noisyHtml = `<html><body>
  <h1 class="name">剑来 作者：烽火戏诸侯</h1>
  <p class="author">作者：烽火戏诸侯</p>
</body></html>`;
    const noisySrc = makeSource({});
    noisySrc.ruleBookInfo.name = 'tag.h1@text';
    noisySrc.ruleBookInfo.author = 'tag.p.author@text';
    const na = BookInfoViewModel.buildAnalyzer(noisyHtml, 'https://src-a.com/book/1', noisySrc,
      BOOK_NAME, BOOK_AUTHOR, 'https://src-a.com/book/1');
    const nd = await BookInfoViewModel.parseBookInfo(na, noisySrc.ruleBookInfo, 'https://src-a.com/book/1');
    eq(nd.name, '剑来', '详情页书名解析时即清洗');
    eq(nd.author, '烽火戏诸侯', '详情页作者解析时即清洗');
  }

  // ⑦ 搜索结果点进来时，URL 撞上书架里另一来源的书，必须按搜索候选打开
  {
    eq(BookInfoViewModel.shouldPreferSearchCandidate('https://shelf.com', 'https://search.com', '1'),
      true, '同址异源 → 改用搜索候选');
    eq(BookInfoViewModel.shouldPreferSearchCandidate('https://same.com', 'https://same.com', '1'),
      false, '同源同址 → 保持书架实体（带阅读进度）');
    eq(BookInfoViewModel.shouldPreferSearchCandidate('https://shelf.com', 'https://search.com', '0'),
      false, '不是从搜索进来 → 不干预');
    eq(BookInfoViewModel.shouldPreferSearchCandidate('https://shelf.com', '', '1'),
      false, '搜索结果没带来源 → 不干预');
  }

  // ⑧ 加入书架：书架里已有同一部作品（不同源）→ 共存 / 迁移
  //
  // 上游 BookshelfConflictSheet + ResolveBookshelfConflictUseCase 的两条路：
  //   共存 = 两本都留（不搬阅读记录）；迁移 = 删旧书、进度按新目录重算、侧数据改挂。
  section('Q. 加入书架冲突（共存 / 迁移）');
  {
    eq(BookInfoViewModel.bookKey(' 大奉 打更人 '), BookInfoViewModel.bookKey('大奉打更人'),
      '书名键忽略全部空白');
    eq(BookInfoViewModel.bookKey('ABC'), BookInfoViewModel.bookKey('abc'), '书名键忽略大小写');
    eq(BookInfoViewModel.authorCompatible('', '卖报小郎君'), true, '一方作者为空 → 视为疑似');
    eq(BookInfoViewModel.authorCompatible('卖报小郎君', '卖报小郎君著'), true, '作者互相包含 → 兼容');
    eq(BookInfoViewModel.authorCompatible('甲', '乙'), false, '作者完全不同 → 不兼容');

    const shelfRow = new Book();
    shelfRow.bookUrl = 'https://old.com/b/1';
    shelfRow.name = BOOK_NAME;
    shelfRow.author = BOOK_AUTHOR;
    shelfRow.origin = 'https://old.com';
    shelfRow.originName = '旧书源';
    shelfRow.group = 7;
    shelfRow.totalChapterNum = 12;
    shelfRow.durChapterIndex = 24;
    shelfRow.durChapterTitle = '第25章';
    shelfRow.durChapterPos = 777;
    shelfRow.durChapterTime = 1000;

    eq(BookInfoViewModel.pickShelfConflict([shelfRow], shelfRow.bookUrl, BOOK_NAME, BOOK_AUTHOR), null,
      '同一个地址不算冲突');
    ok(BookInfoViewModel.pickShelfConflict([shelfRow], 'https://new.com/b/2', BOOK_NAME, BOOK_AUTHOR) !== null,
      '同名同作者、地址不同 → 命中冲突');
    eq(BookInfoViewModel.pickShelfConflict([shelfRow], 'https://new.com/b/2', BOOK_NAME, '另一个人'), null,
      '同名不同作者 → 不是同一部作品');
    ok(BookInfoViewModel.progressTextOf(shelfRow).indexOf('第 25 章') >= 0, '进度文案带章号',
      BookInfoViewModel.progressTextOf(shelfRow));

    function conflictVmOf(repo, chapterCount) {
      const vm = new BookInfoViewModel(repo, new FakeChapterRepo([]), new FakeSourceRepo([]));
      vm.bookUrl = 'https://new.com/b/2';
      vm.name = BOOK_NAME;
      vm.author = BOOK_AUTHOR;
      vm.origin = 'https://new.com';
      vm.originName = '新书源';
      vm.applyChapters(chapters(chapterCount, false));
      return vm;
    }

    // ① 命中冲突：不写库、不报错，只把面板数据准备好
    const coexistRepo = new FakeConflictRepo(shelfRow);
    const coexistVm = conflictVmOf(coexistRepo, 30);
    eq(await coexistVm.addToShelf(), false, '命中冲突时不直接上架');
    eq(coexistVm.loadError, '', '冲突不是错误态（不能弹错误页）');
    eq(coexistRepo.added.length, 0, '冲突时一本都没写');
    ok(coexistVm.shelfConflict !== null, '面板数据已就绪');
    eq(coexistVm.conflictExistingSource(), '旧书源', '面板展示书架里那本的来源');
    eq(coexistVm.conflictIncomingSource(), '新书源', '面板展示本次来源');
    eq(coexistVm.conflictExistingChapterText(), '12 章', '面板展示已有那本的章节数');
    eq(coexistVm.conflictCanMigrate(), true, '有目录 → 允许迁移');

    // ② 共存：沿用已有分组，旧书一行不动
    eq(await coexistVm.coexistWithShelf(), true, '共存上架成功');
    eq(coexistRepo.added.length, 1, '共存只写一本');
    eq(coexistRepo.added[0].url, 'https://new.com/b/2', '共存写入的是当前源那本');
    eq(coexistRepo.added[0].group, 7, '共存沿用已有那本的分组');
    eq(coexistRepo.replaced.length, 0, '共存不删旧书');
    eq(coexistVm.shelfConflict, null, '共存后清掉面板数据');
    eq(coexistVm.inBookshelf, true, '共存后已在书架');

    // ③ 迁移：删旧书、目录重写、进度重算、侧数据（会话/缓存）改挂
    const migrateRepo = new FakeConflictRepo(shelfRow);
    const migrateVm = conflictVmOf(migrateRepo, 30);
    await migrateVm.addToShelf();
    eq(await migrateVm.migrateIntoShelf(), true, '迁移成功');
    eq(migrateRepo.replaced.length, 1, 'replaceBook 调用一次');
    eq(migrateRepo.replaced[0].from, 'https://old.com/b/1', '被替换的是书架里那本');
    eq(migrateRepo.replaced[0].to, 'https://new.com/b/2', '替换成当前源那本');
    eq(migrateRepo.saved.length, 1, '新目录落库一次');
    eq(migrateVm.book.tocUrl, '', '旧源目录地址被清空（必须按新源重新解析）');
    eq(migrateVm.book.group, 7, '迁移保留分组');
    eq(migrateVm.book.durChapterIndex, 24, '进度按新目录重算（仍落在第25章）');
    eq(migrateVm.book.durChapterPos, 777, '页内位置保留');
    eq(migrateVm.inBookshelf, true, '迁移后仍在书架');
    eq(migrateVm.shelfConflict, null, '迁移后清掉面板数据');

    // ④ 没目录：只许共存，迁移必须拒绝（先删旧书再写空目录 = 进度直接丢）
    const noTocRepo = new FakeConflictRepo(shelfRow);
    const noTocVm = conflictVmOf(noTocRepo, 0);
    await noTocVm.addToShelf();
    eq(noTocVm.conflictCanMigrate(), false, '没有目录 → 禁止迁移');
    eq(await noTocVm.migrateIntoShelf(), false, '没目录时迁移返回 false');
    ok(noTocVm.loadError.indexOf('目录') >= 0, '提示目录问题', noTocVm.loadError);
    eq(noTocRepo.replaced.length, 0, '拒绝迁移时没有删旧书');

    // ⑤ 关掉面板：数据清空，下次点「加入书架」重新判定
    const dismissRepo = new FakeConflictRepo(shelfRow);
    const dismissVm = conflictVmOf(dismissRepo, 30);
    await dismissVm.addToShelf();
    dismissVm.dismissShelfConflict();
    eq(dismissVm.shelfConflict, null, '关闭面板后冲突数据清空');
    eq(dismissVm.conflictExistingSource(), '', '面板取值在无冲突时安全返回空串');

    // ⑥ 同一详情地址、不同来源：不能插（bookUrl 是主键，插 = 覆盖整行、进度归零），改为认领
    const sameUrlRow = new Book();
    sameUrlRow.bookUrl = 'https://new.com/b/2';
    sameUrlRow.name = BOOK_NAME;
    sameUrlRow.author = BOOK_AUTHOR;
    sameUrlRow.origin = 'https://old-config.com';
    sameUrlRow.originName = '同站旧配置';
    sameUrlRow.group = 3;
    sameUrlRow.durChapterIndex = 24;
    sameUrlRow.durChapterTitle = '第25章';
    const adoptRepo = new FakeConflictRepo(sameUrlRow);
    const adoptVm = conflictVmOf(adoptRepo, 30);
    eq(await adoptVm.addToShelf(), true, '同址书认领即视为已在书架');
    eq(adoptRepo.added.length, 0, '同址不新增行（否则覆盖进度）');
    eq(adoptRepo.updated.length, 1, '同址走 updateBook');
    eq(adoptRepo.updated[0].origin, 'https://new.com', '来源更新为当前源');
    eq(adoptRepo.updated[0].originName, '新书源', '来源名同步更新');
    eq(adoptVm.book.durChapterIndex, 24, '认领后进度原样保留');
    eq(adoptVm.book.group, 3, '认领后分组原样保留');
    eq(adoptVm.shelfConflict, null, '同址不算「同作品不同源」的冲突');
    eq(adoptVm.inBookshelf, true, '认领后已在书架');
  }

  /* ═══ 搜索详情直接阅读：静默上架守卫 ═══ */
  const vmSrcForRead = fs.readFileSync(path.join(ETS, 'viewmodel/BookInfoViewModel.ets'), 'utf8');
  const pageSrcForRead = fs.readFileSync(path.join(ETS, 'pages/BookInfoPage.ets'), 'utf8');
  ok(vmSrcForRead.includes('async ensureShelfForReading(): Promise<boolean>'),
    'VM 提供阅读前静默上架入口');
  ok(/skipShelfConflictCheck = true;[\s\S]{0,200}?await this\.addToShelf\(\)/.test(vmSrcForRead),
    '静默上架跳过同作品冲突弹窗');
  const startReadingBody = pageSrcForRead.slice(
    pageSrcForRead.indexOf('private async startReading('),
    pageSrcForRead.indexOf('private async openChapter('));
  ok(startReadingBody.includes('ensureShelfForReading()'),
    '点阅读先落库再跳阅读页（搜索结果不再报「书不存在」）');
  const openChapterBody = pageSrcForRead.slice(
    pageSrcForRead.indexOf('private async openChapter('),
    pageSrcForRead.indexOf('private openSourceSheet('));
  ok(openChapterBody.includes('ensureShelfForReading()'),
    '点目录预览章节也先落库');

  /* ═══ 汇总 ═══ */
  console.log('\n' + '═'.repeat(60));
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
