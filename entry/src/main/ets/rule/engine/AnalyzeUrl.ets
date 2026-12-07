/**
 * 迁移自 legado:
 *   app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeUrl.kt（36370 B）← 主参考
 *   app/src/main/java/io/legado/app/model/analyzeRule/CustomUrl.kt（1149 B）
 *   app/src/main/java/io/legado/app/utils/NetworkUtils.kt（encodedQuery / encodedForm /
 *     getAbsoluteURL / getBaseUrl 四个判定的行为，本文件内联实现）
 *
 * 职责：把书源里的「URL 规则串」翻译成一次真实请求并发出。
 *   规则形态：
 *     https://a.com/search?q={{key}}&p={{page}}
 *     https://a.com/api,{"method":"POST","body":"k={{key}}","headers":{"X":"1"}}
 *     https://a.com/x,{"charset":"gbk"}
 *     url#@page=2                                  ← 本移植新增的控制段，见 extractControlSegment()
 *     @js:... / <js>...</js>                       ← 纯 JS 型 URL 规则
 *
 * 差异（与原 Kotlin 实现）：
 *   · OkHttp 那一层由 net/HttpClient.ets 承担（StrResponse / HttpRequest / 重试 / cookie /
 *     字符集解码 / 并发限流都已实现），本文件只负责「规则 → HttpRequest」的翻译
 *   · Rhino evalJS → **注入式 JsEvaluator**。rule/js/JsEngine.ets 与本文件并行开发，
 *     本文件不 import 它；没有注入时 JS 段一律跳过并记 warning（不抛、不崩）
 *   · BuildingWebView（useWebView / webJs / webViewDelayTime）与 dnsIp（自定义 DNS）、
 *     proxy、serverID：**只解析保留，不生效**。@ohos.net.http 没有对应能力，
 *     需要时由上层（ArkWeb / 代理设置）自己接
 *   · type（二进制响应）：解析保留 + send() 明确拒绝（HttpClient 只返回解码后的文本）
 *   · UrlOption.method 从 GET/POST/HEAD 扩到 PUT/DELETE/PATCH（HttpClient 支持）
 *   · 分页除了 {{page}} 占位，还认 {{searchPage}} / {{key}} / {{searchKey}} 四种占位名，
 *     以及 legado 的 `<1,2,3>` 页码列表写法
 *   · 未实现：上传（upload/multipart）、getMediaItem、getGlideUrl —— 书源引擎用不到，
 *     需要时另写，不在此留假实现
 *
 * 用法：
 *   const params: AnalyzeUrlParams = {
 *     baseUrl: source.bookSourceUrl, key: '斗破', page: 1,
 *     headerMap: sourceHeader, jsEvaluator: engine
 *   };
 *   const au = new AnalyzeUrl('https://a.com/search?q={{key}}&p={{page}}', params);
 *   au.parse();
 *   const resp = await au.send();
 *   if (resp.ok) { use(resp.body, resp.finalUrl); } else { use(resp.error); }
 */

import { RuleHost } from '../js/interp/RuleHost';
import { Codec } from '../../utils/Codec';
import { JsonUtils } from '../../utils/JsonUtils';
import { StringUtils } from '../../utils/StringUtils';
import { SettingsBridge, KEY_STRIP_REFERER } from '../../utils/SettingsBridge';
import {
  DEFAULT_CONNECT_TIMEOUT,
  DEFAULT_READ_TIMEOUT,
  DEFAULT_USER_AGENT,
  HttpClient,
  HttpRequest,
  RequestCancellation,
  RequestMethod,
  StrResponse
} from '../../net/HttpClient';
import { WebViewFetcher, WebViewFetchResult } from '../../net/WebViewFetcher';
import { SourceVariableStore } from './SourceVariableStore';
import { LenientJson } from '../../utils/LenientJson';

/** 从书源 JSON 里提取出的并发率与限流 key */
interface ConcurrentRateFromSource {
  rate: string;
  key: string;
}

// ───────────────────────── 常量 ─────────────────────────

/**
 * 「已是完整 URL 编码」判定用白名单（NetworkUtils.notNeedEncodingQuery）：
 * 字母数字 + `!$&()*+,-./:;=?@[\]^_`{|}~`。命中即无需再编码。
 */
const QUERY_SAFE_CHARS: string =
  'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!$&()*+,-./:;=?@[\\]^_`{|}~';

/** 表单值「已是完整编码」判定用白名单（NetworkUtils.notNeedEncodingForm）：字母数字 + `*-._` */
const FORM_SAFE_CHARS: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._';

/**
 * 重新编码 query 时保留原样的 ASCII 字符（AnalyzeUrl.queryEncoderSafeChars）。
 * 注意含 `%`：已编码的 %XX 不会被二次编码。
 */
const QUERY_ENCODE_SAFE_CHARS: string =
  'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-~!$%&()*+,/:;=?@[\\]^`{|}';

/** 十六进制数字（判断 %XX 是否合法） */
const HEX_DIGITS: string = '0123456789abcdefABCDEF';

/** 分页控制段 `<1,2,3>` 的匹配式（legado pagePattern = `<(.*?)>`，这里收紧到不含尖括号） */
const PAGE_LIST_PATTERN: string = '<([^<>]*?)>';

/** `<js>…</js>` / `@js:…`（AppPattern.JS_PATTERN，忽略大小写；group1 = <js> 内容，group2 = @js: 之后全部） */
const JS_PATTERN: string = '<js>([\\w\\W]*?)</js>|@js:([\\w\\W]*)';

/** 选项段分隔用的逗号（AnalyzeUrl.paramPattern = `\s*,\s*(?=\{)`），命中位置在 `{` 前 */
const OPTION_SPLIT_PATTERN: string = '\\s*,\\s*(?=\\{)';

/** `#@k=v&k2=v2` 尾部控制段的合法形态（不合法就原样保留，不当控制段处理） */
const CONTROL_SEGMENT_PATTERN: string =
  '^[A-Za-z_][\\w-]*(=[^&#]*)?(&[A-Za-z_][\\w-]*(=[^&#]*)?)*$';

/** warning 上限，避免病态规则把内存吃满 */
const MAX_WARNINGS: number = 64;

// ───────────────────────── 接口 ─────────────────────────

/**
 * JS 求值回调。
 *
 * **必须注入**，本文件不 import rule/js/JsEngine.ets（那两个文件并行开发）。
 * bindings 里固定带：key / searchKey / page / searchPage / baseUrl / result，
 * 其余来自调用方注入的变量表（variables 先放，固定名后放，固定名优先）。
 */
export interface JsEvaluator {
  /**
   * 同步求值；返回值当作字符串拼进 URL。异常会被本文件捕获并降级。
   * URL 解析阶段没有 DOM 上下文，host 通常传 null。
   */
  /**
   * @param sharedVars 书源级共享变量表：searchUrl 段的 java.put 与 bookList 段的
   *                   java.get 靠它互通（两段由不同实例执行，各自变量表不通）
   */
  evalJs(script: string, bindings: Map<string, string>, host?: RuleHost | null,
    sharedVars?: Map<string, string> | null): string;
}

/** AnalyzeUrl 的输入参数。全部可选：不传也能解析纯 URL 规则 */
export interface AnalyzeUrlParams {
  /** 搜索关键字（对应 legado 的 key） */
  key?: string;
  /** 页码，从 1 开始；0 或未传 = 本次不涉及分页 */
  page?: number;
  /** 书源根地址（bookSourceUrl），相对 URL 按它补全 */
  baseUrl?: string;
  /** 源级请求头（书源 header 字段的解析结果，可含 UA / Referer / Cookie） */
  headerMap?: Map<string, string>;
  /** 变量表：`{{name}}` 直接命中时优先用它替换（不注入 JS 也能干活） */
  variables?: Map<string, string>;
  /** JS 求值器。不注入则所有 JS 段跳过（记 warning，规则原样保留） */
  jsEvaluator?: JsEvaluator;
  /** 书源对象 JSON（供 @js 段的 source.bookSourceName / source.getKey() 使用） */
  sourceJson?: string;
  /** 显式 Referer；空则按 autoReferer 用 baseUrl 的 origin 兜底 */
  referer?: string;
  /** 没显式 Referer 时是否用 baseUrl 的 origin 兜底。默认 true */
  autoReferer?: boolean;
  /** 默认 UA；未传用 HttpClient 的 DEFAULT_USER_AGENT */
  userAgent?: string;
  /** 是否带 cookie。默认 true */
  useCookie?: boolean;
  /** 选项段没写 retry 时的默认重试次数。默认 0 */
  defaultRetry?: number;
  /** 连接超时（ms）；0 = 用 HttpClient 默认 */
  connectTimeout?: number;
  /** 读超时（ms）；0 = 用 HttpClient 默认 */
  readTimeout?: number;
  /**
   * 取消令牌。长任务（全量书源搜索）退出时可 destroy() 在飞请求，
   * 不必等 connect/read 超时自然结束。不传 = 不可取消，行为与之前一致。
   */
  cancellation?: RequestCancellation;
  /** 限流桶 key（同书源共用一个桶）；空 = HttpClient 按二级域名分桶 */
  limiterKey?: string;
  /** 书源并发率 "limit/intervalMs"（来自 source.concurrentRate）；空 = 用默认限流 */
  concurrentRate?: string;
}

/** 内部：`url,{...}` 的拆分结果 */
interface AnalyzeOptionSplit {
  urlPart: string;
  optionText: string;
  found: boolean;
}

// ───────────────────────── 选项段 ─────────────────────────

/**
 * URL 规则里的 JSON 选项段（AnalyzeUrl.UrlOption）。
 *
 * 全部字段给默认值，parse 时**逐字段容错**：任何字段类型不对就丢掉该字段，
 * 不让整条规则失败。段本身不是合法 JSON 时 parse 返回 null，调用方按纯 URL 处理。
 */
export class UrlOption {
  /** GET / POST / HEAD / PUT / DELETE / PATCH；空 = 不覆盖 */
  method: string = '';
  /** 强制响应编码（gbk / big5 / utf-8 / escape…）；空 = 交给 HttpClient 智能识别 */
  charset: string = '';
  /** 请求体；对象/数组会被序列化成 JSON 串 */
  body: string = '';
  /** 响应类型（二进制源用）。保留解析结果，不做实现 */
  type: string = '';
  /** 源地址（部分书源用它记录真实站点） */
  origin: string = '';
  /** 重试次数（额外次数） */
  retry: number = 0;
  /** 是否走后置 WebView（由 HiddenWebViewHost 提供 ArkWeb 渲染能力） */
  webView: boolean = false;
  /** WebView 加载完后执行的 JS；结果替换 HTML（上游 webJs 语义） */
  webJs: string = '';
  /** 拿到响应后对 body 二次处理的 JS */
  bodyJs: string = '';
  /** URL 解析完成后对 url 再做一次变换的 JS（结果写回 url） */
  js: string = '';
  /** 自定义域名 IP（@ohos.net.http 不支持自定义 DNS，仅保留） */
  dnsIp: string = '';
  /** 服务器 ID（部分源用于登录域） */
  serverID: number = 0;
  /** WebView 加载完成后的额外等待（ms，上游 webViewDelayTime） */
  webViewDelayTime: number = 0;
  /** 代理（书源 header 里的 proxy 键；HttpClient 不支持，仅保留） */
  proxy: string = '';
  /** 选项段里的请求头（覆盖源级 header） */
  headers: Map<string, string> = new Map<string, string>();

  /**
   * 解析选项段。text 可以带前导逗号/空白（形如 `,{"method":"POST"}`）。
   * 不是合法 JSON 对象时返回 null（**不抛**）。
   */
  static parse(text: string): UrlOption | null {
    let src: string = text.trim();
    if (src.startsWith(',')) {
      src = src.substring(1).trim();
    }
    if (src.length === 0 || src.charAt(0) !== '{') {
      return null;
    }
    const obj: Record<string, ESObject> | null = AnalyzeUrl.parseJsonObjectLenient(src);
    if (obj === null) {
      return null;
    }
    const opt = new UrlOption();
    opt.method = AnalyzeUrl.fieldString(obj, 'method');
    opt.charset = AnalyzeUrl.fieldString(obj, 'charset');
    opt.type = AnalyzeUrl.fieldString(obj, 'type');
    opt.origin = AnalyzeUrl.fieldString(obj, 'origin');
    opt.webJs = AnalyzeUrl.fieldString(obj, 'webJs');
    opt.bodyJs = AnalyzeUrl.fieldString(obj, 'bodyJs');
    opt.js = AnalyzeUrl.fieldString(obj, 'js');
    opt.dnsIp = AnalyzeUrl.fieldString(obj, 'dnsIp');
    opt.proxy = AnalyzeUrl.fieldString(obj, 'proxy');
    opt.retry = AnalyzeUrl.fieldNumber(obj, 'retry');
    opt.serverID = AnalyzeUrl.fieldNumber(obj, 'serverID');
    opt.webViewDelayTime = AnalyzeUrl.fieldNumber(obj, 'webViewDelayTime');
    opt.webView = AnalyzeUrl.fieldBool(obj, 'webView');
    opt.body = AnalyzeUrl.fieldBody(obj, 'body');
    opt.headers = AnalyzeUrl.fieldHeaders(obj, 'headers');
    return opt;
  }
}

// ───────────────────────── 主类 ─────────────────────────

/**
 * URL 规则解析器 + 请求发送器。
 *
 * 生命周期：`new AnalyzeUrl(rule, params)` → `parse()`（幂等，可重复调）→ `send()`。
 * 解析产物全部是 public 字段，方便规则引擎直接读（不额外开一堆 getter）。
 */
export class AnalyzeUrl {
  // ── 输入（构造时定型，parse() 不改） ──
  private mUrl: string = '';
  private key: string = '';
  private page: number = 0;
  /** 请求地址用的 baseUrl（保留原始路径，构造后不变） */
  private sourceBaseUrl: string = '';
  /** JS 绑定 baseUrl：解析过程中收敛成请求地址的 origin（同 legado） */
  private baseUrl: string = '';
  /** 源 baseUrl 的 origin（Referer 兜底用） */
  private sourceOrigin: string = '';
  private variables: Map<string, string> = new Map<string, string>();
  private sourceHeader: Map<string, string> = new Map<string, string>();
  private jsEvaluator: JsEvaluator | null = null;
  private userAgent: string = DEFAULT_USER_AGENT;
  private explicitReferer: string = '';
  private autoReferer: boolean = true;
  private useCookie: boolean = true;
  private defaultRetry: number = 0;
  private connectTimeout: number = 0;
  private readTimeout: number = 0;
  private cancellation: RequestCancellation | null = null;
  private limiterKey: string = '';
  /** 书源并发率 "limit/intervalMs"，传给 HttpClient 对该 limiterKey 桶限速 */
  private concurrentRate: string = '';
  private warnings: string[] = [];
  /** page <= 0 时 {{page}} 覆盖警告只记一次 */
  private pageWarningDone: boolean = false;

  // ── 解析产物（对应 legado 的 ruleUrl / url / urlNoQuery / body / method …） ──
  /** 走过 JS 与占位符替换后的完整规则串（含选项段） */
  ruleUrl: string = '';
  /** 补全后的绝对请求地址（GET 的 query 部分保持原样，见 getRequestUrl()） */
  url: string = '';
  /** 去掉 query 的地址（GET 用；POST 时等于 url） */
  urlNoQuery: string = '';
  method: RequestMethod = RequestMethod.GET;
  /** 原始请求体（未编码） */
  body: string = '';
  /** 强制响应编码；空 = 智能识别 */
  charset: string = '';
  /** 响应类型（二进制源）；非空时 send() 拒绝 */
  type: string = '';
  /** 重试次数（额外次数） */
  retry: number = 0;
  /** 是否走后置 WebView（不生效，仅保留） */
  useWebView: boolean = false;
  /** WebView 加载完后执行的 JS；结果替换 HTML（上游 webJs 语义） */
  webJs: string = '';
  /** 响应体二次处理 JS */
  bodyJs: string = '';
  /** 选项段里的 js（作用于 url，已执行，仅保留原串方便调试） */
  optionJs: string = '';
  /** 自定义域名 IP（不生效，仅保留） */
  dnsIp: string = '';
  /** 服务器 ID（仅保留） */
  serverID: number = 0;
  /** WebView 延迟（不生效，仅保留） */
  webViewDelayTime: number = 0;
  /** 编码后的表单/请求体（POST 且非 JSON/XML/无 Content-Type 时才有值） */
  encodedForm: string = '';
  /** 编码后的 query（GET 且有 ? 时才有值） */
  encodedQuery: string = '';
  /** 最终请求头（源级 header + 选项段 header + UA/Referer 兜底） */
  headerMap: Map<string, string> = new Map<string, string>();
  /** 书源对象 JSON，@js 段注入为 source 对象 */
  private sourceJson: string = '{}';

  constructor(ruleUrl: string, params?: AnalyzeUrlParams) {
    this.mUrl = ruleUrl;
    if (params !== undefined) {
      this.key = AnalyzeUrl.pickString(params.key, '');
      this.page = AnalyzeUrl.pickNumber(params.page, 0);
      this.sourceBaseUrl = AnalyzeUrl.stripOptionPart(AnalyzeUrl.pickString(params.baseUrl, '')).trim();
      this.baseUrl = this.sourceBaseUrl;
      this.sourceOrigin = AnalyzeUrl.originOf(this.sourceBaseUrl);
      this.sourceJson = AnalyzeUrl.pickString(params.sourceJson, '{}');
      if (params.headerMap !== undefined) {
        params.headerMap.forEach((value: string, name: string) => {
          this.sourceHeader.set(name, value);
        });
      }
      if (params.variables !== undefined) {
        params.variables.forEach((value: string, name: string) => {
          this.variables.set(name, value);
        });
      }
      this.jsEvaluator = params.jsEvaluator === undefined ? null : params.jsEvaluator;
      this.explicitReferer = AnalyzeUrl.pickString(params.referer, '');
      this.autoReferer = params.autoReferer === undefined ? true : params.autoReferer;
      this.userAgent = AnalyzeUrl.pickString(params.userAgent, DEFAULT_USER_AGENT);
      this.useCookie = params.useCookie === undefined ? true : params.useCookie;
      this.defaultRetry = AnalyzeUrl.pickNumber(params.defaultRetry, 0);
      this.connectTimeout = AnalyzeUrl.pickNumber(params.connectTimeout, 0);
      this.readTimeout = AnalyzeUrl.pickNumber(params.readTimeout, 0);
      this.cancellation = params.cancellation === undefined ? null : params.cancellation;
      this.limiterKey = AnalyzeUrl.pickString(params.limiterKey, '');
      this.concurrentRate = AnalyzeUrl.pickString(params.concurrentRate, '');
      // 书源 JSON 里带了并发率/地址时自动补齐：绝大多数调用点传 sourceJson，
      // 不必各自再显式传一遍 concurrentRate/limiterKey 就能让书源并发率生效。
      if (this.concurrentRate.length === 0 || this.limiterKey.length === 0) {
        const fromSource: ConcurrentRateFromSource | null = AnalyzeUrl.concurrentFromSourceJson(this.sourceJson);
        if (fromSource !== null) {
          if (this.concurrentRate.length === 0) {
            this.concurrentRate = fromSource.rate;
          }
          if (this.limiterKey.length === 0 && fromSource.key.length > 0) {
            this.limiterKey = fromSource.key;
          }
        }
      }
    }
    this.ruleUrl = ruleUrl;
  }

  // ═════════════ 主流程 ═════════════

  /**
   * 解析规则串（幂等）。对应 legado 的 initUrl()：
   *   控制段 → @js、<js> → {{}} 占位/JS → 页码列表 → URL/选项/编码/默认头
   */
  parse(): AnalyzeUrl {
    this.reset();
    this.extractControlSegment();
    this.analyzeJs();
    this.replaceTemplateExprs();
    this.replacePageList();
    this.analyzeUrlPart();
    return this;
  }

  /** 重置解析产物（parse 可重复调用；header 从源级 header 重新铺） */
  private reset(): void {
    this.ruleUrl = this.mUrl;
    this.url = '';
    this.urlNoQuery = '';
    this.method = RequestMethod.GET;
    this.body = '';
    this.charset = '';
    this.type = '';
    this.retry = this.defaultRetry;
    this.useWebView = false;
    this.webJs = '';
    this.bodyJs = '';
    this.optionJs = '';
    this.dnsIp = '';
    this.serverID = 0;
    this.webViewDelayTime = 0;
    this.encodedForm = '';
    this.encodedQuery = '';
    this.warnings = [];
    this.pageWarningDone = false;
    this.baseUrl = this.sourceBaseUrl;
    this.headerMap = new Map<string, string>();
    this.sourceHeader.forEach((value: string, name: string) => {
      this.headerMap.set(name, value);
    });
  }

  // ═════════════ 1) `#@page=N` 控制段 ═════════════

  /**
   * 取出规则尾部的 `#@k=v&k2=v2` 控制段并从规则里摘掉。
   *
   * 本移植新增（legado 没有）：给「搜索页固定第 N 页」「固定关键字」这类需求一个
   * 不用写 JS 的写法。语义：
   *   `#@page=N`   → 把本次 page 覆盖成 N（page / searchPage 同义）
   *   `#@key=xxx`  → 把本次 key 覆盖成 xxx（key / searchKey 同义）
   *   其他 `k=v`   → 写进变量表，`{{k}}` 可直接取
   * 尾部形态不合 {@link CONTROL_SEGMENT_PATTERN} 就当作普通 URL 片段，原样保留。
   */
  private extractControlSegment(): void {
    const idx: number = this.ruleUrl.indexOf('#@');
    if (idx < 0) {
      return;
    }
    const tail: string = this.ruleUrl.substring(idx + 2);
    const re = new RegExp(CONTROL_SEGMENT_PATTERN);
    if (!re.test(tail)) {
      this.warn('URL 尾部 #@ 控制段形态不合法，按普通片段保留：' + AnalyzeUrl.clip(tail));
      return;
    }
    const pairs: string[] = tail.split('&');
    for (let i = 0; i < pairs.length; i++) {
      const pair: string = pairs[i];
      const eq: number = pair.indexOf('=');
      const name: string = (eq < 0 ? pair : pair.substring(0, eq)).trim();
      const value: string = eq < 0 ? '' : pair.substring(eq + 1).trim();
      if (name.length === 0) {
        continue;
      }
      const lower: string = name.toLowerCase();
      if (lower === 'page' || lower === 'searchpage') {
        const n: number = Number.parseInt(value, 10);
        if (Number.isNaN(n)) {
          this.warn('#@' + name + ' 不是数字，已忽略：' + value);
        } else {
          this.page = n;
        }
      } else if (lower === 'key' || lower === 'searchkey') {
        this.key = value;
      } else {
        this.variables.set(name, value);
      }
    }
    this.ruleUrl = this.ruleUrl.substring(0, idx);
  }

  // ═════════════ 2) @js: / <js> ═════════════

  /**
   * 执行规则里的 `@js:…` / `<js>…</js>`（legado analyzeJs）。
   *
   * 语义（逐行对齐 Kotlin）：JS 段求值时 `result` 绑定为**该 JS 段之前的文本**，
   * 其中出现的 `@result` 会被上一次的累积结果替换，所以可以写
   *   `https://a.com/list<js>result + '/p' + page</js>`
   * 结果再作为下一次的累积值；JS 段全部处理完后规则串即最终结果。
   * 没注入 JsEvaluator 时整段跳过：规则原样保留，只记 warning。
   */
  private analyzeJs(): void {
    if (this.jsEvaluator === null) {
      if (this.ruleUrl.indexOf('@js:') >= 0 || this.ruleUrl.indexOf('<js>') >= 0) {
        this.warn('规则含 JS 段但未注入 JsEvaluator，已跳过：' + AnalyzeUrl.clip(this.ruleUrl));
      }
      return;
    }
    const re = new RegExp(JS_PATTERN, 'gi');
    const queue: string = this.ruleUrl;
    let start: number = 0;
    let result: string = queue;
    let matched: boolean = false;
    let m: RegExpExecArray | null = re.exec(queue);
    while (m !== null) {
      matched = true;
      if (m.index > start) {
        const seg: string = queue.substring(start, m.index).trim();
        if (seg.length > 0) {
          result = seg.split('@result').join(result);
        }
      }
      const group1: string = AnalyzeUrl.matchGroup(m, 1);
      const group2: string = AnalyzeUrl.matchGroup(m, 2);
      const script: string = group2.length > 0 ? group2 : group1;
      start = m.index + m[0].length;
      const evaluated: string | null = this.evalScript(script, result);
      if (evaluated === null) {
        // 求值失败：不再往下拼（否则会把原始 JS 当 URL 发出去）
        return;
      }
      result = evaluated;
      m = re.exec(queue);
    }
    if (!matched) {
      return;
    }
    if (queue.length > start) {
      const seg: string = queue.substring(start).trim();
      if (seg.length > 0) {
        result = seg.split('@result').join(result);
      }
    }
    this.ruleUrl = result;
  }

  // ═════════════ 3) {{ }} 占位 / 内嵌 JS ═════════════

  /**
   * 替换 `{{…}}`（legado replaceKeyPageJs 的前半段）。
   *
   * 顺序：`js:` 前缀剥掉 → 四种占位名（key/searchKey/page/searchPage）直替 →
   * 注入变量表直替 → 其余交给 JsEvaluator。都拿不到就原样保留（记 warning），
   * 保证「规则写错也不崩」。
   */
  private replaceTemplateExprs(): void {
    if (this.ruleUrl.indexOf('{{') < 0) {
      return;
    }
    this.ruleUrl = AnalyzeUrl.replaceBraced(this.ruleUrl, (expr: string): string => {
      return this.resolveTemplateExpr(expr);
    });
  }

  /** 单个 `{{…}}` 的求值 */
  private resolveTemplateExpr(expr: string): string {
    let body: string = expr.trim();
    if (body.length === 0) {
      return '';
    }
    let forceJs: boolean = false;
    if (AnalyzeUrl.startsWithIgnoreCase(body, 'js:')) {
      body = body.substring(3).trim();
      forceJs = true;
    }
    if (!forceJs) {
      const simple: string | null = this.simplePlaceholder(body);
      if (simple !== null) {
        return simple;
      }
      const fromVars: string | undefined = this.variables.get(body);
      if (fromVars !== undefined) {
        return fromVars;
      }
    }
    if (this.jsEvaluator !== null) {
      const evaluated: string | null = this.evalScript(body, '');
      if (evaluated !== null) {
        return AnalyzeUrl.normalizeNumberText(evaluated);
      }
    } else {
      this.warn('未注入 JsEvaluator，{{' + body + '}} 无法求值，已原样保留');
    }
    return '{{' + expr + '}}';
  }

  /** 四种固定占位名（大小写无关）。不是占位名返回 null */
  private simplePlaceholder(name: string): string | null {
    const lower: string = name.toLowerCase();
    if (lower === 'key' || lower === 'searchkey') {
      return this.key;
    }
    if (lower === 'page' || lower === 'searchpage') {
      if (this.page <= 0) {
        if (!this.pageWarningDone) {
          this.pageWarningDone = true;
          this.warn('规则用了 {{' + name + '}} 但本次没有页码，替换成空串');
        }
        return '';
      }
      return this.page.toString();
    }
    return null;
  }

  // ═════════════ 4) `<1,2,3>` 页码列表 ═════════════

  /**
   * 页码列表写法（legado pagePattern）：`<1,2,3>` 按当前页码取第 N 项，越界取最后一项。
   * 只处理**含逗号**的尖括号组，避免误伤 URL 里零散出现的 `<` `>`。
   */
  private replacePageList(): void {
    if (this.page <= 0) {
      return;
    }
    const re = new RegExp(PAGE_LIST_PATTERN, 'g');
    const source: string = this.ruleUrl;
    const olds: string[] = [];
    const news: string[] = [];
    let m: RegExpExecArray | null = re.exec(source);
    while (m !== null) {
      const inner: string = AnalyzeUrl.matchGroup(m, 1);
      if (inner.indexOf(',') >= 0) {
        const pages: string[] = inner.split(',');
        const pick: string = this.page < pages.length ? pages[this.page - 1].trim() : pages[pages.length - 1].trim();
        olds.push(m[0]);
        news.push(pick);
      }
      m = re.exec(source);
    }
    let out: string = source;
    for (let i = 0; i < olds.length; i++) {
      out = out.split(olds[i]).join(news[i]);
    }
    this.ruleUrl = out;
  }

  // ═════════════ 5) URL / 选项 / 编码 / 默认头 ═════════════

  /** 对应 legado analyzeUrl()：拆选项、补全地址、编码参数、铺默认头 */
  private analyzeUrlPart(): void {
    const split: AnalyzeOptionSplit = AnalyzeUrl.splitOption(this.ruleUrl);
    const resolved: string = this.mergeUrl(split.urlPart);
    this.url = resolved;
    // legado: NetworkUtils.getBaseUrl(url) 收敛 baseUrl（JS 绑定用它）
    const newBase: string = AnalyzeUrl.originOf(this.url);
    if (newBase.length > 0) {
      this.baseUrl = newBase;
    }
    if (split.found) {
      const option: UrlOption | null = UrlOption.parse(split.optionText);
      if (option === null) {
        // 选项不是合法 JSON：当纯 URL 处理（选项段丢弃），只记 warning
        this.warn('URL 选项不是合法 JSON，已按纯 URL 处理：' + AnalyzeUrl.clip(split.optionText));
      } else {
        this.applyOption(option);
      }
    }
    this.buildQueryOrForm();
    this.applyDefaultHeaders();
  }

  /** 把选项段落到字段上（顺序同 legado：先字段，再用 option.js 变换 url，最后才编码） */
  private applyOption(option: UrlOption): void {
    if (option.method.length > 0) {
      this.method = AnalyzeUrl.toMethod(option.method);
    }
    option.headers.forEach((value: string, name: string) => {
      this.headerMap.set(name, value);
    });
    if (option.body.length > 0) {
      this.body = option.body;
    }
    this.type = option.type;
    this.charset = option.charset;
    this.retry = option.retry > 0 ? option.retry : this.defaultRetry;
    this.useWebView = option.webView;
    this.webJs = option.webJs;
    this.bodyJs = option.bodyJs;
    this.optionJs = option.js;
    this.dnsIp = option.dnsIp;
    this.serverID = option.serverID;
    this.webViewDelayTime = option.webViewDelayTime;
    if (option.origin.length > 0) {
      this.warn('选项 origin 已忽略（本移植以 baseUrl 为准）：' + option.origin);
    }
    if (option.proxy.length > 0) {
      this.warn('选项/头部代理不受支持（HttpClient 无代理开关），已忽略：' + option.proxy);
    }
    if (this.dnsIp.length > 0) {
      this.warn('选项 dnsIp 不受支持（@ohos.net.http 无自定义 DNS），已忽略：' + this.dnsIp);
    }
    if (option.js.length > 0) {
      const transformed: string | null = this.evalScript(AnalyzeUrl.stripJsWrapper(option.js), this.url);
      if (transformed !== null && transformed.trim().length > 0) {
        this.url = transformed.trim();
      }
    }
  }

  /**
   * url + baseUrl 合并（legado NetworkUtils.getAbsoluteURL）：
   * 绝对地址 / data: / javascript: 直接返回，相对地址按 baseUrl 展开。
   */
  private mergeUrl(urlPart: string): string {
    const part: string = urlPart.trim();
    if (part.length === 0) {
      // URL 段为空时回落到 baseUrl —— 这是上游 NetworkUtils.getAbsoluteURL(baseURL, "")
      // 的语义（Java 里 new URL(base, "") 解析结果就是 base 本身）。
      // 书源里 searchUrl / tocUrl 只写选项段（",{\"method\":\"POST\",...}"）时靠这条生效，
      // 之前这里直接返回空串，导致这类源 100% 报「URL 规则解析结果为空」。
      if (this.sourceBaseUrl.length > 0) {
        return this.sourceBaseUrl;
      }
      this.warn('URL 规则前半段为空，且没有 baseUrl 可回退（ruleUrl=' +
        AnalyzeUrl.clip(this.ruleUrl) + '）');
      return '';
    }
    const lower: string = part.toLowerCase();
    if (StringUtils.isAbsUrl(part) || StringUtils.isDataUrl(part)) {
      return part;
    }
    if (lower.startsWith('javascript')) {
      return '';
    }
    if (this.sourceBaseUrl.length === 0) {
      return part;
    }
    return HttpClient.resolveUrl(this.sourceBaseUrl, part);
  }

  /**
   * 参数编码（legado analyzeQuery / analyzeFields）：
   *   GET  → 有 `?` 就编码 query，urlNoQuery 记为去掉 query 的地址
   *   POST → 请求体不是 JSON/XML 且没显式 Content-Type 时按表单参数编码
   */
  private buildQueryOrForm(): void {
    this.encodedQuery = '';
    this.encodedForm = '';
    this.urlNoQuery = this.url;
    if (this.method === RequestMethod.GET) {
      const pos: number = this.url.indexOf('?');
      if (pos >= 0) {
        this.encodedQuery = AnalyzeUrl.encodeParams(this.url.substring(pos + 1), this.charset, true);
        this.urlNoQuery = this.url.substring(0, pos);
      }
      return;
    }
    if (this.method === RequestMethod.POST || this.method === RequestMethod.PUT
      || this.method === RequestMethod.PATCH) {
      if (this.body.length === 0) {
        return;
      }
      if (StringUtils.isJson(this.body) || StringUtils.isXml(this.body)) {
        return;
      }
      if (this.findHeaderKey('content-type').length > 0) {
        return;
      }
      this.encodedForm = AnalyzeUrl.encodeParams(this.body, this.charset, false);
    }
  }

  /**
   * 默认头兜底（legado 由 BookSource.getHeaderMap(userAgent) 提供，这里在 URL 侧补齐）：
   *   · 没有 user-agent → 注入默认 UA（"null" 字面量保持原样，HttpClient 会真把它删掉）
   *   · 没有 referer → 显式 referer，否则用源 baseUrl 的 origin 兜底
   *   · proxy 键 → 不支持，删掉并记 warning
   */
  private applyDefaultHeaders(): void {
    if (this.findHeaderKey('user-agent').length === 0) {
      this.headerMap.set('user-agent', this.userAgent.length > 0 ? this.userAgent : DEFAULT_USER_AGENT);
    }
    // 「去除 Referer」开关开启时，连兜底注入都不做（HttpClient 层也会再剥离一次，双保险）
    if (SettingsBridge.bool(KEY_STRIP_REFERER, false)) {
      const rk: string = this.findHeaderKey('referer');
      if (rk.length > 0) {
        this.headerMap.delete(rk);
      }
    } else if (this.findHeaderKey('referer').length === 0) {
      let referer: string = this.explicitReferer;
      if (referer.length === 0 && this.autoReferer) {
        referer = this.sourceOrigin.length > 0 ? this.sourceOrigin : AnalyzeUrl.originOf(this.url);
      }
      if (referer.length > 0) {
        this.headerMap.set('referer', referer);
      }
    }
    const proxyKey: string = this.findHeaderKey('proxy');
    if (proxyKey.length > 0) {
      this.headerMap.delete(proxyKey);
      this.warn('请求头里的 proxy 不受支持，已删除');
    }
  }

  // ═════════════ 6) 请求构建与发送 ═════════════

  /**
   * 真正发出去的地址：
   *   GET 且有编码后的 query → urlNoQuery + '?' + encodedQuery
   *   POST/HEAD 等 → urlNoQuery（POST 时它等于完整 url，query 不丢）
   */
  getRequestUrl(): string {
    if (this.method === RequestMethod.GET && this.encodedQuery.length > 0) {
      return this.urlNoQuery + '?' + this.encodedQuery;
    }
    return this.urlNoQuery.length > 0 ? this.urlNoQuery : this.url;
  }

  /** 真正发出去的请求体：编码后的表单优先，否则原始 body */
  getRequestPayload(): string {
    return this.encodedForm.length > 0 ? this.encodedForm : this.body;
  }

  /** 构造 HttpRequest（调用方可拿到后自行改超时/限流再交给 HttpClient.request） */
  toRequest(): HttpRequest {
    const req = new HttpRequest(this.getRequestUrl());
    req.setMethod(this.method);
    req.headerAll(this.headerMap);
    req.setRetry(this.retry);
    req.setUseCookie(this.useCookie);
    if (this.limiterKey.length > 0) {
      req.setLimiterKey(this.limiterKey);
    }
    if (this.concurrentRate.length > 0) {
      req.setConcurrentRate(this.concurrentRate);
    }
    if (this.charset.length > 0) {
      req.setCharset(this.charset);
    }
    if (this.connectTimeout > 0 || this.readTimeout > 0) {
      req.setTimeout(this.connectTimeout > 0 ? this.connectTimeout : DEFAULT_CONNECT_TIMEOUT,
        this.readTimeout > 0 ? this.readTimeout : DEFAULT_READ_TIMEOUT);
    }
    // 取消令牌交给 HttpClient.perform()，它会在 bind 时销毁在飞请求
    req.cancellation = this.cancellation;
    const payload: string = this.getRequestPayload();
    const hasBodyMethod: boolean = this.method === RequestMethod.POST
      || this.method === RequestMethod.PUT || this.method === RequestMethod.PATCH;
    if (hasBodyMethod && payload.length > 0) {
      req.setBody(payload);
      // 表单已被编码过 → 用默认 form Content-Type（HttpClient 会补）；
      // 原始 JSON 且调用方没指定 Content-Type → 按 application/json 发（legado postJson）
      if (this.encodedForm.length === 0 && this.findHeaderKey('content-type').length === 0
        && StringUtils.isJson(payload)) {
        req.header('content-type', 'application/json; charset=UTF-8');
      }
    }
    return req;
  }

  /**
   * 发请求，返回 StrResponse（**不抛异常**，失败信息在 resp.error / ok=false）。
   * bodyJs 存在且响应成功时，用 JsEvaluator 对 body 做二次处理。
   */
  async send(): Promise<StrResponse> {
    if (this.url.length === 0) {
      return AnalyzeUrl.errorResponse(this.url, 'URL 规则解析结果为空' + this.warningSuffix());
    }
    if (this.type.length > 0) {
      return AnalyzeUrl.errorResponse(this.url,
        'NOT_IMPLEMENTED: type=' + this.type + '（二进制响应）。HttpClient 只返回解码后的文本，' +
        '需要原始字节请另走 @ohos.net.http 的 ARRAY_BUFFER 通道');
    }
    let resp: StrResponse;
    if (this.useWebView) {
      // webView:true：目录/正文页靠 JS 动态渲染（Nuxt/Vue SPA），静态 HTML 里
      // 章节容器是空的，必须用 ArkWeb 渲染后取 DOM。宿主未就绪时降级普通请求并
      // 在 warning 里说明，绝不假装成功。
      const wf = await WebViewFetcher.instance().fetch(this.url, this.headerMap,
        this.webJs, this.webViewDelayTime);
      if (wf.ok) {
        resp = {
          ok: true,
          code: 200,
          body: wf.html,
          headers: new Map<string, string>(),
          finalUrl: wf.finalUrl.length > 0 ? wf.finalUrl : this.url,
          error: '',
          cookies: '',
          charset: '',
          callTime: 0
        };
      } else {
        this.warn('WebView 渲染失败，降级普通请求：' + wf.error);
        resp = await HttpClient.request(this.toRequest());
      }
    } else {
      resp = await HttpClient.request(this.toRequest());
    }
    if (resp.ok && this.bodyJs.length > 0) {
      const processed: string | null = this.evalScript(AnalyzeUrl.stripJsWrapper(this.bodyJs), resp.body);
      if (processed !== null) {
        resp.body = processed;
      }
    }
    return resp;
  }

  /** legado 的命名习惯，等价 send() */
  async getStrResponseAwait(): Promise<StrResponse> {
    return await this.send();
  }

  // ═════════════ 7) JS 求值 ═════════════

  /** 求值脚本：绑定 key/page/baseUrl/result + 注入变量。失败或没注入返回 null */
  private evalScript(script: string, result: string): string | null {
    const evaluator: JsEvaluator | null = this.jsEvaluator;
    if (evaluator === null) {
      this.warn('未注入 JsEvaluator，JS 段已跳过：' + AnalyzeUrl.clip(script));
      return null;
    }
    const body: string = script.trim();
    if (body.length === 0) {
      return '';
    }
    try {
      // 传共享变量表：searchUrl 的 `@js:java.put('key',key)` 要能被后续
      // bookList 的 `java.get('key')` 读到（两段分别归 AnalyzeUrl / AnalyzeRule）
      const store: Map<string, string> = SourceVariableStore.of(this.sourceBaseUrl);
      const value: string = evaluator.evalJs(body, this.buildBindings(result), null, store);
      return value === undefined || value === null ? '' : value;
    } catch (e) {
      const message: string = e instanceof Error ? e.message : '未知错误';
      this.warn('JS 求值异常（' + message + '）：' + AnalyzeUrl.clip(body));
      return null;
    }
  }

  /** JS 绑定表：变量先放，固定名后放（固定名优先） */
  private buildBindings(result: string): Map<string, string> {
    const bindings = new Map<string, string>();
    this.variables.forEach((value: string, name: string) => {
      bindings.set(name, value);
    });
    const pageText: string = this.page > 0 ? this.page.toString() : '';
    bindings.set('key', this.key);
    bindings.set('searchKey', this.key);
    bindings.set('page', pageText);
    bindings.set('searchPage', pageText);
    bindings.set('baseUrl', this.baseUrl);
    bindings.set('result', result);
    bindings.set('source', this.sourceJson);
    return bindings;
  }

  // ═════════════ 8) 查询/表单编码（NetworkUtils + AnalyzeUrl 内联实现） ═════════════

  /** 字符串是否「已是合法 URL 编码」（NetworkUtils.encodedQuery） */
  static isEncodedQuery(text: string): boolean {
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if (QUERY_SAFE_CHARS.indexOf(ch) >= 0) {
        continue;
      }
      if (ch === '%' && i + 2 < text.length
        && HEX_DIGITS.indexOf(text.charAt(i + 1)) >= 0
        && HEX_DIGITS.indexOf(text.charAt(i + 2)) >= 0) {
        i += 2;
        continue;
      }
      return false;
    }
    return true;
  }

  /** 字符串是否「已是合法表单编码」（NetworkUtils.encodedForm） */
  static isEncodedForm(text: string): boolean {
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if (FORM_SAFE_CHARS.indexOf(ch) >= 0) {
        continue;
      }
      if (ch === '%' && i + 2 < text.length
        && HEX_DIGITS.indexOf(text.charAt(i + 1)) >= 0
        && HEX_DIGITS.indexOf(text.charAt(i + 2)) >= 0) {
        i += 2;
        continue;
      }
      return false;
    }
    return true;
  }

  /**
   * 整串 query 按字符白名单编码（legado encodeQueryParams）：
   * 白名单内 ASCII 原样，其余按 charset 编成 %XX。
   */
  static encodeQueryChars(text: string, charset: string): string {
    let out: string = '';
    let i: number = 0;
    while (i < text.length) {
      const ch: string = AnalyzeUrl.readCharAt(text, i);
      i += ch.length;
      if (ch.length === 1) {
        const code: number = ch.charCodeAt(0);
        if (code < 0x80 && QUERY_ENCODE_SAFE_CHARS.indexOf(ch) >= 0) {
          out += ch;
          continue;
        }
      }
      out += Codec.percentEncodeBytes(Codec.encodeBytes(ch, charset));
    }
    return out;
  }

  /** URLEncoder.encode 语义：空格→`+`，`*-._` 与字母数字保留，其余按 charset 编 %XX */
  static urlEncode(value: string, charset: string): string {
    let out: string = '';
    let i: number = 0;
    while (i < value.length) {
      const ch: string = AnalyzeUrl.readCharAt(value, i);
      i += ch.length;
      if (ch === ' ') {
        out += '+';
        continue;
      }
      if (ch.length === 1) {
        const code: number = ch.charCodeAt(0);
        if (code < 0x80 && FORM_SAFE_CHARS.indexOf(ch) >= 0) {
          out += ch;
          continue;
        }
      }
      out += Codec.percentEncodeBytes(Codec.encodeBytes(ch, charset));
    }
    return out;
  }

  /**
   * 参数串编码（AnalyzeUrl.encodeParams）：
   *   · charset 空 → checkEncoded 生效（已编码的值不再编），按 UTF-8 编
   *   · charset === 'escape' → 走 JS escape 语义（Codec.escape）
   *   · GET：整串已是合法 query 编码就原样返回，否则按 query 白名单逐字符编码
   *   · 表单：按 `k=v&k2=v2` 拆开，key/value 各自编码（value 可省略）
   */
  static encodeParams(params: string, charset: string, isQuery: boolean): string {
    if (params.length === 0) {
      return '';
    }
    const checkEncoded: boolean = charset.length === 0;
    const escapeMode: boolean = charset === 'escape';
    const cs: string = checkEncoded ? 'utf-8' : charset;
    if (isQuery && !escapeMode) {
      if (AnalyzeUrl.isEncodedQuery(params)) {
        return params;
      }
      return AnalyzeUrl.encodeQueryChars(params, cs);
    }
    let out: string = '';
    const len: number = params.length;
    let pos: number = 0;
    while (pos <= len) {
      if (out.length > 0) {
        out += '&';
      }
      let amp: number = params.indexOf('&', pos);
      if (amp < 0) {
        amp = len;
      }
      const eq: number = params.indexOf('=', pos);
      let key: string = '';
      let value: string | null = null;
      if (eq < 0 || eq > amp) {
        key = params.substring(pos, amp);
      } else {
        key = params.substring(pos, eq);
        value = params.substring(eq + 1, amp);
      }
      out += AnalyzeUrl.appendEncoded(key, checkEncoded, cs, escapeMode);
      if (value !== null) {
        out += '=' + AnalyzeUrl.appendEncoded(value, checkEncoded, cs, escapeMode);
      }
      pos = amp + 1;
    }
    return out;
  }

  /** 单个 key/value 的编码（AnalyzeUrl.appendEncoded） */
  private static appendEncoded(value: string, checkEncoded: boolean, charset: string,
    escapeMode: boolean): string {
    if (checkEncoded && AnalyzeUrl.isEncodedForm(value)) {
      return value;
    }
    if (escapeMode) {
      return Codec.escape(value);
    }
    return AnalyzeUrl.urlEncode(value, charset);
  }

  // ═════════════ 9) 结构工具 ═════════════

  /**
   * 拆 `url,{...}`：`found=false` 表示没有选项段。
   * 与 legado paramPattern(`\s*,\s*(?=\{`) 一致：命中「后接 { 的逗号」，
   * 逗号前的空白归到选项侧（urlPart 不含尾随空白）。
   */
  static splitOption(ruleUrl: string): AnalyzeOptionSplit {
    const re = new RegExp(OPTION_SPLIT_PATTERN);
    const m: RegExpExecArray | null = re.exec(ruleUrl);
    if (m === null) {
      const none: AnalyzeOptionSplit = { urlPart: ruleUrl, optionText: '', found: false };
      return none;
    }
    const hit: AnalyzeOptionSplit = {
      urlPart: ruleUrl.substring(0, m.index),
      optionText: ruleUrl.substring(m.index + m[0].length),
      found: true
    };
    return hit;
  }

  /** 去掉 baseUrl 尾部的选项段（baseUrl 也可能写成 `https://a.com,{"x":1}`） */
  static stripOptionPart(baseUrl: string): string {
    const split: AnalyzeOptionSplit = AnalyzeUrl.splitOption(baseUrl);
    return split.urlPart;
  }

  /**
   * 替换 `{{…}}`（等价 RuleAnalyzer.innerRule("{{","}}") + chompCodeBalanced）：
   * 支持嵌套大括号与引号内的 `}}`，不平衡时整段原样保留。
   */
  static replaceBraced(text: string, fr: (expr: string) => string): string {
    let out: string = '';
    let i: number = 0;
    while (i < text.length) {
      const open: number = text.indexOf('{{', i);
      if (open < 0) {
        out += text.substring(i);
        break;
      }
      let j: number = open + 2;
      let depth: number = 0;
      let inSingle: boolean = false;
      let inDouble: boolean = false;
      let end: number = -1;
      let buf: string = '';
      while (j < text.length) {
        const ch: string = text.charAt(j);
        if (ch === '\\' && j + 1 < text.length) {
          buf += ch + text.charAt(j + 1);
          j += 2;
          continue;
        }
        if (ch === '\'' && !inDouble) {
          inSingle = !inSingle;
        } else if (ch === '"' && !inSingle) {
          inDouble = !inDouble;
        }
        if (!inSingle && !inDouble) {
          if (ch === '{') {
            depth++;
          } else if (ch === '}') {
            if (depth === 0 && j + 1 < text.length && text.charAt(j + 1) === '}') {
              end = j;
              break;
            }
            if (depth > 0) {
              depth--;
            }
          }
        }
        buf += ch;
        j++;
      }
      if (end < 0) {
        // 不平衡：原样保留剩余部分
        out += text.substring(i);
        break;
      }
      out += text.substring(i, open);
      out += fr(buf);
      i = end + 2;
    }
    return out;
  }

  /**
   * JSON 对象解析，三级兜底（对齐 legado 的 GSONStrict → GSON 宽松）：
   *   ① 严格 JSON
   *   ② repairJson 轻度修复（尾逗号 / 全单引号 / 裸 key）
   *   ③ LenientJson 宽松解析（覆盖**单引号键 + 内含双引号的 body** 这种混合引号写法）
   *
   * 为什么要第 ③ 级：实测 3907 源合集里 1142 个 URL 选项段有 190 个不是严格 JSON，
   * 其中 66 个是混合引号（`{'method':'POST','body':'{"a":1}'}`），
   * repairJson 的「整体换引号」反而会毁掉 body 里的双引号。
   * 解析不出来的后果是整个选项被丢掉 —— method/charset/body/headers 全没了，
   * POST 变 GET，搜索必然失败。
   */
  static parseJsonObjectLenient(text: string): Record<string, ESObject> | null {
    const strict: Record<string, ESObject> | null = JsonUtils.parseObject(text);
    if (strict !== null) {
      return strict;
    }
    const repaired: string = AnalyzeUrl.repairJson(text);
    if (repaired !== text) {
      const repairedObj: Record<string, ESObject> | null = JsonUtils.parseObject(repaired);
      if (repairedObj !== null) {
        return repairedObj;
      }
    }
    return LenientJson.parseObject(text);
  }

  /** 修复常见 JSON 毛病：尾逗号、单引号字符串、未加引号的键 */
  static repairJson(text: string): string {
    let src: string = text.trim();
    // 尾逗号
    src = src.replace(new RegExp(',(\\s*[}\\]])', 'g'), '$1');
    // 全是单引号的对象 → 换成双引号（只在没有双引号时做，避免破坏字符串内容）
    if (src.indexOf('"') < 0 && src.indexOf('\'') >= 0) {
      src = src.split('\'').join('"');
    }
    // 未加引号的键：{, 后面紧跟的标识符加引号
    src = src.replace(new RegExp('([{,]\\s*)([A-Za-z_$][\\w$]*)\\s*:', 'g'), '$1"$2":');
    return src;
  }

  /** 取 JSON 字段的字符串值；类型不对返回空串 */
  static fieldString(obj: Record<string, ESObject>, name: string): string {
    const value: ESObject = obj[name];
    if (value === undefined || value === null) {
      return '';
    }
    if (typeof value === 'string') {
      const s: string = value as string;
      return s.trim().length === 0 ? '' : s;
    }
    if (typeof value === 'number' || typeof value === 'boolean') {
      return AnalyzeUrl.scalarToString(value);
    }
    return '';
  }

  /** 取 JSON 字段的数字值；取不到返回 0 */
  static fieldNumber(obj: Record<string, ESObject>, name: string): number {
    const value: ESObject = obj[name];
    if (value === undefined || value === null) {
      return 0;
    }
    if (typeof value === 'number') {
      const n: number = value as number;
      return Number.isNaN(n) ? 0 : Math.trunc(n);
    }
    if (typeof value === 'string') {
      const n: number = Number.parseInt((value as string).trim(), 10);
      return Number.isNaN(n) ? 0 : n;
    }
    if (typeof value === 'boolean') {
      return (value as boolean) ? 1 : 0;
    }
    return 0;
  }

  /** 取 JSON 字段的布尔值（legado useWebView 语义：null/''/false/'false' 为假） */
  static fieldBool(obj: Record<string, ESObject>, name: string): boolean {
    const value: ESObject = obj[name];
    if (value === undefined || value === null) {
      return false;
    }
    if (typeof value === 'boolean') {
      return value as boolean;
    }
    if (typeof value === 'number') {
      return (value as number) !== 0;
    }
    if (typeof value === 'string') {
      const s: string = (value as string).trim().toLowerCase();
      return !(s.length === 0 || s === 'false' || s === '0');
    }
    return true;
  }

  /** 取请求体：字符串原样，对象/数组序列化成 JSON（legado setBody/getBody） */
  static fieldBody(obj: Record<string, ESObject>, name: string): string {
    const value: ESObject = obj[name];
    if (value === undefined || value === null) {
      return '';
    }
    if (typeof value === 'string') {
      const s: string = value as string;
      return s.trim().length === 0 ? '' : s;
    }
    if (typeof value === 'number' || typeof value === 'boolean') {
      return AnalyzeUrl.scalarToString(value);
    }
    const json: string = JsonUtils.stringify(value);
    return json === 'null' ? '' : json;
  }

  /** 取请求头：对象 → Map；字符串则当 JSON 再解一次（legado getHeaderMap 的两种形态） */
  static fieldHeaders(obj: Record<string, ESObject>, name: string): Map<string, string> {
    const out = new Map<string, string>();
    const value: ESObject = obj[name];
    if (value === undefined || value === null) {
      return out;
    }
    let source: Record<string, ESObject> | null = null;
    if (typeof value === 'string') {
      source = AnalyzeUrl.parseJsonObjectLenient(value as string);
    } else if (typeof value === 'object' && !Array.isArray(value)) {
      source = value as Record<string, ESObject>;
    }
    if (source === null) {
      return out;
    }
    const keys: string[] = Object.keys(source);
    for (let i = 0; i < keys.length; i++) {
      const key: string = keys[i];
      const item: ESObject = source[key];
      if (item === undefined || item === null) {
        continue;
      }
      out.set(key, AnalyzeUrl.scalarToString(item));
    }
    return out;
  }

  /** 标量 → 字符串（对象/数组退化成 JSON 串） */
  static scalarToString(value: ESObject): string {
    if (value === undefined || value === null) {
      return '';
    }
    const kind: string = typeof value;
    if (kind === 'string') {
      return value as string;
    }
    if (kind === 'number') {
      return (value as number).toString();
    }
    if (kind === 'boolean') {
      return (value as boolean) ? 'true' : 'false';
    }
    const json: string = JsonUtils.stringify(value);
    return json === 'null' ? '' : json;
  }

  /** 'POST' / 'post' / ' Head ' → RequestMethod（未知方法按 GET） */
  static toMethod(text: string): RequestMethod {
    const upper: string = text.trim().toUpperCase();
    switch (upper) {
      case 'POST':
        return RequestMethod.POST;
      case 'HEAD':
        return RequestMethod.HEAD;
      case 'PUT':
        return RequestMethod.PUT;
      case 'DELETE':
        return RequestMethod.DELETE;
      case 'PATCH':
        return RequestMethod.PATCH;
      default:
        return RequestMethod.GET;
    }
  }

  /**
   * 从书源 JSON 里提取 concurrentRate 和 bookSourceUrl（作为限流 key）。
   * 书源并发率靠 JSON 传递，避免每个调用点都改签名。
   */
  static concurrentFromSourceJson(sourceJson: string): ConcurrentRateFromSource | null {
    if (sourceJson.length === 0 || sourceJson === '{}') {
      return null;
    }
    const obj: Record<string, ESObject> | null = JsonUtils.parseObject(sourceJson);
    if (obj === null) {
      return null;
    }
    const rate: string = JsonUtils.getString(obj, 'concurrentRate', '');
    const key: string = JsonUtils.getString(obj, 'bookSourceUrl', '');
    if (rate.length === 0 && key.length === 0) {
      return null;
    }
    return { rate: rate, key: key };
  }

  /** scheme://host[:port]；不是绝对地址返回空串 */
  static originOf(url: string): string {
    const at: number = url.indexOf('://');
    if (at < 0) {
      return '';
    }
    const lower: string = url.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return '';
    }
    const hostStart: number = at + 3;
    let end: number = url.length;
    const cuts: string[] = ['/', '?', '#'];
    for (let i = 0; i < cuts.length; i++) {
      const idx: number = url.indexOf(cuts[i], hostStart);
      if (idx >= 0 && idx < end) {
        end = idx;
      }
    }
    return url.substring(0, end);
  }

  /** 去掉 `<js>` 包裹与 `@js:` 前缀，得到纯脚本 */
  static stripJsWrapper(script: string): string {
    let s: string = script.trim();
    const lower: string = s.toLowerCase();
    if (lower.startsWith('<js>') && lower.endsWith('</js>')) {
      return s.substring(4, s.length - 5).trim();
    }
    if (lower.startsWith('@js:')) {
      return s.substring(4).trim();
    }
    return s;
  }

  /** 整数值的浮点文本归整（JS 返回 2.0 时 URL 里要写 2 而不是 2.0） */
  static normalizeNumberText(text: string): string {
    const s: string = text.trim();
    if (!/^-?\d+\.0+$/.test(s)) {
      return text;
    }
    return s.substring(0, s.indexOf('.'));
  }

  /** 读第 idx 个字符（代理对整体返回，避免把 emoji 拆坏） */
  static readCharAt(text: string, index: number): string {
    const code: number = text.charCodeAt(index);
    if (code >= 0xD800 && code <= 0xDBFF && index + 1 < text.length) {
      const low: number = text.charCodeAt(index + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        return text.substring(index, index + 2);
      }
    }
    return text.charAt(index);
  }

  /** 取正则第 idx 组（不存在返回空串） */
  static matchGroup(m: RegExpExecArray, index: number): string {
    const value: string | undefined = m[index];
    return value === undefined || value === null ? '' : value;
  }

  static startsWithIgnoreCase(text: string, prefix: string): boolean {
    if (text.length < prefix.length) {
      return false;
    }
    return text.substring(0, prefix.length).toLowerCase() === prefix.toLowerCase();
  }

  /** 日志/警告里截断长规则串 */
  static clip(text: string): string {
    const oneLine: string = text.split('\n').join(' ').split('\r').join(' ');
    return oneLine.length <= 120 ? oneLine : oneLine.substring(0, 120) + '…';
  }

  static pickString(value: string | undefined, def: string): string {
    return value === undefined ? def : value;
  }

  static pickNumber(value: number | undefined, def: number): number {
    return value === undefined || Number.isNaN(value) ? def : value;
  }

  static errorResponse(url: string, message: string): StrResponse {
    const resp: StrResponse = {
      ok: false,
      code: 0,
      body: '',
      headers: new Map<string, string>(),
      finalUrl: url,
      error: message,
      cookies: '',
      charset: '',
      callTime: 0
    };
    return resp;
  }

  // ═════════════ 10) 只读视图 / 诊断 ═════════════

  /** 规则里出现的所有 warning（JS 没注入、选项非法、能力不支持…） */
  getWarnings(): string[] {
    return this.warnings;
  }

  /** 是否 POST 系（POST/PUT/PATCH） */
  isPost(): boolean {
    return this.method === RequestMethod.POST || this.method === RequestMethod.PUT
      || this.method === RequestMethod.PATCH;
  }

  /** 实际会用的 UA（header 里有就用 header 的） */
  getUserAgent(): string {
    const key: string = this.findHeaderKey('user-agent');
    if (key.length === 0) {
      return this.userAgent;
    }
    const value: string | undefined = this.headerMap.get(key);
    return value === undefined ? this.userAgent : value;
  }

  /** 大小写无关找头名，返回原始 key；没有返回空串 */
  findHeaderKey(name: string): string {
    const lower: string = name.toLowerCase();
    let hit: string = '';
    this.headerMap.forEach((value: string, key: string) => {
      if (hit.length === 0 && key.toLowerCase() === lower) {
        hit = key;
      }
    });
    return hit;
  }

  /** 大小写无关取头值；没有返回空串 */
  headerOf(name: string): string {
    const key: string = this.findHeaderKey(name);
    if (key.length === 0) {
      return '';
    }
    const value: string | undefined = this.headerMap.get(key);
    return value === undefined ? '' : value;
  }

  private warn(message: string): void {
    if (this.warnings.length < MAX_WARNINGS) {
      this.warnings.push(message);
    }
    console.warn('AnalyzeUrl: ' + message);
  }

  private warningSuffix(): string {
    return this.warnings.length === 0 ? '' : '（warnings: ' + this.warnings.join(' | ') + '）';
  }
}

// ───────────────────────── CustomUrl ─────────────────────────

/**
 * 迁移自 CustomUrl.kt：把「书源 URL 规则串 + 附加属性」相互转换。
 * 用于书源编辑/规则改写时保留选项段（`url,{"webView":true}` ↔ {url, attrs}）。
 */
export class CustomUrl {
  private mUrl: string = '';
  private attribute: Map<string, ESObject> = new Map<string, ESObject>();

  constructor(url: string) {
    const split: AnalyzeOptionSplit = AnalyzeUrl.splitOption(url);
    this.mUrl = split.urlPart.trim();
    if (!split.found) {
      return;
    }
    const obj: Record<string, ESObject> | null = AnalyzeUrl.parseJsonObjectLenient(split.optionText);
    if (obj === null) {
      return;
    }
    const keys: string[] = Object.keys(obj);
    for (let i = 0; i < keys.length; i++) {
      this.attribute.set(keys[i], obj[keys[i]]);
    }
  }

  /** 设置/删除属性（value 传 null 表示删除） */
  putAttribute(name: string, value: ESObject): CustomUrl {
    if (value === null || value === undefined) {
      this.attribute.delete(name);
    } else {
      this.attribute.set(name, value);
    }
    return this;
  }

  getUrl(): string {
    return this.mUrl;
  }

  getAttr(): Map<string, ESObject> {
    return this.attribute;
  }

  /** 拼回规则串：属性为空时只给 URL */
  toString(): string {
    if (this.attribute.size === 0) {
      return this.mUrl;
    }
    const obj: Record<string, ESObject> = {};
    this.attribute.forEach((value: ESObject, name: string) => {
      obj[name] = value;
    });
    return this.mUrl + ',' + JsonUtils.stringify(obj);
  }
}
