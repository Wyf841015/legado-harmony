import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
/**
 * 订阅文章阅读页。
 *
 * 上游是 WebView（RssReadActivity 用浏览器渲染原文）。本工程没有 WebView 内核，
 * 改为：RSS 自带 content/description → rss/RssContentExtractor.htmlToText() 转纯文本
 * 后用系统 Text 呈现（保留段落），并给「原文链接」入口（复制到剪贴板），
 * 不假装能内嵌浏览器。
 *
 * 路由参数：origin / link / title
 */
import { router } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_M,
  HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_TITLE_BAR_HEIGHT,
  HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { RssArticleDao } from '../data/dao/RssArticleDao';
import { RssStarDao } from '../data/dao/RssExtraDaos';
import { RssArticle } from '../core/RssArticle';
import { RssStar } from '../core/RssStar';
import { RssContentExtractor } from '../rss/RssContentExtractor';
import { parseImportUri } from '../core/QrImport';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

function paramText(record: Record<string, ESObject> | null, key: string): string {
  if (record === null) {
    return '';
  }
  const v: ESObject = record[key];
  if (v === undefined || v === null) {
    return '';
  }
  return `${v}`;
}

@Entry
@Component
struct RssReadPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private title: string = '';
  @State private body: string = '';
  @State private pubDate: string = '';
  @State private link: string = '';
  @State private origin: string = '';
  @State private starred: boolean = false;
  @State private loading: boolean = true;
  @State private error: string = '';
  /** WebView 渲染（上游是 WebView 阅读器，我们此前是纯文本 Text） */
  @State private progress: number = 0;
  /** Web 渲染失败时回退纯文本 */
  @State private useWeb: boolean = true;
  /**
   * 网页直开模式（对齐上游 openSource 的 singleUrl 分支）：
   * webUrl 非空时 Web 组件直接 loadUrl，而不是 loadData 渲染文章 HTML。
   */
  @State private webUrl: string = '';
  /** 起始页模式（startHtml）：仍走 loadData，但内容来自源配置的 startHtml */
  private startPage: boolean = false;
  private controller: webview.WebviewController = new webview.WebviewController();
  /** 包好样式的完整 HTML 文档 */
  private htmlDoc: string = '';

  private article: RssArticle | null = null;
  private articleDao: RssArticleDao | null = null;
  private starDao: RssStarDao | null = null;

  /**
   * 返回键多级回退（上游 copyBackForwardList + BackHandler）：
   * WebView 里点过链接后，返回应先回退历史，退到底才关页面。
   */
  onBackPress(): boolean {
    if (this.webUrl.length > 0 || (this.useWeb && this.htmlDoc.length > 0)) {
      try {
        if (this.controller.accessBackward()) {
          this.controller.backward();
          return true;
        }
      } catch (raw) {
        // 尚未加载完成时 accessBackward 会抛错，忽略即可
      }
    }
    return false;
  }

  /**
   * 网页里的「一键导入」链接拦截（对齐上游 RssReadWebController.handleCustomScheme）：
   * legado://import/{type}?src=... 与旧协议 yuedu:// 都转给在线导入页，
   * 由它分流到书源/订阅源/规则导入界面；其它链接交回 Web 自己处理。
   */
  private handleLink(url: string): boolean {
    // ── 三道保险，缺一就可能让整个订阅源网页打不开 ──
    // ① 廉价前缀判断：普通 http(s) 网页和静态资源根本不进解析器。
    //    这里由 onOverrideUrlLoading 调用，只有页内导航才会进来，先挡住绝大多数。
    // ② 解析器本身在 try 里：它一旦抛异常，回调就会异常返回，
    //    表现为「网页一直转圈 / 空白」，而且完全没有任何报错线索。
    // ③ 异常时一律放行（return false）。拦截器的正确默认值是「不拦」，
    //    宁可少拦一个深链，也不能把正常网页卡死。
    try {
      const lower: string = url.toLowerCase();
      if (!lower.startsWith('legado://') && !lower.startsWith('yuedu://')) {
        return false;
      }
      const intent = parseImportUri(url);
      if (!intent.fromScheme) {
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
      console.error('[RSS] 网页链接拦截异常，已放行: ' + `${raw}`);
      return false;
    }
  }

  /**
   * 把订阅源给的文章片段包成可读的完整文档。
   * 上游用 loadDataWithBaseURL(url, html, "text/html", "utf-8", url) 渲染，
   * 这里同样以 UTF-8 载入，并注入自适应深浅色的排版样式。
   */
  private static wrapHtml(fragment: string): string {
    // 样式色全部取自当前生效主题色板（不再写死浅/深两套 CSS，
    // 也不再依赖 prefers-color-scheme —— WebView 不跟随应用主题）。
    const c: Md3ColorScheme = ThemeTokens.current();
    const fg: string = Md3ColorScheme.toRgbHex(c.onSurface);
    const bg: string = Md3ColorScheme.toRgbHex(c.surface);
    const link: string = Md3ColorScheme.toRgbHex(c.primary);
    const blockBg: string = Md3ColorScheme.toHex(Md3ColorScheme.withAlpha(c.onSurface, 0.05));
    const border: string = Md3ColorScheme.toHex(Md3ColorScheme.withAlpha(c.outlineVariant, 0.5));
    const css: string = 'body{margin:0;padding:16px 16px 32px;font-size:17px;line-height:1.8;'
      + 'font-family:system-ui,-apple-system,"HarmonyOS Sans",sans-serif;'
      + 'color:' + fg + ';background:' + bg + ';word-wrap:break-word;overflow-wrap:break-word}'
      + 'img,video,iframe{max-width:100%;height:auto}'
      + 'a{color:' + link + ';text-decoration:none}'
      + 'pre{overflow-x:auto;padding:8px;border-radius:8px;background:' + blockBg + '}'
      + 'table{width:100%;border-collapse:collapse}'
      + 'td,th{border:1px solid ' + border + ';padding:4px 8px}';

    return '<!DOCTYPE html><html><head><meta charset="utf-8">'
      + '<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=3">'
      + '<style>' + css + '</style></head><body>' + fragment + '</body></html>';
  }

  /** 用系统浏览器打开原文（上游 open_in_browser）；网页模式用当前网址 */
  private openInBrowser(): void {
    const target: string = this.webUrl.length > 0 ? this.webUrl : this.link;
    if (target.length === 0) {
      ToastHelper.short('没有可打开的链接');
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.startAbility({
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: target
    }).catch((e: Error) => {
      ToastHelper.short(`打开浏览器失败：${e.message}`);
    });
  }

  /** 刷新（上游 Refresh：重新解析/重载当前文章/当前网页） */
  private doRefresh(): void {
    if (this.webUrl.length > 0) {
      try {
        this.controller.refresh();
        return;
      } catch (raw) {
        // 控制器未就绪时忽略，交回下面的 loading 逻辑
      }
    }
    if (this.useWeb && this.htmlDoc.length > 0) {
      this.progress = 0;
      this.controller.loadData(this.htmlDoc, 'text/html', 'utf-8');
      ToastHelper.short('已刷新');
      return;
    }
    this.loading = true;
    this.error = '';
    this.load().catch((e: Error) => {
      ToastHelper.short(`刷新失败：${e.message}`);
    });
  }

  aboutToAppear(): void {
    const params: ESObject = router.getParams();
    const record: Record<string, ESObject> | null =
      (params === undefined || params === null) ? null : params as Record<string, ESObject>;
    this.origin = paramText(record, 'origin');
    this.link = paramText(record, 'link');
    this.title = paramText(record, 'title');
    this.webUrl = paramText(record, 'openUrl');
    this.startPage = paramText(record, 'startPage') === 'true';
    if (this.startPage) {
      // 起始页：内容来自源配置的 startHtml（上游 resolveStartHtml）
      const startHtml: string = paramText(record, 'startHtml');
      this.htmlDoc = startHtml.trim().length > 0
        ? RssReadPage.wrapHtml(startHtml)
        : '<!DOCTYPE html><html><body>该源没有配置起始页</body></html>';
      this.loading = false;
      return;
    }
    this.load();
  }

  private async load(): Promise<void> {
    // 网页直开模式：无需查文章库，build() 用 Web({ src: webUrl }) 载入即可
    if (this.webUrl.length > 0) {
      this.loading = false;
      return;
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      this.articleDao = new RssArticleDao(store);
      this.starDao = new RssStarDao(store);
      let found: RssArticle | null = await this.articleDao.findOne(this.origin, this.link);
      if (found === null) {
        // 收藏夹里的文章可能已经从 rssArticles 清掉（按源清缓存时），回落到收藏表
        const stars: RssStar[] = this.starDao === null ? [] : await this.starDao.all();
        for (let i = 0; i < stars.length; i++) {
          if (stars[i].origin === this.origin && stars[i].link === this.link) {
            const star: RssStar = stars[i];
            const revived: RssArticle = new RssArticle();
            revived.origin = star.origin;
            revived.sort = star.sort;
            revived.title = star.title;
            revived.link = star.link;
            revived.pubDate = star.pubDate;
            revived.description = star.description;
            revived.content = star.content;
            revived.image = star.image;
            revived.group = star.group;
            revived.variable = star.variable;
            revived.type = star.type;
            revived.read = true;
            found = revived;
            break;
          }
        }
      }
      if (found === null) {
        this.error = '找不到这篇文章（可能已从订阅源删除）';
        this.loading = false;
        return;
      }
      this.article = found;
      this.title = found.title.length > 0 ? found.title : this.title;
      this.pubDate = found.pubDate;
      // content 优先，没有就退回 description；两者都是 HTML 片段
      const raw: string = found.content.length > 0 ? found.content : found.description;
      this.body = raw.length > 0 ? RssContentExtractor.htmlToText(raw, found.link) : '（该文章没有正文）';
      // 有 HTML 就交给 WebView 渲染（保留图片/链接/排版），没有才退回纯文本
      this.htmlDoc = raw.trim().length > 0 ? RssReadPage.wrapHtml(raw) : '';
      const stars: RssStar[] = this.starDao === null ? [] : await this.starDao.all();
      for (let i = 0; i < stars.length; i++) {
        if (stars[i].origin === this.origin && stars[i].link === this.link) {
          this.starred = true;
          break;
        }
      }
      // 打开即已读
      await this.articleDao.markRead(this.origin, this.link, true);
      this.loading = false;
    } catch (raw) {
      this.error = raw instanceof Error ? (raw as Error).message : `${raw}`;
      this.loading = false;
    }
  }

  private async toggleStar(): Promise<void> {
    const article: RssArticle | null = this.article;
    const dao: RssStarDao | null = this.starDao;
    if (article === null || dao === null) {
      return;
    }
    if (this.starred) {
      await dao.deleteOne(this.origin, this.link);
      this.starred = false;
      ToastHelper.short('已取消收藏');
      return;
    }
    const star: RssStar = new RssStar();
    star.origin = article.origin;
    star.sort = article.sort;
    star.title = article.title;
    star.link = article.link;
    star.pubDate = article.pubDate;
    star.description = article.description;
    star.content = article.content;
    star.image = article.image;
    star.group = article.group;
    star.variable = article.variable;
    star.type = article.type;
    await dao.insert(star);
    this.starred = true;
    ToastHelper.short('已收藏');
  }

  private copyLink(): void {
    if (this.link.length === 0) {
      return;
    }
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.link);
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        ToastHelper.short('原文链接已复制');
      }).catch((): void => {
        ToastHelper.short('复制失败');
      });
    } catch (e) {
      ToastHelper.short('复制失败');
    }
  }

  @Builder
  headerBar() {
    Row() {
      Stack() {
        HIcon({ name: 'back', iconSize: 22, color: this.colors.onSurface })
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .accessibilityDescription('返回')
      .onClick((): void => {
        router.back();
      })
      .hoverEffect(HoverEffect.Highlight)

      Text(this.title.length > 0 ? this.title : '文章')
        .fontSize(HMOS_FONT_TITLE_M)
        .fontColor(this.colors.onSurface)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ left: 8 })

      // 网页直开 / 起始页模式没有文章对象，收藏按钮不显示（否则点击是空操作）
      if (this.article !== null) {
        Stack() {
          HIcon({
            name: this.starred ? 'star' : 'star_outline',
            iconSize: 22,
            color: this.starred ? this.colors.primary : this.colors.onSurface
          })
        }
        .width(HMOS_TOUCH_TARGET_MIN)
        .height(HMOS_TOUCH_TARGET_MIN)
        .borderRadius(HMOS_RADIUS_FULL)
        .accessibilityDescription('收藏')
        .onClick((): void => {
          this.toggleStar().catch((e: Error) => {
            ToastHelper.short(`操作失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
      }

      Stack() {
        HIcon({ name: 'refresh', iconSize: 22, color: this.colors.onSurface })
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .accessibilityDescription('刷新')
      .onClick((): void => {
        this.doRefresh();
      })
      .hoverEffect(HoverEffect.Highlight)

      Stack() {
        HIcon({ name: 'open_in_new', iconSize: 22, color: this.colors.onSurface })
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .accessibilityDescription('在浏览器打开')
      .onClick((): void => {
        this.openInBrowser();
      })
      .hoverEffect(HoverEffect.Highlight)

      Stack() {
        HIcon({ name: 'more', iconSize: 22, color: this.colors.onSurface })
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .accessibilityDescription('复制原文链接')
      .onClick((): void => {
        this.copyLink();
      })
      .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: 8, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Column() {
      this.headerBar()

      if (this.loading) {
        Column() {
          LoadingProgress()
            .width(40)
            .height(40)
            .color(this.colors.primary)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.error.length > 0) {
        Column() {
          Text(this.error)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.error)
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      } else if (this.webUrl.length > 0) {
        // 单网址源：像网页一样直接打开（对齐上游 loadUrl/openUrl）
        Column() {
          if (this.progress < 100) {
            Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
              .width('100%')
              .height(2)
              .color(this.colors.primary)
          }
          Web({ src: this.webUrl, controller: this.controller })
            .width('100%')
            .layoutWeight(1)
            .javaScriptAccess(true)
            .domStorageAccess(true)
            .imageAccess(true)
            .mixedMode(MixedMode.Compatible)
            // ⚠️ 这里**不能**用 onLoadIntercept。
            // 它对「初始 loadUrl」也会回调（官方文档：LoadUrl 和 iframe 加载时
            // onLoadIntercept 会正常回调），5f6dab8 能打开网页的版本里没有它；
            // 14751ea 加上之后订阅源网页就打不开了 —— 回调里任何异常都会让
            // 加载卡在空白页，且没有任何提示。
            //
            // 一键导入要拦的是「页内点 legado:// 链接」这种导航，
            // onOverrideUrlLoading 才是语义正确的钩子：
            // 它在 LoadUrl 初始加载时**不触发**，所以绝不可能挡住首页加载。
            .onOverrideUrlLoading((request) => {
              try {
                return this.handleLink(request.getRequestUrl());
              } catch (raw) {
                console.error('[RSS] onOverrideUrlLoading 异常，放行: ' + `${raw}`);
                return false;
              }
            })
            // 只记日志、**不改 state**。
            // 之前这里把失败写进 this.error，而 error 分支排在网页分支前面，
            // 一旦误触发就会直接把 Web 卸载掉，网页变一张错误页 —— 等于自己把页面弄没了。
            .onErrorReceive((ev) => {
              try {
                console.error('[RSS] 网页加载错误 mainFrame=' + ev.request.isMainFrame()
                  + ' code=' + ev.error.getErrorCode()
                  + ' info=' + ev.error.getErrorInfo()
                  + ' url=' + ev.request.getRequestUrl());
              } catch (raw) {
                console.error('[RSS] onErrorReceive 读取详情失败: ' + `${raw}`);
              }
            })
            .onProgressChange((e) => {
              this.progress = e.newProgress;
            })
        }
        .width('100%')
        .layoutWeight(1)
      } else if (this.useWeb && this.htmlDoc.length > 0) {
        Column() {
          Text(this.title)
            .width('100%')
            .fontSize(20)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.colors.onSurface)
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 8 })
          if (this.pubDate.length > 0) {
            Text(this.pubDate)
              .width('100%')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 4, bottom: 4 })
          }
          if (this.progress < 100) {
            Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
              .width('100%')
              .height(2)
              .color(this.colors.primary)
          }
          // 上游用 WebView 渲染原文（loadDataWithBaseURL），这里用 ArkWeb 载入同一份 HTML
          Web({ src: 'about:blank', controller: this.controller })
            .width('100%')
            .layoutWeight(1)
            .javaScriptAccess(false)
            .domStorageAccess(false)
            .fileAccess(false)
            .imageAccess(true)
            .mixedMode(MixedMode.Compatible)
            .onControllerAttached(() => {
              this.controller.loadData(this.htmlDoc, 'text/html', 'utf-8');
            })
            // 同网页模式：用 onOverrideUrlLoading 而不是 onLoadIntercept。
            // 文章正文是 loadData 载入的本地 HTML，只有「点正文里的链接」才是导航行为，
            // 正是这个钩子的适用范围；初始 loadData 不会被它拦。
            .onOverrideUrlLoading((request) => {
              try {
                return this.handleLink(request.getRequestUrl());
              } catch (raw) {
                console.error('[RSS] onOverrideUrlLoading 异常，放行: ' + `${raw}`);
                return false;
              }
            })
            .onProgressChange((e) => {
              this.progress = e.newProgress;
            })
            .onErrorReceive(() => {
              // Web 引擎异常时退回纯文本，别让用户面对白屏
              this.useWeb = false;
            })
        }
        .width('100%')
        .layoutWeight(1)
      } else {
        Scroll() {
          Column() {
            Text(this.title)
              .width('100%')
              .fontSize(20)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
            if (this.pubDate.length > 0) {
              Text(this.pubDate)
                .width('100%')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .margin({ top: 6, bottom: 12 })
            }
            if (!this.useWeb || this.htmlDoc.length === 0) {
              Text(this.body)
                .width('100%')
                .fontSize(HMOS_FONT_BODY_L)
                .lineHeight(28)
                .fontColor(this.colors.onSurface)
                .textAlign(TextAlign.Start)
            }
          }
          .width('100%')
          .padding(HMOS_MARGIN_SIDE)
          .borderRadius(HMOS_RADIUS_CARD)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }
}
