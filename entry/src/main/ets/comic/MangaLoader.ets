/**
 * 漫画图片加载与落盘缓存：预加载当前页 ±N、并发限流、失败重试与失败页标记
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/help/book/BookHelp.kt
 *       saveImages() / saveImage() / getImage() / getImageSuffix()  —— 并发下载 + 按 URL 哈希落盘
 *   · app/src/main/java/io/legado/app/help/coil/MangaPrefetchRequests.kt（未纳入参考集）
 *       预取请求窗口 —— 本文件用 MangaReaderState.computePrefetchWindow 同口径实现
 *   · app/src/main/java/io/legado/app/data/repository/manga/DefaultMangaReaderSession.kt
 *       prefetchNextCount / prefetchPrevCount —— 前后各预取 N 页
 *   · app/src/main/java/io/legado/app/help/ConcurrentRateLimiter.kt（→ utils 侧 net/Semaphore.ets）
 *
 * 与 Kotlin 侧的差异：
 *   · legado 用 `downloadDir/cache/<book>/<chapter>/<md5>.jpg` 三级目录（方便整本清理）。
 *     这里按任务约定简化为「一层 cacheDir + url 哈希文件名」：章节级别的目录树由调用方
 *     按章传入不同的 cacheDir（例如 cache/manga/<bookUrl哈希>/<chapterIndex>/）。少一层
 *     路径拼装就少一类跨章串页的 bug。
 *   · legado 走 Coil 的 ImageLoader（带内存 LRU、区域解码、webtoon 分块）。鸿蒙侧图像解码
 *     是 @kit.ImageKit 的职责，属 UI 层；本文件只保证「字节已在磁盘上」，并把刚下载的
 *     字节原样交给调用方（省掉一次回读）。因此 MangaPageLoad.bytes 为 null 表示
 *     「文件在缓存里，要用自己读」，不是失败。
 *   · 网络：legado 用 OkHttp；本项目 net/HttpClient 只出 StrResponse（字符串正文），
 *     二进制会被字符集解码毁掉。故本文件自带一个**只下载字节**的
 *     HttpMangaImageFetcher（@ohos.net.http + ARRAY_BUFFER），与 HttpClient 不共用实现，
 *     但同样遵守「失败不抛、用完 destroy()」两条约定。
 *   · 失败隔离是硬要求：任何一页失败只标记该页（failedIndices），不 reject、不阻塞其他页。
 *     整批预取用 Promise.all —— 因为 ensurePage 永不 reject，所以不会短路。
 */
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Semaphore, sleep } from '../net/Semaphore';
import { Codec } from '../utils/Codec';
import { FileUtils } from '../utils/FileUtils';
import { MANGA_PREFETCH_RADIUS, computePrefetchWindow } from './MangaReaderState';
import { SettingsBridge, KEY_STRIP_REFERER, KEY_BLOCK_PRIVATE_NET } from '../utils/SettingsBridge';

/** 默认并发上限（漫画单页几百 KB，3 路并发在移动网络上收益最高、也最不容易被限速） */
export const MANGA_DEFAULT_CONCURRENCY: number = 3;

/** 默认重试次数（不含首次）；1 次足够覆盖握手抖动，再差就是源站问题 */
export const MANGA_DEFAULT_MAX_RETRIES: number = 1;

/** 私网/回环地址字面量判定（与 HttpClient.validateUrl 口径一致），供直连 fetcher 复用 */
function isPrivateUrl(url: string): boolean {
  const lower: string = url.toLowerCase();
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
    return true;
  }
  const rest: string = lower.substring(lower.indexOf('://') + 3);
  const cut: number = rest.search(/[/\?#]/);
  let host: string = cut >= 0 ? rest.substring(0, cut) : rest;
  const at: number = host.indexOf('@');
  if (at >= 0) {
    host = host.substring(at + 1);
  }
  const colon: number = host.indexOf(':');
  if (host.startsWith('[')) {
    const end: number = host.indexOf(']');
    host = end > 0 ? host.substring(1, end) : host;
  } else if (colon >= 0) {
    host = host.substring(0, colon);
  }
  return host === 'localhost' || host === '127.0.0.1' || host === '::1' || host === '0.0.0.0' ||
    host === '169.254.169.254' || host === 'metadata.google.internal' ||
    host.startsWith('127.') || host.startsWith('10.') || host.startsWith('192.168.') ||
    host.startsWith('169.254.') || host.startsWith('172.');
}

/** 默认重试退避基数（ms），第 n 次重试等 n * base */
export const MANGA_DEFAULT_RETRY_DELAY_MS: number = 200;

/** 默认连接/读取超时（ms） */
const DEFAULT_CONNECT_TIMEOUT: number = 15000;
const DEFAULT_READ_TIMEOUT: number = 30000;

/** 后缀兜底（UrlUtil.getSuffix 的默认值，与 legado getImageSuffix 一致） */
const DEFAULT_IMAGE_SUFFIX: string = 'jpg';

// ────────────────────────── 抓取层 ──────────────────────────

/** 一次字节抓取的结果（永不抛：失败信息在 error 里） */
export class MangaFetchResult {
  ok: boolean = false;
  /** HTTP 状态码；网络层失败（超时/DNS/断网）为 0 */
  code: number = 0;
  /** 图片原始字节（ok=false 时为空） */
  bytes: Uint8Array = new Uint8Array(0);
  /** 响应 Content-Type（诊断用） */
  contentType: string = '';
  error: string = '';
}

/** 字节抓取器抽象：便于断言用假实现替换真网络（MangaLoader 只依赖这个接口） */
export interface MangaImageFetcher {
  fetch(url: string, headers: Map<string, string>): Promise<MangaFetchResult>;
}

/**
 * 真实实现：@ohos.net.http + ARRAY_BUFFER。
 * 与 net/HttpClient 的差别只在「要不要解码成字符串」，其余约定一致：
 * 不抛异常、用完 destroy()、默认带 UA/Referer（防盗链站点不带 Referer 会返回 403 图片）。
 */
export class HttpMangaImageFetcher implements MangaImageFetcher {
  private userAgent: string = 'Mozilla/5.0 (Linux; HarmonyOS) LegadoHarmony';
  private referer: string = '';

  /** 设置 UA（部分图床按 UA 返回不同尺寸） */
  setUserAgent(userAgent: string): void {
    this.userAgent = userAgent;
  }

  /** 设置全局 Referer（留空表示不发送，由调用方在 headers 里按需覆盖） */
  setReferer(referer: string): void {
    this.referer = referer;
  }

  async fetch(url: string, headers: Map<string, string>): Promise<MangaFetchResult> {
    const result: MangaFetchResult = new MangaFetchResult();
    if (url === null || url === undefined || url.trim().length === 0) {
      result.error = '图片地址为空';
      return result;
    }
    let request: http.HttpRequest | null = null;
    try {
      request = http.createHttp();
      const headerRecord: Record<string, string> = {};
      headerRecord['User-Agent'] = this.userAgent;
      headerRecord['Accept'] = 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8';
      // 「去除 Referer」开关：不写显式 Referer，也剥离书源自带的 Referer 头
      const stripReferer: boolean = SettingsBridge.bool(KEY_STRIP_REFERER, false);
      if (!stripReferer && this.referer.length > 0) {
        headerRecord['Referer'] = this.referer;
      }
      if (headers !== undefined && headers !== null) {
        // Record 有索引签名，可以动态写键；Map.forEach 的第二个参数就是键
        headers.forEach((value: string, key: string) => {
          if (stripReferer && key.toLowerCase() === 'referer') {
            return;
          }
          headerRecord[key] = value;
        });
      }
      // 「禁止访问局域网」开关：这个 fetcher 是直连（不走 HttpClient），需自行拦截私网
      if (SettingsBridge.bool(KEY_BLOCK_PRIVATE_NET, false) && isPrivateUrl(url)) {
        result.error = '目标为私网/回环地址，已被拦截';
        return result;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headerRecord,
        // 图片是二进制，绝不能让平台先转 string
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: DEFAULT_CONNECT_TIMEOUT,
        readTimeout: DEFAULT_READ_TIMEOUT,
        usingCache: false,
        priority: 1
      };
      const raw: http.HttpResponse = await request.request(url, options);
      const code: number = raw.responseCode as number;
      result.code = code;
      const contentType: string = MangaLoader.headerOf(raw.header, 'content-type');
      result.contentType = contentType;
      if (code < 200 || code >= 300) {
        result.error = 'HTTP ' + code.toString();
        return result;
      }
      const payload: string | Object | ArrayBuffer = raw.result;
      if (payload === null || payload === undefined) {
        result.error = '响应为空';
        return result;
      }
      if (typeof payload === 'string') {
        // expectDataType 理论上不会走到这里；真走了说明拿到的不是图片
        result.error = '响应不是二进制图片';
        return result;
      }
      const bytes: Uint8Array = new Uint8Array(payload as ArrayBuffer);
      if (bytes.length === 0) {
        result.error = '图片字节为空';
        return result;
      }
      result.bytes = bytes;
      result.ok = true;
      return result;
    } catch (e) {
      const error = e as BusinessError;
      result.code = 0;
      result.error = error !== null && error !== undefined && error.message !== undefined
        ? error.message : '图片下载失败';
      return result;
    } finally {
      if (request !== null) {
        try {
          request.destroy();
        } catch (ignore) {
          // destroy 失败不影响结果
        }
      }
    }
  }
}

// ────────────────────────── 加载结果 ──────────────────────────

/** 一页的加载结果。ok=false 时 error 说明原因，其余字段仍是合法值（绝不 null） */
export class MangaPageLoad {
  /** 页序号（0 起） */
  index: number = 0;

  /** 该页地址 */
  url: string = '';

  /** 是否可用（缓存命中或本次下载成功） */
  ok: boolean = false;

  /** 是否直接命中磁盘缓存（没有发生网络请求） */
  fromCache: boolean = false;

  /** 缓存文件绝对路径；写盘失败或页非法时为空串 */
  path: string = '';

  /** 本次下载到的字节；命中缓存时为 null（要用请 readCachedBytes） */
  bytes: Uint8Array | null = null;

  /** 失败原因（成功为空串；写盘失败时 ok 仍为 true，此处给出提示） */
  error: string = '';

  /** 尝试次数（1 表示首次即成功，没有重试） */
  attempts: number = 0;

  /** 最后一次响应的 HTTP 状态码（网络层失败为 0） */
  code: number = 0;

  /** 复制一份并把 index/url 换成调用方的（同 URL 被多页共享时的去重路径） */
  cloneFor(index: number, url: string): MangaPageLoad {
    const copy: MangaPageLoad = new MangaPageLoad();
    copy.index = index;
    copy.url = url;
    copy.ok = this.ok;
    copy.fromCache = this.fromCache;
    copy.path = this.path;
    copy.bytes = this.bytes;
    copy.error = this.error;
    copy.attempts = this.attempts;
    copy.code = this.code;
    return copy;
  }
}

/** 加载器统计（调参/自检用） */
export interface MangaLoaderStats {
  /** 当前章页数 */
  pageCount: number;
  /** 已成功加载并落盘的页数 */
  cached: number;
  /** 失败页数 */
  failed: number;
  /** 在飞去重表里的 URL 数 */
  inFlight: number;
  /** 当前占用许可的请求数 */
  activeRequests: number;
  /** 历史最大同时请求数（应 <= concurrency） */
  peakConcurrency: number;
  /** 真正发出去的网络请求数（含重试） */
  requestCount: number;
  /** 命中磁盘缓存的次数 */
  cacheHitCount: number;
}

/** 加载器配置 */
export class MangaLoaderConfig {
  /** 落盘目录（按章区分） */
  cacheDir: string = '';

  /** 并发上限 */
  concurrency: number = MANGA_DEFAULT_CONCURRENCY;

  /** 重试次数（不含首次） */
  maxRetries: number = MANGA_DEFAULT_MAX_RETRIES;

  /** 重试退避基数（ms）；0 表示不等待（断言用） */
  retryDelayMs: number = MANGA_DEFAULT_RETRY_DELAY_MS;

  /** 预取半径（当前页前后各几页） */
  prefetchRadius: number = MANGA_PREFETCH_RADIUS;

  /** 附加请求头（Referer/Cookie 等，由书源侧决定） */
  headers: Map<string, string> = new Map<string, string>();

  constructor(cacheDir: string, concurrency?: number) {
    this.cacheDir = cacheDir === null || cacheDir === undefined ? '' : cacheDir;
    if (concurrency !== undefined && concurrency > 0) {
      this.concurrency = Math.floor(concurrency);
    }
  }
}

/**
 * 漫画图片加载器（一个实例对应一章）。
 *
 * 关键行为：
 *   · ensurePage 永不 reject：失败只体现在返回值的 ok=false + 记录到 failed 表
 *   · 同一 URL 并发请求只发一次（in-flight 去重），多页共享同一张图也不会重复下载
 *   · 命中磁盘缓存直接返回，不发请求
 *   · prefetchAround 只预取窗口内的页，窗口由 computePrefetchWindow 决定（由近及远）
 */
export class MangaLoader {
  private config: MangaLoaderConfig;
  private fetcher: MangaImageFetcher;
  private semaphore: Semaphore;
  private urls: string[] = [];
  /** URL → 在飞任务（去重） */
  private inFlight: Map<string, Promise<MangaPageLoad>> = new Map<string, Promise<MangaPageLoad>>();
  /** 页序号 → 失败原因（失败页标记；ensurePage 仍允许重试，只是不做无谓的自动重试） */
  private failed: Map<number, string> = new Map<number, string>();
  /** 页序号 → 最近一次成功结果（UI 可直接取 path） */
  private resolved: Map<number, MangaPageLoad> = new Map<number, MangaPageLoad>();
  private activeCount: number = 0;
  private peakCount: number = 0;
  private requestCount: number = 0;
  private cacheHitCount: number = 0;

  constructor(fetcher: MangaImageFetcher, config: MangaLoaderConfig) {
    this.fetcher = fetcher;
    this.config = config;
    const permits: number = config.concurrency > 0 ? config.concurrency : 1;
    this.semaphore = new Semaphore(permits);
  }

  // ────────────────────────── 页列表 ──────────────────────────

  /** 换章：设置页地址列表并清空本章所有状态（缓存文件不动，换回来还能命中） */
  setPages(urls: string[]): void {
    this.urls = [];
    if (urls !== null && urls !== undefined) {
      for (let i = 0; i < urls.length; i++) {
        const one: string = urls[i] === null || urls[i] === undefined ? '' : urls[i].trim();
        this.urls.push(one);
      }
    }
    this.inFlight.clear();
    this.failed.clear();
    this.resolved.clear();
    this.activeCount = 0;
    this.requestCount = 0;
    this.cacheHitCount = 0;
  }

  get pageCount(): number {
    return this.urls.length;
  }

  /** 取某页地址；越界返回空串 */
  urlAt(index: number): string {
    if (index < 0 || index >= this.urls.length) {
      return '';
    }
    return this.urls[index];
  }

  /** 追加页（书源分页加载/滚动到底续载时用） */
  appendPages(urls: string[]): void {
    if (urls === null || urls === undefined) {
      return;
    }
    for (let i = 0; i < urls.length; i++) {
      const one: string = urls[i] === null || urls[i] === undefined ? '' : urls[i].trim();
      this.urls.push(one);
    }
  }

  // ────────────────────────── 缓存路径 ──────────────────────────

  /**
   * 缓存文件名 = url 的 md5 前 16 位 + 合法后缀（legado getImageFile 的做法）。
   * 后缀走 Codec.getSuffix：只接受 [a-zA-Z0-9]{1,5}，因此不可能出现 `../` 之类的路径穿越。
   */
  fileNameOf(url: string): string {
    const hash: string = Codec.md5_16(url === null || url === undefined ? '' : url);
    const suffix: string = Codec.getSuffix(url === null || url === undefined ? '' : url,
      DEFAULT_IMAGE_SUFFIX).toLowerCase();
    return hash + '.' + suffix;
  }

  /** 缓存文件绝对路径 */
  cachePathOf(url: string): string {
    return FileUtils.getPath(this.config.cacheDir, [this.fileNameOf(url)]);
  }

  /** 该页缓存文件路径（页非法返回空串） */
  cachePathAt(index: number): string {
    const url: string = this.urlAt(index);
    return url.length === 0 ? '' : this.cachePathOf(url);
  }

  /** 缓存文件是否已在磁盘上 */
  async isCached(index: number): Promise<boolean> {
    const path: string = this.cachePathAt(index);
    if (path.length === 0) {
      return false;
    }
    return await FileUtils.exist(path);
  }

  /**
   * 读缓存字节（给图像解码用）。页非法或缓存未命中返回空数组，不抛。
   * 注意：ensurePage 命中缓存时不会把字节读进内存（漫画一章几十 MB，读满会 OOM）。
   */
  async readCachedBytes(index: number): Promise<Uint8Array> {
    const path: string = this.cachePathAt(index);
    if (path.length === 0) {
      return new Uint8Array(0);
    }
    if (!(await FileUtils.exist(path))) {
      return new Uint8Array(0);
    }
    return await FileUtils.readBytes(path);
  }

  // ────────────────────────── 预取窗口 ──────────────────────────

  /** 预取窗口（由近及远的页序号），与 MangaReaderState 同一口径 */
  prefetchWindow(current: number, radius?: number): number[] {
    const r: number = radius === undefined ? this.config.prefetchRadius : radius;
    return computePrefetchWindow(current, this.urls.length, r);
  }

  // ────────────────────────── 加载 ──────────────────────────

  /**
   * 确保某一页可用（缓存命中 or 下载成功）。
   * **永不抛**：任何异常都变成 ok=false 的返回值和 failed 标记。
   */
  async ensurePage(index: number): Promise<MangaPageLoad> {
    const result: MangaPageLoad = new MangaPageLoad();
    result.index = index;
    const url: string = this.urlAt(index);
    result.url = url;
    if (url.length === 0) {
      result.error = index < 0 || index >= this.urls.length ? '页码越界' : '图片地址为空';
      this.failed.set(index, result.error);
      return result;
    }
    const path: string = this.cachePathOf(url);
    // ① 磁盘缓存命中
    if (await FileUtils.exist(path)) {
      result.ok = true;
      result.fromCache = true;
      result.path = path;
      this.cacheHitCount++;
      this.failed.delete(index);
      this.resolved.set(index, result);
      return result;
    }
    // ② 同一 URL 的在飞任务去重（多页共享一张图只下一次）
    const existing: Promise<MangaPageLoad> | undefined = this.inFlight.get(url);
    const task: Promise<MangaPageLoad> = existing === undefined
      ? this.startDownload(url, path) : existing;
    const shared: MangaPageLoad = await task;
    const outcome: MangaPageLoad = shared.cloneFor(index, url);
    if (outcome.ok) {
      this.failed.delete(index);
      this.resolved.set(index, outcome);
    } else {
      this.failed.set(index, outcome.error);
    }
    return outcome;
  }

  /**
   * 预取当前页前后各 radius 页（默认 2）。
   * Promise.all 不会因单页失败而短路：ensurePage 永不 reject。
   * 返回顺序与窗口一致（由近及远），便于调用方逐个上屏。
   */
  async prefetchAround(current: number, radius?: number): Promise<MangaPageLoad[]> {
    const window: number[] = this.prefetchWindow(current, radius);
    const tasks: Promise<MangaPageLoad>[] = [];
    for (let i = 0; i < window.length; i++) {
      tasks.push(this.ensurePage(window[i]));
    }
    const settled: MangaPageLoad[] = await Promise.all(tasks);
    return settled;
  }

  /** 重试所有失败页（逐页重试，仍失败就继续留在 failed 表里） */
  async retryFailed(): Promise<MangaPageLoad[]> {
    const indices: number[] = this.failedIndices();
    const tasks: Promise<MangaPageLoad>[] = [];
    for (let i = 0; i < indices.length; i++) {
      tasks.push(this.ensurePage(indices[i]));
    }
    if (tasks.length === 0) {
      return [];
    }
    return await Promise.all(tasks);
  }

  /** 该页是否在失败表里 */
  isFailed(index: number): boolean {
    return this.failed.has(index);
  }

  /** 失败页序号（升序） */
  failedIndices(): number[] {
    const out: number[] = [];
    this.failed.forEach((reason: string, index: number) => {
      out.push(index);
    });
    out.sort((a: number, b: number): number => a - b);
    return out;
  }

  /** 失败页与原因（UI 的「重试这些页」列表用） */
  failures(): Map<number, string> {
    const copy: Map<number, string> = new Map<number, string>();
    this.failed.forEach((reason: string, index: number) => {
      copy.set(index, reason);
    });
    return copy;
  }

  /** 清掉失败标记（不清缓存），下次 ensurePage 会重新尝试 */
  clearFailures(): void {
    this.failed.clear();
  }

  /** 最近一次成功结果（没加载过返回 null） */
  resultOf(index: number): MangaPageLoad | null {
    const hit: MangaPageLoad | undefined = this.resolved.get(index);
    return hit === undefined ? null : hit;
  }

  /** 清空本章缓存文件，返回删除的页数 */
  async clearCache(): Promise<number> {
    let removed: number = 0;
    for (let i = 0; i < this.urls.length; i++) {
      const path: string = this.cachePathOf(this.urls[i]);
      if (await FileUtils.exist(path)) {
        if (await FileUtils.deletePath(path, false)) {
          removed++;
        }
      }
    }
    this.resolved.clear();
    this.failed.clear();
    return removed;
  }

  stats(): MangaLoaderStats {
    const stats: MangaLoaderStats = {
      pageCount: this.urls.length,
      cached: this.resolved.size,
      failed: this.failed.size,
      inFlight: this.inFlight.size,
      activeRequests: this.activeCount,
      peakConcurrency: this.peakCount,
      requestCount: this.requestCount,
      cacheHitCount: this.cacheHitCount
    };
    return stats;
  }

  // ────────────────────────── 内部：下载 ──────────────────────────

  /** 注册在飞任务（同一 URL 只发一轮请求） */
  private startDownload(url: string, path: string): Promise<MangaPageLoad> {
    const task: Promise<MangaPageLoad> = this.downloadWithRetry(url, path);
    this.inFlight.set(url, task);
    task.then((done: MangaPageLoad) => {
      // 无论成功失败都清掉在飞项，避免失败页把后续重试也堵在同一个 promise 上
      const current: Promise<MangaPageLoad> | undefined = this.inFlight.get(url);
      if (current === task) {
        this.inFlight.delete(url);
      }
    });
    return task;
  }

  /** 重试循环：网络错误/5xx/429/408 重试，其余 4xx 直接放弃 */
  private async downloadWithRetry(url: string, path: string): Promise<MangaPageLoad> {
    const result: MangaPageLoad = new MangaPageLoad();
    result.url = url;
    result.path = path;
    const maxAttempts: number = this.config.maxRetries >= 0 ? this.config.maxRetries + 1 : 1;
    let lastError: string = '';
    let lastCode: number = 0;
    for (let attempt = 1; attempt <= maxAttempts; attempt++) {
      if (attempt > 1 && this.config.retryDelayMs > 0) {
        await sleep(this.config.retryDelayMs * (attempt - 1));
      }
      const fetched: MangaFetchResult = await this.fetchOnce(url);
      result.attempts = attempt;
      result.code = fetched.code;
      lastCode = fetched.code;
      if (fetched.ok) {
        result.ok = true;
        result.bytes = fetched.bytes;
        result.fromCache = false;
        // 落盘：写失败不算加载失败（字节已给调用方），但要把原因带出去
        const written: boolean = await FileUtils.writeBytes(path, fetched.bytes);
        if (!written) {
          result.path = '';
          result.error = '缓存写入失败';
        }
        return result;
      }
      lastError = fetched.error.length > 0 ? fetched.error : '图片加载失败';
      if (!MangaLoader.isRetriable(fetched.code)) {
        break;
      }
    }
    result.ok = false;
    result.code = lastCode;
    result.error = lastError.length > 0 ? lastError : '图片加载失败';
    return result;
  }

  /** 单次抓取（受信号量约束）；不抛 */
  private async fetchOnce(url: string): Promise<MangaFetchResult> {
    await this.semaphore.acquire();
    this.activeCount++;
    if (this.activeCount > this.peakCount) {
      this.peakCount = this.activeCount;
    }
    this.requestCount++;
    try {
      return await this.fetcher.fetch(url, this.config.headers);
    } catch (e) {
      const error = e as BusinessError;
      const failed: MangaFetchResult = new MangaFetchResult();
      failed.error = error !== null && error !== undefined && error.message !== undefined
        ? error.message : '图片加载失败';
      return failed;
    } finally {
      this.activeCount--;
      this.semaphore.release();
    }
  }

  /** HTTP 状态码是否值得重试（0=网络层失败，必然重试） */
  static isRetriable(code: number): boolean {
    if (code === 0) {
      return true;
    }
    if (code >= 500) {
      return true;
    }
    return code === 408 || code === 425 || code === 429;
  }

  /** 从响应头里取某个字段（大小写不敏感；取不到返回空串） */
  static headerOf(header: Object, name: string): string {
    if (header === null || header === undefined) {
      return '';
    }
    const record: Record<string, string> = header as Record<string, string>;
    const keys: string[] = Object.keys(record);
    const target: string = name.toLowerCase();
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].toLowerCase() === target) {
        const value: string = record[keys[i]];
        return typeof value === 'string' ? value : '';
      }
    }
    return '';
  }
}
