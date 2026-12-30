/**
 * 主框架页：单个 HdsTabs + 原生悬浮胶囊底部导航（照 lxmusic 架构）。
 *
 * 6 个真实页面直接作为 HdsTabs 的 TabContent，bar 用 barOverlap(true) 悬浮在
 * 内容之上——只有一套 Tabs，不再叠「系统 Tabs(空壳) + 自绘/空壳 HdsTabs」两层，
 * 从根上消除空壳 TabContent 绘制的白底长方形。
 *
 * 沉浸材质只挂在 barFloatingStyle.systemMaterialEffect（真机能采样背后内容）；
 * 不声明 barBackgroundColor / gradientMask / barWidth，让 HDS 自己按胶囊算宽度。
 *
 * 底栏显隐靠 barHeight 在「胶囊高度 / 0」之间切换；contentPadding 跟着 navReserved
 * 归零，正文占满。侧边导航（大屏）用 vertical + barPosition.Start。
 *
 * 循环切页已放弃：HdsTabs 没有 onGestureSwipe 回调，到边界就停住。
 */
import { curves, router } from '@kit.ArkUI';
import { HdsTabs, HdsTabsController, hdsMaterial } from '@kit.UIDesignKit';
import { HomePage } from './HomePage';
import { RecommendPage } from './RecommendPage';
import { BookshelfPage } from './BookshelfPage';
import { DiscoveryPage } from './DiscoveryPage';
import { RssPage } from './RssPage';
import { MyPage } from './MyPage';
import { AppPrefs } from '../utils/AppPrefs';
import { MainTab, tabDefOf } from '../ui/BottomNav';
import {
  HMOS_NAV_FLOAT_RESERVED, HMOS_NAV_FLOAT_HEIGHT, HMOS_NAV_FLOAT_SIDE_MARGIN,
  HMOS_NAV_FLOAT_BOTTOM_GAP, HMOS_BREAKPOINT_SM, HMOS_GAP_CARD
} from '../theme/HmosTokens';
import { DataChangeBus } from '../core/DataChangeBus';
import { BreakpointObserver, BP_WIDTH } from '../theme/BreakpointObserver';
import { HIcon } from '../ui/HarmonyIcon';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { GlassScene } from '../theme/ImmersiveMaterialConfig';
import { MaterialPrefs } from '../theme/MaterialPrefs';
import { glassOn } from '../theme/MaterialBlur';
import { initAppIcon } from '../utils/AppIconManager';
import { APP_ICON_STORAGE_KEY, DEFAULT_APP_ICON_ID } from '../utils/AppIconManager';
import { showLaunchNotices, releaseLaunchNotices } from '../utils/LaunchNotice';
import { SplashOverlay } from '../components/SplashOverlay';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/**
 * 返回键代转（Tab 内页面是 @Component，框架不调它们的 onBackPress）。
 *   BACK_GUARD_KEY   = 1 表示当前 Tab 页有自绘浮层开着
 *   BACK_REQUEST_KEY = 自增计数器，每吃一次返回键 +1
 * 两个键与 MyPage 共用，改名字要两边一起改。
 */
const BACK_GUARD_KEY: string = 'dcb:backGuard';
const BACK_REQUEST_KEY: string = 'dcb:backRequest';

function defaultColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 悬浮小把手的尺寸与命中区（视觉做小、热区按规范撑到 ≥44vp） */
const HANDLE_W: number = 56;
const HANDLE_H: number = 30;

/** 页签总数（首页/推荐/书架/发现/订阅/我的），页码指示器要用 */
const TAB_COUNT: number = 6;

/** 页码指示器：切页后停留多久自动淡出（ms） */
const DOTS_HOLD_MS: number = 1100;

/** 页码指示器的圆点下标（模块级常量，避免每次 build 新建数组） */
const TAB_DOTS: number[] = [0, 1, 2, 3, 4, 5];

/** 启动闪屏每个进程只放一次，避免从子页返回主框架时重播 */
let splashPlayedInProcess: boolean = false;

/** HdsTabs 悬浮胶囊高度（与 HdsBottomNav 原常量一致） */
const HDS_BAR_H: number = 56;

@Entry
@Component
export struct MainTabsPage {
  /** 0 首页 / 1 推荐 / 2 书架 / 3 发现 / 4 订阅 / 5 我的；默认书架(2) */
  @State activeTab: number = 2;
  private controller: HdsTabsController = new HdsTabsController();
  /* ── 底栏显示与透明度（对照上游 show_bottom_nav / bottom_bar_opacity） ──
   * 用 @StorageLink 而不是 @State：这两个值是「主题」页里的开关/滑块改的，
   * 主框架一直活在路由器栈底，不会重建也不会重新 aboutToAppear。
   * 之前只读一次 preferences，于是调完开关必须杀进程才生效（真机反馈「调了不起作用」）。
   * 现在主题页改完直接写 AppStorage，这里立刻跟着变。 */
  @StorageLink('bottomNavVisible') @Watch('onNavVisibleChange') showBottomNav: boolean = true;
  @StorageLink('bottomNavOpacity') bottomNavOpacity: number = 100;

  /**
   * 临时唤出态：底栏被永久隐藏时，点悬浮小把手把导航栏弹簧式弹上来。
   * 与 showBottomNav 分开存：前者是「用户设置」，这个是「看一眼就走」的临时状态，
   * 不能写 preferences，也不能让正文留白跟着跳（弹出来时内容不该被顶上去）。
   */
  @State private navPeek: boolean = false;

  /** 用户选中的应用图标（启动闪屏与图标选择页同源） */
  @StorageLink(APP_ICON_STORAGE_KEY) appIconId: string = DEFAULT_APP_ICON_ID;
  /** 冷启动闪屏：显示选中图标的圆环放大动画，结束后移除 */
  @State private showSplash: boolean = true;

  /** 主题色板：小把手/遮罩跟页面同源（换肤后立刻跟上） */
  @StorageLink(APP_COLOR_SCHEME_KEY) colors: Md3ColorScheme = defaultColors();

  /** 系统手势条高度（小把手要压在它上面，不能被手势条盖住） */
  @StorageLink('navigationBarHeightVp') private navInset: number = 0;

  /**
   * 页码指示器是否可见。
   * 只在「隐藏底栏 + 滑动切页」时短暂出现：导航条没了，
   * 「滑到第几页」失去参照，纯靠内容判断容易迷路。
   */
  @State private dotsVisible: boolean = false;
  /** 指示器应该淡出的时间点（时间戳），逐帧滑动只更新时间戳、不反复建定时器 */
  private dotsHideAt: number = 0;

  /** 用户在「主题」页重新打开底栏时，临时唤出态要一起清掉，否则遮罩会一直留着 */
  onNavVisibleChange(): void {
    if (this.showBottomNav && this.navPeek) {
      this.navPeek = false;
    }
  }

  /**
   * 从任意子页（导入、搜索、书源、设置…）返回主框架时唯一会触发的地方。
   *
   * 5 个 Tab 页都是 @Component，冻结在 TabContent 里：
   * `aboutToAppear` 只在首次创建时跑一次，切 Tab 不重建，它们自己写的
   * `onPageShow` 也不会被调用。所以「重新可见」这个信号必须由这里下发，
   * 子页用 @StorageLink 收到后自行决定要不要重新查库。
   *
   * 首次进入也会触发一次，但那时各 Tab 的 aboutToAppear 刚跑完，
   * 子页侧有一次性的首帧跳过来避免重复查询（见各自的 firstShow 标记）。
   */
  onPageShow(): void {
    DataChangeBus.bumpTabRevisible();
    // 回到主框架时对一次底栏偏好：主题页/备份恢复可能改过 preferences
    this.loadNavPrefs();
    // 底栏重新打开后临时唤出态没有意义了（遮罩不能跟着回来）
    if (this.showBottomNav && this.navPeek) {
      this.navPeek = false;
    }
  }

  aboutToAppear(): void {
    this.loadNavPrefs();
    // 启动时恢复用户选中的应用图标（写 AppStorage，供图标选择页标记当前项）
    initAppIcon(getContext(this)).catch((): void => {});
    // 版本升级后首次启动弹出更新说明的兜底入口（Ability 层已先调用，内部单飞防重）
    showLaunchNotices(this.getUIContext(), getContext(this)).catch((): void => {});
    // 启动闪屏只在冷启动首次进入主框架时播放一次
    this.showSplash = !splashPlayedInProcess;
    splashPlayedInProcess = true;
    // 断点观察器：把窗口宽度发布到 AppStorage，供各页 @StorageProp(BP_WIDTH) 响应式使用。
    // 放在这里而不是 EntryAbility：px2vp() 依赖 UI 上下文。
    BreakpointObserver.install();
    const p: ESObject = router.getParams() as ESObject;
    if (p !== null && p !== undefined) {
      const idx: ESObject = p['tab'];
      if (typeof idx === 'number') {
        this.activeTab = idx as number;
      }
    }
  }

  /** 读取底栏偏好：preferences → AppStorage（@StorageLink 字段随之更新） */
  private loadNavPrefs(): void {
    const ctx = getContext(this);
    AppPrefs.getNumber(ctx, 'showBottomNav', 1).then((v: number): void => {
      AppStorage.setOrCreate<boolean>('bottomNavVisible', v !== 0);
    }).catch((raw: ESObject): void => {
      console.error('[MainTabsPage] 底栏开关读取失败: ' + `${raw}`);
    });
    AppPrefs.getNumber(ctx, 'bottomNavOpacity', 100).then((v: number): void => {
      AppStorage.setOrCreate<number>('bottomNavOpacity', v);
    }).catch((raw: ESObject): void => {
      console.error('[MainTabsPage] 底栏透明度读取失败: ' + `${raw}`);
    });
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 发布 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 大屏是否改用侧边竖排导航。
   * 平板/折叠屏展开后底部通栏离拇指太远，系统规范是侧边栏；
   * 阈值与 HmosTokens 的 HMOS_BREAKPOINT_SM 一致（600vp）。
   */
  private isSideNav(): boolean {
    return this.winWidth >= HMOS_BREAKPOINT_SM;
  }

  /** 底栏隐藏时正文可占满，预留高度随之归零 */
  private navReserved(): number {
    return this.showBottomNav ? HMOS_NAV_FLOAT_RESERVED : 0;
  }

  /** 底栏此刻是否可见（用户开关 或 临时唤出） */
  private navShown(): boolean {
    return this.showBottomNav || this.navPeek;
  }

  /**
   * 底栏不透明度。
   * 临时唤出时兜一个 0.94 的下限：用户把透明度调到 30% 再隐藏底栏，
   * 弹出来的若还是 30%，等于「弹了个看不见的东西」，点完更迷惑。
   */
  private navAlpha(): number {
    if (!this.navShown()) {
      return 0;
    }
    const a: number = this.bottomNavOpacity / 100;
    return this.navPeek ? Math.max(a, 0.94) : a;
  }

  /**
   * 底栏位移：常驻挂载 + 用 translate 移出屏幕，靠它做弹簧式进出。
   * 之所以不写 `if (navShown)` 直接挂载/卸载：新建的节点没有「上一帧」可言，
   * 弹簧曲线只能在已存在的属性上跑，卸载式实现只能得到硬切。
   */
  private navOffset(): TranslateOptions {
    if (this.navShown()) {
      return { x: 0, y: 0 };
    }
    if (this.isSideNav()) {
      return { x: -(HMOS_NAV_FLOAT_HEIGHT + HMOS_NAV_FLOAT_SIDE_MARGIN + 32), y: 0 };
    }
    return { x: 0, y: HMOS_NAV_FLOAT_HEIGHT + HMOS_NAV_FLOAT_BOTTOM_GAP + 24 };
  }

  /** 弹出/收起底栏（弹簧曲线；两处入口共用，保证手感一致） */
  private setNavPeek(open: boolean): void {
    if (this.navPeek === open) {
      return;
    }
    this.getUIContext().animateTo({
      // springMotion(response, dampingFraction)：响应 0.45s、阻尼 0.82，
      // 略欠阻尼 —— 弹上来有一下轻微回弹，这是「弹簧式」的关键，纯 ease 做不出来
      curve: curves.springMotion(0.45, 0.82)
    }, () => {
      this.navPeek = open;
    });
  }

  /**
   * 侧边导航模式下正文要留的**左侧宽度**（vp）。
   *
   * `HMOS_NAV_FLOAT_RESERVED`(76) 是给底部横条的「高度预留」，竖排时不够：
   * 竖条自身 64vp + 左边距 24vp = 88vp，再留 16vp 呼吸位，否则空态文案会被压住
   * （真机平板截图实测：导航压住「书架是空的」和「添加」按钮）。
   */
  private sideNavReserved(): number {
    if (!this.showBottomNav) {
      return 0;
    }
    return HMOS_NAV_FLOAT_HEIGHT + HMOS_NAV_FLOAT_SIDE_MARGIN + HMOS_GAP_CARD;
  }

  /**
   * 正文避让。
   * 横排底栏不再用 padding 把内容截断在胶囊上方——那样内容区和胶囊之间会露出
   * 一段纯背景色（用户反馈「被遮住」）。照 lxmusic：内容铺满到屏幕底，胶囊用
   * barOverlap 浮在内容之上，最后一项的避让由各页面 Scroll 内容自己的底部 padding
   * 承担（MyPage 已有 88vp，其余页面同理）。
   * 侧边导航仍需左侧让位（竖条会压住内容）。
   */
  private contentPadding(): Padding {
    const pad: Padding = {};
    if (this.isSideNav()) {
      pad.left = this.sideNavReserved();
    }
    return pad;
  }

  /** Tabs 下标 → 我们的 MainTab 枚举（两者顺序一致，但仍显式转换） */
  private tabOfIndex(i: number): MainTab {
    if (i === 0) {
      return MainTab.HOME;
    }
    if (i === 1) {
      return MainTab.RECOMMEND;
    }
    if (i === 2) {
      return MainTab.SHELF;
    }
    if (i === 3) {
      return MainTab.DISCOVERY;
    }
    if (i === 4) {
      return MainTab.RSS;
    }
    return MainTab.MINE;
  }

  private indexOfTab(tab: MainTab): number {
    if (tab === MainTab.HOME) {
      return 0;
    }
    if (tab === MainTab.RECOMMEND) {
      return 1;
    }
    if (tab === MainTab.SHELF) {
      return 2;
    }
    if (tab === MainTab.DISCOVERY) {
      return 3;
    }
    if (tab === MainTab.RSS) {
      return 4;
    }
    return 5;
  }

  /**
   * 点亮页码指示器（切页时调用）。
   * 每次只更新时间戳：真正建定时器只在「由不可见变可见」那一刻，
   * 否则连续切页会反复创建/销毁定时器。
   */
  private flashDots(): void {
    if (this.showBottomNav) {
      return;
    }
    this.dotsHideAt = Date.now() + DOTS_HOLD_MS;
    if (this.dotsVisible) {
      return;
    }
    this.dotsVisible = true;
    this.scheduleDotsHide();
  }

  /** 到点收掉指示器；期间又被滑动续命就按新的时间点再等一轮 */
  private scheduleDotsHide(): void {
    const remain: number = this.dotsHideAt - Date.now();
    setTimeout((): void => {
      if (Date.now() < this.dotsHideAt) {
        this.scheduleDotsHide();
        return;
      }
      this.dotsVisible = false;
    }, remain > 0 ? remain : 0);
  }

  /**
   * 唤出态「点击空白收起」层的高度：屏高减去底部悬浮胶囊 + 手势条区。
   * 底部这段不铺点击层，让点击穿透到 HdsTabs 的 bar，否则点 tab 会变成收起导航。
   */
  private peekClickZoneHeight(): string {
    const reserved: number = HDS_BAR_H + (this.navInset > 0 ? this.navInset : 12) + 8;
    return `calc(100% - ${reserved}vp)`;
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 单套 HdsTabs 直接承载 6 个真实页面；bar 悬浮在内容之上。
      // 不再叠「系统 Tabs(空壳) + HdsBottomNav(空壳 TabContent)」两层——
      // 空壳 TabContent 会绘制背景色，正是胶囊下方多余长方形的来源。
      HdsTabs({ index: this.activeTab, controller: this.controller }) {
        TabContent() {
          Column() {
            HomePage({ isActive: this.activeTab === 0 })
          }
          .width('100%').height('100%')
          .padding(this.contentPadding())
        }
        .tabBar(this.tabItem(0))

        TabContent() {
          Column() {
            RecommendPage({ isActive: this.activeTab === 1 })
          }
          .width('100%').height('100%')
          .padding(this.contentPadding())
        }
        .tabBar(this.tabItem(1))

        TabContent() {
          Column() {
            BookshelfPage({ isActive: this.activeTab === 2 })
          }
          .width('100%').height('100%')
          .padding(this.contentPadding())
        }
        .tabBar(this.tabItem(2))

        TabContent() {
          Column() {
            DiscoveryPage({ isActive: this.activeTab === 3 })
          }
          .width('100%').height('100%')
          .padding(this.contentPadding())
        }
        .tabBar(this.tabItem(3))

        TabContent() {
          Column() {
            RssPage({ isActive: this.activeTab === 4 })
          }
          .width('100%').height('100%')
          .padding(this.contentPadding())
        }
        .tabBar(this.tabItem(4))

        TabContent() {
          Column() {
            MyPage({ isActive: this.activeTab === 5 })
          }
          .width('100%').height('100%')
          .padding(this.contentPadding())
        }
        .tabBar(this.tabItem(5))
      }
      .barMode(BarMode.Fixed)
      .barPosition(BarPosition.End)
      .vertical(false)
      .barOverlap(true)
      // 左右滑动切页始终开启；子组件横向 Scroll/List 优先消费手势
      .scrollable(true)
      // 底栏显隐：隐藏时把胶囊高度收成 0（HdsTabs 的 bar 无法单独 translate）
      .barHeight(this.navShown() ? HDS_BAR_H : 0)
      // 悬浮胶囊沉浸材质：档位与其它玻璃组件统一；不声明 barWidth / gradientMask /
      // barBackgroundColor —— 让 HDS 自己按胶囊算宽度、不给页面多铺一层底色。
        .barFloatingStyle({
          systemMaterialEffect: {
            materialType: glassOn(GlassScene.BOOKSHELF_BOTTOM_NAV, MaterialPrefs.current())
              ? hdsMaterial.MaterialType.IMMERSIVE
              : hdsMaterial.MaterialType.NONE,
            materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
          }
        })
        .zIndex(1)
      .onChange((index: number): void => {
        this.activeTab = index;
        // 切 Tab 不会重建 TabContent 里的组件，数据可能已旧，这里通知
        DataChangeBus.bumpTabRevisible();
        // 隐藏底栏时点亮页码指示器
        this.flashDots();
      })
      .width('100%')
      .height('100%')

      // 临时唤出时的遮罩拆两层（2026-12-11 回归修复）：
      // 之前遮罩 zIndex(2) 全屏带 onClick，把 HdsTabs(zIndex=1) 的悬浮胶囊也盖住了，
      // 点底栏 tab 落到了遮罩上 → 变成「收起导航」而非切页。拆成：
      //   ① 全屏视觉遮罩只负责变暗，hitTest=None 让点击穿透到底栏；
      //   ② 透明点击层只覆盖内容区（底部避开悬浮胶囊 + 手势条），点空白才收起。
      if (this.navPeek && !this.showBottomNav) {
        Column()
          .width('100%')
          .height('100%')
          // 第二梯队：硬编码 0x33000000 → 主题 scrim token + 20% 透明度，暗色主题下同步跟随
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.scrim, 0.2))
        .hitTestBehavior(HitTestMode.None)
        .zIndex(2)
          .transition(TransitionEffect.OPACITY.animation({ duration: 160, curve: Curve.EaseOut }))

        Column()
          .width('100%')
          .height(this.peekClickZoneHeight())
          .position({ x: 0, y: 0 })
          .onClick((): void => {
            this.setNavPeek(false);
          })
          .zIndex(3)
      }

      // 页码指示器：只在隐藏底栏时短暂浮现（切页后由 flashDots 点亮）
      if (!this.showBottomNav && !this.navPeek) {
        Column() {
          this.pageDots()
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(HorizontalAlign.Center)
        .padding({ bottom: (this.navInset > 0 ? this.navInset : 12) + 6 + HANDLE_H + 14 })
        // 恢复自动隐藏：常驻 0.55 会一直挂在页面上干扰阅读，用户反馈明确。
        // 现在只在滑动切页后由 flashDots() 点亮 DOTS_HOLD_MS，到点自动淡出；
        // 层级修复 zIndex(2) 保留，避免「闪了也被内容盖住」。
        .opacity(this.dotsVisible ? 1 : 0)
        .animation({ duration: 180, curve: Curve.EaseOut })
        .hitTestBehavior(HitTestMode.None)
        .zIndex(2)
      }

      // 悬浮小把手：底栏隐藏时唯一能把它叫回来的入口
      if (!this.showBottomNav && !this.navPeek) {
        Column() {
          this.navHandle()
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(HorizontalAlign.Center)
        .padding({ bottom: (this.navInset > 0 ? this.navInset : 12) + 6 })
        .hitTestBehavior(HitTestMode.Transparent)
        // 层级修复：浮层需高于 HdsTabs(zIndex=1)，否则被内容盖住、点击落到书封上
        .zIndex(2)
      }

      // 启动闪屏：最后挂载、最高层级，盖住主框架；动画结束后放行更新说明首弹
      if (this.showSplash) {
        SplashOverlay({
          iconId: this.appIconId,
          onDone: (): void => {
            this.showSplash = false;
            releaseLaunchNotices();
          }
        }).zIndex(3000)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }

  /** 底部胶囊单项：图标 + 文字，选中态用实心图标 + 主色（原 HdsBottomNav.tabItem 搬来） */
  @Builder
  tabItem(index: number) {
    Column({ space: 4 }) {
      HIcon({
        name: this.tabIconOf(index),
        iconSize: 24,
        color: this.activeTab === index ? this.colors.primary : this.colors.onSurfaceVariant
      })
      Text(tabDefOf(this.tabOfIndex(index)).label)
        .fontSize(12)
        .fontColor(this.activeTab === index ? this.colors.primary : this.colors.onSurfaceVariant)
        .fontWeight(this.activeTab === index ? FontWeight.Medium : FontWeight.Normal)
        .maxLines(1)
    }
    .width(64)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .accessibilityDescription(tabDefOf(this.tabOfIndex(index)).label)
    .scale({ x: this.activeTab === index ? 1.0 : 0.92, y: this.activeTab === index ? 1.0 : 0.92 })
    .opacity(this.activeTab === index ? 1.0 : 0.78)
    .animation({ duration: 150, curve: Curve.FastOutSlowIn })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
  }

  /** 当前该显示的图标名：选中且有实心图标则用实心，否则用默认 */
  private tabIconOf(index: number): string {
    const def = tabDefOf(this.tabOfIndex(index));
    return this.activeTab === index && def.iconSelected.length > 0 ? def.iconSelected : def.icon;
  }

  /**
   * 唤出态下按返回键先收导航（而不是直接退出应用）。
   * @returns true = 事件已消费
   */
  onBackPress(): boolean {
    if (this.navPeek) {
      this.setNavPeek(false);
      return true;
    }
    // 子页自绘浮层代转：Tab 里的页面是 @Component，框架**不会**调用它们的 onBackPress。
    // 真机实测：反馈/赞助浮层开着时按返回键，应用直接退到桌面（浮层还留在屏幕上）。
    // 页面自己把「有浮层开着」写进 dcb:backGuard，这里看到就吃一次返回键、
    // 并自增 dcb:backRequest，由页面 @Watch 收到后关掉最上层浮层。
    if (AppStorage.get<number>(BACK_GUARD_KEY) === 1) {
      const cur: number | undefined = AppStorage.get<number>(BACK_REQUEST_KEY);
      AppStorage.setOrCreate(BACK_REQUEST_KEY, (cur === undefined ? 0 : cur) + 1);
      return true;
    }
    return false;
  }

  /**
   * 页码指示器：6 个点，当前页拉成胶囊（MD3 指示器语言）。
   * 只负责「我在第几页」，不做点击切换——点它切页会与内容区手势打架。
   */
  @Builder
  pageDots() {
    Row({ space: 6 }) {
      ForEach(TAB_DOTS, (i: number) => {
        Row()
          .width(i === this.activeTab ? 16 : 5)
          .height(5)
          .borderRadius(4)
          .backgroundColor(i === this.activeTab
            ? this.colors.primary
            : Md3ColorScheme.withAlpha(this.colors.onSurface, 0.22))
          .animation({ duration: 180, curve: Curve.EaseOut })
      }, (i: number) => `${i}`)
    }
    // 第二梯队：左右内边距 11 → HMOS_GAP_CARD(12) token，纳入 4vp 间距网格
    .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 8, bottom: 8 })
    .borderRadius(8)
    .backgroundColor(this.colors.surfaceContainerHigh)
    .border({ width: 1, color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.10) })
    .shadow({ radius: 12, color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.18), offsetX: 0, offsetY: 3 })
    .accessibilityDescription(`第 ${this.activeTab + 1} 页，共 ${TAB_COUNT} 页`)
  }

  /**
   * 悬浮小把手。
   *
   * 隐藏底栏后原本没有任何切 Tab 的办法（在书架/发现页关掉就「卡」在当前页，
   * 只能绕到「我的 → 主题」再打开），这里给一个常驻底部中央的小胶囊兜底。
   * 可见性修复：真正的问题是 HdsTabs(zIndex=1) 盖住浮层，已用 zIndex(2) 解决；
   * 底色不再靠「强调色」跟背景拉开差距——现与页码指示器统一 surfaceContainerHigh，
   * 同为 MD3 主题 token，深浅主题/自定义配色自动跟随；图标用主题 primary 保留辨识度，
   * 边框、阴影同款，两个底部浮层视觉成一套。形态仍是极简胶囊、热区按规范 44vp。
   */
  @Builder
  navHandle() {
    Column() {
      HIcon({ name: 'chevron_up', iconSize: 20, color: this.colors.primary })
    }
    .width(HANDLE_W)
    .height(HANDLE_H)
    .justifyContent(FlexAlign.Center)
    .borderRadius(HANDLE_H / 2)
    .backgroundColor(this.colors.surfaceContainerHigh)
    .border({ width: 1, color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.10) })
    .shadow({ radius: 12, color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.18), offsetX: 0, offsetY: 3 })
    // 视觉小、热区大：视觉 56×30，命中区扩到 80×46
    .responseRegion({ x: -12, y: -8, width: HANDLE_W + 24, height: 46 })
    .accessibilityDescription('显示底部导航')
    .stateStyles({ pressed: { opacity: 0.6 } })
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.scale({ x: 0.85, y: 0.85 }))
      .animation({ duration: 180, curve: Curve.EaseOut }))
    .onClick((): void => {
      this.setNavPeek(true);
    })
  }
}
