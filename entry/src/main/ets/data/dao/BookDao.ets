/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/dao/BookDao.kt（48414 B / 1380 行）
 *
 * 差异（逐条对齐原文件的 @Query，SQL 文本除占位符写法外不做改写）：
 *   · Room @Dao interface → 普通 class；关系库 store 由构造参数注入（relationalStore.RdbStore），
 *     本文件**不** import data/db/DbProvider，也不建表 / 不迁移，只发 SQL
 *   · @Query 的命名参数 `:x` → `?` 顺序绑定（`store.querySql(sql, args)` / `store.executeSql(sql, args)`）
 *   · kotlinx Flow<T> → Promise<T> 一次性查询。方法名保留 `flow` 前缀以便与 Kotlin 1:1 对照；
 *     需要「变更后自动重查」的场景由 Repository 层订阅失效信号后重新调用，DAO 不持有监听
 *   · suspend fun → async 方法；Kotlin 的 `val xxx: T`（@get:Query）→ `getXxx(): Promise<T>`
 *   · @Insert(REPLACE) / @Update / @Delete → INSERT OR REPLACE / UPDATE ... WHERE 主键 / DELETE ... WHERE 主键，
 *     列集合 = BOOK_COLUMNS（与 Room 的实体列一一对应，见 entities/Book.kt）
 *   · @Transaction（replace / replaceAll / assignSeries）→ beginTransaction / commit / rollBack
 *   · Kotlin 的方法重载 → ArkTS 禁重载，拆成不同名字，逐个标注原签名：
 *       getBook(url) / getBook(name, author) → getBook / getBookByNameAuthor
 *       has(bookUrl) / has(name, author)     → has / hasByNameAuthor
 *   · vararg → 数组参数；Set<String> → string[]（调用方负责分批，SQLite 绑定参数上限 999）
 *   · 返回值一律映射成 core/ 实体（Book / BookSource）或本文件的投影类型，绝不外泄 ResultSet。
 *     投影类型（BookShelfItem / GroupBookCount / ShelfBookSummary / CacheableBook / PrivateBookFacts）
 *     在 legado 里分别位于 ui/main/bookshelf、dao 文件内、data/entities、domain/model，
 *     都不属于 core 层，故定义在本文件；不改 core/
 *   · Kotlin 侧 `.filterNot { it.isNotShelf }`（Flow.map 里做的内存过滤）→ 查询后同样做内存过滤
 *     filterNotShelfBook / filterNotShelfItem，语义与 Kotlin 完全一致（SQL 里不加条件）
 *   · Kotlin 的 `String?` 列：本层实体统一用 '' 表示「未设置」（见 core/Book.ets），但**写库时必须
 *     还原成 NULL**（nullIfEmpty），否则 NULL 语义的 SQL 会失效：书架投影的
 *     `ifnull(customIntro, ifnull(listIntro, intro))` 里空串不是 NULL，回退不会触发，简介直接变空白。
 *     读回时 NULL → ''。受影响列见 nullIfEmpty 的调用点（kind / customTag / seriesId / 三个封面简介字段 /
 *     wordCount / variable / readConfig …）
 *
 * ⚠ 类型位常量：按 legado constant/BookType.kt 的真实位值（video=4、text=8、updateError=16、
 *   audio=32、image=64、webFile=128、local=256、archive=512、notShelf=1024）。
 *   core/Book.ets 里的 BOOK_TYPE_TEXT=0 / AUDIO=1 / IMAGE=2 … 是另一套编号，用它写库会让本文件的
 *   按位查询全部落空。books.type 的写入口径必须统一到本文件的 BOOK_TYPE_FLAG_*（或反向修正 core），
 *   两处不能混用。
 */
import { relationalStore } from '@kit.ArkData';
import { runStoreTransaction } from '../db/StoreTransaction';
import { Book, BOOK_LOCAL_TAG } from '../../core/Book';
import { BookSource } from '../../core/BookSource';
import {
  BOOK_GROUP_ID_ROOT,
  BOOK_GROUP_ID_ALL,
  BOOK_GROUP_ID_LOCAL,
  BOOK_GROUP_ID_AUDIO,
  BOOK_GROUP_ID_NET_NONE,
  BOOK_GROUP_ID_LOCAL_NONE,
  BOOK_GROUP_ID_VIDEO,
  BOOK_GROUP_ID_MANGA,
  BOOK_GROUP_ID_TEXT,
  BOOK_GROUP_ID_ERROR,
  BOOK_GROUP_ID_UNREAD,
  BOOK_GROUP_ID_READING,
  BOOK_GROUP_ID_READ_FINISHED,
  BOOK_GROUP_ID_READ_FINISHED_UPDATE,
  BOOK_GROUP_ID_READ_FINISHED_COMPLETE
} from '../../core/BookGroup';

/* ═══════════ 表 / 类型位常量（对应 legado constant/BookType.kt） ═══════════ */

/** books 表名 */
export const BOOK_TABLE: string = 'books';

/** 4 视频 */
export const BOOK_TYPE_FLAG_VIDEO: number = 4;
/** 8 文本 */
export const BOOK_TYPE_FLAG_TEXT: number = 8;
/** 16 更新失败 */
export const BOOK_TYPE_FLAG_UPDATE_ERROR: number = 16;
/** 32 音频 */
export const BOOK_TYPE_FLAG_AUDIO: number = 32;
/** 64 图片 */
export const BOOK_TYPE_FLAG_IMAGE: number = 64;
/** 128 只提供下载服务的网站 */
export const BOOK_TYPE_FLAG_WEB_FILE: number = 128;
/** 256 本地 */
export const BOOK_TYPE_FLAG_LOCAL: number = 256;
/** 512 压缩包内解压而来 */
export const BOOK_TYPE_FLAG_ARCHIVE: number = 512;
/** 1024 未正式加入书架的临时阅读书籍 */
export const BOOK_TYPE_FLAG_NOT_SHELF: number = 1024;

/** webDav 书源前缀，对应 BookType.webDavTag */
export const BOOK_ORIGIN_WEB_DAV_TAG: string = 'webDav::';

/* ═══════════ 投影类型（legado 里不在 core 层，见文件头差异说明） ═══════════ */

/**
 * 书架列表项，对应 legado ui/main/bookshelf/BookShelfItem.kt。
 * 只取书架渲染需要的 26 列（不含 intro 之外的正文类重字段），列集合见 SHELF_COLUMNS。
 */
export class BookShelfItem {
  bookUrl: string = '';
  name: string = '';
  author: string = '';
  origin: string = '';
  originName: string = '';
  coverUrl: string = '';
  customCoverUrl: string = '';
  durChapterTitle: string = '';
  durChapterTime: number = 0;
  durChapterPos: number = 0;
  latestChapterTitle: string = '';
  latestChapterTime: number = 0;
  lastCheckCount: number = 0;
  totalChapterNum: number = 0;
  durChapterIndex: number = 0;
  type: number = 0;
  /** books.`group` 位掩码 */
  group: number = 0;
  /** books.`order` 手动排序 */
  order: number = 0;
  canUpdate: boolean = true;
  /** 已按 ifnull(customIntro, ifnull(listIntro, intro)) 折叠过的简介 */
  intro: string = '';
  kind: string = '';
  customTag: string = '';
  seriesId: string = '';
  seriesOrder: number = 0;
  wordCount: string = '';

  /** 对应 Kotlin 扩展 val Book.isNotShelf */
  isNotShelf(): boolean {
    return (this.type & BOOK_TYPE_FLAG_NOT_SHELF) > 0;
  }
}

/** 分组书数，对应 BookDao.kt 文件内的 data class GroupBookCount */
export class GroupBookCount {
  groupId: number = 0;
  count: number = 0;
}

/** 书架作品轻量快照，对应 data/entities/ShelfBookSummary.kt */
export class ShelfBookSummary {
  bookUrl: string = '';
  name: string = '';
  author: string = '';
  coverUrl: string = '';
  customCoverUrl: string = '';
  origin: string = '';
  originName: string = '';
  totalChapterNum: number = 0;
  latestChapterTitle: string = '';
  durChapterTime: number = 0;
}

/** 缓存维护用的书籍能力位，对应 domain/model/CacheableBook.kt */
export class CacheableBook {
  bookUrl: string = '';
  isLocal: boolean = false;
  isAudio: boolean = false;
  isVideo: boolean = false;
  durChapterIndex: number = 0;
  lastChapterIndex: number = 0;
}

/** 私密判定事实，对应 domain/model/PrivateBookFacts.kt（单本标记 ∪ 私密分组掩码） */
export class PrivateBookFacts {
  isPrivate: boolean = false;
  /** books.`group` 位掩码，供分组授权复用 */
  groupMask: number = 0;
}

/* ═══════════ 列集合 / SQL 片段 ═══════════ */

/** books 表全部列（顺序与 entities/Book.kt 一致）。INSERT / UPDATE 都用这份 */
const BOOK_COLUMNS: string[] = [
  'bookUrl', 'tocUrl', 'origin', 'originName', 'name', 'author', 'kind', 'customTag',
  'seriesId', 'seriesOrder', 'coverUrl', 'customCoverUrl', 'intro', 'customIntro',
  'remark', 'charset', 'type', '`group`', 'isPrivate', 'latestChapterTitle',
  'latestChapterTime', 'lastCheckTime', 'lastCheckCount', 'totalChapterNum',
  'durChapterTitle', 'durChapterIndex', 'durChapterPos', 'durChapterTime', 'wordCount',
  'canUpdate', 'disableReadRecord', '`order`', 'originOrder', 'variable', 'readConfig',
  'syncTime', 'listIntro'
];

/** 生成 n 个以逗号分隔的 `?` 占位符 */
function sqlPlaceholders(count: number): string {
  if (count <= 0) {
    return '';
  }
  let out: string = '?';
  for (let i = 1; i < count; i++) {
    out += ', ?';
  }
  return out;
}

const BOOK_COLUMN_LIST: string = BOOK_COLUMNS.join(', ');

/** @Insert(onConflict = REPLACE) 的等价语句 */
const BOOK_INSERT_SQL: string =
  'INSERT OR REPLACE INTO books (' + BOOK_COLUMN_LIST + ') VALUES (' + sqlPlaceholders(BOOK_COLUMNS.length) + ')';

/** @Update 的等价语句：Room 按主键做全字段写入 */
const BOOK_UPDATE_SQL: string =
  'UPDATE books SET ' + BOOK_COLUMNS.slice(1).map((c: string) => c + ' = ?').join(', ') + ' WHERE bookUrl = ?';

/** 私有分组掩码，对应 BookDao.kt 的 PRIVATE_GROUP_MASK */
const PRIVATE_GROUP_MASK: string =
  '(SELECT COALESCE(SUM(groupId), 0) FROM book_groups WHERE groupId > 0 AND isPrivate = 1)';

/** 公开分组掩码，对应 BookDao.kt 的 PUBLIC_GROUP_MASK */
const PUBLIC_GROUP_MASK: string =
  '(SELECT COALESCE(SUM(groupId), 0) FROM book_groups WHERE groupId > 0 AND isPrivate = 0)';

/**
 * 公开书过滤，对应 BookDao.kt 的 PUBLIC_BOOK_FILTER。
 *
 * ⚠ 只过滤「私密分组」，**不含单本隐藏**（上游也是这么分的：单本私密由
 * BookshelfViewModel 的 PrivateMarkers 在内存里判定，私密分组由本常量在 SQL 里判定）。
 * 本工程的「隐藏」语义是把书移出公开书架（不是上游那种掩码卡片），
 * 所以书架查询要用下面的 SHELF_VISIBLE_FILTER。
 */
const PUBLIC_BOOK_FILTER: string =
  '(`group` = 0 OR (`group` & ' + PRIVATE_GROUP_MASK + ') = 0)';

/**
 * 书架可见过滤 = 公开分组 + **未被单本隐藏**（books.isPrivate = 0）。
 *
 * 书架列表、书架计数、分组预览都用这个口径，三处必须一致 —— 否则会重现
 * 「隐藏了但重启后又回到书架」「分组数量比列表里多」这类对不上的问题。
 * 私密分组里的查询写成 `(分组是私密的 OR SHELF_VISIBLE_FILTER)`：进了私密分组
 * 就允许看见隐藏书，公开分组则按可见口径过滤。
 */
const SHELF_VISIBLE_FILTER: string =
  PUBLIC_BOOK_FILTER + ' AND COALESCE(isPrivate, 0) = 0';

/** 单本隐藏的书（「显示隐藏的书」入口用；不进公开书架） */
const HIDDEN_BOOK_FILTER: string = 'COALESCE(isPrivate, 0) = 1';

/** 书架投影列，对应 BookDao.kt 里反复出现的那 26 列 SELECT 列表 */
const SHELF_COLUMNS: string =
  'bookUrl, name, author, origin, originName, coverUrl, customCoverUrl, ' +
  'durChapterTitle, durChapterTime, durChapterPos, latestChapterTitle, latestChapterTime, ' +
  'lastCheckCount, totalChapterNum, durChapterIndex, type, `group`, `order`, canUpdate, ' +
  'ifnull(customIntro, ifnull(listIntro, intro)) as intro, kind, customTag, seriesId, seriesOrder, wordCount';

const SHELF_SELECT: string = 'SELECT ' + SHELF_COLUMNS + ' FROM books ';

const SHELF_PREVIEW_TAIL: string = ' ORDER BY durChapterTime DESC LIMIT 10';

/** 按位 / 区间条件片段（编译期拼好，等价于 Room 把 ${BookType.x} 内联进 SQL） */
const COND_TEXT: string = 'type & ' + BOOK_TYPE_FLAG_TEXT + ' > 0';
const COND_NOT_LOCAL: string = 'type & ' + BOOK_TYPE_FLAG_LOCAL + ' = 0';
const COND_LOCAL: string = 'type & ' + BOOK_TYPE_FLAG_LOCAL + ' > 0';
const COND_AUDIO: string = 'type & ' + BOOK_TYPE_FLAG_AUDIO + ' > 0';
const COND_NOT_AUDIO: string = 'type & ' + BOOK_TYPE_FLAG_AUDIO + ' = 0';
const COND_VIDEO: string = 'type & ' + BOOK_TYPE_FLAG_VIDEO + ' > 0';
const COND_NOT_VIDEO: string = 'type & ' + BOOK_TYPE_FLAG_VIDEO + ' = 0';
const COND_IMAGE: string = 'type & ' + BOOK_TYPE_FLAG_IMAGE + ' > 0';
const COND_UPDATE_ERROR: string = 'type & ' + BOOK_TYPE_FLAG_UPDATE_ERROR + ' > 0';
const COND_NOT_SHELF: string = 'type & ' + BOOK_TYPE_FLAG_NOT_SHELF + ' = 0';
const COND_UNREAD: string = 'durChapterIndex = 0 AND durChapterPos = 0';
const COND_READ_FINISHED: string = 'totalChapterNum > 0 AND durChapterIndex >= totalChapterNum - 1';
const COND_READING: string =
  'totalChapterNum > 0 AND durChapterIndex > 0 AND durChapterIndex < totalChapterNum - 1';
const COND_NET_NO_GROUP: string = COND_NOT_AUDIO + ' AND ' + COND_NOT_VIDEO + ' AND ' + COND_NOT_LOCAL;
/** `(掩码 & \`group\`) = 0`：未落入任何公开分组 */
const COND_NO_PUBLIC_GROUP: string = '(' + PUBLIC_GROUP_MASK + ' & `group`) = 0';
/** 根分组额外条件：网络未分组分组本身是显示状态才展示 */
const COND_ROOT_EXTRA: string =
  '(SELECT show FROM book_groups WHERE groupId = ' + BOOK_GROUP_ID_NET_NONE + ') != 1';

/* ═══════════ ResultSet → 实体（按列名读，缺列回落默认值） ═══════════ */

/**
 * 按列名读 ResultSet 的取值器。
 * 投影查询（书架 26 列、缓存能力位等）与 `SELECT *` 的列集合不同，逐列判存在后再取值，
 * 同一份映射代码可同时服务两种查询；索引按列名缓存，循环里不会重复 getColumnIndex。
 */
export class DaoRowReader {
  private rs: relationalStore.ResultSet;
  private indexCache: Map<string, number> = new Map<string, number>();

  constructor(rs: relationalStore.ResultSet) {
    this.rs = rs;
  }

  /** 该列是否存在（投影查询里可能没有） */
  has(column: string): boolean {
    return this.columnIndex(column) >= 0;
  }

  /** 读文本列；缺列 / NULL → '' */
  text(column: string): string {
    const index = this.columnIndex(column);
    if (index < 0) {
      return '';
    }
    try {
      if (this.rs.isColumnNull(index)) {
        return '';
      }
      return this.rs.getString(index);
    } catch (e) {
      return '';
    }
  }

  /** 读整数列；缺列 / NULL → 0（Long 在 ArkTS 侧统一当 number） */
  number(column: string): number {
    const index = this.columnIndex(column);
    if (index < 0) {
      return 0;
    }
    try {
      if (this.rs.isColumnNull(index)) {
        return 0;
      }
      return this.rs.getLong(index);
    } catch (e) {
      return 0;
    }
  }

  /** 读布尔列；SQLite 里存 0/1，非 0 即 true */
  flag(column: string): boolean {
    return this.number(column) !== 0;
  }

  private columnIndex(column: string): number {
    const cached = this.indexCache.get(column);
    if (cached !== undefined) {
      return cached;
    }
    let index: number = -1;
    try {
      index = this.rs.getColumnIndex(column);
    } catch (e) {
      index = -1;
    }
    this.indexCache.set(column, index);
    return index;
  }
}

/** 一行 → Book */
function readBook(rs: relationalStore.ResultSet): Book {
  const r = new DaoRowReader(rs);
  const book = new Book();
  book.bookUrl = r.text('bookUrl');
  book.tocUrl = r.text('tocUrl');
  book.origin = r.text('origin');
  book.originName = r.text('originName');
  book.name = r.text('name');
  book.author = r.text('author');
  book.kind = r.text('kind');
  book.customTag = r.text('customTag');
  book.seriesId = r.text('seriesId');
  book.seriesOrder = r.number('seriesOrder');
  book.coverUrl = r.text('coverUrl');
  book.customCoverUrl = r.text('customCoverUrl');
  book.intro = r.text('intro');
  book.customIntro = r.text('customIntro');
  book.remark = r.text('remark');
  book.charset = r.text('charset');
  book.type = r.number('type');
  book.group = r.number('group');
  book.isPrivate = r.flag('isPrivate');
  book.latestChapterTitle = r.text('latestChapterTitle');
  book.latestChapterTime = r.number('latestChapterTime');
  book.lastCheckTime = r.number('lastCheckTime');
  book.lastCheckCount = r.number('lastCheckCount');
  book.totalChapterNum = r.number('totalChapterNum');
  book.durChapterTitle = r.text('durChapterTitle');
  book.durChapterIndex = r.number('durChapterIndex');
  book.durChapterPos = r.number('durChapterPos');
  book.durChapterTime = r.number('durChapterTime');
  book.wordCount = r.text('wordCount');
  // 列默认值 1；投影里没有该列时保留实体默认值 true
  book.canUpdate = r.has('canUpdate') ? r.flag('canUpdate') : true;
  book.disableReadRecord = r.flag('disableReadRecord');
  book.order = r.number('order');
  book.originOrder = r.number('originOrder');
  book.variable = r.text('variable');
  book.readConfig = r.text('readConfig');
  book.syncTime = r.number('syncTime');
  book.listIntro = r.text('listIntro');
  return book;
}

/** 一行 → BookShelfItem */
function readShelfItem(rs: relationalStore.ResultSet): BookShelfItem {
  const r = new DaoRowReader(rs);
  const item = new BookShelfItem();
  item.bookUrl = r.text('bookUrl');
  item.name = r.text('name');
  item.author = r.text('author');
  item.origin = r.text('origin');
  item.originName = r.text('originName');
  item.coverUrl = r.text('coverUrl');
  item.customCoverUrl = r.text('customCoverUrl');
  item.durChapterTitle = r.text('durChapterTitle');
  item.durChapterTime = r.number('durChapterTime');
  item.durChapterPos = r.number('durChapterPos');
  item.latestChapterTitle = r.text('latestChapterTitle');
  item.latestChapterTime = r.number('latestChapterTime');
  item.lastCheckCount = r.number('lastCheckCount');
  item.totalChapterNum = r.number('totalChapterNum');
  item.durChapterIndex = r.number('durChapterIndex');
  item.type = r.number('type');
  item.group = r.number('group');
  item.order = r.number('order');
  item.canUpdate = r.has('canUpdate') ? r.flag('canUpdate') : true;
  item.intro = r.text('intro');
  item.kind = r.text('kind');
  item.customTag = r.text('customTag');
  item.seriesId = r.text('seriesId');
  item.seriesOrder = r.number('seriesOrder');
  item.wordCount = r.text('wordCount');
  return item;
}

/** 一行 → ShelfBookSummary */
function readShelfBookSummary(rs: relationalStore.ResultSet): ShelfBookSummary {
  const r = new DaoRowReader(rs);
  const s = new ShelfBookSummary();
  s.bookUrl = r.text('bookUrl');
  s.name = r.text('name');
  s.author = r.text('author');
  s.coverUrl = r.text('coverUrl');
  s.customCoverUrl = r.text('customCoverUrl');
  s.origin = r.text('origin');
  s.originName = r.text('originName');
  s.totalChapterNum = r.number('totalChapterNum');
  s.latestChapterTitle = r.text('latestChapterTitle');
  s.durChapterTime = r.number('durChapterTime');
  return s;
}

/** 一行 → CacheableBook */
function readCacheableBook(rs: relationalStore.ResultSet): CacheableBook {
  const r = new DaoRowReader(rs);
  const b = new CacheableBook();
  b.bookUrl = r.text('bookUrl');
  b.isLocal = r.flag('isLocal');
  b.isAudio = r.flag('isAudio');
  b.isVideo = r.flag('isVideo');
  b.durChapterIndex = r.number('durChapterIndex');
  b.lastChapterIndex = r.number('lastChapterIndex');
  return b;
}

/**
 * 一行 → BookSource（getAllUseBookSource 专用）。
 * 只映射标量列：ruleExplore / ruleSearch / ruleRule* 在库里是 JSON 文本列，
 * 反序列化到强类型规则对象属 BookSourceDao 的 mapper；此处保持默认值，
 * 需要完整书源请走 BookSourceDao。legado 侧该查询也只用于「书源是否被书籍引用」的场景。
 */
function readBookSourceScalars(rs: relationalStore.ResultSet): BookSource {
  const r = new DaoRowReader(rs);
  const s = new BookSource();
  s.bookSourceUrl = r.text('bookSourceUrl');
  s.bookSourceName = r.text('bookSourceName');
  s.bookSourceGroup = r.text('bookSourceGroup');
  s.bookSourceType = r.number('bookSourceType');
  s.bookUrlPattern = r.text('bookUrlPattern');
  s.customOrder = r.number('customOrder');
  s.enabled = r.has('enabled') ? r.flag('enabled') : true;
  s.enabledExplore = r.has('enabledExplore') ? r.flag('enabledExplore') : true;
  s.jsLib = r.text('jsLib');
  s.concurrentRate = r.text('concurrentRate');
  s.header = r.text('header');
  s.loginUrl = r.text('loginUrl');
  s.loginUi = r.text('loginUi');
  s.loginCheckJs = r.text('loginCheckJs');
  s.coverDecodeJs = r.text('coverDecodeJs');
  s.bookSourceComment = r.text('bookSourceComment');
  s.variableComment = r.text('variableComment');
  s.lastUpdateTime = r.number('lastUpdateTime');
  s.respondTime = r.number('respondTime');
  s.weight = r.number('weight');
  s.exploreUrl = r.text('exploreUrl');
  s.exploreScreen = r.text('exploreScreen');
  s.searchUrl = r.text('searchUrl');
  s.eventListener = r.flag('eventListener');
  s.customButton = r.flag('customButton');
  s.homepageModules = r.text('homepageModules');
  return s;
}

/** Book → INSERT/UPDATE 的绑定值（顺序必须与 BOOK_COLUMNS 完全一致；Kotlin String? 列走 nullIfEmpty） */
function bookValues(book: Book): Array<relationalStore.ValueType> {
  const v: Array<relationalStore.ValueType> = [];
  v.push(book.bookUrl);
  v.push(book.tocUrl);
  v.push(book.origin);
  v.push(book.originName);
  v.push(book.name);
  v.push(book.author);
  v.push(nullIfEmpty(book.kind));
  v.push(nullIfEmpty(book.customTag));
  v.push(nullIfEmpty(book.seriesId));
  v.push(book.seriesOrder);
  v.push(nullIfEmpty(book.coverUrl));
  v.push(nullIfEmpty(book.customCoverUrl));
  v.push(nullIfEmpty(book.intro));
  v.push(nullIfEmpty(book.customIntro));
  v.push(nullIfEmpty(book.remark));
  v.push(nullIfEmpty(book.charset));
  v.push(book.type);
  v.push(book.group);
  v.push(book.isPrivate ? 1 : 0);
  v.push(nullIfEmpty(book.latestChapterTitle));
  v.push(book.latestChapterTime);
  v.push(book.lastCheckTime);
  v.push(book.lastCheckCount);
  v.push(book.totalChapterNum);
  v.push(nullIfEmpty(book.durChapterTitle));
  v.push(book.durChapterIndex);
  v.push(book.durChapterPos);
  v.push(book.durChapterTime);
  v.push(nullIfEmpty(book.wordCount));
  v.push(book.canUpdate ? 1 : 0);
  v.push(book.disableReadRecord ? 1 : 0);
  v.push(book.order);
  v.push(book.originOrder);
  v.push(nullIfEmpty(book.variable));
  v.push(nullIfEmpty(book.readConfig));
  v.push(book.syncTime);
  v.push(nullIfEmpty(book.listIntro));
  return v;
}

/** Book → UPDATE 的绑定值：跳过主键 bookUrl，末尾再补 WHERE 的 bookUrl */
function bookUpdateValues(book: Book): Array<relationalStore.ValueType> {
  const all = bookValues(book);
  const out: Array<relationalStore.ValueType> = [];
  for (let i = 1; i < all.length; i++) {
    out.push(all[i]);
  }
  out.push(book.bookUrl);
  return out;
}

/** 文本数组 → 绑定值数组 */
function textArgs(items: string[]): Array<relationalStore.ValueType> {
  const args: Array<relationalStore.ValueType> = [];
  for (let i = 0; i < items.length; i++) {
    args.push(items[i]);
  }
  return args;
}

/**
 * Kotlin 里是 `String?` 的列：本层 '' ≡ null，写库时还原成 NULL。
 * 不还原会让 `ifnull(customIntro, ifnull(listIntro, intro))` 这类 NULL 语义的 SQL 静默失效
 * （空串不是 NULL，回退分支不触发）。读回时 NULL → ''，往返一致。
 */
export function nullIfEmpty(value: string): relationalStore.ValueType {
  return value.length > 0 ? value : null;
}

/* ═══════════ BookDao ═══════════ */

export class BookDao {
  private store: relationalStore.RdbStore;

  /** store 由调用方（DbProvider / Repository）注入，DAO 不自己开库 */
  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  /* ─────────── 内部：查询 / 执行 / 事务 ─────────── */

  private async exec(sql: string, args: Array<relationalStore.ValueType> = []): Promise<void> {
    await this.store.executeSql(sql, args);
  }

  private async queryBooks(sql: string, args: Array<relationalStore.ValueType> = []): Promise<Book[]> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    const list: Book[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(readBook(rs));
      }
    } finally {
      rs.close();
    }
    return list;
  }

  private async queryBookOrNull(sql: string, args: Array<relationalStore.ValueType> = []): Promise<Book | null> {
    const list = await this.queryBooks(sql, args);
    return list.length > 0 ? list[0] : null;
  }

  private async queryShelf(sql: string, args: Array<relationalStore.ValueType> = []): Promise<BookShelfItem[]> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    const list: BookShelfItem[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(readShelfItem(rs));
      }
    } finally {
      rs.close();
    }
    return list;
  }

  private async querySummaries(sql: string, args: Array<relationalStore.ValueType> = []): Promise<ShelfBookSummary[]> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    const list: ShelfBookSummary[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(readShelfBookSummary(rs));
      }
    } finally {
      rs.close();
    }
    return list;
  }

  private async queryCacheable(sql: string, args: Array<relationalStore.ValueType> = []): Promise<CacheableBook[]> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    const list: CacheableBook[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(readCacheableBook(rs));
      }
    } finally {
      rs.close();
    }
    return list;
  }

  private async querySources(sql: string, args: Array<relationalStore.ValueType> = []): Promise<BookSource[]> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    const list: BookSource[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(readBookSourceScalars(rs));
      }
    } finally {
      rs.close();
    }
    return list;
  }

  /** 单列单行的整数结果（COUNT / min / max / exists） */
  private async queryNumber(sql: string, args: Array<relationalStore.ValueType> = []): Promise<number> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    try {
      if (rs.goToNextRow() && !rs.isColumnNull(0)) {
        return rs.getLong(0);
      }
    } finally {
      rs.close();
    }
    return 0;
  }

  /** 单列单行的可空文本结果 */
  private async queryTextOrNull(sql: string, args: Array<relationalStore.ValueType> = []): Promise<string | null> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    try {
      if (rs.goToNextRow() && !rs.isColumnNull(0)) {
        return rs.getString(0);
      }
    } finally {
      rs.close();
    }
    return null;
  }

  /** 单列的字符串列表（SELECT bookUrl / seriesId …） */
  private async queryTextList(sql: string, args: Array<relationalStore.ValueType> = []): Promise<string[]> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    const list: string[] = [];
    try {
      while (rs.goToNextRow()) {
        if (!rs.isColumnNull(0)) {
          list.push(rs.getString(0));
        }
      }
    } finally {
      rs.close();
    }
    return list;
  }

  /** 对应 Room 的 @Transaction：任一语句抛错则整体回滚 */
  private async inTransaction(work: () => Promise<void>): Promise<void> {
    // 统一走共享事务守卫：仓储层已开事务时内层直接复用，避免嵌套 BEGIN（P0-1）
    await runStoreTransaction(this.store, work);
  }

  /** 对应 Kotlin `.filterNot { it.isNotShelf }` */
  private static filterNotShelfBook(list: Book[]): Book[] {
    const out: Book[] = [];
    for (const book of list) {
      if ((book.type & BOOK_TYPE_FLAG_NOT_SHELF) === 0) {
        out.push(book);
      }
    }
    return out;
  }

  /** 对应 Kotlin `.filterNot { it.isNotShelf }`（书架投影版） */
  private static filterNotShelfItem(list: BookShelfItem[]): BookShelfItem[] {
    const out: BookShelfItem[] = [];
    for (const item of list) {
      if (!item.isNotShelf()) {
        out.push(item);
      }
    }
    return out;
  }

  /* ─────────── 写入：单列更新 ─────────── */

  /** @Query("UPDATE books SET disableReadRecord = :disabled WHERE bookUrl = :bookUrl") */
  async setReadRecordDisabled(bookUrl: string, disabled: boolean): Promise<void> {
    await this.exec('UPDATE books SET disableReadRecord = ? WHERE bookUrl = ?', [disabled ? 1 : 0, bookUrl]);
  }

  /* ─────────── 分组派发（Kotlin 里是 Flow 组合的默认方法实现） ─────────── */

  /**
   * 对应 fun flowByGroup(groupId: Long)：按内置分组 ID 派发到具体查询，再过滤掉未上架的书。
   */
  async flowByGroup(groupId: number): Promise<Book[]> {
    const list = await this.flowByGroupRaw(groupId);
    return BookDao.filterNotShelfBook(list);
  }

  private async flowByGroupRaw(groupId: number): Promise<Book[]> {
    switch (groupId) {
      case BOOK_GROUP_ID_ROOT:
        return this.flowRoot();
      case BOOK_GROUP_ID_ALL:
        return this.flowAll();
      case BOOK_GROUP_ID_LOCAL:
        return this.flowLocal();
      case BOOK_GROUP_ID_AUDIO:
        return this.flowAudio();
      case BOOK_GROUP_ID_NET_NONE:
        return this.flowNetNoGroup();
      case BOOK_GROUP_ID_LOCAL_NONE:
        return this.flowLocalNoGroup();
      case BOOK_GROUP_ID_MANGA:
        return this.flowManga();
      case BOOK_GROUP_ID_VIDEO:
        return this.flowVideo();
      case BOOK_GROUP_ID_TEXT:
        return this.flowText();
      case BOOK_GROUP_ID_ERROR:
        return this.flowUpdateError();
      case BOOK_GROUP_ID_UNREAD:
        return this.flowUnread();
      case BOOK_GROUP_ID_READING:
        return this.flowReading();
      case BOOK_GROUP_ID_READ_FINISHED:
        return this.flowReadFinished();
      case BOOK_GROUP_ID_READ_FINISHED_UPDATE:
        return this.flowReadFinishedUpdate();
      case BOOK_GROUP_ID_READ_FINISHED_COMPLETE:
        return this.flowReadFinishedComplete();
      default:
        return this.flowByUserGroup(groupId);
    }
  }

  /**
   * 对应 fun flowBookShelfByGroup(groupId: Long)：书架投影版的分组派发。
   */
  async flowBookShelfByGroup(groupId: number): Promise<BookShelfItem[]> {
    const list = await this.flowBookShelfByGroupRaw(groupId);
    return BookDao.filterNotShelfItem(list);
  }

  private async flowBookShelfByGroupRaw(groupId: number): Promise<BookShelfItem[]> {
    switch (groupId) {
      case BOOK_GROUP_ID_ROOT:
        return this.flowBookShelfRoot();
      case BOOK_GROUP_ID_ALL:
        return this.flowBookShelf();
      case BOOK_GROUP_ID_LOCAL:
        return this.flowBookShelfLocal();
      case BOOK_GROUP_ID_AUDIO:
        return this.flowBookShelfAudio();
      case BOOK_GROUP_ID_NET_NONE:
        return this.flowBookShelfNetNoGroup();
      case BOOK_GROUP_ID_LOCAL_NONE:
        return this.flowBookShelfLocalNoGroup();
      case BOOK_GROUP_ID_MANGA:
        return this.flowBookShelfManga();
      case BOOK_GROUP_ID_VIDEO:
        return this.flowBookShelfVideo();
      case BOOK_GROUP_ID_TEXT:
        return this.flowBookShelfText();
      case BOOK_GROUP_ID_ERROR:
        return this.flowBookShelfUpdateError();
      case BOOK_GROUP_ID_UNREAD:
        return this.flowBookShelfUnread();
      case BOOK_GROUP_ID_READING:
        return this.flowBookShelfReading();
      case BOOK_GROUP_ID_READ_FINISHED:
        return this.flowBookShelfReadFinished();
      case BOOK_GROUP_ID_READ_FINISHED_UPDATE:
        return this.flowBookShelfReadFinishedUpdate();
      case BOOK_GROUP_ID_READ_FINISHED_COMPLETE:
        return this.flowBookShelfReadFinishedComplete();
      default:
        return this.flowBookShelfByUserGroup(groupId);
    }
  }

  /* ─────────── 内置分组的 Flow 查询（一次性） ─────────── */

  /** 书架根：网络文本、未落入公开分组、网络未分组分组可见 */
  async flowRoot(): Promise<Book[]> {
    return this.queryBooks('select * from books where ' + COND_TEXT + ' and ' + COND_NOT_LOCAL
      + ' and ' + COND_NO_PUBLIC_GROUP + ' and ' + SHELF_VISIBLE_FILTER + ' and ' + COND_ROOT_EXTRA);
  }

  /** 全部书籍，按最近阅读时间倒序 */
  async flowAll(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books order by durChapterTime desc');
  }

  /**
   * 公开书架上的全部书（**书架可见口径**）。
   *
   * 与 `getAll()` 的区别：带上 `SHELF_VISIBLE_FILTER`（公开分组 + 未隐藏），把「只在私有分组里」
   * 的书排除掉 —— 这些书在书架列表上看不见（`flowBookShelf*` 全部带这个过滤），
   * 但 `SELECT * FROM books` 会读出来。
   *
   * 书架查重（搜索结果标「已在书架」）必须用这个口径，否则私有分组的书会让
   * 搜索里同书的一整批都被标成已在书架，而用户在书架上根本看不到它们。
   *
   * 注意：notShelf 位（1024）的过滤仍在 TS 侧做（`filterNotShelfItem` 同一套语义），
   * 因为 Kotlin 那边也是 SQL 不带条件、读出来再过滤。
   */
  async getAllPublic(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + SHELF_VISIBLE_FILTER);
  }

  /** 全部书籍（Kotlin suspend fun getAll()） */
  async getAll(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books');
  }

  /** 音频书 */
  async flowAudio(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_AUDIO);
  }

  /** 本地书 */
  async flowLocal(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_LOCAL);
  }

  /** 本地书一次性查询（Kotlin suspend fun getLocal()） */
  async getLocal(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_LOCAL);
  }

  /** 网络书（未分组），掩码取「全部分组合计」 */
  async flowNetNoGroup(): Promise<Book[]> {
    return this.queryBooks('select * from books where ' + COND_NET_NO_GROUP
      + ' and ((SELECT sum(groupId) FROM book_groups where groupId > 0) & `group`) = 0');
  }

  /** 本地书（未分组） */
  async flowLocalNoGroup(): Promise<Book[]> {
    return this.queryBooks('select * from books where ' + COND_LOCAL
      + ' and ((SELECT sum(groupId) FROM book_groups where groupId > 0) & `group`) = 0');
  }

  /** 用户自定义分组 */
  async flowByUserGroup(group: number): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE (`group` & ?) > 0', [group]);
  }

  /** 书架搜索（书名 / 作者 / 文件名） */
  async flowSearch(key: string): Promise<Book[]> {
    return this.queryBooks("SELECT * FROM books WHERE name like '%'||?||'%' or author like '%'||?||'%'"
      + " or originName like '%'||?||'%'", [key, key, key]);
  }

  /** 更新失败的书 */
  async flowUpdateError(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books where ' + COND_UPDATE_ERROR + ' order by durChapterTime desc');
  }

  /** 未读的书 */
  async flowUnread(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_UNREAD);
  }

  /** 已读完 */
  async flowReadFinished(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_READ_FINISHED);
  }

  /** 已读完（仍在连载、有新章） */
  async flowReadFinishedUpdate(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_READ_FINISHED + ' AND canUpdate = 1');
  }

  /** 已读完（已完结） */
  async flowReadFinishedComplete(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_READ_FINISHED + ' AND canUpdate = 0');
  }

  /** 在读 */
  async flowReading(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_READING);
  }

  /** 漫画（图片类） */
  async flowManga(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_IMAGE);
  }

  /** 视频 */
  async flowVideo(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_VIDEO);
  }

  /** 文本 */
  async flowText(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + COND_TEXT);
  }

  /* ─────────── 内置分组的书架投影查询 ─────────── */

  async flowBookShelfRoot(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'where ' + COND_TEXT + ' and ' + COND_NOT_LOCAL
      + ' and ' + COND_NO_PUBLIC_GROUP + ' and ' + SHELF_VISIBLE_FILTER + ' and ' + COND_ROOT_EXTRA);
  }

  async flowBookShelf(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + SHELF_VISIBLE_FILTER + ' ORDER BY durChapterTime DESC');
  }

  async flowBookShelfAudio(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_AUDIO + ' AND ' + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfLocal(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_LOCAL + ' AND ' + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfNetNoGroup(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'where ' + COND_NET_NO_GROUP
      + ' and ' + COND_NO_PUBLIC_GROUP + ' and ' + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfLocalNoGroup(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'where ' + COND_LOCAL
      + ' and ' + COND_NO_PUBLIC_GROUP + ' and ' + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfByUserGroup(group: number): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE (`group` & ?) > 0'
      + ' AND ((SELECT isPrivate FROM book_groups WHERE groupId = ?) = 1 OR ' + SHELF_VISIBLE_FILTER + ')',
      [group, group]);
  }

  async flowBookShelfSearch(key: string): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT
      + "WHERE (name like '%'||?||'%' or author like '%'||?||'%' or originName like '%'||?||'%'"
      + " or kind like '%'||?||'%' or customTag like '%'||?||'%') AND " + SHELF_VISIBLE_FILTER,
      [key, key, key, key, key]);
  }

  async flowBookShelfUpdateError(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'where ' + COND_UPDATE_ERROR
      + ' and ' + SHELF_VISIBLE_FILTER + ' order by durChapterTime desc');
  }

  async flowBookShelfUnread(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_UNREAD + ' AND ' + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfReadFinished(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_READ_FINISHED + ' AND ' + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfReadFinishedUpdate(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_READ_FINISHED + ' AND canUpdate = 1 AND '
      + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfReadFinishedComplete(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_READ_FINISHED + ' AND canUpdate = 0 AND '
      + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfReading(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_READING + ' AND ' + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfManga(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_IMAGE + ' AND ' + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfVideo(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_VIDEO + ' AND ' + SHELF_VISIBLE_FILTER);
  }

  async flowBookShelfText(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_TEXT + ' AND ' + SHELF_VISIBLE_FILTER);
  }

  /* ─────────── 单本 / 批量读取 ─────────── */

  /** 某分组的书 */
  async getBooksByGroup(group: number): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE (`group` & ?) > 0', [group]);
  }

  /** 按书名批量取（Kotlin `findByName(vararg names: String)`） */
  async findByName(names: string[]): Promise<Book[]> {
    if (names.length === 0) {
      return [];
    }
    return this.queryBooks('SELECT * FROM books WHERE `name` in (' + sqlPlaceholders(names.length) + ')',
      textArgs(names));
  }

  /** 按本地文件名取书 */
  async getBookByFileName(fileName: string): Promise<Book | null> {
    return this.queryBookOrNull('select * from books where originName = ?', [fileName]);
  }

  /** 对应 Kotlin getBook(bookUrl: String) */
  async getBook(bookUrl: string): Promise<Book | null> {
    return this.queryBookOrNull('SELECT * FROM books WHERE bookUrl = ?', [bookUrl]);
  }

  /**
   * 按 bookUrl 批量取书（Kotlin suspend fun getBooksByUrls(bookUrls: Set<String>)）。
   * 调用方负责分批，避免单次绑定参数超过 SQLite 上限。
   */
  async getBooksByUrls(bookUrls: string[]): Promise<Book[]> {
    if (bookUrls.length === 0) {
      return [];
    }
    return this.queryBooks('SELECT * FROM books WHERE bookUrl IN (' + sqlPlaceholders(bookUrls.length) + ')',
      textArgs(bookUrls));
  }

  /** 缓存维护：批量取每本书的类型位与章节进度 */
  async getCacheableBooks(bookUrls: string[]): Promise<CacheableBook[]> {
    if (bookUrls.length === 0) {
      return [];
    }
    const sql = 'SELECT bookUrl, '
      + 'type & ' + BOOK_TYPE_FLAG_LOCAL + ' > 0 AS isLocal, '
      + 'type & ' + BOOK_TYPE_FLAG_AUDIO + ' > 0 AS isAudio, '
      + 'type & ' + BOOK_TYPE_FLAG_VIDEO + ' > 0 AS isVideo, '
      + 'durChapterIndex, totalChapterNum - 1 AS lastChapterIndex '
      + 'FROM books WHERE bookUrl IN (' + sqlPlaceholders(bookUrls.length) + ')';
    return this.queryCacheable(sql, textArgs(bookUrls));
  }

  /** 书架作品轻量快照（加入书架查重） */
  async getShelfBookSummaries(): Promise<ShelfBookSummary[]> {
    return this.querySummaries('SELECT bookUrl, name, author, coverUrl, customCoverUrl, origin, originName, '
      + 'totalChapterNum, latestChapterTitle, durChapterTime FROM books WHERE ' + COND_NOT_SHELF);
  }

  /**
   * 被单本隐藏的书（书架上看不见，但仍在库里）。
   *
   * 给书架的「显示隐藏的书」入口用：没有这个出口，隐藏就是单向操作，
   * 用户永远找不回自己藏起来的书。
   */
  async flowHiddenBooks(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books WHERE ' + HIDDEN_BOOK_FILTER
      + ' AND ' + COND_NOT_SHELF);
  }

  /** books 表的失效信号（书数），供 Repository 判断是否需要重查 */
  async flowBookCount(): Promise<number> {
    return this.queryNumber('SELECT COUNT(*) FROM books');
  }

  /** 单本书（Flow → 一次性） */
  async flowGetBook(bookUrl: string): Promise<Book | null> {
    return this.queryBookOrNull('SELECT * FROM books WHERE bookUrl = ?', [bookUrl]);
  }

  /** 对应 Kotlin getBook(name: String, author: String)（ArkTS 禁重载，故改名） */
  async getBookByNameAuthor(name: string, author: string): Promise<Book | null> {
    return this.queryBookOrNull('SELECT * FROM books WHERE name = ? and author = ?', [name, author]);
  }

  /** 书架里用到的书源（distinct，排除本地书源与 webDav 书源） */
  async getAllUseBookSource(): Promise<BookSource[]> {
    return this.querySources('select distinct bs.* from books, book_sources bs '
      + "where origin == bookSourceUrl and origin not like '" + BOOK_LOCAL_TAG + "%' "
      + "and origin not like '" + BOOK_ORIGIN_WEB_DAV_TAG + "%'");
  }

  /** 按书名 + 书源取书 */
  async getBookByOrigin(name: string, origin: string): Promise<Book | null> {
    return this.queryBookOrNull('SELECT * FROM books WHERE name = ? and origin = ?', [name, origin]);
  }

  /* ─────────── 聚合值（Kotlin 的 @get:Query 属性） ─────────── */

  /** val noGroupSize: Int */
  async getNoGroupSize(): Promise<number> {
    return this.queryNumber('select count(bookUrl) from books where (SELECT sum(groupId) FROM book_groups)');
  }

  /** val webBooks: List<Book> */
  async getWebBooks(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books where ' + COND_NOT_LOCAL);
  }

  /** val hasUpdateBooks: List<Book> */
  async getHasUpdateBooks(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books where ' + COND_NOT_LOCAL + ' and canUpdate = 1');
  }

  /** val all: List<Book>（与 getAll() 区别：这是 Kotlin 的派生属性） */
  async getEveryBook(): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books');
  }

  /** 按类型位取在线书 */
  async getByTypeOnLine(type: number): Promise<Book[]> {
    return this.queryBooks('SELECT * FROM books where type & ? > 0 and ' + COND_NOT_LOCAL, [type]);
  }

  /** val lastReadBook: Book? */
  async getLastReadBook(): Promise<Book | null> {
    return this.queryBookOrNull('SELECT * FROM books where ' + COND_TEXT
      + ' ORDER BY durChapterTime DESC limit 1');
  }

  /** val lastReadBookForReader: Book? —— 阅读器快捷入口也要能打开本地漫画（含旧 CBZ 记录） */
  async getLastReadBookForReader(): Promise<Book | null> {
    return this.queryBookOrNull('SELECT * FROM books WHERE ' + COND_TEXT
      + ' OR ((type & ' + BOOK_TYPE_FLAG_LOCAL + ' > 0'
      + " OR (type = 0 AND (origin = '" + BOOK_LOCAL_TAG + "' OR instr(origin, '"
      + BOOK_ORIGIN_WEB_DAV_TAG + "') = 1)))"
      + ' AND (type & ' + BOOK_TYPE_FLAG_IMAGE + " > 0 OR lower(originName) LIKE '%.cbz'))"
      + ' ORDER BY durChapterTime DESC LIMIT 1');
  }

  /** val allBookUrls: List<String> */
  async getAllBookUrls(): Promise<string[]> {
    return this.queryTextList('SELECT bookUrl FROM books');
  }

  /** val allBookCount: Int */
  async getAllBookCount(): Promise<number> {
    return this.queryNumber('SELECT COUNT(*) FROM books');
  }

  /** val minOrder: Int */
  async getMinOrder(): Promise<number> {
    return this.queryNumber('select min(`order`) from books');
  }

  /** val maxOrder: Int */
  async getMaxOrder(): Promise<number> {
    return this.queryNumber('select max(`order`) from books');
  }

  /* ─────────── 存在性判断 ─────────── */

  /** 对应 Kotlin has(bookUrl: String) */
  async has(bookUrl: string): Promise<boolean> {
    return (await this.queryNumber('select exists(select 1 from books where bookUrl = ?)', [bookUrl])) !== 0;
  }

  /** 对应 Kotlin has(name: String, author: String)（ArkTS 禁重载，故改名） */
  async hasByNameAuthor(name: string, author: string): Promise<boolean> {
    return (await this.queryNumber('select exists(select 1 from books where name = ? and author = ?)',
      [name, author])) !== 0;
  }

  /** 本地书是否已存在同名文件（异地来源按后缀匹配） */
  async hasFile(fileName: string): Promise<boolean> {
    return (await this.queryNumber('select exists(select 1 from books where ' + COND_LOCAL
      + ' and (originName = ? or (origin != \'' + BOOK_LOCAL_TAG + '\' and origin like \'%\' || ?)))',
      [fileName, fileName])) !== 0;
  }

  /* ─────────── 写入 ─────────── */

  /** @Insert(onConflict = REPLACE)（Kotlin vararg → 数组） */
  async insert(books: Book[]): Promise<void> {
    if (books.length === 0) {
      return;
    }
    await this.inTransaction(async () => {
      for (const book of books) {
        await this.exec(BOOK_INSERT_SQL, bookValues(book));
      }
    });
  }

  /** @Update（按主键 bookUrl 全字段写入） */
  async update(books: Book[]): Promise<void> {
    if (books.length === 0) {
      return;
    }
    await this.inTransaction(async () => {
      for (const book of books) {
        await this.exec(BOOK_UPDATE_SQL, bookUpdateValues(book));
      }
    });
  }

  /**
   * 只回写字数列，且仅当该字段当前仍为空时才写（不能用 update：那是全字段写入，
   * 会用内存快照盖掉并发写回的阅读进度）。
   * @returns 实际更新行数；0 表示期间已有值，调用方不应计入「已更新」。
   */
  async upWordCount(bookUrl: string, wordCount: string): Promise<number> {
    const where = "bookUrl = ? and (wordCount is null or trim(wordCount) = '')";
    let affected: number = 0;
    await runStoreTransaction(this.store, async (): Promise<void> => {
      affected = await this.queryNumber('SELECT COUNT(*) FROM books WHERE ' + where, [bookUrl]);
      if (affected > 0) {
        await this.exec('update books set wordCount = ? where ' + where, [wordCount, bookUrl]);
      }
    });
    return affected;
  }

  /**
   * 只改 type 列。
   *
   * 不能用 update()：那是按主键的**全字段**写入，会用内存快照盖掉
   * 并发写回的阅读进度（upWordCount 那条注释踩过同一个坑）。
   */
  async updateBookType(bookUrl: string, type: number): Promise<void> {
    await this.exec('update books set type = ? where bookUrl = ?', [type, bookUrl]);
  }

  /** @Delete（按主键 bookUrl 删除） */
  async delete(books: Book[]): Promise<void> {
    if (books.length === 0) {
      return;
    }
    await this.inTransaction(async () => {
      for (const book of books) {
        await this.exec('DELETE FROM books WHERE bookUrl = ?', [book.bookUrl]);
      }
    });
  }

  /** 清空书架表 */
  async deleteAll(): Promise<void> {
    await this.exec('DELETE FROM books');
  }

  /** @Transaction replace：先删旧书再插新书 */
  async replace(oldBook: Book, newBook: Book): Promise<void> {
    await this.inTransaction(async () => {
      await this.exec('DELETE FROM books WHERE bookUrl = ?', [oldBook.bookUrl]);
      await this.exec(BOOK_INSERT_SQL, bookValues(newBook));
    });
  }

  /** @Transaction replaceAll：清空后整体重写（备份恢复用） */
  async replaceAll(books: Book[]): Promise<void> {
    await this.inTransaction(async () => {
      await this.exec('DELETE FROM books');
      for (const book of books) {
        await this.exec(BOOK_INSERT_SQL, bookValues(book));
      }
    });
  }

  /* ─────────── 进度 / 同步时间 ─────────── */

  /** 只更新阅读位置 */
  async upProgress(bookUrl: string, pos: number): Promise<void> {
    await this.exec('update books set durChapterPos = ? where bookUrl = ?', [pos, bookUrl]);
  }

  /** 更新阅读进度并清零「发现新章数」 */
  async upReadProgress(bookUrl: string, durChapterIndex: number, durChapterPos: number,
    durChapterTime: number): Promise<void> {
    await this.exec('update books set lastCheckCount = 0, durChapterIndex = ?, durChapterPos = ?, '
      + 'durChapterTime = ? where bookUrl = ?', [durChapterIndex, durChapterPos, durChapterTime, bookUrl]);
  }

  /** 朗读进度（含章节标题） */
  async upReadAloudProgress(bookUrl: string, chapterIndex: number, chapterPosition: number,
    chapterTitle: string | null, updatedAt: number): Promise<void> {
    await this.exec('UPDATE books SET lastCheckCount = 0, durChapterIndex = ?, durChapterPos = ?, '
      + 'durChapterTitle = ?, durChapterTime = ? WHERE bookUrl = ?',
      [chapterIndex, chapterPosition, chapterTitle, updatedAt, bookUrl]);
  }

  /** 视频播放进度 */
  async upVideoPlayProgress(bookUrl: string, index: number, pos: number,
    chapterTitle: string | null, time: number): Promise<void> {
    await this.exec('UPDATE books SET lastCheckCount = 0, durChapterIndex = ?, durChapterPos = ?, '
      + 'durChapterTitle = ?, durChapterTime = ? WHERE bookUrl = ?',
      [index, pos, chapterTitle, time, bookUrl]);
  }

  /** 同步时间只前进不后退 */
  async upSyncTime(bookUrl: string, syncTime: number): Promise<void> {
    await this.exec('UPDATE books SET syncTime = ? WHERE bookUrl = ? AND syncTime < ?',
      [syncTime, bookUrl, syncTime]);
  }

  /* ─────────── 分组位操作 ─────────── */

  /** 把书从旧分组整体挪到新分组 */
  async upGroup(oldGroupId: number, newGroupId: number): Promise<void> {
    await this.exec('update books set `group` = ? where `group` = ?', [newGroupId, oldGroupId]);
  }

  /** 从分组掩码里去掉某一位 */
  async removeGroup(group: number): Promise<void> {
    await this.exec('update books set `group` = `group` - ? where `group` & ? > 0', [group, group]);
  }

  /* ─────────── 系列（书架折叠收纳） ─────────── */

  /** 写单本的系列归属与卷序 */
  async upSeries(bookUrl: string, seriesId: string, seriesOrder: number): Promise<void> {
    await this.exec('update books set seriesId = ?, seriesOrder = ? where bookUrl = ?',
      [seriesId, seriesOrder, bookUrl]);
  }

  /** 系列改名（整组同步） */
  async renameSeries(oldName: string, newName: string): Promise<void> {
    await this.exec('update books set seriesId = ? where seriesId = ?', [newName, oldName]);
  }

  /** 解散系列：seriesId 置 NULL（Kotlin 就是写 null，读回时按 '' 处理） */
  async clearSeries(seriesName: string): Promise<void> {
    await this.exec('update books set seriesId = null, seriesOrder = 0 where seriesId = ?', [seriesName]);
  }

  /** 把指定书籍移出系列 */
  async clearSeriesForBooks(bookUrls: string[]): Promise<void> {
    if (bookUrls.length === 0) {
      return;
    }
    await this.exec('update books set seriesId = null, seriesOrder = 0 where bookUrl in ('
      + sqlPlaceholders(bookUrls.length) + ')', textArgs(bookUrls));
  }

  /** 全部系列名（去重，排除空串与 NULL） */
  async getAllSeriesNames(): Promise<string[]> {
    return this.queryTextList("select distinct seriesId from books where seriesId != '' and seriesId is not null");
  }

  /** 系列内最大卷序；无成员时 -1 */
  async maxSeriesOrder(seriesName: string): Promise<number> {
    return this.queryNumber('select ifnull(max(seriesOrder), -1) from books where seriesId = ?', [seriesName]);
  }

  /** @Transaction assignSeries：按传入顺序连续写卷序 */
  async assignSeries(bookUrls: string[], seriesId: string, startOrder: number): Promise<void> {
    if (bookUrls.length === 0) {
      return;
    }
    await this.inTransaction(async () => {
      for (let i = 0; i < bookUrls.length; i++) {
        await this.exec('update books set seriesId = ?, seriesOrder = ? where bookUrl = ?',
          [seriesId, startOrder + i, bookUrls[i]]);
      }
    });
  }

  /** 清理未上架的临时书籍 */
  async deleteNotShelfBook(): Promise<void> {
    await this.exec('delete from books where type & ' + BOOK_TYPE_FLAG_NOT_SHELF + ' > 0');
  }

  /* ─────────── 分组预览 / 计数 ─────────── */

  /** 公开书架书数 */
  async flowAllBookShelfCount(): Promise<number> {
    return this.queryNumber('SELECT COUNT(*) FROM books WHERE ' + SHELF_VISIBLE_FILTER);
  }

  /** 全部内置分组的书数（一条 UNION ALL，groupIds 与 BookGroup 常量一致） */
  async flowSystemGroupCounts(): Promise<GroupBookCount[]> {
    const sql = 'SELECT ' + BOOK_GROUP_ID_ALL + ' AS groupId, COUNT(*) AS count FROM books WHERE '
      + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_ROOT + ', COUNT(*) FROM books WHERE ' + COND_TEXT
      + ' AND ' + COND_NOT_LOCAL + ' AND ' + COND_NO_PUBLIC_GROUP + ' AND ' + SHELF_VISIBLE_FILTER
      + ' AND ' + COND_ROOT_EXTRA
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_LOCAL + ', COUNT(*) FROM books WHERE ' + COND_LOCAL
      + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_AUDIO + ', COUNT(*) FROM books WHERE ' + COND_AUDIO
      + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_VIDEO + ', COUNT(*) FROM books WHERE ' + COND_VIDEO
      + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_NET_NONE + ', COUNT(*) FROM books WHERE ' + COND_NET_NO_GROUP
      + ' AND ' + COND_NO_PUBLIC_GROUP + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_LOCAL_NONE + ', COUNT(*) FROM books WHERE ' + COND_LOCAL
      + ' AND ' + COND_NO_PUBLIC_GROUP + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_MANGA + ', COUNT(*) FROM books WHERE ' + COND_IMAGE
      + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_TEXT + ', COUNT(*) FROM books WHERE ' + COND_TEXT
      + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_ERROR + ', COUNT(*) FROM books WHERE ' + COND_UPDATE_ERROR
      + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_UNREAD + ', COUNT(*) FROM books WHERE ' + COND_UNREAD
      + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_READING + ', COUNT(*) FROM books WHERE ' + COND_READING
      + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_READ_FINISHED + ', COUNT(*) FROM books WHERE ' + COND_READ_FINISHED
      + ' AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_READ_FINISHED_UPDATE + ', COUNT(*) FROM books WHERE '
      + COND_READ_FINISHED + ' AND canUpdate = 1 AND ' + SHELF_VISIBLE_FILTER
      + ' UNION ALL SELECT ' + BOOK_GROUP_ID_READ_FINISHED_COMPLETE + ', COUNT(*) FROM books WHERE '
      + COND_READ_FINISHED + ' AND canUpdate = 0 AND ' + SHELF_VISIBLE_FILTER;
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, []);
    const list: GroupBookCount[] = [];
    try {
      while (rs.goToNextRow()) {
        const r = new DaoRowReader(rs);
        const item = new GroupBookCount();
        item.groupId = r.number('groupId');
        item.count = r.number('count');
        list.push(item);
      }
    } finally {
      rs.close();
    }
    return list;
  }

  /** 用户分组书数（私密分组不过滤） */
  async flowUserGroupBookCount(groupId: number): Promise<number> {
    return this.queryNumber('SELECT COUNT(*) FROM books WHERE (`group` & ?) > 0'
      + ' AND ((SELECT isPrivate FROM book_groups WHERE groupId = ?) = 1 OR ' + SHELF_VISIBLE_FILTER + ')',
      [groupId, groupId]);
  }

  /** 分组预览派发（每个分组取 10 本） */
  async flowGroupPreview(groupId: number): Promise<BookShelfItem[]> {
    const list = await this.flowGroupPreviewRaw(groupId);
    return BookDao.filterNotShelfItem(list);
  }

  private async flowGroupPreviewRaw(groupId: number): Promise<BookShelfItem[]> {
    switch (groupId) {
      case BOOK_GROUP_ID_ROOT:
        return this.flowBookShelfRootPreview();
      case BOOK_GROUP_ID_ALL:
        return this.flowBookShelfPreview();
      case BOOK_GROUP_ID_LOCAL:
        return this.flowBookShelfLocalPreview();
      case BOOK_GROUP_ID_AUDIO:
        return this.flowBookShelfAudioPreview();
      case BOOK_GROUP_ID_NET_NONE:
        return this.flowBookShelfNetNoGroupPreview();
      case BOOK_GROUP_ID_LOCAL_NONE:
        return this.flowBookShelfLocalNoGroupPreview();
      case BOOK_GROUP_ID_MANGA:
        return this.flowBookShelfMangaPreview();
      case BOOK_GROUP_ID_VIDEO:
        return this.flowBookShelfVideoPreview();
      case BOOK_GROUP_ID_TEXT:
        return this.flowBookShelfTextPreview();
      case BOOK_GROUP_ID_ERROR:
        return this.flowBookShelfUpdateErrorPreview();
      case BOOK_GROUP_ID_UNREAD:
        return this.flowBookShelfUnreadPreview();
      case BOOK_GROUP_ID_READING:
        return this.flowBookShelfReadingPreview();
      case BOOK_GROUP_ID_READ_FINISHED:
        return this.flowBookShelfReadFinishedPreview();
      case BOOK_GROUP_ID_READ_FINISHED_UPDATE:
        return this.flowBookShelfReadFinishedUpdatePreview();
      case BOOK_GROUP_ID_READ_FINISHED_COMPLETE:
        return this.flowBookShelfReadFinishedCompletePreview();
      default:
        return this.flowBookShelfPreviewByUserGroup(groupId);
    }
  }

  async flowBookShelfPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + SHELF_VISIBLE_FILTER + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfRootPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_TEXT + ' AND ' + COND_NOT_LOCAL
      + ' AND ' + COND_NO_PUBLIC_GROUP + ' AND ' + SHELF_VISIBLE_FILTER + ' AND ' + COND_ROOT_EXTRA
      + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfLocalPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_LOCAL + ' AND ' + SHELF_VISIBLE_FILTER
      + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfAudioPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_AUDIO + ' AND ' + SHELF_VISIBLE_FILTER
      + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfNetNoGroupPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_NET_NO_GROUP
      + ' AND ' + COND_NO_PUBLIC_GROUP + ' AND ' + SHELF_VISIBLE_FILTER + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfLocalNoGroupPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_LOCAL
      + ' AND ' + COND_NO_PUBLIC_GROUP + ' AND ' + SHELF_VISIBLE_FILTER + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfMangaPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_IMAGE + ' AND ' + SHELF_VISIBLE_FILTER
      + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfVideoPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_VIDEO + ' AND ' + SHELF_VISIBLE_FILTER
      + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfTextPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_TEXT + ' AND ' + SHELF_VISIBLE_FILTER
      + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfUpdateErrorPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_UPDATE_ERROR + ' AND ' + SHELF_VISIBLE_FILTER
      + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfUnreadPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_UNREAD + ' AND ' + SHELF_VISIBLE_FILTER
      + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfReadingPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_READING + ' AND ' + SHELF_VISIBLE_FILTER
      + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfReadFinishedPreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_READ_FINISHED + ' AND ' + SHELF_VISIBLE_FILTER
      + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfReadFinishedUpdatePreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_READ_FINISHED + ' AND canUpdate = 1 AND '
      + SHELF_VISIBLE_FILTER + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfReadFinishedCompletePreview(): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE ' + COND_READ_FINISHED + ' AND canUpdate = 0 AND '
      + SHELF_VISIBLE_FILTER + SHELF_PREVIEW_TAIL);
  }

  async flowBookShelfPreviewByUserGroup(groupId: number): Promise<BookShelfItem[]> {
    return this.queryShelf(SHELF_SELECT + 'WHERE (`group` & ?) > 0'
      + ' AND ((SELECT isPrivate FROM book_groups WHERE groupId = ?) = 1 OR ' + SHELF_VISIBLE_FILTER + ')'
      + SHELF_PREVIEW_TAIL, [groupId, groupId]);
  }

  /* ─────────── 私密书籍标记 ─────────── */

  /** 单本标记为私密的书 URL（私密判定还要并上所属私密分组，见 privateFacts） */
  async flowPrivateBookUrls(): Promise<string[]> {
    return this.queryTextList('SELECT bookUrl FROM books WHERE isPrivate = 1');
  }

  /** 私密判定事实：单本标记 ∪ 所属私密分组；顺带取回分组掩码供分组授权复用 */
  async privateFacts(bookUrl: string): Promise<PrivateBookFacts> {
    const sql = 'SELECT CASE WHEN '
      + 'COALESCE((SELECT isPrivate FROM books WHERE bookUrl = ?), 0) = 1 '
      + 'OR (' + PRIVATE_GROUP_MASK + ' & COALESCE((SELECT `group` FROM books WHERE bookUrl = ?), 0)) <> 0 '
      + "THEN 1 ELSE 0 END AS isPrivate, "
      + 'COALESCE((SELECT `group` FROM books WHERE bookUrl = ?), 0) AS groupMask';
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, [bookUrl, bookUrl, bookUrl]);
    const facts = new PrivateBookFacts();
    try {
      if (rs.goToNextRow()) {
        const r = new DaoRowReader(rs);
        facts.isPrivate = r.flag('isPrivate');
        facts.groupMask = r.number('groupMask');
      }
    } finally {
      rs.close();
    }
    return facts;
  }

  /** 批量设置/取消单本私密标记 */
  async setBooksPrivate(bookUrls: string[], isPrivate: boolean): Promise<void> {
    if (bookUrls.length === 0) {
      return;
    }
    const args: Array<relationalStore.ValueType> = [isPrivate ? 1 : 0];
    const tail = textArgs(bookUrls);
    for (let i = 0; i < tail.length; i++) {
      args.push(tail[i]);
    }
    await this.exec('UPDATE books SET isPrivate = ? WHERE bookUrl IN (' + sqlPlaceholders(bookUrls.length) + ')',
      args);
  }
}
