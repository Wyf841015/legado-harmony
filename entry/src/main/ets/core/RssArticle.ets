/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/RssArticle.kt（2145 字节）
 * 表：rssArticles（见 data/db/Schema.ets 的 SQL_CREATE_RSS_ARTICLE，14 列，
 *     联合主键 = origin + link + sort）
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参 + 字段全默认值
 *   · `: BaseRssArticle`（Kotlin interface）→ `extends BaseRssArticle`（ArkTS abstract class）。
 *     origin / link / variable 三列由基类提供（列名、列序与 DDL 一致：基类字段先声明，
 *     但 relationalStore 是按列名绑定的，声明顺序不影响读写）。
 *   · `Long` → number（毫秒时间戳 / 排序号都在 double 安全整数范围内）
 *   · `String?` 列（pubDate / description / content / image / variable）→ string，'' ≡ null
 *   · `Boolean` → boolean（DDL 里是 INTEGER 0/1）
 *   · `@Ignore @Transient variableMap by lazy` → 基类 variableMap()（每次调用按 variable 现解析）
 *   · toStar() / toRecord() 不再直接 new 兄弟实体（本批要求实体互不 import）：
 *       toStar()   → snapshot()，装配层交给 RssStar.fromSnapshot(s)
 *       toRecord() → toRecordData()，装配层交给 RssReadRecord.fromData(d)
 *     两个中转类型定义在 BaseRssArticle.ets（见那边的说明）。
 *   · hashCode = link.hashCode()（与 Kotlin 一致）；equals 按 origin+link+sort（联合主键）
 *
 * 只 import 基类模块。
 */
import {
  BaseRssArticle,
  RssArticleSnapshot,
  RssReadRecordData,
  createRssArticleSnapshot,
  createRssReadRecordData,
  RSS_GROUP_DEFAULT,
  RSS_TYPE_WEB
} from './BaseRssArticle';

/** RSS 订阅列表里的一篇文章 */
export class RssArticle extends BaseRssArticle {
  /** 文章排序标记（RSS 源内用来稳定排序，可空串）；联合主键的一部分 */
  sort: string = '';

  /** 标题 */
  title: string = '';

  /**
   * 列表显示顺序（Long）。
   * 注意：这是业务排序列，不是 SQL 关键字用法 —— DDL 里用反引号括起来（`order`）。
   */
  order: number = 0;

  /** 发布日期原文（各源格式不一，不做解析）；'' ≡ Kotlin null */
  pubDate: string = '';

  /** 摘要/描述；'' ≡ Kotlin null */
  description: string = '';

  /** 正文（webView 抓取后的 HTML/文本）；'' ≡ Kotlin null */
  content: string = '';

  /** 封面/配图 URL；'' ≡ Kotlin null */
  image: string = '';

  /** 所属分组，默认「默认分组」 */
  group: string = RSS_GROUP_DEFAULT;

  /** 是否已读。legado 是 Boolean，DDL 存 0/1 */
  read: boolean = false;

  /** 内容类型，见 RSS_TYPE_*（0 网页 / 1 图片 / 2 视频） */
  type: number = RSS_TYPE_WEB;

  /** 阅读进度（字符下标） */
  durPos: number = 0;

  // ── 判等 / 哈希（对应 Kotlin 的 override） ──

  hashCode(): number {
    // 对应 Kotlin link.hashCode()：djb2 变体，仅需同串同值
    let h = 5381;
    for (let i = 0; i < this.link.length; i++) {
      h = ((h << 5) + h + this.link.charCodeAt(i)) | 0;
    }
    return h;
  }

  /** 联合主键判等：origin + link + sort */
  equals(other: RssArticle): boolean {
    return other.origin === this.origin
      && other.link === this.link
      && other.sort === this.sort;
  }

  // ── 中转（替代 Kotlin 的 toStar / toRecord） ──

  /** 导出为文章快照；RssStar.fromSnapshot() 用它构造收藏 */
  snapshot(): RssArticleSnapshot {
    const s = createRssArticleSnapshot();
    s.origin = this.origin;
    s.sort = this.sort;
    s.title = this.title;
    s.link = this.link;
    s.pubDate = this.pubDate;
    s.description = this.description;
    s.content = this.content;
    s.image = this.image;
    s.group = this.group;
    s.variable = this.variable;
    s.type = this.type;
    s.durPos = this.durPos;
    return s;
  }

  /** 从快照还原（反方向：收藏转文章时由装配层调用） */
  static fromSnapshot(s: RssArticleSnapshot): RssArticle {
    const a = new RssArticle();
    a.applySnapshot(s);
    return a;
  }

  /** 就地覆写全部共有字段（供 fromSnapshot 与编辑页复用） */
  applySnapshot(s: RssArticleSnapshot): void {
    this.origin = s.origin;
    this.sort = s.sort;
    this.title = s.title;
    this.link = s.link;
    this.pubDate = s.pubDate;
    this.description = s.description;
    this.content = s.content;
    this.image = s.image;
    this.group = s.group;
    this.variable = s.variable;
    this.type = s.type;
    this.durPos = s.durPos;
  }

  /**
   * 生成阅读记录字段包，等价 Kotlin toRecord()：
   * record = link，readTime = 当前时间，read = true（阅读记录表默认已读）。
   */
  toRecordData(readTime: number = Date.now()): RssReadRecordData {
    const d = createRssReadRecordData();
    d.record = this.link;
    d.title = this.title;
    d.readTime = readTime;
    d.read = true;
    d.origin = this.origin;
    d.sort = this.sort;
    d.image = this.image;
    d.type = this.type;
    d.durPos = this.durPos;
    d.pubDate = this.pubDate;
    return d;
  }
}
