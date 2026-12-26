/**
 * 旧资源色（$r('app.color.*')）到 MD3 主题 token 的兼容映射层。
 *
 * 背景：
 *   resources/base/element/color.json 与 resources/dark/element/color.json 只分系统浅/深两档，
 *   不跟随用户选择的 10 套预设与自定义种子主题；直接引用资源色会出现「系统一套、主题一套」
 *   的双轨配色。本文件把 35 个历史资源名逐一映射到 Md3ColorScheme 语义角色，
 *   页面只需改一处调用形式，即可完整跟随主题切换与深浅模式。
 *
 * 约定：全部方法为纯函数，接收当前 Md3ColorScheme（或 ThemeTokens.current()），不读 AppStorage。
 */
import { Md3ColorScheme } from './ThemeTokens';
import { SemanticColors } from './SemanticColors';

export class ResourceColorTokens {
  /** 启动窗 / 页面底色 */
  static start_window_background(s: Md3ColorScheme): number { return s.background; }
  static page_bg(s: Md3ColorScheme): number { return s.background; }
  static background_primary(s: Md3ColorScheme): number { return s.background; }

  /** 品牌强调色 */
  static brand(s: Md3ColorScheme): number { return s.primary; }
  static brand_active(s: Md3ColorScheme): number { return s.primary; }
  static brand_bg(s: Md3ColorScheme): number { return Md3ColorScheme.withAlpha(s.primary, 0.12); }
  static font_emphasize(s: Md3ColorScheme): number { return s.primary; }
  static font_on_primary(s: Md3ColorScheme): number { return s.onPrimary; }

  /** 文本层级 */
  static text1(s: Md3ColorScheme): number { return s.onSurface; }
  static font_primary(s: Md3ColorScheme): number { return s.onSurface; }
  static text2(s: Md3ColorScheme): number { return s.onSurfaceVariant; }
  static font_secondary(s: Md3ColorScheme): number { return s.onSurfaceVariant; }
  static text3(s: Md3ColorScheme): number { return Md3ColorScheme.withAlpha(s.onSurface, 0.60); }
  static font_tertiary(s: Md3ColorScheme): number { return Md3ColorScheme.withAlpha(s.onSurface, 0.60); }
  static font_fourth(s: Md3ColorScheme): number { return s.outline; }

  /** 分隔与填充 */
  static border(s: Md3ColorScheme): number { return s.outlineVariant; }
  static divider(s: Md3ColorScheme): number { return s.outlineVariant; }
  static fill(s: Md3ColorScheme): number { return Md3ColorScheme.withAlpha(s.onSurface, 0.05); }

  /** 卡片与容器层级 */
  static card_bg(s: Md3ColorScheme): number { return s.surfaceContainerLow; }
  static background_secondary(s: Md3ColorScheme): number { return s.surfaceContainerLow; }
  static comp_background_primary(s: Md3ColorScheme): number { return s.surfaceContainerLow; }
  static comp_background_list_card(s: Md3ColorScheme): number { return s.surfaceContainerLow; }
  static comp_background_secondary(s: Md3ColorScheme): number { return s.surfaceContainer; }
  static comp_background_tertiary(s: Md3ColorScheme): number { return s.surfaceContainerHigh; }
  static comp_background_emphasize(s: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(s.primary, 0.12);
  }

  /** 交互态 */
  static interactive_pressed(s: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(s.onSurface, 0.10);
  }
  static interactive_hover(s: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(s.onSurface, 0.08);
  }
  static interactive_disable(s: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(s.onSurface, 0.05);
  }
  static interactive_select(s: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(s.primary, 0.12);
  }

  /** 状态与遮罩 */
  static success(s: Md3ColorScheme): number { return SemanticColors.success(s); }
  static warn(s: Md3ColorScheme): number { return SemanticColors.warning(s); }
  static warning(s: Md3ColorScheme): number { return SemanticColors.warning(s); }
  static warn_bg(s: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(SemanticColors.warning(s), 0.12);
  }
  static danger(s: Md3ColorScheme): number { return s.error; }
  static scrim(s: Md3ColorScheme): number { return Md3ColorScheme.withAlpha(s.scrim, 0.40); }
  static overlay(s: Md3ColorScheme): number {
    return Md3ColorScheme.withAlpha(s.scrim, SemanticColors.isDarkScheme(s) ? 0.60 : 0.40);
  }

  /** 资源名（与 color.json 键集合一致），供守卫测试核对无遗漏 */
  static readonly NAMES: string[] = [
    'start_window_background', 'brand', 'brand_active', 'brand_bg', 'text1', 'text2', 'text3',
    'border', 'fill', 'page_bg', 'card_bg', 'success', 'warn', 'danger', 'scrim', 'overlay',
    'warn_bg', 'font_primary', 'font_secondary', 'font_tertiary', 'font_fourth',
    'font_emphasize', 'font_on_primary', 'background_primary', 'background_secondary',
    'comp_background_primary', 'comp_background_secondary', 'comp_background_tertiary',
    'comp_background_list_card', 'comp_background_emphasize', 'interactive_pressed',
    'interactive_hover', 'interactive_disable', 'interactive_select', 'divider', 'warning',
  ];
}
