/**
 * 内置 Web 服务设置页（上游 `WebService`：开着端口，用同一局域网的电脑浏览器看书）。
 *
 * 服务实例与状态在 `service/WebServiceManager` 里做进程级单例：
 * 本页只负责开关/端口/地址/日志的展示，离页不再 stop —— 与「我的」页开关同步。
 * 分层：core/WebServiceHttp（纯逻辑） + service/WebServiceServer（socket） +
 *       service/WebServiceManager（进程状态/provider） + 本页（UI）。
 *
 * 正文复用 viewmodel/ReadBookViewModel.loadRawContent 的三路加载链
 * （缓存 → 本地书 → 书源规则），所以「浏览器看到的内容」和 App 里看到的一致。
 *
 * 诚实边界：只支持 GET/HEAD、一次一连接、无鉴权（同一局域网内任何人都能访问）。
 */
import { ToastHelper } from '../ui/ToastHelper';
import { WebServiceManager } from '../service/WebServiceManager';
import { WebServiceState, WebServiceLogLine } from '../service/WebServiceServer';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_RADIUS_FULL, HMOS_FONT_TITLE_S,
  HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON, HMOS_BUTTON_HEIGHT_NORMAL} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const DEFAULT_WEB_PORT: number = 1122;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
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

  private logTimer: number = -1;

  aboutToAppear(): void {
    const mgr: WebServiceManager = WebServiceManager.get();
    this.running = mgr.isRunning();
    this.portText = `${mgr.port()}`;
    this.statusText = this.running ? '运行中' : '未启动';
    this.address = mgr.address();
    this.handled = mgr.handledCount();
    this.logs = mgr.recentLogs();
    if (this.running) {
      this.tick();
    }
  }

  aboutToDisappear(): void {
    // 日志轮询是本页的 UI 需求，离页就停；服务本身由单例持有，继续运行
    if (this.logTimer > 0) {
      clearInterval(this.logTimer);
      this.logTimer = -1;
    }
  }

  /** 真实局域网地址（拿不到时显示占位，不瞎编） */
  private refreshAddress(): void {
    this.address = WebServiceManager.get().address();
  }

  private async startService(): Promise<void> {
    if (this.busy) {
      return;
    }
    const port: number = parseInt(this.portText, 10);
    if (!Number.isFinite(port) || port <= 0 || port > 65535) {
      ToastHelper.short('端口要填 1-65535');
      return;
    }
    this.busy = true;
    try {
      const ok: boolean = await WebServiceManager.get().start(port);
      this.running = WebServiceManager.get().isRunning();
      this.refreshAddress();
      if (ok) {
        this.statusText = '运行中';
        ToastHelper.long(`已启动，电脑浏览器打开 ${this.address}`);
        this.tick();
      } else {
        this.statusText = `启动失败：${WebServiceManager.get().error()}`;
        ToastHelper.long(`启动失败：${WebServiceManager.get().error()}`);
      }
    } finally {
      this.busy = false;
    }
  }

  private async stopService(): Promise<void> {
    await WebServiceManager.get().stop();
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
      const mgr: WebServiceManager = WebServiceManager.get();
      this.handled = mgr.handledCount();
      this.logs = mgr.recentLogs();
      const running: boolean = mgr.state() === WebServiceState.RUNNING;
      if (running !== this.running) {
        this.running = running;
        this.statusText = running ? '运行中' : '已停止';
      }
      this.refreshAddress();
    }, 1000);
  }

  /**
   * 标题栏右侧内容。
   *
   * 原为自绘顶栏（Row + 返回键 + 标题）。自绘顶栏拿不到系统返回手势与标题动效，
   * 且 `.systemMaterial()` 挂在普通 Row 上不生效（`Material inactive: out of scope`）。
   * 改由 Navigation 标题栏承载，材质挂在 `.title()` 的 options 上才真生效。
   */
  @Builder
  navMenus() {
    Row() {
      Text(this.running ? '运行中' : '已停止')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.running ? this.colors.onPrimary : this.colors.onSurfaceVariant)
        .padding({ left: 10, right: 10, top: 4, bottom: 4 })
        .borderRadius(HMOS_RADIUS_TAG)
        .backgroundColor(this.running ? this.colors.primary : this.colors.surfaceContainerHigh)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  // HarmonyOS 7 标准页面转场：新页淡入并轻微上移，返回时加速淡出
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: 300, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: 16 })
    PageTransitionExit({ type: RouteType.None, duration: 200, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: -8 })
  }

  build() {
    Navigation() {
      Column() {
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
                  .selectedColor(switchSelectedColor(this.colors))
                  .switchPointColor(switchPointColor(this.colors))
                  .switchStyle(switchStyleFor(this.colors))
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
                  .height(HMOS_BUTTON_HEIGHT_NORMAL)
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
              Text('1. 打开上面的开关（或在「我的」页直接开）\n'
                + '2. 手机与电脑连同一个局域网（同一路由器）\n'
                + '3. 电脑浏览器访问上面显示的地址，就能看到书架并点开读')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .lineHeight(19)
              Text('注意：本服务没有登录校验，同一局域网内的任何人只要知道地址都能访问。'
                + '不用时请关掉开关（离开本页服务仍会继续运行，「我的」页可随时关）。'
                + '只支持浏览，不能在网页上改数据。')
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
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('Web 服务', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
