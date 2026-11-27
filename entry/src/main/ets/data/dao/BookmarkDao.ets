/**
 * 书签 DAO。
 *
 * 迁移来源：legado app/src/main/java/io/legado/app/data/dao/BookmarkDao.kt
 *   · @Query("select * from bookmarks order by time desc")            → all()
 *   · @Query("... where bookName = :name and bookAuthor = :author ...") → byBook()
 *   · @Query("... where bookName like ... or content like ...")        → search()
 *   · @Insert(onConflict = REPLACE) / @Update / @Delete                → insert/update/delete
 *   · @Query("select count(*) from bookmarks")                        → count()
 *
 * 表结构见 data/db/Schema.ets `SQL_CREATE_BOOKMARK`（主键 time）。
 * 列顺序与 `BOOKMARK_COLUMNS` 一致，同时决定 insert/update 的 `?` 绑定顺序。
 *
 * 设计取舍与其它 DAO 相同：只发 SQL，不持有事务；store 由构造参数注入。
 */
import { relationalStore } from '@kit.ArkData';
import { Bookmark } from '../../core/Bookmark';
import { TABLE_BOOKMARK } from '../db/Schema';

/** bookmarks 全列，顺序即绑定参数顺序；第 0 项是主键 time */
const BOOKMARK_COLUMNS: string[] = [
  'time', 'bookName', 'bookAuthor', 'bookUrl', 'chapterIndex', 'chapterPos',
  'chapterName', 'bookText', 'content'
];

function repeatMarks(n: number): string {
  const parts: string[] = [];
  for (let i = 0; i < n; i++) {
    parts.push('?');
  }
  return parts.join(', ');
}

function buildAssignments(columns: string[], skip: number): string {
  const parts: string[] = [];
  for (let i = 0; i < columns.length; i++) {
    if (i !== skip) {
      parts.push(`${columns[i]} = ?`);
    }
  }
  return parts.join(', ');
}

const BOOKMARK_INSERT_SQL: string =
  `insert or replace into ${TABLE_BOOKMARK}(${BOOKMARK_COLUMNS.join(', ')}) ` +
  `values(${repeatMarks(BOOKMARK_COLUMNS.length)})`;

const BOOKMARK_UPDATE_SQL: string =
  `update ${TABLE_BOOKMARK} set ${buildAssignments(BOOKMARK_COLUMNS, 0)} where time = ?`;

function buildColumnIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const index = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    index.set(names[i], i);
  }
  return index;
}

function readStr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): string {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return '';
  }
  return rs.getString(i);
}

function readNum(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return 0;
  }
  return rs.getLong(i);
}

export class BookmarkDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private async selectList(sql: string, args: Array<relationalStore.ValueType>): Promise<Bookmark[]> {
    const rs = await this.store.querySql(sql, args);
    const out: Bookmark[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.readBookmark(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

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

  private async exec(sql: string, args: Array<relationalStore.ValueType>): Promise<void> {
    await this.store.executeSql(sql, args);
  }

  private readBookmark(rs: relationalStore.ResultSet, idx: Map<string, number>): Bookmark {
    const b = new Bookmark();
    b.time = readNum(rs, idx, 'time');
    b.bookName = readStr(rs, idx, 'bookName');
    b.bookAuthor = readStr(rs, idx, 'bookAuthor');
    b.bookUrl = readStr(rs, idx, 'bookUrl');
    b.chapterIndex = readNum(rs, idx, 'chapterIndex');
    b.chapterPos = readNum(rs, idx, 'chapterPos');
    b.chapterName = readStr(rs, idx, 'chapterName');
    b.bookText = readStr(rs, idx, 'bookText');
    b.content = readStr(rs, idx, 'content');
    return b;
  }

  private toValues(b: Bookmark): Array<relationalStore.ValueType> {
    return [
      b.time, b.bookName, b.bookAuthor, b.bookUrl, b.chapterIndex, b.chapterPos,
      b.chapterName, b.bookText, b.content
    ];
  }

  // ── 读 ──

  /** 全部书签，按 time 倒序 */
  async all(): Promise<Bookmark[]> {
    return await this.selectList(
      `select * from ${TABLE_BOOKMARK} order by time desc`, []);
  }

  /** 某本书的书签，按章节顺序 */
  async byBook(bookName: string, bookAuthor: string): Promise<Bookmark[]> {
    return await this.selectList(
      `select * from ${TABLE_BOOKMARK} where bookName = ? and bookAuthor = ? ` +
      `order by chapterIndex asc, chapterPos asc`,
      [bookName, bookAuthor]);
  }

  /** 关键字搜索（书名 / 章节名 / 书签备注） */
  async search(query: string): Promise<Bookmark[]> {
    if (query.length === 0) {
      return await this.all();
    }
    const like: string = `%${query}%`;
    return await this.selectList(
      `select * from ${TABLE_BOOKMARK} ` +
      `where bookName like ? or chapterName like ? or content like ? order by time desc`,
      [like, like, like]);
  }

  /** 书签总数 */
  async count(): Promise<number> {
    return await this.scalarNum(`select count(*) from ${TABLE_BOOKMARK}`, []);
  }

  /** 某本书的书签数 */
  async countByBook(bookName: string, bookAuthor: string): Promise<number> {
    return await this.scalarNum(
      `select count(*) from ${TABLE_BOOKMARK} where bookName = ? and bookAuthor = ?`,
      [bookName, bookAuthor]);
  }

  // ── 写 ──

  async insert(...marks: Bookmark[]): Promise<void> {
    for (let i = 0; i < marks.length; i++) {
      await this.exec(BOOKMARK_INSERT_SQL, this.toValues(marks[i]));
    }
  }

  async update(...marks: Bookmark[]): Promise<void> {
    for (let i = 0; i < marks.length; i++) {
      const values = this.toValues(marks[i]);
      const args: Array<relationalStore.ValueType> = values.slice(1);
      args.push(values[0]);
      await this.exec(BOOKMARK_UPDATE_SQL, args);
    }
  }

  async delete(...marks: Bookmark[]): Promise<void> {
    for (let i = 0; i < marks.length; i++) {
      await this.deleteByTime(marks[i].time);
    }
  }

  /** 按主键时间删单条 */
  async deleteByTime(time: number): Promise<void> {
    await this.exec(`delete from ${TABLE_BOOKMARK} where time = ?`, [time]);
  }

  /** 删除某本书的全部书签 */
  async deleteByBook(bookName: string, bookAuthor: string): Promise<void> {
    await this.exec(
      `delete from ${TABLE_BOOKMARK} where bookName = ? and bookAuthor = ?`,
      [bookName, bookAuthor]);
  }

  /** 清空全部书签 */
  async clear(): Promise<void> {
    await this.exec(`delete from ${TABLE_BOOKMARK}`, []);
  }
}
