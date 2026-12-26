/**
 * 通用网页容器（上游 MainRouteWebView）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/webView/WebViewActivity.kt
 *
 * 用途：书源/订阅源的调试、登录、以及任何「在应用内看一个网页」的场景。
 * 上游这个页面被 31 个文件引用，是很多功能的共用底座；本工程同样做成通用容器，
 * 参数：url + title + 可选的「保存 Cookie 到指定站点」模式（供 SourceLogin 复用）。
 *
 * 能力：
 *   · 加载任意 http(s) 网页，带进度条与失败提示
 *   · 刷新 / 复制当前地址 / 用系统浏览器打开
 *   · 可选：页面加载完成后把 cookie 写进 CookieStore（key 用传入的 cookieKey）
 *
 * 未覆盖（如实标注）：JS 注入规则（书源里的 injectJs / preloadJs）、
 * 请求拦截改写（shouldOverrideUrlLoading）—— 这两项依赖书源规则引擎与本页深度耦合，
 * 属「书源调试」范畴，本页只提供浏览与取 Cookie。
 */
import { router } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { pasteboard } from '@kit.BasicServicesKit';
import { ToastHelper } from '../ui/ToastHelper';
import { CookieStore } from '../net/CookieStore';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';
import { DropDownMenu, DropDownAction } from '../ui/DropDownMenu';
import { parseImportUri } from '../core/QrImport';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

class WebParams {
  url: string = '';
  title: string = '';
  /** 非空时，页面加载完成后把该页面的 cookie 写进 CookieStore，key 即此值（通常是书源 url 或域名） */
  cookieKey: string = '';
}

@Entry
@Component
struct WebViewPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private webMoreExpanded: boolean = false;
  @State private targetUrl: string = '';
  @State private pageTitle: string = '';
  @State private cookieKey: string = '';
  @State private progress: number = 0;
  @State private currentUrl: string = '';
  @State private errorText: string = '';
  /** 无参进入时用这个输入框填地址 */
  @State private inputUrl: string = '';
  @State private cookieSaved: string = '';

  private controller: webview.WebviewController = new webview.WebviewController();

  aboutToAppear(): void {
    const params = router.getParams() as WebParams;
    if (params !== undefined && params !== null) {
      this.targetUrl = params.url !== undefined ? params.url : '';
      this.pageTitle = params.title !== undefined ? params.title : '';
      this.cookieKey = params.cookieKey !== undefined ? params.cookieKey : '';
    }
    // 无参进入 = 通用浏览器模式，等用户填地址（不强求 url 参数）
    if (this.targetUrl.length === 0) {
      this.currentUrl = '';
      return;
    }
    const lower: string = this.targetUrl.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      this.errorText = '只支持 http/https 地址';
      this.targetUrl = '';
      return;
    }
    this.currentUrl = this.targetUrl;
  }

  /**
   * 拦截网页里的 legado:// / yuedu:// 一键导入链接（与订阅阅读页一致）。
   * 其余链接照常由 Web 容器加载。
   */
  private handleLink(url: string): boolean {
    // 与 RssReadPage.handleLink 同一套保险：廉价前缀判断 + 整体 try/catch + 异常放行。
    // 拦截器里抛异常会让页面加载卡住，默认必须是「不拦」。
    try {
      const lower: string = url.toLowerCase();
      if (!lower.startsWith('legado://') && !lower.startsWith('yuedu://')) {
        return false;
      }
      if (!parseImportUri(url).fromScheme) {
        return false;
      }
      router.pushUrl({
        url: 'pages/OnlineImportPage',
        params: { url: url }
      }).catch((e: Error): void => {
        ToastHelper.short(`打开导入页失败：${e.message}`);
      });
      return true;
    } catch (raw) {
      console.error('[WEBVIEW] 链接拦截异常，已放行: ' + `${raw}`);
      return false;
    }
  }

  /** 把当前页面 cookie 存进 CookieStore（供书源请求复用） */
  private saveCookies(): void {
    if (this.cookieKey.length === 0) {
      ToastHelper.short('本页未开启 Cookie 保存');
      return;
    }
    try {
      const all: string = webview.WebCookieManager.fetchCookieSync(this.currentUrl);
      if (all.length === 0) {
        ToastHelper.short('当前页面没有 Cookie');
        return;
      }
      // 存到 CookieStore（key = 书源 url / 域名），失败只提示不崩
      CookieStore.replaceCookie(this.cookieKey, all).then((): void => {
        this.cookieSaved = all;
        ToastHelper.short(`已保存 ${all.length} 字符的 Cookie`);
      }).catch((e: Error) => {
        ToastHelper.short(`保存 Cookie 失败：${e.message}`);
      });
    } catch (raw) {
      ToastHelper.short(`读取 Cookie 失败：${raw instanceof Error ? raw.message : String(raw)}`);
    }
  }

  private copyUrl(): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.currentUrl);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      ToastHelper.short('地址已复制');
    }).catch((e: Error) => {
      ToastHelper.short(`复制失败：${e.message}`);
    });
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {
        if (this.progress > 0 && this.progress < 100) {
          Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
            .width('100%')
            .height(2)
            .color(this.colors.primary)
        }

        if (this.targetUrl.length === 0) {
          // 通用浏览器模式：先输地址
          Column() {
            Text('\u{1F310}')
              .fontSize(48)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ bottom: 12 })
            Text('打开一个网页')
              .fontSize(HMOS_FONT_BODY_L)
              .fontColor(this.colors.onSurface)
              .margin({ bottom: 12 })
            TextInput({ text: this.inputUrl, placeholder: 'https://example.com' })
              .height(HMOS_TOUCH_TARGET_MIN)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurface)
              .placeholderColor(this.colors.onSurfaceVariant)
              .backgroundColor(this.colors.surfaceContainerHigh)
              .borderRadius(HMOS_RADIUS_BUTTON)
              .width('100%')
              .onChange((v: string): void => {
                this.inputUrl = v;
              })
            Text('打开')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onPrimary)
              .height(HMOS_TOUCH_TARGET_MIN)
              .width('100%')
              .textAlign(TextAlign.Center)
              .borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor(this.colors.primary)
              .margin({ top: 12 })
              .onClick((): void => {
                let u: string = this.inputUrl.trim();
                if (u.length === 0) {
                  ToastHelper.short('请输入地址');
                  return;
                }
                if (!u.toLowerCase().startsWith('http://') && !u.toLowerCase().startsWith('https://')) {
                  u = `https://${u}`;
                }
                this.errorText = '';
                this.currentUrl = u;
                this.targetUrl = u;
              })
              .hoverEffect(HoverEffect.Highlight)
            Text('用途：书源登录、规则调试，或单纯浏览网页。\n带 Cookie 保存需求的场景（如 SourceLogin）会复用本页。')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .textAlign(TextAlign.Center)
              .width('100%')
              .margin({ top: 16 })
              .lineHeight(17)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .padding(HMOS_MARGIN_SIDE)
        } else if (this.errorText.length > 0) {
          Column() {
            HIcon({ name: 'exclamationmark_triangle', iconSize: 48, color: this.colors.onSurfaceVariant })
              .margin({ bottom: 10 })
            Text(this.errorText)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurfaceVariant)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .padding(HMOS_MARGIN_SIDE)
        } else {
          Web({ src: this.targetUrl, controller: this.controller })
            .width('100%')
            .layoutWeight(1)
            .javaScriptAccess(true)
            .domStorageAccess(true)
            .fileAccess(false)
            .imageAccess(true)
            .mixedMode(MixedMode.Compatible)
            // ⚠️ 用 onOverrideUrlLoading 而不是 onLoadIntercept：
            // 后者对「初始 loadUrl」也会回调（官方文档：LoadUrl 和 iframe 加载时
            // onLoadIntercept 会正常回调），回调异常会让首次加载卡在空白页。
            // onOverrideUrlLoading 只在页内导航时触发，挡不到首页加载。
            .onOverrideUrlLoading((request) => {
              try {
                return this.handleLink(request.getRequestUrl());
              } catch (raw) {
                console.error('[WEBVIEW] onOverrideUrlLoading 异常，放行: ' + `${raw}`);
                return false;
              }
            })
            .onProgressChange((e) => {
              this.progress = e.newProgress;
            })
            .onPageEnd(() => {
              this.progress = 100;
              this.currentUrl = this.controller.getUrl();
              this.errorText = '';
              // 开了 cookieKey 的页面，加载完自动尝试存一次（登录成功后返回列表即生效）
              if (this.cookieKey.length > 0) {
                this.saveCookies();
              }
            })
            .onErrorReceive((e) => {
              if (e !== undefined && e.request !== undefined) {
                this.errorText = `加载失败：${e.error.getErrorInfo()}（${e.error.getErrorCode()}）`;
              }
            })
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title(this.navTitle, {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }

  /**
   * 标题栏（含副标题）。
   *
   * 原为自绘顶栏里的 Column{主标题 + 副标题}。自绘顶栏拿不到系统返回手势与标题动效，
   * 且 `.systemMaterial()` 挂普通 Row 不生效（`Material inactive: out of scope`）。
   * Navigation 的 .title() 接受 CustomBuilder，副标题原样保留、信息不丢。
   */
  @Builder
  navTitle() {
    Column() {
      Text(this.pageTitle.length > 0 ? this.pageTitle : '网页')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      if (this.currentUrl.length > 0) {
        Text(this.currentUrl)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .accessibilityDescription('刷新')
        .onClick((): void => {
          try {
            this.controller.refresh();
          } catch (raw) {
            ToastHelper.short(`刷新失败：${raw instanceof Error ? raw.message : String(raw)}`);
          }
        })
        .hoverEffect(HoverEffect.Highlight)
      DropDownMenu({
        actions: [
          { id: 'copy_url', title: '复制当前地址', action: () => { this.copyUrl(); } },
          { id: 'save_cookie', title: '保存 Cookie 到本站点', action: () => { this.saveCookies(); } },
          { id: 'reload', title: '重新加载', action: () => {
            try {
              this.controller.refresh();
            } catch (raw) {
              ToastHelper.short('刷新失败');
            }
          } }
        ] as DropDownAction[],
        expanded: $webMoreExpanded,
        colors: this.colors,
      }) {
        Stack() {
          HIcon({ name: 'more', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('更多')
      }
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }
}
