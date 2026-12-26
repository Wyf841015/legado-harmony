/**
 * 派生语义色 token。
 *
 * 为什么单独一个文件：
 *   Md3ColorScheme 的 47 个角色色只覆盖「前景/背景/容器」这套语义，但 UI 里还有一类
 *   必须随主题走的派生色 —— 投影、遮罩、玻璃亮边、二维码白底、画布清屏色、性能浮层……
 *   以前它们散落在各页面里写成 0x26000000 / '#99000000' / Color.White，深色主题下
 *   既不跟主题、也无从统一调档。这里按语义收口，页面只准引用这里的方法/常量。
 *
 * 约定：
 *   · 页面里**不再出现** 0xAARRGGBB / '#RRGGBB' 字面量（守卫测试 test/theme_token_guard_test.js）；
 *   · 深浅两档不同的值按参数分支，不读 AppStorage，保持纯函数可测；
 *   · 与 MD3 角色色无关的「领域预设色板」（标记色、高亮色、投屏胶囊底色、主题种子色）
 *     放 PresetPalettes.ets，不混进这里。
 */
import { Md3ColorScheme } from './ThemeTokens';

/** 桌面卡片配色（ArkTS 卡片不能 import 业务模块，取值由 widget 侧镜像为本地常量） */
export interface WidgetPalette {
  /** 卡片底 */
  background: number;
  /** 主标题 / 书名 / 按钮文字 */
  title: number;
  /** 副标题（章节名） */
  subtitle: number;
  /** 进度等次要信息 */
  meta: number;
  /** 主操作按钮底 */
  accent: number;
  /** 主操作按钮文字 */
  accentForeground: number;
}

export class SemanticColors {
  /** 浮条 / 浮层标准投影不透明度 */
  static readonly SHADOW_OPACITY: number = 0.15;
  /** 玻璃亮边条轻投影不透明度 */
  static readonly FLOAT_SHADOW_OPACITY: number = 0.06;
  /** 自绘模态遮罩不透明度（与 BottomSheet 的 32% 同档） */
  static readonly MODAL_SCRIM_OPACITY: number = 0.32;
  /** 阅读尺上下遮罩不透明度 */
  static readonly RULER_MASK_OPACITY: number = 0.40;
  /** 阅读尺中间色带不透明度 */
  static readonly RULER_BAND_OPACITY: number = 0.08;
  /** HDS 标题栏标题投影不透明度 */
  static readonly TITLE_SHADOW_OPACITY: number = 0.60;
  /** 性能浮层底色不透明度（固定深色浮层，任何主题下都保证白字可读） */
  static readonly PERF_OVERLAY_OPACITY: number = 0.60;
  /** 悬浮子窗口投影不透明度 */
  static readonly WINDOW_SHADOW_OPACITY: number = 0.18;
  /** 仿真翻页纸背提亮系数：正文背景向白色提亮 72% */
  static readonly BACK_PAPER_LIFT: number = 0.72;
  /** 折页物理阴影中性墨色（与 ReaderCurlVisualPolicy 标定值一致） */
  static readonly CURL_SHADOW_INK: number = 0xFF111111;
  static readonly CURL_FOLDER_INK: number = 0xFF333333;
  /** 折页三档阴影不透明度（对应 0x29 / 0x4D / 0x73） */
  static readonly CURL_BACK_SHADOW_OPACITY: number = 41 / 255;
  static readonly CURL_FRONT_SHADOW_OPACITY: number = 77 / 255;
  static readonly CURL_FOLDER_SHADOW_OPACITY: number = 115 / 255;

  /** 全透明（语义化出口，避免页面里裸写 0x00000000） */
  static transparent(): number {
    return 0x00000000;
  }

  /** 标准投影色：scrim 叠 15% */
  static shadow(scheme: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(scheme.scrim, SemanticColors.SHADOW_OPACITY);
  }

  /** 轻投影色：scrim 叠 6% */
  static floatShadow(scheme: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(scheme.scrim, SemanticColors.FLOAT_SHADOW_OPACITY);
  }

  /** 自绘模态遮罩：scrim 叠 32% */
  static modalScrim(scheme: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(scheme.scrim, SemanticColors.MODAL_SCRIM_OPACITY);
  }

  /** 阅读尺上下遮罩：scrim 叠 40% */
  static rulerMask(scheme: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(scheme.scrim, SemanticColors.RULER_MASK_OPACITY);
  }

  /** 阅读尺中间色带：scrim 叠 8% */
  static rulerBand(scheme: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(scheme.scrim, SemanticColors.RULER_BAND_OPACITY);
  }

  /** HDS 标题栏 mainTitleShadowColor（#RRGGBB 字符串）：scrim 叠 60% */
  static titleShadowHex(scheme: Md3ColorScheme): string {
    return Md3ColorScheme.toRgbHex(Md3ColorScheme.withAlpha(scheme.scrim, SemanticColors.TITLE_SHADOW_OPACITY));
  }

  /**
   * 玻璃亮边：浅色纯白、深色 40% 白（派音 c_glass_edge 同一口径）。
   * 亮边是物理高光，不随品牌色走，只随深浅档位分两档。
   */
  static glassEdge(dark: boolean): number {
    return dark ? 0x66FFFFFF : 0xFFFFFFFF;
  }

  /** 折页纸背边缘高光：浅色 80% 白、深色 28% 白（纯白在暗色下像描边） */
  static edgeHighlight(dark: boolean): number {
    return dark ? 0x47FFFFFF : 0xCCFFFFFF;
  }

  /** ARGB → Canvas 用的 rgba() 字符串（含原 alpha 通道） */
  static argbToRgba(argb: number): string {
    const a: string = (Md3ColorScheme.alphaOf(argb) / 255).toFixed(3);
    const r: number = (argb >>> 16) & 0xFF;
    const g: number = (argb >>> 8) & 0xFF;
    const b: number = argb & 0xFF;
    return `rgba(${r}, ${g}, ${b}, ${a})`;
  }

  /** 纸背边缘高光的 rgba() 形态（PageCurlOverlay 默认值与漫画/文字书调用方共用） */
  static edgeHighlightRgba(dark: boolean): string {
    return SemanticColors.argbToRgba(SemanticColors.edgeHighlight(dark));
  }

  /**
   * 仿真翻页纸背底色：正文背景向白色提亮一档，保证折起面不会与正文同色。
   * 文字书与漫画仿真翻页共用，深色阅读主题下自动落为深灰而非固定米白。
   */
  static backPaperRgba(background: number): string {
    const lift = (v: number): number =>
      Math.min(255, Math.round(v + (255 - v) * SemanticColors.BACK_PAPER_LIFT));
    return `rgba(${lift((background >>> 16) & 0xFF)}, ${lift((background >>> 8) & 0xFF)}, ` +
      `${lift(background & 0xFF)}, 1)`;
  }

  /**
   * 任意底色上的前景翻转（全工程唯一出口）：
   * WCAG 相对亮度 > 0.45 用深墨，否则用白；与 CustomThemeRegistry.foregroundOn 完全同口径。
   * 亮橙 #E8A184 这类深色主题强调色配白图标只有 2:1，必须翻成深字。
   */
  static onColor(background: number): number {
    return SemanticColors.luminance(background) > 0.45 ? 0x000000 : 0xFFFFFF;
  }

  /** WCAG 相对亮度（sRGB 线性化） */
  static luminance(color: number): number {
    const channel = (v: number): number => {
      const s: number = v / 255;
      return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
    };
    return 0.2126 * channel((color >>> 16) & 0xFF) +
      0.7152 * channel((color >>> 8) & 0xFF) +
      0.0722 * channel(color & 0xFF);
  }

  /** 判断色板深浅（基于 background 相对亮度 < 0.5） */
  static isDarkScheme(scheme: Md3ColorScheme): boolean {
    return SemanticColors.luminance(scheme.background) < 0.5;
  }

  /** 强调色上的前景色（FAB 图标等），统一走 onColor */
  static onAccent(accent: number): number {
    return SemanticColors.onColor(accent);
  }

  /** 子窗口 / 悬浮窗投影：scrim 叠 18% */
  static windowShadow(scheme: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(scheme.scrim, SemanticColors.WINDOW_SHADOW_OPACITY);
  }

  /** 成功态语义色（MD3 无 success 角色，按深浅档取资源色同源值） */
  static success(scheme: Md3ColorScheme): number {
    return SemanticColors.isDarkScheme(scheme) ? 0xFF6BCB77 : 0xFF236B26;
  }

  /** 警示态语义色（同上，与资源 warn/warning 同源） */
  static warning(scheme: Md3ColorScheme): number {
    return SemanticColors.isDarkScheme(scheme) ? 0xFFD9A748 : 0xFF8A6400;
  }

  /** 折页背面阴影（0x29111111，几何模块与渲染层共用唯一出口） */
  static curlShadowBack(): number {
    return Md3ColorScheme.withAlpha(SemanticColors.CURL_SHADOW_INK, SemanticColors.CURL_BACK_SHADOW_OPACITY);
  }

  /** 折页折缝阴影（0x4D111111） */
  static curlShadowFront(): number {
    return Md3ColorScheme.withAlpha(SemanticColors.CURL_SHADOW_INK, SemanticColors.CURL_FRONT_SHADOW_OPACITY);
  }

  /** 折页纸夹阴影（0x73333333） */
  static curlShadowFolder(): number {
    return Md3ColorScheme.withAlpha(SemanticColors.CURL_FOLDER_INK, SemanticColors.CURL_FOLDER_SHADOW_OPACITY);
  }

  /** 性能调试浮层底色（固定半透明黑，不随主题；否则浅色下白底白字） */
  static perfOverlayBg(scheme: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(scheme.scrim, SemanticColors.PERF_OVERLAY_OPACITY);
  }

  /** 性能调试浮层文字色（固定白） */
  static perfOverlayFg(): number {
    return 0xFFFFFFFF;
  }

  /** 二维码底色（扫码器依赖白底黑码，任何主题下都必须纯白） */
  static qrBackgroundHex(): string {
    return '#FFFFFF';
  }

  /** 翻页画布遮罩底色（绘图容器，固定黑底） */
  static canvasBackdrop(): number {
    return 0xFF000000;
  }

  /** 媒体容器黑底（视频画面区不跟随应用主题，固定黑） */
  static videoBackdrop(): number {
    return 0xFF000000;
  }

  /** 遮罩上的前景色（scrim 底上的删除/关闭图标，固定白） */
  static onScrim(): number {
    return 0xFFFFFFFF;
  }

  /** Canvas destination-out 清屏色（只取 alpha，固定黑，避免被误认为主题色） */
  static canvasClearHex(): string {
    return '#000000';
  }

  /** 桌面卡片配色（与 widget/pages/ContinueReadCard.ets 的本地常量保持同值） */
  static widgetPalette(): WidgetPalette {
    return {
      background: 0xFF13296A,
      title: 0xFFFFFFFF,
      subtitle: 0xFFD7E3F5,
      meta: 0xFF9DB8DD,
      accent: 0xFF3370FF,
      accentForeground: 0xFFFFFFFF,
    };
  }

  /**
   * 朗读跟读悬浮子窗口（AloudOriginalPage）的纸面配色：
   * 独立子窗口固定浅纸底，不随主题翻转 —— 它盖在系统桌面/其他应用上，底色不可控。
   */
  static aloudCardBg(): number {
    return 0xFFFFFDF7;
  }

  /** 朗读跟读悬浮子窗口正文色（同上，固定深字） */
  static aloudCardFg(): number {
    return 0xFF1A1A1A;
  }
}
