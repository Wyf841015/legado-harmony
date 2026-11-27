/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/Bookmark.kt
 * 差异：
 *   · Room @Entity(tableName = "bookmarks", indices = [(bookName, bookAuthor)]) → relationalStore 表 bookmarks
 *   · @Parcelize / Parcelable → 普通 class（ArkTS 无 parcelize，跨页传参用 id 查库）
 *   · **主键是 time（毫秒时间戳），不是自增 id**：同一毫秒内加两个书签会撞键，legado 就是这个行为，保持兼容
 *   · bookAuthor: @ColumnInfo(defaultValue = "") → string 默认 ''
 *   · 索引 index_bookmarks_bookName_bookAuthor 用于「按书查书签」，建表时需保留
 */

/** 表名，与 legado 保持一致 */
export const BOOKMARK_TABLE: string = 'bookmarks';

/** 按书查书签的复合索引名 */
export const BOOKMARK_INDEX_BOOK: string = 'index_bookmarks_bookName_bookAuthor';

/** 书签：记录某章某位置的正文摘录 */
export class Bookmark {
  /** 创建时间（毫秒）。**主键**（legado 用时间戳当主键，无 id 字段） */
  time: number = Date.now();

  /** 书名（索引列 1/2） */
  bookName: string = '';

  /** 作者（索引列 2/2） */
  bookAuthor: string = '';

  /** 创建时的书源（源指纹）：跳转校验用。书签仍按书名+作者关联，换源后保留 */
  bookUrl: string = '';

  /** 章节序号 */
  chapterIndex: number = 0;

  /** 章节内字符偏移 */
  chapterPos: number = 0;

  /** 章节名 */
  chapterName: string = '';

  /** 书签关联的原文片段 */
  bookText: string = '';

  /** 用户备注/摘录内容 */
  content: string = '';

  /** 主键比较（等价于 Kotlin data class 的 time 唯一语义） */
  hasSameKey(other: Bookmark): boolean {
    return this.time === other.time;
  }

  /** 是否指向同一本书（书名+作者），与换源无关 */
  isSameBook(bookName: string, bookAuthor: string): boolean {
    return this.bookName === bookName && this.bookAuthor === bookAuthor;
  }

  /** 展示用标题：优先章节名，缺失时退化为书名 */
  displayTitle(): string {
    return this.chapterName.length > 0 ? this.chapterName : this.bookName;
  }

  /** 展示用摘录：优先用户备注，其次原文片段；均按空白压缩、超长截断 */
  displayContent(maxLength: number): string {
    const raw = this.content.length > 0 ? this.content : this.bookText;
    const compact = raw.replace(/\s+/g, ' ').trim();
    if (maxLength <= 0 || compact.length <= maxLength) {
      return compact;
    }
    return `${compact.substring(0, maxLength)}…`;
  }

  /** 浅拷贝（time 归零，便于另存为新书签由调用方重新打点） */
  copyAsNew(): Bookmark {
    const b = new Bookmark();
    b.time = 0;
    b.bookName = this.bookName;
    b.bookAuthor = this.bookAuthor;
    b.bookUrl = this.bookUrl;
    b.chapterIndex = this.chapterIndex;
    b.chapterPos = this.chapterPos;
    b.chapterName = this.chapterName;
    b.bookText = this.bookText;
    b.content = this.content;
    return b;
  }
}
