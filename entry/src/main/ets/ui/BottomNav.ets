/**
 * 底部页签导航（HarmonyOS 规范：导航类 / 底部页签）。
 *
 * 规范要点（见 harmonyos-ui-ux/references/harmonyos-7-design-spec.md）：
 *   · 高度：内容区 56vp + 底部安全区（navigationBarHeightVp，从 AppStorage 读）
 *   · 选中态：胶囊高亮背景（brand 12% 底）+ 高亮文字；未选中只显示图标
 *   · 触控热区 ≥ 44vp；每个可点项带 accessibilityDescription
 *   · 背景用沉浸光感 THIN 档（规范：底部悬浮组件 → THIN），不支持时回落 comp_background_primary
 *   · 动效：切换用标准曲线 Curve.FastOutSlowIn + 200ms（局部范围）
 *
 * 迁移来源：无（本工程自建）。对应 legado 上游的 BottomNavigation（MD3 NavigationBar）。
 *
 * 用法（页面末尾）：
 *   BottomNav({ current: MainTab.SHELF, onSelect: (tab: MainTab): void => { ... } })
 */
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HIcon } from './HarmonyIcon';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN, HMOS_FONT_CAPTION_M, HMOS_FONT_SUBTITLE_L,
  HMOS_RADIUS_FULL, HMOS_DURATION_LOCAL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 未传入色板时的兜底（AppStorage 全局色板 → MD3 亮色基准） */
function defaultColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 主 tab（顺序即底部展示顺序，与 legado 上游一致） */
export enum MainTab {
  HOME = 0,
  SHELF = 1,
  DISCOVERY = 2,
  RSS = 3,
  MINE = 4,
}

/** 单个 tab 的静态描述 */
class TabDef {
  tab: MainTab = MainTab.HOME;
  /** 旧字形字段，保留兼容 glyphOfTab() 的调用点 */
  glyph: string = '';
  /** HarmonyOS 7 矢量图标名（ui/HarmonyIcon.ets） */
  icon: string = '';
  label: string = '';
  /** 目标路由（空串 = 尚未实现，点击给提示） */
  route: string = '';

  constructor(tab: MainTab, icon: string, label: string, route: string) {
    this.tab = tab;
    this.icon = icon;
    this.glyph = icon;
    this.label = label;
    this.route = route;
  }
}

/**
 * 5 个主 tab 的定义。字形与 legado 底部导航对应：
 *   房子 / 书架 / 指南针 / RSS 波纹 / 人像
 */
const TABS: TabDef[] = [
  // 路由为空串 = 该 tab 尚未移植，点击时给明确提示（不做无效跳转，避免白屏）
  new TabDef(MainTab.HOME, 'home', '首页', 'pages/HomePage'),
  new TabDef(MainTab.SHELF, 'bookshelf', '书架', 'pages/BookshelfPage'),
  new TabDef(MainTab.DISCOVERY, 'discover', '发现', 'pages/DiscoveryPage'),
  new TabDef(MainTab.RSS, 'rss', '订阅', 'pages/RssPage'),
  new TabDef(MainTab.MINE, 'person', '我的', 'pages/MyPage'),
];

/** 按 tab 取目标路由（空串 = 尚未实现） */
export function routeOfTab(tab: MainTab): string {
  return tabDefOf(tab).route;
}

/** 按 tab 取展示名（供页面标题等使用） */
export function labelOfTab(tab: MainTab): string {
  return tabDefOf(tab).label;
}

/** 按 tab 取字形 */
export function glyphOfTab(tab: MainTab): string {
  return tabDefOf(tab).glyph;
}

/** 按 tab 取定义（内部类，仅供本文件与上面三个函数使用） */
export function tabDefOf(tab: MainTab): TabDef {
  for (let i = 0; i < TABS.length; i++) {
    if (TABS[i].tab === tab) {
      return TABS[i];
    }
  }
  return TABS[0];
}

/** 全部 tab（页面渲染用） */
export function allTabs(): TabDef[] {
  return TABS;
}

@Component
export struct BottomNav {
  /** 当前选中 tab */
  @Prop current: MainTab = MainTab.SHELF;
  /** 点击回调；由页面决定是切路由还是就地切内容 */
  onSelect: (tab: MainTab) => void = (tab: MainTab): void => {};
  /** 主题色板（页面传入，跟随换肤） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 底部安全区高度（vp） */
  @StorageLink('navigationBarHeightVp') private navInset: number = 0;

  private barHeight(): number {
    return this.navInset > 0 ? this.navInset : 16;
  }

  build() {
    Row() {
      ForEach(TABS, (def: TabDef) => {
        this.tabItem(def)
      }, (def: TabDef) => def.tab.toString())
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT + this.barHeight())
    .padding({ bottom: this.barHeight() })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surfaceContainer)
    // 底栏属「底部悬浮组件」→ 沉浸光感 THIN（规范）
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.BOOKSHELF_BOTTOM_NAV))
  }

  @Builder
  tabItem(def: TabDef) {
    // HarmonyOS 7 NavigationBar：5 项结构完全一致（图标胶囊 + 文字）。
    // 旧实现选中项塞「图标+文字」进胶囊、未选中只有图标 → 视觉重心忽左忽右，真机上很明显。
    Column({ space: 2 }) {
      Stack() {
        HIcon({
          name: def.icon,
          iconSize: 20,
          color: this.current === def.tab ? this.colors.primary : this.colors.onSurfaceVariant
        })
      }
      .width(48)
      .height(28)
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.current === def.tab ? this.selectedPill() : Color.Transparent)

      Text(def.label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.current === def.tab ? this.colors.primary : this.colors.onSurfaceVariant)
        .fontWeight(this.current === def.tab ? FontWeight.Medium : FontWeight.Normal)
        .maxLines(1)
    }
    .layoutWeight(1)
    .height(48)
    .justifyContent(FlexAlign.Center)
    .accessibilityDescription(def.label)
    .stateStyles({
      pressed: { opacity: 0.6 },
      disabled: { opacity: 0.4 }
    })
    .animation({ duration: HMOS_DURATION_LOCAL, curve: Curve.FastOutSlowIn })
    .onClick(() => {
      this.onSelect(def.tab);
    })
  }

  /** 选中胶囊底色：brand 12% 透明（鸿蒙 comp_background_emphasize 口径）。用 number 与项目其他组件一致 */
  private selectedPill(): number {
    return Md3ColorScheme.withAlpha(this.colors.primary, 0.12);
  }
}
