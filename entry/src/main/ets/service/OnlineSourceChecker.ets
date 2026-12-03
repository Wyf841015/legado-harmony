/**
 * 书源在线体检 —— 真发网络请求的 6 项探测。
 *
 * 和 backup/BookSourceChecker.ets 的分工：
 *   · BookSourceChecker：完全离线的静态字段体检（不联网），判「规则填得对不对」
 *   · 本文件：真发请求，判「这个源现在还能不能搜到书/抓到正文」
 *
 * 迁移自 legado CheckSourceSettingsRepository / BookSourceCheckRepository 的配置模型：
 *   timeoutSeconds / threadCount / quickMode + 6 个 check 开关。
 * 复用本工程已有的生产链（service/SourceSelfCheck.ets）：AnalyzeUrl.parse()+send() →
 * AnalyzeRule 求值，因此 @js: 规则、相对地址补全、书源并发率都与真实阅读一致。
 *
 * 6 项独立判定，缺哪段一眼看得出来（和上游口径一致）：
 *   domain    书源域名可达（GET 主页，短超时）
 *   search    searchUrl → ruleSearch.bookList 命中数
 *   discovery exploreUrl 各分类 → ruleExplore.bookList 命中数
 *   info      搜索首条 bookUrl → ruleBookInfo.name 取到书名
 *   category  发现分类规则 bookList/bookUrl/name 是否都能取到值
 *   content   目录 ruleToc.chapterList → 第一章 ruleContent.content 字数
 *
 * quickMode：search/discovery/category/domain 并发跑；关掉则严格串行。
 * info/content 有依赖链（要复用 search 的 bookUrl、detail 的 tocUrl），始终串行。
 * threadCount：按源并发上限（Semaphore），避免一次把书源站打爆。
 */

import { BookSource } from '../core/BookSource';
import { AnalyzeUrl, AnalyzeUrlParams } from '../rule/engine/AnalyzeUrl';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { injectSourceContext } from '../rule/engine/SourceContext';
import { HttpClient, HttpRequest, RequestMethod, StrResponse } from '../net/HttpClient';
import { JsonUtils } from '../utils/JsonUtils';
import { PrefsSettingsStore } from '../utils/PrefsSettingsStore';
import { Semaphore } from '../net/Semaphore';
import { SourceVariableStore } from '../rule/engine/SourceVariableStore';

/* ───────────────────────── 配置 ───────────────────────── */

/** 6 个在线检查项的 key（顺序即 UI 展示顺序） */
export const ONLINE_CHECK_KEYS: string[] = [
  'domain', 'search', 'discovery', 'info', 'category', 'content'
];

export const ONLINE_CHECK_DOMAIN: string = 'domain';
export const ONLINE_CHECK_SEARCH: string = 'search';
export const ONLINE_CHECK_DISCOVERY: string = 'discovery';
export const ONLINE_CHECK_INFO: string = 'info';
export const ONLINE_CHECK_CATEGORY: string = 'category';
export const ONLINE_CHECK_CONTENT: string = 'content';

/** 检查项中文名（可直接展示） */
export function onlineCheckLabel(key: string): string {
  switch (key) {
    case ONLINE_CHECK_DOMAIN: return '域名';
    case ONLINE_CHECK_SEARCH: return '搜索';
    case ONLINE_CHECK_DISCOVERY: return '发现';
    case ONLINE_CHECK_INFO: return '详情';
    case ONLINE_CHECK_CATEGORY: return '分类';
    case ONLINE_CHECK_CONTENT: return '正文';
    default: return key;
  }
}

const PFX: string = 'setting.source.onlineCheck.';
const KEY_TIMEOUT: string = PFX + 'timeoutSeconds';
const KEY_THREADS: string = PFX + 'threadCount';
const KEY_QUICK: string = PFX + 'quickMode';
const KEY_KEYWORD: string = PFX + 'keyword';
const KEY_LIMIT: string = PFX + 'limit';
const KEY_CHECK_DOMAIN: string = PFX + 'check.domain';
const KEY_CHECK_SEARCH: string = PFX + 'check.search';
const KEY_CHECK_DISCOVERY: string = PFX + 'check.discovery';
const KEY_CHECK_INFO: string = PFX + 'check.info';
const KEY_CHECK_CATEGORY: string = PFX + 'check.category';
const KEY_CHECK_CONTENT: string = PFX + 'check.content';
const KEY_AUTODISABLE: string = PFX + 'autoDisable';
/** 一次性迁移标记：老版本默认「只查 20 个 / 4 线程」，升级后要切成「全扫 / 8 线程」 */
const KEY_FULLSCAN_MIGRATED: string = PFX + 'fullScanMigrated';

/** 在线体检配置；默认值对齐上游（域名默认关，其余开） */
export class OnlineCheckConfig {
  /** 单个请求的超时（秒） */
  timeoutSeconds: number = 15;
  /** 同时跑的书源数（多线程全扫；上限 32） */
  threadCount: number = 8;
  /** 快速模式：独立检查项并发 */
  quickMode: boolean = true;
  /** 搜索关键词（搜索/发现链路用） */
  keyword: string = '斗破';
  /** 最多体检多少个源（0 = 全部，默认全扫） */
  limit: number = 0;

  checkDomain: boolean = false;
  checkSearch: boolean = true;
  checkDiscovery: boolean = true;
  checkInfo: boolean = true;
  checkCategory: boolean = true;
  checkContent: boolean = true;

  /**
   * 体检不通过（任一开启项失败）的书源**自动禁用**。
   * 禁用后不会出现在发现页，也不会参与搜索/换源。
   */
  autoDisable: boolean = true;

  /** 该 key 是否开启 */
  enabled(key: string): boolean {
    switch (key) {
      case ONLINE_CHECK_DOMAIN: return this.checkDomain;
      case ONLINE_CHECK_SEARCH: return this.checkSearch;
      case ONLINE_CHECK_DISCOVERY: return this.checkDiscovery;
      case ONLINE_CHECK_INFO: return this.checkInfo;
      case ONLINE_CHECK_CATEGORY: return this.checkCategory;
      case ONLINE_CHECK_CONTENT: return this.checkContent;
      default: return false;
    }
  }

  /** 是否已开启任意检查项 */
  anyEnabled(): boolean {
    for (let i = 0; i < ONLINE_CHECK_KEYS.length; i++) {
      if (this.enabled(ONLINE_CHECK_KEYS[i])) {
        return true;
      }
    }
    return false;
  }

  static load(): OnlineCheckConfig {
    const c: OnlineCheckConfig = new OnlineCheckConfig();
    const store: PrefsSettingsStore = new PrefsSettingsStore();
    c.timeoutSeconds = OnlineCheckConfig.readInt(store.readString(KEY_TIMEOUT), 15, 1, 120);
    c.threadCount = OnlineCheckConfig.readInt(store.readString(KEY_THREADS), 8, 1, 32);
    c.limit = OnlineCheckConfig.readInt(store.readString(KEY_LIMIT), 0, 0, 10000);
    // 老版本把「最多 20 个 / 4 线程」当默认值存过盘（只要跑过一次体检就会写），
    // 升级后不清掉的话用户仍是「只查 20 个」，看起来像全扫没生效。
    // 这里做一次性迁移：没迁移过 → 强制切成全扫 + 8 线程并落盘，之后用户的修改照常尊重。
    if (store.readString(KEY_FULLSCAN_MIGRATED).length === 0) {
      c.limit = 0;
      c.threadCount = 8;
      store.writeString(KEY_LIMIT, '0');
      store.writeString(KEY_THREADS, '8');
      store.writeString(KEY_FULLSCAN_MIGRATED, '1');
    }
    c.quickMode = OnlineCheckConfig.readBool(store.readString(KEY_QUICK), true);
    const kw: string = store.readString(KEY_KEYWORD);
    if (kw.length > 0) {
      c.keyword = kw;
    }
    c.checkDomain = OnlineCheckConfig.readBool(store.readString(KEY_CHECK_DOMAIN), false);
    c.checkSearch = OnlineCheckConfig.readBool(store.readString(KEY_CHECK_SEARCH), true);
    c.checkDiscovery = OnlineCheckConfig.readBool(store.readString(KEY_CHECK_DISCOVERY), true);
    c.checkInfo = OnlineCheckConfig.readBool(store.readString(KEY_CHECK_INFO), true);
    c.checkCategory = OnlineCheckConfig.readBool(store.readString(KEY_CHECK_CATEGORY), true);
    c.checkContent = OnlineCheckConfig.readBool(store.readString(KEY_CHECK_CONTENT), true);
    c.autoDisable = OnlineCheckConfig.readBool(store.readString(KEY_AUTODISABLE), true);
    return c;
  }

  save(): void {
    const store: PrefsSettingsStore = new PrefsSettingsStore();
    store.writeString(KEY_TIMEOUT, `${this.timeoutSeconds}`);
    store.writeString(KEY_THREADS, `${this.threadCount}`);
    store.writeString(KEY_LIMIT, `${this.limit}`);
    store.writeString(KEY_QUICK, this.quickMode ? '1' : '0');
    store.writeString(KEY_KEYWORD, this.keyword);
    store.writeString(KEY_CHECK_DOMAIN, this.checkDomain ? '1' : '0');
    store.writeString(KEY_CHECK_SEARCH, this.checkSearch ? '1' : '0');
    store.writeString(KEY_CHECK_DISCOVERY, this.checkDiscovery ? '1' : '0');
    store.writeString(KEY_CHECK_INFO, this.checkInfo ? '1' : '0');
    store.writeString(KEY_CHECK_CATEGORY, this.checkCategory ? '1' : '0');
    store.writeString(KEY_CHECK_CONTENT, this.checkContent ? '1' : '0');
    store.writeString(KEY_AUTODISABLE, this.autoDisable ? '1' : '0');
  }

  private static readInt(text: string, def: number, min: number, max: number): number {
    if (text.length === 0) {
      return def;
    }
    const n: number = Number(text);
    if (!Number.isFinite(n)) {
      return def;
    }
    const v: number = Math.floor(n);
    return v < min ? min : (v > max ? max : v);
  }

  private static readBool(text: string, def: boolean): boolean {
    return text.length === 0 ? def : text === '1' || text === 'true';
  }
}

/* ───────────────────────── 结果模型 ───────────────────────── */

/** 单项检查结果 */
export class OnlineCheckItem {
  key: string = '';
  /** pass / fail / skip */
  status: string = 'skip';
  detail: string = '';
  elapsedMs: number = 0;

  label(): string {
    return onlineCheckLabel(this.key);
  }
}

/** 单源结果 */
export class OnlineCheckRow {
  sourceUrl: string = '';
  sourceName: string = '';
  items: OnlineCheckItem[] = [];
  elapsedMs: number = 0;

  item(key: string): OnlineCheckItem | null {
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].key === key) {
        return this.items[i];
      }
    }
    return null;
  }

  passCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].status === 'pass') {
        n++;
      }
    }
    return n;
  }

  failCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].status === 'fail') {
        n++;
      }
    }
    return n;
  }

  /** 一行摘要（日志用，hilog 遇 \n 截断，必须单行） */
  line(index: number, total: number): string {
    let marks: string = '';
    for (let i = 0; i < this.items.length; i++) {
      const it: OnlineCheckItem = this.items[i];
      marks += it.status === 'pass' ? '✓' : (it.status === 'fail' ? '✗' : '-');
    }
    let fail: string = '';
    for (let i = 0; i < this.items.length; i++) {
      const it: OnlineCheckItem = this.items[i];
      if (it.status === 'fail' && fail.length === 0) {
        fail = ` ${onlineCheckLabel(it.key)}=${it.detail}`;
      }
    }
    return `[ONCHECK] ${index}/${total} ${marks} ${this.elapsedMs}ms ${this.sourceName}${fail}`;
  }
}

/** 整批汇总 */
export class OnlineCheckSummary {
  total: number = 0;
  rows: OnlineCheckRow[] = [];
  /** 每个检查项通过 / 失败的源数 */
  passByKey: Map<string, number> = new Map<string, number>();
  failByKey: Map<string, number> = new Map<string, number>();

  constructor(config: OnlineCheckConfig | null = null) {
    if (config !== null) {
      const keys: string[] = ONLINE_CHECK_KEYS;
      for (let i = 0; i < keys.length; i++) {
        if (config.enabled(keys[i])) {
          this.passByKey.set(keys[i], 0);
          this.failByKey.set(keys[i], 0);
        }
      }
    }
  }

  addRow(row: OnlineCheckRow): void {
    this.rows.push(row);
    for (let i = 0; i < row.items.length; i++) {
      const it: OnlineCheckItem = row.items[i];
      if (it.status === 'pass') {
        this.passByKey.set(it.key, (this.passByKey.get(it.key) ?? 0) + 1);
      } else if (it.status === 'fail') {
        this.failByKey.set(it.key, (this.failByKey.get(it.key) ?? 0) + 1);
      }
    }
  }

  line(): string {
    let parts: string = '';
    const keys: string[] = Array.from(this.passByKey.keys());
    for (let i = 0; i < keys.length; i++) {
      const key: string = keys[i];
      const pass: number = this.passByKey.get(key) ?? 0;
      const fail: number = this.failByKey.get(key) ?? 0;
      if (parts.length > 0) {
        parts += ' ';
      }
      parts += `${onlineCheckLabel(key)}${pass}/${this.total}(${fail}失败)`;
    }
    return `[ONCHECK] === 汇总 total=${this.total} ${parts} ===`;
  }
}

/* ───────────────────────── 内部上下文 ───────────────────────── */

/** 一条源在多个检查项之间共享的链路中间结果（避免重复请求） */
interface ChainContext {
  searched: boolean;
  searchBody: string;
  firstBookUrl: string;
  detailDone: boolean;
  detailBody: string;
  tocUrl: string;
  /** 搜索阶段取到的 rule，供详情/目录复用解析上下文 */
  searchRule: AnalyzeRule | null;
}

/* ───────────────────────── 执行器 ───────────────────────── */

export class OnlineSourceChecker {
  private static cancelled: boolean = false;

  /** 取消正在跑的体检（当前源跑完、下一个源开始前生效） */
  static cancel(): void {
    OnlineSourceChecker.cancelled = true;
  }

  static resetCancel(): void {
    OnlineSourceChecker.cancelled = false;
  }

  static isCancelled(): boolean {
    return OnlineSourceChecker.cancelled;
  }

  /**
   * 批量在线体检。
   * @param sources   待检书源
   * @param config    配置
   * @param onProgress 每完成一个源回调（done, total, row），可空
   */
  static async check(sources: BookSource[], config: OnlineCheckConfig,
    onProgress: ((done: number, total: number, row: OnlineCheckRow) => void) | null = null
  ): Promise<OnlineCheckSummary> {
    OnlineSourceChecker.cancelled = false;
    const summary: OnlineCheckSummary = new OnlineCheckSummary(config);
    if (!config.anyEnabled()) {
      return summary;
    }
    const take: number = config.limit > 0 && config.limit < sources.length
      ? config.limit : sources.length;
    summary.total = take;
    const sem: Semaphore = new Semaphore(config.threadCount);
    const jobs: Array<Promise<void>> = [];
    let finished: number = 0;
    for (let i = 0; i < take; i++) {
      const idx: number = i;
      // 每跑完一个源就**让出一次事件循环**。
      // CssSelector / JsonPath 的求值是同步 CPU 密集的，几千个源连着解析会把
      // ArkTS 主线程占满：UI 不刷新、取消点不动，系统还会判应用无响应直接杀掉。
      // 让出一次只需要 0ms 定时器，代价可忽略，但能把主线程还给 UI。
      jobs.push((async (): Promise<void> => {
        await sem.withPermit<void>(async (): Promise<void> => {
          if (OnlineSourceChecker.cancelled) {
            return;
          }
          // ① 单个源出任何问题都只能产出一行失败结果，**绝不能让 job reject**。
          //    Promise.all 会因第一个 reject 提前结束，此时其余 job 仍在跑；
          //    它们的 rejection 没有人接 → 变成 unhandled rejection → 进程直接退出。
          let row: OnlineCheckRow;
          try {
            row = await OnlineSourceChecker.checkOne(sources[idx], config);
          } catch (raw) {
            row = OnlineSourceChecker.errorRow(sources[idx], raw);
          }
          summary.addRow(row);
          // 多线程下完成顺序 ≠ 下标顺序，进度用「已完成数」而不是 idx+1
          finished++;
          // ② UI 回调（改 @Observed 状态）同样可能抛，不能让它把扫描带崩
          if (onProgress !== null) {
            try {
              onProgress(finished, take, row);
            } catch (uiRaw) {
              // 忽略：进度展示失败不影响体检本身
            }
          }
        });
        await OnlineSourceChecker.yieldToUi();
      })());
    }
    await Promise.all(jobs);
    return summary;
  }

  /**
   * 让出一次事件循环（0ms 定时器）。
   *
   * 为什么需要：单个源的 HTML 解析是**同步**的，8 个源并发只是 I/O 并发，
   * 解析仍然全在 ArkTS 主线程上排。全扫几千个源等于主线程连续忙几十秒 ——
   * 界面卡死、取消按钮点不动，系统会判定应用无响应并杀掉进程。
   * 每完成一个源让出一次，把主线程还给 UI 与取消信号。
   */
  private static yieldToUi(): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, 0);
    });
  }

  /** checkOne 整个抛异常时兜底出来的结果行（所有开启项记失败） */
  static errorRow(source: BookSource, raw: ESObject): OnlineCheckRow {
    const row: OnlineCheckRow = new OnlineCheckRow();
    row.sourceUrl = source.bookSourceUrl;
    row.sourceName = source.bookSourceName;
    SourceVariableStore.drop(source.bookSourceUrl);
    const reason: string = OnlineSourceChecker.cut(OnlineSourceChecker.reasonOf(raw), 60);
    for (let i = 0; i < ONLINE_CHECK_KEYS.length; i++) {
      const item: OnlineCheckItem = OnlineSourceChecker.begin(ONLINE_CHECK_KEYS[i]);
      row.items.push(OnlineSourceChecker.fail(item, reason.length > 0 ? reason : '体检异常'));
    }
    return row;
  }

  /**
   * 一行是否判为「不可用」。
   *
   * 口径：**任一已开启的检查项失败**即不可用（skip 不算失败 —— 关掉的项不该拖累判定）。
   * 之所以不在 checkOne 里直接标，是因为「禁用」是调用方的决定：
   * 离线静态体检（backup/BookSourceChecker）也要复用同一个判定口径。
   */
  static rowUnavailable(row: OnlineCheckRow): boolean {
    for (let i = 0; i < row.items.length; i++) {
      if (row.items[i].status === 'fail') {
        return true;
      }
    }
    return false;
  }

  /** 整批里所有不可用书源的 url（顺序同 rows） */
  static unavailableUrls(summary: OnlineCheckSummary): string[] {
    const out: string[] = [];
    for (let i = 0; i < summary.rows.length; i++) {
      const row: OnlineCheckRow = summary.rows[i];
      if (OnlineSourceChecker.rowUnavailable(row) && row.sourceUrl.length > 0) {
        out.push(row.sourceUrl);
      }
    }
    return out;
  }

  /** 单源 6 项检查 */
  static async checkOne(source: BookSource, config: OnlineCheckConfig): Promise<OnlineCheckRow> {
    const row: OnlineCheckRow = new OnlineCheckRow();
    row.sourceUrl = source.bookSourceUrl;
    row.sourceName = source.bookSourceName;
    const t0: number = Date.now();
    const ctx: ChainContext = {
      searched: false, searchBody: '', firstBookUrl: '',
      detailDone: false, detailBody: '', tocUrl: '', searchRule: null
    };

    // 阶段一：互相独立的 4 项；quickMode 并发，否则严格串行
    const stage1: Array<() => Promise<OnlineCheckItem>> = [];
    if (config.checkDomain) {
      stage1.push((): Promise<OnlineCheckItem> => OnlineSourceChecker.checkDomain(source, config));
    }
    if (config.checkSearch) {
      stage1.push((): Promise<OnlineCheckItem> => OnlineSourceChecker.checkSearch(source, config, ctx));
    }
    if (config.checkDiscovery) {
      stage1.push((): Promise<OnlineCheckItem> => OnlineSourceChecker.checkDiscovery(source, config));
    }
    if (config.checkCategory) {
      stage1.push((): Promise<OnlineCheckItem> => OnlineSourceChecker.checkCategory(source, config));
    }
    if (config.quickMode) {
      const started: Array<Promise<OnlineCheckItem>> = [];
      for (let i = 0; i < stage1.length; i++) {
        started.push(stage1[i]());
      }
      const results: OnlineCheckItem[] = await Promise.all(started);
      for (let i = 0; i < results.length; i++) {
        row.items.push(results[i]);
      }
    } else {
      for (let i = 0; i < stage1.length; i++) {
        row.items.push(await stage1[i]());
      }
    }

    // 阶段二：依赖链，始终串行
    if (config.checkInfo) {
      row.items.push(await OnlineSourceChecker.checkInfo(source, config, ctx));
    }
    if (config.checkContent) {
      row.items.push(await OnlineSourceChecker.checkContent(source, config, ctx));
    }
    row.elapsedMs = Date.now() - t0;
    // 体检是一次性的：把这条书源留下的共享变量丢掉，避免全扫几千源时累积
    SourceVariableStore.drop(source.bookSourceUrl);
    return row;
  }

  /* ── 6 项检查 ── */

  /** ① 域名可达 */
  private static async checkDomain(source: BookSource, config: OnlineCheckConfig): Promise<OnlineCheckItem> {
    const item: OnlineCheckItem = OnlineSourceChecker.begin(ONLINE_CHECK_DOMAIN);
    const url: string = source.bookSourceUrl.trim();
    if (url.length === 0) {
      return OnlineSourceChecker.fail(item, '书源地址为空');
    }
    const t: number = config.timeoutSeconds * 1000;
    try {
      const req: HttpRequest = new HttpRequest(url)
        .setMethod(RequestMethod.GET)
        .setTimeout(t, t)
        .setRetry(0)
        .setLimiterKey(source.bookSourceUrl)
        .setConcurrentRate(source.concurrentRate);
      const resp: StrResponse = await HttpClient.request(req);
      if (!resp.ok) {
        return OnlineSourceChecker.fail(item, `HTTP ${resp.code}`);
      }
      return OnlineSourceChecker.pass(item, `${resp.body.length}B`);
    } catch (raw) {
      return OnlineSourceChecker.fail(item, OnlineSourceChecker.reasonOf(raw));
    }
  }

  /** ② 搜索：bookList 命中数 */
  private static async checkSearch(source: BookSource, config: OnlineCheckConfig,
    ctx: ChainContext): Promise<OnlineCheckItem> {
    const item: OnlineCheckItem = OnlineSourceChecker.begin(ONLINE_CHECK_SEARCH);
    if (source.searchUrl.trim().length === 0) {
      return OnlineSourceChecker.fail(item, '没有 searchUrl');
    }
    try {
      await OnlineSourceChecker.ensureSearch(source, config, ctx);
      if (ctx.searchBody.length === 0) {
        return OnlineSourceChecker.fail(item, '搜索请求失败');
      }
      if (ctx.searchRule === null) {
        return OnlineSourceChecker.fail(item, '搜索解析上下文缺失');
      }
      const listRule: string = source.ruleSearch.bookList.trim();
      if (listRule.length === 0) {
        return OnlineSourceChecker.fail(item, '没有 bookList 规则');
      }
      const items: ESObject[] = ctx.searchRule.getElements(listRule);
      if (items.length === 0) {
        return OnlineSourceChecker.fail(item, `bookList 命中 0 条 (${ctx.searchBody.length}B)`);
      }
      return OnlineSourceChecker.pass(item, `${items.length} 条`);
    } catch (raw) {
      return OnlineSourceChecker.fail(item, OnlineSourceChecker.reasonOf(raw));
    }
  }

  /** ③ 发现：exploreUrl 各分类 bookList 命中数 */
  private static async checkDiscovery(source: BookSource, config: OnlineCheckConfig): Promise<OnlineCheckItem> {
    const item: OnlineCheckItem = OnlineSourceChecker.begin(ONLINE_CHECK_DISCOVERY);
    if (source.exploreUrl.trim().length === 0) {
      return OnlineSourceChecker.fail(item, '没有 exploreUrl');
    }
    const kinds: ESObject[] | null = JsonUtils.parseArray(source.exploreUrl);
    if (kinds === null || kinds.length === 0) {
      return OnlineSourceChecker.fail(item, 'exploreUrl 不是合法 JSON 数组');
    }
    const t: number = config.timeoutSeconds * 1000;
    let totalHits: number = 0;
    let okKinds: number = 0;
    const listRule: string = source.ruleExplore.bookList.trim();
    try {
      for (let i = 0; i < kinds.length; i++) {
        const kindUrl: string = JsonUtils.getString(kinds[i] as Record<string, ESObject>, 'url', '');
        if (kindUrl.length === 0) {
          continue;
        }
        const params: AnalyzeUrlParams = {
          key: config.keyword, page: 1, baseUrl: source.bookSourceUrl,
          connectTimeout: t, readTimeout: t,
          limiterKey: source.bookSourceUrl, concurrentRate: source.concurrentRate
        };
        params.jsEvaluator = SHARED_JS_EVALUATOR;
        const au: AnalyzeUrl = new AnalyzeUrl(kindUrl, params);
        au.parse();
        const resp: StrResponse = await au.send();
        if (!resp.ok) {
          continue;
        }
        const ar: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
        ar.setRuleName(source.bookSourceName);
        injectSourceContext(ar, source);
        ar.setContent(resp.body, resp.finalUrl.length > 0 ? resp.finalUrl : source.bookSourceUrl);
        if (listRule.length === 0) {
          okKinds++;
          continue;
        }
        const hits: ESObject[] = ar.getElements(listRule);
        totalHits += hits.length;
        if (hits.length > 0) {
          okKinds++;
        }
      }
      if (okKinds === 0) {
        return OnlineSourceChecker.fail(item, `${kinds.length} 个分类全部无结果`);
      }
      return OnlineSourceChecker.pass(item, `${okKinds}/${kinds.length} 分类, ${totalHits} 条`);
    } catch (raw) {
      return OnlineSourceChecker.fail(item, OnlineSourceChecker.reasonOf(raw));
    }
  }

  /** ④ 详情：书名规则取到值 */
  private static async checkInfo(source: BookSource, config: OnlineCheckConfig,
    ctx: ChainContext): Promise<OnlineCheckItem> {
    const item: OnlineCheckItem = OnlineSourceChecker.begin(ONLINE_CHECK_INFO);
    try {
      await OnlineSourceChecker.ensureDetail(source, config, ctx);
      if (ctx.detailBody.length === 0) {
        return OnlineSourceChecker.fail(item, '详情请求失败');
      }
      const ar: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      ar.setRuleName(source.bookSourceName);
      injectSourceContext(ar, source);
      ar.setContent(ctx.detailBody, ctx.tocUrl.length > 0 ? ctx.tocUrl : ctx.firstBookUrl);
      const name: string = ar.getString(source.ruleBookInfo.name).trim();
      if (name.length === 0) {
        return OnlineSourceChecker.fail(item, '书名规则没取到值');
      }
      return OnlineSourceChecker.pass(item, name);
    } catch (raw) {
      return OnlineSourceChecker.fail(item, OnlineSourceChecker.reasonOf(raw));
    }
  }

  /** ⑤ 分类规则：发现首分类的 bookList/bookUrl/name 是否都能取到 */
  private static async checkCategory(source: BookSource, config: OnlineCheckConfig): Promise<OnlineCheckItem> {
    const item: OnlineCheckItem = OnlineSourceChecker.begin(ONLINE_CHECK_CATEGORY);
    if (source.exploreUrl.trim().length === 0) {
      return OnlineSourceChecker.fail(item, '没有 exploreUrl');
    }
    const kinds: ESObject[] | null = JsonUtils.parseArray(source.exploreUrl);
    if (kinds === null || kinds.length === 0) {
      return OnlineSourceChecker.fail(item, 'exploreUrl 不是合法 JSON 数组');
    }
    const kindUrl: string = JsonUtils.getString(kinds[0] as Record<string, ESObject>, 'url', '');
    if (kindUrl.length === 0) {
      return OnlineSourceChecker.fail(item, '首个分类没有 url');
    }
    const t: number = config.timeoutSeconds * 1000;
    try {
      const params: AnalyzeUrlParams = {
        key: config.keyword, page: 1, baseUrl: source.bookSourceUrl,
        connectTimeout: t, readTimeout: t,
        limiterKey: source.bookSourceUrl, concurrentRate: source.concurrentRate
      };
      params.jsEvaluator = SHARED_JS_EVALUATOR;
      const au: AnalyzeUrl = new AnalyzeUrl(kindUrl, params);
      au.parse();
      const resp: StrResponse = await au.send();
      if (!resp.ok) {
        return OnlineSourceChecker.fail(item, `HTTP ${resp.code}`);
      }
      const ar: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      ar.setRuleName(source.bookSourceName);
      injectSourceContext(ar, source);
      ar.setContent(resp.body, resp.finalUrl.length > 0 ? resp.finalUrl : source.bookSourceUrl);
      const listRule: string = source.ruleExplore.bookList.trim();
      if (listRule.length === 0) {
        return OnlineSourceChecker.fail(item, '没有 ruleExplore.bookList');
      }
      const items: ESObject[] = ar.getElements(listRule);
      if (items.length === 0) {
        return OnlineSourceChecker.fail(item, 'bookList 命中 0 条');
      }
      const missing: string[] = [];
      if (source.ruleExplore.bookUrl.trim().length === 0) {
        missing.push('bookUrl');
      }
      if (source.ruleExplore.name.trim().length === 0) {
        missing.push('name');
      }
      if (missing.length > 0) {
        return OnlineSourceChecker.fail(item, `缺少 ${missing.join('/')}`);
      }
      const firstUrl: string = ar.getString(source.ruleExplore.bookUrl, items[0]).trim();
      if (firstUrl.length === 0) {
        return OnlineSourceChecker.fail(item, 'bookUrl 取到空值');
      }
      return OnlineSourceChecker.pass(item, `${items.length} 条`);
    } catch (raw) {
      return OnlineSourceChecker.fail(item, OnlineSourceChecker.reasonOf(raw));
    }
  }

  /** ⑥ 正文：目录首章 → content 字数 */
  private static async checkContent(source: BookSource, config: OnlineCheckConfig,
    ctx: ChainContext): Promise<OnlineCheckItem> {
    const item: OnlineCheckItem = OnlineSourceChecker.begin(ONLINE_CHECK_CONTENT);
    const t: number = config.timeoutSeconds * 1000;
    try {
      await OnlineSourceChecker.ensureDetail(source, config, ctx);
      if (ctx.tocUrl.length === 0) {
        return OnlineSourceChecker.fail(item, '目录地址为空');
      }
      const tocParams: AnalyzeUrlParams = {
        key: config.keyword, page: 1, baseUrl: ctx.tocUrl,
        connectTimeout: t, readTimeout: t,
        limiterKey: source.bookSourceUrl, concurrentRate: source.concurrentRate
      };
      tocParams.jsEvaluator = SHARED_JS_EVALUATOR;
      const tocAu: AnalyzeUrl = new AnalyzeUrl(ctx.tocUrl, tocParams);
      tocAu.parse();
      const tocResp: StrResponse = await tocAu.send();
      if (!tocResp.ok) {
        return OnlineSourceChecker.fail(item, `目录 HTTP ${tocResp.code}`);
      }
      const tar: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      tar.setRuleName(source.bookSourceName);
      injectSourceContext(tar, source);
      tar.setContent(tocResp.body, tocResp.finalUrl.length > 0 ? tocResp.finalUrl : ctx.tocUrl);
      const chapters: ESObject[] = tar.getElements(source.ruleToc.chapterList);
      if (chapters.length === 0) {
        return OnlineSourceChecker.fail(item, 'chapterList 命中 0 章');
      }
      const rawChapter: string = tar.getString(source.ruleToc.chapterUrl, chapters[0]).trim();
      const chapterUrl: string = rawChapter.length > 0 ? tar.getAbsoluteUrl(rawChapter) : '';
      if (chapterUrl.length === 0) {
        return OnlineSourceChecker.fail(item, '首章地址为空');
      }
      const cParams: AnalyzeUrlParams = {
        key: config.keyword, page: 1, baseUrl: chapterUrl,
        connectTimeout: t, readTimeout: t,
        limiterKey: source.bookSourceUrl, concurrentRate: source.concurrentRate
      };
      cParams.jsEvaluator = SHARED_JS_EVALUATOR;
      const cau: AnalyzeUrl = new AnalyzeUrl(chapterUrl, cParams);
      cau.parse();
      const cResp: StrResponse = await cau.send();
      if (!cResp.ok) {
        return OnlineSourceChecker.fail(item, `正文 HTTP ${cResp.code}`);
      }
      const car: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      car.setRuleName(source.bookSourceName);
      injectSourceContext(car, source);
      car.setContent(cResp.body, cResp.finalUrl.length > 0 ? cResp.finalUrl : chapterUrl);
      const text: string = car.getString(source.ruleContent.content).trim();
      if (text.length === 0) {
        return OnlineSourceChecker.fail(item, 'content 取到空文本');
      }
      return OnlineSourceChecker.pass(item, `${text.length} 字 / ${chapters.length} 章`);
    } catch (raw) {
      return OnlineSourceChecker.fail(item, OnlineSourceChecker.reasonOf(raw));
    }
  }

  /* ── 链路复用（按需请求一次，结果缓存到 ctx） ── */

  /** 跑搜索请求，缓存响应体与首条 bookUrl */
  private static async ensureSearch(source: BookSource, config: OnlineCheckConfig,
    ctx: ChainContext): Promise<void> {
    if (ctx.searched) {
      return;
    }
    ctx.searched = true;
    const t: number = config.timeoutSeconds * 1000;
    const params: AnalyzeUrlParams = {
      key: config.keyword, page: 1, baseUrl: source.bookSourceUrl,
      connectTimeout: t, readTimeout: t,
      limiterKey: source.bookSourceUrl, concurrentRate: source.concurrentRate
    };
    params.jsEvaluator = SHARED_JS_EVALUATOR;
    const au: AnalyzeUrl = new AnalyzeUrl(source.searchUrl, params);
    au.parse();
    const resp: StrResponse = await au.send();
    if (!resp.ok) {
      return;
    }
    ctx.searchBody = resp.body;
    const ar: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
    ar.setRuleName(source.bookSourceName);
    injectSourceContext(ar, source);
    ar.setContent(resp.body, resp.finalUrl.length > 0 ? resp.finalUrl : source.bookSourceUrl);
    ctx.searchRule = ar;
    const listRule: string = source.ruleSearch.bookList.trim();
    if (listRule.length === 0) {
      return;
    }
    const items: ESObject[] = ar.getElements(listRule);
    if (items.length === 0) {
      return;
    }
    const rawUrl: string = ar.getString(source.ruleSearch.bookUrl, items[0]).trim();
    ctx.firstBookUrl = rawUrl.length > 0 ? ar.getAbsoluteUrl(rawUrl) : '';
  }

  /** 跑详情请求，缓存正文与目录地址 */
  private static async ensureDetail(source: BookSource, config: OnlineCheckConfig,
    ctx: ChainContext): Promise<void> {
    if (ctx.detailDone) {
      return;
    }
    ctx.detailDone = true;
    await OnlineSourceChecker.ensureSearch(source, config, ctx);
    if (ctx.firstBookUrl.length === 0) {
      return;
    }
    const t: number = config.timeoutSeconds * 1000;
    const params: AnalyzeUrlParams = {
      key: config.keyword, page: 1, baseUrl: ctx.firstBookUrl,
      connectTimeout: t, readTimeout: t,
      limiterKey: source.bookSourceUrl, concurrentRate: source.concurrentRate
    };
    params.jsEvaluator = SHARED_JS_EVALUATOR;
    const au: AnalyzeUrl = new AnalyzeUrl(ctx.firstBookUrl, params);
    au.parse();
    const resp: StrResponse = await au.send();
    if (!resp.ok) {
      return;
    }
    ctx.detailBody = resp.body;
    const ar: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
    ar.setRuleName(source.bookSourceName);
    injectSourceContext(ar, source);
    ar.setContent(resp.body, resp.finalUrl.length > 0 ? resp.finalUrl : ctx.firstBookUrl);
    const tocRule: string = source.ruleBookInfo.tocUrl.trim();
    if (tocRule.length > 0) {
      const rawToc: string = ar.getStringAsUrl(tocRule);
      ctx.tocUrl = rawToc.length > 0 ? rawToc : ctx.firstBookUrl;
    } else {
      ctx.tocUrl = resp.finalUrl.length > 0 ? resp.finalUrl : ctx.firstBookUrl;
    }
  }

  /* ── 小工具 ── */

  private static begin(key: string): OnlineCheckItem {
    const item: OnlineCheckItem = new OnlineCheckItem();
    item.key = key;
    item.status = 'skip';
    return item;
  }

  private static pass(item: OnlineCheckItem, detail: string): OnlineCheckItem {
    item.status = 'pass';
    item.detail = OnlineSourceChecker.cut(detail, 80);
    return item;
  }

  private static fail(item: OnlineCheckItem, detail: string): OnlineCheckItem {
    item.status = 'fail';
    item.detail = OnlineSourceChecker.cut(detail, 80);
    return item;
  }

  private static cut(text: string, max: number): string {
    const t: string = text === null || text === undefined
      ? '' : text.replace(/[\r\n]+/g, ' ').trim();
    return t.length > max ? t.substring(0, max) + '…' : t;
  }

  private static reasonOf(raw: ESObject): string {
    if (raw instanceof Error) {
      return raw.message;
    }
    return String(raw);
  }
}
