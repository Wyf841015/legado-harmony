/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookSeries.kt（609 B）
 * 差异：
 *   · Room @Entity(tableName = "book_series") → relationalStore 表 book_series
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_BOOK_SERIES：只有 name / cover 两列，字段一一对应
 *   · 主键是业务字段 **name**（系列名，不是自增 id）：Book.seriesId 存的就是这个系列名，
 *     两表靠字符串关联（books.seriesId → book_series.name），**没有**数值外键
 *   · cover: String? → string，'' 等价于 null（表示「用成员书封面拼贴」，不是「没有封面」）
 *
 * 用途：书架折叠收纳系列的元数据；书籍归属仍由 Book.seriesId 表达，这张表只补书籍放不下的东西。
 * 没有成员书时这里可能残留一行 —— 聚合时以 books 为准，不会显示空系列。
 */

/** 表名。与 legado Room @Entity(tableName = "book_series") 一致 */
export const BOOK_SERIES_TABLE: string = 'book_series';

/** 书籍收纳系列（书架折叠展示） */
export class BookSeries {
  /** **主键**：系列名（Book.seriesId 引用它） */
  name: string = '';

  /** 系列封面（本地封面文件路径 externalFiles/covers/…）；'' = 用成员封面拼贴 */
  cover: string = '';

  /** 是否有独立系列封面 */
  hasCover(): boolean {
    return this.cover.length > 0;
  }

  /** 主键比较（等价于 Kotlin data class 的 name 唯一语义） */
  hasSameKey(other: BookSeries): boolean {
    return this.name === other.name;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): BookSeries {
    const bookSeries = new BookSeries();
    bookSeries.name = this.name;
    bookSeries.cover = this.cover;
    return bookSeries;
  }

  /** 序列化成本实体的 JSON（跨页传参 / AppStorage） */
  bookSeriesToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（跨页传参/本地缓存的 JSON 可能被旧版本写坏） */
  static bookSeriesFromJson(json: string): BookSeries | null {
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
    const bookSeries = new BookSeries();
    if (typeof obj.name === 'string') {
      bookSeries.name = obj.name as string;
    }
    if (typeof obj.cover === 'string') {
      bookSeries.cover = obj.cover as string;
    }
    return bookSeries;
  }
}
