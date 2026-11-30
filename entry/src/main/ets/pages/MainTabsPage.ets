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
import { BookshelfPage } from './BookshelfPage';
import { DiscoveryPage } from './DiscoveryPage';
import { RssPage } from './RssPage';
import { MyPage } from './MyPage';
import { AppPrefs } from '../utils/AppPrefs';
import { BottomNav, MainTab } from '../ui/BottomNav';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HMOS_NAV_FLOAT_RESERVED } from '../theme/HmosTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

@Entry
@Component
export struct MainTabsPage {
  /** 0 首页 / 1 书架 / 2 发现 / 3 订阅 / 4 我的；默认书架 */
  @State activeTab: number = 1;
  private controller: TabsController = new TabsController();
  /** 主题色板（跟随换肤，底部导航与页面同源） */
  @StorageLink(APP_COLOR_SCHEME_KEY) colors: Md3ColorScheme = ThemeTokens.forDark(false);

  /* ── 底栏显示与透明度（对照上游 show_bottom_nav / bottom_bar_opacity） ── */
  @State private showBottomNav: boolean = true;
  @State private bottomNavOpacity: number = 100;

  aboutToAppear(): void {
    this.loadNavPrefs();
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
      return MainTab.SHELF;
    }
    if (i === 2) {
      return MainTab.DISCOVERY;
    }
    if (i === 3) {
      return MainTab.RSS;
    }
    return MainTab.MINE;
  }

  private indexOfTab(tab: MainTab): number {
    if (tab === MainTab.HOME) {
      return 0;
    }
    if (tab === MainTab.SHELF) {
      return 1;
    }
    if (tab === MainTab.DISCOVERY) {
      return 2;
    }
    if (tab === MainTab.RSS) {
      return 3;
    }
    return 4;
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Tabs({ barPosition: BarPosition.End, index: this.activeTab, controller: this.controller }) {
        TabContent() {
          Column() {
            HomePage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: this.navReserved() })
        }
        .tabBar('')

        TabContent() {
          Column() {
            BookshelfPage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: this.navReserved() })
        }
        .tabBar('')

        TabContent() {
          Column() {
            DiscoveryPage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: this.navReserved() })
        }
        .tabBar('')

        TabContent() {
          Column() {
            RssPage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: this.navReserved() })
        }
        .tabBar('')

        TabContent() {
          Column() {
            MyPage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: this.navReserved() })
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
      })
      .width('100%')
      .height('100%')

      if (this.showBottomNav) {
        Column() {
          BottomNav({
            current: this.tabOfIndex(this.activeTab),
            colors: this.colors,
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
