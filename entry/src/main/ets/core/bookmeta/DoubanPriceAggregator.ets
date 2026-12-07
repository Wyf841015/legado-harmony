/**
 * 「累计阅读书籍价格」聚合器。
 *
 * 需求：首页统计区（累计阅读 / 阅读时长 下面独立一行）显示
 *       「已读书籍的豆瓣定价之和」。
 *
 * 为什么不是一个 SQL：
 *   定价不在本地库，在豆瓣详情页。所以必须先查豆瓣、再求和。
 *   而豆瓣详情页一本要 2 次请求，几十本书实时查会把首页拖死。
 *
 * 策略（两级）：
 *   1. computeFromCache —— 纯本地，微秒级，首屏立刻出数（可能不全）
 *   2. fetchMissing     —— 后台限流补拉缺的书，拉一本更新一次进度
 *   用户看到的是「先有数、再慢慢变准」，而不是白屏等几十秒。
 *
 * 本文件刻意不 import 网络与数据库：fetcher / cache 全部注入，
 * 这样既能在 App 里跑，也能在 Node 单测里用假 fetcher 验证聚合与限流逻辑。
 */
import { BookMeta } from './DoubanBookMeta';
import { parsePriceValue } from './BookPrice';
import { DoubanMetaCacheRow, FAILED_RETRY_MS } from '../../data/dao/DoubanMetaCacheDao';

/** 聚合结果 */
export class PriceSum {
  /** 参与统计的书数（已读书去重后的本数） */
  total: number = 0;
  /** 已确认有定价的书数 */
  priced: number = 0;
  /** 定价合计（元） */
  sum: number = 0;
  /** 还没查过的书数（>0 表示数字还会涨） */
  pending: number = 0;
}

/** 拉取一本的定价；返回空串表示这本没有定价/取失败 */
export type PriceFetcher = (title: string) => Promise<BookMeta | null>;

/** 缓存读写回调：拉到一条就落库一条，进程被杀也不丢进度 */
export type CacheWriter = (row: DoubanMetaCacheRow) => void;

export class DoubanPriceAggregator {
  /** 缓存快照（query → row） */
  private cache: Map<string, DoubanMetaCacheRow>;
  private fetcher: PriceFetcher;
  /** 并发上限：豆瓣对短时间高频请求敏感，2 是实测能稳住的档位 */
  private concurrency: number;
  private writer: CacheWriter | null;
  /** 当前时间（注入便于测试跳过失败重试窗口） */
  private nowMs: number;

  constructor(cache: Map<string, DoubanMetaCacheRow>, fetcher: PriceFetcher,
    writer: CacheWriter | null = null, concurrency: number = 2, nowMs: number = Date.now()) {
    this.cache = cache;
    this.fetcher = fetcher;
    this.writer = writer;
    this.concurrency = concurrency > 0 ? concurrency : 1;
    this.nowMs = nowMs;
  }

  /** 这套查询键（书名 trim 后）—— 缓存主键 */
  static keyOf(title: string): string {
    return title === null || title === undefined ? '' : title.trim();
  }

  /**
   * 纯本地汇总：只统计缓存里已有的。
   * 失败记录（failed=1）在重试窗口内视为"已确认无定价"，不计 pending。
   */
  computeFromCache(titles: string[]): PriceSum {
    const out: PriceSum = new PriceSum();
    const seen: Set<string> = new Set<string>();
    for (const t of titles) {
      const key: string = DoubanPriceAggregator.keyOf(t);
      if (key.length === 0 || seen.has(key)) {
        continue;
      }
      seen.add(key);
      out.total++;
      const row: DoubanMetaCacheRow | undefined = this.cache.get(key);
      if (row === undefined) {
        out.pending++;
        continue;
      }
      if (row.priceValue > 0) {
        out.priced++;
        out.sum += row.priceValue;
      } else if (row.failed === 1 && !this.needRetry(row)) {
        // 确认无定价，跳过
      } else {
        // 取过但没拿到值、且过了重试窗口 → 重新拉
        out.pending++;
      }
    }
    return out;
  }

  /** 失败记录是否到了重试时间 */
  private needRetry(row: DoubanMetaCacheRow): boolean {
    if (row.failed !== 1) {
      return false;
    }
    if (row.fetchedAt <= 0) {
      return true;
    }
    return this.nowMs - row.fetchedAt >= FAILED_RETRY_MS;
  }

  /**
   * 后台补齐：只处理 pending 的书，限流并发，每拉完一本回调一次进度。
   * 返回补完后的最终汇总。
   */
  async fetchMissing(titles: string[], onProgress: (sum: PriceSum) => void): Promise<PriceSum> {
    const todo: string[] = [];
    const seen: Set<string> = new Set<string>();
    for (const t of titles) {
      const key: string = DoubanPriceAggregator.keyOf(t);
      if (key.length === 0 || seen.has(key)) {
        continue;
      }
      seen.add(key);
      const row: DoubanMetaCacheRow | undefined = this.cache.get(key);
      if (row === undefined || this.needRetry(row)
        || (row.priceValue <= 0 && row.failed !== 1)) {
        todo.push(key);
      }
    }
    if (todo.length === 0) {
      return this.computeFromCache(titles);
    }

    let cursor: number = 0;
    const worker = async (): Promise<void> => {
      while (true) {
        const i: number = cursor;
        cursor++;
        if (i >= todo.length) {
          return;
        }
        const key: string = todo[i];
        let meta: BookMeta | null = null;
        try {
          meta = await this.fetcher(key);
        } catch (e) {
          meta = null;
        }
        const row: DoubanMetaCacheRow = new DoubanMetaCacheRow();
        row.query = key;
        row.fetchedAt = Date.now();
        if (meta === null) {
          row.failed = 1;
        } else {
          row.title = meta.title;
          row.author = meta.author;
          row.price = meta.price;
          row.priceValue = parsePriceValue(meta.price);
          row.failed = row.priceValue > 0 ? 0 : 1;
        }
        this.cache.set(key, row);
        if (this.writer !== null) {
          try {
            this.writer(row);
          } catch (e) {
            // 落库失败不影响本次统计
          }
        }
        onProgress(this.computeFromCache(titles));
      }
    };

    const lanes: number = Math.min(this.concurrency, todo.length);
    const workers: Promise<void>[] = [];
    for (let i = 0; i < lanes; i++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    return this.computeFromCache(titles);
  }

  /** 缓存里是否已有这本的确定结论（供 UI 区分"还没查"和"查过没定价"） */
  hasConclusion(title: string): boolean {
    const row: DoubanMetaCacheRow | undefined = this.cache.get(DoubanPriceAggregator.keyOf(title));
    if (row === undefined) {
      return false;
    }
    return row.priceValue > 0 || (row.failed === 1 && !this.needRetry(row));
  }
}
