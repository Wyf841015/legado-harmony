/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/theme/colorScheme/*ColorScheme.kt
 *              + app/src/main/java/io/legado/app/ui/theme/AppThemeMode.kt
 *              + app/src/main/java/io/legado/app/ui/theme/ThemeEngine.kt（预设表 / 回退 / AMOLED / 透明化）
 *
 * 实现的 10 套预设（legado-MD3 内置配色，颜色值原样搬运，含 Transparent 的 alpha 通道）：
 *   August / Carlotta / Elink / GR / Koharu / Lemon / Mujika / Phoebe / Sora / Transparent
 * 上游另有 WH、Yuuka 两套，本工程按任务范围未纳入；遇到未知名一律回退到默认 GR。
 *
 * 差异：
 *   · Kotlin `internal object XxxColorScheme : BaseColorScheme()` → ArkTS 类 + 静态 light/dark 字段
 *   · Compose ColorScheme → Md3ColorScheme（见 ThemeTokens.ets），颜色为 0xAARRGGBB number
 *   · Kotlin Map<AppThemeMode, BaseColorScheme> → ColorSchemes 静态注册表（按字符串名查，大小写不敏感）
 *   · displayName 是按主色色相起的展示名（上游只有英文枚举名，没有官方中译）
 */
import { Md3ColorScheme } from './ThemeTokens';
import {
  isCustomSchemeName, seedOfSchemeName, schemeNameOfSeed, customSchemeOfName
} from './CustomThemeRegistry';

/** 默认配色：ThemeEngine.resolveBaseColorScheme 里 `?: GRColorScheme` 的回退值 */
export const DEFAULT_COLOR_SCHEME_NAME: string = 'HMOS';

/** 强制不透明时 Transparent 退化成的预设名（上游是 WH，本工程未纳入，退回默认） */
export const OPAQUE_FALLBACK_COLOR_SCHEME_NAME: string = 'HMOS';

/** 全部预设名（顺序即配色列表展示顺序） */
export const COLOR_SCHEME_NAMES: string[] = [
  'HMOS', 'August', 'Carlotta', 'Elink', 'GR', 'Koharu', 'Lemon', 'Mujika', 'Phoebe', 'Sora', 'Transparent',
];

/**
 * legado {@code AugustColorScheme}：亮色 + 暗色各 47 个 MD3 语义色。
 */
export class AugustColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFF8F4C37,  // 主色
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFFFDBD1,  // 主色容器
    onPrimaryContainer: 0xFF723522,  // 主色容器前景
    secondary: 0xFF77574D,  // 次色
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFFFDBD1,  // 次色容器
    onSecondaryContainer: 0xFF5D4037,  // 次色容器前景
    tertiary: 0xFF6B5D2F,  // 第三色
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFF5E1A7,  // 第三色容器
    onTertiaryContainer: 0xFF524619,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF93000A,  // 错误容器前景
    background: 0xFFFFF8F6,  // 页面背景
    onBackground: 0xFF231917,  // 页面背景前景
    surface: 0xFFFFF8F6,  // 表面
    onSurface: 0xFF231917,  // 表面前景
    surfaceVariant: 0xFFF5DED7,  // 表面变体
    onSurfaceVariant: 0xFF53433F,  // 表面变体前景
    outline: 0xFF85736E,  // 描边
    outlineVariant: 0xFFD8C2BC,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF392E2B,  // 反色表面
    inverseOnSurface: 0xFFFFEDE8,  // 反色表面前景
    inversePrimary: 0xFFFFB59F,  // 反色主色
    primaryFixed: 0xFFFFDBD1,  // 主色固定
    onPrimaryFixed: 0xFF3A0B01,  // 主色固定前景
    primaryFixedDim: 0xFFFFB59F,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF723522,  // 主色固定变体前景
    secondaryFixed: 0xFFFFDBD1,  // 次色固定
    onSecondaryFixed: 0xFF2C150E,  // 次色固定前景
    secondaryFixedDim: 0xFFE7BDB2,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5D4037,  // 次色固定变体前景
    tertiaryFixed: 0xFFF5E1A7,  // 第三色固定
    onTertiaryFixed: 0xFF231B00,  // 第三色固定前景
    tertiaryFixedDim: 0xFFD8C68D,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF524619,  // 第三色固定变体前景
    surfaceDim: 0xFFE8D6D2,  // 最暗表面
    surfaceBright: 0xFFFFF8F6,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFFF1ED,  // 容器低
    surfaceContainer: 0xFFFCEAE5,  // 容器
    surfaceContainerHigh: 0xFFF7E4E0,  // 容器高
    surfaceContainerHighest: 0xFFF1DFDA,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFFFB59F,  // 主色
    onPrimary: 0xFF561F0E,  // 主色前景
    primaryContainer: 0xFF723522,  // 主色容器
    onPrimaryContainer: 0xFFFFDBD1,  // 主色容器前景
    secondary: 0xFFE7BDB2,  // 次色
    onSecondary: 0xFF442A22,  // 次色前景
    secondaryContainer: 0xFF5D4037,  // 次色容器
    onSecondaryContainer: 0xFFFFDBD1,  // 次色容器前景
    tertiary: 0xFFD8C68D,  // 第三色
    onTertiary: 0xFF3A2F05,  // 第三色前景
    tertiaryContainer: 0xFF524619,  // 第三色容器
    onTertiaryContainer: 0xFFF5E1A7,  // 第三色容器前景
    error: 0xFFFFB4AB,  // 错误色
    onError: 0xFF690005,  // 错误色前景
    errorContainer: 0xFF93000A,  // 错误容器
    onErrorContainer: 0xFFFFDAD6,  // 错误容器前景
    background: 0xFF1A110F,  // 页面背景
    onBackground: 0xFFF1DFDA,  // 页面背景前景
    surface: 0xFF1A110F,  // 表面
    onSurface: 0xFFF1DFDA,  // 表面前景
    surfaceVariant: 0xFF53433F,  // 表面变体
    onSurfaceVariant: 0xFFD8C2BC,  // 表面变体前景
    outline: 0xFFA08C87,  // 描边
    outlineVariant: 0xFF53433F,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFF1DFDA,  // 反色表面
    inverseOnSurface: 0xFF392E2B,  // 反色表面前景
    inversePrimary: 0xFF8F4C37,  // 反色主色
    primaryFixed: 0xFFFFDBD1,  // 主色固定
    onPrimaryFixed: 0xFF3A0B01,  // 主色固定前景
    primaryFixedDim: 0xFFFFB59F,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF723522,  // 主色固定变体前景
    secondaryFixed: 0xFFFFDBD1,  // 次色固定
    onSecondaryFixed: 0xFF2C150E,  // 次色固定前景
    secondaryFixedDim: 0xFFE7BDB2,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5D4037,  // 次色固定变体前景
    tertiaryFixed: 0xFFF5E1A7,  // 第三色固定
    onTertiaryFixed: 0xFF231B00,  // 第三色固定前景
    tertiaryFixedDim: 0xFFD8C68D,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF524619,  // 第三色固定变体前景
    surfaceDim: 0xFF1A110F,  // 最暗表面
    surfaceBright: 0xFF423734,  // 最亮表面
    surfaceContainerLowest: 0xFF140C0A,  // 容器最低
    surfaceContainerLow: 0xFF231917,  // 容器低
    surfaceContainer: 0xFF271D1B,  // 容器
    surfaceContainerHigh: 0xFF322825,  // 容器高
    surfaceContainerHighest: 0xFF3D322F,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? AugustColorScheme.dark : AugustColorScheme.light;
  }
}

/**
 * legado {@code CarlottaColorScheme}：亮色 + 暗色各 47 个 MD3 语义色。
 */
export class CarlottaColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFF8B4A62,  // 主色
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFFFD9E3,  // 主色容器
    onPrimaryContainer: 0xFF6F334A,  // 主色容器前景
    secondary: 0xFF74565F,  // 次色
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFFFD9E3,  // 次色容器
    onSecondaryContainer: 0xFF5A3F48,  // 次色容器前景
    tertiary: 0xFF7D5635,  // 第三色
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFFFDCC2,  // 第三色容器
    onTertiaryContainer: 0xFF623F20,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF93000A,  // 错误容器前景
    background: 0xFFFFF8F8,  // 页面背景
    onBackground: 0xFF22191C,  // 页面背景前景
    surface: 0xFFFFF8F8,  // 表面
    onSurface: 0xFF22191C,  // 表面前景
    surfaceVariant: 0xFFF2DDE2,  // 表面变体
    onSurfaceVariant: 0xFF514347,  // 表面变体前景
    outline: 0xFF837377,  // 描边
    outlineVariant: 0xFFD5C2C6,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF372E30,  // 反色表面
    inverseOnSurface: 0xFFFDEDF0,  // 反色表面前景
    inversePrimary: 0xFFFFB0CA,  // 反色主色
    primaryFixed: 0xFFFFD9E3,  // 主色固定
    onPrimaryFixed: 0xFF39071E,  // 主色固定前景
    primaryFixedDim: 0xFFFFB0CA,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF6F334A,  // 主色固定变体前景
    secondaryFixed: 0xFFFFD9E3,  // 次色固定
    onSecondaryFixed: 0xFF2B151D,  // 次色固定前景
    secondaryFixedDim: 0xFFE2BDC7,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5A3F48,  // 次色固定变体前景
    tertiaryFixed: 0xFFFFDCC2,  // 第三色固定
    onTertiaryFixed: 0xFF2E1500,  // 第三色固定前景
    tertiaryFixedDim: 0xFFEFBC94,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF623F20,  // 第三色固定变体前景
    surfaceDim: 0xFFE6D6D9,  // 最暗表面
    surfaceBright: 0xFFFFF8F8,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFFF0F2,  // 容器低
    surfaceContainer: 0xFFFAEAED,  // 容器
    surfaceContainerHigh: 0xFFF4E4E7,  // 容器高
    surfaceContainerHighest: 0xFFEFDFE2,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFFFB0CA,  // 主色
    onPrimary: 0xFF541D33,  // 主色前景
    primaryContainer: 0xFF6F334A,  // 主色容器
    onPrimaryContainer: 0xFFFFD9E3,  // 主色容器前景
    secondary: 0xFFE2BDC7,  // 次色
    onSecondary: 0xFF422931,  // 次色前景
    secondaryContainer: 0xFF5A3F48,  // 次色容器
    onSecondaryContainer: 0xFFFFD9E3,  // 次色容器前景
    tertiary: 0xFFEFBC94,  // 第三色
    onTertiary: 0xFF48290C,  // 第三色前景
    tertiaryContainer: 0xFF623F20,  // 第三色容器
    onTertiaryContainer: 0xFFFFDCC2,  // 第三色容器前景
    error: 0xFFFFB4AB,  // 错误色
    onError: 0xFF690005,  // 错误色前景
    errorContainer: 0xFF93000A,  // 错误容器
    onErrorContainer: 0xFFFFDAD6,  // 错误容器前景
    background: 0xFF191114,  // 页面背景
    onBackground: 0xFFEFDFE2,  // 页面背景前景
    surface: 0xFF191114,  // 表面
    onSurface: 0xFFEFDFE2,  // 表面前景
    surfaceVariant: 0xFF514347,  // 表面变体
    onSurfaceVariant: 0xFFD5C2C6,  // 表面变体前景
    outline: 0xFF9E8C90,  // 描边
    outlineVariant: 0xFF514347,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFEFDFE2,  // 反色表面
    inverseOnSurface: 0xFF372E30,  // 反色表面前景
    inversePrimary: 0xFF8B4A62,  // 反色主色
    primaryFixed: 0xFFFFD9E3,  // 主色固定
    onPrimaryFixed: 0xFF39071E,  // 主色固定前景
    primaryFixedDim: 0xFFFFB0CA,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF6F334A,  // 主色固定变体前景
    secondaryFixed: 0xFFFFD9E3,  // 次色固定
    onSecondaryFixed: 0xFF2B151D,  // 次色固定前景
    secondaryFixedDim: 0xFFE2BDC7,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5A3F48,  // 次色固定变体前景
    tertiaryFixed: 0xFFFFDCC2,  // 第三色固定
    onTertiaryFixed: 0xFF2E1500,  // 第三色固定前景
    tertiaryFixedDim: 0xFFEFBC94,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF623F20,  // 第三色固定变体前景
    surfaceDim: 0xFF191114,  // 最暗表面
    surfaceBright: 0xFF403739,  // 最亮表面
    surfaceContainerLowest: 0xFF140C0E,  // 容器最低
    surfaceContainerLow: 0xFF22191C,  // 容器低
    surfaceContainer: 0xFF261D20,  // 容器
    surfaceContainerHigh: 0xFF31282A,  // 容器高
    surfaceContainerHighest: 0xFF3C3235,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? CarlottaColorScheme.dark : CarlottaColorScheme.light;
  }
}

/**
 * legado {@code ElinkColorScheme}：亮色 + 暗色各 47 个 MD3 语义色。
 */
export class ElinkColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFF000000,  // 主色
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFF000000,  // 主色容器
    onPrimaryContainer: 0xFFFFFFFF,  // 主色容器前景
    secondary: 0xFF000000,  // 次色
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFF808080,  // 次色容器
    onSecondaryContainer: 0xFFFFFFFF,  // 次色容器前景
    tertiary: 0xFF000000,  // 第三色
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFF000000,  // 第三色容器
    onTertiaryContainer: 0xFFFFFFFF,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF93000A,  // 错误容器前景
    background: 0xFFFFFFFF,  // 页面背景
    onBackground: 0xFF000000,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 表面
    onSurface: 0xFF000000,  // 表面前景
    surfaceVariant: 0xFFFFFFFF,  // 表面变体
    onSurfaceVariant: 0xFF000000,  // 表面变体前景
    outline: 0xFF000000,  // 描边
    outlineVariant: 0xFF000000,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF313030,  // 反色表面
    inverseOnSurface: 0xFFFFFFFF,  // 反色表面前景
    inversePrimary: 0xFFFFFFFF,  // 反色主色
    primaryFixed: 0xFFFFFFFF,  // 主色固定
    onPrimaryFixed: 0xFF1A1C1C,  // 主色固定前景
    primaryFixedDim: 0xFFC6C6C7,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF454747,  // 主色固定变体前景
    secondaryFixed: 0xFFE2E2E2,  // 次色固定
    onSecondaryFixed: 0xFF1B1B1B,  // 次色固定前景
    secondaryFixedDim: 0xFFC6C6C6,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF474747,  // 次色固定变体前景
    tertiaryFixed: 0xFFFFFFFF,  // 第三色固定
    onTertiaryFixed: 0xFF1B1B1B,  // 第三色固定前景
    tertiaryFixedDim: 0xFFC6C6C6,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF474747,  // 第三色固定变体前景
    surfaceDim: 0xFFFFFFFF,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFFFFFF,  // 容器低
    surfaceContainer: 0xFFFFFFFF,  // 容器
    surfaceContainerHigh: 0xFFFFFFFF,  // 容器高
    surfaceContainerHighest: 0xFFFFFFFF,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFFFFFFF,  // 主色
    onPrimary: 0xFF000000,  // 主色前景
    primaryContainer: 0xFFFFFFFF,  // 主色容器
    onPrimaryContainer: 0xFF000000,  // 主色容器前景
    secondary: 0xFFFFFFFF,  // 次色
    onSecondary: 0xFF000000,  // 次色前景
    secondaryContainer: 0xFF808080,  // 次色容器
    onSecondaryContainer: 0xFFFFFFFF,  // 次色容器前景
    tertiary: 0xFFFFFFFF,  // 第三色
    onTertiary: 0xFF000000,  // 第三色前景
    tertiaryContainer: 0xFFFFFFFF,  // 第三色容器
    onTertiaryContainer: 0xFF000000,  // 第三色容器前景
    error: 0xFFFFB4AB,  // 错误色
    onError: 0xFF690005,  // 错误色前景
    errorContainer: 0xFF93000A,  // 错误容器
    onErrorContainer: 0xFFFFDAD6,  // 错误容器前景
    background: 0xFF000000,  // 页面背景
    onBackground: 0xFFFFFFFF,  // 页面背景前景
    surface: 0xFF000000,  // 表面
    onSurface: 0xFFFFFFFF,  // 表面前景
    surfaceVariant: 0xFF444846,  // 表面变体
    onSurfaceVariant: 0xFFC4C7C5,  // 表面变体前景
    outline: 0xFF8E918F,  // 描边
    outlineVariant: 0xFF444846,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE5E2E1,  // 反色表面
    inverseOnSurface: 0xFF313030,  // 反色表面前景
    inversePrimary: 0xFF5D5F5F,  // 反色主色
    primaryFixed: 0xFFE2E2E2,  // 主色固定
    onPrimaryFixed: 0xFF1A1C1C,  // 主色固定前景
    primaryFixedDim: 0xFFC6C6C7,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF454747,  // 主色固定变体前景
    secondaryFixed: 0xFFE2E2E2,  // 次色固定
    onSecondaryFixed: 0xFF1B1B1B,  // 次色固定前景
    secondaryFixedDim: 0xFFC6C6C6,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF474747,  // 次色固定变体前景
    tertiaryFixed: 0xFFE2E2E2,  // 第三色固定
    onTertiaryFixed: 0xFF1B1B1B,  // 第三色固定前景
    tertiaryFixedDim: 0xFFC6C6C6,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF474747,  // 第三色固定变体前景
    surfaceDim: 0xFF141313,  // 最暗表面
    surfaceBright: 0xFF3A3939,  // 最亮表面
    surfaceContainerLowest: 0xFF0E0E0E,  // 容器最低
    surfaceContainerLow: 0xFF1C1B1B,  // 容器低
    surfaceContainer: 0xFF000000,  // 容器
    surfaceContainerHigh: 0xFF2A2A2A,  // 容器高
    surfaceContainerHighest: 0xFF353434,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? ElinkColorScheme.dark : ElinkColorScheme.light;
  }
}

/**
 * legado {@code GRColorScheme}：亮色 + 暗色各 47 个 MD3 语义色。
 */
export class GRColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFF4C662B,  // 主色
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFCDEDA3,  // 主色容器
    onPrimaryContainer: 0xFF354E16,  // 主色容器前景
    secondary: 0xFF586249,  // 次色
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFDCE7C8,  // 次色容器
    onSecondaryContainer: 0xFF404A33,  // 次色容器前景
    tertiary: 0xFF386663,  // 第三色
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFBCECE7,  // 第三色容器
    onTertiaryContainer: 0xFF1F4E4B,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF93000A,  // 错误容器前景
    background: 0xFFF9FAEF,  // 页面背景
    onBackground: 0xFF1A1C16,  // 页面背景前景
    surface: 0xFFF9FAEF,  // 表面
    onSurface: 0xFF1A1C16,  // 表面前景
    surfaceVariant: 0xFFE1E4D5,  // 表面变体
    onSurfaceVariant: 0xFF44483D,  // 表面变体前景
    outline: 0xFF75796C,  // 描边
    outlineVariant: 0xFFC5C8BA,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF2F312A,  // 反色表面
    inverseOnSurface: 0xFFF1F2E6,  // 反色表面前景
    inversePrimary: 0xFFB1D18A,  // 反色主色
    primaryFixed: 0xFFCDEDA3,  // 主色固定
    onPrimaryFixed: 0xFF102000,  // 主色固定前景
    primaryFixedDim: 0xFFB1D18A,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF354E16,  // 主色固定变体前景
    secondaryFixed: 0xFFDCE7C8,  // 次色固定
    onSecondaryFixed: 0xFF181E0B,  // 次色固定前景
    secondaryFixedDim: 0xFFBFCBAD,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF404A33,  // 次色固定变体前景
    tertiaryFixed: 0xFFBCECE7,  // 第三色固定
    onTertiaryFixed: 0xFF00201E,  // 第三色固定前景
    tertiaryFixedDim: 0xFFA0D0CB,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF1F4E4B,  // 第三色固定变体前景
    surfaceDim: 0xFFDADBD0,  // 最暗表面
    surfaceBright: 0xFFF9FAEF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFF3F4E9,  // 容器低
    surfaceContainer: 0xFFEEEFE3,  // 容器
    surfaceContainerHigh: 0xFFE8E9DE,  // 容器高
    surfaceContainerHighest: 0xFFE2E3D8,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFB1D18A,  // 主色
    onPrimary: 0xFF1F3701,  // 主色前景
    primaryContainer: 0xFF354E16,  // 主色容器
    onPrimaryContainer: 0xFFCDEDA3,  // 主色容器前景
    secondary: 0xFFBFCBAD,  // 次色
    onSecondary: 0xFF2A331E,  // 次色前景
    secondaryContainer: 0xFF404A33,  // 次色容器
    onSecondaryContainer: 0xFFDCE7C8,  // 次色容器前景
    tertiary: 0xFFA0D0CB,  // 第三色
    onTertiary: 0xFF003735,  // 第三色前景
    tertiaryContainer: 0xFF1F4E4B,  // 第三色容器
    onTertiaryContainer: 0xFFBCECE7,  // 第三色容器前景
    error: 0xFFFFB4AB,  // 错误色
    onError: 0xFF690005,  // 错误色前景
    errorContainer: 0xFF93000A,  // 错误容器
    onErrorContainer: 0xFFFFDAD6,  // 错误容器前景
    background: 0xFF12140E,  // 页面背景
    onBackground: 0xFFE2E3D8,  // 页面背景前景
    surface: 0xFF12140E,  // 表面
    onSurface: 0xFFE2E3D8,  // 表面前景
    surfaceVariant: 0xFF44483D,  // 表面变体
    onSurfaceVariant: 0xFFC5C8BA,  // 表面变体前景
    outline: 0xFF8F9285,  // 描边
    outlineVariant: 0xFF44483D,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE2E3D8,  // 反色表面
    inverseOnSurface: 0xFF2F312A,  // 反色表面前景
    inversePrimary: 0xFF4C662B,  // 反色主色
    primaryFixed: 0xFFCDEDA3,  // 主色固定
    onPrimaryFixed: 0xFF102000,  // 主色固定前景
    primaryFixedDim: 0xFFB1D18A,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF354E16,  // 主色固定变体前景
    secondaryFixed: 0xFFDCE7C8,  // 次色固定
    onSecondaryFixed: 0xFF181E0B,  // 次色固定前景
    secondaryFixedDim: 0xFFBFCBAD,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF404A33,  // 次色固定变体前景
    tertiaryFixed: 0xFFBCECE7,  // 第三色固定
    onTertiaryFixed: 0xFF00201E,  // 第三色固定前景
    tertiaryFixedDim: 0xFFA0D0CB,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF1F4E4B,  // 第三色固定变体前景
    surfaceDim: 0xFF12140E,  // 最暗表面
    surfaceBright: 0xFF383A32,  // 最亮表面
    surfaceContainerLowest: 0xFF0C0F09,  // 容器最低
    surfaceContainerLow: 0xFF1A1C16,  // 容器低
    surfaceContainer: 0xFF1E201A,  // 容器
    surfaceContainerHigh: 0xFF282B24,  // 容器高
    surfaceContainerHighest: 0xFF33362E,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? GRColorScheme.dark : GRColorScheme.light;
  }
}

/**
 * legado {@code KoharuColorScheme}：亮色 + 暗色各 47 个 MD3 语义色。
 */
export class KoharuColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFF8F4A4D,  // 主色
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFFFDADA,  // 主色容器
    onPrimaryContainer: 0xFF3B080E,  // 主色容器前景
    secondary: 0xFF765657,  // 次色
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFFFDADA,  // 次色容器
    onSecondaryContainer: 0xFF2C1516,  // 次色容器前景
    tertiary: 0xFF755A2F,  // 第三色
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFFFDDB0,  // 第三色容器
    onTertiaryContainer: 0xFF291800,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF93000A,  // 错误容器前景
    background: 0xFFFFF8F7,  // 页面背景
    onBackground: 0xFF221919,  // 页面背景前景
    surface: 0xFFFFF8F7,  // 表面
    onSurface: 0xFF221919,  // 表面前景
    surfaceVariant: 0xFFF4DDDD,  // 表面变体
    onSurfaceVariant: 0xFF524343,  // 表面变体前景
    outline: 0xFF857373,  // 描边
    outlineVariant: 0xFFD7C1C1,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF382E2E,  // 反色表面
    inverseOnSurface: 0xFFFFEDEC,  // 反色表面前景
    inversePrimary: 0xFFFFB3B4,  // 反色主色
    primaryFixed: 0xFFFFDADA,  // 主色固定
    onPrimaryFixed: 0xFF3B080E,  // 主色固定前景
    primaryFixedDim: 0xFFFFB3B4,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF733337,  // 主色固定变体前景
    secondaryFixed: 0xFFFFDADA,  // 次色固定
    onSecondaryFixed: 0xFF2C1516,  // 次色固定前景
    secondaryFixedDim: 0xFFE6BDBD,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5D3F40,  // 次色固定变体前景
    tertiaryFixed: 0xFFFFDDB0,  // 第三色固定
    onTertiaryFixed: 0xFF291800,  // 第三色固定前景
    tertiaryFixedDim: 0xFFE6C18D,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF5B421A,  // 第三色固定变体前景
    surfaceDim: 0xFFE8D6D6,  // 最暗表面
    surfaceBright: 0xFFFFF8F7,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFFF0F0,  // 容器低
    surfaceContainer: 0xFFFCEAE9,  // 容器
    surfaceContainerHigh: 0xFFF6E4E4,  // 容器高
    surfaceContainerHighest: 0xFFF0DEDE,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFFFB3B4,  // 主色
    onPrimary: 0xFF561D22,  // 主色前景
    primaryContainer: 0xFF733337,  // 主色容器
    onPrimaryContainer: 0xFFFFDADA,  // 主色容器前景
    secondary: 0xFFE6BDBD,  // 次色
    onSecondary: 0xFF44292A,  // 次色前景
    secondaryContainer: 0xFF5D3F40,  // 次色容器
    onSecondaryContainer: 0xFFFFDADA,  // 次色容器前景
    tertiary: 0xFFE6C18D,  // 第三色
    onTertiary: 0xFF422C05,  // 第三色前景
    tertiaryContainer: 0xFF5B421A,  // 第三色容器
    onTertiaryContainer: 0xFFFFDDB0,  // 第三色容器前景
    error: 0xFFFFB4AB,  // 错误色
    onError: 0xFF690005,  // 错误色前景
    errorContainer: 0xFF93000A,  // 错误容器
    onErrorContainer: 0xFFFFDAD6,  // 错误容器前景
    background: 0xFF1A1111,  // 页面背景
    onBackground: 0xFFF0DEDE,  // 页面背景前景
    surface: 0xFF1A1111,  // 表面
    onSurface: 0xFFF0DEDE,  // 表面前景
    surfaceVariant: 0xFF524343,  // 表面变体
    onSurfaceVariant: 0xFFD7C1C1,  // 表面变体前景
    outline: 0xFF9F8C8C,  // 描边
    outlineVariant: 0xFF524343,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFF0DEDE,  // 反色表面
    inverseOnSurface: 0xFF382E2E,  // 反色表面前景
    inversePrimary: 0xFF8F4A4D,  // 反色主色
    primaryFixed: 0xFFFFDADA,  // 主色固定
    onPrimaryFixed: 0xFF3B080E,  // 主色固定前景
    primaryFixedDim: 0xFFFFB3B4,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF733337,  // 主色固定变体前景
    secondaryFixed: 0xFFFFDADA,  // 次色固定
    onSecondaryFixed: 0xFF2C1516,  // 次色固定前景
    secondaryFixedDim: 0xFFE6BDBD,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5D3F40,  // 次色固定变体前景
    tertiaryFixed: 0xFFFFDDB0,  // 第三色固定
    onTertiaryFixed: 0xFF291800,  // 第三色固定前景
    tertiaryFixedDim: 0xFFE6C18D,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF5B421A,  // 第三色固定变体前景
    surfaceDim: 0xFF1A1111,  // 最暗表面
    surfaceBright: 0xFF413737,  // 最亮表面
    surfaceContainerLowest: 0xFF140C0C,  // 容器最低
    surfaceContainerLow: 0xFF221919,  // 容器低
    surfaceContainer: 0xFF271D1D,  // 容器
    surfaceContainerHigh: 0xFF322828,  // 容器高
    surfaceContainerHighest: 0xFF3D3232,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? KoharuColorScheme.dark : KoharuColorScheme.light;
  }
}

/**
 * legado {@code LemonColorScheme}：亮色 + 暗色各 47 个 MD3 语义色。
 */
export class LemonColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFF6D5E0F,  // 主色
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFF8E287,  // 主色容器
    onPrimaryContainer: 0xFF534600,  // 主色容器前景
    secondary: 0xFF665E40,  // 次色
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFEEE2BC,  // 次色容器
    onSecondaryContainer: 0xFF4E472A,  // 次色容器前景
    tertiary: 0xFF43664E,  // 第三色
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFC5ECCE,  // 第三色容器
    onTertiaryContainer: 0xFF2C4E38,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF93000A,  // 错误容器前景
    background: 0xFFFFF9EE,  // 页面背景
    onBackground: 0xFF1E1B13,  // 页面背景前景
    surface: 0xFFFFF9EE,  // 表面
    onSurface: 0xFF1E1B13,  // 表面前景
    surfaceVariant: 0xFFEAE2D0,  // 表面变体
    onSurfaceVariant: 0xFF4B4739,  // 表面变体前景
    outline: 0xFF7C7767,  // 描边
    outlineVariant: 0xFFCDC6B4,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF333027,  // 反色表面
    inverseOnSurface: 0xFFF7F0E2,  // 反色表面前景
    inversePrimary: 0xFFDBC66E,  // 反色主色
    primaryFixed: 0xFFF8E287,  // 主色固定
    onPrimaryFixed: 0xFF221B00,  // 主色固定前景
    primaryFixedDim: 0xFFDBC66E,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF534600,  // 主色固定变体前景
    secondaryFixed: 0xFFEEE2BC,  // 次色固定
    onSecondaryFixed: 0xFF201B04,  // 次色固定前景
    secondaryFixedDim: 0xFFD1C6A1,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF4E472A,  // 次色固定变体前景
    tertiaryFixed: 0xFFC5ECCE,  // 第三色固定
    onTertiaryFixed: 0xFF002111,  // 第三色固定前景
    tertiaryFixedDim: 0xFFA9D0B3,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF2C4E38,  // 第三色固定变体前景
    surfaceDim: 0xFFE0D9CC,  // 最暗表面
    surfaceBright: 0xFFFFF9EE,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFAF3E5,  // 容器低
    surfaceContainer: 0xFFF4EDDF,  // 容器
    surfaceContainerHigh: 0xFFEEE8DA,  // 容器高
    surfaceContainerHighest: 0xFFE8E2D4,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFDBC66E,  // 主色
    onPrimary: 0xFF3A3000,  // 主色前景
    primaryContainer: 0xFF534600,  // 主色容器
    onPrimaryContainer: 0xFFF8E287,  // 主色容器前景
    secondary: 0xFFD1C6A1,  // 次色
    onSecondary: 0xFF363016,  // 次色前景
    secondaryContainer: 0xFF4E472A,  // 次色容器
    onSecondaryContainer: 0xFFEEE2BC,  // 次色容器前景
    tertiary: 0xFFA9D0B3,  // 第三色
    onTertiary: 0xFF143723,  // 第三色前景
    tertiaryContainer: 0xFF2C4E38,  // 第三色容器
    onTertiaryContainer: 0xFFC5ECCE,  // 第三色容器前景
    error: 0xFFFFB4AB,  // 错误色
    onError: 0xFF690005,  // 错误色前景
    errorContainer: 0xFF93000A,  // 错误容器
    onErrorContainer: 0xFFFFDAD6,  // 错误容器前景
    background: 0xFF15130B,  // 页面背景
    onBackground: 0xFFE8E2D4,  // 页面背景前景
    surface: 0xFF15130B,  // 表面
    onSurface: 0xFFE8E2D4,  // 表面前景
    surfaceVariant: 0xFF4B4739,  // 表面变体
    onSurfaceVariant: 0xFFCDC6B4,  // 表面变体前景
    outline: 0xFF969080,  // 描边
    outlineVariant: 0xFF4B4739,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE8E2D4,  // 反色表面
    inverseOnSurface: 0xFF333027,  // 反色表面前景
    inversePrimary: 0xFF6D5E0F,  // 反色主色
    primaryFixed: 0xFFF8E287,  // 主色固定
    onPrimaryFixed: 0xFF221B00,  // 主色固定前景
    primaryFixedDim: 0xFFDBC66E,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF534600,  // 主色固定变体前景
    secondaryFixed: 0xFFEEE2BC,  // 次色固定
    onSecondaryFixed: 0xFF201B04,  // 次色固定前景
    secondaryFixedDim: 0xFFD1C6A1,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF4E472A,  // 次色固定变体前景
    tertiaryFixed: 0xFFC5ECCE,  // 第三色固定
    onTertiaryFixed: 0xFF002111,  // 第三色固定前景
    tertiaryFixedDim: 0xFFA9D0B3,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF2C4E38,  // 第三色固定变体前景
    surfaceDim: 0xFF15130B,  // 最暗表面
    surfaceBright: 0xFF3C3930,  // 最亮表面
    surfaceContainerLowest: 0xFF100E07,  // 容器最低
    surfaceContainerLow: 0xFF1E1B13,  // 容器低
    surfaceContainer: 0xFF222017,  // 容器
    surfaceContainerHigh: 0xFF2D2A21,  // 容器高
    surfaceContainerHighest: 0xFF38352B,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? LemonColorScheme.dark : LemonColorScheme.light;
  }
}

/**
 * legado {@code MujikaColorScheme}：亮色 + 暗色各 47 个 MD3 语义色。
 */
export class MujikaColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFF8E4958,  // 主色
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFFFD9DF,  // 主色容器
    onPrimaryContainer: 0xFF713341,  // 主色容器前景
    secondary: 0xFF75565C,  // 次色
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFFFD9DF,  // 次色容器
    onSecondaryContainer: 0xFF5C3F44,  // 次色容器前景
    tertiary: 0xFF4D5C92,  // 第三色
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFDCE1FF,  // 第三色容器
    onTertiaryContainer: 0xFF354479,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF93000A,  // 错误容器前景
    background: 0xFFFFF8F7,  // 页面背景
    onBackground: 0xFF22191B,  // 页面背景前景
    surface: 0xFFFFF8F7,  // 表面
    onSurface: 0xFF22191B,  // 表面前景
    surfaceVariant: 0xFFF3DDE0,  // 表面变体
    onSurfaceVariant: 0xFF524345,  // 表面变体前景
    outline: 0xFF847375,  // 描边
    outlineVariant: 0xFFD6C2C4,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF382E2F,  // 反色表面
    inverseOnSurface: 0xFFFEEDEE,  // 反色表面前景
    inversePrimary: 0xFFFFB1C0,  // 反色主色
    primaryFixed: 0xFFFFD9DF,  // 主色固定
    onPrimaryFixed: 0xFF3A0717,  // 主色固定前景
    primaryFixedDim: 0xFFFFB1C0,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF713341,  // 主色固定变体前景
    secondaryFixed: 0xFFFFD9DF,  // 次色固定
    onSecondaryFixed: 0xFF2B151A,  // 次色固定前景
    secondaryFixedDim: 0xFFE4BDC3,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5C3F44,  // 次色固定变体前景
    tertiaryFixed: 0xFFDCE1FF,  // 第三色固定
    onTertiaryFixed: 0xFF04174B,  // 第三色固定前景
    tertiaryFixedDim: 0xFFB6C4FF,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF354479,  // 第三色固定变体前景
    surfaceDim: 0xFFE7D6D8,  // 最暗表面
    surfaceBright: 0xFFFFF8F7,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFFF0F1,  // 容器低
    surfaceContainer: 0xFFFBEAEB,  // 容器
    surfaceContainerHigh: 0xFFF5E4E6,  // 容器高
    surfaceContainerHighest: 0xFFEFDEE0,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFFFB1C0,  // 主色
    onPrimary: 0xFF551D2B,  // 主色前景
    primaryContainer: 0xFF713341,  // 主色容器
    onPrimaryContainer: 0xFFFFD9DF,  // 主色容器前景
    secondary: 0xFFE4BDC3,  // 次色
    onSecondary: 0xFF43292E,  // 次色前景
    secondaryContainer: 0xFF5C3F44,  // 次色容器
    onSecondaryContainer: 0xFFFFD9DF,  // 次色容器前景
    tertiary: 0xFFB6C4FF,  // 第三色
    onTertiary: 0xFF1D2D61,  // 第三色前景
    tertiaryContainer: 0xFF354479,  // 第三色容器
    onTertiaryContainer: 0xFFDCE1FF,  // 第三色容器前景
    error: 0xFFFFB4AB,  // 错误色
    onError: 0xFF690005,  // 错误色前景
    errorContainer: 0xFF93000A,  // 错误容器
    onErrorContainer: 0xFFFFDAD6,  // 错误容器前景
    background: 0xFF191113,  // 页面背景
    onBackground: 0xFFEFDEE0,  // 页面背景前景
    surface: 0xFF191113,  // 表面
    onSurface: 0xFFEFDEE0,  // 表面前景
    surfaceVariant: 0xFF524345,  // 表面变体
    onSurfaceVariant: 0xFFD6C2C4,  // 表面变体前景
    outline: 0xFF9F8C8F,  // 描边
    outlineVariant: 0xFF524345,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFEFDEE0,  // 反色表面
    inverseOnSurface: 0xFF382E2F,  // 反色表面前景
    inversePrimary: 0xFF8E4958,  // 反色主色
    primaryFixed: 0xFFFFD9DF,  // 主色固定
    onPrimaryFixed: 0xFF3A0717,  // 主色固定前景
    primaryFixedDim: 0xFFFFB1C0,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF713341,  // 主色固定变体前景
    secondaryFixed: 0xFFFFD9DF,  // 次色固定
    onSecondaryFixed: 0xFF2B151A,  // 次色固定前景
    secondaryFixedDim: 0xFFE4BDC3,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5C3F44,  // 次色固定变体前景
    tertiaryFixed: 0xFFDCE1FF,  // 第三色固定
    onTertiaryFixed: 0xFF04174B,  // 第三色固定前景
    tertiaryFixedDim: 0xFFB6C4FF,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF354479,  // 第三色固定变体前景
    surfaceDim: 0xFF191113,  // 最暗表面
    surfaceBright: 0xFF413738,  // 最亮表面
    surfaceContainerLowest: 0xFF140C0D,  // 容器最低
    surfaceContainerLow: 0xFF22191B,  // 容器低
    surfaceContainer: 0xFF261D1F,  // 容器
    surfaceContainerHigh: 0xFF312829,  // 容器高
    surfaceContainerHighest: 0xFF3C3234,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? MujikaColorScheme.dark : MujikaColorScheme.light;
  }
}

/**
 * legado {@code PhoebeColorScheme}：亮色 + 暗色各 47 个 MD3 语义色。
 */
export class PhoebeColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFF6B5E10,  // 主色
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFF6E388,  // 主色容器
    onPrimaryContainer: 0xFF524700,  // 主色容器前景
    secondary: 0xFF475D92,  // 次色
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFD9E2FF,  // 次色容器
    onSecondaryContainer: 0xFF2F4578,  // 次色容器前景
    tertiary: 0xFF01677D,  // 第三色
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFB3EBFF,  // 第三色容器
    onTertiaryContainer: 0xFF004E5F,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF93000A,  // 错误容器前景
    background: 0xFFFFF9EC,  // 页面背景
    onBackground: 0xFF1E1C13,  // 页面背景前景
    surface: 0xFFFFF9EC,  // 表面
    onSurface: 0xFF1E1C13,  // 表面前景
    surfaceVariant: 0xFFE9E2D0,  // 表面变体
    onSurfaceVariant: 0xFF4A4739,  // 表面变体前景
    outline: 0xFF7C7768,  // 描边
    outlineVariant: 0xFFCCC6B4,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF333027,  // 反色表面
    inverseOnSurface: 0xFFF6F0E2,  // 反色表面前景
    inversePrimary: 0xFFD9C76F,  // 反色主色
    primaryFixed: 0xFFF6E388,  // 主色固定
    onPrimaryFixed: 0xFF211B00,  // 主色固定前景
    primaryFixedDim: 0xFFD9C76F,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF524700,  // 主色固定变体前景
    secondaryFixed: 0xFFD9E2FF,  // 次色固定
    onSecondaryFixed: 0xFF001946,  // 次色固定前景
    secondaryFixedDim: 0xFFB1C5FF,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF2F4578,  // 次色固定变体前景
    tertiaryFixed: 0xFFB3EBFF,  // 第三色固定
    onTertiaryFixed: 0xFF001F27,  // 第三色固定前景
    tertiaryFixedDim: 0xFF86D1EA,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF004E5F,  // 第三色固定变体前景
    surfaceDim: 0xFFDFDACC,  // 最暗表面
    surfaceBright: 0xFFFFF9EC,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFF9F3E5,  // 容器低
    surfaceContainer: 0xFFF4EDDF,  // 容器
    surfaceContainerHigh: 0xFFEEE8DA,  // 容器高
    surfaceContainerHighest: 0xFFE8E2D4,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFD9C76F,  // 主色
    onPrimary: 0xFF383000,  // 主色前景
    primaryContainer: 0xFF524700,  // 主色容器
    onPrimaryContainer: 0xFFF6E388,  // 主色容器前景
    secondary: 0xFFB1C5FF,  // 次色
    onSecondary: 0xFF162E60,  // 次色前景
    secondaryContainer: 0xFF2F4578,  // 次色容器
    onSecondaryContainer: 0xFFD9E2FF,  // 次色容器前景
    tertiary: 0xFF86D1EA,  // 第三色
    onTertiary: 0xFF003642,  // 第三色前景
    tertiaryContainer: 0xFF004E5F,  // 第三色容器
    onTertiaryContainer: 0xFFB3EBFF,  // 第三色容器前景
    error: 0xFFFFB4AB,  // 错误色
    onError: 0xFF690005,  // 错误色前景
    errorContainer: 0xFF93000A,  // 错误容器
    onErrorContainer: 0xFFFFDAD6,  // 错误容器前景
    background: 0xFF15130C,  // 页面背景
    onBackground: 0xFFE8E2D4,  // 页面背景前景
    surface: 0xFF15130C,  // 表面
    onSurface: 0xFFE8E2D4,  // 表面前景
    surfaceVariant: 0xFF4A4739,  // 表面变体
    onSurfaceVariant: 0xFFCCC6B4,  // 表面变体前景
    outline: 0xFF969180,  // 描边
    outlineVariant: 0xFF4A4739,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE8E2D4,  // 反色表面
    inverseOnSurface: 0xFF333027,  // 反色表面前景
    inversePrimary: 0xFF6B5E10,  // 反色主色
    primaryFixed: 0xFFF6E388,  // 主色固定
    onPrimaryFixed: 0xFF211B00,  // 主色固定前景
    primaryFixedDim: 0xFFD9C76F,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF524700,  // 主色固定变体前景
    secondaryFixed: 0xFFD9E2FF,  // 次色固定
    onSecondaryFixed: 0xFF001946,  // 次色固定前景
    secondaryFixedDim: 0xFFB1C5FF,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF2F4578,  // 次色固定变体前景
    tertiaryFixed: 0xFFB3EBFF,  // 第三色固定
    onTertiaryFixed: 0xFF001F27,  // 第三色固定前景
    tertiaryFixedDim: 0xFF86D1EA,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF004E5F,  // 第三色固定变体前景
    surfaceDim: 0xFF15130C,  // 最暗表面
    surfaceBright: 0xFF3C3930,  // 最亮表面
    surfaceContainerLowest: 0xFF100E07,  // 容器最低
    surfaceContainerLow: 0xFF1E1C13,  // 容器低
    surfaceContainer: 0xFF222017,  // 容器
    surfaceContainerHigh: 0xFF2C2A21,  // 容器高
    surfaceContainerHighest: 0xFF37352B,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? PhoebeColorScheme.dark : PhoebeColorScheme.light;
  }
}

/**
 * legado {@code SoraColorScheme}：亮色 + 暗色各 47 个 MD3 语义色。
 */
export class SoraColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFF3B608F,  // 主色
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFD4E3FF,  // 主色容器
    onPrimaryContainer: 0xFF214876,  // 主色容器前景
    secondary: 0xFF545F71,  // 次色
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFD8E3F8,  // 次色容器
    onSecondaryContainer: 0xFF3D4758,  // 次色容器前景
    tertiary: 0xFF6D5677,  // 第三色
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFF6D9FF,  // 第三色容器
    onTertiaryContainer: 0xFF543F5E,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF93000A,  // 错误容器前景
    background: 0xFFF8F9FF,  // 页面背景
    onBackground: 0xFF191C20,  // 页面背景前景
    surface: 0xFFF8F9FF,  // 表面
    onSurface: 0xFF191C20,  // 表面前景
    surfaceVariant: 0xFFDFE2EB,  // 表面变体
    onSurfaceVariant: 0xFF43474E,  // 表面变体前景
    outline: 0xFF73777F,  // 描边
    outlineVariant: 0xFFC3C6CF,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF2E3035,  // 反色表面
    inverseOnSurface: 0xFFF0F0F7,  // 反色表面前景
    inversePrimary: 0xFFA5C9FE,  // 反色主色
    primaryFixed: 0xFFD4E3FF,  // 主色固定
    onPrimaryFixed: 0xFF001C38,  // 主色固定前景
    primaryFixedDim: 0xFFA5C9FE,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF214876,  // 主色固定变体前景
    secondaryFixed: 0xFFD8E3F8,  // 次色固定
    onSecondaryFixed: 0xFF111C2B,  // 次色固定前景
    secondaryFixedDim: 0xFFBCC7DC,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF3D4758,  // 次色固定变体前景
    tertiaryFixed: 0xFFF6D9FF,  // 第三色固定
    onTertiaryFixed: 0xFF271731,  // 第三色固定前景
    tertiaryFixedDim: 0xFFD9BDE3,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF543F5E,  // 第三色固定变体前景
    surfaceDim: 0xFFD9DAE0,  // 最暗表面
    surfaceBright: 0xFFF8F9FF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFF2F3FA,  // 容器低
    surfaceContainer: 0xFFEDEDF4,  // 容器
    surfaceContainerHigh: 0xFFE7E8EE,  // 容器高
    surfaceContainerHighest: 0xFFE1E2E9,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFA5C9FE,  // 主色
    onPrimary: 0xFF00315D,  // 主色前景
    primaryContainer: 0xFF214876,  // 主色容器
    onPrimaryContainer: 0xFFD4E3FF,  // 主色容器前景
    secondary: 0xFFBCC7DC,  // 次色
    onSecondary: 0xFF263141,  // 次色前景
    secondaryContainer: 0xFF3D4758,  // 次色容器
    onSecondaryContainer: 0xFFD8E3F8,  // 次色容器前景
    tertiary: 0xFFD9BDE3,  // 第三色
    onTertiary: 0xFF3D2946,  // 第三色前景
    tertiaryContainer: 0xFF543F5E,  // 第三色容器
    onTertiaryContainer: 0xFFF6D9FF,  // 第三色容器前景
    error: 0xFFFFB4AB,  // 错误色
    onError: 0xFF690005,  // 错误色前景
    errorContainer: 0xFF93000A,  // 错误容器
    onErrorContainer: 0xFFFFDAD6,  // 错误容器前景
    background: 0xFF111318,  // 页面背景
    onBackground: 0xFFE1E2E9,  // 页面背景前景
    surface: 0xFF111318,  // 表面
    onSurface: 0xFFE1E2E9,  // 表面前景
    surfaceVariant: 0xFF43474E,  // 表面变体
    onSurfaceVariant: 0xFFC3C6CF,  // 表面变体前景
    outline: 0xFF8D9199,  // 描边
    outlineVariant: 0xFF43474E,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE1E2E9,  // 反色表面
    inverseOnSurface: 0xFF2E3035,  // 反色表面前景
    inversePrimary: 0xFF3B608F,  // 反色主色
    primaryFixed: 0xFFD4E3FF,  // 主色固定
    onPrimaryFixed: 0xFF001C38,  // 主色固定前景
    primaryFixedDim: 0xFFA5C9FE,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF214876,  // 主色固定变体前景
    secondaryFixed: 0xFFD8E3F8,  // 次色固定
    onSecondaryFixed: 0xFF111C2B,  // 次色固定前景
    secondaryFixedDim: 0xFFBCC7DC,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF3D4758,  // 次色固定变体前景
    tertiaryFixed: 0xFFF6D9FF,  // 第三色固定
    onTertiaryFixed: 0xFF271731,  // 第三色固定前景
    tertiaryFixedDim: 0xFFD9BDE3,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF543F5E,  // 第三色固定变体前景
    surfaceDim: 0xFF111318,  // 最暗表面
    surfaceBright: 0xFF37393E,  // 最亮表面
    surfaceContainerLowest: 0xFF0C0E13,  // 容器最低
    surfaceContainerLow: 0xFF191C20,  // 容器低
    surfaceContainer: 0xFF1D2024,  // 容器
    surfaceContainerHigh: 0xFF282A2F,  // 容器高
    surfaceContainerHighest: 0xFF32353A,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? SoraColorScheme.dark : SoraColorScheme.light;
  }
}

/**
 * 鸿蒙 7 预设（默认，displayName「鸿蒙7（黄栌橙）」）。
 *
 * 2026-12-07 全量主题改造：由「系统蓝 + 冷灰」改为
 * 「黄栌橙品牌色 + 雪域灰中性 + 宇宙蓝信息色」，与 ThemeTokens 亮/暗基准逐字段对齐。
 * 本套是**外壳实际生效的色板**（DEFAULT_COLOR_SCHEME_NAME = 'HMOS'），
 * 改这里才会真正改变书架/详情/设置等界面的观感。
 */
export class HmosColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFB25534,  // 主色（黄栌橙，品牌）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFFFE4D6,  // 主色容器
    onPrimaryContainer: 0xFF5C2410,  // 主色容器前景
    secondary: 0xFF0B4CC4,  // 次色（宇宙蓝，信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFD6E8FF,  // 次色容器
    onSecondaryContainer: 0xFF003199,  // 次色容器前景
    tertiary: 0xFF7A5A3A,  // 第三色（暖褐，同族）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFEFE0CE,  // 第三色容器
    onTertiaryContainer: 0xFF4A3520,  // 第三色容器前景
    error: 0xFFE84026,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF410E0B,  // 错误容器前景
    background: 0xFFF1F3F5,  // 页面背景（雪域灰）
    onBackground: 0xFFE5000000,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 表面
    onSurface: 0xFFE5000000,  // 表面前景
    surfaceVariant: 0xFFEBEDF0,  // 表面变体
    onSurfaceVariant: 0xFF616161,  // 表面变体前景
    outline: 0xFF8C8C8C,  // 描边
    outlineVariant: 0xFFDCDCDC,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF2E2E2E,  // 反色表面
    inverseOnSurface: 0xFFF5F5F5,  // 反色表面前景
    inversePrimary: 0xFFE8A184,  // 反色主色
    primaryFixed: 0xFFFFE4D6,  // 主色固定
    onPrimaryFixed: 0xFF5C2410,  // 主色固定前景
    primaryFixedDim: 0xFFFFCDB8,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF8A3E22,  // 主色固定变体前景
    secondaryFixed: 0xFFD6E8FF,  // 次色固定
    onSecondaryFixed: 0xFF003199,  // 次色固定前景
    secondaryFixedDim: 0xFFA8C7FF,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF0B4CC4,  // 次色固定变体前景
    tertiaryFixed: 0xFFEFE0CE,  // 第三色固定
    onTertiaryFixed: 0xFF4A3520,  // 第三色固定前景
    tertiaryFixedDim: 0xFFDCC5A8,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF6B4A2A,  // 第三色固定变体前景
    surfaceDim: 0xFFE0E0E0,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFF5F6F7,  // 容器低
    surfaceContainer: 0xFFEBEDF0,  // 容器
    surfaceContainerHigh: 0xFFE0E2E5,  // 容器高
    surfaceContainerHighest: 0xFFD8DADC,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFE8A184,  // 主色
    onPrimary: 0xFF3A1B0E,  // 主色前景
    primaryContainer: 0xFF6B2E18,  // 主色容器
    onPrimaryContainer: 0xFFFFD9C6,  // 主色容器前景
    secondary: 0xFF7FB2FF,  // 次色（暗底信息色）
    onSecondary: 0xFF00204E,  // 次色前景
    secondaryContainer: 0xFF123A6B,  // 次色容器
    onSecondaryContainer: 0xFFD6E8FF,  // 次色容器前景
    tertiary: 0xFFC9A882,  // 第三色
    onTertiary: 0xFF3A2812,  // 第三色前景
    tertiaryContainer: 0xFF4A3520,  // 第三色容器
    onTertiaryContainer: 0xFFEFE0CE,  // 第三色容器前景
    error: 0xFFD94838,  // 错误色
    onError: 0xFF3A0A06,  // 错误色前景
    errorContainer: 0xFF8C1D18,  // 错误容器
    onErrorContainer: 0xFFF9DEDC,  // 错误容器前景
    background: 0xFF000000,  // 页面背景
    onBackground: 0xFFFFFFFF,  // 页面背景前景
    surface: 0xFF1A1A1A,  // 表面
    onSurface: 0xFFFFFFFF,  // 表面前景
    surfaceVariant: 0xFF262626,  // 表面变体
    onSurfaceVariant: 0xFFA9A9A9,  // 表面变体前景
    outline: 0xFF7A7A7E,  // 描边
    outlineVariant: 0xFF3A3A3E,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE6E6E6,  // 反色表面
    inverseOnSurface: 0xFF1A1A1A,  // 反色表面前景
    inversePrimary: 0xFFB25534,  // 反色主色
    primaryFixed: 0xFFFFE4D6,  // 主色固定
    onPrimaryFixed: 0xFF5C2410,  // 主色固定前景
    primaryFixedDim: 0xFFFFCDB8,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF8A3E22,  // 主色固定变体前景
    secondaryFixed: 0xFFD6E8FF,  // 次色固定
    onSecondaryFixed: 0xFF003199,  // 次色固定前景
    secondaryFixedDim: 0xFFA8C7FF,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF0B4CC4,  // 次色固定变体前景
    tertiaryFixed: 0xFFEFE0CE,  // 第三色固定
    onTertiaryFixed: 0xFF4A3520,  // 第三色固定前景
    tertiaryFixedDim: 0xFFDCC5A8,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF6B4A2A,  // 第三色固定变体前景
    surfaceDim: 0xFF000000,  // 最暗表面
    surfaceBright: 0xFF333333,  // 最亮表面
    surfaceContainerLowest: 0xFF000000,  // 容器最低
    surfaceContainerLow: 0xFF141414,  // 容器低
    surfaceContainer: 0xFF1A1A1A,  // 容器
    surfaceContainerHigh: 0xFF262626,  // 容器高
    surfaceContainerHighest: 0xFF303030,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? HmosColorScheme.dark : HmosColorScheme.light;
  }
}

/**
 * legado {@code TransparentColorScheme}：亮色 + 暗色各 47 个 MD3 语义色。
 */
export class TransparentColorScheme {
  /** 亮色方案（Compose lightColorScheme(...) 等价） */
  static readonly light: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFF000000,  // 主色
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xB0FFFFFF,  // 主色容器
    onPrimaryContainer: 0xFF000000,  // 主色容器前景
    secondary: 0xFF000000,  // 次色
    onSecondary: 0xB0FFFFFF,  // 次色前景
    secondaryContainer: 0xB0FFFFFF,  // 次色容器
    onSecondaryContainer: 0xFF000000,  // 次色容器前景
    tertiary: 0xFF000000,  // 第三色
    onTertiary: 0xFF000000,  // 第三色前景
    tertiaryContainer: 0xB0FFFFFF,  // 第三色容器
    onTertiaryContainer: 0xFF000000,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFFFDAD6,  // 错误容器
    onErrorContainer: 0xFF93000A,  // 错误容器前景
    background: 0x00FFFFFF,  // 页面背景
    onBackground: 0xFF1E1C13,  // 页面背景前景
    surface: 0x00FFFFFF,  // 表面
    onSurface: 0xFF1E1C13,  // 表面前景
    surfaceVariant: 0x1A000000,  // 表面变体
    onSurfaceVariant: 0x80000000,  // 表面变体前景
    outline: 0xFF7C7768,  // 描边
    outlineVariant: 0xFFCCC6B4,  // 弱描边
    scrim: 0x33000000,  // 模态遮罩
    inverseSurface: 0xFF333027,  // 反色表面
    inverseOnSurface: 0xFFF6F0E2,  // 反色表面前景
    inversePrimary: 0xA0FFFFFF,  // 反色主色
    primaryFixed: 0xA0FFFFFF,  // 主色固定
    onPrimaryFixed: 0xFF211B00,  // 主色固定前景
    primaryFixedDim: 0xB0FFFFFF,  // 主色固定暗
    onPrimaryFixedVariant: 0xB0FFFFFF,  // 主色固定变体前景
    secondaryFixed: 0xB0FFFFFF,  // 次色固定
    onSecondaryFixed: 0xFF000000,  // 次色固定前景
    secondaryFixedDim: 0xB0FFFFFF,  // 次色固定暗
    onSecondaryFixedVariant: 0xB0FFFFFF,  // 次色固定变体前景
    tertiaryFixed: 0xB0FFFFFF,  // 第三色固定
    onTertiaryFixed: 0xFF000000,  // 第三色固定前景
    tertiaryFixedDim: 0xB0FFFFFF,  // 第三色固定暗
    onTertiaryFixedVariant: 0xB0FFFFFF,  // 第三色固定变体前景
    surfaceDim: 0x1AFFFFFF,  // 最暗表面
    surfaceBright: 0x33FFFFFF,  // 最亮表面
    surfaceContainerLowest: 0x0DFFFFFF,  // 容器最低
    surfaceContainerLow: 0x8FFFFFFF,  // 容器低
    surfaceContainer: 0x33FFFFFF,  // 容器
    surfaceContainerHigh: 0x4DFFFFFF,  // 容器高
    surfaceContainerHighest: 0x66FFFFFF,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xA0FFFFFF,  // 主色
    onPrimary: 0xFF000000,  // 主色前景
    primaryContainer: 0x80FFFFFF,  // 主色容器
    onPrimaryContainer: 0xFF000000,  // 主色容器前景
    secondary: 0x80FFFFFF,  // 次色
    onSecondary: 0xFF000000,  // 次色前景
    secondaryContainer: 0xA0FFFFFF,  // 次色容器
    onSecondaryContainer: 0xFF000000,  // 次色容器前景
    tertiary: 0x80FFFFFF,  // 第三色
    onTertiary: 0xFF000000,  // 第三色前景
    tertiaryContainer: 0x40FFFFFF,  // 第三色容器
    onTertiaryContainer: 0xFF000000,  // 第三色容器前景
    error: 0xFFCF6679,  // 错误色
    onError: 0xFF000000,  // 错误色前景
    errorContainer: 0xFF8B0000,  // 错误容器
    onErrorContainer: 0xFFFFFFFF,  // 错误容器前景
    background: 0x00000000,  // 页面背景
    onBackground: 0xFFEDE6FF,  // 页面背景前景
    surface: 0x00FFFFFF,  // 表面
    onSurface: 0xFFEDE6FF,  // 表面前景
    surfaceVariant: 0x40FFFFFF,  // 表面变体
    onSurfaceVariant: 0xB3FFFFFF,  // 表面变体前景
    outline: 0x8AFFFFFF,  // 描边
    outlineVariant: 0x33FFFFFF,  // 弱描边
    scrim: 0x66000000,  // 模态遮罩
    inverseSurface: 0xFFFFF9EC,  // 反色表面
    inverseOnSurface: 0xFF1E1C13,  // 反色表面前景
    inversePrimary: 0xA0FFFFFF,  // 反色主色
    primaryFixed: 0xA0FFFFFF,  // 主色固定
    onPrimaryFixed: 0xFF000000,  // 主色固定前景
    primaryFixedDim: 0xA0FFFFFF,  // 主色固定暗
    onPrimaryFixedVariant: 0xA0FFFFFF,  // 主色固定变体前景
    secondaryFixed: 0xA0FFFFFF,  // 次色固定
    onSecondaryFixed: 0xFF000000,  // 次色固定前景
    secondaryFixedDim: 0xA0FFFFFF,  // 次色固定暗
    onSecondaryFixedVariant: 0xA0FFFFFF,  // 次色固定变体前景
    tertiaryFixed: 0xA0FFFFFF,  // 第三色固定
    onTertiaryFixed: 0xFF000000,  // 第三色固定前景
    tertiaryFixedDim: 0xA0FFFFFF,  // 第三色固定暗
    onTertiaryFixedVariant: 0xA0FFFFFF,  // 第三色固定变体前景
    surfaceDim: 0x1AFFFFFF,  // 最暗表面
    surfaceBright: 0x33FFFFFF,  // 最亮表面
    surfaceContainerLowest: 0x0DFFFFFF,  // 容器最低
    surfaceContainerLow: 0x8F000000,  // 容器低
    surfaceContainer: 0x33FFFFFF,  // 容器
    surfaceContainerHigh: 0x4DFFFFFF,  // 容器高
    surfaceContainerHighest: 0x66FFFFFF,  // 容器最高
  });

  /** 按深浅色取方案 */
  static forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? TransparentColorScheme.dark : TransparentColorScheme.light;
  }
}

/**
 * 一套预设配色的完整描述（亮 + 暗 + 展示名）。
 */
export class ColorSchemePreset {
  /** 预设键名，与 legado 的 AppThemeMode 枚举名一致（如 'August'） */
  name: string = '';
  /** 展示名（中文，按主色色相） */
  displayName: string = '';
  /** 亮色方案 */
  light: Md3ColorScheme;
  /** 暗色方案 */
  dark: Md3ColorScheme;

  constructor(name: string, displayName: string, light: Md3ColorScheme, dark: Md3ColorScheme) {
    this.name = name;
    this.displayName = displayName;
    this.light = light;
    this.dark = dark;
  }

  forDark(darkTheme: boolean): Md3ColorScheme {
    return darkTheme ? this.dark : this.light;
  }
}

/**
 * 预设配色注册表：静态工厂 + 名称枚举 + 默认值。
 * 用法：
 *   const c = ColorSchemes.forDark(isDark, 'Sora');
 *   Text().fontColor(c.onSurface).backgroundColor(c.surface)
 */
export class ColorSchemes {
  /** 全部预设名（对应上游 AppThemeMode 的 10 个配色档位） */
  static names(): string[] {
    return COLOR_SCHEME_NAMES.slice(0);
  }

  /** 是否有这套预设（含用户自定义的 CUSTOM#<seed>） */
  static has(name: string): boolean {
    if (isCustomSchemeName(name) && seedOfSchemeName(name) >= 0) {
      return true;
    }
    return COLOR_SCHEME_NAMES.indexOf(ColorSchemes.normalize(name)) >= 0;
  }

  /** 默认预设名 */
  static defaultName(): string {
    return DEFAULT_COLOR_SCHEME_NAME;
  }

  /** 全部预设（含亮/暗两套，供配色设置页直接渲染） */
  static presets(): ColorSchemePreset[] {
    return [
      new ColorSchemePreset('HMOS', '鸿蒙7（黄栌橙）', HmosColorScheme.light, HmosColorScheme.dark),
      new ColorSchemePreset('August', 'August（陶土橙）', AugustColorScheme.light, AugustColorScheme.dark),
      new ColorSchemePreset('Carlotta', 'Carlotta（玫瑰粉）', CarlottaColorScheme.light, CarlottaColorScheme.dark),
      new ColorSchemePreset('Elink', 'Elink（水墨黑白）', ElinkColorScheme.light, ElinkColorScheme.dark),
      new ColorSchemePreset('GR', 'GR（橄榄绿）', GRColorScheme.light, GRColorScheme.dark),
      new ColorSchemePreset('Koharu', 'Koharu（珊瑚红）', KoharuColorScheme.light, KoharuColorScheme.dark),
      new ColorSchemePreset('Lemon', 'Lemon（柠檬黄）', LemonColorScheme.light, LemonColorScheme.dark),
      new ColorSchemePreset('Mujika', 'Mujika（莓果紫）', MujikaColorScheme.light, MujikaColorScheme.dark),
      new ColorSchemePreset('Phoebe', 'Phoebe（暖金）', PhoebeColorScheme.light, PhoebeColorScheme.dark),
      new ColorSchemePreset('Sora', 'Sora（天空蓝）', SoraColorScheme.light, SoraColorScheme.dark),
      new ColorSchemePreset('Transparent', 'Transparent（透明）', TransparentColorScheme.light, TransparentColorScheme.dark),
    ];
  }

  /**
   * 静态工厂：按名取预设。未知名回退到默认 GR（对应上游 `?: GRColorScheme`）。
   * name 大小写不敏感。
   */
  static get(name: string): ColorSchemePreset {
    const key: string = ColorSchemes.normalize(name);
    const all: ColorSchemePreset[] = ColorSchemes.presets();
    for (let i = 0; i < all.length; i++) {
      if (all[i].name === key) {
        return all[i];
      }
    }
    return ColorSchemes.defaultPreset();
  }

  /** 默认预设（GR） */
  static defaultPreset(): ColorSchemePreset {
    return new ColorSchemePreset('HMOS', '鸿蒙7（黄栌橙）', HmosColorScheme.light, HmosColorScheme.dark);
  }

  /** 按名取亮色方案 */
  static light(name: string): Md3ColorScheme {
    return ColorSchemes.get(name).light;
  }

  /** 按名取暗色方案 */
  static dark(name: string): Md3ColorScheme {
    return ColorSchemes.get(name).dark;
  }

  /** 按名 + 深浅色取方案 */
  static forDark(darkTheme: boolean, name: string): Md3ColorScheme {
    if (isCustomSchemeName(name)) {
      const custom: Md3ColorScheme | null = customSchemeOfName(name, darkTheme);
      if (custom !== null) {
        return custom;
      }
    }
    return ColorSchemes.get(name).forDark(darkTheme);
  }

  /** 展示名（未知→默认预设的展示名；自定义主题显示「自定义 #RRGGBB」） */
  static displayName(name: string): string {
    if (isCustomSchemeName(name)) {
      const seed: number = seedOfSchemeName(name);
      if (seed >= 0) {
        return `自定义 ${schemeNameOfSeed(seed).substring(7)}`;
      }
    }
    return ColorSchemes.get(name).displayName;
  }

  /**
   * 对应 ThemeEngine.resolveMode：强制不透明时 Transparent 退化。
   * 上游退化成 WH 预设，本工程未纳入 WH，因此退化成默认 GR。
   */
  static resolveName(name: string, forceOpaque: boolean): string {
    // 自定义主题（CUSTOM#<seedHex>）不走预设回落，直接归一化成规范写法
    if (isCustomSchemeName(name)) {
      const seed: number = seedOfSchemeName(name);
      if (seed >= 0) {
        return schemeNameOfSeed(seed);
      }
    }
    const key: string = ColorSchemes.normalize(name);
    if (forceOpaque && key === 'Transparent') {
      return OPAQUE_FALLBACK_COLOR_SCHEME_NAME;
    }
    return ColorSchemes.has(key) ? key : DEFAULT_COLOR_SCHEME_NAME;
  }

  /**
   * 一站式解析，对应 ThemeEngine.getColorScheme（去掉动态取色/自定义取色分支）：
   * 预设 → AMOLED 压黑 → Transparent 透明化。
   */
  static resolve(darkTheme: boolean, name: string, isAmoled: boolean, forceOpaque: boolean): Md3ColorScheme {
    const resolved: string = ColorSchemes.resolveName(name, forceOpaque);
    const base: Md3ColorScheme = ColorSchemes.forDark(darkTheme, resolved);
    const amoled: Md3ColorScheme = base.applyAmoled(darkTheme, isAmoled);
    return amoled.applyTransparent(resolved === 'Transparent', forceOpaque);
  }

  /** 名字归一化：去空格 + 转小写，用于大小写不敏感查找 */
  private static normalize(name: string): string {
    const trimmed: string = name.trim();
    for (let i = 0; i < COLOR_SCHEME_NAMES.length; i++) {
      if (COLOR_SCHEME_NAMES[i].toLowerCase() === trimmed.toLowerCase()) {
        return COLOR_SCHEME_NAMES[i];
      }
    }
    return trimmed;
  }
}
