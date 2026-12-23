/**
 * 阅读习惯体检（纯逻辑，无 UI/平台依赖）。
 *
 * 输入 readRecordSession 会话明细，计算近 N 天：
 *   阅读时长 / 阅读天数 / 日均 / 单次最长 / 超过 40 分钟的次数 / 深夜阅读占比
 * 并给出可执行的休息与护眼提示，不依赖网络或 AI。
 */
import { ReadRecordSession } from './ReadRecordSession';

export const HABIT_WINDOW_DAYS: number = 30;
export const HABIT_LONG_SESSION_MS: number = 40 * 60 * 1000;
export const HABIT_LATE_NIGHT_RATIO: number = 0.3;

export class HabitTip {
  id: string = '';
  severity: string = 'info';
  title: string = '';
  detail: string = '';

  constructor(id: string = '', severity: string = 'info', title: string = '', detail: string = '') {
    this.id = id;
    this.severity = severity;
    this.title = title;
    this.detail = detail;
  }
}

export class ReadingHabitReport {
  hasData: boolean = false;
  totalMs: number = 0;
  totalText: string = '';
  sessionCount: number = 0;
  readDays: number = 0;
  avgPerDayMs: number = 0;
  avgPerDayText: string = '';
  maxSessionMs: number = 0;
  maxSessionText: string = '';
  longSessionCount: number = 0;
  lateNightMs: number = 0;
  lateNightRatio: number = 0;
  lateNightPercent: number = 0;
  tips: HabitTip[] = [];
}

function pad2(n: number): string {
  return n < 10 ? '0' + String(n) : String(n);
}

function localDateKey(ms: number): string {
  const d: Date = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

function isLateNight(ms: number): boolean {
  const h: number = new Date(ms).getHours();
  return h >= 23 || h < 5;
}

/** 会话与每天 [23:00, 次日 05:00] 深夜窗口的重叠时长（处理跨午夜会话） */
function lateNightOverlapMs(start: number, end: number): number {
  if (end <= start) {
    return 0;
  }
  let total: number = 0;
  const day: Date = new Date(start);
  day.setHours(0, 0, 0, 0);
  // 从前一天开始扫：凌晨 00:00–05:00 属于「前一天 23:00 开始」的深夜窗口
  day.setDate(day.getDate() - 1);
  while (day.getTime() <= end) {
    const y: number = day.getFullYear();
    const m: number = day.getMonth();
    const d: number = day.getDate();
    const nightStart: number = new Date(y, m, d, 23, 0, 0, 0).getTime();
    const nightEnd: number = new Date(y, m, d + 1, 5, 0, 0, 0).getTime();
    const from: number = Math.max(start, nightStart);
    const to: number = Math.min(end, nightEnd);
    if (to > from) {
      total += to - from;
    }
    day.setDate(d + 1);
  }
  return total;
}

export function formatHabitDuration(ms: number): string {
  if (!Number.isFinite(ms) || ms <= 0) {
    return '0 分';
  }
  const minutes: number = Math.floor(ms / 60000);
  if (minutes <= 0) {
    return '不到 1 分';
  }
  const h: number = Math.floor(minutes / 60);
  const m: number = minutes % 60;
  if (h <= 0) {
    return `${m} 分`;
  }
  return m > 0 ? `${h} 小时 ${m} 分` : `${h} 小时`;
}

/** 统计近 windowDays 天（含今天）的阅读习惯 */
export function analyzeReadingHabits(sessions: ReadRecordSession[], nowMs: number,
  windowDays: number = HABIT_WINDOW_DAYS): ReadingHabitReport {
  const out = new ReadingHabitReport();
  const days: number = windowDays > 0 ? windowDays : HABIT_WINDOW_DAYS;
  const since: number = nowMs - days * 24 * 60 * 60 * 1000;
  const dates: Set<string> = new Set<string>();
  for (let i = 0; i < sessions.length; i++) {
    const s: ReadRecordSession = sessions[i];
    const start: number = s.startTime;
    const end: number = s.endTime > s.startTime ? s.endTime : s.startTime;
    if (end < since || start > nowMs) {
      continue;
    }
    const dur: number = Math.max(0, end - start);
    if (dur <= 0) {
      continue;
    }
    out.sessionCount++;
    out.totalMs += dur;
    dates.add(localDateKey(start));
    const endDay: string = localDateKey(Math.max(start, end - 1));
    if (endDay !== localDateKey(start)) {
      dates.add(endDay);
    }
    if (dur > out.maxSessionMs) {
      out.maxSessionMs = dur;
    }
    if (dur >= HABIT_LONG_SESSION_MS) {
      out.longSessionCount++;
    }
    out.lateNightMs += lateNightOverlapMs(start, end);
  }
  out.hasData = out.sessionCount > 0;
  out.totalText = formatHabitDuration(out.totalMs);
  out.readDays = dates.size;
  out.avgPerDayMs = Math.round(out.totalMs / days);
  out.avgPerDayText = formatHabitDuration(out.avgPerDayMs);
  out.maxSessionText = formatHabitDuration(out.maxSessionMs);
  out.lateNightRatio = out.totalMs > 0 ? out.lateNightMs / out.totalMs : 0;
  out.lateNightPercent = Math.round(out.lateNightRatio * 100);
  if (!out.hasData) {
    out.tips.push(new HabitTip('no_data', 'info', '还没有足够的阅读数据',
      '读几章后再来看习惯体检，统计只保存在本机'));
  } else {
    if (out.longSessionCount > 0) {
      out.tips.push(new HabitTip('long_session', 'warn', '连续阅读时间偏长',
        `近 ${days} 天有 ${out.longSessionCount} 次单次阅读超过 40 分钟，建议每 40 分钟远眺 20 秒`));
    }
    if (out.lateNightRatio >= HABIT_LATE_NIGHT_RATIO) {
      out.tips.push(new HabitTip('late_night', 'warn', '深夜阅读偏多',
        `深夜阅读占 ${out.lateNightPercent}%，建议切换到纸色/深色主题并开启护眼滤光`));
    }
    if (out.totalMs >= 24 * 60 * 60 * 1000) {
      out.tips.push(new HabitTip('good_total', 'ok', '阅读习惯不错',
        `近 ${days} 天累计阅读 ${out.totalText}，平均每天 ${out.avgPerDayText}`));
    }
  }
  return out;
}
