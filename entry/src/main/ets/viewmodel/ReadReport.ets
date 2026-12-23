/**
 * 阅读报告 / 热力日历纯计算（无平台依赖，可在 Node 断言）。
 *
 * 输入 readRecordDetail 天粒度明细，输出：
 *   · 月报 / 年报统计（总时长、阅读天数、日均、连续天数、书籍数、书籍排行）
 *   · 月历网格（周一开头，含月首/月尾补齐格，按当日阅读时长分 0~4 档）
 *   · 年报的 12 个月分布（用于柱状条）
 */
import { ReadRecordDetailRow } from '../data/dao/ReadRecordDao';

export const REPORT_MODE_MONTH: number = 0;
export const REPORT_MODE_YEAR: number = 1;

export class ReportBook {
  name: string = '';
  author: string = '';
  readTime: number = 0;
  readTimeText: string = '';
  readWords: number = 0;

  constructor(name: string = '', author: string = '', readTime: number = 0, readWords: number = 0) {
    this.name = name;
    this.author = author;
    this.readTime = readTime;
    this.readWords = readWords;
    this.readTimeText = ReadReport.formatDuration(readTime);
  }
}

export class ReportMonthCell {
  month: number = 0;
  readTime: number = 0;
  readDays: number = 0;
  readTimeText: string = '';
  ratio: number = 0;

  constructor(month: number = 0, readTime: number = 0, readDays: number = 0) {
    this.month = month;
    this.readTime = readTime;
    this.readDays = readDays;
    this.readTimeText = ReadReport.formatDuration(readTime);
  }
}

export class ReadReportStats {
  year: number = 0;
  month: number = 0;
  isYear: boolean = false;
  label: string = '';
  totalReadTime: number = 0;
  totalReadTimeText: string = '';
  totalReadWords: number = 0;
  totalReadWordsText: string = '';
  readDays: number = 0;
  bookCount: number = 0;
  avgPerReadDay: number = 0;
  avgPerReadDayText: string = '';
  longestStreak: number = 0;
  currentStreak: number = 0;
  /** 所选时间段末尾的连续阅读天数（不是"截至今天"的当前连续；UI 不展示，供导出/后续使用） */
  trailingStreak: number = 0;
  topBooks: ReportBook[] = [];
  months: ReportMonthCell[] = [];
  hasData: boolean = false;
}

export class ReadCalendarCell {
  date: string = '';
  day: number = 0;
  inMonth: boolean = false;
  readTime: number = 0;
  readWords: number = 0;
  level: number = 0;
  isToday: boolean = false;
}

class DayAggregate {
  date: string = '';
  readTime: number = 0;
  readWords: number = 0;
  books: Set<string> = new Set<string>();
}

function pad2(n: number): string {
  return n < 10 ? '0' + String(n) : String(n);
}

function dayNumber(date: string): number {
  const parts: string[] = date.split('-');
  if (parts.length !== 3) {
    return -1;
  }
  const y: number = Number(parts[0]);
  const m: number = Number(parts[1]);
  const d: number = Number(parts[2]);
  if (!Number.isFinite(y) || !Number.isFinite(m) || !Number.isFinite(d)) {
    return -1;
  }
  return Math.floor(Date.UTC(y, m - 1, d) / 86400000);
}

export class ReadReport {
  static formatDuration(ms: number): string {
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

  static formatWords(words: number): string {
    if (!Number.isFinite(words) || words <= 0) {
      return '0 字';
    }
    if (words >= 10000) {
      return `${(words / 10000).toFixed(1)} 万字`;
    }
    return `${Math.round(words)} 字`;
  }

  static dateKey(d: Date): string {
    return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
  }

  static daysInMonth(year: number, month: number): number {
    const next: Date = new Date(year, month, 1);
    const last: Date = new Date(next.getTime() - 86400000);
    return last.getDate();
  }

  /** 月历首格相对周一前的偏移（0=周一 ... 6=周日） */
  static firstWeekdayOffset(year: number, month: number): number {
    const d: Date = new Date(year, month - 1, 1);
    return (d.getDay() + 6) % 7;
  }

  static aggregate(details: ReadRecordDetailRow[], year: number, month: number,
    isYear: boolean): Map<string, DayAggregate> {
    const map: Map<string, DayAggregate> = new Map<string, DayAggregate>();
    for (let i = 0; i < details.length; i++) {
      const row: ReadRecordDetailRow = details[i];
      const parts: string[] = row.date.split('-');
      if (parts.length !== 3 || Number(parts[0]) !== year) {
        continue;
      }
      if (!isYear && Number(parts[1]) !== month) {
        continue;
      }
      if (row.readTime <= 0 && row.readWords <= 0) {
        continue;
      }
      const key: string = row.date;
      let day: DayAggregate | undefined = map.get(key);
      if (day === undefined) {
        day = new DayAggregate();
        day.date = key;
        map.set(key, day);
      }
      day.readTime += Math.max(0, row.readTime);
      day.readWords += Math.max(0, row.readWords);
      day.books.add(`${row.bookName}\u0001${row.bookAuthor}`);
    }
    return map;
  }

  private static streakStats(dates: string[]): number[] {
    if (dates.length === 0) {
      return [0, 0];
    }
    const nums: number[] = [];
    for (let i = 0; i < dates.length; i++) {
      const n: number = dayNumber(dates[i]);
      if (n >= 0 && nums.indexOf(n) < 0) {
        nums.push(n);
      }
    }
    nums.sort((a: number, b: number): number => a - b);
    if (nums.length === 0) {
      return [0, 0];
    }
    let longest: number = 0;
    let run: number = 1;
    for (let i = 1; i < nums.length; i++) {
      if (nums[i] === nums[i - 1] + 1) {
        run++;
      } else {
        if (run > longest) {
          longest = run;
        }
        run = 1;
      }
    }
    if (run > longest) {
      longest = run;
    }
    let trailing: number = 1;
    for (let i = nums.length - 1; i > 0; i--) {
      if (nums[i] === nums[i - 1] + 1) {
        trailing++;
      } else {
        break;
      }
    }
    return [longest, trailing];
  }

  static buildStats(details: ReadRecordDetailRow[], year: number, month: number,
    isYear: boolean): ReadReportStats {
    const out = new ReadReportStats();
    out.year = year;
    out.month = month;
    out.isYear = isYear;
    out.label = isYear ? `${year}年度报告` : `${year}年${month}月`;
    const agg: Map<string, DayAggregate> = ReadReport.aggregate(details, year, month, isYear);
    const dates: string[] = [];
    const books: Set<string> = new Set<string>();
    agg.forEach((day: DayAggregate): void => {
      dates.push(day.date);
      out.totalReadTime += day.readTime;
      out.totalReadWords += day.readWords;
      day.books.forEach((b: string): void => {
        books.add(b);
      });
    });
    const bookTimes: Map<string, ReportBook> = new Map<string, ReportBook>();
    for (let i = 0; i < details.length; i++) {
      const row: ReadRecordDetailRow = details[i];
      const parts: string[] = row.date.split('-');
      if (parts.length !== 3 || Number(parts[0]) !== year) {
        continue;
      }
      if (!isYear && Number(parts[1]) !== month) {
        continue;
      }
      const key: string = `${row.bookName}\u0001${row.bookAuthor}`;
      let b: ReportBook | undefined = bookTimes.get(key);
      if (b === undefined) {
        b = new ReportBook(row.bookName.length > 0 ? row.bookName : '未知书名',
          row.bookAuthor, 0, 0);
        bookTimes.set(key, b);
      }
      b.readTime += Math.max(0, row.readTime);
      b.readWords += Math.max(0, row.readWords);
    }
    const topBooks: ReportBook[] = [];
    bookTimes.forEach((b: ReportBook): void => {
      topBooks.push(b);
    });
    topBooks.sort((a: ReportBook, b: ReportBook): number => b.readTime - a.readTime);
    for (let i = 0; i < topBooks.length && i < 5; i++) {
      topBooks[i].readTimeText = ReadReport.formatDuration(topBooks[i].readTime);
      out.topBooks.push(topBooks[i]);
    }
    const streak: number[] = ReadReport.streakStats(dates);
    out.totalReadTimeText = ReadReport.formatDuration(out.totalReadTime);
    out.totalReadWordsText = ReadReport.formatWords(out.totalReadWords);
    out.readDays = dates.length;
    out.bookCount = books.size;
    out.hasData = dates.length > 0;
    out.longestStreak = streak[0];
    out.trailingStreak = streak[1];
    out.currentStreak = streak[1]; // 兼容旧字段；新代码请用 trailingStreak
    out.avgPerReadDay = out.readDays > 0 ? Math.round(out.totalReadTime / out.readDays) : 0;
    out.avgPerReadDayText = ReadReport.formatDuration(out.avgPerReadDay);
    if (isYear) {
      let maxMonth: number = 0;
      const monthTimes: number[] = [];
      const monthDays: number[] = [];
      for (let m = 1; m <= 12; m++) {
        let t: number = 0;
        let d: number = 0;
        const monthMap: Map<string, DayAggregate> = ReadReport.aggregate(details, year, m, false);
        monthMap.forEach((day: DayAggregate): void => {
          t += day.readTime;
          d++;
        });
        monthTimes.push(t);
        monthDays.push(d);
        if (t > maxMonth) {
          maxMonth = t;
        }
      }
      for (let m = 1; m <= 12; m++) {
        const cell = new ReportMonthCell(m, monthTimes[m - 1], monthDays[m - 1]);
        cell.ratio = maxMonth > 0 ? monthTimes[m - 1] / maxMonth : 0;
        out.months.push(cell);
      }
    }
    return out;
  }

  /** 生成某月 7 列日历格（周一开头；含前后补齐空位） */
  static calendarCells(details: ReadRecordDetailRow[], year: number, month: number,
    today: string = ''): ReadCalendarCell[] {
    const agg: Map<string, DayAggregate> = ReadReport.aggregate(details, year, month, false);
    const days: number = ReadReport.daysInMonth(year, month);
    const offset: number = ReadReport.firstWeekdayOffset(year, month);
    let maxMs: number = 0;
    agg.forEach((day: DayAggregate): void => {
      if (day.readTime > maxMs) {
        maxMs = day.readTime;
      }
    });
    const cells: ReadCalendarCell[] = [];
    for (let i = 0; i < offset; i++) {
      cells.push(new ReadCalendarCell());
    }
    for (let d = 1; d <= days; d++) {
      const date: string = `${year}-${pad2(month)}-${pad2(d)}`;
      const day: DayAggregate | undefined = agg.get(date);
      const cell = new ReadCalendarCell();
      cell.date = date;
      cell.day = d;
      cell.inMonth = true;
      cell.readTime = day === undefined ? 0 : day.readTime;
      cell.readWords = day === undefined ? 0 : day.readWords;
      cell.isToday = today.length > 0 && today === date;
      if (cell.readTime > 0 && maxMs > 0) {
        const ratio: number = cell.readTime / maxMs;
        cell.level = ratio < 0.25 ? 1 : (ratio < 0.5 ? 2 : (ratio < 0.75 ? 3 : 4));
      }
      cells.push(cell);
    }
    while (cells.length % 7 !== 0) {
      cells.push(new ReadCalendarCell());
    }
    return cells;
  }
}
