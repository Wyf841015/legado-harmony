/**
 * BackupViewModel 断言测试 —— 真源码转译后跑一遍
 *
 * 运行：node test/backup_viewmodel_test.js
 *
 * VM 只依赖端口与类型面：backup/BackupManager、backup/BookSourceIO、data/db/DbProvider、
 * data/dao/* 全部用类型桩（服务层本体由 .compiler 全量检查覆盖）；VM 的
 * 文件命名/时间格式化/预览校验/恢复聚合是真逻辑，Fake 端口跑真流程。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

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

/**
 * 鸿蒙 @kit.* 模块在 node 侧不存在。
 * 上一版只用到类型导入（转译后被擦除）所以没暴露；utils/AppPrefs 起 preferences 变成
 * 运行期值依赖，必须给桩，否则 require('@kit.ArkData') 直接 MODULE_NOT_FOUND。
 * preferences 桩给可用的内存实现，方便将来真的测到读写路径。
 */
const PREFS_MEM = new Map();
const KIT_STUB = {
  '@kit.ArkData': {
    preferences: {
      getPreferences: async () => ({
        get: async (key, def) => (PREFS_MEM.has(key) ? PREFS_MEM.get(key) : def),
        put: async (key, val) => { PREFS_MEM.set(key, val); },
        flush: async () => {}
      })
    },
    relationalStore: {}
  },
  '@kit.AbilityKit': { common: {} }
};

const STUBS = {};

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    // 鸿蒙 kit 裸模块名走桩表
    if (typeof spec === 'string' && spec.startsWith('@kit.')) {
      return KIT_STUB[spec] !== undefined ? KIT_STUB[spec] : {};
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

/* ═══ 桩：backup/BackupManager（parse 用真 JSON 逻辑的最小实现） ═══ */

class SnapshotStub {
  constructor() {
    this.version = 1;
    this.createdAt = 0;
    this.bookSources = [];
    this.books = [];
    this.bookGroups = [];
    this.replaceRules = [];
  }
  counts() {
    return {
      bookSources: this.bookSources.length,
      books: this.books.length,
      bookGroups: this.bookGroups.length,
      replaceRules: this.replaceRules.length,
    };
  }
  isEmpty() {
    return this.bookSources.length === 0 && this.books.length === 0
      && this.bookGroups.length === 0 && this.replaceRules.length === 0;
  }
}

const BACKUP_MANAGER_STUB = {
  BACKUP_VERSION: 1,
  BackupSnapshot: SnapshotStub,
  BackupParseResult: null,
  BackupManager: {
    /**
     * 与真实现同口径：连字符前缀 + 版本 + 可选设备名 + 时间戳。
     * WebDAV 上传现在走这个方法（不再用本地下划线命名），桩里必须跟着实现，
     * 否则 VM 调用会抛 undefined is not a function，被 try/catch 吞成「上传失败」。
     */
    defaultFileName: (at, deviceName) => {
      const d = new Date(at > 0 ? at : Date.now());
      const pad = (n) => (n < 10 ? `0${n}` : `${n}`);
      const stamp = `${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}`
        + `-${pad(d.getHours())}${pad(d.getMinutes())}${pad(d.getSeconds())}`;
      const dev = (deviceName || '').trim();
      return `legado-backup${dev.length > 0 ? '-' + dev : ''}-v1-${stamp}.json`;
    },
    serialize: (snap, pretty) => JSON.stringify(snap, null, pretty ? 2 : 0),
    parse: (text) => {
      try {
        const obj = JSON.parse(text);
        const snap = new SnapshotStub();
        snap.version = typeof obj.version === 'number' ? obj.version : 1;
        snap.createdAt = typeof obj.createdAt === 'number' ? obj.createdAt : 0;
        snap.bookSources = Array.isArray(obj.bookSources) ? obj.bookSources : [];
        snap.books = Array.isArray(obj.books) ? obj.books : [];
        snap.bookGroups = Array.isArray(obj.bookGroups) ? obj.bookGroups : [];
        snap.replaceRules = Array.isArray(obj.replaceRules) ? obj.replaceRules : [];
        return { ok: true, snapshot: snap, version: snap.version, error: '' };
      } catch (e) {
        return { ok: false, snapshot: null, version: 0, error: 'JSON 解析失败：' + e.message };
      }
    },
    collectFromDaos: async (sourceDao, bookDao, ruleDao, groups, createdAt) => {
      const snap = new SnapshotStub();
      snap.bookSources = await sourceDao.all();
      snap.books = await bookDao.getAll();
      snap.replaceRules = await ruleDao.all();
      snap.bookGroups = groups;
      snap.createdAt = createdAt;
      return snap;
    },
    restoreBookSources: async (dao, snap, mode) => {
      return { inserted: snap.bookSources.length, updated: 0, skipped: 0,
        duplicated: 0, duplicateDropped: 0, failed: 0, mode };
    },
    restoreBooks: async (dao, snap) => snap.books.length,
    restoreReplaceRules: async (dao, snap) => snap.replaceRules.length,
    describe: (snap) => {
      const c = snap.counts();
      return `书源 ${c.bookSources} 个 / 书籍 ${c.books} 本 / 分组 ${c.bookGroups} 个 / 替换规则 ${c.replaceRules} 条`;
    },
  },
};
STUBS[path.join(ETS, 'backup/BackupManager.ets')] = BACKUP_MANAGER_STUB;

/* WebDavConfig / WebDavEntry / WebDavClient 桩（VM 只用类型面 + new 配置对象） */
class WebDavConfigStub {
  constructor() {
    this.baseUrl = '';
    this.username = '';
    this.password = '';
    this.remoteDir = 'backup';
    this.connectTimeout = 10;
    this.readTimeout = 30;
  }
  isValid() {
    return this.baseUrl.length > 0 && this.username.length > 0;
  }
}
BACKUP_MANAGER_STUB.WebDavConfig = WebDavConfigStub;
BACKUP_MANAGER_STUB.WebDavEntry = null;
BACKUP_MANAGER_STUB.WebDavResult = null;
BACKUP_MANAGER_STUB.WebDavClient = class WebDavClient {};

STUBS[path.join(ETS, 'backup/BookSourceIO.ets')] = {
  BookSourceMergeMode: { OVERWRITE: 0, SKIP: 1, DUPLICATE: 2 },
  BookSourceMergeResult: null,
};

STUBS[path.join(ETS, 'data/db/DbProvider.ets')] = {
  DbProvider: class DbProvider {
    static async awaitStore() {
      return {};
    }
  },
};
STUBS[path.join(ETS, 'data/dao/BookSourceDao.ets')] = { BookSourceDao: class BookSourceDao {} };
STUBS[path.join(ETS, 'data/dao/BookDao.ets')] = { BookDao: class BookDao {} };
STUBS[path.join(ETS, 'data/dao/ReplaceRuleDao.ets')] = { ReplaceRuleDao: class ReplaceRuleDao {} };

/* ═══ 载入被测模块 ═══ */

const BVM = loadEts(path.join(ETS, 'viewmodel/BackupViewModel.ets'));

/* ═══ 断言工具 ═══ */

let passed = 0;
let failed = 0;
const failures = [];

function check(group, name, actual, expected) {
  if (Object.is(actual, expected)) {
    passed += 1;
  } else {
    failed += 1;
    failures.push(`[${group}] ${name}\n      期望: ${JSON.stringify(expected)}\n      实际: ${JSON.stringify(actual)}`);
  }
}

function checkTrue(group, name, cond) {
  if (cond) {
    passed += 1;
  } else {
    failed += 1;
    failures.push(`[${group}] ${name} 期望真，实际假`);
  }
}

function checkContains(group, name, haystack, needle) {
  if (typeof haystack === 'string' && haystack.indexOf(needle) >= 0) {
    passed += 1;
  } else {
    failed += 1;
    failures.push(`[${group}] ${name}\n      期望含: ${JSON.stringify(needle)}\n      实际: ${JSON.stringify(haystack)}`);
  }
}

/* ═══ 纯函数 ═══ */

check('backupFileName', '正常时间戳', BVM.backupFileName(1700000000000), 'legado_backup_1700000000000.json');
check('backupFileName', 'NaN → 0', BVM.backupFileName(Number.NaN), 'legado_backup_0.json');
check('backupFileName', '负数 → 0', BVM.backupFileName(-5), 'legado_backup_0.json');

check('backupFileTime', '回读时间戳', BVM.backupFileTime('legado_backup_1700000000000.json'), 1700000000000);

// ── 备份范围（忽略项）：关掉的类别不进快照 ──
{
  const sc = new BVM.BackupScope();
  check('BackupScope', '默认全选不算空', sc.isEmpty(), false);
  check('BackupScope', '默认无排除项', sc.excludedNames().length, 0);

  sc.books = false;
  check('BackupScope', '只关书架 → 排除一项', sc.excludedNames().join(','), '书架');

  sc.bookSources = false;
  sc.bookGroups = false;
  sc.replaceRules = false;
  // v2 新增四类也要一起关，否则「全关」不成立
  check('BackupScope', '只关数据类、新增类还开着 → 不算空', sc.isEmpty(), false);
  sc.bookmarks = false;
  sc.readRecords = false;
  sc.rssSources = false;
  sc.settings = false;
  check('BackupScope', '八类全关时 isEmpty', sc.isEmpty(), true);
  check('BackupScope', '全关时排除八项', sc.excludedNames().length, 8);

  // applyBackupScope：按范围裁剪，且不改入参
  const snap = new SnapshotStub();
  snap.bookSources = [{ url: 's1' }];
  snap.books = [{ url: 'b1' }];
  snap.bookGroups = [{ id: 1 }];
  snap.replaceRules = [{ id: 2 }];
  const scope = new BVM.BackupScope();
  scope.books = false;
  scope.replaceRules = false;
  const out = BVM.applyBackupScope(snap, scope);
  check('applyBackupScope', '书源保留', out.bookSources.length, 1);
  check('applyBackupScope', '书架被清空', out.books.length, 0);
  check('applyBackupScope', '分组保留', out.bookGroups.length, 1);
  check('applyBackupScope', '替换规则被清空', out.replaceRules.length, 0);
  check('applyBackupScope', '不改入参', snap.books.length, 1);
  check('applyBackupScope', '保留 version', out.version, snap.version);
  check('applyBackupScope', '保留 createdAt', out.createdAt, snap.createdAt);
}

// ── 设备名（P2-10）：拼进文件名但不能破坏时间解析 ──
check('deviceName', '空串不加后缀', BVM.backupFileName(1700000000000, ''), 'legado_backup_1700000000000.json');
check('deviceName', '正常设备名', BVM.backupFileName(1700000000000, '手机A'), 'legado_backup_1700000000000_手机A.json');
check('deviceName', '首尾空白被 trim', BVM.backupFileName(1700000000000, '  手机A  '), 'legado_backup_1700000000000_手机A.json');
// 会把远端目录结构弄坏的字符必须被清掉
check('deviceName', '斜杠被清洗', BVM.backupFileName(1700000000000, 'a/b'), 'legado_backup_1700000000000_a_b.json');
check('deviceName', '问号被清洗', BVM.backupFileName(1700000000000, 'a?b'), 'legado_backup_1700000000000_a_b.json');
check('deviceName', '超长截断', BVM.sanitizeDeviceName('x'.repeat(40)).length, 24);
check('deviceName', 'sanitizeDeviceName 空格转下划线', BVM.sanitizeDeviceName('a b'), 'a_b');

// 带设备名的文件名必须还能解析出时间戳，否则远端列表全成「未知时间」
check('deviceName', '回读带设备名的时间戳',
  BVM.backupFileTime('legado_backup_1700000000000_手机A.json'), 1700000000000);
check('deviceName', '回读带设备名的中文设备名',
  BVM.backupFileTime('legado_backup_123_我的设备.json'), 123);
check('deviceName', '纯设备名无时间 → 0', BVM.backupFileTime('legado_backup_手机A.json'), 0);
check('backupFileTime', '无关名 → 0', BVM.backupFileTime('other.json'), 0);
check('backupFileTime', '坏数字 → 0', BVM.backupFileTime('legado_backup_abc.json'), 0);

check('formatBackupTime', '0 → 未知时间', BVM.formatBackupTime(0), '未知时间');
{
  // 与测试侧同一 Date 逻辑计算期望（本地时区）
  const t = 1764000000000;
  const d = new Date(t);
  const pad = (n) => (n < 10 ? '0' + String(n) : String(n));
  const expect = `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  check('formatBackupTime', '本地时区格式化', BVM.formatBackupTime(t), expect);
}

/* validateRestore */
{
  const bad = { ok: false, snapshot: null, version: 0, error: 'JSON 解析失败' };
  check('validateRestore', '解析失败透传', BVM.validateRestore(bad), 'JSON 解析失败');
  const noErr = { ok: false, snapshot: null, version: 0, error: '' };
  check('validateRestore', '无错误文案 → 默认文案', BVM.validateRestore(noErr), '备份文件无法解析');
  const empty = new SnapshotStub();
  const emptyResult = { ok: true, snapshot: empty, version: 1, error: '' };
  check('validateRestore', '空备份拒绝', BVM.validateRestore(emptyResult), '备份内容为空（四类数据都没有），无需恢复');
  const high = new SnapshotStub();
  high.bookSources = [{}];
  const highResult = { ok: true, snapshot: high, version: 2, error: '' };
  checkContains('validateRestore', '版本过高提示升级', BVM.validateRestore(highResult), '请先升级');
  const okSnap = new SnapshotStub();
  okSnap.bookSources = [{}];
  const okResult = { ok: true, snapshot: okSnap, version: 1, error: '' };
  check('validateRestore', 'v1 非空通过', BVM.validateRestore(okResult), '');
}

/* summaryFromMerge */
{
  const s = BVM.summaryFromMerge({ inserted: 3, updated: 2, skipped: 1,
    duplicated: 0, duplicateDropped: 0, failed: 0 });
  check('summaryFromMerge', 'inserted 映射', s.sourcesAdded, 3);
  check('summaryFromMerge', 'updated 映射', s.sourcesUpdated, 2);
  check('summaryFromMerge', 'skipped 映射', s.sourcesSkipped, 1);
  check('summaryFromMerge', '汇总文本', s.text(),
    '书源 新增3/更新2/跳过1 · 书籍 0 · 规则 0 · 分组 0 · 书签 0 · 阅读记录 0 · RSS 0 · 设置 0');
}

/* ═══ Fake 端口 ═══ */

class FakeDataPort {
  constructor(snapshot) {
    this.snap = snapshot;
    this.calls = [];
    this.mergeResult = { inserted: 2, updated: 1, skipped: 1,
      duplicated: 0, duplicateDropped: 0, failed: 0 };
    this.booksRestored = 4;
    this.rulesRestored = 5;
    this.bookmarksRestored = 7;
    this.readRecordsRestored = 8;
    this.rssRestored = 9;
    this.settingsRestored = 10;
  }
  async collect() {
    this.calls.push('collect');
    return this.snap;
  }
  async restoreSources(snap, mode) {
    this.calls.push(['restoreSources', mode]);
    return this.mergeResult;
  }
  async restoreBooks(snap) {
    this.calls.push('restoreBooks');
    return this.booksRestored;
  }
  async restoreRules(snap) {
    this.calls.push('restoreRules');
    return this.rulesRestored;
  }
  async restoreGroups(snap) {
    this.calls.push('restoreGroups');
    return snap.bookGroups.length;
  }
  /* v2 四类（接口扩了，假端口必须跟上，否则 restore() 会走进 catch 分支） */
  async restoreBookmarks(snap) {
    this.calls.push('restoreBookmarks');
    return this.bookmarksRestored;
  }
  async restoreReadRecords(snap) {
    this.calls.push('restoreReadRecords');
    return this.readRecordsRestored;
  }
  async restoreRssSources(snap) {
    this.calls.push('restoreRssSources');
    return this.rssRestored;
  }
  async restoreSettings(snap) {
    this.calls.push('restoreSettings');
    return this.settingsRestored;
  }
}

class FakeFilePort {
  constructor() {
    this.data = new Map();
    this.saveCalls = [];
    this.readCalls = [];
  }
  async saveText(name, content) {
    this.saveCalls.push([name, content]);
    this.data.set(name, content);
    return '/data/backup/' + name;
  }
  async readText(p) {
    this.readCalls.push(p);
    const name = p.indexOf('/') >= 0 ? p.substring(p.lastIndexOf('/') + 1) : p;
    const v = this.data.get(name);
    if (v === undefined) {
      throw new Error('备份文件不存在：' + name);
    }
    return v;
  }
}

function makeSnapshot(nSources, nBooks, nGroups, nRules, createdAt) {
  const s = new SnapshotStub();
  s.bookSources = new Array(nSources).fill(0).map((_, i) => ({ url: 'u' + i }));
  s.books = new Array(nBooks).fill(0).map((_, i) => ({ bookUrl: 'b' + i }));
  s.bookGroups = new Array(nGroups).fill(0).map((_, i) => ({ id: i }));
  s.replaceRules = new Array(nRules).fill(0).map((_, i) => ({ id: i }));
  s.createdAt = createdAt;
  return s;
}

(async () => {
  /* createBackup：空数据拒绝 + 正常落盘 */
  {
    const emptyPort = new FakeDataPort(makeSnapshot(0, 0, 0, 0, 100));
    const file = new FakeFilePort();
    const vm = new BVM.BackupViewModel(emptyPort, file);
    await vm.createBackup(1700000000000);
    check('createBackup', '空数据不发文件写入', file.saveCalls.length, 0);
    checkContains('createBackup', '空数据提示', vm.toastText, '没有可备份');

    const port = new FakeDataPort(makeSnapshot(2, 3, 1, 4, 1700000000000));
    const vm2 = new BVM.BackupViewModel(port, file);
    await vm2.createBackup(1700000000000);
    check('createBackup', '落盘 1 次', file.saveCalls.length, 1);
    check('createBackup', '文件名', file.saveCalls[0][0], 'legado_backup_1700000000000.json');
    checkTrue('createBackup', '内容含书源', file.saveCalls[0][1].indexOf('bookSources') >= 0);
    check('createBackup', 'lastSavedName', vm2.lastSavedName, 'legado_backup_1700000000000.json');
    check('createBackup', 'lastSavedPath', vm2.lastSavedPath, '/data/backup/legado_backup_1700000000000.json');
    checkContains('createBackup', 'toast', vm2.toastText, '已备份到');

    vm2.busy = true;
    await vm2.createBackup(999);
    check('createBackup', 'busy 拦截', file.saveCalls.length, 1);
    vm2.busy = false;
  }

  /* preview + restore 全流程（备份→读回→恢复） */
  {
    const port = new FakeDataPort(makeSnapshot(4, 3, 2, 5, 1764000000000));
    const file = new FakeFilePort();
    const vm = new BVM.BackupViewModel(port, file);
    await vm.createBackup(1764000000000);
    const saved = file.saveCalls[0][0];

    await vm.previewBackup('backup/' + saved);
    check('preview', 'previewOk', vm.previewOk, true);
    // 注意：本文件的 backup/BackupManager 是**类型桩**，序列化出来的 version 由桩决定（恒为 1）。
    // 真格式版本（v1 老文件兼容、v2 结构、圆桌）由 backup_v2_test.js 用真源码覆盖。
    check('preview', '版本（桩）', vm.previewVersion, 1);
    checkTrue('preview', 'describe 非空', vm.previewDescribe.length > 0);
    check('preview', '无校验错误', vm.previewError, '');
    check('canRestore', '预览通过可恢复', vm.canRestore(), true);

    await vm.restore();
    checkTrue('restore', '发起 restoreSources', port.calls.some((c) => c[0] === 'restoreSources'));
    checkTrue('restore', '发起 restoreBooks', port.calls.some((c) => c === 'restoreBooks'));
    checkTrue('restore', '发起 restoreRules', port.calls.some((c) => c === 'restoreRules'));
    checkTrue('restore', '发起 restoreGroups', port.calls.some((c) => c === 'restoreGroups'));
    checkTrue('restore', '发起 restoreBookmarks', port.calls.some((c) => c === 'restoreBookmarks'));
    checkTrue('restore', '发起 restoreReadRecords', port.calls.some((c) => c === 'restoreReadRecords'));
    checkTrue('restore', '发起 restoreRssSources', port.calls.some((c) => c === 'restoreRssSources'));
    checkTrue('restore', '发起 restoreSettings', port.calls.some((c) => c === 'restoreSettings'));
    checkTrue('restore', '合并模式透传', port.calls.some((c) => c[0] === 'restoreSources' && c[1] === 0));
    check('restore', '汇总书源', vm.summary.sourcesAdded, 2);
    check('restore', '汇总书籍', vm.summary.booksRestored, 4);
    check('restore', '汇总分组', vm.summary.bookGroupsRestored, 2);
    check('restore', '汇总规则', vm.summary.rulesRestored, 5);
    check('restore', '汇总书签', vm.summary.bookmarksRestored, 7);
    check('restore', '汇总阅读记录', vm.summary.readRecordsRestored, 8);
    check('restore', '汇总 RSS', vm.summary.rssRestored, 9);
    check('restore', '汇总设置', vm.summary.settingsRestored, 10);
    checkContains('restore', '汇总文本含书签', vm.summary.text(), '书签 7');
    checkContains('restore', '汇总文本含设置', vm.summary.text(), '设置 10');
    checkContains('restore', '汇总文本含分组', vm.summary.text(), '分组 2');
    checkContains('restore', '汇总文本', vm.summary.text(), '书源 新增2/更新1/跳过1 · 书籍 4 · 规则 5');
    check('restore', 'toast 完成', vm.toastText, '恢复完成');
  }

  /* 未预览直接恢复 → 拒绝 */
  {
    const vm = new BVM.BackupViewModel(new FakeDataPort(null), new FakeFilePort());
    await vm.restore();
    checkTrue('restore', '未预览不落库', vm.toastText.length > 0 || vm.errorText.length > 0);
  }

  /* 冲突策略切换 */
  {
    const vm = new BVM.BackupViewModel(new FakeDataPort(null), new FakeFilePort());
    check('mergeMode', '默认覆盖', vm.sourceMergeModeLabel(), '覆盖同名书源');
    vm.setSourceMergeMode(1);
    check('mergeMode', '跳过', vm.sourceMergeModeLabel(), '保留现有（跳过）');
    vm.setSourceMergeMode(2);
    check('mergeMode', '副本', vm.sourceMergeModeLabel(), '新建副本');
  }

  /* 恢复失败路径 */
  {
    const port = new FakeDataPort(makeSnapshot(1, 0, 0, 0, 1));
    port.restoreBooks = async () => { throw new Error('db locked'); };
    const file = new FakeFilePort();
    const vm = new BVM.BackupViewModel(port, file);
    await vm.createBackup(1);
    await vm.previewBackup('legado_backup_1.json');
    await vm.restore();
    checkContains('restore', '错误落到 errorText', vm.errorText, 'db locked');
    check('restore', 'busy 复位', vm.busy, false);
  }
})();

setTimeout(() => {
  process.stdout.write(`\n通过 ${passed} / 失败 ${failed}\n`);
  if (failures.length > 0) {
    process.stdout.write('\n失败明细:\n' + failures.map((f) => '  ✗ ' + f).join('\n') + '\n');
    process.exit(1);
  }
  process.exit(0);
}, 200);

/* ═══ WebDAV（二期） ═══ */

class FakeWebDavPort {
  constructor() {
    this.calls = [];
    this.checkOk = true;
    this.uploads = [];
    this.snapshots = new Map();
    this.backupNames = ['legado_backup_111.json'];
  }
  async check(cfg) {
    this.calls.push(['check', cfg.baseUrl]);
    return this.checkOk ? { ok: true, code: 207, message: '', body: '' }
      : { ok: false, code: 401, message: '认证失败', body: '' };
  }
  async uploadSnapshot(cfg, fileName, snap) {
    this.calls.push(['upload', fileName]);
    this.uploads.push(fileName);
    this.snapshots.set(fileName, snap);
    return { ok: true, code: 201, message: '', body: '' };
  }
  async downloadSnapshot(cfg, fileName) {
    this.calls.push(['download', fileName]);
    const snap = this.snapshots.get(fileName);
    if (snap === undefined) {
      return { ok: false, snapshot: null, version: 0, error: '远端没有这个备份' };
    }
    return { ok: true, snapshot: snap, version: snap.version, error: '' };
  }
  async listBackups(cfg) {
    this.calls.push(['list']);
    return this.backupNames.map((n) => ({ name: n, href: '', isDir: false, size: 10, lastModified: 111 }));
  }
}

(async () => {
  /* 表单校验 */
  {
    const vm = new BVM.BackupViewModel(new FakeDataPort(null), new FakeFilePort());
    checkTrue('webdav-form', '空地址被拦', vm.webDavFormError().length > 0);
    vm.wdBaseUrl = 'ftp://x';
    checkContains('webdav-form', '非 http(s) 被拦', vm.webDavFormError(), 'http');
    vm.wdBaseUrl = ' https://dav.example.com/dav ';
    checkTrue('webdav-form', '有地址但缺账号被拦', vm.webDavFormError().length > 0);
    vm.wdUsername = 'u';
    vm.wdPassword = 'p';
    check('webdav-form', '合法通过', vm.webDavFormError(), '');
    const cfg = vm.webDavConfig();
    check('webdav-config', '地址 trim', cfg.baseUrl, 'https://dav.example.com/dav');
    check('webdav-config', '目录默认 backup', cfg.remoteDir, 'backup');
    vm.wdRemoteDir = '/books';
    check('webdav-config', '目录覆盖', vm.webDavConfig().remoteDir, '/books');
  }

  /* 连接 + 列表 + 上传 + 拉取预览全链路 */
  {
    const port = new FakeDataPort(makeSnapshot(2, 1, 0, 3, 1764000000000));
    const vm = new BVM.BackupViewModel(port, new FakeFilePort());
    const wd = new FakeWebDavPort();
    vm.setWebDavPort(wd);
    vm.wdBaseUrl = 'https://dav.example.com';
    vm.wdUsername = 'u';
    vm.wdPassword = 'p';
    await vm.webDavCheck();
    check('webdav-check', '连接成功', vm.wdChecked, true);
    check('webdav-check', '列表 1 个', vm.wdBackups.length, 1);
    await vm.webDavBackup(1700000000000);
    checkTrue('webdav-backup', '上传发起', wd.uploads.length === 1);
    // 以前这里断言的是「复用本地命名 legado_backup_<ts>.json」——那正是 bug：
    // 远端列表按 legado-backup 前缀筛选，下划线名字永远列不出来。
    // 现在上传走 BackupManager.defaultFileName（连字符 + 版本 + 设备名）。
    check('webdav-backup', '上传名走远端口径', /^legado-backup(-[^-]+)?-v\d+-\d{8}-\d{6}\.json$/.test(wd.uploads[0]), true);
    check('webdav-backup', 'toast 已上传', vm.toastText, `已上传 ${wd.uploads[0]}`);
    // 拉取用的文件名必须跟着上传名走（以前写死下划线名，正好掩盖了命名不一致的问题）
    await vm.webDavPullPreview(wd.uploads[0]);
    check('webdav-pull', '预览成功', vm.previewOk, true);
    check('webdav-pull', '可进入恢复', vm.canRestore(), true);
  }

  /* 认证失败 / 未装配 */
  {
    const vm = new BVM.BackupViewModel(new FakeDataPort(null), new FakeFilePort());
    const wd = new FakeWebDavPort();
    wd.checkOk = false;
    vm.setWebDavPort(wd);
    vm.wdBaseUrl = 'https://dav.example.com';
    vm.wdUsername = 'u';
    vm.wdPassword = 'bad';
    await vm.webDavCheck();
    check('webdav-check', '失败标记', vm.wdChecked, false);
    checkContains('webdav-check', '失败原因透出', vm.wdCheckMessage, '认证失败');
  }
  {
    const vm = new BVM.BackupViewModel(new FakeDataPort(null), new FakeFilePort());
    vm.wdBaseUrl = 'https://dav.example.com';
    vm.wdUsername = 'u';
    await vm.webDavBackup(1);
    checkContains('webdav-guard', '未装配提示', vm.toastText, '未装配');
  }

  /* ═══════════ 进度上报：不能让用户干等 ═══════════ */
  {
    // 快照要造实的（空快照会让 createBackup 提前返回，测不到上报）
    const port = new FakeDataPort(makeSnapshot(4, 3, 2, 5, 1764000000000));
    const file = new FakeFilePort();
    const vm = new BVM.BackupViewModel(port, file);

    const bSteps = [];
    await vm.createBackup(1764000000000, (t) => bSteps.push(t));
    checkTrue('progress', '本地备份上报了步骤', bSteps.length >= 2);
    checkContains('progress', '备份步骤说在收集数据', bSteps.join('|'), '收集');
    checkContains('progress', '备份步骤说在生成文件', bSteps.join('|'), '生成');

    const saved = file.saveCalls[0][0];
    const pSteps = [];
    await vm.previewBackup('backup/' + saved, (t) => pSteps.push(t));
    checkTrue('progress', '预览上报了步骤', pSteps.length >= 2);
    checkContains('progress', '预览步骤提到读取', pSteps.join('|'), '读取');
    checkContains('progress', '预览步骤提到解析', pSteps.join('|'), '解析');

    const dSteps = [];
    await vm.restore((t) => dSteps.push(t));
    checkTrue('progress', '恢复按类别上报步骤', dSteps.length >= 6);
    checkContains('progress', '第一个类别是书源', dSteps[0], '书源');
    checkContains('progress', '最后一步是设置', dSteps[dSteps.length - 1], '设置');
    checkTrue('progress', 'progressText 留了最后一步', vm.progressText.length > 0);

    // 远端：下载 → 解析 两步都要报
    const vm2 = new BVM.BackupViewModel(new FakeDataPort(null), new FakeFilePort());
    vm2.wdBaseUrl = 'https://dav.example.com';
    vm2.wdUsername = 'u';
    vm2.wdPassword = 'p';
    const wd = new FakeWebDavPort();
    vm2.setWebDavPort(wd);
    await vm2.webDavCheck();
    const rSteps = [];
    await vm2.webDavPullPreview(wd.backupNames[0], (t) => rSteps.push(t));
    checkTrue('progress', '远端拉取上报了步骤', rSteps.length >= 2);
    checkContains('progress', '拉取步骤提到下载', rSteps.join('|'), '下载');
    checkContains('progress', '拉取步骤提到解析', rSteps.join('|'), '解析');

    // 不注入回调也不能崩（老调用点）
    const vm3 = new BVM.BackupViewModel(new FakeDataPort(makeSnapshot(1, 1, 1, 1, 1)), new FakeFilePort());
    await vm3.createBackup(1);
    checkTrue('progress', '不传回调也能跑', vm3.progressText.length > 0);
  }
})();
