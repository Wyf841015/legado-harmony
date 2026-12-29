/**
 * 隔离试验：用 HdsTabs 原生悬浮胶囊替代自绘 BottomNav。
 *
 * 设计原则：
 * - 只负责「画胶囊 + 上报点击」，不接管 Tabs 页内容、横滑循环、返回代转等逻辑；
 *   原 Tabs 与所有页面逻辑保持不变，回滚只需把 MainTabsPage 的 USE_HDS_BOTTOM_NAV 置 false。
 * - 6 个 TabContent 是空壳，仅用于让 HdsTabs 渲染原生悬浮胶囊；
 *   内容区 hitTestBehavior(None)，不让这层空壳吃掉底下 Tabs 的横滑和点击。
 * - 原生 systemMaterialEffect 会实时采样胶囊背后内容（真机已验证），
 *   这是自绘 backgroundBlurStyle 做不到的系统级沉浸光感。
 */
import { HdsTabs, HdsTabsController, hdsMaterial } from '@kit.UIDesignKit';
import { MainTab, allTabs } from './BottomNav';
import { HIcon } from './HarmonyIcon';
import { HMOS_NAV_FLOAT_HEIGHT } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { GlassScene } from '../theme/ImmersiveMaterialConfig';
import { MaterialPrefs } from '../theme/MaterialPrefs';
import { glassOn } from '../theme/MaterialBlur';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

interface HdsNavItem {
  tab: MainTab;
  icon: string;
  iconSelected: string;
  label: string;
}

function defaultColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Component
export struct HdsBottomNav {
  @Prop @Watch('onCurrentChange') current: MainTab = MainTab.SHELF;
  onSelect: (tab: MainTab) => void = (tab: MainTab): void => {};
  @StorageLink(APP_COLOR_SCHEME_KEY) colors: Md3ColorScheme = defaultColors();
  private controller: HdsTabsController = new HdsTabsController();
  private items: HdsNavItem[] = [];

  aboutToAppear(): void {
    const defs = allTabs();
    for (let i = 0; i < defs.length; i++) {
      const def = defs[i];
      this.items.push({
        tab: def.tab,
        icon: def.icon,
        iconSelected: def.iconSelected,
        label: def.label
      });
    }
  }

  private indexOfTab(tab: MainTab): number {
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].tab === tab) {
        return i;
      }
    }
    return 0;
  }

  /** 外部（原 Tabs 的 onChange）切页时同步胶囊选中态 */
  onCurrentChange(): void {
    this.controller.changeIndex(this.indexOfTab(this.current));
  }

  build() {
    HdsTabs({ controller: this.controller }) {
      ForEach(this.items, (item: HdsNavItem) => {
        TabContent() {
          // 空壳内容：完全透明且不参与命中，避免盖住底下 Tabs 的横滑/点击。
          // 对标 lxmusic 的 HdsTabs 用法：悬浮胶囊只画「按钮 + 胶囊底衬」，
          // 不给空壳铺背景色——barOverlap 会把它延伸到底部安全区，
          // 铺色就变成胶囊下方一条比屏幕窄的长方形（正是要去掉的多余底层色）。
          Column()
            .width('100%')
            .height('100%')
            .hitTestBehavior(HitTestMode.None)
        }
        .tabBar(this.tabItem(item))
      }, (item: HdsNavItem): string => item.tab.toString())
    }
    .barMode(BarMode.Fixed)
    .barPosition(BarPosition.End)
    .barOverlap(true)
    .vertical(false)
    .scrollable(false)
    // 规范最小动效档 100ms：既保留瞬时切换手感，又落在 100/150/200/300/350 档位内
    .animationDuration(100)
    .barFloatingStyle({
      barBottomMargin: 0,
      // 对标 lxmusic：不声明 gradientMask / barWidth / barSideMargin，
      // 宽度与蒙层全交给 HDS 按悬浮胶囊自己算，不额外铺一层盖住页面的底色。
      systemMaterialEffect: {
        materialType: glassOn(GlassScene.BOOKSHELF_BOTTOM_NAV, MaterialPrefs.current())
          ? hdsMaterial.MaterialType.IMMERSIVE
          : hdsMaterial.MaterialType.NONE,
        materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
      }
    })
    // 空壳内容不切页，原生胶囊点击走 onTabBarClick（onChange 在空壳页上不稳定）
    .onTabBarClick((idx: number): void => {
      if (idx >= 0 && idx < this.items.length) {
        this.onSelect(this.items[idx].tab);
      }
    })
    .width('100%')
    .height(HMOS_NAV_FLOAT_HEIGHT)
  }

  @Builder
  tabItem(item: HdsNavItem) {
    Column({ space: 4 }) {
      HIcon({
        name: this.current === item.tab && item.iconSelected.length > 0 ? item.iconSelected : item.icon,
        iconSize: 24,
        color: this.current === item.tab ? this.colors.primary : this.colors.onSurfaceVariant
      })
      Text(item.label)
        .fontSize(12)
        .fontColor(this.current === item.tab ? this.colors.primary : this.colors.onSurfaceVariant)
        .fontWeight(this.current === item.tab ? FontWeight.Medium : FontWeight.Normal)
        .maxLines(1)
    }
    .width(64)
    // 高度交给 HdsTabs 的原生 bar item：写死 64vp 会比原生胶囊高，图标+文字整体偏下
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .accessibilityDescription(item.label)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
  }
}
