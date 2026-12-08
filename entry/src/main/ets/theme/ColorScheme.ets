/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/theme/colorScheme/*ColorScheme.kt
 *              + app/src/main/java/io/legado/app/ui/theme/AppThemeMode.kt
 *              + app/src/main/java/io/legado/app/ui/theme/ThemeEngine.kt（预设表 / 回退 / AMOLED / 透明化）
 *
 * 11 套预设（2026-12-08 重写为现代色阶；色相身份沿用各预设，具体色值不再逐字搬运上游）：
 *   August / Carlotta / Elink / GR / Koharu / Lemon / Mujika / Phoebe / Sora / Transparent
 * 上游另有 WH、Yuuka 两套，本工程按任务范围未纳入；遇到未知名一律回退到默认 HMOS。
 * 生成方式见 tools/generate_color_schemes.js；对比度门槛见 test/theme_contrast_test.js。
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
    primary: 0xFF934E39,  // 主色（品牌/强调）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFEEE1DD,  // 主色容器
    onPrimaryContainer: 0xFF2C1711,  // 主色容器前景
    secondary: 0xFF7C5B50,  // 次色（信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFEBE6E5,  // 次色容器
    onSecondaryContainer: 0xFF2E221E,  // 次色容器前景
    tertiary: 0xFF87753B,  // 第三色（补充强调）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFEEEBE2,  // 第三色容器
    onTertiaryContainer: 0xFF352E17,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误/危险色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFF5E0E0,  // 错误容器
    onErrorContainer: 0xFF3F0909,  // 错误容器前景
    background: 0xFFF6F4F4,  // 页面背景
    onBackground: 0xFF211D1C,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 卡片/面板底色
    onSurface: 0xFF211D1C,  // 表面前景
    surfaceVariant: 0xFFEFECEC,  // 表面变体
    onSurfaceVariant: 0xFF6E625E,  // 表面变体前景
    outline: 0xFF6E625E,  // 描边
    outlineVariant: 0xFFD5CFCD,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF322C2A,  // 反色表面
    inverseOnSurface: 0xFFF6F4F4,  // 反色表面前景
    inversePrimary: 0xFFE3C0B5,  // 反色主色
    primaryFixed: 0xFFEEE1DD,  // 主色固定
    onPrimaryFixed: 0xFF2C1711,  // 主色固定前景
    primaryFixedDim: 0xFFDFC2B9,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF763F2D,  // 主色固定变体前景
    secondaryFixed: 0xFFE9E4E2,  // 次色固定
    onSecondaryFixed: 0xFF281D1A,  // 次色固定前景
    secondaryFixedDim: 0xFFD4C8C4,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF634840,  // 次色固定变体前景
    tertiaryFixed: 0xFFECE9DF,  // 第三色固定
    onTertiaryFixed: 0xFF2E2814,  // 第三色固定前景
    tertiaryFixedDim: 0xFFDAD4BE,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF716332,  // 第三色固定变体前景
    surfaceDim: 0xFFE1DCDB,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFAFAF9,  // 容器低
    surfaceContainer: 0xFFF6F4F4,  // 容器
    surfaceContainerHigh: 0xFFF1EFEE,  // 容器高
    surfaceContainerHighest: 0xFFECEAE9,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFE3C0B5,  // 主色（品牌/强调）
    onPrimary: 0xFF42231A,  // 主色前景
    primaryContainer: 0xFF6F3B2B,  // 主色容器
    onPrimaryContainer: 0xFFF4E6E2,  // 主色容器前景
    secondary: 0xFFD7C6C1,  // 次色（信息/链接）
    onSecondary: 0xFF382924,  // 次色前景
    secondaryContainer: 0xFF5D443C,  // 次色容器
    onSecondaryContainer: 0xFFEBE3E0,  // 次色容器前景
    tertiary: 0xFFE0D7B8,  // 第三色（补充强调）
    onTertiary: 0xFF40371C,  // 第三色前景
    tertiaryContainer: 0xFF6A5C2F,  // 第三色容器
    onTertiaryContainer: 0xFFEFEBDC,  // 第三色容器前景
    error: 0xFFF2A6A6,  // 错误/危险色
    onError: 0xFF510B0B,  // 错误色前景
    errorContainer: 0xFF861313,  // 错误容器
    onErrorContainer: 0xFFF9D2D2,  // 错误容器前景
    background: 0xFF110F0E,  // 页面背景
    onBackground: 0xFFE8E4E3,  // 页面背景前景
    surface: 0xFF1F1B19,  // 卡片/面板底色
    onSurface: 0xFFE8E4E3,  // 表面前景
    surfaceVariant: 0xFF3E3532,  // 表面变体
    onSurfaceVariant: 0xFFF6F4F4,  // 表面变体前景
    outline: 0xFFF6F4F4,  // 描边
    outlineVariant: 0xFF544945,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE8E4E3,  // 反色表面
    inverseOnSurface: 0xFF322C29,  // 反色表面前景
    inversePrimary: 0xFF934E39,  // 反色主色
    primaryFixed: 0xFFEEE1DD,  // 主色固定
    onPrimaryFixed: 0xFF2C1711,  // 主色固定前景
    primaryFixedDim: 0xFFDFC2B9,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF763F2D,  // 主色固定变体前景
    secondaryFixed: 0xFFE9E4E2,  // 次色固定
    onSecondaryFixed: 0xFF281D1A,  // 次色固定前景
    secondaryFixedDim: 0xFFD4C8C4,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF634840,  // 次色固定变体前景
    tertiaryFixed: 0xFFECE9DF,  // 第三色固定
    onTertiaryFixed: 0xFF2E2814,  // 第三色固定前景
    tertiaryFixedDim: 0xFFDAD4BE,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF716332,  // 第三色固定变体前景
    surfaceDim: 0xFF110F0E,  // 最暗表面
    surfaceBright: 0xFF433A37,  // 最亮表面
    surfaceContainerLowest: 0xFF110F0E,  // 容器最低
    surfaceContainerLow: 0xFF1C1817,  // 容器低
    surfaceContainer: 0xFF272220,  // 容器
    surfaceContainerHigh: 0xFF38302E,  // 容器高
    surfaceContainerHighest: 0xFF493F3C,  // 容器最高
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
    primary: 0xFF85475E,  // 主色（品牌/强调）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFEBE0E4,  // 主色容器
    onPrimaryContainer: 0xFF28151C,  // 主色容器前景
    secondary: 0xFF755760,  // 次色（信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFEAE6E7,  // 次色容器
    onSecondaryContainer: 0xFF2C2124,  // 次色容器前景
    tertiary: 0xFF8F633D,  // 第三色（补充强调）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFEEE8E2,  // 第三色容器
    onTertiaryContainer: 0xFF362517,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误/危险色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFF5E0E0,  // 错误容器
    onErrorContainer: 0xFF3F0909,  // 错误容器前景
    background: 0xFFF6F4F5,  // 页面背景
    onBackground: 0xFF211C1E,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 卡片/面板底色
    onSurface: 0xFF211C1E,  // 表面前景
    surfaceVariant: 0xFFEFECED,  // 表面变体
    onSurfaceVariant: 0xFF6E5E64,  // 表面变体前景
    outline: 0xFF6E5E64,  // 描边
    outlineVariant: 0xFFD5CDD0,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF322A2D,  // 反色表面
    inverseOnSurface: 0xFFF6F4F5,  // 反色表面前景
    inversePrimary: 0xFFDCBCC8,  // 反色主色
    primaryFixed: 0xFFEBE0E4,  // 主色固定
    onPrimaryFixed: 0xFF28151C,  // 主色固定前景
    primaryFixedDim: 0xFFD9BFC9,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF6B394B,  // 主色固定变体前景
    secondaryFixed: 0xFFE8E3E5,  // 次色固定
    onSecondaryFixed: 0xFF261C1F,  // 次色固定前景
    secondaryFixedDim: 0xFFD1C7CA,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5E454D,  // 次色固定变体前景
    tertiaryFixed: 0xFFECE5DF,  // 第三色固定
    onTertiaryFixed: 0xFF2F2014,  // 第三色固定前景
    tertiaryFixedDim: 0xFFDBCBBD,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF734F31,  // 第三色固定变体前景
    surfaceDim: 0xFFE1DBDD,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFAF9FA,  // 容器低
    surfaceContainer: 0xFFF6F4F5,  // 容器
    surfaceContainerHigh: 0xFFF1EEEF,  // 容器高
    surfaceContainerHighest: 0xFFECE9EA,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFDCBCC8,  // 主色（品牌/强调）
    onPrimary: 0xFF3C202A,  // 主色前景
    primaryContainer: 0xFF643546,  // 主色容器
    onPrimaryContainer: 0xFFF1E4E9,  // 主色容器前景
    secondary: 0xFFD4C4C9,  // 次色（信息/链接）
    onSecondary: 0xFF35272B,  // 次色前景
    secondaryContainer: 0xFF584148,  // 次色容器
    onSecondaryContainer: 0xFFE9E2E4,  // 次色容器前景
    tertiary: 0xFFE1CAB7,  // 第三色（补充强调）
    onTertiary: 0xFF402C1B,  // 第三色前景
    tertiaryContainer: 0xFF6B4A2E,  // 第三色容器
    onTertiaryContainer: 0xFFF0E5DB,  // 第三色容器前景
    error: 0xFFF2A6A6,  // 错误/危险色
    onError: 0xFF510B0B,  // 错误色前景
    errorContainer: 0xFF861313,  // 错误容器
    onErrorContainer: 0xFFF9D2D2,  // 错误容器前景
    background: 0xFF110E0F,  // 页面背景
    onBackground: 0xFFE8E3E5,  // 页面背景前景
    surface: 0xFF1F191B,  // 卡片/面板底色
    onSurface: 0xFFE8E3E5,  // 表面前景
    surfaceVariant: 0xFF3E3237,  // 表面变体
    onSurfaceVariant: 0xFFF6F4F5,  // 表面变体前景
    outline: 0xFFF6F4F5,  // 描边
    outlineVariant: 0xFF54454A,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE8E3E5,  // 反色表面
    inverseOnSurface: 0xFF32292D,  // 反色表面前景
    inversePrimary: 0xFF85475E,  // 反色主色
    primaryFixed: 0xFFEBE0E4,  // 主色固定
    onPrimaryFixed: 0xFF28151C,  // 主色固定前景
    primaryFixedDim: 0xFFD9BFC9,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF6B394B,  // 主色固定变体前景
    secondaryFixed: 0xFFE8E3E5,  // 次色固定
    onSecondaryFixed: 0xFF261C1F,  // 次色固定前景
    secondaryFixedDim: 0xFFD1C7CA,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5E454D,  // 次色固定变体前景
    tertiaryFixed: 0xFFECE5DF,  // 第三色固定
    onTertiaryFixed: 0xFF2F2014,  // 第三色固定前景
    tertiaryFixedDim: 0xFFDBCBBD,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF734F31,  // 第三色固定变体前景
    surfaceDim: 0xFF110E0F,  // 最暗表面
    surfaceBright: 0xFF43373C,  // 最亮表面
    surfaceContainerLowest: 0xFF110E0F,  // 容器最低
    surfaceContainerLow: 0xFF1C1719,  // 容器低
    surfaceContainer: 0xFF272023,  // 容器
    surfaceContainerHigh: 0xFF382E32,  // 容器高
    surfaceContainerHighest: 0xFF493C41,  // 容器最高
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
    primary: 0xFF000000,  // 主色（品牌/强调）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFE6E6E6,  // 主色容器
    onPrimaryContainer: 0xFF1F1F1F,  // 主色容器前景
    secondary: 0xFF666666,  // 次色（信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFE8E8E8,  // 次色容器
    onSecondaryContainer: 0xFF262626,  // 次色容器前景
    tertiary: 0xFF666666,  // 第三色（补充强调）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFE8E8E8,  // 第三色容器
    onTertiaryContainer: 0xFF262626,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误/危险色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFF5E0E0,  // 错误容器
    onErrorContainer: 0xFF3F0909,  // 错误容器前景
    background: 0xFFFFFFFF,  // 页面背景
    onBackground: 0xFF1C1E21,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 卡片/面板底色
    onSurface: 0xFF1C1E21,  // 表面前景
    surfaceVariant: 0xFFECEDEF,  // 表面变体
    onSurfaceVariant: 0xFF5E656E,  // 表面变体前景
    outline: 0xFF5E656E,  // 描边
    outlineVariant: 0xFFCDD0D5,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF2A2D32,  // 反色表面
    inverseOnSurface: 0xFFF4F5F6,  // 反色表面前景
    inversePrimary: 0xFFCCCCCC,  // 反色主色
    primaryFixed: 0xFFE6E6E6,  // 主色固定
    onPrimaryFixed: 0xFF1F1F1F,  // 主色固定前景
    primaryFixedDim: 0xFFCCCCCC,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF525252,  // 主色固定变体前景
    secondaryFixed: 0xFFE6E6E6,  // 次色固定
    onSecondaryFixed: 0xFF212121,  // 次色固定前景
    secondaryFixedDim: 0xFFCCCCCC,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF525252,  // 次色固定变体前景
    tertiaryFixed: 0xFFE6E6E6,  // 第三色固定
    onTertiaryFixed: 0xFF212121,  // 第三色固定前景
    tertiaryFixedDim: 0xFFCCCCCC,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF525252,  // 第三色固定变体前景
    surfaceDim: 0xFFDBDDE1,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFF9FAFA,  // 容器低
    surfaceContainer: 0xFFF4F5F6,  // 容器
    surfaceContainerHigh: 0xFFEEEFF1,  // 容器高
    surfaceContainerHighest: 0xFFE9EAEC,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFFFFFFF,  // 主色（品牌/强调）
    onPrimary: 0xFF2E2E2E,  // 主色前景
    primaryContainer: 0xFF4D4D4D,  // 主色容器
    onPrimaryContainer: 0xFFEBEBEB,  // 主色容器前景
    secondary: 0xFFCCCCCC,  // 次色（信息/链接）
    onSecondary: 0xFF2E2E2E,  // 次色前景
    secondaryContainer: 0xFF4D4D4D,  // 次色容器
    onSecondaryContainer: 0xFFE6E6E6,  // 次色容器前景
    tertiary: 0xFFCCCCCC,  // 第三色（补充强调）
    onTertiary: 0xFF2E2E2E,  // 第三色前景
    tertiaryContainer: 0xFF4D4D4D,  // 第三色容器
    onTertiaryContainer: 0xFFE6E6E6,  // 第三色容器前景
    error: 0xFFF2A6A6,  // 错误/危险色
    onError: 0xFF510B0B,  // 错误色前景
    errorContainer: 0xFF861313,  // 错误容器
    onErrorContainer: 0xFFF9D2D2,  // 错误容器前景
    background: 0xFF000000,  // 页面背景
    onBackground: 0xFFE3E5E8,  // 页面背景前景
    surface: 0xFF191C1F,  // 卡片/面板底色
    onSurface: 0xFFE3E5E8,  // 表面前景
    surfaceVariant: 0xFF32373E,  // 表面变体
    onSurfaceVariant: 0xFFF4F5F6,  // 表面变体前景
    outline: 0xFFF4F5F6,  // 描边
    outlineVariant: 0xFF454B54,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE3E5E8,  // 反色表面
    inverseOnSurface: 0xFF292D32,  // 反色表面前景
    inversePrimary: 0xFF666666,  // 反色主色
    primaryFixed: 0xFFE6E6E6,  // 主色固定
    onPrimaryFixed: 0xFF1F1F1F,  // 主色固定前景
    primaryFixedDim: 0xFFCCCCCC,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF525252,  // 主色固定变体前景
    secondaryFixed: 0xFFE6E6E6,  // 次色固定
    onSecondaryFixed: 0xFF212121,  // 次色固定前景
    secondaryFixedDim: 0xFFCCCCCC,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF525252,  // 次色固定变体前景
    tertiaryFixed: 0xFFE6E6E6,  // 第三色固定
    onTertiaryFixed: 0xFF212121,  // 第三色固定前景
    tertiaryFixedDim: 0xFFCCCCCC,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF525252,  // 第三色固定变体前景
    surfaceDim: 0xFF0E0F11,  // 最暗表面
    surfaceBright: 0xFF373C43,  // 最亮表面
    surfaceContainerLowest: 0xFF0E0F11,  // 容器最低
    surfaceContainerLow: 0xFF17191C,  // 容器低
    surfaceContainer: 0xFF202327,  // 容器
    surfaceContainerHigh: 0xFF2E3238,  // 容器高
    surfaceContainerHighest: 0xFF3C4149,  // 容器最高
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
    primary: 0xFF5B7A33,  // 主色（品牌/强调）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFE6EDDE,  // 主色容器
    onPrimaryContainer: 0xFF202B12,  // 主色容器前景
    secondary: 0xFF697557,  // 次色（信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFE8EAE6,  // 次色容器
    onSecondaryContainer: 0xFF272C21,  // 次色容器前景
    tertiary: 0xFF457D79,  // 第三色（补充强调）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFE4ECEC,  // 第三色容器
    onTertiaryContainer: 0xFF1B3130,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误/危险色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFF5E0E0,  // 错误容器
    onErrorContainer: 0xFF3F0909,  // 错误容器前景
    background: 0xFFF5F6F4,  // 页面背景
    onBackground: 0xFF1F211C,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 卡片/面板底色
    onSurface: 0xFF1F211C,  // 表面前景
    surfaceVariant: 0xFFEDEFEC,  // 表面变体
    onSurfaceVariant: 0xFF676E5E,  // 表面变体前景
    outline: 0xFF676E5E,  // 描边
    outlineVariant: 0xFFD2D5CD,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF2E322A,  // 反色表面
    inverseOnSurface: 0xFFF5F6F4,  // 反色表面前景
    inversePrimary: 0xFFCEE1B7,  // 反色主色
    primaryFixed: 0xFFE6EDDE,  // 主色固定
    onPrimaryFixed: 0xFF202B12,  // 主色固定前景
    primaryFixedDim: 0xFFCEDDBB,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF567330,  // 主色固定变体前景
    secondaryFixed: 0xFFE6E8E3,  // 次色固定
    onSecondaryFixed: 0xFF22261C,  // 次色固定前景
    secondaryFixedDim: 0xFFCDD1C7,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF545E46,  // 次色固定变体前景
    tertiaryFixed: 0xFFE1EAEA,  // 第三色固定
    onTertiaryFixed: 0xFF172B2A,  // 第三色固定前景
    tertiaryFixedDim: 0xFFC1D7D5,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF3A6966,  // 第三色固定变体前景
    surfaceDim: 0xFFDEE1DB,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFAFAF9,  // 容器低
    surfaceContainer: 0xFFF5F6F4,  // 容器
    surfaceContainerHigh: 0xFFF0F1EE,  // 容器高
    surfaceContainerHighest: 0xFFEBECE9,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFCEE1B7,  // 主色（品牌/强调）
    onPrimary: 0xFF30411B,  // 主色前景
    primaryContainer: 0xFF506C2D,  // 主色容器
    onPrimaryContainer: 0xFFECF3E2,  // 主色容器前景
    secondary: 0xFFCDD3C5,  // 次色（信息/链接）
    onSecondary: 0xFF2F3527,  // 次色前景
    secondaryContainer: 0xFF4F5841,  // 次色容器
    onSecondaryContainer: 0xFFE6E9E2,  // 次色容器前景
    tertiary: 0xFFBDDBD9,  // 第三色（补充强调）
    onTertiary: 0xFF213B3A,  // 第三色前景
    tertiaryContainer: 0xFF366360,  // 第三色容器
    onTertiaryContainer: 0xFFDEEDEC,  // 第三色容器前景
    error: 0xFFF2A6A6,  // 错误/危险色
    onError: 0xFF510B0B,  // 错误色前景
    errorContainer: 0xFF861313,  // 错误容器
    onErrorContainer: 0xFFF9D2D2,  // 错误容器前景
    background: 0xFF0F110E,  // 页面背景
    onBackground: 0xFFE6E8E3,  // 页面背景前景
    surface: 0xFF1C1F19,  // 卡片/面板底色
    onSurface: 0xFFE6E8E3,  // 表面前景
    surfaceVariant: 0xFF393E32,  // 表面变体
    onSurfaceVariant: 0xFFF5F6F4,  // 表面变体前景
    outline: 0xFFF5F6F4,  // 描边
    outlineVariant: 0xFF4D5445,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE6E8E3,  // 反色表面
    inverseOnSurface: 0xFF2E3229,  // 反色表面前景
    inversePrimary: 0xFF6B903C,  // 反色主色
    primaryFixed: 0xFFE6EDDE,  // 主色固定
    onPrimaryFixed: 0xFF202B12,  // 主色固定前景
    primaryFixedDim: 0xFFCEDDBB,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF567330,  // 主色固定变体前景
    secondaryFixed: 0xFFE6E8E3,  // 次色固定
    onSecondaryFixed: 0xFF22261C,  // 次色固定前景
    secondaryFixedDim: 0xFFCDD1C7,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF545E46,  // 次色固定变体前景
    tertiaryFixed: 0xFFE1EAEA,  // 第三色固定
    onTertiaryFixed: 0xFF172B2A,  // 第三色固定前景
    tertiaryFixedDim: 0xFFC1D7D5,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF3A6966,  // 第三色固定变体前景
    surfaceDim: 0xFF0F110E,  // 最暗表面
    surfaceBright: 0xFF3E4337,  // 最亮表面
    surfaceContainerLowest: 0xFF0F110E,  // 容器最低
    surfaceContainerLow: 0xFF1A1C17,  // 容器低
    surfaceContainer: 0xFF242720,  // 容器
    surfaceContainerHigh: 0xFF34382E,  // 容器高
    surfaceContainerHighest: 0xFF43493C,  // 容器最高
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
    primary: 0xFF864648,  // 主色（品牌/强调）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFEBE0E0,  // 主色容器
    onPrimaryContainer: 0xFF281516,  // 主色容器前景
    secondary: 0xFF765657,  // 次色（信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFEAE6E6,  // 次色容器
    onSecondaryContainer: 0xFF2C2021,  // 次色容器前景
    tertiary: 0xFF92703A,  // 第三色（补充强调）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFEEEAE2,  // 第三色容器
    onTertiaryContainer: 0xFF372A16,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误/危险色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFF5E0E0,  // 错误容器
    onErrorContainer: 0xFF3F0909,  // 错误容器前景
    background: 0xFFF6F4F4,  // 页面背景
    onBackground: 0xFF211C1C,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 卡片/面板底色
    onSurface: 0xFF211C1C,  // 表面前景
    surfaceVariant: 0xFFEFECEC,  // 表面变体
    onSurfaceVariant: 0xFF6E5E5F,  // 表面变体前景
    outline: 0xFF6E5E5F,  // 描边
    outlineVariant: 0xFFD5CDCE,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF322A2B,  // 反色表面
    inverseOnSurface: 0xFFF6F4F4,  // 反色表面前景
    inversePrimary: 0xFFDCBCBD,  // 反色主色
    primaryFixed: 0xFFEBE0E0,  // 主色固定
    onPrimaryFixed: 0xFF281516,  // 主色固定前景
    primaryFixedDim: 0xFFD9BFC0,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF6C383A,  // 主色固定变体前景
    secondaryFixed: 0xFFE8E3E3,  // 次色固定
    onSecondaryFixed: 0xFF261C1C,  // 次色固定前景
    secondaryFixedDim: 0xFFD2C6C7,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5E4546,  // 次色固定变体前景
    tertiaryFixed: 0xFFEDE7DE,  // 第三色固定
    onTertiaryFixed: 0xFF2F2413,  // 第三色固定前景
    tertiaryFixedDim: 0xFFDCD0BC,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF745A2F,  // 第三色固定变体前景
    surfaceDim: 0xFFE1DBDB,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFAF9FA,  // 容器低
    surfaceContainer: 0xFFF6F4F4,  // 容器
    surfaceContainerHigh: 0xFFF1EEEF,  // 容器高
    surfaceContainerHighest: 0xFFECE9E9,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFDCBCBD,  // 主色（品牌/强调）
    onPrimary: 0xFF3C1F21,  // 主色前景
    primaryContainer: 0xFF653436,  // 主色容器
    onPrimaryContainer: 0xFFF1E4E5,  // 主色容器前景
    secondary: 0xFFD4C4C5,  // 次色（信息/链接）
    onSecondary: 0xFF352727,  // 次色前景
    secondaryContainer: 0xFF594141,  // 次色容器
    onSecondaryContainer: 0xFFEAE2E2,  // 次色容器前景
    tertiary: 0xFFE2D1B6,  // 第三色（补充强调）
    onTertiary: 0xFF41321A,  // 第三色前景
    tertiaryContainer: 0xFF6D542C,  // 第三色容器
    onTertiaryContainer: 0xFFF0E8DB,  // 第三色容器前景
    error: 0xFFF2A6A6,  // 错误/危险色
    onError: 0xFF510B0B,  // 错误色前景
    errorContainer: 0xFF861313,  // 错误容器
    onErrorContainer: 0xFFF9D2D2,  // 错误容器前景
    background: 0xFF110E0E,  // 页面背景
    onBackground: 0xFFE8E3E3,  // 页面背景前景
    surface: 0xFF1F1919,  // 卡片/面板底色
    onSurface: 0xFFE8E3E3,  // 表面前景
    surfaceVariant: 0xFF3E3233,  // 表面变体
    onSurfaceVariant: 0xFFF6F4F4,  // 表面变体前景
    outline: 0xFFF6F4F4,  // 描边
    outlineVariant: 0xFF544546,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE8E3E3,  // 反色表面
    inverseOnSurface: 0xFF32292A,  // 反色表面前景
    inversePrimary: 0xFF864648,  // 反色主色
    primaryFixed: 0xFFEBE0E0,  // 主色固定
    onPrimaryFixed: 0xFF281516,  // 主色固定前景
    primaryFixedDim: 0xFFD9BFC0,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF6C383A,  // 主色固定变体前景
    secondaryFixed: 0xFFE8E3E3,  // 次色固定
    onSecondaryFixed: 0xFF261C1C,  // 次色固定前景
    secondaryFixedDim: 0xFFD2C6C7,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5E4546,  // 次色固定变体前景
    tertiaryFixed: 0xFFEDE7DE,  // 第三色固定
    onTertiaryFixed: 0xFF2F2413,  // 第三色固定前景
    tertiaryFixedDim: 0xFFDCD0BC,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF745A2F,  // 第三色固定变体前景
    surfaceDim: 0xFF110E0E,  // 最暗表面
    surfaceBright: 0xFF433738,  // 最亮表面
    surfaceContainerLowest: 0xFF110E0E,  // 容器最低
    surfaceContainerLow: 0xFF1C1717,  // 容器低
    surfaceContainer: 0xFF272020,  // 容器
    surfaceContainerHigh: 0xFF382E2E,  // 容器高
    surfaceContainerHighest: 0xFF493C3C,  // 容器最高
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
    primary: 0xFF867413,  // 主色（品牌/强调）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFF3EFD8,  // 主色容器
    onPrimaryContainer: 0xFF362E07,  // 主色容器前景
    secondary: 0xFF7D744F,  // 次色（信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFEBEAE5,  // 次色容器
    onSecondaryContainer: 0xFF2F2B1D,  // 次色容器前景
    tertiary: 0xFF517B5E,  // 第三色（补充强调）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFE5EBE7,  // 第三色容器
    onTertiaryContainer: 0xFF1E2E23,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误/危险色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFF5E0E0,  // 错误容器
    onErrorContainer: 0xFF3F0909,  // 错误容器前景
    background: 0xFFF6F5F4,  // 页面背景
    onBackground: 0xFF21201C,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 卡片/面板底色
    onSurface: 0xFF21201C,  // 表面前景
    surfaceVariant: 0xFFEFEEEC,  // 表面变体
    onSurfaceVariant: 0xFF6E6C5E,  // 表面变体前景
    outline: 0xFF6E6C5E,  // 描边
    outlineVariant: 0xFFD5D4CD,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF32302A,  // 反色表面
    inverseOnSurface: 0xFFF6F5F4,  // 反色表面前景
    inversePrimary: 0xFFF3E6A5,  // 反色主色
    primaryFixed: 0xFFF3EFD8,  // 主色固定
    onPrimaryFixed: 0xFF362E07,  // 主色固定前景
    primaryFixedDim: 0xFFECE2AC,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF8F7C14,  // 主色固定变体前景
    secondaryFixed: 0xFFE9E8E2,  // 次色固定
    onSecondaryFixed: 0xFF29261A,  // 次色固定前景
    secondaryFixedDim: 0xFFD4D1C4,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF645C3F,  // 次色固定变体前景
    tertiaryFixed: 0xFFE2E9E4,  // 第三色固定
    onTertiaryFixed: 0xFF1A281F,  // 第三色固定前景
    tertiaryFixedDim: 0xFFC4D4C9,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF41624B,  // 第三色固定变体前景
    surfaceDim: 0xFFE1E0DB,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFAFAF9,  // 容器低
    surfaceContainer: 0xFFF6F5F4,  // 容器
    surfaceContainerHigh: 0xFFF1F1EE,  // 容器高
    surfaceContainerHighest: 0xFFECECE9,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFF3E6A5,  // 主色（品牌/强调）
    onPrimary: 0xFF51460B,  // 主色前景
    primaryContainer: 0xFF867413,  // 主色容器
    onPrimaryContainer: 0xFFFAF5DB,  // 主色容器前景
    secondary: 0xFFD8D3C0,  // 次色（信息/链接）
    onSecondary: 0xFF383423,  // 次色前景
    secondaryContainer: 0xFF5E573B,  // 次色容器
    onSecondaryContainer: 0xFFEBE9E0,  // 次色容器前景
    tertiary: 0xFFC1D7C8,  // 第三色（补充强调）
    onTertiary: 0xFF24372A,  // 第三色前景
    tertiaryContainer: 0xFF3D5C47,  // 第三色容器
    onTertiaryContainer: 0xFFE0EBE4,  // 第三色容器前景
    error: 0xFFF2A6A6,  // 错误/危险色
    onError: 0xFF510B0B,  // 错误色前景
    errorContainer: 0xFF861313,  // 错误容器
    onErrorContainer: 0xFFF9D2D2,  // 错误容器前景
    background: 0xFF11100E,  // 页面背景
    onBackground: 0xFFE8E7E3,  // 页面背景前景
    surface: 0xFF1F1E19,  // 卡片/面板底色
    onSurface: 0xFFE8E7E3,  // 表面前景
    surfaceVariant: 0xFF3E3C32,  // 表面变体
    onSurfaceVariant: 0xFFF6F5F4,  // 表面变体前景
    outline: 0xFFF6F5F4,  // 描边
    outlineVariant: 0xFF545245,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE8E7E3,  // 反色表面
    inverseOnSurface: 0xFF323129,  // 反色表面前景
    inversePrimary: 0xFFB39B19,  // 反色主色
    primaryFixed: 0xFFF3EFD8,  // 主色固定
    onPrimaryFixed: 0xFF362E07,  // 主色固定前景
    primaryFixedDim: 0xFFECE2AC,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF8F7C14,  // 主色固定变体前景
    secondaryFixed: 0xFFE9E8E2,  // 次色固定
    onSecondaryFixed: 0xFF29261A,  // 次色固定前景
    secondaryFixedDim: 0xFFD4D1C4,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF645C3F,  // 次色固定变体前景
    tertiaryFixed: 0xFFE2E9E4,  // 第三色固定
    onTertiaryFixed: 0xFF1A281F,  // 第三色固定前景
    tertiaryFixedDim: 0xFFC4D4C9,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF41624B,  // 第三色固定变体前景
    surfaceDim: 0xFF11100E,  // 最暗表面
    surfaceBright: 0xFF434137,  // 最亮表面
    surfaceContainerLowest: 0xFF11100E,  // 容器最低
    surfaceContainerLow: 0xFF1C1B17,  // 容器低
    surfaceContainer: 0xFF272620,  // 容器
    surfaceContainerHigh: 0xFF38362E,  // 容器高
    surfaceContainerHighest: 0xFF49473C,  // 容器最高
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
    primary: 0xFF874553,  // 主色（品牌/强调）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFEBE0E2,  // 主色容器
    onPrimaryContainer: 0xFF281519,  // 主色容器前景
    secondary: 0xFF76565C,  // 次色（信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFEAE6E7,  // 次色容器
    onSecondaryContainer: 0xFF2C2023,  // 次色容器前景
    tertiary: 0xFF465486,  // 第三色（补充强调）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFE3E5ED,  // 第三色容器
    onTertiaryContainer: 0xFF1A2032,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误/危险色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFF5E0E0,  // 错误容器
    onErrorContainer: 0xFF3F0909,  // 错误容器前景
    background: 0xFFF6F4F4,  // 页面背景
    onBackground: 0xFF211C1D,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 卡片/面板底色
    onSurface: 0xFF211C1D,  // 表面前景
    surfaceVariant: 0xFFEFECEC,  // 表面变体
    onSurfaceVariant: 0xFF6E5E61,  // 表面变体前景
    outline: 0xFF6E5E61,  // 描边
    outlineVariant: 0xFFD5CDCF,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF322A2C,  // 反色表面
    inverseOnSurface: 0xFFF6F4F4,  // 反色表面前景
    inversePrimary: 0xFFDCBCC3,  // 反色主色
    primaryFixed: 0xFFEBE0E2,  // 主色固定
    onPrimaryFixed: 0xFF281519,  // 主色固定前景
    primaryFixedDim: 0xFFD9BFC4,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF6C3743,  // 主色固定变体前景
    secondaryFixed: 0xFFE8E3E4,  // 次色固定
    onSecondaryFixed: 0xFF261C1E,  // 次色固定前景
    secondaryFixedDim: 0xFFD2C6C9,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5E454A,  // 次色固定变体前景
    tertiaryFixed: 0xFFE0E3EB,  // 第三色固定
    onTertiaryFixed: 0xFF171B2B,  // 第三色固定前景
    tertiaryFixedDim: 0xFFC1C6D7,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF38436B,  // 第三色固定变体前景
    surfaceDim: 0xFFE1DBDC,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFAF9FA,  // 容器低
    surfaceContainer: 0xFFF6F4F4,  // 容器
    surfaceContainerHigh: 0xFFF1EEEF,  // 容器高
    surfaceContainerHighest: 0xFFECE9EA,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFDCBCC3,  // 主色（品牌/强调）
    onPrimary: 0xFF3D1F26,  // 主色前景
    primaryContainer: 0xFF65343F,  // 主色容器
    onPrimaryContainer: 0xFFF1E4E7,  // 主色容器前景
    secondary: 0xFFD4C4C7,  // 次色（信息/链接）
    onSecondary: 0xFF35272A,  // 次色前景
    secondaryContainer: 0xFF584145,  // 次色容器
    onSecondaryContainer: 0xFFE9E2E3,  // 次色容器前景
    tertiary: 0xFFBCC3DC,  // 第三色（补充强调）
    onTertiary: 0xFF20263C,  // 第三色前景
    tertiaryContainer: 0xFF353F64,  // 第三色容器
    onTertiaryContainer: 0xFFDEE1ED,  // 第三色容器前景
    error: 0xFFF2A6A6,  // 错误/危险色
    onError: 0xFF510B0B,  // 错误色前景
    errorContainer: 0xFF861313,  // 错误容器
    onErrorContainer: 0xFFF9D2D2,  // 错误容器前景
    background: 0xFF110E0E,  // 页面背景
    onBackground: 0xFFE8E3E4,  // 页面背景前景
    surface: 0xFF1F191A,  // 卡片/面板底色
    onSurface: 0xFFE8E3E4,  // 表面前景
    surfaceVariant: 0xFF3E3235,  // 表面变体
    onSurfaceVariant: 0xFFF6F4F4,  // 表面变体前景
    outline: 0xFFF6F4F4,  // 描边
    outlineVariant: 0xFF544548,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE8E3E4,  // 反色表面
    inverseOnSurface: 0xFF32292B,  // 反色表面前景
    inversePrimary: 0xFF874553,  // 反色主色
    primaryFixed: 0xFFEBE0E2,  // 主色固定
    onPrimaryFixed: 0xFF281519,  // 主色固定前景
    primaryFixedDim: 0xFFD9BFC4,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF6C3743,  // 主色固定变体前景
    secondaryFixed: 0xFFE8E3E4,  // 次色固定
    onSecondaryFixed: 0xFF261C1E,  // 次色固定前景
    secondaryFixedDim: 0xFFD2C6C9,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF5E454A,  // 次色固定变体前景
    tertiaryFixed: 0xFFE0E3EB,  // 第三色固定
    onTertiaryFixed: 0xFF171B2B,  // 第三色固定前景
    tertiaryFixedDim: 0xFFC1C6D7,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF38436B,  // 第三色固定变体前景
    surfaceDim: 0xFF110E0E,  // 最暗表面
    surfaceBright: 0xFF43373A,  // 最亮表面
    surfaceContainerLowest: 0xFF110E0E,  // 容器最低
    surfaceContainerLow: 0xFF1C1718,  // 容器低
    surfaceContainer: 0xFF272022,  // 容器
    surfaceContainerHigh: 0xFF382E30,  // 容器高
    surfaceContainerHighest: 0xFF493C3F,  // 容器最高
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
    primary: 0xFF857514,  // 主色（品牌/强调）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFF3EFD8,  // 主色容器
    onPrimaryContainer: 0xFF352F08,  // 主色容器前景
    secondary: 0xFF435789,  // 次色（信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFE3E6ED,  // 次色容器
    onSecondaryContainer: 0xFF192133,  // 次色容器前景
    tertiary: 0xFF067A93,  // 第三色（补充强调）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFD9F2F7,  // 第三色容器
    onTertiaryContainer: 0xFF033D49,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误/危险色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFF5E0E0,  // 错误容器
    onErrorContainer: 0xFF3F0909,  // 错误容器前景
    background: 0xFFF6F5F4,  // 页面背景
    onBackground: 0xFF21201C,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 卡片/面板底色
    onSurface: 0xFF21201C,  // 表面前景
    surfaceVariant: 0xFFEFEEEC,  // 表面变体
    onSurfaceVariant: 0xFF6E6C5E,  // 表面变体前景
    outline: 0xFF6E6C5E,  // 描边
    outlineVariant: 0xFFD5D4CD,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF32312A,  // 反色表面
    inverseOnSurface: 0xFFF6F5F4,  // 反色表面前景
    inversePrimary: 0xFFF2E7A6,  // 反色主色
    primaryFixed: 0xFFF3EFD8,  // 主色固定
    onPrimaryFixed: 0xFF352F08,  // 主色固定前景
    primaryFixedDim: 0xFFEBE2AD,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF8E7D15,  // 主色固定变体前景
    secondaryFixed: 0xFFE0E3EB,  // 次色固定
    onSecondaryFixed: 0xFF161C2D,  // 次色固定前景
    secondaryFixedDim: 0xFFBFC7D9,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF35466E,  // 次色固定变体前景
    tertiaryFixed: 0xFFD5F0F6,  // 第三色固定
    onTertiaryFixed: 0xFF033540,  // 第三色固定前景
    tertiaryFixedDim: 0xFFA8E3F0,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF07829D,  // 第三色固定变体前景
    surfaceDim: 0xFFE1E0DB,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFFAFAF9,  // 容器低
    surfaceContainer: 0xFFF6F5F4,  // 容器
    surfaceContainerHigh: 0xFFF1F1EE,  // 容器高
    surfaceContainerHighest: 0xFFECECE9,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFF2E7A6,  // 主色（品牌/强调）
    onPrimary: 0xFF50460C,  // 主色前景
    primaryContainer: 0xFF857514,  // 主色容器
    onPrimaryContainer: 0xFFFAF5DC,  // 主色容器前景
    secondary: 0xFFBAC5DE,  // 次色（信息/链接）
    onSecondary: 0xFF1E273E,  // 次色前景
    secondaryContainer: 0xFF324267,  // 次色容器
    onSecondaryContainer: 0xFFDDE2EE,  // 次色容器前景
    tertiary: 0xFF9DEAFB,  // 第三色（补充强调）
    onTertiary: 0xFF044958,  // 第三色前景
    tertiaryContainer: 0xFF067A93,  // 第三色容器
    onTertiaryContainer: 0xFFCEF5FD,  // 第三色容器前景
    error: 0xFFF2A6A6,  // 错误/危险色
    onError: 0xFF510B0B,  // 错误色前景
    errorContainer: 0xFF861313,  // 错误容器
    onErrorContainer: 0xFFF9D2D2,  // 错误容器前景
    background: 0xFF11100E,  // 页面背景
    onBackground: 0xFFE8E7E3,  // 页面背景前景
    surface: 0xFF1F1E19,  // 卡片/面板底色
    onSurface: 0xFFE8E7E3,  // 表面前景
    surfaceVariant: 0xFF3E3C32,  // 表面变体
    onSurfaceVariant: 0xFFF6F6F4,  // 表面变体前景
    outline: 0xFFF6F6F4,  // 描边
    outlineVariant: 0xFF545245,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE8E7E3,  // 反色表面
    inverseOnSurface: 0xFF323129,  // 反色表面前景
    inversePrimary: 0xFFB19C1B,  // 反色主色
    primaryFixed: 0xFFF3EFD8,  // 主色固定
    onPrimaryFixed: 0xFF352F08,  // 主色固定前景
    primaryFixedDim: 0xFFEBE2AD,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF8E7D15,  // 主色固定变体前景
    secondaryFixed: 0xFFE0E3EB,  // 次色固定
    onSecondaryFixed: 0xFF161C2D,  // 次色固定前景
    secondaryFixedDim: 0xFFBFC7D9,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF35466E,  // 次色固定变体前景
    tertiaryFixed: 0xFFD5F0F6,  // 第三色固定
    onTertiaryFixed: 0xFF033540,  // 第三色固定前景
    tertiaryFixedDim: 0xFFA8E3F0,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF07829D,  // 第三色固定变体前景
    surfaceDim: 0xFF11100E,  // 最暗表面
    surfaceBright: 0xFF434237,  // 最亮表面
    surfaceContainerLowest: 0xFF11100E,  // 容器最低
    surfaceContainerLow: 0xFF1C1B17,  // 容器低
    surfaceContainer: 0xFF272620,  // 容器
    surfaceContainerHigh: 0xFF38372E,  // 容器高
    surfaceContainerHighest: 0xFF49473C,  // 容器最高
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
    primary: 0xFF3C6190,  // 主色（品牌/强调）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFDEE5ED,  // 主色容器
    onPrimaryContainer: 0xFF121D2B,  // 主色容器前景
    secondary: 0xFF576275,  // 次色（信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFE6E8EA,  // 次色容器
    onSecondaryContainer: 0xFF21252C,  // 次色容器前景
    tertiary: 0xFF6C5676,  // 第三色（补充强调）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFE9E6EA,  // 第三色容器
    onTertiaryContainer: 0xFF29202C,  // 第三色容器前景
    error: 0xFFBA1A1A,  // 错误/危险色
    onError: 0xFFFFFFFF,  // 错误色前景
    errorContainer: 0xFFF5E0E0,  // 错误容器
    onErrorContainer: 0xFF3F0909,  // 错误容器前景
    background: 0xFFF4F5F6,  // 页面背景
    onBackground: 0xFF1C1E21,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 卡片/面板底色
    onSurface: 0xFF1C1E21,  // 表面前景
    surfaceVariant: 0xFFECEDEF,  // 表面变体
    onSurfaceVariant: 0xFF5E656E,  // 表面变体前景
    outline: 0xFF5E656E,  // 描边
    outlineVariant: 0xFFCDD1D5,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF2A2D32,  // 反色表面
    inverseOnSurface: 0xFFF4F5F6,  // 反色表面前景
    inversePrimary: 0xFFB7C9E1,  // 反色主色
    primaryFixed: 0xFFDEE5ED,  // 主色固定
    onPrimaryFixed: 0xFF121D2B,  // 主色固定前景
    primaryFixedDim: 0xFFBBCADD,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF304E74,  // 主色固定变体前景
    secondaryFixed: 0xFFE3E5E8,  // 次色固定
    onSecondaryFixed: 0xFF1C2026,  // 次色固定前景
    secondaryFixedDim: 0xFFC7CBD1,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF464F5E,  // 次色固定变体前景
    tertiaryFixed: 0xFFE7E3E8,  // 第三色固定
    onTertiaryFixed: 0xFF231C26,  // 第三色固定前景
    tertiaryFixedDim: 0xFFCEC6D2,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF57445F,  // 第三色固定变体前景
    surfaceDim: 0xFFDBDEE1,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFF9FAFA,  // 容器低
    surfaceContainer: 0xFFF4F5F6,  // 容器
    surfaceContainerHigh: 0xFFEEF0F1,  // 容器高
    surfaceContainerHighest: 0xFFE9EAEC,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFB7C9E1,  // 主色（品牌/强调）
    onPrimary: 0xFF1B2C41,  // 主色前景
    primaryContainer: 0xFF2D496C,  // 主色容器
    onPrimaryContainer: 0xFFE2EAF3,  // 主色容器前景
    secondary: 0xFFC4CAD4,  // 次色（信息/链接）
    onSecondary: 0xFF272C35,  // 次色前景
    secondaryContainer: 0xFF414A58,  // 次色容器
    onSecondaryContainer: 0xFFE2E5E9,  // 次色容器前景
    tertiary: 0xFFCFC4D4,  // 第三色（补充强调）
    onTertiary: 0xFF312735,  // 第三色前景
    tertiaryContainer: 0xFF514059,  // 第三色容器
    onTertiaryContainer: 0xFFE7E1EA,  // 第三色容器前景
    error: 0xFFF2A6A6,  // 错误/危险色
    onError: 0xFF510B0B,  // 错误色前景
    errorContainer: 0xFF861313,  // 错误容器
    onErrorContainer: 0xFFF9D2D2,  // 错误容器前景
    background: 0xFF0E0F11,  // 页面背景
    onBackground: 0xFFE3E5E8,  // 页面背景前景
    surface: 0xFF191C1F,  // 卡片/面板底色
    onSurface: 0xFFE3E5E8,  // 表面前景
    surfaceVariant: 0xFF32373E,  // 表面变体
    onSurfaceVariant: 0xFFF4F5F6,  // 表面变体前景
    outline: 0xFFF4F5F6,  // 描边
    outlineVariant: 0xFF454C54,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE3E5E8,  // 反色表面
    inverseOnSurface: 0xFF292D32,  // 反色表面前景
    inversePrimary: 0xFF3C6190,  // 反色主色
    primaryFixed: 0xFFDEE5ED,  // 主色固定
    onPrimaryFixed: 0xFF121D2B,  // 主色固定前景
    primaryFixedDim: 0xFFBBCADD,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF304E74,  // 主色固定变体前景
    secondaryFixed: 0xFFE3E5E8,  // 次色固定
    onSecondaryFixed: 0xFF1C2026,  // 次色固定前景
    secondaryFixedDim: 0xFFC7CBD1,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF464F5E,  // 次色固定变体前景
    tertiaryFixed: 0xFFE7E3E8,  // 第三色固定
    onTertiaryFixed: 0xFF231C26,  // 第三色固定前景
    tertiaryFixedDim: 0xFFCEC6D2,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF57445F,  // 第三色固定变体前景
    surfaceDim: 0xFF0E0F11,  // 最暗表面
    surfaceBright: 0xFF373C43,  // 最亮表面
    surfaceContainerLowest: 0xFF0E0F11,  // 容器最低
    surfaceContainerLow: 0xFF17191C,  // 容器低
    surfaceContainer: 0xFF202327,  // 容器
    surfaceContainerHigh: 0xFF2E3238,  // 容器高
    surfaceContainerHighest: 0xFF3C4249,  // 容器最高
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
    primary: 0xFFB25534,  // 主色（品牌/强调）
    onPrimary: 0xFFFFFFFF,  // 主色前景
    primaryContainer: 0xFFF0E1DB,  // 主色容器
    onPrimaryContainer: 0xFF2F170E,  // 主色容器前景
    secondary: 0xFF0B4CC4,  // 次色（信息/链接）
    onSecondary: 0xFFFFFFFF,  // 次色前景
    secondaryContainer: 0xFFDBE4F5,  // 次色容器
    onSecondaryContainer: 0xFF041C48,  // 次色容器前景
    tertiary: 0xFF8A6642,  // 第三色（补充强调）
    onTertiary: 0xFFFFFFFF,  // 第三色前景
    tertiaryContainer: 0xFFEDE8E3,  // 第三色容器
    onTertiaryContainer: 0xFF342619,  // 第三色容器前景
    error: 0xFFE84026,  // 错误/危险色
    onError: 0xFF000000,  // 错误色前景
    errorContainer: 0xFFF6E2DF,  // 错误容器
    onErrorContainer: 0xFF410F07,  // 错误容器前景
    background: 0xFFF1F3F5,  // 页面背景
    onBackground: 0xFF1C1F21,  // 页面背景前景
    surface: 0xFFFFFFFF,  // 卡片/面板底色
    onSurface: 0xFF1C1F21,  // 表面前景
    surfaceVariant: 0xFFECEDEF,  // 表面变体
    onSurfaceVariant: 0xFF5E666E,  // 表面变体前景
    outline: 0xFF5E666E,  // 描边
    outlineVariant: 0xFFCDD1D5,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFF2A2E32,  // 反色表面
    inverseOnSurface: 0xFFF4F5F6,  // 反色表面前景
    inversePrimary: 0xFFE8BFB0,  // 反色主色
    primaryFixed: 0xFFF0E1DB,  // 主色固定
    onPrimaryFixed: 0xFF2F170E,  // 主色固定前景
    primaryFixedDim: 0xFFE3C1B5,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF7E3C25,  // 主色固定变体前景
    secondaryFixed: 0xFFD7E1F4,  // 次色固定
    onSecondaryFixed: 0xFF04183F,  // 次色固定前景
    secondaryFixedDim: 0xFFABC2ED,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF093C9B,  // 次色固定变体前景
    tertiaryFixed: 0xFFEBE6E0,  // 第三色固定
    onTertiaryFixed: 0xFF2D2115,  // 第三色固定前景
    tertiaryFixedDim: 0xFFD9CCBF,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF6F5235,  // 第三色固定变体前景
    surfaceDim: 0xFFDBDEE1,  // 最暗表面
    surfaceBright: 0xFFFFFFFF,  // 最亮表面
    surfaceContainerLowest: 0xFFFFFFFF,  // 容器最低
    surfaceContainerLow: 0xFFF9FAFA,  // 容器低
    surfaceContainer: 0xFFF4F5F6,  // 容器
    surfaceContainerHigh: 0xFFEEF0F1,  // 容器高
    surfaceContainerHighest: 0xFFE9EBEC,  // 容器最高
  });

  /** 暗色方案（Compose darkColorScheme(...) 等价） */
  static readonly dark: Md3ColorScheme = new Md3ColorScheme({
    primary: 0xFFE8A184,  // 主色（品牌/强调）
    onPrimary: 0xFF472215,  // 主色前景
    primaryContainer: 0xFF763923,  // 主色容器
    onPrimaryContainer: 0xFFF6E5DF,  // 主色容器前景
    secondary: 0xFF9EBEFA,  // 次色（信息/链接）
    onSecondary: 0xFF052257,  // 次色前景
    secondaryContainer: 0xFF083891,  // 次色容器
    onSecondaryContainer: 0xFFCFDFFC,  // 次色容器前景
    tertiary: 0xFFDECCBA,  // 第三色（补充强调）
    onTertiary: 0xFF3E2E1E,  // 第三色前景
    tertiaryContainer: 0xFF684D31,  // 第三色容器
    onTertiaryContainer: 0xFFEFE6DC,  // 第三色容器前景
    error: 0xFFF5AEA3,  // 错误/危险色
    onError: 0xFF531309,  // 错误色前景
    errorContainer: 0xFF8A1F0F,  // 错误容器
    onErrorContainer: 0xFFFAD6D1,  // 错误容器前景
    background: 0xFF000000,  // 页面背景
    onBackground: 0xFFE3E6E8,  // 页面背景前景
    surface: 0xFF1A1A1A,  // 卡片/面板底色
    onSurface: 0xFFE3E6E8,  // 表面前景
    surfaceVariant: 0xFF32383E,  // 表面变体
    onSurfaceVariant: 0xFFF4F5F6,  // 表面变体前景
    outline: 0xFFF4F5F6,  // 描边
    outlineVariant: 0xFF454D54,  // 弱描边
    scrim: 0xFF000000,  // 模态遮罩
    inverseSurface: 0xFFE3E6E8,  // 反色表面
    inverseOnSurface: 0xFF292E32,  // 反色表面前景
    inversePrimary: 0xFF9E4B2E,  // 反色主色
    primaryFixed: 0xFFF0E1DB,  // 主色固定
    onPrimaryFixed: 0xFF2F170E,  // 主色固定前景
    primaryFixedDim: 0xFFE3C1B5,  // 主色固定暗
    onPrimaryFixedVariant: 0xFF7E3C25,  // 主色固定变体前景
    secondaryFixed: 0xFFD7E1F4,  // 次色固定
    onSecondaryFixed: 0xFF04183F,  // 次色固定前景
    secondaryFixedDim: 0xFFABC2ED,  // 次色固定暗
    onSecondaryFixedVariant: 0xFF093C9B,  // 次色固定变体前景
    tertiaryFixed: 0xFFEBE6E0,  // 第三色固定
    onTertiaryFixed: 0xFF2D2115,  // 第三色固定前景
    tertiaryFixedDim: 0xFFD9CCBF,  // 第三色固定暗
    onTertiaryFixedVariant: 0xFF6F5235,  // 第三色固定变体前景
    surfaceDim: 0xFF0E0F11,  // 最暗表面
    surfaceBright: 0xFF373D43,  // 最亮表面
    surfaceContainerLowest: 0xFF0E0F11,  // 容器最低
    surfaceContainerLow: 0xFF171A1C,  // 容器低
    surfaceContainer: 0xFF202427,  // 容器
    surfaceContainerHigh: 0xFF2E3338,  // 容器高
    surfaceContainerHighest: 0xFF3C4249,  // 容器最高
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
    error: 0xFFC62828,  // 错误色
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
    error: 0xFFFFB4AB,  // 错误色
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
 * presets() 的惰性缓存（见该方法注释）。
 * 模块级变量而不是 static 字段：ArkTS 对 class static 可变字段的限制更多，
 * 这里只需要「首次构造、之后复用」。
 */
let PRESETS_CACHE: ColorSchemePreset[] | undefined = undefined;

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

  /**
   * 全部预设（含亮/暗两套，供配色设置页直接渲染）。
   *
   * 结果缓存：这 11 套预设的色板都是模块级常量、永不变，但主题页每次 build 都要取
   * （色板数组、当前名、下标各一次），原来每次都 new 11 个对象 ——
   * 换配色时全页重渲染，光是分配就够卡一下。缓存后返回同一个数组。
   * 调用方只读（遍历 / 取字段），没有任何地方改这个数组。
   */
  static presets(): ColorSchemePreset[] {
    if (PRESETS_CACHE === undefined) {
      PRESETS_CACHE = [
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
    return PRESETS_CACHE;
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
