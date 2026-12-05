/**
 * 主框架页：5 个 TabContent + 悬浮胶囊底部导航。
 *
 * 底部导航不再是系统页签条（系统 Tabs 的 bar 只能通栏贴边，做不出悬浮胶囊），
 * 改成 `barHeight(0)` 隐藏系统栏 + 叠一层自绘 BottomNav：
 *   · 内容延伸到屏幕底，从毛玻璃导航条下面透上来（悬浮设计的本意）
 *   · List 类页面用 contentEndOffset 留出导航条高度，滚到底时最后一项不被压住
 */
import { router } from '@kit.ArkUI';
import { HomePage } from './HomePage';
import { RecommendPage } from './RecommendPage';
import { BookshelfPage } from './BookshelfPage';
import { DiscoveryPage } from './DiscoveryPage';
import { RssPage } from './RssPage';
import { MyPage } from './MyPage';
import { AppPrefs } from '../utils/AppPrefs';
import { BottomNav, MainTab } from '../ui/BottomNav';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HMOS_NAV_FLOAT_RESERVED, HMOS_BREAKPOINT_SM } from '../theme/HmosTokens';
import { DataChangeBus } from '../core/DataChangeBus';
import { BreakpointObserver, BP_WIDTH } from '../theme/BreakpointObserver';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

@Entry
@Component
export struct MainTabsPage {
  /** 0 首页 / 1 推荐 / 2 书架 / 3 发现 / 4 订阅 / 5 我的；默认书架(2) */
  @State activeTab: number = 2;
  private controller: TabsController = new TabsController();
  /** 主题色板（跟随换肤，底部导航与页面同源） */
  @StorageLink(APP_COLOR_SCHEME_KEY) colors: Md3ColorScheme = ThemeTokens.forDark(false);

  /* ── 底栏显示与透明度（对照上游 show_bottom_nav / bottom_bar_opacity） ── */
  @State private showBottomNav: boolean = true;
  @State private bottomNavOpacity: number = 100;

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

  /** 读取底栏偏好 */
  private loadNavPrefs(): void {
    const ctx = getContext(this);
    AppPrefs.getNumber(ctx, 'showBottomNav', 1).then((v: number): void => {
      this.showBottomNav = v !== 0;
    }).catch((raw: ESObject): void => {
      console.error('[MainTabsPage] 底栏开关读取失败: ' + `${raw}`);
    });
    AppPrefs.getNumber(ctx, 'bottomNavOpacity', 100).then((v: number): void => {
      this.bottomNavOpacity = v;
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
          .padding(this.isSideNav() ? { left: this.navReserved() } : { bottom: this.navReserved() })
        }
        .tabBar('')

        TabContent() {
          Column() {
            RecommendPage({ isActive: this.activeTab === 1 })
          }
          .width('100%')
          .height('100%')
          .padding(this.isSideNav() ? { left: this.navReserved() } : { bottom: this.navReserved() })
        }
        .tabBar('')

        TabContent() {
          Column() {
            BookshelfPage({ isActive: this.activeTab === 2 })
          }
          .width('100%')
          .height('100%')
          // 侧边导航时留白改在左侧（否则内容会被竖条压住）
          .padding(this.isSideNav() ? { left: this.navReserved() } : { bottom: this.navReserved() })
        }
        .tabBar('')

        TabContent() {
          Column() {
            DiscoveryPage({ isActive: this.activeTab === 3 })
          }
          .width('100%')
          .height('100%')
          // 侧边导航时留白改在左侧（否则内容会被竖条压住）
          .padding(this.isSideNav() ? { left: this.navReserved() } : { bottom: this.navReserved() })
        }
        .tabBar('')

        TabContent() {
          Column() {
            RssPage({ isActive: this.activeTab === 4 })
          }
          .width('100%')
          .height('100%')
          // 侧边导航时留白改在左侧（否则内容会被竖条压住）
          .padding(this.isSideNav() ? { left: this.navReserved() } : { bottom: this.navReserved() })
        }
        .tabBar('')

        TabContent() {
          Column() {
            MyPage({ isActive: this.activeTab === 5 })
          }
          .width('100%')
          .height('100%')
          // 侧边导航时留白改在左侧（否则内容会被竖条压住）
          .padding(this.isSideNav() ? { left: this.navReserved() } : { bottom: this.navReserved() })
        }
        .tabBar('')
      }
      .barMode(BarMode.Fixed)
      // 隐藏系统页签条：高度 0，改由下面自绘的悬浮胶囊承担导航
      .barHeight(0)
      // 关闭左右滑动切换，避免与书架/列表的横向手势冲突
      .scrollable(false)
      .onChange((index: number) => {
        this.activeTab = index;
        // 切 Tab 不会重建 TabContent 里的组件，什么生命周期都不触发，
        // 所以切回来时「数据可能已经旧了」这件事只能在这里通知
        DataChangeBus.bumpTabRevisible();
      })
      .width('100%')
      .height('100%')

      if (this.showBottomNav) {
        Column() {
          BottomNav({
            current: this.tabOfIndex(this.activeTab),
            colors: this.colors,
            vertical: this.isSideNav(),
            onSelect: (tab: MainTab): void => {
              const i: number = this.indexOfTab(tab);
              if (i !== this.activeTab) {
                this.controller.changeIndex(i);
                this.activeTab = i;
              }
            }
          })
        }
        .width('100%')
        .opacity(this.bottomNavOpacity / 100)
        .hitTestBehavior(this.bottomNavOpacity < 15 ? HitTestMode.Transparent : HitTestMode.Default)
      }
    }
    .width('100%')
    .height('100%')
  }
}
