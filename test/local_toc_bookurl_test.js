/**
 * 本地书目录落库 bookUrl 回填守卫 —— 纯 Node 转译 ETS 真跑
 *
 * 运行：node test/local_toc_bookurl_test.js
 *
 * 回归点：本地书解析器（TxtParser/EpubParser 等）产出的 BookChapter 只填 url，
 * bookUrl 留空。若仓储层直接 insert，chapters.bookUrl 会是 ''，目录页
 * （select * from chapters where bookUrl = ?）取不到任何章节，表现为「还没有目录」。
 * 本测试覆盖 addBook / saveToc / replaceChapterList 三条落库路径。
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');

const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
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

function resolveEts(fromFile, spec) {
  if (!spec.startsWith('.')) {
    return null;
  }
  const abs = path.resolve(path.dirname(fromFile), spec);
  return abs.endsWith('.ets') ? abs : abs + '.ets';
}

let inserted = [];
const STUBS = {
  '@kit.ArkData': { relationalStore: {} },
  '../dao/BookDao': {
    BookDao: class {
      async insert() {}
      async update() {}
    }
  },
  '../dao/BookChapterDao': {
    BookChapterDao: class {
      async insert(list) {
        for (const c of list) {
          inserted.push({ url: c.url, bookUrl: c.bookUrl, title: c.title, index: c.index });
        }
      }
      async delByBook() {}
      async getChapterWordCounts() { return []; }
    }
  },
  '../../core/DataChangeBus': {
    DataChangeBus: { bump() {} },
    DataChangeDomain: { BOOKS: 1 }
  },
  '../../service/ShelfTocPrefetchRegistry': {
    prefetchShelfTocInBackground() {}
  },
  '../db/DbProvider': {
    DbProvider: { getStore: () => ({}) }
  },
  '../db/StoreTransaction': {
    runStoreTransaction: async (_store, work) => await work()
  }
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

const BOOK = loadEts(path.join(ETS, 'core', 'Book.ets'));
const CHAPTER = loadEts(path.join(ETS, 'core', 'BookChapter.ets'));
const BOOK_REPO = loadEts(path.join(ETS, 'data', 'repository', 'BookRepository.ets'));
const CHAPTER_REPO = loadEts(path.join(ETS, 'data', 'repository', 'ChapterRepository.ets'));

let pass = 0;
let fail = 0;
function ok(name, cond, detail) {
  if (cond) {
    pass++;
    console.log('  ✓ ' + name);
  } else {
    fail++;
    console.log('  ✗ ' + name + (detail !== undefined ? ' → ' + detail : ''));
  }
}

function makeChapters() {
  const out = [];
  for (let i = 0; i < 3; i++) {
    const c = new CHAPTER.BookChapter();
    c.url = 'local-md5-' + i;
    c.title = '第 ' + (i + 1) + ' 章';
    c.index = i;
    c.start = i * 100;
    c.end = (i + 1) * 100;
    out.push(c);
  }
  return out;
}

function makeBook() {
  const b = new BOOK.Book();
  b.bookUrl = '/data/storage/el2/base/haps/entry/files/books/demo.txt';
  b.name = 'demo';
  b.origin = 'loc_book';
  return b;
}

async function main() {
  const url = makeBook().bookUrl;

  console.log('== 1. BookRepository.addBook ==');
  inserted = [];
  await new BOOK_REPO.BookRepository({}).addBook(makeBook(), makeChapters());
  ok('入库 3 章', inserted.length === 3, inserted.length);
  ok('bookUrl 全部回填', inserted.every((c) => c.bookUrl === url),
    inserted.map((c) => c.bookUrl).join('|'));

  console.log('== 2. BookRepository.saveToc ==');
  inserted = [];
  await new BOOK_REPO.BookRepository({}).saveToc(makeBook(), makeChapters(), url);
  ok('入库 3 章', inserted.length === 3, inserted.length);
  ok('bookUrl 全部回填', inserted.every((c) => c.bookUrl === url),
    inserted.map((c) => c.bookUrl).join('|'));

  console.log('== 3. ChapterRepository.replaceChapterList ==');
  inserted = [];
  const count = await new CHAPTER_REPO.ChapterRepository({}).replaceChapterList(url, makeChapters());
  ok('返回 3 章', count === 3, count);
  ok('入库 3 章', inserted.length === 3, inserted.length);
  ok('bookUrl 全部回填', inserted.every((c) => c.bookUrl === url),
    inserted.map((c) => c.bookUrl).join('|'));

  console.log(`结果: ${pass} 通过 / ${fail} 失败`);
  if (fail > 0) {
    process.exitCode = 1;
  }
}

main().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
