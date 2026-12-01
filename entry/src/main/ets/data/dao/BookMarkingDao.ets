/**
 * 划线/高亮/笔记 DAO（GAP-P0-03）
 *
 * 迁移来源：上游 `data/dao/BookMarkingDao.kt`（Room）
 *   · @Query 按书查（bookUrl 或 书名+作者）→ byBook / byBookUrl
 *   · @Query 按章查                        → byChapter
 *   · @Query 全部（按更新时间倒序）          → all
 *   · @Insert(onConflict = REPLACE)        → upsert
 *   · @Update / @Delete                    → update / delete
 *
 * 表结构见 `data/db/Schema.ets` 的 `SQL_CREATE_BOOK_MARKING`（12 列，主键 id，
 * 索引 index_book_marks_bookUrl_chapterIndex）。
 *
 * 列顺序与 `MARK_COLUMNS` 一致，同时决定 insert/update 的 `?` 绑定顺序。
 * 设计取舍与其它 DAO 相同：只发 SQL，不持有事务；store 由构造参数注入。
 *
 * ── 三列的可空语义（容易踩）──
 *   · chapterIndex：SQL NULL ↔ `undefined`（未绑定到具体章）
 *   · styleJson：   SQL NULL ↔ `''`（无自定义样式）
 *   · enabled：     INTEGER 0/1 ↔ boolean
 */
import { relationalStore } from '@kit.ArkData';
import { BookMarking } from '../../core/BookMarking';
import { BOOK_MARKING_TABLE } from '../../core/MarkingModels';

/** book_marks 全列，顺序即绑定参数顺序；第 0 项是主键 id */
const MARK_COLUMNS: string[] = [
  'id', 'bookUrl', 'bookName', 'bookAuthor', 'chapterIndex', 'anchorJson',
  'styleJson', 'note', 'chapterName', 'enabled', 'createdAt', 'updatedAt',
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

const MARK_INSERT_SQL: string =
  `insert or replace into ${BOOK_MARKING_TABLE}(${MARK_COLUMNS.join(', ')}) ` +
  `values(${repeatMarks(MARK_COLUMNS.length)})`;

const MARK_UPDATE_SQL: string =
  `update ${BOOK_MARKING_TABLE} set ${buildAssignments(MARK_COLUMNS, 0)} where id = ?`;

function buildColumnIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const index = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    index.set(names[i], i);
  }
  return index;
}

const NO_COLUMN: number = -1;

function colOf(idx: Map<string, number>, name: string): number {
  const i = idx.get(name);
  return i === undefined ? NO_COLUMN : i;
}

function readStr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): string {
  const i = colOf(idx, name);
  if (i === NO_COLUMN || rs.isColumnNull(i)) {
    return '';
  }
  return rs.getString(i);
}

function readNum(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  const i = colOf(idx, name);
  if (i === NO_COLUMN || rs.isColumnNull(i)) {
    return 0;
  }
  return rs.getLong(i);
}

/** 可空数值列：NULL 返回 undefined（章节序号可能为空） */
function readOptNum(
  rs: relationalStore.ResultSet, idx: Map<string, number>, name: string,
): number | undefined {
  const i = colOf(idx, name);
  if (i === NO_COLUMN || rs.isColumnNull(i)) {
    return undefined;
  }
  return rs.getLong(i);
}

export class BookMarkingDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private async selectList(
    sql: string, args: Array<relationalStore.ValueType>,
  ): Promise<BookMarking[]> {
    const rs = await this.store.querySql(sql, args);
    const out: BookMarking[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.readMark(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  private async scalarNum(
    sql: string, args: Array<relationalStore.ValueType>,
  ): Promise<number> {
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

  private readMark(rs: relationalStore.ResultSet, idx: Map<string, number>): BookMarking {
    const m = new BookMarking();
    m.id = readStr(rs, idx, 'id');
    m.bookUrl = readStr(rs, idx, 'bookUrl');
    m.bookName = readStr(rs, idx, 'bookName');
    m.bookAuthor = readStr(rs, idx, 'bookAuthor');
    m.chapterIndex = readOptNum(rs, idx, 'chapterIndex');
    m.anchorJson = readStr(rs, idx, 'anchorJson');
    m.styleJson = readStr(rs, idx, 'styleJson');
    m.note = readStr(rs, idx, 'note');
    m.chapterName = readStr(rs, idx, 'chapterName');
    m.enabled = readNum(rs, idx, 'enabled') !== 0;
    m.createdAt = readNum(rs, idx, 'createdAt');
    m.updatedAt = readNum(rs, idx, 'updatedAt');
    return m;
  }

  private toValues(m: BookMarking): Array<relationalStore.ValueType> {
    // 三处可空语义在这里落地：undefined→NULL、''→NULL、boolean→0/1
    const chapterIndex: relationalStore.ValueType =
      m.chapterIndex === undefined ? null : m.chapterIndex;
    const styleJson: relationalStore.ValueType =
      m.styleJson.length === 0 ? null : m.styleJson;
    return [
      m.id, m.bookUrl, m.bookName, m.bookAuthor, chapterIndex, m.anchorJson,
      styleJson, m.note, m.chapterName, m.enabled ? 1 : 0, m.createdAt, m.updatedAt,
    ];
  }

  // ── 读 ──

  /** 全部标记，按更新时间倒序 */
  async all(): Promise<BookMarking[]> {
    return await this.selectList(
      `select * from ${BOOK_MARKING_TABLE} order by updatedAt desc`, []);
  }

  /** 某本书的全部标记（跨源关联：书名 + 作者）。按章节与创建时间升序，供渲染按序叠加 */
  async byBook(bookName: string, bookAuthor: string): Promise<BookMarking[]> {
    return await this.selectList(
      `select * from ${BOOK_MARKING_TABLE} where bookName = ? and bookAuthor = ? ` +
      `order by chapterIndex asc, createdAt asc`,
      [bookName, bookAuthor]);
  }

  /** 某个源下的全部标记（不跨源） */
  async byBookUrl(bookUrl: string): Promise<BookMarking[]> {
    return await this.selectList(
      `select * from ${BOOK_MARKING_TABLE} where bookUrl = ? ` +
      `order by chapterIndex asc, createdAt asc`,
      [bookUrl]);
  }

  /** 某一章的全部标记（渲染当前章时用） */
  async byChapter(bookName: string, bookAuthor: string, chapterIndex: number): Promise<BookMarking[]> {
    return await this.selectList(
      `select * from ${BOOK_MARKING_TABLE} ` +
      `where bookName = ? and bookAuthor = ? and chapterIndex = ? order by createdAt asc`,
      [bookName, bookAuthor, chapterIndex]);
  }

  /** 某一章里需要渲染的标记（只取 enabled） */
  async renderableByChapter(
    bookName: string, bookAuthor: string, chapterIndex: number,
  ): Promise<BookMarking[]> {
    return await this.selectList(
      `select * from ${BOOK_MARKING_TABLE} ` +
      `where bookName = ? and bookAuthor = ? and chapterIndex = ? and enabled = 1 ` +
      `order by createdAt asc`,
      [bookName, bookAuthor, chapterIndex]);
  }

  /** 某本书里带笔记的条目（目录 Sheet 的「笔记」页用） */
  async notesByBook(bookName: string, bookAuthor: string): Promise<BookMarking[]> {
    return await this.selectList(
      `select * from ${BOOK_MARKING_TABLE} ` +
      `where bookName = ? and bookAuthor = ? and length(trim(note)) > 0 ` +
      `order by chapterIndex asc, createdAt asc`,
      [bookName, bookAuthor]);
  }

  /** 按 id 取单条；不存在返回 null */
  async byId(id: string): Promise<BookMarking | null> {
    const list = await this.selectList(
      `select * from ${BOOK_MARKING_TABLE} where id = ? limit 1`, [id]);
    return list.length > 0 ? list[0] : null;
  }

  /** 关键字搜索（书名 / 章节名 / 备注 / 选中文本） */
  async search(query: string): Promise<BookMarking[]> {
    if (query.length === 0) {
      return await this.all();
    }
    const like: string = `%${query}%`;
    return await this.selectList(
      `select * from ${BOOK_MARKING_TABLE} where bookName like ? or chapterName like ? ` +
      `or note like ? or anchorJson like ? order by updatedAt desc`,
      [like, like, like, like]);
  }

  /** 总数 */
  async count(): Promise<number> {
    return await this.scalarNum(`select count(*) from ${BOOK_MARKING_TABLE}`, []);
  }

  /** 某本书的标记数 */
  async countByBook(bookName: string, bookAuthor: string): Promise<number> {
    return await this.scalarNum(
      `select count(*) from ${BOOK_MARKING_TABLE} where bookName = ? and bookAuthor = ?`,
      [bookName, bookAuthor]);
  }

  /** 某本书某章的标记数（章标题旁显示「N 条划线」用） */
  async countByChapter(bookName: string, bookAuthor: string, chapterIndex: number): Promise<number> {
    return await this.scalarNum(
      `select count(*) from ${BOOK_MARKING_TABLE} ` +
      `where bookName = ? and bookAuthor = ? and chapterIndex = ?`,
      [bookName, bookAuthor, chapterIndex]);
  }

  /**
   * 找同一处已有的标记（去重判定）。
   * 条件对齐上游 SaveMarkingUseCase.find：书名 + 作者 + 章节 + 章内位置。
   * 文本比较交给调用方用 anchorDedupKey / normalizeProcessText 复核 ——
   * SQL 里对 JSON 列做文本匹配不可靠，这里只做粗筛，精判在 ViewModel。
   */
  async findByPosition(
    bookName: string, bookAuthor: string, chapterIndex: number, chapterPosition: number,
  ): Promise<BookMarking[]> {
    return await this.selectList(
      `select * from ${BOOK_MARKING_TABLE} ` +
      `where bookName = ? and bookAuthor = ? and chapterIndex = ? ` +
      `and anchorJson like ?`,
      [bookName, bookAuthor, chapterIndex, `%"chapterPosition":${chapterPosition}%`]);
  }

  // ── 写 ──

  /** 插入或覆盖（主键冲突即替换） */
  async upsert(...marks: BookMarking[]): Promise<void> {
    for (let i = 0; i < marks.length; i++) {
      await this.exec(MARK_INSERT_SQL, this.toValues(marks[i]));
    }
  }

  /** 更新（按主键 id） */
  async update(...marks: BookMarking[]): Promise<void> {
    for (let i = 0; i < marks.length; i++) {
      const values = this.toValues(marks[i]);
      const args: Array<relationalStore.ValueType> = values.slice(1);
      args.push(values[0]);
      await this.exec(MARK_UPDATE_SQL, args);
    }
  }

  /** 按主键删单条 */
  async deleteById(id: string): Promise<void> {
    await this.exec(`delete from ${BOOK_MARKING_TABLE} where id = ?`, [id]);
  }

  /** 批量删 */
  async delete(...marks: BookMarking[]): Promise<void> {
    for (let i = 0; i < marks.length; i++) {
      await this.deleteById(marks[i].id);
    }
  }

  /** 删除某本书的全部标记 */
  async deleteByBook(bookName: string, bookAuthor: string): Promise<void> {
    await this.exec(
      `delete from ${BOOK_MARKING_TABLE} where bookName = ? and bookAuthor = ?`,
      [bookName, bookAuthor]);
  }

  /** 删除某章的全部标记 */
  async deleteByChapter(bookName: string, bookAuthor: string, chapterIndex: number): Promise<void> {
    await this.exec(
      `delete from ${BOOK_MARKING_TABLE} ` +
      `where bookName = ? and bookAuthor = ? and chapterIndex = ?`,
      [bookName, bookAuthor, chapterIndex]);
  }

  /** 启用/停用单条（停用后保留但不渲染） */
  async setEnabled(id: string, enabled: boolean, now: number): Promise<void> {
    await this.exec(
      `update ${BOOK_MARKING_TABLE} set enabled = ?, updatedAt = ? where id = ?`,
      [enabled ? 1 : 0, now, id]);
  }

  /** 更新备注 */
  async setNote(id: string, note: string, now: number): Promise<void> {
    await this.exec(
      `update ${BOOK_MARKING_TABLE} set note = ?, updatedAt = ? where id = ?`,
      [note, now, id]);
  }

  /** 清空全部（危险操作，仅导入/重置流程调用） */
  async clear(): Promise<void> {
    await this.exec(`delete from ${BOOK_MARKING_TABLE}`, []);
  }
}
