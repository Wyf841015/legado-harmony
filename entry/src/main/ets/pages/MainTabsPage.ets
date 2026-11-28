/**
 * 主框架页：系统 Tabs（底部导航）+ 5 个 TabContent。
 * 底部栏用 BottomTabBarStyle + HarmonyOS Symbol，不再自绘 BottomNav。
 */
import { router, SymbolGlyphModifier } from '@kit.ArkUI';
import { HomePage } from './HomePage';
import { BookshelfPage } from './BookshelfPage';
import { DiscoveryPage } from './DiscoveryPage';
import { RssPage } from './RssPage';
import { MyPage } from './MyPage';

@Entry
@Component
export struct MainTabsPage {
  /** 0 首页 / 1 书架 / 2 发现 / 3 订阅 / 4 我的；默认书架 */
  @State activeTab: number = 1;
  private controller: TabsController = new TabsController();

  aboutToAppear(): void {
    const p: ESObject = router.getParams() as ESObject;
    if (p !== null && p !== undefined) {
      const idx: ESObject = p['tab'];
      if (typeof idx === 'number') {
        this.activeTab = idx as number;
      }
    }
  }

  build() {
    Tabs({ barPosition: BarPosition.End, index: this.activeTab, controller: this.controller }) {
      TabContent() {
        HomePage()
      }
      .tabBar(BottomTabBarStyle.of({ normal: new SymbolGlyphModifier($r('sys.symbol.house')), selected: new SymbolGlyphModifier($r('sys.symbol.house')) }, '首页'))

      TabContent() {
        BookshelfPage()
      }
      .tabBar(BottomTabBarStyle.of({ normal: new SymbolGlyphModifier($r('sys.symbol.book')), selected: new SymbolGlyphModifier($r('sys.symbol.book')) }, '书架'))

      TabContent() {
        DiscoveryPage()
      }
      .tabBar(BottomTabBarStyle.of({ normal: new SymbolGlyphModifier($r('sys.symbol.compass')), selected: new SymbolGlyphModifier($r('sys.symbol.compass')) }, '发现'))

      TabContent() {
        RssPage()
      }
      .tabBar(BottomTabBarStyle.of({ normal: new SymbolGlyphModifier($r('sys.symbol.dot_radiowaves_left_and_right')), selected: new SymbolGlyphModifier($r('sys.symbol.dot_radiowaves_left_and_right')) }, '订阅'))

      TabContent() {
        MyPage()
      }
      .tabBar(BottomTabBarStyle.of({ normal: new SymbolGlyphModifier($r('sys.symbol.person')), selected: new SymbolGlyphModifier($r('sys.symbol.person')) }, '我的'))
    }
    .barMode(BarMode.Fixed)
    .barHeight(56)
    // 关闭左右滑动切换，避免与书架/列表的横向手势冲突
    .scrollable(false)
    .onChange((index: number) => {
      this.activeTab = index;
    })
    .width('100%')
    .height('100%')
  }
}
