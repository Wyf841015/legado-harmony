/**
 * 内置 Web 服务：把书架/目录/正文通过 HTTP 提供给同一局域网的浏览器。
 *
 * 上游对应：`WebService`（首页 → Web 服务，开端口后用电脑浏览器看书）。
 * 本工程此前 MyPage 里只是个占位开关，点了只提示「未实现」。
 *
 * 分层：
 *   core/WebServiceHttp.ets  纯逻辑（请求解析/路由/HTML/响应拼装）→ 可单测
 *   本文件                    socket 生命周期 + 每连接的收包拼行
 *   pages/WebServicePage.ets  开关/端口/地址与「最近请求」日志
 *
 * 实现取舍：
 *   · 只做 HTTP/1.1 GET/HEAD，一次一连接（Connection: close）—— 不实现 keep-alive
 *     与分块，够浏览器看小说，代码量与出错面都小
 *   · 请求按 `\r\n\r\n` 判定头部结束，随后立刻响应；不读 body（GET 没有）
 *   · 单连接 8KB 上限：超了直接断开（防止有人拿它灌内存）
 *   · 每个连接独立缓冲，互不影响；不共享可变数组
 */
import { socket } from '@kit.NetworkKit';
import {
  WebRequest, WebResponse, parseHttpRequest, routeOf, WebRoute, WebRouteMatch,
  renderMessageHtml, renderShelfHtml, renderTocHtml, renderChapterHtml, WebBookItem,
  WebChapterItem, webServiceCss, WebHttpMethod
} from '../core/WebServiceHttp';
import { ThemeTokens } from '../theme/ThemeTokens';

/** 单次请求最大字节数 */
const MAX_REQUEST_BYTES: number = 8192;

/** 页面侧要提供的数据源（返回 null 表示这本书/章不存在） */
export interface WebContentProvider {
  /** 书架列表 */
  shelf(): Promise<WebBookItem[]>;
  /** 目录 */
  toc(bookUrl: string): Promise<WebChapterItem[]>;
  /** 正文段落；total 章数用于上下章判断 */
  chapter(bookUrl: string, chapterIndex: number): Promise<WebChapterData | null>;
  /** 书显示名（目录/正文页标题用） */
  bookNameOf(bookUrl: string): Promise<string>;
  /** 总章数 */
  chapterCount(bookUrl: string): Promise<number>;
}

/** 正文取回结果 */
export class WebChapterData {
  title: string = '';
  paragraphs: string[] = [];

  constructor(title: string = '', paragraphs: string[] = []) {
    this.title = title;
    this.paragraphs = paragraphs;
  }
}

/** 服务状态 */
export enum WebServiceState {
  STOPPED = 0,
  RUNNING = 1,
  ERROR = 2
}

/** 最近一次请求的日志行（页面展示，便于用户自查「到底通没通」） */
export class WebServiceLogLine {
  at: number = 0;
  text: string = '';

  constructor(at: number = 0, text: string = '') {
    this.at = at;
    this.text = text;
  }
}

export class WebServiceServer {
  private server: socket.TCPSocketServer | null = null;
  private provider: WebContentProvider;
  private portValue: number = 1122;
  private stateValue: WebServiceState = WebServiceState.STOPPED;
  private logs: WebServiceLogLine[] = [];
  private lastError: string = '';
  /** 已处理请求数 */
  private handled: number = 0;

  constructor(provider: WebContentProvider) {
    this.provider = provider;
  }

  state(): WebServiceState {
    return this.stateValue;
  }

  port(): number {
    return this.portValue;
  }

  error(): string {
    return this.lastError;
  }

  handledCount(): number {
    return this.handled;
  }

  recentLogs(): WebServiceLogLine[] {
    return this.logs.slice(-20);
  }

  private log(text: string): void {
    this.logs.push(new WebServiceLogLine(Date.now(), text));
    if (this.logs.length > 60) {
      this.logs = this.logs.slice(-40);
    }
  }

  /** 启动监听（0.0.0.0 让同局域网的电脑能访问） */
  async start(port: number): Promise<boolean> {
    if (this.server !== null) {
      return true;
    }
    const svc: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
    this.server = svc;
    this.portValue = port;
    this.lastError = '';
    const addr: socket.NetAddress = {
      address: '0.0.0.0',
      port: port,
      family: 1
    };
    try {
      await svc.listen(addr);
      this.stateValue = WebServiceState.RUNNING;
      svc.on('connect', (conn: socket.TCPSocketConnection): void => {
        this.wireConnection(conn);
      });
      this.log(`已启动，监听 0.0.0.0:${port}`);
      return true;
    } catch (raw) {
      const err = raw as Error;
      this.lastError = err !== null && err !== undefined && err.message !== undefined
        ? err.message : `${raw}`;
      this.stateValue = WebServiceState.ERROR;
      this.log(`启动失败：${this.lastError}`);
      this.server = null;
      return false;
    }
  }

  /** 停止监听 */
  async stop(): Promise<void> {
    const svc: socket.TCPSocketServer | null = this.server;
    this.server = null;
    this.stateValue = WebServiceState.STOPPED;
    if (svc === null) {
      return;
    }
    try {
      svc.off('connect');
    } catch (e) {
      // 没注册过也无所谓
    }
    try {
      await svc.close();
      this.log('已停止');
    } catch (raw) {
      const err = raw as Error;
      this.log(`停止时异常：${err !== null && err !== undefined && err.message !== undefined
        ? err.message : `${raw}`}`);
    }
  }

  /**
   * 一个连接：攒字节 → 头部结束就响应 → 关闭。
   * 缓冲是**每连接独立**的（不做成员变量），并发请求互不串。
   */
  private wireConnection(conn: socket.TCPSocketConnection): void {
    let buffer: string = '';
    let done: boolean = false;

    const finish = (response: WebResponse, headOnly: boolean): void => {
      if (done) {
        return;
      }
      done = true;
      const payload: string = response.toHttpBytes(headOnly);
      const opts: socket.TCPSendOptions = { data: payload };
      conn.send(opts).then((): void => {
        conn.close().catch((): void => {});
      }).catch((): void => {
        conn.close().catch((): void => {});
      });
    };

    conn.on('message', (info: socket.SocketMessageInfo): void => {
      if (done) {
        return;
      }
      // 只按 utf-8 文本理解请求头（请求行/头部都是 ASCII 为主）
      let chunk: string = '';
      try {
        chunk = bufferToText(info.message);
      } catch (e) {
        chunk = '';
      }
      buffer += chunk;
      if (buffer.length > MAX_REQUEST_BYTES) {
        this.log('请求过大，直接断开');
        finish(new WebResponse(500, renderMessageHtml('请求过大', '单个请求不得超过 8KB')),
          false);
        return;
      }
      if (buffer.indexOf('\r\n\r\n') < 0 && buffer.indexOf('\n\n') < 0) {
        return; // 头部还没收完
      }
      const req: WebRequest = parseHttpRequest(buffer);
      if (!req.ok || req.method === WebHttpMethod.OTHER) {
        this.log(`${req.methodName.length > 0 ? req.methodName : '?'} ${req.path} → 405`);
        finish(new WebResponse(405, renderMessageHtml('不支持的方法',
          '本服务只支持 GET / HEAD')), false);
        return;
      }
      const headOnly: boolean = req.method === WebHttpMethod.HEAD;
      this.log(`${req.methodName} ${req.path}${req.query.length > 0 ? '?' + req.query : ''}`);
      this.handled++;
      this.handle(req).then((resp: WebResponse): void => {
        finish(resp, headOnly);
      }).catch((raw: Error): void => {
        const err = raw;
        const reason: string = err !== null && err !== undefined && err.message !== undefined
          ? err.message : `${raw}`;
        this.log(`处理异常：${reason}`);
        finish(new WebResponse(500, renderMessageHtml('服务器错误', reason)), false);
      });
    });

    conn.on('close', (): void => {
      done = true;
    });
  }

  /** 路由分发 → 响应 */
  private async handle(req: WebRequest): Promise<WebResponse> {
    const match: WebRouteMatch = routeOf(req);
    if (match.route === WebRoute.HEALTH) {
      return new WebResponse(200, 'ok', 'text/plain; charset=utf-8');
    }
    if (match.route === WebRoute.STYLE) {
      return new WebResponse(200, webServiceCss(ThemeTokens.current()), 'text/css; charset=utf-8');
    }
    if (match.route === WebRoute.SHELF) {
      const books: WebBookItem[] = await this.provider.shelf();
      return new WebResponse(200, renderShelfHtml(books));
    }
    if (match.route === WebRoute.TOC) {
      if (match.bookUrl.length === 0) {
        return new WebResponse(404, renderMessageHtml('缺参数', '/toc 需要 book 参数'));
      }
      const chapters: WebChapterItem[] = await this.provider.toc(match.bookUrl);
      const name: string = await this.provider.bookNameOf(match.bookUrl);
      return new WebResponse(200, renderTocHtml(match.bookUrl, name, chapters));
    }
    if (match.route === WebRoute.CHAPTER) {
      if (match.bookUrl.length === 0 || match.chapterIndex < 0) {
        return new WebResponse(404, renderMessageHtml('缺参数',
          '/read 需要 book 与 c（章节序号）参数'));
      }
      const data: WebChapterData | null = await this.provider.chapter(
        match.bookUrl, match.chapterIndex);
      if (data === null) {
        return new WebResponse(404, renderMessageHtml('没有这一章',
          '章节不存在，或者这本书还没下载目录'));
      }
      const name: string = await this.provider.bookNameOf(match.bookUrl);
      const total: number = await this.provider.chapterCount(match.bookUrl);
      return new WebResponse(200, renderChapterHtml(match.bookUrl, name, data.title,
        data.paragraphs, match.chapterIndex, total));
    }
    return new WebResponse(404, renderMessageHtml('找不到页面', `路径 ${req.path} 不存在`));
  }
}

/**
 * ArrayBuffer → 字符串（utf-8）。
 *
 * 不用 TextDecoder：ArkTS 的 util.TextDecoder 需要额外 import 且对 Node 侧单测不友好；
 * 请求头全是 ASCII，按字节还原足够。非 ASCII 会被替换成 '?'，不影响路由。
 */
function bufferToText(buf: ArrayBuffer): string {
  const bytes: Uint8Array = new Uint8Array(buf);
  let out: string = '';
  for (let i = 0; i < bytes.length; i++) {
    const b: number = bytes[i];
    out += b < 0x80 ? String.fromCharCode(b) : '?';
  }
  return out;
}
