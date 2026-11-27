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
import { ReadConfig, READ_CONFIG_UNSET, PAGE_ANIM_SCROLL } from './ReadConfig';

/** 书籍类型位标志，对应 legado constant/BookType */
export const BOOK_TYPE_TEXT: number = 0;
export const BOOK_TYPE_AUDIO: number = 1;
export const BOOK_TYPE_IMAGE: number = 2;
export const BOOK_TYPE_FILE: number = 4;
export const BOOK_TYPE_LOCAL: number = 8;
export const BOOK_TYPE_EPUB: number = 16;
export const BOOK_TYPE_MANGA: number = 32;

/** 本地书的伪书源标识，对应 legado BookType.localTag */
export const BOOK_LOCAL_TAG: string = 'loc_book';

export class Book {
  /** 详情页 URL；本地书存完整文件路径。**主键** */
  bookUrl: string = '';

  /** 目录页 URL（toc = table of contents） */
  tocUrl: string = '';

  /** 书源 URL；本地书为 BOOK_LOCAL_TAG */
  origin: string = BOOK_LOCAL_TAG;

  /** 书源名称，或本地书籍文件名 */
  originName: string = '';

  /** 书名（书源获取） */
  name: string = '';

  /** 作者（书源获取） */
  author: string = '';

  /** 分类（书源获取） */
  kind: string = '';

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

  /** 字数（字符串，因为书源常返回 "100万字" 这类描述） */
  wordCount: string = '';

  /** 刷新书架时是否更新这本书的信息 */
  canUpdate: boolean = true;

  /** 单独为本书关闭阅读记录 */
  disableReadRecord: boolean = false;

  /** 手动排序 */
  order: number = 0;

  /** 书源内排序 */
  originOrder: number = 0;

  /** 自定义书籍变量（JSON 字符串，供书源规则检索） */
  variable: string = '';

  /** 单本书的阅读设置（JSON 字符串，入库） */
  readConfig: string = '';

  /** 同步时间（毫秒） */
  syncTime: number = 0;

  /** 列表场景简介（发现页取到的那份，与详情 intro 不同规则） */
  listIntro: string = '';

  // ── 以下为非持久化运行时字段（不写入 relationalStore） ──

  /** 详情页 HTML 缓存（@Transient） */
  infoHtml: string = '';

  /** 目录页 HTML 缓存（@Transient） */
  tocHtml: string = '';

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

  /** 解析 variable 成键值表；脏 JSON 返回空表 */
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

  /** 是否本地书 */
  isLocal(): boolean {
    return this.origin === BOOK_LOCAL_TAG;
  }

  /** 是否图片类（漫画/图源） */
  isImage(): boolean {
    return (this.type & BOOK_TYPE_IMAGE) > 0 || (this.type & BOOK_TYPE_MANGA) > 0;
  }

  /** 是否 EPUB */
  isEpub(): boolean {
    return (this.type & BOOK_TYPE_EPUB) > 0;
  }

  /** 是否音频（朗读类） */
  isAudio(): boolean {
    return (this.type & BOOK_TYPE_AUDIO) > 0;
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
