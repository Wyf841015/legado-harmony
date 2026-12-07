/**
 * 豆瓣元数据缓存 DAO（表 douban_meta_cache，Schema + Migrations v3 已建）。
 *
 * 为什么需要缓存：
 *   首页「累计阅读书籍价格」要求把「读过的书」逐本查豆瓣定价求和。豆瓣定价只在
 *   **详情页**（第二跳）才有，一本要 2 次网络请求。几十上百本实时查 = 首页被拖死、
 *   还可能被豆瓣限流。所以：查一次、存下来，之后只用缓存。
 *
 * failed 标记的用途：
 *   有些书豆瓣根本没有（盗版/自出版/译名不同），查了也返回空。不留标记的话每次
 *   进首页都要把这些书重查一遍，白等网络。标记后跳过，超过 FAILED_RETRY_MS 再试。
 */
import { relationalStore } from '@kit.ArkData';
import { TABLE_DOUBAN_META_CACHE } from '../db/Schema';
import { parsePriceValue } from '../../core/bookmeta/BookPrice';

/** 失败记录的重试间隔：7 天后再试一次（豆瓣数据也会补录） */
export const FAILED_RETRY_MS: number = 7 * 24 * 3600 * 1000;

/** 一条缓存记录 */
export class DoubanMetaCacheRow {
  /** 查询键（书名，已 trim） */
  query: string = '';
  title: string = '';
  author: string = '';
  /** 豆瓣原始定价文本（如 "45.00元"，空 = 没取到） */
  price: string = '';
  /** 解析后的数值（元）；0 = 无定价 */
  priceValue: number = 0;
  fetchedAt: number = 0;
  /** 1 = 这次没取到（含网络失败/豆瓣无此书） */
  failed: number = 0;
}

function colIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const m = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    m.set(names[i], i);
  }
  return m;
}

function str(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): string {
  const i: number | undefined = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? '' : rs.getString(i);
}

function num(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): number {
  const i: number | undefined = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? 0 : rs.getDouble(i);
}

export class DoubanMetaCacheDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  /** 读全部缓存（一次性读，避免逐本查库） */
  async all(): Promise<Map<string, DoubanMetaCacheRow>> {
    const sql: string = 'SELECT query, title, author, price, priceValue, fetchedAt, failed FROM '
      + TABLE_DOUBAN_META_CACHE;
    const out: Map<string, DoubanMetaCacheRow> = new Map<string, DoubanMetaCacheRow>();
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, []);
    try {
      const idx: Map<string, number> = colIndex(rs);
      while (rs.goToNextRow()) {
        const r: DoubanMetaCacheRow = new DoubanMetaCacheRow();
        r.query = str(rs, idx, 'query');
        r.title = str(rs, idx, 'title');
        r.author = str(rs, idx, 'author');
        r.price = str(rs, idx, 'price');
        // 不信任存量 priceValue：按原始文本重算。
        // 这样解析规则修正后（如新增币种过滤），老缓存会自动纠正，
        // 不需要清表或写迁移。
        r.priceValue = parsePriceValue(r.price);
        r.fetchedAt = num(rs, idx, 'fetchedAt');
        r.failed = num(rs, idx, 'failed');
        if (r.query.length > 0) {
          out.set(r.query, r);
        }
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 写一条（INSERT OR REPLACE，按 query 主键覆盖） */
  async put(row: DoubanMetaCacheRow): Promise<void> {
    const sql: string = 'INSERT OR REPLACE INTO ' + TABLE_DOUBAN_META_CACHE
      + ' (query, title, author, price, priceValue, fetchedAt, failed) VALUES (?, ?, ?, ?, ?, ?, ?)';
    const args: Array<relationalStore.ValueType> = [
      row.query, row.title, row.author, row.price, row.priceValue, row.fetchedAt, row.failed
    ];
    await this.store.executeSql(sql, args);
  }

  /** 清空（调试/重置用） */
  async clear(): Promise<void> {
    await this.store.executeSql('DELETE FROM ' + TABLE_DOUBAN_META_CACHE, []);
  }
}
