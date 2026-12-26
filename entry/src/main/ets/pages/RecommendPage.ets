/**
 * 推荐页 —— 多书站首页聚合（QQ 读书 / 七猫 / 番茄 / 豆瓣）。
 *
 * 数据：MultiSourceRecommendViewModel 并发抓四站首页，每站每类取前 4 本，
 *       按类别聚合成一个首页（如「热门推荐」类里混排四站的书）。
 * 排版借鉴 QQ 读书首页：搜索提示条 + 分类 Tab + 书籍列表（封面 + 来源徽标）。
 * 点击任意书 → router.pushUrl('pages/SearchPage', { keyword: 书名 })，并发搜各书源。
 * 页脚标注各数据来源，版权归原作者及平台所有。
 */

import { router, SymbolGlyphModifier } from '@kit.ArkUI';
import { HdsNavigation, HdsNavigationTitleMode, ScrollEffectType, hdsMaterial } from '@kit.UIDesignKit';
import { MultiSourceRecommendViewModel } from '../viewmodel/MultiSourceRecommendViewModel';
import { BookItem, BookGroup } from '../core/qqrecommend/MultiSourceParser';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HIcon } from '../ui/HarmonyIcon';
import { BookCoverView } from '../ui/BookCoverView';
import {
  HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_M, HMOS_FONT_SUBTITLE_L, HMOS_FONT_TITLE_M,
  HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE, HMOS_NAV_FLOAT_RESERVED, HMOS_TITLE_BAR_HEIGHT,
  HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL, HMOS_TOUCH_TARGET_MIN
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/**
 * 沉浸顶栏试点开关：true = HdsNavigation 沉浸渐变顶栏，false = 普通 Navigation。
 * 照首页模式，只影响本页顶栏，正文卡片/列表不变；回滚改成 false。
 */
const USE_HDS_TOP_BAR: boolean = true;

const BOOK_COVER_WIDTH: number = 58;
const BOOK_COVER_HEIGHT: number = 78;
const HOT_CARD_WIDTH: number = 148;
const HOT_CARD_HEIGHT: number = 182;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Component
export struct RecommendPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) private winWidth: number = 360;
  @Prop isActive: boolean = false;

  /** HdsNavigation 顶栏所需导航栈（本页无子页跳转，仅作构造参数） */
  private navPathStack: NavPathStack = new NavPathStack();

  @State private vm: MultiSourceRecommendViewModel = new MultiSourceRecommendViewModel();
  @State private dataTick: number = 0;

  aboutToAppear(): void {
    this.loadData(false);
  }

  public refreshIfStale(): void {
    if (this.isActive && !this.vm.isFresh()) {
      this.loadData(false);
    }
  }

  private async loadData(force: boolean): Promise<void> {
    const ok: boolean = await this.vm.load(force);
    this.dataTick += 1; // VM 是普通 class，手动 tick 触发 UI 重算
    if (!ok && this.vm.error.length > 0 && !this.vm.hasCache()) {
      ToastHelper.short(this.vm.error);
    }
  }

  /** 带书名跳书源搜索页 */
  private searchBook(title: string): void {
    if (title.length === 0) {
      return;
    }
    router.pushUrl({
      url: 'pages/SearchPage',
      params: { 'keyword': title }
    }).catch((e: Error): void => {
      ToastHelper.short(`打开搜索失败：${e.message}`);
    });
  }

  build() {
    Stack() {
      if (USE_HDS_TOP_BAR) {
        // 照首页：HdsNavigation 全原生沉浸渐变顶栏。标题/菜单走原生接口，
        // 自定义 stackBuilder 会被标题栏命中层盖住点不动（真机实测）。
        HdsNavigation(this.navPathStack) {
          this.recommendBody()
        }
        .titleBar({
          style: {
            scrollEffectOpts: {
              enableScrollEffect: true,
              scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR,
              enableRefreshOffsetChange: true
            },
            systemMaterialEffect: {
              materialType: hdsMaterial.MaterialType.IMMERSIVE,
              materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
            },
            // 两态都固定标题/图标色，避免系统按背景亮度自动翻转
            originalStyle: {
              contentStyle: {
                titleStyle: {
                  mainTitleColor: this.colors.onSurface,
                  mainTitleShadowColor: SemanticColors.titleShadowHex(this.colors)
                },
                menuStyle: { iconColor: this.colors.onSurfaceVariant }
              }
            },
            scrollEffectStyle: {
              contentStyle: {
                titleStyle: {
                  mainTitleColor: this.colors.onSurface,
                  mainTitleShadowColor: SemanticColors.titleShadowHex(this.colors)
                },
                menuStyle: { iconColor: this.colors.onSurfaceVariant }
              }
            }
          },
          content: {
            title: { mainTitle: '推荐' },
            menu: {
              value: [
                {
                  content: {
                    // 原生 SymbolGlyph 不继承 menuStyle.iconColor，显式跟随主题
                    icon: new SymbolGlyphModifier($r('sys.symbol.arrow_clockwise'))
                      .fontColor([this.colors.onSurfaceVariant]),
                    label: '刷新推荐',
                    action: (): void => { this.loadData(true); }
                  }
                }
              ],
              maxCount: 1
            }
          }
        })
        .hideBackButton(true)
        .titleMode(HdsNavigationTitleMode.MINI)
        .mode(NavigationMode.Stack)
        .width('100%')
        .height('100%')
      } else {
        Navigation() {
          this.recommendBody()
        }
        .hideTitleBar(false)
        .title(this.navTitle, {
          systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
        })
        .menus(this.navMenus)
        .hideBackButton(true)
        .titleMode(NavigationTitleMode.Mini)
        .mode(NavigationMode.Stack)
        .navBarWidth('100%')
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 推荐页正文（HdsNavigation / 普通 Navigation 两条分支共用，保持一致） */
  @Builder
  recommendBody() {
    Column() {
      if (this.vm.loading && !this.vm.hasCache()) {
        this.loadingView()
      } else if (!this.vm.hasCache()) {
        this.emptyView()
      } else {
        Scroll() {
          Column() {
            this.searchHint()
            this.statusLine()
            this.hotSection()
            this.categoryTabs()
            this.bookList()
            this.sourceNote()
            Blank().height(80)
          }
          .width('100%')
          .padding({
            left: HMOS_MARGIN_SIDE,
            right: HMOS_MARGIN_SIDE,
            // HdsNavigation 标题栏覆盖式：让出标题栏高度，否则首行被压住；
            // 底部留胶囊高度，最后一项可滚到胶囊上方（内容仍铺满、胶囊浮其上）。
            top: USE_HDS_TOP_BAR ? HMOS_TITLE_BAR_HEIGHT + HMOS_GAP_CARD : HMOS_GAP_CARD,
            bottom: HMOS_NAV_FLOAT_RESERVED
          })
          .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
        }
        .layoutWeight(1)
        .width('100%')
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
  }

  @Builder
  navTitle() {
    // 图标 + 标题，并补左内边距与正文左缘对齐（详见 HomePage.navTitle 注释）
    Row({ space: 6 }) {
      HIcon({ name: 'star', iconSize: 22, color: this.colors.primary })
      Text('推荐')
        .fontSize(HMOS_FONT_TITLE_M)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
    }
    .height('100%')
    .padding({ left: 16 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Stack() {
        HIcon({ name: 'refresh', iconSize: 20, color: this.colors.onSurfaceVariant })
      }
      .width(36)
      .height(36)
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .alignContent(Alignment.Center)
      .accessibilityDescription('刷新推荐')
      .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => { this.loadData(true); })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  loadingView() {
    Column() {
      LoadingProgress()
        .width(40)
        .height(40)
        .color(this.colors.primary)
      Text('正在获取各书站推荐…')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ top: 12 })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'book', iconSize: 48, color: this.colors.onSurfaceVariant })
      Text(this.vm.error.length > 0 ? this.vm.error : '暂无推荐数据')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ top: 12 })
        .textAlign(TextAlign.Center)
      Button('重试')
        .margin({ top: 20 })
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick((): void => { this.loadData(true); })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  /**
   * 「搜索 + 右箭头」动作提示。
   * 旧写法把右箭头字符（U+203A）直接塞进搜索文案里当图标用：它是字形不是图标，
   * 字号字重跟随模板字体，深色与换肤后跟旁边的 HIcon 明显不是一套，
   * 也过不了图标一致性检查，所以拆成 Text + HIcon。
   */
  @Builder
  searchAffordance() {
    Row({ space: 2 }) {
      Text('搜索')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
      HIcon({ name: 'chevron_right', iconSize: 12, color: this.colors.primary })
    }
  }

  /** 搜索提示条 */
  @Builder
  searchHint() {
    Row() {
      HIcon({ name: 'search', iconSize: 18, color: this.colors.onSurfaceVariant })
      Text('搜索书名，全网书源找书')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ left: 8 })
      Blank()
      this.searchAffordance()
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainer)
    .onClick((): void => { router.pushUrl({ url: 'pages/SearchPage' }); })
    .accessibilityDescription('打开书源搜索')
  }

  /** 抓取状态：成功站点数 / 失败站点提示 */
  @Builder
  statusLine() {
    Row() {
      Text(`已加载 ${this.vm.okSourceCount()} 个书站 · ${this.vm.groups.length} 个分类`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
    }
    .width('100%')
    .margin({ top: 12 })
  }

  /** 热门推荐：QQ 读书风格横滑大图标卡片 */
  @Builder
  hotSection() {
    Column() {
      Row() {
        Text('为你推荐')
          .fontSize(HMOS_FONT_SUBTITLE_L)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
        Blank()
        Text('多书站 · 按热度')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')

      Scroll() {
        Row({ space: 12 }) {
          ForEach(this.hotBooks(), (b: BookItem, idx: number) => {
            this.hotCard(b, idx)
          }, (b: BookItem, idx: number) => `${b.source}-${b.title}-${idx}`)
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .margin({ top: 12 })
    }
    .width('100%')
    .margin({ top: HMOS_GAP_SECTION })
  }

  /** 热门书籍（从统一「热门推荐」类取前 8 本） */
  private hotBooks(): BookItem[] {
    for (let i = 0; i < this.vm.groups.length; i++) {
      if (this.vm.groups[i].category === '热门推荐') {
        return this.vm.groups[i].books.slice(0, 8);
      }
    }
    return [];
  }

  @Builder
  hotCard(b: BookItem, idx: number) {
    Column() {
      Stack() {
        BookCoverView({
          url: b.cover, title: b.title, colors: this.colors,
          coverWidth: HOT_CARD_WIDTH - 16, coverHeight: 118
        })
      }
      .width(HOT_CARD_WIDTH - 16)
      .height(118)

      Text(b.title)
        .fontSize(HMOS_FONT_BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 8 })
      Text(b.author.length > 0 ? (b.author + ' · ' + b.sourceName) : b.sourceName)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
        .width('100%')
        .margin({ top: 2 })
    }
    .width(HOT_CARD_WIDTH)
    .height(HOT_CARD_HEIGHT)
    .padding(8)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .stateStyles({ pressed: { opacity: 0.7 } })
    .onClick((): void => { this.searchBook(b.title); })
    .accessibilityDescription(`搜索《${b.title}》`)
  }

  /** 分类 Tab：横滑，当前类下划线 */
  @Builder
  categoryTabs() {
    Scroll() {
      Row() {
        ForEach(this.vm.groups, (g: BookGroup, idx: number) => {
          Column() {
            Text(g.category)
              .fontSize(HMOS_FONT_BODY_M)
              .fontWeight(this.vm.categoryIndex === idx ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.vm.categoryIndex === idx ? this.colors.primary : this.colors.onSurfaceVariant)
            if (this.vm.categoryIndex === idx) {
              Row()
                .width(20)
                .height(2)
                .backgroundColor(this.colors.primary)
                .margin({ top: 4 })
            }
          }
          .height(40)
          .justifyContent(FlexAlign.Center)
          .margin({ right: 16 })
          .stateStyles({ pressed: { opacity: 0.7 } })
          .onClick((): void => {
            this.vm.categoryIndex = idx;
            this.dataTick += 1;
          })
        }, (g: BookGroup, idx: number) => `${g.category}-${idx}`)
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .margin({ top: 8 })
  }

  /** 当前分类的书籍列表 */
  @Builder
  bookList() {
    Column() {
      ForEach(this.vm.currentBooks(), (b: BookItem, idx: number) => {
        this.bookRow(b, idx)
      }, (b: BookItem, idx: number) => `${b.source}-${b.title}-${idx}`)
    }
    .width('100%')
    .margin({ top: 12 })
  }

  @Builder
  bookRow(b: BookItem, idx: number) {
    Row() {
      Stack() {
        BookCoverView({
          url: b.cover, title: b.title, colors: this.colors,
          coverWidth: BOOK_COVER_WIDTH, coverHeight: BOOK_COVER_HEIGHT
        })
      }
      .width(BOOK_COVER_WIDTH)
      .height(BOOK_COVER_HEIGHT)

      Column() {
        Text(b.title)
          .fontSize(HMOS_FONT_BODY_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (b.author.length > 0) {
          Text(b.author)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .margin({ top: 4 })
        }
        Text(b.sourceName)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
          .margin({ top: 6 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 12 })

      this.searchAffordance()
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .margin({ bottom: 8 })
    .stateStyles({ pressed: { opacity: 0.7 } })
    .onClick((): void => { this.searchBook(b.title); })
    .accessibilityDescription(`搜索《${b.title}》`)
  }

  /** 数据来源标注（合规） */
  @Builder
  sourceNote() {
    Column() {
      Text('数据来源：QQ 读书 / 豆瓣读书 / 番茄小说 / 七猫免费小说')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
        .width('100%')
      Text('书名与封面仅用于检索展示，版权归原作者及平台所有')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
        .width('100%')
        .margin({ top: 4 })
    }
    .width('100%')
    .padding({ top: HMOS_GAP_SECTION, bottom: HMOS_GAP_SECTION })
  }
}
