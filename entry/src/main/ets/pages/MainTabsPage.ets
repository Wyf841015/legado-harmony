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
import {
  HMOS_NAV_FLOAT_RESERVED, HMOS_NAV_FLOAT_HEIGHT, HMOS_NAV_FLOAT_SIDE_MARGIN,
  HMOS_BREAKPOINT_SM, HMOS_GAP_CARD
} from '../theme/HmosTokens';
import { DataChangeBus } from '../core/DataChangeBus';
import { BreakpointObserver, BP_WIDTH } from '../theme/BreakpointObserver';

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
  @StorageLink('bottomNavVisible') showBottomNav: boolean = true;
  @StorageLink('bottomNavOpacity') bottomNavOpacity: number = 100;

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
            // colors 由 BottomNav 自己 @StorageLink 全局色板（父组件不传，见其注释）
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
        .opacity(this.bottomNavOpacity / 100)
        .hitTestBehavior(this.bottomNavOpacity < 15 ? HitTestMode.Transparent : HitTestMode.Default)
      }
    }
    .width('100%')
    .height('100%')
  }
}
