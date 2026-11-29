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
      // 加唯一查询参数强制 Web 组件重新加载（同一 URL 连续请求时 src 不变不会触发 onPageEnd）
      const sep: string = req.url.indexOf('?') >= 0 ? '&' : '?';
      this.pageUrl = req.url + sep + '__legado_wv=' + req.requestId;
      WebViewFetcher.instance().setPendingRequest(req.requestId, req.url);
    });
  }

  aboutToDisappear(): void {
    WebViewFetcher.instance().registerRenderer(null);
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
        // 上游 BackstageWebView 在 onPageEnd 后 postDelayed(1000 + delayTime) 再取 DOM，
        // Nuxt/Vue 的 hydration 是异步的，太早取还是空容器。这里固定 1200ms 兜底。
        // 上游：postDelayed(1000 + webViewDelayTime) 后取 DOM。
        // 书源给了 webViewDelayTime 就用它（下限仍兜到 1000ms，太快取到的是空容器）。
        const wait: number = req.delayMs > 0 ? Math.max(1000, req.delayMs + 1000) : 1200;
        setTimeout((): void => {
          const pending = WebViewFetcher.instance().currentPendingRequest();
          if (pending === null || pending.requestId !== req.requestId) {
            return;
          }
          // webJs 优先：上游语义是「执行 webJs，结果是这一页的内容」，
          // 书源常写 `document.querySelector('.x').innerHTML`，要的是脚本结果不是整页。
          const script: string = req.js.trim().length > 0
            ? req.js
            : 'document.documentElement.outerHTML';
          this.controller.runJavaScript(script, (err: Error, result: string): void => {
            if (err !== null && err !== undefined) {
              // webJs 出错时退回整页 DOM：至少书源还能按 CSS 规则自己取，
              // 比直接失败要好；错误信息带回去让上层能看出发生了什么。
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
            } else {
              WebViewFetcher.instance().resolveRender(req.requestId,
                result === null || result === undefined ? '' : result,
                this.controller.getUrl(), '');
            }
          });
        }, wait);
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
