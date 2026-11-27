/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookChapterReview.kt（313 B）
 * 差异：
 *   · 上游这个类**没有 @Entity**（不建表）：它只是章节书评页的 Parcelable 传参载体 → 本文件同样不建表，
 *     跨页改走 review.bookChapterReviewToJson() / review.bookChapterReviewFromJson()
 *   · 上游只有 bookId / chapterId 两个 **Long**（Android Room 的自增数字 id）。
 *     本项目的 books 主键是 bookUrl(TEXT)、chapters 主键是 (url, bookUrl) —— 没有数字 id，
 *     所以额外补 **bookUrl / chapterUrl 两个字符串字段**（标「本项目扩展」）作为真正可查库的身份，
 *     保留 bookId/chapterId 只为与上游字段/备份结构对齐（本版本恒为 0 或调用方自带值）
 *   · summaryUrl 是书评页/摘要接口地址（空串表示没有）
 *   · @ColumnInfo(defaultValue = "0") → bookId 默认 0
 */

/** 章节书评指针（非持久化，跨页传参用；不建表） */
export class BookChapterReview {
  /** 书数字 id（上游字段；本项目无数字主键，恒 0） */
  bookId: number = 0;

  /** 章节数字 id（上游字段；本项目无数字主键，恒 0） */
  chapterId: number = 0;

  /** 书评/摘要地址 */
  summaryUrl: string = '';

  /** 【本项目扩展】书的 bookUrl（books 表主键），查库靠它 */
  bookUrl: string = '';

  /** 【本项目扩展】章节 url（chapters 表联合主键之一），查库靠它 */
  chapterUrl: string = '';

  /** 是否指向同一章（本项目以 bookUrl + chapterUrl 为准） */
  isSameTarget(other: BookChapterReview): boolean {
    return this.bookUrl === other.bookUrl && this.chapterUrl === other.chapterUrl;
  }

  /** 是否有可跳转的书评地址 */
  hasSummary(): boolean {
    return this.summaryUrl.trim().length > 0;
  }

  /** 由本项目字符串主键构造（上游 `BookChapterReview(bookId, chapterId, summaryUrl)` 的替代入口） */
  static of(bookUrl: string, chapterUrl: string, summaryUrl: string): BookChapterReview {
    const r = new BookChapterReview();
    r.bookUrl = bookUrl;
    r.chapterUrl = chapterUrl;
    r.summaryUrl = summaryUrl;
    return r;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): BookChapterReview {
    const bookChapterReview = new BookChapterReview();
    bookChapterReview.bookId = this.bookId;
    bookChapterReview.chapterId = this.chapterId;
    bookChapterReview.summaryUrl = this.summaryUrl;
    bookChapterReview.bookUrl = this.bookUrl;
    bookChapterReview.chapterUrl = this.chapterUrl;
    return bookChapterReview;
  }

  /** 序列化成本实体的 JSON（备份导入导出 / 跨页传参用） */
  bookChapterReviewToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（旧备份里可能存着损坏/半截 JSON） */
  static bookChapterReviewFromJson(json: string): BookChapterReview | null {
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
    const bookChapterReview = new BookChapterReview();
    if (typeof obj.bookId === 'number') {
      bookChapterReview.bookId = obj.bookId as number;
    }
    if (typeof obj.chapterId === 'number') {
      bookChapterReview.chapterId = obj.chapterId as number;
    }
    if (typeof obj.summaryUrl === 'string') {
      bookChapterReview.summaryUrl = obj.summaryUrl as string;
    }
    if (typeof obj.bookUrl === 'string') {
      bookChapterReview.bookUrl = obj.bookUrl as string;
    }
    if (typeof obj.chapterUrl === 'string') {
      bookChapterReview.chapterUrl = obj.chapterUrl as string;
    }
    return bookChapterReview;
  }
}
