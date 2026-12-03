/**
 * `@webJs` 预取 —— 把"必须等 WebView"的脚本放到解析之前跑完。
 *
 * ## 为什么需要预取这一步
 *
 * 上游（AnalyzeRule.getWebJsResult）里 `@webJs` 是**同步调用**：
 * ```kotlin
 * runBlocking { BackstageWebView(url = baseUrl, html = content.toString(),
 *     javaScript = jsStr, ...).getStrResponse().body }
 * ```
 * 因为 Kotlin 那边可以 `runBlocking` 把异步 WebView 阻塞成同步。
 *
 * 本工程的规则引擎也是同步的（`evalString` 直接返回字符串），但 ArkTS 里
 * **不能**在规则求值的那一层阻塞等 Promise（会把 UI 线程锁死）。
 * 所以改成：**解析前先预取**——
 *   1. 从这一轮要用到的规则里抽出所有 `@webJs:` 片段；
 *   2. 逐条丢给隐藏 WebView 执行（`WebViewFetcher`，已有 renderer 就绪）；
 *   3. 结果塞进 `AnalyzeRule.setWebJsResults(...)`；
 *   4. 同步解析时 `@webJs` 只查表，拿不到才退回同步求值。
 *
 * ## 与上游的差异（诚实标注）
 *
 * · **上游把已抓到的 HTML 注入 WebView**（`html = content`），不发第二次请求；
 *   这里用 `WebViewFetcher.fetch(baseUrl, ...)` **重新加载页面**再跑脚本。
 *   对 JS 渲染型站点效果一样甚至更好（拿到的是真渲染态），但：
 *     - 会多一次网络请求；
 *     - POST 结果页 / 需要登录态的页面可能拿不到同样的文档。
 * · 上游 `timeout = 10000`；这里用 WebViewFetcher 的默认超时（15s，可配）。
 * · 单条脚本失败只是**不放进结果表**（解析时退回同步求值），不会中断整轮解析。
 * · **引用 `result` 的脚本不预取**：上游把 `result`（上一条规则的结果）作为变量注入
 *   WebView，而预取发生在解析之前、拿不到这个值；同一条脚本在不同位置还可能对应不同
 *   `result`。这类脚本留给同步求值（DOM-free 时本来就能跑），不预取才是对的。
 *
 * ## 什么时候会整段跳过
 *
 * 没有 renderer（页面没挂 `HiddenWebViewHost`，或后台任务里跑）时直接返回空表 ——
 * 预取一定失败，白等一轮超时。
 */

import { WebViewFetcher, WebViewFetchResult } from '../../net/WebViewFetcher';

export class WebJsPrefetch {
  /** 与规则解析同一套分隔符：把复合规则拆成段，再逐段找 webJs */
  static readonly SEPARATORS: string[] = ['&&', '||', '%%'];

  /**
   * 规则里是否含 `@webJs` / `<webJs>`（快速短路用，避免无谓地走异步）。
   */
  static has(ruleTexts: string[]): boolean {
    for (let i = 0; i < ruleTexts.length; i++) {
      const text: string = ruleTexts[i];
      if (text === null || text === undefined) {
        continue;
      }
      if (text.indexOf('@webJs') >= 0 || text.indexOf('<webJs>') >= 0) {
        return true;
      }
    }
    return false;
  }

  /**
   * 抽出所有 `@webJs:` 脚本片段。
   *
   * 两种写法都认（与 AnalyzeRule 的 WEB_JS_PATTERN 一致）：
   *   · `@webJs:脚本到规则段末`
   *   · `<webJs>脚本</webJs>`
   * 复合规则会先按 `&&` / `||` / `%%` 拆段再找 —— 否则 `@webJs:...` 后面拼的下一段
   * 会被当成脚本体的一部分，WebView 里直接语法错。
   */
  static collect(ruleTexts: string[]): string[] {
    const out: string[] = [];
    const seen: Set<string> = new Set<string>();
    for (let i = 0; i < ruleTexts.length; i++) {
      const raw: string = ruleTexts[i];
      if (raw === null || raw === undefined || raw.length === 0) {
        continue;
      }
      const pieces: string[] = WebJsPrefetch.splitRule(raw);
      for (let j = 0; j < pieces.length; j++) {
        const script: string = WebJsPrefetch.scriptOf(pieces[j]);
        if (script.length === 0) {
          continue;
        }
        // 引用 result 的脚本不预取：预取时还不知道 result 是什么（见文件头差异说明）
        if (WebJsPrefetch.usesResult(script)) {
          continue;
        }
        if (seen.has(script)) {
          continue;
        }
        seen.add(script);
        out.push(script);
      }
    }
    return out;
  }

  /**
   * 逐条预取。返回 `snippet → 结果` 的表；失败的条目不会出现在表里。
   *
   * @param baseUrl 页面地址（WebView 会加载它再执行脚本）
   * @param headers 源级请求头（cookie 等，与抓页同口径）
   */
  static async run(snippets: string[], baseUrl: string,
    headers: Map<string, string>): Promise<Map<string, string>> {
    const results: Map<string, string> = new Map<string, string>();
    if (snippets.length === 0 || baseUrl.length === 0) {
      return results;
    }
    const fetcher: WebViewFetcher = WebViewFetcher.instance();
    if (!fetcher.hasRenderer()) {
      // 页面没挂隐藏 WebView：预取必然失败，直接跳过，别白等超时
      return results;
    }
    for (let i = 0; i < snippets.length; i++) {
      const script: string = snippets[i];
      try {
        const resp: WebViewFetchResult = await fetcher.fetch(baseUrl, headers, script);
        // WebViewFetchResult 的字段名是 html（承载 js 的执行结果或整页 DOM）
        if (resp.error.length > 0 && resp.html.length === 0) {
          continue;
        }
        results.set(script, resp.html);
      } catch (raw) {
        // 单条失败不影响其它条目
        continue;
      }
    }
    return results;
  }

  /** 一步到位：判断有没有 + 抽 + 预取（调用方最常用这个） */
  static async prepare(ruleTexts: string[], baseUrl: string,
    headers: Map<string, string>): Promise<Map<string, string>> {
    if (!WebJsPrefetch.has(ruleTexts)) {
      return new Map<string, string>();
    }
    return WebJsPrefetch.run(WebJsPrefetch.collect(ruleTexts), baseUrl, headers);
  }

  /**
   * 脚本是否把 `result` 当**标识符**引用。
   *
   * 不能只用正则：`"result".length` 这种字符串字面量会被正则误判，而误判的代价是
   * 「纯 DOM 脚本永远不预取」——所以这里手写一遍扫描，跳过单引号/双引号/反引号里的内容，
   * 再按标识符边界（前后不是字母数字下划线或 `$`、`.`)判断。
   * 不处理转义与正则字面量的极端情况（书源脚本里基本不出现），宁可漏判也不误判。
   */
  private static usesResult(script: string): boolean {
    const word: string = 'result';
    let quote: string = '';
    for (let i = 0; i < script.length; i++) {
      const ch: string = script.charAt(i);
      if (quote.length > 0) {
        if (ch === quote) {
          quote = '';
        }
        continue;
      }
      if (ch === '"' || ch === '\'' || ch === '`') {
        quote = ch;
        continue;
      }
      if (script.startsWith(word, i)) {
        const before: string = i === 0 ? '' : script.charAt(i - 1);
        const afterIdx: number = i + word.length;
        const after: string = afterIdx >= script.length ? '' : script.charAt(afterIdx);
        if (!WebJsPrefetch.isIdentChar(before) && !WebJsPrefetch.isIdentChar(after)) {
          return true;
        }
      }
    }
    return false;
  }

  private static isIdentChar(ch: string): boolean {
    if (ch.length === 0) {
      return false;
    }
    const code: number = ch.charCodeAt(0);
    const isDigit: boolean = code >= 48 && code <= 57;
    const isUpper: boolean = code >= 65 && code <= 90;
    const isLower: boolean = code >= 97 && code <= 122;
    return isDigit || isUpper || isLower || ch === '_' || ch === '$';
  }

  /** 按 `&&` / `||` / `%%` 拆段（保留段内原文，只 trim） */
  private static splitRule(rule: string): string[] {
    let pieces: string[] = [rule];
    for (let s = 0; s < WebJsPrefetch.SEPARATORS.length; s++) {
      const sep: string = WebJsPrefetch.SEPARATORS[s];
      const next: string[] = [];
      for (let i = 0; i < pieces.length; i++) {
        const parts: string[] = pieces[i].split(sep);
        for (let j = 0; j < parts.length; j++) {
          next.push(parts[j]);
        }
      }
      pieces = next;
    }
    return pieces;
  }

  /** 从单段里取出 webJs 脚本本体；不是 webJs 段返回空串 */
  private static scriptOf(piece: string): string {
    const text: string = piece.trim();
    const tagStart: number = text.indexOf('<webJs>');
    if (tagStart >= 0) {
      const tagEnd: number = text.indexOf('</webJs>', tagStart);
      if (tagEnd > tagStart) {
        return text.substring(tagStart + 7, tagEnd).trim();
      }
    }
    const idx: number = text.indexOf('@webJs:');
    if (idx < 0) {
      return '';
    }
    return text.substring(idx + 7).trim();
  }
}
