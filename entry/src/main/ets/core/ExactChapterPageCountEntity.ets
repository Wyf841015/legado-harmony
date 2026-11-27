/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/ExactChapterPageCountEntity.kt（790 字节）
 * 表：exact_chapter_page_counts（见 data/db/Schema.ets 的 SQL_CREATE_EXACT_CHAPTER_PAGE_COUNT）
 * 主键：**(bookId, chapterId, layoutSignature) 三列联合**（上游 @Entity(primaryKeys = [...])）
 * 索引：bookId/layoutSignature
 * 外键：bookId → books(bookUrl) **ON DELETE CASCADE**（书删了，分页缓存跟着删）
 *
 * 用途：分页缓存 —— 记住「某章在某套排版参数下精确有多少页」。
 * 分页器先按内容哈希 + 排版签名查这张表，命中就不用重新排一遍正文
 * （精确页数要跑完整个布局，长章节很贵）。
 *
 * 差异（逐条对照 Kotlin）：
 *   · 联合主键不是自增 id —— 本类**没有** id 字段；判等/定位用 hasSameKey() / compositeKey()
 *   · **外键不 import Book**（实体互不依赖，防循环）：级联删除由建表 DDL 保证，
 *     bookId 语义上就是 Book.bookUrl
 *   · `contentHash: Long` / `layoutSignature: Long` → `number`（ArkTS 无 Long）。
 *     ⚠️ JS number 只保证 2^53 内精确：哈希/签名生成侧**必须**产出 ≤ 9007199254740991 的值
 *     （53 位哈希即可），否则末几位会被浮点吞掉，导致「永远查不中、每次都重排」。
 *     为此提供 isSafeHash()，写入前校验（判失败宁可返回 false 让上层重算，也不要静默存坏值）
 *   · 全字段基本类型，无数组/Map 列
 *   · `xxxToJson()` + `static xxxFromJson()`：调试导出 / 跨页传参
 *
 * 本文件零 import。
 */

/** JS number 能精确表示的最大整数（2^53 - 1）；哈希列必须落在它之内 */
export const EXACT_PAGE_COUNT_MAX_SAFE_HASH: number = 9007199254740991;

/** 联合主键视图（非表列）：一条分页缓存的完整身份 */
export interface ExactChapterPageCountKey {
  bookId: string;
  chapterId: string;
  layoutSignature: number;
}

/** 从 JSON 对象里取字符串；缺失/类型不符返回 '' */
function readStr(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  return typeof v === 'string' ? v as string : '';
}

/** 取数值；缺失/类型不符返回 def */
function readNum(obj: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = obj[key];
  return typeof v === 'number' ? v as number : def;
}

/**
 * 章节精确页数缓存。
 *
 * 三个键缺一不可：换书、换章、换排版（字号/行距/字体/边距/屏幕宽高的签名）都必须重算。
 */
export class ExactChapterPageCountEntity {
  /** 书 id（= Book.bookUrl）—— 主键第 1 列，同时是外键（ON DELETE CASCADE） */
  bookId: string = '';

  /** 章 id（同一本书内的章标识，非章序号）—— 主键第 2 列 */
  chapterId: string = '';

  /** 章序号（冗余，按序清理/预览用） */
  chapterIndex: number = 0;

  /** 正文内容哈希（≤ 2^53，见 EXACT_PAGE_COUNT_MAX_SAFE_HASH） */
  contentHash: number = 0;

  /** 排版签名哈希（字号/行距/字体/边距/视口尺寸的综合值）—— 主键第 3 列 */
  layoutSignature: number = 0;

  /** 分页引擎版本：引擎改了分页算法就号段+1，老缓存自然失效 */
  engineVersion: number = 0;

  /** 精确总页数 */
  pageCount: number = 0;

  /** 写入/刷新时间（毫秒），按龄清理用 */
  updatedAt: number = 0;

  /**
   * 哈希值是否在 number 精确范围内。
   * 生成侧应保证；写入前调用它校验，越界就重算而不是存一个被截断的值。
   */
  static isSafeHash(value: number): boolean {
    if (!Number.isFinite(value)) {
      return false;
    }
    return Math.abs(value) <= EXACT_PAGE_COUNT_MAX_SAFE_HASH;
  }

  /** 三个哈希/版本字段是否都可信（写入前的守门） */
  hasSafeHashes(): boolean {
    return ExactChapterPageCountEntity.isSafeHash(this.contentHash)
      && ExactChapterPageCountEntity.isSafeHash(this.layoutSignature);
  }

  /** 缓存是否可复用（同内容 + 同排版 + 同引擎版本） */
  matches(contentHash: number, layoutSignature: number, engineVersion: number): boolean {
    return this.contentHash === contentHash
      && this.layoutSignature === layoutSignature
      && this.engineVersion === engineVersion;
  }

  /** 联合主键视图 */
  key(): ExactChapterPageCountKey {
    const k: ExactChapterPageCountKey = {
      bookId: this.bookId,
      chapterId: this.chapterId,
      layoutSignature: this.layoutSignature
    };
    return k;
  }

  /** 三列联合主键判等 */
  hasSameKey(other: ExactChapterPageCountEntity): boolean {
    return this.bookId === other.bookId
      && this.chapterId === other.chapterId
      && this.layoutSignature === other.layoutSignature;
  }

  /** 可直接当 Map 键的复合串（\u0001 分隔，避免 bookId/chapterId 里含分隔符撞车） */
  compositeKey(): string {
    return `${this.bookId}\u0001${this.chapterId}\u0001${this.layoutSignature}`;
  }

  /** 序列化成本实体的 JSON */
  exactChapterPageCountEntityToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static exactChapterPageCountEntityFromJson(json: string): ExactChapterPageCountEntity | null {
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
    const e = new ExactChapterPageCountEntity();
    e.bookId = readStr(obj, 'bookId');
    e.chapterId = readStr(obj, 'chapterId');
    e.chapterIndex = readNum(obj, 'chapterIndex', 0);
    e.contentHash = readNum(obj, 'contentHash', 0);
    e.layoutSignature = readNum(obj, 'layoutSignature', 0);
    e.engineVersion = readNum(obj, 'engineVersion', 0);
    e.pageCount = readNum(obj, 'pageCount', 0);
    e.updatedAt = readNum(obj, 'updatedAt', 0);
    return e;
  }
}
