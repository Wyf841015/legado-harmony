/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/model/rss/RssParserByRule.kt   ← 规则抓取（HTML / JSON API）
 *   · app/src/main/java/io/legado/app/model/rss/RssParserDefault.kt  ← 原生 RSS/Atom XML
 *   · app/src/main/java/io/legado/app/model/rss/Rss.kt               ← getArticlesAwait 的取数/发请求段
 *
 * 职责：RssSource 的规则集 + 一份响应正文 → 文章列表。三种形态都走同一个入口：
 *
 *   a) **原生 RSS/Atom XML**：`HtmlParser.parseXml` 建树后按 item/entry 取字段。
 *      比上游的 XmlPullParser 省事且更抗畸形输入：CDATA、命名空间前缀（`content:encoded`、
 *      `media:thumbnail`、`dc:date`）都原样留在 tagName 里，取值时统一剥前缀比对本地名。
 *   b) **规则抓取 HTML**：ruleArticles 非空 → AnalyzeRule（CSS / XPath / 正则 / JS 规则）。
 *   c) **JSON API**：同样是 ruleArticles（`$.data.items[*]` 这类 JsonPath），
 *      AnalyzeRule 自己嗅出「内容是 JSON」后走 JsonPath 分支，本层不用判断形态。
 *
 * 判定顺序与上游一致：**ruleArticles 非空就走规则**；为空才退回原生 XML 解析
 * （上游 RssParserByRule.parseXML 里那句 `if (ruleArticles.isNullOrBlank()) → RssParserDefault`）。
 *
 * ── 差异（逐条可查）──────────────────────────────────────────────────────────
 * 1. **发请求不在本文件**。上游 getArticlesAwait 里 new AnalyzeUrl + getStrResponseAwait 直接发；
 *    这里抽成 `RssFetcher` 端口（接口在本文件下方），HTTP 实现放在 rss/RssRefreshScheduler.ets
 *    的 `RssHttpFetcher`。好处：解析层是纯函数，能 Node 转译后直接断言，不需要网络。
 * 2. `loginCheckJs` / `coverDecodeJs` / `shouldOverrideUrlLoading` **不接线**：都需要 JS 引擎，
 *    由装配层在把 body 交进来之前用 JsEngine 处理。本文件只吃最终 body，不假装支持。
 * 3. `RssArticle` 实体只有 14 列，**没有 author / pubMillis**（对齐 legado）：
 *      · author 的解析期载体是 `RssFeedItem.author`，落库时写进 variable（`putVariable('author', …)`）
 *      · pubMillis 只服务排序与增量判断，不落库；`pubDate` 列保留**原文**（上游注释就是这么写的：
 *        「发布日期原文（各源格式不一，不做解析）」）
 * 4. 日期解析独立成 `RssDateParser`，四类格式：RFC822（RSS 头号格式）/ RFC3339+ISO8601 /
 *    中文相对时间（"3小时前"）/ 纯数字时间戳（JSON API 常见）。
 *    **无时区标记时按 UTC 处理**，不猜本机时区 —— 跨设备结果一致，断言才立得住。
 * 5. `RssSource` 45 列里没有作者规则列，所以 `RssParseInput.authorRule` 是扩展位：
 *    要抓作者（如 JSON API 的 `$.author.name`）就注入它，不注入则 author 留空。
 * 6. 标题与链接**同时**为空才丢条目（上游只判标题空）；标题空但链接在时用链接当标题。
 * 7. 列表**不去重**（上游也不去重）：按 link 主键去重是 rss/RssSubscriber.ets 的职责。
 *    解析层原样输出，才能看出「是源本身返回了重复条目」还是「我们匹重写错了」。
 * 8. `ruleNextPage` 写成 `PAGE` 时上游返回 sortUrl 本身（页码由调用方叠加 {{page}}），照搬。
 *
 * 只 import core 实体与 rule 引擎，不碰 DB / 页面 / viewmodel。
 */
import { RssArticle } from '../core/RssArticle';
import { RssSource } from '../core/RssSource';
import { HtmlNode, HtmlNodeType } from '../rule/html/HtmlNode';
import { HtmlParser } from '../rule/html/HtmlParser';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';

// ═══════════════════════ 常量 ═══════════════════════

const MS_SECOND: number = 1000;
const MS_MINUTE: number = 60 * MS_SECOND;
const MS_HOUR: number = 60 * MS_MINUTE;
const MS_DAY: number = 24 * MS_HOUR;
const MS_WEEK: number = 7 * MS_DAY;
/** 「一个月/一年前」按平均长度折算 —— 相对时间本来就是估算，不引日历 */
const MS_MONTH_AVG: number = 30 * MS_DAY;
const MS_YEAR_AVG: number = 365 * MS_DAY;

/** 英文月份缩写表（RFC822 / "Jun 3, 2025" 共用） */
const MONTH_NAMES: string[] = ['jan', 'feb', 'mar', 'apr', 'may', 'jun',
  'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

/** RFC822 里出现的时区名（分钟偏移，东正西负）；未收录的按 UTC 处理 */
const ZONE_NAMES: string[] = ['gmt', 'ut', 'utc', 'z', 'est', 'edt', 'cst', 'cdt',
  'mst', 'mdt', 'pst', 'pdt', 'bst', 'cet', 'cest', 'jst', 'kst', 'aest', 'aedt'];
const ZONE_OFFSETS: number[] = [0, 0, 0, 0, -300, -240, -360, -300,
  -420, -360, -480, -420, 60, 60, 120, 540, 540, 600, 660];

// ═══════════════════════ 枚举 ═══════════════════════

/** 响应形态（决定走哪条解析分支） */
export enum RssFeedKind {
  /** 空正文 / 认不出的形态 */
  UNKNOWN = 0,
  /** 原生 RSS/Atom XML */
  XML = 1,
  /** 规则抓取用的 HTML */
  HTML = 2,
  /** JSON API */
  JSON = 3
}

/** 日期格式分类（RssDateParser.kindOf 的产物，日志与测试都要看） */
export enum RssDateKind {
  UNKNOWN = 0,
  /** 纯数字时间戳（10 位秒 / 13 位毫秒，JSON API） */
  EPOCH = 1,
  /** RFC3339 / ISO8601（2025-06-03T11:05:30+08:00 / 2025-06-03 11:05） */
  ISO8601 = 2,
  /** RFC822 / RFC1123（Tue, 03 Jun 2025 11:05:30 +0800） */
  RFC822 = 3,
  /** 中文相对时间（3小时前 / 刚刚 / 昨天 12:30） */
  RELATIVE_CN = 4
}

// ═══════════════════════ 模块内小工具 ═══════════════════════

/** 去命名空间前缀并转小写：`content:encoded` → `encoded`、`dc:Date` → `date` */
function localName(tagName: string): string {
  const idx: number = tagName.indexOf(':');
  const name: string = idx >= 0 ? tagName.substring(idx + 1) : tagName;
  return name.toLowerCase();
}

/** 异常 → 可读字符串（不引 BusinessError，解析层的异常基本都是 Error）。导出给 rss/ 其它文件复用 */
export function rssErrorText(e: ESObject): string {
  if (e === undefined) {
    return 'undefined';
  }
  if (e === null) {
    return 'null';
  }
  if (typeof e === 'string') {
    return e as string;
  }
  const err: Error = e as Error;
  if (typeof err.message === 'string' && err.message.length > 0) {
    return err.message;
  }
  return `${e as string}`;
}

/** 两位补零 */
function pad2(n: number): string {
  return n < 10 ? '0' + n.toString() : n.toString();
}

/** 四位补零（年份） */
function pad4(n: number): string {
  if (n < 10) {
    return '000' + n.toString();
  }
  if (n < 100) {
    return '00' + n.toString();
  }
  if (n < 1000) {
    return '0' + n.toString();
  }
  return n.toString();
}

/** 某年某月天数（1 月 = 1） */
function daysInMonth(year: number, month: number): number {
  if (month < 1 || month > 12) {
    return 0;
  }
  const table: number[] = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  const base: number = table[month - 1];
  if (month !== 2) {
    return base;
  }
  const leap: boolean = (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0;
  return leap ? 29 : 28;
}

/** 月份英文（3~9 字母，含 sept）→ 1~12；认不出返回 0 */
function monthOf(name: string): number {
  const key: string = name.toLowerCase();
  const probe: string = key.length > 3 ? key.substring(0, 3) : key;
  for (let i = 0; i < MONTH_NAMES.length; i++) {
    if (MONTH_NAMES[i] === probe) {
      return i + 1;
    }
  }
  return 0;
}

/** 时区名 → 分钟偏移；未收录返回 0（UTC） */
function zoneOffsetOf(name: string): number {
  const key: string = name.toLowerCase();
  for (let i = 0; i < ZONE_NAMES.length; i++) {
    if (ZONE_NAMES[i] === key) {
      return ZONE_OFFSETS[i];
    }
  }
  return 0;
}

/** `+0800` / `+08:00` / `-05:30` → 分钟偏移；空串或非法返回 0 */
function numericOffsetOf(zone: string): number {
  if (zone.length === 0) {
    return 0;
  }
  const sign: number = zone.charAt(0) === '-' ? -1 : 1;
  const body: string = zone.substring(1).split(':').join('');
  if (body.length < 2) {
    return 0;
  }
  const hh: number = Number(body.substring(0, 2));
  const mm: number = body.length >= 4 ? Number(body.substring(2, 4)) : 0;
  if (!Number.isFinite(hh) || !Number.isFinite(mm)) {
    return 0;
  }
  return sign * (hh * 60 + mm);
}

// ═══════════════════════ 日期解析 ═══════════════════════

/**
 * RSS 日期解析器（四类格式）。
 *
 * 设计取舍：**全部用 `Date.UTC` 显式算，不吃本机时区**。上游 legado 直接把字符串丢给
 * java.text / 三方库，机器时区不同结果就不同；这里按「无时区标记 = UTC」统一，
 * 保证同一份 feed 在任何设备上解析出同一个毫秒数，增量刷新与排序才不会飘。
 *
 * 解析不出时返回 **0**（不是 -1，也不是 NaN）：0 在调用侧统一表示「时间未知」，
 * 增量刷新遇到 0 一律当新条目（宁可重复交给 link 去重，也不丢文章）。
 * 早于 1970-01-01 的时间也归到 0（负毫秒）：RSS 里出现 1950 年基本是解析事故或假数据，
 * 让它参与水位/排序只会把列表搅乱；真要历史考古的调用方请直接用 Date.UTC 自己算。
 */
export class RssDateParser {
  /** 判定格式分类（只看形态，不保证能解析成功） */
  static kindOf(text: string): RssDateKind {
    const src: string = text.trim();
    if (src.length === 0) {
      return RssDateKind.UNKNOWN;
    }
    if (/^\d{10}$/.test(src) || /^\d{13}$/.test(src) || /^\d{16,19}$/.test(src)) {
      return RssDateKind.EPOCH;
    }
    if (RssDateParser.isRelative(src)) {
      return RssDateKind.RELATIVE_CN;
    }
    if (/^\d{4}-\d{1,2}-\d{1,2}/.test(src)) {
      return RssDateKind.ISO8601;
    }
    if (RssDateParser.isRfc822(src)) {
      return RssDateKind.RFC822;
    }
    return RssDateKind.UNKNOWN;
  }

  /**
   * 解析成毫秒时间戳；解析不出返回 0。
   * @param nowMs 相对时间的基准时刻（0 = 用当前时间）；显式传入才能让断言可复现
   */
  static parseToMillis(text: string, nowMs: number = 0): number {
    const src: string = text.trim();
    if (src.length === 0) {
      return 0;
    }
    const kind: RssDateKind = RssDateParser.kindOf(src);
    let ms: number = 0;
    if (kind === RssDateKind.EPOCH) {
      ms = RssDateParser.parseEpoch(src);
    } else if (kind === RssDateKind.RFC822) {
      ms = RssDateParser.parseRfc822(src);
    } else if (kind === RssDateKind.ISO8601) {
      ms = RssDateParser.parseIso(src);
    } else if (kind === RssDateKind.RELATIVE_CN) {
      ms = RssDateParser.parseRelative(src, nowMs > 0 ? nowMs : Date.now());
    }
    return ms > 0 ? ms : 0;
  }

  /** 毫秒 → `yyyy-MM-ddTHH:mm:ssZ`（固定 UTC，便于比对与落日志）；非法值返回 '' */
  static normalize(millis: number): string {
    if (millis <= 0) {
      return '';
    }
    const d: Date = new Date(millis);
    return `${pad4(d.getUTCFullYear())}-${pad2(d.getUTCMonth() + 1)}-${pad2(d.getUTCDate())}`
      + `T${pad2(d.getUTCHours())}:${pad2(d.getUTCMinutes())}:${pad2(d.getUTCSeconds())}Z`;
  }

  /** 原文 → 规范化 UTC 串；解析不出返回 '' */
  static normalizeText(text: string, nowMs: number = 0): string {
    return RssDateParser.normalize(RssDateParser.parseToMillis(text, nowMs));
  }

  /** 毫秒 → 本地「yyyy-MM-dd HH:mm」展示串（列表/详情页直接可用） */
  static formatLocal(millis: number): string {
    if (millis <= 0) {
      return '';
    }
    const d: Date = new Date(millis);
    return `${pad4(d.getFullYear())}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} `
      + `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
  }

  /** 原文是否比 sinceMs 更新（增量刷新用）；时间未知（0）一律算新 */
  static isNewerThan(text: string, sinceMs: number, nowMs: number = 0): boolean {
    const ms: number = RssDateParser.parseToMillis(text, nowMs);
    if (ms === 0) {
      return true;
    }
    return ms > sinceMs;
  }

  // ── 内部：形态判定 ──

  private static isRelative(src: string): boolean {
    if (/^(刚刚|刚才|今天|今日|昨天|昨日|前天)/.test(src)) {
      return true;
    }
    if (/(秒|分钟|分|小时|钟头|天|日|周|星期|礼拜|个月|月|年)\s*(前|后)$/.test(src)) {
      return true;
    }
    if (/^(半|一个|1)\s*(小时|钟头|天)\s*(前|后)$/.test(src)) {
      return true;
    }
    return false;
  }

  private static isRfc822(src: string): boolean {
    // 「Tue, 03 Jun 2025 …」或「03 Jun 2025 …」：日期在前
    if (/^(?:[A-Za-z]{3,9}\.?,?\s+)?\d{1,2}[\s-]+[A-Za-z]{3,9}[\s-]+\d{2,4}/.test(src)) {
      return true;
    }
    // 「Jun 3, 2025 …」：月份在前
    if (/^[A-Za-z]{3,9}\.?\s+\d{1,2},?\s+\d{2,4}/.test(src)) {
      return true;
    }
    return false;
  }

  // ── 内部：四类格式各一个 ──

  private static parseEpoch(src: string): number {
    const n: number = Number(src);
    if (!Number.isFinite(n) || n <= 0) {
      return 0;
    }
    if (src.length <= 10) {
      return n * MS_SECOND;
    }
    if (src.length === 13) {
      return n;
    }
    // 16~19 位：微秒 / 纳秒，按位数折回毫秒
    const div: number = Math.pow(10, src.length - 13);
    return Math.floor(n / div);
  }

  private static parseIso(src: string): number {
    const re: RegExp =
      /^(\d{4})-(\d{1,2})-(\d{1,2})(?:[T\s]+(\d{1,2}):(\d{2})(?::(\d{2})(?:\.(\d{1,3}))?)?)?\s*(Z|z|[+-]\d{2}:?\d{2})?$/;
    const m: RegExpExecArray | null = re.exec(src);
    if (m === null) {
      return 0;
    }
    return RssDateParser.assemble(m[1], m[2], m[3], m[4], m[5], m[6], m[8]);
  }

  private static parseRfc822(src: string): number {
    const dateFirst: RegExp =
      /^(?:[A-Za-z]{3,9}\.?,?\s+)?(\d{1,2})[\s-]+([A-Za-z]{3,9})[\s-]+(\d{2,4})(?:[\sT]+(\d{1,2}):(\d{2})(?::(\d{2}))?)?\s*([+-]\d{2}:?\d{2}|[A-Za-z]{1,5})?$/;
    const m1: RegExpExecArray | null = dateFirst.exec(src);
    if (m1 !== null) {
      const month: number = monthOf(m1[2]);
      if (month === 0) {
        return 0;
      }
      return RssDateParser.assembleYearFirst(m1[3], month, m1[1], m1[4], m1[5], m1[6], m1[7]);
    }
    const monthFirst: RegExp =
      /^([A-Za-z]{3,9})\.?\s+(\d{1,2}),?\s+(\d{2,4})(?:[\sT]+(\d{1,2}):(\d{2})(?::(\d{2}))?)?\s*([+-]\d{2}:?\d{2}|[A-Za-z]{1,5})?$/;
    const m2: RegExpExecArray | null = monthFirst.exec(src);
    if (m2 === null) {
      return 0;
    }
    const month: number = monthOf(m2[1]);
    if (month === 0) {
      return 0;
    }
    return RssDateParser.assembleYearFirst(m2[3], month, m2[2], m2[4], m2[5], m2[6], m2[7]);
  }

  private static parseRelative(src: string, nowMs: number): number {
    // ① 刚刚 / 刚才
    if (/^(刚刚|刚才)/.test(src)) {
      return nowMs;
    }
    // ② 昨天 / 前天 / 今天（可带 HH:mm）
    const dayRe: RegExp = /^(今天|今日|昨天|昨日|前天)\s*(?:(\d{1,2}):(\d{2}))?/;
    const dm: RegExpExecArray | null = dayRe.exec(src);
    if (dm !== null) {
      const word: string = dm[1];
      let backDays: number = 0;
      if (word === '昨天' || word === '昨日') {
        backDays = 1;
      } else if (word === '前天') {
        backDays = 2;
      }
      const base: number = RssDateParser.startOfUtcDay(nowMs) - backDays * MS_DAY;
      if (dm[2] === undefined) {
        return base;
      }
      const hh: number = Number(dm[2]);
      const mm: number = Number(dm[3]);
      if (!Number.isFinite(hh) || !Number.isFinite(mm)) {
        return base;
      }
      return base + hh * MS_HOUR + mm * MS_MINUTE;
    }
    // ③ 半个单位
    const halfRe: RegExp = /^(?:半|一个|1)\s*(小时|钟头|天)\s*(前|后)$/;
    const hm: RegExpExecArray | null = halfRe.exec(src);
    if (hm !== null) {
      const unit: string = hm[1];
      const dir: number = hm[2] === '前' ? -1 : 1;
      const span: number = unit === '天' ? MS_DAY : MS_HOUR;
      return nowMs + dir * Math.floor(span / 2);
    }
    // ④ N 单位前/后
    const re: RegExp =
      /^(\d+)\s*(秒|秒钟|分钟|分|小时|钟头|天|日|周|星期|礼拜|个月|月|年)\s*(前|后)$/;
    const m: RegExpExecArray | null = re.exec(src);
    if (m === null) {
      return 0;
    }
    const n: number = Number(m[1]);
    if (!Number.isFinite(n) || n < 0) {
      return 0;
    }
    const dir: number = m[3] === '前' ? -1 : 1;
    const unit: string = m[2];
    let span: number = MS_SECOND;
    if (unit === '分钟' || unit === '分') {
      span = MS_MINUTE;
    } else if (unit === '小时' || unit === '钟头') {
      span = MS_HOUR;
    } else if (unit === '天' || unit === '日') {
      span = MS_DAY;
    } else if (unit === '周' || unit === '星期' || unit === '礼拜') {
      span = MS_WEEK;
    } else if (unit === '个月' || unit === '月') {
      span = MS_MONTH_AVG;
    } else if (unit === '年') {
      span = MS_YEAR_AVG;
    }
    return nowMs + dir * n * span;
  }

  /** nowMs 所在 UTC 日的 0 点 */
  private static startOfUtcDay(nowMs: number): number {
    return Math.floor(nowMs / MS_DAY) * MS_DAY;
  }

  /**
   * 年在前（ISO）的字段拼装；任一年月日非法返回 0。
   * 参数都是正则捕获组原文（可能 undefined）。
   */
  private static assemble(yearText: string, monthText: string, dayText: string,
    hourText: string, minuteText: string, secondText: string, zoneText: string): number {
    const year: number = Number(yearText);
    const month: number = Number(monthText);
    const day: number = Number(dayText);
    return RssDateParser.composeUtc(year, month, day, hourText, minuteText, secondText, zoneText);
  }

  /** 日在前的字段拼装（RFC822 两种顺序共用）；两位年份按 50 分界展开 */
  private static assembleYearFirst(yearText: string, month: number, dayText: string,
    hourText: string, minuteText: string, secondText: string, zoneText: string): number {
    let year: number = Number(yearText);
    if (!Number.isFinite(year)) {
      return 0;
    }
    if (yearText.length === 2) {
      year = year >= 50 ? 1900 + year : 2000 + year;
    }
    const day: number = Number(dayText);
    return RssDateParser.composeUtc(year, month, day, hourText, minuteText, secondText, zoneText);
  }

  /** 字段 → UTC 毫秒（时区标记缺省按 UTC） */
  private static composeUtc(year: number, month: number, day: number,
    hourText: string, minuteText: string, secondText: string, zoneText: string): number {
    if (!Number.isFinite(year) || !Number.isFinite(month) || !Number.isFinite(day)) {
      return 0;
    }
    if (month < 1 || month > 12 || day < 1 || day > daysInMonth(year, month)) {
      return 0;
    }
    let hour: number = 0;
    let minute: number = 0;
    let second: number = 0;
    if (hourText !== undefined && hourText.length > 0) {
      hour = Number(hourText);
    }
    if (minuteText !== undefined && minuteText.length > 0) {
      minute = Number(minuteText);
    }
    if (secondText !== undefined && secondText.length > 0) {
      second = Number(secondText);
    }
    if (!Number.isFinite(hour) || hour < 0 || hour > 24) {
      return 0;
    }
    if (!Number.isFinite(minute) || minute < 0 || minute > 59) {
      return 0;
    }
    if (!Number.isFinite(second) || second < 0) {
      return 0;
    }
    if (second > 60) {
      return 0;
    }
    if (second === 60) {
      // 闰秒：JS 没有这个概念，夹到 59 而不是算到下一天
      second = 59;
    }
    if (hour === 24) {
      hour = 0;
    }
    let offsetMinutes: number = 0;
    if (zoneText !== undefined && zoneText.length > 0) {
      const zone: string = zoneText.trim();
      if (zone.charAt(0) === '+' || zone.charAt(0) === '-') {
        offsetMinutes = numericOffsetOf(zone);
      } else if (zone.toUpperCase() !== 'Z') {
        offsetMinutes = zoneOffsetOf(zone);
      }
    }
    const base: number = Date.UTC(year, month - 1, day, hour, minute, second, 0);
    if (!Number.isFinite(base)) {
      return 0;
    }
    return base - offsetMinutes * MS_MINUTE;
  }
}

// ═══════════════════════ 解析产物类型 ═══════════════════════

/**
 * 一条解析出来的文章字段（**不是**落库实体）。
 *
 * 为什么要有它：RssArticle 只有 14 列，装不下 author / pubMillis。解析层先产这个宽结构，
 * 由 `RssParser.itemToArticle()` 收窄成实体 —— 收不下的字段写进 variable，不丢数据也不改实体。
 */
export class RssFeedItem {
  /** 标题（可能为 ''，由 toArticle 兜底成链接） */
  title: string = '';
  /** 文章链接（已补成绝对 URL；XML 里 link 缺失时回退 guid） */
  link: string = '';
  /** 发布日期**原文**（各源格式不一，写进 RssArticle.pubDate 列） */
  pubDate: string = '';
  /** 发布日期解析结果（毫秒）；0 = 解析不出 / 源没给 */
  pubMillis: number = 0;
  /** 作者（XML: author / dc:creator / Atom author.name；规则模式靠 authorRule） */
  author: string = '';
  /** 封面/配图 URL（media:thumbnail / enclosure / 正文首图） */
  image: string = '';
  /** 摘要 */
  description: string = '';
  /** 正文（仅 XML 的 content:encoded / Atom content 有；规则模式留空，等 RssContentExtractor 抓） */
  content: string = '';
  /** guid / Atom id（诊断用，不落库） */
  guid: string = '';
  /** 源内序号（列表顺序，0 起） */
  index: number = 0;
}

/** 一次解析的输入 */
export class RssParseInput {
  /** 分类/排序名，写进 RssArticle.sort（上游的 sortName） */
  sortName: string = '';
  /** 本次请求的列表页地址（规则求值的 baseUrl） */
  sortUrl: string = '';
  /** 响应正文 */
  body: string = '';
  /** 重定向后的地址（空 = 无重定向；供规则里的绝对化兜底） */
  redirectUrl: string = '';
  /** 作者规则（扩展位；RssSource 没有这一列，不注入则不抓作者） */
  authorRule: string = '';
  /** 相对时间基准与"现在"（0 = Date.now()）；显式传入才能让断言可复现 */
  nowMs: number = 0;

  constructor(sortName: string = '', sortUrl: string = '', body: string = '') {
    this.sortName = sortName;
    this.sortUrl = sortUrl;
    this.body = body;
  }
}

/** 一次解析的结果 */
export class RssParseResult {
  /** 形态判定（决定走了哪条分支，日志/诊断要看） */
  kind: RssFeedKind = RssFeedKind.UNKNOWN;
  /** 解析出的条目（**未去重**，见文件头差异 7） */
  items: RssFeedItem[] = [];
  /** 下一页地址；'' ≡ 没有下一页（上游 String? = null） */
  nextUrl: string = '';
  /** 列表规则以 `-` 开头 → 解析后整体反转（上游 reverse 标记） */
  reversed: boolean = false;
  /** 非致命问题（脏条目、规则求值异常、字段取空…） */
  warnings: string[] = [];

  /** 条目数 */
  size(): number {
    return this.items.length;
  }

  /** 首个 warning（没有返回 ''） */
  firstWarning(): string {
    return this.warnings.length > 0 ? this.warnings[0] : '';
  }
}

// ═══════════════════════ 取数端口 ═══════════════════════

/** 一次列表页/正文页请求的结果（StrResponse 的解析层视图，不暴露 HttpClient 类型） */
export class RssFetchResult {
  ok: boolean = false;
  /** HTTP 状态码；网络层失败为 0 */
  code: number = 0;
  body: string = '';
  /** 最终地址（跟随重定向后） */
  finalUrl: string = '';
  /** 失败原因，成功时 '' */
  error: string = '';

  static success(body: string, finalUrl: string, code: number): RssFetchResult {
    const r = new RssFetchResult();
    r.ok = true;
    r.body = body;
    r.finalUrl = finalUrl;
    r.code = code;
    return r;
  }

  static failure(error: string, code: number = 0): RssFetchResult {
    const r = new RssFetchResult();
    r.ok = false;
    r.error = error;
    r.code = code;
    return r;
  }
}

/**
 * 取数端口：列表页 / 正文页 / 翻页都由它拉。
 * 解析层只认这个接口 —— 注入 RssHttpFetcher 走真网络，注入假实现就能离线断言。
 */
export interface RssFetcher {
  fetch(url: string, source: RssSource): Promise<RssFetchResult>;
}

// ═══════════════════════ 解析器 ═══════════════════════

/** RSS 列表解析器（a: 原生 XML / b: 规则抓 HTML / c: JSON API 三合一） */
export class RssParser {
  /**
   * 主入口：RssSource + 响应正文 → 文章列表。
   *
   * 分支顺序与上游一致：
   *   ruleArticles 非空 → 走 AnalyzeRule（HTML 与 JSON 都在这条路上）
   *   ruleArticles 为空 → 原生 RSS/Atom XML 解析
   *   两者都不成立（空正文 / 认不出的形态）→ 空结果 + warning，**不抛异常**
   */
  static parse(source: RssSource, input: RssParseInput): RssParseResult {
    const body: string = RssParser.stripBom(input.body);
    const result = new RssParseResult();
    result.kind = RssParser.detectKind(body);
    if (body.trim().length === 0) {
      result.warnings.push('响应正文为空，无法解析列表');
      return result;
    }
    if (source.ruleArticles.trim().length > 0) {
      return RssParser.parseByRule(source, input, body, result);
    }
    if (result.kind === RssFeedKind.XML) {
      return RssParser.parseXmlFeed(body, source.sourceUrl, input, result);
    }
    result.warnings.push('列表规则为空，且响应不是 RSS/Atom XML（无法解析）');
    return result;
  }

  /** 形态判定：`<?xml`/`<rss`/`<feed` → XML；`{`/`[` → JSON；其他 `<` 开头 → HTML */
  static detectKind(body: string): RssFeedKind {
    const src: string = RssParser.stripBom(body).trim();
    if (src.length === 0) {
      return RssFeedKind.UNKNOWN;
    }
    const head: string = (src.length > 512 ? src.substring(0, 512) : src).toLowerCase();
    if (head.startsWith('<?xml') || head.startsWith('<rss') || head.startsWith('<feed')
      || head.startsWith('<rdf:rdf') || head.startsWith('<!doctype rss')) {
      return RssFeedKind.XML;
    }
    if (head.startsWith('{') || head.startsWith('[')) {
      return RssFeedKind.JSON;
    }
    if (head.startsWith('<')) {
      return RssFeedKind.HTML;
    }
    return RssFeedKind.UNKNOWN;
  }

  /** 去掉 UTF-8 BOM（不少源的 XML 带 BOM，留着会让 `<?xml` 判定失败） */
  static stripBom(text: string): string {
    if (text.length > 0 && text.charCodeAt(0) === 0xFEFF) {
      return text.substring(1);
    }
    return text;
  }

  // ── a) 原生 RSS / Atom XML ──

  /**
   * 原生 RSS/Atom 解析（RssParserDefault 的等价物）。
   * item 与 entry 一起收：RSS 用 item，Atom 用 entry，混排的源也不少见。
   */
  static parseXmlFeed(body: string, sourceUrl: string, input: RssParseInput,
    result: RssParseResult): RssParseResult {
    let root: HtmlNode;
    try {
      root = HtmlParser.parseXml(body, input.sortUrl.length > 0 ? input.sortUrl : sourceUrl);
    } catch (e) {
      result.warnings.push('XML 解析失败: ' + rssErrorText(e));
      return result;
    }
    const nowMs: number = input.nowMs > 0 ? input.nowMs : Date.now();
    const base: string = input.sortUrl.length > 0 ? input.sortUrl : sourceUrl;
    const entries: HtmlNode[] = RssParser.findAll(root, ['item', 'entry']);
    if (entries.length === 0) {
      // 有 channel/feed 骨架 = 合法但**暂时为空**的源（新博客常见），不算错误；
      // 连骨架都没有才说明这份响应根本不是 feed（判定为错误，交给调度层记失败）
      if (!RssParser.hasFeedSkeleton(root)) {
        result.warnings.push('未找到 <item>/<entry> 节点，也没有 channel/feed 骨架'
          + '（可能不是 RSS/Atom，或源已改成规则抓取）');
      }
      return result;
    }
    for (let i = 0; i < entries.length; i++) {
      const item: RssFeedItem | null = RssParser.readXmlItem(entries[i], base, nowMs, i, result);
      if (item !== null) {
        result.items.push(item);
      }
    }
    // Atom 的 <link rel="next">；RSS 2.0 没有标准翻页，留空
    result.nextUrl = RssParser.findAtomNext(root, base);
    return result;
  }

  /** 文档里是否有 RSS 的 `<channel>` 或 Atom 的 `<feed>` 骨架 */
  static hasFeedSkeleton(root: HtmlNode): boolean {
    const kids: HtmlNode[] = root.childNodes();
    for (let i = 0; i < kids.length; i++) {
      const el: HtmlNode = kids[i];
      if (!el.isElement()) {
        continue;
      }
      const name: string = localName(el.tagName);
      if (name === 'rss' || name === 'feed' || name === 'channel' || name === 'rdf') {
        return true;
      }
      if (RssParser.hasFeedSkeleton(el)) {
        return true;
      }
    }
    return false;
  }

  /** 单个 XML 条目 → RssFeedItem；标题与链接同时为空返回 null（脏条目） */
  private static readXmlItem(node: HtmlNode, base: string, nowMs: number, index: number,
    result: RssParseResult): RssFeedItem | null {
    const item = new RssFeedItem();
    item.index = index;
    item.title = RssParser.childText(node, ['title']).trim();
    item.guid = RssParser.childText(node, ['guid', 'id']).trim();

    // 链接：RSS 是 <link>文本</link>，Atom 是 <link href="…" rel="alternate|next|…">
    let link: string = '';
    let atomLink: string = '';
    const linkNodes: HtmlNode[] = RssParser.childElements(node, 'link');
    for (let i = 0; i < linkNodes.length; i++) {
      const el: HtmlNode = linkNodes[i];
      const href: string = el.attrValue('href').trim();
      if (href.length > 0) {
        const rel: string = el.attrValue('rel').trim().toLowerCase();
        if ((rel.length === 0 || rel === 'alternate') && atomLink.length === 0) {
          atomLink = href;
        }
      } else if (link.length === 0) {
        link = RssParser.elementText(el).trim();
      }
    }
    if (link.length === 0) {
      link = atomLink;
    }
    if (link.length === 0) {
      // guid 常被当作永久链接（atom: <id>tag:…</id> 这种不是 URL，isUrl 会挡掉）
      link = item.guid;
    }
    item.link = RssParser.resolveUrl(base, link);

    // 时间：pubDate / published / dc:date / updated / time（逐个试，第一个非空者）
    const dateText: string = RssParser.childText(node, ['pubdate', 'published', 'date',
      'updated', 'time', 'created']).trim();
    item.pubDate = dateText;
    item.pubMillis = RssDateParser.parseToMillis(dateText, nowMs);

    // 摘要与正文
    item.description = RssParser.childText(node, ['description', 'summary', 'subtitle']).trim();
    // content:encoded（本地名 encoded）优先，其次 Atom <content> / RDF <body>
    item.content = RssParser.elementText(
      RssParser.childElement(node, ['encoded', 'content', 'body'])).trim();
    if (item.description.length === 0) {
      item.description = item.content;
    }

    // 作者：RSS <author>/<dc:creator>；Atom <author><name>
    item.author = RssParser.readAuthor(node);

    // 封面：media:thumbnail / media:content / enclosure(type=image/*) / image，最后回退正文首图
    item.image = RssParser.readXmlImage(node);
    if (item.image.length === 0) {
      const html: string = item.content.length > 0 ? item.content : item.description;
      item.image = RssParser.resolveUrl(base, RssParser.firstImageUrl(html));
    }

    if (item.title.length === 0 && item.link.length === 0) {
      result.warnings.push(`第 ${index + 1} 条 item 无标题也无链接，已丢弃`);
      return null;
    }
    return item;
  }

  /** 作者字段：容器型（Atom author/name）与文本型（dc:creator）都认 */
  private static readAuthor(node: HtmlNode): string {
    const el: HtmlNode | null = RssParser.childElement(node, ['author', 'creator']);
    if (el === null) {
      return '';
    }
    const inner: HtmlNode | null = RssParser.childElement(el, ['name']);
    if (inner !== null) {
      return RssParser.elementText(inner).trim();
    }
    return RssParser.elementText(el).trim();
  }

  /** XML 里的封面候选：带 url/href 的 thumbnail|content|image，或 type=image/* 的 enclosure */
  private static readXmlImage(node: HtmlNode): string {
    const kids: HtmlNode[] = node.childNodes().filter((n: HtmlNode) => n.isElement());
    for (let i = 0; i < kids.length; i++) {
      const el: HtmlNode = kids[i];
      const name: string = localName(el.tagName);
      let url: string = el.attrValue('url').trim();
      if (url.length === 0) {
        url = el.attrValue('href').trim();
      }
      if (url.length === 0) {
        continue;
      }
      if (name === 'thumbnail' || name === 'image') {
        return url;
      }
      if (name === 'content') {
        const medium: string = el.attrValue('medium').toLowerCase();
        if (medium === '' || medium === 'image') {
          return url;
        }
        continue;
      }
      if (name === 'enclosure') {
        const type: string = el.attrValue('type').toLowerCase();
        if (type.startsWith('image/')) {
          return url;
        }
        continue;
      }
      if (name === 'link') {
        const rel: string = el.attrValue('rel').toLowerCase();
        const type: string = el.attrValue('type').toLowerCase();
        if (rel === 'enclosure' && type.startsWith('image/')) {
          return url;
        }
      }
    }
    return '';
  }

  /** Atom 的 <link rel="next" href="…">（RSS 2.0 无标准翻页） */
  private static findAtomNext(root: HtmlNode, base: string): string {
    const links: HtmlNode[] = RssParser.findAll(root, ['link']);
    for (let i = 0; i < links.length; i++) {
      const el: HtmlNode = links[i];
      if (el.attrValue('rel').trim().toLowerCase() === 'next') {
        const href: string = el.attrValue('href').trim();
        if (href.length > 0) {
          return RssParser.resolveUrl(base, href);
        }
      }
    }
    return '';
  }

  // ── b) / c) 规则抓取（HTML 与 JSON API 共用一条路） ──

  /**
   * 按 ruleArticles 抓列表（RssParserByRule 的等价物），HTML 与 JSON 同一入口 ——
   * AnalyzeRule 会按内容自己判 JSON / HTML，本层不重复判断。
   */
  private static parseByRule(source: RssSource, input: RssParseInput, body: string,
    result: RssParseResult): RssParseResult {
    const analyze: AnalyzeRule = new AnalyzeRule(null);
    try {
      analyze.setContent(body, input.sortUrl);
      if (input.redirectUrl.length > 0) {
        analyze.setRedirectUrl(input.redirectUrl);
      }
    } catch (e) {
      result.warnings.push('规则上下文初始化失败: ' + rssErrorText(e));
      return result;
    }

    let rule: string = source.ruleArticles.trim();
    if (rule.startsWith('-')) {
      result.reversed = true;
      rule = rule.substring(1).trim();
    }
    let elements: ESObject[] = [];
    try {
      elements = analyze.getElements(rule);
    } catch (e) {
      result.warnings.push('列表规则求值失败: ' + rssErrorText(e));
      return result;
    }
    if (elements.length === 0) {
      result.warnings.push('列表规则未匹配到条目: ' + rule);
      return result;
    }

    // 下一页：`PAGE` 表示"页码由调用方叠加"，上游就是返回 sortUrl 本身
    const nextRule: string = source.ruleNextPage.trim();
    if (nextRule.length > 0) {
      if (nextRule.toUpperCase() === 'PAGE') {
        result.nextUrl = input.sortUrl;
      } else {
        let raw: string = '';
        try {
          raw = analyze.getString(nextRule).trim();
        } catch (e) {
          result.warnings.push('下一页规则求值失败: ' + rssErrorText(e));
        }
        result.nextUrl = raw.length > 0 ? RssParser.resolveUrl(input.sortUrl, raw) : '';
      }
    }

    const nowMs: number = input.nowMs > 0 ? input.nowMs : Date.now();
    for (let i = 0; i < elements.length; i++) {
      const item: RssFeedItem | null =
        RssParser.readRuleItem(analyze, elements[i], source, input, i, nowMs, result);
      if (item !== null) {
        result.items.push(item);
      }
    }
    if (result.reversed) {
      result.items.reverse();
    }
    return result;
  }

  /** 单个规则条目 → RssFeedItem（逐字段独立求值，一个字段炸不毁整条） */
  private static readRuleItem(analyze: AnalyzeRule, element: ESObject, source: RssSource,
    input: RssParseInput, index: number, nowMs: number,
    result: RssParseResult): RssFeedItem | null {
    const item = new RssFeedItem();
    item.index = index;
    item.title = RssParser.pickString(analyze, source.ruleTitle, element, result);
    item.pubDate = RssParser.pickString(analyze, source.rulePubDate, element, result);
    item.pubMillis = RssDateParser.parseToMillis(item.pubDate, nowMs);
    item.description = RssParser.pickString(analyze, source.ruleDescription, element, result);
    item.image = RssParser.resolveUrl(input.sortUrl,
      RssParser.pickString(analyze, source.ruleImage, element, result));
    item.author = RssParser.pickString(analyze, input.authorRule, element, result);
    const rawLink: string = RssParser.pickString(analyze, source.ruleLink, element, result);
    // 链接按**源地址**补全（上游 NetworkUtils.getAbsoluteURL(sourceUrl, link)），不是按列表页
    item.link = RssParser.resolveUrl(source.sourceUrl.length > 0 ? source.sourceUrl : input.sortUrl,
      rawLink);
    if (item.title.length === 0 && item.link.length === 0) {
      result.warnings.push(`第 ${index + 1} 条规则条目无标题也无链接，已丢弃`);
      return null;
    }
    return item;
  }

  /** 单字段求值；规则为空直接 ''（不给 AnalyzeRule 白跑一遍） */
  /**
   * 上游 AnalyzeRule.splitSourceRule：把一条字段规则按 `||` 拆成多条，
   * 依次求值、取第一个非空结果（站点改版后旧规则失效、新规则兜底）。
   *
   * 拆的时候必须跳过 JS 段里的 `||` —— 书源的 `<js>...</js>` 和 `@js:`
   * 里 `||` 是 JS 逻辑或，不是规则分隔符（上游用 JS_PATTERN 先定位再分段）。
   */
  private static splitSourceRules(rule: string): string[] {
    if (rule.length === 0) {
      return [];
    }
    const out: string[] = [];
    let start: number = 0;
    let i: number = 0;
    let inBlock: boolean = false;
    let inPrefix: boolean = false;
    while (i < rule.length) {
      if (rule.startsWith('<js>', i)) {
        inBlock = true;
        i += 4;
        continue;
      }
      if (inBlock && rule.startsWith('</js>', i)) {
        inBlock = false;
        i += 5;
        continue;
      }
      if (!inBlock && rule.startsWith('@js:', i)) {
        inPrefix = true;
        i += 4;
        continue;
      }
      if (inPrefix && rule.charAt(i) === '@' && !rule.startsWith('@js:', i)) {
        inPrefix = false;
      }
      if (!inBlock && !inPrefix && rule.startsWith('||', i)) {
        const part: string = rule.substring(start, i).trim();
        if (part.length > 0) {
          out.push(part);
        }
        start = i + 2;
        i += 2;
        continue;
      }
      i += 1;
    }
    const tail: string = rule.substring(start).trim();
    if (tail.length > 0) {
      out.push(tail);
    }
    return out;
  }

  private static pickString(analyze: AnalyzeRule, rule: string, element: ESObject,
    result: RssParseResult): string {
    const rules: string[] = RssParser.splitSourceRules(rule.trim());
    if (rules.length === 0) {
      return '';
    }
    for (let i = 0; i < rules.length; i++) {
      const one: string = rules[i];
      try {
        const value: string = analyze.getString(one, element).trim();
        if (value.length > 0) {
          return value;
        }
      } catch (e) {
        result.warnings.push(`规则(${one})求值失败: ` + rssErrorText(e));
      }
    }
    return '';
  }

  // ── 结果 → 实体 ──

  /** 批量转 RssArticle（origin / sort 由调用方给；order 用列表序） */
  static itemsToArticles(items: RssFeedItem[], origin: string, sortName: string): RssArticle[] {
    const out: RssArticle[] = [];
    for (let i = 0; i < items.length; i++) {
      out.push(RssParser.itemToArticle(items[i], origin, sortName, i));
    }
    return out;
  }

  /**
   * 单条转实体。
   * · 标题为空时用链接兜底（否则列表里是一条不可点的空白项）
   * · author 写进 variable（实体没有这一列，见文件头差异 3）
   */
  static itemToArticle(item: RssFeedItem, origin: string, sortName: string,
    order: number): RssArticle {
    const article = new RssArticle();
    article.origin = origin;
    article.sort = sortName;
    article.link = item.link;
    article.title = item.title.length > 0 ? item.title : item.link;
    article.pubDate = item.pubDate;
    article.description = item.description;
    article.content = item.content;
    article.image = item.image;
    article.order = order;
    article.read = false;
    if (item.author.length > 0) {
      article.putVariable('author', item.author);
    }
    return article;
  }

  // ── 通用小工具（解析层与正文提取层共用） ──

  /** 按本地名找**全部**后代元素（大小写不敏感、忽略命名空间前缀） */
  static findAll(root: HtmlNode, names: string[]): HtmlNode[] {
    const out: HtmlNode[] = [];
    RssParser.collect(root, names, out);
    return out;
  }

  /** 把 findAll 的可变参数形式做得顺手些：findAll(root, 'item', 'entry') */
  private static collect(root: HtmlNode, names: string[], out: HtmlNode[]): void {
    const kids: HtmlNode[] = root.childNodes();
    for (let i = 0; i < kids.length; i++) {
      const node: HtmlNode = kids[i];
      if (!node.isElement()) {
        continue;
      }
      const name: string = localName(node.tagName);
      for (let j = 0; j < names.length; j++) {
        if (names[j] === name) {
          out.push(node);
          break;
        }
      }
      RssParser.collect(node, names, out);
    }
  }

  /** 直接子元素里第一个本地名命中的节点 */
  static childElement(node: HtmlNode, names: string[]): HtmlNode | null {
    const kids: HtmlNode[] = node.childNodes();
    for (let i = 0; i < kids.length; i++) {
      const el: HtmlNode = kids[i];
      if (!el.isElement()) {
        continue;
      }
      const name: string = localName(el.tagName);
      for (let j = 0; j < names.length; j++) {
        if (names[j] === name) {
          return el;
        }
      }
    }
    return null;
  }

  /** 直接子元素里所有命中本地名的节点 */
  static childElements(node: HtmlNode, name: string): HtmlNode[] {
    const out: HtmlNode[] = [];
    const kids: HtmlNode[] = node.childNodes();
    for (let i = 0; i < kids.length; i++) {
      const el: HtmlNode = kids[i];
      if (el.isElement() && localName(el.tagName) === name) {
        out.push(el);
      }
    }
    return out;
  }

  /**
   * 元素内**原文**文本（拼接 TEXT/CDATA/DATA 子节点的 content，不做空白折叠）。
   * 不能用 `HtmlNode.text()`：它会把 `<pre>` 里的换行折成空格 —— RSS 的
   * description / content:encoded 里恰好经常是整段 HTML，折叠后正文就没段落了。
   */
  static elementText(node: HtmlNode | null): string {
    if (node === null) {
      return '';
    }
    const parts: string[] = [];
    RssParser.collectRawText(node, parts);
    return parts.join('');
  }

  private static collectRawText(node: HtmlNode, out: string[]): void {
    const kids: HtmlNode[] = node.childNodes();
    for (let i = 0; i < kids.length; i++) {
      const kid: HtmlNode = kids[i];
      if (kid.type === HtmlNodeType.TEXT || kid.type === HtmlNodeType.CDATA
        || kid.type === HtmlNodeType.DATA) {
        out.push(kid.content);
      } else if (kid.isElement()) {
        RssParser.collectRawText(kid, out);
      }
    }
  }

  /** 多个候选标签里第一个非空原文（RSS/Atom 字段名各家不一，按优先级试） */
  private static childText(node: HtmlNode, names: string[]): string {
    const kids: HtmlNode[] = node.childNodes();
    for (let n = 0; n < names.length; n++) {
      for (let i = 0; i < kids.length; i++) {
        const el: HtmlNode = kids[i];
        if (!el.isElement() || localName(el.tagName) !== names[n]) {
          continue;
        }
        const text: string = RssParser.elementText(el).trim();
        if (text.length > 0) {
          return text;
        }
      }
    }
    return '';
  }

  /** 取第一个 `<img src>`（RssParserDefault.getImageUrl 的等价物，支持单/双/无引号） */
  static firstImageUrl(html: string): string {
    if (html.length === 0) {
      return '';
    }
    const re: RegExp = /<img\b[^>]*?\ssrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i;
    const m: RegExpExecArray | null = re.exec(html);
    if (m === null) {
      return '';
    }
    if (m[1] !== undefined && m[1].length > 0) {
      return m[1].trim();
    }
    if (m[2] !== undefined && m[2].length > 0) {
      return m[2].trim();
    }
    if (m[3] !== undefined) {
      return m[3].trim();
    }
    return '';
  }

  /** 相对地址补全（空输入返回 ''；绝对地址原样返回） */
  static resolveUrl(base: string, raw: string): string {
    const src: string = raw.trim();
    if (src.length === 0) {
      return '';
    }
    if (base.length === 0) {
      return src;
    }
    return HtmlNode.resolveUrl(base, src);
  }
}