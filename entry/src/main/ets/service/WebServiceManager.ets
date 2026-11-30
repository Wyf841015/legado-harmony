/**
 * Web 服务的进程级状态中心（对齐上游 `WebService.isRun` / `WebService.hostAddress` 单例语义）。
 *
 * 为什么不放页面里：上游 MyScreen 的 Web 服务开关与 Web 服务页读的是同一个对象，
 * 本工程此前 server 由 WebServicePage 持有并在 aboutToDisappear 里 stop —— 返回「我的」
 * 服务就没了，MyPage 的 @State webServiceOn 永远是 false，地址也只能是占位符。
 * 这里把单例提到模块级：任意页面读写同一份状态，离页不销毁。
 *
 * 分层：
 *   core/WebServiceHttp.ets   纯逻辑
 *   WebServiceServer.ets      socket 生命周期
 *   本文件                    进程级单例 + provider 实现 + 局域网地址解析
 *   pages/WebServicePage.ets  服务设置/日志页（只做 UI）
 *   pages/MyPage.ets          开关 + 地址副标题 + 复制/浏览器打开
 */
import { connection } from '@kit.NetworkKit';
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { BookDao, BookShelfItem } from '../data/dao/BookDao';
import { Book } from '../core/Book';
import { BookChapter } from '../core/BookChapter';
import { WebBookItem, WebChapterItem } from '../core/WebServiceHttp';
import { ReadBookViewModel, ParagraphText } from '../viewmodel/ReadBookViewModel';
import {
  WebServiceServer, WebContentProvider, WebChapterData, WebServiceState, WebServiceLogLine
} from './WebServiceServer';

const DEFAULT_WEB_PORT: number = 1122;

/**
 * provider 实现：书架/目录/正文。
 *
 * 每本书缓存一个 ReadBookViewModel（openBook 要拉目录，不能每个请求都重来），
 * 上限 4 本，超出淘汰最旧的 —— 看小说基本只会来回看一两本。
 */
class AppContentProvider implements WebContentProvider {
  private store: relationalStore.RdbStore;
  private bookDao: BookDao;
  private readers: Map<string, ReadBookViewModel> = new Map<string, ReadBookViewModel>();
  private openOrder: string[] = [];

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
    this.bookDao = new BookDao(store);
  }

  async shelf(): Promise<WebBookItem[]> {
    const items: BookShelfItem[] = await this.bookDao.flowBookShelfRoot();
    const out: WebBookItem[] = [];
    for (let i = 0; i < items.length; i++) {
      const b: BookShelfItem = items[i];
      out.push(new WebBookItem(b.bookUrl, b.name, b.author));
    }
    return out;
  }

  async toc(bookUrl: string): Promise<WebChapterItem[]> {
    const vm: ReadBookViewModel | null = await this.readerOf(bookUrl);
    if (vm === null) {
      return [];
    }
    const out: WebChapterItem[] = [];
    for (let i = 0; i < vm.chapters.length; i++) {
      const c: BookChapter = vm.chapters[i];
      if (c.isVolume) {
        continue;
      }
      out.push(new WebChapterItem(c.index, c.title));
    }
    return out;
  }

  async chapter(bookUrl: string, chapterIndex: number): Promise<WebChapterData | null> {
    const vm: ReadBookViewModel | null = await this.readerOf(bookUrl);
    if (vm === null) {
      return null;
    }
    let target: BookChapter | null = null;
    for (let i = 0; i < vm.chapters.length; i++) {
      if (vm.chapters[i].index === chapterIndex) {
        target = vm.chapters[i];
        break;
      }
    }
    if (target === null) {
      return null;
    }
    const raw: string = await vm.loadRawContent(target);
    if (raw.length === 0) {
      return null;
    }
    // 与阅读器同一套处理：去重复标题 → 分段
    const body: string = vm.removeSameTitle(raw, target);
    const parsed: ParagraphText = vm.splitParagraphs(body, '　　', true);
    const paragraphs: string[] = [];
    for (let i = 0; i < parsed.plain.length; i++) {
      if (parsed.plain[i].length > 0) {
        paragraphs.push(parsed.plain[i]);
      }
    }
    return new WebChapterData(target.title, paragraphs);
  }

  async bookNameOf(bookUrl: string): Promise<string> {
    const vm: ReadBookViewModel | null = this.readers.get(bookUrl) ?? null;
    if (vm !== null && vm.bookName.length > 0) {
      return vm.bookName;
    }
    const book: Book | null = await this.bookDao.getBook(bookUrl);
    return book === null ? '' : book.name;
  }

  async chapterCount(bookUrl: string): Promise<number> {
    const vm: ReadBookViewModel | null = await this.readerOf(bookUrl);
    return vm === null ? 0 : vm.chapterCount;
  }

  private async readerOf(bookUrl: string): Promise<ReadBookViewModel | null> {
    if (bookUrl.length === 0) {
      return null;
    }
    const cached: ReadBookViewModel | undefined = this.readers.get(bookUrl);
    if (cached !== undefined && cached.chapterCount > 0) {
      return cached;
    }
    const vm: ReadBookViewModel = new ReadBookViewModel();
    const ok: boolean = await vm.openBook(bookUrl);
    if (!ok) {
      return null;
    }
    this.readers.set(bookUrl, vm);
    this.openOrder.push(bookUrl);
    while (this.openOrder.length > 4) {
      const oldest: string | undefined = this.openOrder.shift();
      if (oldest !== undefined) {
        this.readers.delete(oldest);
      }
    }
    return vm;
  }
}

/** 取默认网络里的第一个可用 IPv4（不猜 127.0.0.1 / 0.0.0.0） */
function localIpAddress(): string {
  try {
    const handle = connection.getDefaultNetSync();
    const props: connection.ConnectionProperties = connection.getConnectionPropertiesSync(handle);
    for (let i = 0; i < props.linkAddresses.length; i++) {
      const ip: string = props.linkAddresses[i].address.address;
      if (ip.length === 0 || ip === '0.0.0.0' || ip === '127.0.0.1') {
        continue;
      }
      if (ip.indexOf(':') >= 0) {
        continue; // 暂不展示 IPv6（浏览器手输不便，且与端口拼接要加方括号）
      }
      return ip;
    }
  } catch (e) {
    // 没网/权限异常时回退到占位符，不假装拿到了地址
  }
  return '';
}

/** 进程级单例 */
export class WebServiceManager {
  private static instanceValue: WebServiceManager = new WebServiceManager();

  private server: WebServiceServer | null = null;
  private provider: AppContentProvider | null = null;
  private initializing: Promise<WebServiceServer> | null = null;
  private portValue: number = DEFAULT_WEB_PORT;
  private starting: boolean = false;

  static get(): WebServiceManager {
    return WebServiceManager.instanceValue;
  }

  state(): WebServiceState {
    const s: WebServiceServer | null = this.server;
    return s === null ? WebServiceState.STOPPED : s.state();
  }

  isRunning(): boolean {
    return this.state() === WebServiceState.RUNNING;
  }

  isStarting(): boolean {
    return this.starting;
  }

  port(): number {
    return this.portValue;
  }

  error(): string {
    const s: WebServiceServer | null = this.server;
    return s === null ? '' : s.error();
  }

  handledCount(): number {
    const s: WebServiceServer | null = this.server;
    return s === null ? 0 : s.handledCount();
  }

  recentLogs(): WebServiceLogLine[] {
    const s: WebServiceServer | null = this.server;
    return s === null ? [] : s.recentLogs();
  }

  /** 当前可访问地址；运行时每次取实时 IP（WiFi 切换后不用重启服务） */
  address(): string {
    if (!this.isRunning()) {
      return '';
    }
    const ip: string = localIpAddress();
    const host: string = ip.length > 0 ? ip : '<本机IP>';
    return `http://${host}:${this.portValue}/`;
  }

  /** 懒创建 server：第一次开服务时才等 DB，不在页面 aboutToAppear 里阻塞 */
  private async ensureServer(): Promise<WebServiceServer> {
    if (this.server !== null) {
      return this.server;
    }
    if (this.initializing !== null) {
      return this.initializing;
    }
    this.initializing = DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.provider = new AppContentProvider(store);
      this.server = new WebServiceServer(this.provider);
      return this.server;
    });
    try {
      return await this.initializing;
    } finally {
      this.initializing = null;
    }
  }

  async start(port: number): Promise<boolean> {
    if (this.starting) {
      return false;
    }
    this.starting = true;
    try {
      const s: WebServiceServer = await this.ensureServer();
      const ok: boolean = await s.start(port);
      if (ok) {
        this.portValue = port;
      }
      return ok;
    } finally {
      this.starting = false;
    }
  }

  /** 离页不调用：只有用户主动关开关才停服务 */
  async stop(): Promise<void> {
    const s: WebServiceServer | null = this.server;
    if (s === null) {
      return;
    }
    await s.stop();
  }
}
