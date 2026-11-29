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

  aboutToAppear(): void {
    const p: ESObject = router.getParams() as ESObject;
    if (p !== null && p !== undefined) {
      const idx: ESObject = p['tab'];
      if (typeof idx === 'number') {
        this.activeTab = idx as number;
      }
    }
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
          .padding({ bottom: HMOS_NAV_FLOAT_RESERVED })
        }
        .tabBar('')

        TabContent() {
          Column() {
            BookshelfPage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: HMOS_NAV_FLOAT_RESERVED })
        }
        .tabBar('')

        TabContent() {
          Column() {
            DiscoveryPage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: HMOS_NAV_FLOAT_RESERVED })
        }
        .tabBar('')

        TabContent() {
          Column() {
            RssPage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: HMOS_NAV_FLOAT_RESERVED })
        }
        .tabBar('')

        TabContent() {
          Column() {
            MyPage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: HMOS_NAV_FLOAT_RESERVED })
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
    .height('100%')
  }
}
