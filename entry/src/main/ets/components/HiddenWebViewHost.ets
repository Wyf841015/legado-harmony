/**
 * 隐藏 WebView 宿主组件 —— 给 WebViewFetcher 提供 ArkWeb 渲染能力。
 * 上游：BackstageWebView.kt（GPL-3.0）；设计约束见 harmonyos-app-development §3c：
 * WebviewController 必须绑定真实 Web 组件，1×1 + opacity(0) 常驻，不能 new 空壳。
 *
 * 用法：在需要 webView:true 书源规则的页面 build() 根容器里加一行
 *   HiddenWebViewHost()
 * 组件 aboutToAppear 注册 renderer / aboutToDisappear 注销。
 */
import { webview } from '@kit.ArkWeb';
import { WebViewFetcher, WebViewRenderRequest } from '../net/WebViewFetcher';

@Component
export struct HiddenWebViewHost {
  private controller: webview.WebviewController = new webview.WebviewController();
  @State private pageUrl: string = 'about:blank';

  aboutToAppear(): void {
    WebViewFetcher.instance().registerRenderer((req: WebViewRenderRequest): void => {
      // 加唯一查询参数强制重新加载（同一 URL 连续请求时地址不变不会触发 onPageEnd）。
      // 关键：必须用 controller.loadUrl 主动加载，不能只改 @State pageUrl 靠 Web({src}) 响应式刷新 ——
      // 实测响应式 src 切换不会触发目标页的 onPageEnd，只有 about:blank 的 onPageEnd 会来，
      // 结果在 about:blank 上取到空壳 DOM（连尚读书 webView:true 正文永远取不到）。
      WebViewFetcher.instance().setPendingRequest(req.requestId, req.url);
      const sep: string = req.url.indexOf('?') >= 0 ? '&' : '?';
      const loadUrl: string = req.url + sep + '__legado_wv=' + req.requestId;
      try {
        this.controller.loadUrl(loadUrl);
      } catch (raw) {
        // 组件尚未就绪时 loadUrl 会抛错，此时回退到响应式 src（下一帧生效）
        this.pageUrl = loadUrl;
      }
    });
  }

  aboutToDisappear(): void {
    WebViewFetcher.instance().registerRenderer(null);
  }

  /**
   * onPageEnd 后取 DOM。取到空壳时延时重试：连尚读书等站点正文靠 JS 异步注入，
   * onPageEnd + 1200ms 时 body 还是空的，直接当成结果会让正文规则取到 0 字符。
   * 只对「无 webJs 且 DOM 是空壳」重试（有 webJs 时脚本结果短是正常现象），
   * 最多 2 次、每次 1.8s，既能等到异步正文又不会拖慢正常站点。
   */
  private grabRenderedDom(req: WebViewRenderRequest, attempt: number): void {
    const pending = WebViewFetcher.instance().currentPendingRequest();
    if (pending === null || pending.requestId !== req.requestId) {
      return;
    }
    const script: string = req.js.trim().length > 0
      ? req.js
      : 'document.documentElement.outerHTML';
    this.controller.runJavaScript(script, (err: Error, result: string): void => {
      if (err !== null && err !== undefined) {
        // webJs 出错时退回整页 DOM：至少书源还能按 CSS 规则自己取。
        if (req.js.trim().length > 0) {
          this.controller.runJavaScript('document.documentElement.outerHTML',
            (err2: Error, full: string): void => {
              const note: string = err2 !== null && err2 !== undefined
                ? `webJs 执行失败：${err.message}；整页取回也失败：${err2.message}`
                : `webJs 执行失败，已回退整页 DOM：${err.message}`;
              WebViewFetcher.instance().resolveRender(req.requestId,
                err2 !== null && err2 !== undefined ? '' : full,
                this.controller.getUrl(), note);
            });
          return;
        }
        WebViewFetcher.instance().resolveRender(req.requestId, '', '', err.message);
        return;
      }
      const html: string = result === null || result === undefined ? '' : result;
      if (req.js.trim().length === 0 && HiddenWebViewHost.isBlankDom(html) && attempt < 3) {
        setTimeout((): void => { this.grabRenderedDom(req, attempt + 1); }, 3000);
        return;
      }
      WebViewFetcher.instance().resolveRender(req.requestId, html, this.controller.getUrl(), '');
    });
  }

  /** 空壳判定：整页 DOM 只有骨架、没有任何正文文本（连尚读书首屏就是 71 字节空壳）。 */
  private static isBlankDom(html: string): boolean {
    const s: string = html.trim();
    if (s.length < 150) {
      return true;
    }
    const bodyPos: number = s.indexOf('<body');
    if (bodyPos < 0) {
      return false;
    }
    const bodyEnd: number = s.indexOf('</body>', bodyPos);
    if (bodyEnd < 0) {
      return false;
    }
    const body: string = s.substring(bodyPos, bodyEnd)
      .replace(new RegExp('<script[^>]*>[\\s\\S]*?</script>', 'gi'), '')
      .replace(new RegExp('<style[^>]*>[\\s\\S]*?</style>', 'gi'), '')
      .replace(new RegExp('<[^>]+>', 'g'), '')
      .trim();
    return body.length === 0;
  }

  build() {
    Web({ src: this.pageUrl, controller: this.controller })
      .width(1)
      .height(1)
      .opacity(0)
      .javaScriptAccess(true)
      .domStorageAccess(true)
      .onPageEnd((): void => {
        const req = WebViewFetcher.instance().currentPendingRequest();
        if (req === null) {
          return;
        }
        // 忽略 about:blank 的初始加载完成事件：此时目标页还没真正加载，
        // 取 DOM 只会拿到 71 字节空壳。必须等目标 URL（带本次 __legado_wv 标记）加载完。
        const ctrlUrl: string = this.controller.getUrl();
        if (ctrlUrl.length === 0 || ctrlUrl === 'about:blank'
          || ctrlUrl.indexOf('__legado_wv=' + req.requestId) < 0) {
          return;
        }
        // 上游 BackstageWebView 在 onPageEnd 后 postDelayed(1000 + delayTime) 再取 DOM，
        // Nuxt/Vue 的 hydration 是异步的，太早取还是空容器。这里固定 1200ms 兜底。
        // 上游：postDelayed(1000 + webViewDelayTime) 后取 DOM。
        // 书源给了 webViewDelayTime 就用它（下限仍兜到 1000ms，太快取到的是空容器）。
        const wait: number = req.delayMs > 0 ? Math.max(1000, req.delayMs + 1000) : 1200;
        setTimeout((): void => { this.grabRenderedDom(req, 0); }, wait);
      })
      .onErrorReceive((event: Object): void => {
        const req = WebViewFetcher.instance().currentPendingRequest();
        if (req !== null) {
          WebViewFetcher.instance().resolveRender(req.requestId, '', '',
            'WebView 加载失败：' + (event !== undefined ? JSON.stringify(event) : 'unknown'));
        }
      })
  }
}
