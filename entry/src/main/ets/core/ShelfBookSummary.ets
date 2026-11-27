/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/ShelfBookSummary.kt（693 B）
 * 差异：
 *   · 上游这个类**没有 @Entity**：它是 books 表的**轻量投影**（SELECT 部分列），本文件同样不建表。
 *     十个字段全部对应 books 表的同名同名列（建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_BOOK），
 *     列名 → 字段名逐列一致，DaoRowReader 读完可直接赋值
 *   · coverUrl / customCoverUrl / latestChapterTitle: String? → string，'' 等价于 null
 *   · ⚠️ data/dao/BookDao.ets 里已有一份同字段的同名类（ShelfBookSummary），
 *     那是投影落库之前的临时定义；本文件是 core 层正式实体，待调用方切换后 DAO 内那份应删除
 *     （字段名/顺序完全一致，可无痛替换）。本文件不 import 任何实体，避免循环依赖。
 *
 * 用途：书架列表页 / 「加入书架」查重，只取展示需要的列，避免每次把整行 Book（含 intro/readConfig/
 * 变量等大字段）读进内存。
 */

/** 非持久化投影：不要用来建表（表是 books） */
export class ShelfBookSummary {
  /** 书源 URL，books 表主键（这里不是本类主键，只做身份） */
  bookUrl: string = '';

  /** 书名 */
  name: string = '';

  /** 作者 */
  author: string = '';

  /** 封面 URL（书源取得）；'' 等价于上游 null */
  coverUrl: string = '';

  /** 自定义封面 URL（用户设置）；'' 等价于上游 null */
  customCoverUrl: string = '';

  /** 书源 URL；本地书为 'loc_book' */
  origin: string = '';

  /** 书源名 或 本地文件名 */
  originName: string = '';

  /** 目录总数 */
  totalChapterNum: number = 0;

  /** 最新章节标题；'' 等价于上游 null */
  latestChapterTitle: string = '';

  /** 最近阅读时间（毫秒）；书架按此排序 */
  durChapterTime: number = 0;

  /** 是否有用户自定义封面 */
  hasCustomCover(): boolean {
    return this.customCoverUrl.length > 0;
  }

  /** 展示用封面：用户自定义优先 */
  displayCover(): string {
    return this.customCoverUrl.length > 0 ? this.customCoverUrl : this.coverUrl;
  }

  /** 展示用副标题：作者 + 最新章节（有则显示） */
  displaySubtitle(): string {
    if (this.latestChapterTitle.length === 0) {
      return this.author;
    }
    return `${this.author} · ${this.latestChapterTitle}`;
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): ShelfBookSummary {
    const shelfBookSummary = new ShelfBookSummary();
    shelfBookSummary.bookUrl = this.bookUrl;
    shelfBookSummary.name = this.name;
    shelfBookSummary.author = this.author;
    shelfBookSummary.coverUrl = this.coverUrl;
    shelfBookSummary.customCoverUrl = this.customCoverUrl;
    shelfBookSummary.origin = this.origin;
    shelfBookSummary.originName = this.originName;
    shelfBookSummary.totalChapterNum = this.totalChapterNum;
    shelfBookSummary.latestChapterTitle = this.latestChapterTitle;
    shelfBookSummary.durChapterTime = this.durChapterTime;
    return shelfBookSummary;
  }

  /** 序列化成本实体的 JSON（跨页传参 / AppStorage） */
  shelfBookSummaryToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（跨页传参/本地缓存的 JSON 可能被旧版本写坏） */
  static shelfBookSummaryFromJson(json: string): ShelfBookSummary | null {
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
    const shelfBookSummary = new ShelfBookSummary();
    if (typeof obj.bookUrl === 'string') {
      shelfBookSummary.bookUrl = obj.bookUrl as string;
    }
    if (typeof obj.name === 'string') {
      shelfBookSummary.name = obj.name as string;
    }
    if (typeof obj.author === 'string') {
      shelfBookSummary.author = obj.author as string;
    }
    if (typeof obj.coverUrl === 'string') {
      shelfBookSummary.coverUrl = obj.coverUrl as string;
    }
    if (typeof obj.customCoverUrl === 'string') {
      shelfBookSummary.customCoverUrl = obj.customCoverUrl as string;
    }
    if (typeof obj.origin === 'string') {
      shelfBookSummary.origin = obj.origin as string;
    }
    if (typeof obj.originName === 'string') {
      shelfBookSummary.originName = obj.originName as string;
    }
    if (typeof obj.totalChapterNum === 'number') {
      shelfBookSummary.totalChapterNum = obj.totalChapterNum as number;
    }
    if (typeof obj.latestChapterTitle === 'string') {
      shelfBookSummary.latestChapterTitle = obj.latestChapterTitle as string;
    }
    if (typeof obj.durChapterTime === 'number') {
      shelfBookSummary.durChapterTime = obj.durChapterTime as number;
    }
    return shelfBookSummary;
  }
}
