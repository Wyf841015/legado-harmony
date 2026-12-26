/**
 * 内置 Web 服务的 HTTP 层（纯逻辑）：请求解析 + 路由 + HTML 渲染。
 *
 * 上游对应：`WebService`（用同局域网的浏览器访问书架 / 目录 / 正文）。
 * 本工程此前 MyPage 里只是个占位开关，点了只提示「未实现」。
 *
 * 为什么把这三块拆出来做纯函数：socket 那层没法在本机整机外验证，
 * 但「解析对不对 / 路由对不对 / 有没有把用户数据原样吐进 HTML（XSS）」都能在这里钉死。
 */

import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

/** 支持的 HTTP 方法（只做 GET/HEAD，其余一律 405） */
export enum WebHttpMethod {
  GET = 0,
  HEAD = 1,
  OTHER = 2
}

/** 解析出来的请求 */
export class WebRequest {
  method: WebHttpMethod = WebHttpMethod.OTHER;
  /** 原始方法名（日志用） */
  methodName: string = '';
  /** 路径（不含 query），已 decodeURIComponent */
  path: string = '/';
  /** query 串（不含 ?） */
  query: string = '';
  /** 解析是否成功（请求行不合法时为 false） */
  ok: boolean = false;
}

/** 路由类型 */
export enum WebRoute {
  /** 首页书架 */
  SHELF = 0,
  /** 某本书的目录 */
  TOC = 1,
  /** 某本书的某章正文 */
  CHAPTER = 2,
  /** 健康检查（/healthz，给用户自查端口通不通） */
  HEALTH = 3,
  /** 静态样式 */
  STYLE = 4,
  NOT_FOUND = 5
}

/** 路由解析结果 */
export class WebRouteMatch {
  route: WebRoute = WebRoute.NOT_FOUND;
  /** 书地址（TOC/CHAPTER） */
  bookUrl: string = '';
  /** 章节下标（CHAPTER） */
  chapterIndex: number = -1;
}

/** 安全解码：非法百分号编码原样返回（不抛） */
function safeDecode(raw: string): string {
  try {
    return decodeURIComponent(raw);
  } catch (e) {
    return raw;
  }
}

/**
 * 解析请求行 + 头部（只需要请求行；头部读不读都不影响路由）。
 * 传入的应是「收到的全部字节按 utf-8 解出来的字符串」。
 */
export function parseHttpRequest(raw: string): WebRequest {
  const req: WebRequest = new WebRequest();
  if (raw.length === 0) {
    return req;
  }
  // 请求行 = 第一行
  let lineEnd: number = raw.indexOf('\r\n');
  if (lineEnd < 0) {
    lineEnd = raw.indexOf('\n');
  }
  const line: string = lineEnd < 0 ? raw : raw.substring(0, lineEnd);
  const parts: string[] = line.split(' ');
  if (parts.length < 2) {
    return req;
  }
  const methodName: string = parts[0];
  req.methodName = methodName;
  if (methodName === 'GET') {
    req.method = WebHttpMethod.GET;
  } else if (methodName === 'HEAD') {
    req.method = WebHttpMethod.HEAD;
  } else {
    req.method = WebHttpMethod.OTHER;
    return req;
  }
  let target: string = parts[1];
  // 绝对形式 http://host/path 也认（有些客户端会这样发）
  const schemeAt: number = target.indexOf('://');
  if (schemeAt >= 0) {
    const slashAt: number = target.indexOf('/', schemeAt + 3);
    target = slashAt >= 0 ? target.substring(slashAt) : '/';
  }
  const q: number = target.indexOf('?');
  if (q >= 0) {
    req.query = target.substring(q + 1);
    target = target.substring(0, q);
  }
  req.path = safeDecode(target.length === 0 ? '/' : target);
  req.ok = true;
  return req;
}

/** 从 query 串里取一个参数（不存在返回空串） */
export function queryParam(query: string, key: string): string {
  if (query.length === 0 || key.length === 0) {
    return '';
  }
  const pairs: string[] = query.split('&');
  for (let i = 0; i < pairs.length; i++) {
    const pair: string = pairs[i];
    if (pair.length === 0) {
      continue;
    }
    const eq: number = pair.indexOf('=');
    const k: string = safeDecode(eq >= 0 ? pair.substring(0, eq) : pair);
    if (k !== key) {
      continue;
    }
    return eq >= 0 ? safeDecode(pair.substring(eq + 1)) : '';
  }
  return '';
}

/**
 * 路由：
 *   /                     → 书架
 *   /toc?book=<url>       → 目录
 *   /read?book=<url>&c=<n> → 正文
 *   /style.css            → 样式
 *   /healthz              → 健康检查
 */
export function routeOf(req: WebRequest): WebRouteMatch {
  const m: WebRouteMatch = new WebRouteMatch();
  const path: string = req.path;
  if (path === '/') {
    m.route = WebRoute.SHELF;
    return m;
  }
  if (path === '/healthz') {
    m.route = WebRoute.HEALTH;
    return m;
  }
  if (path === '/style.css') {
    m.route = WebRoute.STYLE;
    return m;
  }
  if (path === '/toc') {
    m.route = WebRoute.TOC;
    m.bookUrl = queryParam(req.query, 'book');
    return m;
  }
  if (path === '/read') {
    m.route = WebRoute.CHAPTER;
    m.bookUrl = queryParam(req.query, 'book');
    const raw: string = queryParam(req.query, 'c');
    const idx: number = parseInt(raw, 10);
    m.chapterIndex = Number.isFinite(idx) ? idx : -1;
    return m;
  }
  m.route = WebRoute.NOT_FOUND;
  return m;
}

/* ══════════════════════════ HTML 渲染 ══════════════════════════ */

/**
 * HTML 转义。
 *
 * 必须转：书名、章节名、正文都来自书源，等于**第三方可控内容**。
 * 不转就是把用户浏览器当靶子（书源里塞 `<script>` 就能在局域网页面里执行）。
 */
export function escapeHtml(raw: string): string {
  let out: string = '';
  for (let i = 0; i < raw.length; i++) {
    const ch: string = raw.charAt(i);
    if (ch === '&') {
      out += '&amp;';
    } else if (ch === '<') {
      out += '&lt;';
    } else if (ch === '>') {
      out += '&gt;';
    } else if (ch === '"') {
      out += '&quot;';
    } else if (ch === '\'') {
      out += '&#39;';
    } else {
      out += ch;
    }
  }
  return out;
}

/** 放进 href 的 query 值（在 HTML 转义之上再做 URL 编码） */
export function hrefParam(raw: string): string {
  return escapeHtml(encodeURIComponent(raw));
}

/** 一个响应 */
export class WebResponse {
  status: number = 200;
  contentType: string = 'text/html; charset=utf-8';
  body: string = '';

  constructor(status: number = 200, body: string = '',
    contentType: string = 'text/html; charset=utf-8') {
    this.status = status;
    this.body = body;
    this.contentType = contentType;
  }

  /** 拼成完整的 HTTP/1.1 响应（Connection: close，一次一连接） */
  toHttpBytes(headOnly: boolean): string {
    const reason: string = WebResponse.reasonOf(this.status);
    // 用 utf-8 字节数，不是字符数：中文正文按字符算会导致浏览器截断
    const bodyBytes: number = WebResponse.utf8Length(this.body);
    let head: string = `HTTP/1.1 ${this.status} ${reason}\r\n`;
    head += `Content-Type: ${this.contentType}\r\n`;
    head += `Content-Length: ${bodyBytes}\r\n`;
    head += 'Cache-Control: no-store\r\n';
    head += 'Connection: close\r\n\r\n';
    return headOnly ? head : head + this.body;
  }

  static reasonOf(status: number): string {
    if (status === 200) {
      return 'OK';
    }
    if (status === 404) {
      return 'Not Found';
    }
    if (status === 405) {
      return 'Method Not Allowed';
    }
    if (status === 500) {
      return 'Internal Server Error';
    }
    return 'OK';
  }

  /** utf-8 字节长度（不依赖 TextEncoder，ArkTS 侧也能算） */
  static utf8Length(text: string): number {
    let n: number = 0;
    for (let i = 0; i < text.length; i++) {
      const code: number = text.charCodeAt(i);
      if (code < 0x80) {
        n += 1;
      } else if (code < 0x800) {
        n += 2;
      } else if (code >= 0xD800 && code <= 0xDBFF) {
        // 代理对：算 4 字节，并跳过下一个
        n += 4;
        i++;
      } else {
        n += 3;
      }
    }
    return n;
  }
}

/** 页面骨架（深色友好、手机也能看） */
function pageShell(title: string, inner: string): string {
  return '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">'
    + '<meta name="viewport" content="width=device-width, initial-scale=1">'
    + `<title>${escapeHtml(title)}</title>`
    + '<link rel="stylesheet" href="/style.css"></head><body>'
    + `<header><a href="/">阅读 · 书架</a></header><main>${inner}</main>`
    + '<footer>由 legado-harmony 内置 Web 服务提供</footer></body></html>';
}

/**
 * 按当前主题色板生成内置 Web 服务的 CSS（全部颜色来自 MD3 token，无硬编码色值）。
 * 局域网浏览器访问时跟随应用当前配色，切换主题后下一次请求即时生效。
 */
export function webServiceCss(scheme: Md3ColorScheme): string {
  const rgb = (argb: number): string => Md3ColorScheme.toRgbHex(argb);
  const link: string = rgb(scheme.primary);
  const muted: string = rgb(scheme.onSurfaceVariant);
  const divider: string = rgb(scheme.outlineVariant);
  return 'body{margin:0;font:16px/1.7 system-ui,"Noto Sans SC",sans-serif;'
    + `background:${rgb(scheme.background)};color:${rgb(scheme.onBackground)}}`
    + `header{padding:14px 18px;border-bottom:1px solid ${divider};font-weight:600}`
    + `header a{color:${link};text-decoration:none}`
    + 'main{padding:18px;max-width:820px;margin:0 auto}'
    + `footer{padding:20px 18px;color:${muted};font-size:12px;text-align:center}`
    + `ul{list-style:none;padding:0}li{padding:10px 0;border-bottom:1px solid ${divider}}`
    + `a{color:${link};text-decoration:none}a:hover{text-decoration:underline}`
    + `.meta{color:${muted};font-size:13px}`
    + 'p{margin:0 0 1em;text-indent:2em}'
    + '.nav{display:flex;justify-content:space-between;margin:18px 0}'
    + `.empty{color:${muted}}`;
}

/** 兼容旧导出（服务实际按当前主题动态生成 webServiceCss） */
export const WEB_SERVICE_CSS: string = webServiceCss(ThemeTokens.forDark(true));

/** 书架条目（渲染用最小字段） */
export class WebBookItem {
  bookUrl: string = '';
  name: string = '';
  author: string = '';

  constructor(bookUrl: string = '', name: string = '', author: string = '') {
    this.bookUrl = bookUrl;
    this.name = name;
    this.author = author;
  }
}

/** 书架页 */
export function renderShelfHtml(books: WebBookItem[]): string {
  if (books.length === 0) {
    return pageShell('书架', '<p class="empty">书架是空的。</p>');
  }
  let list: string = '<ul>';
  for (let i = 0; i < books.length; i++) {
    const b: WebBookItem = books[i];
    list += '<li><a href="/toc?book=' + hrefParam(b.bookUrl) + '">'
      + escapeHtml(b.name.length > 0 ? b.name : '(未命名)') + '</a>'
      + (b.author.length > 0 ? `<div class="meta">${escapeHtml(b.author)}</div>` : '')
      + '</li>';
  }
  list += '</ul>';
  return pageShell('书架', `<h2>书架（${books.length}）</h2>${list}`);
}

/** 目录条目 */
export class WebChapterItem {
  index: number = 0;
  title: string = '';

  constructor(index: number = 0, title: string = '') {
    this.index = index;
    this.title = title;
  }
}

/** 目录页 */
export function renderTocHtml(bookUrl: string, bookName: string,
  chapters: WebChapterItem[]): string {
  const head: string = `<h2>${escapeHtml(bookName.length > 0 ? bookName : '(未命名)')}</h2>`;
  if (chapters.length === 0) {
    return pageShell(bookName, `${head}<p class="empty">这本书还没有目录。</p>`);
  }
  let list: string = '<ul>';
  for (let i = 0; i < chapters.length; i++) {
    const c: WebChapterItem = chapters[i];
    list += '<li><a href="/read?book=' + hrefParam(bookUrl) + '&c=' + c.index + '">'
      + escapeHtml(c.title.length > 0 ? c.title : `第 ${c.index + 1} 章`) + '</a></li>';
  }
  list += '</ul>';
  return pageShell(bookName, `${head}${list}`);
}

/** 正文页（上一章 / 下一章） */
export function renderChapterHtml(bookUrl: string, bookName: string, chapterTitle: string,
  paragraphs: string[], chapterIndex: number, totalChapters: number): string {
  const inner: string[] = [];
  inner.push(`<h2>${escapeHtml(chapterTitle.length > 0 ? chapterTitle : `第 ${chapterIndex + 1} 章`)}</h2>`);
  inner.push(`<div class="meta">${escapeHtml(bookName)}</div>`);
  const prev: string = chapterIndex > 0
    ? `<a href="/read?book=${hrefParam(bookUrl)}&c=${chapterIndex - 1}">← 上一章</a>` : '<span></span>';
  const next: string = chapterIndex + 1 < totalChapters
    ? `<a href="/read?book=${hrefParam(bookUrl)}&c=${chapterIndex + 1}">下一章 →</a>` : '<span></span>';
  inner.push(`<div class="nav">${prev}${next}</div>`);
  for (let i = 0; i < paragraphs.length; i++) {
    const text: string = paragraphs[i];
    if (text.length === 0) {
      continue;
    }
    inner.push(`<p>${escapeHtml(text)}</p>`);
  }
  inner.push(`<div class="nav">${prev}${next}</div>`);
  return pageShell(chapterTitle, inner.join(''));
}

/** 404 / 405 等提示页 */
export function renderMessageHtml(title: string, message: string): string {
  return pageShell(title, `<h2>${escapeHtml(title)}</h2><p class="empty">${escapeHtml(message)}</p>`
    + '<p><a href="/">返回书架</a></p>');
}
