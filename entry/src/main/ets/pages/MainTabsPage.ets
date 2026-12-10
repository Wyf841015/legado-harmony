/**
 * 主框架页：6 个 TabContent + 悬浮胶囊底部导航。
 *
 * 底部导航不再是系统页签条（系统 Tabs 的 bar 只能通栏贴边，做不出悬浮胶囊），
 * 改成 `barHeight(0)` 隐藏系统栏 + 叠一层自绘 BottomNav：
 *   · 内容延伸到屏幕底，从毛玻璃导航条下面透上来（悬浮设计的本意）
 *   · List 类页面用 contentEndOffset 留出导航条高度，滚到底时最后一项不被压住
 *
 * 左右滑动切页只在「用户隐藏了底栏」时开启，并且首尾循环（见 tryLoopAtEdge）。
 */
import { curves, router } from '@kit.ArkUI';
import { HomePage } from './HomePage';
import { RecommendPage } from './RecommendPage';
import { BookshelfPage } from './BookshelfPage';
import { DiscoveryPage } from './DiscoveryPage';
import { RssPage } from './RssPage';
import { MyPage } from './MyPage';
import { AppPrefs } from '../utils/AppPrefs';
import { BottomNav, MainTab } from '../ui/BottomNav';
import { HdsBottomNav } from '../ui/HdsBottomNav';
import {
  HMOS_NAV_FLOAT_RESERVED, HMOS_NAV_FLOAT_HEIGHT, HMOS_NAV_FLOAT_SIDE_MARGIN,
  HMOS_NAV_FLOAT_BOTTOM_GAP, HMOS_BREAKPOINT_SM, HMOS_GAP_CARD
} from '../theme/HmosTokens';
import { DataChangeBus } from '../core/DataChangeBus';
import { BreakpointObserver, BP_WIDTH } from '../theme/BreakpointObserver';
import { HIcon } from '../ui/HarmonyIcon';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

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

/** 页签总数（首页/推荐/书架/发现/订阅/我的），循环切页要用 */
const TAB_COUNT: number = 6;

/**
 * 边界循环的触发阈值，占屏宽比例。
 * 16% ≈ 58vp：太小则贴着边缘的手抖就会误切页，太大则用户拉不出反应。
 */
const LOOP_SWIPE_RATIO: number = 0.16;

/** 页码指示器：滑完停留多久自动淡出（ms） */
const DOTS_HOLD_MS: number = 1100;

/** 页码指示器的圆点下标（模块级常量，避免每次 build 新建数组） */
const TAB_DOTS: number[] = [0, 1, 2, 3, 4, 5];

/** 循环瞬切后恢复切换动画的延时（边界回弹约 300ms，留余量防重复触发） */
const LOOP_JUMP_LOCK_MS: number = 360;

/** Tabs 默认切换动画时长 */
const TAB_ANIM_MS: number = 300;

/**
 * 隔离试验开关：true = 用 HdsTabs 原生悬浮胶囊；false = 回滚到自绘 BottomNav。
 * 原生胶囊的沉浸材质能实时采样背后内容（自绘 backgroundBlurStyle 做不到），
 * 但 Tabs 内容与横滑循环逻辑仍由下面原 Tabs 承担，改动面只有这一处。
 */
const USE_HDS_BOTTOM_NAV: boolean = true;

@Entry
@Component
export struct MainTabsPage {
  /** 0 首页 / 1 推荐 / 2 书架 / 3 发现 / 4 订阅 / 5 我的；默认书架(2) */
  @State activeTab: number = 2;
  private controller: TabsController = new TabsController();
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

  /** 主题色板：小把手/遮罩跟页面同源（换肤后立刻跟上） */
  @StorageLink(APP_COLOR_SCHEME_KEY) colors: Md3ColorScheme = defaultColors();

  /** 系统手势条高度（小把手要压在它上面，不能被手势条盖住） */
  @StorageLink('navigationBarHeightVp') private navInset: number = 0;

  /**
   * 切换动画时长。
   * 常态 300ms；循环瞬切时临时改 0 —— 5→0 若带动画会「倒着」掠过中间 4 页，
   * 与手指方向相反，看起来像播放倒退。切完立刻恢复。
   */
  @State private tabAnimMs: number = TAB_ANIM_MS;

  /** 循环瞬切进行中：边界回弹还会继续回调，用它挡住重复触发 */
  private loopJumping: boolean = false;

  /**
   * 页码指示器是否可见。
   * 只在「隐藏底栏 + 正在滑动」时短暂出现：导航条没了，循环滑动又会让
   * 「滑到第几页」彻底失去参照，纯靠内容判断容易迷路。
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

  /** 正文避让：侧边导航让左边，底部导航让下边 */
  private contentPadding(): Padding {
    const pad: Padding = {};
    if (this.isSideNav()) {
      pad.left = this.sideNavReserved();
      return pad;
    }
    pad.bottom = this.navReserved();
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
   * 首尾循环判定（隐藏底栏、左右滑动切页时才生效）。
   *
   * Tabs **没有** loop 属性（那是 Swiper 的），系统只会在两端回弹。
   * 这里借 onGestureSwipe 逐帧回调自己兜一个循环：
   * extraInfo.currentOffset 是「当前页相对 Tabs 起点的偏移」，
   * 正常跟手时落在 [0, (n-1)*宽] 之间，**只有拉到边界才会越界**——
   * 首页继续往右拉为正、末页继续往左拉为负，所以直接看符号就能判断方向。
   *
   * @param index 当前页签下标
   * @param offset 当前页偏移（vp）
   */
  private tryLoopAtEdge(index: number, offset: number): void {
    if (this.showBottomNav || this.loopJumping) {
      return;
    }
    const base: number = this.winWidth > 0 ? this.winWidth : 360;
    const threshold: number = base * LOOP_SWIPE_RATIO;
    if (index === 0 && offset > threshold) {
      // 首页继续右拉 → 接到最后一页
      this.jumpLoopTo(TAB_COUNT - 1);
    } else if (index === TAB_COUNT - 1 && offset < -threshold) {
      // 末页继续左拉 → 接到首页
      this.jumpLoopTo(0);
    }
  }

  /**
   * 瞬切到另一端。
   *
   * 先关动画再切页：`animationDuration` 是声明式属性，改完要到下一帧才生效，
   * 所以 changeIndex 推迟一帧再调（16ms，用户无感），否则切页用的还是 300ms，
   * 5→0 会「倒着」掠过中间 4 页。
   */
  private jumpLoopTo(target: number): void {
    this.loopJumping = true;
    this.tabAnimMs = 0;
    setTimeout((): void => {
      this.controller.changeIndex(target);
      this.activeTab = target;
      setTimeout((): void => {
        this.tabAnimMs = TAB_ANIM_MS;
        this.loopJumping = false;
      }, LOOP_JUMP_LOCK_MS);
    }, 16);
  }

  /**
   * 点亮页码指示器（滑动中每帧调用）。
   * 每帧只更新时间戳：真正建定时器只在「由不可见变可见」那一刻，
   * 否则 60fps 下每秒要反复创建/销毁 60 个定时器。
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

  build() {
    Stack({ alignContent: this.isSideNav() ? Alignment.Start : Alignment.Bottom }) {
      Tabs({ barPosition: BarPosition.End, index: this.activeTab, controller: this.controller }) {
        TabContent() {
          Column() {
            HomePage({ isActive: this.activeTab === 0 })
          }
          .width('100%')
          .height('100%')
          // 侧边导航时留白改在左侧（否则内容会被竖条压住）
          .padding(this.contentPadding())
        }
        .tabBar('')

        TabContent() {
          Column() {
            RecommendPage({ isActive: this.activeTab === 1 })
          }
          .width('100%')
          .height('100%')
          .padding(this.contentPadding())
        }
        .tabBar('')

        TabContent() {
          Column() {
            BookshelfPage({ isActive: this.activeTab === 2 })
          }
          .width('100%')
          .height('100%')
          // 侧边导航时留白改在左侧（否则内容会被竖条压住）
          .padding(this.contentPadding())
        }
        .tabBar('')

        TabContent() {
          Column() {
            DiscoveryPage({ isActive: this.activeTab === 3 })
          }
          .width('100%')
          .height('100%')
          // 侧边导航时留白改在左侧（否则内容会被竖条压住）
          .padding(this.contentPadding())
        }
        .tabBar('')

        TabContent() {
          Column() {
            RssPage({ isActive: this.activeTab === 4 })
          }
          .width('100%')
          .height('100%')
          // 侧边导航时留白改在左侧（否则内容会被竖条压住）
          .padding(this.contentPadding())
        }
        .tabBar('')

        TabContent() {
          Column() {
            MyPage({ isActive: this.activeTab === 5 })
          }
          .width('100%')
          .height('100%')
          // 侧边导航时留白改在左侧（否则内容会被竖条压住）
          .padding(this.contentPadding())
        }
        .tabBar('')
      }
      .barMode(BarMode.Fixed)
      // 隐藏系统页签条：高度 0，改由下面自绘的悬浮胶囊承担导航
      .barHeight(0)
      /* ── 左右滑动切页：始终开启 ──
       * 用户要求：不管底栏是否显示，都能左右滑动切页。
       * 原先只在「已隐藏底栏」时开启（显式导航可见时把横滑当噪音），
       * 现在两种状态都允许 —— 导航可见时手势切页更快捷。
       * 子组件（横向 Scroll / List）优先消费横向手势，所以局部横滑区不受影响。 */
      .scrollable(true)
      /* 切换动画时长（循环瞬切时临时置 0，见 jumpLoopTo） */
      .animationDuration(this.tabAnimMs)
      /* 首尾循环：Tabs 没有 loop 属性，靠逐帧手势偏移自己判定（见 tryLoopAtEdge）。
       * 隐藏导航栏后看不到「已经到最后一页」的提示，滑到头继续滑应接到另一端，
       * 否则用户会以为只剩这几页或手势失灵。 */
      .onGestureSwipe((index: number, extraInfo: TabsAnimationEvent): void => {
        this.flashDots();
        this.tryLoopAtEdge(index, extraInfo.currentOffset);
      })
      .onChange((index: number) => {
        this.activeTab = index;
        // 切 Tab 不会重建 TabContent 里的组件，什么生命周期都不触发，
        // 所以切回来时「数据可能已经旧了」这件事只能在这里通知
        DataChangeBus.bumpTabRevisible();
      })
      .width('100%')
      .height('100%')

      // 临时唤出时的遮罩：把注意力收到导航上，点空白处收起。
      // 只在「用户已经隐藏底栏」时出现；正常模式点哪都是内容的，不该被拦。
      if (this.navPeek && !this.showBottomNav) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(0x33000000)
          .onClick((): void => {
            this.setNavPeek(false);
          })
          .transition(TransitionEffect.OPACITY.animation({ duration: 160, curve: Curve.EaseOut }))
      }

      // 底栏常驻挂载：靠 opacity + translate 做弹簧式进出（见 navOffset 的注释）
      Column() {
        // 隔离试验：原生 HdsTabs 胶囊与自绘 BottomNav 二选一。
        // 大屏侧边导航仍走自绘竖排（HdsTabs 只验证了横排胶囊形态）。
        if (USE_HDS_BOTTOM_NAV && !this.isSideNav()) {
          HdsBottomNav({
            current: this.tabOfIndex(this.activeTab),
            onSelect: (tab: MainTab): void => {
              const i: number = this.indexOfTab(tab);
              if (i !== this.activeTab) {
                this.controller.changeIndex(i);
                this.activeTab = i;
              }
              // 选完就收起：唤出本来只是「借一步用一下导航」
              this.setNavPeek(false);
            }
          })
        } else {
          BottomNav({
            current: this.tabOfIndex(this.activeTab),
            // colors 由 BottomNav 自己 @StorageLink 全局色板（父组件不传，见其注释）
            vertical: this.isSideNav(),
            onSelect: (tab: MainTab): void => {
              const i: number = this.indexOfTab(tab);
              if (i !== this.activeTab) {
                this.controller.changeIndex(i);
                this.activeTab = i;
              }
              // 选完就收起：唤出本来只是「借一步用一下导航」
              this.setNavPeek(false);
            }
          })
        }
      }
      // ⚠ 竖排时**不能**给容器 100% 宽度：Column 默认水平居中，会把 64vp 的竖条
      // 摆到屏幕正中（真机平板截图实测），而且全宽透明容器会拦截整屏点击。
      // 容器宽度只取「竖条宽度 + 左边距」，配合 Stack 的 Alignment.Start 贴左。
      // 横排时左右留白也在这层容器上做 padding（BottomNav 自身只留 bottom gap）：
      // 「width('100%') + margin」会溢出，右边距被吞、最后一个 tab 被压窄。
      .width(this.isSideNav() ? HMOS_NAV_FLOAT_HEIGHT + HMOS_NAV_FLOAT_SIDE_MARGIN : '100%')
      .alignItems(this.isSideNav() ? HorizontalAlign.Start : HorizontalAlign.Center)
      .padding(this.isSideNav()
        ? {} as Padding
        : { left: HMOS_NAV_FLOAT_SIDE_MARGIN, right: HMOS_NAV_FLOAT_SIDE_MARGIN } as Padding)
      .opacity(this.navAlpha())
      .translate(this.navOffset())
      // 被移出屏幕/透明时不能吃掉点击，否则隐藏底栏后屏幕下沿有一片死区
      .hitTestBehavior(this.navShown() && this.navAlpha() > 0.15 ? HitTestMode.Default : HitTestMode.Transparent)

      // 页码指示器：只在隐藏底栏、且正在滑动时短暂浮现（见 flashDots）
      if (!this.showBottomNav && !this.navPeek) {
        Column() {
          this.pageDots()
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(HorizontalAlign.Center)
        // 落在悬浮小把手上方，两者不重叠
        .padding({ bottom: (this.navInset > 0 ? this.navInset : 12) + 6 + HANDLE_H + 14 })
        .opacity(this.dotsVisible ? 1 : 0)
        .animation({ duration: 180, curve: Curve.EaseOut })
        // 纯提示层：任何时候都不能拦内容区的点击和滑动
        .hitTestBehavior(HitTestMode.None)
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
        // 压在系统手势条之上（否则大半被手势条盖住，只剩几 vp 可点）
        .padding({ bottom: (this.navInset > 0 ? this.navInset : 12) + 6 })
        // Transparent：自身（含把手）能点，同时不拦内容区的点击
        .hitTestBehavior(HitTestMode.Transparent)
      }
    }
    .width('100%')
    .height('100%')
    // 根容器统一铺页面背景色，并把绘制区扩展到系统安全区底部：
    // HdsTabs 悬浮胶囊是浮在页面上的，底下应直接透出页面内容（像播放悬浮条），
    // 否则安全区会截断在 y≈2750，下面露出一条 window 白底带。
    .backgroundColor(this.colors.background)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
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
          .borderRadius(2.5)
          .backgroundColor(i === this.activeTab
            ? this.colors.primary
            : Md3ColorScheme.withAlpha(this.colors.onSurface, 0.22))
          .animation({ duration: 180, curve: Curve.EaseOut })
      }, (i: number) => `${i}`)
    }
    .padding({ left: 11, right: 11, top: 7, bottom: 7 })
    .borderRadius(10)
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
   * 视觉做到最小（56×30、单 chevron），热区按规范补到 44vp 高。
   */
  @Builder
  navHandle() {
    Column() {
      HIcon({ name: 'chevron_up', iconSize: 18, color: this.colors.primary })
    }
    .width(HANDLE_W)
    .height(HANDLE_H)
    .justifyContent(FlexAlign.Center)
    .borderRadius(HANDLE_H / 2)
    .backgroundColor(this.colors.surfaceContainerHigh)
    .border({ width: 1, color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.12) })
    .shadow({ radius: 14, color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.2), offsetX: 0, offsetY: 4 })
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
