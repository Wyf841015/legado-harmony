/**
 * 安卓 Legado ZIP 备份兼容层测试
 * 运行：node test/legado_zip_compat_test.js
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
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}
const FILE_STUBS = {
  [path.join(ETS, 'utils/FileUtils.ets')]: () => ({ FileUtils: {} }),
  [path.join(ETS, 'utils/Codec.ets')]: () => ({ Codec: {} }),
  [path.join(ETS, 'data/dao/BookSourceDao.ets')]: () => ({ BookSourceDao: class BookSourceDao {} }),
  [path.join(ETS, 'data/dao/BookDao.ets')]: () => ({ BookDao: class BookDao {} }),
  [path.join(ETS, 'data/dao/ReplaceRuleDao.ets')]: () => ({
    ReplaceRuleDao: class ReplaceRuleDao {}, ReplaceRuleRow: class ReplaceRuleRow {}, REPLACE_RULE_DEFAULT_TIMEOUT: 60,
  }),
  [path.join(ETS, 'data/dao/BookmarkDao.ets')]: () => ({ BookmarkDao: class BookmarkDao {} }),
  [path.join(ETS, 'data/dao/ReadRecordDao.ets')]: () => {
    class ReadRecordDetailRow {
      constructor() {
        this.deviceId = ''; this.bookName = ''; this.bookAuthor = ''; this.date = '';
        this.readTime = 0; this.readWords = 0; this.firstReadTime = 0; this.lastReadTime = 0;
      }
    }
    return { ReadRecordDao: class ReadRecordDao {}, ReadRecordDetailRow };
  },
  [path.join(ETS, 'data/dao/RssSourceDao.ets')]: () => ({ RssSourceDao: class RssSourceDao {} }),
};
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (typeof spec === 'string' && !spec.startsWith('.')) return {};
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (FILE_STUBS[target] !== undefined) return FILE_STUBS[target]();
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

let pass = 0, fail = 0;
function ok(cond, label, extra) {
  if (cond) { pass++; console.log('  ✓ ' + label); }
  else { fail++; console.log('  ✗ ' + label + (extra === undefined ? '' : ' -> ' + JSON.stringify(extra))); }
}
function eq(a, b, label) { ok(a === b, label, { actual: a, expected: b }); }

const Zip = loadEts(path.join(ETS, 'backup/LegadoZipCompat.ets'));
const { BackupSnapshot } = loadEts(path.join(ETS, 'backup/BackupManager.ets'));
const { BookSource } = loadEts(path.join(ETS, 'core/BookSource.ets'));
const { Book } = loadEts(path.join(ETS, 'core/Book.ets'));
const { BookGroup } = loadEts(path.join(ETS, 'core/BookGroup.ets'));
const { Bookmark } = loadEts(path.join(ETS, 'core/Bookmark.ets'));
const { ReadRecord } = loadEts(path.join(ETS, 'core/ReadRecord.ets'));
const { ReadRecordDetailRow } = loadEts(path.join(ETS, 'data/dao/ReadRecordDao.ets'));
const { ReadRecordSession } = loadEts(path.join(ETS, 'core/ReadRecordSession.ets'));
const { RssSource } = loadEts(path.join(ETS, 'core/RssSource.ets'));
const { ReplaceRuleRow } = loadEts(path.join(ETS, 'data/dao/ReplaceRuleDao.ets'));

console.log('== 1. 快照 → Legado 文件列表 ==');
const snap = new BackupSnapshot();
snap.version = 2;
snap.createdAt = 1234567890;
const src = new BookSource(); src.bookSourceUrl = 'https://a.example'; src.bookSourceName = '源A';
src.ruleSearch.name = '.name'; src.ruleContent.content = '.content';
snap.bookSources.push(src);
const book = new Book(); book.bookUrl = 'https://b.example/1'; book.name = '书一'; book.author = '作者';
snap.books.push(book);
const group = new BookGroup(); group.groupId = 7; group.groupName = '我的分组';
snap.bookGroups.push(group);
const rule = new ReplaceRuleRow(); rule.id = 3; rule.name = '替换'; rule.pattern = 'a'; rule.replacement = 'b';
snap.replaceRules.push(rule);
const mark = new Bookmark(); mark.time = 100; mark.bookName = '书一'; mark.bookAuthor = '作者'; mark.bookText = '摘录'; mark.content = '想法';
snap.bookmarks.push(mark);
const rr = new ReadRecord(); rr.deviceId = 'd1'; rr.bookName = '书一'; rr.bookAuthor = '作者'; rr.readTime = 60000; rr.lastRead = 200;
snap.readRecords.push(rr);
const rd = new ReadRecordDetailRow(); rd.deviceId = 'd1'; rd.bookName = '书一'; rd.bookAuthor = '作者'; rd.date = '2026-12-01'; rd.readTime = 120000;
snap.readRecordDetails.push(rd);
const rs = new ReadRecordSession(); rs.id = 9; rs.deviceId = 'd1'; rs.bookName = '书一'; rs.bookAuthor = '作者'; rs.bookUrl = 'https://b.example/1'; rs.startTime = 10; rs.endTime = 20; rs.words = 300;
snap.readRecordSessions.push(rs);
const rss = new RssSource(); rss.sourceUrl = 'https://rss.example/feed'; rss.sourceName = '订阅';
snap.rssSources.push(rss);

const files = Zip.buildLegadoZipFiles(snap);
eq(files.length, 9, '生成 9 个 Legado JSON 文件');
const byName = {};
for (const f of files) byName[f.name] = f.text;
ok(Array.isArray(JSON.parse(byName['bookshelf.json'])), 'bookshelf.json 是 JSON 数组');
eq(JSON.parse(byName['bookSource.json'])[0].bookSourceUrl, 'https://a.example', '书源 URL 保留');
eq(JSON.parse(byName['bookSource.json'])[0].ruleSearch.name, '.name', '书源搜索规则保留');
eq(JSON.parse(byName['bookshelf.json'])[0].bookUrl, 'https://b.example/1', '书架书 URL 保留');
eq(JSON.parse(byName['bookmark.json'])[0].bookText, '摘录', '书签摘录保留');
eq(JSON.parse(byName['readRecord.json'])[0].readTime, 60000, '阅读记录时长保留');
eq(JSON.parse(byName['rssSources.json'])[0].sourceUrl, 'https://rss.example/feed', 'RSS 源保留');

console.log('== 2. 文件列表 → 快照（往返无损） ==');
const parsed = Zip.parseLegadoZipFiles(files);
ok(parsed.ok, '解析成功');
const s2 = parsed.snapshot;
eq(s2.bookSources.length, 1, '书源数量');
eq(s2.books.length, 1, '书籍数量');
eq(s2.bookGroups.length, 1, '分组数量');
eq(s2.replaceRules.length, 1, '替换规则数量');
eq(s2.bookmarks.length, 1, '书签数量');
eq(s2.readRecords.length, 1, '阅读记录数量');
eq(s2.readRecordDetails.length, 1, '天粒度数量');
eq(s2.readRecordSessions.length, 1, '时段数量');
eq(s2.rssSources.length, 1, 'RSS 数量');
eq(s2.settings.length, 0, '设置不来自 Legado ZIP');
eq(s2.books[0].bookUrl, 'https://b.example/1', '往返 bookshelf URL');
eq(s2.bookSources[0].ruleSearch.name, '.name', '往返书源规则');
eq(s2.readRecordSessions[0].words, 300, '往返时段字数');
eq(s2.rssSources[0].sourceName, '订阅', '往返 RSS 名称');

console.log('== 3. ZIP 路径/未知文件/坏文件 ==');
const nested = Zip.parseLegadoZipFiles([
  new Zip.LegadoZipFile('backup/bookshelf.json', JSON.stringify([{bookUrl: 'u1', name: 'n1'}])),
  new Zip.LegadoZipFile('backup/unknown.txt', 'xxx'),
]);
ok(nested.ok, '嵌套 backup/ 路径可识别');
eq(nested.snapshot.books.length, 1, '未知文件被忽略');

const bad = Zip.parseLegadoZipFiles([new Zip.LegadoZipFile('bookshelf.json', '{bad')]);
ok(!bad.ok, '非法 JSON 文件解析失败');
ok(bad.error.includes('bookshelf.json'), '错误消息包含文件名');

const none = Zip.parseLegadoZipFiles([new Zip.LegadoZipFile('other.json', '[]')]);
ok(!none.ok, '没有可识别文件时失败');

const empty = Zip.parseLegadoZipFiles([new Zip.LegadoZipFile('bookshelf.json', '[]')]);
ok(empty.ok && empty.snapshot.isEmpty(), '空数组合法但快照为空');

const minimal = Zip.parseLegadoZipFiles([
  new Zip.LegadoZipFile('bookshelf.json', JSON.stringify([{bookUrl: 'min', name: '最小书'}])),
]);
ok(minimal.ok, '缺字段的最小书籍条目可解析');
eq(minimal.snapshot.books[0].name, '最小书', '最小条目字段可用');

const mixed = Zip.parseLegadoZipFiles([
  new Zip.LegadoZipFile('bookshelf.json', JSON.stringify([null, {bookUrl: 'ok', name: '好条目'}, 'bad'])),
]);
ok(mixed.ok, '混合坏条目仍解析成功');
eq(mixed.snapshot.books.length, 1, '好条目保留');
eq(mixed.skippedItems, 2, '跳过非对象坏条目并计数');

console.log('== 4. 纯 JS ZIP 写出可被标准 unzip 读取 ==');
const zipBytes = Zip.buildLegadoZipBytes(files);
ok(zipBytes instanceof Uint8Array && zipBytes.length > 100, '生成 ZIP 字节');
const os = require('os');
const cp = require('child_process');
const tmpZip = path.join(os.tmpdir(), `legado-zip-test-${process.pid}.zip`);
fs.writeFileSync(tmpZip, Buffer.from(zipBytes));
const unzipList = cp.execFileSync('unzip', ['-l', tmpZip], { encoding: 'utf8' });
ok(unzipList.includes('bookshelf.json'), 'unzip 列出 bookshelf.json');
ok(unzipList.includes('bookSource.json'), 'unzip 列出 bookSource.json');
ok(!unzipList.includes('legado_zip_'), 'ZIP 内没有顶层目录');
const nameOut = cp.execFileSync('unzip', ['-p', tmpZip, 'bookshelf.json'], { encoding: 'utf8' });
eq(JSON.parse(nameOut)[0].bookUrl, 'https://b.example/1', 'unzip 读回书架.json 内容');
cp.execFileSync('unzip', ['-t', tmpZip]);
ok(true, 'unzip -t 校验通过');
fs.unlinkSync(tmpZip);

console.log('== 5. 大文本 UTF-8 / CRC32 / 真机内存回归守卫 ==');
eq(Zip.zipCrc32(Buffer.from('123456789')), 0xCBF43926, 'CRC32 标准校验值');
const zipSrc = fs.readFileSync(path.join(ETS, 'backup/LegadoZipCompat.ets'), 'utf8');
ok(!/out\.push\(/.test(zipSrc), 'utf8Bytes 不再用 number[] 逐字节 push（避免 TaggedArray 扩容崩溃）');
ok(zipSrc.includes('new util.TextEncoder()'), '优先使用原生 TextEncoder 一次分配');
ok(zipSrc.includes('new Uint8Array(utf8ByteLength(text))'), '回退路径预分配 Uint8Array');
ok(zipSrc.includes('CRC32_TABLE'), 'CRC32 使用查表法');

// 2MB 中文 + emoji 文本：覆盖多字节 UTF-8 与大 ZIP 写出
const bigText = '中文测试📚'.repeat(300000);
const bigFiles = [new Zip.LegadoZipFile('bookshelf.json', JSON.stringify([{ bookUrl: 'big', name: bigText }]))];
const bigZip = Zip.buildLegadoZipBytes(bigFiles);
ok(bigZip.length > 2 * 1024 * 1024, '大文本生成完整 ZIP 字节');
const bigZipPath = path.join(os.tmpdir(), `legado-zip-big-${process.pid}.zip`);
fs.writeFileSync(bigZipPath, Buffer.from(bigZip));
cp.execFileSync('unzip', ['-t', bigZipPath]);
const bigRead = cp.execFileSync('unzip', ['-p', bigZipPath, 'bookshelf.json'], {
  encoding: 'utf8', maxBuffer: 32 * 1024 * 1024,
});
eq(JSON.parse(bigRead)[0].name, bigText, '大中文/emoji 文本往返无损');
fs.unlinkSync(bigZipPath);

const pageSrc = fs.readFileSync(path.join(ETS, 'pages/BackupPage.ets'), 'utf8');
ok(pageSrc.includes('writeBytesChunked'), 'ZIP 写出走 1MB 分块，规避大 ArrayBuffer 限制');
ok(pageSrc.includes('1024 * 1024'), '分块大小为 1MB');
const exportFn = pageSrc.slice(pageSrc.indexOf('private exportBackupToFile'), pageSrc.indexOf('private exportLegadoZipToFile'));
eq((exportFn.match(/this\.endProgress\(\)/g) || []).length, 5, 'JSON 导出所有分支均清理进度');
ok(pageSrc.includes("while (rel.startsWith('/'))"), 'ZIP 导入规范化 listFileSync 前导斜杠');
ok(!pageSrc.includes("relCheck.startsWith('/')"), 'ZIP 导入不再把前导斜杠误判为路径穿越');
const dictSrc = fs.readFileSync(path.join(ETS, 'translate/LocalDictionaryStore.ets'), 'utf8');
ok(dictSrc.includes("while (rel.startsWith('/'))"), '词典 ZIP 导入同步规范化前导斜杠');

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail > 0 ? 1 : 0);
