/**
 * 发现结果页 ViewModel —— 「点进某个书源 → 看它发现的</br>书」。
 *
 * 迁移来源（本地参考 /vol2/1000/legado-ref）：
 *   · model/webBook/WebBook.exploreBookSuspend()：AnalyzeUrl(url, page, baseUrl=书源地址) → 请求
 *   · model/webBook/BookList.analyzeBookList(isSearch = false)：
 *       bookList 规则取 exploreRule，**为空时回退 searchRule**（上游行为，很多源就是复用搜索规则）
 *   · rule/ExploreRule.kt 的字段表（name / author / kind / intro / lastChapter / updateTime /
 *     bookUrl / coverUrl / wordCount）
 *
 * 与 Kotlin 侧的差异：
 *   · 不做 `saveSearchBooks()`（上游把发现结果塞进 searchBook 表）；本工程发现结果只在本页展示，
 *     加书架走详情页，避免引入一张只写不读的缓存表。
 *   · 不做 loginCheckJs / checkRedirect（依赖 WebView 与登录态存储），失败时如实报错。
 *   · `{{page}}` 由 rule/engine/AnalyzeUrl 统一替换（SearchRequest.page 直接传页码）。
 */
import { BookSource, ExploreRule } from '../core/BookSource';
import { SearchBook } from '../core/SearchBook';
import { AnalyzeRule, JsBridgeLike } from '../rule/engine/AnalyzeRule';
import { injectSourceContext } from '../rule/engine/SourceContext';
import { JsObjects } from '../rule/js/JsObjects';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import {
  SearchRequest, SearchResponse, SearchFetcher, AnalyzeUrlFetcher,
  bookTypeOfSourceType
} from './SearchViewModel';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { ExploreViewModel, ExploreKindRow, ExploreKindStatus } from './ExploreViewModel';
import { DbProvider } from '../data/db/DbProvider';
import { relationalStore } from '@kit.ArkData';
import { DEFAULT_USER_AGENT } from '../net/HttpClient';
import { StringUtils } from '../utils/StringUtils';

/** 单页最多拉多少页（防「永远有下一页」的源把内存吃光） */
const EXPLORE_MAX_PAGE: number = 50;

/** 列表项：书籍 + 是否在书架里（留位，当前恒 false，详情页负责判定） */
export class ExploreBookRow {
  book: SearchBook;
  /** 展示用：来源徽标 */
  originName: string = '';

  constructor(book: SearchBook, originName: string) {
    this.book = book;
    this.originName = originName;
  }
}

/** 页面状态 */
export enum ExploreBooksStatus {
  /** 还没开始 */
  IDLE = 0,
  /** 首屏加载中 */
  LOADING = 1,
  /** 有数据 */
  READY = 2,
  /** 空列表 */
  EMPTY = 3,
  /** 失败（error 有文案） */
  FAILED = 4,
}

export class ExploreBooksViewModel {
  /** 当前书源 */
  sourceUrl: string = '';
  sourceName: string = '';
  /** 当前分类（空串 = 该源整体 exploreUrl） */
  kindUrl: string = '';
  kindName: string = '';
  /** 状态 */
  status: ExploreBooksStatus = ExploreBooksStatus.IDLE;
  /** 列表 */
  rows: ExploreBookRow[] = [];
  /** 当前页码（已加载到的页） */
  page: number = 0;
  /** 是否还能加载更多 */
  hasMore: boolean = true;
  /** 正在加载更多 */
  loadingMore: boolean = false;
  /** 失败文案 */
  error: string = '';
  /** 该源的分类（静态 JSON 形态；JS 形态为空并给状态） */
  kinds: ExploreKindRow[] = [];
  /** 分类解析状态（给 UI 决定要不要提示「需 JS 引擎」） */
  kindStatus: ExploreKindStatus = ExploreKindStatus.NONE;

  private source: BookSource | null = null;
  private jsBridge: JsBridgeLike | null = SHARED_JS_EVALUATOR;
  private fetcher: SearchFetcher = new AnalyzeUrlFetcher();
  /** 轮次号：并发/重进时丢弃过期结果 */
  private runId: number = 0;

  /** 注入 JS 求值器（不注入则规则里的 JS 段跳过并记 warning） */
  setJsBridge(bridge: JsBridgeLike | null): void {
    this.jsBridge = bridge;
    this.fetcher = new AnalyzeUrlFetcher(null);
  }

  /** 当前要请求的规则地址 */
  /**
   * 分类地址里有没有页码占位（{{page}} / JS / <...> 等）。
   * 对齐上游 String.supportsParamPagination()：没有占位才需要 pageParam 兜底。
   */
  private supportsParamPagination(url: string): boolean {
    if (url.trim().length === 0) {
      return false;
    }
    if (url.indexOf('{{') >= 0 || url.indexOf('}}') >= 0) {
      return false;
    }
    if (url.indexOf('<') >= 0 || url.startsWith('@js') || url.toLowerCase().startsWith('js:')) {
      return false;
    }
    return true;
  }

  /**
   * 给没有页码占位的分类地址补上页码查询参数。
   *
   * 上游 ExploreRule.pageParam 的语义：分类 URL 不含 {{page}} 时，
   * 用它作为查询参数名（缺省 "page"）追加 &page=N。没有这一步，
   * 这类源的「加载更多」永远在请求第 1 页 —— 翻页点了没反应。
   * 已带 #fragment 的要把 fragment 挪到最后，否则参数会拼进锚点里。
   */
  private withPageParam(url: string, page: number, param: string): string {
    if (page <= 1 || !this.supportsParamPagination(url)) {
      return url;
    }
    const hashIndex: number = url.indexOf('#');
    const base: string = hashIndex >= 0 ? url.substring(0, hashIndex) : url;
    const fragment: string = hashIndex >= 0 ? url.substring(hashIndex) : '';
    const re: RegExp = new RegExp('([?&])' + param + '=\\d+');
    let withPage: string = base;
    if (re.test(base)) {
      withPage = base.replace(re, (m: string, sep: string): string => `${sep}${param}=${page}`);
    } else {
      withPage = base + (base.indexOf('?') >= 0 ? '&' : '?') + `${param}=${page}`;
    }
    return withPage + fragment;
  }

  private ruleUrl(page: number): string {
    const raw: string = this.kindUrl.length > 0
      ? this.kindUrl
      : (this.source !== null ? this.source.exploreUrl : '');
    // pageParam 缺省为 "page"
    let param: string = 'page';
    if (this.source !== null) {
      const configured: string = this.source.ruleExplore.pageParam.trim();
      if (configured.length > 0) {
        param = configured;
      }
    }
    return this.withPageParam(raw, page, param);
  }

  /** 打开（首屏） */
  async open(sourceUrl: string, sourceName: string, kindUrl: string, kindName: string): Promise<void> {
    this.runId = this.runId + 1;
    const run: number = this.runId;
    this.sourceUrl = sourceUrl;
    this.sourceName = sourceName;
    this.kindUrl = kindUrl;
    this.kindName = kindName;
    this.rows = [];
    this.page = 0;
    this.hasMore = true;
    this.error = '';
    this.loadingMore = false;
    this.status = ExploreBooksStatus.LOADING;

    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: BookSourceDao = new BookSourceDao(store);
      this.source = await dao.getBookSource(sourceUrl);
    } catch (raw) {
      this.source = null;
    }
    if (run !== this.runId) {
      return;
    }
    if (this.source === null) {
      this.status = ExploreBooksStatus.FAILED;
      this.error = '书源不存在或已被删除';
      return;
    }
    // 解析该源的分类（静态 JSON 形态），并给 UI 用
    try {
      const parsed = new ExploreViewModel(null).parseKinds(this.source.exploreUrl);
      this.kinds = parsed.kinds;
      this.kindStatus = parsed.status;
    } catch (raw) {
      this.kinds = [];
      this.kindStatus = ExploreKindStatus.UNKNOWN;
    }
    if (run !== this.runId) {
      return;
    }
    // 没指定分类时自动落到第一个分类（等价上游「进入发现页默认选中首项」）
    if (this.kindUrl.trim().length === 0 && this.kinds.length > 0) {
      this.kindUrl = this.kinds[0].url;
      this.kindName = this.kinds[0].name;
    }
    // 分类规则本身是 JS：本工程没有 JS 引擎侧的 exploreKinds 求值，如实说明而不是去请求一段 JS 文本
    if (this.kinds.length === 0 && this.kindStatus === ExploreKindStatus.JS_REQUIRED) {
      this.status = ExploreBooksStatus.FAILED;
      this.error = '该源的发现分类由 JS 规则生成（本工程暂未移植 JS 求值），无法列出分类';
      return;
    }
    const rawUrl: string = this.kindUrl.length > 0
      ? this.kindUrl
      : (this.source !== null ? this.source.exploreUrl : '');
    if (rawUrl.trim().length === 0) {
      this.status = ExploreBooksStatus.FAILED;
      this.error = '该源未配置发现规则（exploreUrl 为空）';
      return;
    }
    await this.loadNext(run);
  }

  /** 加载下一页（追加） */
  async loadMore(): Promise<void> {
    if (!this.hasMore || this.loadingMore || this.status === ExploreBooksStatus.LOADING) {
      return;
    }
    if (this.page >= EXPLORE_MAX_PAGE) {
      this.hasMore = false;
      return;
    }
    this.loadingMore = true;
    const run: number = this.runId;
    await this.loadNext(run);
    if (run === this.runId) {
      this.loadingMore = false;
    }
  }

  /** 失败后重试当前页 */
  async retry(): Promise<void> {
    this.status = ExploreBooksStatus.LOADING;
    this.error = '';
    this.hasMore = true;
    const run: number = this.runId;
    await this.loadNext(run);
  }

  /** 拉第 page+1 页 */
  private async loadNext(run: number): Promise<void> {
    const source: BookSource | null = this.source;
    if (source === null) {
      return;
    }
    const nextPage: number = this.page + 1;
    const request: SearchRequest = this.buildRequest(source, nextPage);
    let resp: SearchResponse;
    try {
      resp = await this.fetcher.fetch(request);
    } catch (raw) {
      if (run === this.runId) {
        this.status = ExploreBooksStatus.FAILED;
        this.error = '请求异常：' + describe(raw);
      }
      return;
    }
    if (run !== this.runId) {
      return;
    }
    if (!resp.ok) {
      this.status = ExploreBooksStatus.FAILED;
      this.error = resp.error.length > 0 ? resp.error : '请求失败';
      return;
    }
    if (resp.body.trim().length === 0) {
      this.status = ExploreBooksStatus.FAILED;
      this.error = '响应为空';
      return;
    }
    let books: SearchBook[] = [];
    try {
      books = this.parse(source, resp);
    } catch (raw) {
      this.status = ExploreBooksStatus.FAILED;
      this.error = '解析失败：' + describe(raw);
      return;
    }
    this.page = nextPage;
    if (books.length === 0) {
      // 没有更多了（上游同样以「本页为空」作为结束条件）
      this.hasMore = false;
      if (this.rows.length === 0) {
        this.status = ExploreBooksStatus.EMPTY;
      } else {
        this.status = ExploreBooksStatus.READY;
      }
      return;
    }
    const added: ExploreBookRow[] = [];
    for (let i = 0; i < books.length; i++) {
      added.push(new ExploreBookRow(books[i], source.bookSourceName));
    }
    this.rows = this.rows.concat(added);
    this.status = ExploreBooksStatus.READY;
    this.error = '';
  }

  /** 组装请求（规则地址 + 源级请求头/变量） */
  private buildRequest(source: BookSource, page: number): SearchRequest {
    return ExploreBooksViewModel.buildExploreRequest(source, this.ruleUrl(page), page);
  }

  /**
   * 按**任意地址**组一个发现请求（不依赖本 VM 的 kindUrl/page 状态）。
   *
   * 抽出来的原因：`ruleBookInfo.relatedBooks` 里的每个模块给的就是一个**发现地址**，
   * 上游同样复用发现链路（`WebBook.exploreBookWithResolvedUrl`）去解析它。
   */
  static buildExploreRequest(source: BookSource, ruleUrl: string, page: number): SearchRequest {
    const request: SearchRequest = new SearchRequest();
    request.ruleUrl = ruleUrl;
    request.sourceUrl = source.bookSourceUrl;
    request.sourceName = source.bookSourceName;
    request.page = page;
    request.limiterKey = source.bookSourceUrl;
    request.concurrentRate = source.concurrentRate;
    try {
      request.headerMap = source.getHeaderMap(DEFAULT_USER_AGENT);
    } catch (raw) {
      request.headerMap = new Map<string, string>();
    }
    try {
      request.variables = parseVariableMap(source.getVariable());
    } catch (raw) {
      request.variables = new Map<string, string>();
    }
    return request;
  }

  /**
   * 解析发现结果。
   * bookList 规则：exploreRule 有就用它，空则回退 searchRule（上游 BookList 的行为）。
   */
  private parse(source: BookSource, resp: SearchResponse): SearchBook[] {
    return ExploreBooksViewModel.parseExploreBooks(source, resp, this.jsBridge);
  }

  /**
   * 解析发现页文档 → 书列表（纯函数，静态化后供关联书籍复用）。
   *
   * bookList 规则：exploreRule 有就用它，空则回退 searchRule（上游 BookList 的行为）。
   */
  static parseExploreBooks(source: BookSource, resp: SearchResponse,
    jsBridge: JsBridgeLike | null): SearchBook[] {
    const books: SearchBook[] = [];
    const explore: ExploreRule = source.getExploreRule();
    let listRule: string = explore.bookList.trim();
    let useExplore: boolean = listRule.length > 0;
    if (!useExplore) {
      listRule = source.ruleSearch.bookList.trim();
    }
    if (listRule.length === 0) {
      return books;
    }
    // 上游支持 bookList 前面的 '-'（倒序）/'+'（正序）控制符
    let reverseList: boolean = false;
    if (listRule.startsWith('-')) {
      reverseList = true;
      listRule = listRule.substring(1).trim();
    } else if (listRule.startsWith('+')) {
      listRule = listRule.substring(1).trim();
    }
    const rule: AnalyzeRule = new AnalyzeRule(jsBridge);
    rule.setRuleName(source.bookSourceName);
    injectSourceContext(rule, source);
    JsObjects.inject(rule, source, null, null);
    rule.setContent(resp.body, source.bookSourceUrl);
    if (resp.finalUrl.length > 0) {
      rule.setRedirectUrl(resp.finalUrl);
    }
    const items: ESObject[] = rule.getElements(listRule);
    if (reverseList) {
      items.reverse();
    }
    const bookType: number = bookTypeOfSourceType(source.bookSourceType);
    for (let i = 0; i < items.length; i++) {
      const item: ESObject = items[i];
      // 与搜索结果同口径剥 HTML（发现页书单同样会出现 <em> 包裹的书名）
      const name: string = StringUtils.delHtmlTag(
        rule.getString(useExplore ? explore.name : source.ruleSearch.name, item)).trim();
      if (name.length === 0) {
        continue;
      }
      const bookUrl: string = ExploreBooksViewModel.readUrlFieldFor(rule, useExplore ? explore.bookUrl : source.ruleSearch.bookUrl, item);
      if (bookUrl.length === 0) {
        continue;
      }
      const book: SearchBook = new SearchBook();
      book.name = name;
      book.author = StringUtils.delHtmlTag(
        rule.getString(useExplore ? explore.author : source.ruleSearch.author, item)).trim();
      book.kind = StringUtils.delHtmlTag(
        rule.getString(useExplore ? explore.kind : source.ruleSearch.kind, item)).trim();
      book.wordCount = StringUtils.delHtmlTag(
        rule.getString(useExplore ? explore.wordCount : source.ruleSearch.wordCount, item)).trim();
      book.latestChapterTitle = StringUtils.delHtmlTag(rule.getString(
        useExplore ? explore.lastChapter : source.ruleSearch.lastChapter, item)).trim();
      book.intro = StringUtils.delHtmlTag(
        rule.getString(useExplore ? explore.intro : source.ruleSearch.intro, item)).trim();
      book.coverUrl = ExploreBooksViewModel.readUrlFieldFor(rule, useExplore ? explore.coverUrl : source.ruleSearch.coverUrl, item);
      book.bookUrl = bookUrl;
      book.origin = source.bookSourceUrl;
      book.originName = source.bookSourceName;
      book.type = bookType;
      book.originOrder = source.customOrder;
      book.respondTime = Math.round(resp.elapsedMs);
      book.time = Date.now();
      book.addOrigin(source.bookSourceUrl);
      book.normalize();
      books.push(book);
    }
    return books;
  }

  /** 地址型字段：取不到就当成没有（不用 getStringAsUrl，它会回退成 baseUrl 造假地址） */
  private static readUrlFieldFor(rule: AnalyzeRule, ruleText: string, item: ESObject): string {
    const text: string = ruleText.trim();
    if (text.length === 0) {
      return '';
    }
    const raw: string = rule.getString(text, item).trim();
    if (raw.length === 0) {
      return '';
    }
    return rule.getAbsoluteUrl(raw);
  }
}

/** 源级自定义变量（BookSource.getVariable 的 JSON）→ Map */
function parseVariableMap(json: string): Map<string, string> {
  const map: Map<string, string> = new Map<string, string>();
  const raw: string = json.trim();
  if (raw.length === 0) {
    return map;
  }
  try {
    const obj: Record<string, ESObject> = JSON.parse(raw) as Record<string, ESObject>;
    const keys: string[] = Object.keys(obj);
    for (let i = 0; i < keys.length; i++) {
      const k: string = keys[i];
      const v: ESObject = obj[k];
      if (typeof v === 'string') {
        map.set(k, v as string);
      } else if (typeof v === 'number' || typeof v === 'boolean') {
        map.set(k, `${v}`);
      }
    }
  } catch (raw) {
    // 变量不是合法 JSON 就当没有，不影响主流程
  }
  return map;
}

/** 错误描述（与 SearchViewModel 同口径） */
function describe(raw: ESObject): string {
  if (raw instanceof Error) {
    return (raw as Error).message;
  }
  return `${raw}`;
}
