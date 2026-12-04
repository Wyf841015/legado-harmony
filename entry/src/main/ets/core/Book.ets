/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/Book.kt（15001 字节）
 * 差异：
 *   · Kotlin data class + Parcelable → 普通 class（ArkTS 无 parcelize）
 *   · Room @Entity("books") → relationalStore 表 books（建表 DDL 见 data/db/BookTable.ets）
 *   · 主键沿用 bookUrl（String），legado 就是拿 URL 当主键，不是自增 id
 *   · `by lazy variableMap` → 显式惰性方法 variableMap()
 *   · Long 统一用 number（ArkTS 无 Long；毫秒时间戳在 double 安全整数范围内）
 *   · 非持久化字段（infoHtml/tocHtml/downloadUrls）加 @Transient 注释说明不入库
 */
import { ReadConfig, PAGE_ANIM_SCROLL } from './ReadConfig';
import { BaseBook } from './BaseBook';

/**
 * 书籍类型位标志，严格对应 legado constant/BookType.kt（已核对上游源码）
 *
 * ⚠️ 这些是**二进制位**，不是序号：video 占 4 是上游保留位，其余类型从 8 起。
 * 初版这里曾误写成 0/1/2/4/8/16/32 的连续序号，会让所有按位查询静默落空
 * （`type & 64` 永远为 0，`books.type` 筛选、isImage() 判定全失效），已修正。
 */
export const BOOK_TYPE_VIDEO: number = 4;
export const BOOK_TYPE_TEXT: number = 8;
export const BOOK_TYPE_UPDATE_ERROR: number = 16;
export const BOOK_TYPE_AUDIO: number = 32;
export const BOOK_TYPE_IMAGE: number = 64;
export const BOOK_TYPE_WEB_FILE: number = 128;
export const BOOK_TYPE_LOCAL: number = 256;
export const BOOK_TYPE_ARCHIVE: number = 512;
export const BOOK_TYPE_NOT_SHELF: number = 1024;

/** 所有可从书源转换的类型 = text|image|audio|video|webFile */
export const ALL_BOOK_TYPE: number = 236;

/** 上面的全集再加上 local */
export const ALL_BOOK_TYPE_LOCAL: number = 492;

/** 本地书的伪书源标识 */
export const BOOK_LOCAL_TAG: string = 'loc_book';

/** WebDAV 书籍的 origin 前缀，可从 webDav 更新或重新下载 */
export const BOOK_WEBDAV_TAG: string = 'webDav::';

export class Book extends BaseBook {
  /** 目录页 URL（toc = table of contents） */
  tocUrl: string = '';

  /** 书源 URL；本地书为 BOOK_LOCAL_TAG */
  origin: string = BOOK_LOCAL_TAG;

  /** 书源名称，或本地书籍文件名 */
  originName: string = '';

  /** 分类（用户修改） */
  customTag: string = '';

  /** 所属收纳系列名，空串表示未收纳（对应 Kotlin 侧 null） */
  seriesId: string = '';

  /** 系列内卷序，从 0 开始，仅 seriesId 非空时有意义 */
  seriesOrder: number = 0;

  /** 封面 URL（书源获取） */
  coverUrl: string = '';

  /** 封面 URL（用户修改） */
  customCoverUrl: string = '';

  /** 简介（书源获取，最长 5000） */
  intro: string = '';

  /** 简介（用户修改） */
  customIntro: string = '';

  /** 备注（最长 1000） */
  remark: string = '';

  /** 自定义字符集名称（仅本地书） */
  charset: string = '';

  /** 类型位标志，见 BOOK_TYPE_* */
  type: number = BOOK_TYPE_TEXT;

  /** 自定义分组索引号 */
  group: number = 0;

  /** 私密书籍标记（与分组无关；私密判定 = 本标记 ∪ 所属私密分组） */
  isPrivate: boolean = false;

  /** 最新章节标题 */
  latestChapterTitle: string = '';

  /** 最新章节更新时间（毫秒） */
  latestChapterTime: number = 0;

  /** 最近一次检查书籍信息的时间（毫秒） */
  lastCheckTime: number = 0;

  /** 最近一次发现新章节的数量 */
  lastCheckCount: number = 0;

  /** 目录总数 */
  totalChapterNum: number = 0;

  /** 当前章节名称 */
  durChapterTitle: string = '';

  /** 当前章节索引 */
  durChapterIndex: number = 0;

  /** 当前阅读进度（首行字符索引） */
  durChapterPos: number = 0;

  /** 最近一次阅读时间（毫秒） */
  durChapterTime: number = 0;

  /** 刷新书架时是否更新这本书的信息 */
  canUpdate: boolean = true;

  /** 单独为本书关闭阅读记录 */
  disableReadRecord: boolean = false;

  /** 手动排序 */
  order: number = 0;

  /** 书源内排序 */
  originOrder: number = 0;

  /** 单本书的阅读设置（JSON 字符串，入库） */
  readConfig: string = '';

  /** 同步时间（毫秒） */
  syncTime: number = 0;

  /** 列表场景简介（发现页取到的那份，与详情 intro 不同规则） */
  listIntro: string = '';

  // ── 以下为非持久化运行时字段（不写入 relationalStore） ──
  // infoHtml / tocHtml 由 BaseBook 提供

  /** 备用下载地址（@Transient） */
  downloadUrls: string[] = [];

  // ── 派生访问 ──

  /** 解析后的阅读设置对象（惰性，每次调用读 readConfig JSON） */
  readConfigObj(): ReadConfig {
    return ReadConfig.fromJson(this.readConfig);
  }

  /** 写回阅读设置 */
  setReadConfigObj(cfg: ReadConfig): void {
    this.readConfig = cfg.toJson();
  }


  /** 去掉作者名里的「作者：」「著」等噪声 */
  realAuthor(): string {
    return this.author.replace(/^\s*(作\s*者[:：]?\s*)/, '').replace(/\s*(著|作品)\s*$/, '').trim();
  }

  /** 未读章节数 */
  unreadChapterNum(): number {
    const n = this.totalChapterNum - this.durChapterIndex - 1;
    return n > 0 ? n : 0;
  }

  /** 展示用封面（用户自定义优先） */
  displayCover(): string {
    return this.customCoverUrl.length > 0 ? this.customCoverUrl : this.coverUrl;
  }

  /** 展示用简介（用户自定义优先） */
  displayIntro(): string {
    return this.customIntro.length > 0 ? this.customIntro : this.intro;
  }

  /** 展示用分类（用户自定义优先） */
  displayTag(): string {
    return this.customTag.length > 0 ? this.customTag : this.kind;
  }

  // ── 类型判定（严格对齐 legado help/book/BookExtensions.kt） ──

  /** isType(t) 等价：`type and t > 0` */
  isType(bookType: number): boolean {
    return (this.type & bookType) > 0;
  }

  /** 上游 Book.addType：`type = type or it` */
  addType(bookType: number): void {
    this.type = this.type | bookType;
  }

  /**
   * 上游 Book.removeAllBookType()：清掉所有「可从书源转换」的类型位
   * （text|image|audio|video|webFile），保留 local/archive/notShelf/updateError。
   *
   * 用途：详情页刷新时按**当前书源**重设类型 —— 上游 getBookInfoAwait 就是
   * `removeAllBookType() + addType(bookSource.getBookType())`。
   * 不清掉就重设的话，旧书一旦被写成 TEXT 就永远变不回漫画（见 BookInfoViewModel）。
   */
  removeAllBookType(): void {
    this.type = this.type & ~ALL_BOOK_TYPE;
  }

  /**
   * 是否本地书。上游逻辑：type 为 0（老数据）时靠 origin 判定，
   * 否则看 local 位。
   */
  /**
   * 是否本地书。
   *
   * 先看 origin 标记：本地导入的书 origin 一定是 BOOK_LOCAL_TAG / webdav 前缀，
   * 这个判据对历史数据也成立。早先只按 type 位判断，而导入时 type 只写了
   * BOOK_TYPE_TEXT(8) 没或上 BOOK_TYPE_LOCAL(256)，导致本地书被判成网络书、
   * 打开后一片空白。type 位判断保留作为兜底。
   */
  isLocal(): boolean {
    if (this.origin === BOOK_LOCAL_TAG || this.origin.startsWith(BOOK_WEBDAV_TAG)) {
      return true;
    }
    return this.isType(BOOK_TYPE_LOCAL);
  }

  /** 是否图片类（在线图源） */
  isImage(): boolean {
    return this.isType(BOOK_TYPE_IMAGE);
  }

  /** 是否音频书 */
  isAudio(): boolean {
    return this.isType(BOOK_TYPE_AUDIO);
  }

  /** 是否视频书 */
  isVideo(): boolean {
    return this.isType(BOOK_TYPE_VIDEO);
  }

  /** 在线文本（非本地 + text 位） */
  isOnLineTxt(): boolean {
    return !this.isLocal() && this.isType(BOOK_TYPE_TEXT);
  }

  /** 只提供下载服务的网站 */
  isWebFile(): boolean {
    return this.isType(BOOK_TYPE_WEB_FILE);
  }

  /** 书籍信息更新失败 */
  isUpError(): boolean {
    return this.isType(BOOK_TYPE_UPDATE_ERROR);
  }

  /** 从压缩包解压来的书 */
  isArchive(): boolean {
    return this.isType(BOOK_TYPE_ARCHIVE);
  }

  /** 未正式加入书架的临时阅读书籍 */
  isNotShelf(): boolean {
    return this.isType(BOOK_TYPE_NOT_SHELF);
  }

  // ── 本地书格式判定（上游靠 originName 后缀，**不是**类型位） ──

  /** 文件名（小写）是否以任一后缀结尾 */
  private originNameEndsWith(suffixes: string[]): boolean {
    const name = this.originName.toLowerCase();
    for (let i = 0; i < suffixes.length; i++) {
      if (name.endsWith(suffixes[i])) {
        return true;
      }
    }
    return false;
  }

  isLocalTxt(): boolean {
    return this.isLocal() && this.originNameEndsWith(['.txt']);
  }

  isEpub(): boolean {
    return this.isLocal() && this.originNameEndsWith(['.epub']);
  }

  isUmd(): boolean {
    return this.isLocal() && this.originNameEndsWith(['.umd']);
  }

  isPdf(): boolean {
    return this.isLocal() && this.originNameEndsWith(['.pdf']);
  }

  isMobi(): boolean {
    return this.isLocal() && this.originNameEndsWith(['.mobi', '.azw3', '.azw']);
  }

  isMarkdown(): boolean {
    return this.isLocal() && this.originNameEndsWith(['.md', '.markdown']);
  }

  /** 本地漫画：图片目录 或 CBZ/ZIP 压缩包（旧文本阅读器读目录必抛 EISDIR） */
  isLocalManga(): boolean {
    return this.isLocal() && (this.isImage() || this.originNameEndsWith(['.cbz']));
  }

  /**
   * 阅读器统一分流（书架/详情页/各入口共用，勿再手写条件）：
   * 本地漫画恒进漫画阅读器；在线图片书跟随 showMangaUi 设置。
   */
  shouldOpenMangaReader(showMangaUi: boolean): boolean {
    return this.isLocalManga() || (this.isImage() && showMangaUi);
  }

  /** 最后一章索引 */
  lastChapterIndex(): number {
    return this.totalChapterNum - 1;
  }

  /** 翻页动画：单本覆盖优先，其次按图片类书回退到滚动，最后回退全局 */
  pageAnim(defaultAnim: number): number {
    const cfg = this.readConfigObj();
    if (cfg.pageAnim >= 0) {
      return cfg.pageAnim;
    }
    return this.isImage() ? PAGE_ANIM_SCROLL : defaultAnim;
  }

  /** 是否启用替换净化（图片/epub 默认关闭） */
  useReplaceRule(defaultEnabled: boolean): boolean {
    const cfg = this.readConfigObj();
    if (!cfg.useReplaceRule) {
      return false;
    }
    if (this.isImage() || this.isEpub()) {
      return false;
    }
    return defaultEnabled;
  }
}
