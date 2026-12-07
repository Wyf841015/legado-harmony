/**
 * 规则调试（书源调试 / 订阅源调试）。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3）：
 *   一个页面对齐上游 2 个路由：
 *     ui/book/source/debug/BookSourceDebugScreen.kt（MainRouteBookSourceDebug）
 *     ui/rss/source/debug/RssSourceDebugScreen.kt （MainRouteRssSourceDebug）
 *   两者同构（选源 → 输关键词/URL → 跑规则 → 看每步结果），所以用「一页两 tab」。
 *
 * 与上游的差异（诚实标注）：
 *   上游是「把调试器挂进真实搜索流程，实时捕获事件」；本工程是**分步回放**：
 *   URL 求值 / HTTP 请求 / 每条规则求值，三步各自给结果与耗时。
 *   理由与好处写在 viewmodel/SourceDebugViewModel.ets 头部 —— 核心是
 *   「真实流程里某条规则返回空只会表现成『没搜到书』」，分步回放能直接看出是哪条断了。
 *
 * 未覆盖（如实标注）：
 *   · 不能在调试器里下断点/单步执行 @js 脚本（需要 JS 引擎与调试协议对接）
 *   · 不覆盖详情页/目录页/正文页规则（那是 BookInfo/Reader 侧的事）
 *   这两项都写进页面底部说明，不装作支持。
 */
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { HiddenWebViewHost } from '../components/HiddenWebViewHost';
import { DbProvider } from '../data/db/DbProvider';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { RssSourceDao } from '../data/dao/RssSourceDao';
import { BookSource } from '../core/BookSource';
import { RssSource } from '../core/RssSource';
import {
  SourceDebugViewModel, DebugReport, DebugStep, RuleOutcome
} from '../viewmodel/SourceDebugViewModel';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG, HMOS_RADIUS_SMALL,
  HMOS_DIALOG_MAX_WIDTH
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;
/** 原始 HTML 展示上限（超长截断，避免一屏卡死） */
const RAW_PREVIEW_LIMIT: number = 4000;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 调试页参数：从书源管理/订阅源管理跳进来时带上 type；编辑页「调试此书源」额外带 sourceUrl 用于预选 */
class DebugParams {
  type: string = 'book';
  sourceUrl: string = '';
}

/** 选源列表项 */
class SourcePick {
  name: string = '';
  url: string = '';

  constructor(name: string, url: string) {
    this.name = name;
    this.url = url;
  }
}

@Entry
@Component
struct SourceDebugPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  /** 'book' | 'rss' */
  @State private activeTab: string = 'book';
  @State private picks: SourcePick[] = [];
  @State private selectedIndex: number = -1;
  @State private showPicker: boolean = false;
  @State private keyword: string = '';
  @State private manualUrl: string = '';

  @State private running: boolean = false;
  @State private report: DebugReport = new DebugReport();
  @State private hasRun: boolean = false;
  @State private showRaw: boolean = false;

  private bookSources: BookSource[] = [];
  private rssSources: RssSource[] = [];
  private bookDao: BookSourceDao | null = null;
  private rssDao: RssSourceDao | null = null;
  /** 编辑页「调试此书源」传入的目标源 URL，用于加载后自动预选 */
  private targetSourceUrl: string = '';

  /** 首次显示紧跟 aboutToAppear，跳过一次，避免开页查两遍库 */
  private firstShowHandled: boolean = false;

  /**
   * 从子页返回时刷新。本页是 @Entry 页面，这个钩子由框架调用;
   * 缺了它就是「在子页改完数据，返回看到的还是旧列表」。
   * 这里调用的方法与 aboutToAppear 里是同一个，行为一致。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.loadSources();
  }

  aboutToAppear(): void {
    const params = router.getParams() as DebugParams;
    if (params !== undefined && params !== null) {
      if (params.type !== undefined && params.type.length > 0) {
        this.activeTab = params.type;
      }
      if (params.sourceUrl !== undefined && params.sourceUrl.length > 0) {
        this.targetSourceUrl = params.sourceUrl;
      }
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.bookDao = new BookSourceDao(store);
      this.rssDao = new RssSourceDao(store);
      return this.loadSources();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async loadSources(): Promise<void> {
    try {
      if (this.bookDao !== null) {
        this.bookSources = await this.bookDao.all();
      }
      if (this.rssDao !== null) {
        this.rssSources = await this.rssDao.allSources();
      }
      this.rebuildPicks();
    } catch (raw) {
      ToastHelper.short(`加载失败：${raw instanceof Error ? raw.message : String(raw)}`);
    }
  }

  private rebuildPicks(): void {
    const out: SourcePick[] = [];
    if (this.activeTab === 'book') {
      for (let i = 0; i < this.bookSources.length; i++) {
        const s: BookSource = this.bookSources[i];
        out.push(new SourcePick(
          s.bookSourceName.length > 0 ? s.bookSourceName : '(未命名书源)', s.bookSourceUrl));
      }
    } else {
      for (let i = 0; i < this.rssSources.length; i++) {
        const s: RssSource = this.rssSources[i];
        out.push(new SourcePick(
          s.sourceName.length > 0 ? s.sourceName : '(未命名订阅源)', s.sourceUrl));
      }
    }
    this.picks = out;
    this.selectedIndex = out.length > 0 ? 0 : -1;
    // 编辑页带 sourceUrl 进来时自动预选该源（若不在当前 Tab 列表里则保持默认）
    if (this.targetSourceUrl.length > 0) {
      for (let i = 0; i < out.length; i++) {
        if (out[i].url === this.targetSourceUrl) {
          this.selectedIndex = i;
          break;
        }
      }
    }
  }

  private switchTab(t: string): void {
    if (this.activeTab === t) {
      return;
    }
    this.activeTab = t;
    this.report = new DebugReport();
    this.hasRun = false;
    this.showRaw = false;
    this.rebuildPicks();
  }

  private currentName(): string {
    if (this.selectedIndex < 0 || this.selectedIndex >= this.picks.length) {
      return '未选择';
    }
    return this.picks[this.selectedIndex].name;
  }

  private async runDebug(): Promise<void> {
    if (this.running) {
      return;
    }
    if (this.activeTab === 'book') {
      if (this.selectedIndex < 0 || this.selectedIndex >= this.bookSources.length) {
        ToastHelper.short('请先选择一个书源');
        return;
      }
      if (this.keyword.trim().length === 0) {
        ToastHelper.short('请输入搜索关键词');
        return;
      }
      this.running = true;
      this.hasRun = false;
      try {
        this.report = await SourceDebugViewModel.debugBookSource(
          this.bookSources[this.selectedIndex], this.keyword);
      } catch (raw) {
        ToastHelper.short(`调试失败：${raw instanceof Error ? raw.message : String(raw)}`);
      } finally {
        this.running = false;
        this.hasRun = true;
      }
      return;
    }

    if (this.selectedIndex < 0 || this.selectedIndex >= this.rssSources.length) {
      ToastHelper.short('请先选择一个订阅源');
      return;
    }
    this.running = true;
    this.hasRun = false;
    try {
      this.report = await SourceDebugViewModel.debugRssSource(
        this.rssSources[this.selectedIndex], this.manualUrl);
    } catch (raw) {
      ToastHelper.short(`调试失败：${raw instanceof Error ? raw.message : String(raw)}`);
    } finally {
      this.running = false;
      this.hasRun = true;
    }
  }

  /** Md3ColorScheme 的颜色字段是 number，这里也返回 number
   *  （不用 ResourceColor：它是 ArkUI 全局类型，项目的语法检查环境不认识） */
  private okColor(ok: boolean): number {
    return ok ? this.colors.primary : this.colors.error;
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.showPicker) {
      this.showPicker = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Navigation() {
        Column() {
          this.tabBar()

          Scroll() {
            Column() {
              this.inputCard()

              if (this.running) {
                Column() {
                  LoadingProgress().width(36).height(36).color(this.colors.primary)
                  Text('正在跑规则…')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .margin({ top: 8 })
                }
                .width('100%')
                .padding({ top: 32, bottom: 32 })
                .alignItems(HorizontalAlign.Center)
              } else if (this.hasRun) {
                if (this.report.fatal.length > 0) {
                  this.fatalCard()
                }
                if (this.report.steps.length > 0) {
                  this.stepsCard()
                }
                if (this.report.outcomes.length > 0) {
                  this.outcomesCard()
                }
                if (this.report.warnings.length > 0) {
                  this.warningsCard()
                }
                if (this.report.rawBody.length > 0) {
                  this.rawCard()
                }
              }

              this.noteCard()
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
      .title('规则调试', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showPicker) {
        this.pickerOverlay()
      }
      // 书源规则里可能带 java.webView 族：调试页要真跑一次后台 WebView，
      // 否则「搜索里正常、调试里报错」，反而让人以为书源坏了
      HiddenWebViewHost()
    }
    .width('100%')
    .height('100%')
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Text('开始')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.running ? this.colors.onSurfaceVariant : this.colors.onPrimary)
        .height(30)
        .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .padding({ left: 16, right: 16 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.running ? this.colors.surfaceContainerHigh : this.colors.primary)
        .onClick((): void => {
          this.runDebug().catch((e: Error) => {
            ToastHelper.short(`调试失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  tabBar() {
    Row() {
      ForEach(['book', 'rss'], (t: string) => {
        Column() {
          Text(t === 'book' ? '书源调试' : '订阅源调试')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.activeTab === t ? this.colors.primary : this.colors.onSurfaceVariant)
            .height(32)
          Divider()
            .strokeWidth(2)
            .color(this.activeTab === t ? this.colors.primary : Color.Transparent)
            .width(36)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)
        .responseRegion({ x: 0, y: -5, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .onClick((): void => {
          this.switchTab(t);
        })
        .hoverEffect(HoverEffect.Highlight)
      }, (t: string) => t)
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 4 })
    .backgroundColor(this.colors.surface)
  }

  /* ─────────── 输入区 ─────────── */

  @Builder
  inputCard() {
    Column() {
      Row() {
        Text('目标源')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
        Text(`${this.picks.length} 个`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      Row() {
        Text(this.currentName())
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.selectedIndex >= 0 ? this.colors.onSurface : this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        HIcon({ name: 'chevron_down', iconSize: 12, color: this.colors.onSurfaceVariant })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .padding({ left: 12, right: 12 })
      .margin({ top: 4, bottom: 10 })
      .borderRadius(HMOS_RADIUS_BUTTON)
      .backgroundColor(this.colors.surfaceContainer)
      .alignItems(VerticalAlign.Center)
      .accessibilityDescription('展开')
      .onClick((): void => {
        if (this.picks.length === 0) {
          ToastHelper.short(this.activeTab === 'book' ? '还没有导入书源' : '还没有订阅源');
          return;
        }
        this.showPicker = true;
      })
      .hoverEffect(HoverEffect.Highlight)

      if (this.activeTab === 'book') {
        TextInput({ text: this.keyword, placeholder: '搜索关键词，如：剑来' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .placeholderColor(this.colors.onSurfaceVariant)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .onChange((v: string): void => {
            this.keyword = v;
          })
      } else {
        TextInput({ text: this.manualUrl, placeholder: '入口 URL（留空则用订阅源的分类地址）' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .placeholderColor(this.colors.onSurfaceVariant)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .onChange((v: string): void => {
            this.manualUrl = v;
          })
      }

      Text('调试会真实发起一次网络请求，不修改任何数据。')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 8 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 致命错误 ─────────── */

  @Builder
  fatalCard() {
    Column() {
      Row() {
        HIcon({ name: 'exclamationmark_triangle', iconSize: 16, color: this.colors.error })
          .margin({ right: 6 })
        Text('调试中止')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.error)
      }
      .width('100%')
      Text(this.report.fatal)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .width('100%')
        .margin({ top: 6 })
        .lineHeight(19)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.08))
    .border({ width: 1, color: Md3ColorScheme.withAlpha(this.colors.error, 0.25) })
  }

  /* ─────────── 步骤 ─────────── */

  @Builder
  stepsCard() {
    Column() {
      Row() {
        Text('执行步骤')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .layoutWeight(1)
        Text(`共 ${this.report.totalMs()}ms`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      .margin({ bottom: 8 })

      ForEach(this.report.steps, (s: DebugStep, idx: number) => {
        Column() {
          Row() {
            Text(s.ok ? '\u2713' : '\u2715')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.okColor(s.ok))
              .width(18)
            Text(s.title)
              .fontSize(HMOS_FONT_BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
              .layoutWeight(1)
            Text(`${s.elapsedMs}ms`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Text(s.summary)
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.okColor(s.ok))
            .width('100%')
            .margin({ top: 4, left: 18 })
            .lineHeight(18)
          if (s.detail.length > 0) {
            Text(s.detail)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ top: 2, left: 18 })
              .lineHeight(17)
          }
        }
        .width('100%')
        .padding({ top: 6, bottom: 6 })
        .alignItems(HorizontalAlign.Start)
        if (idx < this.report.steps.length - 1) {
          Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.06)).margin({ left: 18 })
        }
      }, (s: DebugStep, idx: number) => `${idx}|${s.title}`)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 规则结果 ─────────── */

  @Builder
  outcomesCard() {
    Column() {
      Row() {
        Text('规则结果')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .layoutWeight(1)
        Text(`${this.report.filledCount()} / ${this.report.outcomes.length} 取到值`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.report.filledCount() > 1 ? this.colors.primary : this.colors.error)
      }
      .width('100%')
      .margin({ bottom: 4 })
      Text('空结果 ≠ 规则报错：能跑但没取到东西，通常是选择器写错或页面结构变了')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 8 })
        .lineHeight(17)

      ForEach(this.report.outcomes, (o: RuleOutcome, idx: number) => {
        Column() {
          Row() {
            Text(o.fieldName)
              .fontSize(HMOS_FONT_BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
              .layoutWeight(1)
            if (!o.ok) {
              Text('规则报错')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.error)
                .height(18)
                .padding({ left: 4, right: 4 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.12))
            } else if (o.isEmpty()) {
              Text('空结果')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.tertiary)
                .height(18)
                .padding({ left: 4, right: 4 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.tertiary, 0.12))
            } else {
              Text('OK')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.primary)
                .height(18)
                .padding({ left: 4, right: 4 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
            }
          }
          .width('100%')
          Text(o.rule.length > 0 ? o.rule : '(未配置)')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 2 })
          if (!o.ok && o.error.length > 0) {
            Text(o.error)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.error)
              .width('100%')
              .margin({ top: 4 })
          } else if (o.value.length > 0) {
            Text(o.value)
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.colors.onSurface)
              .width('100%')
              .margin({ top: 4 })
              .padding(6)
              .borderRadius(HMOS_RADIUS_SMALL)
              .backgroundColor(this.colors.surfaceContainer)
              .lineHeight(18)
          }
        }
        .width('100%')
        .padding({ top: 8, bottom: 8 })
        .alignItems(HorizontalAlign.Start)
        if (idx < this.report.outcomes.length - 1) {
          Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.06))
        }
      }, (o: RuleOutcome, idx: number) => `${idx}|${o.fieldName}`)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 警告 ─────────── */

  @Builder
  warningsCard() {
    Column() {
      Text(`解析警告（${this.report.warnings.length}）`)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 6 })
      ForEach(this.report.warnings, (w: string, idx: number) => {
        Text(`· ${w}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ bottom: 4 })
          .lineHeight(17)
      }, (w: string, idx: number) => `${idx}|${w.substring(0, 20)}`)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 原始响应 ─────────── */

  @Builder
  rawCard() {
    Column() {
      Row() {
        Text('原始响应')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .layoutWeight(1)
        Text(this.showRaw ? '收起' : '展开')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      if (this.showRaw) {
        Text(this.report.rawBody.length > RAW_PREVIEW_LIMIT
          ? `${this.report.rawBody.substring(0, RAW_PREVIEW_LIMIT)}\n\n…（共 ${this.report.rawBody.length} 字符，已截断）`
          : this.report.rawBody)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 6 })
          .padding(8)
          .borderRadius(HMOS_RADIUS_SMALL)
          .backgroundColor(this.colors.surfaceContainer)
      } else {
        Text(`${this.report.rawBody.length} 字符`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 2 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .onClick((): void => {
      this.showRaw = !this.showRaw;
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  noteCard() {
    Column() {
      Text('说明与边界')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 4 })
      Text('· 调试是「分步回放」：URL 求值 → HTTP 请求 → 逐条规则求值，每步独立给结果\n'
        + '· 字段规则按「列表规则@字段规则」组合求值，与真实搜索同口径\n'
        + '· 订阅源的「正文」规则在详情页上下文，这里用列表页 HTML 求值，仅供参考\n'
        + '· 不支持：断点/单步执行 @js 脚本、详情页与目录页规则调试')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(17)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 选源弹窗 ─────────── */

  @Builder
  pickerOverlay() {
    Column() {
      Column() {
        Text(this.activeTab === 'book' ? '选择书源' : '选择订阅源')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 10 })
        Scroll() {
          Column() {
            ForEach(this.picks, (p: SourcePick, idx: number) => {
              Row() {
                Column() {
                  Text(p.name)
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(idx === this.selectedIndex ? this.colors.primary : this.colors.onSurface)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Text(p.url)
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                if (idx === this.selectedIndex) {
                  Stack() {
                      HIcon({ name: 'check', iconSize: 20,
                        color: this.colors.primary })
                    }
                    .animation({ duration: 150, curve: Curve.FastOutSlowIn })
                }
              }
              .width('100%')
              .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
              .alignItems(VerticalAlign.Center)
              .accessibilityDescription('确认')
              .onClick((): void => {
                this.selectedIndex = idx;
                this.showPicker = false;
                this.report = new DebugReport();
                this.hasRun = false;
              })
              .hoverEffect(HoverEffect.Highlight)
              if (idx < this.picks.length - 1) {
                Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.06))
              }
            }, (p: SourcePick, idx: number) => `${idx}|${p.url}`)
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 360 })
        .scrollBar(BarState.Auto)

        Text('关闭')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.primary)
          .height(HMOS_TOUCH_TARGET_MIN)
          .width('100%')
          .textAlign(TextAlign.Center)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
          .margin({ top: 10 })
          .onClick((): void => {
            this.showPicker = false;
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('90%')
      .constraintSize({ maxWidth: HMOS_DIALOG_MAX_WIDTH })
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
