/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/theme/BaseColorScheme.kt
 *              + androidx.compose.material3.ColorScheme（Material 3 语义色全集）
 *              + app/src/main/java/io/legado/app/ui/theme/ThemeEngine.kt（AMOLED / 透明化改写）
 *
 * 差异：
 *   · Compose 的 ColorScheme（内建 copy()）→ ArkTS 纯数据类 Md3ColorScheme（47 个语义色字段）
 *   · 颜色载体：Compose Color(0xAARRGGBB) → ArkTS number（0xAARRGGBB），
 *     该 number 可直接作为 ArkUI 的 ResourceColor 使用；需要字符串时用 Md3ColorScheme.toHex()
 *   · ArkTS 无 data class 自动 copy → 显式 copy()；无结构化鸭子赋值 → Md3ColorScheme implements Md3Colors
 *   · 亮/暗两套基准值取 Material 3 baseline 调色板（即 Compose lightColorScheme() / darkColorScheme() 默认值），
 *     与 legado 一致：任何预设缺失或自定义取色失败时回退到它
 *   · legado 把 AMOLED / Transparent 改写放在 ThemeEngine 里对 ColorScheme 做 copy()；
 *     这里收敛成 Md3ColorScheme 上的 applyAmoled() / applyTransparent()，逻辑逐字对应
 *
 * 本文件只放「主题 token 基础设施」：语义色类 + 两套基准色 + 圆角/状态层/高度 token。
 * 10 套预设配色见 ColorScheme.ets；阅读器专用配色与排版见 ReaderTheme.ets。
 */

/**
 * 颜色四通道掩码常量。
 * ArkUI 的 ResourceColor 数值形态就是 0xAARRGGBB，所以 token 一律用 number 承载。
 */
export const ARGB_MASK_ALPHA: number = 0xFF000000;
export const ARGB_MASK_RED: number = 0x00FF0000;
export const ARGB_MASK_GREEN: number = 0x0000FF00;
export const ARGB_MASK_BLUE: number = 0x000000FF;

/** MD3 状态层不透明度（Material 3 spec：hover / focus / pressed / dragged） */
export const MD3_STATE_HOVER_OPACITY: number = 0.08;
export const MD3_STATE_FOCUS_OPACITY: number = 0.10;
export const MD3_STATE_PRESS_OPACITY: number = 0.10;
export const MD3_STATE_DRAG_OPACITY: number = 0.16;

/**
 * 圆角（vp）。已按 HarmonyOS 7 圆角规范对齐档位（4 / 8 / 16 / 20 / 32）：
 *   见 theme/HmosTokens.ets 与 harmonyos-ui-ux/references/harmonyos-7-design-spec.md
 *   · EXTRA_SMALL 4  —— 标签、角标
 *   · SMALL       8  —— 图片、图标、小容器、列表内模块
 *   · MEDIUM      16 —— 卡片、内容容器、中型面板
 *   · LARGE       20 —— 按钮、菜单、选项卡、高频交互
 *   · EXTRA_LARGE 32 —— 半模态、大型弹出框、顶层浮层
 * 命名沿用 MD3_* 是为了不动 11 个页面 + 2 个组件的引用点；数值以鸿蒙规范为准。
 */
export const MD3_RADIUS_NONE: number = 0;
export const MD3_RADIUS_EXTRA_SMALL: number = 4;
export const MD3_RADIUS_SMALL: number = 8;
export const MD3_RADIUS_MEDIUM: number = 16;
export const MD3_RADIUS_LARGE: number = 20;
export const MD3_RADIUS_EXTRA_LARGE: number = 32;
export const MD3_RADIUS_FULL: number = 999;

/** MD3 高度层级（vp 等效阴影高度），对应 Compose elevation 0..5 */
export const MD3_ELEVATION_LEVEL0: number = 0;
export const MD3_ELEVATION_LEVEL1: number = 1;
export const MD3_ELEVATION_LEVEL2: number = 3;
export const MD3_ELEVATION_LEVEL3: number = 6;
export const MD3_ELEVATION_LEVEL4: number = 8;
export const MD3_ELEVATION_LEVEL5: number = 12;

/** MD3 最小触控尺寸（vp），对齐鸿蒙 44vp 无障碍基线 */
export const MD3_TOUCH_TARGET_MIN: number = 44;

/**
 * MD3 语义色字段集合，字段顺序与 Material 3 ColorScheme 声明顺序一致。
 * 用途：让预设配色的字面量能带字段名书写（ArkTS 禁止裸对象字面量赋给非 interface 类型）。
 */
export interface Md3Colors {
  primary: number;
  onPrimary: number;
  primaryContainer: number;
  onPrimaryContainer: number;
  secondary: number;
  onSecondary: number;
  secondaryContainer: number;
  onSecondaryContainer: number;
  tertiary: number;
  onTertiary: number;
  tertiaryContainer: number;
  onTertiaryContainer: number;
  error: number;
  onError: number;
  errorContainer: number;
  onErrorContainer: number;
  background: number;
  onBackground: number;
  surface: number;
  onSurface: number;
  surfaceVariant: number;
  onSurfaceVariant: number;
  outline: number;
  outlineVariant: number;
  scrim: number;
  inverseSurface: number;
  inverseOnSurface: number;
  inversePrimary: number;
  primaryFixed: number;
  onPrimaryFixed: number;
  primaryFixedDim: number;
  onPrimaryFixedVariant: number;
  secondaryFixed: number;
  onSecondaryFixed: number;
  secondaryFixedDim: number;
  onSecondaryFixedVariant: number;
  tertiaryFixed: number;
  onTertiaryFixed: number;
  tertiaryFixedDim: number;
  onTertiaryFixedVariant: number;
  surfaceDim: number;
  surfaceBright: number;
  surfaceContainerLowest: number;
  surfaceContainerLow: number;
  surfaceContainer: number;
  surfaceContainerHigh: number;
  surfaceContainerHighest: number;
}

/**
 * MD3 语义色 token 类。
 * 全部字段都是 0xAARRGGBB 的 number，可直传 ArkUI 组件属性（.backgroundColor(c.primary) 等）。
 */
export const MD3_ZERO_COLORS: Md3Colors = {
  primary: 0,
  onPrimary: 0,
  primaryContainer: 0,
  onPrimaryContainer: 0,
  secondary: 0,
  onSecondary: 0,
  secondaryContainer: 0,
  onSecondaryContainer: 0,
  tertiary: 0,
  onTertiary: 0,
  tertiaryContainer: 0,
  onTertiaryContainer: 0,
  error: 0,
  onError: 0,
  errorContainer: 0,
  onErrorContainer: 0,
  background: 0,
  onBackground: 0,
  surface: 0,
  onSurface: 0,
  surfaceVariant: 0,
  onSurfaceVariant: 0,
  outline: 0,
  outlineVariant: 0,
  scrim: 0,
  inverseSurface: 0,
  inverseOnSurface: 0,
  inversePrimary: 0,
  primaryFixed: 0,
  onPrimaryFixed: 0,
  primaryFixedDim: 0,
  onPrimaryFixedVariant: 0,
  secondaryFixed: 0,
  onSecondaryFixed: 0,
  secondaryFixedDim: 0,
  onSecondaryFixedVariant: 0,
  tertiaryFixed: 0,
  onTertiaryFixed: 0,
  tertiaryFixedDim: 0,
  onTertiaryFixedVariant: 0,
  surfaceDim: 0,
  surfaceBright: 0,
  surfaceContainerLowest: 0,
  surfaceContainerLow: 0,
  surfaceContainer: 0,
  surfaceContainerHigh: 0,
  surfaceContainerHighest: 0,
};

export class Md3ColorScheme implements Md3Colors {
  /** 主色：品牌/强调，用于 FAB、选中态、进度 */
  primary: number = 0x00000000;
  /** 主色上的前景（文字/图标） */
  onPrimary: number = 0x00000000;
  /** 主色容器：次级强调块底色 */
  primaryContainer: number = 0x00000000;
  /** 主色容器上的前景 */
  onPrimaryContainer: number = 0x00000000;
  /** 次色：低强调的操作与选中指示 */
  secondary: number = 0x00000000;
  onSecondary: number = 0x00000000;
  secondaryContainer: number = 0x00000000;
  onSecondaryContainer: number = 0x00000000;
  /** 第三色：与主/次形成对比的补充强调（徽标、图表） */
  tertiary: number = 0x00000000;
  onTertiary: number = 0x00000000;
  tertiaryContainer: number = 0x00000000;
  onTertiaryContainer: number = 0x00000000;
  /** 错误色：删除、失效书源、解析失败 */
  error: number = 0x00000000;
  onError: number = 0x00000000;
  errorContainer: number = 0x00000000;
  onErrorContainer: number = 0x00000000;
  /** 页面底层背景（legado 的 AppBackground 用它与图片背景叠加） */
  background: number = 0x00000000;
  onBackground: number = 0x00000000;
  /** 表面：卡片、弹层、面板底色（最常用） */
  surface: number = 0x00000000;
  onSurface: number = 0x00000000;
  /** 表面变体：分隔带、未选中 chip 底 */
  surfaceVariant: number = 0x00000000;
  onSurfaceVariant: number = 0x00000000;
  /** 描边：输入框、卡片边框 */
  outline: number = 0x00000000;
  /** 弱描边：分隔线 */
  outlineVariant: number = 0x00000000;
  /** 遮罩：模态背后的黑色蒙层（legado night_mask 同义） */
  scrim: number = 0x00000000;
  /** 反色表面：Snackbar / Tooltip 底 */
  inverseSurface: number = 0x00000000;
  inverseOnSurface: number = 0x00000000;
  inversePrimary: number = 0x00000000;
  /** Fixed 系列：不随深浅色翻转的品牌色（用于跨主题一致的标识） */
  primaryFixed: number = 0x00000000;
  onPrimaryFixed: number = 0x00000000;
  primaryFixedDim: number = 0x00000000;
  onPrimaryFixedVariant: number = 0x00000000;
  secondaryFixed: number = 0x00000000;
  onSecondaryFixed: number = 0x00000000;
  secondaryFixedDim: number = 0x00000000;
  onSecondaryFixedVariant: number = 0x00000000;
  tertiaryFixed: number = 0x00000000;
  onTertiaryFixed: number = 0x00000000;
  tertiaryFixedDim: number = 0x00000000;
  onTertiaryFixedVariant: number = 0x00000000;
  /** 表面层级：Dim 最暗、Bright 最亮，容器从 Lowest 到 Highest 逐级提亮 */
  surfaceDim: number = 0x00000000;
  surfaceBright: number = 0x00000000;
  surfaceContainerLowest: number = 0x00000000;
  surfaceContainerLow: number = 0x00000000;
  surfaceContainer: number = 0x00000000;
  surfaceContainerHigh: number = 0x00000000;
  surfaceContainerHighest: number = 0x00000000;

  constructor(src: Md3Colors = MD3_ZERO_COLORS) {
    this.primary = src.primary;
    this.onPrimary = src.onPrimary;
    this.primaryContainer = src.primaryContainer;
    this.onPrimaryContainer = src.onPrimaryContainer;
    this.secondary = src.secondary;
    this.onSecondary = src.onSecondary;
    this.secondaryContainer = src.secondaryContainer;
    this.onSecondaryContainer = src.onSecondaryContainer;
    this.tertiary = src.tertiary;
    this.onTertiary = src.onTertiary;
    this.tertiaryContainer = src.tertiaryContainer;
    this.onTertiaryContainer = src.onTertiaryContainer;
    this.error = src.error;
    this.onError = src.onError;
    this.errorContainer = src.errorContainer;
    this.onErrorContainer = src.onErrorContainer;
    this.background = src.background;
    this.onBackground = src.onBackground;
    this.surface = src.surface;
    this.onSurface = src.onSurface;
    this.surfaceVariant = src.surfaceVariant;
    this.onSurfaceVariant = src.onSurfaceVariant;
    this.outline = src.outline;
    this.outlineVariant = src.outlineVariant;
    this.scrim = src.scrim;
    this.inverseSurface = src.inverseSurface;
    this.inverseOnSurface = src.inverseOnSurface;
    this.inversePrimary = src.inversePrimary;
    this.primaryFixed = src.primaryFixed;
    this.onPrimaryFixed = src.onPrimaryFixed;
    this.primaryFixedDim = src.primaryFixedDim;
    this.onPrimaryFixedVariant = src.onPrimaryFixedVariant;
    this.secondaryFixed = src.secondaryFixed;
    this.onSecondaryFixed = src.onSecondaryFixed;
    this.secondaryFixedDim = src.secondaryFixedDim;
    this.onSecondaryFixedVariant = src.onSecondaryFixedVariant;
    this.tertiaryFixed = src.tertiaryFixed;
    this.onTertiaryFixed = src.onTertiaryFixed;
    this.tertiaryFixedDim = src.tertiaryFixedDim;
    this.onTertiaryFixedVariant = src.onTertiaryFixedVariant;
    this.surfaceDim = src.surfaceDim;
    this.surfaceBright = src.surfaceBright;
    this.surfaceContainerLowest = src.surfaceContainerLowest;
    this.surfaceContainerLow = src.surfaceContainerLow;
    this.surfaceContainer = src.surfaceContainer;
    this.surfaceContainerHigh = src.surfaceContainerHigh;
    this.surfaceContainerHighest = src.surfaceContainerHighest;
  }

  /** 全字段浅拷贝（对应 Kotlin ColorScheme.copy()） */
  copy(): Md3ColorScheme {
    return new Md3ColorScheme(this);
  }

  /**
   * AMOLED / 纯黑改写，逐字对应 ThemeEngine.applyAmoledIfNeeded：
   * 仅深色模式下把 surface/background 压成纯黑，两级容器压暗。
   */
  applyAmoled(darkTheme: boolean, isAmoled: boolean): Md3ColorScheme {
    if (!darkTheme || !isAmoled) {
      return this;
    }
    const c: Md3ColorScheme = this.copy();
    c.surface = 0xFF000000;
    c.background = 0xFF000000;
    c.surfaceContainerLow = 0xFF0A0A0A;
    c.surfaceContainer = 0xFF121212;
    return c;
  }

  /**
   * 透明化改写，逐字对应 ThemeEngine.applyTransparentIfNeeded：
   * Transparent 主题模式下把 surface/background 与两级容器全置为全透明，
   * 由壁纸/自定义背景透出（forceOpaque 时由调用方先换成 WH 预设，不在此处理）。
   */
  applyTransparent(transparent: boolean, forceOpaque: boolean): Md3ColorScheme {
    if (forceOpaque || !transparent) {
      return this;
    }
    const c: Md3ColorScheme = this.copy();
    c.surface = 0x00000000;
    c.background = 0x00000000;
    c.surfaceContainerLow = 0x00000000;
    c.surfaceContainer = 0x00000000;
    return c;
  }

  /** 取强调色上的状态层叠加色（Material 3 state layer） */
  stateLayer(color: number, opacity: number): number {
    return Md3ColorScheme.withAlpha(color, opacity);
  }

  /** 给颜色换 alpha（0..1） */
  static withAlpha(color: number, opacity: number): number {
    const ratio: number = opacity < 0 ? 0 : (opacity > 1 ? 1 : opacity);
    const a: number = Math.round(ratio * 255);
    return (((a << 24) >>> 0) | (color & 0x00FFFFFF)) >>> 0;
  }

  /** 取 alpha 通道（0..255） */
  static alphaOf(color: number): number {
    return (color >>> 24) & 0xFF;
  }

  /**
   * alpha 合成：把前景 fg（含透明度）叠到不透明背景 bg 上，返回不透明结果。
   * 用于「半透明玻璃层 → 实际底色」这类需要提前算好的场景。
   */
  static over(fg: number, bg: number): number {
    const fa: number = Md3ColorScheme.alphaOf(fg) / 255;
    if (fa >= 1) {
      return fg;
    }
    if (fa <= 0) {
      return bg;
    }
    const fr: number = (fg >>> 16) & 0xFF;
    const fgn: number = (fg >>> 8) & 0xFF;
    const fb: number = fg & 0xFF;
    const br: number = (bg >>> 16) & 0xFF;
    const bgn: number = (bg >>> 8) & 0xFF;
    const bb: number = bg & 0xFF;
    const r: number = Math.round(fr * fa + br * (1 - fa));
    const g: number = Math.round(fgn * fa + bgn * (1 - fa));
    const b: number = Math.round(fb * fa + bb * (1 - fa));
    return (((0xFF << 24) >>> 0) | (r << 16) | (g << 8) | b) >>> 0;
  }

  /** 转 '#AARRGGBB'（ArkUI 字符串色形态） */
  static toHex(color: number): string {
    return '#' + Md3ColorScheme.hex2(Md3ColorScheme.alphaOf(color)) +
      Md3ColorScheme.hex2((color >>> 16) & 0xFF) +
      Md3ColorScheme.hex2((color >>> 8) & 0xFF) +
      Md3ColorScheme.hex2(color & 0xFF);
  }

  /** 转 '#RRGGBB'（丢弃 alpha，用于导出/分享配色） */
  static toRgbHex(color: number): string {
    return '#' + Md3ColorScheme.hex2((color >>> 16) & 0xFF) +
      Md3ColorScheme.hex2((color >>> 8) & 0xFF) +
      Md3ColorScheme.hex2(color & 0xFF);
  }

  /** 解析 '#AARRGGBB' / '#RRGGBB' / 'ARRGGBB' / 'RRGGBB' */
  static fromHex(hex: string): number {
    let s: string = hex.trim();
    if (s.startsWith('#')) {
      s = s.substring(1);
    }
    if (s.length === 6) {
      s = 'FF' + s;
    }
    if (s.length !== 8) {
      throw new Error('INVALID_COLOR: 需要 6 或 8 位十六进制，收到 ' + hex);
    }
    return parseInt(s, 16) >>> 0;
  }

  private static hex2(v: number): string {
    const s: string = v.toString(16).toUpperCase();
    return s.length === 1 ? '0' + s : s;
  }
}

/**
 * 亮色基准 token —— 已从 Material 3 baseline（紫粉板 primary #6750A4）
 * 改写为**鸿蒙语义 + 华为阅读国风**体系（2026-12-07 全量主题改造）：
 *   · primary  黄栌橙 #B25534（品牌，对白 5.0:1）
 *   · secondary 宇宙蓝 #0B4CC4（信息/链接，7.4:1）
 *   · background/surface 与 $r('app.color.page_bg' / card_bg) 同源，消除双轨割裂
 * 结构与字段名保持 Md3ColorScheme 不变，页面无需改动。
 */
export class ThemeTokensLight {
  static readonly scheme: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFA84A28,
    onPrimary: 0xFFFFFFFF,
    primaryContainer: 0xFFFFE4D6,
    onPrimaryContainer: 0xFF5C2410,
    secondary: 0xFF0B4CC4,
    onSecondary: 0xFFFFFFFF,
    secondaryContainer: 0xFFD6E8FF,
    onSecondaryContainer: 0xFF003199,
    tertiary: 0xFF7A5A3A,
    onTertiary: 0xFFFFFFFF,
    tertiaryContainer: 0xFFEFE0CE,
    onTertiaryContainer: 0xFF4A3520,
    error: 0xFFC62828,
    onError: 0xFFFFFFFF,
    errorContainer: 0xFFFFDAD6,
    onErrorContainer: 0xFF410E0B,
    background: 0xFFF1F3F5,
    onBackground: 0xE5000000,
    surface: 0xFFFFFFFF,
    onSurface: 0xE5000000,
    surfaceVariant: 0xFFEBEDF0,
    onSurfaceVariant: 0xFF616161,
    outline: 0xFF8C8C8C,
    outlineVariant: 0xFFDCDCDC,
    scrim: 0xFF000000,
    inverseSurface: 0xFF2E2E2E,
    inverseOnSurface: 0xFFF5F5F5,
    inversePrimary: 0xFFE8A184,
    primaryFixed: 0xFFFFE4D6,
    onPrimaryFixed: 0xFF5C2410,
    primaryFixedDim: 0xFFFFCDB8,
    onPrimaryFixedVariant: 0xFF8A3E22,
    secondaryFixed: 0xFFD6E8FF,
    onSecondaryFixed: 0xFF003199,
    secondaryFixedDim: 0xFFA8C7FF,
    onSecondaryFixedVariant: 0xFF0B4CC4,
    tertiaryFixed: 0xFFEFE0CE,
    onTertiaryFixed: 0xFF4A3520,
    tertiaryFixedDim: 0xFFDCC5A8,
    onTertiaryFixedVariant: 0xFF6B4A2A,
    surfaceDim: 0xFFE0E0E0,
    surfaceBright: 0xFFFFFFFF,
    surfaceContainerLowest: 0xFFFFFFFF,
    surfaceContainerLow: 0xFFF5F6F7,
    surfaceContainer: 0xFFEBEDF0,
    surfaceContainerHigh: 0xFFE0E2E5,
    surfaceContainerHighest: 0xFFD8DADC,
  });

  static get(): Md3ColorScheme {
    return ThemeTokensLight.scheme.copy();
  }
}

/**
 * 暗色基准 token —— 与亮色同一套暖橙体系，背景保持纯黑（AMOLED 省电），
 * 卡片面 #1A1A1A、容器层级对应 $r('app.color.comp_background_*')。
 */
export class ThemeTokensDark {
  static readonly scheme: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFE8A184,
    onPrimary: 0xFF3A1B0E,
    primaryContainer: 0xFF6B2E18,
    onPrimaryContainer: 0xFFFFD9C6,
    secondary: 0xFF7FB2FF,
    onSecondary: 0xFF00204E,
    secondaryContainer: 0xFF123A6B,
    onSecondaryContainer: 0xFFD6E8FF,
    tertiary: 0xFFC9A882,
    onTertiary: 0xFF3A2812,
    tertiaryContainer: 0xFF4A3520,
    onTertiaryContainer: 0xFFEFE0CE,
    error: 0xFFF2565A,
    onError: 0xFF3A0A06,
    errorContainer: 0xFF8C1D18,
    onErrorContainer: 0xFFF9DEDC,
    background: 0xFF000000,
    onBackground: 0xFFFFFFFF,
    surface: 0xFF1A1A1A,
    onSurface: 0xFFFFFFFF,
    surfaceVariant: 0xFF262626,
    onSurfaceVariant: 0xFFA9A9A9,
    outline: 0xFF7A7A7E,
    outlineVariant: 0xFF3A3A3E,
    scrim: 0xFF000000,
    inverseSurface: 0xFFE6E6E6,
    inverseOnSurface: 0xFF1A1A1A,
    inversePrimary: 0xFFB25534,
    primaryFixed: 0xFFFFE4D6,
    onPrimaryFixed: 0xFF5C2410,
    primaryFixedDim: 0xFFFFCDB8,
    onPrimaryFixedVariant: 0xFF8A3E22,
    secondaryFixed: 0xFFD6E8FF,
    onSecondaryFixed: 0xFF003199,
    secondaryFixedDim: 0xFFA8C7FF,
    onSecondaryFixedVariant: 0xFF0B4CC4,
    tertiaryFixed: 0xFFEFE0CE,
    onTertiaryFixed: 0xFF4A3520,
    tertiaryFixedDim: 0xFFDCC5A8,
    onTertiaryFixedVariant: 0xFF6B4A2A,
    surfaceDim: 0xFF000000,
    surfaceBright: 0xFF333333,
    surfaceContainerLowest: 0xFF000000,
    surfaceContainerLow: 0xFF141414,
    surfaceContainer: 0xFF1A1A1A,
    surfaceContainerHigh: 0xFF262626,
    surfaceContainerHighest: 0xFF303030,
  });

  static get(): Md3ColorScheme {
    return ThemeTokensDark.scheme.copy();
  }
}

/** 基准 token 选择器：深/浅各一套的入口 */
export class ThemeTokens {
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? ThemeTokensDark.get() : ThemeTokensLight.get();
  }

  /**
   * 当前生效色板（从 AppStorage 读，供非 UI 组件 / 静态工具方法使用）。
   * 页面组件优先用 @StorageLink('appColorScheme') 的 this.colors；
   * 服务层、static 方法、AlertDialog 配置对象等拿不到 this 的地方用这里。
   */
  static current(): Md3ColorScheme {
    const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>('appColorScheme');
    return cached !== undefined ? cached : ThemeTokens.forDark(false);
  }

  /**
   * 评分星色（暖金）——主题 token 集中定义，改配色只改这里。
   * 不塞进 Md3Colors：那会要求 10 套预设 + 自定义主题全部补字段，兼容性风险大。
   */
  static ratingColor(darkTheme: boolean): number {
    return darkTheme ? 0xFFFFC44D : 0xFFE8A33D;
  }

  /** 按色板背景亮度自动选评分星色（页面组件用这个，不必自己判断深浅） */
  static ratingColorOf(colors: Md3ColorScheme): number {
    const bg: number = colors.background;
    const r: number = (bg >>> 16) & 0xFF;
    const g: number = (bg >>> 8) & 0xFF;
    const b: number = bg & 0xFF;
    const brightness: number = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
    return ThemeTokens.ratingColor(brightness < 0.3);
  }

  /** 深色下按 AMOLED 设置压黑 */
  static forAmoled(darkTheme: boolean, isAmoled: boolean): Md3ColorScheme {
    return ThemeTokens.forDark(darkTheme).applyAmoled(darkTheme, isAmoled);
  }
}

/**
 * 开关（Toggle）MD3 语义配色 —— 全工程 56 处开关共用，避免深色主题下
 * 「亮 primary 轨道 + 系统默认浅灰拇指」糊成一片（浅蓝底浅灰点看不清）。
 *   · 选中轨道：primaryContainer（深色是可读的深蓝/深暖色，浅色是柔和浅色）
 *   · 拇指：onPrimaryContainer（与选中轨道永远高对比，深浅主题都成立）
 *   · 未选中轨道：surfaceContainerHighest，半透明时先合成到不透明的 surface 上
 */
export function switchSelectedColor(colors: Md3ColorScheme): number {
  return colors.primaryContainer;
}

/** 开关拇指色：与 switchSelectedColor() 成对使用 */
export function switchPointColor(colors: Md3ColorScheme): number {
  return colors.onPrimaryContainer;
}

/** 开关双态样式（未选中轨道 + 拇指色） */
export function switchStyleFor(colors: Md3ColorScheme): SwitchStyle {
  const offTrack: number = Md3ColorScheme.alphaOf(colors.surfaceContainerHighest) < 255
    ? Md3ColorScheme.over(colors.surfaceContainerHighest, colors.surface)
    : colors.surfaceContainerHighest;
  return {
    unselectedColor: offTrack,
    pointColor: switchPointColor(colors),
  };
}
