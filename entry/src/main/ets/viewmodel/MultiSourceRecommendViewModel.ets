/**
 * 多书站推荐 ViewModel：并发抓 QQ/七猫/番茄/豆瓣 首页 → 解析 → 按类别聚合。
 *
 * 每站每类取前 4 本，拼成一个聚合首页；单站失败不影响其他站。
 * 复用项目 HttpClient（UA/超时/重定向统一），内存缓存 30 分钟。
 */

import { HttpClient, StrResponse } from '../net/HttpClient';
import {
  BookItem, BookGroup, SourceResult, SOURCE_NAMES,
  parseQQ, parseQimao, parseFanqie, parseDouban, aggregate
} from '../core/qqrecommend/MultiSourceParser';

/** 站点主页地址 */
interface SourceSite {
  key: string;
  url: string;
  parse: (html: string) => SourceResult;
}

const SITES: SourceSite[] = [
  { key: 'qq', url: 'https://book.qq.com/', parse: parseQQ },
  { key: 'qimao', url: 'https://www.qimao.com/', parse: parseQimao },
  { key: 'fanqie', url: 'https://fanqienovel.com/', parse: parseFanqie },
  { key: 'douban', url: 'https://book.douban.com/', parse: parseDouban },
];

export const MULTI_CACHE_TTL_MS: number = 30 * 60 * 1000;

export class MultiSourceRecommendViewModel {
  /** 聚合后的分组（按类别） */
  groups: BookGroup[] = [];
  /** 各站抓取状态（供 UI 显示来源徽标 / 失败提示） */
  sources: SourceResult[] = [];
  loading: boolean = false;
  refreshing: boolean = false;
  error: string = '';
  /** 当前查看的类别下标（UI @State 驱动） */
  categoryIndex: number = 0;

  private lastFetchAt: number = 0;

  hasCache(): boolean {
    return this.groups.length > 0 && this.groups.some(g => g.books.length > 0);
  }

  isFresh(): boolean {
    return this.hasCache() && (Date.now() - this.lastFetchAt) < MULTI_CACHE_TTL_MS;
  }

  /**
   * 并发抓所有站点并聚合。
   * @param force true = 忽略缓存强制重抓
   * @returns 至少一站成功
   */
  async load(force: boolean): Promise<boolean> {
    if (!force && this.isFresh()) {
      return true;
    }
    if (force) {
      this.refreshing = true;
    } else {
      this.loading = true;
    }
    this.error = '';

    // 并发抓四站（Promise.allSettled 语义：单站失败不影响其他）
    const tasks: Promise<SourceResult>[] = SITES.map((site: SourceSite): Promise<SourceResult> =>
      this.fetchOne(site)
    );
    const settled: SourceResult[] = await Promise.all(tasks);
    this.sources = settled;

    const okCount: number = settled.filter((r: SourceResult): boolean => r.ok).length;
    if (okCount === 0) {
      this.error = '所有书站均抓取失败，请检查网络';
      this.finish();
      return false;
    }
    this.groups = aggregate(settled);
    this.lastFetchAt = Date.now();
    this.finish();
    return true;
  }

  /** 抓单站（异常兜底为失败结果，不让整批崩） */
  private async fetchOne(site: SourceSite): Promise<SourceResult> {
    const name: string = SOURCE_NAMES.get(site.key) ?? site.key;
    try {
      const resp: StrResponse = await HttpClient.get(site.url);
      if (!resp.ok || resp.body.length === 0) {
        return { source: site.key, sourceName: name, ok: false,
                 error: `HTTP ${resp.code}`, groups: [] };
      }
      return site.parse(resp.body);
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : `${e}`;
      return { source: site.key, sourceName: name, ok: false,
               error: msg.length > 60 ? msg.substring(0, 60) : msg, groups: [] };
    }
  }

  private finish(): void {
    this.loading = false;
    this.refreshing = false;
  }

  /** 当前类别的书籍 */
  currentBooks(): BookItem[] {
    if (this.groups.length === 0) {
      return [];
    }
    const i: number = this.categoryIndex;
    const idx: number = i >= 0 && i < this.groups.length ? i : 0;
    return this.groups[idx].books;
  }

  /** 所有类别名（供 tab 展示） */
  categories(): string[] {
    return this.groups.map((g: BookGroup): string => g.category);
  }

  /** 成功站点数 */
  okSourceCount(): number {
    return this.sources.filter((r: SourceResult): boolean => r.ok).length;
  }
}
