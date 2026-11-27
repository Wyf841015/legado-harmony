/**
 * 迁移自 legado（订阅管理的**内存模型**部分，本移植把散落在 ViewModel / Dao 里的判断收成一个纯类）：
 *   · app/src/main/java/io/legado/app/ui/rss/read/RssViewModel.kt（订阅/分组/未读的判定）
 *   · app/src/main/java/io/legado/app/model/RssArticles.kt          （新文章比对、排序）
 *   · app/src/main/java/io/legado/app/data/dao/RssArticleDao.kt     （去重的 SQL 口径）
 *
 * 职责：订阅关系、分组筛选、未读数、标记已读、**新文章去重**、排序。
 *
 * ── 为什么新文章去重单独拎出来 ────────────────────────────────────────────────
 * RSS 最容易翻车的地方就在这里。三条口径写死在本文件里：
 *   1. **主键 = origin + link**（跟 rssArticles 表的联合主键一致）。link 是外部给的字符串，
 *      先归一化再比：trim + 去掉 `#fragment`（锚点不区分内容）。query 保留 —— 有些站靠
 *      `?p=123` 区分文章，剥掉反而会把不同文章并成一条。
 *   2. **空 link 不能当主键**：直接丢（计入 invalid），否则所有空链接条目会并成一条。
 *   3. **同一批入参内部也要去重**：源经常一次返回两条同 link（置顶 + 正常列表），
 *      只跟已存库的比会双双入库。
 *
 * 合并时的字段覆盖策略（也是"刷新不该抹掉用户状态"的保证）：
 *   · **永不覆盖** read / durPos / group —— 用户读到哪、读没读过，跟这次抓到的内容无关
 *   · title / description / image / pubDate / content / type：入参非空且不同才覆盖
 *   · variable：做**补齐式**合并（入参有、本地没有的键才写），不整块替换
 *   · order：只在新插入时记录；已存在条目保留原 order（避免每次刷新整表重排）
 *
 * 不碰 DB：落库/读库由调用方做（本类只在内存里维护，`clear()` 随时可丢）。
 * 只 import core 实体 + 同目录的日期解析，不碰页面 / viewmodel。
 */
import { RssArticle } from '../core/RssArticle';
import { RssSource, splitGroupNames } from '../core/RssSource';
import { RssDateParser } from './RssParser';

// ═══════════════════════ 排序口径 ═══════════════════════

/** 排序口径（对应上游列表页的几个切换入口） */
export enum RssSortOrder {
  /** 发布时间倒序（默认；时间未知的排最后） */
  PUB_TIME_DESC = 0,
  /** 发布时间正序（时间未知的排最后） */
  PUB_TIME_ASC = 1,
  /** 收藏优先，其次发布时间倒序 */
  STAR_FIRST = 2,
  /** 未读优先，其次发布时间倒序 */
  UNREAD_FIRST = 3,
  /** 源给的列表顺序（RssArticle.order 升序），order 相同按时间倒序 */
  LIST_ORDER = 4
}

/** 一次合并（新文章入库）的统计 */
export class RssMergeResult {
  /** 真正新增的文章（顺序同入参） */
  added: RssArticle[] = [];
  /** 已存在、但字段被本次入参更新过的文章（返回本地那一份，不是入参那一份） */
  updated: RssArticle[] = [];
  /** 已存在且无变化 */
  unchanged: number = 0;
  /** 同一批入参内部 link 重复 */
  duplicatesInBatch: number = 0;
  /** 无 link，不能作为主键 */
  invalid: number = 0;

  addedCount(): number {
    return this.added.length;
  }

  /** 入库动作总数（新增 + 更新），落库时按这个决定要不要写 */
  touchedCount(): number {
    return this.added.length + this.updated.length;
  }

  /** 一句话摘要（日志用） */
  describe(): string {
    return `新增 ${this.added.length} / 更新 ${this.updated.length} / 未变 ${this.unchanged}`
      + ` / 批内重复 ${this.duplicatesInBatch} / 无效 ${this.invalid}`;
  }
}

// ═══════════════════════ 订阅管理 ═══════════════════════

/**
 * RSS 订阅内存模型。一个实例管住「订阅了什么 + 每源有什么文章 + 谁已读谁收藏」。
 * 线程模型：单线程使用（UI / 调度回调同一线程），不内部加锁 —— 并发由
 * RssRefreshScheduler 的信号量负责，本类只保证"同一时刻只有一处调 mutate 方法"。
 */
export class RssSubscriber {
  /** sourceUrl → 订阅源（Map 保持插入序，列表直接照它渲染） */
  private sourceMap: Map<string, RssSource> = new Map<string, RssSource>();
  /** origin → 文章列表（按合并顺序） */
  private articleMap: Map<string, RssArticle[]> = new Map<string, RssArticle[]>();
  /** scopeKey(origin+link) → 文章（去重索引） */
  private indexMap: Map<string, RssArticle> = new Map<string, RssArticle>();
  /** scopeKey 集合：已收藏 */
  private starSet: Set<string> = new Set<string>();

  // ── 订阅关系 ──

  /**
   * 订阅（幂等）。同一个 sourceUrl 再来一次视为「更新配置」：覆盖存的那份，返回 false。
   * sourceUrl 为空直接拒（没有主键来源）。
   */
  subscribe(source: RssSource): boolean {
    const url: string = source.sourceUrl.trim();
    if (url.length === 0) {
      return false;
    }
    source.sourceUrl = url;
    const existed: boolean = this.sourceMap.has(url);
    this.sourceMap.set(url, source);
    return !existed;
  }

  /**
   * 取消订阅：连源带文章带收藏一起清掉。
   * @returns 被清掉的文章条数（0 表示本来就没订阅）
   */
  unsubscribe(sourceUrl: string): number {
    const url: string = sourceUrl.trim();
    if (!this.sourceMap.has(url)) {
      return 0;
    }
    this.sourceMap.delete(url);
    return this.removeArticles(url);
  }

  isSubscribed(sourceUrl: string): boolean {
    return this.sourceMap.has(sourceUrl.trim());
  }

  getSource(sourceUrl: string): RssSource | null {
    const s = this.sourceMap.get(sourceUrl.trim());
    return s === undefined ? null : s;
  }

  /** 全部订阅（插入序） */
  getSources(): RssSource[] {
    return Array.from(this.sourceMap.values());
  }

  /** 仅启用的订阅（enabled = true）；刷新调度一般只喂这一批 */
  getEnabledSources(): RssSource[] {
    const out: RssSource[] = [];
    this.sourceMap.forEach((source: RssSource) => {
      if (source.enabled) {
        out.push(source);
      }
    });
    return out;
  }

  subscriptionCount(): number {
    return this.sourceMap.size;
  }

  // ── 分组筛选 ──

  /** 全部分组名（跨源去重，首见顺序；含未分组源时 "" 不出现，未分组用 getUngroupedSources() 取） */
  getGroups(): string[] {
    const out: string[] = [];
    const seen: Set<string> = new Set<string>();
    this.sourceMap.forEach((source: RssSource) => {
      const names: string[] = splitGroupNames(source.sourceGroup);
      for (let i = 0; i < names.length; i++) {
        if (!seen.has(names[i])) {
          seen.add(names[i]);
          out.push(names[i]);
        }
      }
    });
    return out;
  }

  /** 某分组下的订阅；group 为 '' 表示"未分组" */
  getSourcesByGroup(group: string): RssSource[] {
    const out: RssSource[] = [];
    const want: string = group.trim();
    this.sourceMap.forEach((source: RssSource) => {
      const names: string[] = splitGroupNames(source.sourceGroup);
      if (want.length === 0) {
        if (names.length === 0) {
          out.push(source);
        }
        return;
      }
      for (let i = 0; i < names.length; i++) {
        if (names[i] === want) {
          out.push(source);
          return;
        }
      }
    });
    return out;
  }

  // ── 文章存取 ──

  /** 某源的文章（返回副本，外部排序/过滤不影响内部顺序） */
  getArticles(origin: string): RssArticle[] {
    const list = this.articleMap.get(origin.trim());
    if (list === undefined) {
      return [];
    }
    return list.slice();
  }

  /** 全部文章（按源的插入序拼接） */
  getAllArticles(): RssArticle[] {
    const out: RssArticle[] = [];
    this.articleMap.forEach((list: RssArticle[]) => {
      for (let i = 0; i < list.length; i++) {
        out.push(list[i]);
      }
    });
    return out;
  }

  articleCount(origin: string = ''): number {
    if (origin.length > 0) {
      const list = this.articleMap.get(origin.trim());
      return list === undefined ? 0 : list.length;
    }
    let n: number = 0;
    this.articleMap.forEach((list: RssArticle[]) => {
      n += list.length;
    });
    return n;
  }

  /** 清掉某源的全部文章（保留订阅关系）；origin 为空清全部源的文章 */
  removeArticles(origin: string = ''): number {
    if (origin.length === 0) {
      let n: number = 0;
      const origins: string[] = Array.from(this.articleMap.keys());
      for (let i = 0; i < origins.length; i++) {
        n += this.removeArticles(origins[i]);
      }
      return n;
    }
    const key: string = origin.trim();
    const list = this.articleMap.get(key);
    if (list === undefined) {
      return 0;
    }
    for (let i = 0; i < list.length; i++) {
      const scope: string = RssSubscriber.keyOf(list[i].origin, list[i].link);
      this.indexMap.delete(scope);
      this.starSet.delete(scope);
    }
    this.articleMap.delete(key);
    return list.length;
  }

  /**
   * **新文章去重合并**（本类最核心的方法）。
   *
   * @param origin 源地址（入参文章的 origin 会被强制对齐成它）
   * @param incoming 刚解析出来的文章（可含重复 link、可含已存在的）
   * @returns 新增 / 更新 / 各类丢弃的统计
   */
  mergeArticles(origin: string, incoming: RssArticle[]): RssMergeResult {
    const result = new RssMergeResult();
    const key: string = origin.trim();
    if (key.length === 0) {
      result.invalid = incoming.length;
      return result;
    }
    const batchSeen: Set<string> = new Set<string>();
    for (let i = 0; i < incoming.length; i++) {
      const article: RssArticle = incoming[i];
      const link: string = RssSubscriber.normalizeLink(article.link);
      if (link.length === 0) {
        result.invalid++;
        continue;
      }
      article.link = link;
      article.origin = key;
      const scope: string = RssSubscriber.keyOf(key, link);
      if (batchSeen.has(scope)) {
        result.duplicatesInBatch++;
        continue;
      }
      batchSeen.add(scope);

      const existing: RssArticle | undefined = this.indexMap.get(scope);
      if (existing === undefined) {
        this.indexMap.set(scope, article);
        let list = this.articleMap.get(key);
        if (list === undefined) {
          list = [];
          this.articleMap.set(key, list);
        }
        list.push(article);
        result.added.push(article);
        continue;
      }
      if (RssSubscriber.mergeFields(existing, article)) {
        result.updated.push(existing);
      } else {
        result.unchanged++;
      }
    }
    return result;
  }

  // ── 未读 / 已读 ──

  /** 未读数；origin 为空统计全部源 */
  unreadCount(origin: string = ''): number {
    if (origin.length > 0) {
      return RssSubscriber.countUnread(this.getArticles(origin));
    }
    let n: number = 0;
    this.articleMap.forEach((list: RssArticle[]) => {
      n += RssSubscriber.countUnread(list);
    });
    return n;
  }

  /** 每源未读数（渲染分组角标用；只含 > 0 的源，保持插入序） */
  unreadCountBySource(): Map<string, number> {
    const out: Map<string, number> = new Map<string, number>();
    this.articleMap.forEach((list: RssArticle[], origin: string) => {
      const n: number = RssSubscriber.countUnread(list);
      if (n > 0) {
        out.set(origin, n);
      }
    });
    return out;
  }

  /** 标记单篇已读/未读；文章不存在返回 false */
  markRead(origin: string, link: string, read: boolean = true): boolean {
    const article = this.indexMap.get(RssSubscriber.keyOf(origin.trim(),
      RssSubscriber.normalizeLink(link)));
    if (article === undefined) {
      return false;
    }
    if (article.read === read) {
      return false;
    }
    article.read = read;
    return true;
  }

  /** 全部标已读；origin 为空表示所有源。返回实际改动条数 */
  markAllRead(origin: string = '', read: boolean = true): number {
    const targets: RssArticle[] = origin.length > 0 ? this.getArticles(origin) : this.getAllArticles();
    let n: number = 0;
    for (let i = 0; i < targets.length; i++) {
      if (targets[i].read !== read) {
        targets[i].read = read;
        n++;
      }
    }
    return n;
  }

  /** 按文章自带 group 标记已读（RssArticle.group 列；默认「默认分组」） */
  markGroupRead(group: string, read: boolean = true): number {
    const want: string = group.trim();
    let n: number = 0;
    this.articleMap.forEach((list: RssArticle[]) => {
      for (let i = 0; i < list.length; i++) {
        if (list[i].group === want && list[i].read !== read) {
          list[i].read = read;
          n++;
        }
      }
    });
    return n;
  }

  // ── 收藏状态（只记标记，收藏实体由装配层落 rssStars） ──

  setStar(origin: string, link: string, starred: boolean = true): boolean {
    const normalized: string = RssSubscriber.normalizeLink(link);
    if (normalized.length === 0) {
      return false;
    }
    const scope: string = RssSubscriber.keyOf(origin.trim(), normalized);
    if (starred) {
      this.starSet.add(scope);
    } else {
      this.starSet.delete(scope);
    }
    return true;
  }

  isStarred(origin: string, link: string): boolean {
    const key: string = RssSubscriber.normalizeLink(link);
    if (key.length === 0) {
      return false;
    }
    return this.starSet.has(RssSubscriber.keyOf(origin.trim(), key));
  }

  starredCount(): number {
    return this.starSet.size;
  }

  /** 从收藏实体重建标记（装配层启动时灌一次即可） */
  setStarredKeys(origins: string[], links: string[]): void {
    if (origins.length !== links.length) {
      console.warn('[RssSubscriber] setStarredKeys 两数组长度不等 (' +
        origins.length + ' vs ' + links.length + ')，多余的标记会被丢弃（P2）');
    }
    const n: number = origins.length < links.length ? origins.length : links.length;
    for (let i = 0; i < n; i++) {
      this.setStar(origins[i], links[i], true);
    }
  }

  // ── 排序 ──

  /**
   * 按口径排序（返回新数组，不动内部顺序）。
   * @param nowMs 相对时间基准（pubDate 可能是"3小时前"）；0 = 当前时间
   */
  sortArticles(origin: string, order: RssSortOrder, nowMs: number = 0): RssArticle[] {
    const list: RssArticle[] = origin.length > 0 ? this.getArticles(origin) : this.getAllArticles();
    const n: number = list.length;
    if (n <= 1) {
      return list;
    }
    // 预计算时间，避免比较函数里 O(n log n) 次重复解析（相对时间还依赖 nowMs）
    const times: number[] = [];
    for (let i = 0; i < n; i++) {
      times.push(RssDateParser.parseToMillis(list[i].pubDate, nowMs));
    }
    const idx: number[] = [];
    for (let i = 0; i < n; i++) {
      idx.push(i);
    }
    const starred: boolean[] = [];
    for (let i = 0; i < n; i++) {
      starred.push(this.isStarred(list[i].origin, list[i].link));
    }
    idx.sort((a: number, b: number) => {
      const cmp: number = RssSubscriber.compareBy(order, list, times, starred, a, b);
      if (cmp !== 0) {
        return cmp;
      }
      // 全等时按下标稳定收尾，保证同一份数据每次排序结果一致
      return a - b;
    });
    const out: RssArticle[] = [];
    for (let i = 0; i < idx.length; i++) {
      out.push(list[idx[i]]);
    }
    return out;
  }

  /** 排序比较器（对 a、b 两个下标）；时间未知（0）在两种时间序里都垫底 */
  private static compareBy(order: RssSortOrder, list: RssArticle[], times: number[],
    starred: boolean[], a: number, b: number): number {
    if (order === RssSortOrder.LIST_ORDER) {
      const oa: number = list[a].order;
      const ob: number = list[b].order;
      if (oa !== ob) {
        return oa < ob ? -1 : 1;
      }
      return RssSubscriber.compareTimeDesc(times[a], times[b]);
    }
    if (order === RssSortOrder.STAR_FIRST) {
      const sa: boolean = starred[a];
      const sb: boolean = starred[b];
      if (sa !== sb) {
        return sa ? -1 : 1;
      }
      return RssSubscriber.compareTimeDesc(times[a], times[b]);
    }
    if (order === RssSortOrder.UNREAD_FIRST) {
      const ua: boolean = list[a].read !== true;
      const ub: boolean = list[b].read !== true;
      if (ua !== ub) {
        return ua ? -1 : 1;
      }
      return RssSubscriber.compareTimeDesc(times[a], times[b]);
    }
    if (order === RssSortOrder.PUB_TIME_ASC) {
      return RssSubscriber.compareTimeAsc(times[a], times[b]);
    }
    return RssSubscriber.compareTimeDesc(times[a], times[b]);
  }

  /** 时间倒序；0（未知）垫底 */
  private static compareTimeDesc(ta: number, tb: number): number {
    if (ta === tb) {
      return 0;
    }
    if (ta === 0) {
      return 1;
    }
    if (tb === 0) {
      return -1;
    }
    return ta > tb ? -1 : 1;
  }

  /** 时间正序；0（未知）同样垫底 */
  private static compareTimeAsc(ta: number, tb: number): number {
    if (ta === tb) {
      return 0;
    }
    if (ta === 0) {
      return 1;
    }
    if (tb === 0) {
      return -1;
    }
    return ta < tb ? -1 : 1;
  }

  // ── 静态工具 ──

  /**
   * link 归一化（去重主键的一半）：trim + 去掉 `#fragment`。
   * **不剥 query**：`?p=123` 这类是不同文章，剥了就并条。
   */
  static normalizeLink(link: string): string {
    const src: string = link.trim();
    if (src.length === 0) {
      return '';
    }
    const hash: number = src.indexOf('#');
    const cut: string = hash >= 0 ? src.substring(0, hash) : src;
    return cut.trim();
  }

  /** 去重主键：origin + '\u0000' + 归一化 link（与 rssArticles 联合主键同义） */
  static keyOf(origin: string, link: string): string {
    return `${origin.trim()}\u0000${RssSubscriber.normalizeLink(link)}`;
  }

  /** 全清（切账号 / 退出） */
  clear(): void {
    this.sourceMap.clear();
    this.articleMap.clear();
    this.indexMap.clear();
    this.starSet.clear();
  }

  // ── 内部 ──

  private static countUnread(list: RssArticle[]): number {
    let n: number = 0;
    for (let i = 0; i < list.length; i++) {
      if (list[i].read !== true) {
        n++;
      }
    }
    return n;
  }

  /**
   * 把入参的新鲜字段写进本地那份；返回是否有改动。
   * 用户状态（read / durPos / group / order）一律不碰 —— 见文件头合并策略。
   */
  private static mergeFields(target: RssArticle, source: RssArticle): boolean {
    let changed: boolean = false;
    if (source.title.length > 0 && source.title !== target.title) {
      target.title = source.title;
      changed = true;
    }
    if (source.description.length > 0 && source.description !== target.description) {
      target.description = source.description;
      changed = true;
    }
    if (source.image.length > 0 && source.image !== target.image) {
      target.image = source.image;
      changed = true;
    }
    if (source.pubDate.length > 0 && source.pubDate !== target.pubDate) {
      target.pubDate = source.pubDate;
      changed = true;
    }
    if (source.content.length > 0 && source.content !== target.content) {
      target.content = source.content;
      changed = true;
    }
    if (source.type !== target.type) {
      target.type = source.type;
      changed = true;
    }
    if (source.sort.length > 0 && source.sort !== target.sort) {
      target.sort = source.sort;
      changed = true;
    }
    // variable 补齐式合并：入参有、本地没有的键才写
    const incomingVars: Map<string, string> = source.variableMap();
    incomingVars.forEach((value: string, name: string) => {
      if (value.length === 0) {
        return;
      }
      if (target.getVariable(name).length === 0) {
        target.putVariable(name, value);
        changed = true;
      }
    });
    return changed;
  }
}
