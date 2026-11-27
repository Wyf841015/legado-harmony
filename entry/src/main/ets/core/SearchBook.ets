/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/SearchBook.kt
 * 差异：
 *   · Room @Entity(tableName = "searchBooks", indices = [(bookUrl unique), (origin not unique)],
 *     foreignKey origin → book_sources.bookSourceUrl ON DELETE CASCADE) → relationalStore 表 searchBooks
 *     （外键在 relationalStore 侧需手动级联，建表 DDL 见 data/db）
 *   · @Parcelize / Parcelable → 普通 class
 *   · **主键是 bookUrl（String），不是自增 id**
 *   · Kotlin `: BaseBook` 接口在本工程尚未落地（BaseBook.ets 由另一路迁移负责），
 *     因此这里把 BaseBook 的字段（name/author/kind/wordCount/variable/infoHtml/tocHtml）
 *     直接平铺成具体字段，**不写 implements**；等 BaseBook.ets 就绪后可改为 implements 并删掉重复声明
 *   · String? → string 默认 ''；Int → number；Long → number
 *   · init{} 里的 take(1000)/take(5000)/take(200) 截断 → 显式 normalize()，反序列化后必须调用一次
 *   · `by lazy variableMap` / `by lazy origins` → 普通方法 variableMap() / originList 数组
 *   · Comparable<SearchBook> → compareTo(other) 单签名方法
 *   · equals/hashCode → equalsBook()/hashCodeValue()
 *   · GSON 解析 → JSON.parse + Record<string, ESObject>（仅用于动态 JSON，符合规范）
 */
import { Book, BOOK_TYPE_TEXT, BOOK_TYPE_LOCAL, BOOK_TYPE_AUDIO, BOOK_TYPE_IMAGE, BOOK_TYPE_FILE, BOOK_TYPE_EPUB, BOOK_TYPE_MANGA } from './Book';

/** 表名，与 legado 保持一致 */
export const SEARCH_BOOK_TABLE: string = 'searchBooks';

/** bookUrl 唯一索引名 */
export const SEARCH_BOOK_INDEX_URL: string = 'index_searchBooks_bookUrl';

/** origin 普通索引名（按书源批量清理搜索结果时用） */
export const SEARCH_BOOK_INDEX_ORIGIN: string = 'index_searchBooks_origin';

/** 列表页简介最大长度（Kotlin init 中 kind.take(1000)） */
export const SEARCH_BOOK_KIND_MAX: number = 1000;
/** 简介最大长度 */
export const SEARCH_BOOK_INTRO_MAX: number = 5000;
/** 最新章节标题最大长度 */
export const SEARCH_BOOK_CHAPTER_TITLE_MAX: number = 200;

/** 全部本地书类型掩码（text|audio|image|file|local|epub|manga，对应 BookType.allBookTypeLocal） */
export const BOOK_TYPE_ALL_LOCAL_MASK: number =
  BOOK_TYPE_TEXT | BOOK_TYPE_AUDIO | BOOK_TYPE_IMAGE | BOOK_TYPE_FILE
  | BOOK_TYPE_LOCAL | BOOK_TYPE_EPUB | BOOK_TYPE_MANGA;

/** 搜索快照：搜索结果列表里的一条，也用于「换源」与「加入书架」的中间态 */
export class SearchBook {
  /** 详情页 URL。**主键**，唯一索引 */
  bookUrl: string = '';

  /** 书源 URL，外键指向 book_sources.bookSourceUrl（级联删除） */
  origin: string = '';

  /** 书源名称 */
  originName: string = '';

  /** 类型位标志，见 Book.BOOK_TYPE_*；默认 BookType.text */
  type: number = BOOK_TYPE_TEXT;

  /** 书名 */
  name: string = '';

  /** 作者 */
  author: string = '';

  /** 分类（截断至 1000 字符） */
  kind: string = '';

  /** 封面 URL */
  coverUrl: string = '';

  /** 简介（截断至 5000 字符） */
  intro: string = '';

  /** 字数（字符串，书源常返回「100万字」这类描述） */
  wordCount: string = '';

  /** 最新章节标题（截断至 200 字符） */
  latestChapterTitle: string = '';

  /** 目录页 URL（toc = table of contents） */
  tocUrl: string = '';

  /** 搜索到这条结果的时间（毫秒），过期清理用 */
  time: number = Date.now();

  /** 书源自定义变量（JSON 字符串） */
  variable: string = '';

  /** 书源内排序 */
  originOrder: number = 0;

  /** 章节字数文案（如「每章 3000 字」） */
  chapterWordCountText: string = '';

  /** 章节字数（估算值），-1 表示未知 */
  chapterWordCount: number = -1;

  /** 书源响应耗时（毫秒），-1 表示未测 */
  respondTime: number = -1;

  // ── 以下为非持久化运行时字段（Kotlin @Ignore @IgnoredOnParcel，不写库） ──

  /** 详情页 HTML 缓存 */
  infoHtml: string = '';

  /** 目录页 HTML 缓存 */
  tocHtml: string = '';

  /** 命中的书源集合（Kotlin by lazy origins: LinkedHashSet<String>），首元素恒为 origin */
  originList: string[] = [];

  /**
   * 应用 Kotlin init{} 里的长度截断。反序列化（DB 读回 / JSON 解析）之后必须调用一次，
   * 因为 ArkTS 没有构造期自动执行块。
   */
  normalize(): void {
    if (this.kind.length > SEARCH_BOOK_KIND_MAX) {
      this.kind = this.kind.substring(0, SEARCH_BOOK_KIND_MAX);
    }
    if (this.intro.length > SEARCH_BOOK_INTRO_MAX) {
      this.intro = this.intro.substring(0, SEARCH_BOOK_INTRO_MAX);
    }
    if (this.latestChapterTitle.length > SEARCH_BOOK_CHAPTER_TITLE_MAX) {
      this.latestChapterTitle = this.latestChapterTitle.substring(0, SEARCH_BOOK_CHAPTER_TITLE_MAX);
    }
    if (this.originList.length === 0 && this.origin.length > 0) {
      this.originList.push(this.origin);
    }
  }

  /** 等价于 Kotlin equals()：只看 bookUrl */
  equalsBook(other: SearchBook): boolean {
    return other.bookUrl === this.bookUrl;
  }

  /** 等价于 Kotlin hashCode() */
  hashCodeValue(): number {
    let h = 0;
    for (let i = 0; i < this.bookUrl.length; i++) {
      h = (h * 31 + this.bookUrl.charCodeAt(i)) | 0;
    }
    return h;
  }

  /** 等价于 Kotlin compareTo：originOrder 降序（书源权重高的排前面） */
  compareTo(other: SearchBook): number {
    return other.originOrder - this.originOrder;
  }

  /** 解析 variable 成键值表；脏 JSON 返回空表（对应 Kotlin variableMap） */
  variableMap(): Map<string, string> {
    const map = new Map<string, string>();
    if (this.variable.length === 0) {
      return map;
    }
    try {
      const obj = JSON.parse(this.variable) as Record<string, ESObject>;
      const keys = Object.keys(obj);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        const v = obj[k];
        if (typeof v === 'string') {
          map.set(k, v as string);
        }
      }
    } catch (e) {
      return map;
    }
    return map;
  }

  /** 记录又一个书源命中了同一本书（对应 Kotlin origins.add + addOrigin） */
  addOrigin(origin: string): void {
    if (origin.length === 0) {
      return;
    }
    if (this.originList.indexOf(origin) >= 0) {
      return;
    }
    this.originList.push(origin);
  }

  /** 命中的书源数量 */
  originCount(): number {
    return this.originList.length > 0 ? this.originList.length : 1;
  }

  /** 展示用最新章节标题；空则「无最新章节」 */
  getDisplayLastChapterTitle(): string {
    return this.latestChapterTitle.length > 0 ? this.latestChapterTitle : '无最新章节';
  }

  /**
   * 展示用简介：去首尾空白，空则「暂无简介」。
   * Kotlin 侧用 R.string.intro_show 包了「简介：」前缀，该装饰交由 UI 层处理。
   */
  trimIntro(): string {
    const t = this.intro.trim();
    return t.length > 0 ? t : '暂无简介';
  }

  /** 释放 HTML 缓存（列表滚出屏幕 / 结果过期时调用，对应 Kotlin releaseHtmlData） */
  releaseHtmlData(): void {
    this.infoHtml = '';
    this.tocHtml = '';
  }

  /** 搜索结果 -> 书架书籍的唯一标识（origin + bookUrl），多书源合并时用 */
  primaryStr(): string {
    return this.origin + this.bookUrl;
  }

  /** 本结果与给定类型是否同为本地书系（掩码比较，对应 Kotlin sameBookTypeLocal） */
  sameBookTypeLocal(bookType: number): boolean {
    return (this.type & BOOK_TYPE_ALL_LOCAL_MASK) === (bookType & BOOK_TYPE_ALL_LOCAL_MASK);
  }

  /** 转为书架实体 Book，字段映射与 Kotlin toBook() 完全一致（listIntro 复用 intro） */
  toBook(): Book {
    const book = new Book();
    book.name = this.name;
    book.author = this.author;
    book.kind = this.kind;
    book.bookUrl = this.bookUrl;
    book.origin = this.origin;
    book.originName = this.originName;
    book.type = this.type;
    book.wordCount = this.wordCount;
    book.latestChapterTitle = this.latestChapterTitle;
    book.coverUrl = this.coverUrl;
    book.intro = this.intro;
    book.listIntro = this.intro;
    book.tocUrl = this.tocUrl;
    book.originOrder = this.originOrder;
    book.variable = this.variable;
    book.infoHtml = this.infoHtml;
    book.tocHtml = this.tocHtml;
    return book;
  }
}
