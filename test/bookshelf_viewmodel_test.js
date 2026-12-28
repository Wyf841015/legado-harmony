/**
 * BookshelfViewModel 断言测试 —— 用 ohos-typescript 把 .ets 转成 CommonJS 后真的跑一遍
 *
 * 运行：
 *   node test/bookshelf_viewmodel_test.js
 *
 * 为什么这样测（见 docs/UI-layer-verification-limits.md）：
 *   `.compiler` 会清空 build() 体，UI 树零类型检查；但 ViewModel 是普通 class，
 *   既能被 .compiler 真检查，也能像这样转译后在 Node 里跑断言。
 *   本工程此前用同一套办法验证了 core/* 与 dao/rule 层（1000+ 断言）。
 *
 * 依赖处理：
 *   · utils/StringUtils、core/BookGroup、data/repository/BookRepository、viewmodel/BookshelfViewModel
 *     用**真实源码**转译（排序那 6 种就在 BookRepository.sortShelfItems 里，必须测真的）；
 *   · 只有真机才有实现的部分（relationalStore / DbProvider / DAO）用 stub 顶上；
 *   · core/Book 用 stub：toLightBook 只做字段搬运，不需要 Book 的行为。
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

/** 把相对 spec 解析成 .ets 绝对路径 */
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
    // 真机 kit 模块在 Node 里没有实体：统一返回空桩。
    // BookInfoViewModel → HttpClient → @kit.NetworkKit 这类链式依赖不该让测试挂掉。
    if (typeof spec === 'string' && spec.startsWith('@kit.')) {
      return {};
    }
    // 非相对路径的裸模块名（如 'libentry.so' 原生库）也可能有 stub
    if (STUBS[spec] !== undefined) {
      return STUBS[spec];
    }
    const target = resolveEts(file, spec);
    if (target === null) {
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
  // @kit.ArkData：只有类型与 store 对象，静态方法用不到
  '@kit.ArkData': { relationalStore: {} },
  [path.join(ETS, 'data/db/DbProvider.ets')]: {
    DbProvider: class DbProvider {
      static getStore() {
        throw new Error('STUB: 测试里没有真实 RdbStore');
      }
    },
  },
  // DAO：只提供数据结构（字段与 data/dao/BookDao.ets 的 BookShelfItem 一致）
  [path.join(ETS, 'data/dao/BookDao.ets')]: (() => {
    class BookShelfItem {
      constructor() {
        this.bookUrl = '';
        this.name = '';
        this.author = '';
        this.origin = '';
        this.originName = '';
        this.coverUrl = '';
        this.customCoverUrl = '';
        this.durChapterTitle = '';
        this.durChapterTime = 0;
        this.durChapterPos = 0;
        this.latestChapterTitle = '';
        this.latestChapterTime = 0;
        this.lastCheckCount = 0;
        this.totalChapterNum = 0;
        this.durChapterIndex = 0;
        this.type = 0;
        this.group = 0;
        this.order = 0;
        this.canUpdate = true;
        this.intro = '';
        this.kind = '';
        this.customTag = '';
        this.seriesId = '';
        this.seriesOrder = 0;
        this.wordCount = '';
      }

      isNotShelf() {
        return (this.type & 1024) > 0;
      }
    }

    class GroupBookCount {
      constructor() {
        this.groupId = 0;
        this.count = 0;
      }
    }

    class ShelfBookSummary {}
    class CacheableBook {}
    class PrivateBookFacts {}
    class DaoRowReader {}
    class BookDao {}

    return {
      BookShelfItem, GroupBookCount, ShelfBookSummary, CacheableBook, PrivateBookFacts,
      DaoRowReader, BookDao,
      BOOK_TABLE: 'books',
      BOOK_TYPE_FLAG_NOT_SHELF: 1024,
    };
  })(),
  [path.join(ETS, 'data/dao/BookChapterDao.ets')]: { BookChapterDao: class BookChapterDao {} },
  // core/Book：只需字段容器
  [path.join(ETS, 'core/Book.ets')]: (() => {
    class Book {
      constructor() {
        this.bookUrl = ''; this.origin = ''; this.originName = ''; this.name = ''; this.author = '';
        this.coverUrl = ''; this.customCoverUrl = ''; this.latestChapterTitle = '';
        this.latestChapterTime = 0; this.lastCheckCount = 0; this.totalChapterNum = 0;
        this.durChapterTitle = ''; this.durChapterIndex = 0; this.durChapterPos = 0;
        this.durChapterTime = 0; this.type = 0; this.group = 0; this.order = 0; this.canUpdate = true;
        this.wordCount = ''; this.kind = ''; this.customTag = ''; this.seriesId = '';
        this.seriesOrder = 0;
      }
    }
    return {
      Book,
      BOOK_TYPE_VIDEO: 4, BOOK_TYPE_TEXT: 8, BOOK_TYPE_UPDATE_ERROR: 16, BOOK_TYPE_AUDIO: 32,
      BOOK_TYPE_IMAGE: 64, BOOK_TYPE_WEB_FILE: 128, BOOK_TYPE_LOCAL: 256,
      BOOK_TYPE_ARCHIVE: 512, BOOK_TYPE_NOT_SHELF: 1024,
      BOOK_LOCAL_TAG: 'loc_book', BOOK_WEBDAV_TAG: 'webDav::',
    };
  })(),
};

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
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

async function main() {

/* ═══════════ 5. 载入被测模块 ═══════════ */
const VM_FILE = path.join(ETS, 'viewmodel/BookshelfViewModel.ets');
const vmMod = loadEts(VM_FILE);
const repoMod = loadEts(path.join(ETS, 'data/repository/BookRepository.ets'));
const {
  BookshelfViewModel, ShelfBookCell, ShelfBookDataSource, ShelfGroupTab, ShelfLayoutMode,
  SHELF_GRID_MIN_COLUMNS, SHELF_GRID_MAX_COLUMNS, SHELF_EMPTY_TEXT, SHELF_EMPTY_SEARCH_TEXT,
  SHELF_EMPTY_FILTER_TEXT,
} = vmMod;
const { BookRepository, ShelfFilter, ShelfSort, ShelfQuery } = repoMod;
const { BookGroup, BOOK_GROUP_ID_ALL, BOOK_GROUP_ID_UNREAD } = loadEts(path.join(ETS, 'core/BookGroup.ets'));
const { BookShelfItem } = STUBS[path.join(ETS, 'data/dao/BookDao.ets')];

console.log('载入模块：ViewModel ' +
  (typeof BookshelfViewModel === 'function' ? 'OK' : 'FAIL') +
  ' / BookRepository ' + (typeof BookRepository === 'function' ? 'OK' : 'FAIL'));

/* ═══════════ 6. 测试夹具 ═══════════ */

/** 造一本书架投影 */
function item(over) {
  const it = new BookShelfItem();
  it.bookUrl = 'u://default';
  it.name = '默认书';
  it.author = '作者';
  it.origin = 'https://source';
  it.originName = '书源A';
  it.totalChapterNum = 100;
  it.durChapterIndex = 0;
  it.durChapterPos = 0;
  it.durChapterTime = 0;
  it.latestChapterTime = 0;
  it.order = 0;
  it.type = 8;
  it.group = 0;
  if (over) {
    Object.assign(it, over);
  }
  return it;
}

/** 假仓储：记录最后一次 queryShelf 的入参，按需返回/抛错 */
class FakeRepository {
  constructor(items) {
    this.items = items;
    this.lastQuery = null;
    this.deletedBooks = [];
    this.hidden = [];
    this.groupOps = [];
    this.pinned = [];
    this.systemCounts = [];
    this.failQuery = false;
  }

  async queryShelf(query) {
    this.lastQuery = query;
    if (this.failQuery) {
      throw new Error('数据库炸了');
    }
    return this.items.slice();
  }

  async deleteBooks(books) {
    this.deletedBooks = this.deletedBooks.concat(books);
  }

  async deleteBook(book) {
    this.deletedBooks.push(book);
  }

  async setBooksHidden(urls, hidden) {
    this.hidden.push({ urls, hidden });
  }

  async moveBooksToGroup(urls, groupId) {
    this.groupOps.push({ op: 'add', urls, groupId });
    return urls.length;
  }

  async hideBooksFromGroup(urls, groupId) {
    this.groupOps.push({ op: 'remove', urls, groupId });
    return urls.length;
  }

  async moveBooksToTop(urls) {
    this.pinned.push(urls);
    return urls.length;
  }

  async getSystemGroupCounts() {
    return this.systemCounts;
  }
}

/* ═══════════════════════ 测试 1：阅读进度换算 ═══════════════════════ */
console.log('\n[1] 阅读进度 / 未读章数 / 读完判定');
{
  const P = BookshelfViewModel.progressPercent;
  eq(P(0, 0, 0), 0, '无目录 → 0%');
  eq(P(0, 100, 0), 0, '第 0 章且未翻页 → 0%（一章都没读）');
  eq(P(0, 100, 50), 1, '第 1 章读过位置 → 至少 1%');
  eq(P(4, 10, 0), 50, '第 5/10 章 → 50%');
  eq(P(9, 10, 0), 100, '读到最后一章 → 100%');
  eq(P(50, 10, 0), 100, '索引超出目录（脏数据）→ 夹到 100%');
  eq(P(-3, 10, 100), 10, '负索引且已翻页 → 按第 1 章算 10%');
  eq(P(1, 3, 0), 66, '向下取整 2/3 → 66%');
  eq(P(0, 1, 0), 0, '单章未读 → 0%');
  eq(P(0, 1, 5), 100, '单章读过 → 100%');

  eq(BookshelfViewModel.unreadChapterNum(100, 0), 99, '未读章数 = total-index-1');
  eq(BookshelfViewModel.unreadChapterNum(100, 99), 0, '读到最后一章未读 0');
  eq(BookshelfViewModel.unreadChapterNum(100, 200), 0, '索引越界不为负');
  eq(BookshelfViewModel.unreadChapterNum(0, 0), 0, '无目录不为负');

  ok(BookshelfViewModel.isFinished(100, 99), 'index == total-1 → 已读完');
  ok(!BookshelfViewModel.isFinished(100, 98), '差一章 → 未读完');
  ok(!BookshelfViewModel.isFinished(0, 0), '无目录 → 不算读完');
  ok(BookshelfViewModel.hasRead(0, 5), 'index=0 但 pos>0 → 读过');
  ok(!BookshelfViewModel.hasRead(0, 0), 'index=0 pos=0 → 没读过');
}

/* ═══════════════════════ 测试 2：封面占位与配色下标 ═══════════════════════ */
console.log('\n[2] 封面占位字 / 占位底色下标');
{
  const I = BookshelfViewModel.coverInitialOf;
  eq(I('斗破苍穹'), '斗', '取书名首字');
  eq(I('《三体》'), '三', '去掉书名号');
  eq(I('「活着」'), '活', '去掉日式引号');
  eq(I('  padding  '), 'P', '去空白 + 拉丁字母大写');
  eq(I(''), '书', '空名兜底「书」');
  eq(I('   '), '书', '纯空白兜底「书」');
  eq(I('😀表情书'), '😀', '代理对不切半（不产生乱码）');

  const T = BookshelfViewModel.coverTintIndexOf;
  const a = T('u://a');
  const b = T('u://a');
  eq(a, b, '同一本书底色恒定');
  ok(a >= 0 && a < 4, '下标在 0..3', a);
  let varied = false;
  for (const url of ['u://1', 'u://2', 'u://3', 'u://4', 'u://5', 'u://6', 'u://7']) {
    if (T(url) !== a) {
      varied = true;
    }
  }
  ok(varied, '不同书至少出现别的底色（不是全同色）');
}

/* ═══════════════════════ 测试 3：标签与关键字匹配 ═══════════════════════ */
console.log('\n[3] 标签拆分 / 关键字匹配');
{
  const tags = BookshelfViewModel.tagsOf('玄幻, 热血\n爽文', '连载,玄幻', '120万字');
  eq(tags.join('|'), '玄幻|热血|爽文|连载|120万字', '标签去重保序（customTag 优先，kind 去重，字数最后）');
  eq(BookshelfViewModel.tagTextOf(item({ customTag: '都市', kind: '连载', wordCount: '80万字' })),
    '都市 · 连载 · 80万字', '标签行用 · 连接');
  eq(BookshelfViewModel.tagTextOf(item({ customTag: '', kind: '', wordCount: '' })), '', '无标签 → 空串');

  const it = item({ name: 'Douluo Dalu', author: '唐家三少', originName: '起点源', customTag: '玄幻' });
  ok(BookshelfViewModel.matchesKeyword(it, 'douluo'), '书名大小写不敏感');
  ok(BookshelfViewModel.matchesKeyword(it, '唐家'), '作者命中');
  ok(BookshelfViewModel.matchesKeyword(it, '起点'), '书源名命中');
  ok(BookshelfViewModel.matchesKeyword(it, '玄幻'), '标签命中');
  ok(!BookshelfViewModel.matchesKeyword(it, '不存在'), '不命中');
  ok(BookshelfViewModel.matchesKeyword(it, '  '), '空关键字 → 全命中');
}

/* ═══════════════════════ 测试 4：响应式列数 ═══════════════════════ */
console.log('\n[4] 网格列数推导（宽屏多列 / 窄屏少列）');
{
  const C = BookshelfViewModel.computeGridColumns;
  eq(C(360), 3, '360vp 手机 → 3 列');
  eq(C(320), 2, '320vp 窄屏 → 2 列');
  eq(C(240), SHELF_GRID_MIN_COLUMNS, '极窄屏夹到最小列数');
  eq(C(0), SHELF_GRID_MIN_COLUMNS, '宽度 0 不崩，返回最小列数');
  eq(C(-100), SHELF_GRID_MIN_COLUMNS, '负宽度不崩');
  ok(C(800) > C(360), '横屏比竖屏列多', [C(800), C(360)]);
  eq(C(4000), SHELF_GRID_MAX_COLUMNS, '超宽夹到最大列数');
  ok(C(600, 120) <= C(600, 96), '封面更宽 → 列数不增');

  const vm = new BookshelfViewModel(null);
  vm.setViewportWidth(360);
  eq(vm.gridColumns, 3, 'setViewportWidth 落到 gridColumns');
  vm.setLayout(ShelfLayoutMode.LIST);
  eq(vm.gridColumns, 1, '列表模式恒 1 列');
  vm.setViewportWidth(900);
  eq(vm.gridColumns, 1, '列表模式下屏宽变化仍是 1 列');
  vm.setLayout(ShelfLayoutMode.GRID);
  vm.setViewportWidth(900);
  ok(vm.gridColumns >= 5, '切回网格后按新宽度重算', vm.gridColumns);
  vm.toggleLayout();
  eq(vm.layout, ShelfLayoutMode.LIST, 'toggleLayout 切到列表');
  vm.toggleLayout();
  eq(vm.layout, ShelfLayoutMode.GRID, 'toggleLayout 切回网格');
}

/* ═══════════════════════ 测试 4b：书架布局持久化 ═══════════════════════ */
console.log('\n[4b] 书架布局持久化（列表/网格跨冷启动保持）');
{
  const AP = loadEts(path.join(ETS, 'utils/AppPrefs.ets'));
  const KEY = AP.PREF_SHELF_LAYOUT_MODE;
  eq(typeof KEY, 'string', 'AppPrefs 导出书架布局键');
  ok(KEY.length > 0, '书架布局键非空', KEY);

  // 内存 preferences：模拟同一份落盘配置跨多轮冷启动
  const store = new Map();
  const port = {
    async getNumber(key, def) {
      return store.has(key) ? store.get(key) : def;
    },
    async setNumber(key, value) {
      store.set(key, value);
    },
  };

  // 未注入端口时切换只改内存，不报错（纯逻辑/预览场景）
  const bare = new BookshelfViewModel(null);
  bare.setLayout(ShelfLayoutMode.LIST);
  eq(bare.layout, ShelfLayoutMode.LIST, '无端口时 setLayout 仍改内存态');

  // 首次冷启动：无持久化值 → 默认 GRID
  const boot1 = new BookshelfViewModel(null);
  boot1.attachPrefsPort(port);
  boot1.setViewportWidth(360);
  eq(await boot1.loadLayoutPref(), ShelfLayoutMode.GRID, '首次启动默认网格');
  eq(store.has(KEY), false, '首次启动不主动写默认键');

  // 用户切到列表 → 立即落盘
  boot1.setLayout(ShelfLayoutMode.LIST);
  eq(store.get(KEY), ShelfLayoutMode.LIST, 'setLayout(LIST) 写入 preferences');
  eq(boot1.gridColumns, 1, '列表模式列数 1');

  // 模拟冷启动：新 VM 读同一份落盘配置，即使屏宽 900 也保持列表
  const boot2 = new BookshelfViewModel(null);
  boot2.attachPrefsPort(port);
  boot2.setViewportWidth(900);
  eq(await boot2.loadLayoutPref(), ShelfLayoutMode.LIST, '冷启动读回列表布局');
  eq(boot2.gridColumns, 1, '冷启动读回列表后列数仍为 1');

  // 顶栏快捷切换 toggleLayout 也落盘
  boot2.toggleLayout();
  eq(store.get(KEY), ShelfLayoutMode.GRID, 'toggleLayout 写入 preferences');
  eq(boot2.gridColumns, BookshelfViewModel.computeGridColumns(900), '切回网格按屏宽重算列数');

  const boot3 = new BookshelfViewModel(null);
  boot3.attachPrefsPort(port);
  boot3.setViewportWidth(900);
  eq(await boot3.loadLayoutPref(), ShelfLayoutMode.GRID, '冷启动读回网格布局');
  eq(boot3.gridColumns, BookshelfViewModel.computeGridColumns(900), '冷启动网格列数按屏宽重算');

  // 非法值（旧版本残留 / 手动改坏）回落默认 GRID
  store.set(KEY, 99);
  const boot4 = new BookshelfViewModel(null);
  boot4.attachPrefsPort(port);
  eq(await boot4.loadLayoutPref(), ShelfLayoutMode.GRID, '非法布局值回落网格');

  // 读取失败不抛，保持默认
  const brokenRead = {
    async getNumber() { throw new Error('pref read failed'); },
    async setNumber() {},
  };
  const boot5 = new BookshelfViewModel(null);
  boot5.attachPrefsPort(brokenRead);
  eq(await boot5.loadLayoutPref(), ShelfLayoutMode.GRID, '读取失败回落默认且不抛');

  // 写盘失败不抛，内存态仍正确生效
  const brokenWrite = {
    async getNumber(k, d) { return d; },
    async setNumber() { throw new Error('pref write failed'); },
  };
  const boot6 = new BookshelfViewModel(null);
  boot6.attachPrefsPort(brokenWrite);
  boot6.setLayout(ShelfLayoutMode.LIST);
  eq(boot6.layout, ShelfLayoutMode.LIST, '写盘失败不影响当前会话布局');

  // 竞态：用户先手动切换，迟到的异步读回不能覆盖用户选择
  const delayed = new Map([[KEY, ShelfLayoutMode.GRID]]);
  const slowPort = {
    async getNumber(key, def) {
      return delayed.has(key) ? delayed.get(key) : def;
    },
    async setNumber(key, value) {
      delayed.set(key, value);
    },
  };
  const boot7 = new BookshelfViewModel(null);
  boot7.attachPrefsPort(slowPort);
  boot7.setLayout(ShelfLayoutMode.LIST);
  eq(await boot7.loadLayoutPref(), ShelfLayoutMode.LIST, '迟到读回不覆盖用户已选布局');

  // 静态锁：页面必须注入端口并读回，布局面板两处入口都走 VM
  const shelfSrc = fs.readFileSync(ETS + '/pages/BookshelfPage.ets', 'utf8');
  ok(shelfSrc.indexOf('attachPrefsPort(new BookshelfPrefsPort(getContext(this)))') >= 0,
    'aboutToAppear 必须注入 AppPrefs 端口');
  ok(shelfSrc.indexOf('this.vm.loadLayoutPref()') >= 0,
    'aboutToAppear 必须读回已保存布局');
  ok(shelfSrc.indexOf('new BookshelfPrefsPort(getContext(this))') >= 0,
    '页面必须构造 AppPrefs 端口实现');
  ok(shelfSrc.indexOf('this.vm.setLayout(ShelfLayoutMode.LIST)') >= 0
    && shelfSrc.indexOf('this.vm.setLayout(ShelfLayoutMode.GRID)') >= 0,
    '布局面板的列表/网格入口都走 setLayout（带落盘）');
}

/* ═══════════════════════ 测试 5：排序（6 种 + 方向） ═══════════════════════ */
console.log('\n[5] 排序：6 种方式 + 升降序');
{
  const make = () => [
    item({ bookUrl: 'u://b', name: 'B书', author: '张三', durChapterTime: 300, latestChapterTime: 100, order: 3 }),
    item({ bookUrl: 'u://a', name: 'A书', author: '李四', durChapterTime: 500, latestChapterTime: 900, order: 1 }),
    item({ bookUrl: 'u://c', name: 'C书', author: '王五', durChapterTime: 100, latestChapterTime: 500, order: 2 }),
  ];
  const urls = (cells) => cells.map((c) => c.bookUrl).join(',');

  // 直接测仓储的排序口径（VM 委托给它，两边不能漂）
  eq(urls(BookRepository.sortShelfItems(make(), ShelfSort.DUR_CHAPTER_TIME, true).map(
    (it) => BookshelfViewModel.cellOf(it, false))), 'u://a,u://b,u://c', '最近阅读降序');
  eq(urls(BookRepository.sortShelfItems(make(), ShelfSort.DUR_CHAPTER_TIME, false).map(
    (it) => BookshelfViewModel.cellOf(it, false))), 'u://c,u://b,u://a', '最近阅读升序');
  eq(urls(BookRepository.sortShelfItems(make(), ShelfSort.LATEST_CHAPTER_TIME, true).map(
    (it) => BookshelfViewModel.cellOf(it, false))), 'u://a,u://c,u://b', '最新更新降序');
  eq(urls(BookRepository.sortShelfItems(make(), ShelfSort.LATEST_OR_DUR, true).map(
    (it) => BookshelfViewModel.cellOf(it, false))), 'u://a,u://c,u://b', '最新或阅读（取两者最大）');
  eq(urls(BookRepository.sortShelfItems(make(), ShelfSort.NAME, false).map(
    (it) => BookshelfViewModel.cellOf(it, false))), 'u://a,u://b,u://c', '书名升序');
  // 汉字按拼音比较（张三 zhang / 李四 li / 王五 wang），不是 UTF-16 码位
  eq(urls(BookRepository.sortShelfItems(make(), ShelfSort.AUTHOR, false).map(
    (it) => BookshelfViewModel.cellOf(it, false))), 'u://a,u://c,u://b', '作者升序（拼音）');
  eq(urls(BookRepository.sortShelfItems(make(), ShelfSort.ORDER, false).map(
    (it) => BookshelfViewModel.cellOf(it, false))), 'u://a,u://c,u://b', '自定义序按 order 升序');

  // VM 层：默认方向 + 循环
  ok(BookshelfViewModel.defaultDescendingFor(ShelfSort.DUR_CHAPTER_TIME), '时间类默认降序');
  ok(BookshelfViewModel.defaultDescendingFor(ShelfSort.NAME), '书名类默认降序');
  ok(!BookshelfViewModel.defaultDescendingFor(ShelfSort.ORDER), '自定义序默认升序');

  const vm = new BookshelfViewModel(null);
  vm.applyLoaded(make());
  eq(urls(vm.cells), 'u://a,u://b,u://c', '默认排序 = 最近阅读降序');
  vm.setSort(ShelfSort.NAME);
  ok(vm.sortDescending, 'setSort(NAME) 自动置降序');
  eq(urls(vm.cells), 'u://c,u://b,u://a', '书名降序');
  vm.setSort(ShelfSort.ORDER);
  ok(!vm.sortDescending, 'setSort(ORDER) 自动置升序');
  eq(urls(vm.cells), 'u://a,u://c,u://b', '自定义序升序');
  vm.toggleSortDescending();
  eq(urls(vm.cells), 'u://b,u://c,u://a', '翻转成降序');
  vm.setSort(ShelfSort.DUR_CHAPTER_TIME);
  vm.cycleSort();
  eq(vm.bookSort, ShelfSort.LATEST_CHAPTER_TIME, 'cycleSort 走到下一个');
  vm.cycleSort();
  eq(vm.bookSort, ShelfSort.LATEST_OR_DUR, 'cycleSort 继续');
  for (let i = 0; i < 10; i++) {
    vm.cycleSort();
  }
  ok([0, 1, 2, 3, 4, 5].indexOf(vm.bookSort) >= 0, 'cycleSort 始终落在 6 种之内', vm.bookSort);

  eq(BookshelfViewModel.sortLabel(ShelfSort.NAME), '书名', '排序文案：书名');
  eq(BookshelfViewModel.sortLabel(ShelfSort.ORDER), '自定义', '排序文案：自定义');
  eq(BookshelfViewModel.sortLabel(ShelfSort.DUR_CHAPTER_TIME), '最近阅读', '排序文案：最近阅读');
  eq(BookshelfViewModel.filterLabel(ShelfFilter.UNREAD), '未读', '筛选文案：未读');
  eq(BookshelfViewModel.filterLabel(ShelfFilter.ALL), '全部', '筛选文案：全部');
}

/* ═══════════════════════ 测试 6：本地搜索过滤 ═══════════════════════ */
console.log('\n[6] 搜索：纯内存过滤');
{
  const vm = new BookshelfViewModel(null);
  vm.applyLoaded([
    item({ bookUrl: 'u://1', name: '斗破苍穹', author: '天蚕土豆' }),
    item({ bookUrl: 'u://2', name: '诡秘之主', author: '爱潜水的乌贼' }),
    item({ bookUrl: 'u://3', name: 'Douluo', author: '唐家三少', customTag: '玄幻' }),
  ]);
  eq(vm.visibleCount, 3, '初始 3 本可见');
  eq(vm.totalCount, 3, '全量 3 本');

  vm.setKeyword('斗');
  eq(vm.visibleCount, 3, '未开搜索模式时关键字不生效（legado 同口径）');
  vm.setSearchMode(true);
  eq(vm.visibleCount, 1, '搜索模式 + 关键字 → 只剩 1 本');
  eq(vm.cells[0].bookUrl, 'u://1', '命中的是《斗破苍穹》');
  eq(vm.headerSubtitle(), '1 / 3 本', '副标题显示 可见/全量');
  eq(vm.emptyText, SHELF_EMPTY_SEARCH_TEXT, '搜索空态文案');

  vm.setKeyword('乌贼');
  eq(vm.visibleCount, 1, '按作者搜');
  vm.setKeyword('玄幻');
  eq(vm.visibleCount, 1, '按标签搜');
  vm.setKeyword('DOULUO');
  eq(vm.visibleCount, 1, '大小写不敏感');
  vm.setKeyword('不存在的书');
  eq(vm.visibleCount, 0, '无命中');
  ok(vm.shouldShowEmpty(), '无命中时该画空态');
  eq(vm.emptyText, SHELF_EMPTY_SEARCH_TEXT, '无命中空态文案');

  vm.setSearchMode(false);
  eq(vm.keyword, '', '退出搜索模式清空关键字');
  eq(vm.visibleCount, 3, '退出搜索恢复全部');
  eq(vm.headerSubtitle(), '3 本', '副标题全量时只显示总数');
}

/* ═══════════════════════ 测试 7：加载链路（含错误态） ═══════════════════════ */
console.log('\n[7] 加载：queryShelf 入参 / 错误态 / 无仓储');
{
  const repo = new FakeRepository([
    item({ bookUrl: 'u://1', name: 'A' }),
    item({ bookUrl: 'u://2', name: 'B', type: 8 | 1024 }), // not-shelf：应被剔除
  ]);
  const vm = new BookshelfViewModel(repo);
  vm.groupId = -100;
  vm.filter = ShelfFilter.ALL;
  vm.keyword = '不该进 SQL';
  vm.searchMode = true;

  await vm.loadBooks();
  ok(!vm.isLoading, '加载完成 isLoading=false');
  ok(vm.loadedOnce, 'loadedOnce 置位');
  eq(vm.loadError, '', '无错误');
  eq(repo.lastQuery.keyword, '', '关键字不进 SQL（本地过滤）');
  eq(repo.lastQuery.groupId, -100, '分组进 SQL');
  eq(repo.lastQuery.filter, ShelfFilter.ALL, '筛选条进 SQL');
  eq(vm.totalCount, 1, 'not-shelf 的行被剔除');
  eq(vm.visibleCount, 0, '关键字是本地过滤：查库拿到 1 本但本地筛掉');
  vm.setKeyword('');
  eq(vm.visibleCount, 1, '清关键字后可见');
  eq(vm.cells[0].bookUrl, 'u://1', '剩下一本');

  repo.failQuery = true;
  await vm.loadBooks();
  ok(!vm.isLoading, '失败后 isLoading 复位');
  ok(vm.loadError.indexOf('数据库炸了') >= 0, '错误原因透出', vm.loadError);
  eq(vm.visibleCount, 0, '失败后可见列表清空');
  ok(!vm.shouldShowEmpty(), '错误态不画空态（画 ERROR）');

  const bare = new BookshelfViewModel(null);
  eq(bare.hasRepository(), false, '无仓储 hasRepository=false');
  await bare.loadBooks();
  ok(bare.loadError.indexOf('未注入') >= 0, '无仓储给出明确错误而不是静默', bare.loadError);
}

/* ═══════════════════════ 测试 8：多选 ═══════════════════════ */
console.log('\n[8] 多选：选中集合 / 全选 / 反选 / 裁剪');
{
  const vm = new BookshelfViewModel(null);
  // originName 用 'src'：避免默认夹具的「书源A」把关键字 'A' 也命中（多字段匹配是设计如此）
  vm.applyLoaded([
    item({ bookUrl: 'u://1', name: 'A', originName: 'src' }),
    item({ bookUrl: 'u://2', name: 'B', originName: 'src' }),
    item({ bookUrl: 'u://3', name: 'C', originName: 'src' }),
  ]);
  eq(vm.isEditMode, false, '默认非多选');
  vm.enterEditMode();
  ok(vm.isEditMode, '长按进多选');
  eq(vm.selectedCount, 0, '初始未选');
  eq(vm.headerTitle(), '选择书籍', '多选空标题');

  vm.toggleSelect('u://2');
  eq(vm.selectedCount, 1, '选中 1 本');
  ok(vm.cells[1].isSelected, '对应 cell 标记同步');
  ok(!vm.cells[0].isSelected, '其它 cell 不受影响');
  eq(vm.headerTitle(), '已选 1 项', '标题显示已选数量');
  vm.toggleSelect('u://2');
  eq(vm.selectedCount, 0, '再点取消选中');
  ok(!vm.cells[1].isSelected, 'cell 标记同步取消');

  vm.selectAll();
  eq(vm.selectedCount, 3, '全选 3 本');
  ok(vm.isAllSelected, 'isAllSelected');
  vm.invertSelection();
  eq(vm.selectedCount, 0, '全选后反选 → 0');
  ok(!vm.isAllSelected, '反选后 isAllSelected=false');
  vm.toggleSelect('u://1');
  vm.invertSelection();
  eq(vm.selectedUrls.sort().join(','), 'u://2,u://3', '反选得到剩下的两本');

  vm.clearSelection();
  eq(vm.selectedCount, 0, 'clearSelection 清空');
  eq(vm.isEditMode, true, '清选中不退出多选');

  // 进搜索模式会清选中（legado setSearchMode 同口径）
  vm.toggleSelect('u://1');
  vm.setSearchMode(true);
  eq(vm.selectedCount, 0, '进搜索模式清空选中');
  vm.toggleSelect('u://1');
  vm.toggleSelect('u://2');
  eq(vm.selectedCount, 2, '搜索模式下选中两本');
  vm.setKeyword('A');
  eq(vm.visibleCount, 1, '过滤后可见 1 本');
  eq(vm.selectedCount, 1, '选中集合按可见项裁剪');
  eq(vm.selectedUrls[0], 'u://1', '保留仍可见的那本');

  vm.exitEditMode();
  ok(!vm.isEditMode, 'exitEditMode 退出');
  eq(vm.selectedCount, 0, '退出多选清空选中');
}

/* ═══════════════════════ 测试 9：批量操作（写库 + 本地同步） ═══════════════════════ */
console.log('\n[9] 批量操作');
{
  const repo = new FakeRepository([]);
  const vm = new BookshelfViewModel(repo);
  vm.applyLoaded([
    item({ bookUrl: 'u://1', name: 'A', group: 0 }),
    item({ bookUrl: 'u://2', name: 'B', group: 0 }),
  ]);
  vm.enterEditMode();
  vm.selectAll();
  const removed = await vm.deleteSelected();
  eq(removed, 2, 'deleteSelected 返回删除本数');
  eq(repo.deletedBooks.length, 2, '两本都写给了仓储');
  eq(repo.deletedBooks[0].bookUrl, 'u://1', '传给仓储的是投影转 Book（身份正确）');
  eq(vm.totalCount, 0, '本地立即清空');
  ok(!vm.isEditMode, '删除后退出多选');

  const repo2 = new FakeRepository([]);
  const vm2 = new BookshelfViewModel(repo2);
  vm2.applyLoaded([item({ bookUrl: 'u://1', group: 0 }), item({ bookUrl: 'u://2', group: 0 })]);
  vm2.enterEditMode();
  vm2.selectAll();
  const moved = await vm2.moveSelectedToGroup(8);
  eq(moved, 2, 'moveSelectedToGroup 返回变更数');
  eq(repo2.groupOps[0].op, 'add', '走 moveBooksToGroup');
  eq(vm2.findBook('u://1').group & 8, 8, '本地镜像置位');

  vm2.enterEditMode();
  vm2.selectAll();
  await vm2.removeSelectedFromGroup(8);
  eq(repo2.groupOps[1].op, 'remove', '走 hideBooksFromGroup');
  eq(vm2.findBook('u://1').group & 8, 0, '本地镜像清位');

  // 隐藏（私密语义）：书从公开书架消失
  const repo3 = new FakeRepository([]);
  const vm3 = new BookshelfViewModel(repo3);
  vm3.applyLoaded([item({ bookUrl: 'u://1' }), item({ bookUrl: 'u://2' })]);
  vm3.enterEditMode();
  vm3.toggleSelect('u://1');
  await vm3.setSelectedHidden(true);
  eq(repo3.hidden[0].hidden, true, 'setBooksHidden(true)');
  eq(vm3.totalCount, 1, '隐藏后本地少一本');
  ok(vm3.findBook('u://1') === null, '被隐藏的书不在内存里');

  // 置顶：写库后重新查（FakeRepository.queryShelf 返回空）
  const repo4 = new FakeRepository([]);
  const vm4 = new BookshelfViewModel(repo4);
  vm4.applyLoaded([item({ bookUrl: 'u://1' })]);
  vm4.enterEditMode();
  vm4.toggleSelect('u://1');
  const pinned = await vm4.pinSelected();
  eq(pinned, 1, 'pinSelected 返回 1');
  eq(repo4.pinned[0][0], 'u://1', '走 moveBooksToTop');
}

/* ═══════════════════════ 测试 10：自定义分组可见性 ═══════════════════════ */
console.log('\n[10] 自定义分组的掩码可见性');
{
  const vm = new BookshelfViewModel(new FakeRepository([]));
  vm.applyLoaded([
    item({ bookUrl: 'u://1', group: 4 }),
    item({ bookUrl: 'u://2', group: 8 }),
    item({ bookUrl: 'u://3', group: 4 | 8 }),
  ]);
  eq(vm.visibleCount, 3, '「全部」分组下都可见');
  vm.groupId = 4; // 直接切分组（绕过查询，纯测本地可见性）
  vm.rebuildVisible();
  eq(vm.visibleCount, 2, '只看 4 号分组 → 2 本');
  vm.groupId = 8;
  vm.rebuildVisible();
  eq(vm.visibleCount, 2, '只看 8 号分组 → 2 本');
  vm.groupId = BOOK_GROUP_ID_ALL;
  vm.rebuildVisible();
  eq(vm.visibleCount, 3, '回到全部');

  vm.groupId = 4;
  vm.rebuildVisible();
  vm.enterEditMode();
  vm.selectAll();
  await vm.removeSelectedFromGroup(4);
  eq(vm.visibleCount, 0, '从当前分组批量移除后列表空');
  ok(vm.shouldShowEmpty(), '空 → 该画空态');
}

/* ═══════════════════════ 测试 11：cell 投影 ═══════════════════════ */
console.log('\n[11] cell 投影字段');
{
  const cell = BookshelfViewModel.cellOf(item({
    bookUrl: 'u://x',
    name: '书X',
    author: '作者X',
    totalChapterNum: 50,
    durChapterIndex: 24,
    durChapterPos: 30,
    lastCheckCount: 3,
    customTag: '玄幻',
    kind: '连载',
    wordCount: '10万字',
    type: 256 | 8,
    group: 2,
    order: 7,
    canUpdate: false,
    latestChapterTitle: '第 51 章',
    durChapterTitle: '第 25 章',
  }), true);

  eq(cell.bookUrl, 'u://x', 'bookUrl');
  eq(cell.name, '书X', 'name');
  eq(cell.coverUrl, '', '无封面时 coverUrl 为空串（页面用占位）');
  eq(cell.coverInitial, '书', '占位字');
  eq(cell.progressPercent, 50, '进度 25/50 → 50%');
  eq(cell.progressText, '50%', '进度文案');
  ok(cell.hasProgress, 'hasProgress');
  eq(cell.unreadChapterNum, 25, '未读 25 章');
  ok(!cell.isFinished, '未读完');
  ok(cell.isNew, '有新章（lastCheckCount>0）');
  ok(cell.isSelected, '传入 selected 生效');
  ok(cell.isLocal, 'type 含 256 → 本地书');
  ok(!cell.isAudio, '非音频');
  ok(!cell.canUpdate, 'canUpdate 透传');
  eq(cell.tagText, '玄幻 · 连载 · 10万字', '标签行');
  eq(cell.orderValue, 7, '自定义序透传');
  eq(cell.groupMask, 2, '分组掩码透传');
  eq(cell.latestChapterTitle, '第 51 章', '最新章节透传');

  const custom = BookshelfViewModel.cellOf(item({ customCoverUrl: 'file://c.jpg', coverUrl: 'http://c.jpg' }), false);
  eq(custom.coverUrl, 'file://c.jpg', '自定义封面优先');
  const noChapter = BookshelfViewModel.cellOf(item({ totalChapterNum: 0 }), false);
  eq(noChapter.progressText, '', '无目录时不画进度文案');
  eq(noChapter.progressPercent, 0, '无目录 0%');
  const err = BookshelfViewModel.cellOf(item({ type: 16 }), false);
  ok(err.isUpError, 'type 含 16 → 更新失败');
  const unnamed = BookshelfViewModel.cellOf(item({ name: '' }), false);
  eq(unnamed.name, '未命名', '空书名兜底');
}

/* ═══════════════════════ 测试 12：数据源 ═══════════════════════ */
console.log('\n[12] LazyForEach 数据源');
{
  const ds = new ShelfBookDataSource();
  eq(ds.totalCount(), 0, '初始 0');
  eq(ds.getData(0).bookUrl, '', '越界返回空 cell');

  let reloaded = 0;
  const changes = [];
  const listener = {
    onDataReloaded: () => { reloaded++; },
    onDataAdd: () => {},
    onDataMove: () => {},
    onDataDelete: () => {},
    onDataChange: (index) => { changes.push(index); },
  };
  ds.registerDataChangeListener(listener);
  ds.registerDataChangeListener(listener); // 重复注册不能重复回调
  eq(ds.listenerCount(), 1, '重复注册去重');

  const cells = [BookshelfViewModel.cellOf(item({ bookUrl: 'u://1' }), false)];
  ds.setCells(cells);
  eq(reloaded, 1, 'setCells 派发 onDataReloaded');
  eq(ds.totalCount(), 1, 'setCells 后 count 更新');
  eq(ds.getData(0).bookUrl, 'u://1', 'getData 取到 cell');
  ds.notifyItemChanged(0);
  eq(changes.join(','), '0', 'notifyItemChanged 派发 onDataChange');
  ds.notifyItemChanged(9);
  eq(changes.join(','), '0', '越界不派发');

  ds.unregisterDataChangeListener(listener);
  eq(ds.listenerCount(), 0, '注销后无监听器');
  ds.setCells([]);
  eq(reloaded, 1, '注销后不再收到回调');
  eq(ds.totalCount(), 0, '清空后 0');

  // VM 与数据源联动
  const vm = new BookshelfViewModel(null);
  vm.applyLoaded([item({ bookUrl: 'u://a', name: 'A' }), item({ bookUrl: 'u://b', name: 'B' })]);
  eq(vm.dataSource.totalCount(), 2, 'VM rebuild 后数据源同步');
  vm.setSort(ShelfSort.NAME);
  eq(vm.dataSource.totalCount(), 2, '排序后数量不变');
  eq(vm.dataSource.getData(0).bookUrl, 'u://b', '排序结果进了数据源（B 降序在前）');
}

/* ═══════════════════════ 测试 13：分组 tab ═══════════════════════ */
console.log('\n[13] 分组 tab 与标题');
{
  const groups = [];
  const g1 = new BookGroup();
  g1.groupId = 8; g1.groupName = '我的收藏'; g1.order = 2; g1.show = true;
  const g2 = new BookGroup();
  g2.groupId = 4; g2.groupName = '科幻'; g2.order = 1; g2.show = true;
  const hidden = new BookGroup();
  hidden.groupId = 16; hidden.groupName = '隐藏组'; hidden.order = 0; hidden.show = false;
  groups.push(g1, g2, hidden);

  const counts = [];
  const c1 = { groupId: BOOK_GROUP_ID_ALL, count: 12 };
  const c2 = { groupId: 8, count: 3 };
  counts.push(c1, c2);

  const tabs = BookshelfViewModel.buildGroupTabs(groups, counts);
  ok(tabs.length > 2, '内置分组在前 + 自定义分组在后', tabs.length);
  eq(tabs[0].groupId, BOOK_GROUP_ID_ALL, '第一个是「全部书籍」');
  eq(tabs[0].count, 12, '角标取自 count');
  eq(tabs[1].count, -1, '没给书数的分组角标 -1（不画）');
  const userIds = tabs.filter((t) => !t.isBuiltIn).map((t) => t.groupId).join(',');
  eq(userIds, '4,8', '自定义分组按 order 升序，show=false 不出现');
  const customTab = tabs.filter((t) => t.groupId === 8)[0];
  eq(customTab.title, '我的收藏', '自定义分组标题');

  const builtIns = BookshelfViewModel.builtInGroups();
  ok(builtIns.length >= 8, '内置分组至少 8 个', builtIns.length);
  ok(builtIns[0].groupId < 0, '内置分组 id 为负');

  const vm = new BookshelfViewModel(null);
  vm.setGroups(groups);
  eq(vm.groupTabs.length, tabs.length, 'setGroups 生成同数量 tab');
  eq(vm.resolveGroupTitle(BOOK_GROUP_ID_UNREAD), '未读', '内置分组标题');
  eq(vm.resolveGroupTitle(4), '科幻', '自定义分组标题');
  eq(vm.resolveGroupTitle(999), '分组 999', '未知分组兜底');
  eq(vm.resolveGroupTitle(BOOK_GROUP_ID_ALL), '全部书籍', '全部书籍标题');

  vm.setGroupCounts(counts);
  eq(vm.groupTabs[0].count, 12, 'setGroupCounts 更新角标');
}

/* ═══════════════════════ 测试 14：toLightBook ═══════════════════════ */
console.log('\n[14] 投影 → 轻量 Book');
{
  const it = item({
    bookUrl: 'u://1', name: 'N', author: 'A', origin: 'https://o', originName: 'ON',
    coverUrl: 'https://c', customCoverUrl: 'file://c2', totalChapterNum: 9, durChapterIndex: 4,
    durChapterPos: 22, durChapterTime: 111, latestChapterTime: 222, lastCheckCount: 1,
    type: 8, group: 2, order: 5, canUpdate: false, wordCount: '9万字', kind: '连载',
    customTag: '玄幻', seriesId: 'S', seriesOrder: 3,
  });
  const book = BookshelfViewModel.toLightBook(it);
  eq(book.bookUrl, 'u://1', 'bookUrl');
  eq(book.name, 'N', 'name');
  eq(book.author, 'A', 'author');
  eq(book.origin, 'https://o', 'origin');
  eq(book.customCoverUrl, 'file://c2', '自定义封面');
  eq(book.totalChapterNum, 9, '目录数');
  eq(book.durChapterIndex, 4, '阅读章索引');
  eq(book.durChapterPos, 22, '章内位置');
  eq(book.group, 2, '分组掩码');
  eq(book.order, 5, '自定义序');
  eq(book.canUpdate, false, 'canUpdate');
  eq(book.seriesId, 'S', '系列');
  eq(book.seriesOrder, 3, '卷序');
}

/* ═══════════════════════ 测试 15：空态与汇总 ═══════════════════════ */
console.log('\n[15] 空态 / 汇总 / 标题');
{
  const vm = new BookshelfViewModel(null);
  eq(vm.shouldShowEmpty(), false, '还没加载过时不画空态', vm.isLoading);
  vm.applyLoaded([]);
  ok(vm.shouldShowEmpty(), '加载完且 0 本 → 画空态');
  eq(vm.emptyText, SHELF_EMPTY_TEXT, '真空书架文案');
  eq(vm.emptyText, '书架还是空的', '空态文案字面');
  eq(vm.headerSubtitle(), '0 本', '0 本副标题');

  vm.filter = ShelfFilter.UNREAD;
  vm.rebuildVisible();
  eq(vm.emptyText, SHELF_EMPTY_FILTER_TEXT, '筛选无结果文案');

  vm.applyLoaded([item({ bookUrl: 'u://1' })]);
  vm.groupTitle = '全部书籍';
  eq(vm.headerTitle(), '全部书籍', '非多选态标题是分组名');
  eq(vm.headerSubtitle(), '1 本', '1 本副标题');

  /* ═══════════════════════════════════════════════════════════
   * 「详情页补好封面，返回书架要自动显示」—— 静态锁
   *   真机踩过三个坑，逐个用断言钉住，改坏了这里会红：
   *   ① 书架 @Component 拿不到 onPageShow，只能靠 dcb:tabRevisible 广播；
   *      而「首次广播」标记若只在收到信号时清，启动那次信号一旦丢失（早于注册监听），
   *      标记就永远是 true —— 用户第一次真实返回被当成首次跳过，书架不刷新。
   *   ② LazyForEach 的 key 只含 bookUrl + 选中态，封面换了 key 没换 → 框架复用旧组件，
   *      数据层拿到新 cell 也不重绘。
   *   ③ 详情页也订阅 dcb:books，而它自己换封面会 updateBook 广播，形成
   *      reload → 补封面 → 再广播 的自激循环，顶栏永远「刷新中」。
   * ═══════════════════════════════════════════════════════════ */
  const shelfSrc = fs.readFileSync(ETS + '/pages/BookshelfPage.ets', 'utf8');
  ok(shelfSrc.indexOf('this.firstTabRevisible = false;') >= 0,
    'aboutToAppear 必须清掉「首次广播」标记（否则返回书架不刷新）');
  ok(shelfSrc.indexOf('private cellKey(cell: ShelfBookCell): string') >= 0,
    'LazyForEach 必须用 cellKey，不能只有 bookUrl');
  ok(shelfSrc.indexOf('${this.coverOf(cell)}') >= 0,
    'cellKey 必须包含实际展示的封面地址');
  ok(shelfSrc.indexOf('(cell: ShelfBookCell) => `${cell.bookUrl}#${cell.isSelected ? 1 : 0}`') < 0,
    '禁止退回「key 只有 bookUrl + 选中态」的旧写法');
  ok(shelfSrc.indexOf('TEMPSHELF') < 0, '不允许残留临时诊断日志');

  const infoPageSrc = fs.readFileSync(ETS + '/pages/BookInfoPage.ets', 'utf8');
  ok(infoPageSrc.indexOf('lastSelfCoverWriteAt') >= 0,
    '详情页 onBooksChanged 必须忽略自己写库触发的广播（防自激循环）');

  const infoVmSrc = fs.readFileSync(ETS + '/viewmodel/BookInfoViewModel.ets', 'utf8');
  ok(infoVmSrc.indexOf('this.coverUrl = stored;') >= 0,
    '补封面后内存展示值必须与落库值同源（否则会重复下载 + 反复广播）');
  ok(infoVmSrc.indexOf('TEMPCOVER') < 0, '不允许残留临时诊断日志');
}

}

main().then(() => {
  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}, (err) => {
  console.log('\n测试脚本自身异常: ' + (err && err.stack ? err.stack : err));
  process.exit(2);
});
