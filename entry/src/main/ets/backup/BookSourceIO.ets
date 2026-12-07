/**
 * 迁移自 legado:
 *   help/storage/Backup.kt            —— writeListToJson(appDb.bookSourceDao.all, "bookSource.json", …)
 *   help/storage/Restore.kt           —— fileToListT<BookSource>(path, "bookSource.json") + 逐条 insert
 *   ui/book/source/SourceEditActivity 等处的「导入书源」逻辑（GSON 解析 + bookSourceUrl 去重判断）
 *
 * 差异（本文件 = legado 侧「书源 ⇄ JSON」这一层的 ArkTS 落地方案）：
 *   · Kotlin 用 GSON 反射 + @SerializedName 完成序列化；ArkTS 无反射 → 这里逐字段显式读写，
 *     **键名与 legado 的 bookSource.json 完全一致**，所以两边文件可以互导：
 *     bookSourceUrl / bookSourceName / bookSourceGroup / bookSourceType / bookUrlPattern /
 *     customOrder / enabled / enabledExplore / enabledCookieJar / header / loginUrl / loginUi /
 *     loginCheckJs / coverDecodeJs / jsLib / concurrentRate / bookSourceComment / variableComment /
 *     lastUpdateTime / respondTime / weight / exploreUrl / exploreScreen / searchUrl /
 *     eventListener / customButton / homepageModules + 六个嵌套规则对象
 *   · 嵌套规则（ruleSearch/ruleExplore/ruleBookInfo/ruleToc/ruleContent/ruleReview）在 bookSource.json 里是
 *     **JSON 对象**，在 relationalStore 列里是 **JSON 字符串**。两种形态这里都收（pickRuleObject）。
 *   · 容错：GSON 一条脏数据抛异常会让整批导入失败；本文件逐条 try/catch，
 *     坏条目进 BookSourceParseResult.failures，好条目照常返回（单条失败不影响其他）。
 *   · 去重合并：legado 侧只有「insert or replace」（= 覆盖）。这里显式定义三种模式：
 *     OVERWRITE（覆盖）/ SKIP（跳过）/ DUPLICATE（新建副本）。
 *     DUPLICATE 会改 bookSourceUrl —— url 是主键，不改就撞，等于覆盖。
 *   · 所有导出结构都带 version 字段（见 BookSourceExportFile），便于日后格式迁移。
 */
import {
  BookSource, SearchRule, ExploreRule, BookInfoRule, TocRule, ContentRule, ReviewRule,
  createSearchRule, createExploreRule, createBookInfoRule, createTocRule, createContentRule, createReviewRule,
  BOOK_SOURCE_TYPE_TEXT, DEFAULT_RESPOND_TIME
} from '../core/BookSource';
import { JsonUtils } from '../utils/JsonUtils';
import { FileUtils } from '../utils/FileUtils';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { HttpClient, StrResponse } from '../net/HttpClient';

// ─────────────────────────── 常量 ───────────────────────────

/** 书源 JSON 文件格式版本。legado 的 bookSource.json 是裸数组，这里也用裸数组（互导），版本号放包装格式里 */
export const BOOK_SOURCE_IO_VERSION: number = 1;

/** 「新建副本」时给 url 追加的分隔符，保证与原 url 不相等 */
export const BOOK_SOURCE_COPY_URL_SEP: string = '#legado-copy-';

/** 「新建副本」时给名称追加的后缀 */
export const BOOK_SOURCE_COPY_NAME_SUFFIX: string = '(副本)';

/** 导出文件的默认编码 */
export const BOOK_SOURCE_IO_CHARSET: string = 'utf-8';

// ─────────────────────────── 小工具 ───────────────────────────

/** 取错误文本；非 Error（抛字符串/对象）时给兜底文案 */
function errorText(e: ESObject): string {
  if (e instanceof Error) {
    return e.message;
  }
  const text: string = JsonUtils.toStringValue(e, '');
  return text.length > 0 ? text : '未知解析错误';
}

/**
 * 取嵌套规则对象。三种输入都支持：
 *   · 已是对象               → 直接用
 *   · 是 JSON 字符串（入库形态）→ 解析
 *   · 缺失 / 空串 / 脏 JSON   → null（调用方按「全部字段为 ''」处理）
 */
function pickRuleObject(obj: Record<string, ESObject>, key: string): Record<string, ESObject> | null {
  const raw: ESObject = obj[key];
  if (JsonUtils.isPlainObject(raw)) {
    return raw as Record<string, ESObject>;
  }
  if (typeof raw === 'string') {
    const text: string = (raw as string).trim();
    if (text.length === 0) {
      return null;
    }
    return JsonUtils.parseObject(text);
  }
  return null;
}

/** 从规则对象里读一个字符串字段；对象为 null 时给 '' */
function readRuleStr(rule: Record<string, ESObject> | null, key: string): string {
  return rule === null ? '' : JsonUtils.getString(rule, key, '');
}

/** 关键字是否是「复合规则」而不是干净关键字（对齐 BookSource.getCheckKeyword 的判定） */
function isCompositeKeyword(keyword: string): boolean {
  return keyword.includes('http') || keyword.includes('::')
    || keyword.includes('++') || keyword.includes('--');
}

// ─────────────────────────── 规则 ⇄ JSON 对象 ───────────────────────────

function searchRuleToObject(r: SearchRule): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'checkKeyWord': r.checkKeyWord,
    'bookList': r.bookList,
    'name': r.name,
    'author': r.author,
    'intro': r.intro,
    'kind': r.kind,
    'lastChapter': r.lastChapter,
    'updateTime': r.updateTime,
    'bookUrl': r.bookUrl,
    'coverUrl': r.coverUrl,
    'wordCount': r.wordCount
  };
  return out;
}

function searchRuleFromObject(o: Record<string, ESObject> | null): SearchRule {
  const r: SearchRule = createSearchRule();
  r.checkKeyWord = readRuleStr(o, 'checkKeyWord');
  r.bookList = readRuleStr(o, 'bookList');
  r.name = readRuleStr(o, 'name');
  r.author = readRuleStr(o, 'author');
  r.intro = readRuleStr(o, 'intro');
  r.kind = readRuleStr(o, 'kind');
  r.lastChapter = readRuleStr(o, 'lastChapter');
  r.updateTime = readRuleStr(o, 'updateTime');
  r.bookUrl = readRuleStr(o, 'bookUrl');
  r.coverUrl = readRuleStr(o, 'coverUrl');
  r.wordCount = readRuleStr(o, 'wordCount');
  return r;
}

function exploreRuleToObject(r: ExploreRule): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'bookList': r.bookList,
    'name': r.name,
    'author': r.author,
    'intro': r.intro,
    'kind': r.kind,
    'lastChapter': r.lastChapter,
    'updateTime': r.updateTime,
    'bookUrl': r.bookUrl,
    'coverUrl': r.coverUrl,
    'wordCount': r.wordCount,
    'pageParam': r.pageParam
  };
  return out;
}

function exploreRuleFromObject(o: Record<string, ESObject> | null): ExploreRule {
  const r: ExploreRule = createExploreRule();
  r.bookList = readRuleStr(o, 'bookList');
  r.name = readRuleStr(o, 'name');
  r.author = readRuleStr(o, 'author');
  r.intro = readRuleStr(o, 'intro');
  r.kind = readRuleStr(o, 'kind');
  r.lastChapter = readRuleStr(o, 'lastChapter');
  r.updateTime = readRuleStr(o, 'updateTime');
  r.bookUrl = readRuleStr(o, 'bookUrl');
  r.coverUrl = readRuleStr(o, 'coverUrl');
  r.wordCount = readRuleStr(o, 'wordCount');
  r.pageParam = readRuleStr(o, 'pageParam');
  return r;
}

function bookInfoRuleToObject(r: BookInfoRule): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'init': r.init,
    'name': r.name,
    'author': r.author,
    'intro': r.intro,
    'kind': r.kind,
    'lastChapter': r.lastChapter,
    'updateTime': r.updateTime,
    'coverUrl': r.coverUrl,
    'tocUrl': r.tocUrl,
    'wordCount': r.wordCount,
    'canReName': r.canReName,
    'downloadUrls': r.downloadUrls,
    'relatedBooks': r.relatedBooks
  };
  return out;
}

function bookInfoRuleFromObject(o: Record<string, ESObject> | null): BookInfoRule {
  const r: BookInfoRule = createBookInfoRule();
  r.init = readRuleStr(o, 'init');
  r.name = readRuleStr(o, 'name');
  r.author = readRuleStr(o, 'author');
  r.intro = readRuleStr(o, 'intro');
  r.kind = readRuleStr(o, 'kind');
  r.lastChapter = readRuleStr(o, 'lastChapter');
  r.updateTime = readRuleStr(o, 'updateTime');
  r.coverUrl = readRuleStr(o, 'coverUrl');
  r.tocUrl = readRuleStr(o, 'tocUrl');
  r.wordCount = readRuleStr(o, 'wordCount');
  r.canReName = readRuleStr(o, 'canReName');
  r.downloadUrls = readRuleStr(o, 'downloadUrls');
  r.relatedBooks = readRuleStr(o, 'relatedBooks');
  return r;
}

function tocRuleToObject(r: TocRule): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'preUpdateJs': r.preUpdateJs,
    'chapterList': r.chapterList,
    'chapterName': r.chapterName,
    'chapterUrl': r.chapterUrl,
    'formatJs': r.formatJs,
    'isVolume': r.isVolume,
    'isVip': r.isVip,
    'isPay': r.isPay,
    'updateTime': r.updateTime,
    'nextTocUrl': r.nextTocUrl
  };
  return out;
}

function tocRuleFromObject(o: Record<string, ESObject> | null): TocRule {
  const r: TocRule = createTocRule();
  r.preUpdateJs = readRuleStr(o, 'preUpdateJs');
  r.chapterList = readRuleStr(o, 'chapterList');
  r.chapterName = readRuleStr(o, 'chapterName');
  r.chapterUrl = readRuleStr(o, 'chapterUrl');
  r.formatJs = readRuleStr(o, 'formatJs');
  r.isVolume = readRuleStr(o, 'isVolume');
  r.isVip = readRuleStr(o, 'isVip');
  r.isPay = readRuleStr(o, 'isPay');
  r.updateTime = readRuleStr(o, 'updateTime');
  r.nextTocUrl = readRuleStr(o, 'nextTocUrl');
  return r;
}

function contentRuleToObject(r: ContentRule): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'content': r.content,
    'subContent': r.subContent,
    'title': r.title,
    'nextContentUrl': r.nextContentUrl,
    'webJs': r.webJs,
    'sourceRegex': r.sourceRegex,
    'replaceRegex': r.replaceRegex,
    'imageStyle': r.imageStyle,
    'imageDecode': r.imageDecode,
    'payAction': r.payAction,
    'callBackJs': r.callBackJs
  };
  return out;
}

function contentRuleFromObject(o: Record<string, ESObject> | null): ContentRule {
  const r: ContentRule = createContentRule();
  r.content = readRuleStr(o, 'content');
  r.subContent = readRuleStr(o, 'subContent');
  r.title = readRuleStr(o, 'title');
  r.nextContentUrl = readRuleStr(o, 'nextContentUrl');
  r.webJs = readRuleStr(o, 'webJs');
  r.sourceRegex = readRuleStr(o, 'sourceRegex');
  r.replaceRegex = readRuleStr(o, 'replaceRegex');
  r.imageStyle = readRuleStr(o, 'imageStyle');
  r.imageDecode = readRuleStr(o, 'imageDecode');
  r.payAction = readRuleStr(o, 'payAction');
  r.callBackJs = readRuleStr(o, 'callBackJs');
  return r;
}

function reviewRuleToObject(r: ReviewRule): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'reviewUrl': r.reviewUrl,
    'avatarRule': r.avatarRule,
    'contentRule': r.contentRule,
    'postTimeRule': r.postTimeRule,
    'reviewQuoteUrl': r.reviewQuoteUrl,
    'voteUpUrl': r.voteUpUrl,
    'voteDownUrl': r.voteDownUrl,
    'postReviewUrl': r.postReviewUrl,
    'postQuoteUrl': r.postQuoteUrl,
    'deleteUrl': r.deleteUrl
  };
  return out;
}

function reviewRuleFromObject(o: Record<string, ESObject> | null): ReviewRule {
  const r: ReviewRule = createReviewRule();
  r.reviewUrl = readRuleStr(o, 'reviewUrl');
  r.avatarRule = readRuleStr(o, 'avatarRule');
  r.contentRule = readRuleStr(o, 'contentRule');
  r.postTimeRule = readRuleStr(o, 'postTimeRule');
  r.reviewQuoteUrl = readRuleStr(o, 'reviewQuoteUrl');
  r.voteUpUrl = readRuleStr(o, 'voteUpUrl');
  r.voteDownUrl = readRuleStr(o, 'voteDownUrl');
  r.postReviewUrl = readRuleStr(o, 'postReviewUrl');
  r.postQuoteUrl = readRuleStr(o, 'postQuoteUrl');
  r.deleteUrl = readRuleStr(o, 'deleteUrl');
  return r;
}

// ─────────────────────────── 书源 ⇄ JSON 对象 ───────────────────────────

/**
 * BookSource → 与 legado bookSource.json 同构的 JSON 对象（全部规则字段一个不少）。
 */
export function bookSourceToObject(src: BookSource): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'bookSourceUrl': src.bookSourceUrl,
    'bookSourceName': src.bookSourceName,
    'bookSourceGroup': src.bookSourceGroup,
    'bookSourceType': src.bookSourceType,
    'bookUrlPattern': src.bookUrlPattern,
    'customOrder': src.customOrder,
    'enabled': src.enabled,
    'enabledExplore': src.enabledExplore,
    // BaseSource 字段
    'concurrentRate': src.concurrentRate,
    'header': src.header,
    'loginUrl': src.loginUrl,
    'loginUi': src.loginUi,
    'enabledCookieJar': src.enabledCookieJar,
    'jsLib': src.jsLib,
    // BookSource 自有字段
    'loginCheckJs': src.loginCheckJs,
    'coverDecodeJs': src.coverDecodeJs,
    'bookSourceComment': src.bookSourceComment,
    'variableComment': src.variableComment,
    'lastUpdateTime': src.lastUpdateTime,
    'respondTime': src.respondTime,
    'weight': src.weight,
    'exploreUrl': src.exploreUrl,
    'exploreScreen': src.exploreScreen,
    'searchUrl': src.searchUrl,
    'eventListener': src.eventListener,
    'customButton': src.customButton,
    'homepageModules': src.homepageModules
  };
  out['ruleSearch'] = searchRuleToObject(src.ruleSearch);
  out['ruleExplore'] = exploreRuleToObject(src.ruleExplore);
  out['ruleBookInfo'] = bookInfoRuleToObject(src.ruleBookInfo);
  out['ruleToc'] = tocRuleToObject(src.ruleToc);
  out['ruleContent'] = contentRuleToObject(src.ruleContent);
  out['ruleReview'] = reviewRuleToObject(src.ruleReview);
  return out;
}

/**
 * JSON 对象 → BookSource。缺字段一律落默认值（不抛），
 * 六个规则对象既可以是嵌套对象，也可以是 JSON 字符串。
 */
export function bookSourceFromObject(obj: Record<string, ESObject>): BookSource {
  const src = new BookSource();
  src.bookSourceUrl = JsonUtils.getString(obj, 'bookSourceUrl', '').trim();
  src.bookSourceName = JsonUtils.getString(obj, 'bookSourceName', '').trim();
  src.bookSourceGroup = JsonUtils.getString(obj, 'bookSourceGroup', '').trim();
  src.bookSourceType = JsonUtils.getInt(obj, 'bookSourceType', BOOK_SOURCE_TYPE_TEXT);
  src.bookUrlPattern = JsonUtils.getString(obj, 'bookUrlPattern', '');
  src.customOrder = JsonUtils.getInt(obj, 'customOrder', 0);
  src.enabled = JsonUtils.getBoolean(obj, 'enabled', true);
  src.enabledExplore = JsonUtils.getBoolean(obj, 'enabledExplore', true);
  src.concurrentRate = JsonUtils.getString(obj, 'concurrentRate', '');
  src.header = JsonUtils.getString(obj, 'header', '');
  src.loginUrl = JsonUtils.getString(obj, 'loginUrl', '');
  src.loginUi = JsonUtils.getString(obj, 'loginUi', '');
  src.enabledCookieJar = JsonUtils.getBoolean(obj, 'enabledCookieJar', true);
  src.jsLib = JsonUtils.getString(obj, 'jsLib', '');
  src.loginCheckJs = JsonUtils.getString(obj, 'loginCheckJs', '');
  src.coverDecodeJs = JsonUtils.getString(obj, 'coverDecodeJs', '');
  src.bookSourceComment = JsonUtils.getString(obj, 'bookSourceComment', '');
  src.variableComment = JsonUtils.getString(obj, 'variableComment', '');
  src.lastUpdateTime = JsonUtils.getInt(obj, 'lastUpdateTime', 0);
  src.respondTime = JsonUtils.getInt(obj, 'respondTime', DEFAULT_RESPOND_TIME);
  src.weight = JsonUtils.getInt(obj, 'weight', 0);
  src.exploreUrl = JsonUtils.getString(obj, 'exploreUrl', '');
  src.exploreScreen = JsonUtils.getString(obj, 'exploreScreen', '');
  src.searchUrl = JsonUtils.getString(obj, 'searchUrl', '');
  src.eventListener = JsonUtils.getBoolean(obj, 'eventListener', false);
  src.customButton = JsonUtils.getBoolean(obj, 'customButton', false);
  src.homepageModules = JsonUtils.getString(obj, 'homepageModules', '');

  src.ruleSearch = searchRuleFromObject(pickRuleObject(obj, 'ruleSearch'));
  src.ruleExplore = exploreRuleFromObject(pickRuleObject(obj, 'ruleExplore'));
  src.ruleBookInfo = bookInfoRuleFromObject(pickRuleObject(obj, 'ruleBookInfo'));
  src.ruleToc = tocRuleFromObject(pickRuleObject(obj, 'ruleToc'));
  src.ruleContent = contentRuleFromObject(pickRuleObject(obj, 'ruleContent'));
  src.ruleReview = reviewRuleFromObject(pickRuleObject(obj, 'ruleReview'));
  return src;
}

/** 单条书源 → 紧凑 JSON 字符串（与 legado bookSource.json 里的一个元素同构） */
export function bookSourceToJson(src: BookSource): string {
  return JsonUtils.stringify(bookSourceToObject(src));
}

/** 单条书源 JSON（对象或字符串形式）→ BookSource */
export function bookSourceFromJson(json: string): BookSource {
  const obj = JsonUtils.parseObject(json);
  if (obj === null) {
    return new BookSource();
  }
  return bookSourceFromObject(obj);
}

/**
 * 深拷贝一条书源。走「对象 → 重建」而不是字段逐个抄：
 * BookSource 里带六个规则对象，手抄漏一个字段就是无声 bug；这条路径顺带把
 * 序列化/反序列化也测了一遍。
 */
export function copyBookSource(src: BookSource): BookSource {
  const copy = bookSourceFromObject(bookSourceToObject(src));
  // 同名同 url 的「纯拷贝」——不用于入库，入库请用 newCopy 系列
  return copy;
}

// ─────────────────────────── 解析（容错） ───────────────────────────

/** 单条书源解析失败记录 */
export interface BookSourceParseFailure {
  /** 在输入数组里的下标（单对象输入恒为 0） */
  index: number;
  /** 尽力取到的书源名，便于 UI 展示 */
  name: string;
  /** 失败原因（中文，可直接展示） */
  message: string;
}

/** 批量解析结果 */
export interface BookSourceParseResult {
  /** 解析成功的书源（顺序与输入一致） */
  sources: BookSource[];
  /** 解析失败的条目 */
  failures: BookSourceParseFailure[];
  /** 输入里的条目总数（成功 + 失败） */
  total: number;
}

/** 空结果 */
function emptyParseResult(): BookSourceParseResult {
  const r: BookSourceParseResult = { sources: [], failures: [], total: 0 };
  return r;
}

/**
 * 去不可见前缀：BOM（U+FEFF）、零宽空格/连接符（U+200B~U+200D、U+2060）。
 *
 * 有些编辑器（Windows 记事本存 UTF-8 BOM、网页复制）会在文件头或行首带这些字符，
 * JSON.parse 一律报「Unexpected token」——用户看着文件没问题，实际第一个字符就不是 `[`。
 */
function stripInvisible(text: string): string {
  let src: string = text;
  while (src.length > 0) {
    const c: number = src.charCodeAt(0);
    if (c === 0xFEFF || c === 0x200B || c === 0x200C || c === 0x200D || c === 0x2060) {
      src = src.substring(1);
      continue;
    }
    break;
  }
  return src.replace(/\uFEFF/g, '');
}

/**
 * 宽松清洗：去掉注释与尾逗号（**字符串内部不动**）。
 *
 * 只作为「严格解析失败」后的兜底，正常 JSON 不会被它改写 —— 书源里到处是
 * `https://`，粗暴地按 `//` 切会把 URL 全毁掉，所以这里逐字符扫描并跟踪字符串状态。
 * 尾逗号（`{...,}` / `[...,]`）是手改 JSON 最常见的错，JS 认、JSON.parse 不认。
 */
export function stripJsonNoise(text: string): string {
  const out: string[] = [];
  let i: number = 0;
  let inStr: boolean = false;
  let escaped: boolean = false;
  while (i < text.length) {
    const ch: string = text.charAt(i);
    if (inStr) {
      out.push(ch);
      if (escaped) {
        escaped = false;
      } else if (ch === '\\') {
        escaped = true;
      } else if (ch === '"') {
        inStr = false;
      }
      i++;
      continue;
    }
    if (ch === '"') {
      inStr = true;
      out.push(ch);
      i++;
      continue;
    }
    if (ch === '/' && i + 1 < text.length) {
      const next: string = text.charAt(i + 1);
      if (next === '/') {
        i += 2;
        while (i < text.length && text.charAt(i) !== '\n') {
          i++;
        }
        continue;
      }
      if (next === '*') {
        i += 2;
        while (i + 1 < text.length
          && !(text.charAt(i) === '*' && text.charAt(i + 1) === '/')) {
          i++;
        }
        i += 2;
        continue;
      }
    }
    if (ch === ',') {
      // 尾逗号：逗号后只跟空白就到 } 或 ] —— 丢掉逗号
      let j: number = i + 1;
      while (j < text.length) {
        const c: string = text.charAt(j);
        if (c === ' ' || c === '\t' || c === '\r' || c === '\n') {
          j++;
          continue;
        }
        break;
      }
      if (j < text.length && (text.charAt(j) === '}' || text.charAt(j) === ']')) {
        i++;
        continue;
      }
    }
    out.push(ch);
    i++;
  }
  return out.join('');
}

/**
 * 把一段文本里**并列的多个顶层 JSON 值**切开（字符串内部的括号不算）。
 *
 * 覆盖两种真实分发格式：
 *   · JSON Lines：一行一条 `{...}\n{...}\n{...}`
 *   · 紧凑拼接：`{...}{...}` 或 `[...][...]`（中间连逗号都没有）
 * 返回按顺序切出的原文片段；一个完整值都切不出来时返回空数组。
 */
export function splitTopLevelJson(text: string): string[] {
  const parts: string[] = [];
  let depth: number = 0;
  let start: number = -1;
  let inStr: boolean = false;
  let escaped: boolean = false;
  for (let i = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (inStr) {
      if (escaped) {
        escaped = false;
      } else if (ch === '\\') {
        escaped = true;
      } else if (ch === '"') {
        inStr = false;
      }
      continue;
    }
    if (ch === '"') {
      inStr = true;
      continue;
    }
    if (ch === '{' || ch === '[') {
      if (depth === 0) {
        start = i;
      }
      depth++;
      continue;
    }
    if (ch === '}' || ch === ']') {
      if (depth > 0) {
        depth--;
        if (depth === 0 && start >= 0) {
          parts.push(text.substring(start, i + 1));
          start = -1;
        }
      }
    }
  }
  return parts;
}

/** 严格解析：单个 JSON 值（数组或对象）；不是这两种形态返回 null */
function parseSingleValue(src: string): ESObject[] | null {
  const first: string = src.charAt(0);
  if (first === '[') {
    return JsonUtils.parseArray(src);
  }
  if (first === '{') {
    const obj = JsonUtils.parseObject(src);
    if (obj === null) {
      return null;
    }
    const wrapped: ESObject[] | null = findWrapperArray(obj);
    const out: ESObject[] = [];
    if (wrapped !== null) {
      for (let i = 0; i < wrapped.length; i++) {
        out.push(wrapped[i]);
      }
      return out;
    }
    out.push(obj as ESObject);
    return out;
  }
  return null;
}

/** 多值解析：JSON Lines / 拼接对象 / 拼接数组；数组片段会被摊平 */
function parseMultiValue(src: string): ESObject[] | null {
  const chunks: string[] = splitTopLevelJson(src);
  if (chunks.length === 0) {
    return null;
  }
  const out: ESObject[] = [];
  let okCount: number = 0;
  for (let i = 0; i < chunks.length; i++) {
    const value: ESObject = JsonUtils.parseValue(chunks[i]);
    if (value === null) {
      continue;
    }
    if (Array.isArray(value)) {
      const arr: ESObject[] = value as ESObject[];
      for (let j = 0; j < arr.length; j++) {
        out.push(arr[j]);
      }
      okCount++;
      continue;
    }
    if (JsonUtils.isPlainObject(value)) {
      out.push(value);
      okCount++;
    }
  }
  return okCount > 0 ? out : null;
}

/** 从顶层对象里找「装着书源的数组」字段（兼容 {bookSources:[...]} / {data:[...]} 这类包装） */
function findWrapperArray(obj: Record<string, ESObject>): ESObject[] | null {
  const names: string[] = ['bookSources', 'bookSource', 'sources', 'data', 'list'];
  for (let i = 0; i < names.length; i++) {
    const value: ESObject = obj[names[i]];
    if (Array.isArray(value)) {
      return value as ESObject[];
    }
    // 有些导出把数组再包一层字符串
    if (typeof value === 'string') {
      const arr: ESObject[] | null = JsonUtils.parseArray((value as string).trim());
      if (arr !== null) {
        return arr;
      }
    }
  }
  return null;
}

/**
 * 解析书源 JSON 文本。
 *
 * 支持这些输入形态：
 *   1. 裸数组                 `[{...}, {...}]`            ← legado bookSource.json
 *   2. 单个书源对象           `{...}`
 *   3. 包装对象 + 数组字段     `{"bookSources": [...]}` / `{"data": "[{...}]"}`
 *   4. 带 version 的导出文件   `{"version": 1, "bookSources": [...]}`（见 exportSourcesFileJson）
 *   5. **紧凑型**（本次补）：
 *      · 单行压缩 JSON（任意空白位置都能缺）
 *      · JSON Lines —— 一行一条 `{...}`，没有外层数组
 *      · 直接拼接 —— `{...}{...}` / `[...][...]`
 *      · 带注释 / 尾逗号的手改文件（字符串内的 `//` 不会被误删）
 *      · 文件头带 BOM / 零宽字符
 *
 * 容错：任意一条坏数据只进 failures，不影响其他条目（对应需求「单个书源解析失败不影响其他」）。
 */
export function parseBookSources(text: string): BookSourceParseResult {
  const result = emptyParseResult();
  const src: string = stripInvisible(text === null || text === undefined ? '' : text).trim();
  if (src.length === 0) {
    const f: BookSourceParseFailure = { index: 0, name: '', message: '内容为空，没有可导入的书源' };
    result.failures.push(f);
    return result;
  }

  // 依次尝试，先严后宽：
  //   ① 严格单值（裸数组 / 单对象 / 包装对象）
  //   ② 多值（JSON Lines / 拼接）
  //   ③ 去注释/尾逗号后再来一遍 ①②
  let items: ESObject[] | null = parseSingleValue(src);
  if (items === null) {
    items = parseMultiValue(src);
  }
  if (items === null) {
    const cleaned: string = stripJsonNoise(src).trim();
    if (cleaned.length > 0 && cleaned !== src) {
      items = parseSingleValue(cleaned);
      if (items === null) {
        items = parseMultiValue(cleaned);
      }
    }
  }
  if (items === null) {
    // 文件前面带说明文字 / 包在代码块里：抠最外层 JSON 再试一次
    const payload: string = extractJsonPayload(src);
    if (payload.length > 0 && payload !== src) {
      items = parseSingleValue(payload);
      if (items === null) {
        items = parseMultiValue(payload);
      }
    }
  }
  if (items === null) {
    const first: string = src.charAt(0);
    const message: string = first === '['
      ? 'JSON 数组语法错误，无法解析（支持紧凑格式/多行 JSON）'
      : first === '{'
        ? 'JSON 对象语法错误，无法解析（支持紧凑格式/多行 JSON）'
        : '既不是 JSON 数组也不是 JSON 对象，无法识别为书源文件';
    result.failures.push({ index: 0, name: '', message: message });
    return result;
  }

  result.total = items.length;
  for (let i = 0; i < items.length; i++) {
    const item: ESObject = items[i];
    if (!JsonUtils.isPlainObject(item)) {
      const bad: BookSourceParseFailure = {
        index: i, name: '', message: `第 ${i + 1} 条不是 JSON 对象，已跳过`
      };
      result.failures.push(bad);
      continue;
    }
    const obj = item as Record<string, ESObject>;
    const name: string = JsonUtils.getString(obj, 'bookSourceName', '');
    try {
      const parsed: BookSource = bookSourceFromObject(obj);
      if (parsed.bookSourceUrl.length === 0) {
        const noUrl: BookSourceParseFailure = {
          index: i, name: name, message: `第 ${i + 1} 条缺少 bookSourceUrl（书源主键），已跳过`
        };
        result.failures.push(noUrl);
        continue;
      }
      result.sources.push(parsed);
    } catch (e) {
      const failed: BookSourceParseFailure = {
        index: i, name: name, message: `第 ${i + 1} 条解析失败：${errorText(e)}`
      };
      result.failures.push(failed);
    }
  }
  return result;
}

// ─────────────────────────── 导出 ───────────────────────────

/**
 * 书源数组 → JSON 文本。
 * pretty=false 时输出**裸数组**（= legado bookSource.json 的格式，可直接互导）；
 * 带版本号的包装格式见 exportSourcesFileJson。
 */
export function exportBookSources(sources: BookSource[], pretty: boolean): string {
  const arr: ESObject[] = [];
  for (let i = 0; i < sources.length; i++) {
    arr.push(bookSourceToObject(sources[i]) as ESObject);
  }
  return JsonUtils.stringifyPretty(arr, pretty ? 2 : 0);
}

/**
 * 书源数组 → 带 version 的包装 JSON（本项目自用格式，便于日后迁移）。
 * 结构：{ version, count, exportedAt, bookSources: [...] }
 * 注意：包装格式照样能被 parseBookSources 读回（走 findWrapperArray 分支）。
 */
export function exportSourcesFileJson(sources: BookSource[], exportedAt: number, pretty: boolean): string {
  const arr: ESObject[] = [];
  for (let i = 0; i < sources.length; i++) {
    arr.push(bookSourceToObject(sources[i]) as ESObject);
  }
  const root: Record<string, ESObject> = {
    'version': BOOK_SOURCE_IO_VERSION,
    'exportedAt': exportedAt,
    'count': sources.length,
    'bookSources': arr
  };
  return JsonUtils.stringifyPretty(root, pretty ? 2 : 0);
}

// ─────────────────────────── 文件读写 ───────────────────────────

/** 从文件导入（自动探测编码，兼容 GBK 的老书源包）；文件读不到时 failures 里带说明 */
export async function importBookSourcesFromFile(path: string): Promise<BookSourceParseResult> {
  const exist: boolean = await FileUtils.exist(path);
  if (!exist) {
    const r = emptyParseResult();
    const f: BookSourceParseFailure = { index: 0, name: '', message: `文件不存在：${path}` };
    r.failures.push(f);
    return r;
  }
  const text: string = await FileUtils.readTextAuto(path);
  if (text.length === 0) {
    const r = emptyParseResult();
    const f: BookSourceParseFailure = { index: 0, name: '', message: `文件为空或读取失败：${path}` };
    r.failures.push(f);
    return r;
  }
  return parseBookSources(text);
}

/**
 * 统一导入入口：path 既可以是本地文件路径，也可以是 http(s) URL 或一段裸 JSON 文本。
 *
 * 为什么要支持 URL：legado 书源/订阅源的分发方式就是给一个 URL（用户实测给的是
 * https://legado.aoaostar.com/sources/xxx.json）。只支持本地路径时，真机上 App 沙箱
 * 还读不到 /data/local/tmp（hdc shell 与 App uid 隔离），等于书源无法导入。
 *
 * fetcher 可注入是为了 Node 测试可断言（不必真联网）；生产传 undefined 走全局 fetch。
 */
export async function importBookSourcesFromInput(
  input: string,
  fetcher?: (url: string) => Promise<string>
): Promise<BookSourceParseResult> {
  const target: string = input.trim();
  if (target.length === 0) {
    const r = emptyParseResult();
    r.failures.push({ index: 0, name: '', message: '导入内容为空' });
    return r;
  }
  // 裸 JSON 文本：直接解析（剪贴板导入场景）
  if (target.startsWith('[') || target.startsWith('{')) {
    return parseBookSources(target);
  }
  // 网络 URL
  if (target.startsWith('http://') || target.startsWith('https://')) {
    let text: string = '';
    try {
      text = fetcher !== undefined ? await fetcher(target) : await fetchTextForImport(target);
    } catch (e) {
      const r = emptyParseResult();
      const msg: string = e instanceof Error ? e.message : String(e);
      r.failures.push({ index: 0, name: '', message: `网络导入失败：${msg}` });
      return r;
    }
    if (text.length === 0) {
      const r = emptyParseResult();
      r.failures.push({ index: 0, name: '', message: '网络书源内容为空（服务器返回 0 字节）' });
      return r;
    }
    // 分享站有时把 JSON 包在 HTML 里（<pre>、脚本变量、或夹在一堆标签中间），
    // 先把最外层的 JSON 抠出来再解析；抠不出来就带着响应特征报错，
    // 别只丢一句「内容为空」让人猜。
    const payload: string = extractJsonPayload(text);
    if (payload.length === 0) {
      const r = emptyParseResult();
      const head: string = text.substring(0, 80).replace(/\s+/g, ' ');
      r.failures.push({
        index: 0, name: '',
        message: `网络导入失败：响应里找不到 JSON（前 80 字：${head}）`
      });
      return r;
    }
    return parseBookSources(payload);
  }
  return importBookSourcesFromFile(target);
}

/**
 * 从响应体里抠出最外层 JSON。
 *
 * 书源分发渠道不止「直出 JSON」一种：
 *   · 直出数组/对象            → 原样返回
 *   · 包在 HTML 的 <pre> 里     → 抠 [ ... ] / { ... }
 *   · 包在 `window.xx = [...]` 里 → 同样靠首尾括号定位
 * 所以这里取「第一个 [ 或 {」到「最后一个 ] 或 }」，再交给 JSON.parse 判真伪
 * （parseBookSources 内部会兜住解析失败）。
 *
 * 抠不出来返回空串，调用方据此报「响应里找不到 JSON + 响应开头」。
 */
export function extractJsonPayload(text: string): string {
  const raw: string = text.trim();
  if (raw.length === 0) {
    return '';
  }
  const first: string = raw.charAt(0);
  if (first === '[' || first === '{') {
    return raw;
  }
  // 找第一个 '[' 或 '{'，谁在前用谁
  const iArr: number = raw.indexOf('[');
  const iObj: number = raw.indexOf('{');
  let start: number = -1;
  if (iArr >= 0 && iObj >= 0) {
    start = iArr < iObj ? iArr : iObj;
  } else if (iArr >= 0) {
    start = iArr;
  } else if (iObj >= 0) {
    start = iObj;
  }
  if (start < 0) {
    return '';
  }
  const openChar: string = raw.charAt(start);
  const closeChar: string = openChar === '[' ? ']' : '}';
  const end: number = raw.lastIndexOf(closeChar);
  if (end <= start) {
    return '';
  }
  return raw.substring(start, end + 1);
}

/**
 * 生产网络读取。
 *
 * 为什么要自己拼 header 而不用 `HttpClient.getText`：
 *   1. `getText` 在 `!resp.ok` 时直接返回 ''，HTTP 码与错误原因全丢，
 *      调用方只能报「内容为空」——用户完全不知道是 404、403 还是超时；
 *   2. 书源分享站（shuyuan-api 这类）对裸客户端 UA 有时会改写响应，
 *      带上浏览器 UA / Accept 更稳。
 */
export async function fetchTextForImport(url: string): Promise<string> {
  const headers: Map<string, string> = new Map<string, string>();
  headers.set('User-Agent',
    'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) ' +
    'Chrome/120.0.0.0 Mobile Safari/537.36');
  headers.set('Accept', 'application/json, text/plain, */*');
  headers.set('Accept-Language', 'zh-CN,zh;q=0.9');
  // HttpClient 内部已处理 gzip / 超时 / cookie，不另造网络栈
  const resp: StrResponse = await HttpClient.get(url, headers);
  if (!resp.ok) {
    const why: string = resp.error.length > 0 ? resp.error : (`HTTP ${resp.code}`);
    throw new Error(why);
  }
  return resp.body;
}

/** 导出裸数组到文件（原子写：先写 .tmp 再 rename） */
export async function exportBookSourcesToFile(path: string, sources: BookSource[],
  pretty: boolean): Promise<boolean> {
  const json: string = exportBookSources(sources, pretty);
  return FileUtils.writeTextAtomic(path, json, BOOK_SOURCE_IO_CHARSET);
}

/** 导出带 version 的包装格式到文件 */
export async function exportSourcesFileToFile(path: string, sources: BookSource[],
  exportedAt: number, pretty: boolean): Promise<boolean> {
  const json: string = exportSourcesFileJson(sources, exportedAt, pretty);
  return FileUtils.writeTextAtomic(path, json, BOOK_SOURCE_IO_CHARSET);
}

// ─────────────────────────── 去重合并 ───────────────────────────

/** 导入时遇到同 bookSourceUrl 的已有书源，怎么处理 */
export enum BookSourceMergeMode {
  /** 覆盖：用导入的那条整行替换库里的（等价 legado 的 insert or replace） */
  OVERWRITE = 0,
  /** 跳过：保留库里原有的，导入的那条丢弃 */
  SKIP = 1,
  /** 新建副本：改 url/名称后作为**新书源**插入，原有书源不受影响 */
  DUPLICATE = 2
}

/** 合并计划（纯数据，不碰 DB） */
export interface BookSourceMergePlan {
  mode: BookSourceMergeMode;
  /** 库里没有 → 直接新增 */
  toInsert: BookSource[];
  /** 库里有 + 覆盖模式 → 整行更新 */
  toUpdate: BookSource[];
  /** 库里有 + 跳过模式 → 丢弃 */
  toSkip: BookSource[];
  /** 库里有 + 副本模式 → 已改好 url 与名称 */
  toDuplicate: BookSource[];
  /** 导入批内自身重复（同 url 第二次出现）→ 丢弃 */
  duplicatedInBatch: BookSource[];
}

/** 合并执行结果 */
export interface BookSourceMergeResult {
  inserted: number;
  updated: number;
  skipped: number;
  duplicated: number;
  /** 与 duplicatedInBatch 对应 */
  duplicateDropped: number;
  failed: number;
}

/** 名称加副本后缀：'书源A' → '书源A(副本)'；已有后缀则追加序号 */
function makeCopyName(name: string, seq: number): string {
  if (seq <= 1) {
    return `${name}${BOOK_SOURCE_COPY_NAME_SUFFIX}`;
  }
  return `${name}${BOOK_SOURCE_COPY_NAME_SUFFIX.slice(0, -1)}${seq})`;
}

/** 生成一个库里没有、批内也没用过的副本 url */
function makeCopyUrl(baseUrl: string, taken: Set<string>): string {
  let seq: number = 1;
  let candidate: string = `${baseUrl}${BOOK_SOURCE_COPY_URL_SEP}${seq}`;
  while (taken.has(candidate)) {
    seq += 1;
    candidate = `${baseUrl}${BOOK_SOURCE_COPY_URL_SEP}${seq}`;
  }
  taken.add(candidate);
  return candidate;
}

/**
 * 生成合并计划。纯函数：不读库、不写库，调用方自己把「库里现有的书源」传进来。
 *
 * 判重只按 bookSourceUrl（legado 主键），与 BookSource.equals 一致。
 * DUPLICATE 模式必须改 url —— url 是主键，不改就是覆盖。
 */
export function planMerge(existing: BookSource[], incoming: BookSource[],
  mode: BookSourceMergeMode): BookSourceMergePlan {
  const plan: BookSourceMergePlan = {
    mode: mode, toInsert: [], toUpdate: [], toSkip: [], toDuplicate: [], duplicatedInBatch: []
  };
  // 已占用的 url：库里的 + 本批已处理的 + 已生成的副本 url
  const existingUrls = new Set<string>();
  const takenUrls = new Set<string>();
  for (let i = 0; i < existing.length; i++) {
    existingUrls.add(existing[i].bookSourceUrl);
    takenUrls.add(existing[i].bookSourceUrl);
  }
  // 已占用的名称（副本改名时避开重名）
  const takenNames = new Set<string>();
  for (let i = 0; i < existing.length; i++) {
    takenNames.add(existing[i].bookSourceName);
  }
  for (let i = 0; i < incoming.length; i++) {
    takenNames.add(incoming[i].bookSourceName);
  }
  // 本批处理过的原始 url，用于识别「导入文件自身重复」
  const batchSeen = new Set<string>();

  for (let i = 0; i < incoming.length; i++) {
    const src = incoming[i];
    const url: string = src.bookSourceUrl.trim();
    if (url.length === 0) {
      continue;
    }
    if (batchSeen.has(url)) {
      plan.duplicatedInBatch.push(src);
      continue;
    }
    batchSeen.add(url);
    if (!existingUrls.has(url)) {
      takenUrls.add(url);
      plan.toInsert.push(src);
      continue;
    }
    // 下面三种都是「库里已存在同 url」
    if (mode === BookSourceMergeMode.OVERWRITE) {
      plan.toUpdate.push(src);
    } else if (mode === BookSourceMergeMode.SKIP) {
      plan.toSkip.push(src);
    } else {
      const copy: BookSource = copyBookSource(src);
      copy.bookSourceUrl = makeCopyUrl(url, takenUrls);
      const baseName: string = src.bookSourceName.length > 0 ? src.bookSourceName : url;
      let seq: number = 1;
      let name: string = makeCopyName(baseName, seq);
      while (takenNames.has(name)) {
        seq += 1;
        name = makeCopyName(baseName, seq);
      }
      takenNames.add(name);
      copy.bookSourceName = name;
      plan.toDuplicate.push(copy);
    }
  }
  return plan;
}

/** 计划里总共要落库的条数（UI 二次确认用） */
export function planWriteCount(plan: BookSourceMergePlan): number {
  return plan.toInsert.length + plan.toUpdate.length + plan.toDuplicate.length;
}

/**
 * 把合并计划落库。
 * 事务由调用方包（DAO 不持有事务控制权，见 data/dao/BookSourceDao.ets 头注释）。
 */
export async function applyMergePlan(dao: BookSourceDao,
  plan: BookSourceMergePlan): Promise<BookSourceMergeResult> {
  const result: BookSourceMergeResult = {
    inserted: 0, updated: 0, skipped: plan.toSkip.length,
    duplicated: 0, duplicateDropped: plan.duplicatedInBatch.length, failed: 0
  };
  for (let i = 0; i < plan.toInsert.length; i++) {
    try {
      await dao.insert(plan.toInsert[i]);
      result.inserted += 1;
    } catch (e) {
      result.failed += 1;
      console.error('[BookSourceIO] insert 失败: ' + errorText(e));
    }
  }
  for (let i = 0; i < plan.toUpdate.length; i++) {
    try {
      await dao.update(plan.toUpdate[i]);
      result.updated += 1;
    } catch (e) {
      result.failed += 1;
      console.error('[BookSourceIO] update 失败: ' + errorText(e));
    }
  }
  for (let i = 0; i < plan.toDuplicate.length; i++) {
    try {
      await dao.insert(plan.toDuplicate[i]);
      result.duplicated += 1;
    } catch (e) {
      result.failed += 1;
      console.error('[BookSourceIO] duplicate insert 失败: ' + errorText(e));
    }
  }
  return result;
}

/** 一步到位：读库 → 解析文本 → 合并 → 落库（UI 只需要调这个） */
export async function importWithMerge(dao: BookSourceDao, text: string,
  mode: BookSourceMergeMode): Promise<BookSourceMergeResult> {
  const parsed: BookSourceParseResult = parseBookSources(text);
  if (parsed.sources.length === 0) {
    const empty: BookSourceMergeResult = {
      inserted: 0, updated: 0, skipped: 0, duplicated: 0,
      duplicateDropped: parsed.failures.length, failed: parsed.failures.length
    };
    return empty;
  }
  const existing: BookSource[] = await dao.all();
  const plan: BookSourceMergePlan = planMerge(existing, parsed.sources, mode);
  return applyMergePlan(dao, plan);
}

// ─────────────────────────── 搜索关键字辅助 ───────────────────────────

/**
 * 取该书的校验关键字（书源规则里的 checkKeyWord 只有在是「干净关键字」时才能用）。
 * 直接转发 BookSource.getCheckKeyword，放这里是为了让导入/体检两个模块不用各自判一遍。
 */
export function checkKeywordOf(src: BookSource, defaultKeyword: string): string {
  const kw: string = src.ruleSearch.checkKeyWord.trim();
  if (kw.length > 0 && !isCompositeKeyword(kw)) {
    return kw;
  }
  return defaultKeyword;
}
