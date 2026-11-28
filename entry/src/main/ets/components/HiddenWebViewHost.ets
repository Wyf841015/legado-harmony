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
        // runJavaScript 取渲染后的完整 DOM（JS 执行完，SPA 章节已插入）
        this.controller.runJavaScript('document.documentElement.outerHTML',
          (err: Error, html: string): void => {
            if (err !== null && err !== undefined) {
              WebViewFetcher.instance().resolveRender(req.requestId, '', '', err.message);
            } else {
              WebViewFetcher.instance().resolveRender(req.requestId, html,
                this.controller.getUrl(), '');
            }
          });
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
