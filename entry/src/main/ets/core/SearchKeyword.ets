/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/SearchKeyword.kt（544 B）
 * 差异：
 *   · Room @Entity(tableName = "search_keywords", unique index on word) → relationalStore 表 search_keywords
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_SEARCH_KEYWORD：word / usage / lastUseTime 三列，字段一一对应
 *   · 主键是业务字段 **word**（不是自增 id），与上游 @PrimaryKey var word 一致
 *   · @Parcelize / Parcelable → 普通 class
 *   · usage 默认 1（上游同值）：首次搜索就记 1 次
 *   · lastUseTime 默认 Date.now()，与上游 System.currentTimeMillis() 等价
 */

/** 表名。与 legado Room @Entity(tableName = "search_keywords") 一致 */
export const SEARCH_KEYWORD_TABLE: string = 'search_keywords';

/** 搜索关键词历史（按使用次数/最近使用时间排序展示） */
export class SearchKeyword {
  /** **主键**：关键词原文 */
  word: string = '';

  /** 使用次数，默认 1 */
  usage: number = 1;

  /** 最后一次使用时间（毫秒） */
  lastUseTime: number = Date.now();

  /** 再搜一次：次数 +1 并刷新时间（对应上游 search_keywords 的 upsert 语义） */
  bump(nowMs: number): void {
    this.usage = this.usage + 1;
    this.lastUseTime = nowMs;
  }

  /** 主键比较（忽略大小写与首尾空白，与搜索去重口径一致） */
  hasSameKey(other: SearchKeyword): boolean {
    return this.word.trim().toLowerCase() === other.word.trim().toLowerCase();
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): SearchKeyword {
    const searchKeyword = new SearchKeyword();
    searchKeyword.word = this.word;
    searchKeyword.usage = this.usage;
    searchKeyword.lastUseTime = this.lastUseTime;
    return searchKeyword;
  }

  /** 序列化成本实体的 JSON（备份导入导出 / 跨页传参用） */
  searchKeywordToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（旧备份里可能存着损坏/半截 JSON，不该让整个导入失败） */
  static searchKeywordFromJson(json: string): SearchKeyword | null {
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
    const searchKeyword = new SearchKeyword();
    if (typeof obj.word === 'string') {
      searchKeyword.word = obj.word as string;
    }
    if (typeof obj.usage === 'number') {
      searchKeyword.usage = obj.usage as number;
    }
    if (typeof obj.lastUseTime === 'number') {
      searchKeyword.lastUseTime = obj.lastUseTime as number;
    }
    return searchKeyword;
  }
}
