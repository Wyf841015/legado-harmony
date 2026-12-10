/**
 * 连尚读书 webView:true 正文取不到的回归守卫（静态源码断言）。
 *
 * 真机根因链（2026-12-10 实测）：
 *   1) 章节 URL 带 `,{'webView': true}` 选项段；
 *   2) WebViewFetcher 第一次渲染靠 @State pageUrl 响应式切换 src，
 *      实测只有 about:blank 的 onPageEnd 触发，目标页 onPageEnd 从不触发
 *      → 在 about:blank 上取到 71 字节空壳；
 *   3) SPA fallback 又把带选项段的原始 URL 直接交给 WebView → 超时 8s；
 *   4) 三条路都空 → 报「正文规则未取到内容」。
 *
 * 修复点（本测试逐条守卫，防止被误改回去）：
 *   A. HiddenWebViewHost 用 controller.loadUrl 主动加载，不依赖响应式 src 切换；
 *   B. onPageEnd 校验 controller.getUrl() 已到目标页（排除 about:blank 误触发）；
 *   C. ReadBookViewModel fallback 用去掉选项段的 resolvedUrl，不是原始带选项 URL；
 *   D. webView:true 正文渲染给短超时，卡住时快速降级普通请求（连尚降级后能拿完整正文）。
 */
'use strict';
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

const ETS = path.join(__dirname, '..', 'entry', 'src', 'main', 'ets');
const hostSrc = fs.readFileSync(path.join(ETS, 'components', 'HiddenWebViewHost.ets'), 'utf8');
const vmSrc = fs.readFileSync(path.join(ETS, 'viewmodel', 'ReadBookViewModel.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; }
  else { fail++; console.log('✗', name); }
}

// A. 主动 loadUrl 替代响应式 src 切换
ok('A1 renderer 用 controller.loadUrl 主动加载', /this\.controller\.loadUrl\(/.test(hostSrc));
ok('A2 loadUrl 用带 __legado_wv 标记的地址', /__legado_wv=' \+ req\.requestId/.test(hostSrc));
ok('A3 loadUrl 有组件未就绪的回退', /catch \(raw\)/.test(hostSrc) && /this\.pageUrl = loadUrl/.test(hostSrc));

// B. onPageEnd 校验目标页，排除 about:blank 误触发
ok('B1 onPageEnd 读取 controller.getUrl()', /this\.controller\.getUrl\(\)/.test(hostSrc));
ok('B2 排除 about:blank', /ctrlUrl === 'about:blank'/.test(hostSrc));
ok('B3 校验 __legado_wv 标记匹配当前请求', /__legado_wv=' \+ req\.requestId\) < 0/.test(hostSrc));

// B4. 空壳延时重试机制仍在（异步注入正文）
ok('B4 空壳 DOM 延时重试', /isBlankDom\(html\) && attempt < 3/.test(hostSrc));
ok('B5 isBlankDom 判定骨架空壳', /private static isBlankDom/.test(hostSrc));

// C. fallback 用 resolvedUrl，不用原始带选项 URL
ok('C1 记录 resolvedUrl', /let resolvedUrl: string = url/.test(vmSrc));
ok('C2 fallback fetch 用 resolvedUrl', /WebViewFetcher\.instance\(\)\.fetch\(resolvedUrl/.test(vmSrc));
ok('C3 fallback 的 analyzer baseUrl 用 resolvedUrl', /wa\.setContent\(wf\.html, resolvedUrl\)/.test(vmSrc));
ok('C4 不得把带选项的原始 url 交给 fallback fetch',
  !/fetch\(url, source\.getHeaderMap/.test(vmSrc));

// D. webView:true 短超时 + finally 恢复
ok('D1 useWebView 时设短超时 4500ms', /setTimeoutMs\(4500\)/.test(vmSrc));
ok('D2 try/finally 恢复默认超时', /finally \{/.test(vmSrc) && /setTimeoutMs\(15000\)/.test(vmSrc));
ok('D3 仅 au.useWebView 时调整超时', /if \(au\.useWebView\)/.test(vmSrc));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
