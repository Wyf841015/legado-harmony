/**
 * 可选芯片（Chip）统一组件（HarmonyOS 7 UI 规范收口，2026-12-29）。
 *
 * 背景：各页面的倍速 / 定时 / 音色 / 分组筛选 / 导入模式 / 字体选择等「单选胶囊」
 * 此前各自手写 Text，高度横跨 20/28/32/36/44，圆角混用 TAG(4)/CARD(16)/FULL(999)，
 * 选中态有的用 primary 实底、有的用 secondaryContainer，字号 10/12/14 不一，
 * 且普遍缺少按压反馈。
 *
 * 本文件是可选芯片的**唯一数值与交互来源**：
 *   · 高度 28vp（HMOS_BUTTON_HEIGHT_SMALL）/ 字号 12fp / 胶囊圆角 999 / 左右内边距 12vp
 *   · 选中：secondaryContainer 底 + onSecondaryContainer 文字（M3 filter chip）
 *   · 未选中：surfaceContainerHigh 底 + onSurfaceVariant 文字
 *   · 触控热区向上下补足到 44vp；内置 pressed / disabled 状态反馈与无障碍描述
 *   · 颜色一律由调用方传入当前 Md3ColorScheme 派生（阅读页传 readerControlColors()）
 *
 * 用法：
 *   AppChip({
 *     label: `${rate}x`,
 *     colors: this.colors,
 *     selected: this.speed === rate,
 *     marginLeft: 4,
 *     onTap: (): void => { this.applySpeed(rate); },
 *   })
 */
import { Md3ColorScheme, ThemeTokens, MD3_STATE_PRESS_OPACITY } from '../theme/ThemeTokens';
import {
  HMOS_FONT_CAPTION_L,
  HMOS_RADIUS_FULL,
  HMOS_TOUCH_TARGET_MIN,
  HMOS_BUTTON_HEIGHT_SMALL
} from '../theme/HmosTokens';

/** 芯片高度（28vp） */
export const APP_CHIP_HEIGHT: number = HMOS_BUTTON_HEIGHT_SMALL;
/** 芯片字号（12fp） */
export const APP_CHIP_FONT_SIZE: number = HMOS_FONT_CAPTION_L;
/** 芯片左右内边距（12vp） */
export const APP_CHIP_PADDING_H: number = 12;

/** 芯片底色：选中走 secondaryContainer，未选中走 surfaceContainerHigh */
export function appChipBg(selected: boolean, colors: Md3ColorScheme): ResourceColor {
  return selected ? colors.secondaryContainer : colors.surfaceContainerHigh;
}

/** 芯片文字色：与底色成对出现，保证对比度 */
export function appChipFg(selected: boolean, colors: Md3ColorScheme): ResourceColor {
  return selected ? colors.onSecondaryContainer : colors.onSurfaceVariant;
}

function defaultColors(): Md3ColorScheme {
  return ThemeTokens.forDark(false);
}

/** 统一可选芯片：单选胶囊，内置按压反馈与 44vp 热区 */
@Component
export struct AppChip {
  /** 芯片文案 */
  @Prop label: string = '';
  /** 当前主题色板 */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 是否选中 */
  @Prop selected: boolean = false;
  /** 无障碍描述（缺省用文案本身） */
  @Prop description: string = '';
  /** 是否可用 */
  @Prop isEnabled: boolean = true;
  /** 自定义底色覆盖（阅读页自定义主题色板用；-1 表示按 selected 派生） */
  @Prop bgOverride: number = -1;
  /** 自定义文字色覆盖（阅读页自定义主题色板用；-1 表示按 selected 派生） */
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

  build() {
    Text(this.label)
      .fontSize(APP_CHIP_FONT_SIZE)
      .fontWeight(this.selected ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.fgOverride >= 0 ? this.fgOverride : appChipFg(this.selected, this.colors))
      .backgroundColor(this.bgOverride >= 0 ? this.bgOverride : appChipBg(this.selected, this.colors))
      .height(APP_CHIP_HEIGHT)
      .borderRadius(HMOS_RADIUS_FULL)
      .padding({ left: APP_CHIP_PADDING_H, right: APP_CHIP_PADDING_H })
      .textAlign(TextAlign.Center)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .margin({
        left: this.marginLeft,
        top: this.marginTop,
        right: this.marginRight,
        bottom: this.marginBottom
      })
      .responseRegion({
        x: 0,
        y: (APP_CHIP_HEIGHT - HMOS_TOUCH_TARGET_MIN) / 2,
        width: '100%',
        height: HMOS_TOUCH_TARGET_MIN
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
