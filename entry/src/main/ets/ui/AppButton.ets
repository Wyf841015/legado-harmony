/**
 * 正文内统一按钮组件层（HarmonyOS 7 UI 规范收口，2026-12-29）。
 *
 * 背景：此前正文按钮全部由页面各自用 `Text(...)` + `.height/.borderRadius/.backgroundColor`
 * 拼出来（全应用约 340 处），同类按钮高度横跨 28/30/32/36/40/44/46/48，圆角混用
 * TAG(4)/SMALL(8)/CARD(16)/BUTTON(20)/FULL(999)，字号混用 10/12/14/16，
 * 且大量按钮没有 pressed 反馈与无障碍描述 —— 同一类操作在不同页面长得不一样。
 *
 * 本文件是正文内按钮的**唯一数值与交互来源**（顶栏按钮仍由 ui/AppTopBar.ets 的
 * HIconButton / HTextAction 承载）：
 *   · 语义变体：primary（主操作）/ secondary（品牌浅底次操作）/ danger（危险主操作）/
 *     dangerTonal（危险浅底）/ warnTonal（提醒浅底）/ neutral（中性浅底）/
 *     tonal（M3 填充轻量操作：secondaryContainer）/ text（品牌文字按钮）/
 *     textNeutral（中性文字按钮）/ textSubtle（弱化文字按钮）/ dangerText（危险文字按钮）
 *   · 尺寸档：
 *       lg = 44vp 高 / 16fp / 圆角 20（对话框页脚、页面主 CTA、表单提交）
 *       md = 36vp 高 / 14fp / 圆角 16（卡片内并排操作、列表行内按钮）
 *       sm = 28vp 高 / 12fp / 胶囊 999（列表行尾的编辑/删除等小操作；热区扩到 44vp）
 *   · compact = true 时去掉左右内边距，用于多选操作栏等按 layoutWeight 均分的紧凑文字按钮
 *   · 全部内置 pressed / disabled 状态反馈、单行省略与无障碍描述
 *   · 颜色一律由调用方传入当前 Md3ColorScheme 派生，组件不写死色值
 *
 * 用法：
 *   AppButton({
 *     label: '保存',
 *     colors: this.colors,
 *     variant: APP_BTN_PRIMARY,
 *     sizeTier: APP_BTN_LG,
 *     fill: true,
 *     onTap: (): void => { this.save(); },
 *   })
 */
import { Md3ColorScheme, ThemeTokens, MD3_STATE_PRESS_OPACITY } from '../theme/ThemeTokens';
import { SemanticColors } from '../theme/SemanticColors';
import {
  HMOS_FONT_BODY_L,
  HMOS_FONT_BODY_M,
  HMOS_FONT_CAPTION_L,
  HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_CARD,
  HMOS_RADIUS_FULL,
  HMOS_TOUCH_TARGET_MIN,
  HMOS_BUTTON_HEIGHT_NORMAL,
  HMOS_BUTTON_HEIGHT_SMALL
} from '../theme/HmosTokens';

/* ═══════════════════════ 一、语义变体 ═══════════════════════ */

/** 主操作：primary 实底 + onPrimary 文字 */
export const APP_BTN_PRIMARY: string = 'primary';
/** 次操作：primary 10% 浅底 + primary 文字 */
export const APP_BTN_SECONDARY: string = 'secondary';
/** 危险主操作：error 实底 + onError 文字 */
export const APP_BTN_DANGER: string = 'danger';
/** 危险次操作：error 10% 浅底 + error 文字 */
export const APP_BTN_DANGER_TONAL: string = 'dangerTonal';
/** 提醒次操作：warning 12% 浅底 + warning 文字（恢复、清理等需谨慎但非删除的操作） */
export const APP_BTN_WARN_TONAL: string = 'warnTonal';
/** 中性操作：surfaceContainerHigh 浅底 + onSurface 文字（取消/关闭等） */
export const APP_BTN_NEUTRAL: string = 'neutral';
/** 轻量品牌操作：secondaryContainer 底 + onSecondaryContainer 文字（M3 填充轻量按钮） */
export const APP_BTN_TONAL: string = 'tonal';
/** 文字按钮：无底色 + primary 文字 */
export const APP_BTN_TEXT: string = 'text';
/** 中性文字按钮：无底色 + onSurface 文字（多选操作栏、弹层列表行操作） */
export const APP_BTN_TEXT_NEUTRAL: string = 'textNeutral';
/** 弱化文字按钮：无底色 + onSurfaceVariant 文字（关闭/取消等次要文字操作） */
export const APP_BTN_TEXT_SUBTLE: string = 'textSubtle';
/** 危险文字按钮：无底色 + error 文字（弹层里的「只删除这一条」等） */
export const APP_BTN_DANGER_TEXT: string = 'dangerText';

/* ═══════════════════════ 二、尺寸档 ═══════════════════════ */

/** 大号：44vp / 16fp / 圆角 20 */
export const APP_BTN_LG: string = 'lg';
/** 中号：36vp / 14fp / 圆角 16 */
export const APP_BTN_MD: string = 'md';
/** 小号（胶囊 chip）：28vp / 12fp / 圆角 999，热区扩到 44vp */
export const APP_BTN_SM: string = 'sm';

/** 浅底类按钮（次操作 / 轻危险 / 胶囊）统一着色浓度 */
export const APP_BTN_TINT_ALPHA: number = 0.10;
/** 提醒浅底浓度（与 ResourceColorTokens.warn_bg 同档 12%） */
export const APP_BTN_WARN_TINT_ALPHA: number = 0.12;

/** 按钮高度（vp） */
export function appButtonHeight(size: string): number {
  if (size === APP_BTN_SM) {
    return HMOS_BUTTON_HEIGHT_SMALL;
  }
  if (size === APP_BTN_MD) {
    return HMOS_BUTTON_HEIGHT_NORMAL;
  }
  return HMOS_TOUCH_TARGET_MIN;
}

/** 按钮字号（fp） */
export function appButtonFontSize(size: string): number {
  if (size === APP_BTN_SM) {
    return HMOS_FONT_CAPTION_L;
  }
  if (size === APP_BTN_MD) {
    return HMOS_FONT_BODY_M;
  }
  return HMOS_FONT_BODY_L;
}

/** 按钮圆角（vp）：大号 20 / 中号 16 / 小号胶囊 */
export function appButtonRadius(size: string): number {
  if (size === APP_BTN_SM) {
    return HMOS_RADIUS_FULL;
  }
  if (size === APP_BTN_MD) {
    return HMOS_RADIUS_CARD;
  }
  return HMOS_RADIUS_BUTTON;
}

/** 按钮底色：按变体从当前色板派生 */
export function appButtonBg(variant: string, colors: Md3ColorScheme): ResourceColor {
  switch (variant) {
    case APP_BTN_PRIMARY:
      return colors.primary;
    case APP_BTN_SECONDARY:
      return Md3ColorScheme.withAlpha(colors.primary, APP_BTN_TINT_ALPHA);
    case APP_BTN_DANGER:
      return colors.error;
    case APP_BTN_DANGER_TONAL:
      return Md3ColorScheme.withAlpha(colors.error, APP_BTN_TINT_ALPHA);
    case APP_BTN_WARN_TONAL:
      return Md3ColorScheme.withAlpha(SemanticColors.warning(colors), APP_BTN_WARN_TINT_ALPHA);
    case APP_BTN_NEUTRAL:
      return colors.surfaceContainerHigh;
    case APP_BTN_TONAL:
      return colors.secondaryContainer;
    default:
      return Color.Transparent;
  }
}

/** 按钮文字色：与底色成对出现，保证对比度 */
export function appButtonFg(variant: string, colors: Md3ColorScheme): ResourceColor {
  switch (variant) {
    case APP_BTN_PRIMARY:
      return colors.onPrimary;
    case APP_BTN_SECONDARY:
      return colors.primary;
    case APP_BTN_DANGER:
      return colors.onError;
    case APP_BTN_DANGER_TONAL:
      return colors.error;
    case APP_BTN_WARN_TONAL:
      return SemanticColors.warning(colors);
    case APP_BTN_NEUTRAL:
      return colors.onSurface;
    case APP_BTN_TONAL:
      return colors.onSecondaryContainer;
    case APP_BTN_TEXT_NEUTRAL:
      return colors.onSurface;
    case APP_BTN_TEXT_SUBTLE:
      return colors.onSurfaceVariant;
    case APP_BTN_DANGER_TEXT:
      return colors.error;
    default:
      return colors.primary;
  }
}

/** 按钮左右内边距（vp） */
export function appButtonPaddingH(size: string): number {
  return size === APP_BTN_LG ? 16 : 12;
}

function defaultColors(): Md3ColorScheme {
  return ThemeTokens.forDark(false);
}

/* ═══════════════════════ 三、组件 ═══════════════════════ */

/**
 * 统一正文按钮。
 *
 * 外层布局约定：
 *   · `fill: true` → layoutWeight(1)，用于 Row 内均分（对话框「取消 / 保存」）；
 *   · `fullWidth: true` → width('100%')，用于纵向堆叠的全宽按钮；
 *   · 间距用 `marginLeft / marginTop`，避免调用方再拼样式。
 */
@Component
export struct AppButton {
  /** 按钮文案 */
  @Prop label: string = '';
  /** 当前主题色板 */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 语义变体：APP_BTN_* */
  @Prop variant: string = APP_BTN_PRIMARY;
  /** 尺寸档：APP_BTN_LG / MD / SM */
  @Prop sizeTier: string = APP_BTN_LG;
  /** 无障碍描述（缺省用文案本身） */
  @Prop description: string = '';
  /** 是否可用（false 时置灰并阻断点击） */
  @Prop isEnabled: boolean = true;
  /** Row 内均分剩余宽度 */
  @Prop fill: boolean = false;
  /** 占满整行 */
  @Prop fullWidth: boolean = false;
  /** 紧凑模式：去掉左右内边距（多选操作栏等按 layoutWeight 均分时使用） */
  @Prop compact: boolean = false;
  /** 文案左对齐（底部弹层里的列表行操作用，默认居中） */
  @Prop alignStart: boolean = false;
  /** 自定义底色覆盖（阅读页自定义主题色板用；-1 表示按 variant 派生） */
  @Prop bgOverride: number = -1;
  /** 自定义文字色覆盖（阅读页自定义主题色板用；-1 表示按 variant 派生） */
  @Prop fgOverride: number = -1;
  /** 左外边距（vp） */
  @Prop marginLeft: number = 0;
  /** 上外边距（vp） */
  @Prop marginTop: number = 0;
  /** 右外边距（vp） */
  @Prop marginRight: number = 0;
  /** 下外边距（vp） */
  @Prop marginBottom: number = 0;
  /** 点击动作 */
  onTap: () => void = () => {
  };

  /** 触控热区高度：小号/中号按钮向外补足到 44vp */
  private touchHeight(): number {
    const h: number = appButtonHeight(this.sizeTier);
    return h >= HMOS_TOUCH_TARGET_MIN ? h : HMOS_TOUCH_TARGET_MIN;
  }

  build() {
    Text(this.label)
      .fontSize(appButtonFontSize(this.sizeTier))
      .fontWeight(FontWeight.Medium)
      .fontColor(this.fgOverride >= 0 ? this.fgOverride : appButtonFg(this.variant, this.colors))
      .backgroundColor(this.bgOverride >= 0 ? this.bgOverride : appButtonBg(this.variant, this.colors))
      .height(appButtonHeight(this.sizeTier))
      .borderRadius(appButtonRadius(this.sizeTier))
      .padding({
        left: this.compact ? 0 : appButtonPaddingH(this.sizeTier),
        right: this.compact ? 0 : appButtonPaddingH(this.sizeTier)
      })
      .textAlign(this.alignStart ? TextAlign.Start : TextAlign.Center)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .layoutWeight(this.fill ? 1 : 0)
      .width(this.fullWidth ? '100%' : 'auto')
      .margin({
        left: this.marginLeft,
        top: this.marginTop,
        right: this.marginRight,
        bottom: this.marginBottom
      })
      .responseRegion({
        x: 0,
        y: (appButtonHeight(this.sizeTier) - this.touchHeight()) / 2,
        width: '100%',
        height: this.touchHeight()
      })
      .enabled(this.isEnabled)
      .accessibilityDescription(this.description.length > 0 ? this.description : this.label)
      .stateStyles({
        pressed: { opacity: 1 - MD3_STATE_PRESS_OPACITY },
        disabled: { opacity: 0.4 }
      })
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick((): void => {
        this.onTap();
      })
  }
}
