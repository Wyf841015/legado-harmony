/**
 * 书源登录（书源管理 → 登录 / 上游 MainRouteSourceLogin）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/login/SourceLoginActivity.kt（MainRouteSourceLogin(type: SourceLoginType, …)）
 *   上游用 type 区分「书源登录 / 订阅源登录 / 其它站点登录」，落点都是「打开该源的
 *   loginUrl 网页 → 用户手动登录 → 把 cookie 存到该源名下」。
 *
 * 本工程落地：
 *   · 列出所有配置了 loginUrl 的书源，标出「已登录 / 未登录」
 *   · 点某条 → 复用 pages/WebViewPage 的 cookieKey 模式打开登录页，
 *     页面加载完自动把 cookie 经 CookieStore.replaceCookie 存到该书的 bookSourceUrl 名下
 *   · 支持清除已保存的登录态
 *
 * 为什么复用 WebView 而不另写一个：登录页就是个网页容器 + 取 cookie，
 * 上游也是这么复用的。另写一份只会多一处要维护的 WebView。
 *
 * 未覆盖（如实标注）：loginUi（书源自定义登录表单）与 loginCheckJs（登录成功判定脚本）
 * —— 这两项需要 JS 引擎执行书源脚本，属「书源调试」范畴。当前做法是「打开网页人工登录」，
 * 对绝大多数需要登录的站点已经够用。
 */
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { DbProvider } from '../data/db/DbProvider';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { RssSourceDao } from '../data/dao/RssSourceDao';
import { RssSource } from '../core/RssSource';
import { BookSource } from '../core/BookSource';
import { CookieStore } from '../net/CookieStore';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG, HMOS_RADIUS_SMALL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 一行展示数据（把 DAO 实体裁成 UI 需要的部分，避免整实体塞进 @State 数组） */
class LoginRow {
  name: string = '';
  url: string = '';
  loginUrl: string = '';
  enabled: boolean = true;
  hasCookie: boolean = false;
  cookieLength: number = 0;
  /** 登录成功判定脚本（上游 loginCheckJs）；空串表示不校验 */
  loginCheckJs: string = '';
  /** 自定义登录表单描述（上游 loginUi），JSON 或 @js: 开头；空串表示走网页登录 */
  loginUi: string = '';

  constructor(name: string, url: string, loginUrl: string, enabled: boolean,
    hasCookie: boolean, cookieLength: number, loginCheckJs: string = '',
    loginUi: string = '') {
    this.name = name;
    this.url = url;
    this.loginUrl = loginUrl;
    this.enabled = enabled;
    this.hasCookie = hasCookie;
    this.cookieLength = cookieLength;
    this.loginCheckJs = loginCheckJs;
    this.loginUi = loginUi;
  }
}

@Entry
@Component
struct SourceLoginPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private rows: LoginRow[] = [];
  @State private isLoading: boolean = false;
  @State private loadError: string = '';
  /** 只看已配置 loginUrl 的源（默认 true） */
  @State private onlyLoginSources: boolean = true;
  /** 待清除确认 */
  @State private clearUrl: string = '';
  @State private clearName: string = '';

  private dao: BookSourceDao | null = null;
  private rssDao: RssSourceDao | null = null;
  /** 登录对象类型：'book' = 书源（默认）/ 'rss' = 订阅源 */
  @State private loginType: string = 'book';

  /** 编辑页「登录」传入的目标源 URL（sourceKey），用于加载后自动打开该源登录 */
  private targetSourceUrl: string = '';

  /** 刚打开过登录页、回来后需要跑 loginCheckJs 的源 URL */
  private pendingCheckUrl: string = '';
  private pendingCheckJs: string = '';
  private pendingCheckName: string = '';

  /**
   * 从登录页返回时校验登录是否真的生效。
   *
   * 上游 loginCheckJs 的语义：登录动作完成后跑一段脚本，脚本里能读 cookie，
   * 返回 "false"/空表示没登上。之前这里完全不校验，用户以为登上了实际没有，
   * 之后所有请求都拿不到内容还查不出原因。
   */
  onPageShow(): void {
    if (this.pendingCheckUrl.length === 0) {
      return;
    }
    const url: string = this.pendingCheckUrl;
    const js: string = this.pendingCheckJs;
    const name: string = this.pendingCheckName;
    this.pendingCheckUrl = '';
    this.pendingCheckJs = '';
    this.pendingCheckName = '';
    if (js.trim().length === 0) {
      return;
    }
    let cookie: string = '';
    try {
      cookie = CookieStore.getCookieSync(url);
    } catch (e) {
      cookie = '';
    }
    if (cookie.length === 0) {
      ToastHelper.short(`${name}：没有拿到 cookie，登录可能未完成`);
      return;
    }
    try {
      const analyzer: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
      analyzer.setSourceContext(cookie, new Map<string, string>(), '');
      const verdict: string = analyzer.evalJS(js, null).trim().toLowerCase();
      if (verdict === 'false' || verdict === '0') {
        ToastHelper.short(`${name}：登录校验未通过，请重试`);
      } else {
        ToastHelper.short(`${name}：登录已生效`);
      }
    } catch (e) {
      const err = e as Error;
      ToastHelper.short(`${name}：登录校验脚本出错（${err.message}）`);
    }
    this.load();
  }

  aboutToAppear(): void {
    // 路由参数 type 区分书源登录 / 订阅源登录（上游 SourceLoginType 同一套）
    const params: ESObject = router.getParams();
    if (params !== undefined && params !== null) {
      const record = params as Record<string, ESObject>;
      const t: ESObject = record['type'];
      if (typeof t === 'string' && (t as string).length > 0) {
        this.loginType = t as string;
      }
      // 编辑页「登录」用 sourceKey 传书源 URL；也兼容 sourceUrl
      const key: ESObject = record['sourceKey'] !== undefined ? record['sourceKey'] : record['sourceUrl'];
      if (typeof key === 'string' && (key as string).length > 0) {
        this.targetSourceUrl = key as string;
      }
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new BookSourceDao(store);
      this.rssDao = new RssSourceDao(store);
      return this.load();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async load(): Promise<void> {
    if (this.dao === null) {
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      if (this.loginType === 'rss') {
        this.rows = await this.loadRssRows();
        return;
      }
      const all: BookSource[] = await this.dao.all();
      const rows: LoginRow[] = [];
      for (let i = 0; i < all.length; i++) {
        const s: BookSource = all[i];
        const loginUrl: string = s.loginUrl;
        if (this.onlyLoginSources && loginUrl.length === 0) {
          continue;
        }
        // cookie 状态：同步查询，避免为每本书都 await 一次
        let has: boolean = false;
        let len: number = 0;
        try {
          has = CookieStore.hasCookie(s.bookSourceUrl);
          if (has) {
            len = CookieStore.getCookieSync(s.bookSourceUrl).length;
          }
        } catch (e) {
          has = false;
        }
        rows.push(new LoginRow(s.bookSourceName, s.bookSourceUrl, loginUrl, s.enabled, has, len,
        s.loginCheckJs, s.loginUi));
      }
      this.rows = this.pinTargetRow(rows);
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
      this.rows = [];
    } finally {
      this.isLoading = false;
    }
  }

  /** 编辑页带目标源 URL 进来时，把该源置顶，方便直接进入登录 */
  private pinTargetRow(rows: LoginRow[]): LoginRow[] {
    if (this.targetSourceUrl.length === 0) {
      return rows;
    }
    let hit: number = -1;
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].url === this.targetSourceUrl) {
        hit = i;
        break;
      }
    }
    if (hit <= 0) {
      return rows;
    }
    const out: LoginRow[] = [rows[hit]];
    for (let i = 0; i < rows.length; i++) {
      if (i !== hit) {
        out.push(rows[i]);
      }
    }
    return out;
  }

  /** 订阅源登录行（字段与书源同构：名字/地址/loginUrl/启用/是否已有 cookie） */
  private async loadRssRows(): Promise<LoginRow[]> {
    const rows: LoginRow[] = [];
    if (this.rssDao === null) {
      return rows;
    }
    const all: RssSource[] = await this.rssDao.allSources();
    for (let i = 0; i < all.length; i++) {
      const s: RssSource = all[i];
      const loginUrl: string = s.loginUrl;
      if (this.onlyLoginSources && loginUrl.length === 0) {
        continue;
      }
      let has: boolean = false;
      let len: number = 0;
      try {
        has = CookieStore.hasCookie(s.sourceUrl);
        if (has) {
          len = CookieStore.getCookieSync(s.sourceUrl).length;
        }
      } catch (e) {
        has = false;
      }
      rows.push(new LoginRow(s.sourceName, s.sourceUrl, loginUrl, s.enabled, has, len,
        s.loginCheckJs, s.loginUi));
    }
    return rows;
  }

  /** 打开登录页：复用 WebView 的 cookieKey 模式 */
  private openLogin(row: LoginRow): void {
    // 配了 loginUi 的源走自定义表单（上游 SourceLoginMode.Form），否则打开网页人工登录
    if (row.loginUi.trim().length > 0) {
      this.pendingCheckUrl = row.url;
      this.pendingCheckJs = row.loginCheckJs;
      this.pendingCheckName = row.name;
      router.pushUrl({
        url: 'pages/SourceLoginFormPage',
        params: {
          sourceName: row.name,
          sourceUrl: row.url,
          loginUrl: row.loginUrl.length > 0 ? row.loginUrl : row.url,
          loginUi: row.loginUi,
          loginCheckJs: row.loginCheckJs
        }
      }).catch((e: Error) => {
        ToastHelper.short(`打开表单失败：${e.message}`);
      });
      return;
    }
    if (row.loginUrl.length === 0) {
      ToastHelper.short(this.loginType === 'rss'
        ? '该订阅源没有配置登录地址（loginUrl）' : '该书源没有配置登录地址（loginUrl）');
      return;
    }
    // 记下这台源的校验脚本，从 WebView 回来时（onPageShow）跑一次
    this.pendingCheckUrl = row.url;
    this.pendingCheckJs = row.loginCheckJs;
    this.pendingCheckName = row.name;
    router.pushUrl({
      url: 'pages/WebViewPage',
      params: {
        url: row.loginUrl,
        title: `${row.name} 登录`,
        cookieKey: row.url
      }
    }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  private doClear(): void {
    const url: string = this.clearUrl;
    this.clearUrl = '';
    this.clearName = '';
    CookieStore.removeCookie(url).then((): Promise<void> => {
      return this.load();
    }).then((): void => {
      ToastHelper.short('已清除登录状态');
    }).catch((e: Error) => {
      ToastHelper.short(`清除失败：${e.message}`);
    });
  }

  private loggedCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.rows.length; i++) {
      if (this.rows[i].hasCookie) {
        n++;
      }
    }
    return n;
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Stack() {
      Navigation() {
        Column() {

          Scroll() {
            Column() {
              this.summaryCard()

              if (this.rows.length === 0) {
                this.emptyCard()
              } else {
                ForEach(this.rows, (r: LoginRow) => {
                  this.sourceCard(r)
                }, (r: LoginRow) => r.url)
              }
              Blank().height(HMOS_GAP_SECTION)
            }
            .width('100%')
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.colors.background)
        .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
      }
      .hideTitleBar(false)
      .title('书源登录', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.clearUrl.length > 0) {
        this.clearOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Text(this.onlyLoginSources ? '全部' : '仅需登录')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .height(30)
        .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .padding({ left: 12, right: 12 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
        .margin({ right: 6 })
        .onClick((): void => {
          this.onlyLoginSources = !this.onlyLoginSources;
          this.load().catch((e: Error) => {
            ToastHelper.short(`刷新失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('刷新')
        .onClick((): void => {
          this.load().catch((e: Error) => {
            ToastHelper.short(`刷新失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  summaryCard() {
    Column() {
      Row() {
        Column() {
          Text(`${this.rows.length}`)
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.onSurface)
          Text('可登录书源')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Column() {
          Text(`${this.loggedCount()}`)
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.primary)
          Text('已保存登录')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      Text('登录状态以 Cookie 形式保存在本机，按书源的 bookSourceUrl 归档；书源请求会自动带上它。')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 8 })
        .lineHeight(17)
      if (this.loadError.length > 0) {
        Text(this.loadError)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.error)
          .width('100%')
          .margin({ top: 6 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  sourceCard(r: LoginRow) {
    Column() {
      Row() {
        Column() {
          Row() {
            Text(r.name.length > 0 ? r.name : '(未命名书源)')
              .fontSize(HMOS_FONT_BODY_L)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(r.hasCookie ? '已登录' : '未登录')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(r.hasCookie ? this.colors.primary : this.colors.onSurfaceVariant)
              .height(20)
              .padding({ left: 6, right: 6 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(r.hasCookie
                ? Md3ColorScheme.withAlpha(this.colors.primary, 0.12)
                : this.colors.surfaceContainerHigh)
              .margin({ left: 6 })
            if (!r.enabled) {
              Text('已停用')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.onSurfaceVariant)
                .height(20)
                .padding({ left: 6, right: 6 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(this.colors.surfaceContainerHigh)
                .margin({ left: 4 })
            }
          }
          .width('100%')
          Text(r.loginUrl.length > 0 ? r.loginUrl : '未配置 loginUrl')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')

      Row() {
        Text(r.loginUrl.length > 0 ? (r.hasCookie ? '重新登录' : '去登录') : '无可登录地址')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(r.loginUrl.length > 0 ? this.colors.onPrimary : this.colors.onSurfaceVariant)
          .height(30)
          .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .padding({ left: 14, right: 14 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(r.loginUrl.length > 0 ? this.colors.primary : this.colors.surfaceContainer)
          .onClick((): void => {
            this.openLogin(r);
          })
          .hoverEffect(HoverEffect.Highlight)
        if (r.hasCookie) {
          Text(`清除登录（${r.cookieLength} 字符）`)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.error)
            .height(30)
            .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 12, right: 12 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
            .margin({ left: 8 })
            .onClick((): void => {
              this.clearUrl = r.url;
              this.clearName = r.name;
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        Blank()
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  emptyCard() {
    Column() {
      HIcon({ name: 'key', iconSize: 48, color: this.colors.onSurfaceVariant })
        .margin({ bottom: 10 })
      Text(this.onlyLoginSources
        ? '没有配置登录地址的书源\n切到「全部」可查看所有书源'
        : '还没有导入书源\n先去「书源管理」导入')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
      Text('去书源管理')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(HMOS_TOUCH_TARGET_MIN)
        .padding({ left: 18, right: 18 })
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
        .margin({ top: 14 })
        .onClick((): void => {
          router.pushUrl({ url: 'pages/BookSourcePage' }).catch(() => {});
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .padding({ top: 56, bottom: 56 })
    .alignItems(HorizontalAlign.Center)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  clearOverlay() {
    Column() {
      Column() {
        Text('清除登录状态')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`确定清除「${this.clearName}」已保存的 Cookie？之后需要重新登录。`)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 16 })
        Row() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
            .onClick((): void => {
              this.clearUrl = '';
              this.clearName = '';
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('清除')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onError)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.error)
            .margin({ left: 12 })
            .onClick((): void => {
              this.doClear();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
      }
      .width('82%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }
}
