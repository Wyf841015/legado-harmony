/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/model/rss/Rss.kt        ← getArticlesAwait 的取数流程
 *   · app/src/main/java/io/legado/app/ui/rss/read/RssViewModel.kt ← 批量刷新/逐源刷新的调度
 *   · app/src/main/java/io/legado/app/help/coroutine/…        ← 上游用协程做的并发与取消
 *
 * 职责：并发刷新多个源，做到四件事：
 *   1. **并发限流**：net/Semaphore 控制同时在跑的源数，峰值可观测（`getPeakConcurrency()`）
 *   2. **单源失败隔离**：任何一个源抛异常 / 返回非 2xx / 解析炸掉，都只落成该源的 outcome，
 *      `refreshAll` 永不 reject —— 一个源挂了不该拖掉整轮刷新
 *   3. **增量刷新**：只收 pubMillis **严格大于**上次刷新水位的条目（时间未知的一律收）
 *   4. **进度回调注入**：`RssRefreshListener`，UI 层实现它拿"3/12 正在刷新…"这类进度
 *
 * 落库不在本文件：`RssSubscriber.mergeArticles()` 只改内存，写库由调用方按
 * `summary.outcomes[i].addedArticles` / `subscriber.getArticles()` 自己决定。
 *
 * ── 并发口径 ────────────────────────────────────────────────────────────────
 *   · 信号量包住的是**整个源的刷新**（取列表 + 解析 + 合并），不是单个 HTTP 请求；
 *     HTTP 层还有 net/HttpClient 自己的域名级限流，两层互不冲突
 *   · 峰值用本类自己的 activeCount 统计（不是信号量的 peakUsage）：它数的是"真正同时在
 *     干活的源"，等于断言关心的那个数
 *
 * ── 增量水位的语义（写死在 refreshSource 里）──────────────────────────────────
 *   · 水位 = 该源上次抓到的**最大 pubMillis**（不是"上次刷新时刻"）：源延迟发布也不会漏
 *   · 新于水位才算新；**等于水位不算**（边界严格大于）—— 同一秒发布的第二条会被跳过，
 *     这是"只拉新于上次时间的"的字面语义。介意的话两条路：`incremental = false` 全量拉，
 *     或者把水位用 `setLastRefreshTime()` 往前留几秒
 *   · pubMillis = 0（源没给时间 / 解析不出）**一律收**：宁可重复交给 link 去重，不能丢文章
 *   · 水位只在拿到更多新文章时前进，绝不因为"这次没抓到东西"而回退
 *
 * ── 不做的事（诚实边界）──────────────────────────────────────────────────────
 *   · `loginCheckJs` / `coverDecodeJs` 不执行：需要 JsEngine（ArkWeb），由装配层在
 *     `RssFetcher` 实现前/后处理；本文件只提供不依赖 JS 的默认 HTTP 实现
 *   · `concurrentRate` / `redirectPolicy` / `preload` / `cacheFirst` 不生效：这些是 WebView
 *     与缓存层的行为，不是调度层的
 *   · 定时触发（闹钟式后台刷新）不在这：本类是"被调用才跑"的纯调度器，定时器由
 *     hermes-cron / 系统代理决定
 */
import { RssArticle } from '../core/RssArticle';
import { RssSource } from '../core/RssSource';
import { Semaphore } from '../net/Semaphore';
import { AnalyzeUrl, AnalyzeUrlParams, JsEvaluator } from '../rule/engine/AnalyzeUrl';
import { StrResponse } from '../net/HttpClient';
import {
  RssDateParser,
  RssFeedItem,
  RssFetchResult,
  RssFetcher,
  RssParseInput,
  RssParseResult,
  RssParser,
  rssErrorText
} from './RssParser';
import { RssMergeResult, RssSubscriber } from './RssSubscriber';

// ═══════════════════════ 常量 ═══════════════════════

/** 默认并发源数（三个源同时在跑，对手机流量和内存都算温和） */
export const RSS_REFRESH_DEFAULT_CONCURRENCY: number = 3;
/** 并发上限：再多也没意义（HttpClient 自己还有域名级 4 并发） */
export const RSS_REFRESH_MAX_CONCURRENCY: number = 16;

// ═══════════════════════ 类型 ═══════════════════════

/**
 * 单次刷新的有效性令牌（P2 超时反写修复）。
 * withTimeout 超时后滞后完成的 refreshOne 仍会继续执行，若不拦截，
 * 它会把 outcome.ok 从 false 覆盖回 true、并错误推进水位。
 * 超时时置 valid=false，refreshOne 在写结果/水位前检查，杜绝滞后写入。
 */
class RssRefreshToken {
  valid: boolean = true;
}

/** 单个源的刷新结果 */
export class RssSourceOutcome {
  sourceUrl: string = '';
  sourceName: string = '';
  /** 本次是否成功（false 时看 error） */
  ok: boolean = false;
  /** 解析出的条目数（增量过滤前） */
  parsed: number = 0;
  /** 被增量水位过滤掉的条目数 */
  filtered: number = 0;
  /** 真正新增（去重后） */
  added: number = 0;
  /** 已存在但字段被更新 */
  updated: number = 0;
  /** 新增的文章（调用方拿去落库） */
  addedArticles: RssArticle[] = [];
  /** 本次字段有变化、需要回写的已有文章 */
  updatedArticles: RssArticle[] = [];
  /** 失败原因；成功为 '' */
  error: string = '';
  /** 耗时（ms） */
  durationMs: number = 0;
  /** 本次刷新后该源的增量水位 */
  watermark: number = 0;

  /** 一句话摘要 */
  describe(): string {
    if (!this.ok) {
      return `${this.sourceName}: 失败(${this.error})`;
    }
    return `${this.sourceName}: 新增 ${this.added} / 更新 ${this.updated}`
      + ` / 过滤 ${this.filtered} / 解析 ${this.parsed}`;
  }
}

/** 一轮刷新的汇总 */
export class RssRefreshSummary {
  /** 参与的源数（只算启用的） */
  total: number = 0;
  succeeded: number = 0;
  failed: number = 0;
  /** 本轮新增总数 */
  added: number = 0;
  /** 本轮新增的文章（按 outcomes 顺序拼接） */
  newArticles: RssArticle[] = [];
  /** 每源结果（顺序同入参，便于对齐） */
  outcomes: RssSourceOutcome[] = [];
  /** 整轮耗时（ms） */
  durationMs: number = 0;

  /** 失败的那些源 */
  failedOutcomes(): RssSourceOutcome[] {
    const out: RssSourceOutcome[] = [];
    for (let i = 0; i < this.outcomes.length; i++) {
      if (!this.outcomes[i].ok) {
        out.push(this.outcomes[i]);
      }
    }
    return out;
  }

  /** 某源的失败原因；成功或没参与返回 '' */
  errorOf(sourceUrl: string): string {
    for (let i = 0; i < this.outcomes.length; i++) {
      if (this.outcomes[i].sourceUrl === sourceUrl) {
        return this.outcomes[i].error;
      }
    }
    return '';
  }

  /** 是否全成 */
  allOk(): boolean {
    return this.failed === 0;
  }

  describe(): string {
    return `刷新 ${this.total} 源：成功 ${this.succeeded} / 失败 ${this.failed}`
      + ` / 新增 ${this.added} 篇（${this.durationMs}ms）`;
  }
}

/** 刷新选项 */
export class RssRefreshOptions {
  /**
   * 同时在跑的源数（1 ~ RSS_REFRESH_MAX_CONCURRENCY）。
   * **0 = 不改**，沿用调度器构造/`setConcurrency` 定的值 —— 这样调用方只想改增量策略时
   * 不必把并发一起写一遍（写了也不会意外覆盖构造参数）。
   */
  concurrency: number = 0;
  /** 是否增量（false = 全量，靠 link 去重收口） */
  incremental: boolean = true;
  /** "现在"的基准（相对时间解析与水位初始化）；0 = Date.now() */
  nowMs: number = 0;
  /** 单源超时（ms）；0 = 不限。超时只影响该源，记失败，信号量照常归还 */
  timeoutMs: number = 0;
  /** 每源最多处理多少条（0 = 不限）；源给几百条时用它截断 */
  maxItemsPerSource: number = 0;
}

/** 进度回调（UI 层实现；全部可选实现，传 null 就不回调） */
export interface RssRefreshListener {
  /** 整轮开始，total = 参与的源数 */
  onRefreshStart(total: number): void;
  /** 某源开始 */
  onSourceStart(source: RssSource): void;
  /** 某源结束（成功/失败都给） */
  onSourceEnd(outcome: RssSourceOutcome): void;
  /** 整轮结束 */
  onRefreshEnd(summary: RssRefreshSummary): void;
}

// ═══════════════════════ 默认 HTTP 取数实现 ═══════════════════════

/**
 * 默认取数实现：URL 规则 → AnalyzeUrl → HttpClient。
 * 只做「发请求 + 状态码判定」，不解析、不重试（重试在 HttpClient 层）。
 */
export class RssHttpFetcher implements RssFetcher {
  private jsEvaluator: JsEvaluator | null = null;

  /** @param jsEvaluator 可注入的 JS 求值器（源地址里含 @js:/<js> 时才需要） */
  constructor(jsEvaluator: JsEvaluator | null = null) {
    this.jsEvaluator = jsEvaluator;
  }

  async fetch(url: string, source: RssSource): Promise<RssFetchResult> {
    const target: string = url.trim();
    if (target.length === 0) {
      return RssFetchResult.failure('请求地址为空');
    }
    const params: AnalyzeUrlParams = {
      baseUrl: source.sourceUrl,
      useCookie: source.enabledCookieJar
    };
    if (this.jsEvaluator !== null) {
      params.jsEvaluator = this.jsEvaluator;
    }
    const headerMap: Map<string, string> = RssHttpFetcher.parseHeader(source.header);
    if (headerMap.size > 0) {
      params.headerMap = headerMap;
    }
    try {
      const analyze: AnalyzeUrl = new AnalyzeUrl(target, params);
      analyze.parse();
      const resp: StrResponse = await analyze.send();
      if (resp.ok) {
        return RssFetchResult.success(resp.body, resp.finalUrl, resp.code);
      }
      const reason: string = resp.error.length > 0 ? resp.error : `HTTP ${resp.code}`;
      return RssFetchResult.failure(reason, resp.code);
    } catch (e) {
      return RssFetchResult.failure('请求异常: ' + rssErrorText(e));
    }
  }

  /**
   * 源级请求头：`header` 列通常是 JSON 对象串，解析成 Map<string,string>。
   * `@js:` / `<js>` 形态需要 JS 引擎 —— 本层跳过（不猜、不硬编），由装配层预处理后传入。
   */
  static parseHeader(header: string): Map<string, string> {
    const out: Map<string, string> = new Map<string, string>();
    const src: string = header.trim();
    if (src.length === 0 || src.startsWith('@js:') || src.startsWith('<js>')) {
      return out;
    }
    try {
      const obj = JSON.parse(src) as Record<string, string>;
      const keys: string[] = Object.keys(obj);
      for (let i = 0; i < keys.length; i++) {
        const value: string = obj[keys[i]];
        if (typeof value === 'string' && value.length > 0) {
          out.set(keys[i], value);
        }
      }
    } catch (e) {
      // header 列脏了就当没有：发请求比带一个坏头更安全
    }
    return out;
  }
}

// ═══════════════════════ 调度器 ═══════════════════════

/** RSS 刷新调度器（并发 + 失败隔离 + 增量 + 进度回调） */
export class RssRefreshScheduler {
  private fetcher: RssFetcher;
  private subscriber: RssSubscriber;
  private sem: Semaphore;
  /** sourceUrl → 增量水位（最大 pubMillis） */
  private watermarkMap: Map<string, number> = new Map<string, number>();
  /** 当前在跑的源数 */
  private activeCount: number = 0;
  /** 历史峰值（观测/断言用） */
  private peakActive: number = 0;
  /** 已完成的源数（进度百分比用） */
  private doneCount: number = 0;

  constructor(fetcher: RssFetcher, subscriber: RssSubscriber,
    concurrency: number = RSS_REFRESH_DEFAULT_CONCURRENCY) {
    this.fetcher = fetcher;
    this.subscriber = subscriber;
    this.sem = new Semaphore(RssRefreshScheduler.clampConcurrency(concurrency));
  }

  // ── 观测 / 配置 ──

  /** 并发上限 */
  getConcurrency(): number {
    return this.sem.maxPermits;
  }

  /** 改并发（运行中调用只影响后续发放，不打断已在跑的源） */
  setConcurrency(n: number): void {
    this.sem.resize(RssRefreshScheduler.clampConcurrency(n));
  }

  /** 历史最大同时刷新源数（断并发限流就靠它） */
  getPeakConcurrency(): number {
    return this.peakActive;
  }

  /** 当前在跑的源数 */
  getActiveCount(): number {
    return this.activeCount;
  }

  /** 已完成源数（本轮） */
  getDoneCount(): number {
    return this.doneCount;
  }

  /** 清零峰值（跑新一轮断言前调） */
  resetPeak(): void {
    this.peakActive = this.activeCount;
  }

  // ── 增量水位 ──

  /** 某源的增量水位（0 = 还没刷过，或全部条目都没有可用时间） */
  getLastRefreshTime(sourceUrl: string): number {
    const v = this.watermarkMap.get(sourceUrl.trim());
    return v === undefined ? 0 : v;
  }

  /** 外部灌水位（从 DB/偏好设置恢复） */
  setLastRefreshTime(sourceUrl: string, millis: number): void {
    const key: string = sourceUrl.trim();
    if (key.length === 0) {
      return;
    }
    if (millis > 0) {
      this.watermarkMap.set(key, millis);
    } else {
      this.watermarkMap.delete(key);
    }
  }

  /** 全部水位（落偏好设置时用） */
  exportWatermarks(): Map<string, number> {
    const out: Map<string, number> = new Map<string, number>();
    this.watermarkMap.forEach((v: number, k: string) => {
      out.set(k, v);
    });
    return out;
  }

  // ── 刷新 ──

  /**
   * 刷新一批源（并发 + 逐源隔离）。
   * **永不 reject**：失败只体现在 summary 里。
   * @param sources 待刷新的源（内部按 enabled 过滤，禁用的不参与也不计入 total）
   */
  async refreshAll(sources: RssSource[], options: RssRefreshOptions | null = null,
    listener: RssRefreshListener | null = null): Promise<RssRefreshSummary> {
    const opts: RssRefreshOptions = options === null ? new RssRefreshOptions() : options;
    const summary = new RssRefreshSummary();
    const startedAt: number = Date.now();
    this.doneCount = 0;

    if (opts.concurrency > 0) {
      this.setConcurrency(opts.concurrency);
    }
    const enabled: RssSource[] = [];
    for (let i = 0; i < sources.length; i++) {
      if (sources[i].enabled) {
        enabled.push(sources[i]);
      }
    }
    summary.total = enabled.length;
    if (listener !== null) {
      listener.onRefreshStart(enabled.length);
    }
    if (enabled.length === 0) {
      summary.durationMs = Date.now() - startedAt;
      if (listener !== null) {
        listener.onRefreshEnd(summary);
      }
      return summary;
    }

    const pending: Promise<RssSourceOutcome>[] = [];
    for (let i = 0; i < enabled.length; i++) {
      pending.push(this.runGuarded(enabled[i], opts, listener));
    }
    const outcomes: RssSourceOutcome[] = await Promise.all(pending);
    for (let i = 0; i < outcomes.length; i++) {
      const outcome: RssSourceOutcome = outcomes[i];
      summary.outcomes.push(outcome);
      if (outcome.ok) {
        summary.succeeded++;
      } else {
        summary.failed++;
      }
      summary.added += outcome.added;
      for (let j = 0; j < outcome.addedArticles.length; j++) {
        summary.newArticles.push(outcome.addedArticles[j]);
      }
    }
    summary.durationMs = Date.now() - startedAt;
    if (listener !== null) {
      listener.onRefreshEnd(summary);
    }
    return summary;
  }

  /** 刷新单个源（走同一套信号量与隔离逻辑） */
  async refreshSource(source: RssSource, options: RssRefreshOptions | null = null,
    listener: RssRefreshListener | null = null): Promise<RssSourceOutcome> {
    const opts: RssRefreshOptions = options === null ? new RssRefreshOptions() : options;
    this.doneCount = 0;
    if (opts.concurrency > 0) {
      this.setConcurrency(opts.concurrency);
    }
    if (listener !== null) {
      listener.onRefreshStart(1);
    }
    const outcome: RssSourceOutcome = await this.runGuarded(source, opts, listener);
    if (listener !== null) {
      const summary = new RssRefreshSummary();
      summary.total = 1;
      summary.succeeded = outcome.ok ? 1 : 0;
      summary.failed = outcome.ok ? 0 : 1;
      summary.added = outcome.added;
      summary.outcomes.push(outcome);
      listener.onRefreshEnd(summary);
    }
    return outcome;
  }

  // ── 内部：信号量 + 隔离壳 ──

  /** 拿许可 → 跑 → 归还；异常只落进 outcome，不外抛 */
  private async runGuarded(source: RssSource, opts: RssRefreshOptions,
    listener: RssRefreshListener | null): Promise<RssSourceOutcome> {
    const outcome = new RssSourceOutcome();
    outcome.sourceUrl = source.sourceUrl;
    outcome.sourceName = source.sourceName;
    await this.sem.acquire();
    this.activeCount++;
    if (this.activeCount > this.peakActive) {
      this.peakActive = this.activeCount;
    }
    const startedAt: number = Date.now();
    const token: RssRefreshToken = new RssRefreshToken();
    try {
      if (listener !== null) {
        listener.onSourceStart(source);
      }
      await this.withTimeout(this.refreshOne(source, opts, outcome, token), opts.timeoutMs);
    } catch (e) {
      // 超时/异常：作废令牌，滞后完成的 refreshOne 不得再写 ok / 推进水位
      token.valid = false;
      outcome.ok = false;
      outcome.error = '源刷新异常: ' + rssErrorText(e);
    } finally {
      this.activeCount--;
      this.doneCount++;
      this.sem.release();
      outcome.durationMs = Date.now() - startedAt;
      if (listener !== null) {
        listener.onSourceEnd(outcome);
      }
    }
    return outcome;
  }

  /** 真正干活：取 → 解析 → 增量过滤 → 去重合并 → 推进水位 */
  private async refreshOne(source: RssSource, opts: RssRefreshOptions,
    outcome: RssSourceOutcome, token: RssRefreshToken): Promise<void> {
    const sortName: string = RssRefreshScheduler.sortNameOf(source);
    const listUrl: string = RssRefreshScheduler.listUrlOf(source);
    if (listUrl.length === 0) {
      outcome.error = '源地址与分类地址都为空';
      return;
    }
    if (source.sourceUrl.trim().length === 0) {
      outcome.error = '源地址为空（无法作为文章 origin）';
      return;
    }
    const fetched: RssFetchResult = await this.fetcher.fetch(listUrl, source);
    if (!fetched.ok) {
      outcome.error = fetched.error.length > 0 ? fetched.error : `HTTP ${fetched.code}`;
      return;
    }

    const input = new RssParseInput(sortName, listUrl, fetched.body);
    input.redirectUrl = fetched.finalUrl;
    input.nowMs = opts.nowMs;
    const parsed: RssParseResult = RssParser.parse(source, input);
    outcome.parsed = parsed.items.length;
    if (parsed.items.length === 0) {
      // 分两种情况（严格区分"源暂时没内容"和"解析出问题"）：
      //   · 解析器没有 warning → 合法但为空的 feed（新博客常见）：算成功，水位不动
      //   · 解析器给了 warning → 正文空 / 规则不匹配 / 根本不是 feed：算失败，
      //     否则源规则写坏了永远不会被发现（页面上只会安静地不更新）
      if (parsed.warnings.length > 0) {
        outcome.error = '列表解析失败: ' + parsed.firstWarning();
        return;
      }
      if (!token.valid) {
        return;  // 已超时，滞后任务不得把结果翻成成功
      }
      outcome.ok = true;
      outcome.error = '';
      outcome.watermark = this.getLastRefreshTime(source.sourceUrl);
      return;
    }

    // 增量过滤：严格大于水位才算新；时间为 0 一律收
    const watermark: number = this.getLastRefreshTime(source.sourceUrl);
    let kept: RssFeedItem[] = parsed.items;
    if (opts.incremental && watermark > 0) {
      kept = [];
      for (let i = 0; i < parsed.items.length; i++) {
        const item: RssFeedItem = parsed.items[i];
        if (item.pubMillis === 0 || item.pubMillis > watermark) {
          kept.push(item);
        } else {
          outcome.filtered++;
        }
      }
    }
    if (opts.maxItemsPerSource > 0 && kept.length > opts.maxItemsPerSource) {
      kept = kept.slice(0, opts.maxItemsPerSource);
    }

    const articles: RssArticle[] = RssParser.itemsToArticles(kept, source.sourceUrl, sortName);
    const merged: RssMergeResult = this.subscriber.mergeArticles(source.sourceUrl, articles);
    outcome.added = merged.added.length;
    outcome.updated = merged.updated.length;
    outcome.addedArticles = merged.added;
    outcome.updatedArticles = merged.updated;

    if (!token.valid) {
      return;  // 已超时，滞后任务不得推进水位 / 反写 ok=true（P2）
    }
    // 推进水位：取本轮**全部**条目的最大时间（含被过滤掉的，避免水位倒退）
    let maxMillis: number = 0;
    for (let i = 0; i < parsed.items.length; i++) {
      if (parsed.items[i].pubMillis > maxMillis) {
        maxMillis = parsed.items[i].pubMillis;
      }
    }
    if (maxMillis > 0 && maxMillis > watermark) {
      this.setLastRefreshTime(source.sourceUrl, maxMillis);
    }
    outcome.watermark = this.getLastRefreshTime(source.sourceUrl);
    outcome.ok = true;
  }

  /** 单源超时（0 = 不限）。超时的源记失败，但信号量由 finally 照常归还 */
  private async withTimeout(task: Promise<void>, timeoutMs: number): Promise<void> {
    if (timeoutMs <= 0) {
      await task;
      return;
    }
    let timerId: number = -1;
    const timeout: Promise<void> = new Promise<void>((resolve: (v: void) => void,
      reject: (e: Error) => void) => {
      timerId = setTimeout(() => {
        reject(new Error(`单源刷新超时（${timeoutMs}ms）`));
      }, timeoutMs);
    });
    try {
      await Promise.race([task, timeout]);
    } finally {
      if (timerId >= 0) {
        clearTimeout(timerId);
      }
    }
  }

  // ── 内部：静态工具 ──

  /**
   * 列表页地址：`sortUrl` 优先（多分类源），否则源地址本身。
   *
   * 上游 sortUrl 是「分类名::URL」格式（如「首页::https://legado.aoaostar.com」），
   * 拆分由 UI 层做完再把纯 URL 传给 Rss.getArticles()。我们这里直接在取数层拆，
   * 否则会把「首页::https://...」整串当 URL 发出去 —— 源页面打不开就是这个原因。
   */
  static listUrlOf(source: RssSource): string {
    const raw: string = source.sortUrl.trim();
    if (raw.length === 0) {
      return source.sourceUrl.trim();
    }
    const sep: number = raw.indexOf('::');
    return sep >= 0 ? raw.substring(sep + 2).trim() : raw;
  }

  /** 分类名：sortUrl 里 `::` 前的部分；没写就用源名（上游 sortName） */
  static sortNameOf(source: RssSource): string {
    const raw: string = source.sortUrl.trim();
    const sep: number = raw.indexOf('::');
    return sep >= 0 ? raw.substring(0, sep).trim() : source.sourceName;
  }

  /** 并发收敛到 1 ~ RSS_REFRESH_MAX_CONCURRENCY */
  static clampConcurrency(n: number): number {
    if (!Number.isFinite(n)) {
      return RSS_REFRESH_DEFAULT_CONCURRENCY;
    }
    const v: number = Math.floor(n);
    if (v < 1) {
      return 1;
    }
    if (v > RSS_REFRESH_MAX_CONCURRENCY) {
      return RSS_REFRESH_MAX_CONCURRENCY;
    }
    return v;
  }

  /** 一条文章的时间（毫秒）；0 = 未知。排序/过滤都可复用 */
  static pubMillisOf(article: RssArticle, nowMs: number = 0): number {
    return RssDateParser.parseToMillis(article.pubDate, nowMs);
  }
}
