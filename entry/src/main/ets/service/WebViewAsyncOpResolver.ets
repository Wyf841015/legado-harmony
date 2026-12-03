/**
 * 异步规则操作的实现（WebView 侧）—— 注册到 `AsyncOpRegistry`。
 *
 * 规则里的 `java.webView(html, url, js)` / `webViewGetSource` / `webViewGetOverrideUrl`
 * 需要真的把页面在隐藏 WebView 里跑一遍。规则层是同步的，所以走"重放"：
 * 解释器抛 `JsAsyncPendingError`，`AnalyzeRule.getStringAsync` 调到这里 await，
 * 结果进缓存后整段规则重放（见 `JsAsyncOp` 注释）。
 *
 * ## 三种入参形态
 *
 * · 只给 `url`      → 直接加载该地址（我们的 `WebViewFetcher` 走这条）
 * · 只给 `html`     → 通过 `data:text/html,<编码后的 html>` 加载，等价于上游把 html 注入 WebView
 * · 两者都给（上游常见）→ **用 html**：上游语义是"html 优先，url 只当 baseUrl"，
 *   而我们的 WebView 加载 data: URL 时没有真实 origin，需要绝对地址的站点可能取不到资源；
 *   这时会在日志里说明，不静默当作 url 模式。
 *
 * ## `startBrowserAwait`
 *
 * 上游要等用户在前台浏览器里操作完。这里**返回空串并记日志** —— 真正的"等待用户"
 * 需要页面级协程，不是这条链路能做的。`java.startBrowser`（不等待）已经能用：
 * 打开登录页、cookie 落盘、后续请求自动带上。
 */

import { AsyncOpResolver } from '../rule/js/AsyncOpHost';
import { JsAsyncOp } from '../rule/js/interp/JsAsyncOp';
import { WebViewFetcher, WebViewFetchResult } from '../net/WebViewFetcher';

export class WebViewAsyncOpResolver implements AsyncOpResolver {
  async resolve(op: JsAsyncOp): Promise<string> {
    if (op.kind === 'browserAwait') {
      // 需要"等用户操作完"：本工程没有页面级协程，如实返回空并说明
      console.warn('[AsyncOp] startBrowserAwait 暂不支持（需要等用户在前台操作）；'
        + '请改用 java.startBrowser 登录一次，cookie 会落盘');
      return '';
    }

    const headers: Map<string, string> = new Map<string, string>();
    let targetUrl: string = op.url;
    if (op.html.length > 0) {
      // 上游：html 优先，url 只当 baseUrl。这里用 data: URL 载入 html。
      if (op.url.length > 0) {
        console.warn('[AsyncOp] webView 同时给了 html 和 url：本工程按 html 加载，'
          + 'url 不参与（data: 页面没有真实 origin，需要绝对地址的站点可能加载不全）');
      }
      targetUrl = 'data:text/html;charset=utf-8,' + encodeURIComponent(op.html);
    }
    if (targetUrl.length === 0) {
      return '';
    }

    const fetcher: WebViewFetcher = WebViewFetcher.instance();
    if (!fetcher.hasRenderer()) {
      console.warn('[AsyncOp] 当前页面没有挂 HiddenWebViewHost，webView 规则无法执行');
      return '';
    }
    try {
      // 第三个参数是"在页面里执行的脚本"；不给就返回整页 HTML
      const resp: WebViewFetchResult = await fetcher.fetch(targetUrl, headers, op.js);
      if (op.kind === 'webViewOverrideUrl') {
        return resp.finalUrl;
      }
      if (resp.error.length > 0 && resp.html.length === 0) {
        console.warn('[AsyncOp] webView 执行失败：' + resp.error);
        return '';
      }
      return resp.html;
    } catch (raw) {
      console.warn('[AsyncOp] webView 执行异常：' + `${raw}`);
      return '';
    }
  }
}
