/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/dao/ReadRecordDao.kt（15126 B）
 * 覆盖三张表：readRecord（设备×书 汇总）、readRecordDetail（天粒度汇总）、readRecordSession（时段明细）
 * 差异：
 *   · Room @Dao + 自动生成实现 → 显式 SQL，RdbStore 由构造参数注入
 *     （本层**不 import** data/db/DbProvider，事务生命期由调用方负责）
 *   · Room `Flow<T>` / `LiveData` → `Promise<T>`（不做观察者注册，UI 侧自行刷新）
 *   · Kotlin 同名重载（getReadTime 三参/一参、getAllSessions 有参/无参、getSessionsByBook 的 Flow 版）
 *     ArkTS 禁止重载声明 → 拆名：getReadTimeByRecord / getAllSessionsAllDevices / getSessionsByBookDesc
 *   · `Long?` 聚合（SUM/无行）→ number，NULL 折叠为 0；实体单条查询保留 `T | null`
 *   · readRecord 主键是 (deviceId, bookName, bookAuthor) 三字段联合主键，**没有自增 id**：
 *     insert 前先按 ReadRecord.primaryKey() 在批内去重（后写覆盖先写，对齐 @Insert(REPLACE)）
 *   · room 的 `Boolean` 列在这里不存在；时间戳沿用 Long → number（毫秒，安全整数内）
 *   · ReadRecordDetail / HomeRecentBookRow 实体 core/ 里尚未落地（待补），
 *     先用本文件的 ReadRecordDetailRow / HomeRecentBookRow 承载查询投影
 */
import { relationalStore } from '@kit.ArkData';
import { ReadRecord, READ_RECORD_TABLE } from '../../core/ReadRecord';
import { ReadRecordSession, READ_RECORD_SESSION_TABLE } from '../../core/ReadRecordSession';

/** 天粒度汇总表名，与 legado Room @Entity(tableName = "readRecordDetail") 一致 */
export const READ_RECORD_DETAIL_TABLE: string = 'readRecordDetail';

/**
 * 每日阅读汇总行，对应 Kotlin `data class ReadRecordDetail`
 * （@Entity(primaryKeys = ["deviceId", "bookName", "bookAuthor", "date"])）。
 *
 * **待补**：core/ReadRecordDetail.ets 尚未落地（本次迁移范围外），先在 DAO 内定义；
 * 落地后本类应删除并改为 import。
 */
export class ReadRecordDetailRow {
  /** 设备标识（联合主键 1/4） */
  deviceId: string = '';

  /** 书名（联合主键 2/4） */
  bookName: string = '';

  /** 作者，'' 表示未知（联合主键 3/4） */
  bookAuthor: string = '';

  /** 日期，格式 YYYY-MM-DD（联合主键 4/4） */
  date: string = '';

  /** 当天阅读总时长（毫秒） */
  readTime: number = 0;

  /** 当天阅读总字数 */
  readWords: number = 0;

  /** 当天第一次阅读时间（毫秒） */
  firstReadTime: number = 0;

  /** 当天最后一次阅读时间（毫秒） */
  lastReadTime: number = 0;
}

/**
 * 首页「最近阅读」卡片行，对应 Kotlin `data class HomeRecentBookRow`。
 *
 * 由 readRecord（聚合最近阅读）+ books（封面/进度）联合查询得到；
 * 书籍侧字段是 LEFT JOIN 结果，**未匹配到 books 行时 bookUrl 为 ''、其余字段为默认值**，
 * UI 用 `bookUrl === ''` 判断该记录在书架上已不存在。
 *
 * **待补**：core/HomeRecentBookRow.ets 尚未落地（依赖 core/Book 的投影），先在此定义。
 */
export class HomeRecentBookRow {
  /** 阅读记录里的书名 */
  recordName: string = '';

  /** 阅读记录里的作者 */
  recordAuthor: string = '';

  /** 书籍副本地址；'' 表示书架无此书 */
  bookUrl: string = '';

  /** 书源地址 */
  origin: string = '';

  /** 封面地址 */
  coverUrl: string = '';

  /** 自定义封面 */
  customCoverUrl: string = '';

  /** 当前章节标题 */
  chapterTitle: string = '';

  /** 总章节数；书架上无此书时为 0 */
  totalChapterNum: number = 0;

  /** 当前章节序号；书架上无此书时为 0 */
  chapterIndex: number = 0;
}

// ─────────────────────────── 列定义 ───────────────────────────

/** readRecord 全列（顺序即绑定顺序，第 0..2 项是三字段联合主键） */
const RECORD_COLUMNS: string[] = ['deviceId', 'bookName', 'bookAuthor', 'readTime', 'lastRead'];

/** readRecordDetail 全列（前 4 项是联合主键） */
const DETAIL_COLUMNS: string[] = [
  'deviceId', 'bookName', 'bookAuthor', 'date', 'readTime', 'readWords', 'firstReadTime', 'lastReadTime'
];

/** readRecordSession 全列（id 自增，不参与业务键） */
const SESSION_COLUMNS: string[] = [
  'deviceId', 'bookName', 'bookAuthor', 'bookUrl', 'startTime', 'endTime', 'words'
];

/** 生成 n 个 `?` 占位符 */
function repeatMarks(n: number): string {
  const parts: string[] = [];
  for (let i = 0; i < n; i++) {
    parts.push('?');
  }
  return parts.join(', ');
}

/** `col = ?` 赋值子句 */
function buildAssignments(columns: string[], skip: number): string {
  const parts: string[] = [];
  for (let i = 0; i < columns.length; i++) {
    if (i !== skip) {
      parts.push(`${columns[i]} = ?`);
    }
  }
  return parts.join(', ');
}

/** readRecord.upsert —— 对齐 Room @Insert(onConflict = REPLACE) */
const RECORD_INSERT_SQL: string =
  `insert or replace into ${READ_RECORD_TABLE}(${RECORD_COLUMNS.join(', ')}) ` +
  `values(${repeatMarks(RECORD_COLUMNS.length)})`;

/** readRecord.update —— 三字段联合主键定位，只改 readTime / lastRead */
const RECORD_UPDATE_SQL: string =
  `update ${READ_RECORD_TABLE} set readTime = ?, lastRead = ? ` +
  'where deviceId = ? and bookName = ? and bookAuthor = ?';

/** readRecordDetail.upsert */
const DETAIL_INSERT_SQL: string =
  `insert or replace into ${READ_RECORD_DETAIL_TABLE}(${DETAIL_COLUMNS.join(', ')}) ` +
  `values(${repeatMarks(DETAIL_COLUMNS.length)})`;

/** readRecordSession 插入（id = 0 时不写 id 列，交给库自增） */
const SESSION_INSERT_SQL: string =
  `insert or replace into ${READ_RECORD_SESSION_TABLE}(${SESSION_COLUMNS.join(', ')}) ` +
  `values(${repeatMarks(SESSION_COLUMNS.length)})`;

/** readRecordSession 插入（显式 id，用于跨设备同步回放） */
const SESSION_INSERT_WITH_ID_SQL: string =
  `insert or replace into ${READ_RECORD_SESSION_TABLE}(id, ${SESSION_COLUMNS.join(', ')}) ` +
  `values(${repeatMarks(SESSION_COLUMNS.length + 1)})`;

/** readRecordSession 更新（Room @Update：按 id 整行覆盖非主键列） */
const SESSION_UPDATE_SQL: string =
  `update ${READ_RECORD_SESSION_TABLE} set ${buildAssignments(SESSION_COLUMNS, -1)} where id = ?`;

// ─────────────────────────── ResultSet 读取工具 ───────────────────────────

/** 列名 → 列下标 */
function buildColumnIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const index = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    index.set(names[i], i);
  }
  return index;
}

/** 读文本列：列不存在或 NULL → '' */
function readStr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): string {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return '';
  }
  return rs.getString(i);
}

/** 读数值列：列不存在或 NULL → 0 */
function readNum(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return 0;
  }
  return rs.getLong(i);
}

// ─────────────────────────── DAO ───────────────────────────

/**
 * 阅读记录 DAO。三张表的方法都挂在这一个类上（对应 Kotlin 单一 ReadRecordDao 接口）。
 * 事务由调用方负责；本类只顺序执行语句。
 */
export class ReadRecordDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  // ── 私有查询骨架 ──

  private async selectList<T>(sql: string, args: Array<relationalStore.ValueType>,
    mapper: (rs: relationalStore.ResultSet, idx: Map<string, number>) => T): Promise<T[]> {
    const rs = await this.store.querySql(sql, args);
    const out: T[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(mapper(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  private async selectOne<T>(sql: string, args: Array<relationalStore.ValueType>,
    mapper: (rs: relationalStore.ResultSet, idx: Map<string, number>) => T): Promise<T | null> {
    const rs = await this.store.querySql(sql, args);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return mapper(rs, buildColumnIndex(rs));
    } finally {
      rs.close();
    }
  }

  /** 首行首列整数；无行或 NULL → 0（Kotlin Long? 折叠为 0） */
  private async scalarNum(sql: string, args: Array<relationalStore.ValueType>): Promise<number> {
    const rs = await this.store.querySql(sql, args);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  /** 单列文本查询（如 distinct date） */
  private async scalarList(sql: string, args: Array<relationalStore.ValueType>): Promise<string[]> {
    const rs = await this.store.querySql(sql, args);
    const out: string[] = [];
    try {
      while (rs.goToNextRow()) {
        if (!rs.isColumnNull(0)) {
          out.push(rs.getString(0));
        }
      }
    } finally {
      rs.close();
    }
    return out;
  }

  private async exec(sql: string, args: Array<relationalStore.ValueType>): Promise<void> {
    await this.store.executeSql(sql, args);
  }

  private emptyArgs(): Array<relationalStore.ValueType> {
    const args: Array<relationalStore.ValueType> = [];
    return args;
  }

  // ── 行 → 实体 ──

  private readRecord(rs: relationalStore.ResultSet, idx: Map<string, number>): ReadRecord {
    const r = new ReadRecord();
    r.deviceId = readStr(rs, idx, 'deviceId');
    r.bookName = readStr(rs, idx, 'bookName');
    r.bookAuthor = readStr(rs, idx, 'bookAuthor');
    r.readTime = readNum(rs, idx, 'readTime');
    r.lastRead = readNum(rs, idx, 'lastRead');
    return r;
  }

  private readDetail(rs: relationalStore.ResultSet, idx: Map<string, number>): ReadRecordDetailRow {
    const d = new ReadRecordDetailRow();
    d.deviceId = readStr(rs, idx, 'deviceId');
    d.bookName = readStr(rs, idx, 'bookName');
    d.bookAuthor = readStr(rs, idx, 'bookAuthor');
    d.date = readStr(rs, idx, 'date');
    d.readTime = readNum(rs, idx, 'readTime');
    d.readWords = readNum(rs, idx, 'readWords');
    d.firstReadTime = readNum(rs, idx, 'firstReadTime');
    d.lastReadTime = readNum(rs, idx, 'lastReadTime');
    return d;
  }

  private readSession(rs: relationalStore.ResultSet, idx: Map<string, number>): ReadRecordSession {
    const s = new ReadRecordSession();
    s.id = readNum(rs, idx, 'id');
    s.deviceId = readStr(rs, idx, 'deviceId');
    s.bookName = readStr(rs, idx, 'bookName');
    s.bookAuthor = readStr(rs, idx, 'bookAuthor');
    s.bookUrl = readStr(rs, idx, 'bookUrl');
    s.startTime = readNum(rs, idx, 'startTime');
    s.endTime = readNum(rs, idx, 'endTime');
    s.words = readNum(rs, idx, 'words');
    return s;
  }

  private readHomeRecentBook(rs: relationalStore.ResultSet, idx: Map<string, number>): HomeRecentBookRow {
    const h = new HomeRecentBookRow();
    h.recordName = readStr(rs, idx, 'recordName');
    h.recordAuthor = readStr(rs, idx, 'recordAuthor');
    h.bookUrl = readStr(rs, idx, 'bookUrl');
    h.origin = readStr(rs, idx, 'origin');
    h.coverUrl = readStr(rs, idx, 'coverUrl');
    h.customCoverUrl = readStr(rs, idx, 'customCoverUrl');
    h.chapterTitle = readStr(rs, idx, 'chapterTitle');
    h.totalChapterNum = readNum(rs, idx, 'totalChapterNum');
    h.chapterIndex = readNum(rs, idx, 'chapterIndex');
    return h;
  }

  private sessionValues(s: ReadRecordSession): Array<relationalStore.ValueType> {
    const values: Array<relationalStore.ValueType> = [
      s.deviceId, s.bookName, s.bookAuthor, s.bookUrl, s.startTime, s.endTime, s.words
    ];
    return values;
  }

  // ═══════════════════════ readRecord：设备×书 汇总 ═══════════════════════

  /** `select * from readRecord` */
  async all(): Promise<ReadRecord[]> {
    return await this.selectList(`select * from ${READ_RECORD_TABLE}`, this.emptyArgs(),
      (rs, idx) => this.readRecord(rs, idx));
  }

  /** 总阅读时长（毫秒）；无记录 0 */
  async getTotalReadTime(): Promise<number> {
    return await this.scalarNum(`SELECT sum(readTime) FROM ${READ_RECORD_TABLE}`, this.emptyArgs());
  }

  /** 去重后的书目数：同名同作者多设备只算一本 */
  async observeTotalReadBookCount(): Promise<number> {
    const sql = 'SELECT COUNT(*) FROM (' +
      `SELECT 1 FROM ${READ_RECORD_TABLE} GROUP BY bookName, bookAuthor` +
      ')';
    return await this.scalarNum(sql, this.emptyArgs());
  }

  /**
   * 全部已读书的书名（按 (书名, 作者) 去重，与 observeTotalReadBookCount 同口径）。
   *
   * 用途：首页「累计阅读书籍价格」—— 要把这些书名逐本查豆瓣定价再求和。
   * 只取 bookName：豆瓣查询只用书名，不需要作者（同名书豆瓣通常也是同一本）。
   */
  async observeAllReadBookNames(): Promise<string[]> {
    const sql: string = 'SELECT bookName FROM ' + READ_RECORD_TABLE
      + ' GROUP BY bookName, bookAuthor';
    const out: string[] = await this.selectList(sql, this.emptyArgs(),
      (rs: relationalStore.ResultSet, idx: Map<string, number>): string => {
        const i: number | undefined = idx.get('bookName');
        if (i === undefined || rs.isColumnNull(i)) {
          return '';
        }
        return rs.getString(i);
      });
    const cleaned: string[] = [];
    for (const name of out) {
      if (name !== null && name !== undefined && name.trim().length > 0) {
        cleaned.push(name.trim());
      }
    }
    return cleaned;
  }

  /**
   * 已读书的「书名 → 作者」映射（与 observeAllReadBookNames 同一套去重口径）。
   *
   * 用途：首页价格统计的「严格匹配」模式下，按书名+作者双字段定位缓存与查书，
   * 避免同名不同作者的书串价格。同一书名多作者时取最近读过那本的作者。
   */
  async observeReadBookAuthors(): Promise<Map<string, string>> {
    const sql: string = 'SELECT bookName, bookAuthor FROM ' + READ_RECORD_TABLE +
      ' GROUP BY bookName, bookAuthor ORDER BY MAX(lastRead) DESC';
    const out: Map<string, string> = new Map<string, string>();
    await this.selectList(sql, this.emptyArgs(),
      (rs: relationalStore.ResultSet, idx: Map<string, number>): string => {
        const nameIdx: number | undefined = idx.get('bookName');
        const authorIdx: number | undefined = idx.get('bookAuthor');
        if (nameIdx === undefined || rs.isColumnNull(nameIdx)) {
          return '';
        }
        const name: string = rs.getString(nameIdx).trim();
        if (name.length === 0 || out.has(name)) {
          return name;
        }
        const author: string = (authorIdx === undefined || rs.isColumnNull(authorIdx))
          ? '' : rs.getString(authorIdx).trim();
        // 作者为空时保留占位，后续同名有作者的行也不覆盖（ORDER BY 已按最近优先）
        out.set(name, author);
        return name;
      });
    return out;
  }

  /**
   * 已读书籍的「书名 → 类型位」映射（与 observeAllReadBookNames 同一套去重口径）。
   *
   * 用途：首页价格统计要区分漫画与文字书——漫画在豆瓣常查不到，
   * 得走 Bangumi/当当（见 core/bookmeta/MangaMetaChain），文字书仍走豆瓣。
   *
   * 同一作品多副本时取最近读的那本的类型（与 observeRecentHomeBooks 口径一致）；
   * 书架上已删掉的书取不到行，type 记 0（按文字书处理）。
   */
  async observeAllReadBookTypes(): Promise<Map<string, number>> {
    const sql = 'WITH read AS (' +
      ' SELECT bookName, bookAuthor FROM ' + READ_RECORD_TABLE +
      ' GROUP BY bookName, bookAuthor' +
      ')' +
      ' SELECT read.bookName AS name,' +
      ' COALESCE((' +
      '  SELECT candidate.type FROM books AS candidate' +
      '  WHERE candidate.name = read.bookName AND candidate.author = read.bookAuthor' +
      '  ORDER BY candidate.durChapterTime DESC, candidate.bookUrl ASC' +
      '  LIMIT 1' +
      ' ), 0) AS bookType' +
      ' FROM read';
    const out: Map<string, number> = new Map<string, number>();
    await this.selectList(sql, this.emptyArgs(),
      (rs: relationalStore.ResultSet, idx: Map<string, number>): string => {
        const nameIdx: number | undefined = idx.get('name');
        const typeIdx: number | undefined = idx.get('bookType');
        if (nameIdx === undefined || rs.isColumnNull(nameIdx)) {
          return '';
        }
        const name: string = rs.getString(nameIdx).trim();
        if (name.length === 0) {
          return '';
        }
        let type: number = 0;
        if (typeIdx !== undefined && !rs.isColumnNull(typeIdx)) {
          type = rs.getLong(typeIdx);
        }
        // 同一书名有多条记录（不同作者）时，任一副本是图片书就算图片书
        const prev: number | undefined = out.get(name);
        out.set(name, prev === undefined ? type : (prev | type));
        return name;
      });
    return out;
  }

  /** 某天的总阅读时长（毫秒） */
  async observeReadTimeByDate(date: string): Promise<number> {
    return await this.scalarNum(
      `SELECT SUM(readTime) FROM ${READ_RECORD_DETAIL_TABLE} WHERE date = ?`, [date]);
  }

  /**
   * 首页「最近阅读」：readRecord 按 (书名, 作者) 取最后一次阅读时间，
   * 再 LEFT JOIN 回 books 取封面与进度（同一作品多副本时优先取最近读的那本）。
   * SQL 与 Kotlin 完全一致（含 CTE 与相关子查询）。
   */
  async observeRecentHomeBooks(limit: number): Promise<HomeRecentBookRow[]> {
    const sql = 'WITH recent AS (' +
      ' SELECT bookName, bookAuthor, MAX(lastRead) AS lastRead' +
      ` FROM ${READ_RECORD_TABLE}` +
      ' GROUP BY bookName, bookAuthor' +
      ' ORDER BY lastRead DESC' +
      ' LIMIT ?' +
      ')' +
      ' SELECT' +
      ' recent.bookName AS recordName,' +
      ' recent.bookAuthor AS recordAuthor,' +
      ' book.bookUrl AS bookUrl,' +
      ' book.origin AS origin,' +
      ' book.coverUrl AS coverUrl,' +
      ' book.customCoverUrl AS customCoverUrl,' +
      ' book.durChapterTitle AS chapterTitle,' +
      ' book.totalChapterNum AS totalChapterNum,' +
      ' book.durChapterIndex AS chapterIndex' +
      ' FROM recent' +
      ' LEFT JOIN books AS book ON book.bookUrl = (' +
      '  SELECT candidate.bookUrl FROM books AS candidate' +
      '  WHERE candidate.name = recent.bookName AND candidate.author = recent.bookAuthor' +
      '  ORDER BY candidate.durChapterTime DESC, candidate.bookUrl ASC' +
      '  LIMIT 1' +
      ' )' +
      ' ORDER BY recent.lastRead DESC';
    return await this.selectList(sql, [limit], (rs, idx) => this.readHomeRecentBook(rs, idx));
  }

  /** 按书名汇总总时长（不分设备、不分作者，Kotlin 原 SQL 就是这样） */
  async getReadTime(bookName: string): Promise<number> {
    return await this.scalarNum(
      `select sum(readTime) from ${READ_RECORD_TABLE} where bookName = ?`, [bookName]);
  }

  /** 按三字段联合主键取单条时长；无记录 0 */
  async getReadTimeByRecord(deviceId: string, bookName: string, bookAuthor: string): Promise<number> {
    return await this.scalarNum(
      `select readTime from ${READ_RECORD_TABLE}` +
      ' where deviceId = ? and bookName = ? and bookAuthor = ?',
      [deviceId, bookName, bookAuthor]);
  }

  /** 按三字段联合主键取汇总记录 */
  async getReadRecord(deviceId: string, bookName: string, bookAuthor: string): Promise<ReadRecord | null> {
    return await this.selectOne(
      `SELECT * FROM ${READ_RECORD_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ?',
      [deviceId, bookName, bookAuthor], (rs, idx) => this.readRecord(rs, idx));
  }

  /**
   * 批量插入/覆盖，**联合主键去重**：
   * 同一 (deviceId, bookName, bookAuthor) 在批内出现多次时只保留最后一条
   * （对齐 Room `@Insert(onConflict = REPLACE)` 的「后写覆盖先写」语义，
   *   避免同一批次内多条互相覆盖导致落库结果依赖执行顺序）。
   */
  async insert(...readRecords: ReadRecord[]): Promise<void> {
    const deduped = new Map<string, ReadRecord>();
    for (let i = 0; i < readRecords.length; i++) {
      deduped.set(readRecords[i].primaryKey(), readRecords[i]);
    }
    const unique = Array.from(deduped.values());
    for (let i = 0; i < unique.length; i++) {
      const r = unique[i];
      const args: Array<relationalStore.ValueType> = [
        r.deviceId, r.bookName, r.bookAuthor, r.readTime, r.lastRead
      ];
      await this.exec(RECORD_INSERT_SQL, args);
    }
  }

  /** `insert` 的语义别名：写库口径就是 upsert（三字段主键冲突即覆盖） */
  async upsert(...readRecords: ReadRecord[]): Promise<void> {
    await this.insert(...readRecords);
  }

  /** 批量更新（按三字段主键定位，只改 readTime / lastRead） */
  async update(...records: ReadRecord[]): Promise<void> {
    for (let i = 0; i < records.length; i++) {
      const r = records[i];
      await this.exec(RECORD_UPDATE_SQL,
        [r.readTime, r.lastRead, r.deviceId, r.bookName, r.bookAuthor]);
    }
  }

  /** 批量删除（按三字段主键） */
  async delete(...records: ReadRecord[]): Promise<void> {
    for (let i = 0; i < records.length; i++) {
      const r = records[i];
      await this.exec(
        `delete from ${READ_RECORD_TABLE} where deviceId = ? and bookName = ? and bookAuthor = ?`,
        [r.deviceId, r.bookName, r.bookAuthor]);
    }
  }

  /** `delete from readRecord` */
  async clear(): Promise<void> {
    await this.exec(`delete from ${READ_RECORD_TABLE}`, this.emptyArgs());
  }

  /** 按书名+作者删（不分设备） */
  async deleteByName(bookName: string, bookAuthor: string): Promise<void> {
    await this.exec(`delete from ${READ_RECORD_TABLE} where bookName = ? and bookAuthor = ?`,
      [bookName, bookAuthor]);
  }

  /** 全部记录，按最后阅读时间倒序 */
  async getReadRecordsSortedByLastRead(): Promise<ReadRecord[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_TABLE} ORDER BY lastRead DESC`, this.emptyArgs(),
      (rs, idx) => this.readRecord(rs, idx));
  }

  /** 书名或作者模糊搜索，按最后阅读时间倒序 */
  async searchReadRecordsByLastRead(query: string): Promise<ReadRecord[]> {
    const sql = `SELECT * FROM ${READ_RECORD_TABLE}` +
      " WHERE bookName LIKE '%' || ? || '%' OR bookAuthor LIKE '%' || ? || '%'" +
      ' ORDER BY lastRead DESC';
    return await this.selectList(sql, [query, query], (rs, idx) => this.readRecord(rs, idx));
  }

  /** 同设备下同名书、排除指定作者（用于「同名不同作者」合并提示） */
  async getReadRecordsByNameExcludingAuthor(deviceId: string, bookName: string,
    excludeAuthor: string): Promise<ReadRecord[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor != ? ORDER BY lastRead DESC',
      [deviceId, bookName, excludeAuthor], (rs, idx) => this.readRecord(rs, idx));
  }

  /** 同设备下的合并候选：同名书优先，其次按最后阅读时间倒序 */
  async getMergeCandidates(deviceId: string, bookName: string, bookAuthor: string): Promise<ReadRecord[]> {
    const sql = `SELECT * FROM ${READ_RECORD_TABLE}` +
      ' WHERE deviceId = ?' +
      ' AND NOT (bookName = ? AND bookAuthor = ?)' +
      ' ORDER BY CASE WHEN bookName = ? THEN 0 ELSE 1 END, lastRead DESC';
    return await this.selectList(sql, [deviceId, bookName, bookAuthor, bookName],
      (rs, idx) => this.readRecord(rs, idx));
  }

  /** 跨设备合并候选（聚合列表项没有真实设备 ID） */
  async getMergeCandidatesAcrossDevices(bookName: string, bookAuthor: string): Promise<ReadRecord[]> {
    const sql = `SELECT * FROM ${READ_RECORD_TABLE}` +
      ' WHERE NOT (bookName = ? AND bookAuthor = ?)' +
      ' ORDER BY CASE WHEN bookName = ? THEN 0 ELSE 1 END, lastRead DESC';
    return await this.selectList(sql, [bookName, bookAuthor, bookName],
      (rs, idx) => this.readRecord(rs, idx));
  }

  /** 所有设备中指定书名+作者的汇总记录 */
  async getReadRecordsByName(bookName: string, bookAuthor: string): Promise<ReadRecord[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_TABLE} WHERE bookName = ? AND bookAuthor = ?`,
      [bookName, bookAuthor], (rs, idx) => this.readRecord(rs, idx));
  }

  /** 所有设备中指定书名但作者为空的旧记录 */
  async getUnknownAuthorRecords(bookName: string): Promise<ReadRecord[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_TABLE} WHERE bookName = ? AND bookAuthor = ''`,
      [bookName], (rs, idx) => this.readRecord(rs, idx));
  }

  /** 指定书（书名+作者，跨设备）总时长；无记录 0 */
  async getReadTimeOfBook(bookName: string, bookAuthor: string): Promise<number> {
    return await this.scalarNum(
      `SELECT SUM(readTime) FROM ${READ_RECORD_TABLE} WHERE bookName = ? AND bookAuthor = ?`,
      [bookName, bookAuthor]);
  }

  /** 清空汇总表 */
  async clearReadRecords(): Promise<void> {
    await this.exec(`DELETE FROM ${READ_RECORD_TABLE}`, this.emptyArgs());
  }

  /** 删除单条（按三字段主键，对齐 Room @Delete） */
  async deleteReadRecord(record: ReadRecord): Promise<void> {
    await this.delete(record);
  }

  // ═══════════════════════ readRecordDetail：天粒度汇总 ═══════════════════════

  /** `select * from readRecordDetail` */
  async allDetail(): Promise<ReadRecordDetailRow[]> {
    return await this.selectList(`select * from ${READ_RECORD_DETAIL_TABLE}`, this.emptyArgs(),
      (rs, idx) => this.readDetail(rs, idx));
  }

  /** 插入或覆盖每日聚合（四字段联合主键：deviceId + bookName + bookAuthor + date） */
  async insertDetail(detail: ReadRecordDetailRow): Promise<void> {
    const args: Array<relationalStore.ValueType> = [
      detail.deviceId, detail.bookName, detail.bookAuthor, detail.date,
      detail.readTime, detail.readWords, detail.firstReadTime, detail.lastReadTime
    ];
    await this.exec(DETAIL_INSERT_SQL, args);
  }

  /** 取某书某天的统计 */
  async getDetail(deviceId: string, bookName: string, bookAuthor: string,
    date: string): Promise<ReadRecordDetailRow | null> {
    return await this.selectOne(
      `SELECT * FROM ${READ_RECORD_DETAIL_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ? AND date = ?',
      [deviceId, bookName, bookAuthor, date], (rs, idx) => this.readDetail(rs, idx));
  }

  /** 该设备所有发生过阅读的日期（日历打点），倒序 */
  async getAllReadDates(deviceId: string): Promise<string[]> {
    return await this.scalarList(
      `SELECT DISTINCT date FROM ${READ_RECORD_DETAIL_TABLE} WHERE deviceId = ? ORDER BY date DESC`,
      [deviceId]);
  }

  /** 某天所有书籍的统计（日历总览） */
  async getDetailsByDate(deviceId: string, date: string): Promise<ReadRecordDetailRow[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_DETAIL_TABLE} WHERE deviceId = ? AND date = ?`,
      [deviceId, date], (rs, idx) => this.readDetail(rs, idx));
  }

  /** 所有设备的阅读日期（单设备视角 deviceId 为空串时聚合用） */
  async getAllReadDatesAllDevices(): Promise<string[]> {
    return await this.scalarList(
      `SELECT DISTINCT date FROM ${READ_RECORD_DETAIL_TABLE} ORDER BY date DESC`, this.emptyArgs());
  }

  /** 某天所有设备、所有书的统计 */
  async getDetailsByDateAllDevices(date: string): Promise<ReadRecordDetailRow[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_DETAIL_TABLE} WHERE date = ? ORDER BY lastReadTime DESC`,
      [date], (rs, idx) => this.readDetail(rs, idx));
  }

  /** 某天按书名/作者模糊搜索 */
  async searchDetailsByDate(deviceId: string, date: string, query: string): Promise<ReadRecordDetailRow[]> {
    const sql = `SELECT * FROM ${READ_RECORD_DETAIL_TABLE}` +
      ' WHERE deviceId = ? AND date = ?' +
      " AND (bookName LIKE '%' || ? || '%' OR bookAuthor LIKE '%' || ? || '%')";
    return await this.selectList(sql, [deviceId, date, query, query],
      (rs, idx) => this.readDetail(rs, idx));
  }

  /** 按书名+作者清掉每日统计（不分设备、不分日期） */
  async deleteDetailByName(bookName: string, bookAuthor: string): Promise<void> {
    await this.exec(
      `DELETE FROM ${READ_RECORD_DETAIL_TABLE} WHERE bookName = ? AND bookAuthor = ?`,
      [bookName, bookAuthor]);
  }

  /** 删除指定书籍指定日期的统计 */
  async deleteDetailByNameAndDate(bookName: string, bookAuthor: string, date: string): Promise<void> {
    await this.exec(
      `DELETE FROM ${READ_RECORD_DETAIL_TABLE} WHERE bookName = ? AND bookAuthor = ? AND date = ?`,
      [bookName, bookAuthor, date]);
  }

  /** 全部每日统计，日期新→旧，同日按最后阅读时间新→旧 */
  async getAllDetails(): Promise<ReadRecordDetailRow[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_DETAIL_TABLE} ORDER BY date DESC, lastReadTime DESC`,
      this.emptyArgs(), (rs, idx) => this.readDetail(rs, idx));
  }

  /** 每日统计模糊搜索 */
  async searchDetails(query: string): Promise<ReadRecordDetailRow[]> {
    const sql = `SELECT * FROM ${READ_RECORD_DETAIL_TABLE}` +
      " WHERE bookName LIKE '%' || ? || '%' OR bookAuthor LIKE '%' || ? || '%'" +
      ' ORDER BY date DESC, lastReadTime DESC';
    return await this.selectList(sql, [query, query], (rs, idx) => this.readDetail(rs, idx));
  }

  /** 删除单条统计（按四字段联合主键） */
  async deleteDetail(detail: ReadRecordDetailRow): Promise<void> {
    await this.exec(
      `DELETE FROM ${READ_RECORD_DETAIL_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ? AND date = ?',
      [detail.deviceId, detail.bookName, detail.bookAuthor, detail.date]);
  }

  /** 清空每日统计 */
  async clearReadRecordDetails(): Promise<void> {
    await this.exec(`DELETE FROM ${READ_RECORD_DETAIL_TABLE}`, this.emptyArgs());
  }

  /** 删某设备下某书的全部每日统计 */
  async deleteDetailsByBook(deviceId: string, bookName: string, bookAuthor: string): Promise<void> {
    await this.exec(
      `DELETE FROM ${READ_RECORD_DETAIL_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ?',
      [deviceId, bookName, bookAuthor]);
  }

  /** 取某设备下某书的全部每日统计 */
  async getDetailsByBook(deviceId: string, bookName: string, bookAuthor: string): Promise<ReadRecordDetailRow[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_DETAIL_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ?',
      [deviceId, bookName, bookAuthor], (rs, idx) => this.readDetail(rs, idx));
  }

  // ═══════════════════════ readRecordSession：时段明细 ═══════════════════════

  /** `select * from readRecordSession` */
  async allSession(): Promise<ReadRecordSession[]> {
    return await this.selectList(`select * from ${READ_RECORD_SESSION_TABLE}`, this.emptyArgs(),
      (rs, idx) => this.readSession(rs, idx));
  }

  /** 某书最后一条时段（判断能否与本次合并成连续阅读） */
  async getLatestSessionByBook(bookName: string, bookAuthor: string): Promise<ReadRecordSession | null> {
    return await this.selectOne(
      `SELECT * FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE bookName = ? AND bookAuthor = ? ORDER BY endTime DESC LIMIT 1',
      [bookName, bookAuthor], (rs, idx) => this.readSession(rs, idx));
  }

  /** 按时段主键 id 整行更新（Room @Update） */
  async updateSession(session: ReadRecordSession): Promise<void> {
    const args = this.sessionValues(session);
    args.push(session.id);
    await this.exec(SESSION_UPDATE_SQL, args);
  }

  /**
   * 插入时段（id = 0 交给库自增，对应 Kotlin @PrimaryKey(autoGenerate = true)）。
   * 返回实际 rowid（显式 id 时即该 id），便于调用方后续 updateSession。
   */
  async insertSession(session: ReadRecordSession): Promise<number> {
    if (session.id > 0) {
      const args: Array<relationalStore.ValueType> = [session.id];
      const values = this.sessionValues(session);
      for (let i = 0; i < values.length; i++) {
        args.push(values[i]);
      }
      await this.exec(SESSION_INSERT_WITH_ID_SQL, args);
      return session.id;
    }
    await this.exec(SESSION_INSERT_SQL, this.sessionValues(session));
    return await this.scalarNum('select last_insert_rowid()', this.emptyArgs());
  }

  /** 某书某天的时段，按开始时间升序（date 为 YYYY-MM-DD，本地时区） */
  async getSessionsByBookAndDate(deviceId: string, bookName: string, bookAuthor: string,
    date: string): Promise<ReadRecordSession[]> {
    const sql = `SELECT * FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ?' +
      " AND STRFTIME('%Y-%m-%d', datetime(startTime/1000, 'unixepoch', 'localtime')) = ?" +
      ' ORDER BY startTime ASC';
    return await this.selectList(sql, [deviceId, bookName, bookAuthor, date],
      (rs, idx) => this.readSession(rs, idx));
  }

  /** 某设备某天所有书的时段，按开始时间升序 */
  async getSessionsByDate(deviceId: string, date: string): Promise<ReadRecordSession[]> {
    const sql = `SELECT * FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE deviceId = ?' +
      " AND STRFTIME('%Y-%m-%d', datetime(startTime/1000, 'unixepoch', 'localtime')) = ?" +
      ' ORDER BY startTime ASC';
    return await this.selectList(sql, [deviceId, date], (rs, idx) => this.readSession(rs, idx));
  }

  /** 清掉某书的全部时段（不分设备） */
  async deleteSessionByName(bookName: string, bookAuthor: string): Promise<void> {
    await this.exec(
      `DELETE FROM ${READ_RECORD_SESSION_TABLE} WHERE bookName = ? AND bookAuthor = ?`,
      [bookName, bookAuthor]);
  }

  /** 按内容指纹删除（跨设备删除同一时段的同步副本） */
  async deleteSessionByIdentity(bookName: string, bookAuthor: string, startTime: number,
    endTime: number, words: number): Promise<void> {
    await this.exec(
      `DELETE FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE bookName = ? AND bookAuthor = ? AND startTime = ? AND endTime = ? AND words = ?',
      [bookName, bookAuthor, startTime, endTime, words]);
  }

  /** 某设备的全部时段，按开始时间升序 */
  async getAllSessions(deviceId: string): Promise<ReadRecordSession[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_SESSION_TABLE} WHERE deviceId = ? ORDER BY startTime ASC`,
      [deviceId], (rs, idx) => this.readSession(rs, idx));
  }

  /** 所有设备的时段，按开始时间升序（跨设备时间线聚合） */
  async getAllSessionsAllDevices(): Promise<ReadRecordSession[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_SESSION_TABLE} ORDER BY startTime ASC`,
      this.emptyArgs(), (rs, idx) => this.readSession(rs, idx));
  }

  /** 某书某设备的时段，按开始时间升序 */
  async getSessionsByBook(deviceId: string, bookName: string, bookAuthor: string): Promise<ReadRecordSession[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ?',
      [deviceId, bookName, bookAuthor], (rs, idx) => this.readSession(rs, idx));
  }

  /** 某书某设备的时段，按开始时间倒序（Kotlin getSessionsByBookFlow 的排序口径） */
  async getSessionsByBookDesc(deviceId: string, bookName: string,
    bookAuthor: string): Promise<ReadRecordSession[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ? ORDER BY startTime DESC',
      [deviceId, bookName, bookAuthor], (rs, idx) => this.readSession(rs, idx));
  }

  /** 清理跨设备同步产生的重复时段（忽略 deviceId），只保留最早写入的一行 */
  async deleteDuplicateSessions(): Promise<void> {
    const sql = `DELETE FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE id NOT IN (' +
      `  SELECT MIN(id) FROM ${READ_RECORD_SESSION_TABLE}` +
      '  GROUP BY bookName, bookAuthor, bookUrl, startTime, endTime, words' +
      ' )';
    await this.exec(sql, this.emptyArgs());
  }

  /** 合并后只清理目标设备下该书的重复时段 */
  async deleteDuplicateSessionsByBook(deviceId: string, bookName: string, bookAuthor: string): Promise<void> {
    const sql = `DELETE FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE id NOT IN (' +
      `  SELECT MIN(id) FROM ${READ_RECORD_SESSION_TABLE}` +
      '  WHERE deviceId = ? AND bookName = ? AND bookAuthor = ?' +
      '  GROUP BY bookName, bookAuthor, bookUrl, startTime, endTime, words' +
      ' )' +
      ' AND deviceId = ? AND bookName = ? AND bookAuthor = ?';
    await this.exec(sql, [deviceId, bookName, bookAuthor, deviceId, bookName, bookAuthor]);
  }

  /** 按内容指纹取单条时段（跨设备去重比对用） */
  async getSession(deviceId: string, bookName: string, bookAuthor: string, bookUrl: string,
    startTime: number, endTime: number, words: number): Promise<ReadRecordSession | null> {
    return await this.selectOne(
      `SELECT * FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ? AND bookUrl = ?' +
      ' AND startTime = ? AND endTime = ? AND words = ? LIMIT 1',
      [deviceId, bookName, bookAuthor, bookUrl, startTime, endTime, words],
      (rs, idx) => this.readSession(rs, idx));
  }

  /** 按书籍副本取全部时段（副本归属迁移前的快照） */
  async getSessionsByBookUrl(bookUrl: string): Promise<ReadRecordSession[]> {
    return await this.selectList(
      `SELECT * FROM ${READ_RECORD_SESSION_TABLE} WHERE bookUrl = ? ORDER BY startTime ASC`,
      [bookUrl], (rs, idx) => this.readSession(rs, idx));
  }

  /**
   * 把某个书籍副本的阅读时段整体交给另一个副本（换源/迁移后旧书被删时用）。
   * 新书书名作者变化时，聚合键（bookName/bookAuthor）同步改写。
   */
  async reassignSessionOwnership(oldBookUrl: string, newBookUrl: string, newBookName: string,
    newBookAuthor: string): Promise<void> {
    await this.exec(
      `UPDATE ${READ_RECORD_SESSION_TABLE}` +
      ' SET bookUrl = ?, bookName = ?, bookAuthor = ? WHERE bookUrl = ?',
      [newBookUrl, newBookName, newBookAuthor, oldBookUrl]);
  }

  /** 删除某书某天的全部时段 */
  async deleteSessionsByBookAndDate(deviceId: string, bookName: string, bookAuthor: string,
    date: string): Promise<void> {
    const sql = `DELETE FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ?' +
      " AND STRFTIME('%Y-%m-%d', datetime(startTime/1000, 'unixepoch', 'localtime')) = ?";
    await this.exec(sql, [deviceId, bookName, bookAuthor, date]);
  }

  /** 删除单条时段（按主键 id，对齐 Room @Delete） */
  async deleteSession(session: ReadRecordSession): Promise<void> {
    await this.exec(`DELETE FROM ${READ_RECORD_SESSION_TABLE} WHERE id = ?`, [session.id]);
  }

  /** 清空时段表 */
  async clearReadRecordSessions(): Promise<void> {
    await this.exec(`DELETE FROM ${READ_RECORD_SESSION_TABLE}`, this.emptyArgs());
  }

  /** 删某设备下某书的全部时段 */
  async deleteSessionsByBook(deviceId: string, bookName: string, bookAuthor: string): Promise<void> {
    await this.exec(
      `DELETE FROM ${READ_RECORD_SESSION_TABLE}` +
      ' WHERE deviceId = ? AND bookName = ? AND bookAuthor = ?',
      [deviceId, bookName, bookAuthor]);
  }
}
