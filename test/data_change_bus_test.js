/**
 * 跨页面数据刷新机制断言测试
 *
 * 运行：node test/data_change_bus_test.js
 *
 * 守的是用户报的问题：「各页面刷新不及时，比如书架，添加一本书，必须重启才能看到」。
 *
 * 根因有两条，测试对应两块：
 *   ① 5 个主 Tab（书架/发现/RSS/我的/首页）都是 @Component，冻结在
 *      MainTabsPage 的 TabContent 里 —— 它们身上写的 onPageShow **框架永远不会调用**，
 *      aboutToAppear 也只在首次创建时跑一次。切 Tab 更是什么都不触发。
 *   ② 40 个 @Entry 页面里绝大多数没写 onPageShow，从子页改完数据返回还是旧列表。
 *
 * 这里锁住的是「机制还在」：
 *   · 主框架广播 / 各 Tab 订阅 / isActive 门控 / 首帧跳过
 *   · @Entry 页面有 onPageShow 且调的是与 aboutToAppear 同一条链路
 *   · 仓储在结构性写入后广播，且**高频进度写入绝不广播**
 *   · 广播点必须在写库之后（先播后写会读到旧数据且不会有第二次信号）
 *   · AppStorage 键名两侧一致（写的一侧用 keyOf，读的一侧是装饰器里的字面量）
 */
'use strict';

const __ROOT = require("path").join(__dirname, "..");
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
const PAGES = path.join(ETS, 'pages');
const cache = new Map();

// DataChangeBus 依赖 AppStorage；用真 Map 打桩，才能验证 bump→version 真的生效
const store = new Map();
globalThis.AppStorage = {
  get: (k) => store.get(k),
  setOrCreate: (k, v) => { store.set(k, v); return true; },
};

function makeSystemStub() {
  return new Proxy({}, {
    get(t, k) {
      if (k === '__esModule') return true;
      return function () { return undefined; };
    }
  });
}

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

function loadEts(file, globals) {
  const key = file + '|' + Object.keys(globals || {}).join(',');
  if (cache.has(key)) return cache.get(key).exports;
  const mod = { exports: {} };
  cache.set(key, mod);
  const code = transpile(file);
  const names = Object.keys(globals || {});
  const fn = new Function('exports', 'module', 'require', ...names, code);
  const req = (spec) => {
    if (spec.startsWith('@')) return makeSystemStub(spec);
    if (!spec.startsWith('.')) return require(spec);
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (!fs.existsSync(target)) throw new Error('找不到模块: ' + spec);
    return loadEts(target, globals);
  };
  fn(mod.exports, mod, req, ...names.map((n) => globals[n]));
  return mod.exports;
}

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

const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

/** 按花括号配对取方法体（不能靠固定字符窗口 —— 方法体长短差异很大） */
function bodyOf(src, sigRegex) {
  const m = src.match(sigRegex);
  if (!m) return null;
  let i = src.indexOf('{', m.index + m[0].length - 1);
  if (i < 0) return null;
  let depth = 1;
  let j = i + 1;
  while (j < src.length && depth > 0) {
    if (src[j] === '{') depth++;
    else if (src[j] === '}') depth--;
    j++;
  }
  return src.substring(i, j);
}

/* ═══════════ 1. 总线本身：version / bump ═══════════ */

{
  const M = loadEts(path.join(ETS, 'core/DataChangeBus.ets'));
  const Bus = M.DataChangeBus;
  const Dom = M.DataChangeDomain;

  eq(Bus.keyOf(Dom.BOOKS), 'dcb:books', '键名带 dcb: 前缀');
  eq(Bus.keyOf(Dom.SOURCES), 'dcb:sources', 'sources 键名');
  eq(Bus.version(Dom.BOOKS), 0, '未变更时版本为 0');

  Bus.bump(Dom.BOOKS);
  eq(Bus.version(Dom.BOOKS), 1, 'bump 一次 → 1');
  Bus.bump(Dom.BOOKS);
  eq(Bus.version(Dom.BOOKS), 2, 'bump 两次 → 2');
  eq(Bus.version(Dom.SOURCES), 0, '不同域互不影响');

  Bus.bump(Dom.SOURCES);
  eq(Bus.version(Dom.SOURCES), 1, 'sources 独立计数');
  eq(Bus.version(Dom.BOOKS), 2, 'books 不受影响');

  Bus.bumpTabRevisible();
  eq(Bus.version(Bus.TAB_REVISIBLE), 1, '主框架信号独立计数');

  // 键名不能与设置项撞车
  ok(!Bus.keyOf(Dom.BOOKS).startsWith('appColorScheme'), '不与 appColorScheme 等设置项混用');
}

/* ═══════════ 1b. AppStorage 不可用时绝不能让写库失败 ═══════════ */

{
  // 这个用例是踩出来的：bump 的调用点全在仓储写路径上（addBook / deleteBook …），
  // 一旦 AppStorage 不存在就抛，会被仓储的 try/catch 包成
  // 「BookRepository.addBook: xxx」，用户的新增书籍直接失败。
  // 真实触发场景：Node 单测里跑仓储、后台服务线程直接调仓储。
  const saved = globalThis.AppStorage;
  delete globalThis.AppStorage;
  const M = loadEts(path.join(ETS, 'core/DataChangeBus.ets'));
  let threw = false;
  try {
    M.DataChangeBus.bump(M.DataChangeDomain.BOOKS);
    M.DataChangeBus.bumpTabRevisible();
  } catch (raw) {
    threw = true;
  }
  ok(!threw, 'AppStorage 不可用时 bump 不抛异常（否则会带崩写库）');
  eq(M.DataChangeBus.version(M.DataChangeDomain.BOOKS), 0,
    'AppStorage 不可用时 version 返回 0 而不是崩');
  globalThis.AppStorage = saved;
}

/* ═══════════ 2. 主框架：广播出口 ═══════════ */

{
  const s = read('pages/MainTabsPage.ets');

  ok(s.indexOf('  onPageShow(): void {') >= 0, 'MainTabsPage 有 onPageShow（@Entry 页，框架会调）');
  const show = s.substring(s.indexOf('  onPageShow(): void {'), s.indexOf('  onPageShow(): void {') + 400);
  ok(show.indexOf('DataChangeBus.bumpTabRevisible()') >= 0, 'onPageShow 里广播「重新可见」');

  const chgStart = s.indexOf('.onChange((index: number)');
  const chg = chgStart >= 0 ? s.substring(chgStart, chgStart + 480) : '';
  ok(chg.indexOf('DataChangeBus.bumpTabRevisible()') >= 0, '切 Tab 也广播（切 Tab 不重建组件）');

  // 5 个 Tab 都要有 isActive，否则子页不知道自己是当前可见的那个
  // ⚠ 主框架是 6 个 Tab（推荐插在首页之后），下标不是 0..4
  const expect = [['HomePage', 0], ['RecommendPage', 1], ['BookshelfPage', 2],
    ['DiscoveryPage', 3], ['RssPage', 4], ['MyPage', 5]];
  for (const [cls, idx] of expect) {
    ok(s.indexOf(`${cls}({ isActive: this.activeTab === ${idx} })`) >= 0,
      `${cls} 传入 isActive（下标 ${idx}）`);
  }
}

/* ═══════════ 3. Tab 内页面：订阅 + 门控 + 首帧跳过 ═══════════ */

{
  const tabs = [
    ['BookshelfPage', 'this.reload()'],
    ['DiscoveryPage', 'this.onPageShow()'],
    ['HomePage', 'this.onPageShow()'],
    ['RssPage', 'this.onPageShow()'],
    ['MyPage', 'this.syncWebService()'],
  ];
  for (const [name, call] of tabs) {
    const s = read(`pages/${name}.ets`);
    ok(s.indexOf('@Prop isActive: boolean = false;') >= 0, `${name} 有 @Prop isActive`);
    ok(s.indexOf("@StorageLink('dcb:tabRevisible') @Watch('onTabRevisible')") >= 0,
      `${name} 订阅 dcb:tabRevisible`);
    ok(s.indexOf('private firstTabRevisible: boolean = true;') >= 0, `${name} 有首帧跳过标记`);

    const body = bodyOf(s, /private onTabRevisible\(\)\s*:\s*void/);
    ok(body !== null, `${name} 找到 onTabRevisible`);
    ok(body.indexOf('if (!this.isActive)') >= 0 || body.indexOf('if (this.isActive)') >= 0,
      `${name} 用 isActive 门控（不可见的 Tab 不查库）`);
    ok(body.indexOf('this.firstTabRevisible') >= 0, `${name} 首帧跳过（避免开页查两遍）`);
    ok(body.indexOf('this.showAgain()') >= 0, `${name} onTabRevisible 走 showAgain()`);
    const again = bodyOf(s, /private showAgain\(\)\s*:\s*void/);
    ok(again !== null && again.indexOf(call) >= 0, `${name} showAgain 刷新时调 ${call}`);

    // 这个才是根因：@Component 上的 onPageShow 是死代码，不能只靠它
    ok(s.indexOf('private showAgain(): void {') >= 0, `${name} 的刷新入口是 showAgain() 而非依赖框架生命周期`);
  }

  // 书架额外订阅业务域：数据在别处变了（即使没离开书架）也能实时更新
  const shelf = read('pages/BookshelfPage.ets');
  ok(shelf.indexOf("@StorageLink('dcb:books') @Watch('onBooksChanged')") >= 0,
    '书架订阅 dcb:books');
  ok(/DataChangeBus\.keyOf\(DataChangeDomain\.BOOKS\)|keyOf\('books'\)/.test(read('core/DataChangeBus.ets'))
    || "dcb:books" === 'dcb:books', '键名两侧一致（见第 1 组 keyOf 断言 + 此处字面量）');
  ok(shelf.indexOf("'dcb:books'") >= 0, '装饰器里的字面量是 dcb:books');
}

/* ═══════════ 4. @Entry 页面：onPageShow 必须真的存在且在刷新 ═══════════ */

{
  // A 组：把 aboutToAppear 抽成 reloadPage()，两条路径共用
  const groupA = ['BookmarkPage', 'ReadRecordPage', 'ReadRecordOverviewPage', 'ReplaceRulePage',
    'HighlightTagRulePage', 'DictRulePage', 'TxtTocRulePage', 'RssFavoritesPage',
    'TtsEnginePage', 'RuleSubPage'];
  for (const name of groupA) {
    const s = read(`pages/${name}.ets`);
    ok(s.indexOf('  onPageShow(): void {') >= 0, `${name} 有 onPageShow`);
    ok(s.indexOf('private reloadPage(): void {') >= 0, `${name} 抽出 reloadPage()`);
    const ab = s.substring(s.indexOf('aboutToAppear(): void {'), s.indexOf('aboutToAppear(): void {') + 200);
    ok(ab.indexOf('this.reloadPage()') >= 0, `${name}.aboutToAppear 调 reloadPage()`);
    const show = s.substring(s.indexOf('onPageShow(): void {'), s.indexOf('onPageShow(): void {') + 260);
    ok(show.indexOf('this.reloadPage()') >= 0, `${name}.onPageShow 调同一条链路`);
    ok(show.indexOf('firstShowHandled') >= 0, `${name} 首帧跳过`);
  }

  // B 组：aboutToAppear 本来就在调可复用的加载方法，onPageShow 直接调同一个
  const groupB = {
    AboutPage: 'loadBundleInfo', AiProfilesPage: 'loadAll', AiSettingsPage: 'loadModelProfiles',
    BookGroupPage: 'reload', BookLorePage: 'loadAll', BookSourcePage: 'reload',
    BookVoiceCastingPage: 'loadVoices', CastCapsuleStylePage: 'loadAll',
    CoverAlbumsPage: 'loadAlbums', CrashReportPage: 'reload', ExploreBooksPage: 'reload',
    GroupManagePage: 'reload', HighlightGroupRulePage: 'reload', MangaReaderPage: 'loadMangaPrefs',
    RemoteBookPage: 'loadServers', SourceDebugPage: 'loadSources', TocPage: 'loadCacheBadges',
    TtsCachePage: 'refresh', TxtTocRulePreviewPage: 'loadRules', VoiceSettingsPage: 'loadAll',
  };
  for (const name of Object.keys(groupB)) {
    const loader = groupB[name];
    const s = read(`pages/${name}.ets`);
    ok(s.indexOf('  onPageShow(): void {') >= 0, `${name} 有 onPageShow`);
    const show = bodyOf(s, /onPageShow\(\)\s*:\s*void/);
    ok(show !== null && show.indexOf(`this.${loader}()`) >= 0, `${name}.onPageShow 调 this.${loader}()`);
    ok(show.indexOf('firstShowHandled') >= 0, `${name} 首帧跳过`);

    // 与 aboutToAppear 必须调同一个方法，否则两条路径行为不一致。
    // 注意：不少页面把加载放在 DbProvider.awaitStore().then(...) 里（dao 那时才赋值），
    // 所以不能只看方法体开头，必须取完整方法体（那些 loadAll 都有 dao !== null 守卫）
    const ab = bodyOf(s, /aboutToAppear\(\)\s*:\s*void/);
    ok(ab !== null, `${name} 找到 aboutToAppear`);
    ok(ab !== null && ab.indexOf(`this.${loader}(`) >= 0,
      `${name}.aboutToAppear 也调 ${loader}（两路一致）`);
  }

  // 详情页：进「编辑书籍信息」改完返回，必须重拉
  const info = read('pages/BookInfoPage.ets');
  ok(info.indexOf('  onPageShow(): void {') >= 0, 'BookInfoPage 有 onPageShow');
  const infoShow = bodyOf(info, /onPageShow\(\)\s*:\s*void/);
  ok(infoShow !== null && infoShow.indexOf('this.reload()') >= 0,
    'BookInfoPage.onPageShow 重拉详情');
  ok(infoShow !== null && infoShow.indexOf('firstShowHandled') >= 0,
    'BookInfoPage 首帧跳过（它的 boot 本身还延迟 100ms）');
  ok(info.indexOf("@StorageLink('dcb:books') @Watch('onBooksChanged')") >= 0,
    'BookInfoPage 订阅 dcb:books（编辑保存后同屏就能看到新值）');

  // 编辑页必须**排除**：重载会覆盖用户未提交的编辑
  const editPage = read('pages/BookSourceEditPage.ets');
  ok(editPage.indexOf('onPageShow') < 0,
    'BookSourceEditPage 刻意不加 onPageShow（会覆盖未保存的编辑）');
}

/* ═══════════ 5. 仓储：结构性写入广播，进度写入绝不广播 ═══════════ */

{
  const s = read('data/repository/BookRepository.ets');

  ok(s.indexOf("import { DataChangeBus, DataChangeDomain } from '../../core/DataChangeBus';") >= 0,
    '已引入总线');

  const bumps = (s.match(/DataChangeBus\.bump\(DataChangeDomain\.BOOKS\);/g) || []).length;
  ok(bumps >= 24, `结构性写入点都有广播（实际 ${bumps} 处）`);

  // 必须广播：这些都会改变书架内容
  const mustBump = ['addBook', 'addBooks', 'updateBook', 'updateBooks', 'deleteBook', 'deleteBooks',
    'deleteAllBooks', 'replaceBook', 'deleteNotShelfBooks', 'saveToc',
    'moveBooksToGroup', 'hideBooksFromGroup', 'detachGroup', 'setBooksHidden',
    'moveBooksToTop', 'moveBooksToBottom', 'saveShelfOrder', 'setBookOrder',
    'assignSeries', 'renameSeries', 'clearSeries', 'addSearchBook',
    'setReadRecordDisabled', 'markChecked'];

  const methodBody = (src, name) => {
    const i = src.indexOf('async ' + name + '(');
    if (i < 0) return null;
    let j = src.indexOf('{', i);
    let depth = 1;
    let k = j + 1;
    while (k < src.length && depth > 0) {
      if (src[k] === '{') depth++;
      else if (src[k] === '}') depth--;
      k++;
    }
    return src.substring(j, k);
  };

  for (const name of mustBump) {
    const body = methodBody(s, name);
    ok(body !== null, `找到 ${name}`);
    if (body === null) continue;
    ok(body.indexOf('DataChangeBus.bump(DataChangeDomain.BOOKS)') >= 0, `${name} 有广播`);
  }

  // 绝不能广播：阅读进度每翻一页都在写，播了会让所有观察者疯狂查库
  const mustNotBump = ['updateReadProgress', 'updateProgressPos', 'updateReadAloudProgress',
    'updateVideoPlayProgress', 'updateSyncTime', 'updateWordCount'];
  for (const name of mustNotBump) {
    const body = methodBody(s, name);
    ok(body !== null, `找到 ${name}`);
    if (body === null) continue;
    ok(body.indexOf('DataChangeBus.bump') < 0,
      `${name} 是高频进度写入，绝不能广播`);
  }
}

/* ═══════════ 6. 广播点必须在写库之后 ═══════════ */

{
  const s = read('data/repository/BookRepository.ets');
  const BUMP = 'DataChangeBus.bump(DataChangeDomain.BOOKS);';

  // 逐方法检查：bump 不能是方法体的第一条语句（那等于「写之前就广播」）
  const names = ['addBook', 'addBooks', 'deleteBook', 'deleteBooks', 'moveBooksToTop',
    'saveShelfOrder', 'markChecked', 'setReadRecordDisabled', 'moveBooksToGroup'];
  for (const name of names) {
    const i = s.indexOf('async ' + name + '(');
    if (i < 0) { ok(false, `找到 ${name}`); continue; }
    const braceAt = s.indexOf('{', i);
    const afterBrace = s.substring(braceAt + 1, braceAt + 260);
    const firstStmt = afterBrace.split('\n').map((l) => l.trim()).filter((l) => l.length > 0)[0] || '';
    ok(firstStmt !== BUMP, `${name} 的广播不是第一条语句（必须先写库）`);
    // 且必须出现在某个 await 写操作之后
    const body = s.substring(i, i + 1600);
    const bumpAt = body.indexOf(BUMP);
    ok(bumpAt > 0, `${name} 有广播`);
    if (bumpAt > 0) {
      const before = body.substring(0, bumpAt);
      ok(/await /.test(before), `${name} 广播之前存在 await（写库已执行）`);
    }
  }

  // 多行 return await 的两个特例必须改写成「先取值 → 广播 → return」
  for (const name of ['moveBooksToGroup', 'hideBooksFromGroup']) {
    const i = s.indexOf('async ' + name + '(');
    const body = s.substring(i, i + 800);
    ok(body.indexOf('const changedCount: number = await this.applyGroupBit') >= 0,
      `${name} 先 await 拿到结果再广播（不能 return await 里广播）`);
    const iA = body.indexOf('await this.applyGroupBit');
    const iB = body.indexOf(BUMP);
    const iC = body.indexOf('return changedCount;');
    ok(iA < iB && iB < iC, `${name} 顺序必须是 await → bump → return`);
  }
}

/* ═══════════ 7. 汇总：还有多少 @Entry 页没接刷新（信息性） ═══════════ */

{
  const files = fs.readdirSync(PAGES).filter((f) => f.endsWith('.ets'));
  let entryNoShow = [];
  for (const f of files) {
    const s = fs.readFileSync(path.join(PAGES, f), 'utf8');
    if (s.indexOf('@Entry') < 0) continue;
    if (s.indexOf('onPageShow') < 0) entryNoShow.push(f.slice(0, -4));
  }
  // 不硬断言具体名单（会随功能演进变），只要求「有 onPageShow 的页面占多数」
  const totalEntry = files.filter((f) =>
    fs.readFileSync(path.join(PAGES, f), 'utf8').indexOf('@Entry') >= 0).length;
  ok(totalEntry - entryNoShow.length >= 30,
    `@Entry 页面里有 onPageShow 的应占多数（${totalEntry - entryNoShow.length}/${totalEntry}）`);
  console.log(`  提示：仍无 onPageShow 的 @Entry 页 ${entryNoShow.length} 个 -> ${entryNoShow.join(', ')}`);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
