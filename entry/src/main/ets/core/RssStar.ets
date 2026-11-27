/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/RssStar.kt（1791 字节）
 * 表：rssStars（见 data/db/Schema.ets 的 SQL_CREATE_RSS_STAR，13 列，联合主键 = origin + link）
 *
 * 与 RssArticle 的差别只有两处：
 *   · 多一列 starTime（收藏时间，Long，非空）
 *   · 主键不含 sort（同一链接只收藏一次），因此**没有** sort 之外的主键列
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参 + 字段全默认值
 *   · `: BaseRssArticle`（Kotlin interface）→ `extends BaseRssArticle`（ArkTS abstract class）；
 *     origin / link / variable 由基类提供
 *   · `Long` → number；`String?` → string（'' ≡ null）；`Boolean` 与列无关（本表没有布尔列）
 *   · `@Ignore @Transient variableMap by lazy` → 基类 variableMap()
 *   · toRssArticle() / toRecord() 不直接 new 兄弟实体（本批要求实体互不 import）：
 *       toRssArticle() → snapshot()，装配层交给 RssArticle.fromSnapshot(s)
 *       toRecord()     → toRecordData()，装配层交给 RssReadRecord.fromData(d)
 *   · Kotlin 未覆写 equals/hashCode → 按 data class 全字段；这里按联合主键 (origin, link) 判等，
 *     与 RssArticle / RssSource 的口径统一（实体在列表/编辑场景只关心同一条记录）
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

/** RSS 收藏（收藏的是文章内容本身，源文章后续更新不影响已收藏的这份快照） */
export class RssStar extends BaseRssArticle {
  /** 文章排序标记，与 RssArticle.sort 同义 */
  sort: string = '';

  /** 标题 */
  title: string = '';

  /** 收藏时间（毫秒） */
  starTime: number = 0;

  /** 发布日期原文；'' ≡ Kotlin null */
  pubDate: string = '';

  /** 摘要/描述；'' ≡ Kotlin null */
  description: string = '';

  /** 正文；'' ≡ Kotlin null */
  content: string = '';

  /** 封面/配图 URL；'' ≡ Kotlin null */
  image: string = '';

  /** 所属分组，默认「默认分组」 */
  group: string = RSS_GROUP_DEFAULT;

  /** 内容类型，见 RSS_TYPE_*（0 网页 / 1 图片 / 2 视频） */
  type: number = RSS_TYPE_WEB;

  /** 阅读进度（字符下标） */
  durPos: number = 0;

  // ── 判等 / 哈希 ──

  hashCode(): number {
    // 联合主键 origin + link：djb2 变体，仅需同内容同值
    let h = 5381;
    const key = `${this.origin}\u0000${this.link}`;
    for (let i = 0; i < key.length; i++) {
      h = ((h << 5) + h + key.charCodeAt(i)) | 0;
    }
    return h;
  }

  /** 联合主键判等：origin + link */
  equals(other: RssStar): boolean {
    return other.origin === this.origin && other.link === this.link;
  }

  // ── 中转（替代 Kotlin 的 toRssArticle / toRecord） ──

  /** 导出为文章快照；RssArticle.fromSnapshot() 用它还原成文章 */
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

  /** 从文章快照构造收藏，starTime 取当前时间（等价 Kotlin toStar() 里的 System.currentTimeMillis()） */
  static fromSnapshot(s: RssArticleSnapshot, starTime: number = Date.now()): RssStar {
    const r = new RssStar();
    r.origin = s.origin;
    r.sort = s.sort;
    r.title = s.title;
    r.starTime = starTime;
    r.link = s.link;
    r.pubDate = s.pubDate;
    r.description = s.description;
    r.content = s.content;
    r.image = s.image;
    r.group = s.group;
    r.variable = s.variable;
    r.type = s.type;
    r.durPos = s.durPos;
    return r;
  }

  /** 生成阅读记录字段包，等价 Kotlin toRecord()（record = link，read = true） */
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
