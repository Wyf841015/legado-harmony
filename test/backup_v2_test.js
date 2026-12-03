/**
 * 备份 v2（书签 / 阅读记录三表 / RSS / 设置）单测。
 *
 * 背景：真机验收 §6.9 ② 记录「备份不完整 —— 只导书源/书架/分组/替换规则」。
 * 本测试加载**真的** backup/BackupManager.ets 跑全流程，钉死：
 *   1. 版本号 = 2，v1 老文件仍可导入（缺的新键按空数组处理）
 *   2. 十类数据序列化 → 反序列化 完全无损
 *   3. 各 convert 函数的缺字段容错
 *   4. 恢复侧去重口径（书签不重复、RSS 按 url 跳过）
 *   5. 阅读记录恢复时 session.id 归零（否则跨设备撞主键）
 *   6. BackupScope 八类全关才拦，applyBackupScope 真按开关裁掉
 *
 * 运行：node test/backup_v2_test.js
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 迷你加载器：真源码转译，平台模块给桩 ═══════════ */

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

/** 这些相对模块在 Node 里没有平台能力，按绝对路径给桩 */
const FILE_STUBS = {
  [path.join(ETS, 'utils/FileUtils.ets')]: () => ({
    FileUtils: {
      writeTextAtomic: async () => true,
      exist: async () => true,
      readTextAuto: async () => '',
    },
  }),
  [path.join(ETS, 'utils/Codec.ets')]: () => ({ Codec: {} }),
  // DAO 只做类型面与本测试自造的对象传参，方法体不参与（真 DAO 依赖 relationalStore）
  [path.join(ETS, 'data/dao/BookSourceDao.ets')]: () => ({ BookSourceDao: class BookSourceDao {} }),
  [path.join(ETS, 'data/dao/BookDao.ets')]: () => ({ BookDao: class BookDao {} }),
  [path.join(ETS, 'data/dao/ReplaceRuleDao.ets')]: () => ({
    ReplaceRuleDao: class ReplaceRuleDao {},
    ReplaceRuleRow: class ReplaceRuleRow {},
    REPLACE_RULE_DEFAULT_TIMEOUT: 60,
  }),
  [path.join(ETS, 'data/dao/BookmarkDao.ets')]: () => ({ BookmarkDao: class BookmarkDao {} }),
  [path.join(ETS, 'data/dao/RssSourceDao.ets')]: () => ({ RssSourceDao: class RssSourceDao {} }),
  // ReadRecordDetailRow 是 BackupManager 里 new 出来的数据类，字段必须与真实现一致
  [path.join(ETS, 'data/dao/ReadRecordDao.ets')]: () => {
    class ReadRecordDetailRow {
      constructor() {
        this.deviceId = '';
        this.bookName = '';
        this.bookAuthor = '';
        this.date = '';
        this.readTime = 0;
        this.readWords = 0;
        this.firstReadTime = 0;
        this.lastReadTime = 0;
      }
    }
    return { ReadRecordDao: class ReadRecordDao {}, ReadRecordDetailRow };
  },
};

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (typeof spec === 'string' && !spec.startsWith('.')) {
      return {};                       // @kit.* / @ohos.* 在 Node 侧全是空桩
    }
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    const stub = FILE_STUBS[target];
    if (stub !== undefined) {
      return stub();
    }
    return loadEts(target);
  };
  const fn = new Function('exports', 'module', 'require', transpile(file));
  fn(mod.exports, mod, req);
  return mod.exports;
}

/* ═══════════ 断言框架 ═══════════ */
let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' :
      ' -> ' + (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}

function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

async function main() {

const BM = loadEts(path.join(ETS, 'backup/BackupManager.ets'));
const { Bookmark } = loadEts(path.join(ETS, 'core/Bookmark.ets'));
const { ReadRecord } = loadEts(path.join(ETS, 'core/ReadRecord.ets'));
const { ReadRecordSession } = loadEts(path.join(ETS, 'core/ReadRecordSession.ets'));
const { Book } = loadEts(path.join(ETS, 'core/Book.ets'));
const { BookGroup } = loadEts(path.join(ETS, 'core/BookGroup.ets'));
const { RssSource } = loadEts(path.join(ETS, 'core/RssSource.ets'));

const {
  BackupManager, BackupSnapshot, BackupSetting, BACKUP_VERSION,
  bookmarkToObject, bookmarkFromObject,
  readRecordToObject, readRecordFromObject,
  readRecordDetailToObject, readRecordDetailFromObject,
  readRecordSessionToObject, readRecordSessionFromObject,
  settingToObject, settingFromObject,
  bookmarkToObjectCheck,
} = BM;

console.log('载入：BackupManager ' + (typeof BackupManager === 'function' ? 'OK' : 'FAIL')
  + ' / BACKUP_VERSION=' + BACKUP_VERSION);

/* ═══════════ 1. 版本与老文件兼容 ═══════════ */
console.log('\n[1] 版本号与 v1 老备份兼容');
{
  eq(BACKUP_VERSION, 2, 'BACKUP_VERSION = 2');

  // 一个最小的 v1 文件：只有原来四类
  const v1 = JSON.stringify({
    version: 1, app: 'legado-harmony', createdAt: 1700000000000,
    counts: { bookSources: 0, books: 0, bookGroups: 0, replaceRules: 0 },
    bookSources: [], books: [], bookGroups: [], replaceRules: [],
  });
  const r = BackupManager.parse(v1);
  eq(r.ok, true, 'v1 文件仍能导入（不因版本升级而拒绝）');
  eq(r.version, 1, '解析结果如实回报来源版本 1');
  if (r.ok) {
    eq(r.snapshot.bookmarks.length, 0, 'v1 缺书签键 → 空数组，不报错');
    eq(r.snapshot.readRecords.length, 0, 'v1 缺阅读记录键 → 空数组');
    eq(r.snapshot.readRecordDetails.length, 0, 'v1 缺天粒度键 → 空数组');
    eq(r.snapshot.readRecordSessions.length, 0, 'v1 缺时段键 → 空数组');
    eq(r.snapshot.rssSources.length, 0, 'v1 缺 RSS 键 → 空数组');
    eq(r.snapshot.settings.length, 0, 'v1 缺设置键 → 空数组');
  }

  const v3 = JSON.stringify({ version: 3, bookSources: [] });
  const r3 = BackupManager.parse(v3);
  eq(r3.ok, false, '版本高于本程序 → 拒绝');
  ok(r3.error.indexOf('高于') >= 0, '错误文案说明版本过高', r3.error);

  eq(BackupManager.parse('{"bookSources":[]}').ok, false, '缺 version 字段 → 拒绝');
  eq(BackupManager.parse('不是json').ok, false, '非 JSON → 拒绝');
}

/* ═══════════ 2. 十类全量 round-trip ═══════════ */
console.log('\n[2] 十类数据 序列化 → 解析 无损');
{
  const snap = new BackupSnapshot();
  snap.createdAt = 1700000000123;

  const mark = new Bookmark();
  mark.time = 1700000000001;
  mark.bookName = '书签书';
  mark.bookAuthor = '作者甲';
  mark.bookUrl = 'u://m1';
  mark.chapterIndex = 7;
  mark.chapterPos = 128;
  mark.chapterName = '第七章';
  mark.bookText = '正文片段';
  mark.content = '备注内容';
  snap.bookmarks.push(mark);

  const rr = new ReadRecord();
  rr.deviceId = 'dev-1';
  rr.bookName = '书签书';
  rr.bookAuthor = '作者甲';
  rr.readTime = 3600000;
  rr.lastRead = 1700000000999;
  snap.readRecords.push(rr);

  const rd = new (loadEts(path.join(ETS, 'data/dao/ReadRecordDao.ets')).ReadRecordDetailRow)();
  rd.deviceId = 'dev-1';
  rd.bookName = '书签书';
  rd.bookAuthor = '作者甲';
  rd.date = '2026-12-03';
  rd.readTime = 1800000;
  rd.readWords = 12345;
  rd.firstReadTime = 1700000001000;
  rd.lastReadTime = 1700000002000;
  snap.readRecordDetails.push(rd);

  const rs = new ReadRecordSession();
  rs.id = 42;
  rs.deviceId = 'dev-1';
  rs.bookName = '书签书';
  rs.bookAuthor = '作者甲';
  rs.bookUrl = 'u://m1';
  rs.startTime = 1700000003000;
  rs.endTime = 1700000004000;
  rs.words = 678;
  snap.readRecordSessions.push(rs);

  const rss = new RssSource();
  rss.sourceUrl = 'https://rss.example.com/feed.xml';
  rss.sourceName = '示例订阅';
  snap.rssSources.push(rss);

  const set = new BackupSetting();
  set.key = 'readerPageFlipMode';
  set.value = '3';
  snap.settings.push(set);

  const text = BackupManager.serialize(snap, true);
  ok(text.indexOf('"bookmarks"') > 0, '序列化里有 bookmarks 键');
  ok(text.indexOf('"readRecordDetails"') > 0, '序列化里有 readRecordDetails 键');
  ok(text.indexOf('"rssSources"') > 0, '序列化里有 rssSources 键');
  ok(text.indexOf('"settings"') > 0, '序列化里有 settings 键');

  const parsed = BackupManager.parse(text);
  eq(parsed.ok, true, '自己生成的 v2 文件能解析回来');
  const s2 = parsed.snapshot;

  eq(s2.bookmarks.length, 1, '书签条数');
  eq(s2.bookmarks[0].bookName, '书签书', '书签名');
  eq(s2.bookmarks[0].chapterIndex, 7, '书签章节序号');
  eq(s2.bookmarks[0].chapterPos, 128, '书签章节内位置');
  eq(s2.bookmarks[0].content, '备注内容', '书签备注');

  eq(s2.readRecords.length, 1, '阅读汇总条数');
  eq(s2.readRecords[0].readTime, 3600000, '阅读时长');
  eq(s2.readRecords[0].lastRead, 1700000000999, '最后阅读时间');

  eq(s2.readRecordDetails.length, 1, '天粒度条数');
  eq(s2.readRecordDetails[0].date, '2026-12-03', '天粒度日期');
  eq(s2.readRecordDetails[0].readWords, 12345, '天粒度字数');

  eq(s2.readRecordSessions.length, 1, '时段条数');
  eq(s2.readRecordSessions[0].id, 42, '时段原 id 保留（回放用）');
  eq(s2.readRecordSessions[0].words, 678, '时段字数');

  eq(s2.rssSources.length, 1, 'RSS 条数');
  eq(s2.rssSources[0].sourceUrl, 'https://rss.example.com/feed.xml', 'RSS url');

  eq(s2.settings.length, 1, '设置条数');
  eq(s2.settings[0].key, 'readerPageFlipMode', '设置 key');
  eq(s2.settings[0].value, '3', '设置 value');

  const c = s2.counts();
  eq(c.bookmarks, 1, 'counts.bookmarks');
  eq(c.readRecords, 1, 'counts.readRecords');
  eq(c.readRecordDetails, 1, 'counts.readRecordDetails');
  eq(c.readRecordSessions, 1, 'counts.readRecordSessions');
  eq(c.rssSources, 1, 'counts.rssSources');
  eq(c.settings, 1, 'counts.settings');
  eq(s2.totalCount(), 6, 'totalCount 汇总十类');

  const desc = BackupManager.describe(s2);
  ok(desc.indexOf('书签') >= 0 && desc.indexOf('阅读记录') >= 0
    && desc.indexOf('RSS') >= 0 && desc.indexOf('设置') >= 0,
    '预览文案包含四类新数据', desc);
}

/* ═══════════ 3. 转换函数容错 ═══════════ */
console.log('\n[3] 转换函数：缺字段回落、坏数据丢弃');
{
  const m = bookmarkFromObject({ bookName: 'n' });
  eq(m.bookName, 'n', '只给书名也能转');
  eq(m.chapterIndex, 0, '缺章节序号 → 0');
  eq(m.content, '', '缺备注 → 空串');
  eq(bookmarkToObject(m).bookName, 'n', '转回去书名还在');

  const rr = readRecordFromObject({});
  eq(rr.bookName, '', '空对象不抛');
  eq(rr.readTime, 0, '缺时长 → 0');

  const rd = readRecordDetailFromObject({ date: '2026-01-01' });
  eq(rd.date, '2026-01-01', '天粒度缺字段不抛');
  eq(rd.readWords, 0, '缺字数 → 0');

  const rs = readRecordSessionFromObject({});
  eq(rs.id, 0, '时段缺 id → 0');
  eq(rs.words, 0, '时段缺字数 → 0');

  eq(settingFromObject({ key: '' }), null, '空 key 的设置丢弃（返回 null）');
  const st = settingFromObject({ key: 'k', value: 'v' });
  eq(st.key, 'k', '正常设置保留');
  eq(settingToObject(st).value, 'v', '转回去 value 还在');

  // 解析时把没有书名的书签丢掉
  const snap = new BackupSnapshot();
  snap.bookmarks.push(bookmarkFromObject({ bookName: '' }));
  snap.bookmarks.push(bookmarkFromObject({ bookName: 'valid' }));
  const back = BackupManager.parse(BackupManager.serialize(snap, true));
  eq(back.snapshot.bookmarks.length, 1, '解析时丢掉没有书名的书签');
  eq(back.snapshot.bookmarks[0].bookName, 'valid', '留下的是有效那条');

  // 天粒度缺 date 的行会撞联合主键，必须丢
  const snap2 = new BackupSnapshot();
  const bad = readRecordDetailFromObject({ bookName: 'x' });
  snap2.readRecordDetails.push(bad);
  const back2 = BackupManager.parse(BackupManager.serialize(snap2, true));
  eq(back2.snapshot.readRecordDetails.length, 0, '缺 date 的天粒度行被丢弃');
}

/* ═══════════ 4. 恢复侧：去重与 id 归零 ═══════════ */
console.log('\n[4] 恢复：书签去重 / RSS 跳过已存在 / 时段 id 归零');
{
  const snap = new BackupSnapshot();
  const m1 = bookmarkFromObject({ time: 1, bookName: 'a', chapterIndex: 0, chapterPos: 0 });
  const m2 = bookmarkFromObject({ time: 2, bookName: 'b', chapterIndex: 0, chapterPos: 0 });
  snap.bookmarks.push(m1, m2);

  let inserted = [];
  const fakeMarkDao = {
    all: async () => [m1],                                   // 库里已经有 m1
    insert: async (...marks) => { inserted = inserted.concat(marks); },
  };
  const wrote = await BackupManager.restoreBookmarks(fakeMarkDao, snap);
  eq(wrote, 1, '只写入库里没有的那条');
  eq(inserted.length, 1, 'insert 只收到 1 条');

  const wrote2 = await BackupManager.restoreBookmarks(fakeMarkDao, snap);
  eq(wrote2, 1, '同一个文件再导一次仍按 1 条算（不与库里重复）');

  // RSS
  const snapRss = new BackupSnapshot();
  const r1 = new RssSource();
  r1.sourceUrl = 'https://dup.example.com/feed';
  const r2 = new RssSource();
  r2.sourceUrl = 'https://new.example.com/feed';
  snapRss.rssSources.push(r1, r2);
  let rssInserted = [];
  const fakeRssDao = {
    has: async (url) => url === 'https://dup.example.com/feed',
    insert: async (...srcs) => { rssInserted = rssInserted.concat(srcs); },
  };
  const rssWrote = await BackupManager.restoreRssSources(fakeRssDao, snapRss);
  eq(rssWrote, 1, '已存在的 url 跳过');
  eq(rssInserted[0].sourceUrl, 'https://new.example.com/feed', '写进去的是新的那个');

  // 阅读记录三表
  const snapRec = new BackupSnapshot();
  const rec = readRecordFromObject({ bookName: 'x', deviceId: 'd' });
  snapRec.readRecords.push(rec);
  snapRec.readRecordDetails.push(readRecordDetailFromObject({ bookName: 'x', date: '2026-01-01' }));
  const session = readRecordSessionFromObject({ id: 99, bookName: 'x', endTime: 5 });
  snapRec.readRecordSessions.push(session);

  const calls = [];
  const fakeRecDao = {
    insert: async (...recs) => { calls.push(['insert', recs.length]); },
    insertDetail: async (row) => { calls.push(['detail', row.date]); },
    insertSession: async (s) => { calls.push(['session', s.id]); return 1; },
  };
  const wrote3 = await BackupManager.restoreReadRecords(fakeRecDao, snapRec);
  eq(wrote3, 3, '三张表共写 3 条');
  eq(calls[0][0], 'insert', '先写汇总表');
  eq(calls[1][0], 'detail', '再写天粒度');
  eq(calls[2][0], 'session', '最后写时段');
  eq(calls[2][1], 0, '时段 id 归零（跨设备不撞主键）');
  eq(session.id, 0, '传入对象本身也被归零（避免调用方复用旧 id）');
}

/* ═══════════ 5. 采集失败只跳过该类 ═══════════ */
console.log('\n[5] 采集：单表失败只跳过该类，不整份失败');
{
  const snap = new BackupSnapshot();
  const okDao = { all: async () => [bookmarkFromObject({ bookName: 'ok' })] };
  const badDao = { all: async () => { throw new Error('no such table'); } };
  const skipped = await BackupManager.collectExtras(snap, okDao, badDao, badDao);
  eq(snap.bookmarks.length, 1, '读得出来的表照常进快照');
  ok(skipped.indexOf('阅读记录') >= 0, '被跳过的类别如实回报', skipped);
  eq(skipped.length, 4, '阅读记录三表 + RSS 共 4 类被跳过（表都不存在）');
}

/* ═══════════ 6. 备份范围裁剪 ═══════════ */
console.log('\n[6] BackupScope：八类开关真的裁掉数据');
{
  const VM = loadEts(path.join(ETS, 'viewmodel/BackupViewModel.ets'));
  const { BackupScope, applyBackupScope } = VM;
  const scope = new BackupScope();
  eq(scope.isEmpty(), false, '默认全开时不为空');
  scope.bookSources = false; scope.books = false; scope.bookGroups = false;
  scope.replaceRules = false; scope.bookmarks = false; scope.readRecords = false;
  scope.rssSources = false; scope.settings = false;
  eq(scope.isEmpty(), true, '八类全关才算空');
  ok(scope.excludedNames().length === 8, '排除名单列出 8 类', scope.excludedNames());

  const snap = new BackupSnapshot();
  snap.bookmarks.push(bookmarkFromObject({ bookName: 'x' }));
  snap.readRecordDetails.push(readRecordDetailFromObject({ bookName: 'x', date: '2026-01-01' }));
  snap.settings.push(settingFromObject({ key: 'k', value: 'v' }));
  const cut = applyBackupScope(snap, scope);
  eq(cut.bookmarks.length, 0, '关掉书签 → 快照里没有书签');
  eq(cut.readRecordDetails.length, 0, '关掉阅读记录 → 天粒度也一起没有');
  eq(cut.settings.length, 0, '关掉设置 → 没有设置');

  const keep = new BackupScope();
  const all = applyBackupScope(snap, keep);
  eq(all.bookmarks.length, 1, '全开时书签保留');
  eq(all.readRecordSessions.length, 0, '原本就没有时段的仍是 0（不凭空造）');
}

}

main().then(() => {
  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}, (err) => {
  console.log('\n测试脚本自身异常: ' + (err && err.stack ? err.stack : err));
  process.exit(2);
});
