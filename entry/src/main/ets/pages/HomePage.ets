/**
 * 首页 —— 阅读仪表盘。
 *
 * **逐项对照** legado-with-MD3 上游（本地参考 /vol2/1000/legado-ref）：
 *   app/src/main/java/io/legado/app/ui/main/home/HomeScreen.kt（1463 行）
 *   卡片顺序与真机截图一致：最近阅读 → 累计阅读/阅读时长（带图标并排）
 *   → 今日阅读目标（环形进度 + 铅笔编辑）→ WebDAV 备份（显示最近备份时间）
 *
 * 文案（取自上游 values-zh-rCN/strings.xml）：
 *   home（首页）、home_recent_reading（最近阅读）、home_no_recent_reading（暂无阅读记录）
 *   home_total_read_books（累计阅读）+ unit_books（本）
 *   home_total_reading_time（阅读时长）+ unit_hours（小时）
 *   home_dashboard_settings（首页组件，截图里是齿轮按钮）
 *   今日阅读目标卡与 WebDAV 卡片文案按截图对齐。
 *
 * 数据来源：
 *   · viewmodel/HomeViewModel.ets → ReadRecordDao 的四个统计查询（此前孤儿，本次接线）
 *   · 阅读目标与最近备份时间 → utils/AppPrefs.ets（preferences 落盘，重启不丢）
 *
 * HarmonyOS 7 规范落地：左右边缘 16vp、区块间距 24vp、卡片圆角 16vp、触控 ≥44vp、
 * 顶部标题栏沉浸光感 ULTRA_THIN、数字用 Display 档、圆形按钮 36vp。
 */
import { router, SymbolGlyphModifier, promptAction } from '@kit.ArkUI';
import { HdsNavigation, HdsNavigationTitleMode, ScrollEffectType, hdsMaterial } from '@kit.UIDesignKit';
import { picker } from '@kit.CoreFileKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { ToastHelper } from '../ui/ToastHelper';
import {
  HomeCardId, HomeCardLayout, HOME_CARD_TITLES, defaultHomeLayout,
  loadHomeLayout, saveHomeLayout
} from '../viewmodel/HomeCardLayout';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_DISPLAY_S, HMOS_FONT_SUBTITLE_L, HMOS_FONT_TITLE_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE, HMOS_NAV_FLOAT_RESERVED, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD,
  HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HomeViewModel } from '../viewmodel/HomeViewModel';
import { PriceSum } from '../core/bookmeta/DoubanPriceAggregator';
import { formatPriceSum } from '../core/bookmeta/BookPrice';
import { BackupViewModel, DefaultBackupDataPort, MemoryBackupFilePort,
  DefaultWebDavPort } from '../viewmodel/BackupViewModel';
import { BookSourceMergeMode } from '../backup/BookSourceIO';
import { WebDavEntry } from '../backup/BackupManager';
import { HomeRecentBookRow } from '../data/dao/ReadRecordDao';
import { HIcon } from '../ui/HarmonyIcon';
import { SettingsBridge, KEY_HIDE_RECENT } from '../utils/SettingsBridge';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/**
 * 第三层 A 试点开关：true = HdsNavigation 沉浸渐变顶栏，false = 普通 Navigation 顶栏。
 * 只影响首页顶栏，正文/卡片/弹层完全不变；回滚只需改成 false。
 */
const USE_HDS_TOP_BAR: boolean = true;

/** 顶部圆形按钮尺寸（对齐截图的圆形图标按钮） */
const CIRCLE_BTN_SIZE: number = 36;
/** 环形进度直径 */
const RING_SIZE: number = 132;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

interface StatCardParams {
  glyph: string;
  label: string;
  value: string;
  unit: string;
  /** 点击跳转目标（上游：书籍数→阅读记录，时长→阅读时长概览） */
  route: string;
}

@Component
export struct HomePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  /** HdsNavigation 顶栏所需导航栈（本页无子页跳转，仅作构造参数） */
  private navPathStack: NavPathStack = new NavPathStack();

  @State private vm: HomeViewModel = new HomeViewModel(null);
  // ArkUI 规则：@State 持有 @Observed 对象时，只有整体替换才触发刷新，
  // 对象内部属性变化感知不到（要 @ObjectLink，但那边得是子组件）。
  // 所以统计值在这里镜像一份自己的 @State，loadDashboard 之后同步过来。
  @State private stBooks: number = 0;
  /** 累计阅读书籍价格（豆瓣定价之和）：显示串 + 进度说明 */
  @State private stPriceText: string = '—';
  @State private stPriceHint: string = '';
  @State private stTimeValue: string = '0';
  @State private stTimeUnit: string = '分钟';
  @State private stTodayMin: number = 0;
  @State private stGoalRatio: number = 0;
  @State private stRecent: HomeRecentBookRow[] = [];
  /** 阅读目标编辑弹窗 */
  @State private showGoalEditor: boolean = false;
  /** 首页卡片布局（顺序 + 显隐） */
  @State private layout: HomeCardLayout = defaultHomeLayout();
  /** 组件管理面板是否展开 */
  @State private showLayoutSheet: boolean = false;
  /** 面板里的草稿（确认才落盘） */
  @State private draft: HomeCardLayout = defaultHomeLayout();
  @State private goalInput: string = '';

  /* ── 备份卡（对齐上游 WebDavBackupCard） ── */
  @State private bvm: BackupViewModel =
    new BackupViewModel(new DefaultBackupDataPort(), new MemoryBackupFilePort());
  /** 备份/恢复进行中 */
  @State private backupBusy: boolean = false;
  /** 备份目的地选择 Sheet */
  @State private showBackupSheet: boolean = false;
  /** 恢复来源选择 Sheet */
  @State private showRestoreSheet: boolean = false;
  /** 恢复二次确认（存待恢复的显示名） */
  @State private restoreConfirmName: string = '';
  /** 错误详情对话框文本（'' = 关闭） */
  @State private errorDetail: string = '';
  /** 备份/恢复进行到哪一步了（VM 通过回调上报） */
  /** 恢复结果明细（恢复成功后弹，别只给一句 toast） */
  @State private resultDetail: string = '';
  @State private progressText: string = '';
  /** 已经等了多久（秒）。有秒数用户才判断得出「在跑」还是「卡死了」 */
  @State private progressElapsed: number = 0;
  private progressTimer: number = -1;
  /** WebDAV 远端备份列表 */
  @State private wdList: string[] = [];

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
    this.bvm.setSourceMergeMode(BookSourceMergeMode.OVERWRITE);
    this.bvm.setPrefsContext(getContext(this) as common.UIAbilityContext);
    this.bvm.setWebDavPort(new DefaultWebDavPort());
    this.boot();
    const ctx = getContext(this) as common.UIAbilityContext;
    loadHomeLayout(ctx).then((l: HomeCardLayout) => {
      this.layout = l;
      this.draft = l.clone();
    }).catch((): void => {
      this.layout = defaultHomeLayout();
      this.draft = defaultHomeLayout();
    });
  }

  onPageShow(): void {
    if (this.vm.loadedOnce) {
      const ctx = getContext(this) as common.UIAbilityContext;
      this.vm.loadPrefs(ctx).then(() => this.vm.refresh()).then(() => {
        this.syncStats();
      }).catch((e: Error) => {
        ToastHelper.short(`刷新失败：${e.message}`);
      });
    }
  }

  /** 把 vm 里的统计值搬到页面 @State，否则界面读不到变化 */
  private syncStats(): void {
    this.stBooks = this.vm.totalReadBooks;
    this.stTimeValue = this.vm.totalTimeValue();
    this.stTimeUnit = this.vm.totalTimeUnit();
    this.stTodayMin = this.vm.todayMinutes();
    this.stGoalRatio = this.vm.goalRatio();
    this.stRecent = this.vm.recentBooks.slice();
    this.syncPrice();
    console.info('[HOMEST] sync books=' + this.stBooks + ' time=' + this.stTimeValue + this.stTimeUnit
      + ' today=' + this.stTodayMin + ' ratio=' + this.stGoalRatio);
  }

  /**
   * 价格卡的三态文案：
   *   · 还没查过任何一本      → 「—」+「待统计」
   *   · 正在后台补            → 「¥xx.xx」+「统计中 N/M」
   *   · 全部有结论            → 「¥xx.xx」+「N 本有定价 / 共 M 本」
   */
  private syncPrice(): void {
    const sum: PriceSum = this.vm.priceSum;
    if (sum.total === 0) {
      this.stPriceText = '—';
      this.stPriceHint = '暂无已读书籍';
      return;
    }
    this.stPriceText = `¥${formatPriceSum(sum.sum)}`;
    if (this.vm.priceLoading && sum.pending > 0) {
      this.stPriceHint = `统计中 ${sum.priced}/${sum.total}`;
    } else if (sum.priced === 0) {
      this.stPriceHint = '豆瓣无定价数据';
    } else if (sum.pending > 0) {
      this.stPriceHint = `${sum.priced} 本有定价 / 共 ${sum.total} 本`;
    } else {
      this.stPriceHint = `${sum.priced} 本有定价 / 共 ${sum.total} 本`;
    }
  }

  private boot(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    HomeViewModel.create().then((vm: HomeViewModel) => {
      this.vm = vm;
      return vm.loadPrefs(ctx);
    }).then(() => {
      return this.vm.loadDashboard();
    }).then(() => {
      this.syncStats();
      // 价格统计单独跑：先出缓存结果，再后台补豆瓣（网络慢也不拖首页）
      this.vm.onPriceUpdate = (): void => {
        this.syncPrice();
      };
      this.vm.loadPriceSum().then((): void => {
        this.syncPrice();
      }).catch((): void => {
      });
    }).catch((e: Error) => {
      ToastHelper.short(`首页数据加载失败：${e.message}`);
    });
  }

  private go(route: string): void {
    router.pushUrl({ url: route }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  /** 原生顶栏「更多」：用系统动作菜单承载原 bindMenu 的四项，保证原生命中层可点 */
  private showMoreMenu(): void {
    const b1: promptAction.Button = { text: '刷新数据', color: '#333333' };
    const b2: promptAction.Button = { text: '阅读目标', color: '#333333' };
    const b3: promptAction.Button = { text: '设置', color: '#333333' };
    const b4: promptAction.Button = { text: '备份与恢复', color: '#333333' };
    promptAction.showActionMenu({ title: '更多', buttons: [b1, b2, b3, b4] }).then((res: promptAction.ActionMenuSuccessResponse) => {
      switch (res.index) {
        case 0:
          this.vm.refresh().catch((e: Error) => {
            ToastHelper.short(`刷新失败：${e.message}`);
          });
          break;
        case 1:
          this.openGoalEditor();
          break;
        case 2:
          this.go('pages/SettingsPage');
          break;
        case 3:
          this.go('pages/BackupPage');
          break;
        default:
          break;
      }
    }).catch(() => {
      // 用户取消或无焦点，忽略
    });
  }

  /** 打开阅读目标编辑弹窗（预填当前目标） */
  private openGoalEditor(): void {
    this.goalInput = `${this.vm.readingGoalMinutes}`;
    this.showGoalEditor = true;
  }

  /** 保存阅读目标 */
  private saveGoal(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const n: number = Number(this.goalInput);
    if (!Number.isFinite(n) || n <= 0) {
      ToastHelper.short('请输入大于 0 的分钟数');
      return;
    }
    this.vm.saveReadingGoal(ctx, n).then((ok: boolean) => {
      if (ok) {
        this.showGoalEditor = false;
        ToastHelper.short(this.vm.lastMessage);
      } else {
        ToastHelper.short(this.vm.lastMessage);
      }
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.showGoalEditor) {
      this.showGoalEditor = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      if (USE_HDS_TOP_BAR) {
        // 第三层 A 试点：HdsNavigation 全原生沉浸渐变顶栏。
        // 标题与菜单全部走 HdsNavigation 原生接口：标题栏能真实采样滚动内容变色，
        // 菜单点击由原生命中层处理（自定义 stackBuilder 会被标题栏盖住点不动，真机实测）。
        HdsNavigation(this.navPathStack) {
          this.homeBody()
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
            // 对比度：两态都固定标题/图标色，避免系统按背景亮度自动翻转导致深底变深灰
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
            title: { mainTitle: '首页' },
            menu: {
              value: [
                {
                  content: {
                    // 原生 SymbolGlyph 不继承 menuStyle.iconColor：不显式上色时默认深色，
                    // 深色主题下图标与深底同色导致看不清。跟随主题 onSurfaceVariant。
                    icon: new SymbolGlyphModifier($r('sys.symbol.gearshape'))
                      .fontColor([this.colors.onSurfaceVariant]),
                    label: '首页组件',
                    action: (): void => {
                      this.draft = this.layout.clone();
                      this.showLayoutSheet = true;
                    }
                  }
                },
                {
                  content: {
                    icon: new SymbolGlyphModifier($r('sys.symbol.ellipsis_circle'))
                      .fontColor([this.colors.onSurfaceVariant]),
                    label: '更多',
                    action: (): void => { this.showMoreMenu(); }
                  }
                }
              ],
              maxCount: 2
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
          this.homeBody()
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

      if (this.showGoalEditor) {
        this.goalEditorOverlay()
      }

      if (this.showLayoutSheet) {
        this.layoutSheet()
      }

      // 操作进行中：显示「在做什么 + 等了多久」，用户不会以为点了没反应
      if (this.backupBusy) {
        this.progressOverlay()
      }

      if (this.resultDetail.length > 0) {
        this.resultDetailOverlay()
      } else if (this.errorDetail.length > 0) {
        this.errorDetailOverlay()
      } else if (this.restoreConfirmName.length > 0) {
        this.restoreConfirmOverlay()
      } else if (this.wdList.length > 0) {
        this.webDavListOverlay()
      } else if (this.showBackupSheet) {
        this.backupOptionSheet()
      } else if (this.showRestoreSheet) {
        this.restoreOptionSheet()
      }
    }
    .width('100%')
    .height('100%')
  }


  /* ═══════════ 首页组件管理（显隐 + 排序） ═══════════ */

  private titleOfCard(id: number): string {
    return id >= 0 && id < HOME_CARD_TITLES.length ? HOME_CARD_TITLES[id] : `卡片 ${id}`;
  }

  private applyLayout(): void {
    const next: HomeCardLayout = this.draft.clone();
    this.layout = next;
    this.showLayoutSheet = false;
    const ctx = getContext(this) as common.UIAbilityContext;
    saveHomeLayout(ctx, next).then((ok: boolean) => {
      ToastHelper.short(ok ? '首页布局已保存' : '保存失败，仅本次生效');
    });
  }

  @Builder
  layoutSheet() {
    Stack() {
      // 遮罩：点击关闭不保存
      Column()
        .width('100%')
        .height('100%')
        // colors.scrim 是全黑不透明 token，直接用会遮成纯黑（真机实测）；
        // 与项目其它弹层一致，取 32% alpha 才是标准模态遮罩。
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.scrim, 0.32))
        .onClick((): void => {
          this.showLayoutSheet = false;
        })

      Column() {
        Text('首页组件')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 4 })
        Text('开关控制显隐，箭头调整顺序')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 12 })

        ForEach(this.draft.order, (cardId: number, idx: number) => {
          Row() {
            Text(this.titleOfCard(cardId))
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurface)
              .layoutWeight(1)

            Stack() {
              HIcon({ name: 'arrow_up', iconSize: 18, color: this.colors.onSurface })
            }
              .width(32)
              .height(32)
              .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .borderRadius(HMOS_RADIUS_CARD)
              .backgroundColor(this.colors.surfaceContainerHigh)
              .opacity(idx === 0 ? 0.35 : 1)
              .accessibilityDescription('上移')
              .onClick((): void => {
                if (this.draft.moveUp(cardId)) {
                  this.draft = this.draft.clone();
                }
              })
              .hoverEffect(HoverEffect.Highlight)
            Stack() {
              HIcon({ name: 'arrow_down', iconSize: 18, color: this.colors.onSurface })
            }
              .width(32)
              .height(32)
              .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .borderRadius(HMOS_RADIUS_CARD)
              .backgroundColor(this.colors.surfaceContainerHigh)
              .margin({ left: 6 })
              .opacity(idx === this.draft.order.length - 1 ? 0.35 : 1)
              .accessibilityDescription('下移')
              .onClick((): void => {
                if (this.draft.moveDown(cardId)) {
                  this.draft = this.draft.clone();
                }
              })
              .hoverEffect(HoverEffect.Highlight)
            Toggle({ type: ToggleType.Switch, isOn: this.draft.isVisible(cardId) })
              .margin({ left: 10 })
              .onChange((on: boolean): void => {
                this.draft.setVisible(cardId, on);
                this.draft = this.draft.clone();
              })
          }
          .width('100%')
          .height(48)
          .alignItems(VerticalAlign.Center)
        }, (cardId: number) => `layout-${cardId}`)

        Row() {
          Text('恢复默认')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
            .height(40)
            .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .onClick((): void => {
              this.draft = defaultHomeLayout();
            })
            .hoverEffect(HoverEffect.Highlight)
          Button('保存')
            .buttonStyle(ButtonStyleMode.EMPHASIZED)
            .height(40)
            .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .layoutWeight(1)
            .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
            .onClick((): void => {
              this.applyLayout();
            })
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width('88%')
      .padding(HMOS_GAP_CARD)
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surfaceContainerLow)
    }
    .width('100%')
    .height('100%')
  }

  /* ─────────── 标题栏（首页 + 齿轮 + 更多） ─────────── */

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  /**
   * 顶部标题栏。
   *
   * 五个主页面（首页/书架/发现/订阅/我的）统一用自定义 Builder + 同一套
   * 字号（HMOS_FONT_TITLE_S / Medium / onSurface），不再混用系统字符串标题
   * —— 系统标题与自定义 Builder 的字号、左边距不同，肉眼就能看出高低错位。
   */
  /** 首页正文（普通 Navigation / HdsNavigation 两条分支共用，保持完全一致） */
  @Builder
  homeBody() {
    Column() {
      Scroll() {
        Column() {
          // 卡片按用户保存的顺序/显隐渲染（首页组件管理）
          ForEach(this.layout.order, (cardId: number) => {
            if (this.layout.isVisible(cardId)) {
              if (cardId === HomeCardId.RECENT) {
                if (!SettingsBridge.bool(KEY_HIDE_RECENT, false)) {
                  this.recentCard()
                }
              } else if (cardId === HomeCardId.STATS) {
                Row() {
                  this.statCard({ glyph: 'book', label: '累计阅读', value: `${this.stBooks}`, unit: '本',
                    route: 'pages/ReadRecordPage' })
                  Blank().width(HMOS_GAP_CARD)
                  this.statCard({ glyph: 'clock', label: '阅读时长', value: this.stTimeValue,
                    unit: this.stTimeUnit, route: 'pages/ReadRecordPage' })
                }
                .width('100%')
                .margin({ top: HMOS_GAP_CARD })

                this.priceCard()
              } else if (cardId === HomeCardId.GOAL) {
                this.goalCard()
              } else if (cardId === HomeCardId.BACKUP) {
                this.backupCard()
              }
            }
          }, (cardId: number) => `${cardId}-${this.layout.isVisible(cardId)}`)

          Blank().height(HMOS_GAP_SECTION)
        }
        .width('100%')
        // HdsNavigation 标题栏是覆盖式：首屏需让出 56vp 标题栏高度，否则标题压住首卡；
        // 滚动时后续卡片仍从标题栏下经过，触发沉浸渐变。普通 Navigation 分支不受影响。
        .padding({
          left: HMOS_MARGIN_SIDE,
          right: HMOS_MARGIN_SIDE,
          top: USE_HDS_TOP_BAR ? HMOS_TITLE_BAR_HEIGHT + HMOS_GAP_CARD : HMOS_GAP_CARD,
          // 内容铺满到屏幕底（胶囊浮在内容之上），但可滚动的最后一张卡片要能停在
          // 胶囊上方——底部留一段与胶囊等高的滚动空间，避免最下方按钮被胶囊挡住点不到。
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

  @Builder
  navTitle() {
    // 图标 + 标题：纯文字标题贴在屏幕最左边（真机实测约 7vp），比正文的 16vp
    // 还靠外，看起来像「顶到头」。补 8vp 内边距让标题块与正文左缘对齐。
    Row({ space: 6 }) {
      HIcon({ name: 'home', iconSize: 22, color: this.colors.primary })
      Text('首页')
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
      // 齿轮 = 首页组件（上游 home_dashboard_settings）
      // HIcon 渲染的是裸 SymbolGlyph，直接给它宽高只会撑开布局、字形不居中，
      // 圆形按钮场景必须 Stack 定框（与 DiscoveryPage.topBar 同款写法）。
      Stack() {
        HIcon({ name: 'gearshape', iconSize: 20, color: this.colors.onSurfaceVariant })
      }
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .alignContent(Alignment.Center)
        .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .accessibilityDescription('首页组件')
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick((): void => {
          this.draft = this.layout.clone();
          this.showLayoutSheet = true;
        })
        .hoverEffect(HoverEffect.Highlight)
      Stack() {
          HIcon({ name: 'more', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .alignContent(Alignment.Center)
        .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .accessibilityDescription('更多菜单')
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .bindMenu([
          { value: '刷新数据', action: () => {
            this.vm.refresh().catch((e: Error) => {
              ToastHelper.short(`刷新失败：${e.message}`);
            });
          } },
          { value: '阅读目标', action: () => {
            this.openGoalEditor();
          } },
          { value: '设置', action: () => {
            this.go('pages/SettingsPage');
          } },
          { value: '备份与恢复', action: () => {
            this.go('pages/BackupPage');
          } }
        ])
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /* ─────────── 最近阅读 ─────────── */

  @Builder
  recentCard() {
    Column() {
      // 卡片内标题：书签图标 + 最近阅读
      Row() {
        HIcon({ name: 'bookmark', iconSize: 16, color: this.colors.primary })
          .margin({ right: 6 })
        Text('最近阅读')
          .fontSize(HMOS_FONT_TITLE_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
        Blank()
      }
      .width('100%')
      .padding({ bottom: 10 })

      if (this.stRecent.length > 0) {
        // 第一本用大行展示（封面 + 大书名 + 作者）
        this.recentPrimary(this.stRecent[0])
        // 其余本用小封面横排（对齐截图统计卡上方的封面缩略图区）
        if (this.stRecent.length > 1) {
          Row() {
            ForEach(this.stRecent.slice(1, 5), (row: HomeRecentBookRow) => {
              this.recentThumb(row)
            }, (row: HomeRecentBookRow) => `${row.recordName}-${row.recordAuthor}`)
            Blank()
          }
          .width('100%')
          .margin({ top: 12 })
        }
      } else {
        Text('暂无阅读记录')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .padding({ top: 16, bottom: 16 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /** 最近在读的第一本：封面 + 书名 + 作者（上游此卡不带阅读进度） */
  @Builder
  recentPrimary(row: HomeRecentBookRow) {
    Row() {
      this.coverOf(row, 56, 76)
      Column() {
        Text(row.recordName)
          .fontSize(HMOS_FONT_TITLE_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(row.recordAuthor.length > 0 ? row.recordAuthor : '佚名')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 4 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 12 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .onClick((): void => {
      if (this.vm.canOpen(row)) {
        router.pushUrl({ url: 'pages/BookInfoPage', params: { bookUrl: row.bookUrl } })
          .catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
      } else {
        ToastHelper.short('该书已不在书架');
      }
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /** 其余最近阅读：小封面 + 单行书名 */
  @Builder
  recentThumb(row: HomeRecentBookRow) {
    Column() {
      this.coverOf(row, 44, 60)
      Text(row.recordName)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width(60)
        .margin({ top: 4 })
    }
    .width(60)
    .margin({ right: 12 })
    .onClick((): void => {
      if (this.vm.canOpen(row)) {
        router.pushUrl({ url: 'pages/BookInfoPage', params: { bookUrl: row.bookUrl } })
          .catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
      } else {
        ToastHelper.short('该书已不在书架');
      }
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /** 封面：有图用图，无图用首字占位 */
  @Builder
  coverOf(row: HomeRecentBookRow, w: number, h: number) {
    if (row.coverUrl.length > 0 || row.customCoverUrl.length > 0) {
      Image(row.customCoverUrl.length > 0 ? row.customCoverUrl : row.coverUrl)
        .width(w)
        .height(h)
        .borderRadius(HMOS_RADIUS_SMALL)
        .objectFit(ImageFit.Cover)
        .backgroundColor(this.colors.surfaceVariant)
    } else {
      Column() {
        Text(row.recordName.length > 0 ? row.recordName.substring(0, 1) : '?')
          .fontSize(HMOS_FONT_SUBTITLE_L)
          .fontColor(this.colors.onSecondaryContainer)
      }
      .width(w)
      .height(h)
      .borderRadius(HMOS_RADIUS_SMALL)
      .backgroundColor(this.colors.secondaryContainer)
      .justifyContent(FlexAlign.Center)
    }
  }

  /* ─────────── 统计卡片（左图标 + 标签 + 大数字 + 单位） ─────────── */

  // 参数必须是单个对象：@Builder 传多个值参数时是按值传递，参数变了
  // @Builder 内部不会重建 —— 首页统计会永远停在首帧的值。
  // 单参数传对象字面量才走按引用传递，才能跟着 @State 一起刷新。
  /**
   * 「累计阅读书籍价格」卡：独立一行（整宽），与上面两张等宽统计卡区分开。
   *
   * 数值来自已读书籍的豆瓣定价之和；豆瓣定价是网络数据，所以副标题要说明
   * 统计进度（「统计中」/「N 本有定价」），否则用户会以为数字不会变。
   */
  @Builder
  priceCard() {
    Row() {
      HIcon({
        name: 'book',
        iconSize: 20,
        color: this.colors.primary,
      })
      Column({ space: 2 }) {
        Text('累计阅读书籍价格')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
        Text(this.stPriceText)
          .fontSize(HMOS_FONT_TITLE_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
        if (this.stPriceHint.length > 0) {
          Text(this.stPriceHint)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 10 })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(MD3_RADIUS_LARGE)
    .backgroundColor(this.colors.surfaceContainer)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  statCard($$: StatCardParams) {
    Row() {
      Stack() {
        HIcon({ name: $$.glyph, iconSize: 20, color: this.colors.primary })
      }
      .width(28)
      .margin({ right: 8 })
      Column() {
        Text($$.label)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        Row() {
          Text($$.value)
            .fontSize(HMOS_FONT_DISPLAY_S)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.onSurface)
          Text($$.unit)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ left: 4, bottom: 4 })
          Blank()
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)
        .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .layoutWeight(1)
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .onClick((): void => {
      // 上游两张统计卡都可点：书籍数→阅读记录，时长→阅读时长概览
      if ($$.route.length > 0) {
        this.go($$.route);
      }
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /* ─────────── 今日阅读目标（环形进度 + 铅笔） ─────────── */

  @Builder
  goalCard() {
    Column() {
      Row() {
        HIcon({ name: 'dot_circle', iconSize: 16, color: this.colors.primary })
          .margin({ right: 6 })
        Text('今日阅读目标')
          .fontSize(HMOS_FONT_TITLE_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
        Blank()
        // 铅笔：编辑目标分钟数（Stack 定框让 SymbolGlyph 居中，同齿轮按钮）
        Stack() {
          HIcon({ name: 'square_and_pencil', iconSize: 16, color: this.colors.onSurfaceVariant })
        }
          .width(CIRCLE_BTN_SIZE)
          .height(CIRCLE_BTN_SIZE)
          .borderRadius(CIRCLE_BTN_SIZE / 2)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .accessibilityDescription('编辑阅读目标')
          .onClick((): void => {
            this.openGoalEditor();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')

      // 环形进度（Ring 全环；环内「已读 / 目标」+「分钟」）
      Stack() {
        Progress({ value: this.stGoalRatio, total: 100, type: ProgressType.Ring })
          .width(RING_SIZE)
          .height(RING_SIZE)
          .color(this.colors.primary)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
          .style({ strokeWidth: 12 })
        Column() {
          Text(this.vm.goalMainText())
            .fontSize(HMOS_FONT_TITLE_S)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.vm.goalReached() ? this.colors.primary : this.colors.onSurface)
            .textAlign(TextAlign.Center)
            .maxLines(1)
          Text('分钟')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 2 })
        }
        .width(RING_SIZE - 24)
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .height(RING_SIZE + 12)
      .margin({ top: 8 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── WebDAV 备份（显示最近备份时间） ─────────── */

  /**
   * WebDAV 备份卡 —— 对齐上游 WebDavBackupCard：
   * 显示最近备份时间 / 加载态 / 失败可重试，并给「备份」「恢复」两个动作入口
   * （上游点击后弹 BackupOptionSheet / RestoreOptionSheet 选目的地与来源）。
   */
  @Builder
  backupCard() {
    Column() {
      Row() {
        HIcon({ name: 'cloud', iconSize: 20, color: this.colors.primary })
        Column() {
          Text('WebDAV 备份')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onSurface)
            .width('100%')
          Text(this.backupStatusText())
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.vm.lastBackupAtMs > 0 ? this.colors.onSurfaceVariant : this.colors.error)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 8 })
        if (this.backupBusy) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(this.colors.primary)
        } else {
          HIcon({ name: 'chevron_right', iconSize: 18, color: this.colors.onSurfaceVariant })
        }
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN + 8)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.go('pages/BackupPage');
      })
      .hoverEffect(HoverEffect.Highlight)

      // 动作行：备份 / 恢复（上游 HomeIntent.BackupClick / RestoreClick）
      Row() {
        Text('立即备份')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .height(32)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
          .enabled(!this.backupBusy)
          .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .onClick((): void => {
            this.showBackupSheet = true;
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('恢复')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .height(32)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
          .margin({ left: 8 })
          .enabled(!this.backupBusy)
          .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .onClick((): void => {
            this.showRestoreSheet = true;
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .padding({ bottom: 10 })
    }
    .width('100%')
    .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 8 })
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /** 备份卡副标题：正常显示最近备份时间，失败时显示错误摘要（可点开详情） */
  private backupStatusText(): string {
    if (this.bvm.errorText.length > 0) {
      return '备份出错，点此查看详情';
    }
    return this.vm.backupText();
  }

  /* ─────────── 备份目的地 / 恢复来源 Sheet ─────────── */

  @Builder
  backupOptionSheet() {
    Column() {
      Column() {
        Text('备份到')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: HMOS_GAP_CARD, bottom: 8 })
        this.sheetRow('本地存储', '备份到应用私有目录', (): void => {
          this.doLocalBackup();
        })
        this.sheetRow('WebDAV', '上传到已配置的 WebDAV 服务器', (): void => {
          this.doWebDavBackup();
        })
        Text('取消')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.primary)
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)
          .onClick((): void => {
            this.showBackupSheet = false;
          })
          .hoverEffect(HoverEffect.Highlight)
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
    .onClick((): void => {
      this.showBackupSheet = false;
    })
  }

  @Builder
  restoreOptionSheet() {
    Column() {
      Column() {
        Text('恢复来源')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: HMOS_GAP_CARD, bottom: 8 })
        this.sheetRow('本地备份文件', '选择设备上的备份 JSON', (): void => {
          this.showRestoreSheet = false;
          this.pickLocalBackup();
        })
        this.sheetRow('WebDAV 上的备份', '从远端列表中选择', (): void => {
          this.showRestoreSheet = false;
          this.loadWebDavList();
        })
        Text('取消')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.primary)
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)
          .onClick((): void => {
            this.showRestoreSheet = false;
          })
          .hoverEffect(HoverEffect.Highlight)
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
    .onClick((): void => {
      this.showRestoreSheet = false;
    })
  }

  @Builder
  sheetRow(label: string, subtitle: string, action: () => void) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.colors.onSurface)
        .width('100%')
      Text(subtitle)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 2 })
    }
    .width('100%')
    .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 10, bottom: 10 })
    .onClick(action).hoverEffect(HoverEffect.Highlight)
  }

  /* ─────────── 备份 / 恢复动作 ─────────── */

  /** 开始一轮带进度的操作 */
  private beginProgress(first: string): void {
    this.progressText = first;
    this.progressElapsed = 0;
    this.stopProgressTimer();
    this.progressTimer = setInterval((): void => {
      this.progressElapsed = this.progressElapsed + 1;
    }, 1000);
  }

  /** 结束一轮操作（成功失败都要调，否则遮罩会一直盖着） */
  private endProgress(): void {
    this.stopProgressTimer();
    this.progressText = '';
    this.progressElapsed = 0;
  }

  private stopProgressTimer(): void {
    if (this.progressTimer >= 0) {
      clearInterval(this.progressTimer);
      this.progressTimer = -1;
    }
  }

  aboutToDisappear(): void {
    // 页面被销毁时把秒表停掉，否则定时器会一直跑
    this.stopProgressTimer();
  }

  private doLocalBackup(): void {
    this.showBackupSheet = false;
    this.backupBusy = true;
    this.beginProgress('正在准备备份…');
    this.bvm.createBackup(Date.now(), (step: string): void => {
      this.progressText = step;
    }).then((): void => {
      this.backupBusy = false;
      this.endProgress();
      if (this.bvm.errorText.length > 0) {
        this.errorDetail = this.bvm.errorText;
        return;
      }
      ToastHelper.short(this.bvm.toastText.length > 0 ? this.bvm.toastText : '备份完成');
      this.reloadBackupTime();
    }).catch((raw: ESObject): void => {
      this.backupBusy = false;
      this.endProgress();
      this.errorDetail = '本地备份失败：' + `${raw}`;
    });
  }

  private doWebDavBackup(): void {
    this.showBackupSheet = false;
    this.backupBusy = true;
    this.beginProgress('正在准备上传…');
    this.bvm.webDavBackup(Date.now(), (step: string): void => {
      this.progressText = step;
    }).then((): void => {
      this.backupBusy = false;
      this.endProgress();
      if (this.bvm.errorText.length > 0) {
        this.errorDetail = this.bvm.errorText;
        return;
      }
      ToastHelper.short(this.bvm.toastText.length > 0 ? this.bvm.toastText : 'WebDAV 备份完成');
      this.reloadBackupTime();
    }).catch((raw: ESObject): void => {
      this.backupBusy = false;
      this.endProgress();
      this.errorDetail = 'WebDAV 备份失败：' + `${raw}`;
    });
  }

  /** 选本地备份文件 → 预览 → 二次确认 → 恢复 */
  private pickLocalBackup(): void {
    const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['备份文件|.json'];
    documentPicker.select(options).then((uris: string[]): void => {
      if (uris.length === 0) {
        return;
      }
      this.backupBusy = true;
      this.beginProgress('正在读取备份文件…');
      this.bvm.previewBackup(uris[0], (step: string): void => {
        this.progressText = step;
      }).then((): void => {
        this.backupBusy = false;
        this.endProgress();
        if (!this.bvm.previewOk) {
          this.errorDetail = this.bvm.previewError.length > 0 ? this.bvm.previewError : '备份文件解析失败';
          return;
        }
        this.restoreConfirmName = this.bvm.previewDescribe;
      }).catch((raw: ESObject): void => {
        this.backupBusy = false;
        this.endProgress();
        this.errorDetail = '读取备份失败：' + `${raw}`;
      });
    }).catch((raw: ESObject): void => {
      this.errorDetail = '打开文件选择器失败：' + `${raw}`;
    });
  }

  /** 拉取 WebDAV 远端备份列表供选择 */
  private loadWebDavList(): void {
    this.backupBusy = true;
    this.beginProgress('正在连接 WebDAV…');
    // 先清空：留着上一轮的列表，用户会在新的 webDavCheck 还没回来时就去点，
    // 撞上 VM 的 busy 守卫（体感「点了没反应 / 说上一个操作还在进行」）
    this.wdList = [];
    this.bvm.webDavCheck().then((): void => {
      this.backupBusy = false;
      this.endProgress();
      if (this.bvm.errorText.length > 0) {
        this.errorDetail = this.bvm.errorText;
        return;
      }
      if (!this.bvm.wdChecked) {
        const why: string = this.bvm.wdCheckMessage.length > 0
          ? this.bvm.wdCheckMessage : this.bvm.wdLastError;
        if (why.length > 0) {
          this.errorDetail = why;
          return;
        }
      }
      const names: string[] = [];
      const entries: WebDavEntry[] = this.bvm.wdBackups;
      for (let i = 0; i < entries.length; i++) {
        names.push(entries[i].name);
      }
      this.wdList = names;
      if (names.length === 0) {
        ToastHelper.short('远端没有备份文件');
      }
    }).catch((raw: ESObject): void => {
      this.backupBusy = false;
      this.endProgress();
      this.errorDetail = '连接 WebDAV 失败：' + `${raw}`;
    });
  }

  private pickWebDavBackup(fileName: string): void {
    this.backupBusy = true;
    this.wdList = [];
    this.beginProgress('正在下载远端备份…');
    this.bvm.webDavPullPreview(fileName, (step: string): void => {
      this.progressText = step;
    }).then((): void => {
      this.backupBusy = false;
      this.endProgress();
      if (!this.bvm.previewOk) {
        // 依次退：预览原因 → 传输层原因 → 兜底。少退一层就会出现
        // 「界面上只有『远端备份解析失败』，真实原因其实已经拿到了」。
        let why: string = this.bvm.previewError;
        if (why.length === 0) {
          why = this.bvm.wdLastError;
        }
        this.errorDetail = why.length > 0 ? why : '远端备份解析失败（未取得原因，可再次尝试）';
        return;
      }
      this.restoreConfirmName = this.bvm.previewDescribe;
      this.wdList = [];
    }).catch((raw: ESObject): void => {
      this.backupBusy = false;
      this.endProgress();
      this.errorDetail = '下载备份失败：' + `${raw}`;
    });
  }

  private doRestore(): void {
    this.restoreConfirmName = '';
    this.backupBusy = true;
    this.beginProgress('正在恢复…');
    this.bvm.restore((step: string): void => {
      this.progressText = step;
    }).then((): void => {
      this.backupBusy = false;
      this.endProgress();
      if (this.bvm.errorText.length > 0) {
        this.errorDetail = this.bvm.errorText;
        return;
      }
      // 恢复是不可逆操作，结果必须逐类列出来（书源新增/更新/跳过、书架、书签…），
      // 原来这里只有一句 '恢复完成'，用户没法确认到底进去了多少。
      const detail: string = this.bvm.summary !== null ? this.bvm.summary.text() : '';
      if (detail.length > 0) {
        this.resultDetail = detail;
      } else {
        ToastHelper.short(this.bvm.toastText.length > 0 ? this.bvm.toastText : '恢复完成');
      }
      this.vm.loadPrefs(getContext(this) as common.UIAbilityContext)
        .then(() => this.vm.refresh()).then(() => this.syncStats()).catch((): void => {});
    }).catch((raw: ESObject): void => {
      this.backupBusy = false;
      this.endProgress();
      this.errorDetail = '恢复失败：' + `${raw}`;
    });
  }

  private reloadBackupTime(): void {
    this.vm.loadPrefs(getContext(this) as common.UIAbilityContext).then((): void => {
      this.vm.refresh().then(() => this.syncStats()).catch((): void => {});
    }).catch((): void => {});
  }

  /* ─────────── 恢复确认 / WebDAV 列表 / 错误详情 ─────────── */

  @Builder
  restoreConfirmOverlay() {
    Column() {
      Column() {
        Text('确认恢复')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(this.restoreConfirmName)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 4 })
        Text('恢复会按「覆盖」策略合并书源，书籍与替换规则一并写入。确定继续？')
          .fontSize(HMOS_FONT_CAPTION_M)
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
              this.restoreConfirmName = '';
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('恢复')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .margin({ left: 12 })
            .onClick((): void => {
              this.doRestore();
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
      this.restoreConfirmName = '';
    })
  }

  @Builder
  webDavListOverlay() {
    Column() {
      Column() {
        Text('选择远端备份')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: HMOS_GAP_CARD, bottom: 8 })
        List() {
          ForEach(this.wdList, (name: string): void => {
            ListItem() {
              Row() {
                Text(name)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.onSurfaceVariant })
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
              .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD })
              .accessibilityDescription('查看详情')
              .onClick((): void => {
                this.pickWebDavBackup(name);
              })
              .hoverEffect(HoverEffect.Highlight)
            }
            .accessibilityGroup(true)
          }, (name: string): string => name)
        }
        .constraintSize({ maxHeight: 320 })
        .scrollBar(BarState.Off)
        Text('取消')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.primary)
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)
          .onClick((): void => {
            this.wdList = [];
          })
          .hoverEffect(HoverEffect.Highlight)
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
    .onClick((): void => {
      this.wdList = [];
    })
  }

  @Builder
  progressOverlay() {
    Column() {
      Column() {
        LoadingProgress()
          .width(40)
          .height(40)
          .color(this.colors.primary)
        Text(this.progressText.length > 0 ? this.progressText : '正在处理…')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .textAlign(TextAlign.Center)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 14 })
        Text(`已等待 ${this.progressElapsed} 秒`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 8 })
      }
      .width(260)
      .padding({ left: 20, right: 20, top: 24, bottom: 24 })
      .borderRadius(MD3_RADIUS_LARGE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  @Builder
  resultDetailOverlay() {
    Column() {
      Column() {
        Text('恢复完成')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Scroll() {
          Text(this.resultDetail)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
        }
        .constraintSize({ maxHeight: 240 })
        .width('100%')
        .margin({ bottom: 16 })
        Row() {
          Text('关闭')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onSurfaceVariant)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .onClick((): void => {
              this.resultDetail = '';
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('复制')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .margin({ left: 12 })
            .onClick((): void => {
              pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN,
                this.resultDetail)).then((): void => {
                ToastHelper.short('已复制');
              }).catch((): void => {
                ToastHelper.short('复制失败');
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
      this.resultDetail = '';
    })
  }

  @Builder
  errorDetailOverlay() {
    Column() {
      Column() {
        Text('错误详情')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Scroll() {
          Text(this.errorDetail)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
        }
        .constraintSize({ maxHeight: 240 })
        .width('100%')
        .margin({ bottom: 16 })
        Row() {
          Text('关闭')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onSurfaceVariant)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .onClick((): void => {
              this.errorDetail = '';
              this.bvm.errorText = '';
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('复制')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .margin({ left: 12 })
            .onClick((): void => {
              pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN,
                this.errorDetail)).then((): void => {
                ToastHelper.short('已复制');
              }).catch((): void => {
                ToastHelper.short('复制失败');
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
      this.errorDetail = '';
      this.bvm.errorText = '';
    })
  }

  /* ─────────── 阅读目标编辑弹窗 ─────────── */

  @Builder
  goalEditorOverlay() {
    Column() {
      Column() {
        Text('今日阅读目标')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 4 })
        Text('设定每天想阅读的分钟数')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 16 })
        TextInput({ text: this.goalInput, placeholder: '例如 30' })
          .type(InputType.Number)
          .height(44)
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .onChange((v: string): void => {
            this.goalInput = v;
          })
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
              this.showGoalEditor = false;
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('保存')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .margin({ left: 12 })
            .onClick((): void => {
              this.saveGoal();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 16 })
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
      this.showGoalEditor = false;
    })
  }
}