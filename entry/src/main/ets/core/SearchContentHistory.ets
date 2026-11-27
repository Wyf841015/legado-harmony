/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/SearchContentHistory.kt（604 B）
 * 差异：
 *   · Room @Entity(tableName = "search_content_history",
 *     unique index (bookName, bookAuthor, query)) → relationalStore 表 search_content_history
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_SEARCH_CONTENT_HISTORY，字段与列一一对应
 *   · 主键 id 是 INTEGER AUTOINCREMENT：上游 @PrimaryKey(autoGenerate = true) var id: Long = 0，
 *     这里沿用 **id = 0 表示交给数据库自增**；业务唯一键是 (bookName, bookAuthor, query) → isSameEntry()
 *   · bookName / bookAuthor: String? (@ColumnInfo default '') → string，'' 等价于 null
 *   · time 默认 Date.now()，与上游 System.currentTimeMillis() 等价
 */

/** 表名。与 legado Room @Entity(tableName = "search_content_history") 一致 */
export const SEARCH_CONTENT_HISTORY_TABLE: string = 'search_content_history';

/** 正文内搜索历史（本书内搜过什么词） */
export class SearchContentHistory {
  /** **主键**（AUTOINCREMENT）。0 = 未落库（交给数据库自增） */
  id: number = 0;

  /** 书名；'' 等价于上游 null（全书搜索时可能没有书名） */
  bookName: string = '';

  /** 作者；'' 等价于上游 null */
  bookAuthor: string = '';

  /** 搜索词 */
  query: string = '';

  /** 搜索时间（毫秒） */
  time: number = Date.now();

  /** 业务唯一键比较：(bookName, bookAuthor, query) 三者全等（对应上游的唯一索引） */
  isSameEntry(other: SearchContentHistory): boolean {
    return this.bookName === other.bookName
      && this.bookAuthor === other.bookAuthor
      && this.query === other.query;
  }

  /** 主键比较（转成字符串：SearchContentHistory 同时存在数字 id 与非自增业务键两种身份） */
  hasSameKey(other: SearchContentHistory): boolean {
    return this.id === other.id;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): SearchContentHistory {
    const searchContentHistory = new SearchContentHistory();
    searchContentHistory.id = this.id;
    searchContentHistory.bookName = this.bookName;
    searchContentHistory.bookAuthor = this.bookAuthor;
    searchContentHistory.query = this.query;
    searchContentHistory.time = this.time;
    return searchContentHistory;
  }

  /** 序列化成本实体的 JSON（备份导入导出 / 跨页传参用） */
  searchContentHistoryToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（旧备份里可能存着损坏/半截 JSON，不该让整个导入失败） */
  static searchContentHistoryFromJson(json: string): SearchContentHistory | null {
    if (json.length === 0) {
      return null;
    }
    let obj: Record<string, ESObject>;
    try {
      obj = JSON.parse(json) as Record<string, ESObject>;
    } catch (e) {
      return null;
    }
    if (obj === null || obj === undefined) {
      return null;
    }
    const searchContentHistory = new SearchContentHistory();
    if (typeof obj.id === 'number') {
      searchContentHistory.id = obj.id as number;
    }
    if (typeof obj.bookName === 'string') {
      searchContentHistory.bookName = obj.bookName as string;
    }
    if (typeof obj.bookAuthor === 'string') {
      searchContentHistory.bookAuthor = obj.bookAuthor as string;
    }
    if (typeof obj.query === 'string') {
      searchContentHistory.query = obj.query as string;
    }
    if (typeof obj.time === 'number') {
      searchContentHistory.time = obj.time as number;
    }
    return searchContentHistory;
  }
}
