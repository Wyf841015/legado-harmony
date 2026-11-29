/**
 * 后台 WebView 取 HTML 服务 —— 书源 `webView:true` 选项的落地实现。
 * 上游：AnalyzeUrl.kt / BackstageWebView.kt（GPL-3.0）。
 *
 * 架构（HarmonyOS ArkWeb 硬约束）：
 * - WebviewController 非静态方法必须绑定到真实 Web 组件，不能凭空 new。
 *   所以本服务不自己创建 Web，而是由「常驻隐藏 Web 组件宿主」注册一个渲染器
 *   （render 回调）。没有宿主时如实降级，不假装成功。
 * - 渲染是异步的（onPageEnd），所以用 Promise + 请求 id 队列：
 *   fetch() 把请求挂进 pending，宿主渲染完调 resolve(id, html)。
 * - 超时兜底：15s 未回调则 resolve 空串并报错，绝不无限挂起。
 *
 * 用法：
 *   WebViewFetcher.instance().registerRenderer((req) => { ... });  // 宿主页面
 *   const html = await WebViewFetcher.instance().fetch(url, headers); // AnalyzeUrl.send
 */
/** 一次 WebView 渲染请求 */
export class WebViewRenderRequest {
  requestId: number = 0;
  url: string = '';
  headers: Map<string, string> = new Map<string, string>();
  /**
   * 渲染完成后要在 WebView 里执行的 JS（上游 webJs）。
   * 执行结果**替换** HTML 交回调用方 —— 上游 BackstageWebView 就是这个语义：
   * webJs 常常写成 `document.querySelector('.content').innerHTML`，
   * 书源期望拿到的是脚本结果而不是整页 DOM。
   */
  js: string = '';
  /** onPageEnd 之后额外等待（ms，上游 webViewDelayTime）；0 表示用默认 1200ms */
  delayMs: number = 0;

  constructor(requestId: number, url: string, headers: Map<string, string>,
    js: string = '', delayMs: number = 0) {
    this.requestId = requestId;
    this.url = url;
    this.headers = headers;
    this.js = js;
    this.delayMs = delayMs;
  }
}

/** 渲染器签名：宿主 Web 组件实现（加载 URL → onPageEnd 后回调 resolve） */
export type WebViewRenderer = (req: WebViewRenderRequest) => void;

/** 取 HTML 结果 */
export class WebViewFetchResult {
  ok: boolean = false;
  html: string = '';
  finalUrl: string = '';
  error: string = '';
}

interface PendingEntry {
  resolve: (value: WebViewFetchResult) => void;
  timerId: number;
}

export class WebViewFetcher {
  private static instanceHolder: WebViewFetcher | null = null;
  private renderer: WebViewRenderer | null = null;
  private pending: Map<number, PendingEntry> = new Map<number, PendingEntry>();
  private nextId: number = 1;
  private currentRequest: WebViewRenderRequest | null = null;
  /** 渲染超时（ms）：与正文短超时一致，避免「一直加载中」 */
  private timeoutMs: number = 15000;

  static instance(): WebViewFetcher {
    if (WebViewFetcher.instanceHolder === null) {
      WebViewFetcher.instanceHolder = new WebViewFetcher();
    }
    return WebViewFetcher.instanceHolder;
  }

  /** 宿主注册渲染器；传 null 注销 */
  registerRenderer(renderer: WebViewRenderer | null): void {
    this.renderer = renderer;
  }

  hasRenderer(): boolean {
    return this.renderer !== null;
  }

  /** 设置超时（测试可注入短值） */
  setTimeoutMs(ms: number): void {
    this.timeoutMs = ms > 0 ? ms : 15000;
  }

  /** 请求渲染。返回 Promise，宿主 resolve 或超时后兑现。 */
  fetch(url: string, headers: Map<string, string>,
    js: string = '', delayMs: number = 0): Promise<WebViewFetchResult> {
    return new Promise<WebViewFetchResult>((resolve): void => {
      const renderer: WebViewRenderer | null = this.renderer;
      if (renderer === null) {
        const fail: WebViewFetchResult = new WebViewFetchResult();
        fail.error = 'WebView 渲染宿主未就绪（webView:true 规则需要后台 WebView）';
        resolve(fail);
        return;
      }
      const id: number = this.nextId;
      this.nextId++;
      const timerId: number = setTimeout((): void => {
        this.pending.delete(id);
        const fail: WebViewFetchResult = new WebViewFetchResult();
        fail.error = 'WebView 渲染超时（' + this.timeoutMs + 'ms）：' + url;
        resolve(fail);
      }, this.timeoutMs);
      this.pending.set(id, { resolve: resolve, timerId: timerId });
      // 先记当前请求，再交给宿主（宿主设 pageUrl 触发 onPageEnd 时会读它）
      this.currentRequest = new WebViewRenderRequest(id, url, new Map<string, string>(headers), js, delayMs);
      try {
        renderer(this.currentRequest);
      } catch (raw) {
        this.pending.delete(id);
        clearTimeout(timerId);
        const fail: WebViewFetchResult = new WebViewFetchResult();
        fail.error = 'WebView 渲染器抛错：' + (raw instanceof Error ? raw.message : String(raw));
        resolve(fail);
      }
    });
  }

  /** 宿主记录当前渲染请求（Web 组件 src 变化时调，onPageEnd 回调用） */
  setPendingRequest(reqId: number, url: string): void {
    const headers: Map<string, string> = new Map<string, string>();
    // 保留原请求上的 js / delayMs：宿主重新设置 URL 只是为了触发重新加载，
    // 不应该把 webJs 丢掉。
    const prev: WebViewRenderRequest | null = this.currentRequest;
    const js: string = (prev !== null && prev.requestId === reqId) ? prev.js : '';
    const delay: number = (prev !== null && prev.requestId === reqId) ? prev.delayMs : 0;
    this.currentRequest = new WebViewRenderRequest(reqId, url, headers, js, delay);
  }

  currentPendingRequest(): WebViewRenderRequest | null {
    return this.currentRequest;
  }

  /** 宿主渲染完成回调：把 HTML 交还等待中的 fetch() */
  resolveRender(requestId: number, html: string, finalUrl: string, error: string): void {
    const entry: PendingEntry | undefined = this.pending.get(requestId);
    if (entry === undefined) {
      return;
    }
    this.pending.delete(requestId);
    this.currentRequest = null;
    clearTimeout(entry.timerId);
    const out: WebViewFetchResult = new WebViewFetchResult();
    out.html = html;
    out.finalUrl = finalUrl;
    out.error = error;
    out.ok = error.length === 0 && html.length > 0;
    entry.resolve(out);
  }

  /** 纯函数：生成请求 id（供测试） */
  static firstRequestIdOf(startId: number): number {
    return startId;
  }
}
