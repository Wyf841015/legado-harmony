/**
 * 「调整分组」单测（单本长按 → 调整分组浮层）。
 *
 * 背景：真机验收 §6.9 ① 记录「找不到把书调整到某个分组的入口」。核查后：
 *   数据层（books.group 位掩码）、repository（moveBooksToGroup / hideBooksFromGroup）、
 *   多选操作条的「分组」菜单都已具备，**唯独单本长按菜单只有置顶/隐藏/详情/删除**。
 *   本测试钉死新补的三件事：
 *     1. ViewModel 新增 moveBookToGroup(bookUrl, groupId) / bookGroupMask(bookUrl)
 *     2. 页面菜单出现「调整分组」，点击后打开 groupPickerOverlay
 *     3. 浮层点一行 = 置位/清位切换，写库失败要回滚本地掩码
 *
 * 运行：node test/group_assign_test.js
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

/** 假仓储：只实现本测试用到的三个方法 */
class FakeGroupRepo {
  constructor(books) {
    this.books = books || [];        // getBooksByUrls 的返回
    this.calls = [];                 // { op, urls, groupId }
    this.failMask = false;
  }
  async getBooksByUrls(urls) {
    this.calls.push({ op: 'get', urls });
    if (this.failMask) { throw new Error('查库失败'); }
    return this.books;
  }
  async moveBooksToGroup(urls, groupId) {
    this.calls.push({ op: 'add', urls, groupId });
    return urls.length;
  }
  async hideBooksFromGroup(urls, groupId) {
    this.calls.push({ op: 'remove', urls, groupId });
    return urls.length;
  }
}

function shelfItem(over) {
  const it = new BookShelfItem();
  it.bookUrl = 'u://a';
  it.name = '测试书';
  it.group = 0;
  if (over) { Object.assign(it, over); }
  return it;
}

/* ═══════════ 7. ViewModel：moveBookToGroup / bookGroupMask ═══════════ */
console.log('\n[1] ViewModel.moveBookToGroup —— 单本置位');
{
  const repo = new FakeGroupRepo();
  const vm = new BookshelfViewModel(repo);
  vm.applyLoaded([shelfItem({ bookUrl: 'u://a', group: 1 })]);

  const changed = await vm.moveBookToGroup('u://a', 4);
  eq(changed, 1, '返回仓库给的实际变更数');
  eq(repo.calls[0].op, 'add', '走 repository.moveBooksToGroup');
  eq(repo.calls[0].urls.length, 1, '只传一本书');
  eq(repo.calls[0].urls[0], 'u://a', '传的是目标 bookUrl');
  eq(repo.calls[0].groupId, 4, '传的是目标 groupId');

  const row = vm.books.filter((b) => b.bookUrl === 'u://a')[0];
  eq(row.group, 5, '本地掩码同步置位（1 | 4 = 5）');

  const again = await vm.moveBookToGroup('u://a', 4);
  eq(again, 1, '已在组内再点一次不报错（幂等写库）');
  eq(vm.books[0].group, 5, '掩码不重复叠加');
}

console.log('\n[2] ViewModel.moveBookToGroup —— 非法入参不发请求');
{
  const repo = new FakeGroupRepo();
  const vm = new BookshelfViewModel(repo);
  eq(await vm.moveBookToGroup('u://a', 0), 0, 'groupId=0 直接返回 0');
  eq(await vm.moveBookToGroup('u://a', -3), 0, '内置虚拟分组（负数）直接返回 0');
  eq(repo.calls.length, 0, '一次库操作都没发');
}

console.log('\n[3] ViewModel.bookGroupMask —— 从库里现查掩码');
{
  const repo = new FakeGroupRepo([shelfItem({ bookUrl: 'u://a', group: 6 })]);
  const vm = new BookshelfViewModel(repo);
  eq(await vm.bookGroupMask('u://a'), 6, '返回该书真实掩码');
  eq(repo.calls[0].op, 'get', '走 getBooksByUrls 查库，不读内存列表');

  const empty = new FakeGroupRepo([]);
  const vm2 = new BookshelfViewModel(empty);
  eq(await vm2.bookGroupMask('u://a'), 0, '库里查不到 → 0（不抛错）');

  const repo3 = new FakeGroupRepo([shelfItem({ group: 2 })]);
  const vm3 = new BookshelfViewModel(repo3);
  eq(await vm3.bookGroupMask(''), 0, '空 bookUrl → 0');
  eq(repo3.calls.length, 0, '空 bookUrl 不查库');
}

console.log('\n[4] ViewModel.hideBookFromGroup —— 单本清位（浮层「移出」用）');
{
  const repo = new FakeGroupRepo();
  const vm = new BookshelfViewModel(repo);
  vm.applyLoaded([shelfItem({ bookUrl: 'u://a', group: 5 })]);
  const changed = await vm.hideBookFromGroup('u://a', 4);
  eq(changed, 1, '返回变更数');
  eq(repo.calls[0].op, 'remove', '走 repository.hideBooksFromGroup');
  eq(vm.books[0].group, 1, '掩码清位（5 & ~4 = 1）');
}

/* ═══════════ 8. 页面源码：入口与浮层接线 ═══════════ */
console.log('\n[5] BookshelfPage 源码接线');
{
  const pageSrc = fs.readFileSync(path.join(ETS, 'pages/BookshelfPage.ets'), 'utf8');

  ok(/const BOOK_ACT_GROUP: number = 4;/.test(pageSrc), '定义了 BOOK_ACT_GROUP 常量');
  ok(/this\.actionRow\(BOOK_ACT_GROUP\)/.test(pageSrc), '单本长按菜单里渲染了这一行');
  ok(/if \(id === BOOK_ACT_GROUP\) \{\s*return '调整分组';/.test(pageSrc), '菜单文案是「调整分组」');
  ok(/id === BOOK_ACT_GROUP\) \{\s*this\.openGroupPickerFor\(/.test(pageSrc),
    '点击后调 openGroupPickerFor（不是直接改数据）');
  ok(/private openGroupPickerFor\(bookUrl: string, name: string\): void/.test(pageSrc),
    'openGroupPickerFor 存在');
  ok(/this\.vm\.bookGroupMask\(bookUrl\)/.test(pageSrc), '打开浮层时从库里读当前掩码');
  // 2026-12-11：分组选择浮层从「页面内自绘」迁到系统半模态 ui/BottomSheet（bindSheet）。
  // 判据改指新结构，原语义一条不丢：面板能弹出来 + 内容方法存在 + 已接入面板。
  ok(/if \(this\.showGroupPicker\) \{\s*BottomSheet\(\{/.test(pageSrc),
    '浮层已挂到系统半模态');
  ok(/@Builder\s+groupPickerSheetContent\(\)/.test(pageSrc), 'groupPickerSheetContent 已定义');
  ok(/this\.groupPickerSheetContent\(\)/.test(pageSrc), '内容已接入面板');
  ok(/ForEach\(this\.customGroups\(\)/.test(pageSrc), '列出的是自定义分组（内置分组没有位值）');
  ok(/this\.togglePickerGroup\(group\)/.test(pageSrc), '点击一行走 togglePickerGroup');

  // 关键：置位/清位两个方向都在用
  ok(/this\.vm\.moveBookToGroup\(bookUrl, group\.groupId\)/.test(pageSrc), '加入走 moveBookToGroup');
  ok(/this\.vm\.hideBookFromGroup\(bookUrl, group\.groupId\)/.test(pageSrc), '移出走 hideBookFromGroup');
  ok(/const add: boolean = \(prev & group\.groupId\) === 0;/.test(pageSrc),
    '以「当前位是否为 0」决定加入还是移出');
  ok(/this\.pickerMask = prev;/.test(pageSrc), '写库失败回滚本地掩码');

  // 不能在单本路径上误用多选接口（selectedUrls 为空会静默无操作）
  const single = pageSrc.slice(pageSrc.indexOf('private togglePickerGroup'),
    pageSrc.indexOf('private unhideOne'));
  ok(single.length > 0, '截取到 togglePickerGroup 函数体');
  ok(!/moveSelectedToGroup|removeSelectedFromGroup/.test(single),
    '单本路径不调多选接口（会因 selectedUrls 为空静默失败）');
}

console.log('\n[6] ViewModel 源码：新方法不是空壳');
{
  const vmSrc = fs.readFileSync(path.join(ETS, 'viewmodel/BookshelfViewModel.ets'), 'utf8');
  ok(/async moveBookToGroup\(bookUrl: string, groupId: number\): Promise<number>/.test(vmSrc),
    'moveBookToGroup 签名正确');
  ok(/async bookGroupMask\(bookUrl: string\): Promise<number>/.test(vmSrc),
    'bookGroupMask 签名正确');
  const body = vmSrc.slice(vmSrc.indexOf('async moveBookToGroup'), vmSrc.indexOf('async bookGroupMask'));
  ok(/repo\.moveBooksToGroup\(\[bookUrl\], groupId\)/.test(body), '走仓储且是单本数组');
  ok(/applyGroupMask\(\[bookUrl\], groupId, true\)/.test(body), '本地掩码同步，不然浮层/列表要等重查');
}

/* ═══════════ 9. 汇总 ═══════════ */
}

main().then(() => {
  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}, (err) => {
  console.log('\n测试脚本自身异常: ' + (err && err.stack ? err.stack : err));
  process.exit(2);
});
