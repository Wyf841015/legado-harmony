/**
 * 阅读报告 / 热力日历纯计算测试
 * 运行：node test/read_report_test.js
 */
'use strict';
const ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(ROOT + '/.compiler/node_modules/ohos-typescript');
const ETS = ROOT + '/entry/src/main/ets';
const cache = new Map();
function transpile(f) {
  return ts.transpileModule(fs.readFileSync(f, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}
const STUBS = {
  [path.join(ETS, 'data/dao/ReadRecordDao.ets')]: () => {
    class ReadRecordDetailRow {
      constructor() {
        this.deviceId = ''; this.bookName = ''; this.bookAuthor = ''; this.date = '';
        this.readTime = 0; this.readWords = 0; this.firstReadTime = 0; this.lastReadTime = 0;
      }
    }
    return { ReadRecordDetailRow };
  },
};
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) return {};
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (STUBS[target]) return STUBS[target]();
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}
let pass = 0, fail = 0;
function ok(c, label, extra) {
  if (c) { pass++; console.log('  ✓ ' + label); }
  else { fail++; console.log('  ✗ ' + label + (extra === undefined ? '' : ' -> ' + JSON.stringify(extra))); }
}
function eq(a, b, label) { ok(a === b, label, { actual: a, expected: b }); }

const R = loadEts(path.join(ETS, 'viewmodel/ReadReport.ets'));
const { ReadRecordDetailRow } = STUBS[path.join(ETS, 'data/dao/ReadRecordDao.ets')]();

function row(date, book, author, minutes, words) {
  const d = new ReadRecordDetailRow();
  d.date = date; d.bookName = book; d.bookAuthor = author;
  d.readTime = minutes * 60000; d.readWords = words || 0;
  return d;
}

console.log('== 1. 月报统计 ==');
const details = [
  row('2026-11-30', 'A', '甲', 10, 1000),
  row('2026-12-01', 'A', '甲', 30, 2000),
  row('2026-12-01', 'B', '乙', 15, 500),
  row('2026-12-02', 'A', '甲', 20, 1500),
  row('2026-12-04', 'B', '乙', 60, 4000),
  row('2025-12-01', '旧书', '旧', 99, 9999),
];
const stats = R.ReadReport.buildStats(details, 2026, 12, false);
eq(stats.label, '2026年12月', '月报标题');
eq(stats.totalReadTime, 125 * 60000, '当月总时长');
eq(stats.readDays, 3, '当月阅读天数');
eq(stats.bookCount, 2, '当月书籍数');
eq(stats.longestStreak, 2, '最长连续天数');
eq(stats.trailingStreak, 1, '区间末尾连续天数');
eq(stats.topBooks.length, 2, '排行 2 本');
eq(stats.topBooks[0].name, 'B', '按累计时长排序第一');
eq(stats.topBooks[0].readTime, 75 * 60000, 'B 累计 75 分钟');
eq(stats.topBooks[1].name, 'A', 'A 第二');
eq(stats.hasData, true, '有数据');

console.log('== 2. 跨设备同日同书合并 ==');
const multi = R.ReadReport.buildStats([
  row('2026-12-01', 'A', '甲', 10, 100),
  row('2026-12-01', 'A', '甲', 5, 50),
], 2026, 12, false);
eq(multi.totalReadTime, 15 * 60000, '同日累加');
eq(multi.bookCount, 1, '同书去重');
eq(multi.readDays, 1, '一天');
eq(multi.topBooks[0].readTime, 15 * 60000, '排行累加');

console.log('== 3. 年报统计与 12 个月分布 ==');
const year = R.ReadReport.buildStats(details, 2026, 0, true);
eq(year.isYear, true, 'isYear');
eq(year.totalReadTime, 135 * 60000, '2026 全年时长');
eq(year.months.length, 12, '12 个月');
eq(year.months[11].readTime, 125 * 60000, '12 月时长');
eq(year.months[10].readTime, 10 * 60000, '11 月时长');
eq(year.months[11].ratio, 1, '最高月 ratio=1');
eq(year.topBooks[0].name, 'B', '年度排行第一');

console.log('== 4. 月历网格 ==');
const cells = R.ReadReport.calendarCells(details, 2026, 12, '2026-12-02');
const inMonth = cells.filter((c) => c.inMonth);
eq(inMonth.length, 31, '12 月 31 天');
eq(inMonth[0].day, 1, '第一天 day=1');
const offset = R.ReadReport.firstWeekdayOffset(2026, 12);
eq(offset, 1, '2026-12-01 周二，周一开头偏移 1');
eq(cells[0].inMonth, false, '首格为补齐空位');
eq(cells[1].day, 1, '第 2 格是 1 号');
eq(cells.length % 7, 0, '总格数是 7 的倍数');
const dec1 = inMonth.find((c) => c.day === 1);
eq(dec1.readTime, 45 * 60000, '12-01 合并时长');
eq(dec1.level, 4, '12-01 最高阅读日 level=4');
const dec2 = inMonth.find((c) => c.day === 2);
eq(dec2.isToday, true, '今天标记');
ok(dec2.level > 0 && dec2.level < 4, '非最高日有分级', dec2.level);
console.log('== 5. 空数据与文案 ==');
const empty = R.ReadReport.buildStats([], 2026, 12, false);
eq(empty.hasData, false, '空数据 hasData=false');
eq(empty.totalReadTimeText, '0 分', '空时长文案');
eq(R.ReadReport.formatDuration(0), '0 分', '0 分钟');
eq(R.ReadReport.formatDuration(90000), '1 分', '90 秒按 1 分');
eq(R.ReadReport.formatDuration(3600000), '1 小时', '整小时');
eq(R.ReadReport.formatDuration(3660000), '1 小时 1 分', '小时+分');
eq(R.ReadReport.formatWords(1234), '1234 字', '字数');
eq(R.ReadReport.formatWords(12345), '1.2 万字', '万字');

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail > 0 ? 1 : 0);
