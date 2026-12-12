/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/dao/BookChapterDao.kt（4151 B / 94 行）
 *
 * 差异（SQL 逐条对齐原文件的 @Query，仅把命名参数 `:x` 改成 `?` 顺序绑定）：
 *   · Room @Dao interface → 普通 class；store 由构造参数注入（relationalStore.RdbStore），
 *     本文件不 import data/db/DbProvider，只发 SQL
 *   · kotlinx Flow<List<BookChapter>>（getChapterListFlow）→ Promise<BookChapter[]> 一次性查询，
 *     方法名保留以便 1:1 对照；变更后重查由 Repository 层负责
 *   · suspend fun → async 方法；@Insert(REPLACE)/@Update → INSERT OR REPLACE / UPDATE ... WHERE 复合主键
 *     (url, bookUrl)；@Transaction updateWordCounts → beginTransaction / commit / rollBack
 *   · Kotlin 的方法重载 → ArkTS 禁重载，拆成不同名字并逐个标注原签名：
 *       search(bookUrl, key) / search(bookUrl, key, start, end)      → search / searchInRange
 *       getChapterList(bookUrl) / getChapterList(bookUrls)           → getChapterList / getChapterListByBooks
 *       getChapterList(bookUrl, start, end)                          → getChapterListInRange
 *       getChapter(bookUrl, index) / getChapter(bookUrl, title)      → getChapterByIndex / getChapterByTitle
 *   · vararg BookChapter → 数组参数；List<String> → string[]
 *   · 返回值一律映射成 core/BookChapter 或本文件的投影类型（BookChapterCacheInfo /
 *     ChapterWordCount / ChapterWordCountUpdate，原在 data/model/，不属于 core 层）
 *   · Kotlin 的 `String?` / `Long?`：写入传 null（ValueType 允许），读回 null ≡ '' / 0
 *   · 外键 chapters.bookUrl → books.bookUrl ON DELETE CASCADE 需要连接级 PRAGMA foreign_keys=ON，
 *     由 DbProvider 在开库时设置，DAO 不重复处理
 */
import { relationalStore } from '@kit.ArkData';
import { runStoreTransaction } from '../db/StoreTransaction';
import { BookChapter } from '../../core/BookChapter';
import { DaoRowReader, nullIfEmpty } from './BookDao';

/* ═══════════ 表 / 列集合 ═══════════ */

/** chapters 表名 */
export const CHAPTER_TABLE: string = 'chapters';

/** chapters 表全部列（顺序与 entities/BookChapter.kt 一致） */
const CHAPTER_COLUMNS: string[] = [
  'url', 'title', 'isVolume', 'tocLevel', 'baseUrl', 'bookUrl', '`index`', 'isVip', 'isPay',
  'resourceUrl', 'tag', 'wordCount', 'start', 'end', 'startFragmentId', 'endFragmentId',
  'variable', 'reviewImg'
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

/** @Insert(onConflict = REPLACE) 的等价语句 */
const CHAPTER_INSERT_SQL: string = 'INSERT OR REPLACE INTO chapters (' + CHAPTER_COLUMNS.join(', ')
  + ') VALUES (' + sqlPlaceholders(CHAPTER_COLUMNS.length) + ')';

/** @Update 的等价语句：复合主键 (url, bookUrl)，其余列全字段写入 */
const CHAPTER_UPDATE_SQL: string = 'UPDATE chapters SET '
  + CHAPTER_COLUMNS.slice(2).map((c: string) => c + ' = ?').join(', ')
  + ' WHERE url = ? AND bookUrl = ?';

/* ═══════════ 投影类型（原在 legado data/model/，不属于 core 层） ═══════════ */

/** 目录缓存维护用的轻量行，对应 data/model/BookChapterCacheInfo.kt */
export class BookChapterCacheInfo {
  url: string = '';
  title: string = '';
  isVolume: boolean = false;
  index: number = 0;
}

/** 章节字数，对应 data/model/ChapterWordCount.kt */
export class ChapterWordCount {
  url: string = '';
  /** 字数描述（书源常给「3000字」这类字符串） */
  wordCount: string = '';
}

/** 一次批量字数回写的单行参数，对应 data/model/ChapterWordCountUpdate.kt */
export class ChapterWordCountUpdate {
  bookUrl: string = '';
  url: string = '';
  wordCount: string = '';

  constructor(bookUrl: string = '', url: string = '', wordCount: string = '') {
    this.bookUrl = bookUrl;
    this.url = url;
    this.wordCount = wordCount;
  }
}

/* ═══════════ ResultSet → 实体 ═══════════ */

/** 一行 → BookChapter */
function readBookChapter(rs: relationalStore.ResultSet): BookChapter {
  const r = new DaoRowReader(rs);
  const chapter = new BookChapter();
  chapter.url = r.text('url');
  chapter.title = r.text('title');
  chapter.isVolume = r.flag('isVolume');
  chapter.tocLevel = r.number('tocLevel');
  chapter.baseUrl = r.text('baseUrl');
  chapter.bookUrl = r.text('bookUrl');
  chapter.index = r.number('index');
  chapter.isVip = r.flag('isVip');
  chapter.isPay = r.flag('isPay');
  chapter.resourceUrl = r.text('resourceUrl');
  chapter.tag = r.text('tag');
  chapter.wordCount = r.text('wordCount');
  chapter.start = r.number('start');
  chapter.end = r.number('end');
  chapter.startFragmentId = r.text('startFragmentId');
  chapter.endFragmentId = r.text('endFragmentId');
  chapter.variable = r.text('variable');
  chapter.reviewImg = r.text('reviewImg');
  return chapter;
}

/** 一行 → BookChapterCacheInfo */
function readCacheInfo(rs: relationalStore.ResultSet): BookChapterCacheInfo {
  const r = new DaoRowReader(rs);
  const info = new BookChapterCacheInfo();
  info.url = r.text('url');
  info.title = r.text('title');
  info.isVolume = r.flag('isVolume');
  info.index = r.number('index');
  return info;
}

/** 一行 → ChapterWordCount */
function readWordCount(rs: relationalStore.ResultSet): ChapterWordCount {
  const r = new DaoRowReader(rs);
  const item = new ChapterWordCount();
  item.url = r.text('url');
  item.wordCount = r.text('wordCount');
  return item;
}

/**
 * BookChapter → INSERT/UPDATE 的绑定值（顺序必须与 CHAPTER_COLUMNS 一致）。
 * Kotlin 里是 `String?` 的列走 nullIfEmpty（'' ≡ null，写库还原成 NULL）；
 * start / end 是 `Long?`，按 core/BookChapter.ets 的约定统一写 0（0 ≡ 未定位），
 * 不做 NULL 化——否则 `start = start + :diff` 会一路传播 NULL。
 */
function chapterValues(chapter: BookChapter): Array<relationalStore.ValueType> {
  const v: Array<relationalStore.ValueType> = [];
  v.push(chapter.url);
  v.push(chapter.title);
  v.push(chapter.isVolume ? 1 : 0);
  v.push(chapter.tocLevel);
  v.push(chapter.baseUrl);
  v.push(chapter.bookUrl);
  v.push(chapter.index);
  v.push(chapter.isVip ? 1 : 0);
  v.push(chapter.isPay ? 1 : 0);
  v.push(nullIfEmpty(chapter.resourceUrl));
  v.push(nullIfEmpty(chapter.tag));
  v.push(nullIfEmpty(chapter.wordCount));
  v.push(chapter.start);
  v.push(chapter.end);
  v.push(nullIfEmpty(chapter.startFragmentId));
  v.push(nullIfEmpty(chapter.endFragmentId));
  v.push(nullIfEmpty(chapter.variable));
  v.push(nullIfEmpty(chapter.reviewImg));
  return v;
}

/** UPDATE 的绑定值：跳过复合主键 url / bookUrl，末尾补 WHERE 的两个键 */
function chapterUpdateValues(chapter: BookChapter): Array<relationalStore.ValueType> {
  const all = chapterValues(chapter);
  const out: Array<relationalStore.ValueType> = [];
  for (let i = 2; i < all.length; i++) {
    out.push(all[i]);
  }
  out.push(chapter.url);
  out.push(chapter.bookUrl);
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

/* ═══════════ BookChapterDao ═══════════ */

export class BookChapterDao {
  private store: relationalStore.RdbStore;

  /** store 由调用方（DbProvider / Repository）注入，DAO 不自己开库 */
  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  /* ─────────── 内部：查询 / 执行 / 事务 ─────────── */

  private async exec(sql: string, args: Array<relationalStore.ValueType> = []): Promise<void> {
    await this.store.executeSql(sql, args);
  }

  private async queryChapters(sql: string, args: Array<relationalStore.ValueType> = []): Promise<BookChapter[]> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    const list: BookChapter[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(readBookChapter(rs));
      }
    } finally {
      rs.close();
    }
    return list;
  }

  private async queryChapterOrNull(sql: string,
    args: Array<relationalStore.ValueType> = []): Promise<BookChapter | null> {
    const list = await this.queryChapters(sql, args);
    return list.length > 0 ? list[0] : null;
  }

  /** 对应 Room 的 @Transaction */
  private async inTransaction(work: () => Promise<void>): Promise<void> {
    // 统一走共享事务守卫：仓储层已开事务时内层直接复用，避免嵌套 BEGIN（P0-1）
    await runStoreTransaction(this.store, work);
  }

  /* ─────────── 查询 ─────────── */

  /** @Query("SELECT * FROM chapters where bookUrl = :bookUrl and title like '%'||:key||'%' order by `index`") */
  async search(bookUrl: string, key: string): Promise<BookChapter[]> {
    return this.queryChapters("SELECT * FROM chapters where bookUrl = ? and title like '%'||?||'%'"
      + ' order by `index`', [bookUrl, key]);
  }

  /** 带索引区间的搜索（Kotlin 重载 search(bookUrl, key, start, end)，ArkTS 禁重载故改名） */
  async searchInRange(bookUrl: string, key: string, start: number, end: number): Promise<BookChapter[]> {
    return this.queryChapters("SELECT * FROM chapters where bookUrl = ? and `index` >= ? and `index` <= ?"
      + " and title like '%'||?||'%' order by `index`", [bookUrl, start, end, key]);
  }

  /** @Query("select * from chapters where bookUrl = :bookUrl order by `index`") */
  async getChapterList(bookUrl: string): Promise<BookChapter[]> {
    return this.queryChapters('select * from chapters where bookUrl = ? order by `index`', [bookUrl]);
  }

  /**
   * 缓存维护批量读取：一次 IN 查询覆盖一批书（Kotlin 重载 getChapterList(bookUrls: List<String>)）。
   * 调用方必须分批（SQLite 绑定参数上限 999）。
   */
  async getChapterListByBooks(bookUrls: string[]): Promise<BookChapter[]> {
    if (bookUrls.length === 0) {
      return [];
    }
    return this.queryChapters('select * from chapters where bookUrl in ('
      + sqlPlaceholders(bookUrls.length) + ') order by `index`', textArgs(bookUrls));
  }

  /** 目录缓存维护：只取 url / title / isVolume / index */
  async getChapterCacheInfoList(bookUrl: string): Promise<BookChapterCacheInfo[]> {
    const rs: relationalStore.ResultSet = await this.store.querySql(
      'select url, title, isVolume, `index` from chapters where bookUrl = ? order by `index`', [bookUrl]);
    const list: BookChapterCacheInfo[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(readCacheInfo(rs));
      }
    } finally {
      rs.close();
    }
    return list;
  }

  /** 已算出字数的章节（wordCount 非空非空串） */
  async getChapterWordCounts(bookUrl: string): Promise<ChapterWordCount[]> {
    const rs: relationalStore.ResultSet = await this.store.querySql(
      "select url, wordCount from chapters where bookUrl = ? and wordCount is not null and wordCount != ''",
      [bookUrl]);
    const list: ChapterWordCount[] = [];
    try {
      while (rs.goToNextRow()) {
        list.push(readWordCount(rs));
      }
    } finally {
      rs.close();
    }
    return list;
  }

  /** Kotlin 的 Flow 查询，这里是一次性读取（需要监听请由 Repository 层重查） */
  async getChapterListFlow(bookUrl: string): Promise<BookChapter[]> {
    return this.queryChapters('select * from chapters where bookUrl = ? order by `index`', [bookUrl]);
  }

  /** 索引区间内的章节（Kotlin 重载 getChapterList(bookUrl, start, end)，ArkTS 禁重载故改名） */
  async getChapterListInRange(bookUrl: string, start: number, end: number): Promise<BookChapter[]> {
    return this.queryChapters('select * from chapters where bookUrl = ? and `index` >= ? and `index` <= ?'
      + ' order by `index`', [bookUrl, start, end]);
  }

  /** 按索引取单章（Kotlin getChapter(bookUrl, index)） */
  async getChapterByIndex(bookUrl: string, index: number): Promise<BookChapter | null> {
    return this.queryChapterOrNull('select * from chapters where bookUrl = ? and `index` = ?',
      [bookUrl, index]);
  }

  /** 按标题取单章（Kotlin getChapter(bookUrl, title)） */
  async getChapterByTitle(bookUrl: string, title: string): Promise<BookChapter | null> {
    return this.queryChapterOrNull('select * from chapters where bookUrl = ? and `title` = ?',
      [bookUrl, title]);
  }

  /** 章节总数（含卷名） */
  async getChapterCount(bookUrl: string): Promise<number> {
    return this.queryCount('select count(url) from chapters where bookUrl = ?', [bookUrl]);
  }

  /** 卷名数量 */
  async getVolumeCount(bookUrl: string): Promise<number> {
    return this.queryCount('select count(url) from chapters where bookUrl = ? and isVolume = 1', [bookUrl]);
  }

  /**
   * 按书籍唯一标识 + 章节索引查章节标题（Kotlin suspend getChapterTitleByUrlAndIndex）。
   * 查不到返回 null（与 Kotlin 的 String? 一致）。
   */
  async getChapterTitleByUrlAndIndex(bookUrl: string, chapterIndex: number): Promise<string | null> {
    const rs: relationalStore.ResultSet = await this.store.querySql(
      'SELECT title FROM chapters WHERE bookUrl = ? AND `index` = ?', [bookUrl, chapterIndex]);
    try {
      if (rs.goToNextRow() && !rs.isColumnNull(0)) {
        return rs.getString(0);
      }
    } finally {
      rs.close();
    }
    return null;
  }

  private async queryCount(sql: string, args: Array<relationalStore.ValueType> = []): Promise<number> {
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

  /* ─────────── 写入 ─────────── */

  /** @Insert(onConflict = REPLACE)（Kotlin vararg → 数组），整批一个事务 */
  async insert(chapters: BookChapter[]): Promise<void> {
    if (chapters.length === 0) {
      return;
    }
    await this.inTransaction(async () => {
      for (const chapter of chapters) {
        await this.exec(CHAPTER_INSERT_SQL, chapterValues(chapter));
      }
    });
  }

  /** @Update（按复合主键 (url, bookUrl) 全字段写入） */
  async update(chapters: BookChapter[]): Promise<void> {
    if (chapters.length === 0) {
      return;
    }
    await this.inTransaction(async () => {
      for (const chapter of chapters) {
        await this.exec(CHAPTER_UPDATE_SQL, chapterUpdateValues(chapter));
      }
    });
  }

  /** 删除某本书的全部章节（外键 CASCADE 也会走这条路径之外的方式） */
  async delByBook(bookUrl: string): Promise<void> {
    await this.exec('delete from chapters where bookUrl = ?', [bookUrl]);
  }

  /** 删除单章（按复合主键 (bookUrl, url)）——章节直链重签名后换主键用 */
  async deleteByUrl(bookUrl: string, url: string): Promise<void> {
    await this.exec('delete from chapters where bookUrl = ? and url = ?', [bookUrl, url]);
  }

  /** 回写单章字数 */
  async upWordCount(bookUrl: string, url: string, wordCount: string): Promise<void> {
    await this.exec('update chapters set wordCount = ? where bookUrl = ? and url = ?',
      [wordCount, bookUrl, url]);
  }

  /**
   * 批量回写章节字数：整批一个事务（逐条调用 upWordCount 会让每条 SQL 各提交一次，
   * 几十万章时是这个阶段的主导成本）。调用方分批调用即可既批量提交又避免超长事务锁库。
   */
  async updateWordCounts(updates: ChapterWordCountUpdate[]): Promise<void> {
    if (updates.length === 0) {
      return;
    }
    await this.inTransaction(async () => {
      for (const item of updates) {
        await this.exec('update chapters set wordCount = ? where bookUrl = ? and url = ?',
          [item.wordCount, item.bookUrl, item.url]);
      }
    });
  }

  /** 索引位移（插入 / 删除章节后整体平移 start / end 偏移） */
  async updateOffsets(bookUrl: string, index: number, diff: number): Promise<void> {
    await this.exec('update chapters set start = start + ?, end = end + ? where bookUrl = ? and `index` > ?',
      [diff, diff, bookUrl, index]);
  }
}
