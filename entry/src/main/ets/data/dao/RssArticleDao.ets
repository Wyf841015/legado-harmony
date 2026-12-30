/**
 * RSS 文章 DAO。
 *
 * 迁移来源：legado app/src/main/java/io/legado/app/data/dao/RssArticleDao.kt
 *   · @Query("select * from rssArticles where origin = :origin order by `order` desc")  → byOrigin()
 *   · @Query("select * from rssArticles where origin = :origin and link = :link limit 1") → findOne()
 *   · @Insert(onConflict = REPLACE)                                                      → upsertAll()
 *   · @Query("update rssArticles set `read` = :read where origin = :origin")              → markAllRead()
 *   · @Query("select count(*) from rssArticles where `read` = 0 and origin = :origin")     → unreadCount()
 *   · @Query("delete from rssArticles where origin = :origin")                            → deleteByOrigin()
 *
 * 表结构见 data/db/Schema.ets `SQL_CREATE_RSS_ARTICLE`：主键 (origin, link, sort)。
 *
 * 为什么需要这个 DAO：rss 表早就在 Schema 里建好了，但此前**没有任何代码读写它** ——
 * 订阅文章只存在于 rss/RssSubscriber 的内存里，重启即空，订阅页自然「点不进去」。
 * 本文件补上落盘，订阅页的文章列表才有数据源。
 */
import { relationalStore } from '@kit.ArkData';
import { RssArticle } from '../../core/RssArticle';
import { TABLE_RSS_ARTICLE } from '../db/Schema';
import { runStoreTransaction } from '../db/StoreTransaction';

/**
 * rssArticles 全列，**顺序即绑定参数顺序**。
 * 第 0 项必须是主键 origin（update 语句靠 (origin, link, sort) 定位，见 whereOf()）。
 */
const RSS_ARTICLE_COLUMNS: string[] = [
  'origin', 'sort', 'title', 'order', 'link', 'pubDate', 'description', 'content',
  'image', 'group', 'read', 'variable', 'type', 'durPos'
];

/** 生成 n 个 `?` 占位符 */
function repeatMarks(n: number): string {
  const parts: string[] = [];
  for (let i = 0; i < n; i++) {
    parts.push('?');
  }
  return parts.join(', ');
}

/** 等价 Room `@Insert(onConflict = REPLACE)` */
const RSS_ARTICLE_INSERT_SQL: string =
  `insert or replace into ${TABLE_RSS_ARTICLE}(${RSS_ARTICLE_COLUMNS.join(', ')}) ` +
    `values (${repeatMarks(RSS_ARTICLE_COLUMNS.length)})`;

/** 三个主键的定位条件 */
const RSS_ARTICLE_WHERE_SQL: string = 'origin = ? and link = ? and sort = ?';

/** 结果集列名 → 下标 */
function buildColumnIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const map: Map<string, number> = new Map<string, number>();
  const names: string[] = rs.columnNames;
  for (let i = 0; i < names.length; i++) {
    map.set(names[i], i);
  }
  return map;
}

/** 列存在则读，空值/缺列一律回落默认值 */
function readStr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string, def: string = ''): string {
  const i: number | undefined = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return def;
  }
  const v: string = rs.getString(i);
  return v.length > 0 ? v : def;
}

function readNumOr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string, def: number): number {
  const i: number | undefined = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return def;
  }
  return rs.getLong(i);
}

export class RssArticleDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  /* ───────── 读 ───────── */

  /** 某源的全部文章（按 order 倒序：新文章在前，与上游一致） */
  async byOrigin(origin: string): Promise<RssArticle[]> {
    return await this.selectList(
      `select * from ${TABLE_RSS_ARTICLE} where origin = ? order by \`order\` desc`,
      [origin], (rs, idx) => this.readArticle(rs, idx));
  }

  /** 单篇文章 */
  async findOne(origin: string, link: string): Promise<RssArticle | null> {
    return await this.selectOne(
      `select * from ${TABLE_RSS_ARTICLE} where origin = ? and link = ? limit 1`,
      [origin, link], (rs, idx) => this.readArticle(rs, idx));
  }

  /** 未读数 */
  async unreadCount(origin: string): Promise<number> {
    return await this.scalarNum(
      `select count(*) from ${TABLE_RSS_ARTICLE} where \`read\` = 0 and origin = ?`, [origin]);
  }

  /** 各源未读数（订阅页角标用） */
  async unreadCountBySource(): Promise<Map<string, number>> {
    const rs: relationalStore.ResultSet = await this.store.querySql(
      `select origin, count(*) as cnt from ${TABLE_RSS_ARTICLE} where \`read\` = 0 group by origin`, []);
    const map: Map<string, number> = new Map<string, number>();
    try {
      while (rs.goToNextRow()) {
        const origin: string = rs.getString(0);
        const count: number = rs.getLong(1);
        map.set(origin, count);
      }
    } finally {
      rs.close();
    }
    return map;
  }

  /** 文章总数 */
  async count(origin: string = ''): Promise<number> {
    if (origin.length === 0) {
      return await this.scalarNum(`select count(*) from ${TABLE_RSS_ARTICLE}`, []);
    }
    return await this.scalarNum(`select count(*) from ${TABLE_RSS_ARTICLE} where origin = ?`, [origin]);
  }

  /* ───────── 写 ───────── */

  /** 批量写入（同主键覆盖）。返回写入条数 */
  async upsertAll(articles: RssArticle[]): Promise<number> {
    if (articles.length === 0) {
      return 0;
    }
    let written: number = 0;
    // 整批一个事务：避免上百条逐条 autocommit 卡页面，也保证中途失败能回滚
    await runStoreTransaction(this.store, async (): Promise<void> => {
      written = 0;
      for (let i = 0; i < articles.length; i++) {
        const a: RssArticle = articles[i];
        await this.store.executeSql(RSS_ARTICLE_INSERT_SQL, this.toValues(a));
        written = written + 1;
      }
    });
    return written;
  }

  /** 标记单篇已读/未读 */
  async markRead(origin: string, link: string, read: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_RSS_ARTICLE} set \`read\` = ? where origin = ? and link = ?`,
      [read ? 1 : 0, origin, link]);
  }

  /** 整源标记已读 */
  async markAllRead(origin: string): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_RSS_ARTICLE} set \`read\` = 1 where origin = ?`, [origin]);
  }

  /** 删某源全部文章（取消订阅 / 清缓存） */
  async deleteByOrigin(origin: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_RSS_ARTICLE} where origin = ?`, [origin]);
  }

  /** 删单篇 */
  async deleteOne(origin: string, link: string, sort: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_RSS_ARTICLE} where ${RSS_ARTICLE_WHERE_SQL}`, [origin, link, sort]);
  }

  /* ───────── 内部 ───────── */

  private async selectList<T>(sql: string, args: Array<relationalStore.ValueType>,
    mapper: (rs: relationalStore.ResultSet, idx: Map<string, number>) => T): Promise<T[]> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    const out: T[] = [];
    try {
      const idx: Map<string, number> = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(mapper(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  private async selectOne<T>(sql: string, args: Array<relationalStore.ValueType>,
    mapper: (rs: relationalStore.ResultSet, idx: Map<string, number>) => T): Promise<T | null> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      const idx: Map<string, number> = buildColumnIndex(rs);
      return mapper(rs, idx);
    } finally {
      rs.close();
    }
  }

  private async scalarNum(sql: string, args: Array<relationalStore.ValueType>): Promise<number> {
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  private readArticle(rs: relationalStore.ResultSet, idx: Map<string, number>): RssArticle {
    const a: RssArticle = new RssArticle();
    a.origin = readStr(rs, idx, 'origin');
    a.sort = readStr(rs, idx, 'sort');
    a.title = readStr(rs, idx, 'title');
    a.order = readNumOr(rs, idx, 'order', 0);
    a.link = readStr(rs, idx, 'link');
    a.pubDate = readStr(rs, idx, 'pubDate');
    a.description = readStr(rs, idx, 'description');
    a.content = readStr(rs, idx, 'content');
    a.image = readStr(rs, idx, 'image');
    a.group = readStr(rs, idx, 'group', '默认分组');
    a.read = readNumOr(rs, idx, 'read', 1) === 1;
    a.variable = readStr(rs, idx, 'variable');
    a.type = readNumOr(rs, idx, 'type', 0);
    a.durPos = readNumOr(rs, idx, 'durPos', 0);
    return a;
  }

  private toValues(a: RssArticle): Array<relationalStore.ValueType> {
    const values: Array<relationalStore.ValueType> = [
      a.origin, a.sort, a.title, a.order, a.link, a.pubDate, a.description, a.content,
      a.image, a.group.length > 0 ? a.group : '默认分组', a.read ? 1 : 0, a.variable, a.type, a.durPos
    ];
    return values;
  }
}
