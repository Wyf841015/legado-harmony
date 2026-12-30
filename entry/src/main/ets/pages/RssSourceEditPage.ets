/**
 * 订阅源编辑页（订阅源管理 → 点击某条 / 右上「+」新建）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/main/rss/RssSourceEditActivity.kt（路由 MainRouteRssSourceEdit）
 *
 * 字段取舍（诚实标注）：RssSource 共 45 个字段，本页覆盖**日常维护必需的 16 个**
 * （基本信息 5 / 发现与翻页 4 / 条目规则 5 / 正文规则 1 + 开关），
 * 其余（loginUi / jsLib / injectJs / webView 系等）属「写源」级字段，
 * 上游也是分标签页编辑，本工程后续再补；未覆盖字段会**原样保留**（不因编辑而丢）。
 *
 * 数据：RssViewModel ← RssSourceDao；参数 sourceUrl 为空表示新建。
 */
import { HIconButton, TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { HIcon } from '../ui/HarmonyIcon';
import { DropDownMenu, DropDownAction } from '../ui/DropDownMenu';
import { router } from '@kit.ArkUI';
import { ToastHelper } from '../ui/ToastHelper';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_L,
  HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { RssViewModel } from '../viewmodel/RssViewModel';
import { RssSource } from '../core/RssSource';
import { AppButton, APP_BTN_LG, APP_BTN_PRIMARY, APP_BTN_SM, APP_BTN_TEXT_SUBTLE, APP_BTN_TONAL } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 路由参数 */
class RssSourceEditParams {
  sourceUrl: string = '';
}

@Entry
@Component
struct RssSourceEditPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private rssEditMoreExpanded: boolean = false;
  @State private vm: RssViewModel = new RssViewModel(null);
  /** 是否新建（sourceUrl 为空） */
  @State private isNew: boolean = true;
  @State private loaded: boolean = false;

  /* 基本信息 */
  @State private fUrl: string = '';
  @State private fName: string = '';
  @State private fIcon: string = '';
  @State private fGroup: string = '';
  @State private fComment: string = '';
  @State private fEnabled: boolean = true;
  /**
   * 单网址源：点开时按网页打开，不做规则解析。
   *
   * 对齐上游 `singleUrl`。没有这个开关时，手动新建的网页地址永远是普通 RSS 源，
   * 点开会被当订阅源去解析 → 0 条，表现就是「打不开」。
   */
  @State private fSingleUrl: boolean = false;

  /* 发现与翻页 */
  @State private fSortUrl: string = '';
  @State private fSearchUrl: string = '';
  @State private fRuleArticles: string = '';
  @State private fRuleNextPage: string = '';

  /* 条目规则 */
  @State private fRuleTitle: string = '';
  @State private fRuleLink: string = '';
  @State private fRulePubDate: string = '';
  @State private fRuleDescription: string = '';
  @State private fRuleImage: string = '';

  /* 正文规则 */
  @State private fRuleContent: string = '';
  /** 编辑页分段：0 基本 / 1 发现 / 2 条目 / 3 正文 */
  @State private activeTab: number = 0;

  /** 原实体（保存时保留未在表单里出现的字段） */
  private original: RssSource = new RssSource();

  aboutToAppear(): void {
    const params = router.getParams() as RssSourceEditParams;
    const url: string = params !== undefined && params !== null && params.sourceUrl !== undefined
      ? params.sourceUrl
      : '';
    this.isNew = url.length === 0;
    RssViewModel.create().then((vm: RssViewModel) => {
      this.vm = vm;
      return vm.loadSources();
    }).then(() => {
      if (!this.isNew) {
        const found: RssSource | null = this.vm.findByUrl(url);
        if (found !== null) {
          this.fillFrom(found);
        } else {
          ToastHelper.short('订阅源不存在，已切换为新建');
          this.isNew = true;
        }
      }
      this.loaded = true;
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  /** 实体 → 表单（未覆盖的字段留在 original 里） */
  private fillFrom(s: RssSource): void {
    this.original = s;
    this.fUrl = s.sourceUrl;
    this.fName = s.sourceName;
    this.fIcon = s.sourceIcon;
    this.fGroup = s.sourceGroup;
    this.fComment = s.sourceComment;
    this.fEnabled = s.enabled;
    this.fSingleUrl = s.singleUrl;
    this.fSortUrl = s.sortUrl;
    this.fSearchUrl = s.searchUrl;
    this.fRuleArticles = s.ruleArticles;
    this.fRuleNextPage = s.ruleNextPage;
    this.fRuleTitle = s.ruleTitle;
    this.fRuleLink = s.ruleLink;
    this.fRulePubDate = s.rulePubDate;
    this.fRuleDescription = s.ruleDescription;
    this.fRuleImage = s.ruleImage;
    this.fRuleContent = s.ruleContent;
  }

  /** 表单 → 实体（在原实体上改，保留未覆盖字段） */
  private buildEntity(): RssSource {
    const s: RssSource = this.isNew ? this.vm.blankSource() : this.original;
    s.sourceUrl = this.fUrl.trim();
    s.sourceName = this.fName.trim();
    s.sourceIcon = this.fIcon.trim();
    s.sourceGroup = this.fGroup.trim();
    s.sourceComment = this.fComment.trim();
    s.enabled = this.fEnabled;
    s.singleUrl = this.fSingleUrl;
    s.sortUrl = this.fSortUrl.trim();
    s.searchUrl = this.fSearchUrl.trim();
    s.ruleArticles = this.fRuleArticles.trim();
    s.ruleNextPage = this.fRuleNextPage.trim();
    s.ruleTitle = this.fRuleTitle.trim();
    s.ruleLink = this.fRuleLink.trim();
    s.rulePubDate = this.fRulePubDate.trim();
    s.ruleDescription = this.fRuleDescription.trim();
    s.ruleImage = this.fRuleImage.trim();
    s.ruleContent = this.fRuleContent.trim();
    // 新建时只填网页地址、没配任何文章解析规则 → 自动存成单网址源，
    // 否则点开必然进空的文章列表（用户表现就是「添加了但打不开」）。
    if (this.isNew && !s.singleUrl && s.ruleArticles.length === 0
      && s.startHtml.length === 0 && s.sortUrl.length === 0) {
      s.singleUrl = true;
      s.sortUrl = '首页::' + s.sourceUrl;
      this.fSingleUrl = true;
    }
    return s;
  }

  private save(): void {
    const url: string = this.fUrl.trim();
    if (url.length === 0) {
      ToastHelper.short('订阅源地址不能为空');
      return;
    }
    if (!url.toLowerCase().startsWith('http://') && !url.toLowerCase().startsWith('https://')) {
      ToastHelper.short('订阅源地址必须以 http:// 或 https:// 开头');
      return;
    }
    this.vm.saveSource(this.buildEntity()).then((ok: boolean) => {
      ToastHelper.short(this.vm.lastMessage);
      if (ok) {
        router.back();
      }
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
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
        this.tabChips()

        Scroll() {
          Column() {
            if (this.activeTab === 0) { this.basicCard() }
            if (this.activeTab === 1) { this.discoverCard() }
            if (this.activeTab === 2) { this.itemRuleCard() }
            if (this.activeTab === 3) { this.contentRuleCard() }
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
    .title(this.isNew ? '新建订阅源' : '编辑订阅源', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }

  @Builder
  tabChips() {
    Row() {
      ForEach(['基本', '发现', '条目', '正文'], (label: string, index: number) => {
        AppButton({
          label: label,
          colors: this.colors,
          variant: (index === this.activeTab ? APP_BTN_TONAL : APP_BTN_TEXT_SUBTLE),
          sizeTier: APP_BTN_SM,
          fill: true,
          onTap: (): void => {
            this.activeTab = index;
          }
        })
      })
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 6 })
  }

  /**
   * 标题栏右侧内容（原自绘顶栏的右侧操作）。
   *
   * 自绘顶栏拿不到系统返回手势与标题动效，且 `.systemMaterial()` 挂在普通 Row 上
   * 不生效（`Material inactive: out of scope`）；改由 Navigation 标题栏承载。
   */
  @Builder
  navMenus() {
    Row({ space: 4 }) {
      DropDownMenu({
        actions: [
          { id: 'debug', title: '调试此源', action: (): void => {
            router.pushUrl({
              url: 'pages/SourceDebugPage', params: { type: 'rss', sourceUrl: this.fUrl }
            }).catch((): void => {});
          } },
          { id: 'login', title: '登录', action: (): void => {
            router.pushUrl({
              url: 'pages/SourceLoginPage', params: { type: 'rss', sourceKey: this.fUrl }
            }).catch((): void => {});
          } }
        ] as DropDownAction[],
        expanded: $rssEditMoreExpanded,
        colors: this.colors,
      }) {
        HIconButton({
          menuTrigger: true,
          name: 'more',
          iconColor: this.colors.onSurface,
          description: '更多操作'
        })
      }
      HIconButton({
        name: 'check',
        iconColor: this.colors.primary,
        description: '保存',
        onTap: (): void => {
          this.save();
        }
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /* ─────────── 基本信息 ─────────── */

  @Builder
  basicCard() {
    Column() {
      this.cardTitle('基本信息')
      this.field('订阅源地址', this.fUrl, 'https://example.com/feed', this.isNew, (v: string): void => {
        this.fUrl = v;
      })
      this.field('名称', this.fName, '例如：某某资讯', true, (v: string): void => {
        this.fName = v;
      })
      this.field('图标地址（可空）', this.fIcon, 'https://.../icon.png', true, (v: string): void => {
        this.fIcon = v;
      })
      this.field('分组（可空）', this.fGroup, '例如：科技,资讯', true, (v: string): void => {
        this.fGroup = v;
      })
      this.field('注释（可空）', this.fComment, '', true, (v: string): void => {
        this.fComment = v;
      })
      Row() {
        Text('启用')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.fEnabled })
          .selectedColor(switchSelectedColor(this.colors))
          .switchPointColor(switchPointColor(this.colors))
          .switchStyle(switchStyleFor(this.colors))
          .onChange((v: boolean): void => {
            this.fEnabled = v;
          })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      Row() {
        Column() {
          Text('单网址源')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
          Text('开启后点开这个源会直接当网页打开，不解析文章列表')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.fSingleUrl })
          .selectedColor(switchSelectedColor(this.colors))
          .switchPointColor(switchPointColor(this.colors))
          .switchStyle(switchStyleFor(this.colors))
          .onChange((v: boolean): void => {
            this.fSingleUrl = v;
          })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 发现与翻页 ─────────── */

  @Builder
  discoverCard() {
    Column() {
      this.cardTitle('发现与翻页')
      this.field('分类地址（可空）', this.fSortUrl, '多分类源的分类列表页', true, (v: string): void => {
        this.fSortUrl = v;
      })
      this.field('搜索地址（可空）', this.fSearchUrl, '含 {{key}} 占位', true, (v: string): void => {
        this.fSearchUrl = v;
      })
      this.field('列表规则', this.fRuleArticles, '提取文章列表的规则', true, (v: string): void => {
        this.fRuleArticles = v;
      })
      this.field('下一页规则（可空）', this.fRuleNextPage, '翻页规则', true, (v: string): void => {
        this.fRuleNextPage = v;
      })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 条目规则 ─────────── */

  @Builder
  itemRuleCard() {
    Column() {
      this.cardTitle('条目规则')
      this.field('标题', this.fRuleTitle, '', true, (v: string): void => {
        this.fRuleTitle = v;
      })
      this.field('链接', this.fRuleLink, '', true, (v: string): void => {
        this.fRuleLink = v;
      })
      this.field('发布时间（可空）', this.fRulePubDate, '', true, (v: string): void => {
        this.fRulePubDate = v;
      })
      this.field('描述（可空）', this.fRuleDescription, '', true, (v: string): void => {
        this.fRuleDescription = v;
      })
      this.field('封面图（可空）', this.fRuleImage, '', true, (v: string): void => {
        this.fRuleImage = v;
      })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 正文规则 ─────────── */

  @Builder
  contentRuleCard() {
    Column() {
      this.cardTitle('正文规则')
      this.field('正文', this.fRuleContent, '提取文章正文的规则', true, (v: string): void => {
        this.fRuleContent = v;
      })
      Text('提示：规则语法与 legado 一致（CSS 选择器 / XPath / @js 正则）。'
        + '登录、WebView、注入脚本等写源级字段暂未在此页开放，保存时会原样保留。')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 8 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 片段 ─────────── */

  @Builder
  cardTitle(text: string) {
    Text(text)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(this.colors.primary)
      .width('100%')
      .margin({ bottom: 10 })
  }

  @Builder
  field(label: string, value: string, placeholder: string, editable: boolean, onChange: (v: string) => void) {
    Column() {
      Row() {
        Text(label)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
        if (!editable) {
          Text('（主键，不可改）')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.tertiary)
        }
      }
      .width('100%')
      .margin({ bottom: 4 })
      TextInput({ text: value, placeholder: placeholder })
        .enabled(editable)
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(editable ? this.colors.onSurface : this.colors.onSurfaceVariant)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .width('100%')
        .onChange(onChange)
    }
    .width('100%')
    .margin({ bottom: 10 })
  }
}
