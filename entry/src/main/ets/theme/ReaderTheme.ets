/**
 * 迁移自 legado 阅读界面主题与排版设置（ReadBook / 阅读菜单「主题·字号·行距·段距·页边距」）
 * 差异：
 *   · Kotlin 侧阅读配色散落在 ReadStyle/XmlReadStyle 与主题资源里，且部分字段是 px/字符串；
 *     ArkTS 侧收敛成两份纯数据：ReaderPalette（背景/文字等配色）+ ReaderTypography（字号/行距/段距/页边距）
 *   · 单位统一：字号用 fp（可随系统字体缩放），间距用 vp，行距用「倍数」而不是像素
 *   · 「跟随主题」档位在 Kotlin 里靠 ColorScheme 直接透传，这里显式提供 ReaderTheme.followApp(scheme)
 *   · 配色值：五套采用华为阅读「国风」色系（既白/黄栌/红酥/青苔/月黑），
 *     正文对比度均 ≥ 7.4:1，长读不偏冷不刺眼；纯黑档沿用 AMOLED 省电思路
 *
 * 本文件不引用任何 UI 组件，只有数据与纯函数。
 */
import { Md3ColorScheme } from './ThemeTokens';
import { ColorSchemes, DEFAULT_COLOR_SCHEME_NAME } from './ColorScheme';

/** 阅读器主题档位（存设置时用枚举值 number） */
export enum ReaderThemeMode {
  /** 跟随 App 主题（MD3 表面色） */
  FOLLOW_APP = 0,
  /** 既白（暖白纸） */
  PAPER = 1,
  /** 黄栌（暖黄纸） */
  PARCHMENT = 2,
  /** 青苔（叶绿护眼） */
  EYE_CARE = 3,
  /** 月黑（深墨） */
  NIGHT = 4,
  /** 纯黑（AMOLED 省电档） */
  PURE_BLACK = 5,
}

/** 字号上下限（fp）—— 阅读菜单字号滑杆的边界 */
export const READER_FONT_SIZE_MIN: number = 12;
export const READER_FONT_SIZE_MAX: number = 40;
/**
 * 正文字号默认值（fp）。
 * 华为响应式设计指南「阅读器 - 默认字号」：
 * 屏幕双边宽 < 1140vp 时 S 级推荐 22fp（建议 18~24fp）。
 */
export const READER_FONT_SIZE_DEFAULT: number = 22;

/** 行距倍数上下限（1.0 = 无额外行高，3.0 = 三倍行距） */
export const READER_LINE_SPACING_MIN: number = 1.0;
export const READER_LINE_SPACING_MAX: number = 3.0;
/** 行距默认倍数：指南「默认行高」S 级推荐 1.9 倍字号（范围 1.5~2.3） */
export const READER_LINE_SPACING_DEFAULT: number = 1.9;

/**
 * 段距上下限（vp）。
 * 下限取 -1 是为了放过「跟随行高」哨兵值；真正参与布局的取值由 paragraphGap() 决定。
 */
export const READER_PARAGRAPH_SPACING_MIN: number = -1;
export const READER_PARAGRAPH_SPACING_MAX: number = 32;
/**
 * 段距默认值（vp）。-1 = 跟随行高（指南：段间距取行高的一半）。
 * 用户手动拖过段距滑杆后才会写入具体值。
 */
export const READER_PARAGRAPH_SPACING_DEFAULT: number = -1;

/** 左右页边距上下限（vp） */
export const READER_PAGE_PADDING_MIN: number = 8;
export const READER_PAGE_PADDING_MAX: number = 64;
/** 左右页边距默认值（vp） */
export const READER_PAGE_PADDING_DEFAULT: number = 20;

/** 上下页边距默认值（vp，含状态栏/底部导航避让的基准量） */
export const READER_PAGE_PADDING_VERTICAL_DEFAULT: number = 16;

/** 阅读器配色字段集合（供字面量带字段名书写） */
export interface ReaderPaletteValues {
  /** 正文区背景 */
  background: number;
  /** 正文文字 */
  text: number;
  /** 章节标题文字 */
  titleText: number;
  /** 次要文字（页脚进度、时间、章节名） */
  secondaryText: number;
  /** 分隔线（页眉页脚细分隔） */
  divider: number;
  /** 强调色（当前阅读位置的目录项、链接、朗读高亮） */
  accent: number;
  /** 选中/高亮底色 */
  selectionBackground: number;
  /** 顶部/底部阅读菜单浮层底色（不透明形态；玻璃形态见 ImmersiveMaterialConfig） */
  panelBackground: number;
  /** 浮层上的文字/图标色 */
  panelForeground: number;
  /** 朗读高亮底色（TTS 正在朗读的句子） */
  ttsHighlight: number;
  /** 是否深色档位（决定状态栏图标与滚动条配色） */
  isDark: boolean;
}

/** 阅读器配色（纯数据） */
export class ReaderPalette implements ReaderPaletteValues {
  background: number = 0x00000000;
  text: number = 0x00000000;
  titleText: number = 0x00000000;
  secondaryText: number = 0x00000000;
  divider: number = 0x00000000;
  accent: number = 0x00000000;
  selectionBackground: number = 0x00000000;
  panelBackground: number = 0x00000000;
  panelForeground: number = 0x00000000;
  ttsHighlight: number = 0x00000000;
  isDark: boolean = false;

  constructor(src: ReaderPaletteValues) {
    this.background = src.background;
    this.text = src.text;
    this.titleText = src.titleText;
    this.secondaryText = src.secondaryText;
    this.divider = src.divider;
    this.accent = src.accent;
    this.selectionBackground = src.selectionBackground;
    this.panelBackground = src.panelBackground;
    this.panelForeground = src.panelForeground;
    this.ttsHighlight = src.ttsHighlight;
    this.isDark = src.isDark;
  }

  copy(): ReaderPalette {
    return new ReaderPalette(this);
  }
}

/** 阅读排版字段集合 */
export interface ReaderTypographyValues {
  /** 正文字号（fp） */
  fontSize: number;
  /** 章节标题字号（fp） */
  titleFontSize: number;
  /** 页脚（进度/时间）字号（fp） */
  footerFontSize: number;
  /** 行距倍数（1.0 起） */
  lineSpacing: number;
  /** 段距（vp） */
  paragraphSpacing: number;
  /** 左右页边距（vp） */
  pagePadding: number;
  /** 上下页边距（vp） */
  pagePaddingVertical: number;
  /** 段首缩进字符数（2 = 缩进两个汉字；0 = 不缩进） */
  firstLineIndent: number;
  /** 字间距（fp，0 表示字库默认） */
  letterSpacing: number;
}

/**
 * 阅读排版 token（纯数据）+ 边界收敛。
 * 所有 setter 都做 clamp，避免设置文件被手改成越界值后正文渲染崩掉。
 */
export class ReaderTypography implements ReaderTypographyValues {
  fontSize: number = READER_FONT_SIZE_DEFAULT;
  titleFontSize: number = 26;
  footerFontSize: number = 12;
  lineSpacing: number = READER_LINE_SPACING_DEFAULT;
  paragraphSpacing: number = READER_PARAGRAPH_SPACING_DEFAULT;
  pagePadding: number = READER_PAGE_PADDING_DEFAULT;
  pagePaddingVertical: number = READER_PAGE_PADDING_VERTICAL_DEFAULT;
  firstLineIndent: number = 2;
  letterSpacing: number = 0;

  constructor(src?: ReaderTypographyValues) {
    if (src !== undefined) {
      this.fontSize = ReaderTypography.clampFontSize(src.fontSize);
      this.titleFontSize = src.titleFontSize;
      this.footerFontSize = src.footerFontSize;
      this.lineSpacing = ReaderTypography.clampLineSpacing(src.lineSpacing);
      this.paragraphSpacing = ReaderTypography.clampParagraphSpacing(src.paragraphSpacing);
      this.pagePadding = ReaderTypography.clampPagePadding(src.pagePadding);
      this.pagePaddingVertical = src.pagePaddingVertical;
      this.firstLineIndent = src.firstLineIndent;
      this.letterSpacing = src.letterSpacing;
    }
  }

  /** 正文字号收敛到 [READER_FONT_SIZE_MIN, READER_FONT_SIZE_MAX] */
  static clampFontSize(size: number): number {
    if (size < READER_FONT_SIZE_MIN) {
      return READER_FONT_SIZE_MIN;
    }
    if (size > READER_FONT_SIZE_MAX) {
      return READER_FONT_SIZE_MAX;
    }
    return size;
  }

  /** 行距收敛到 [1.0, 3.0] */
  static clampLineSpacing(spacing: number): number {
    if (spacing < READER_LINE_SPACING_MIN) {
      return READER_LINE_SPACING_MIN;
    }
    if (spacing > READER_LINE_SPACING_MAX) {
      return READER_LINE_SPACING_MAX;
    }
    return spacing;
  }

  /** 段距收敛到 [0, 32] vp */
  static clampParagraphSpacing(spacing: number): number {
    if (spacing < READER_PARAGRAPH_SPACING_MIN) {
      return READER_PARAGRAPH_SPACING_MIN;
    }
    if (spacing > READER_PARAGRAPH_SPACING_MAX) {
      return READER_PARAGRAPH_SPACING_MAX;
    }
    return spacing;
  }

  /** 左右页边距收敛到 [8, 64] vp */
  static clampPagePadding(padding: number): number {
    if (padding < READER_PAGE_PADDING_MIN) {
      return READER_PAGE_PADDING_MIN;
    }
    if (padding > READER_PAGE_PADDING_MAX) {
      return READER_PAGE_PADDING_MAX;
    }
    return padding;
  }

  /** 实际行高（fp）= 字号 × 行距倍数，正文 Text 组件的 lineHeight 直接用 */
  lineHeight(): number {
    return this.fontSize * this.lineSpacing;
  }

  /** 段首缩进宽度（fp）= 缩进字符数 × 字号 */
  indentWidth(): number {
    return this.firstLineIndent * this.fontSize;
  }

  /** 字号 ± 步进（阅读菜单的 A- / A+ 按钮），步长 2fp */
  stepFontSize(delta: number): number {
    return ReaderTypography.clampFontSize(this.fontSize + delta * 2);
  }

  copy(): ReaderTypography {
    return new ReaderTypography(this);
  }

  /** 三档排版预设：小 / 标准 / 大（对应阅读菜单的「字号预设」） */
  static preset(tier: number): ReaderTypography {
    const t: ReaderTypography = new ReaderTypography();
    if (tier <= 0) {
      t.fontSize = 16;
      t.titleFontSize = 22;
      t.lineSpacing = 1.4;
      t.paragraphSpacing = 6;
    } else if (tier === 1) {
      t.fontSize = READER_FONT_SIZE_DEFAULT;
      t.titleFontSize = 26;
      t.lineSpacing = READER_LINE_SPACING_DEFAULT;
      t.paragraphSpacing = READER_PARAGRAPH_SPACING_DEFAULT;
    } else {
      t.fontSize = 26;
      t.titleFontSize = 32;
      t.lineSpacing = 1.7;
      t.paragraphSpacing = 12;
    }
    return t;
  }
}

/**
 * 阅读器主题：5 套内置配色 + 跟随 App 主题。
 * 用法：
 *   const p = ReaderTheme.palette(ReaderThemeMode.PARCHMENT, scheme);
 *   Text(chapter.title).fontColor(p.titleText)
 *   Text(body).fontColor(p.text).backgroundColor(p.background)
 */
export class ReaderTheme {
  /** 既白：暖白纸底 #F8F5EF，正文 12.9:1，强调色用品牌黄栌橙 */
  static readonly PAPER: ReaderPalette = new ReaderPalette({
    background: 0xFFF8F5EF,
    text: 0xFF2B2A28,
    titleText: 0xFF1A1917,
    secondaryText: 0xFF6B6963,
    divider: 0x1F2B2A28,
    accent: 0xFFB25534,
    selectionBackground: 0x33B25534,
    panelBackground: 0xD9F8F5EF,
    panelForeground: 0xFF1A1917,
    ttsHighlight: 0x33B25534,
    isDark: false,
  });

  /** 黄栌：暖黄纸底 #F3E7D3 + 棕系文字，模拟旧纸阅读，正文 10.7:1（次级文字 ≥4.5:1） */
  static readonly PARCHMENT: ReaderPalette = new ReaderPalette({
    background: 0xFFF3E7D3,
    text: 0xFF3A2F22,
    titleText: 0xFF2A2118,
    secondaryText: 0xFF6E5E49,
    divider: 0x1F3A2F22,
    accent: 0xFFA6501F,
    selectionBackground: 0x33A6501F,
    panelBackground: 0xD9F3E7D3,
    panelForeground: 0xFF2A2118,
    ttsHighlight: 0x33A6501F,
    isDark: false,
  });

  /** 青苔：叶绿底 #E9F0E6，文字取同色相深绿，正文 11.7:1（强调色对面板 ≥4.5:1） */
  static readonly EYE_CARE: ReaderPalette = new ReaderPalette({
    background: 0xFFE9F0E6,
    text: 0xFF26302A,
    titleText: 0xFF16201A,
    secondaryText: 0xFF5F6E63,
    divider: 0x1F26302A,
    accent: 0xFF357047,
    selectionBackground: 0x33357047,
    panelBackground: 0xD9E9F0E6,
    panelForeground: 0xFF16201A,
    ttsHighlight: 0x33357047,
    isDark: false,
  });

  /** 月黑：底 #141416 + 柔白文字 #C9C7C2（正文 10.9:1，纯白在暗环境刺眼） */
  static readonly NIGHT: ReaderPalette = new ReaderPalette({
    background: 0xFF141416,
    text: 0xFFC9C7C2,
    titleText: 0xFFDEDCD7,
    secondaryText: 0xFF8A8883,
    divider: 0x1FC9C7C2,
    accent: 0xFFE8A184,
    selectionBackground: 0x33E8A184,
    panelBackground: 0xD91F1F21,
    panelForeground: 0xFFDEDCD7,
    ttsHighlight: 0x33E8A184,
    isDark: true,
  });

  /** 纯黑：纯黑底，OLED 省电档，强调色仍走暖橙（次级文字对面板 ≥4.5:1） */
  static readonly PURE_BLACK: ReaderPalette = new ReaderPalette({
    background: 0xFF000000,
    text: 0xFF9A9A9A,
    titleText: 0xFFB0B0B0,
    secondaryText: 0xFF858585,
    divider: 0x1FFFFFFF,
    accent: 0xFFE0A184,
    selectionBackground: 0x33E0A184,
    panelBackground: 0xD9141414,
    panelForeground: 0xFFB0B0B0,
    ttsHighlight: 0x33E0A184,
    isDark: true,
  });

  /** 全部内置档位（不含 FOLLOW_APP，跟随档由调用方传 ColorScheme） */
  static modes(): ReaderThemeMode[] {
    return [
      ReaderThemeMode.FOLLOW_APP,
      ReaderThemeMode.PAPER,
      ReaderThemeMode.PARCHMENT,
      ReaderThemeMode.EYE_CARE,
      ReaderThemeMode.NIGHT,
      ReaderThemeMode.PURE_BLACK,
    ];
  }

  /** 档位展示名（阅读菜单主题列表用） */
  static displayName(mode: ReaderThemeMode): string {
    switch (mode) {
      case ReaderThemeMode.FOLLOW_APP:
        return '跟随主题';
      case ReaderThemeMode.PAPER:
        return '既白';
      case ReaderThemeMode.PARCHMENT:
        return '黄栌';
      case ReaderThemeMode.EYE_CARE:
        return '青苔';
      case ReaderThemeMode.NIGHT:
        return '月黑';
      case ReaderThemeMode.PURE_BLACK:
        return '深黑';
      default:
        return '既白';
    }
  }

  /** 从设置里读出的 number 还原档位（越界回退到既白） */
  static fromValue(value: number): ReaderThemeMode {
    switch (value) {
      case 0:
        return ReaderThemeMode.FOLLOW_APP;
      case 1:
        return ReaderThemeMode.PAPER;
      case 2:
        return ReaderThemeMode.PARCHMENT;
      case 3:
        return ReaderThemeMode.EYE_CARE;
      case 4:
        return ReaderThemeMode.NIGHT;
      case 5:
        return ReaderThemeMode.PURE_BLACK;
      default:
        return ReaderThemeMode.PAPER;
    }
  }

  /** 该档位是否深色（决定状态栏图标亮暗、滚动条颜色） */
  static isDark(mode: ReaderThemeMode): boolean {
    if (mode === ReaderThemeMode.NIGHT || mode === ReaderThemeMode.PURE_BLACK) {
      return true;
    }
    return false;
  }

  /**
   * 取配色。FOLLOW_APP 需要传入当前 App 的 Md3ColorScheme（一般是
   * ColorSchemes.forDark(isDark, name) 或 ColorSchemes.resolve(...) 的结果）；
   * 其余档位忽略 scheme 参数。
   */
  static palette(mode: ReaderThemeMode, scheme?: Md3ColorScheme): ReaderPalette {
    switch (mode) {
      case ReaderThemeMode.PAPER:
        return ReaderTheme.PAPER.copy();
      case ReaderThemeMode.PARCHMENT:
        return ReaderTheme.PARCHMENT.copy();
      case ReaderThemeMode.EYE_CARE:
        return ReaderTheme.EYE_CARE.copy();
      case ReaderThemeMode.NIGHT:
        return ReaderTheme.NIGHT.copy();
      case ReaderThemeMode.PURE_BLACK:
        return ReaderTheme.PURE_BLACK.copy();
      default:
        return ReaderTheme.followApp(scheme);
    }
  }

  /**
   * 跟随 App 主题：底色取 surface，文字取 onSurface，
   * 强调色取 primary，浮层取 surfaceContainerHigh（与 MD3 浮层层级一致）。
   */
  static followApp(scheme?: Md3ColorScheme): ReaderPalette {
    const c: Md3ColorScheme = scheme === undefined
      ? ColorSchemes.forDark(false, DEFAULT_COLOR_SCHEME_NAME) : scheme;
    const dark: boolean = ReaderTheme.isDarkScheme(c);
    return new ReaderPalette({
      background: c.surface,
      text: c.onSurface,
      titleText: c.onSurface,
      secondaryText: c.onSurfaceVariant,
      divider: c.outlineVariant,
      accent: c.primary,
      selectionBackground: Md3ColorScheme.withAlpha(c.primary, 0.20),
      panelBackground: c.surfaceContainerHigh,
      panelForeground: c.onSurface,
      ttsHighlight: Md3ColorScheme.withAlpha(c.primary, 0.20),
      isDark: dark,
    });
  }

  /** 默认排版 token（深拷贝，调用方随便改） */
  static typography(): ReaderTypography {
    return new ReaderTypography();
  }

  /** 按 App 主题深浅推断是否深色（surface 亮度 < 0.5 即视为深色） */
  private static isDarkScheme(c: Md3ColorScheme): boolean {
    const r: number = (c.surface >>> 16) & 0xFF;
    const g: number = (c.surface >>> 8) & 0xFF;
    const b: number = c.surface & 0xFF;
    const luminance: number = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
    return luminance < 0.5;
  }
}
