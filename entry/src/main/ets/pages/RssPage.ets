/**
 * 订阅（RSS）页。
 *
 * **逐项对照** legado-with-MD3 上游（本地参考 /vol2/1000/legado-ref）：
 *   app/src/main/java/io/legado/app/ui/main/rss/RssScreen.kt（481 行）
 *   · 标题 = R.string.rss（订阅）；副标题 = state.group.ifEmpty { R.string.all }（全部）
 *   · 右上角：搜索（R.string.search）+ 更多菜单（R.string.more_menu，内含「订阅源管理」）
 *   · 搜索框 placeholder = R.string.search_rss_source（搜索订阅源）
 *   · 网格：LazyVerticalGrid(GridCells.Adaptive(minSize = 72.dp))
 *     前两项固定为「规则」(R.string.rule_subscription) 与「收藏」(R.string.favorite)
 *   · 每项 RssSourceGridItem：图标 + 名称；点击 OpenSource；长按菜单
 *     ToTop(置顶) / Edit(编辑) / Login(登录) / Disable(禁用源) / Delete(删除)
 *   · 订阅页只显示启用源（禁用源在「订阅源管理」里展示与管理）；
 *     启用/禁用写入成功后经 DataChangeDomain.RSS 自动重查，无需返回再手动刷新
 *
 * HarmonyOS 7 规范落地：左右边缘 16vp、区块间距 24vp、卡片圆角 16vp、
 * 触控 ≥44vp、网格项最小 72vp、顶部标题栏沉浸光感 ULTRA_THIN、底部页签 THIN。
 */
import { BottomSheet } from '../ui/BottomSheet';
import { router, SymbolGlyphModifier } from '@kit.ArkUI';
import { HdsNavigation, HdsNavigationTitleMode, ScrollEffectType, hdsMaterial } from '@kit.UIDesignKit';
import { common } from '@kit.AbilityKit';
import { RssSource } from '../core/RssSource';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE, HMOS_NAV_FLOAT_RESERVED,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_RADIUS_SHEET, HMOS_RADIUS_SMALL, HMOS_RADIUS_FULL,
  HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { RssViewModel, RssSourceRow, RssGroupOption, RSS_GROUP_FILTER_ALL } from '../viewmodel/RssViewModel';
import { DataChangeBus } from '../core/DataChangeBus';
import { HIcon } from '../ui/HarmonyIcon';
import { DropDownMenu, DropDownMenuGroup, DropDownOption, DropDownSelectEvent } from '../ui/DropDownMenu';
import { BP_WIDTH } from '../theme/BreakpointObserver';
import { HMOS_BREAKPOINT_SM, HMOS_BREAKPOINT_MD } from '../theme/HmosTokens';

const SOURCE_MENU_SHEET_HEIGHT: number = 660;

const DELETE_CONFIRM_SHEET_HEIGHT: number = 660;
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 更多菜单：管理区选项 id 前缀（与分组 id 隔离） */
const RSS_MORE_ID_MANAGE: string = '__rss_manage_source';
const RSS_MORE_ID_REFRESH: string = '__rss_refresh';
const RSS_MORE_GROUP_PREFIX: string = '__rss_grp:';
/** 沉浸顶栏试点开关：true = HdsNavigation 沉浸渐变顶栏，false = 普通 Navigation */
const USE_HDS_TOP_BAR: boolean = true;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 网格快捷入口（规则 / 收藏），与订阅源同尺寸共处一个网格 */
class QuickEntry {
  key: string = '';
  label: string = '';
  glyph: string = '';

  constructor(key: string, label: string, glyph: string) {
    this.key = key;
    this.label = label;
    this.glyph = glyph;
  }
}

const QUICK_ENTRIES: QuickEntry[] = [
  new QuickEntry('rule', '规则', '\u2699'),
  new QuickEntry('favorite', '收藏', '\u2605'),
];

@Component
export struct RssPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  /** 顶栏更多菜单展开态（DropDownMenu @Link） */
  @State private rssMoreExpanded: boolean = false;

  /** HdsNavigation 顶栏所需导航栈（本页无子页跳转，仅作构造参数） */
  private navPathStack: NavPathStack = new NavPathStack();

  @State private vm: RssViewModel = new RssViewModel(null);

  /** 当前窗口宽度（vp）：订阅源网格按断点换列数 */
  @StorageProp(BP_WIDTH) @Watch('onWidthChanged') winWidth: number = 360;

  /** 网格列模板：只在窗口宽度跨档时重算，避免每帧拼字符串 */
  @State private gridTpl: string = '1fr 1fr 1fr';

  /**
   * 订阅源网格列数：手机 3 / 折叠展开·平板竖 4 / 平板横屏 6。
   * 原来写死 `'1fr 1fr 1fr'`，在 840vp 上每列 270vp，图标与文字被拉得极散。
   */
  private gridTemplate(): string {
    let n: number = 3;
    if (this.winWidth >= HMOS_BREAKPOINT_MD) {
      n = 6;
    } else if (this.winWidth >= HMOS_BREAKPOINT_SM) {
      n = 4;
    }
    let t: string = '';
    for (let i = 0; i < n; i++) {
      t += (i === 0 ? '1fr' : ' 1fr');
    }
    return t;
  }

  /** 宽度跨档才重算列模板（@Watch 触发，不是每帧） */
  private onWidthChanged(): void {
    const next: string = this.gridTemplate();
    if (next !== this.gridTpl) {
      this.gridTpl = next;
    }
  }
  /** 长按操作菜单的目标订阅源（空串 = 菜单关闭） */
  @State private menuUrl: string = '';
  @State private menuName: string = '';
  /** 菜单目标当前是否启用（决定显示「禁用源」还是「启用源」） */
  @State private menuEnabled: boolean = true;
  /** 菜单目标是否配了 loginUrl（上游只在有登录地址时显示「登录」） */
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
  /** 订阅源启用/禁用后 DAO 广播（DataChangeDomain.RSS = dcb:rss），本页立即重查 */
  @StorageLink('dcb:rss') @Watch('onRssSourceChanged') private rssVer: number = 0;
  /** 首次进入时 MainTabsPage 也会广播一次，那时本页 aboutToAppear 刚跑完，跳过 */
  private firstTabRevisible: boolean = true;
  /** 本页自己触发的启用/禁用：VM 已随操作重查，跳过总线带来的二次查询 */
  private selfMutating: boolean = false;

  private onTabRevisible(): void {
    if (this.firstTabRevisible) {
      this.firstTabRevisible = false;
      return;
    }
    if (this.isActive) {
      this.showAgain();
    }
  }

  /** 在订阅源管理页/本页切换启用状态后，自动刷新订阅页（不依赖返回主框架） */
  private onRssSourceChanged(): void {
    if (this.selfMutating || !this.isActive || !this.vm.loadedOnce) {
      return;
    }
    this.vm.refresh().then((): void => {
      this.afterVmChange();
    }).catch((e: Error) => {
      ToastHelper.short(`刷新失败：${e.message}`);
    });
  }

  /** 「重新可见」时要做的事（原来写在 onPageShow 里，但那个钩子对 @Component 无效） */
  private showAgain(): void {
    this.onPageShow();
  }

  aboutToAppear(): void {
    // 首帧就要用对的列数：@Watch 只在宽度「变化」时触发，平板首次进入不会算
    this.gridTpl = this.gridTemplate();
    this.boot();
  }

  onPageShow(): void {
    // 从其它页面返回时刷新（新增/导入订阅源后）
    if (this.vm.loadedOnce) {
      this.vm.refresh().then((): void => {
        this.afterVmChange();
      }).catch((e: Error) => {
        ToastHelper.short(`刷新失败：${e.message}`);
      });
    }
  }

  private boot(): void {
    RssViewModel.create().then((vm: RssViewModel) => {
      this.vm = vm;
      return vm.loadSources();
    }).then((): void => {
      this.afterVmChange();
    }).catch((e: Error) => {
      ToastHelper.short(`订阅源加载失败：${e.message}`);
    });
  }

  /** VM 变化后把提示与菜单态同步到页面 */
  private afterVmChange(): void {
    if (this.vm.lastMessage.length > 0) {
      ToastHelper.short(this.vm.lastMessage);
    }
    // 当前菜单/删除目标已不在列表里就收起
    if (this.menuUrl.length > 0 && this.vm.findByUrl(this.menuUrl) === null) {
      this.menuUrl = '';
    }
  }

  build() {
    Stack() {
      if (USE_HDS_TOP_BAR) {
        // 照首页/推荐页：HdsNavigation 全原生沉浸渐变顶栏。
        // 自定义 stackBuilder 会被标题栏命中层盖住点不动（真机实测），标题/菜单走原生接口。
        HdsNavigation(this.navPathStack) {
          this.rssBody()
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
            title: { mainTitle: '订阅', subTitle: this.vm.groupLabel() },
            menu: {
              value: [
                {
                  content: {
                    // 原生 SymbolGlyph 不继承 menuStyle.iconColor，显式跟随主题
                    icon: new SymbolGlyphModifier($r('sys.symbol.magnifyingglass'))
                      .fontColor([this.colors.onSurfaceVariant]),
                    label: '搜索',
                    action: (): void => { this.vm.toggleSearch(); }
                  }
                },
                {
                  content: {
                    icon: new SymbolGlyphModifier($r('sys.symbol.swap'))
                      .fontColor([this.colors.onSurfaceVariant]),
                    label: '切换分组',
                    action: (): void => { this.cycleRssGroup(); }
                  }
                },
                {
                  content: {
                    icon: new SymbolGlyphModifier($r('sys.symbol.ellipsis_circle'))
                      .fontColor([this.colors.onSurfaceVariant]),
                    label: '订阅源管理',
                    action: (): void => { this.openSourceManage(); }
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
          this.rssBody()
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
        BottomSheet({
          show: true,
          title: '删除订阅源',
          sheetHeight: DELETE_CONFIRM_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.deleteUrl = '';
            this.deleteName = '';
          },
        }) {
          this.deleteConfirmSheetContent()
        }
      } else if (this.menuUrl.length > 0) {
        BottomSheet({
          show: true,
          title: this.menuName,
          sheetHeight: SOURCE_MENU_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.menuUrl = '';
            this.menuName = '';
          },
        }) {
          this.sourceMenuSheetContent()
        }
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 循环切换订阅分组（原生菜单无二级子菜单，替代原 moreMenu 的分组列表） */
  private cycleRssGroup(): void {
    const opts: RssGroupOption[] = this.vm.enabledGroupOptions();
    if (opts.length <= 1) {
      ToastHelper.short('只有一个分组');
      return;
    }
    const key: string = this.currentGroupKey();
    let idx: number = 0;
    for (let i = 0; i < opts.length; i++) {
      if (opts[i].group === key) {
        idx = i;
        break;
      }
    }
    const next: RssGroupOption = opts[(idx + 1) % opts.length];
    this.vm.setGroup(next.group);
    this.afterVmChange();
    ToastHelper.short(`分组：${next.label}`);
  }

  /** 打开订阅源管理（原生菜单动作） */
  private openSourceManage(): void {
    router.pushUrl({ url: 'pages/RssSourceManagePage' }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  /** 订阅页正文（HdsNavigation / 普通 Navigation 两条分支共用） */
  @Builder
  rssBody() {
    Column() {
      // 搜索条固定在标题栏下方（原实现也在 Scroll 外，行为保持一致）
      if (this.vm.isSearch) {
        Column() {
          this.searchBar()
        }
        .width('100%')
        .padding({ top: USE_HDS_TOP_BAR ? HMOS_TITLE_BAR_HEIGHT : 0 })
      }

      Scroll() {
        Column() {
          // 上游快捷入口是 Grid 的固定 item，不随订阅源过滤结果消失
          this.quickEntriesRow()
          // 订阅页只展示启用源；禁用源仍留在管理页里可重新启用
          if (this.vm.enabledRows().length === 0) {
            this.emptyView()
          } else {
            this.grid()
          }
          Blank().height(HMOS_GAP_SECTION)
        }
        .width('100%')
        .padding({
          left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE,
          // 搜索条展开时它已让出标题栏高度，这里不再重复留白
          top: USE_HDS_TOP_BAR && !this.vm.isSearch ? HMOS_TITLE_BAR_HEIGHT + HMOS_GAP_CARD : 0,
          bottom: HMOS_NAV_FLOAT_RESERVED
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
    // 副标题 = 当前分组（'' → 全部），保持原字号，移到标题右侧。
    // 图标 + 标题，并补左内边距与正文左缘对齐（详见 HomePage.navTitle 注释）
    Row({ space: 6 }) {
      HIcon({ name: 'rss', iconSize: 22, color: this.colors.primary })
      Text('订阅')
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
      // 搜索（统一 44vp 透明圆钮，与全应用顶栏一致）
      Stack() {
        HIcon({ name: 'search', iconSize: 22, color: this.colors.onSurface })
      }
      .width(44)
      .height(44)
      .borderRadius(HMOS_RADIUS_FULL)
      .alignContent(Alignment.Center)
      .accessibilityDescription('搜索')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        this.vm.toggleSearch();
      })
      // 更多：订阅源管理入口 + 分组筛选（统一走 DropDownMenu，菜单文字/分组头/底板色走主题 token）
      DropDownMenu({
        label: '更多',
        groups: this.moreMenuGroups(),
        selectedIds: this.moreMenuSelectedIds(),
        showTriggerSelection: false,
        customTrigger: true,
        expanded: $rssMoreExpanded,
        colors: this.colors,
        onSelect: (e: DropDownSelectEvent): void => {
          this.onMoreMenuSelect(e);
        },
      }) {
        Stack() {
          HIcon({ name: 'more', iconSize: 22, color: this.colors.onSurface })
        }
        .width(44)
        .height(44)
        .borderRadius(HMOS_RADIUS_FULL)
        .alignContent(Alignment.Center)
        .accessibilityDescription('更多菜单')
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      }
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /**
   * 更多菜单，逐项对照上游 RssScreen.kt 的 rssMenuGroups：
   *   group#1 rss_manage  → 订阅源管理（另保留「刷新」，方便手动重新拉取）
   *   group#2 rss_groups  → 分组列表（全部 + 源里出现过的所有分组，当前分组带选中勾）
   * 管理项与分组项用不同 id 前缀隔离，避免分组名恰好撞车。
   */
  private moreMenuGroups(): DropDownMenuGroup[] {
    const manageOptions: DropDownOption[] = [
      { id: RSS_MORE_ID_MANAGE, title: '订阅源管理' },
      { id: RSS_MORE_ID_REFRESH, title: '刷新' },
    ];
    const groupOptions: DropDownOption[] = [];
    const opts: RssGroupOption[] = this.vm.enabledGroupOptions();
    for (let i = 0; i < opts.length; i++) {
      const opt: RssGroupOption = opts[i];
      groupOptions.push({
        id: RSS_MORE_GROUP_PREFIX + opt.group,
        title: `${opt.label} (${opt.count})`,
      });
    }
    return [
      { id: 'manage', title: '管理', options: manageOptions },
      { id: 'groups', title: '分组', options: groupOptions },
    ];
  }

  private moreMenuSelectedIds(): string[] {
    return [RSS_MORE_GROUP_PREFIX + this.currentGroupKey()];
  }

  private onMoreMenuSelect(e: DropDownSelectEvent): void {
    if (e.optionId === RSS_MORE_ID_MANAGE) {
      router.pushUrl({ url: 'pages/RssSourceManagePage' }).catch((err: Error) => {
        ToastHelper.short(`打开失败：${err.message}`);
      });
      return;
    }
    if (e.optionId === RSS_MORE_ID_REFRESH) {
      this.vm.refresh().then((): void => {
        this.afterVmChange();
      }).catch((err: Error) => {
        ToastHelper.short(`刷新失败：${err.message}`);
      });
      return;
    }
    if (e.optionId.indexOf(RSS_MORE_GROUP_PREFIX) === 0) {
      const groupKey: string = e.optionId.substring(RSS_MORE_GROUP_PREFIX.length);
      this.vm.setGroup(groupKey);
      this.afterVmChange();
    }
  }

  private currentGroupKey(): string {
    return this.vm.groupFilter.length === 0 ? RSS_GROUP_FILTER_ALL : this.vm.groupFilter;
  }

    /* ─────────── 搜索栏 ─────────── */

  @Builder
  searchBar() {
    Row() {
      Stack() {
          HIcon({ name: 'search', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .margin({ right: 8 })
      TextInput({ text: this.vm.keyword, placeholder: '搜索订阅源' })
        .layoutWeight(1)
        .height(36)
        .fontSize(HMOS_FONT_BODY_M)
        .backgroundColor(Color.Transparent)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .onChange((value: string): void => {
          this.vm.setKeyword(value);
        })
      if (this.vm.keyword.length > 0) {
        Stack() {
            HIcon({ name: 'close', iconSize: 20,
              color: this.colors.onSurfaceVariant })
          }
          .animation({ duration: 150, curve: Curve.FastOutSlowIn })
          .width(36)
          .height(36)
          .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .accessibilityDescription('搜索')
          .onClick((): void => {
            this.vm.setKeyword('');
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .width('100%')
    .height(44)
    .margin({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
    .padding({ left: 12, right: 4 })
    .borderRadius(HMOS_RADIUS_BUTTON)
    .backgroundColor(this.colors.surfaceContainerHigh)
  }

  /* ─────────── 快捷入口（规则 / 收藏） ─────────── */

  /**
   * 上游 RssScreen.kt 的 LazyVerticalGrid 里用 GridItemSpan(maxLineSpan) 放一整行
   * 两个 GlassCard，各占一半。这里 GridItem 没有跨列属性，直接提到 Grid 上方
   * 做独立 Row —— 视觉与交互完全一致。
   */
  @Builder
  quickEntriesRow() {
    Row({ space: HMOS_GAP_CARD }) {
      ForEach(QUICK_ENTRIES, (q: QuickEntry): void => {
        this.quickCell(q)
      }, (q: QuickEntry): string => q.key)
    }
    .width('100%')
    .margin({ top: HMOS_GAP_CARD })
  }

  /* ─────────── 网格 ─────────── */

  @Builder
  grid() {
    Grid() {
      // 订阅源
      ForEach(this.vm.enabledRows(), (row: RssSourceRow) => {
        GridItem() {
          this.sourceCell(row)
        }
      }, (row: RssSourceRow) => row.url)
    }
    // 上游 Adaptive(minSize = 72.dp)：这里取 3 等分，最小项宽已远超 72vp
    .columnsTemplate(this.gridTpl)
    .columnsGap(HMOS_GAP_CARD)
    .rowsGap(HMOS_GAP_CARD)
    .width('100%')
    .padding({ top: HMOS_GAP_CARD })
  }

  /**
   * 快捷入口：横排胶囊，图标在前、文字在后，整组**居中**。
   *
   * 原来是 96vp 高、52×52 图标块的竖排大卡片，两个入口在手机上占掉近一整屏高度，
   * 视觉权重压过了真正的主体（订阅源网格）。改成 44vp 横排后与上方操作行同高，
   * 层级回到「次级入口」，也让两个入口的点击热区变成整条长边、更好点。
   * 图标+文字按组居中（曾左对齐，但胶囊很宽时右侧空白偏多，看着像没排完）。
   */
  @Builder
  quickCell(q: QuickEntry) {
    Row({ space: 8 }) {
      HIcon({ name: q.key === 'rule' ? 'rss' : 'star', iconSize: 18,
        color: this.colors.primary })
      Text(q.label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurface)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .height(44)
    .padding({ left: 14, right: 14 })
    .justifyContent(FlexAlign.Center)
    .borderRadius(HMOS_RADIUS_BUTTON)
    .backgroundColor(this.colors.surfaceContainerLow)
    .onClick((): void => {
      const route: string = q.key === 'rule' ? 'pages/RuleSubPage' : 'pages/RssFavoritesPage';
      router.pushUrl({ url: route }).catch((e: Error) => {
        ToastHelper.short(`打开失败：${e.message}`);
      });
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /**
   * 点击订阅源 —— 对齐上游 RssViewModel.openSource（RssViewModel.kt:155-192）：
   *   · singleUrl 源：解析真正网址（sortUrl 的 :: 后半段 / sourceUrl），
   *     http 开头 → 进阅读页像网页一样打开；否则交系统浏览器；
   *   · 非 singleUrl 且配了 startHtml → 进阅读页起始页模式；
   *   · 其余 → 进文章列表页（标准 RSS）。
   */
  private openSource(row: RssSourceRow): void {
    console.info('[RSS] openSource name=' + row.name + ' singleUrl=' + row.singleUrl
      + ' sortUrl=' + row.sortUrl + ' startHtml.len=' + row.startHtml.length);
    if (row.singleUrl) {
      const src: RssSource | null = this.vm.findByUrl(row.url);
      if (src !== null) {
        const url: string = RssViewModel.resolveSingleUrl(src);
        if (url.toLowerCase().startsWith('http')) {
          this.pushRead({ 'openUrl': url, 'title': row.name, 'origin': row.url });
          return;
        }
        // 非 http（如 ftp / 自定义协议）交系统浏览器（上游 OpenExternalUrl）
        const ctx = getContext(this) as common.UIAbilityContext;
        ctx.startAbility({
          action: 'ohos.want.action.viewData',
          entities: ['entity.system.browsable'],
          uri: url
        }).catch((e: Error) => {
          ToastHelper.short(`打开失败：${e.message}`);
        });
        return;
      }
    }
    if (row.startHtml.trim().length > 0) {
      this.pushRead({
        'startPage': 'true', 'startHtml': row.startHtml,
        'title': row.name, 'origin': row.url
      });
      return;
    }
    // 标准 RSS：进文章列表
    const params: Record<string, ESObject> = { 'sourceUrl': row.url, 'sourceName': row.name };
    router.pushUrl({ url: 'pages/RssArticleListPage', params: params }).catch((raw: ESObject): void => {
      ToastHelper.short('打开文章列表失败：' + `${raw}`);
    });
  }

  private pushRead(params: Record<string, ESObject>): void {
    router.pushUrl({ url: 'pages/RssReadPage', params: params }).catch((raw: ESObject): void => {
      ToastHelper.short('打开订阅源失败：' + `${raw}`);
    });
  }

  @Builder
  sourceCell(row: RssSourceRow) {
    Column() {
      // 图标：有 sourceIcon 用图，否则用名称首字占位（上游同样有占位逻辑）
      Stack() {
        if (row.icon.length > 0) {
          Image(row.icon)
            .width(52)
            .height(52)
            .borderRadius(HMOS_RADIUS_CARD)
            .objectFit(ImageFit.Cover)
            .alt($r('app.media.app_icon'))
        } else {
          Column() {
            Text(row.name.length > 0 ? row.name.substring(0, 1) : '?')
              .fontSize(24)
              .fontColor(this.colors.onSecondaryContainer)
          }
          .width(52)
          .height(52)
          .borderRadius(HMOS_RADIUS_CARD)
          .backgroundColor(this.colors.secondaryContainer)
          .justifyContent(FlexAlign.Center)
        }
      }
      .width(52)
      .height(52)

      Text(row.name)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurface)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 6 })
        .width('100%')
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height(96)
    .justifyContent(FlexAlign.Center)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .onClick((): void => {
      this.openSource(row);
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(LongPressGesture().onAction((): void => {
      this.menuUrl = row.url;
      this.menuName = row.name;
      this.menuEnabled = row.enabled;
      this.menuHasLogin = row.hasLogin;
    }))
  }

  /* ─────────── 空状态 ─────────── */

  @Builder
  emptyView() {
    Column() {
      Stack() {
        HIcon({ name: 'rss', iconSize: 44, color: this.colors.primary })
      }
      .width(72)
      .height(72)
      .borderRadius(HMOS_RADIUS_SHEET)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
      .margin({ bottom: 16 })
      .animation({ duration: 150, curve: Curve.FastOutSlowIn })
      Text(this.vm.sources.length > 0
        ? '没有启用的订阅源\n在「订阅源管理」里启用'
        : this.vm.emptyText)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
    }
    .width('100%')
    .padding({ top: 96 })
    .alignItems(HorizontalAlign.Center)
  }

  /* ─────────── 长按菜单（置顶/编辑/登录/禁用源/删除，底部弹出对齐上游 ModalBottomSheet） ─────────── */
  /* ── sourceMenuSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  sourceMenuSheetContent() {

        this.menuItem('置顶', false, (): void => {
          this.runMenuAction('top');
  })
        this.menuItem('编辑', false, (): void => {
          this.runMenuAction('edit');
  })
        // 上游 rssSourceMenuGroups(hasLogin = !source.loginUrl.isNullOrBlank())：
        // 没配 loginUrl 的源不显示「登录」
        if (this.menuHasLogin) {
          this.menuItem('登录', false, (): void => {
            this.runMenuAction('login');
  })
   }
        this.menuItem(this.menuEnabled ? '禁用源' : '启用源', false, (): void => {
          this.runMenuAction('toggle');
  })
        this.menuItem('删除', true, (): void => {
          this.runMenuAction('delete');
  })

        // 取消
        Column() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .textAlign(TextAlign.Center)
            .width('100%')
   }
        .width('100%')
        .height(HMOS_TOUCH_TARGET_MIN + 8)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.menuUrl = '';
          this.menuName = '';
  })
        .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  menuItem(label: string, destructive: boolean, action: () => void) {
    Text(label)
      .fontSize(HMOS_FONT_BODY_L)
      .fontColor(destructive ? this.colors.error : this.colors.onSurface)
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD })
      .onClick(action).hoverEffect(HoverEffect.Highlight)
  }

  /** 菜单动作分发（先取出目标 url 再清菜单态，避免读已清空的 @State） */
  private runMenuAction(kind: string): void {
    const url: string = this.menuUrl;
    const name: string = this.menuName;
    this.menuUrl = '';
    if (url.length === 0) {
      return;
    }
    if (kind === 'top') {
      this.vm.setTop(url).then((): void => {
        this.afterVmChange();
      }).catch((e: Error) => {
        ToastHelper.short(`置顶失败：${e.message}`);
      });
    } else if (kind === 'edit') {
      const params: Record<string, ESObject> = { 'sourceUrl': url };
      const options: router.RouterOptions = { url: 'pages/RssSourceEditPage', params: params };
      router.pushUrl(options).catch((raw: ESObject): void => {
        ToastHelper.short('打开编辑器失败：' + `${raw}`);
      });
    } else if (kind === 'login') {
      // 复用通用登录页：列出配了 loginUrl 的订阅源 → WebView 打开 → 存 cookie
      const options: router.RouterOptions = {
        url: 'pages/SourceLoginPage', params: { 'type': 'rss' } as Record<string, ESObject>
      };
      router.pushUrl(options).catch((raw: ESObject): void => {
        ToastHelper.short('打开登录页失败：' + `${raw}`);
      });
    } else if (kind === 'toggle') {
      this.selfMutating = true;
      this.vm.toggleEnabled(url).then((): void => {
        this.selfMutating = false;
        this.afterVmChange();
      }).catch((e: Error) => {
        this.selfMutating = false;
        ToastHelper.short(`操作失败：${e.message}`);
      });
    } else if (kind === 'delete') {
      this.deleteUrl = url;
      this.deleteName = name;
    }
  }

  /* ─────────── 删除二次确认 ─────────── */
  /* ── deleteConfirmSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  deleteConfirmSheetContent() {
    Text(`确定删除「${this.deleteName}」？该源的已读记录与收藏一并移除。`)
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
          this.menuUrl = '';
          this.vm.deleteSource(url).then((): void => {
            this.afterVmChange();
          }).catch((e: Error) => {
            ToastHelper.short(`删除失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
  }
}
