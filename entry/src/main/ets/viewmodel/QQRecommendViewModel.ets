/**
 * QQ 读书推荐 ViewModel：抓首页 → 解析 __NUXT__ → 供推荐页渲染。
 *
 * 设计：
 *   · 页面只 @State 少量字段（data/hotTab/loading/refreshing/error），VM 是普通 class
 *   · 抓取用项目统一 HttpClient（UA/超时/重定向/限流都走它）
 *   · 内存缓存：同一会话内切走再切回不重复抓；下拉刷新强制重抓
 *   · 失败：保留上次缓存 + 明确错误文案，不静默显示空白
 */

import { HttpClient, StrResponse } from '../net/HttpClient';
import {
  QQRecommendData, QQBook, QQGroup, QQNews, parseQQRecommend
} from '../core/qqrecommend/QQRecommendParser';

/** QQ 读书首页 */
export const QQ_RECOMMEND_URL: string = 'https://book.qq.com/';

/** 缓存有效期（ms）：30 分钟内不重复抓 */
export const QQ_CACHE_TTL_MS: number = 30 * 60 * 1000;

export class QQRecommendViewModel {
  data: QQRecommendData | null = null;
  loading: boolean = false;
  refreshing: boolean = false;
  error: string = '';

  /** 当前榜单分组下标（页面 @State 驱动，VM 只存值） */
  rankGroupIndex: number = 0;

  /** 上次成功抓取时刻（内存缓存，杀进程即失效） */
  private lastFetchAt: number = 0;

  /** 是否有可用缓存 */
  hasCache(): boolean {
    return this.data !== null && this.data.hot.length > 0;
  }

  /** 缓存是否新鲜 */
  isFresh(): boolean {
    return this.hasCache() && (Date.now() - this.lastFetchAt) < QQ_CACHE_TTL_MS;
  }

  /**
   * 加载推荐数据。
   * @param force true = 下拉刷新，忽略缓存强制重抓
   * @returns 是否成功拿到数据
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
    try {
      const resp: StrResponse = await HttpClient.get(QQ_RECOMMEND_URL);
      if (!resp.ok || resp.body.length === 0) {
        this.error = `QQ 读书首页请求失败（${resp.code}）`;
        this.finish();
        return false;
      }
      const parsed: QQRecommendData | null = parseQQRecommend(resp.body);
      if (parsed === null || parsed.hot.length === 0) {
        this.error = 'QQ 读书首页数据解析失败（页面结构可能已变）';
        this.finish();
        return false;
      }
      this.data = parsed;
      this.lastFetchAt = Date.now();
      this.finish();
      return true;
    } catch (e) {
      this.error = '网络异常：' + (e instanceof Error ? e.message : `${e}`);
      this.finish();
      return false;
    }
  }

  private finish(): void {
    this.loading = false;
    this.refreshing = false;
  }

  /** 当前榜单分组（越界兜底第一组） */
  currentRankGroup(): QQGroup | null {
    if (this.data === null || this.data.rankGroups.length === 0) {
      return null;
    }
    const i: number = this.rankGroupIndex;
    if (i < 0 || i >= this.data.rankGroups.length) {
      return this.data.rankGroups[0];
    }
    return this.data.rankGroups[i];
  }

  /** 热门书（供横滑区） */
  hotBooks(): QQBook[] {
    return this.data === null ? [] : this.data.hot;
  }

  /** 资讯（供图文卡片） */
  newsList(): QQNews[] {
    return this.data === null ? [] : this.data.news;
  }
}
