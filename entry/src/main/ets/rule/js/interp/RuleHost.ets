/**
 * @js 解释器 → 规则引擎的回调接口。
 *
 * 上游 legado 是 `bindings["java"] = this`，也就是把 AnalyzeRule 实例本身塞给 JS：
 * 书源里 `java.getString(".a@text")` / `java.put("k","v")` / `java.setContent(html)`
 * 全都是在**当前解析上下文**（当前 baseUrl、当前 content）里求值。
 *
 * ArkTS 里不能让 interp 直接 import AnalyzeRule（AnalyzeRule 已经 import 了
 * JsBridgeLike，反向 import 会成环），所以抽这个接口：AnalyzeRule 实现它，
 * 解释器只依赖接口。依赖方向是单向的：
 *
 *     AnalyzeRule ──实现──> RuleHost <──依赖── JsInterp
 *
 * 约定：所有方法**同步**。规则引擎本身是同步求值的，JS 段又是同步执行的，
 * 所以这条链上不能出现 Promise。
 */
export interface RuleHost {
  /**
   * 在宿主当前上下文里跑一条规则，取第一个结果（对应 java.getString）。
   *
   * @param ruleStr 规则字符串，与书源规则同语法（如 `.a@text`、`$.name`）
   * @param mContent 可选的替换内容；空串表示用宿主当前 content
   * @returns 解析结果；失败返回空串（与上游 getString 一致，不抛错）
   */
  hostGetString(ruleStr: string, mContent: string): string;

  /**
   * 在宿主当前上下文里跑一条规则，取全部结果（对应 java.getElements）。
   *
   * @returns 元素列表；元素是文本（ArkTS 侧不暴露 Node 对象给 JS）
   */
  hostGetElements(ruleStr: string): string[];

  /**
   * 换掉宿主的解析内容（对应 java.setContent）。
   *
   * @param content 新的正文/HTML/JSON 文本
   * @param baseUrl 新的基址；空串表示沿用当前基址
   */
  hostSetContent(content: string, baseUrl: string): void;

  /**
   * 存变量（对应 java.put）。
   *
   * @returns 原样返回 value —— 上游就是这么做的，书源会写 `x = java.put('k','v')`
   */
  hostPut(key: string, value: string): string;

  /**
   * 取变量（对应 java.get）。
   *
   * 上游特判两个键：`bookName` → 当前书名，`title` → 当前章节名。
   * 其余按 章节变量 → 书籍变量 → 规则变量 → 书源变量 的顺序回退。
   *
   * @returns 变量值；不存在返回空串
   */
  hostGet(key: string): string;

  // ═════════════ 以下为对齐上游其余 java.* 方法 ═════════════

  /**
   * 当前书源的 Cookie（对应 java.getCookie）。
   *
   * 返回 "k=v; k2=v2" 形态；实现方从 CookieStore 按书源 key 取。
   */
  hostGetCookie(): string;

  /** 清掉当前书源的 Cookie（对应 java.clearCookie） */
  hostClearCookie(): void;

  /** 删掉指定名字的 Cookie（对应 java.removeCookie） */
  hostRemoveCookie(name: string): void;

  /** 设备标识（对应 java.deviceID），用于个别源的设备绑定 */
  hostDeviceId(): string;

  /** 当前书源配置的请求头，返回 "k: v" 行数组（对应 java.getHeaderMap） */
  hostGetHeaderMap(): string[];

  /** 当前请求使用的 User-Agent（对应 java.getWebViewUA） */
  hostUserAgent(): string;

  /** 重设当前解析用的 URL（对应 java.initUrl） */
  hostInitUrl(url: string): void;

  /**
   * 书源主动请求刷新上层界面（对应 java.refreshExplore / refreshTocUrl 等）。
   *
   * @param kind 刷新目标标识（explore / tocUrl / content / bookInfo / bookToc）
   * @returns 恒为空串（上游这些方法也是 void）
   */
  hostRequestRefresh(kind: string): string;

  /**
   * 打开前台浏览器（对应上游 `java.startBrowser(url, title)`）。
   *
   * 书源用它要用户手动登录：打开页面 → 用户登录 → cookie 由 CookieStore 落盘 →
   * 后续请求自动带上。**不等待用户操作完成**（上游 `startBrowser` 同样不等，
   * 要等的是 `startBrowserAwait`，那个需要异步解释器，见 JsInterp 里的说明）。
   */
  hostOpenBrowser(url: string, title: string): void;

  // ═════════════ 宿主对象（`source.*` / `cookie.*` / `cache.*`） ═════════════

  /**
   * 登录后请求头（对应上游 `source.getLoginHeaderMap()`），返回 "k: v" 行数组。
   *
   * 上游是 `CacheManager.get("loginHeader_<key>")` 的 JSON 反序列化结果；
   * 本工程未实现登录流程时返回空数组 —— 与「未登录」语义一致，
   * 书源拿到空 Map 后 `.get(...)` 得到 undefined，不会崩。
   */
  hostGetLoginHeaderMap(): string[];

  /** 登录信息（对应上游 `source.getLoginInfoMap()`），返回 "k: v" 行数组 */
  hostGetLoginInfoMap(): string[];

  /** 写登录后请求头（对应上游 `source.putLoginHeader(json)`），同时落 Cookie */
  hostPutLoginHeader(json: string): void;

  /** 写登录信息（对应上游 `source.putLoginInfo(json)`） */
  hostPutLoginInfo(json: string): void;

  /** 取指定地址的 cookie 值（对应上游 `cookie.getKey(url, name)`） */
  hostCookieGetKey(url: string, name: string): string;

  /** 写 cookie（对应上游 `cookie.setCookie(url, value)`） */
  hostCookieSet(url: string, value: string): void;

  /** 删 cookie 名（对应上游 `cookie.removeCookie(url, name)`） */
  hostCookieRemove(url: string, name: string): void;

  /** 读缓存（对应上游 `cache.get(key)`）；不存在返回空串 */
  hostCacheGet(key: string): string;

  /** 写缓存（对应上游 `cache.put(key, value)`） */
  hostCachePut(key: string, value: string): void;

  /** 删缓存（对应上游 `cache.delete(key)`） */
  hostCacheDelete(key: string): void;

  /** 读二进制缓存（对应上游 `cache.getFile(key)`），返回 base64 或空串 */
  hostCacheGetFile(key: string): string;

  /** 写二进制缓存（对应上游 `cache.putFile(key, base64)`） */
  hostCachePutFile(key: string, base64: string): void;
}
