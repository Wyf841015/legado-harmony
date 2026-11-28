/**
 * 内置 Web 服务（上游 `WebService`：开着端口，用同一局域网的电脑浏览器看书）。
 *
 * 之前「我的 → Web 服务」只是个占位开关，点了只提示「未实现」。本页把链路接上：
 *   service/WebServiceServer  监听 + 每连接收包（socket 生命周期）
 *   core/WebServiceHttp       请求解析/路由/HTML/响应（纯逻辑，可单测）
 *   本页                      provider 实现（书架/目录/正文全部复用阅读器的加载链）
 *
 * 正文复用 viewmodel/ReadBookViewModel.loadRawContent 的三路加载链
 * （缓存 → 本地书 → 书源规则），所以「浏览器看到的内容」和 App 里看到的一致，
 * 不会出现「网页是原始 HTML 标签」这种情况。
 *
 * 诚实边界：只支持 GET/HEAD、一次一连接、无鉴权（同一局域网内任何人都能访问，
 * 页面里明确提示）。改正文/同步进度不在本次范围。
 */
import { HIcon } from '../ui/HarmonyIcon';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookDao, BookShelfItem } from '../data/dao/BookDao';
import { Book } from '../core/Book';
import { BookChapter } from '../core/BookChapter';
import {
  WebServiceServer, WebContentProvider, WebChapterData, WebServiceState, WebServiceLogLine
} from '../service/WebServiceServer';
import { WebBookItem, WebChapterItem } from '../core/WebServiceHttp';
import { ReadBookViewModel, ParagraphText } from '../viewmodel/ReadBookViewModel';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_RADIUS_FULL, HMOS_FONT_TITLE_S,
  HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const WEB_SERVICE_PORT_KEY: string = 'webServicePort';
const DEFAULT_WEB_PORT: number = 1122;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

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
    // 网页里自己控制缩进（CSS text-indent），所以用不带缩进的 plain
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

  /** 取（或打开）一本书的阅读器实例 */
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

@Entry
@Component
struct WebServicePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private running: boolean = false;
  @State private portText: string = `${DEFAULT_WEB_PORT}`;
  @State private address: string = '';
  @State private statusText: string = '未启动';
  @State private handled: number = 0;
  @State private logs: WebServiceLogLine[] = [];
  @State private busy: boolean = false;

  private server: WebServiceServer | null = null;
  private logTimer: number = -1;

  aboutToAppear(): void {
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.server = new WebServiceServer(new AppContentProvider(store));
      return Promise.resolve();
    }).catch((e: Error) => {
      ToastHelper.short(`初始化失败：${e.message}`);
    });
  }

  aboutToDisappear(): void {
    if (this.logTimer > 0) {
      clearInterval(this.logTimer);
      this.logTimer = -1;
    }
    // 离开页面停掉服务：避免用户以为关了其实还在后台开着端口
    const server: WebServiceServer | null = this.server;
    if (server !== null) {
      server.stop().catch((): void => {});
    }
  }

  /** 本机在局域网里的地址（用 socket 拿不到时给个提示，不猜） */
  private async refreshAddress(): Promise<void> {
    const port: number = parseInt(this.portText, 10);
    const p: number = Number.isFinite(port) && port > 0 && port < 65536 ? port : DEFAULT_WEB_PORT;
    this.address = `http://<本机IP>:${p}/`;
  }

  private async startService(): Promise<void> {
    const server: WebServiceServer | null = this.server;
    if (server === null || this.busy) {
      return;
    }
    const port: number = parseInt(this.portText, 10);
    if (!Number.isFinite(port) || port <= 0 || port > 65535) {
      ToastHelper.short('端口要填 1-65535');
      return;
    }
    this.busy = true;
    try {
      const ok: boolean = await server.start(port);
      this.running = ok;
      this.statusText = ok ? '运行中' : `启动失败：${server.error()}`;
      await this.refreshAddress();
      if (ok) {
        ToastHelper.long(`已启动，电脑浏览器打开 http://<本机IP>:${port}/`);
        this.tick();
      } else {
        ToastHelper.long(`启动失败：${server.error()}`);
      }
    } finally {
      this.busy = false;
    }
  }

  private async stopService(): Promise<void> {
    const server: WebServiceServer | null = this.server;
    if (server === null) {
      return;
    }
    await server.stop();
    this.running = false;
    this.statusText = '已停止';
    this.address = '';
    if (this.logTimer > 0) {
      clearInterval(this.logTimer);
      this.logTimer = -1;
    }
  }

  /** 每秒拉一次状态与日志（服务本身是事件驱动的，只是显示要刷新） */
  private tick(): void {
    if (this.logTimer > 0) {
      return;
    }
    this.logTimer = setInterval((): void => {
      const server: WebServiceServer | null = this.server;
      if (server === null) {
        return;
      }
      this.handled = server.handledCount();
      this.logs = server.recentLogs();
      this.running = server.state() === WebServiceState.RUNNING;
    }, 1000);
  }

  @Builder
  topBar() {
    Row() {
      Stack() {
        HIcon({ name: 'back', iconSize: 20, color: this.colors.onSurface })
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .onClick((): void => {
        router.back();
      })
      Text('Web 服务')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontColor(this.colors.onSurface)
        .layoutWeight(1)
        .margin({ left: 8 })
      Text(this.running ? '运行中' : '已停止')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.running ? this.colors.onPrimary : this.colors.onSurfaceVariant)
        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        .borderRadius(HMOS_RADIUS_TAG)
        .backgroundColor(this.running ? this.colors.primary : this.colors.surfaceContainerHigh)
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: 8, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
  }

  build() {
    Column() {
      this.topBar()
      Scroll() {
        Column() {
          // 开关与端口
          Column() {
            Row() {
              Text('启用服务')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.running })
                .enabled(!this.busy)
                .onChange((on: boolean): void => {
                  if (on) {
                    this.startService();
                  } else {
                    this.stopService();
                  }
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Row() {
              Text('端口')
                .fontSize(HMOS_FONT_BODY_S)
                .fontColor(this.colors.onSurfaceVariant)
              TextInput({ text: this.portText, placeholder: `${DEFAULT_WEB_PORT}` })
                .type(InputType.Number)
                .height(38)
                .layoutWeight(1)
                .margin({ left: 10 })
                .enabled(!this.running)
                .onChange((v: string): void => {
                  this.portText = v;
                })
            }
            .width('100%')
            .margin({ top: 10 })
            .alignItems(VerticalAlign.Center)

            Text(this.statusText)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.running ? this.colors.primary : this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ top: 8 })
            if (this.address.length > 0) {
              Text(`电脑浏览器打开：${this.address}`)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurface)
                .width('100%')
                .margin({ top: 4 })
            }
            Text(`已处理请求 ${this.handled} 次`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ top: 4 })
          }
          .width('100%')
          .padding(HMOS_GAP_CARD)
          .borderRadius(HMOS_RADIUS_CARD)
          .backgroundColor(this.colors.surfaceContainerLow)
          .alignItems(HorizontalAlign.Start)

          // 使用说明 + 安全提示
          Column() {
            Text('怎么用')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.tertiary)
              .width('100%')
              .margin({ bottom: 6 })
            Text('1. 打开上面的开关\n'
              + '2. 手机与电脑连同一个局域网（同一路由器）\n'
              + '3. 电脑浏览器访问 http://<本机IP>:端口/ ，就能看到书架并点开读')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .lineHeight(19)
            Text('注意：本服务没有登录校验，同一局域网内的任何人只要知道地址都能访问。'
              + '不用时请关掉开关（离开本页会自动停）。只支持浏览，不能在网页上改数据。')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.error)
              .width('100%')
              .lineHeight(19)
              .margin({ top: 8 })
          }
          .width('100%')
          .padding(HMOS_GAP_CARD)
          .margin({ top: HMOS_GAP_CARD })
          .borderRadius(HMOS_RADIUS_CARD)
          .backgroundColor(this.colors.surfaceContainerLow)
          .alignItems(HorizontalAlign.Start)

          // 最近请求（自查通不通）
          Column() {
            Text('最近请求')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.tertiary)
              .width('100%')
              .margin({ bottom: 6 })
            if (this.logs.length === 0) {
              Text('还没有请求。开关打开后，用电脑浏览器访问一次，这里会出现记录。')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .lineHeight(18)
            } else {
              ForEach(this.logs, (line: WebServiceLogLine, i: number) => {
                Text(line.text)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ bottom: 4 })
              }, (line: WebServiceLogLine, i: number) => `log-${line.at}-${i}`)
            }
          }
          .width('100%')
          .padding(HMOS_GAP_CARD)
          .margin({ top: HMOS_GAP_CARD })
          .borderRadius(HMOS_RADIUS_CARD)
          .backgroundColor(this.colors.surfaceContainerLow)
          .alignItems(HorizontalAlign.Start)

          Blank().height(HMOS_GAP_SECTION)
        }
        .width('100%')
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
  }
}
