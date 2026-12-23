/**
 * 全量备份 / 恢复 + 最小 WebDAV 客户端。
 *
 * 迁移自 legado:
 *   help/storage/Backup.kt      —— 备份目录布局与各类 json 的写出（bookshelf.json / bookGroup.json /
 *                                  bookSource.json / replaceRule.json …）
 *   help/storage/Restore.kt     —— 读回各 json 并逐表 insert（fileToListT + 逐条容错）
 *   help/storage/BackupConfig.kt—— 备份项开关（dbIgnoreConfig / backupIgnoreConfig）
 *   lib/webdav/*.kt             —— WebDav / WebDavFile / Authorization / WebDavException
 *
 * 差异（重要，全部是平台能力差异，不是偷懒）：
 *   · legado 备份是 **zip 里放十几个 json**；鸿蒙侧没有内置 zip 流式读写，
 *     这里改成 **单个 JSON**（{version, createdAt, bookSources, books, bookGroups, replaceRules}），
 *     结构带 version，日后加表/改字段可以按版本迁移（migrate）。
 *   · 鸿蒙**没有 WebDAV 客户端库**，OkHttp 也没有 → 直接用 @ohos.net.http 手写最小实现：
 *       PROPFIND（列目录/判存在）、MKCOL（建目录）、PUT（上传）、GET（下载）、DELETE（删除）。
 *     关键点：@ohos.net.http 的 RequestMethod 枚举只有标准方法，PROPFIND/MKCOL 必须走
 *     HttpRequestOptions.customMethod（@since 23，官方文档明确写了「实现 WebDAV 扩展协议」的用法），
 *     且请求体走 body 字段（extraData 对自定义方法不可靠）。
 *   · 认证只做 **Basic Auth**（legado 也只支持 Basic + 部分 Digest）；不支持证书信任自定义。
 *   · 备份内容：书源 + 书架 + 分组 + 替换规则（legado 还有书签/阅读记录/RSS 等，后续按版本号扩展）。
 *   · 分组没有对应 DAO（data/dao 下没有 BookGroupDao），所以「恢复分组」交给调用方落库，
 *     本文件只负责反序列化出 BookGroup[]。
 */
import { http } from '@kit.NetworkKit';
import { BookSource } from '../core/BookSource';
import { Book } from '../core/Book';
import { BookGroup } from '../core/BookGroup';
import { Bookmark } from '../core/Bookmark';
import { ReadRecord } from '../core/ReadRecord';
import { ReadRecordSession } from '../core/ReadRecordSession';
import { RssSource } from '../core/RssSource';
import { BookmarkDao } from '../data/dao/BookmarkDao';
import { ReadRecordDao, ReadRecordDetailRow } from '../data/dao/ReadRecordDao';
import { RssSourceDao } from '../data/dao/RssSourceDao';
import { rssSourceToObject, rssSourceFromObject } from './RssSourceIO';
import { ReplaceRuleRow, REPLACE_RULE_DEFAULT_TIMEOUT } from '../data/dao/ReplaceRuleDao';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { BookDao } from '../data/dao/BookDao';
import { ReplaceRuleDao } from '../data/dao/ReplaceRuleDao';
import {
  bookSourceToObject, bookSourceFromObject, planMerge, applyMergePlan,
  BookSourceMergeMode, BookSourceMergePlan, BookSourceMergeResult
} from './BookSourceIO';
import { JsonUtils } from '../utils/JsonUtils';
import { FileUtils } from '../utils/FileUtils';
import { Codec } from '../utils/Codec';

// ─────────────────────────── 常量 ───────────────────────────

/**
 * 备份格式版本。改结构必须 +1 并在 migrate 里加一条升级路径。
 *
 * v1：书源 / 书架 / 分组 / 替换规则
 * v2：+ 书签 / 阅读记录（readRecord + readRecordDetail + readRecordSession）/ RSS 订阅源 / 应用设置
 *     —— v1 文件仍可导入（缺的键按空数组处理，见 readPayload）
 */
export const BACKUP_VERSION: number = 2;

/** 备份文件里记录的程序标识，用于导入时判断「这是不是我们的备份」 */
export const BACKUP_APP_NAME: string = 'legado-harmony';

/** 备份文件默认前缀 */
export const BACKUP_FILE_PREFIX: string = 'legado-backup';

/** 备份文本编码 */
export const BACKUP_CHARSET: string = 'utf-8';

/** 默认远程目录（WebDAV 根下） */
export const BACKUP_REMOTE_DIR: string = 'legado';

/** WebDAV 请求超时（毫秒） */
export const WEBDAV_DEFAULT_CONNECT_TIMEOUT: number = 15000;
export const WEBDAV_DEFAULT_READ_TIMEOUT: number = 60000;

/** WebDAV 方法名 */
const DAV_METHOD_PROPFIND: string = 'PROPFIND';
const DAV_METHOD_MKCOL: string = 'MKCOL';

/** PROPFIND 请求体：只取需要的属性（等价 legado 里的 DIR/EXISTS 两段 XML） */
const DAV_PROPFIND_BODY: string =
  '<?xml version="1.0" encoding="utf-8"?>' +
  '<d:propfind xmlns:d="DAV:"><d:prop>' +
  '<d:displayname/><d:resourcetype/><d:getcontentlength/>' +
  '<d:getlastmodified/><d:getcontenttype/>' +
  '</d:prop></d:propfind>';

// ─────────────────────────── 快照模型 ───────────────────────────

/** 各类条数 */
/* ═══════════ v2 新增类别的序列化（逐字段搬运，禁止整对象透传） ═══════════ */

/**
 * 一条应用设置（key / value 均为字符串）。
 *
 * preferences 的实际读写由调用方负责（要 Context），本文件只负责把它们
 * 搬进备份 JSON —— 这样 BackupManager 仍然是纯数据层，可被 Node 单测覆盖。
 */
export class BackupSetting {
  key: string = '';

  value: string = '';
}

/** Bookmark → 普通对象 */
export function bookmarkToObject(m: Bookmark): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'time': m.time,
    'bookName': m.bookName,
    'bookAuthor': m.bookAuthor,
    'bookUrl': m.bookUrl,
    'chapterIndex': m.chapterIndex,
    'chapterPos': m.chapterPos,
    'chapterName': m.chapterName,
    'bookText': m.bookText,
    'content': m.content
  };
  return out;
}

/** 普通对象 → Bookmark（缺字段回落默认值，坏数据不抛） */
export function bookmarkFromObject(obj: Record<string, ESObject>): Bookmark {
  const m = new Bookmark();
  m.time = JsonUtils.getInt(obj, 'time', 0);
  m.bookName = JsonUtils.getString(obj, 'bookName', '');
  m.bookAuthor = JsonUtils.getString(obj, 'bookAuthor', '');
  m.bookUrl = JsonUtils.getString(obj, 'bookUrl', '');
  m.chapterIndex = JsonUtils.getInt(obj, 'chapterIndex', 0);
  m.chapterPos = JsonUtils.getInt(obj, 'chapterPos', 0);
  m.chapterName = JsonUtils.getString(obj, 'chapterName', '');
  m.bookText = JsonUtils.getString(obj, 'bookText', '');
  m.content = JsonUtils.getString(obj, 'content', '');
  return m;
}

/** ReadRecord（设备×书 汇总）→ 普通对象 */
export function readRecordToObject(r: ReadRecord): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'deviceId': r.deviceId,
    'bookName': r.bookName,
    'bookAuthor': r.bookAuthor,
    'readTime': r.readTime,
    'lastRead': r.lastRead
  };
  return out;
}

/** 普通对象 → ReadRecord */
export function readRecordFromObject(obj: Record<string, ESObject>): ReadRecord {
  const r = new ReadRecord();
  r.deviceId = JsonUtils.getString(obj, 'deviceId', '');
  r.bookName = JsonUtils.getString(obj, 'bookName', '');
  r.bookAuthor = JsonUtils.getString(obj, 'bookAuthor', '');
  r.readTime = JsonUtils.getInt(obj, 'readTime', 0);
  r.lastRead = JsonUtils.getInt(obj, 'lastRead', 0);
  return r;
}

/** readRecordDetail（天粒度）→ 普通对象 */
export function readRecordDetailToObject(d: ReadRecordDetailRow): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'deviceId': d.deviceId,
    'bookName': d.bookName,
    'bookAuthor': d.bookAuthor,
    'date': d.date,
    'readTime': d.readTime,
    'readWords': d.readWords,
    'firstReadTime': d.firstReadTime,
    'lastReadTime': d.lastReadTime
  };
  return out;
}

/** 普通对象 → ReadRecordDetailRow */
export function readRecordDetailFromObject(obj: Record<string, ESObject>): ReadRecordDetailRow {
  const d = new ReadRecordDetailRow();
  d.deviceId = JsonUtils.getString(obj, 'deviceId', '');
  d.bookName = JsonUtils.getString(obj, 'bookName', '');
  d.bookAuthor = JsonUtils.getString(obj, 'bookAuthor', '');
  d.date = JsonUtils.getString(obj, 'date', '');
  d.readTime = JsonUtils.getInt(obj, 'readTime', 0);
  d.readWords = JsonUtils.getInt(obj, 'readWords', 0);
  d.firstReadTime = JsonUtils.getInt(obj, 'firstReadTime', 0);
  d.lastReadTime = JsonUtils.getInt(obj, 'lastReadTime', 0);
  return d;
}

/** readRecordSession（时段明细）→ 普通对象。id 也带上：同设备回放时可原样还原 */
export function readRecordSessionToObject(s: ReadRecordSession): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'id': s.id,
    'deviceId': s.deviceId,
    'bookName': s.bookName,
    'bookAuthor': s.bookAuthor,
    'bookUrl': s.bookUrl,
    'startTime': s.startTime,
    'endTime': s.endTime,
    'words': s.words
  };
  return out;
}

/** 普通对象 → ReadRecordSession */
export function readRecordSessionFromObject(obj: Record<string, ESObject>): ReadRecordSession {
  const s = new ReadRecordSession();
  s.id = JsonUtils.getInt(obj, 'id', 0);
  s.deviceId = JsonUtils.getString(obj, 'deviceId', '');
  s.bookName = JsonUtils.getString(obj, 'bookName', '');
  s.bookAuthor = JsonUtils.getString(obj, 'bookAuthor', '');
  s.bookUrl = JsonUtils.getString(obj, 'bookUrl', '');
  s.startTime = JsonUtils.getInt(obj, 'startTime', 0);
  s.endTime = JsonUtils.getInt(obj, 'endTime', 0);
  s.words = JsonUtils.getInt(obj, 'words', 0);
  return s;
}

/** 一条设置 → 普通对象 */
export function settingToObject(s: BackupSetting): Record<string, ESObject> {
  const out: Record<string, ESObject> = { 'key': s.key, 'value': s.value };
  return out;
}

/** 普通对象 → 一条设置（key 为空直接丢弃，返回 null） */
export function settingFromObject(obj: Record<string, ESObject>): BackupSetting | null {
  const key: string = JsonUtils.getString(obj, 'key', '');
  if (key.length === 0) {
    return null;
  }
  const s = new BackupSetting();
  s.key = key;
  s.value = JsonUtils.getString(obj, 'value', '');
  return s;
}

export interface BackupCounts {
  bookSources: number;
  books: number;
  bookGroups: number;
  replaceRules: number;
  /* ── v2 新增 ── */
  bookmarks: number;
  readRecords: number;
  readRecordDetails: number;
  readRecordSessions: number;
  rssSources: number;
  settings: number;
}

/**
 * 一次全量备份的内存形态。
 * 用 class 而不是 interface：它要能带 version 默认值并被反复构造。
 */
export class BackupSnapshot {
  /** 格式版本 */
  version: number = BACKUP_VERSION;

  /** 备份时间（毫秒） */
  createdAt: number = 0;

  /** 书源 */
  bookSources: BookSource[] = [];

  /** 书架（含本地书） */
  books: Book[] = [];

  /** 书架分组 */
  bookGroups: BookGroup[] = [];

  /** 替换净化规则 */
  replaceRules: ReplaceRuleRow[] = [];

  /* ── v2 新增字段。旧 v1 文件导入时保持空数组，不报错 ── */

  /** 书签 */
  bookmarks: Bookmark[] = [];

  /** 阅读记录：设备 × 书 汇总（readRecord 表） */
  readRecords: ReadRecord[] = [];

  /** 阅读记录：天粒度（readRecordDetail 表，阅读统计页依赖） */
  readRecordDetails: ReadRecordDetailRow[] = [];

  /** 阅读记录：时段明细（readRecordSession 表） */
  readRecordSessions: ReadRecordSession[] = [];

  /** RSS 订阅源 */
  rssSources: RssSource[] = [];

  /** 应用设置（key/value） */
  settings: BackupSetting[] = [];

  /** 各类条数 */
  counts(): BackupCounts {
    const c: BackupCounts = {
      bookSources: this.bookSources.length,
      books: this.books.length,
      bookGroups: this.bookGroups.length,
      replaceRules: this.replaceRules.length,
      bookmarks: this.bookmarks.length,
      readRecords: this.readRecords.length,
      readRecordDetails: this.readRecordDetails.length,
      readRecordSessions: this.readRecordSessions.length,
      rssSources: this.rssSources.length,
      settings: this.settings.length
    };
    return c;
  }

  /** 十类全空 */
  isEmpty(): boolean {
    return this.totalCount() === 0;
  }

  /** 总条数（阅读记录三表分开计数：它们本来就是三张表） */
  totalCount(): number {
    return this.bookSources.length + this.books.length
      + this.bookGroups.length + this.replaceRules.length
      + this.bookmarks.length + this.readRecords.length + this.readRecordDetails.length
      + this.readRecordSessions.length + this.rssSources.length + this.settings.length;
  }
}

/** 解析结果。ok=false 时 snapshot 为 null，error 是可直接展示的中文原因 */
export interface BackupParseResult {
  ok: boolean;
  snapshot: BackupSnapshot | null;
  /** 备份文件里声明的版本；解析不到为 0 */
  version: number;
  error: string;
  /** 解析时跳过/无法转换的条目数（目前 Legado ZIP 使用；0/未定义表示无跳过） */
  skippedItems?: number;
}

/** 空解析结果 */
function failedParse(message: string, version: number): BackupParseResult {
  const r: BackupParseResult = { ok: false, snapshot: null, version: version, error: message };
  return r;
}

/** 取错误文本 */
function errorText(e: ESObject): string {
  if (e instanceof Error) {
    return e.message;
  }
  const text: string = JsonUtils.toStringValue(e, '');
  return text.length > 0 ? text : '未知错误';
}

// ─────────────────────────── 书籍 ⇄ JSON（书架部分） ───────────────────────────

/**
 * Book → JSON 对象。只写**入库列**（对齐 data/db/Schema.ets 的 books 表），
 * infoHtml / tocHtml / downloadUrls 是 @Transient 运行时字段，不入备份。
 */
export function bookToObject(book: Book): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'bookUrl': book.bookUrl,
    'tocUrl': book.tocUrl,
    'origin': book.origin,
    'originName': book.originName,
    'name': book.name,
    'author': book.author,
    'kind': book.kind,
    'customTag': book.customTag,
    'seriesId': book.seriesId,
    'seriesOrder': book.seriesOrder,
    'coverUrl': book.coverUrl,
    'customCoverUrl': book.customCoverUrl,
    'intro': book.intro,
    'customIntro': book.customIntro,
    'remark': book.remark,
    'charset': book.charset,
    'type': book.type,
    'group': book.group,
    'isPrivate': book.isPrivate,
    'latestChapterTitle': book.latestChapterTitle,
    'latestChapterTime': book.latestChapterTime,
    'lastCheckTime': book.lastCheckTime,
    'lastCheckCount': book.lastCheckCount,
    'totalChapterNum': book.totalChapterNum,
    'durChapterTitle': book.durChapterTitle,
    'durChapterIndex': book.durChapterIndex,
    'durChapterPos': book.durChapterPos,
    'durChapterTime': book.durChapterTime,
    'wordCount': book.wordCount,
    'canUpdate': book.canUpdate,
    'disableReadRecord': book.disableReadRecord,
    'order': book.order,
    'originOrder': book.originOrder,
    'variable': book.variable,
    'readConfig': book.readConfig,
    'syncTime': book.syncTime,
    'listIntro': book.listIntro
  };
  return out;
}

/** JSON 对象 → Book（缺字段落默认值，不抛） */
export function bookFromObject(obj: Record<string, ESObject>): Book {
  const book = new Book();
  book.bookUrl = JsonUtils.getString(obj, 'bookUrl', '').trim();
  book.tocUrl = JsonUtils.getString(obj, 'tocUrl', '');
  book.origin = JsonUtils.getString(obj, 'origin', book.origin);
  book.originName = JsonUtils.getString(obj, 'originName', '');
  book.name = JsonUtils.getString(obj, 'name', '');
  book.author = JsonUtils.getString(obj, 'author', '');
  book.kind = JsonUtils.getString(obj, 'kind', '');
  book.customTag = JsonUtils.getString(obj, 'customTag', '');
  book.seriesId = JsonUtils.getString(obj, 'seriesId', '');
  book.seriesOrder = JsonUtils.getInt(obj, 'seriesOrder', 0);
  book.coverUrl = JsonUtils.getString(obj, 'coverUrl', '');
  book.customCoverUrl = JsonUtils.getString(obj, 'customCoverUrl', '');
  book.intro = JsonUtils.getString(obj, 'intro', '');
  book.customIntro = JsonUtils.getString(obj, 'customIntro', '');
  book.remark = JsonUtils.getString(obj, 'remark', '');
  book.charset = JsonUtils.getString(obj, 'charset', '');
  book.type = JsonUtils.getInt(obj, 'type', book.type);
  book.group = JsonUtils.getInt(obj, 'group', 0);
  book.isPrivate = JsonUtils.getBoolean(obj, 'isPrivate', false);
  book.latestChapterTitle = JsonUtils.getString(obj, 'latestChapterTitle', '');
  book.latestChapterTime = JsonUtils.getInt(obj, 'latestChapterTime', 0);
  book.lastCheckTime = JsonUtils.getInt(obj, 'lastCheckTime', 0);
  book.lastCheckCount = JsonUtils.getInt(obj, 'lastCheckCount', 0);
  book.totalChapterNum = JsonUtils.getInt(obj, 'totalChapterNum', 0);
  book.durChapterTitle = JsonUtils.getString(obj, 'durChapterTitle', '');
  book.durChapterIndex = JsonUtils.getInt(obj, 'durChapterIndex', 0);
  book.durChapterPos = JsonUtils.getInt(obj, 'durChapterPos', 0);
  book.durChapterTime = JsonUtils.getInt(obj, 'durChapterTime', 0);
  book.wordCount = JsonUtils.getString(obj, 'wordCount', '');
  book.canUpdate = JsonUtils.getBoolean(obj, 'canUpdate', true);
  book.disableReadRecord = JsonUtils.getBoolean(obj, 'disableReadRecord', false);
  book.order = JsonUtils.getInt(obj, 'order', 0);
  book.originOrder = JsonUtils.getInt(obj, 'originOrder', 0);
  book.variable = JsonUtils.getString(obj, 'variable', '');
  book.readConfig = JsonUtils.getString(obj, 'readConfig', '');
  book.syncTime = JsonUtils.getInt(obj, 'syncTime', 0);
  book.listIntro = JsonUtils.getString(obj, 'listIntro', '');
  return book;
}

// ─────────────────────────── 分组 ⇄ JSON ───────────────────────────

export function bookGroupToObject(group: BookGroup): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'groupId': group.groupId,
    'groupName': group.groupName,
    'cover': group.cover,
    'order': group.order,
    'enableRefresh': group.enableRefresh,
    'show': group.show,
    'bookSort': group.bookSort,
    'isPrivate': group.isPrivate
  };
  return out;
}

export function bookGroupFromObject(obj: Record<string, ESObject>): BookGroup {
  const group = new BookGroup();
  group.groupId = JsonUtils.getInt(obj, 'groupId', 1);
  group.groupName = JsonUtils.getString(obj, 'groupName', '');
  group.cover = JsonUtils.getString(obj, 'cover', '');
  group.order = JsonUtils.getInt(obj, 'order', 0);
  group.enableRefresh = JsonUtils.getBoolean(obj, 'enableRefresh', true);
  group.show = JsonUtils.getBoolean(obj, 'show', true);
  group.bookSort = JsonUtils.getInt(obj, 'bookSort', -1);
  group.isPrivate = JsonUtils.getBoolean(obj, 'isPrivate', false);
  return group;
}

// ─────────────────────────── 替换规则 ⇄ JSON ───────────────────────────

export function replaceRuleToObject(rule: ReplaceRuleRow): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'id': rule.id,
    'name': rule.name,
    'group': rule.group,
    'pattern': rule.pattern,
    'replacement': rule.replacement,
    'scope': rule.scope,
    'scopeTitle': rule.scopeTitle,
    'scopeContent': rule.scopeContent,
    'excludeScope': rule.excludeScope,
    'isEnabled': rule.isEnabled,
    'isRegex': rule.isRegex,
    'timeoutMillisecond': rule.timeoutMillisecond,
    'sortOrder': rule.sortOrder
  };
  return out;
}

export function replaceRuleFromObject(obj: Record<string, ESObject>): ReplaceRuleRow {
  const rule = new ReplaceRuleRow();
  rule.id = JsonUtils.getInt(obj, 'id', 0);
  rule.name = JsonUtils.getString(obj, 'name', '');
  rule.group = JsonUtils.getString(obj, 'group', '');
  rule.pattern = JsonUtils.getString(obj, 'pattern', '');
  rule.replacement = JsonUtils.getString(obj, 'replacement', '');
  rule.scope = JsonUtils.getString(obj, 'scope', '');
  rule.scopeTitle = JsonUtils.getBoolean(obj, 'scopeTitle', false);
  rule.scopeContent = JsonUtils.getBoolean(obj, 'scopeContent', true);
  rule.excludeScope = JsonUtils.getString(obj, 'excludeScope', '');
  rule.isEnabled = JsonUtils.getBoolean(obj, 'isEnabled', true);
  rule.isRegex = JsonUtils.getBoolean(obj, 'isRegex', true);
  rule.timeoutMillisecond = JsonUtils.getInt(obj, 'timeoutMillisecond', REPLACE_RULE_DEFAULT_TIMEOUT);
  rule.sortOrder = JsonUtils.getInt(obj, 'sortOrder', 0);
  return rule;
}

// ─────────────────────────── BackupManager ───────────────────────────

/**
 * 备份门面。全静态、无状态；所有 IO 方法返回 Promise，失败不抛（返回值里带原因）。
 */
export class BackupManager {
  // ── 组装 ──

  /** 造一个快照（不传 createdAt 用当前时间） */
  static createSnapshot(bookSources: BookSource[], books: Book[], bookGroups: BookGroup[],
    replaceRules: ReplaceRuleRow[], createdAt: number): BackupSnapshot {
    const snap = new BackupSnapshot();
    snap.version = BACKUP_VERSION;
    snap.createdAt = createdAt > 0 ? createdAt : Date.now();
    snap.bookSources = bookSources;
    snap.books = books;
    snap.bookGroups = bookGroups;
    snap.replaceRules = replaceRules;
    return snap;
  }

  /**
   * 从 DAO 收集全量快照。
   * 分组没有 DAO（见文件头说明），由调用方查好后传进来。
   */
  static async collectFromDaos(bookSourceDao: BookSourceDao, bookDao: BookDao,
    replaceRuleDao: ReplaceRuleDao, bookGroups: BookGroup[], createdAt: number): Promise<BackupSnapshot> {
    const sources: BookSource[] = await bookSourceDao.all();
    const books: Book[] = await bookDao.getAll();
    const rules: ReplaceRuleRow[] = await replaceRuleDao.all();
    return BackupManager.createSnapshot(sources, books, bookGroups, rules, createdAt);
  }

  // ── 序列化 ──

  /** 快照 → JSON 文本（带 version / createdAt / counts） */
  static serialize(snap: BackupSnapshot, pretty: boolean): string {
    const sourceArr: ESObject[] = [];
    for (let i = 0; i < snap.bookSources.length; i++) {
      sourceArr.push(bookSourceToObject(snap.bookSources[i]) as ESObject);
    }
    const bookArr: ESObject[] = [];
    for (let i = 0; i < snap.books.length; i++) {
      bookArr.push(bookToObject(snap.books[i]) as ESObject);
    }
    const groupArr: ESObject[] = [];
    for (let i = 0; i < snap.bookGroups.length; i++) {
      groupArr.push(bookGroupToObject(snap.bookGroups[i]) as ESObject);
    }
    const ruleArr: ESObject[] = [];
    for (let i = 0; i < snap.replaceRules.length; i++) {
      ruleArr.push(replaceRuleToObject(snap.replaceRules[i]) as ESObject);
    }
    const markArr: ESObject[] = [];
    for (let i = 0; i < snap.bookmarks.length; i++) {
      markArr.push(bookmarkToObject(snap.bookmarks[i]) as ESObject);
    }
    const rrArr: ESObject[] = [];
    for (let i = 0; i < snap.readRecords.length; i++) {
      rrArr.push(readRecordToObject(snap.readRecords[i]) as ESObject);
    }
    const rdArr: ESObject[] = [];
    for (let i = 0; i < snap.readRecordDetails.length; i++) {
      rdArr.push(readRecordDetailToObject(snap.readRecordDetails[i]) as ESObject);
    }
    const rsArr: ESObject[] = [];
    for (let i = 0; i < snap.readRecordSessions.length; i++) {
      rsArr.push(readRecordSessionToObject(snap.readRecordSessions[i]) as ESObject);
    }
    const rssArr: ESObject[] = [];
    for (let i = 0; i < snap.rssSources.length; i++) {
      rssArr.push(rssSourceToObject(snap.rssSources[i]) as ESObject);
    }
    const setArr: ESObject[] = [];
    for (let i = 0; i < snap.settings.length; i++) {
      setArr.push(settingToObject(snap.settings[i]) as ESObject);
    }
    const counts: Record<string, ESObject> = {
      'bookSources': snap.bookSources.length,
      'books': snap.books.length,
      'bookGroups': snap.bookGroups.length,
      'replaceRules': snap.replaceRules.length,
      'bookmarks': snap.bookmarks.length,
      'readRecords': snap.readRecords.length,
      'readRecordDetails': snap.readRecordDetails.length,
      'readRecordSessions': snap.readRecordSessions.length,
      'rssSources': snap.rssSources.length,
      'settings': snap.settings.length
    };
    const root: Record<string, ESObject> = {
      'version': snap.version,
      'app': BACKUP_APP_NAME,
      'createdAt': snap.createdAt,
      'counts': counts,
      'bookSources': sourceArr,
      'books': bookArr,
      'bookGroups': groupArr,
      'replaceRules': ruleArr,
      'bookmarks': markArr,
      'readRecords': rrArr,
      'readRecordDetails': rdArr,
      'readRecordSessions': rsArr,
      'rssSources': rssArr,
      'settings': setArr
    };
    return JsonUtils.stringifyPretty(root, pretty ? 2 : 0);
  }

  /**
   * JSON 文本 → 快照。
   * 按 version 选迁移路径：v1 直读；v<1（缺版本号）与 v>BACKUP_VERSION 都报错，
   * 日后新增 v2 时在 migrate 里补一条 `case 1: …→ v2 结构`。
   */
  static parse(text: string): BackupParseResult {
    let src: string = text;
    if (src.length > 0 && src.charCodeAt(0) === 0xFEFF) {
      src = src.substring(1);
    }
    src = src.trim();
    if (src.length === 0) {
      return failedParse('备份内容为空', 0);
    }
    const root = JsonUtils.parseObject(src);
    if (root === null) {
      return failedParse('备份文件不是合法 JSON 对象', 0);
    }
    const version: number = JsonUtils.getInt(root, 'version', 0);
    if (version <= 0) {
      return failedParse('备份文件缺少 version 字段，无法判断格式版本', 0);
    }
    if (version > BACKUP_VERSION) {
      return failedParse(
        `备份版本 ${version} 高于本程序支持的 ${BACKUP_VERSION}，请先升级应用`, version);
    }
    const migrated = BackupManager.migrate(root, version);
    if (migrated === null) {
      return failedParse(`没有从版本 ${version} 到 ${BACKUP_VERSION} 的迁移路径`, version);
    }
    try {
      const snap = BackupManager.readPayload(migrated);
      const ok: BackupParseResult = { ok: true, snapshot: snap, version: version, error: '' };
      return ok;
    } catch (e) {
      return failedParse(`备份内容解析失败：${errorText(e)}`, version);
    }
  }

  /**
   * 永远不会抛的 parse。
   * parse() 内部虽然是 try/catch 包着 readPayload，但**它自己前半段**
   * （去 BOM、JsonUtils.parseObject、getInt、migrate）一旦抛异常就会冒到调用方，
   * 调用方（WebDavPort）没有兜住，最终变成「界面只显示解析失败，原因丢失」。
   * 这里把整段包住，任何异常都转成带原因的结果。
   */
  static parseSafe(text: string): BackupParseResult {
    try {
      return BackupManager.parse(text);
    } catch (e) {
      return failedParse(`备份解析异常：${errorText(e)}`, 0);
    }
  }

  /**
   * 版本迁移。当前只有 v1（= 最新），直接返回原对象。
   * 加 v2 时的写法：
   *   case 1: return BackupManager.upgradeV1ToV2(root);
   */
  private static migrate(root: Record<string, ESObject>, fromVersion: number): Record<string, ESObject> | null {
    switch (fromVersion) {
      case BACKUP_VERSION:
        return root;
      case 1:
        // v1 → v2：只是**多**了六个键，v1 本来就缺，readPayload 按空数组处理，
        // 所以这里原样返回即可。绝不能在迁移里补默认值 —— 补了就把「文件里本来没有」
        // 和「文件里就是空」搞混，以后想区分是不是旧备份就没法区分了。
        return root;
      default:
        return null;
    }
  }

  /** 把（已迁移到当前版本的）payload 读成快照；容错：单条坏数据只跳过自己 */
  private static readPayload(root: Record<string, ESObject>): BackupSnapshot {
    const snap = new BackupSnapshot();
    snap.version = JsonUtils.getInt(root, 'version', BACKUP_VERSION);
    snap.createdAt = JsonUtils.getInt(root, 'createdAt', 0);

    const sourceArr: ESObject[] | null = JsonUtils.getArray(root, 'bookSources');
    if (sourceArr !== null) {
      for (let i = 0; i < sourceArr.length; i++) {
        const item: ESObject = sourceArr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        const parsed: BookSource = bookSourceFromObject(item as Record<string, ESObject>);
        if (parsed.bookSourceUrl.length > 0) {
          snap.bookSources.push(parsed);
        }
      }
    }

    const bookArr: ESObject[] | null = JsonUtils.getArray(root, 'books');
    if (bookArr !== null) {
      for (let i = 0; i < bookArr.length; i++) {
        const item: ESObject = bookArr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        const parsed: Book = bookFromObject(item as Record<string, ESObject>);
        if (parsed.bookUrl.length > 0) {
          snap.books.push(parsed);
        }
      }
    }

    const groupArr: ESObject[] | null = JsonUtils.getArray(root, 'bookGroups');
    if (groupArr !== null) {
      for (let i = 0; i < groupArr.length; i++) {
        const item: ESObject = groupArr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        snap.bookGroups.push(bookGroupFromObject(item as Record<string, ESObject>));
      }
    }

    const ruleArr: ESObject[] | null = JsonUtils.getArray(root, 'replaceRules');
    if (ruleArr !== null) {
      for (let i = 0; i < ruleArr.length; i++) {
        const item: ESObject = ruleArr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        snap.replaceRules.push(replaceRuleFromObject(item as Record<string, ESObject>));
      }
    }

    /* ── v2 六个新键：v1 文件里不存在，getArray 返回 null 就跳过 ── */
    const markArr: ESObject[] | null = JsonUtils.getArray(root, 'bookmarks');
    if (markArr !== null) {
      for (let i = 0; i < markArr.length; i++) {
        const item: ESObject = markArr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        const mark: Bookmark = bookmarkFromObject(item as Record<string, ESObject>);
        // 没有书名的书签在书签页根本显示不出来，直接丢
        if (mark.bookName.length > 0) {
          snap.bookmarks.push(mark);
        }
      }
    }

    const rrArr: ESObject[] | null = JsonUtils.getArray(root, 'readRecords');
    if (rrArr !== null) {
      for (let i = 0; i < rrArr.length; i++) {
        const item: ESObject = rrArr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        const rec: ReadRecord = readRecordFromObject(item as Record<string, ESObject>);
        if (rec.bookName.length > 0) {
          snap.readRecords.push(rec);
        }
      }
    }

    const rdArr: ESObject[] | null = JsonUtils.getArray(root, 'readRecordDetails');
    if (rdArr !== null) {
      for (let i = 0; i < rdArr.length; i++) {
        const item: ESObject = rdArr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        const row: ReadRecordDetailRow = readRecordDetailFromObject(item as Record<string, ESObject>);
        // 联合主键里有 date，空 date 的行落库会互相覆盖
        if (row.bookName.length > 0 && row.date.length > 0) {
          snap.readRecordDetails.push(row);
        }
      }
    }

    const rsArr: ESObject[] | null = JsonUtils.getArray(root, 'readRecordSessions');
    if (rsArr !== null) {
      for (let i = 0; i < rsArr.length; i++) {
        const item: ESObject = rsArr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        const session: ReadRecordSession =
          readRecordSessionFromObject(item as Record<string, ESObject>);
        if (session.bookName.length > 0 && session.endTime > 0) {
          snap.readRecordSessions.push(session);
        }
      }
    }

    const rssArr: ESObject[] | null = JsonUtils.getArray(root, 'rssSources');
    if (rssArr !== null) {
      for (let i = 0; i < rssArr.length; i++) {
        const item: ESObject = rssArr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        const src: RssSource | null = rssSourceFromObject(item as Record<string, ESObject>);
        if (src !== null) {
          snap.rssSources.push(src);
        }
      }
    }

    const setArr: ESObject[] | null = JsonUtils.getArray(root, 'settings');
    if (setArr !== null) {
      for (let i = 0; i < setArr.length; i++) {
        const item: ESObject = setArr[i];
        if (!JsonUtils.isPlainObject(item)) {
          continue;
        }
        const setting: BackupSetting | null = settingFromObject(item as Record<string, ESObject>);
        if (setting !== null) {
          snap.settings.push(setting);
        }
      }
    }
    return snap;
  }

  // ── 文件 ──

  /**
   * 默认备份文件名：legado-backup-v1-20261127-153000.json
   * 带设备名时：legado-backup-手机A-v1-20261127-153000.json
   *
   * 设备名放在前缀之后而不是最前，是为了让远端的
   * `startsWith(BACKUP_FILE_PREFIX)` 列表筛选继续命中（见 listRemote）。
   */
  static defaultFileName(at: number, deviceName: string = ''): string {
    const d = new Date(at > 0 ? at : Date.now());
    const pad = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
    const stamp: string = `${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}`
      + `-${pad(d.getHours())}${pad(d.getMinutes())}${pad(d.getSeconds())}`;
    const dev: string = deviceName.trim();
    const mid: string = dev.length > 0 ? `-${dev}` : '';
    return `${BACKUP_FILE_PREFIX}${mid}-v${BACKUP_VERSION}-${stamp}.json`;
  }

  /** 原子写到本地文件（先 .tmp 再 rename，写一半被杀不会毁掉旧备份） */
  static async writeToFile(path: string, snap: BackupSnapshot, pretty: boolean): Promise<boolean> {
    const json: string = BackupManager.serialize(snap, pretty);
    if (json.length === 0) {
      return false;
    }
    return FileUtils.writeTextAtomic(path, json, BACKUP_CHARSET);
  }

  /** 从本地文件读（自动探测编码） */
  static async readFromFile(path: string): Promise<BackupParseResult> {
    const exist: boolean = await FileUtils.exist(path);
    if (!exist) {
      return failedParse(`备份文件不存在：${path}`, 0);
    }
    const text: string = await FileUtils.readTextAuto(path);
    if (text.length === 0) {
      return failedParse(`备份文件为空或读取失败：${path}`, 0);
    }
    return BackupManager.parse(text);
  }

  // ── 恢复（落库） ──

  /**
   * 恢复书源。去重策略复用 BookSourceIO 的三种模式（覆盖 / 跳过 / 新建副本）。
   */
  static async restoreBookSources(dao: BookSourceDao, snap: BackupSnapshot,
    mode: BookSourceMergeMode): Promise<BookSourceMergeResult> {
    const existing: BookSource[] = await dao.all();
    const plan: BookSourceMergePlan = planMerge(existing, snap.bookSources, mode);
    return applyMergePlan(dao, plan);
  }

  /**
   * 恢复书架。返回真正写进库的条数。
   * 冲突策略固定为「覆盖同 bookUrl」（等价 legado Restore 的 insert(or replace)）。
   */
  static async restoreBooks(dao: BookDao, snap: BackupSnapshot): Promise<number> {
    if (snap.books.length === 0) {
      return 0;
    }
    await dao.insert(snap.books);
    return snap.books.length;
  }

  /**
   * 恢复替换规则。id>0 的按原 id 写（保持排序/引用关系），id=0 的交给库自增。
   */
  static async restoreReplaceRules(dao: ReplaceRuleDao, snap: BackupSnapshot): Promise<number> {
    if (snap.replaceRules.length === 0) {
      return 0;
    }
    const ids: number[] = await dao.insert(...snap.replaceRules);
    return ids.length;
  }

  /* ── v2：书签 / 阅读记录 / RSS 的采集与恢复 ── */

  /**
   * 把 v2 的四类数据采进快照（设置由调用方从 preferences 读好后写 snap.settings）。
   *
   * 每一类单独 try/catch：老库可能没有某张表（升级过程中建的库），
   * 一张表读失败不能让整份备份失败 —— 少一类比整份没有强。
   * 失败原因不上抛但也不吞：返回被跳过的类别名，调用方可以提示用户。
   */
  static async collectExtras(snap: BackupSnapshot, bookmarkDao: BookmarkDao,
    readRecordDao: ReadRecordDao, rssSourceDao: RssSourceDao): Promise<string[]> {
    const skipped: string[] = [];
    try {
      snap.bookmarks = await bookmarkDao.all();
    } catch (e) {
      skipped.push('书签');
    }
    try {
      snap.readRecords = await readRecordDao.all();
    } catch (e) {
      skipped.push('阅读记录');
    }
    try {
      snap.readRecordDetails = await readRecordDao.allDetail();
    } catch (e) {
      skipped.push('阅读统计');
    }
    try {
      snap.readRecordSessions = await readRecordDao.allSession();
    } catch (e) {
      skipped.push('阅读时段');
    }
    try {
      snap.rssSources = await rssSourceDao.allSources();
    } catch (e) {
      skipped.push('RSS 订阅');
    }
    return skipped;
  }

  /** 恢复书签（按 time+书名+章节去重，重复导入不会越导越多） */
  static async restoreBookmarks(dao: BookmarkDao, snap: BackupSnapshot): Promise<number> {
    if (snap.bookmarks.length === 0) {
      return 0;
    }
    const existing: Bookmark[] = await dao.all();
    const seen: Set<string> = new Set<string>();
    for (const m of existing) {
      seen.add(`${m.time}|${m.bookName}|${m.chapterIndex}|${m.chapterPos}`);
    }
    const fresh: Bookmark[] = [];
    for (const m of snap.bookmarks) {
      const key: string = `${m.time}|${m.bookName}|${m.chapterIndex}|${m.chapterPos}`;
      if (!seen.has(key)) {
        seen.add(key);
        fresh.push(m);
      }
    }
    if (fresh.length > 0) {
      await dao.insert(...fresh);
    }
    return fresh.length;
  }

  /**
   * 恢复阅读记录（三张表）。
   * 汇总表按 (deviceId, bookName, bookAuthor) 覆盖写；天粒度按 (四字段联合主键) 覆盖写；
   * 时段明细**重置 id 后插入**，避免与库里已有 id 撞主键。
   *
   * 返回三张表实际写入的条数之和。
   */
  static async restoreReadRecords(dao: ReadRecordDao, snap: BackupSnapshot): Promise<number> {
    let wrote: number = 0;
    if (snap.readRecords.length > 0) {
      await dao.insert(...snap.readRecords);
      wrote += snap.readRecords.length;
    }
    for (const row of snap.readRecordDetails) {
      await dao.insertDetail(row);
      wrote++;
    }
    for (const session of snap.readRecordSessions) {
      // 原 id 只用于同设备回放，跨设备会撞主键：归零交给库自增
      session.id = 0;
      await dao.insertSession(session);
      wrote++;
    }
    return wrote;
  }

  /** 恢复 RSS 订阅源（按 url 去重） */
  static async restoreRssSources(dao: RssSourceDao, snap: BackupSnapshot): Promise<number> {
    if (snap.rssSources.length === 0) {
      return 0;
    }
    const fresh: RssSource[] = [];
    for (const src of snap.rssSources) {
      const has: boolean = await dao.has(src.sourceUrl);
      if (!has) {
        fresh.push(src);
      }
    }
    if (fresh.length > 0) {
      await dao.insert(...fresh);
    }
    return fresh.length;
  }

  /** 分组恢复：本层只给出数据，落库由调用方（暂无 BookGroupDao） */
  static groupsToRestore(snap: BackupSnapshot): BookGroup[] {
    return snap.bookGroups;
  }

  // ── 概览（UI 用） ──

  /** 一句话概述备份内容 */
  static describe(snap: BackupSnapshot): string {
    const c: BackupCounts = snap.counts();
    return `书源 ${c.bookSources} 个 / 书籍 ${c.books} 本 / 分组 ${c.bookGroups} 个 / 替换规则 ${c.replaceRules} 条`
      + ` / 书签 ${c.bookmarks} 条 / 阅读记录 ${c.readRecords} 条（天粒度 ${c.readRecordDetails}、时段 ${c.readRecordSessions}）`
      + ` / RSS ${c.rssSources} 个 / 设置 ${c.settings} 项`;
  }
}

// ─────────────────────────── WebDAV：配置与结果 ───────────────────────────

/** WebDAV 账号配置 */
export class WebDavConfig {
  /** 服务地址，含路径，如 https://dav.jianguoyun.com/dav/ ；也接受 dav:// 与 davs:// 写法 */
  baseUrl: string = '';

  username: string = '';

  password: string = '';

  /** 备份文件所在远程目录（相对于 baseUrl），'' 表示根目录 */
  remoteDir: string = BACKUP_REMOTE_DIR;

  /**
   * 设备名：拼进备份文件名，用来区分多台设备传到同一 WebDAV 目录的备份。
   * 空串则退回原来的 legado-backup-v1-时间戳.json 形态（向后兼容）。
   * 只允许安全字符 —— 它会进 URL 路径，带 / 或 ? 会把远端目录结构弄坏。
   */
  deviceName: string = '';

  /** 清洗后的设备名（空串表示不参与文件名） */
  safeDeviceName(): string {
    const raw: string = this.deviceName.trim();
    if (raw.length === 0) {
      return '';
    }
    return raw.replace(/[^A-Za-z0-9_\-\u4e00-\u9fa5]/g, '_').substring(0, 24);
  }

  connectTimeout: number = WEBDAV_DEFAULT_CONNECT_TIMEOUT;

  readTimeout: number = WEBDAV_DEFAULT_READ_TIMEOUT;

  /** 是否校验通过（三项必填） */
  isValid(): boolean {
    return this.baseUrl.trim().length > 0 && this.username.length > 0;
  }
}

/** WebDAV 单次调用结果。不抛异常，失败信息在 message 里 */
/** 二进制下载结果（书籍文件用；body 是字节，不能当文本读） */
export interface WebDavBinaryResult {
  ok: boolean;
  code: number;
  message: string;
  bytes: ArrayBuffer | null;
}

export interface WebDavResult {
  ok: boolean;
  /** HTTP 状态码；网络层失败为 0 */
  code: number;
  /** 中文说明（成功时为空串或简短描述） */
  message: string;
  /** 响应正文（PROPFIND 是 XML，GET 是文件内容） */
  body: string;
}

/** 远程目录项 */
export interface WebDavEntry {
  /** 名称（已 URL 解码） */
  name: string;
  /** 原始 href（已解码） */
  href: string;
  isDir: boolean;
  /** 字节数；目录为 0 */
  size: number;
  /** 最后修改时间（毫秒）；取不到为 0 */
  lastModified: number;
}

/** 造结果 */
function davResult(ok: boolean, code: number, message: string, body: string): WebDavResult {
  const r: WebDavResult = { ok: ok, code: code, message: message, body: body };
  return r;
}

// ─────────────────────────── WebDAV：XML 解析 ───────────────────────────

/** 取 xml 片段里某个标签的文本（忽略命名空间前缀，如 d:href / D:href / href） */
function tagText(block: string, tag: string): string {
  const re: RegExp = new RegExp(`<(?:[A-Za-z0-9._-]+:)?${tag}\\b[^>]*>([\\s\\S]*?)<\\/(?:[A-Za-z0-9._-]+:)?${tag}>`, 'i');
  const m: RegExpExecArray | null = re.exec(block);
  if (m === null) {
    return '';
  }
  return m[1].trim();
}

/** 取 xml 片段里某个标签的内部 HTML（用于 resourcetype 判断 collection） */
function tagInner(block: string, tag: string): string {
  const re: RegExp = new RegExp(`<(?:[A-Za-z0-9._-]+:)?${tag}\\b[^>]*>([\\s\\S]*?)<\\/(?:[A-Za-z0-9._-]+:)?${tag}>`, 'i');
  const m: RegExpExecArray | null = re.exec(block);
  if (m === null) {
    return '';
  }
  return m[1];
}

/** URL 解码（脏数据不抛） */
function safeDecode(text: string): string {
  if (text.indexOf('%') < 0) {
    return text;
  }
  try {
    return decodeURIComponent(text);
  } catch (e) {
    return text;
  }
}

/** 解析 PROPFIND 的 multistatus 响应体 */
export function parsePropfindBody(xml: string): WebDavEntry[] {
  const entries: WebDavEntry[] = [];
  if (xml.length === 0) {
    return entries;
  }
  const re: RegExp = /<(?:[A-Za-z0-9._-]+:)?response\b[^>]*>([\s\S]*?)<\/(?:[A-Za-z0-9._-]+:)?response>/gi;
  let m: RegExpExecArray | null = re.exec(xml);
  while (m !== null) {
    const block: string = m[1];
    const hrefRaw: string = tagText(block, 'href');
    const href: string = safeDecode(hrefRaw);
    const contentType: string = tagText(block, 'getcontenttype').toLowerCase();
    const resourceType: string = tagInner(block, 'resourcetype').toLowerCase();
    const isDir: boolean = resourceType.includes('collection')
      || contentType === 'httpd/unix-directory';
    const sizeText: string = tagText(block, 'getcontentlength');
    let size: number = 0;
    if (sizeText.length > 0) {
      const n: number = Number.parseInt(sizeText, 10);
      size = Number.isFinite(n) ? n : 0;
    }
    const modifiedText: string = tagText(block, 'getlastmodified');
    let lastModified: number = 0;
    if (modifiedText.length > 0) {
      const ms: number = Date.parse(modifiedText);
      lastModified = Number.isFinite(ms) ? ms : 0;
    }
    const trimmed: string = href.endsWith('/') ? href.substring(0, href.length - 1) : href;
    const slash: number = trimmed.lastIndexOf('/');
    const name: string = slash >= 0 ? trimmed.substring(slash + 1) : trimmed;
    const displayName: string = tagText(block, 'displayname');
    const entry: WebDavEntry = {
      name: displayName.length > 0 ? safeDecode(displayName) : name,
      href: href,
      isDir: isDir,
      size: size,
      lastModified: lastModified
    };
    entries.push(entry);
    m = re.exec(xml);
  }
  return entries;
}

// ─────────────────────────── WebDAV：客户端 ───────────────────────────

/**
 * 最小 WebDAV 客户端（Basic Auth）。
 *
 * 为什么不是复用 net/HttpClient：它的 RequestMethod 枚举是固定 6 个标准方法，
 * 加不进 PROPFIND/MKCOL；而 @ohos.net.http 的 HttpRequestOptions.customMethod
 * （@since 23，官方注释就是为 WebDAV 扩展协议准备的）能直接发自定义方法。
 * 所以本类自己拿 http.createHttp() 发请求，其余（限流/cookie/编码探测）WebDAV 用不上。
 */
/**
 * 是否为备份文件名（远端列表筛选用）。
 *
 * 本工程历史上存在**两套命名**，两套都得认，否则用户已经传上去的备份会「凭空消失」：
 *   · `backupFileName()`  → legado_backup_1764000000000.json     （下划线，本地与早期云端上传用）
 *   · `defaultFileName()` → legado-backup-v2-20261203-190000.json（连字符，带版本与设备名）
 *
 * 早先 listBackups 只认连字符那一套，于是 webDavBackup() 传上去的文件在「云端备份列表」
 * 里永远看不到 —— 这就是「WebDAV 恢复拿不到远端备份文件」的真正原因。
 */
export function isBackupFileName(name: string): boolean {
  const n: string = name.trim();
  if (!n.endsWith('.json')) {
    return false;
  }
  return n.startsWith(BACKUP_FILE_PREFIX) || n.startsWith('legado_backup_');
}

export class WebDavClient {
  private config: WebDavConfig;

  constructor(config: WebDavConfig) {
    this.config = config;
  }

  /** 配置里的远程目录（去掉首尾斜杠，'' 表示根） */
  private dirPath(): string {
    let dir: string = this.config.remoteDir.trim();
    while (dir.startsWith('/')) {
      dir = dir.substring(1);
    }
    while (dir.endsWith('/')) {
      dir = dir.substring(0, dir.length - 1);
    }
    return dir;
  }

  /** 基础地址：dav:// → http://、davs:// → https://，去掉尾部斜杠 */
  private baseUrl(): string {
    let base: string = this.config.baseUrl.trim();
    const lower: string = base.toLowerCase();
    if (lower.startsWith('davs://')) {
      base = `https://${base.substring(7)}`;
    } else if (lower.startsWith('dav://')) {
      base = `http://${base.substring(6)}`;
    }
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return base;
  }

  /** 逐段 URL 编码（保留 /） */
  private encodePath(path: string): string {
    const parts: string[] = path.split('/');
    const out: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const p: string = parts[i];
      out.push(p.length === 0 ? '' : encodeURIComponent(p));
    }
    return out.join('/');
  }

  /** 远程相对路径 → 完整 URL；asDir=true 时补尾斜杠（PROPFIND/MKCOL 对目录的要求） */
  private fullUrl(remotePath: string, asDir: boolean): string {
    const base: string = this.baseUrl();
    let path: string = remotePath.trim();
    while (path.startsWith('/')) {
      path = path.substring(1);
    }
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    const dir: string = this.dirPath();
    let full: string = base;
    if (dir.length > 0) {
      full = `${full}/${this.encodePath(dir)}`;
    }
    if (path.length > 0) {
      full = `${full}/${this.encodePath(path)}`;
    }
    if (asDir) {
      full = `${full}/`;
    }
    return full;
  }

  /** Basic 认证头 */
  private authHeader(): string {
    return `Basic ${Codec.base64Encode(`${this.config.username}:${this.config.password}`)}`;
  }

  /**
   * 发一次请求。
   * 标准方法（GET/PUT/DELETE/HEAD）走 method；
   * 扩展方法（PROPFIND/MKCOL）走 customMethod + body（extraData 对自定义方法不可靠）。
   */
  private async send(method: string, url: string, body: string,
    contentType: string, depth: string): Promise<WebDavResult> {
    const headers: Record<string, string> = {};
    headers['Authorization'] = this.authHeader();
    headers['Accept'] = '*/*';
    if (depth.length > 0) {
      headers['Depth'] = depth;
    }
    const isExtend: boolean = method === DAV_METHOD_PROPFIND || method === DAV_METHOD_MKCOL;
    if (body.length > 0 && contentType.length > 0) {
      headers['Content-Type'] = contentType;
    }
    const options: http.HttpRequestOptions = {
      method: this.standardMethod(method),
      header: headers,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: this.config.connectTimeout > 0
        ? this.config.connectTimeout : WEBDAV_DEFAULT_CONNECT_TIMEOUT,
      readTimeout: this.config.readTimeout > 0
        ? this.config.readTimeout : WEBDAV_DEFAULT_READ_TIMEOUT,
      usingCache: false,
      maxRedirects: 5
    };
    if (isExtend) {
      // @ohos.net.http 的 RequestMethod 枚举里没有 PROPFIND/MKCOL，
      // customMethod 优先于 method，是官方给 WebDAV 留的口子（@since 23）
      options.customMethod = method;
    }
    if (body.length > 0) {
      // 自定义方法下 extraData 不可靠，请求体走 body 字段
      options.body = body;
    }
    const request = http.createHttp();
    try {
      const resp: http.HttpResponse = await request.request(url, options);
      const code: number = resp.responseCode as number;
      let text: string = '';
      if (typeof resp.result === 'string') {
        text = resp.result as string;
      }
      const ok: boolean = code >= 200 && code < 300;
      return davResult(ok, code, ok ? '' : WebDavClient.describeCode(code, method), text);
    } catch (e) {
      const err = e as Error;
      return davResult(false, 0, `网络请求失败：${err.message}`, '');
    } finally {
      try {
        request.destroy();
      } catch (ignore) {
        // destroy 失败不影响结果
      }
    }
  }

  /** 标准方法映射（扩展方法统一落到 GET，实际方法由 customMethod 决定） */
  private standardMethod(method: string): http.RequestMethod {
    switch (method) {
      case 'GET':
        return http.RequestMethod.GET;
      case 'PUT':
        return http.RequestMethod.PUT;
      case 'DELETE':
        return http.RequestMethod.DELETE;
      case 'HEAD':
        return http.RequestMethod.HEAD;
      case 'POST':
        return http.RequestMethod.POST;
      default:
        return http.RequestMethod.GET;
    }
  }

  /** 状态码 → 中文原因 */
  private static describeCode(code: number, method: string): string {
    if (code === 401) {
      return '认证失败（401）：账号或密码不对，或服务端不支持 Basic 认证';
    }
    if (code === 403) {
      return '没有权限（403）';
    }
    if (code === 404) {
      return '远程路径不存在（404）';
    }
    if (code === 405) {
      return `服务端不支持 ${method} 方法（405）`;
    }
    if (code === 409) {
      return '父目录不存在（409）';
    }
    if (code === 423) {
      return '资源被锁定（423）';
    }
    if (code === 507) {
      return '服务器空间不足（507）';
    }
    if (code === 501) {
      return `服务端未实现 ${method} 方法（501）`;
    }
    return `请求失败：HTTP ${code}`;
  }

  // ── 目录 ──

  /** PROPFIND：depth=0 查自身，depth=1 列子项 */
  async propfind(remotePath: string, depth: number): Promise<WebDavResult> {
    // 目录请求末尾补 '/'：部分服务端（Caddy/坚果云）对没有尾斜杠的集合路径会 301/404
    const asDir: boolean = remotePath.trim().length === 0 || remotePath.trim().endsWith('/');
    const url: string = this.fullUrl(remotePath, asDir);
    return this.send(DAV_METHOD_PROPFIND, url, DAV_PROPFIND_BODY,
      'application/xml; charset=utf-8', `${depth}`);
  }

  /** 路径是否存在（PROPFIND depth=0，2xx 即存在） */
  async exists(remotePath: string): Promise<boolean> {
    const result: WebDavResult = await this.propfind(remotePath, 0);
    return result.ok;
  }

  /** 列目录 */
  async list(remotePath: string): Promise<WebDavEntry[]> {
    const result: WebDavResult = await this.propfind(remotePath, 1);
    if (!result.ok) {
      return [];
    }
    const all: WebDavEntry[] = parsePropfindBody(result.body);
    // 去掉「自己」这一项：href 与请求路径同尾
    const selfPath: string = this.fullUrl(remotePath, true);
    const out: WebDavEntry[] = [];
    for (let i = 0; i < all.length; i++) {
      const entry = all[i];
      if (WebDavClient.samePath(entry.href, selfPath)) {
        continue;
      }
      out.push(entry);
    }
    return out;
  }

  /** 两个 URL 的路径部分是否相同（忽略协议/域名与尾斜杠） */
  private static samePath(a: string, b: string): boolean {
    const norm = (s: string): string => {
      const cut: number = s.indexOf('://');
      let path: string = cut >= 0 ? s.substring(cut + 3) : s;
      const slash: number = path.indexOf('/');
      path = slash >= 0 ? path.substring(slash) : '';
      while (path.endsWith('/')) {
        path = path.substring(0, path.length - 1);
      }
      return path;
    };
    return norm(a) === norm(b);
  }

  /** MKCOL 建一级目录 */
  async makeDir(remotePath: string): Promise<WebDavResult> {
    const url: string = this.fullUrl(remotePath, true);
    return this.send(DAV_METHOD_MKCOL, url, '', '', '');
  }

  /**
   * 逐级建目录（a/b/c 会依次 MKCOL a、a/b、a/b/c）。
   * 已存在（405）视为成功 —— RFC 4918 规定对已存在集合 MKCOL 返回 405。
   */
  async makeDirs(remotePath: string): Promise<WebDavResult> {
    let path: string = remotePath.trim();
    while (path.startsWith('/')) {
      path = path.substring(1);
    }
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (path.length === 0) {
      return davResult(true, 0, '', '');
    }
    const segments: string[] = path.split('/');
    let current: string = '';
    let last: WebDavResult = davResult(true, 0, '', '');
    for (let i = 0; i < segments.length; i++) {
      const seg: string = segments[i].trim();
      if (seg.length === 0) {
        continue;
      }
      current = current.length === 0 ? seg : `${current}/${seg}`;
      const result: WebDavResult = await this.makeDir(current);
      if (result.ok) {
        last = result;
        continue;
      }
      // 405 = 已存在；409 = 父目录还没建好（继续下一级会再试）
      if (result.code === 405 || result.code === 409) {
        last = davResult(true, result.code, '', '');
        continue;
      }
      return result;
    }
    return last;
  }

  // ── 文件 ──

  /** 取相对路径的父目录（'a/b/c.json' → 'a/b'；'c.json' → ''） */
  private parentPath(remotePath: string): string {
    let path: string = remotePath.trim();
    while (path.startsWith('/')) {
      path = path.substring(1);
    }
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    const slash: number = path.lastIndexOf('/');
    return slash > 0 ? path.substring(0, slash) : '';
  }

  /** PUT 上传文本（自动先建好远程目录与子目录） */
  async upload(remotePath: string, text: string, contentType: string): Promise<WebDavResult> {
    // 要把 remoteDir 与文件所在子目录都建出来，否则 PUT 会 409
    const parent: string = this.parentPath(remotePath);
    const dir: string = this.dirPath();
    let target: string = dir;
    if (parent.length > 0) {
      target = target.length > 0 ? `${target}/${parent}` : parent;
    }
    if (target.length > 0) {
      const made: WebDavResult = await this.makeDirs(target);
      if (!made.ok) {
        return made;
      }
    }
    const url: string = this.fullUrl(remotePath, false);
    const mime: string = contentType.length > 0 ? contentType : 'application/json; charset=utf-8';
    return this.send('PUT', url, text, mime, '');
  }

  /** GET 下载文本 */
  async download(remotePath: string): Promise<WebDavResult> {
    const url: string = this.fullUrl(remotePath, false);
    return this.send('GET', url, '', '', '');
  }

  /**
   * 二进制下载（书籍文件）。
   * 与 download() 的区别：expectDataType 用 ARRAY_BUFFER，避免把 epub/pdf 当字符串读坏。
   */
  async downloadBytes(remotePath: string): Promise<WebDavBinaryResult> {
    const url: string = this.fullUrl(remotePath, false);
    const headers: Record<string, string> = {};
    headers['Authorization'] = this.authHeader();
    headers['Accept'] = '*/*';
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      header: headers,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: this.config.connectTimeout > 0
        ? this.config.connectTimeout : WEBDAV_DEFAULT_CONNECT_TIMEOUT,
      readTimeout: this.config.readTimeout > 0
        ? this.config.readTimeout : WEBDAV_DEFAULT_READ_TIMEOUT,
      usingCache: false,
      maxRedirects: 5
    };
    const request = http.createHttp();
    try {
      const resp: http.HttpResponse = await request.request(url, options);
      const code: number = resp.responseCode as number;
      const ok: boolean = code >= 200 && code < 300;
      let bytes: ArrayBuffer | null = null;
      if (ok && resp.result instanceof ArrayBuffer) {
        bytes = resp.result as ArrayBuffer;
      }
      const result: WebDavBinaryResult = {
        ok: ok && bytes !== null,
        code: code,
        message: ok ? (bytes === null ? '响应不是二进制数据' : '')
          : WebDavClient.describeCode(code, 'GET'),
        bytes: bytes
      };
      return result;
    } catch (e) {
      const err = e as Error;
      const result: WebDavBinaryResult = {
        ok: false, code: 0, message: `网络请求失败：${err.message}`, bytes: null
      };
      return result;
    } finally {
      try {
        request.destroy();
      } catch (ignore) {
        // destroy 失败不影响结果
      }
    }
  }

  /** DELETE 删除 */
  async remove(remotePath: string): Promise<WebDavResult> {
    const url: string = this.fullUrl(remotePath, false);
    return this.send('DELETE', url, '', '', '');
  }

  /** 校验账号：PROPFIND 根目录，仅 2xx/207 视为连得上 */
  async check(): Promise<WebDavResult> {
    const result: WebDavResult = await this.propfind('', 0);
    const success: boolean = (result.code >= 200 && result.code < 300) || result.code === 207;
    if (success) {
      return davResult(true, result.code, '', '');
    }
    // 401/403/404/500/503/网络错误(code=0) 一律按失败返回，不再误报连通（P1）
    return davResult(false, result.code, result.message.length > 0
      ? result.message : ('WebDAV 校验失败，HTTP ' + result.code), '');
  }

  // ── 备份业务 ──

  /** 上传一份快照 */
  async uploadSnapshot(fileName: string, snap: BackupSnapshot, pretty: boolean): Promise<WebDavResult> {
    const json: string = BackupManager.serialize(snap, pretty);
    if (json.length === 0) {
      return davResult(false, 0, '备份内容序列化失败', '');
    }
    return this.upload(fileName, json, 'application/json; charset=utf-8');
  }

  /** 下载并解析一份快照 */
  async downloadSnapshot(fileName: string): Promise<BackupParseResult> {
    const result: WebDavResult = await this.download(fileName);
    if (!result.ok) {
      const failed: BackupParseResult = {
        ok: false, snapshot: null, version: 0,
        error: result.message.length > 0 ? result.message : `下载失败：HTTP ${result.code}`
      };
      return failed;
    }
    // 用 parseSafe：解析链路里任何一处抛异常都要变成「带原因的结果」，
    // 不能让异常冒到 VM 的 catch 里 —— 那一路以前会把原因写进界面读不到的字段。
    const parsed: BackupParseResult = await Promise.resolve(BackupManager.parseSafe(result.body));
    if (parsed.ok) {
      return parsed;
    }
    // 解析失败时把服务端到底给了什么写进来。少了这段，界面上只有「解析失败」，
    // 分不清是 401 页、404 页、被 gzip 过的二进制，还是内容真的坏了。
    const failed: BackupParseResult = {
      ok: false, snapshot: null, version: parsed.version,
      error: `${parsed.error}${WebDavClient.responseHint(result.code, result.body)}`
    };
    return failed;
  }

  /**
   * 给「解析失败」配一句服务端回执摘要。
   * 只取前 80 个可打印字符，够看出是 HTML 错误页还是二进制，又不至于把整份内容塞进界面。
   */
  private static responseHint(code: number, body: string): string {
    const size: number = body.length;
    if (size === 0) {
      return `（HTTP ${code}，响应体为空）`;
    }
    // gzip 魔数 1F 8B：服务端压了，客户端没解 —— 这种「解析失败」其实是压缩导致的。
    // 注意不能死比第二个字节：body 已经被按字符串解码过，0x8B 不是合法 UTF-8 起点，
    // 解码时会变成 U+FFFD（65533），比 0x8B 永远不成立。首字节 0x1F 是控制字符，
    // JSON/文本不可能以它开头，单凭这一个字节就够判断。
    const b0: number = body.charCodeAt(0);
    const b1: number = body.charCodeAt(1);
    const looksGzip: boolean = b0 === 0x1F && (b1 === 0x8B || b1 === 0xFFFD);
    if (looksGzip) {
      return `（HTTP ${code}，${size} 字节；服务端返回了 gzip 压缩内容，客户端未解压）`;
    }
    let head: string = body.substring(0, 80);
    head = head.replace(/\s+/g, ' ').trim();
    return `（HTTP ${code}，${size} 字节；开头：${head}）`;
  }


/** 列出远程目录里的备份文件（按修改时间倒序） */
  async listBackups(): Promise<WebDavEntry[]> {
    const entries: WebDavEntry[] = await this.list('');
    const backups: WebDavEntry[] = [];
    for (let i = 0; i < entries.length; i++) {
      const entry = entries[i];
      if (entry.isDir) {
        continue;
      }
      if (isBackupFileName(entry.name)) {
        backups.push(entry);
      }
    }
    backups.sort((a: WebDavEntry, b: WebDavEntry): number => b.lastModified - a.lastModified);
    return backups;
  }
}
