/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookProgress.kt（519 B）
 * 差异：
 *   · 上游这个类**没有 @Entity**（不是表），只是阅读进度快照 DTO → 本文件同样不建表，
 *     字段名直接沿用 books 表里同名的六个列（bookUrl 之外），做投影/回写时零映射
 *   · ArkTS 只有一个构造函数 → 无参构造 + 静态工厂 of(...) 替代上游的 `constructor(book: Book)`
 *     （core 内实体不互相 import，所以不能收 Book 参数；调用方逐个传字段）
 *   · durChapterTitle: String? → string，'' 等价于 null（章节还没解析出来时）
 *   · Parcelable → xxxToJson()/xxxFromJson()，跨页用 JSON 传，不传对象引用
 *
 * 用途：阅读进度同步（同步到 WebDAV/服务端时只带这本书的定位信息 + 书名作者做身份）。
 */

/** 一本书的阅读进度快照（非持久化，不入库） */
export class BookProgress {
  /** 书名（与 author 一起作为跨设备身份，不是主键） */
  name: string = '';

  /** 作者 */
  author: string = '';

  /** 当前章节索引 */
  durChapterIndex: number = 0;

  /** 当前章节内字符偏移 */
  durChapterPos: number = 0;

  /** 最近阅读时间（毫秒） */
  durChapterTime: number = 0;

  /** 当前章节标题；'' 等价于上游 null */
  durChapterTitle: string = '';

  /** 上游 `constructor(book: Book)` 的等价物（字段由调用方从 Book 上取） */
  static of(name: string, author: string, chapterIndex: number, chapterPos: number,
    chapterTime: number, chapterTitle: string): BookProgress {
    const p = new BookProgress();
    p.name = name;
    p.author = author;
    p.durChapterIndex = chapterIndex;
    p.durChapterPos = chapterPos;
    p.durChapterTime = chapterTime;
    p.durChapterTitle = chapterTitle;
    return p;
  }

  /** 是否是同一本书（书名 + 作者，跨源不变） */
  isSameBook(name: string, author: string): boolean {
    return this.name === name && this.author === author;
  }

  /** 展示用标题：优先章节名，缺失时退化为书名 */
  displayTitle(): string {
    return this.durChapterTitle.length > 0 ? this.durChapterTitle : this.name;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): BookProgress {
    const bookProgress = new BookProgress();
    bookProgress.name = this.name;
    bookProgress.author = this.author;
    bookProgress.durChapterIndex = this.durChapterIndex;
    bookProgress.durChapterPos = this.durChapterPos;
    bookProgress.durChapterTime = this.durChapterTime;
    bookProgress.durChapterTitle = this.durChapterTitle;
    return bookProgress;
  }

  /** 序列化成本实体的 JSON（跨页传参 / AppStorage） */
  bookProgressToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（跨页传参/本地缓存的 JSON 可能被旧版本写坏） */
  static bookProgressFromJson(json: string): BookProgress | null {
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
    const bookProgress = new BookProgress();
    if (typeof obj.name === 'string') {
      bookProgress.name = obj.name as string;
    }
    if (typeof obj.author === 'string') {
      bookProgress.author = obj.author as string;
    }
    if (typeof obj.durChapterIndex === 'number') {
      bookProgress.durChapterIndex = obj.durChapterIndex as number;
    }
    if (typeof obj.durChapterPos === 'number') {
      bookProgress.durChapterPos = obj.durChapterPos as number;
    }
    if (typeof obj.durChapterTime === 'number') {
      bookProgress.durChapterTime = obj.durChapterTime as number;
    }
    if (typeof obj.durChapterTitle === 'string') {
      bookProgress.durChapterTitle = obj.durChapterTitle as string;
    }
    return bookProgress;
  }
}
