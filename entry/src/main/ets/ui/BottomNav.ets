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
import { HIcon } from './HarmonyIcon';
import {
  HMOS_TOUCH_TARGET_MIN, HMOS_FONT_CAPTION_M, HMOS_FONT_SUBTITLE_L,
  HMOS_RADIUS_FULL, HMOS_DURATION_LOCAL,
  HMOS_NAV_FLOAT_HEIGHT, HMOS_NAV_FLOAT_SIDE_MARGIN, HMOS_NAV_FLOAT_BOTTOM_GAP
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { GlassScene } from '../theme/ImmersiveMaterialConfig';
import { MaterialPrefs } from '../theme/MaterialPrefs';
import { blurStyleFor, glassOn } from '../theme/MaterialBlur';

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
  /** 推荐（QQ 读书热门/榜单），展示在首页之后；枚举值追加避免改动现有值 */
  RECOMMEND = 5,
}

/** 单个 tab 的静态描述 */
class TabDef {
  tab: MainTab = MainTab.HOME;
  /** 旧字形字段，保留兼容 glyphOfTab() 的调用点 */
  glyph: string = '';
  /** HarmonyOS 7 矢量图标名（ui/HarmonyIcon.ets），未选中用线性描边 */
  icon: string = '';
  /** 选中态图标名（实心变体）；空串表示该图标没有实心版，退化为只变颜色 */
  iconSelected: string = '';
  label: string = '';
  /** 目标路由（空串 = 尚未实现，点击给提示） */
  route: string = '';

  constructor(tab: MainTab, icon: string, iconSelected: string, label: string, route: string) {
    this.tab = tab;
    this.icon = icon;
    this.iconSelected = iconSelected;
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
  new TabDef(MainTab.HOME, 'home', 'homeSelected', '首页', 'pages/HomePage'),
  new TabDef(MainTab.RECOMMEND, 'star', 'star_fill', '推荐', 'pages/RecommendPage'),
  new TabDef(MainTab.SHELF, 'bookshelf', 'bookshelfSelected', '书架', 'pages/BookshelfPage'),
  new TabDef(MainTab.DISCOVERY, 'discover', 'discoverSelected', '发现', 'pages/DiscoveryPage'),
  new TabDef(MainTab.RSS, 'rss', 'rssSelected', '订阅', 'pages/RssPage'),
  new TabDef(MainTab.MINE, 'person', 'personSelected', '我的', 'pages/MyPage'),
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
  /**
   * 主题色板：**直接绑全局**（@StorageLink），不走父组件传参。
   * 原因：主框架是路由器栈底常驻页面，用户在「主题」页切深浅色时它不会重建；
   * 只靠 @Prop 依赖父组件重新执行才能刷新，实测会漏（换肤后底栏还停在浅色皮肤，
   * 与已经变深的顶部/页面明显不搭）。直接绑 appColorScheme 就不存在时序问题。
   */
  @StorageLink(APP_COLOR_SCHEME_KEY) colors: Md3ColorScheme = defaultColors();
  /**
   * 是否竖排贴左侧（大屏模式）。
   * 平板/折叠屏展开后底部通栏离拇指太远，按系统规范改成侧边竖排。
   */
  @Prop vertical: boolean = false;
  /** 底部安全区高度（vp） */
  @StorageLink('navigationBarHeightVp') private navInset: number = 0;

  /**
   * 底部额外避让：系统手势条已经由安全区占掉，这里只需要再补一点点。
   * 全额用 navInset 会让整条飘到半空（真机实测离底 30+vp 很空），压到最多 8vp。
   */
  private barHeight(): number {
    return this.navInset > 0 ? Math.min(this.navInset, 8) : 6;
  }

  /** 胶囊底色的明度（0~1）：用来判断当前是深色还是浅色皮肤 */
  private surfaceBrightness(): number {
    const c: number = this.colors.surfaceContainer;
    const r: number = (c >>> 16) & 0xFF;
    const g: number = (c >>> 8) & 0xFF;
    const b: number = c & 0xFF;
    return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
  }

  /**
   * 胶囊底色不透明度：深色主题必须接近不透明。
   * 原因：模糊层一旦按浅色糊底（系统浅色 + 应用深色），0.62 的深灰压不住，
   * 浅灰 onSurfaceVariant 落在中灰底上对比度只有 ~2:1，菜单文字直接看不清。
   * 深色下提到 0.94 后模糊只占 6%，文字对比度回到 ~7:1；浅色保留 0.62 的玻璃质感。
   */
  private navBackgroundAlpha(): number {
    return this.surfaceBrightness() < 0.3 ? 0.94 : 0.62;
  }

  /**
   * 模糊层的颜色模式：跟**应用**深浅，不再用 SYSTEM。
   * 强制深色 + 系统浅色时，SYSTEM 会把胶囊糊成灰白，与同样悬浮的顶栏材质明显不搭。
   */
  private navColorMode(): ThemeColorMode {
    return this.surfaceBrightness() < 0.3 ? ThemeColorMode.DARK : ThemeColorMode.LIGHT;
  }

  build() {
    // 悬浮胶囊形态：整条不再贴边通栏，而是浮在内容之上 ——
    // 左右各留 16vp、离手势条 12vp、满圆角，内容从下面透上来（毛玻璃负责柔化）。
    // 因此调用方必须把它叠在内容上层（Stack），不能再当占位元素排在 Column 末尾。
    //
    // 大屏（≥600vp）改竖排贴左侧：平板/折叠屏展开后底部通栏离拇指太远，
    // 侧边竖排才是系统规范的做法。tabItem 高度固定，所以这里只需换容器方向
    // 和整体尺寸，项本身不用改。
    Flex({
      direction: this.vertical ? FlexDirection.Column : FlexDirection.Row,
      alignItems: ItemAlign.Center
    }) {
      ForEach(TABS, (def: TabDef) => {
        this.tabItem(def)
      }, (def: TabDef) => def.tab.toString())
    }
    .width(this.vertical ? HMOS_NAV_FLOAT_HEIGHT : '100%')
    .height(this.vertical ? HMOS_NAV_FLOAT_HEIGHT * TABS.length : HMOS_NAV_FLOAT_HEIGHT)
    .borderRadius(HMOS_RADIUS_FULL)
    .clip(true)
    // 底色半透明（配合下面那层背景模糊做玻璃）。
    // 不透明底会把模糊/材质整个盖住 —— 真机上就是「一块实色贴纸」，这坑踩过。
    // 材质被关掉时反过来必须补成不透明，否则只剩一层半透明脏底、比纯色更难看。
    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.surfaceContainer,
      glassOn(GlassScene.BOOKSHELF_BOTTOM_NAV, MaterialPrefs.current()) ? this.navBackgroundAlpha() : 1))
    // ⚠ 这里**不能**用 .systemMaterial()：
    //   沉浸光感（液态玻璃）只对 Slider/Toggle/Select、弹窗类接口（Toast/Popup/
    //   半模态/菜单）以及「Navigation 标题栏 / barPosition=BarPosition.End 的
    //   Tabs 底部页签栏」生效；本组件是挂在页面 Stack 里的自绘胶囊，位置不在范围内，
    //   系统会打 `Material inactive: out of scope` 并静默忽略。
    //   换用 backgroundBlurStyle：通用属性，任何位置都生效，才是这块能看得见的玻璃。
    //   档位不再是写死的 COMPONENT_THICK —— 它跟着主题页「界面材质 → 强度」走，
    //   否则那四个开关在真机上看不出任何变化（顶栏材质背后没有内容，本来就看不出）。
    .backgroundBlurStyle(blurStyleFor(GlassScene.BOOKSHELF_BOTTOM_NAV, MaterialPrefs.current()), {
      // 跟随主题深浅：浅色糊白、深色糊黑，避免毛玻璃把文字压灰
      colorMode: this.navColorMode(),
      scale: 1.0
    })
    .margin(this.vertical
      // 竖排贴左侧、垂直居中（Stack alignContent=Start + 自身 margin 定位）
      ? { left: HMOS_NAV_FLOAT_SIDE_MARGIN }
      // 横排的左右留白由调用方容器的 padding 承担（见 MainTabsPage）：
      // 「width('100%') + 左右 margin」会溢出容器，实测左边距生效、右边距被吞，
      // 胶囊顶到屏幕右缘、最后一个 tab 被压窄（真机控件树 209px vs 131px）。
      : { bottom: HMOS_NAV_FLOAT_BOTTOM_GAP + this.barHeight() })
    // 阴影 + 极细描边一起用：白底上单靠阴影几乎看不出来（7% 透明度在浅灰胶囊上完全糊掉），
    // 一道 1vp 的 6% 描边能把轮廓立起来，阴影负责「浮起」的错觉
    .border({ width: 1, color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.12) })
    .shadow({ radius: 24, color: Md3ColorScheme.withAlpha(this.colors.onSurface, 0.15), offsetX: 0, offsetY: 8 })
  }

  @Builder
  tabItem(def: TabDef) {
    // HarmonyOS 7 NavigationBar：5 项结构完全一致（图标胶囊 + 文字）。
    // 旧实现选中项塞「图标+文字」进胶囊、未选中只有图标 → 视觉重心忽左忽右，真机上很明显。
    Column({ space: 4 }) {
      // 选中态只靠「颜色 + 字重 + 实心图标」表达，不再给图标套胶囊底 ——
      // 悬浮胶囊本身已经是视觉容器，里面再套一层小胶囊会显得脏
      HIcon({
        name: this.current === def.tab && def.iconSelected.length > 0 ? def.iconSelected : def.icon,
        iconSize: 24,
        color: this.current === def.tab ? this.colors.primary : this.colors.onSurfaceVariant
      })

      Text(def.label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.current === def.tab ? this.colors.primary : this.colors.onSurfaceVariant)
        .fontWeight(this.current === def.tab ? FontWeight.Medium : FontWeight.Normal)
        .maxLines(1)
    }
    .layoutWeight(1)
    .height(HMOS_NAV_FLOAT_HEIGHT)
    .justifyContent(FlexAlign.Center)
    .accessibilityDescription(def.label)
    .stateStyles({
      pressed: { opacity: 0.6 },
      disabled: { opacity: 0.4 }
    })
    // 第二层①：原生点击效果，按下轻微缩放（绘制变换，不影响布局/点击区域）。
    // 注意不能用 stateStyles({ pressed: { scale } })——编译报 10905203。
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
    .animation({ duration: HMOS_DURATION_LOCAL, curve: Curve.FastOutSlowIn })
    .onClick(() => {
      this.onSelect(def.tab);
    })
  }

}
