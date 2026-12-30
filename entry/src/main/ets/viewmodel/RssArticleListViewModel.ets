/**
 * 订阅文章列表 ViewModel —— 「点进某个订阅源看到的那一屏文章」。
 *
 * 迁移来源（本地参考 /vol2/1000/legado-ref）：
 *   · ui/main/rss/RssFragment.kt：点源 → RssArticlesScreen
 *   · feature/rss/…：文章列表 = rssArticles 表按 `order` 倒序，未读高亮
 *   · data/dao/RssArticleDao.kt：查询/标记已读/整源已读
 *
 * 数据流：
 *   进页面 → data/dao/RssArticleDao.byOrigin() 出列表（**落盘的**，重启还在）
 *   下拉刷新 → RssRefreshScheduler.refreshSource() 抓取 → RssSubscriber 拿到新条目
 *            → 写回 RssArticleDao → 重新按落盘数据渲染
 *
 * 与 Kotlin 侧的差异：
 *   · 上游刷新直接落 Room；这里调度器只写内存（RssSubscriber），由本 VM 负责回写 DAO ——
 *     这样离线也能看到上次抓到的文章。
 *   · 不做 webView 抓正文（ruleContent 走 WebView 的场景），只用 RSS 自带的 description/content。
 */
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { RssArticleDao } from '../data/dao/RssArticleDao';
import { RssSourceDao } from '../data/dao/RssSourceDao';
import { RssStarDao } from '../data/dao/RssExtraDaos';
import { RssSource } from '../core/RssSource';
import { RssArticle } from '../core/RssArticle';
import { RssStar } from '../core/RssStar';
import { RssSubscriber } from '../rss/RssSubscriber';
import { RssRefreshScheduler, RssRefreshOptions, RssHttpFetcher, RssSourceOutcome } from '../rss/RssRefreshScheduler';

/** 页面状态 */
export enum RssArticleStatus {
  IDLE = 0,
  LOADING = 1,
  READY = 2,
  EMPTY = 3,
  FAILED = 4,
}

export class RssArticleListViewModel {
  sourceUrl: string = '';
  sourceName: string = '';
  articles: RssArticle[] = [];
  status: RssArticleStatus = RssArticleStatus.IDLE;
  error: string = '';
  /** 未读数 */
  unread: number = 0;
  /** 正在联网刷新 */
  refreshing: boolean = false;
  /** 刷新结果提示（如「新增 3 条」） */
  refreshMessage: string = '';
  /** 已收藏的 scopeKey 集合 */
  private starSet: Set<string> = new Set<string>();

  private articleDao: RssArticleDao | null = null;
  private sourceDao: RssSourceDao | null = null;
  private starDao: RssStarDao | null = null;
  private source: RssSource | null = null;

  /** 装配（DB 就绪后调一次） */
  static async create(): Promise<RssArticleListViewModel> {
    const vm: RssArticleListViewModel = new RssArticleListViewModel();
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    vm.articleDao = new RssArticleDao(store);
    vm.sourceDao = new RssSourceDao(store);
    vm.starDao = new RssStarDao(store);
    return vm;
  }

  /* ═════════ 加载 ═════════ */

  /** 进页面：读书源 + 落盘文章 + 收藏态 */
  async load(sourceUrl: string): Promise<void> {
    this.sourceUrl = sourceUrl;
    this.status = RssArticleStatus.LOADING;
    this.error = '';
    try {
      if (this.sourceDao !== null) {
        this.source = await this.sourceDao.getByUrl(sourceUrl);
      }
      if (this.source !== null) {
        this.sourceName = this.source.sourceName;
      }
      await this.reloadFromDb();
    } catch (raw) {
      this.status = RssArticleStatus.FAILED;
      this.error = describe(raw);
    }
  }

  /** 只重读落盘数据（不联网） */
  async reloadFromDb(): Promise<void> {
    const dao: RssArticleDao | null = this.articleDao;
    if (dao === null) {
      this.status = RssArticleStatus.FAILED;
      this.error = '数据库未就绪';
      return;
    }
    this.articles = await dao.byOrigin(this.sourceUrl);
    this.unread = await dao.unreadCount(this.sourceUrl);
    await this.reloadStars();
    this.status = this.articles.length > 0 ? RssArticleStatus.READY : RssArticleStatus.EMPTY;
  }

  /** 收藏态集合 */
  private async reloadStars(): Promise<void> {
    const dao: RssStarDao | null = this.starDao;
    if (dao === null) {
      return;
    }
    const stars: RssStar[] = await dao.allKeys();
    const set: Set<string> = new Set<string>();
    for (let i = 0; i < stars.length; i++) {
      set.add(scopeKey(stars[i].origin, stars[i].link));
    }
    this.starSet = set;
  }

  /* ═════════ 联网刷新 ═════════ */

  /**
   * 抓这个源的新文章：调度器 → 内存 → 回写 DAO → 重读。
   * 失败不抛（页面靠 refreshMessage 提示），保证已有列表不被打断。
   */
  async refresh(): Promise<void> {
    const source: RssSource | null = this.source;
    if (source === null) {
      this.refreshMessage = '书源信息缺失，无法刷新';
      return;
    }
    if (this.refreshing) {
      return;
    }
    this.refreshing = true;
    this.refreshMessage = '';
    const subscriber: RssSubscriber = new RssSubscriber();
    const scheduler: RssRefreshScheduler = new RssRefreshScheduler(new RssHttpFetcher(null), subscriber);
    try {
      const options: RssRefreshOptions = new RssRefreshOptions();
      options.incremental = false;
      const outcome: RssSourceOutcome = await scheduler.refreshSource(source, options, null);
      if (!outcome.ok) {
        this.refreshMessage = outcome.error.length > 0 ? outcome.error : '刷新失败';
        return;
      }
      const changed: RssArticle[] = outcome.addedArticles.concat(outcome.updatedArticles);
      const dao: RssArticleDao | null = this.articleDao;
      if (dao !== null && changed.length > 0) {
        await dao.upsertAll(changed);
      }
      await this.reloadFromDb();
      this.refreshMessage = changed.length > 0 ? `已更新 ${changed.length} 条` : '已是最新';
    } catch (raw) {
      this.refreshMessage = '刷新异常：' + describe(raw);
    } finally {
      this.refreshing = false;
    }
  }

  /* ═════════ 已读 / 收藏 ═════════ */

  /** 标记单篇已读（进阅读页时调） */
  async markRead(article: RssArticle): Promise<void> {
    if (article.read) {
      return;
    }
    article.read = true;
    const dao: RssArticleDao | null = this.articleDao;
    if (dao !== null) {
      await dao.markRead(article.origin, article.link, true);
      this.unread = await dao.unreadCount(this.sourceUrl);
    }
  }

  /** 整源标记已读 */
  async markAllRead(): Promise<void> {
    const dao: RssArticleDao | null = this.articleDao;
    if (dao === null) {
      return;
    }
    await dao.markAllRead(this.sourceUrl);
    for (let i = 0; i < this.articles.length; i++) {
      this.articles[i].read = true;
    }
    this.unread = 0;
  }

  /** 收藏 / 取消收藏。返回 true = 现在已收藏 */
  async toggleStar(article: RssArticle): Promise<boolean> {
    const dao: RssStarDao | null = this.starDao;
    const key: string = scopeKey(article.origin, article.link);
    if (dao === null) {
      return this.starSet.has(key);
    }
    if (this.starSet.has(key)) {
      await dao.deleteOne(article.origin, article.link);
      this.starSet.delete(key);
      return false;
    }
    const star: RssStar = new RssStar();
    star.origin = article.origin;
    star.sort = article.sort;
    star.title = article.title;
    star.link = article.link;
    star.pubDate = article.pubDate;
    star.description = article.description;
    star.content = article.content;
    star.image = article.image;
    star.group = article.group;
    star.variable = article.variable;
    star.type = article.type;
    await dao.insert(star);
    this.starSet.add(key);
    return true;
  }

  /** 某篇是否已收藏 */
  isStarred(article: RssArticle): boolean {
    return this.starSet.has(scopeKey(article.origin, article.link));
  }

  /** 按链接找一篇（阅读页用） */
  findByLink(link: string): RssArticle | null {
    for (let i = 0; i < this.articles.length; i++) {
      if (this.articles[i].link === link) {
        return this.articles[i];
      }
    }
    return null;
  }
}

/** 收藏去重键（与 RssSubscriber 同口径：origin + link） */
function scopeKey(origin: string, link: string): string {
  return `${origin}\u0000${link}`;
}

function describe(raw: ESObject): string {
  if (raw instanceof Error) {
    return (raw as Error).message;
  }
  return `${raw}`;
}
