/**
 * 阅读习惯体检测试
 * 运行：node test/reading_habit_test.js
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
const STUB = () => {
  class ReadRecordSession {
    constructor() { this.id = 0; this.startTime = 0; this.endTime = 0; this.words = 0; }
  }
  return { ReadRecordSession, READ_RECORD_SESSION_TABLE: 'readRecordSession' };
};
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) return {};
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (target === path.join(ETS, 'core/ReadRecordSession.ets')) return STUB();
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

const H = loadEts(path.join(ETS, 'core/ReadingHabit.ets'));
const { ReadRecordSession } = STUB();
const MIN = 60000;
function session(startDate, startHour, startMin, minutes) {
  const s = new ReadRecordSession();
  const d = new Date(startDate);
  d.setHours(startHour, startMin, 0, 0);
  s.startTime = d.getTime();
  s.endTime = s.startTime + minutes * MIN;
  return s;
}
const now = new Date(2026, 11, 24, 12, 0, 0).getTime();

console.log('== 1. 空数据 ==');
const empty = H.analyzeReadingHabits([], now);
eq(empty.hasData, false, '空数据 hasData=false');
eq(empty.sessionCount, 0, '0 会话');
eq(empty.tips[0].id, 'no_data', '提示无数据');

console.log('== 2. 近 30 天统计 ==');
const sessions = [
  session('2026-12-24', 9, 0, 30),
  session('2026-12-23', 23, 30, 45),
  session('2026-12-20', 14, 0, 20),
  session('2026-10-01', 10, 0, 99),
];
const r = H.analyzeReadingHabits(sessions, now, 30);
eq(r.hasData, true, '有数据');
eq(r.sessionCount, 3, '窗口外旧会话被排除');
eq(r.totalMs, 95 * MIN, '总时长 95 分钟');
eq(r.readDays, 3, '阅读 3 天');
eq(r.avgPerDayMs, Math.round(95 * MIN / 30), '日均按 30 天算');
eq(r.maxSessionMs, 45 * MIN, '最长单次 45 分钟');
eq(r.longSessionCount, 1, '一次 >=40 分钟（45 分钟）');
eq(r.lateNightMs, 45 * MIN, '深夜 23:30 起算');
eq(r.lateNightPercent, Math.round(45 / 95 * 100), '深夜占比');
ok(r.tips.some((t) => t.id === 'long_session'), '提示连续阅读长');
ok(r.tips.some((t) => t.id === 'late_night'), '提示深夜阅读');

console.log('== 3. 凌晨也算深夜 ==');
const early = H.analyzeReadingHabits([session('2026-12-24', 1, 0, 30)], now);
eq(early.lateNightPercent, 100, '凌晨 1 点 100% 深夜');
const noon = H.analyzeReadingHabits([session('2026-12-24', 12, 0, 30)], now);
eq(noon.lateNightPercent, 0, '中午 0% 深夜');

console.log('== 3b. 跨午夜按重叠时长计算 ==');
// 22:50 起读 100 分钟到 00:30：深夜重叠 23:00–00:30 = 90 分钟
const crossNight = H.analyzeReadingHabits([session('2026-12-23', 22, 50, 100)], now);
eq(crossNight.lateNightPercent, 90, '跨午夜只算重叠深夜 90%');
eq(crossNight.readDays, 2, '跨午夜记到两个自然日');

console.log('== 4. 格式化 ==');
eq(H.formatHabitDuration(0), '0 分', '0');
eq(H.formatHabitDuration(3600000), '1 小时', '1 小时');
eq(H.formatHabitDuration(3900000), '1 小时 5 分', '1 小时 5 分');

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail > 0 ? 1 : 0);
