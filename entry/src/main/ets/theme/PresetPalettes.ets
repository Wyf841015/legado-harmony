/**
 * 领域预设色板 token。
 *
 * 与 SemanticColors（随主题派生的 UI 语义色）不同，这里放的是**用户可选/固定的领域色板**：
 *   · 标记（高亮/下划线）颜色 —— 正文上叠加的 7 色
 *   · 高亮规则文字色 / 背景色 —— 规则编辑页的 6 + 5 色
 *   · 投屏胶囊底色预设 —— 用户自选的 5 档底色
 *   · 自定义主题种子色 —— 主题页的 8 个起手色
 *   · 桌面卡片配色 —— 与 widget/pages/ContinueReadCard.ets 的本地常量同值
 *
 * 以前这些数组直接写在页面文件顶部，属于「颜色字面量散落」的一部分；
 * 收口到这里后，页面只引用命名常量，改色板只改这一处。
 */

/** 投屏胶囊底色预设：value = 0 表示跟随主题 */
export interface CapsuleBgPreset {
  label: string;
  value: number;
}

export class PresetPalettes {
  /** 标记默认色（绿色，上游 MarkingEffect.DEFAULT_COLOR） */
  static readonly MARKING_DEFAULT: number = 0xFF63C37D;
  /** 标记背景透明蒙版（底色 20% 透明） */
  static readonly MARKING_BG_ALPHA_MASK: number = 0x33000000;
  /** 投屏胶囊底色亮度阈值：小于它视为深底、预览文字用浅色 */
  static readonly CAPSULE_LIGHT_THRESHOLD: number = 0xFF808080;

  /** 标记可选颜色（对齐上游色板的常用色，去掉过于鲜艳的）：绿/蓝/橙/红/紫/青/灰 */
  static markingPalette(): number[] {
    return [
      PresetPalettes.MARKING_DEFAULT, // 绿（默认）
      0xFF4A9EE8, // 蓝
      0xFFE8A33D, // 橙
      0xFFE05C5C, // 红
      0xFF9B6BD6, // 紫
      0xFF2BB3A3, // 青
      0xFF666666, // 灰
    ];
  }

  /** 标记默认色（绿色，上游 MarkingEffect.DEFAULT_COLOR） */
  static markingDefault(): number {
    return PresetPalettes.MARKING_DEFAULT;
  }

  /** 标记背景透明蒙版（底色 20% 透明） */
  static markingBgAlphaMask(): number {
    return PresetPalettes.MARKING_BG_ALPHA_MASK;
  }

  /** 高亮规则可选文字色：红/蓝/绿/橙/紫/黑 */
  static highlightTextColors(): number[] {
    return [0xFFD32F2F, 0xFF1976D2, 0xFF388E3C, 0xFFF57C00, 0xFF7B1FA2, 0xFF000000];
  }

  /** 高亮规则可选背景色：黄/青/橙/紫/灰 */
  static highlightBgColors(): number[] {
    return [0xFFFFF59D, 0xFFB2DFDB, 0xFFFFCCBC, 0xFFE1BEE7, 0xFFCFD8DC];
  }

  /** 投屏胶囊底色预设（0 = 跟随主题） */
  static capsuleBgPresets(): CapsuleBgPreset[] {
    return [
      { label: '跟随主题', value: 0 },
      { label: '白', value: 0xFFFFFFFF },
      { label: '浅灰', value: 0xFFF1F3F5 },
      { label: '米黄', value: 0xFFFDF6E3 },
      { label: '深灰', value: 0xFF2B2B2B },
      { label: '墨黑', value: 0xFF121212 },
    ];
  }

  /** 自定义主题起手种子色（8 个） */
  static themeSeedPresets(): number[] {
    return [
      0xFF3F51B5, 0xFF009688, 0xFFE91E63, 0xFFFF9800,
      0xFF673AB7, 0xFF2196F3, 0xFF795548, 0xFF4CAF50,
    ];
  }
}
