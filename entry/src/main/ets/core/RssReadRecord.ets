/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/RssReadRecord.kt（1390 字节）
 * 表：rssReadRecords（见 data/db/Schema.ets 的 SQL_CREATE_RSS_READ_RECORD，10 列，主键 record）
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class（Kotlin 侧字段全是 val，Room 只读；
 *     这里按项目口径统一给 var 语义 —— ArkTS 没有「构造后不可变」的实体习惯，且
 *     relationalStore 反序列化要逐列赋值）
 *   · **不继承 BaseRssArticle**：本表没有 variable 列，主键是 record 而不是 link
 *     （Kotlin 侧也没有 `: BaseRssArticle`），所以只从基类模块取常量与中转类型
 *   · `record: String` 是主键，legado 里取值 = 文章 link
 *   · `Long?`（readTime）→ number，0 ≡ Kotlin null（毫秒时间戳 0 是 1970 年，实际不会出现，
 *     与 core/BookChapter.ets 里 start/end 的 null→0 口径一致）
 *   · 其余 `String?` → string，'' ≡ null；`Boolean`（read）→ boolean（DDL 存 0/1）
 *   · toRssArticle() / toStar() 不直接 new 兄弟实体（本批要求实体互不 import）：
 *       toSnapshot() 产出 RssArticleSnapshot，装配层交给
 *       RssArticle.fromSnapshot(s) / RssStar.fromSnapshot(s)
 *   · Kotlin 未覆写 equals/hashCode（data class 全字段）；这里按主键 record 判等
 *
 * 只 import 基类模块。
 */
import {
  RssArticleSnapshot,
  RssReadRecordData,
  createRssArticleSnapshot,
  createRssReadRecordData,
  RSS_TYPE_WEB
} from './BaseRssArticle';

/** RSS 阅读记录：一篇 RSS 文章被打开过就落一条，用于「最近阅读」列表 */
export class RssReadRecord {
  /** 主键（TEXT）。legado 侧取值 = 文章 link */
  record: string = '';

  /** 标题；'' ≡ Kotlin null */
  title: string = '';

  /** 阅读时间（毫秒）；0 ≡ Kotlin null（未设置） */
  readTime: number = 0;

  /** 是否已读（本表恒为 true，legado 的 toRecord() 就写 true） */
  read: boolean = true;

  /** 所属 RSS 源 URL */
  origin: string = '';

  /** 文章排序标记，与 RssArticle.sort 同义 */
  sort: string = '';

  /** 封面/配图 URL；'' ≡ Kotlin null */
  image: string = '';

  /** 内容类型，见 RSS_TYPE_*（0 网页 / 1 图片 / 2 视频） */
  type: number = RSS_TYPE_WEB;

  /** 阅读进度（字符下标） */
  durPos: number = 0;

  /** 发布日期原文；'' ≡ Kotlin null */
  pubDate: string = '';

  // ── 判等 / 哈希 ──

  hashCode(): number {
    // 对应主键 record：djb2 变体，仅需同串同值
    let h = 5381;
    for (let i = 0; i < this.record.length; i++) {
      h = ((h << 5) + h + this.record.charCodeAt(i)) | 0;
    }
    return h;
  }

  /** 主键判等：record */
  equals(other: RssReadRecord): boolean {
    return other.record === this.record;
  }

  // ── 中转（替代 Kotlin 的 toRssArticle / toStar） ──

  /**
   * 导出为文章快照。
   * 本表没有 description / content / group / variable 四列，快照里保持默认值
   * （group = '默认分组'、variable = ''），与 Kotlin toRssArticle()/toStar()
   * 只传部分具名参数的写法等价 —— 没传的字段走目标实体的默认值。
   */
  snapshot(): RssArticleSnapshot {
    const s = createRssArticleSnapshot();
    s.origin = this.origin;
    s.sort = this.sort;
    s.title = this.title;
    s.link = this.record;
    s.pubDate = this.pubDate;
    s.image = this.image;
    s.type = this.type;
    s.durPos = this.durPos;
    return s;
  }

  /** 导出为字段包（写回数据库时用） */
  toData(): RssReadRecordData {
    const d = createRssReadRecordData();
    d.record = this.record;
    d.title = this.title;
    d.readTime = this.readTime;
    d.read = this.read;
    d.origin = this.origin;
    d.sort = this.sort;
    d.image = this.image;
    d.type = this.type;
    d.durPos = this.durPos;
    d.pubDate = this.pubDate;
    return d;
  }

  /** 从字段包构造（RssArticle.toRecordData() / RssStar.toRecordData() 的落地端） */
  static fromData(d: RssReadRecordData): RssReadRecord {
    const r = new RssReadRecord();
    r.record = d.record;
    r.title = d.title;
    r.readTime = d.readTime;
    r.read = d.read;
    r.origin = d.origin;
    r.sort = d.sort;
    r.image = d.image;
    r.type = d.type;
    r.durPos = d.durPos;
    r.pubDate = d.pubDate;
    return r;
  }
}
