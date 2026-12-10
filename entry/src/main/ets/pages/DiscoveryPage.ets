/**
 * 发现页。
 *
 * **逐项对照** legado-with-MD3 上游（本地参考 /vol2/1000/legado-ref）：
 *   app/src/main/java/io/legado/app/ui/main/explore/ExploreScreen.kt（525 行）
 *   · 标题 = R.string.discovery（发现）
 *   · 副标题 = state.selectedGroup.ifEmpty { R.string.all }（全部）
 *   · 搜索框占位 = R.string.search（搜索）
 *   · 分组条：R.string.all（全部）+ 各发现分组
 *   · 源列表可展开（ExploreSourceHeader：展开/折叠/加载中）
 *   · 空状态 = R.string.explore_empty（当前没有发现源！）
 *   · 长按菜单 = 置顶/编辑/搜索/登录/刷新/删除
 *
 * 分类解析边界（与 viewmodel/ExploreViewModel.ets 一致）：
 *   静态 JSON 形态的 exploreUrl → 直接列出分类；
 *   @js / js: / 非 JSON → 明确标注「需 JS 引擎解析」，不假装有分类。
 *
 * HarmonyOS 7 规范落地：左右边缘 16vp、区块间距 24vp、卡片圆角 16vp、触控 ≥44vp、
 * 顶部标题栏沉浸光感 ULTRA_THIN、底部页签 THIN。
 */
import { router, SymbolGlyphModifier, uiMaterial } from '@kit.ArkUI';
import { HdsNavigation, HdsNavigationTitleMode, ScrollEffectType, hdsMaterial } from '@kit.UIDesignKit';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_TITLE_M, HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE,
  HMOS_NAV_FLOAT_RESERVED, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL,
  HMOS_RADIUS_SHEET, HMOS_RADIUS_SMALL, HMOS_RADIUS_TAG,
  HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';
import {
  ExploreViewModel, ExploreSourceRow, ExploreKindRow, ExploreGroupOption,
  ExploreKindStatus, EXPLORE_GROUP_ALL
} from '../viewmodel/ExploreViewModel';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 沉浸顶栏试点开关：true = HdsNavigation 沉浸渐变顶栏，false = 普通 Navigation */
const USE_HDS_TOP_BAR: boolean = true;
/** 分组条高度（groupBar：top/bottom padding 8 + 文本 32），用于标题栏内 bottomBuilder 让位 */
const DISCOVERY_TAB_BAR_H: number = 48;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Component
export struct DiscoveryPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  /** HdsNavigation 顶栏所需导航栈（本页无子页跳转，仅作构造参数） */
  private navPathStack: NavPathStack = new NavPathStack();

  @State private vm: ExploreViewModel = new ExploreViewModel(null);
  /** 搜索框是否展开 */
  @State private showSearch: boolean = false;
  /** 搜索关键字（按书源名/分组本地过滤） */
  @State private keyword: string = '';
  /** 长按菜单目标 */
  @State private menuUrl: string = '';
  @State private menuName: string = '';
  @State private menuHasLogin: boolean = false;
  /** 删除二次确认目标 */
  @State private deleteUrl: string = '';
  @State private deleteName: string = '';

  /* ── 数据刷新：Tab 内页面拿不到 onPageShow 生命周期，靠数据总线驱动 ──
   *
   * 本页是 @Component，冻结在 MainTabsPage 的 TabContent 里：
   *   · aboutToAppear 只在首次创建时跑一次
   *   · 自己写的 onPageShow **框架永远不会调用**（那是 @Entry 页面才有的）
   *   · 切 Tab 时组件不重建，什么生命周期都不触发
   * 所以「重新可见」只能由 MainTabsPage 广播、这里订阅。
   */
  @Prop isActive: boolean = false;
  @StorageLink('dcb:tabRevisible') @Watch('onTabRevisible') private tabRevisibleVer: number = 0;
  /** 首次进入时 MainTabsPage 也会广播一次，那时本页 aboutToAppear 刚跑完，跳过 */
  private firstTabRevisible: boolean = true;

  private onTabRevisible(): void {
    if (this.firstTabRevisible) {
      this.firstTabRevisible = false;
      return;
    }
    if (this.isActive) {
      this.showAgain();
    }
  }

  /** 「重新可见」时要做的事（原来写在 onPageShow 里，但那个钩子对 @Component 无效） */
  private showAgain(): void {
    this.onPageShow();
  }

  aboutToAppear(): void {
    this.boot();
  }

  onPageShow(): void {
    if (this.vm.loadedOnce) {
      this.vm.refresh().catch((e: Error) => {
        ToastHelper.short(`刷新失败：${e.message}`);
      });
    }
  }

  private boot(): void {
    ExploreViewModel.create().then(async (vm: ExploreViewModel) => {
      this.vm = vm;
      // 先读置顶列表，再查源：排序时要用到 pinnedRank
      await vm.loadPinned(getContext(this));
      return vm.loadSources();
    }).catch((e: Error) => {
      ToastHelper.short(`发现源加载失败：${e.message}`);
    });
  }

  /** 顶部「切换分组」：在 全部 → 各分组 之间循环 */
  private cycleGroup(): void {
    const opts: ExploreGroupOption[] = this.vm.groupOptions;
    if (opts.length <= 1) {
      ToastHelper.short('只有「全部」一个分组');
      return;
    }
    let idx: number = 0;
    for (let i = 0; i < opts.length; i++) {
      if (opts[i].group === this.vm.groupFilter) {
        idx = i;
        break;
      }
    }
    const next: ExploreGroupOption = opts[(idx + 1) % opts.length];
    this.vm.setGroup(next.group);
    ToastHelper.short(`分组：${next.label}`);
  }

  build() {
    Stack() {
      if (USE_HDS_TOP_BAR) {
        // 照首页/推荐页：HdsNavigation 全原生沉浸渐变顶栏。
        // 自定义 stackBuilder 会被标题栏命中层盖住点不动（真机实测），标题/菜单走原生接口。
        HdsNavigation(this.navPathStack) {
          this.discoveryBody()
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
            originalStyle: {
              contentStyle: {
                titleStyle: {
                  mainTitleColor: this.colors.onSurface,
                  mainTitleShadowColor: '#99000000'
                },
                menuStyle: { iconColor: this.colors.onSurfaceVariant }
              }
            },
            scrollEffectStyle: {
              contentStyle: {
                titleStyle: {
                  mainTitleColor: this.colors.onSurface,
                  mainTitleShadowColor: '#99000000'
                },
                menuStyle: { iconColor: this.colors.onSurfaceVariant }
              }
            }
          },
          content: {
            // 分组条移进标题栏底部自定义区：只有标题栏作用域内 .systemMaterial 才生效，
            // 和书架页一样让分组条与顶部标题共用 HDS 沉浸材质（质感一致）。
            bottomBuilder: { builder: (): void => { this.discoveryTabsInTitleBar(); } },
            title: { mainTitle: '发现', subTitle: this.vm.groupLabel() },
            menu: {
              value: [
                {
                  content: {
                    // 原生 SymbolGlyph 不继承 menuStyle.iconColor，显式跟随主题
                    icon: new SymbolGlyphModifier($r('sys.symbol.magnifyingglass'))
                      .fontColor([this.colors.onSurfaceVariant]),
                    label: '搜索',
                    action: (): void => { this.toggleSearch(); }
                  }
                },
                {
                  content: {
                    icon: new SymbolGlyphModifier($r('sys.symbol.swap'))
                      .fontColor([this.colors.onSurfaceVariant]),
                    label: '切换分组',
                    action: (): void => { this.cycleGroup(); }
                  }
                },
                {
                  content: {
                    icon: new SymbolGlyphModifier($r('sys.symbol.arrow_clockwise'))
                      .fontColor([this.colors.onSurfaceVariant]),
                    label: '刷新',
                    action: (): void => { this.refreshSources(); }
                  }
                }
              ],
              maxCount: 3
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
          this.discoveryBody()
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

      if (this.deleteUrl.length > 0) {
        this.deleteConfirmOverlay()
      } else if (this.menuUrl.length > 0) {
        this.itemMenuOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 搜索按钮：切换搜索框展开；收起时清空关键字（原 navMenus 逻辑，HdsNavigation 菜单复用） */
  private toggleSearch(): void {
    this.showSearch = !this.showSearch;
    if (!this.showSearch) {
      this.keyword = '';
      this.vm.setKeyword('');
    }
  }

  /** 刷新发现源（HdsNavigation 菜单复用） */
  private refreshSources(): void {
    this.vm.refresh().catch((e: Error) => {
      ToastHelper.short(`刷新失败：${e.message}`);
    });
  }

  /** 发现页正文（HdsNavigation / 普通 Navigation 两条分支共用） */
  @Builder
  discoveryBody() {
    Column() {
      // 搜索条：标题栏搜索按钮唤出后展开，位于标题栏下方（让出标题栏+分组条高度）。
      // 分组条已移进 HdsNavigation 标题栏 bottomBuilder，不再在内容区固定。
      if (this.showSearch) {
        Row() {
          this.searchBar()
        }
        .width('100%')
        .padding({ top: USE_HDS_TOP_BAR ? HMOS_TITLE_BAR_HEIGHT + DISCOVERY_TAB_BAR_H : 0,
          left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
      }

      Scroll() {
        Column() {
          if (this.vm.isLoading && this.vm.rows.length === 0) {
            // 首次进入：DB 打开 + 查询期间原来是一片空白（用户以为卡死）。
            // 有旧数据时不走这里（切 Tab 回来刷新不该闪骨架）。
            this.loadingSkeleton()
          } else if (this.vm.isEmpty) {
            this.emptyView()
          } else {
            ForEach(this.vm.rows, (row: ExploreSourceRow) => {
              this.sourceCard(row)
            }, (row: ExploreSourceRow) => `${row.url}#${row.expanded ? 1 : 0}`)
          }
          Blank().height(HMOS_GAP_SECTION)
        }
        .width('100%')
        .padding({
          left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE,
          // 顶部让出标题栏+分组条：静止时首卡不被压住，滚动时卡片从标题栏下经过触发玻璃态。
          top: USE_HDS_TOP_BAR ? HMOS_TITLE_BAR_HEIGHT + DISCOVERY_TAB_BAR_H : 0,
          bottom: HMOS_NAV_FLOAT_RESERVED + HMOS_GAP_SECTION
        })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
  }

  /* ─────────── 标题栏 ─────────── */

  /** 标题栏（含副标题，原自绘顶栏的 Column） */
  @Builder
  navTitle() {
    // 标题与首页同规格；Row 整体垂直居中，副标题用 alignSelf 贴底对齐。
    // 副标题在标题右侧、字号为标题一半，底边与标题齐平。
    // 图标 + 标题，并补左内边距与正文左缘对齐（详见 HomePage.navTitle 注释）
    Row({ space: 6 }) {
      HIcon({ name: 'discover', iconSize: 22, color: this.colors.primary })
      Text('发现')
        .fontSize(HMOS_FONT_TITLE_M)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
      Text(this.vm.groupLabel())
        // 副标题字号 = 标题的一半（24 / 2 = 12），跟着标题走而非写死档位
        .fontSize(HMOS_FONT_TITLE_M / 2)
        .fontColor(this.colors.onSurfaceVariant)
        // 副标题与标题**垂直居中**对齐。
        // 原实现用 alignSelf(End) 想「贴底与标题下沿齐平」，但 Row 的 100% 高度
        // 取的是标题栏内容区（约 42vp）而不是标题行高，结果副标题被顶到栏底、
        // 半个字压到正文上（真机截图实测）。居中放既对齐又不会被裁。
        .alignSelf(ItemAlign.Center)
    }
    .height('100%')
    .padding({ left: 16 })
    .alignItems(VerticalAlign.Center)
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      // 圆形图标按钮：用 Stack 包裹 HIcon 让 20vp 图标居中于 36vp 底色。
      // 不能再改 HIcon 内部组件做居中（会给全项目 135 处裸用 HIcon 加 100% 容器，
      // 撑满父 Row 挤掉列表文字）；也不加历史上有事件的 .animation()。
      Stack() {
        HIcon({ name: 'search', iconSize: 20,
          color: this.colors.onSurfaceVariant })
      }
      .width(36)
      .height(36)
      .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .alignContent(Alignment.Center)
      .accessibilityDescription('搜索')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        this.showSearch = !this.showSearch;
        if (!this.showSearch) {
          this.keyword = '';
          this.vm.setKeyword('');
        }
      })
      // 分组切换（对应上游顶部中间的切换按钮）
      // 和搜索/刷新一样用 Stack 包一层，让 Symbol 在 36vp 圆底里真正居中；
      // 裸 HIcon 直接设 36vp 只撑外框、图标仍按左上角排，真机上明显偏上偏左。
      Stack() {
        HIcon({ name: 'swap', iconSize: 20, color: this.colors.onSurfaceVariant })
      }
      .width(36)
      .height(36)
      .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .alignContent(Alignment.Center)
      .accessibilityDescription('切换分组')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        this.cycleGroup();
      })
      Stack() {
        HIcon({ name: 'refresh', iconSize: 20,
          color: this.colors.onSurfaceVariant })
      }
      .width(36)
      .height(36)
      .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .alignContent(Alignment.Center)
      .accessibilityDescription('刷新')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        this.vm.refresh().catch((e: Error) => {
          ToastHelper.short(`刷新失败：${e.message}`);
        });
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /** 进某个源的发现列表（不带分类 = 用它自己的 exploreUrl） */
  private openSource(row: ExploreSourceRow): void {
    const params: Record<string, ESObject> = {
      'sourceUrl': row.url,
      'sourceName': row.name,
      'kindUrl': '',
      'kindName': ''
    };
    this.pushExplore(params);
  }

  /** 进某个分类的发现列表 */
  private openKind(row: ExploreSourceRow, kind: ExploreKindRow): void {
    const params: Record<string, ESObject> = {
      'sourceUrl': row.url,
      'sourceName': row.name,
      'kindUrl': kind.url,
      'kindName': kind.name
    };
    this.pushExplore(params);
  }

  private pushExplore(params: Record<string, ESObject>): void {
    const options: router.RouterOptions = { url: 'pages/ExploreBooksPage', params: params };
    router.pushUrl(options).catch((raw: ESObject): void => {
      ToastHelper.short('打开发现结果失败：' + `${raw}`);
    });
  }

  /* ─────────── 搜索框（本地按源名筛选） ─────────── */

  @Builder
  searchBar() {
    Row() {
      HIcon({ name: 'search', iconSize: 18, color: this.colors.onSurfaceVariant })
      TextInput({ text: this.keyword, placeholder: '筛选发现源' })
        .layoutWeight(1)
        .height(40)
        .backgroundColor(Color.Transparent)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .onChange((value: string): void => {
          this.keyword = value;
          this.vm.setKeyword(value);
        })
      if (this.keyword.length > 0) {
        HIcon({ name: 'close', iconSize: 16, color: this.colors.onSurfaceVariant })
          .accessibilityDescription('搜索')
          .onClick((): void => {
            this.keyword = '';
            this.vm.setKeyword('');
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .borderRadius(HMOS_RADIUS_FULL)
    .backgroundColor(this.colors.surfaceContainerHigh)
    .alignItems(VerticalAlign.Center)
  }

  /* ── 标题栏内的分组条：挂 HDS 沉浸材质，与顶部同一块玻璃 ── */
  @Builder
  discoveryTabsInTitleBar() {
    Column() {
      this.groupBar()
    }
    .width('100%')
    // 真材质：标题栏作用域内才生效；视觉层级在 backgroundColor 之下，不叠自绘底。
    .systemMaterial(new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.ULTRA_THIN
    }))
  }

  /* ─────────── 分组条（全部 + 各分组） ─────────── */

  @Builder
  groupBar() {
    Scroll() {
      Row() {
        ForEach(this.vm.groupOptions, (opt: ExploreGroupOption) => {
          Text(`${opt.label}${opt.count > 0 ? ` ${opt.count}` : ''}`)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(opt.group === this.vm.groupFilter ? this.colors.onPrimary : this.colors.onSurfaceVariant)
            .height(32)
            .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 14, right: 14 })
            .borderRadius(HMOS_RADIUS_FULL)
            .backgroundColor(opt.group === this.vm.groupFilter
              ? this.colors.primary
              : Md3ColorScheme.withAlpha(this.colors.surfaceContainerHigh, 0.35))
            .margin({ right: 8 })
            .onClick((): void => {
              this.vm.setGroup(opt.group);
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (opt: ExploreGroupOption) => opt.group.length === 0 ? '__all__' : opt.group)
      }
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    }
    .width('100%')
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .padding({ top: 8, bottom: 8 })
  }

  /* ─────────── 源卡片（可展开） ─────────── */

  /**
   * 上游 ExploreSourceHeader：点一下展开/收起该源的分类（ToggleExpand），
   * 展开后显示 ExploreKindRow；点分类才进 ExploreShow 页面。
   * 长按弹菜单（置顶/编辑/搜索/登录/刷新/删除）。
   */
  @Builder
  sourceCard(row: ExploreSourceRow) {
    Column() {
      Row() {
        Text(row.name)
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(row.expanded ? '\u23F7' : '\u203A')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ left: 8 })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.vm.toggleExpand(row.url);
      })
      .hoverEffect(HoverEffect.Highlight)
      // duration 显式给，对齐 BookshelfPage/BookSourcePage 的真机经验：
      // 无参 LongPressGesture() 在 API 26 上不触发 onAction。
      .gesture(LongPressGesture({ repeat: false, duration: 450 }).onAction((): void => {
        this.menuUrl = row.url;
        this.menuName = row.name;
        this.menuHasLogin = row.hasLogin;
      }))

      if (row.expanded) {
        if (row.status === ExploreKindStatus.PARSED && row.kinds.length > 0) {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(row.kinds, (kind: ExploreKindRow): void => {
              this.kindChip(row, kind)
            }, (kind: ExploreKindRow): string => kind.url)
          }
          .width('100%')
          .padding({ top: 4 })
        } else if (row.status === ExploreKindStatus.JS_REQUIRED) {
          Text('该源的分类需要 JS 引擎解析，暂不能展开')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .padding({ top: 6, bottom: 4 })
        } else {
          Text('该源没有配置发现分类')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .padding({ top: 6, bottom: 4 })
        }
      }
    }
    .width('100%')
    .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 4, bottom: 4 })
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  kindChip(row: ExploreSourceRow, kind: ExploreKindRow) {
    Text(kind.name)
      .fontSize(HMOS_FONT_CAPTION_M)
      .fontColor(this.colors.primary)
      .height(32)
      .padding({ left: 12, right: 12 })
      .margin({ right: 8, bottom: 6 })
      .borderRadius(HMOS_RADIUS_TAG)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
      .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .onClick((): void => {
        this.openKind(row, kind);
      })
      .hoverEffect(HoverEffect.Highlight)
  }

  /* ─────────── 长按菜单 ─────────── */

  @Builder
  itemMenuOverlay() {
    Column() {
      Column() {
        Text(this.menuName)
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: HMOS_GAP_CARD, bottom: 8 })

        // 已置顶的源给「取消置顶」，否则才给「置顶」——否则一旦置顶就再也撤不回来
        if (this.vm.isPinned(this.menuUrl)) {
          this.menuRow('取消置顶', false, (): void => { this.runMenuAction('unpin'); })
        } else {
          this.menuRow('置顶', false, (): void => { this.runMenuAction('top'); })
        }
        this.menuRow('编辑', false, (): void => { this.runMenuAction('edit'); })
        this.menuRow('搜索', false, (): void => { this.runMenuAction('search'); })
        if (this.menuHasLogin) {
          this.menuRow('登录', false, (): void => { this.runMenuAction('login'); })
        }
        this.menuRow('刷新', false, (): void => { this.runMenuAction('refresh'); })
        this.menuRow('删除', true, (): void => { this.runMenuAction('delete'); })
        Text('取消')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.primary)
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)
          .onClick((): void => { this.menuUrl = ''; })
      }
      .width('100%')
      .padding({ bottom: 8 })
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius({ topLeft: MD3_RADIUS_LARGE, topRight: MD3_RADIUS_LARGE })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    .backgroundColor($r('app.color.scrim'))
    .onClick((): void => { this.menuUrl = ''; })
  }

  @Builder
  menuRow(label: string, destructive: boolean, action: () => void) {
    Text(label)
      .fontSize(HMOS_FONT_BODY_L)
      .fontColor(destructive ? this.colors.error : this.colors.onSurface)
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD })
      .onClick(action)
  }

  private runMenuAction(kind: string): void {
    const url: string = this.menuUrl;
    const name: string = this.menuName;
    this.menuUrl = '';
    if (url.length === 0) {
      return;
    }
    if (kind === 'top') {
      this.vm.setTop(url, getContext(this)).then((): void => {
        ToastHelper.short('已置顶');
      }).catch((e: Error) => {
        ToastHelper.short(`置顶失败：${e.message}`);
      });
    } else if (kind === 'unpin') {
      this.vm.unpin(url, getContext(this)).then((): void => {
        ToastHelper.short('已取消置顶');
      }).catch((e: Error) => {
        ToastHelper.short(`取消置顶失败：${e.message}`);
      });
    } else if (kind === 'edit') {
      const options: router.RouterOptions = {
        url: 'pages/BookSourceEditPage', params: { 'sourceUrl': url } as Record<string, ESObject>
      };
      router.pushUrl(options).catch((raw: ESObject): void => {
        ToastHelper.short('打开编辑失败：' + `${raw}`);
      });
    } else if (kind === 'search') {
      const options: router.RouterOptions = {
        url: 'pages/SearchPage', params: { 'sourceUrl': url } as Record<string, ESObject>
      };
      router.pushUrl(options).catch((raw: ESObject): void => {
        ToastHelper.short('打开搜索失败：' + `${raw}`);
      });
    } else if (kind === 'login') {
      const options: router.RouterOptions = {
        url: 'pages/SourceLoginPage', params: { 'type': 'book' } as Record<string, ESObject>
      };
      router.pushUrl(options).catch((raw: ESObject): void => {
        ToastHelper.short('打开登录失败：' + `${raw}`);
      });
    } else if (kind === 'refresh') {
      this.vm.refresh().catch((e: Error) => {
        ToastHelper.short(`刷新失败：${e.message}`);
      });
    } else if (kind === 'delete') {
      this.deleteUrl = url;
      this.deleteName = name;
    }
  }

  @Builder
  deleteConfirmOverlay() {
    Column() {
      Column() {
        Text('删除发现源')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`确定删除「${this.deleteName}」？`)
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
              this.deleteUrl = '';
              this.deleteName = '';
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('删除')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onError)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.error)
            .margin({ left: 12 })
            .onClick((): void => {
              const url: string = this.deleteUrl;
              this.deleteUrl = '';
              this.deleteName = '';
              this.vm.deleteSource(url).then((): void => {
                ToastHelper.short('已删除');
              }).catch((e: Error) => {
                ToastHelper.short(`删除失败：${e.message}`);
              });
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
    .onClick((): void => {
      this.deleteUrl = '';
      this.deleteName = '';
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /* ─────────── 空状态 ─────────── */

  /**
   * 加载骨架：3 张占位卡片，形状对齐真实 sourceCard（圆角 16、行高一致）。
   *
   * 为什么不用居中转圈：这是卡片列表页，骨架能提前把「即将出现什么」交代清楚，
   * 感知等待更短；且骨架不跳动（尺寸与真实卡片接近）。
   */
  @Builder
  loadingSkeleton() {
    Column({ space: HMOS_GAP_CARD }) {
      ForEach([0, 1, 2], (i: number) => {
        Row() {
          // 图标位
          Column()
            .width(40)
            .height(40)
            .borderRadius(HMOS_RADIUS_SMALL)
            .backgroundColor(this.colors.surfaceContainerHighest)
          Column({ space: 8 }) {
            Column()
              .width(i === 1 ? '42%' : '58%')
              .height(13)
              .borderRadius(4)
              .backgroundColor(this.colors.surfaceContainerHighest)
            Column()
              .width(i === 2 ? '30%' : '38%')
              .height(10)
              .borderRadius(4)
              .backgroundColor(this.colors.surfaceContainerLow)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 12 })
        }
        .width('100%')
        .padding(14)
        .borderRadius(MD3_RADIUS_LARGE)
        .backgroundColor(this.colors.surfaceContainer)
        .alignItems(VerticalAlign.Center)
      }, (i: number) => `sk-${i}`)

      Text('正在加载发现源…')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ top: HMOS_GAP_CARD })
    }
    .width('100%')
    .padding({ top: HMOS_GAP_CARD })
  }

  @Builder
  emptyView() {
    Column() {
      Stack() {
        HIcon({ name: 'discover', iconSize: 44, color: this.colors.primary })
      }
      .width(72)
      .height(72)
      .borderRadius(HMOS_RADIUS_SHEET)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
      .margin({ bottom: 16 })
      Text('当前没有发现源！')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ bottom: 6 })
      Text('在「我的 → 书源管理」里导入书源并启用「发现」')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
    }
    .width('100%')
    .padding({ top: 96 })
    .alignItems(HorizontalAlign.Center)
  }
}
