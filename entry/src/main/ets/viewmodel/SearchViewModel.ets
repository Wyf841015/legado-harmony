/**
 * 搜索页 ViewModel —— 多源并发搜索的**全部逻辑**都在这里
 *
 * 迁移自 legado:
 *   · ui/main/search/SearchViewModel.kt（搜索态 / 关键字历史 / 分组筛选）
 *   · model/webBook/WebBook.kt 里的搜索分支（searchBook / searchBookMulti / analyzeSearch）
 *     注：本工程的 `.reference/legado-with-MD3` 只同步了 data/、model/analyzeRule/ 等目录，
 *     `ui/main/search/` 与 `model/webBook/` 未纳入，业务语义按 data/repository/SearchRepository.kt
 *     （saveSearchKeyword / enabledSources / getBookSourceParts 的取源顺序）+
 *     data/entities/SearchBook.kt + entities/rule/SearchRule.kt 的字段约定重写。
 *   · data/repository/SearchRepository.kt（saveSearchKeyword 的 usage+1 / lastUseTime 语义）
 *
 * 为什么逻辑必须写在这个文件里（见 docs/UI-layer-verification-limits.md）：
 *   `.compiler` 会把 `build() { … }` 整个清空，build() 内零类型检查。所以并发调度、限流、
 *   逐步合并去重、取消语义、错误隔离、关键字历史全部落成**普通 class 方法**：
 *   它们能被真正类型检查，也能被 ohos-typescript 转译后在 Node 里跑断言
 *   （验证脚本：`test/search_viewmodel_test.js`）。pages/SearchPage.ets 只剩属性绑定与事件转发。
 *
 * 与 Kotlin 侧的差异：
 *   · Kotlin `CoroutineScope` + `Channel` + `async` 逐源回传 → ArkTS 的 **N 个 worker 取队列**：
 *     worker 数 = 并发数（默认 6，对应 legado `searchBookMulti` 里 `channelFlow` 的并发数）。
 *     每源结束立刻改状态并回调 listener，不需要等 Promise.all 完成 —— 这就是「逐步返回」。
 *     早期版本给 4000 个源各建一个 Promise + Semaphore 限流，取消后这些 Promise
 *     仍挂在 VM 上；改成 worker 后常驻 Promise 只有 N 个，退出页面可释放。
 *   · 取消走 `RequestCancellation`：令牌传到 HttpClient，destroy 在飞请求，
 *     不必等 connect 10s / read 20s 超时；未开跑的源在 cancel() 里落「已取消」终态。
 *   · Kotlin `Flow<List<SearchBook>>` 的响应式归并 → `results` 扁平数组 + 每次变更整体替换
 *     （@Observed 只观察顶层字段，而 `Array.push` 不触发重绘）。
 *   · Kotlin `originList: LinkedHashSet` 挂在 SearchBook 上 → 这里另建 `SearchResultCell`
 *     承载「同名同作者归并后的展示行」，SearchBook 实体原样留在 `rawBooks` 里给加入书架用。
 *   · **请求链保持 AnalyzeUrl → AnalyzeRule 不变**：本文件不直接调 HttpClient / fetch。
 *     `AnalyzeUrlFetcher` 用 `new AnalyzeUrl(rule, params).parse()` 拼 URL 再 `send()` 发请求；
 *     解析用 `new AnalyzeRule(jsBridge)` 逐条读 ruleSearch。
 *     为了能在 Node 里无网络验证并发/取消，fetch 这一层做成 `SearchFetcher` 端口（可注入）。
 *   · JS 规则（`@js:` / `<js>`）：ArkTS 侧的 JS 引擎是 ArkWeb 异步 proxy，
 *     AnalyzeUrl / AnalyzeRule 都要求**同步** evalJs，所以这里只做端口透传 ——
 *     注入 `setJsBridge()` 后 JS 段生效，不注入则按两个引擎的既定行为跳过并记 warning。
 */

import { relationalStore } from '@kit.ArkData';
import { BookSource, SearchRule, GROUP_SPLIT_REGEX, splitNotBlank } from '../core/BookSource';
import { parseStringMap } from '../core/BaseSource';
import { SearchBook } from '../core/SearchBook';
import { Book } from '../core/Book';
import { SearchKeyword } from '../core/SearchKeyword';
import {
  BOOK_TYPE_AUDIO,
  BOOK_TYPE_IMAGE,
  BOOK_TYPE_TEXT,
  BOOK_TYPE_VIDEO,
  BOOK_TYPE_WEB_FILE,
} from '../core/Book';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookRepository } from '../data/repository/BookRepository';
import { DbProvider } from '../data/db/DbProvider';
import { TABLE_SEARCH_KEYWORD } from '../data/db/Schema';
import { AnalyzeRule, JsBridgeLike, RuleVariableStore } from '../rule/engine/AnalyzeRule';
import { JsObjects } from '../rule/js/JsObjects';
import { injectSourceContext } from '../rule/engine/SourceContext';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { AnalyzeUrl, AnalyzeUrlParams, JsEvaluator } from '../rule/engine/AnalyzeUrl';
import { DEFAULT_USER_AGENT, RequestCancellation, StrResponse } from '../net/HttpClient';
import { deviceSearchCapacity, DeviceSearchCapacity } from '../service/SearchCapacity';
import {
  SourceQualityStore, compareSourcesByQuality,
  QUALITY_OUTCOME_SUCCESS, QUALITY_OUTCOME_EMPTY, QUALITY_OUTCOME_FAILED
} from '../service/SourceQualityStore';
import { StringUtils } from '../utils/StringUtils';

/* ═══════════════════════ 常量 ═══════════════════════ */

/** 默认并发源数（legado `searchBookMulti` 的 defaultDispatcher 收敛值） */
export const SEARCH_DEFAULT_CONCURRENCY: number = 6;

/**
 * 搜索专用超时：连接 10s / 读 20s。
 * HttpClient 默认的 15s/60s 是给单本书详情用的；全量搜索一次 4000 源时，
 * 60s 读超时意味着退出页面后还可能有源占着 socket 一分钟不放。
 */
export const SEARCH_CONNECT_TIMEOUT: number = 10000;
export const SEARCH_READ_TIMEOUT: number = 20000;

/**
 * 去重后结果上限。超出后仍继续跑完所有源（进度/统计不变），但不再新增展示行 ——
 * 4000 源全扫时结果数组无限增长，叠加快照与排序会持续吃内存。
 */
export const SEARCH_MAX_RESULTS: number = 3000;

/**
 * 启动阶段的 UI 让路间隔：每处理这么多行就让出一次事件循环。
 *
 * 全量搜索要一次处理 3700+ 个源（建进度行、建书架索引），纯同步循环会把
 * 主线程占满 —— 用户看到的就是「点搜索后卡一下」。分片 + setTimeout 让出，
 * 总耗时几乎不变，但界面能持续响应（进度条不再是假的）。
 */
const STARTUP_YIELD_EVERY: number = 400;

/** 让出一次事件循环（setTimeout 0 会排到下一个宏任务，ArkUI 得以绘制/响应手势） */
function yieldToUi(): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => {
      resolve();
    }, 0);
  });
}
/** 搜索范围弹窗里的「具体书源」选项（ArkTS 对象字面量必须显式类型） */
export interface SourceOption {
  name: string;
  url: string;
}

/** 并发上限：再高对站点不礼貌，也没有收益（瓶颈在站点响应） */
export const SEARCH_MAX_CONCURRENCY: number = 16;
/** 搜索历史最多保留条数 */
export const SEARCH_HISTORY_MAX: number = 20;
/** 热词最多展示条数 */
export const SEARCH_HOT_WORD_MAX: number = 10;
/** 默认页码（legado 搜索固定第 1 页） */
export const SEARCH_DEFAULT_PAGE: number = 1;
/** 无历史时的热词兜底（legado 侧由书源首页模块提供，这里用内置词条） */
export const SEARCH_HOT_WORD_PRESETS: string[] = [
  '诡秘之主', '剑来', '大奉打更人', '道诡异仙',
  '凡人修仙传', '宿命之环', '吞噬星空', '斗破苍穹',
];

/** 搜索态 */
export enum SearchState {
  /** 还没搜过 */
  IDLE = 0,
  /** 搜索中（有源在飞） */
  SEARCHING = 1,
  /** 全部源已结束 */
  FINISHED = 2,
  /** 用户中途取消（已返回的结果保留） */
  CANCELLED = 3,
}

/** 单个书源的搜索态 */
export enum SearchSourceStatus {
  /** 排队中（等 Semaphore 许可） */
  PENDING = 0,
  /** 正在请求 */
  RUNNING = 1,
  /** 拿到结果 */
  SUCCESS = 2,
  /** 请求成功但没解析出书 */
  EMPTY = 3,
  /** 请求/解析失败 */
  FAILED = 4,
  /** 没跑（缺搜索地址 / 已取消） */
  SKIPPED = 5,
}

/**
 * 判断一个书源的搜索规则是否依赖同步 @js 求值。
 *
 * 这类源是真机 THREAD_BLOCK_6S 的根源：@js 解释器和 java.ajax 同步 HTTP
 * 都占主线程，几千源高并发叠加会让 GC 没有运行窗口。
 * 判定放宽一点没关系——误判只是让某源晚一点跑，漏判才会卡死。
 */
export function sourceUsesJsSearch(source: BookSource): boolean {
  if (source.searchUrl.indexOf('@js:') >= 0 || source.searchUrl.indexOf('<js>') >= 0) {
    return true;
  }
  if (source.searchUrl.indexOf('{{') >= 0 &&
      (source.searchUrl.indexOf('java.ajax') >= 0 || source.searchUrl.indexOf('java.post') >= 0 ||
       source.searchUrl.indexOf('java.get') >= 0)) {
    return true;
  }
  const r: SearchRule = source.ruleSearch;
  const fields: string[] = [r.bookList, r.name, r.author, r.intro, r.kind, r.lastChapter,
    r.bookUrl, r.coverUrl, r.wordCount, r.checkKeyWord];
  for (let i = 0; i < fields.length; i++) {
    const f: string = fields[i];
    if (f.indexOf('@js:') >= 0 || f.indexOf('<js>') >= 0 || f.indexOf('{{') >= 0 ||
        f.indexOf('java.ajax') >= 0 || f.indexOf('java.post') >= 0) {
      return true;
    }
  }
  return false;
}

/** 搜索源状态文案（页面直接绑，不在 build() 里拼字符串） */
const SOURCE_STATUS_TEXT: string[] = ['等待', '搜索中', '完成', '无结果', '失败', '跳过'];
/** 搜索态文案 */
const SEARCH_STATE_TEXT: string[] = ['', '搜索中', '搜索完成', '已取消'];

/* ═══════════════════════ 小工具 ═══════════════════════ */

/** 统一错误描述（ArkTS 的 catch 变量类型是 ESObject，不能直接读 .message） */
export function describeError(raw: ESObject): string {
  if (raw === null || raw === undefined) {
    return '未知错误';
  }
  const err = raw as Error;
  if (err !== null && err !== undefined && err.message !== undefined && err.message.length > 0) {
    return err.message;
  }
  return `${raw}`;
}

/** BookSourceType（0..4）→ Book.type（位标志），用于搜索结果的类型着色 */
export function bookTypeOfSourceType(sourceType: number): number {
  if (sourceType === 1) {
    return BOOK_TYPE_AUDIO;
  }
  if (sourceType === 2) {
    return BOOK_TYPE_IMAGE;
  }
  if (sourceType === 3) {
    // 上游 BookSource.getBookType()：file → BookType.text or BookType.webFile
    // 只给 webFile 不给 text 的话，这类书会被判成「非文本」，正文阅读器不认。
    return BOOK_TYPE_TEXT | BOOK_TYPE_WEB_FILE;
  }
  if (sourceType === 4) {
    return BOOK_TYPE_VIDEO;
  }
  return BOOK_TYPE_TEXT;
}

/**
 * 归并用的文本规范化：去掉全部空白（含全角空格）并转小写。
 * 中文书名里夹空格/换行很常见（`诡秘 之主` vs `诡秘之主`），不归一就会漏合并。
 */
function compactForKey(text: string): string {
  const src: string = StringUtils.collapseSpace(text).toLowerCase();
  let out: string = '';
  for (let i = 0; i < src.length; i++) {
    const ch: string = src.charAt(i);
    if (ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r' || ch === '\u3000') {
      continue;
    }
    out = out + ch;
  }
  return out;
}

/**
 * 结果归并用的键：书名 + 作者，忽略大小写与全部空白。
 * 与 legado 换源弹窗的分组口径一致（同名同作者视为同一本书的不同来源）。
 */
export function mergeKeyOf(name: string, author: string): string {
  return compactForKey(name) + '\u0001' + compactForKey(author);
}

/**
 * 书架身份键：书源地址 + 书籍详情地址。
 *
 * 同名同作者可能是不同书，同一详情地址也可能被多个源共用；
 * 「已在书架」必须以「来源 + 地址」为准，不能用 mergeKeyOf 顶替。
 */
export function shelfKeyOf(origin: string, bookUrl: string): string {
  return origin + '\u0001' + bookUrl;
}

/* ═══════════ 结果相关度 ═══════════ */

/**
 * 把书名/作者压成「只留文字数字」的匹配串：
 * 去空白、全角/半角标点、书名号等。用户搜「斗破」时，「斗破苍穹（精校版）」里的
 * 括号和空格不该把前缀匹配变成包含匹配。
 */
function matchTextOf(text: string): string {
  let out: string = text.toLowerCase();
  out = out.replace(/\s+/g, '');
  out = out.replace(/[《》「」『』【】（）()\[\]<>，。：；！？·\-_'"“”]/g, '');
  return out;
}

/** 关键字是否为书名的**有序子序列**（如「斗苍」命中「斗破苍穹」）；空串恒 false */
function isSubsequence(key: string, text: string): boolean {
  if (key.length === 0 || key.length > text.length) {
    return false;
  }
  let j: number = 0;
  for (let i = 0; i < text.length && j < key.length; i++) {
    if (text.charAt(i) === key.charAt(j)) {
      j++;
    }
  }
  return j === key.length;
}

/**
 * 搜索结果与关键字的相关度（越大越靠前）。
 *
 * 分档（压缩掉标点/空白后再比，大小写不敏感）：
 *   书名完全等于关键字        1000
 *   书名以关键字开头          800 起，书名越长越靠后（「斗破」>「斗破苍穹外传」）
 *   书名包含关键字            600 起，命中位置越靠前越高
 *   关键字是书名的有序子序列  400 起（「斗苍」→「斗破苍穹」）
 *   作者完全等于 / 包含关键字 300 / 200（同名作者的书放后面，但仍排在无关书前）
 *   其它                      0
 *
 * 只在书名/作者里找，不去简介里找：简介提到关键词的书往往和用户想要的不沾边。
 */
export function searchRelevanceScore(name: string, author: string, keyword: string): number {
  const key: string = matchTextOf(keyword);
  if (key.length === 0) {
    return 0;
  }
  const title: string = matchTextOf(name);
  const writer: string = matchTextOf(author);
  if (title.length > 0) {
    if (title === key) {
      return 1000;
    }
    if (title.startsWith(key)) {
      return 800 - Math.min(title.length - key.length, 100);
    }
    const at: number = title.indexOf(key);
    if (at >= 0) {
      return 600 - Math.min(at * 2, 100);
    }
    if (isSubsequence(key, title)) {
      return 400 - Math.min((title.length - key.length) * 2, 100);
    }
  }
  if (writer.length > 0) {
    if (writer === key) {
      return 300;
    }
    if (writer.indexOf(key) >= 0) {
      return 200;
    }
  }
  return 0;
}

/** 排序用的「单元格 + 分数 + 原始下标」（下标用于同分保持稳定顺序） */
class ScoredResultCell {
  cell: SearchResultCell = new SearchResultCell();
  score: number = 0;
  order: number = 0;
}

/**
 * 搜索任务队列：worker 从里面逐个取源。
 *
 * 为什么不用「一次给 4000 个源各建一个 Promise + Semaphore 限流」：
 * 那样即使同时只跑 6 个，4000 个 Promise 及闭包也会在取消后一直挂在 VM 上，
 * 页面退出都释放不了。改成 N 个 worker 循环取源，常驻 Promise 只有 N 个
 * （N = 并发数），取消时 worker 直接退出循环，剩余队列原地丢弃。
 */
class SearchWorkQueue {
  private sources: BookSource[];
  private cursor: number = 0;
  /** 暂停时已取出但请求被取消的源，恢复后优先重跑 */
  private returned: BookSource[] = [];

  constructor(sources: BookSource[]) {
    this.sources = sources;
  }

  /** 取下一个源；取完返回 null。暂停退回的源优先取，保证不漏源 */
  take(): BookSource | null {
    if (this.returned.length > 0) {
      const back: BookSource | undefined = this.returned.pop();
      return back !== undefined ? back : null;
    }
    if (this.cursor >= this.sources.length) {
      return null;
    }
    const source: BookSource = this.sources[this.cursor];
    this.cursor++;
    return source;
  }

  /** 暂停时把在飞源退回队列 */
  requeue(source: BookSource): void {
    this.returned.push(source);
  }

  /** 剩余未跑数量（取消时写日志用） */
  remaining(): number {
    const left: number = this.sources.length - this.cursor + this.returned.length;
    return left > 0 ? left : 0;
  }
}

/** 书源执行顺序：权重高的先跑，同权重按 customOrder，再按名称（对齐 BookSourceRepository.sortByWeight） */
export function compareSourceOrder(a: BookSource, b: BookSource): number {
  let diff: number = b.weight - a.weight;
  if (diff === 0) {
    diff = a.customOrder - b.customOrder;
  }
  if (diff === 0) {
    diff = StringUtils.cnCompare(a.bookSourceName, b.bookSourceName);
  }
  return diff;
}

/* ═══════════════════════ 请求端口（AnalyzeUrl 的薄封装） ═══════════════════════ */

/** 一次单源搜索请求的入参（全部是解析 AnalyzeUrl 需要的东西） */
export class SearchRequest {
  /** 书源 searchUrl 规则原文（含 {{key}} / 选项段 / @js:） */
  ruleUrl: string = '';
  /** 书源地址（AnalyzeUrl 的 baseUrl + 相对地址基准） */
  sourceUrl: string = '';
  /** 书源名（日志/诊断用） */
  sourceName: string = '';
  /** 搜索关键字（AnalyzeUrl 以 {{key}} / {{searchKey}} 替换） */
  key: string = '';
  /** 页码，从 1 开始 */
  page: number = SEARCH_DEFAULT_PAGE;
  /** 源级请求头（BookSource.getHeaderMap 的结果） */
  headerMap: Map<string, string> = new Map<string, string>();
  /** 源级自定义变量（BookSource.getVariable 的 JSON 解析结果） */
  variables: Map<string, string> = new Map<string, string>();
  /** 限流桶 key（同书源共用一个桶） */
  limiterKey: string = '';
  /** 书源并发率 "limit/intervalMs" */
  concurrentRate: string = '';
}

/** 一次单源搜索请求的结果（字段对齐 StrResponse，去掉用不到的响应头/字符集） */
export class SearchResponse {
  /** 是否成功（2xx 且没有网络层错误） */
  ok: boolean = false;
  /** 响应正文 */
  body: string = '';
  /** 最终地址（重定向后；用作 AnalyzeRule 的相对地址基准） */
  finalUrl: string = '';
  /** 错误描述，成功时为空串 */
  error: string = '';
  /** 耗时（ms）；网络层没给就用本地计时 */
  elapsedMs: number = 0;

  /** 构造一个失败结果（不抛异常，错误落在字段里） */
  static failure(error: string): SearchResponse {
    const resp = new SearchResponse();
    resp.ok = false;
    resp.error = error;
    return resp;
  }
}

/**
 * 发请求的端口。**默认实现走 AnalyzeUrl**（拼 URL + 发请求），
 * 测试里换成假实现即可在无网络环境验证并发/取消/错误隔离。
 */
export interface SearchFetcher {
  /**
   * @param cancellation 取消令牌（可选）。搜索会传，其它复用方（发现/详情）不传，
   *                     行为与之前一致；测试里的假 fetcher 可忽略这个参数。
   */
  fetch(request: SearchRequest, cancellation?: RequestCancellation): Promise<SearchResponse>;
}

/** JsBridgeLike → JsEvaluator 的显式适配（两个引擎的接口同形但必须显式实现，禁鸭子赋值） */
class JsEvaluatorAdapter implements JsEvaluator {
  private bridge: JsBridgeLike;

  constructor(bridge: JsBridgeLike) {
    this.bridge = bridge;
  }

  evalJs(script: string, bindings: Map<string, string>): string {
    return this.bridge.evalJs(script, bindings);
  }
}

/**
 * 默认请求实现：AnalyzeUrl 负责「规则 → 真实请求」，不在这里手写任何 URL 拼接。
 * 不注入 JsEvaluator 时 JS 段被 AnalyzeUrl 跳过（它自己会记 warning），不阻断请求。
 */
export class AnalyzeUrlFetcher implements SearchFetcher {
  private evaluator: JsEvaluator | null = null;

  constructor(evaluator: JsEvaluator | null = null) {
    this.evaluator = evaluator;
  }

  async fetch(request: SearchRequest, cancellation?: RequestCancellation): Promise<SearchResponse> {
    const params: AnalyzeUrlParams = {
      key: request.key,
      page: request.page,
      baseUrl: request.sourceUrl,
      headerMap: request.headerMap,
      variables: request.variables,
      userAgent: DEFAULT_USER_AGENT,
      limiterKey: request.limiterKey,
      concurrentRate: request.concurrentRate,
      // 搜索专用短超时 + 取消令牌：退出搜索页时能立刻释放 socket
      connectTimeout: SEARCH_CONNECT_TIMEOUT,
      readTimeout: SEARCH_READ_TIMEOUT,
      cancellation: cancellation,
    };
    if (this.evaluator !== null) {
      params.jsEvaluator = this.evaluator;
    }
    const analyzer = new AnalyzeUrl(request.ruleUrl, params);
    analyzer.parse();
    const started: number = Date.now();
    let resp: StrResponse;
    try {
      resp = await analyzer.send();
    } catch (raw) {
      return SearchResponse.failure('请求异常：' + describeError(raw));
    }
    const out = new SearchResponse();
    out.ok = resp.ok;
    out.body = resp.body;
    out.finalUrl = resp.finalUrl;
    out.error = resp.error;
    out.elapsedMs = resp.callTime > 0 ? resp.callTime : Date.now() - started;
    return out;
  }
}

/* ═══════════════════════ 关键字历史存储端口 ═══════════════════════ */

/**
 * 搜索关键字存取端口。实体用 core/SearchKeyword（word 主键 / usage / lastUseTime），
 * 表结构在 data/db/Schema 的 SQL_CREATE_SEARCH_KEYWORD 里已就绪。
 */
export interface SearchKeywordStore {
  /** 按最近使用倒序读取 */
  loadAll(): Promise<SearchKeyword[]>;
  /** 按主键 word 覆盖写（对应 Room 的 insert-or-update） */
  upsert(item: SearchKeyword): Promise<void>;
  /** 清空 */
  clear(): Promise<void>;
}

/** 默认实现：进程内内存表（未接 DB / 单测用） */
export class MemorySearchKeywordStore implements SearchKeywordStore {
  private rows: SearchKeyword[] = [];

  async loadAll(): Promise<SearchKeyword[]> {
    const out: SearchKeyword[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      out.push(this.rows[i].clone());
    }
    return out;
  }

  async upsert(item: SearchKeyword): Promise<void> {
    for (let i = 0; i < this.rows.length; i++) {
      if (this.rows[i].word === item.word) {
        this.rows[i] = item.clone();
        return;
      }
    }
    this.rows.push(item.clone());
  }

  async clear(): Promise<void> {
    this.rows = [];
  }
}

/**
 * relationalStore 实现：直接读写 search_keywords 表。
 *
 * 为什么放在 ViewModel 文件里而不是 data/dao：本任务不允许改动 data/ 下的既有文件，
 * 而 `search_keywords` 目前还没有 DAO/Repository（SearchKeyword 实体与建表 DDL 已就绪）。
 * 后续 data 层补上 SearchKeywordDao 后，把这里替换成注入即可（接口不变）。
 */
export class RdbSearchKeywordStore implements SearchKeywordStore {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  /** 库未初始化时退化成内存实现（搜索历史丢一次，但不该让搜索页打不开） */
  static fromProvider(): SearchKeywordStore {
    try {
      return new RdbSearchKeywordStore(DbProvider.getStore());
    } catch (raw) {
      console.warn('[SearchViewModel] DB 未就绪，搜索历史退回内存存储：' + describeError(raw));
      return new MemorySearchKeywordStore();
    }
  }

  async loadAll(): Promise<SearchKeyword[]> {
    const sql: string = `SELECT \`word\`, \`usage\`, \`lastUseTime\` FROM ${TABLE_SEARCH_KEYWORD} `
      + 'ORDER BY `lastUseTime` DESC LIMIT ?';
    const args: Array<relationalStore.ValueType> = [SEARCH_HISTORY_MAX];
    const rs: relationalStore.ResultSet = await this.store.querySql(sql, args);
    const out: SearchKeyword[] = [];
    try {
      while (rs.goToNextRow()) {
        const item = new SearchKeyword();
        item.word = rs.getString(0);
        item.usage = rs.getLong(1);
        item.lastUseTime = rs.getLong(2);
        out.push(item);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async upsert(item: SearchKeyword): Promise<void> {
    const sql: string = `INSERT OR REPLACE INTO ${TABLE_SEARCH_KEYWORD} `
      + '(`word`, `usage`, `lastUseTime`) VALUES (?, ?, ?)';
    const args: Array<relationalStore.ValueType> = [item.word, item.usage, item.lastUseTime];
    await this.store.executeSql(sql, args);
  }

  async clear(): Promise<void> {
    const args: Array<relationalStore.ValueType> = [];
    await this.store.executeSql(`DELETE FROM ${TABLE_SEARCH_KEYWORD}`, args);
  }
}

/* ═══════════════════════ 展示模型（页面直接绑的扁平数据） ═══════════════════════ */

/** 单源搜索进度行（页面「每源状态」列表的一项） */
export class SearchSourceRow {
  /** 书源地址（身份） */
  url: string = '';
  /** 书源名 */
  name: string = '';
  /** 见 SearchSourceStatus */
  status: number = SearchSourceStatus.PENDING;
  /** 本源解析出的结果条数 */
  bookCount: number = 0;
  /** 耗时（ms） */
  elapsedMs: number = 0;
  /** 失败原因 / 跳过原因 */
  error: string = '';
  /**
   * 本次解析中规则求值产生的告警条数（@js 报错等）。
   *
   * @js 求值失败时 AnalyzeRule 是 warn + 返回空串，不是抛错 —— 于是脚本写坏的
   * 源表现为「这个源没搜到书」（EMPTY），用户无从区分「本来就没这本书」和
   * 「脚本炸了」。这个计数让 0 结果 + 有告警的情形能标成 FAILED 并说明原因。
   */
  warnCount: number = 0;

  constructor(url: string, name: string) {
    this.url = url;
    this.name = name;
  }

  /** 是否已结束（含失败/跳过） */
  isSettled(): boolean {
    return this.status >= SearchSourceStatus.SUCCESS;
  }

  /** 状态文案 */
  statusText(): string {
    const index: number = this.status;
    if (index < 0 || index >= SOURCE_STATUS_TEXT.length) {
      return '未知';
    }
    return SOURCE_STATUS_TEXT[index];
  }

  /** 行尾文案：「12 本 · 320ms」/「失败」/「搜索中…」 */
  detailText(): string {
    if (this.status === SearchSourceStatus.RUNNING) {
      return '搜索中…';
    }
    if (this.status === SearchSourceStatus.FAILED) {
      return this.error.length > 0 ? this.error : '失败';
    }
    if (this.status === SearchSourceStatus.SKIPPED) {
      return this.error.length > 0 ? this.error : '已跳过';
    }
    if (this.status === SearchSourceStatus.PENDING) {
      return '等待中…';
    }
    const parts: string[] = [];
    if (this.status === SearchSourceStatus.EMPTY) {
      parts.push('无结果');
    } else {
      parts.push(`${this.bookCount} 本`);
    }
    if (this.elapsedMs > 0) {
      parts.push(`${Math.round(this.elapsedMs)}ms`);
    }
    return parts.join(' · ');
  }
}

/**
 * 同一个「同名同作者」结果里命中的一个来源。
 *
 * 为什么必须记每个来源**自己的 bookUrl**：搜索结果把多个源的同名书合并成一行，
 * 但换源时要的是「那个源的详情页地址」—— 只有来源名是换不过去的。
 * 之前只存了 origins/originNames（名字数组），详情页拿不到其它源的地址，
 * 只能重新搜一遍全网；现在把每条命中源的地址一起带到详情页，换源弹窗
 * 直接列出这些源，点一下就能切，不必再搜。
 *
 * 只用于传参/换源，不参与 @Observed 渲染，所以放在 cell 里做普通数组即可。
 */
export class SearchOriginEntry {
  /** 书源地址（换源后成为 book.origin） */
  origin: string = '';
  /** 书源名（展示） */
  originName: string = '';
  /** 该书在这个源里的详情页地址（换源后成为 book.bookUrl） */
  bookUrl: string = '';
  /** 该源给出的书名（各源标题可能有细微差异，打分按它算） */
  name: string = '';
  /** 该源给出的作者 */
  author: string = '';

  /** 由一条 SearchBook 造明细（只有 origin 非空时才有意义） */
  static of(book: SearchBook): SearchOriginEntry {
    const entry: SearchOriginEntry = new SearchOriginEntry();
    entry.origin = book.origin;
    entry.originName = book.originName;
    entry.bookUrl = book.bookUrl;
    entry.name = book.name;
    entry.author = book.author;
    return entry;
  }
}

/**
 * 归并后的搜索结果显示行：**字段全部扁平、全部是基本类型**，
 * 因为 @Observed 不观察嵌套对象的内层字段（见 BookshelfViewModel 文件头同一段说明）。
 */
export class SearchResultCell {
  /** 书名 */
  name: string = '';
  /** 书籍类型位标志（文本 8 / 有声 32 / 漫画 64，见 core/Book 的 BOOK_TYPE_*） */
  bookType: number = 8;
  /** 作者 */
  author: string = '';
  /** 分类 */
  kind: string = '';
  /** 字数文案 */
  wordCount: string = '';
  /** 最新章节标题 */
  latestChapterTitle: string = '';
  /** 简介 */
  intro: string = '';
  /** 封面（可能是相对地址，已在解析时补全） */
  coverUrl: string = '';
  /** 详情页地址（代表来源的那条） */
  bookUrl: string = '';
  /** 代表来源地址 */
  origin: string = '';
  /** 代表来源名 */
  originName: string = '';
  /** 命中该书的来源数 */
  originCount: number = 1;
  /** 全部命中来源地址（首元素恒为 origin） */
  origins: string[] = [];
  /** 全部命中来源名（与 origins 同序） */
  originNames: string[] = [];
  /**
   * 全部命中来源的明细（地址 + 来源名 + 该源的详情页地址），与 origins 同序。
   * 详情页换源弹窗靠它预填候选（见 SearchOriginEntry 的说明）。
   */
  sources: SearchOriginEntry[] = [];
  /** 是否已在书架（只按「来源 + 详情地址」精确查重） */
  inShelf: boolean = false;
  /** 代表来源的响应耗时（ms） */
  respondTime: number = 0;
  /** 书源内排序（BookSource.customOrder） */
  originOrder: number = 0;
  /** 命中时间（ms） */
  time: number = 0;

  /** 归并键 */
  mergeKey(): string {
    return mergeKeyOf(this.name, this.author);
  }

  /** 无封面时的占位字（书名首字） */
  coverInitial(): string {
    const t: string = this.name.trim();
    return t.length > 0 ? t.substring(0, 1) : '书';
  }

  /** 副标题：「作者 · 玄幻 · 123.4 万字」 */
  subtitle(): string {
    const parts: string[] = [];
    const author: string = this.author.trim();
    parts.push(author.length > 0 ? author : '未知作者');
    const kind: string = this.kind.trim();
    if (kind.length > 0) {
      parts.push(kind);
    }
    const wc: string = this.wordCount.trim();
    if (wc.length > 0) {
      parts.push(wc);
    }
    return parts.join(' · ');
  }

  /** 来源徽标文案：单源显示源名，多源显示「N 源」 */
  originBadge(): string {
    if (this.originCount > 1) {
      return `${this.originCount} 源`;
    }
    return this.originName.length > 0 ? this.originName : '未知来源';
  }

  /** 全部来源名（多源时给详情/换源用），'、' 连接 */
  originListText(): string {
    if (this.originNames.length === 0) {
      return this.originName;
    }
    return this.originNames.join('、');
  }

  /** 最新章节展示文案 */
  lastChapterText(): string {
    const t: string = this.latestChapterTitle.trim();
    return t.length > 0 ? t : '无最新章节';
  }

  /**
   * 又有一个来源命中了同一本书：只做「补空 + 记来源」，
   * 已有值不被后到的来源覆盖（先到的来源权重更高，见 compareSourceOrder）。
   */
  absorb(book: SearchBook): void {
    if (book.origin.length > 0 && this.origins.indexOf(book.origin) < 0) {
      this.origins.push(book.origin);
      this.originNames.push(book.originName);
      this.originCount = this.origins.length;
      this.sources.push(SearchOriginEntry.of(book));
    }
    if (this.coverUrl.length === 0) {
      this.coverUrl = book.coverUrl;
    }
    if (this.intro.length === 0) {
      this.intro = book.intro;
    }
    if (this.latestChapterTitle.length === 0) {
      this.latestChapterTitle = book.latestChapterTitle;
    }
    if (this.wordCount.length === 0) {
      this.wordCount = book.wordCount;
    }
    if (this.kind.length === 0) {
      this.kind = book.kind;
    }
    if (this.author.length === 0) {
      this.author = book.author;
    }
  }

  /**
   * 命中来源明细 → 路由参数字符串（详情页换源弹窗预填用）。
   * 空数组返回空串，避免给详情页传一个没意义的 `[]`。
   */
  static sourcesJson(sources: SearchOriginEntry[]): string {
    if (sources.length === 0) {
      return '';
    }
    const rows: Record<string, string>[] = [];
    for (const item of sources) {
      const row: Record<string, string> = {
        'origin': item.origin,
        'originName': item.originName,
        'bookUrl': item.bookUrl,
        'name': item.name,
        'author': item.author,
      };
      rows.push(row);
    }
    return JSON.stringify(rows);
  }
}

/** listener 回调的快照（避免调用方持有 VM 内部数组引用） */
export class SearchSnapshot {
  /** 见 SearchState */
  state: number = SearchState.IDLE;
  /** 当前关键字 */
  keyword: string = '';
  /** 已完成源数 */
  finished: number = 0;
  /** 总源数 */
  total: number = 0;
  /** 去重后的结果条数 */
  resultCount: number = 0;
  /** 去重后的结果（同一批对象引用，只读用） */
  results: SearchResultCell[] = [];
}

/** 一次搜索的收尾汇总 */
export class SearchSummary {
  keyword: string = '';
  /** 见 SearchState */
  state: number = SearchState.IDLE;
  totalSources: number = 0;
  succeeded: number = 0;
  empty: number = 0;
  failed: number = 0;
  skipped: number = 0;
  /** 去重后的结果条数 */
  totalBooks: number = 0;
  /** 原始结果条数（未去重，用于「N 源共 M 条」） */
  rawBooks: number = 0;
  /** 总耗时（ms） */
  elapsedMs: number = 0;
  /** 失败源名列表 */
  failedSources: string[] = [];

  /** 汇总文案：「12 源 / 8 成功 / 2 失败 · 34 本 · 3.2s」 */
  summaryText(): string {
    const parts: string[] = [];
    parts.push(`${this.totalSources} 源`);
    parts.push(`${this.succeeded} 成功`);
    if (this.failed > 0) {
      parts.push(`${this.failed} 失败`);
    }
    if (this.skipped > 0) {
      parts.push(`${this.skipped} 跳过`);
    }
    parts.push(`${this.totalBooks} 本`);
    if (this.elapsedMs > 0) {
      parts.push(`${(this.elapsedMs / 1000).toFixed(1)}s`);
    }
    return parts.join(' · ');
  }
}

/**
 * 逐步返回的通知端口。
 *
 * 三个回调的触发时机：
 *   onStateChanged     —— 搜索态变化（IDLE→SEARCHING→FINISHED/CANCELLED）
 *   onSourceSettled    —— 任意一个源结束（成功/空/失败/跳过）；**先到的源先通知**
 *   onResultsChanged   —— 每次单源结束后推一次合并去重后的结果快照
 *   onSearchFinished   —— 全部源结束（含取消）
 */
export interface SearchListener {
  onStateChanged(state: number): void;
  onSourceSettled(row: SearchSourceRow): void;
  onResultsChanged(snapshot: SearchSnapshot): void;
  onSearchFinished(summary: SearchSummary): void;
}

/** 什么都不做的 listener（页面只想读字段时用它，省掉 if 判空） */
export class NoopSearchListener implements SearchListener {
  onStateChanged(state: number): void {
  }

  onSourceSettled(row: SearchSourceRow): void {
  }

  onResultsChanged(snapshot: SearchSnapshot): void {
  }

  onSearchFinished(summary: SearchSummary): void {
  }
}

/* ═══════════════════════ ViewModel ═══════════════════════ */

/**
 * 搜索页状态与逻辑。
 *
 * 典型用法（页面里只有一个 `vm.search(word)` 调用）：
 *
 *   const vm = new SearchViewModel(BookSourceRepository.fromProvider(), BookRepository.fromProvider());
 *   vm.setKeywordStore(RdbSearchKeywordStore.fromProvider());
 *   await vm.loadHistory();
 *   const summary = await vm.search('斗破苍穹');
 *
 * 并发 / 取消 / 错误隔离都由本类负责，页面不写任何循环或 catch。
 */
@Observed
export class SearchViewModel {

  /**
   * UI 刷新节流：每结束多少个源才把 sources/results 整体交给 @Observed 一次。
   *
   * 原来每源结束都 `slice()` 两个数组，全扫几千源时会产生几千次 ArkUI 整表重建，
   * 真机上表现为主线程被连续占用超过 6s 后被系统杀掉（THREAD_BLOCK_6S）。
   * 与在线体检的 ONLINE_LINE_FLUSH_EVERY 同款做法：攒够一批再提交，收尾强制 flush。
   * listener 的逐源快照仍然每源一次，逐步返回的语义与单测契约不变。
   */
  static readonly UI_FLUSH_EVERY: number = 60;
  /** 两次 UI 提交的最小间隔(ms)：并发源密集完成时，仅按数量节流仍可能每 100ms 重建一次 5000 行列表 */
  static readonly UI_FLUSH_MIN_INTERVAL_MS: number = 400;

  /* ── 注入的依赖 ── */

  private sourceRepository: BookSourceRepository | null = null;
  private bookRepository: BookRepository | null = null;
  private fetcher: SearchFetcher = new AnalyzeUrlFetcher();
  /** 是否由外部指定了 fetcher（是则 setJsBridge 不重建默认实现） */
  private fetcherInjected: boolean = false;
  /** 在飞请求的取消令牌；cancel()/退出页面时 destroy，避免等 20s 读超时 */
  private activeTokens: RequestCancellation[] = [];
  /** 结果达到上限只记一次日志，避免每源刷屏 */
  private resultLimitLogged: boolean = false;
  /** 失败源名去重索引：原先 failedSources.indexOf 在几千失败源时退化成 O(n²) */
  private failedNames: Set<string> = new Set<string>();
  /** 上次 UI 提交时刻，配合 UI_FLUSH_MIN_INTERVAL_MS 做双阈值节流 */
  private lastUiFlushAt: number = 0;
  /** 暂停（进详情页）时保留队列与已完成结果，返回后继续 */
  private paused: boolean = false;
  private workQueue: SearchWorkQueue | null = null;
  /** 当前是否处于 @js 源阶段（暂停恢复时据此选低并发） */
  private jsPhaseActive: boolean = false;
  /** 本轮待跑的 @js 源（阶段 1 暂停/恢复后据此启动阶段 2） */
  private pendingJsSources: BookSource[] = [];
  private activeRunId: number = -1;
  private activeWord: string = '';
  private jsBridge: JsBridgeLike | null = null;
  private keywordStore: SearchKeywordStore = new MemorySearchKeywordStore();
  /** 书源搜索质量统计（成功率/耗时/连续失败；偏好设置未初始化时退化为内存） */
  private sourceQuality: SourceQualityStore = SourceQualityStore.load();
  private listener: SearchListener | null = null;
  private concurrency: number = SEARCH_DEFAULT_CONCURRENCY;
  /**
   * worker 批次号。
   *
   * pause() 只是让 worker「下一轮循环时退出」，而当时它可能正卡在
   * await runOneSource 上；resume() 又立刻按 queue.remaining() 起一批新 worker
   * —— 于是旧的那批醒来时 paused 已变 false，会继续 take()，实际并发翻倍
   * （与「降并发换稳定」的目标相反，峰值统计也会失真）。
   * 每批带号，旧批次发现自己过期就退出。
   */
  private workerEpoch: number = 0;

  /** 本机能力探测结果（页面进入时调 applyDeviceCapacity 填入） */
  private capacity: DeviceSearchCapacity | null = null;

  /* ── 搜索态（页面绑这些） ── */

  /** 见 SearchState */
  state: number = SearchState.IDLE;
  /** 本次关键字 */
  keyword: string = '';
  /** 参与搜索的源总数 */
  totalSources: number = 0;
  /** 已结束的源数（含失败/跳过） */
  finishedSources: number = 0;
  /** 正在飞的源数 */
  runningSources: number = 0;
  /** 成功源数 */
  successCount: number = 0;
  /** 失败源数 */
  failedCount: number = 0;
  /** 无结果源数 */
  emptyCount: number = 0;
  /** 失败源名（错误隔离的可见证据） */
  failedSources: string[] = [];
  /** 去重后的结果（UI 直接 ForEach 这个） */
  results: SearchResultCell[] = [];
  /** 每源进度行 */
  sources: SearchSourceRow[] = [];
  /** 搜索历史（最近使用在前） */
  historyWords: string[] = [];
  /** 热词（有历史时按 usage 取，否则用内置词条） */
  hotWords: string[] = [];
  /** 页面级错误（书源仓储不可用 / 没有书源 …） */
  errorText: string = '';
  /** 本次搜索总耗时（ms） */
  elapsedMs: number = 0;
  /** 本次搜索的并发峰值（调参/自检用） */
  peakConcurrency: number = 0;

  /* ── 内部状态（不进 UI） ── */

  /** 归并键 → 代表 SearchBook 实体（加入书架时用） */
  private rawBooks: Map<string, SearchBook> = new Map();
  /** 归并键 → results 下标 */
  private cellIndex: Map<string, number> = new Map();
  /** 书架查重：bookUrl 集合（只在候选没带 origin 时兜底） */
  private shelfUrls: Set<string> = new Set();
  /** 书架查重：origin\u0001bookUrl 集合（精确身份，避免同名同址异源误判） */
  private shelfSourceKeys: Set<string> = new Set();
  /** 取消标志位（只置位，不抛异常） */
  private cancelRequested: boolean = false;
  /** 轮次号：新一轮搜索让在飞的旧任务静默退出 */
  private runId: number = 0;
  /** 本轮开始时间 */
  private searchStartedAt: number = 0;
  /** 本轮原始结果条数（未去重） */
  private rawBookCount: number = 0;
  /** 上一次收尾汇总 */
  private lastSummary: SearchSummary = new SearchSummary();
  /** 本轮使用的信号量（每轮重建，保证峰值统计只反映本轮） */
  /** 距上次把 sources/results 交给 @Observed 以来结束的源数（UI 批量刷新节流） */
  private sinceUiFlush: number = 0;

  constructor(sourceRepository: BookSourceRepository | null = null,
    bookRepository: BookRepository | null = null) {
    this.sourceRepository = sourceRepository;
    this.bookRepository = bookRepository;
    // 默认就用同步 @js 解释器：页面忘了调 setJsBridge 时，搜索规则里的 @js 段仍能求值
    this.jsBridge = SHARED_JS_EVALUATOR;
    this.fetcher = new AnalyzeUrlFetcher(new JsEvaluatorAdapter(SHARED_JS_EVALUATOR));
  }

  /* ═══════════ 注入 ═══════════ */

  /** 注入 JS 求值器（不注入则 AnalyzeUrl/AnalyzeRule 跳过 JS 段，各自记 warning） */
  setJsBridge(bridge: JsBridgeLike | null): void {
    this.jsBridge = bridge;
    if (!this.fetcherInjected) {
      this.fetcher = new AnalyzeUrlFetcher(bridge === null ? null : new JsEvaluatorAdapter(bridge));
    }
  }

  /** 替换请求实现（单测注入假网络；生产不调） */
  setFetcher(fetcher: SearchFetcher): void {
    this.fetcher = fetcher;
    this.fetcherInjected = true;
  }

  /** 替换关键字存储（默认内存；页面传 RdbSearchKeywordStore.fromProvider()） */
  setKeywordStore(store: SearchKeywordStore): void {
    this.keywordStore = store;
  }

  /** 替换质量统计存储（单测注入；生产默认从 preferences 读取） */
  setSourceQualityStore(store: SourceQualityStore): void {
    this.sourceQuality = store;
  }

  /** 挂 listener（逐步返回的通知出口） */
  setListener(listener: SearchListener | null): void {
    this.listener = listener;
  }

  /** 并发源数（clamp 到 1..SEARCH_MAX_CONCURRENCY） */
  setConcurrency(n: number): void {
    let v: number = Math.floor(n);
    if (v < 1) {
      v = 1;
    }
    if (v > SEARCH_MAX_CONCURRENCY) {
      v = SEARCH_MAX_CONCURRENCY;
    }
    this.concurrency = v;
  }

  /** 当前并发设置 */
  getConcurrency(): number {
    return this.concurrency;
  }

  /** @js 源阶段并发：普通源并发折半（至少 1）。@js 同步解释器 + 同步 HTTP 占主线程，必须克制。 */
  getJsPhaseConcurrency(): number {
    const half: number = Math.floor(this.concurrency / 2);
    return half < 1 ? 1 : half;
  }

  /**
   * 按本机能力自适应并发（页面 aboutToAppear 调一次即可）。
   *
   * 探不到能力时保持原值，不会把用户/默认设置改坏；探测本身不抛。
   */
  applyDeviceCapacity(): DeviceSearchCapacity {
    const cap: DeviceSearchCapacity = deviceSearchCapacity();
    this.capacity = cap;
    this.setConcurrency(cap.concurrency);
    console.info('[Search] 并发自适应：' + cap.reason);
    return cap;
  }

  /** 当前设备能力说明（未探测时返回空串，UI 可不显示） */
  capacityText(): string {
    return this.capacity === null ? '' : this.capacity.reason;
  }

  /* ═══════════ 关键字历史 ═══════════ */

  /** 读历史 + 刷新热词 */
  async loadHistory(): Promise<void> {
    let rows: SearchKeyword[] = [];
    try {
      rows = await this.keywordStore.loadAll();
    } catch (raw) {
      console.warn('[SearchViewModel] 读取搜索历史失败：' + describeError(raw));
      rows = [];
    }
    this.historyWords = this.toWordList(rows, SEARCH_HISTORY_MAX);
    this.hotWords = this.buildHotWords(rows);
  }

  /**
   * 记一次关键字：已有则 usage+1 并刷新 lastUseTime（对齐 legado saveSearchKeyword），
   * 否则插入 usage=1 的新记录。任何失败都只记日志，不影响搜索本身。
   */
  async saveKeyword(keyword: string): Promise<void> {
    const word: string = keyword.trim();
    if (word.length === 0) {
      return;
    }
    const now: number = Date.now();
    try {
      const rows: SearchKeyword[] = await this.keywordStore.loadAll();
      let hit: SearchKeyword | null = null;
      for (let i = 0; i < rows.length; i++) {
        if (rows[i].word === word) {
          hit = rows[i];
          break;
        }
      }
      if (hit === null) {
        const item = new SearchKeyword();
        item.word = word;
        item.usage = 1;
        item.lastUseTime = now;
        await this.keywordStore.upsert(item);
      } else {
        const item: SearchKeyword = hit.clone();
        item.bump(now);
        await this.keywordStore.upsert(item);
      }
      await this.loadHistory();
    } catch (raw) {
      console.warn('[SearchViewModel] 保存搜索历史失败：' + describeError(raw));
    }
  }

  /** 清空历史（热词退回内置词条） */
  async clearHistory(): Promise<void> {
    try {
      await this.keywordStore.clear();
    } catch (raw) {
      console.warn('[SearchViewModel] 清空搜索历史失败：' + describeError(raw));
    }
    this.historyWords = [];
    this.hotWords = this.buildHotWords([]);
  }

  /** SearchKeyword 列表 → 展示用字符串列表（按 lastUseTime 倒序，去重，限长） */
  private toWordList(rows: SearchKeyword[], limit: number): string[] {
    const sorted: SearchKeyword[] = rows.slice();
    sorted.sort((a: SearchKeyword, b: SearchKeyword): number => b.lastUseTime - a.lastUseTime);
    const out: string[] = [];
    for (let i = 0; i < sorted.length; i++) {
      if (out.length >= limit) {
        break;
      }
      const word: string = sorted[i].word.trim();
      if (word.length === 0 || out.indexOf(word) >= 0) {
        continue;
      }
      out.push(word);
    }
    return out;
  }

  /** 热词：历史按 usage 取前 N，历史为空（或不足）时用内置词条补齐 */
  private buildHotWords(rows: SearchKeyword[]): string[] {
    const byUsage: SearchKeyword[] = rows.slice();
    byUsage.sort((a: SearchKeyword, b: SearchKeyword): number => {
      const diff: number = b.usage - a.usage;
      return diff !== 0 ? diff : b.lastUseTime - a.lastUseTime;
    });
    const out: string[] = [];
    for (let i = 0; i < byUsage.length; i++) {
      if (out.length >= SEARCH_HOT_WORD_MAX) {
        break;
      }
      const word: string = byUsage[i].word.trim();
      if (word.length > 0 && out.indexOf(word) < 0) {
        out.push(word);
      }
    }
    for (let i = 0; i < SEARCH_HOT_WORD_PRESETS.length; i++) {
      if (out.length >= SEARCH_HOT_WORD_MAX) {
        break;
      }
      const word: string = SEARCH_HOT_WORD_PRESETS[i];
      if (out.indexOf(word) < 0) {
        out.push(word);
      }
    }
    return out;
  }

  /* ═══════════ 搜索主流程 ═══════════ */

  /**
   * 发起一次多源并发搜索。
   *
   * 语义要点：
   *   · 立刻返回 Promise（不阻塞 UI），但结果/进度是**边跑边推**的（listener + 扁平字段）；
   *   · 每个源在 Semaphore 限流下独立请求，单源失败只进 failedSources，不影响别的源；
   *   · 新一轮搜索会让在飞的旧一轮静默退出（runId 比对），不会把旧结果混进新列表。
   *
   * @param keyword    关键字（会 trim）
   * @param group      只搜某个书源分组（空串 = 不限分组）
   * @param sourceUrls 只搜这些书源（空数组 = 不限具体源）；与 group 同时给出时取交集
   */
  async search(keyword: string, group: string = '', sourceUrls: string[] = []): Promise<SearchSummary> {
    const word: string = keyword.trim();
    this.runId = this.runId + 1;
    const runId: number = this.runId;
    this.resetRunState(word);

    if (word.length === 0) {
      this.errorText = '请输入搜索关键字';
      this.setState(SearchState.IDLE);
      return this.buildSummary(SearchState.IDLE);
    }
    const repo: BookSourceRepository | null = this.sourceRepository;
    if (repo === null) {
      this.errorText = '书源仓储不可用（数据库未初始化）';
      this.setState(SearchState.FINISHED);
      this.lastSummary = this.buildSummary(SearchState.FINISHED);
      this.notifyFinished();
      return this.lastSummary;
    }

    this.setState(SearchState.SEARCHING);
    this.searchStartedAt = Date.now();

    // 先把「搜索中」这一帧交给 UI：下面读几千个书源是重活，不让界面看着像死了
    await yieldToUi();

    // ① 取启用的书源（权重高的先跑）
    let enabled: BookSource[] = [];
    try {
      enabled = await SearchViewModel.enabledSourcesForSearch(repo);
    } catch (raw) {
      this.errorText = '读取书源失败：' + describeError(raw);
      this.setState(SearchState.FINISHED);
      this.lastSummary = this.buildSummary(SearchState.FINISHED);
      this.notifyFinished();
      return this.lastSummary;
    }
    if (this.isStale(runId)) {
      // 期间用户又搜了别的词：这一轮直接作废（不抛异常）
      return this.lastSummary;
    }

    // ② 过滤分组 + 建进度行（分片让出，避免 3700 行一次性占满主线程）
    const planned: BookSource[] = this.filterSources(enabled, group, sourceUrls);
    // 同权重下按历史搜索质量排序；连续失败源软熔断排到末尾，权重仍是第一优先
    planned.sort((a: BookSource, b: BookSource): number => {
      return compareSourcesByQuality(a, b, this.sourceQuality);
    });
    const runnable: BookSource[] = [];
    const rows: SearchSourceRow[] = [];
    for (let i = 0; i < planned.length; i++) {
      const source: BookSource = planned[i];
      const row = new SearchSourceRow(source.bookSourceUrl, source.bookSourceName);
      if (source.searchUrl.trim().length === 0) {
        row.status = SearchSourceStatus.SKIPPED;
        row.error = '缺少搜索地址';
      } else {
        runnable.push(source);
      }
      rows.push(row);
      if ((i + 1) % STARTUP_YIELD_EVERY === 0) {
        await yieldToUi();
      }
    }
    this.sources = rows;
    this.totalSources = rows.length;
    this.recount();
    this.publishSources();

    if (rows.length === 0) {
      this.errorText = group.trim().length > 0 ? `分组「${group.trim()}」里没有启用的书源` : '没有启用的书源';
      this.elapsedMs = Date.now() - this.searchStartedAt;
      this.setState(SearchState.FINISHED);
      this.lastSummary = this.buildSummary(SearchState.FINISHED);
      this.notifyFinished();
      return this.lastSummary;
    }

    // ③ 书架查重索引（失败不影响搜索）
    await this.loadShelfIndex();
    if (this.isStale(runId)) {
      return this.lastSummary;
    }

    // ④ 分两阶段调度：普通源先跑（用户先看到结果），@js 源后跑（低并发、避免 GC 风暴）。
    // @js 源的同步解释器 + 同步 HTTP 占主线程，和普通源高并发叠在一起会把主线程堵死。
    // 拆开后：普通源快速给出体验，@js 源在后台低并发慢慢跑，卡也只是慢不闪退。
    const normalSources: BookSource[] = [];
    const jsSources: BookSource[] = [];
    for (let i = 0; i < runnable.length; i++) {
      if (sourceUsesJsSearch(runnable[i])) {
        jsSources.push(runnable[i]);
      } else {
        normalSources.push(runnable[i]);
      }
    }
    this.activeRunId = runId;
    this.activeWord = word;
    this.jsPhaseActive = false;
    this.pendingJsSources = jsSources;

    // 阶段 1：普通源，正常并发
    if (normalSources.length > 0) {
      const queue: SearchWorkQueue = new SearchWorkQueue(normalSources);
      this.workQueue = queue;
      const workerCount: number = Math.min(this.concurrency, normalSources.length);
      const workers: Promise<void>[] = [];
      for (let w = 0; w < workerCount; w++) {
        workers.push(this.searchWorker(queue, runId, this.workerEpoch));
      }
      await Promise.all(workers);
    }
    // 阶段 2：@js 源，相对低并发（并发数折半，至少 1；high 机型 = 6）。
    // 注：注释此前写的是「最多 2」，实现早已改成折半（commit 8e5ff70）——
    // 这里以实现为准写清楚，避免后续按旧注释误判并发规模。
    // 暂停期间不启动第二阶段；用户返回后 resume() 会接着跑。
    if (jsSources.length > 0 && !this.paused && !this.cancelRequested && !this.isStale(runId)) {
      this.jsPhaseActive = true;
      this.pendingJsSources = [];
      const jsQueue: SearchWorkQueue = new SearchWorkQueue(jsSources);
      this.workQueue = jsQueue;
      const jsWorkers: number = Math.min(this.getJsPhaseConcurrency(), jsSources.length);
      const workers: Promise<void>[] = [];
      for (let w = 0; w < jsWorkers; w++) {
        workers.push(this.searchWorker(jsQueue, runId, this.workerEpoch));
      }
      await Promise.all(workers);
      this.jsPhaseActive = false;
    }

    // 暂停中（用户进详情页）workers 只是暂时退出，队列还在；
    // 这里不能收尾，等 resume() 跑完剩余源后再收尾。
    if (this.paused) {
      return this.lastSummary;
    }
    return await this.finishSearch(runId, word, this.concurrency);
  }

  /** 搜索收尾：暂停恢复后也走这里，保证统计/汇总/历史一致 */
  private async finishSearch(runId: number, word: string, workerCount: number): Promise<SearchSummary> {
    if (this.isStale(runId) || this.paused) {
      return this.lastSummary;
    }
    this.workQueue = null;
    this.activeRunId = -1;
    this.elapsedMs = Date.now() - this.searchStartedAt;
    this.peakConcurrency = workerCount;
    this.runningSources = 0;
    const finalState: number = this.cancelRequested ? SearchState.CANCELLED : SearchState.FINISHED;
    this.setState(finalState);
    // 收尾强制把攒在缓冲里的最后一批结果交给 UI（节流可能导致最后 <12 个源没提交）
    this.flushUiArrays();
    this.lastSummary = this.buildSummary(finalState);
    await this.saveKeyword(word);
    this.sourceQuality.save();
    this.notifyFinished();
    return this.lastSummary;
  }

  /** worker 循环：串行取源，直到队列空 / 取消 / 被新一轮接管 */
  private async searchWorker(queue: SearchWorkQueue, runId: number,
    epoch: number = -1): Promise<void> {
    while (true) {
      // 批次过期 → 让位给 resume() 起的那批（否则会与新 worker 同抢队列）
      if (epoch >= 0 && epoch !== this.workerEpoch) {
        return;
      }
      if (this.isStale(runId) || this.cancelRequested || this.paused) {
        return;
      }
      const source: BookSource | null = queue.take();
      if (source === null) {
        return;
      }
      await this.runOneSource(source, runId);
    }
  }

  /**
   * 暂停：保留队列与已完成结果，只取消在飞请求。
   * 与 cancel() 的区别是 PENDING/RUNNING 源不写「已取消」终态，返回后可继续。
   */
  pause(): void {
    if (this.state !== SearchState.SEARCHING || this.paused) {
      return;
    }
    this.paused = true;
    for (let i = 0; i < this.activeTokens.length; i++) {
      this.activeTokens[i].cancel();
    }
    this.activeTokens = [];
    for (let i = 0; i < this.sources.length; i++) {
      const row: SearchSourceRow = this.sources[i];
      if (row.status === SearchSourceStatus.RUNNING) {
        row.status = SearchSourceStatus.PENDING;
        row.error = '';
      }
    }
    this.flushUiArrays();
    console.info('[Search] 已暂停，队列与已完成结果保留');
  }

  /** 恢复：从保留的队列继续跑剩余源，完成后统一收尾 */
  resume(): void {
    // 先推进批次号：旧批 worker 醒来后会看到自己过期并退出，
    // 避免「旧批 + 新批」同时抢队列导致并发翻倍
    this.workerEpoch++;
    if (!this.paused) {
      return;
    }
    this.paused = false;
    const queue: SearchWorkQueue | null = this.workQueue;
    const runId: number = this.activeRunId;
    const word: string = this.activeWord;
    if (queue === null) {
      return;
    }
    const workerCount: number = Math.min(this.jsPhaseActive ? this.getJsPhaseConcurrency() : this.concurrency, queue.remaining());
    const workers: Promise<void>[] = [];
    for (let w = 0; w < workerCount; w++) {
      workers.push(this.searchWorker(queue, runId, this.workerEpoch));
    }
    Promise.all(workers).then(async (): Promise<void> => {
      // 阶段 1 恢复完成且还有 @js 源没跑 → 接着启动低并发阶段 2
      if (!this.jsPhaseActive && this.pendingJsSources.length > 0 && !this.cancelRequested &&
          !this.paused && !this.isStale(runId)) {
        this.jsPhaseActive = true;
        const jsSources: BookSource[] = this.pendingJsSources;
        this.pendingJsSources = [];
        const jsQueue: SearchWorkQueue = new SearchWorkQueue(jsSources);
        this.workQueue = jsQueue;
        const jsWorkers: number = Math.min(this.getJsPhaseConcurrency(), jsSources.length);
        const w2: Promise<void>[] = [];
        for (let k = 0; k < jsWorkers; k++) {
          w2.push(this.searchWorker(jsQueue, runId, this.workerEpoch));
        }
        await Promise.all(w2);
        this.jsPhaseActive = false;
      }
      this.finishSearch(runId, word, workerCount);
    }).catch((raw: ESObject): void => {
      console.warn('[Search] 恢复搜索失败: ' + `${raw}`);
    });
    console.info('[Search] 已恢复，剩余 ' + queue.remaining() + ' 源');
  }

  /** 当前是否处于暂停态 */
  isPaused(): boolean {
    return this.paused;
  }

  /**
   * 取消：置标志 + destroy 在飞请求 + 丢弃未启动的队列。
   * 不抛异常；已返回的结果保留，RUNNING 的源由 runOneSource 自己结算为「已取消」。
   */
  cancel(): void {
    if (this.state !== SearchState.SEARCHING) {
      return;
    }
    this.paused = false;
    this.workQueue = null;
    this.pendingJsSources = [];
    this.cancelRequested = true;
    // 立刻销毁在飞请求，不等 connect 10s / read 20s 自然超时
    for (let i = 0; i < this.activeTokens.length; i++) {
      this.activeTokens[i].cancel();
    }
    this.activeTokens = [];
    // 未开跑的源也要有终态，否则进度面板永远停在「等待」
    let newlySkipped: number = 0;
    for (let i = 0; i < this.sources.length; i++) {
      const row: SearchSourceRow = this.sources[i];
      if (row.status === SearchSourceStatus.PENDING) {
        row.status = SearchSourceStatus.SKIPPED;
        row.error = '已取消';
        newlySkipped++;
      }
    }
    if (newlySkipped > 0) {
      this.finishedSources = this.finishedSources + newlySkipped;
      this.sinceUiFlush = this.sinceUiFlush + newlySkipped;
    }
    this.setState(SearchState.CANCELLED);
    this.flushUiArrays();
    this.publishResults();
  }

  /** 是否正在搜索 */
  isSearching(): boolean {
    return this.state === SearchState.SEARCHING;
  }

  /** 回到初始态（进页面 / 清空关键字时用） */
  reset(): void {
    this.cancelRequested = false;
    this.runId = this.runId + 1;
    this.resetRunState('');
    this.setState(SearchState.IDLE);
  }

  /* ═══════════ 单源请求链 ═══════════ */

  /**
   * 单源搜索：AnalyzeUrl 发请求 → AnalyzeRule 解析 ruleSearch → SearchBook[] → 归并。
   * 全程不抛异常（失败写进 row + failedSources），保证一个源炸不影响其他源。
   */
  private async runOneSource(source: BookSource, runId: number): Promise<void> {
    const row: SearchSourceRow | null = this.rowOf(source.bookSourceUrl);
    if (row === null) {
      return;
    }
    if (this.isStale(runId)) {
      return;
    }
    if (this.paused) {
      // 暂停时这个源已从队列取出但请求被取消，退回队列等 resume 重跑，
      // 不写终态、不 settle，已完成的结果全部保留
      if (this.workQueue !== null) {
        this.workQueue.requeue(source);
      }
      row.status = SearchSourceStatus.PENDING;
      row.error = '';
      return;
    }
    if (this.cancelRequested) {
      row.status = SearchSourceStatus.SKIPPED;
      row.error = '已取消';
      this.settle(row, 0, runId);
      return;
    }

    row.status = SearchSourceStatus.RUNNING;
    // 进入 RUNNING 不 recount / 不 slice sources：两者全表 O(n) 在每个源起跑时都会
    // 退化成 O(n²)，是主线程卡死热点。row 是原地修改对象，批量提交时会一并带到 UI；
    // runningSources 在 flush 时由 recount() 精确对账。

    const started: number = Date.now();
    let resp: SearchResponse;
    const cancellation: RequestCancellation = new RequestCancellation();
    this.activeTokens.push(cancellation);
    try {
      resp = await this.fetcher.fetch(this.buildRequest(source), cancellation);
    } catch (raw) {
      resp = SearchResponse.failure('请求异常：' + describeError(raw));
    } finally {
      // 请求已结束：令牌必须摘掉，否则数组随 4000 个源无限增长
      const tokenIdx: number = this.activeTokens.indexOf(cancellation);
      if (tokenIdx >= 0) {
        this.activeTokens.splice(tokenIdx, 1);
      }
    }
    const elapsed: number = resp.elapsedMs > 0 ? resp.elapsedMs : Date.now() - started;

    if (this.isStale(runId)) {
      // 新一轮搜索已接管：本轮结果不再写入（避免串台）
      return;
    }
    // 请求是被 pause / cancel 主动取消的（取消后 fetch 返回「请求异常：已取消」）。
    //
    // 只按 `this.paused` 判断是不够的：从详情页返回时 resume() 有 600ms 延迟，
    // 被取消的那个请求如果在这之后才落地，paused 已经变回 false，于是落到下面
    // 「!resp.ok」把它记成 FAILED，而且不回队列 —— 这个源这一轮就永久丢了
    // （用户看到的是「某个源莫名失败：请求异常：已取消」）。
    if (cancellation.cancelled) {
      if (!this.cancelRequested && !this.isStale(runId)) {
        if (this.workQueue !== null) {
          this.workQueue.requeue(source);
        }
        row.status = SearchSourceStatus.PENDING;
        row.error = '';
        return;
      }
    }
    if (this.paused) {
      // 请求是在等待期间被暂停的：结果丢弃、源退回队列，不记失败
      if (this.workQueue !== null) {
        this.workQueue.requeue(source);
      }
      row.status = SearchSourceStatus.PENDING;
      row.error = '';
      return;
    }
    if (this.cancelRequested) {
      row.status = SearchSourceStatus.SKIPPED;
      row.error = '已取消';
      this.settle(row, elapsed, runId);
      return;
    }
    if (!resp.ok) {
      row.status = SearchSourceStatus.FAILED;
      row.error = resp.error.length > 0 ? resp.error : '请求失败';
      this.settle(row, elapsed, runId);
      return;
    }
    if (resp.body.trim().length === 0) {
      row.status = SearchSourceStatus.FAILED;
      row.error = '响应为空';
      this.settle(row, elapsed, runId);
      return;
    }

    let books: SearchBook[] = [];
    try {
      books = await this.parseSourceResult(source, resp, row);
    } catch (raw) {
      row.status = SearchSourceStatus.FAILED;
      row.error = '解析失败：' + describeError(raw);
      this.settle(row, elapsed, runId);
      return;
    }
    // ⚠ 这一处是解析（可挂数秒）之后唯一的写回入口，必须同时查代际：
    // cancelRequested 在新一轮 resetRunState() 里会被重置为 false，
    // 旧任务因此能绕过「取消」检查直接 mergeBooks 到新轮的 results 里
    // —— 表现是搜 A 再搜 B，B 的列表里混进 A 的书。
    if (this.isStale(runId)) {
      return;
    }
    if (this.cancelRequested) {
      row.status = SearchSourceStatus.SKIPPED;
      row.error = '已取消';
      this.settle(row, elapsed, runId);
      return;
    }
    if (books.length === 0) {
      if (row.warnCount > 0) {
        // 有规则求值告警却一条没解析出来：更可能是脚本/规则失效，而不是没这本书
        row.status = SearchSourceStatus.FAILED;
        row.error = `规则执行出错（${row.warnCount} 处告警），可能是书源脚本失效`;
      } else {
        row.status = SearchSourceStatus.EMPTY;
      }
      this.settle(row, elapsed, runId);
      return;
    }

    this.mergeBooks(books);
    this.rawBookCount = this.rawBookCount + books.length;
    row.bookCount = books.length;
    row.status = SearchSourceStatus.SUCCESS;
    this.settle(row, elapsed, runId);
  }

  /** 组装单源请求（header 走 BookSource.getHeaderMap，变量走 getVariable 的 JSON） */
  private buildRequest(source: BookSource): SearchRequest {
    const request = new SearchRequest();
    request.ruleUrl = source.searchUrl;
    request.sourceUrl = source.bookSourceUrl;
    request.sourceName = source.bookSourceName;
    request.key = this.keyword;
    request.page = SEARCH_DEFAULT_PAGE;
    request.limiterKey = source.bookSourceUrl;
    request.concurrentRate = source.concurrentRate;
    try {
      request.headerMap = source.getHeaderMap(DEFAULT_USER_AGENT);
    } catch (raw) {
      console.warn(`[SearchViewModel] 书源请求头解析失败（${source.bookSourceName}）：` + describeError(raw));
      request.headerMap = new Map<string, string>();
    }
    try {
      request.variables = parseStringMap(source.getVariable());
    } catch (raw) {
      request.variables = new Map<string, string>();
    }
    return request;
  }

  /**
   * 解析单源响应：ruleSearch 的 bookList 取节点集，逐条读字段构造成 SearchBook。
   *
   * 字段顺序与 legado analyzeSearch 一致：name / author / kind / wordCount /
   * lastChapter / intro / coverUrl / bookUrl。
   */
  private async parseSourceResult(source: BookSource, resp: SearchResponse,
    row: SearchSourceRow | null = null): Promise<SearchBook[]> {
    const books: SearchBook[] = [];
    const searchRule: SearchRule = source.ruleSearch;
    const rawListRule: string = searchRule.bookList.trim();
    if (rawListRule.length === 0) {
      // 没有列表规则 = 这不是「搜索结果页」型书源，无法解析
      return books;
    }
    // 上游 BookList：bookList 以 '-' 开头表示结果倒序，'+' 仅剥控制符
    const reverseList: boolean = rawListRule.startsWith('-');
    const listRule: string = (reverseList || rawListRule.startsWith('+'))
      ? rawListRule.substring(1).trim() : rawListRule;
    const listAnalyzer = new AnalyzeRule(this.jsBridge);
    listAnalyzer.setRuleName(source.bookSourceName);
    JsObjects.inject(listAnalyzer, source, null, null);
    // 注入源级 cookie / header：书源 @js 里的 java.getCookie()、java.getHeaderMap() 靠它
    injectSourceContext(listAnalyzer, source);
    listAnalyzer.setContent(resp.body, source.bookSourceUrl);
    if (resp.finalUrl.length > 0) {
      listAnalyzer.setRedirectUrl(resp.finalUrl);
    }
    const items: ESObject[] = listAnalyzer.getElements(listRule);
    if (reverseList) {
      items.reverse();
    }
    // 把规则求值告警数带回去（@js 失败是 warn 不抛错，没有这个计数就看不出源坏了）
    if (row !== null) {
      row.warnCount = listAnalyzer.getWarnings().length;
    }
    const bookType: number = bookTypeOfSourceType(source.bookSourceType);
    // 单源 item 上限：病态源可能返回上千条目，每条目要同步求值多条 @js 规则，
    // 几千次 @js 求值 + 异常构造会占满主线程（真机 THREAD_BLOCK_6S 被杀）。
    // 搜索结果本来就有全局上限，超过 300 条对用户也无意义。
    const itemLimit: number = items.length > 300 ? 300 : items.length;
    // 单源有效书上限：每个 item 会跑多条 @js 规则（部分含同步 HTTP），
    // 病态源几百 item 会累积上千次同步调用。搜索结果全局也会截断，
    // 单源留 60 本足够用户挑；到量提前收，避免主线程被单一源拖死。
    const maxBooksPerSource: number = 60;
    for (let i = 0; i < itemLimit; i++) {
      if (books.length >= maxBooksPerSource) {
        break;
      }
      // 分片让出：连续同步 @js 求值 + 同步 HTTP 会占满主线程，GC 没有运行窗口，
      // 累积到 6s 就被系统 THREAD_BLOCK 杀掉。每 15 条让出一次事件循环，
      // GC 得以在间隙回收短命对象（解释器实例/异常/正则结果），界面也能保持响应。
      if (i > 0 && i % 15 === 0) {
        await yieldToUi();
      }
      const item: ESObject = items[i];
      // 每条结果用独立 analyzer：@put:{...} 写出的变量必须按结果隔离，
      // 复用同一个实例时上一本的变量会串到下一本（喜马拉雅 book=albumId 就是这种写法）。
      const rule = new AnalyzeRule(this.jsBridge);
      rule.setRuleName(source.bookSourceName);
      JsObjects.inject(rule, source, null, null);
      injectSourceContext(rule, source);
      rule.setContent(resp.body, source.bookSourceUrl);
      if (resp.finalUrl.length > 0) {
        rule.setRedirectUrl(resp.finalUrl);
      }
      const book = new SearchBook();
      // 搜索阶段 @put 出的变量写回书实体，加入书架后 ruleBookInfo.tocUrl
      // 里的 @get:{book} 才能还原 albumId（否则得到 albumId= 的空目录地址）
      rule.setVariableStore(book as RuleVariableStore);
      // 剥 HTML：有些书源的 name 规则取的是 innerHTML（`tag.a` 而非 `tag.a@text`），
      // 书名会带成 `<em class="keyword">斗罗</em>大陆`（5Sing 等源真机实测）。
      // 在显示层兜底比要求每个源写对更现实；delHtmlTag 有纯文本快路径，几乎无开销。
      const name: string = StringUtils.delHtmlTag(rule.getString(searchRule.name, item)).trim();
      if (name.length === 0) {
        continue;
      }
      const bookUrl: string = this.readUrlField(rule, searchRule.bookUrl, item);
      if (bookUrl.length === 0) {
        // 没有详情地址的结果无法打开，也不该进书架
        continue;
      }
      book.name = name;
      book.author = StringUtils.delHtmlTag(rule.getString(searchRule.author, item)).trim();
      book.kind = StringUtils.delHtmlTag(rule.getString(searchRule.kind, item)).trim();
      book.wordCount = StringUtils.delHtmlTag(rule.getString(searchRule.wordCount, item)).trim();
      book.latestChapterTitle =
        StringUtils.delHtmlTag(rule.getString(searchRule.lastChapter, item)).trim();
      book.intro = StringUtils.delHtmlTag(rule.getString(searchRule.intro, item)).trim();
      book.coverUrl = this.readUrlField(rule, searchRule.coverUrl, item);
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

  /**
   * 读一个「地址型」字段：先用 getString 拿原文，再补成绝对地址。
   *
   * 不用 `getStringAsUrl` 的原因：它在规则取不到值时会回退到 baseUrl，
   * 在列表场景下那会造出一堆指向搜索页本身的假地址；这里取不到就当没有。
   */
  private readUrlField(rule: AnalyzeRule, ruleText: string, item: ESObject): string {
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

  /* ═══════════ 结果过滤（对照上游 SearchScreen 的类型筛选与精确搜索） ═══════════ */

  /** 类型过滤：-1 全部 / 8 文本 / 32 有声 / 64 漫画 */
  typeFilter: number = -1;

  /** 精确搜索：书名必须完全等于关键词（忽略大小写与首尾空白） */
  precisionSearch: boolean = false;

  /**
   * 按当前过滤条件筛过的结果，**按与关键字的相关度排序**（相关度高的在前）。
   *
   * 只对返回的副本排序，不动 this.results —— 后者被 cellIndex（归并去重）按下标
   * 引用，重排会让后续 `results[existing]` 指错行。
   */
  /**
   * 单条结果是否通过当前过滤（类型 + 精确搜索）。
   *
   * 全量刷新走 filteredResults()，搜索中的增量追加也**必须**用这一套判断 ——
   * 增量以前直接从 results 里切片追加，完全不过滤，于是开着「仅文本」时
   * 新到的书照样出现在列表里。
   */
  passesFilter(cell: SearchResultCell): boolean {
    if (this.typeFilter > 0 && cell.bookType !== this.typeFilter) {
      return false;
    }
    const key: string = this.keyword.trim();
    if (this.precisionSearch && key.length > 0
      && cell.name.trim().toLowerCase() !== key.toLowerCase()) {
      return false;
    }
    return true;
  }

  filteredResults(): SearchResultCell[] {
    const key: string = this.keyword.trim();
    const scored: ScoredResultCell[] = [];
    for (let i = 0; i < this.results.length; i++) {
      const cell: SearchResultCell = this.results[i];
      // 条件抽到 passesFilter()：增量追加那条路径也要用同一套判断，
      // 否则搜索进行中新到的书会绕过「仅文本 / 精确搜索」直接上屏。
      if (!this.passesFilter(cell)) {
        continue;
      }
      const item = new ScoredResultCell();
      item.cell = cell;
      item.score = searchRelevanceScore(cell.name, cell.author, key);
      item.order = i;
      scored.push(item);
    }
    if (key.length === 0 || scored.length <= 1) {
      const plain: SearchResultCell[] = [];
      for (let i = 0; i < scored.length; i++) {
        plain.push(scored[i].cell);
      }
      return plain;
    }
    scored.sort((a: ScoredResultCell, b: ScoredResultCell): number => {
      if (a.score !== b.score) {
        return b.score - a.score;
      }
      // 同分：来源多的（在多个站都能读到，可用性更高）优先。
      // 「书名长度」已经计进 score 的扣分里，这里不再用原始 length 二次比较 ——
      // 原始书名可能带空格/书名号，会把同分的两条排出反直觉的顺序。
      if (a.cell.originCount !== b.cell.originCount) {
        return b.cell.originCount - a.cell.originCount;
      }
      return a.order - b.order;
    });
    const out: SearchResultCell[] = [];
    for (let i = 0; i < scored.length; i++) {
      out.push(scored[i].cell);
    }
    return out;
  }

  /* ═══════════ 归并去重 ═══════════ */

  /**
   * 把一批 SearchBook 归并进 results：同名同作者算一本，记来源数，补空字段。
   * @returns 新增的展示行数（老书被判为重复，只累加 originCount）
   */
  private mergeBooks(books: SearchBook[]): number {
    let added: number = 0;
    for (let i = 0; i < books.length; i++) {
      const book: SearchBook = books[i];
      const cell: SearchResultCell = this.toCell(book);
      const key: string = cell.mergeKey();
      const existing: number | undefined = this.cellIndex.get(key);
      if (existing === undefined) {
        if (this.results.length >= SEARCH_MAX_RESULTS) {
          // 到上限后只丢新增行：已入列的照常合并来源、进度和统计照常走完
          if (!this.resultLimitLogged) {
            console.warn(`[Search] 结果达到上限 ${SEARCH_MAX_RESULTS} 条，后续新书不再入列`);
            this.resultLimitLogged = true;
          }
          continue;
        }
        this.cellIndex.set(key, this.results.length);
        this.results.push(cell);
        this.rawBooks.set(key, book);
        added = added + 1;
        continue;
      }
      const target: SearchResultCell = this.results[existing];
      target.absorb(book);
    }
    return added;
  }

  /** SearchBook → 展示行（含书架查重结果） */
  private toCell(book: SearchBook): SearchResultCell {
    const cell = new SearchResultCell();
    cell.name = book.name;
    cell.author = book.author;
    cell.kind = book.kind;
    cell.wordCount = book.wordCount;
    cell.latestChapterTitle = book.latestChapterTitle;
    cell.intro = book.intro;
    cell.coverUrl = book.coverUrl;
    cell.bookUrl = book.bookUrl;
    cell.origin = book.origin;
    cell.originName = book.originName;
    cell.originCount = 1;
    cell.origins = [book.origin];
    cell.originNames = [book.originName];
    cell.sources = book.origin.length > 0 ? [SearchOriginEntry.of(book)] : [];
    cell.respondTime = book.respondTime;
    cell.originOrder = book.originOrder;
    cell.time = book.time;
    cell.inShelf = this.isInShelf(book);
    cell.bookType = book.type > 0 ? book.type : 8;
    return cell;
  }

  /**
   * 书架查重：只认「来源 + 详情地址」。
   *
   * 以前这里还按「书名 + 作者」兜底，导致别的源的同名书、甚至同址异源的书
   * 都显示「已在书架」，点进去又落到书架里那本书上。书名相同不等于同一本书。
   */
  private isInShelf(book: SearchBook): boolean {
    if (book.bookUrl.length === 0) {
      return false;
    }
    if (book.origin.length > 0) {
      return this.shelfSourceKeys.has(shelfKeyOf(book.origin, book.bookUrl));
    }
    // 老数据 / 测试替身可能没带 origin，此时才退化为纯地址匹配
    return this.shelfUrls.has(book.bookUrl);
  }

  /**
   * 取书架可见的书。
   *
   * 优先 `BookRepository.getPublicShelfBooks()`（公开分组 + 非 notShelf）；
   * 拿不到该方法时退回 `getAllBooks()`（测试里的假仓储、老的实现）。
   * 注意：这层兜底只是为了让注入点保持宽松，生产路径一定走前者。
   */
  private static async visibleShelfBooks(repo: BookRepository): Promise<Book[]> {
    const anyRepo: ESObject = repo as ESObject;
    if (typeof anyRepo.getPublicShelfBooks === 'function') {
      return await repo.getPublicShelfBooks() as Book[];
    }
    return await repo.getAllBooks();
  }

  /**
   * 取启用书源：优先用「搜索投影」（只解析 ruleSearch），拿不到时退回完整读取。
   *
   * 兜底分支只是为了让测试里的假仓储（未实现新方法）继续可用；生产路径一定走
   * 前者 —— 3700 个源 × 6 段规则 JSON 的解析正是点搜索后卡顿的来源。
   */
  private static async enabledSourcesForSearch(repo: BookSourceRepository): Promise<BookSource[]> {
    const anyRepo: ESObject = repo as ESObject;
    if (typeof anyRepo.getEnabledSourcesForSearch === 'function') {
      return await repo.getEnabledSourcesForSearch() as BookSource[];
    }
    return await repo.getEnabledSources();
  }

  /** 载入书架查重索引（失败只记日志：查重不准不影响搜索） */
  private async loadShelfIndex(): Promise<void> {
    const repo: BookRepository | null = this.bookRepository;
    this.shelfUrls = new Set<string>();
    this.shelfSourceKeys = new Set<string>();
    if (repo === null) {
      return;
    }
    try {
      // 用「书架可见」口径而不是全表：全表含私有分组与 notShelf 的书，
      // 它们用户在书架上看不到，却会被判成「已在书架」（见 getPublicShelfBooks 注释）
      const books = await SearchViewModel.visibleShelfBooks(repo);
      for (let i = 0; i < books.length; i++) {
        // 书架很大时同样分片让出（和建进度行一个道理）
        if (i > 0 && i % STARTUP_YIELD_EVERY === 0) {
          await yieldToUi();
        }
        // ⚠ 必须跳过「不在书架」的书：books 表里有带 notShelf 位（1024）的行
        // （缓存下载、从书单/发现打开但没加进书架的书等），书架列表本身是用
        // BookDao.filterNotShelfItem 过滤掉的。这里若不过滤，那些书会让搜索结果
        // 里**同书同源的一整批**都显示「已在书架」（用户看不到它们在书架里）。
        if (books[i].isNotShelf()) {
          continue;
        }
        // 空地址不参与查重：库里若有 bookUrl 为空的行，不跳过的话
        // 会把所有 bookUrl 为空的候选一并判成已在书架
        if (books[i].bookUrl.length > 0) {
          this.shelfUrls.add(books[i].bookUrl);
          // 来源为空的历史行只能按地址兜底；正常行一律按「来源 + 地址」精确匹配
          if (books[i].origin.length > 0) {
            this.shelfSourceKeys.add(shelfKeyOf(books[i].origin, books[i].bookUrl));
          }
        }
      }
    } catch (raw) {
      console.warn('[SearchViewModel] 书架查重索引载入失败：' + describeError(raw));
    }
  }

  /* ═══════════ 加入书架 ═══════════ */

  /**
   * 把某条结果（代表来源）加入书架。
   * @param cell    结果行
   * @param groupId 书架分组（0 = 默认分组）
   * @returns 是否成功；失败原因写进 errorText 并返回 false（不抛）
   */
  async addToShelf(cell: SearchResultCell, groupId: number = 0): Promise<boolean> {
    const repo: BookRepository | null = this.bookRepository;
    if (repo === null) {
      this.errorText = '书籍仓储不可用（数据库未初始化）';
      return false;
    }
    const book: SearchBook | undefined = this.rawBooks.get(cell.mergeKey());
    if (book === undefined) {
      this.errorText = '这条结果没有可用的书源数据，请重新搜索';
      return false;
    }
    try {
      await repo.addSearchBook(book, [], groupId);
      cell.inShelf = true;
      this.shelfUrls.add(book.bookUrl);
      if (book.origin.length > 0) {
        this.shelfSourceKeys.add(shelfKeyOf(book.origin, book.bookUrl));
      }
      // 单次操作：立即提交，让「已在书架」徽标马上刷新
      this.flushUiArrays();
      this.publishResults();
      return true;
    } catch (raw) {
      this.errorText = '加入书架失败：' + describeError(raw);
      return false;
    }
  }

  /* ═══════════ 取源 ═══════════ */

  /** 启用源 → 按分组过滤 → 权重排序（纯内存，可单测） */
  /**
   * 列出启用书源里出现过的分组名（去重 + 排序），供「搜索范围」选择。
   *
   * 与 filterSources 的 hasGroup 判定同源（都走 bookSourceGroup 分割），
   * 所以不会出现「选了某个分组却一本都搜不到」。
   */
  async listSourceGroups(): Promise<string[]> {
    const repo: BookSourceRepository | null = this.sourceRepository;
    if (repo === null) {
      return [];
    }
    let enabled: BookSource[] = [];
    try {
      // 也走搜索投影：分组选择器只读 bookSourceGroup，没必要解析全部规则
      enabled = await SearchViewModel.enabledSourcesForSearch(repo);
    } catch (raw) {
      return [];
    }
    const names: string[] = [];
    for (let i = 0; i < enabled.length; i++) {
      const raw: string = enabled[i].bookSourceGroup;
      if (raw.length === 0) {
        continue;
      }
      const parts: string[] = splitNotBlank(raw, GROUP_SPLIT_REGEX);
      for (let j = 0; j < parts.length; j++) {
        if (names.indexOf(parts[j]) < 0) {
          names.push(parts[j]);
        }
      }
    }
    names.sort((a: string, b: string): number => a.localeCompare(b));
    return names;
  }

  private filterSources(enabled: BookSource[], group: string, sourceUrls: string[]): BookSource[] {
    const target: string = group.trim();
    const onlyThese: boolean = sourceUrls.length > 0;
    const out: BookSource[] = [];
    for (let i = 0; i < enabled.length; i++) {
      const source: BookSource = enabled[i];
      if (!source.enabled) {
        continue;
      }
      if (target.length > 0 && !source.hasGroup(target)) {
        continue;
      }
      if (onlyThese && sourceUrls.indexOf(source.bookSourceUrl) < 0) {
        continue;
      }
      out.push(source);
    }
    out.sort(compareSourceOrder);
    return out;
  }

  /** 取启用书源的「名称 + URL」全量列表，供搜索范围弹窗检索。
   *  不能截断：用户有几千个源，按名称排序后靠后的源（如「爱漫客栈」）
   *  会被截掉，过滤框就永远搜不到。加载在打开弹窗时异步进行，不阻塞首屏。 */
  async listEnabledSourceOptions(): Promise<SourceOption[]> {
    const repo: BookSourceRepository | null = this.sourceRepository;
    if (repo === null) {
      return [];
    }
    const enabled: BookSource[] = await SearchViewModel.enabledSourcesForSearch(repo);
    const out: SourceOption[] = [];
    for (let i = 0; i < enabled.length; i++) {
      if (enabled[i].enabled) {
        const option: SourceOption = { name: enabled[i].bookSourceName, url: enabled[i].bookSourceUrl };
        out.push(option);
      }
    }
    out.sort((a: SourceOption, b: SourceOption): number => a.name.localeCompare(b.name));
    return out;
  }

  /* ═══════════ 状态与计数 ═══════════ */

  /** 重置本轮所有可变状态（不动历史/热词） */
  private resetRunState(word: string): void {
    // 新一轮开始前销毁上一轮遗留请求（正常路径已清空，取消/异常时兜底）
    for (let i = 0; i < this.activeTokens.length; i++) {
      this.activeTokens[i].cancel();
    }
    this.activeTokens = [];
    this.resultLimitLogged = false;
    this.cancelRequested = false;
    this.paused = false;
    this.workQueue = null;
    this.activeRunId = -1;
    this.activeWord = '';
    this.keyword = word;
    this.errorText = '';
    this.state = SearchState.IDLE;
    this.totalSources = 0;
    this.finishedSources = 0;
    this.runningSources = 0;
    this.successCount = 0;
    this.failedCount = 0;
    this.emptyCount = 0;
    this.failedSources = [];
    this.failedNames.clear();
    this.results = [];
    this.sources = [];
    this.elapsedMs = 0;
    this.peakConcurrency = 0;
    this.rawBooks = new Map<string, SearchBook>();
    this.cellIndex = new Map<string, number>();
    this.rawBookCount = 0;
    this.sinceUiFlush = 0;
    this.lastSummary = new SearchSummary();
  }

  /** 改状态并通知书（同值不重复通知） */
  private setState(state: number): void {
    if (this.state === state) {
      return;
    }
    this.state = state;
    if (this.listener !== null) {
      this.listener.onStateChanged(state);
    }
  }

  /** 单源结束：落耗时、重算计数、通知 listener（结果快照随每次结束一起推） */
  private settle(row: SearchSourceRow, elapsed: number, runId: number): void {
    // 代际校验必须在最前面：凡是「await 之后才结算」的路径（解析耗时长的源），
    // 此刻用户可能已发起新一轮搜索。这些写回会污染新轮的 finishedSources /
    // failedSources / 进度计数，表现为进度数字虚高、失败列表混进上一关键字的结果。
    if (runId !== this.runId) {
      return;
    }
    if (elapsed > 0) {
      row.elapsedMs = elapsed;
    }
    // 只统计真实终态（取消 / 暂停退回不调用 settle）
    if (row.status === SearchSourceStatus.SUCCESS) {
      this.sourceQuality.recordOutcome(row.url, QUALITY_OUTCOME_SUCCESS, elapsed);
    } else if (row.status === SearchSourceStatus.EMPTY) {
      this.sourceQuality.recordOutcome(row.url, QUALITY_OUTCOME_EMPTY, elapsed);
    } else if (row.status === SearchSourceStatus.FAILED) {
      this.sourceQuality.recordOutcome(row.url, QUALITY_OUTCOME_FAILED, elapsed);
    }
    if (row.status === SearchSourceStatus.FAILED && row.name.length > 0 && !this.failedNames.has(row.name)) {
      this.failedNames.add(row.name);
      this.failedSources.push(row.name);
    }
    // finished 每源增量更新（O(1)）：快照 snapshot.finished 每源要精确，
    // 而 recount() 全表 O(n) 在取消时几千源密集结算会退化成 O(n²) CPU 热点。
    // running / 成功失败等计数在 flush 时由 recount() 精确对账（收尾/取消必 flush）。
    this.finishedSources = this.finishedSources + 1;
    // 列表不再每源 slice / 全表 recount：全扫几千源时每源整表重建 + O(n) 计数
    // 会卡死主线程。攒够 UI_FLUSH_EVERY 个源才对账 + 提交一次；收尾/取消强制 flush。
    this.sinceUiFlush = this.sinceUiFlush + 1;
    if (this.sinceUiFlush >= SearchViewModel.UI_FLUSH_EVERY) {
      const now: number = Date.now();
      // 数量 + 时间双阈值：并发源密集结算时，仅靠数量节流仍可能每几十毫秒
      // 重建一次 5000 行列表，主线程被连续占用会被系统判 THREAD_BLOCK 杀掉。
      // 不足最小间隔就继续攒，攒到 3 倍仍强制提交（避免进度长时间不更新）。
      if (now - this.lastUiFlushAt >= SearchViewModel.UI_FLUSH_MIN_INTERVAL_MS ||
        this.sinceUiFlush >= SearchViewModel.UI_FLUSH_EVERY * 3) {
        this.recount();
        this.flushUiArrays();
        this.lastUiFlushAt = now;
      }
    }
    if (this.listener !== null) {
      this.listener.onSourceSettled(row);
    }
    // 快照仍每源推一次（逐步返回语义 + 单测断言），只是不再附带数组 slice
    this.publishResults();
  }

  /** 从 sources 重算各项计数（单一数据源，避免加减出错） */
  private recount(): void {
    let finished: number = 0;
    let running: number = 0;
    let success: number = 0;
    let failed: number = 0;
    let empty: number = 0;
    const failedNames: string[] = [];
    this.failedNames.clear();
    for (let i = 0; i < this.sources.length; i++) {
      const row: SearchSourceRow = this.sources[i];
      if (row.status === SearchSourceStatus.RUNNING) {
        running = running + 1;
      }
      if (!row.isSettled()) {
        continue;
      }
      finished = finished + 1;
      if (row.status === SearchSourceStatus.SUCCESS) {
        success = success + 1;
      } else if (row.status === SearchSourceStatus.FAILED) {
        failed = failed + 1;
        if (row.name.length > 0 && !this.failedNames.has(row.name)) {
          this.failedNames.add(row.name);
          failedNames.push(row.name);
        }
      } else if (row.status === SearchSourceStatus.EMPTY) {
        empty = empty + 1;
      }
    }
    this.finishedSources = finished;
    this.runningSources = running;
    this.successCount = success;
    this.failedCount = failed;
    this.emptyCount = empty;
    this.failedSources = failedNames;
  }

  /**
   * 批量把 sources/results 交给 @Observed。
   *
   * 两个数组的元素都是原地修改的（row.status / cell.absorb），ArkUI 只有在
   * 顶层数组引用被替换时才会重建视图。所以这里只做「整体替换」这一件事，
   * 调用方负责节流：settle() 攒批、收尾/取消强制 flush。
   */
  flushUiArrays(): void {
    if (this.sinceUiFlush === 0 && this.results.length === 0 && this.sources.length === 0) {
      return;
    }
    this.sinceUiFlush = 0;
    // 对账一次：增量计数只保证 finished/running 精确，成功/失败/空/失败源名靠这里补全
    this.recount();
    this.sources = this.sources.slice();
    this.results = this.results.slice();
  }

  /**
   * 进度行整体替换：保留方法供「起跑时一次性铺行」使用。
   * 逐源结束走 settle() 里的节流分支，不再调这里。
   */
  private publishSources(): void {
    this.sources = this.sources.slice();
  }

  /** 推一次结果快照（每源调用，含当前计数；不再附带数组 slice） */
  private publishResults(): void {
    const callback: SearchListener | null = this.listener;
    if (callback === null) {
      return;
    }
    const snapshot = new SearchSnapshot();
    snapshot.state = this.state;
    snapshot.keyword = this.keyword;
    snapshot.finished = this.finishedSources;
    snapshot.total = this.totalSources;
    snapshot.resultCount = this.results.length;
    snapshot.results = this.results;
    callback.onResultsChanged(snapshot);
  }

  /** 收尾通知书 */
  private notifyFinished(): void {
    if (this.listener !== null) {
      this.listener.onSearchFinished(this.lastSummary);
    }
  }

  /** 组装收尾汇总 */
  private buildSummary(state: number): SearchSummary {
    const summary = new SearchSummary();
    summary.keyword = this.keyword;
    summary.state = state;
    summary.totalSources = this.totalSources;
    summary.succeeded = this.successCount;
    summary.empty = this.emptyCount;
    summary.failed = this.failedCount;
    summary.skipped = this.totalSources - this.successCount - this.emptyCount - this.failedCount;
    summary.totalBooks = this.results.length;
    summary.rawBooks = this.rawBookCount;
    summary.elapsedMs = this.elapsedMs;
    summary.failedSources = this.failedSources.slice();
    return summary;
  }

  /** 本轮是否已被新一轮覆盖 */
  private isStale(runId: number): boolean {
    return runId !== this.runId;
  }

  /** 按书源地址找进度行 */
  private rowOf(url: string): SearchSourceRow | null {
    for (let i = 0; i < this.sources.length; i++) {
      if (this.sources[i].url === url) {
        return this.sources[i];
      }
    }
    return null;
  }

  /* ═══════════ 给页面用的派生文案 ═══════════ */

  /** 是否有结果 */
  hasResults(): boolean {
    return this.results.length > 0;
  }

  /** 是否画「搜索中」占位（还没出结果时才画，避免结果列表被闪掉） */
  shouldShowLoading(): boolean {
    return this.state === SearchState.SEARCHING && this.results.length === 0;
  }

  /** 是否画空态（搜完了、没有结果、也不是仓储级错误） */
  shouldShowEmpty(): boolean {
    if (this.state !== SearchState.FINISHED && this.state !== SearchState.CANCELLED) {
      return false;
    }
    if (this.results.length > 0) {
      return false;
    }
    return this.totalSources > 0 || this.errorText.length > 0;
  }

  /** 空态/错误态文案 */
  emptyText(): string {
    if (this.errorText.length > 0) {
      return this.errorText;
    }
    if (this.totalSources > 0 && this.failedCount === this.totalSources) {
      return '全部书源都搜索失败了';
    }
    if (this.state === SearchState.CANCELLED) {
      return '已取消搜索';
    }
    if (this.keyword.length > 0) {
      return `没有找到「${this.keyword}」`;
    }
    return '输入书名或作者开始搜索';
  }

  /** 进度文案：「12/20 源 · 34 本」 */
  progressText(): string {
    if (this.state === SearchState.IDLE) {
      return '';
    }
    const head: string = `${this.finishedSources}/${this.totalSources} 源`;
    if (this.results.length === 0) {
      return head;
    }
    return `${head} · ${this.results.length} 本`;
  }

  /** 搜索态文案 */
  stateText(): string {
    const index: number = this.state;
    if (index < 0 || index >= SEARCH_STATE_TEXT.length) {
      return '';
    }
    return SEARCH_STATE_TEXT[index];
  }

  /** 上一次搜索的汇总（页面可拿它在顶部显示统计） */
  getLastSummary(): SearchSummary {
    return this.lastSummary;
  }

  /** 取某条结果对应的原始 SearchBook（加入书架 / 换源用；找不到返回 null） */
  findSearchBook(cell: SearchResultCell): SearchBook | null {
    const book: SearchBook | undefined = this.rawBooks.get(cell.mergeKey());
    return book === undefined ? null : book;
  }
}
