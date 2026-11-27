/**
 * 迁移自 legado（app/src/main/java/io/legado/app/utils/）：
 *   · TimeUtils.kt                  → toTimeAgo（秒/分钟/小时/天/周/月/年前后）
 *   · ReadRecordTimeFormatter.kt    → formatReadDuration（「1天2小时3分钟4秒」）
 *   · StringUtils.kt 里的日期部分     → dateConvert（今天/昨天/N分钟前）、formatFriendlyDate（今天/昨天/N天前）
 *
 * 「字数统计时间解析」= 阅读时长换算这一组：formatReadDuration / parseReadDuration / formatClockDuration。
 *   阅读记录（字数统计）里时长既要以「3小时25分钟」展示，也要能从展示串反解回毫秒做汇总，
 *   两边口径必须一致（见 parseReadDuration）。
 *
 * 与 Kotlin 侧的差异：
 *   · java.text.SimpleDateFormat → 自实现模式化格式化/解析。支持 yyyy / yy / MM / M / dd / d /
 *     HH / H / hh / h / mm / m / ss / s / SSS / E / a 这些 token（legado 全部用到的都在内）；
 *     更复杂的（z 时区、X、G 纪元）没有实现，遇到按字面量输出——不静默出错值。
 *     SimpleDateFormat 里字母需要引号才是字面量，这里反过来：**不认识的字母按字面量处理**，
 *     这更符合本项目实际用法（中文格式串里夹「年月日」）。
 *   · java.time（LocalDate / ChronoUnit）→ 用 Date + 本地时区字段计算，避免引入未声明的 API。
 *   · Calendar.HOUR（12 小时制 0~11）→ Date.getHours() % 12，保持 dateConvert 的「无时间」判定一致。
 *   · SimpleDateFormat.parse 失败在 Kotlin 里抛异常、被 runCatching 吞成 ""；这里改为返回
 *     -1（`parseDate`）或原串（`formatFriendlyDate`），错误码更明确。0 是合法时间戳，不能当哨兵。
 *   · 新增 formatDateOrEmpty / startOfToday / isSameDay / formatClockDuration：
 *     阅读记录页与字数统计页都要用，属于迁移时必然要补的那部分。
 *   · 不支持夏令时的历史回拨差异：全部按设备本地时区当前规则解析。
 */

/** 星期全称，下标 = Date.getDay() */
const WEEK_FULL: string[] = ['星期日', '星期一', '星期二', '星期三', '星期四', '星期五', '星期六'];
/** 星期简称（EEE） */
const WEEK_SHORT: string[] = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
/** 星期最短（E） */
const WEEK_TINY: string[] = ['日', '一', '二', '三', '四', '五', '六'];

const MS_SECOND: number = 1000;
const MS_MINUTE: number = 60 * MS_SECOND;
const MS_HOUR: number = 60 * MS_MINUTE;
const MS_DAY: number = 24 * MS_HOUR;
const MS_WEEK: number = 7 * MS_DAY;
/** 与 TimeUtils.kt 一致：1 月按 30.4 天算（2_628_000 秒） */
const MS_MONTH: number = 2628000 * 1000;
const MS_YEAR: number = 31536000 * 1000;

/**
 * 时间工具：模式化格式化/解析、相对时间、阅读时长换算、友好日期。
 * 全部静态方法，纯函数（除 now() 取系统时间）。
 */
export class DateUtils {
  // ────────────────────────── 基础 ──────────────────────────

  /** 当前毫秒时间戳 */
  static now(): number {
    return new Date().getTime();
  }

  /** 两位补零 */
  private static pad2(n: number): string {
    return n < 10 ? '0' + n.toString() : n.toString();
  }

  /** 三位补零（毫秒） */
  private static pad3(n: number): string {
    if (n < 10) {
      return '00' + n.toString();
    }
    if (n < 100) {
      return '0' + n.toString();
    }
    return n.toString();
  }

  // ────────────────────────── 格式化 ──────────────────────────

  /** 默认格式（legado 里出现频率最高的两个之一） */
  static formatDate(millis: number, pattern: string): string {
    if (millis === null || millis === undefined || millis <= 0) {
      return '';
    }
    return DateUtils.format(new Date(millis), pattern);
  }

  /** 同 formatDate，但时间戳非法（<= 0）时返回调用方给的默认串 */
  static formatDateOrEmpty(millis: number, pattern: string, def: string): string {
    if (millis === null || millis === undefined || millis <= 0) {
      return def;
    }
    return DateUtils.format(new Date(millis), pattern);
  }

  /** 模式化格式化（SimpleDateFormat 子集，见文件头差异说明） */
  static format(date: Date, pattern: string): string {
    if (pattern === null || pattern === undefined || pattern.length === 0) {
      return '';
    }
    const year: number = date.getFullYear();
    const month: number = date.getMonth() + 1;
    const day: number = date.getDate();
    const hour: number = date.getHours();
    const minute: number = date.getMinutes();
    const second: number = date.getSeconds();
    const milli: number = date.getMilliseconds();
    const weekDay: number = date.getDay();
    let out: string = '';
    let i: number = 0;
    while (i < pattern.length) {
      const ch: string = pattern.charAt(i);
      if (!DateUtils.isTokenChar(ch)) {
        out += ch;
        i++;
        continue;
      }
      // 收集同一 token 的连续重复，决定宽度
      let run: number = 1;
      while (i + run < pattern.length && pattern.charAt(i + run) === ch) {
        run++;
      }
      switch (ch) {
        case 'y':
          out += run === 2 ? DateUtils.pad2(year % 100) : year.toString();
          break;
        case 'M':
          out += run >= 2 ? DateUtils.pad2(month) : month.toString();
          break;
        case 'd':
          out += run >= 2 ? DateUtils.pad2(day) : day.toString();
          break;
        case 'H':
          out += run >= 2 ? DateUtils.pad2(hour) : hour.toString();
          break;
        case 'h': {
          const h12: number = hour % 12 === 0 ? 12 : hour % 12;
          out += run >= 2 ? DateUtils.pad2(h12) : h12.toString();
          break;
        }
        case 'm':
          out += run >= 2 ? DateUtils.pad2(minute) : minute.toString();
          break;
        case 's':
          out += run >= 2 ? DateUtils.pad2(second) : second.toString();
          break;
        case 'S':
          if (run >= 3) {
            out += DateUtils.pad3(milli);
          } else if (run === 2) {
            out += DateUtils.pad2(milli);
          } else {
            out += milli.toString();
          }
          break;
        case 'E':
          if (run >= 4) {
            out += WEEK_FULL[weekDay];
          } else if (run === 3) {
            out += WEEK_SHORT[weekDay];
          } else {
            out += WEEK_TINY[weekDay];
          }
          break;
        case 'a':
          out += hour < 12 ? '上午' : '下午';
          break;
        default:
          // 理论上到不了这里（isTokenChar 已过滤），保底按字面量输出
          out += ch;
          break;
      }
      i += run;
    }
    return out;
  }

  /** 是否为受支持的格式 token 字符 */
  private static isTokenChar(ch: string): boolean {
    return ch === 'y' || ch === 'M' || ch === 'd' || ch === 'H' || ch === 'h'
      || ch === 'm' || ch === 's' || ch === 'S' || ch === 'E' || ch === 'a';
  }

  // ────────────────────────── 解析 ──────────────────────────

  /**
   * 按模式解析成毫秒时间戳；解析失败返回 -1（0 是合法时间戳，不能当哨兵）。
   * 缺失的字段按 SimpleDateFormat 的起点补：年 1970 / 月 1 / 日 1 / 时分秒 0。
   * 与 SimpleDateFormat 默认行为一致：越界值（如 2 月 31 日）会顺延，不报错。
   */
  static parseDate(text: string, pattern: string): number {
    if (text === null || text === undefined || pattern === null || pattern === undefined) {
      return -1;
    }
    const src: string = text.trim();
    if (src.length === 0) {
      return -1;
    }
    const regexText: string = DateUtils.patternToRegex(pattern);
    let re: RegExp;
    try {
      re = new RegExp('^' + regexText + '$');
    } catch (e) {
      return -1;
    }
    const matched: RegExpExecArray | null = re.exec(src);
    if (matched === null) {
      return -1;
    }
    let year: number = 1970;
    let month: number = 1;
    let day: number = 1;
    let hour: number = 0;
    let minute: number = 0;
    let second: number = 0;
    let milli: number = 0;
    let group: number = 1;
    let i: number = 0;
    while (i < pattern.length) {
      const ch: string = pattern.charAt(i);
      if (!DateUtils.isTokenChar(ch)) {
        i++;
        continue;
      }
      let run: number = 1;
      while (i + run < pattern.length && pattern.charAt(i + run) === ch) {
        run++;
      }
      i += run;
      // E / a 在 patternToRegex 里是**非捕获**组（星期名、上下午不需要取值），不能占用 group 下标
      if (ch === 'E' || ch === 'a') {
        continue;
      }
      const raw: string | undefined = matched[group];
      group++;
      if (raw === undefined) {
        continue;
      }
      const value: number = Number.parseInt(raw, 10);
      if (Number.isNaN(value)) {
        continue;
      }
      switch (ch) {
        case 'y':
          // 两位年份：与 SimpleDateFormat 一致，< 70 归 2000s
          year = run === 2 ? (value < 70 ? 2000 + value : 1900 + value) : value;
          break;
        case 'M':
          month = value;
          break;
        case 'd':
          day = value;
          break;
        case 'H':
        case 'h':
          hour = value;
          break;
        case 'm':
          minute = value;
          break;
        case 's':
          second = value;
          break;
        case 'S':
          milli = value;
          break;
        default:
          break;
      }
    }
    const ms: number = new Date(year, month - 1, day, hour, minute, second, milli).getTime();
    return Number.isNaN(ms) ? -1 : ms;
  }

  /** 模式串 → 正则串（含捕获组，顺序与 token 出现顺序一致） */
  private static patternToRegex(pattern: string): string {
    let out: string = '';
    let i: number = 0;
    while (i < pattern.length) {
      const ch: string = pattern.charAt(i);
      if (!DateUtils.isTokenChar(ch)) {
        out += DateUtils.escapeLiteral(ch);
        i++;
        continue;
      }
      let run: number = 1;
      while (i + run < pattern.length && pattern.charAt(i + run) === ch) {
        run++;
      }
      switch (ch) {
        case 'y':
          out += run <= 2 ? '(\\d{1,2})' : '(\\d{4})';
          break;
        case 'E':
          out += '(?:星期[一二三四五六日天]|周[一二三四五六日天]|[一二三四五六日天])';
          break;
        case 'a':
          out += '(?:上午|下午|AM|PM|am|pm)';
          break;
        case 'S':
          out += '(\\d{1,3})';
          break;
        default:
          // M / d / H / h / m / s 统一按 1~2 位数字
          out += '(\\d{1,2})';
          break;
      }
      i += run;
    }
    return out;
  }

  /** 正则字面量转义 */
  private static escapeLiteral(ch: string): string {
    return ch.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  }

  // ────────────────────────── 相对时间（TimeUtils.kt） ──────────────────────────

  /**
   * 「xx秒前 / xx分钟后」——TimeUtils.kt 的 Long.toTimeAgo()。
   * 未来时间给「后」，过去给「前」；不足 1 秒给「0秒前」。
   */
  static toTimeAgo(millis: number): string {
    const curTime: number = DateUtils.now();
    const diff: number = Math.abs(curTime - millis);
    const suffix: string = millis < curTime ? '前' : '后';
    const seconds: number = Math.floor(diff / MS_SECOND);
    if (seconds < 60) {
      return seconds.toString() + '秒' + suffix;
    }
    if (diff < MS_HOUR) {
      return Math.floor(diff / MS_MINUTE).toString() + '分钟' + suffix;
    }
    if (diff < MS_DAY) {
      return Math.floor(diff / MS_HOUR).toString() + '小时' + suffix;
    }
    if (diff < MS_WEEK) {
      return Math.floor(diff / MS_DAY).toString() + '天' + suffix;
    }
    if (diff < MS_MONTH) {
      return Math.floor(diff / MS_WEEK).toString() + '周' + suffix;
    }
    if (diff < MS_YEAR) {
      return Math.floor(diff / MS_MONTH).toString() + '月' + suffix;
    }
    return Math.floor(diff / MS_YEAR).toString() + '年' + suffix;
  }

  /**
   * 日期字符串 → 「今天 / 昨天 / N分钟前 / yyyy-MM-dd」（StringUtils.dateConvert）。
   * 原实现有个刻意的分支：解析出的时刻**正好是 0 点**时认为「这个时间没有意义」，
   * 只按日期给「今天/昨天」，不算具体多少小时前——照搬，因为书源里的日期往往只有日期没有时刻。
   */
  static dateConvert(source: string, pattern: string): string {
    const millis: number = DateUtils.parseDate(source, pattern);
    if (millis < 0) {
      return '';
    }
    const date: Date = new Date(millis);
    const curTime: number = DateUtils.now();
    const difSec: number = Math.floor(Math.abs(curTime - millis) / MS_SECOND);
    const difMin: number = Math.floor(difSec / 60);
    const difHour: number = Math.floor(difMin / 60);
    const difDate: number = Math.floor(difHour / 24);
    const oldHour: number = date.getHours() % 12;
    if (oldHour === 0) {
      if (difDate === 0) {
        return '今天';
      }
      if (difDate < 2) {
        return '昨天';
      }
      return DateUtils.format(date, 'yyyy-MM-dd');
    }
    if (difSec < 60) {
      return difSec.toString() + '秒前';
    }
    if (difMin < 60) {
      return difMin.toString() + '分钟前';
    }
    if (difHour < 24) {
      return difHour.toString() + '小时前';
    }
    if (difDate < 2) {
      return '昨天';
    }
    return DateUtils.format(date, 'yyyy-MM-dd');
  }

  /**
   * 日期字符串 → 「今天 / 昨天 / N天前」，超过 5 天原样返回（StringUtils.formatFriendlyDate）。
   * 按「日历天」算差，不按 24 小时——昨晚 23:59 和今天 00:01 差 1 天，不是 0 天。
   */
  static formatFriendlyDate(dateString: string, pattern: string): string {
    const millis: number = DateUtils.parseDate(dateString, pattern);
    if (millis < 0) {
      return dateString;
    }
    const days: number = DateUtils.daysBetween(DateUtils.startOfDay(millis), DateUtils.startOfToday());
    if (days === 0) {
      return '今天';
    }
    if (days === 1) {
      return '昨天';
    }
    if (days >= 2 && days <= 5) {
      return days.toString() + '天前';
    }
    return dateString;
  }

  // ────────────────────────── 阅读时长（ReadRecordTimeFormatter.kt） ──────────────────────────

  /**
   * 毫秒 → 「1天2小时3分钟4秒」；全 0 返回「0秒」。
   * 零值单位不输出（1 小时整 → 「1小时」，不是「1小时0分钟0秒」）。
   */
  static formatReadDuration(millis: number): string {
    if (millis === null || millis === undefined || millis <= 0) {
      return '0秒';
    }
    const days: number = Math.floor(millis / MS_DAY);
    const hours: number = Math.floor((millis % MS_DAY) / MS_HOUR);
    const minutes: number = Math.floor((millis % MS_HOUR) / MS_MINUTE);
    const seconds: number = Math.floor((millis % MS_MINUTE) / MS_SECOND);
    let out: string = '';
    if (days > 0) {
      out += days.toString() + '天';
    }
    if (hours > 0) {
      out += hours.toString() + '小时';
    }
    if (minutes > 0) {
      out += minutes.toString() + '分钟';
    }
    if (seconds > 0) {
      out += seconds.toString() + '秒';
    }
    return out.length === 0 ? '0秒' : out;
  }

  /**
   * formatReadDuration 的反函数：「1天2小时3分钟4秒」→ 毫秒。
   * 字数统计要对多天的记录求总和，必须能从展示串反解；认不出的片段跳过（不抛），
   * 整体无数字时返回 0。
   */
  static parseReadDuration(text: string): number {
    if (text === null || text === undefined || text.length === 0) {
      return 0;
    }
    const re: RegExp = /(\d+)\s*(天|小时|分钟|秒)/g;
    let total: number = 0;
    let matched: RegExpExecArray | null = re.exec(text);
    while (matched !== null) {
      const n: number = Number.parseInt(matched[1], 10);
      if (!Number.isNaN(n)) {
        const unit: string = matched[2];
        if (unit === '天') {
          total += n * MS_DAY;
        } else if (unit === '小时') {
          total += n * MS_HOUR;
        } else if (unit === '分钟') {
          total += n * MS_MINUTE;
        } else if (unit === '秒') {
          total += n * MS_SECOND;
        }
      }
      matched = re.exec(text);
    }
    return total;
  }

  /**
   * 毫秒 → 「HH:mm:ss」（阅读记录表格里对齐用）。
   * 超过 24 小时的小时数直接累加显示（如「35:12:04」），不做天数换行。
   */
  static formatClockDuration(millis: number): string {
    if (millis === null || millis === undefined || millis <= 0) {
      return '00:00:00';
    }
    const totalSec: number = Math.floor(millis / MS_SECOND);
    const hours: number = Math.floor(totalSec / 3600);
    const minutes: number = Math.floor((totalSec % 3600) / 60);
    const seconds: number = totalSec % 60;
    return DateUtils.pad2(hours) + ':' + DateUtils.pad2(minutes) + ':' + DateUtils.pad2(seconds);
  }

  // ────────────────────────── 日期边界 / 差值 ──────────────────────────

  /** 某时间戳所在自然日的 0 点 */
  static startOfDay(millis: number): number {
    const d: Date = new Date(millis);
    return new Date(d.getFullYear(), d.getMonth(), d.getDate(), 0, 0, 0, 0).getTime();
  }

  /** 今天的 0 点 */
  static startOfToday(): number {
    return DateUtils.startOfDay(DateUtils.now());
  }

  /** 两个时间戳是否同一自然日（本地时区） */
  static isSameDay(a: number, b: number): boolean {
    return DateUtils.startOfDay(a) === DateUtils.startOfDay(b);
  }

  /** 今天是否是给定时间戳那天 */
  static isToday(millis: number): boolean {
    return DateUtils.isSameDay(millis, DateUtils.now());
  }

  /**
   * 两个时间戳相差多少个自然日（to - from）。
   * 用 0 点对齐后相除再四舍五入，跨夏令时也能得到整数天。
   */
  static daysBetween(fromMillis: number, toMillis: number): number {
    const from: number = DateUtils.startOfDay(fromMillis);
    const to: number = DateUtils.startOfDay(toMillis);
    return Math.round((to - from) / MS_DAY);
  }
}
