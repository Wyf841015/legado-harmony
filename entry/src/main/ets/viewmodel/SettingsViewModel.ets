/**
 * 设置页 ViewModel —— **一切会算错的逻辑都在这里**
 *
 * 迁移自 legado:
 *   · ui/config/readConfig/（ReadConfigScreen / ReadConfigViewModel / ReadConfigContract）
 *   · data/repository/ReadSettingsRepository.kt（设置读写口径：datastore 键值 → 强类型快照）
 *   · feature/settings/reading/ReadSetting.kt（条目分组：阅读 / 外观 / 翻页 / 高级）
 *   · help/config/AppConfig.kt（字号·行距·段距·字体·页边距·繁简·翻页动画的取值域）
 *
 * 为什么逻辑必须写在这里（见 docs/UI-layer-verification-limits.md）：
 *   本工程的 ArkTS 检查器会把 `build() { … }` 与 `@Builder` 体整个清空，UI 树零类型检查。
 *   所以 clamp / 默认值 / 持久化往返 / 主题解析 / 繁简转换 / 翻页映射一律写成**普通 class 方法**：
 *   它们既能被 `.compiler` 真正类型检查，也能被 ohos-typescript 转译后在 Node 里跑断言
 *   （验证脚本：`test/settings_viewmodel_test.js`）。页面（pages/SettingsPage.ets）只剩绑定与转发。
 *
 * 与 Kotlin 侧的差异：
 *   · DataStore(Preferences) + 60 多个 `setXxx` → **一个 SettingsStore 端口**（readString / writeString）
 *     + 一份 JSON 快照（AppSettings）。本类**不碰任何 DB / 文件 API**：装配层注入口即可
 *     （与 core/BaseSource.ets 的 SourceCacheStore、data/dao 的 SearchKeywordStore 同一套做法）。
 *   · Kotlin 每个字段一个 PreferKey → 这里整体 JSON 存取：字段少、迁移版本号好加、断言好写；
 *     单字段越界由 normalize() 一律夹回区间，不会因为设置文件被手改而让正文渲染崩掉。
 *   · StateFlow<ReadSettings> 的响应式推导 → **扁平字段**。ArkUI 的 @Observed 只观察顶层字段的
 *     新值，嵌套对象改内层不触发重绘，所以本类只暴露基本类型字段 + 数组整体替换。
 *   · 主题「全局生效」：Kotlin 靠 Compose 的 CompositionLocal 全局传递；ArkUI 侧统一写
 *     AppStorage 的 `appColorScheme`（组件库 11 个 ui 组件都从这个键兜底取色，见 docs/tech-debt.md）。
 *     写入动作收在 ThemePublisher 端口后，默认实现 AppStorageThemePublisher 就是那个写入口。
 *   · 字体：Kotlin 侧读 assets/fonts 目录枚举 ttf；ArkTS 首版给「系统默认 / 黑体 / 宋体 / 楷体」四档，
 *     缺字体时 ArkUI 静默回落系统字体（不崩），所以列固定几档是安全的。
 *
 * 不做的事：
 *   · 不引用 ReadBookViewModel（那个文件拖着章节缓存与网络层，会让本 VM 的 Node 断言要伪造 I/O）；
 *     字体表因此在本文件里独立定义，取值与阅读页的 READER_FONT_OPTIONS 保持一致。
 *   · 不做「单本书覆盖设置」——那是 core/ReadConfig 的职责，本类只负责全局默认值；
 *     唯一交集是 applyToReadConfig()（把翻页方式写进某本书的 ReadConfig）。
 */
import {
  ColorSchemePreset,
  ColorSchemes,
  DEFAULT_COLOR_SCHEME_NAME,
} from '../theme/ColorScheme';
import {
  ARGB_MASK_ALPHA,
  Md3ColorScheme,
} from '../theme/ThemeTokens';
import {
  READER_FONT_SIZE_DEFAULT,
  READER_FONT_SIZE_MAX,
  READER_FONT_SIZE_MIN,
  READER_LINE_SPACING_DEFAULT,
  READER_LINE_SPACING_MAX,
  READER_LINE_SPACING_MIN,
  READER_PAGE_PADDING_DEFAULT,
  READER_PAGE_PADDING_MAX,
  READER_PAGE_PADDING_MIN,
  READER_PARAGRAPH_SPACING_DEFAULT,
  READER_PARAGRAPH_SPACING_MAX,
  READER_PARAGRAPH_SPACING_MIN,
  ReaderPalette,
  ReaderTheme,
  ReaderThemeMode,
  ReaderTypography,
} from '../theme/ReaderTheme';
import {
  PAGE_ANIM_COVER,
  PAGE_ANIM_FADE,
  PAGE_ANIM_PARALLAX,
  PAGE_ANIM_NONE,
  PAGE_ANIM_SCROLL,
  PAGE_ANIM_SLIDE,
  PAGE_ANIM_SIMULATION,
  PAGE_ANIM_SIMULATION2,
  PAGE_ANIM_IOS_CURL,
  PAGE_ANIM_GOOGLE_CURL,
  ReadConfig,
} from '../core/ReadConfig';
import {
  CHINESE_CONVERT_NONE,
  CHINESE_CONVERT_S2T,
  CHINESE_CONVERT_T2S,
} from '../core/BookChapter';
import { chineseToSimplified, chineseToTraditional } from '../utils/CjkConvert';

/* ═══════════════════════ 常量 ═══════════════════════ */

/** 设置快照在 SettingsStore 里的键（装配层负责把它落到 preferences / 文件） */
export const SETTINGS_STORE_KEY: string = 'readingSettings';

/** 全局色板键：ui/ 下 11 个组件都从这个键兜底取色 */
export const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 全局配色名键（EntryAbility 启动时写入默认值，主题切换时更新） */
export const APP_COLOR_SCHEME_NAME_KEY: string = 'appColorSchemeName';
/** 全局深浅色键（跟随系统时由系统配置推导） */
export const APP_DARK_MODE_KEY: string = 'appDarkMode';
/**
 * 全局深浅色**档位**键（0 跟随 / 1 强制浅色 / 2 强制深色）。
 * 只发布布尔不够：窗口层要知道「是不是用户强制深色」，才能决定要不要覆盖系统色模式
 * （见 theme/SystemChrome.ets）。与 theme/SystemChrome 的常量同值。
 */
export const APP_DARK_MODE_SETTING_KEY: string = 'appDarkModeSetting';

/** 字间距上下限（fp；负值 = 收紧，正値 = 放松） */
export const SETTINGS_LETTER_SPACING_MIN: number = -2;
export const SETTINGS_LETTER_SPACING_MAX: number = 8;
/** 字间距默认值（fp，0 = 字库默认） */
export const SETTINGS_LETTER_SPACING_DEFAULT: number = 0;

/** 首行缩进上下限（字符数） */
export const SETTINGS_FIRST_LINE_INDENT_MIN: number = 0;
export const SETTINGS_FIRST_LINE_INDENT_MAX: number = 4;
/** 首行缩进默认值（2 = 两个汉字） */
export const SETTINGS_FIRST_LINE_INDENT_DEFAULT: number = 2;

/** 字号步进（阅读菜单 A- / A+ 的步长，fp） */
export const SETTINGS_FONT_SIZE_STEP: number = 2;
/** 默认字体 id */
export const SETTINGS_DEFAULT_FONT_ID: string = 'system';
/** 最近使用背景色最多保留几个 */
export const SETTINGS_RECENT_BACKGROUND_MAX: number = 8;
/** 全角空格（首行缩进用；阅读页 ReadBookViewModel 的段落缩进也是这个字符） */
export const SETTINGS_INDENT_CHAR: string = '\u3000';

/** 预览区章节标题（示例文本，可被繁简转换） */
export const SETTINGS_PREVIEW_TITLE: string = '第三章 · 灯下';
/**
 * 预览区正文：两段——第二段用来体现「段距」设置。
 * 特意挑了繁简对照表里高频的字（時/這/燈/過/頁/風/遠/來/開/書），
 * 繁简切换在预览区一眼可见，也方便 Node 断言直接对拍。
 */
export const SETTINGS_PREVIEW_PARAGRAPHS: string[] = [
  '夜色落下来的时候，灯下的字反而更清楚了。翻过这一页，风声像是从很远的地方赶来，落在窗棂上，又慢慢散开。',
  '窗外的路灯一直亮着，照着一本摊开的书。读到此处，时间好像也被折了进去，只剩下这一行一行往下走的墨色。',
];

/** 深浅色模式档位（设置页的 3 个分段） */
export enum DarkModeSetting {
  /** 跟随系统深色开关 */
  FOLLOW_SYSTEM = 0,
  /** 强制浅色 */
  LIGHT = 1,
  /** 强制深色 */
  DARK = 2,
}

/**
 * 翻页方式（设置页的 4 个分段）。
 * 与 core/ReadConfig 的 PAGE_ANIM_* 是**两套枚举**：那边是 legado 的存储值，
 * 这边是 UI 顺序（顺序即分段展示顺序）。映射见 pageAnimValue() / pageFlipFromPageAnim()。
 */
export enum PageFlipMode {
  /** 覆盖（PAGE_ANIM_COVER） */
  COVER = 0,
  /** 滑动（PAGE_ANIM_SLIDE） */
  SLIDE = 1,
  /** 视差（PAGE_ANIM_PARALLAX）：下层按 22% 位移跟随 */
  PARALLAX = 2,
  /** 淡入淡出（PAGE_ANIM_FADE） */
  FADE = 3,
  /** 滚动（PAGE_ANIM_SCROLL） */
  SCROLL = 4,
  /** 仿真（PAGE_ANIM_SIMULATION）：Canvas 折页卷曲，页角跟触点 */
  SIMULATION = 6,
  /** 仿真2：参考项目 cornerY 分区，按起手 y 选顶角/底角 */
  SIMULATION2 = 9,
  /** iOS 卷曲（PAGE_ANIM_IOS_CURL）：锁定底角，整页从下往上卷 */
  IOS_CURL = 7,
  /** 谷歌卷曲（PAGE_ANIM_GOOGLE_CURL）：锁定顶角，从上往下卷 */
  GOOGLE_CURL = 8,
  /** 无动画（PAGE_ANIM_NONE）：保留枚举以兼容历史配置，设置页不再提供该档 */
  NONE = 5,
}

/** 深浅色档位文案（顺序 = DarkModeSetting） */
export const DARK_MODE_LABELS: string[] = ['跟随系统', '强制浅色', '强制深色'];
/** 翻页方式文案（顺序 = PageFlipMode） */
export const PAGE_FLIP_LABELS: string[] = ['覆盖', '滑动', '视差', '淡入淡出', '滚动', '仿真', 'iOS 卷曲', '谷歌卷曲', '仿真2'];

/**
 * 选项顺序表：下标 = UI 选项顺序，值 = PageFlipMode 枚举值。
 *
 * ⚠ 必须用它做「下标 ↔ 枚举值」转换，**不能**拿枚举值直接当数组下标：
 * PageFlipMode 里 SIMULATION=6、IOS_CURL=7、GOOGLE_CURL=8，而 NONE=5 已下线，
 * 所以枚举值和选项下标从第 6 项起就错开一位 —— 之前直接混用导致
 * 设置页点「仿真」实际落成「覆盖」、选「谷歌卷曲」显示成「覆盖」。
 */
export const PAGE_FLIP_MODES: number[] = [
  PageFlipMode.COVER, PageFlipMode.SLIDE, PageFlipMode.PARALLAX, PageFlipMode.FADE,
  PageFlipMode.SCROLL, PageFlipMode.SIMULATION, PageFlipMode.IOS_CURL, PageFlipMode.GOOGLE_CURL,
  PageFlipMode.SIMULATION2
];

/**
 * 轮转的下一档翻页方式（输入、输出都是 **PageFlipMode 枚举值**）。
 *
 * 供阅读页的「点一下切下一档」用。写成纯函数是为了能直接测：
 * 这条逻辑曾经写成 `(pageFlip + 1) % 8`（把枚举值当下标），
 * 导致 iOS 卷曲永远切不到、且把脏值写回配置。
 *
 * 不在可选表里的值（历史 NONE=5、或配置里的脏数据）一律从头开始。
 */
export function nextPageFlipMode(current: number): number {
  const total: number = PAGE_FLIP_MODES.length;
  const cur: number = PAGE_FLIP_MODES.indexOf(current);
  return PAGE_FLIP_MODES[cur < 0 ? 0 : (cur + 1) % total];
}

/** 枚举值 → 选项下标（不在可选表里返回 -1） */
export function pageFlipOptionOf(current: number): number {
  return PAGE_FLIP_MODES.indexOf(current);
}
/** 繁简转换文案（顺序 = core/BookChapter 的 CHINESE_CONVERT_*） */
export const SETTINGS_CHINESE_CONVERT_LABELS: string[] = ['不转换', '繁转简', '简转繁'];
/** 阅读背景预设名（顺序 = backgroundPalette()） */
export const SETTINGS_BACKGROUND_LABELS: string[] = ['跟随主题', '既白', '黄栌', '青苔', '月黑', '纯黑'];

/** 可选字体（family 传空串表示用系统默认字体） */
export interface ReaderFontChoice {
  /** 稳定 id（存设置用，别存下标——字体表将来会变） */
  id: string;
  /** 展示名 */
  label: string;
  /** 传给 ArkUI `.fontFamily()` 的家族名，空串 = 系统默认 */
  family: string;
}

/** 字体档位（与阅读页 READER_FONT_OPTIONS 取值一致；这里独立定义，避免拖入阅读页的重依赖） */
export const SETTINGS_FONT_CHOICES: ReaderFontChoice[] = [
  { id: 'system', label: '系统默认', family: '' },
  { id: 'sans', label: '黑体', family: 'HarmonyOS Sans' },
  { id: 'serif', label: '宋体', family: 'serif' },
  { id: 'kai', label: '楷体', family: 'cursive' },
];

/* ═══════════════════════ 小工具（纯函数，Node 断言直接覆盖） ═══════════════════════ */

/** 夹到 [min, max]；NaN/Infinity 一律回落到 min（设置文件被手改坏时的第一道闸） */
export function clampNumber(value: number, min: number, max: number): number {
  if (!Number.isFinite(value)) {
    return min;
  }
  if (value < min) {
    return min;
  }
  return value > max ? max : value;
}

/** 四舍五入到指定小数位（消掉 1.4999999999 这类浮点尾数） */
export function roundTo(value: number, digits: number): number {
  if (!Number.isFinite(value)) {
    return 0;
  }
  const power: number = Math.pow(10, digits);
  return Math.round(value * power) / power;
}

/** 颜色亮度（0..1，Rec.601 luma）；用于判断自定义背景该配亮字还是暗字 */
export function colorLuminance(color: number): number {
  const r: number = (color >>> 16) & 0xFF;
  const g: number = (color >>> 8) & 0xFF;
  const b: number = color & 0xFF;
  return (0.299 * r + 0.587 * g + 0.114 * b) / 255;
}

/** 忽略 alpha 的颜色相等（阅读背景常带 alpha，同色应判同） */
export function sameColorIgnoringAlpha(a: number, b: number): boolean {
  return ((a & ~ARGB_MASK_ALPHA) >>> 0) === ((b & ~ARGB_MASK_ALPHA) >>> 0);
}

/** 字体 id → 档位下标；未知 id 回落到系统默认（0） */
export function fontIndexOf(fontId: string): number {
  const trimmed: string = fontId.trim();
  for (let i = 0; i < SETTINGS_FONT_CHOICES.length; i++) {
    if (SETTINGS_FONT_CHOICES[i].id === trimmed) {
      return i;
    }
  }
  return 0;
}

/** 字体 id → 家族名（未知 → 空串 = 系统默认） */
export function fontFamilyOf(fontId: string): string {
  return SETTINGS_FONT_CHOICES[fontIndexOf(fontId)].family;
}

/** 字体 id → 展示名（未知 → 系统默认） */
export function fontLabelOf(fontId: string): string {
  return SETTINGS_FONT_CHOICES[fontIndexOf(fontId)].label;
}

/**
 * 字体家族名 → 字体 id。
 *
 * 阅读页的 ReadBookViewModel 存的是 family（''/HarmonyOS Sans/serif/cursive），
 * 而设置本体存的是 id（system/sans/serif/kai）。直接拿 family 当 id 去查，
 * 只有「宋体」这种 id 和 family 恰好同名的能对上，黑体会一路落回 system ——
 * 表现就是字体怎么选都存不住。
 */
export function fontIdOfFamily(family: string): string {
  const trimmed: string = family.trim();
  for (let i = 0; i < SETTINGS_FONT_CHOICES.length; i++) {
    if (SETTINGS_FONT_CHOICES[i].family === trimmed) {
      return SETTINGS_FONT_CHOICES[i].id;
    }
  }
  return SETTINGS_FONT_CHOICES[0].id;
}

/** 下标 → 合法字体 id（越界夹到 0..len-1） */
export function fontIdAt(index: number): string {
  const i: number = Math.round(clampNumber(index, 0, SETTINGS_FONT_CHOICES.length - 1));
  return SETTINGS_FONT_CHOICES[i].id;
}

/** 深浅色档位归一：越界 → 跟随系统 */
export function normalizeDarkMode(value: number): number {
  const v: number = Math.round(value);
  if (v === DarkModeSetting.LIGHT || v === DarkModeSetting.DARK) {
    return v;
  }
  return DarkModeSetting.FOLLOW_SYSTEM;
}

/** 翻页方式归一：越界 → 覆盖（legado 默认动画也是覆盖） */
export function normalizePageFlipMode(value: number): number {
  const v: number = Math.round(value);
  if (v === PageFlipMode.SLIDE || v === PageFlipMode.PARALLAX
    || v === PageFlipMode.FADE || v === PageFlipMode.SCROLL
    || v === PageFlipMode.SIMULATION || v === PageFlipMode.IOS_CURL
    || v === PageFlipMode.GOOGLE_CURL || v === PageFlipMode.SIMULATION2) {
    return v;
  }
  return PageFlipMode.COVER;
}

/** 繁简档位归一：越界 → 不转换 */
export function normalizeChineseConvert(value: number): number {
  const v: number = Math.round(value);
  if (v === CHINESE_CONVERT_T2S || v === CHINESE_CONVERT_S2T) {
    return v;
  }
  return CHINESE_CONVERT_NONE;
}

/** 阅读主题档位归一：越界 → 跟随主题（设置页默认档） */
export function normalizeReaderThemeMode(value: number): number {
  const v: number = Math.round(value);
  if (v >= ReaderThemeMode.FOLLOW_APP && v <= ReaderThemeMode.PURE_BLACK) {
    return v;
  }
  return ReaderThemeMode.FOLLOW_APP;
}

/** 字间距归一（一位小数，夹到 [-2, 8]） */
export function normalizeLetterSpacing(value: number): number {
  return roundTo(clampNumber(value, SETTINGS_LETTER_SPACING_MIN, SETTINGS_LETTER_SPACING_MAX), 1);
}

/** 首行缩进归一（整数，夹到 [0, 4]） */
export function normalizeFirstLineIndent(value: number): number {
  return Math.round(clampNumber(value, SETTINGS_FIRST_LINE_INDENT_MIN, SETTINGS_FIRST_LINE_INDENT_MAX));
}

/* ═══════════════════════ 持久化 / 主题发布端口 ═══════════════════════ */

/**
 * 设置读写端口。
 *
 * 本类**不直接碰 DB / 文件**：装配层用 preferences（@kit.ArkData）或 KV 实现本接口后注入
 * （与 core/BaseSource.ets 的 SourceCacheStore 同一套做法）。同步接口是刻意的——
 * 设置页首帧就要拿到值，异步会在打开瞬间闪一下默认排版。
 */
export interface SettingsStore {
  /** 读字符串；不存在返回空串（不是 null，避免调用点判空分叉） */
  readString(key: string): string;

  /** 写字符串（覆盖） */
  writeString(key: string, value: string): void;
}

/** 默认内存实现：无装配层注入时的兜底（进程内有效，退出丢失） */
export class MemorySettingsStore implements SettingsStore {
  private data: Map<string, string> = new Map<string, string>();

  readString(key: string): string {
    const value: string | undefined = this.data.get(key);
    return value === undefined ? '' : value;
  }

  writeString(key: string, value: string): void {
    this.data.set(key, value);
  }

  /** 是否存过某个键（断言与「首次安装」判断用） */
  has(key: string): boolean {
    return this.data.has(key);
  }

  /** 清空（恢复出厂 / 断言用） */
  clear(): void {
    this.data.clear();
  }
}

/** 主题发布端口：把解析后的色板推给全应用（AppStorage 是默认落地方式，测试可注入内存实现） */
export interface ThemePublisher {
  /**
   * @param scheme 解析后的 MD3 色板（已处理 AMOLED / 透明化）
   * @param name 配色预设名（GR / Sora / …）
   * @param dark 解析后的深浅色（跟随系统时已折叠成 true/false）
   */
  publish(scheme: Md3ColorScheme, name: string, dark: boolean): void;
}

/**
 * 默认发布实现：写 AppStorage。
 * ui/ 下 11 个组件在没收到显式 `colors` 时读 `appColorScheme`，
 * 所以写这个键就等于「全应用换肤」，不需要传参给每个组件。
 */
export class AppStorageThemePublisher implements ThemePublisher {
  publish(scheme: Md3ColorScheme, name: string, dark: boolean): void {
    AppStorage.setOrCreate<string>(APP_COLOR_SCHEME_NAME_KEY, name);
    AppStorage.setOrCreate<boolean>(APP_DARK_MODE_KEY, dark);
    AppStorage.setOrCreate<Md3ColorScheme>(APP_COLOR_SCHEME_KEY, scheme);
  }
}

/** 内存发布实现：测试与预览用，记录最后一次发布的内容 */
export class MemoryThemePublisher implements ThemePublisher {
  /** 最后一次发布的配色名 */
  lastName: string = '';
  /** 最后一次发布的深浅色 */
  lastDark: boolean = false;
  /** 最后一次发布的色板 */
  lastScheme: Md3ColorScheme | null = null;
  /** 发布次数（断言 setter 是否真的触发了换肤） */
  publishCount: number = 0;

  publish(scheme: Md3ColorScheme, name: string, dark: boolean): void {
    this.lastName = name;
    this.lastDark = dark;
    this.lastScheme = scheme;
    this.publishCount += 1;
  }
}

/* ═══════════════════════ 设置快照（落盘形态） ═══════════════════════ */

/**
 * 一份完整设置的**扁平**快照，负责 JSON 往返与区间归一。
 * 字段全部带默认值（约定 §3），因此 `new AppSettings()` 就是「出厂默认」。
 */
export class AppSettings {
  /* ── 阅读排版 ── */
  /** 正文字号（fp） */
  fontSize: number = READER_FONT_SIZE_DEFAULT;
  /** 行距倍数（1.0 起） */
  lineSpacing: number = READER_LINE_SPACING_DEFAULT;
  /** 段距（vp） */
  paragraphSpacing: number = READER_PARAGRAPH_SPACING_DEFAULT;
  /** 字间距（fp） */
  letterSpacing: number = SETTINGS_LETTER_SPACING_DEFAULT;
  /** 左右页边距（vp） */
  pagePadding: number = READER_PAGE_PADDING_DEFAULT;
  /** 首行缩进（字符数） */
  firstLineIndent: number = SETTINGS_FIRST_LINE_INDENT_DEFAULT;
  /** 字体 id（见 SETTINGS_FONT_CHOICES） */
  fontId: string = SETTINGS_DEFAULT_FONT_ID;

  /* ── 外观 ── */
  /** 配色预设名（10 套之一，未知名回落到默认 GR） */
  colorSchemeName: string = DEFAULT_COLOR_SCHEME_NAME;
  /** 深浅色档位，见 DarkModeSetting */
  darkMode: number = DarkModeSetting.FOLLOW_SYSTEM;
  /** 阅读主题档位，见 ReaderThemeMode */
  readerThemeMode: number = ReaderThemeMode.FOLLOW_APP;
  /** 是否用自定义阅读背景色（false = 用 readerThemeMode 的预设） */
  useCustomBackground: boolean = false;
  /** 自定义阅读背景色（AARRGGBB） */
  customBackgroundColor: number = 0;
  /** 背景图 URI（空串 = 无背景图） */
  backgroundImageUri: string = '';
  /** 最近使用的自定义背景色（最新的在前） */
  recentBackgroundColors: number[] = [];

  /* ── 翻页 / 高级 ── */
  /** 翻页方式，见 PageFlipMode */
  pageFlipMode: number = PageFlipMode.COVER;
  /** 繁简转换，见 CHINESE_CONVERT_* */
  chineseConvert: number = CHINESE_CONVERT_NONE;

  constructor(src?: AppSettings) {
    if (src !== undefined) {
      this.copyFrom(src);
      this.recentBackgroundColors = AppSettings.copyColors(src.recentBackgroundColors);
    }
  }

  /** 出厂默认快照 */
  static defaults(): AppSettings {
    return new AppSettings();
  }

  /** 深拷贝 */
  copy(): AppSettings {
    return new AppSettings(this);
  }

  /**
   * 全部字段夹回合法区间。
   * 设置文件可能来自旧版本 / 手改 / 半截 JSON，越界值一律收敛而不是抛异常——
   * 一个越界字号就白屏是不可接受的。
   */
  normalize(): void {
    this.fontSize = ReaderTypography.clampFontSize(
      Math.round(clampNumber(this.fontSize, READER_FONT_SIZE_MIN, READER_FONT_SIZE_MAX)));
    this.lineSpacing = roundTo(ReaderTypography.clampLineSpacing(
      clampNumber(this.lineSpacing, READER_LINE_SPACING_MIN, READER_LINE_SPACING_MAX)), 1);
    this.paragraphSpacing = Math.round(ReaderTypography.clampParagraphSpacing(
      clampNumber(this.paragraphSpacing, READER_PARAGRAPH_SPACING_MIN, READER_PARAGRAPH_SPACING_MAX)));
    this.letterSpacing = normalizeLetterSpacing(this.letterSpacing);
    this.pagePadding = Math.round(ReaderTypography.clampPagePadding(
      clampNumber(this.pagePadding, READER_PAGE_PADDING_MIN, READER_PAGE_PADDING_MAX)));
    this.firstLineIndent = normalizeFirstLineIndent(this.firstLineIndent);
    this.fontId = SETTINGS_FONT_CHOICES[fontIndexOf(this.fontId)].id;
    this.colorSchemeName = ColorSchemes.resolveName(this.colorSchemeName, false);
    this.darkMode = normalizeDarkMode(this.darkMode);
    this.readerThemeMode = normalizeReaderThemeMode(this.readerThemeMode);
    this.pageFlipMode = normalizePageFlipMode(this.pageFlipMode);
    this.chineseConvert = normalizeChineseConvert(this.chineseConvert);
    // alpha = 0 的「自定义背景色」等于没设，退回预设，否则正文会变成一片透明
    if ((this.customBackgroundColor & ARGB_MASK_ALPHA) === 0) {
      this.useCustomBackground = false;
    }
    this.recentBackgroundColors = AppSettings.normalizeRecent(this.recentBackgroundColors);
    this.backgroundImageUri = this.backgroundImageUri.trim();
  }

  toJson(): string {
    return JSON.stringify(this);
  }

  /**
   * 从 JSON 还原；解析失败返回出厂默认（不抛异常）。
   * 逐字段 `typeof` 校验的写法与 core/ReadConfig.fromJson 一致：
   * 旧备份里可能缺字段、也可能把 number 存成字符串。
   */
  static fromJson(text: string): AppSettings {
    const s: AppSettings = new AppSettings();
    if (text.length === 0) {
      return s;
    }
    try {
      const obj = JSON.parse(text) as Record<string, ESObject>;
      if (obj === null || obj === undefined) {
        return s;
      }
      if (typeof obj.fontSize === 'number') {
        s.fontSize = obj.fontSize as number;
      }
      if (typeof obj.lineSpacing === 'number') {
        s.lineSpacing = obj.lineSpacing as number;
      }
      if (typeof obj.paragraphSpacing === 'number') {
        s.paragraphSpacing = obj.paragraphSpacing as number;
      }
      if (typeof obj.letterSpacing === 'number') {
        s.letterSpacing = obj.letterSpacing as number;
      }
      if (typeof obj.pagePadding === 'number') {
        s.pagePadding = obj.pagePadding as number;
      }
      if (typeof obj.firstLineIndent === 'number') {
        s.firstLineIndent = obj.firstLineIndent as number;
      }
      if (typeof obj.fontId === 'string') {
        s.fontId = obj.fontId as string;
      }
      if (typeof obj.colorSchemeName === 'string') {
        s.colorSchemeName = obj.colorSchemeName as string;
      }
      if (typeof obj.darkMode === 'number') {
        s.darkMode = obj.darkMode as number;
      }
      if (typeof obj.readerThemeMode === 'number') {
        s.readerThemeMode = obj.readerThemeMode as number;
      }
      if (typeof obj.useCustomBackground === 'boolean') {
        s.useCustomBackground = obj.useCustomBackground as boolean;
      }
      if (typeof obj.customBackgroundColor === 'number') {
        s.customBackgroundColor = obj.customBackgroundColor as number;
      }
      if (typeof obj.backgroundImageUri === 'string') {
        s.backgroundImageUri = obj.backgroundImageUri as string;
      }
      if (typeof obj.pageFlipMode === 'number') {
        s.pageFlipMode = obj.pageFlipMode as number;
      }
      if (typeof obj.chineseConvert === 'number') {
        s.chineseConvert = obj.chineseConvert as number;
      }
      const recents: ESObject = obj.recentBackgroundColors;
      if (recents !== null && recents !== undefined) {
        const array = recents as number[];
        if (Array.isArray(array)) {
          const collected: number[] = [];
          for (let i = 0; i < array.length; i++) {
            if (typeof array[i] === 'number') {
              collected.push(array[i]);
            }
          }
          s.recentBackgroundColors = collected;
        }
      }
    } catch (e) {
      return new AppSettings();
    }
    return s;
  }

  /** 浅拷贝字段（不含最近使用数组，由调用方决定是否搬） */
  private copyFrom(src: AppSettings): void {
    this.fontSize = src.fontSize;
    this.lineSpacing = src.lineSpacing;
    this.paragraphSpacing = src.paragraphSpacing;
    this.letterSpacing = src.letterSpacing;
    this.pagePadding = src.pagePadding;
    this.firstLineIndent = src.firstLineIndent;
    this.fontId = src.fontId;
    this.colorSchemeName = src.colorSchemeName;
    this.darkMode = src.darkMode;
    this.readerThemeMode = src.readerThemeMode;
    this.useCustomBackground = src.useCustomBackground;
    this.customBackgroundColor = src.customBackgroundColor;
    this.backgroundImageUri = src.backgroundImageUri;
    this.pageFlipMode = src.pageFlipMode;
    this.chineseConvert = src.chineseConvert;
  }

  /** 数组深拷贝（ArkUI 的 @Observed 不观察数组内层，拷贝语义要显式） */
  private static copyColors(src: number[]): number[] {
    const out: number[] = [];
    for (let i = 0; i < src.length; i++) {
      out.push(src[i]);
    }
    return out;
  }

  /** 最近使用色去重（忽略 alpha）+ 截断到上限，新的排前面 */
  static normalizeRecent(src: number[]): number[] {
    const out: number[] = [];
    for (let i = 0; i < src.length; i++) {
      const color: number = src[i];
      if ((color & ARGB_MASK_ALPHA) === 0) {
        continue;
      }
      let duplicated: boolean = false;
      for (let j = 0; j < out.length; j++) {
        if (sameColorIgnoringAlpha(out[j], color)) {
          duplicated = true;
          break;
        }
      }
      if (duplicated) {
        continue;
      }
      out.push(color);
      if (out.length >= SETTINGS_RECENT_BACKGROUND_MAX) {
        break;
      }
    }
    return out;
  }

  /** 把颜色塞到最近使用最前面（已存在则先去掉旧的，再截断） */
  static pushRecent(src: number[], color: number): number[] {
    const merged: number[] = [color];
    for (let i = 0; i < src.length; i++) {
      merged.push(src[i]);
    }
    return AppSettings.normalizeRecent(merged);
  }
}

/* ═══════════════════════ 设置页 ViewModel ═══════════════════════ */

/**
 * 设置页 ViewModel。
 *
 * 用法（页面）：
 *   @State private vm: SettingsViewModel = new SettingsViewModel(store, publisher);
 *   aboutToAppear(): void { this.vm.setSystemDark(systemIsDark); this.vm.load(); }
 *   之后：控件回调 → vm.setXxx(...) → vm.save()；渲染只读 vm 的扁平字段与方法返回值。
 */
@Observed
export class SettingsViewModel {
  /** load() 读到的原始文本（空 = 没存过） */
  private lastLoadedText: string = '';
  /** 上次广播出去的主题指纹（配色名 + 解析后深浅 + 档位），供 applyTheme 幂等判断 */
  private lastThemeFingerprint: string = '';

  /* ── 阅读排版（@Observed 观察的顶层字段，保持扁平） ── */
  /** 正文字号（fp） */
  fontSize: number = READER_FONT_SIZE_DEFAULT;
  /** 行距倍数 */
  lineSpacing: number = READER_LINE_SPACING_DEFAULT;
  /** 段距（vp） */
  paragraphSpacing: number = READER_PARAGRAPH_SPACING_DEFAULT;
  /** 字间距（fp） */
  letterSpacing: number = SETTINGS_LETTER_SPACING_DEFAULT;
  /** 左右页边距（vp） */
  pagePadding: number = READER_PAGE_PADDING_DEFAULT;
  /** 首行缩进（字符数） */
  firstLineIndent: number = SETTINGS_FIRST_LINE_INDENT_DEFAULT;
  /** 字体 id */
  fontId: string = SETTINGS_DEFAULT_FONT_ID;

  /* ── 外观 ── */
  /** 配色预设名 */
  colorSchemeName: string = DEFAULT_COLOR_SCHEME_NAME;
  /** 深浅色档位 */
  darkMode: number = DarkModeSetting.FOLLOW_SYSTEM;
  /** 系统当前是否深色（跟随系统档用；页面在 aboutToAppear / onForeground 时同步） */
  systemDark: boolean = false;
  /** 阅读主题档位 */
  readerThemeMode: number = ReaderThemeMode.FOLLOW_APP;
  /** 是否自定义阅读背景色 */
  useCustomBackground: boolean = false;
  /** 自定义阅读背景色（AARRGGBB） */
  customBackgroundColor: number = 0;
  /** 背景图 URI，空串 = 无 */
  backgroundImageUri: string = '';
  /** 最近使用的背景色（整体替换语义） */
  recentBackgroundColors: number[] = [];

  /* ── 翻页 / 高级 ── */
  /** 翻页方式 */
  pageFlipMode: number = PageFlipMode.COVER;
  /** 繁简转换 */
  chineseConvert: number = CHINESE_CONVERT_NONE;

  /* ── 状态 ── */
  /** 是否已经从 store 读过一次 */
  loaded: boolean = false;
  /** 是否有未落盘的改动 */
  dirty: boolean = false;

  /** 设置读写端口（装配层注入） */
  private store: SettingsStore;
  /** 主题发布端口（默认写 AppStorage） */
  private publisher: ThemePublisher;

  constructor(store?: SettingsStore, publisher?: ThemePublisher) {
    this.store = store !== undefined ? store : new MemorySettingsStore();
    this.publisher = publisher !== undefined ? publisher : new AppStorageThemePublisher();
  }

  /* ═══════════ 持久化：读 / 写 / 重置 ═══════════ */

  /** 从 store 读一次（没有存量就用出厂默认）。同步：设置页首帧就要拿到值 */
  load(): void {
    const text: string = this.store.readString(SETTINGS_STORE_KEY);
    this.lastLoadedText = text;
    const settings: AppSettings = AppSettings.fromJson(text);
    this.loadFromSettings(settings);
    this.loaded = true;
    this.dirty = false;
  }

  /** 从 JSON 文本载入（备份恢复 / 跨设备迁移用） */
  loadFromText(text: string): void {
    const settings: AppSettings = AppSettings.fromJson(text);
    this.loadFromSettings(settings);
    this.loaded = true;
    this.dirty = false;
  }

  /** 落盘：字段 → 快照 → normalize → 回写字段 → store；并触发一次全应用换肤 */
  /**
   * 本次 load() 是否没读到任何已存配置。
   * 调用方据此避免「load 失败 → save 把默认值写回，冲掉用户其余设置」。
   */
  storeIsEmpty(): boolean {
    return this.lastLoadedText.length === 0;
  }

  save(): void {
    const settings: AppSettings = this.snapshot();
    settings.normalize();
    this.applySettingsFields(settings);
    this.store.writeString(SETTINGS_STORE_KEY, settings.toJson());
    this.dirty = false;
    this.applyTheme();
  }

  /** 有改动才落盘（页面 onPageHide / aboutToDisappear 用） */
  saveIfDirty(): void {
    if (this.dirty) {
      this.save();
    }
  }

  /** 恢复出厂默认并落盘 */
  resetToDefaults(): void {
    const settings: AppSettings = AppSettings.defaults();
    settings.normalize();
    this.applySettingsFields(settings);
    this.store.writeString(SETTINGS_STORE_KEY, settings.toJson());
    this.dirty = false;
    this.applyTheme();
  }

  /** 当前字段的快照（深拷贝，改它不影响本对象） */
  snapshot(): AppSettings {
    const settings: AppSettings = new AppSettings();
    settings.fontSize = this.fontSize;
    settings.lineSpacing = this.lineSpacing;
    settings.paragraphSpacing = this.paragraphSpacing;
    settings.letterSpacing = this.letterSpacing;
    settings.pagePadding = this.pagePadding;
    settings.firstLineIndent = this.firstLineIndent;
    settings.fontId = this.fontId;
    settings.colorSchemeName = this.colorSchemeName;
    settings.darkMode = this.darkMode;
    settings.readerThemeMode = this.readerThemeMode;
    settings.useCustomBackground = this.useCustomBackground;
    settings.customBackgroundColor = this.customBackgroundColor;
    settings.backgroundImageUri = this.backgroundImageUri;
    settings.pageFlipMode = this.pageFlipMode;
    settings.chineseConvert = this.chineseConvert;
    settings.recentBackgroundColors = AppSettings.normalizeRecent(this.recentBackgroundColors);
    return settings;
  }

  /** 快照 → 字段（normalize 之后的权威值回写，保证 UI 与存档一致） */
  private loadFromSettings(settings: AppSettings): void {
    settings.normalize();
    this.applySettingsFields(settings);
    this.applyTheme();
  }

  /** 快照 → 字段（不做 normalize，调用方负责） */
  private applySettingsFields(settings: AppSettings): void {
    this.fontSize = settings.fontSize;
    this.lineSpacing = settings.lineSpacing;
    this.paragraphSpacing = settings.paragraphSpacing;
    this.letterSpacing = settings.letterSpacing;
    this.pagePadding = settings.pagePadding;
    this.firstLineIndent = settings.firstLineIndent;
    this.fontId = settings.fontId;
    this.colorSchemeName = settings.colorSchemeName;
    this.darkMode = settings.darkMode;
    this.readerThemeMode = settings.readerThemeMode;
    this.useCustomBackground = settings.useCustomBackground;
    this.customBackgroundColor = settings.customBackgroundColor;
    this.backgroundImageUri = settings.backgroundImageUri;
    this.pageFlipMode = settings.pageFlipMode;
    this.chineseConvert = settings.chineseConvert;
    this.recentBackgroundColors = settings.recentBackgroundColors;
  }

  /** 标记有未落盘改动 */
  private markDirty(): void {
    this.dirty = true;
  }

  /* ═══════════ 阅读排版 setter（全部 clamp，越界不抛异常） ═══════════ */

  /** 设置字号（fp，夹到 [12, 40] 并取整） */
  setFontSize(size: number): void {
    const next: number = ReaderTypography.clampFontSize(
      Math.round(clampNumber(size, READER_FONT_SIZE_MIN, READER_FONT_SIZE_MAX)));
    if (next === this.fontSize) {
      return;
    }
    this.fontSize = next;
    this.markDirty();
  }

  /** 字号 ± 步进（阅读菜单 A- / A+，步长 2fp） */
  stepFontSize(delta: number): void {
    if (delta === 0) {
      return;
    }
    this.setFontSize(this.fontSize + delta * SETTINGS_FONT_SIZE_STEP);
  }

  /** 设置行距倍数（夹到 [1.0, 3.0]，保留 1 位小数） */
  setLineSpacing(spacing: number): void {
    const next: number = roundTo(ReaderTypography.clampLineSpacing(
      clampNumber(spacing, READER_LINE_SPACING_MIN, READER_LINE_SPACING_MAX)), 1);
    if (next === this.lineSpacing) {
      return;
    }
    this.lineSpacing = next;
    this.markDirty();
  }

  /** 设置段距（vp，夹到 [0, 32]） */
  setParagraphSpacing(spacing: number): void {
    const next: number = Math.round(ReaderTypography.clampParagraphSpacing(
      clampNumber(spacing, READER_PARAGRAPH_SPACING_MIN, READER_PARAGRAPH_SPACING_MAX)));
    if (next === this.paragraphSpacing) {
      return;
    }
    this.paragraphSpacing = next;
    this.markDirty();
  }

  /** 设置字间距（fp，夹到 [-2, 8]，保留 1 位小数） */
  setLetterSpacing(spacing: number): void {
    const next: number = normalizeLetterSpacing(spacing);
    if (next === this.letterSpacing) {
      return;
    }
    this.letterSpacing = next;
    this.markDirty();
  }

  /** 设置左右页边距（vp，夹到 [8, 64]） */
  setPagePadding(padding: number): void {
    const next: number = Math.round(ReaderTypography.clampPagePadding(
      clampNumber(padding, READER_PAGE_PADDING_MIN, READER_PAGE_PADDING_MAX)));
    if (next === this.pagePadding) {
      return;
    }
    this.pagePadding = next;
    this.markDirty();
  }

  /** 设置首行缩进（字符数，夹到 [0, 4]） */
  setFirstLineIndent(chars: number): void {
    const next: number = normalizeFirstLineIndent(chars);
    if (next === this.firstLineIndent) {
      return;
    }
    this.firstLineIndent = next;
    this.markDirty();
  }

  /** 按 id 选字体（未知 id 回落到系统默认） */
  setFontId(id: string): void {
    const next: string = SETTINGS_FONT_CHOICES[fontIndexOf(id)].id;
    if (next === this.fontId) {
      return;
    }
    this.fontId = next;
    this.markDirty();
  }

  /** 按下标选字体（配合 ForEach 渲染的字体条） */
  setFontAt(index: number): void {
    this.setFontId(fontIdAt(index));
  }

  /* ═══════════ 主题 ═══════════ */

  /** 当前生效的深浅色：强制档直接用，跟随系统档读 systemDark */
  isDark(): boolean {
    if (this.darkMode === DarkModeSetting.DARK) {
      return true;
    }
    if (this.darkMode === DarkModeSetting.LIGHT) {
      return false;
    }
    return this.systemDark;
  }

  /** 当前生效的色板（已按深浅色 + 预设解析，含 AMOLED 语义的透明化处理） */
  currentScheme(): Md3ColorScheme {
    return ColorSchemes.resolve(this.isDark(), this.colorSchemeName, false, false);
  }

  /** 切配色预设（未知名回落到默认 GR，大小写不敏感） */
  setColorScheme(name: string): void {
    const next: string = ColorSchemes.resolveName(name, false);
    if (next !== this.colorSchemeName) {
      this.colorSchemeName = next;
      this.markDirty();
    }
    this.applyTheme();
  }

  /** 按下标切配色预设（配合 10 个色块） */
  setColorSchemeAt(index: number): void {
    const presets: ColorSchemePreset[] = ColorSchemes.presets();
    const i: number = Math.round(clampNumber(index, 0, presets.length - 1));
    this.setColorScheme(presets[i].name);
  }

  /** 切深浅色档位 */
  setDarkMode(mode: number): void {
    const next: number = normalizeDarkMode(mode);
    if (next !== this.darkMode) {
      this.darkMode = next;
      this.markDirty();
    }
    this.applyTheme();
  }

  /** 按下标切深浅色（分段控件回调用） */
  setDarkModeAt(index: number): void {
    this.setDarkMode(index);
  }

  /** 同步系统深浅色（跟随系统档时立即换肤） */
  setSystemDark(dark: boolean): void {
    if (this.systemDark === dark) {
      return;
    }
    this.systemDark = dark;
    if (this.darkMode === DarkModeSetting.FOLLOW_SYSTEM) {
      this.applyTheme();
    }
  }

  /**
   * 解析后的色板推给全应用（写 AppStorage 的 appColorScheme）。
   *
   * **幂等**：指纹没变就直接返回。原因——
   *   `publish` 每次 setOrCreate 一个**新的** Md3ColorScheme 对象，对象引用变了，
   *   全应用每个 `@StorageLink('appColorScheme')` 的页面/组件都会当「值变了」重建一遍
   *   （40+ 个页面）。而「切配色」这条路径上 applyTheme 会被调两次：
   *   `setColorSchemeAt` → `setColorScheme` 里一次，`save()` 末尾又一次，
   *   于是点一个色块 = 全应用重绘两轮，这就是主题页「切一下卡一下」的主因。
   *   指纹相同说明这套色板已经在 AppStorage 里，再广播纯属白重绘。
   */
  applyTheme(): void {
    const dark: boolean = this.isDark();
    // currentScheme() 只由 name + 解析后的深浅色决定（amoled / forceOpaque 在这里都写死 false），
    // 所以这两项 + 档位足以唯一标识一次广播。
    const fingerprint: string = `${this.colorSchemeName}|${dark}|${this.darkMode}`;
    if (fingerprint === this.lastThemeFingerprint) {
      return;
    }
    this.lastThemeFingerprint = fingerprint;
    const scheme: Md3ColorScheme = this.currentScheme();
    this.publisher.publish(scheme, this.colorSchemeName, dark);
    // 档位也广播：窗口层（theme/SystemChrome）据此设窗口色模式，
    // 否则「强制深色 + 系统浅色」时顶栏材质/系统条仍按浅色走，与底部深色条不搭。
    AppStorage.setOrCreate<number>(APP_DARK_MODE_SETTING_KEY, this.darkMode);
  }

  /* ═══════════ 阅读背景 ═══════════ */

  /** 阅读主题档位（枚举形态） */
  readerThemeModeValue(): ReaderThemeMode {
    return ReaderTheme.fromValue(this.readerThemeMode);
  }

  /** 切阅读主题档位；选预设档时自动关掉自定义背景色（预设即配色方案） */
  setReaderThemeMode(mode: number): void {
    const next: number = normalizeReaderThemeMode(mode);
    let changed: boolean = false;
    if (next !== this.readerThemeMode) {
      this.readerThemeMode = next;
      changed = true;
    }
    if (next !== ReaderThemeMode.FOLLOW_APP && this.useCustomBackground) {
      this.useCustomBackground = false;
      changed = true;
    }
    if (changed) {
      this.markDirty();
    }
  }

  /**
   * 阅读背景预设色板（全部来自 theme 层 token，不新增任何色值字面量）：
   *   0 跟随主题（surface）· 1 既白 · 2 黄栌 · 3 青苔 · 4 月黑 · 5 纯黑
   */
  backgroundPalette(): number[] {
    const scheme: Md3ColorScheme = this.currentScheme();
    return [
      scheme.surface,
      ReaderTheme.PAPER.background,
      ReaderTheme.PARCHMENT.background,
      ReaderTheme.EYE_CARE.background,
      ReaderTheme.NIGHT.background,
      ReaderTheme.PURE_BLACK.background,
    ];
  }

  /** 预设色对应的档位（用于把选中的背景色反推成 readerThemeMode；不在表里返回 -1） */
  backgroundPresetIndexOf(color: number): number {
    const palette: number[] = this.backgroundPalette();
    for (let i = 0; i < palette.length; i++) {
      if (sameColorIgnoringAlpha(palette[i], color)) {
        return i;
      }
    }
    return -1;
  }

  /** 选预设背景（0 = 跟随主题，1..5 = ReaderThemeMode 同名档） */
  selectBackgroundAt(index: number): void {
    const i: number = Math.round(clampNumber(index, 0, SETTINGS_BACKGROUND_LABELS.length - 1));
    this.useCustomBackground = false;
    this.readerThemeMode = i === 0 ? ReaderThemeMode.FOLLOW_APP : i;
    this.markDirty();
  }

  /** 拾取自定义背景色（走 ColorPicker）；同时记进最近使用 */
  pickCustomBackground(color: number): void {
    const normalized: number = color >>> 0;
    if ((normalized & ARGB_MASK_ALPHA) === 0) {
      // 完全透明的「颜色」不是可选背景，直接忽略，别把正文弄没
      return;
    }
    this.customBackgroundColor = normalized;
    this.useCustomBackground = true;
    this.recentBackgroundColors = AppSettings.pushRecent(this.recentBackgroundColors, normalized);
    this.markDirty();
  }

  /** 清掉自定义背景色，退回主题预设 */
  clearCustomBackground(): void {
    if (!this.useCustomBackground && this.customBackgroundColor === 0) {
      return;
    }
    this.useCustomBackground = false;
    this.customBackgroundColor = 0;
    this.markDirty();
  }

  /** 是否已有自定义背景色可用 */
  hasCustomBackground(): boolean {
    return this.useCustomBackground && (this.customBackgroundColor & ARGB_MASK_ALPHA) !== 0;
  }

  /** 设置背景图（相册选的 URI）；空串等同于清除 */
  setBackgroundImage(uri: string): void {
    const next: string = uri.trim();
    if (next === this.backgroundImageUri) {
      return;
    }
    this.backgroundImageUri = next;
    this.markDirty();
  }

  /** 清除背景图 */
  clearBackgroundImage(): void {
    if (this.backgroundImageUri.length === 0) {
      return;
    }
    this.backgroundImageUri = '';
    this.markDirty();
  }

  /** 是否有背景图 */
  hasBackgroundImage(): boolean {
    return this.backgroundImageUri.length > 0;
  }

  /* ═══════════ 翻页 ═══════════ */

  /** 翻页方式 → legado 存储值（PAGE_ANIM_*） */
  pageAnimValue(): number {
    switch (this.pageFlipMode) {
      case PageFlipMode.SLIDE:
        return PAGE_ANIM_SLIDE;
      case PageFlipMode.NONE:
        return PAGE_ANIM_NONE;
      case PageFlipMode.SCROLL:
        return PAGE_ANIM_SCROLL;
      case PageFlipMode.PARALLAX:
        return PAGE_ANIM_PARALLAX;
      case PageFlipMode.FADE:
        return PAGE_ANIM_FADE;
      case PageFlipMode.SIMULATION:
        return PAGE_ANIM_SIMULATION;
      case PageFlipMode.SIMULATION2:
        return PAGE_ANIM_SIMULATION2;
      case PageFlipMode.IOS_CURL:
        return PAGE_ANIM_IOS_CURL;
      case PageFlipMode.GOOGLE_CURL:
        return PAGE_ANIM_GOOGLE_CURL;
      default:
        return PAGE_ANIM_COVER;
    }
  }

  /** legado 存储值 → 翻页方式（未知值回落到覆盖） */
  static pageFlipFromPageAnim(pageAnim: number): PageFlipMode {
    switch (pageAnim) {
      case PAGE_ANIM_SLIDE:
        return PageFlipMode.SLIDE;
      case PAGE_ANIM_NONE:
        // 设置页已不再提供「无动画」档，历史配置统一落到滚动（观感最接近无翻页动画）
        return PageFlipMode.SCROLL;
      case PAGE_ANIM_SCROLL:
        return PageFlipMode.SCROLL;
      case PAGE_ANIM_PARALLAX:
        return PageFlipMode.PARALLAX;
      case PAGE_ANIM_FADE:
        return PageFlipMode.FADE;
      case PAGE_ANIM_SIMULATION:
        return PageFlipMode.SIMULATION;
      case PAGE_ANIM_SIMULATION2:
        return PageFlipMode.SIMULATION2;
      case PAGE_ANIM_IOS_CURL:
        return PageFlipMode.IOS_CURL;
      case PAGE_ANIM_GOOGLE_CURL:
        return PageFlipMode.GOOGLE_CURL;
      default:
        return PageFlipMode.COVER;
    }
  }

  /** 切翻页方式 */
  setPageFlipMode(mode: number): void {
    const next: number = normalizePageFlipMode(mode);
    if (next === this.pageFlipMode) {
      return;
    }
    this.pageFlipMode = next;
    this.markDirty();
  }

  /** 按下标切翻页方式（分段控件回调用） */
  /** 按**选项下标**切翻页方式（Select 回调用；下标经 PAGE_FLIP_MODES 转成枚举值） */
  setPageFlipAt(index: number): void {
    const at: number = Math.round(index);
    if (at < 0 || at >= PAGE_FLIP_MODES.length) {
      this.setPageFlipMode(PageFlipMode.COVER);
      return;
    }
    this.setPageFlipMode(PAGE_FLIP_MODES[at]);
  }

  /**
   * 把全局翻页方式写进某本书的 ReadConfig（单本覆盖仍以书里存的为准）。
   * 入参不被修改：先按 JSON 深拷贝一份再改（ReadConfig.fromJson 的既有口径）。
   */
  applyToReadConfig(config: ReadConfig): ReadConfig {
    const next: ReadConfig = ReadConfig.fromJson(config.toJson());
    next.pageAnim = this.pageAnimValue();
    return next;
  }

  /* ═══════════ 繁简转换 ═══════════ */

  /** 切繁简档位 */
  setChineseConvert(type: number): void {
    const next: number = normalizeChineseConvert(type);
    if (next === this.chineseConvert) {
      return;
    }
    this.chineseConvert = next;
    this.markDirty();
  }

  /** 按下标切繁简档位（分段控件回调用） */
  setChineseConvertAt(index: number): void {
    this.setChineseConvert(index);
  }

  /** 按当前档位转换文本（不转换 / 繁转简 / 简转繁） */
  convertText(text: string): string {
    if (text.length === 0) {
      return text;
    }
    if (this.chineseConvert === CHINESE_CONVERT_T2S) {
      return chineseToSimplified(text);
    }
    if (this.chineseConvert === CHINESE_CONVERT_S2T) {
      return chineseToTraditional(text);
    }
    return text;
  }

  /* ═══════════ 预览数据（页面底部实时预览区用） ═══════════ */

  /** 预览标题（已按繁简设置转换） */
  previewTitle(): string {
    return this.convertText(SETTINGS_PREVIEW_TITLE);
  }

  /**
   * 预览正文段落（已按繁简设置转换 + 已加首行缩进）。
   * 与阅读页一致：ArkUI 的 Text 没有 text-indent，段首缩进只能拼全角空格。
   */
  previewParagraphs(): string[] {
    const out: string[] = [];
    for (let i = 0; i < SETTINGS_PREVIEW_PARAGRAPHS.length; i++) {
      out.push(this.previewParagraphAt(i));
    }
    return out;
  }

  /**
   * 第 index 段预览文本（已按繁简转换 + 已加段首缩进）；越界返回空串。
   * 页面逐段用固定下标取值而不是 ForEach：ArkUI 的 ForEach 在键值不变时不会重建子项，
   * 而预览区恰恰要求「每次设置变化都重画」，固定下标最稳。
   */
  previewParagraphAt(index: number): string {
    if (index < 0 || index >= SETTINGS_PREVIEW_PARAGRAPHS.length) {
      return '';
    }
    return this.indentPrefix() + this.convertText(SETTINGS_PREVIEW_PARAGRAPHS[index]);
  }

  /** 预览段落数（页面据此决定渲染几段） */
  previewParagraphCount(): number {
    return SETTINGS_PREVIEW_PARAGRAPHS.length;
  }

  /** 预览正文原文（不带缩进、不做繁简转换；断言与「复制」功能用） */
  previewPlainText(): string {
    const parts: string[] = [];
    for (let i = 0; i < SETTINGS_PREVIEW_PARAGRAPHS.length; i++) {
      parts.push(SETTINGS_PREVIEW_PARAGRAPHS[i]);
    }
    return parts.join('\n');
  }

  /** 段首缩进前缀（全角空格 × firstLineIndent） */
  indentPrefix(): string {
    let out: string = '';
    for (let i = 0; i < this.firstLineIndent; i++) {
      out += SETTINGS_INDENT_CHAR;
    }
    return out;
  }

  /** 当前设置对应的排版参数（预览区直接吃这些值） */
  typography(): ReaderTypography {
    const t: ReaderTypography = new ReaderTypography();
    t.fontSize = this.fontSize;
    t.lineSpacing = this.lineSpacing;
    t.paragraphSpacing = this.paragraphSpacing;
    t.letterSpacing = this.letterSpacing;
    t.pagePadding = this.pagePadding;
    t.firstLineIndent = this.firstLineIndent;
    // 标题与页脚字号跟随正文字号等比缩放（阅读页同一口径：标题 1.3×，页脚 0.6× 且不小于 10fp）
    t.titleFontSize = Math.round(this.fontSize * 1.3);
    const footer: number = Math.round(this.fontSize * 0.6);
    t.footerFontSize = footer < 10 ? 10 : footer;
    return t;
  }

  /** 预览行高（fp）= 字号 × 行距倍数 */
  previewLineHeight(): number {
    return this.typography().lineHeight();
  }

  /** 预览段首缩进宽度（fp）= 缩进字符数 × 字号 */
  previewIndentWidth(): number {
    return this.typography().indentWidth();
  }

  /** 预览字体家族（空串 = 系统默认） */
  previewFontFamily(): string {
    return fontFamilyOf(this.fontId);
  }

  /**
   * 预览配色：以阅读主题档位为底，自定义背景色时覆盖底色并**按对比度**重算文字色，
   * 避免用户选了浅色背景仍配浅色字导致「预览一片白」。
   */
  previewPalette(): ReaderPalette {
    const scheme: Md3ColorScheme = this.currentScheme();
    const base: ReaderPalette = ReaderTheme.palette(this.readerThemeModeValue(), scheme);
    if (!this.useCustomBackground) {
      return base;
    }
    const palette: ReaderPalette = base.copy();
    const text: number = this.contrastTextOn(this.customBackgroundColor);
    palette.background = this.customBackgroundColor;
    palette.text = text;
    palette.titleText = text;
    palette.panelBackground = this.customBackgroundColor;
    palette.panelForeground = text;
    palette.secondaryText = Md3ColorScheme.withAlpha(text, 0.7);
    palette.divider = Md3ColorScheme.withAlpha(text, 0.16);
    palette.isDark = colorLuminance(this.customBackgroundColor) < 0.5;
    return palette;
  }

  /** 预览区底色（自定义背景优先，否则取阅读主题档位的底色） */
  resolvedBackgroundColor(): number {
    return this.previewPalette().background;
  }

  /** 预览区正文色 */
  resolvedTextColor(): number {
    return this.previewPalette().text;
  }

  /**
   * 在给定底色上挑一个可读的前景色：从当前色板的 onSurface / inverseOnSurface 里选
   * 亮度方向匹配的那个（两个都是 token，不引入新色值）。
   */
  contrastTextOn(background: number): number {
    const scheme: Md3ColorScheme = this.currentScheme();
    const backgroundIsDark: boolean = colorLuminance(background) < 0.5;
    const onSurfaceLum: number = colorLuminance(scheme.onSurface);
    if (backgroundIsDark) {
      return onSurfaceLum > 0.5 ? scheme.onSurface : scheme.inverseOnSurface;
    }
    return onSurfaceLum < 0.5 ? scheme.onSurface : scheme.inverseOnSurface;
  }

  /* ═══════════ 文案 / 下标（页面零计算，只取值） ═══════════ */

  /** 全部配色预设名（10 套） */
  colorSchemeNames(): string[] {
    return ColorSchemes.names();
  }

  /** 全部配色预设展示名（与 colorSchemeNames() 同序） */
  colorSchemeLabels(): string[] {
    const presets: ColorSchemePreset[] = ColorSchemes.presets();
    const out: string[] = [];
    for (let i = 0; i < presets.length; i++) {
      out.push(presets[i].displayName);
    }
    return out;
  }

  /** 第 i 套预设的主色（页面画色块用，取自 theme 层） */
  presetSwatchColor(index: number): number {
    const presets: ColorSchemePreset[] = ColorSchemes.presets();
    const i: number = Math.round(clampNumber(index, 0, presets.length - 1));
    return presets[i].light.primary;
  }

  /** 第 i 套预设的键名（点击回传用） */
  presetNameAt(index: number): string {
    const presets: ColorSchemePreset[] = ColorSchemes.presets();
    const i: number = Math.round(clampNumber(index, 0, presets.length - 1));
    return presets[i].name;
  }

  /** 预设套数（10） */
  presetCount(): number {
    return ColorSchemes.presets().length;
  }

  /**
   * 配色预设的展示色板（给 ColorPicker 用）：默认取各套亮色方案的 primary，
   * 但遇到与前面重复的颜色就依次退化到 outline / secondaryContainer / tertiaryContainer，
   * 保证 10 个色块两两不同。
   *
   * 为什么必须去重：Elink 与 Transparent 的 primary 都是纯黑 0xFF000000，
   * 而 ColorPicker 判选中态用的是「忽略 alpha 的相等」（阅读背景常带 alpha），
   * 不去重会出现「点 Transparent 结果 Elink 也一起打勾」。
   */
  schemeSwatchPalette(): number[] {
    const presets: ColorSchemePreset[] = ColorSchemes.presets();
    const out: number[] = [];
    for (let i = 0; i < presets.length; i++) {
      out.push(SettingsViewModel.uniqueSwatch(presets[i], out));
    }
    return out;
  }

  /** 当前配色的展示色（ColorPicker 的选中值） */
  currentSchemeSwatchColor(): number {
    const palette: number[] = this.schemeSwatchPalette();
    return palette[this.colorSchemeIndex()];
  }

  /** 从一个预设里挑一个「尚未用过」的代表色 */
  private static uniqueSwatch(preset: ColorSchemePreset, used: number[]): number {
    const candidates: number[] = [
      preset.light.primary,
      preset.light.outline,
      preset.light.secondaryContainer,
      preset.light.tertiaryContainer,
    ];
    for (let c = 0; c < candidates.length; c++) {
      const candidate: number = candidates[c];
      let duplicated: boolean = false;
      for (let u = 0; u < used.length; u++) {
        if (sameColorIgnoringAlpha(used[u], candidate)) {
          duplicated = true;
          break;
        }
      }
      if (!duplicated) {
        return candidate;
      }
    }
    return preset.light.primary;
  }

  /** 当前配色是否就是第 i 套 */
  isCurrentSchemeAt(index: number): boolean {
    return this.presetNameAt(index) === this.colorSchemeName;
  }

  /** 当前配色展示名 */
  colorSchemeDisplayName(): string {
    return ColorSchemes.displayName(this.colorSchemeName);
  }

  /** 当前配色下标（不在表里返回 0） */
  colorSchemeIndex(): number {
    const names: string[] = ColorSchemes.names();
    for (let i = 0; i < names.length; i++) {
      if (names[i] === this.colorSchemeName) {
        return i;
      }
    }
    return 0;
  }

  /** 深浅色档位下标（分段控件用） */
  darkModeIndex(): number {
    return normalizeDarkMode(this.darkMode);
  }

  /** 深浅色档位文案 */
  darkModeLabel(): string {
    return DARK_MODE_LABELS[this.darkModeIndex()];
  }

  /** 翻页方式下标 */
  /**
   * 当前翻页方式的**枚举值**（写 AppStorage('readerPageFlipMode') 与 preferences 用）。
   *
   * 注意别和下面那个下标混：ReaderPage 是直接拿这个值跟 PageFlipMode.* 比较的
   * （判断淡入/滚动/卷曲分支），这里必须给枚举值，给下标会让第 6 项起全部错位。
   */
  pageFlipIndex(): number {
    return normalizePageFlipMode(this.pageFlipMode);
  }

  /** 当前翻页方式在**选项表里的下标**（只给 Select 的 selected 用） */
  pageFlipOptionIndex(): number {
    const mode: number = normalizePageFlipMode(this.pageFlipMode);
    const at: number = PAGE_FLIP_MODES.indexOf(mode);
    return at >= 0 ? at : 0;
  }

  /** 翻页方式文案 */
  pageFlipLabel(): string {
    const idx: number = this.pageFlipOptionIndex();
    if (idx < 0 || idx >= PAGE_FLIP_LABELS.length) {
      return PAGE_FLIP_LABELS[0];
    }
    return PAGE_FLIP_LABELS[idx];
  }

  /** 繁简档位下标 */
  chineseConvertIndex(): number {
    return normalizeChineseConvert(this.chineseConvert);
  }

  /** 繁简档位文案 */
  chineseConvertLabel(): string {
    return SETTINGS_CHINESE_CONVERT_LABELS[this.chineseConvertIndex()];
  }

  /** 阅读主题档位文案 */
  readerThemeLabel(): string {
    return ReaderTheme.displayName(this.readerThemeModeValue());
  }

  /** 字体下标 */
  fontIndex(): number {
    return fontIndexOf(this.fontId);
  }

  /** 字体展示名 */
  fontLabel(): string {
    return fontLabelOf(this.fontId);
  }

  /** 字号文案，如「20 fp」 */
  fontSizeText(): string {
    return `${this.fontSize} fp`;
  }

  /** 行距文案，如「1.5 倍」 */
  lineSpacingText(): string {
    return `${roundTo(this.lineSpacing, 1)} 倍`;
  }

  /** 段距文案，如「8 vp」 */
  paragraphSpacingText(): string {
    return `${this.paragraphSpacing} vp`;
  }

  /** 字间距文案，如「0 fp」 */
  letterSpacingText(): string {
    return `${roundTo(this.letterSpacing, 1)} fp`;
  }

  /** 页边距文案，如「20 vp」 */
  pagePaddingText(): string {
    return `${this.pagePadding} vp`;
  }

  /** 首行缩进文案，如「2 字」 */
  firstLineIndentText(): string {
    return `缩进 ${this.firstLineIndent} 字`;
  }

  /** 当前阅读背景文案（自定义色优先，其次预设名） */
  backgroundLabel(): string {
    if (this.hasCustomBackground()) {
      return `自定义 ${Md3ColorScheme.toRgbHex(this.customBackgroundColor)}`;
    }
    const index: number = this.readerThemeMode;
    if (index >= 0 && index < SETTINGS_BACKGROUND_LABELS.length) {
      return SETTINGS_BACKGROUND_LABELS[index];
    }
    return SETTINGS_BACKGROUND_LABELS[0];
  }

  /** 背景图文案 */
  backgroundImageLabel(): string {
    if (!this.hasBackgroundImage()) {
      return '未设置';
    }
    const slash: number = this.backgroundImageUri.lastIndexOf('/');
    if (slash < 0 || slash === this.backgroundImageUri.length - 1) {
      return this.backgroundImageUri;
    }
    return this.backgroundImageUri.substring(slash + 1);
  }

  /** 深浅色文案（含系统态），如「跟随系统（当前深色）」 */
  darkModeDetailText(): string {
    if (this.darkMode === DarkModeSetting.FOLLOW_SYSTEM) {
      return this.systemDark ? '跟随系统 · 当前深色' : '跟随系统 · 当前浅色';
    }
    return this.darkModeLabel();
  }

  /** 预览参数一句话摘要（预览区底部小字） */
  previewMetricsText(): string {
    const parts: string[] = [
      this.fontSizeText(),
      this.lineSpacingText(),
      this.paragraphSpacingText(),
      this.pagePaddingText(),
      this.firstLineIndentText(),
      this.fontLabel(),
    ];
    return parts.join(' · ');
  }

  /** 保存状态文案 */
  saveStateText(): string {
    if (!this.loaded) {
      return '未加载';
    }
    return this.dirty ? '有未保存的改动' : '已保存';
  }
}
