/**
 * 迁移自 legado:
 *   app/src/main/java/io/legado/app/help/http/OkHttpUtils.kt（5793 B）
 *   app/src/main/java/io/legado/app/help/http/HttpHelper.kt（8992 B，okHttpClient 构建段）
 *   app/src/main/java/io/legado/app/help/http/StrResponse.kt（1907 B）
 *   app/src/main/java/io/legado/app/help/http/RequestMethod.kt（82 B）
 * 差异：
 *   · OkHttp 拦截器链（UA / Keep-Alive / cookieJar / 缓存控制 / 解压）→ 塌缩进
 *     perform() 一处：header 组装、cookie 读写、gzip 由 @ohos.net.http 自动处理
 *   · `Response` + `ResponseBody` 双层结构 → 单个 StrResponse（鸿蒙一次返回完整 body，
 *     没有流式 body 概念；StrResponse.raw/errorBody 因此不存在，改成 headers + error 字符串）
 *   · OkHttp 的 dispatcher 线程池 + ConcurrentRateLimiter → net/Semaphore.ets 的两级限流
 *   · OkHttp `retryOnConnectionFailure` 只重试连接失败 → 这里按需求对 5xx / 超时 / 429
 *     做指数退避重试（retry 默认 1 次）
 *   · OkHttp 的 `followRedirects(false)` → 鸿蒙 maxRedirects=0（@since 23，本项目基线 API 26）
 *   · `ResponseBody.text()` 的 EncodingDetect.getHtmlEncode → 见 detectCharset()，
 *     顺序：强制 charset → BOM → Content-Type → HTML meta → utf-8 → gbk → big5
 *   · SSLHelper 的「不校验证书」没有对应实现：鸿蒙 http 默认就是系统 CA 校验，
 *     要放宽请自行传 caPath/caData，本文件不提供跳过校验的开关
 *
 * 未实现（明确声明，不写占位）：
 *   · postMultipart / 文件上传（MultiFormData）——书源引擎不用，需要时另写
 *   · 代理（getProxyClient）——业务侧还没提需求，且需读系统代理配置
 *
 * 用法：
 *   const resp = await HttpClient.get('https://example.com/a');
 *   if (resp.ok) { use(resp.body); }
 *
 *   const req = new HttpRequest('https://example.com/search')
 *     .setMethod(RequestMethod.POST)
 *     .header('Referer', 'https://example.com/')
 *     .setForm(form)
 *     .setRetry(2)
 *     .setMaxRedirects(0);
 *   const resp2 = await HttpClient.request(req);
 */

import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { CookieStore } from './CookieStore';
import { DomainLimiter, LimiterStats, sleep } from './Semaphore';
import { SettingsBridge, KEY_BLOCK_PRIVATE_NET, KEY_STRIP_REFERER } from '../utils/SettingsBridge';

// ───────────────────────── 默认参数 ─────────────────────────

/** 连接超时（ms）。legado 为 15s（OkHttpClient.connectTimeout） */
export const DEFAULT_CONNECT_TIMEOUT: number = 15000;

/** 读超时（ms）。legado 为 60s（OkHttpClient.readTimeout） */
export const DEFAULT_READ_TIMEOUT: number = 60000;

/** 最大重定向次数。0 = 禁止跟随；-1 = 用平台默认（30） */
export const DEFAULT_MAX_REDIRECTS: number = 10;

/** 失败重试次数（额外次数，不含首次请求） */
export const DEFAULT_RETRY: number = 1;

/** 全局并发上限 */
export const DEFAULT_GLOBAL_CONCURRENCY: number = 16;

/** 单域名并发上限（书源引擎抓章时同域别打太猛） */
export const DEFAULT_DOMAIN_CONCURRENCY: number = 4;

/** 指数退避基准（ms）与上限（ms）：base * 2^attempt，封顶 cap */
export const RETRY_BACKOFF_BASE_MS: number = 300;

/** 退避上限 */
export const RETRY_BACKOFF_MAX_MS: number = 5000;

/**
 * 默认 UA。legado 从 settings.userAgent 取（用户可改），这里给一个内置兜底，
 * 调用方可随时用 HttpRequest.header('User-Agent', ...) 覆盖。
 */
export const DEFAULT_USER_AGENT: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/124.0.0.0 Safari/537.36';

/** 字符集识别候选顺序（utf-8 先判合法性，再按 gbk → big5 试） */
export const CHARSET_UTF8: string = 'utf-8';
export const CHARSET_GBK: string = 'gbk';
export const CHARSET_BIG5: string = 'big5';

/**
 * 书源并发率（BaseSource.concurrentRate）解析："limit/intervalMs"，如 "3/1000"。
 * 格式非法返回 null（调用方忽略，用默认限流）。
 */
export interface ConcurrentRate {
  limit: number;
  intervalMs: number;
}

export function parseConcurrentRate(text: string): ConcurrentRate | null {
  if (text.length === 0) {
    return null;
  }
  const parts: string[] = text.split('/');
  if (parts.length !== 2) {
    return null;
  }
  const limit: number = Number(parts[0].trim());
  const intervalMs: number = Number(parts[1].trim());
  if (!Number.isFinite(limit) || !Number.isFinite(intervalMs) || limit <= 0 || intervalMs <= 0) {
    return null;
  }
  return { limit: Math.floor(limit), intervalMs: Math.floor(intervalMs) };
}

// ───────────────────────── 基础类型 ─────────────────────────

/**
 * 请求方法。legado 的 RequestMethod 只有 GET/POST/HEAD，这里按需求补 PUT/DELETE/PATCH。
 */
export enum RequestMethod {
  GET = 'GET',
  POST = 'POST',
  PUT = 'PUT',
  DELETE = 'DELETE',
  HEAD = 'HEAD',
  PATCH = 'PATCH'
}

/**
 * 统一响应结构（对应 legado StrResponse）。
 * 全部字段必有值：网络失败也是 StrResponse（ok=false, code=0, error=原因），
 * 调用方不需要 try/catch 包每一处请求。
 */
/**
 * 请求取消令牌（供 AI 对话「停止生成」等长时间请求用）。
 *
 * 鸿蒙 @ohos.net.http 没有 AbortController，取消只能靠 `HttpRequest.destroy()`。
 * 令牌持有当前活跃请求句柄：cancel() 立即置位并 destroy()，让 perform() 的 await 抛错；
 * 若取消发生在请求创建前，bind() 会立即销毁。默认构造的令牌不影响任何请求。
 */
export class RequestCancellation {
  cancelled: boolean = false;
  private handle: http.HttpRequest | null = null;

  bind(request: http.HttpRequest): void {
    this.handle = request;
    if (this.cancelled) {
      try {
        request.destroy();
      } catch (e) {
        // 已销毁/未连接：忽略
      }
    }
  }

  unbind(): void {
    this.handle = null;
  }

  cancel(): void {
    this.cancelled = true;
    const h: http.HttpRequest | null = this.handle;
    if (h !== null) {
      try {
        h.destroy();
      } catch (e) {
        // 已销毁：忽略
      }
    }
  }

  static isCancelled(token: RequestCancellation | null): boolean {
    return token !== null && token.cancelled;
  }
}

export interface StrResponse {
  /** 是否成功（2xx），对齐 OkHttp Response.isSuccessful */
  ok: boolean;
  /** HTTP 状态码；网络层失败（超时/DNS/断网）时为 0 */
  code: number;
  /** 解码后的响应正文（按响应字符集智能解码） */
  body: string;
  /** 原始响应字节；仅二进制导入（阅读排版 zip）使用，文本请求为空数组 */
  bytes?: Uint8Array;
  /** 响应头；key 统一小写，便于大小写无关查找 */
  headers: Map<string, string>;
  /** 最终得到的地址（见 resolveFinalUrl 的说明） */
  finalUrl: string;
  /** 错误描述，成功时为空串 */
  error: string;
  /** 服务端下发的原始 cookie 串（未解析属性） */
  cookies: string;
  /** body 实际使用的字符集 */
  charset: string;
  /** 本次请求耗时（ms，含重定向，不含重试等待） */
  callTime: number;
}

/** 内部：一次解码尝试的结果 */
interface DecodeAttempt {
  ok: boolean;
  text: string;
}

/** 内部：解码结果 */
interface DecodeResult {
  text: string;
  charset: string;
}

// ───────────────────────── 请求参数 ─────────────────────────

/**
 * 一次请求的全部参数。链式 setter 返回自身。
 * 做成 class 而不是裸对象，是为了给 ArkTS 一个确定的类型（禁裸字面量鸭子赋值）。
 */
export class HttpRequest {
  url: string = '';
  method: RequestMethod = RequestMethod.GET;
  /** 自定义请求头；key 不区分大小写（内部统一转小写） */
  headers: Map<string, string> = new Map<string, string>();
  /** 请求体（GET/HEAD 会被忽略） */
  body: string = '';
  /** 强制响应编码，空串 = 智能识别 */
  charset: string = '';
  connectTimeout: number = DEFAULT_CONNECT_TIMEOUT;
  readTimeout: number = DEFAULT_READ_TIMEOUT;
  /** 最大重定向次数；0 = 不跟随；-1 = 平台默认 */
  maxRedirects: number = DEFAULT_MAX_REDIRECTS;
  /** 重试次数（额外次数） */
  retry: number = DEFAULT_RETRY;
  /** 是否自动带/存 cookie */
  useCookie: boolean = true;
  /** 限流桶 key，空串 = 按二级域名 */
  limiterKey: string = '';
  /** 书源并发率，形如 "3/1000"（1000ms 内最多 3 并发）；空串 = 用全局默认 */
  concurrentRate: string = '';
  /** 是否允许命中 HTTP 缓存 */
  usingCache: boolean = false;
  /** 允许访问私网/回环地址。默认 true：本地阅读器常用局域网自建书源；
   *  导入不可信第三方书源时可设 false 收紧（P0-3/P1） */
  allowPrivateNetwork: boolean = true;
  /** 可选取消令牌：AI 对话「停止生成」用；null = 不可取消（默认，不影响现有调用） */
  cancellation: RequestCancellation | null = null;

  constructor(url: string) {
    this.url = url;
  }

  /** 加一个请求头（同名覆盖） */
  header(name: string, value: string): HttpRequest {
    this.headers.set(name, value);
    return this;
  }

  /** 批量加请求头 */
  headerAll(headers: Map<string, string>): HttpRequest {
    headers.forEach((value: string, key: string) => {
      this.headers.set(key, value);
    });
    return this;
  }

  setMethod(method: RequestMethod): HttpRequest {
    this.method = method;
    return this;
  }

  setBody(body: string): HttpRequest {
    this.body = body;
    return this;
  }

  /** form 提交（application/x-www-form-urlencoded，值自动 encodeURIComponent） */
  setForm(form: Map<string, string>): HttpRequest {
    let out = '';
    form.forEach((value: string, key: string) => {
      if (out.length > 0) {
        out = out + '&';
      }
      out = out + encodeURIComponent(key) + '=' + encodeURIComponent(value);
    });
    this.body = out;
    if (!this.headers.has('content-type')) {
      this.headers.set('content-type', 'application/x-www-form-urlencoded');
    }
    if (this.method === RequestMethod.GET) {
      this.method = RequestMethod.POST;
    }
    return this;
  }

  /** JSON 提交 */
  setJson(json: string): HttpRequest {
    this.body = json;
    this.headers.set('content-type', 'application/json; charset=UTF-8');
    if (this.method === RequestMethod.GET) {
      this.method = RequestMethod.POST;
    }
    return this;
  }

  setCharset(charset: string): HttpRequest {
    this.charset = charset;
    return this;
  }

  setTimeout(connectTimeoutMs: number, readTimeoutMs: number): HttpRequest {
    this.connectTimeout = connectTimeoutMs;
    this.readTimeout = readTimeoutMs;
    return this;
  }

  setMaxRedirects(n: number): HttpRequest {
    this.maxRedirects = n;
    return this;
  }

  setRetry(n: number): HttpRequest {
    this.retry = n > 0 ? n : 0;
    return this;
  }

  setUseCookie(use: boolean): HttpRequest {
    this.useCookie = use;
    return this;
  }

  setLimiterKey(key: string): HttpRequest {
    this.limiterKey = key;
    return this;
  }

  /** 设置书源并发率（"limit/intervalMs"）：对该 limiterKey 桶生效 */
  setConcurrentRate(rate: string): HttpRequest {
    this.concurrentRate = rate;
    return this;
  }

  /** 收紧到只允许公网（拒绝私网/回环/元数据地址）。默认放行以保护局域网自建书源 */
  setAllowPrivateNetwork(allow: boolean): HttpRequest {
    this.allowPrivateNetwork = allow;
    return this;
  }

  setUsingCache(use: boolean): HttpRequest {
    this.usingCache = use;
    return this;
  }
}

// ───────────────────────── 客户端 ─────────────────────────

/**
 * 网络层门面。全静态：进程内共享一个限流器。
 * 所有公开方法都不抛异常，失败信息落在 StrResponse.error / ok=false。
 */
export class HttpClient {
  private static limiter: DomainLimiter =
    new DomainLimiter(DEFAULT_GLOBAL_CONCURRENCY, DEFAULT_DOMAIN_CONCURRENCY);

  /** 调整并发：全局上限 / 单域（或单限流 key）上限 */
  static setConcurrency(globalLimit: number, perDomainLimit: number, minIntervalMs: number = 0): void {
    HttpClient.limiter.setGlobalLimit(globalLimit);
    HttpClient.limiter.setBucketLimit(perDomainLimit);
    HttpClient.limiter.setMinInterval(minIntervalMs);
  }

  /** 当前限流状态（日志/调试面板） */
  static limiterStats(): LimiterStats {
    return HttpClient.limiter.stats();
  }

  // ── 便捷入口 ──

  static async get(url: string, headers?: Map<string, string>, charset?: string): Promise<StrResponse> {
    const req = new HttpRequest(url).setMethod(RequestMethod.GET);
    HttpClient.applyOptional(req, headers, charset);
    return await HttpClient.request(req);
  }

  static async post(url: string, body: string, headers?: Map<string, string>,
    charset?: string): Promise<StrResponse> {
    const req = new HttpRequest(url).setMethod(RequestMethod.POST).setBody(body);
    HttpClient.applyOptional(req, headers, charset);
    return await HttpClient.request(req);
  }

  static async put(url: string, body: string, headers?: Map<string, string>,
    charset?: string): Promise<StrResponse> {
    const req = new HttpRequest(url).setMethod(RequestMethod.PUT).setBody(body);
    HttpClient.applyOptional(req, headers, charset);
    return await HttpClient.request(req);
  }

  static async delete(url: string, headers?: Map<string, string>,
    charset?: string): Promise<StrResponse> {
    const req = new HttpRequest(url).setMethod(RequestMethod.DELETE);
    HttpClient.applyOptional(req, headers, charset);
    return await HttpClient.request(req);
  }

  /** 只要正文：成功返回 body，失败返回空串（失败原因看 request() 的 StrResponse） */
  static async getText(url: string, headers?: Map<string, string>, charset?: string): Promise<string> {
    const resp = await HttpClient.get(url, headers, charset);
    return resp.ok ? resp.body : '';
  }

  /**
   * 执行请求：限流 → 单次请求 → 失败按指数退避重试。
   * 返回的 StrResponse 一定是最终结果（不会抛异常）。
   */
  static async request(req: HttpRequest): Promise<StrResponse> {
    // P0-3：发请求前校验 URL scheme 与（可选）私网目标；不合法直接返回失败响应，不抛
    const urlError: string = HttpClient.validateUrl(req);
    if (urlError.length > 0) {
      return HttpClient.failedResponse(req, urlError, 0);
    }
    const bucketKey = req.limiterKey.length > 0 ? req.limiterKey : CookieStore.subDomain(req.url);
    // 书源并发率：把 "limit/intervalMs" 应用到该 key 的限流桶（同书源所有请求共享）
    if (req.concurrentRate.length > 0) {
      const rate = parseConcurrentRate(req.concurrentRate);
      if (rate !== null) {
        HttpClient.limiter.setRateFor(bucketKey, rate.limit, rate.intervalMs);
      }
    }
    // P1：POST/PUT/PATCH/DELETE 等非幂等方法默认不重试（5xx/超时可能已产生副作用）
    const idempotent: boolean = req.method === RequestMethod.GET || req.method === RequestMethod.HEAD;
    const extraRetry = (idempotent && req.retry > 0) ? req.retry : 0;
    let attempt = 0;
    while (true) {
      // 取消后不再重试（否则停止生成会被退避重试拖住）
      if (RequestCancellation.isCancelled(req.cancellation)) {
        return HttpClient.failedResponse(req, '已取消', 0);
      }
      const resp = await HttpClient.limiter.run(bucketKey, (): Promise<StrResponse> => {
        return HttpClient.perform(req);
      });
      const lastAttempt = attempt >= extraRetry;
      if (RequestCancellation.isCancelled(req.cancellation)) {
        resp.error = '已取消';
        return resp;
      }
      if (lastAttempt || !HttpClient.shouldRetry(resp)) {
        return resp;
      }
      await sleep(HttpClient.backoffDelay(attempt));
      attempt++;
    }
  }

  // ── 单次请求（不限流、不重试） ──

  private static async perform(req: HttpRequest): Promise<StrResponse> {
    const startedAt = Date.now();
    const request = http.createHttp();
    const cancelToken: RequestCancellation | null = req.cancellation;
    if (cancelToken !== null) {
      cancelToken.bind(request);
    }
    try {
      const headerRecord = await HttpClient.buildHeaders(req);
      const options: http.HttpRequestOptions = {
        method: HttpClient.toHttpMethod(req.method),
        header: headerRecord,
        // 统一要 ArrayBuffer：字符集识别必须看原始字节，让平台先转 string 会把编码搞坏
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: req.connectTimeout > 0 ? req.connectTimeout : DEFAULT_CONNECT_TIMEOUT,
        readTimeout: req.readTimeout > 0 ? req.readTimeout : DEFAULT_READ_TIMEOUT,
        usingCache: req.usingCache,
        priority: 1
      };
      // maxRedirects：@since 23（本项目基线 API 26）；<0 表示不设置，用平台默认 30
      if (req.maxRedirects >= 0) {
        options.maxRedirects = req.maxRedirects;
      }
      if (req.body.length > 0 && req.method !== RequestMethod.GET && req.method !== RequestMethod.HEAD) {
        options.extraData = req.body;
      }

      const raw: http.HttpResponse = await request.request(req.url, options);
      const code: number = raw.responseCode as number;
      const headers = HttpClient.headerToMap(raw.header);
      const rawCookies: string = typeof raw.cookies === 'string' ? raw.cookies : '';

      // cookie 落盘失败不影响响应
      if (req.useCookie && rawCookies.length > 0) {
        try {
          await CookieStore.saveResponseCookies(req.url, rawCookies);
        } catch (cookieErr) {
          const ce = cookieErr as BusinessError;
          console.warn('HttpClient 保存 cookie 失败: ' + ce.message);
        }
      }

      const decoded = HttpClient.decodeResponse(raw, headers, req.charset);
      let rawBytes: Uint8Array = new Uint8Array(0);
      if (typeof raw.result !== 'string' && raw.resultType !== http.HttpDataType.OBJECT &&
        raw.result !== undefined && raw.result !== null) {
        rawBytes = new Uint8Array(raw.result as ArrayBuffer);
      }
      const resp: StrResponse = {
        ok: code >= 200 && code < 300,
        code: code,
        body: decoded.text,
        bytes: rawBytes,
        headers: headers,
        finalUrl: HttpClient.resolveFinalUrl(req.url, headers),
        error: '',
        cookies: rawCookies,
        charset: decoded.charset,
        callTime: Date.now() - startedAt
      };
      return resp;
    } catch (e) {
      const err = e as BusinessError;
      const failed: StrResponse = {
        ok: false,
        code: 0,
        body: '',
        headers: new Map<string, string>(),
        finalUrl: req.url,
        // 主动取消（destroy）导致的异常不应显示成网络错误
        error: RequestCancellation.isCancelled(cancelToken) ? '已取消' : HttpClient.describeError(err),
        cookies: '',
        charset: '',
        callTime: Date.now() - startedAt
      };
      return failed;
    } finally {
      if (cancelToken !== null) {
        cancelToken.unbind();
      }
      // @ohos.net.http 要求用完 destroy()，否则连接句柄泄漏
      try {
        request.destroy();
      } catch (ignore) {
        console.warn('HttpClient destroy 失败（可忽略）');
      }
    }
  }

  // ── 请求头组装 ──

  /**
   * 组装最终请求头（对应 legado 的 UA/Keep-Alive 拦截器 + CookieManager.loadRequest）：
   * 默认头 → 调用方头（覆盖）→ 内置 cookie（与显式 Cookie 头合并，显式优先）
   * 不设置 Accept-Encoding：@ohos.net.http 自带 gzip 处理，手动设置会拿不到解压后的 body。
   */
  private static async buildHeaders(req: HttpRequest): Promise<Record<string, string>> {
    const merged = new Map<string, string>();
    merged.set('user-agent', DEFAULT_USER_AGENT);
    merged.set('accept', '*/*');
    merged.set('accept-language', 'zh-CN,zh;q=0.9,en;q=0.8');
    req.headers.forEach((value: string, key: string) => {
      merged.set(key.toLowerCase(), value);
    });
    // legado 约定：UA 显式传字符串 "null" 表示「不要发 UA」
    if (merged.get('user-agent') === 'null') {
      merged.delete('user-agent');
    }
    // 「去除 Referer」开关：出站前剥离，减少被站点溯源。
    // 需在 cookie 合并之前处理，避免任何下游再把它加回来。
    if (SettingsBridge.bool(KEY_STRIP_REFERER, false)) {
      merged.delete('referer');
    }

    if (req.useCookie) {
      const jarCookie = await HttpClient.safeGetCookie(req.url);
      if (jarCookie.length > 0) {
        const explicit = merged.get('cookie');
        merged.set('cookie', CookieStore.mergeCookieString(explicit === undefined ? '' : explicit, jarCookie));
      }
    }

    if (req.body.length > 0 && (req.method === RequestMethod.POST || req.method === RequestMethod.PUT
      || req.method === RequestMethod.PATCH) && !merged.has('content-type')) {
      merged.set('content-type', 'application/x-www-form-urlencoded');
    }

    const out: Record<string, string> = {};
    merged.forEach((value: string, key: string) => {
      out[key] = value;
    });
    return out;
  }

  private static async safeGetCookie(url: string): Promise<string> {
    try {
      return await CookieStore.getCookie(url);
    } catch (e) {
      const err = e as BusinessError;
      console.warn('HttpClient 读取 cookie 失败: ' + err.message);
      return '';
    }
  }

  private static toHttpMethod(method: RequestMethod): http.RequestMethod {
    switch (method) {
      case RequestMethod.GET:
        return http.RequestMethod.GET;
      case RequestMethod.POST:
        return http.RequestMethod.POST;
      case RequestMethod.PUT:
        return http.RequestMethod.PUT;
      case RequestMethod.DELETE:
        return http.RequestMethod.DELETE;
      case RequestMethod.HEAD:
        return http.RequestMethod.HEAD;
      case RequestMethod.PATCH:
        return http.RequestMethod.PATCH;
      default:
        return http.RequestMethod.GET;
    }
  }

  // ── 重试 ──

  /** 值得重试：网络层失败（code=0，含超时/DNS/断连）、5xx、408、429 */
  /**
   * P0-3：请求 URL 安全校验。
   *   · 强制 http/https —— book 源里出现 file:// / javascript: / data: 一律拒绝，
   *     避免字体 spec / 恶意规则读沙箱文件或注入脚本；
   *   · allowPrivateNetwork=false 时，额外拒绝回环 / 私网 / 链路本地 / 云元数据地址。
   *     默认 true：legado 类阅读器大量使用局域网自建书源，默认拦截会误伤。
   * 说明：DNS rebinding 需要连接层解析后校验 IP，本地客户端无该能力，此处只做字面量判定。
   * @returns 错误原因；空串 = 通过
   */
  private static validateUrl(req: HttpRequest): string {
    const url: string = req.url;
    if (url.length === 0) {
      return 'URL 为空';
    }
    const lower: string = url.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return '仅允许 http(s) 协议: ' + url.substring(0, 48);
    }
    // 全局「禁止访问局域网」开关开启时，无视单次请求的放行标志，强制拦截私网。
    // 默认关闭：保留局域网自建书源的可用性。
    const blockPrivate: boolean = SettingsBridge.bool(KEY_BLOCK_PRIVATE_NET, false);
    if (req.allowPrivateNetwork && !blockPrivate) {
      return '';
    }
    // 去掉 scheme 与 userinfo，取 host 段
    const rest: string = url.substring(lower.indexOf('://') + 3);
    const at: number = rest.indexOf('@');
    const hostPort: string = at >= 0 ? rest.substring(at + 1) : rest;
    const cut: number = hostPort.search(/[/\?#]/);
    let host: string = cut >= 0 ? hostPort.substring(0, cut) : hostPort;
    // IPv6 字面量 [::1]
    if (host.startsWith('[')) {
      const end: number = host.indexOf(']');
      host = end > 0 ? host.substring(1, end) : host;
    } else {
      const colon: number = host.indexOf(':');
      if (colon >= 0) {
        host = host.substring(0, colon);
      }
    }
    const h: string = host.toLowerCase();
    if (h === 'localhost' || h === '127.0.0.1' || h === '::1' || h === '0.0.0.0' ||
        h === '169.254.169.254' || h === 'metadata.google.internal' ||
        h.startsWith('127.') || h.startsWith('10.') || h.startsWith('192.168.') ||
        h.startsWith('169.254.') || h.startsWith('172.')) {
      return '目标为私网/回环/元数据地址，已被拦截（可 setAllowPrivateNetwork(true) 放行）';
    }
    return '';
  }

  /** 构造一个失败响应（URL 校验失败、超时等复用），避免各处手写对象字面量 */
  private static failedResponse(req: HttpRequest, error: string, callTime: number): StrResponse {
    const failed: StrResponse = {
      ok: false,
      code: 0,
      body: '',
      headers: new Map<string, string>(),
      finalUrl: req.url,
      error: error,
      cookies: '',
      charset: '',
      callTime: callTime
    };
    return failed;
  }

  private static shouldRetry(resp: StrResponse): boolean {
    if (resp.code === 0) {
      return true;
    }
    if (resp.code >= 500) {
      return true;
    }
    return resp.code === 408 || resp.code === 429;
  }

  /** 指数退避：base * 2^attempt，封顶 RETRY_BACKOFF_MAX_MS */
  private static backoffDelay(attempt: number): number {
    let delay = RETRY_BACKOFF_BASE_MS;
    for (let i = 0; i < attempt; i++) {
      delay = delay * 2;
      if (delay >= RETRY_BACKOFF_MAX_MS) {
        return RETRY_BACKOFF_MAX_MS;
      }
    }
    return delay;
  }

  // ── 响应头 ──

  /** Object（鸿蒙的 header 是 JSON 对象）→ Map，key 统一小写 */
  private static headerToMap(header: Object): Map<string, string> {
    const out = new Map<string, string>();
    try {
      const rec = header as Record<string, string>;
      const keys: string[] = Object.keys(rec);
      for (let i = 0; i < keys.length; i++) {
        const key = keys[i];
        const value = rec[key];
        if (typeof value === 'string') {
          out.set(key.toLowerCase(), value);
        }
      }
    } catch (e) {
      console.warn('HttpClient 解析响应头失败（忽略）');
    }
    return out;
  }

  /** 大小写无关取头（Map 的 key 已小写） */
  static headerOf(headers: Map<string, string>, name: string): string {
    const v = headers.get(name.toLowerCase());
    return v === undefined ? '' : v;
  }

  /**
   * 最终地址。
   * 注意：@ohos.net.http 的 HttpResponse 不暴露重定向后的 URL，所以：
   *   · 响应头有 content-location → 用它（相对路径按请求 URL 展开）
   *   · 否则只能是请求 URL（跟随重定向时可能与真实最终地址不同，需要精确值
   *     请用 maxRedirects=0 自己跟 Location）
   */
  private static resolveFinalUrl(requestUrl: string, headers: Map<string, string>): string {
    // 优先 location（302/301 的最终地址），其次 content-location
    const location = HttpClient.headerOf(headers, 'location');
    if (location.length > 0) {
      return HttpClient.resolveUrl(requestUrl, location);
    }
    const contentLocation = HttpClient.headerOf(headers, 'content-location');
    if (contentLocation.length === 0) {
      return requestUrl;
    }
    return HttpClient.resolveUrl(requestUrl, contentLocation);
  }

  /**
   * 相对地址解析（书源正文里的相对链接也用它）。
   * 支持：绝对地址、//host/path、/root/path、相对路径、?query、#fragment。
   */
  static resolveUrl(baseUrl: string, ref: string): string {
    if (ref.length === 0) {
      return baseUrl;
    }
    const lower = ref.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return ref;
    }
    const origin = HttpClient.originOf(baseUrl);
    if (lower.startsWith('//')) {
      const scheme = baseUrl.toLowerCase().startsWith('https://') ? 'https:' : 'http:';
      return scheme + ref;
    }
    if (ref.startsWith('/')) {
      return origin + ref;
    }
    const path = HttpClient.pathOf(baseUrl);
    const slash = path.lastIndexOf('/');
    const dir = slash >= 0 ? path.substring(0, slash + 1) : '/';
    return origin + HttpClient.normalizePath(dir + ref);
  }

  /** scheme://host[:port] */
  private static originOf(url: string): string {
    const at = url.indexOf('://');
    if (at < 0) {
      return url;
    }
    const hostStart = at + 3;
    let end = url.length;
    const cuts: string[] = ['/', '?', '#'];
    for (let i = 0; i < cuts.length; i++) {
      const idx = url.indexOf(cuts[i], hostStart);
      if (idx >= 0 && idx < end) {
        end = idx;
      }
    }
    return url.substring(0, end);
  }

  /** URL 的 path 部分（无 path 时返回 '/'） */
  private static pathOf(url: string): string {
    const origin = HttpClient.originOf(url);
    if (url.length <= origin.length) {
      return '/';
    }
    let rest = url.substring(origin.length);
    const q = rest.indexOf('?');
    if (q >= 0) {
      rest = rest.substring(0, q);
    }
    const h = rest.indexOf('#');
    if (h >= 0) {
      rest = rest.substring(0, h);
    }
    return rest.length === 0 ? '/' : rest;
  }

  /** 消解 path 里的 "." 和 ".." */
  private static normalizePath(path: string): string {
    const q = path.indexOf('?');
    const query = q >= 0 ? path.substring(q) : '';
    const raw = q >= 0 ? path.substring(0, q) : path;
    const segs = raw.split('/');
    const stack: string[] = [];
    for (let i = 0; i < segs.length; i++) {
      const seg = segs[i];
      if (seg === '.') {
        continue;
      }
      if (seg === '..') {
        if (stack.length > 1) {
          stack.pop();
        }
        continue;
      }
      stack.push(seg);
    }
    let out = stack.join('/');
    if (out.length === 0) {
      out = '/';
    }
    if (!out.startsWith('/')) {
      out = '/' + out;
    }
    return out + query;
  }

  // ── 字符集识别与解码 ──

  private static decodeResponse(raw: http.HttpResponse, headers: Map<string, string>,
    forcedCharset: string): DecodeResult {
    const result: string | Object | ArrayBuffer = raw.result;
    if (typeof result === 'string') {
      // 平台已按自己的判断转成字符串（内容很短或 expectDataType 未生效时）
      const asString: DecodeResult = {
        text: result,
        charset: forcedCharset.length > 0 ? HttpClient.normalizeCharset(forcedCharset) : CHARSET_UTF8
      };
      return asString;
    }
    if (raw.resultType === http.HttpDataType.OBJECT) {
      const asObject: DecodeResult = { text: JSON.stringify(result), charset: CHARSET_UTF8 };
      return asObject;
    }
    const buffer = result as ArrayBuffer;
    const bytes = new Uint8Array(buffer);
    const headerCharset = HttpClient.charsetFromContentType(HttpClient.headerOf(headers, 'content-type'));
    return HttpClient.decodeBytes(bytes, headerCharset, forcedCharset);
  }

  /**
   * 字节 → 文本。顺序（与需求一致：utf-8 → gbk → big5 依次试）：
   *   1. 调用方强制 charset
   *   2. BOM（UTF-8 / UTF-16LE / UTF-16BE）
   *   3. HTTP Content-Type 的 charset
   *   4. HTML <meta charset>（只看前 4KB，且仅当还没声明编码）
   *   5. 严格按 utf-8 合法性判定
   *   6. gbk 严格解码 → big5 严格解码
   *   7. 都不成立：gbk 容错解码（宁可出替换字符，也不返回空）
   */
  private static decodeBytes(bytes: Uint8Array, headerCharset: string, forcedCharset: string): DecodeResult {
    if (bytes.length === 0) {
      const empty: DecodeResult = { text: '', charset: CHARSET_UTF8 };
      return empty;
    }

    // 1) 强制
    if (forcedCharset.length > 0) {
      const forced = HttpClient.normalizeCharset(forcedCharset);
      const attempt = HttpClient.tryDecode(bytes, forced, false);
      if (attempt.ok) {
        const r: DecodeResult = { text: attempt.text, charset: forced };
        return r;
      }
    }

    // 2) BOM
    if (bytes.length >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF) {
      const sliced = bytes.subarray(3);
      const attempt = HttpClient.tryDecode(sliced, 'utf-8', false);
      const r: DecodeResult = { text: attempt.text, charset: 'utf-8' };
      return r;
    }
    if (bytes.length >= 2 && bytes[0] === 0xFF && bytes[1] === 0xFE) {
      const attempt = HttpClient.tryDecode(bytes.subarray(2), 'utf-16le', false);
      const r: DecodeResult = { text: attempt.text, charset: 'utf-16le' };
      return r;
    }
    if (bytes.length >= 2 && bytes[0] === 0xFE && bytes[1] === 0xFF) {
      const attempt = HttpClient.tryDecode(bytes.subarray(2), 'utf-16be', false);
      const r: DecodeResult = { text: attempt.text, charset: 'utf-16be' };
      return r;
    }

    // 3) + 4) 声明的编码
    let declared = headerCharset;
    if (declared.length === 0) {
      declared = HttpClient.sniffHtmlCharset(bytes);
    }
    if (declared.length > 0) {
      // GBK 解码器对 UTF-8 字节不会失败、也不产生 U+FFFD，会静默解出乱码。
      // 若字节本身是合法 UTF-8 而声明的是非 UTF-8 编码，优先按 UTF-8（P2）。
      const declaredIsUtf8: boolean = HttpClient.normalizeCharset(declared) === CHARSET_UTF8;
      if (!declaredIsUtf8 && HttpClient.isValidUtf8(bytes)) {
        const utf8attempt = HttpClient.tryDecode(bytes, CHARSET_UTF8, false);
        if (utf8attempt.ok) {
          const r: DecodeResult = { text: utf8attempt.text, charset: CHARSET_UTF8 };
          return r;
        }
      }
      const attempt = HttpClient.tryDecode(bytes, declared, true);
      if (attempt.ok) {
        const r: DecodeResult = { text: attempt.text, charset: declared };
        return r;
      }
      // 声明的编码解不动（服务端说谎很常见）→ 继续往下试
    }

    // 5) utf-8
    if (HttpClient.isValidUtf8(bytes)) {
      const attempt = HttpClient.tryDecode(bytes, CHARSET_UTF8, false);
      if (attempt.ok) {
        const r: DecodeResult = { text: attempt.text, charset: CHARSET_UTF8 };
        return r;
      }
    }

    // 6) gbk → big5
    const gbk = HttpClient.tryDecode(bytes, CHARSET_GBK, true);
    if (gbk.ok) {
      const r: DecodeResult = { text: gbk.text, charset: CHARSET_GBK };
      return r;
    }
    const big5 = HttpClient.tryDecode(bytes, CHARSET_BIG5, true);
    if (big5.ok) {
      const r: DecodeResult = { text: big5.text, charset: CHARSET_BIG5 };
      return r;
    }

    // 7) 兜底：容错解码
    const fallback = HttpClient.tryDecode(bytes, CHARSET_GBK, false);
    const r: DecodeResult = { text: fallback.text, charset: CHARSET_GBK };
    return r;
  }

  /** 按指定编码解码；strict=true 时解出替换字符或抛异常都算失败 */
  private static tryDecode(bytes: Uint8Array, charset: string, strict: boolean): DecodeAttempt {
    try {
      const options: util.TextDecoderOptions = { fatal: strict, ignoreBOM: false };
      const decoder = util.TextDecoder.create(charset, options);
      const text = decoder.decodeToString(bytes);
      if (strict && text.indexOf('\uFFFD') >= 0) {
        const failed: DecodeAttempt = { ok: false, text: '' };
        return failed;
      }
      const ok: DecodeAttempt = { ok: true, text: text };
      return ok;
    } catch (e) {
      const failed: DecodeAttempt = { ok: false, text: '' };
      return failed;
    }
  }

  /** Content-Type → charset（"text/html; charset=GBK" → "gbk"） */
  static charsetFromContentType(contentType: string): string {
    if (contentType.length === 0) {
      return '';
    }
    const idx = contentType.toLowerCase().indexOf('charset=');
    if (idx < 0) {
      return '';
    }
    let value = contentType.substring(idx + 8).trim();
    const semi = value.indexOf(';');
    if (semi >= 0) {
      value = value.substring(0, semi);
    }
    if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
      value = value.substring(1, value.length - 1);
    }
    return HttpClient.normalizeCharset(value.trim());
  }

  /** 从 HTML 头部嗅探 <meta charset> / <meta http-equiv content="...charset=..."> */
  private static sniffHtmlCharset(bytes: Uint8Array): string {
    const limit = bytes.length < 4096 ? bytes.length : 4096;
    const head = bytes.subarray(0, limit);
    let probe = '';
    try {
      probe = util.TextDecoder.create('utf-8', { fatal: false, ignoreBOM: false } as util.TextDecoderOptions)
        .decodeToString(head);
    } catch (e) {
      return '';
    }
    const re = new RegExp('charset\\s*=\\s*["\']?\\s*([A-Za-z0-9_\\-]+)', 'i');
    const m = re.exec(probe);
    if (m === null || m.length < 2) {
      return '';
    }
    return HttpClient.normalizeCharset(m[1]);
  }

  /** 编码名归一化：别名统一到 TextDecoder 认识的名字 */
  static normalizeCharset(charset: string): string {
    const c = charset.trim().toLowerCase();
    if (c.length === 0) {
      return '';
    }
    if (c === 'utf8' || c === 'utf-8' || c === 'unicode-1-1-utf-8') {
      return 'utf-8';
    }
    if (c === 'gb2312' || c === 'gbk' || c === 'gb18030' || c === 'x-gbk') {
      // gb2312 是 gbk 子集，统一按 gbk 解
      return 'gbk';
    }
    if (c === 'big5' || c === 'big-5' || c === 'cp950' || c === 'big5-hkscs') {
      return 'big5';
    }
    if (c === 'utf-16' || c === 'utf16' || c === 'utf-16le') {
      return 'utf-16le';
    }
    if (c === 'utf-16be') {
      return 'utf-16be';
    }
    if (c === 'latin1' || c === 'latin-1') {
      return 'iso-8859-1';
    }
    return c;
  }

  /** 严格 UTF-8 合法性检查（GBK/Big5 的中文串通常在这里被否掉） */
  private static isValidUtf8(b: Uint8Array): boolean {
    let i = 0;
    while (i < b.length) {
      const c = b[i];
      if (c < 0x80) {
        i++;
        continue;
      }
      let need = 0;
      let cp = 0;
      if ((c & 0xE0) === 0xC0) {
        need = 1;
        cp = c & 0x1F;
      } else if ((c & 0xF0) === 0xE0) {
        need = 2;
        cp = c & 0x0F;
      } else if ((c & 0xF8) === 0xF0) {
        need = 3;
        cp = c & 0x07;
      } else {
        return false;
      }
      if (i + need >= b.length) {
        return false;
      }
      for (let k = 1; k <= need; k++) {
        const cc = b[i + k];
        if ((cc & 0xC0) !== 0x80) {
          return false;
        }
        cp = (cp << 6) | (cc & 0x3F);
      }
      if (need === 2 && cp < 0x800) {
        return false;
      }
      if (need === 3 && (cp < 0x10000 || cp > 0x10FFFF)) {
        return false;
      }
      if (cp >= 0xD800 && cp <= 0xDFFF) {
        return false;
      }
      i += need + 1;
    }
    return true;
  }

  // ── 杂项 ──

  private static applyOptional(req: HttpRequest, headers?: Map<string, string>, charset?: string): void {
    if (headers !== undefined) {
      req.headerAll(headers);
    }
    if (charset !== undefined && charset.length > 0) {
      req.setCharset(charset);
    }
  }

  private static describeError(err: BusinessError): string {
    const code = typeof err.code === 'number' ? err.code : 0;
    const message = typeof err.message === 'string' ? err.message : '未知网络错误';
    if (code === 0) {
      return message;
    }
    return '[' + code + '] ' + message;
  }
}
