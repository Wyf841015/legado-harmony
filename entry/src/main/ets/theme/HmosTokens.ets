/**
 * HarmonyOS 7 设计规范 Token 层（本工程 UI 的**唯一数值来源**）。
 *
 * 来源：developer.huawei.com `doccenter-ux-design`（2026-11 抓取）
 *   · 色彩  color-0000001776857164（宇宙蓝 / 雪域灰、三层 Token、四级文本透明度）
 *   · 文本排版 typography-0000002622688363（Display/Title/Subtitle/Body/Caption 阶梯）
 *   · 圆角  corner-radius-parameter-0000002556468705（4 / 8 / 16 / 20 / 32vp，层级正相关）
 *   · 间隔  interval-parameter-0000002562577161（8vp 网格；手机左右 16 / 顶 36 / 底 28）
 *   · 布局  design-layout-basics-0000001795579413（vp/fp、8vp 网格、断点、栅格）
 *   · 动效  animation-attributes-0000001797117229（100/150/200/300/350ms + 标准/减速曲线）
 *   · 深色  dark-mode-0000001823255497（正文 >5:1、辅助 >3:1、控件背板 >2.2:1）
 *
 * 与 ThemeTokens.ets（Material 3 语义色）的关系：
 *   ThemeTokens 承载 **阅读器主题 / 10 套预设配色**（来自 legado 上游，逐字搬运，保持不动）；
 *   本文件承载 **应用外壳（书架/详情/设置/搜索…）的鸿蒙规范数值**。
 *   两者都不得在页面里硬编码色值/尺寸。
 *
 * ArkTS 约束：本文件只有常量与纯函数，不含 struct/@Builder，不 import ArkUI 组件。
 */

/* ═══════════════════════ 一、色彩 Token ═══════════════════════ */

/**
 * 基础色（ARGB，前两位透明度）。默认配色（HMOS）以陶土橙为主色、宇宙蓝为次色，背景为「雪域灰」。
 * 深色模式下同名 Token 对应不同数值 —— 页面统一通过 ThemeTokens / ResourceColorTokens
 * 拿随主题变化的语义色；这里的 number 形态供阅读器/动态计算等场景使用。
 */
export const HMOS_BRAND_LIGHT: number = 0xFFB25534;
export const HMOS_BRAND_DARK: number = 0xFFE8A184;
export const HMOS_WARNING_LIGHT: number = 0xFFE84026;
export const HMOS_WARNING_DARK: number = 0xFFD94838;
export const HMOS_ALERT_LIGHT: number = 0xFFED6F21;
export const HMOS_ALERT_DARK: number = 0xFFDB6B42;

/**
 * 全屏遮罩（scrim）配色 —— **不跟主题走**，所以不能塞进 ColorScheme。
 *
 * 遮罩的语义是「把下层内容压暗」，压暗只能用黑：换成主题色的话，
 * 浅色主题的浅色遮罩根本压不住内容，浮层会透出底下的字。
 *
 * 遮罩上的文字同理必须恒为白：浅色主题的正文色是深色，
 * 深色字压在黑遮罩上直接看不见（AboutPage 赞助浮层踩过）。
 *
 * 用法：`Md3ColorScheme.withAlpha(HMOS_SCRIM_BASE, 0.6)` 配透明度，
 * 别直接写 0x33000000 这种把 alpha 混进色值的魔数。
 */
export const HMOS_SCRIM_BASE: number = 0xFF000000;
/** 遮罩上一级文字（标题） */
export const HMOS_SCRIM_TEXT_PRIMARY: number = 0xFFFFFFFF;
/** 遮罩上二级文字（说明） */
export const HMOS_SCRIM_TEXT_SECONDARY: number = 0xCCFFFFFF;
/** 遮罩上三级文字（弱提示） */
export const HMOS_SCRIM_TEXT_TERTIARY: number = 0x99FFFFFF;

/**
 * 文本层级透明度（四级 + 高亮）。鸿蒙用「同一 Primary 色 × 不同透明度」表达层级，
 * 而不是给每级配一个固定灰 —— 这样才能随主题色一起变。
 */
export const HMOS_FONT_ALPHA_PRIMARY: number = 0xE5;    // #E5000000 / #FFFFFFFF
export const HMOS_FONT_ALPHA_SECONDARY: number = 0x99;  // #99000000 / #A9FFFFFF
export const HMOS_FONT_ALPHA_TERTIARY: number = 0x66;   // #66000000 / #66FFFFFF
export const HMOS_FONT_ALPHA_FOURTH: number = 0x33;     // #33000000 / #33FFFFFF
export const HMOS_FONT_ALPHA_ON_SECONDARY: number = 0xA9; // 深色反色二级

/** 深色模式文本实际取值（页面资源用，这里给阅读器等算色场景） */
export const HMOS_FONT_PRIMARY_LIGHT: number = 0xE5000000;
export const HMOS_FONT_PRIMARY_DARK: number = 0xFFFFFFFF;
export const HMOS_FONT_SECONDARY_LIGHT: number = 0x99000000;
export const HMOS_FONT_SECONDARY_DARK: number = 0xA9FFFFFF;
export const HMOS_FONT_TERTIARY_LIGHT: number = 0x66000000;
export const HMOS_FONT_TERTIARY_DARK: number = 0x66FFFFFF;
export const HMOS_FONT_FOURTH_LIGHT: number = 0x33000000;
export const HMOS_FONT_FOURTH_DARK: number = 0x33FFFFFF;
export const HMOS_FONT_EMPHASIZE_LIGHT: number = 0xFFB25534;
export const HMOS_FONT_EMPHASIZE_DARK: number = 0xFFE8A184;

/** 交互事件层不透明度（按压/悬浮/选中/禁用） */
export const HMOS_INTERACTIVE_PRESSED: number = 0x1A;   // 10%
export const HMOS_INTERACTIVE_HOVER: number = 0x14;     // 8%
export const HMOS_INTERACTIVE_FOCUS: number = 0x1A;
export const HMOS_INTERACTIVE_DISABLE: number = 0x0D;   // 5%
export const HMOS_INTERACTIVE_SELECT: number = 0x1F;    // 12%

/* ═══════════════════════ 二、字号阶梯（fp）═══════════════════════ */

/**
 * phone 档位。ArkUI 里 fontSize 传 number 默认单位是 fp，随系统字体缩放。
 * 规则：**只允许用这些档位**，不要出现 11 / 13 / 15 这类随手值。
 */
export const HMOS_FONT_DISPLAY_L: number = 56;
export const HMOS_FONT_DISPLAY_M: number = 48;
export const HMOS_FONT_DISPLAY_S: number = 38;
export const HMOS_FONT_TITLE_L: number = 30;
export const HMOS_FONT_TITLE_M: number = 24;
export const HMOS_FONT_TITLE_S: number = 20;
export const HMOS_FONT_SUBTITLE_L: number = 18;
export const HMOS_FONT_SUBTITLE_M: number = 16;
export const HMOS_FONT_SUBTITLE_S: number = 14;
export const HMOS_FONT_BODY_L: number = 16;
export const HMOS_FONT_BODY_M: number = 14;
export const HMOS_FONT_BODY_S: number = 12;
export const HMOS_FONT_CAPTION_L: number = 12;
export const HMOS_FONT_CAPTION_M: number = 10;

/** 字重（对应 FontWeight 语义）：Title=Bold、Subtitle=Medium、Body_M/S=Regular、Display=Light */
export const HMOS_WEIGHT_DISPLAY: number = 300;
export const HMOS_WEIGHT_TITLE: number = 700;
export const HMOS_WEIGHT_SUBTITLE: number = 500;
export const HMOS_WEIGHT_BODY: number = 400;

/* ═══════════════════════ 三、圆角（vp，层级正相关）═══════════════════════ */

/** 标签、角标、小型状态标识 */
export const HMOS_RADIUS_TAG: number = 4;
/** 图片、图标、小容器、列表内模块、基础功能控件 */
export const HMOS_RADIUS_SMALL: number = 8;
/** 通知卡片、普通卡片、内容容器、中型面板 */
export const HMOS_RADIUS_CARD: number = 16;
/** 按钮、菜单、选项卡、功能入口、高频交互控件 */
export const HMOS_RADIUS_BUTTON: number = 20;
/** 半模态、大型弹出框、顶层浮层 */
export const HMOS_RADIUS_SHEET: number = 32;
/** 胶囊（仅用于需要完全圆头的控件，如标签、开关轨道） */
export const HMOS_RADIUS_FULL: number = 999;

/* ═══════════════════════ 四、间隔（8vp 网格）═══════════════════════ */

/** 屏幕左右边缘（手机 16vp） */
export const HMOS_MARGIN_SIDE: number = 16;
/** 屏幕顶部边缘（手机 36vp） */
export const HMOS_MARGIN_TOP: number = 36;
/** 屏幕底部边缘（手机 28vp） */
export const HMOS_MARGIN_BOTTOM: number = 28;

/** 卡片之间 */
export const HMOS_GAP_CARD: number = 12;
/** 有明显边界元素之间 */
export const HMOS_GAP_LARGE: number = 16;
/** 无明显边界元素之间 */
export const HMOS_GAP_NORMAL: number = 8;
/** 更紧密（图标与文字） */
export const HMOS_GAP_TIGHT: number = 4;
/** 主次文本上下间距 */
export const HMOS_GAP_TEXT_V: number = 2;
/** 主次文本左右间距 */
export const HMOS_GAP_TEXT_H: number = 8;
/** 区块之间（卡片组、表单组） */
export const HMOS_GAP_SECTION: number = 24;
/** 大区块之间 */
export const HMOS_GAP_BLOCK: number = 32;

/** 最小触控热区（鸿蒙无障碍基线 44vp） */
export const HMOS_TOUCH_TARGET_MIN: number = 44;

/* ═══════════════════════ 五、组件规格 ═══════════════════════ */

/** 标题栏单行高度（系统默认 56vp） */
export const HMOS_TITLE_BAR_HEIGHT: number = 56;
/** 强调型标题栏（带大标题）112vp */
export const HMOS_TITLE_BAR_HEIGHT_LARGE: number = 112;
/** 列表项最小高度（单行 56 / 双行 72，这里给单行基线） */
export const HMOS_LIST_ITEM_MIN_HEIGHT: number = 56;
/** 按钮标准高度（大 40 / 常规 36 / 小 28；主操作用 40） */
export const HMOS_BUTTON_HEIGHT_LARGE: number = 40;
export const HMOS_BUTTON_HEIGHT_NORMAL: number = 36;
export const HMOS_BUTTON_HEIGHT_SMALL: number = 28;
/** 图标标准尺寸 */
export const HMOS_ICON_SIZE_SMALL: number = 16;
export const HMOS_ICON_SIZE_NORMAL: number = 24;
export const HMOS_ICON_SIZE_LARGE: number = 32;

/* ── 官方组件硬数值（2026-11 从 doccenter-ux-design 正文核对）── */

/** 工具栏高度：官方「工具栏」页明确 52vp（不是 56，56 是标题栏） */
export const HMOS_TOOLBAR_HEIGHT: number = 52;
/** 菜单宽度：手机泛手机统一固定 224vp；电脑最小 224vp、不得低于 64vp */
export const HMOS_MENU_WIDTH: number = 224;
/** 即时反馈（Toast）文本上下左右安全距离 10vp，最多 3 行 */
export const HMOS_TOAST_SAFE_PADDING: number = 10;
export const HMOS_TOAST_MAX_LINES: number = 3;
/** 即时操作（Snackbar）距底部导航条 92vp；有底部页签时距页签 16vp */
export const HMOS_SNACKBAR_OFFSET_NAV_BAR: number = 92;
export const HMOS_SNACKBAR_OFFSET_TAB_BAR: number = 16;
/** 数据可视化条（占比数据条）圆角 4vp */
export const HMOS_DATA_BAR_RADIUS: number = 4;
/** 按钮/分段按钮在窗口化场景下的最大宽度（容器宽 − 两侧 16vp） */
export const HMOS_BUTTON_MAX_WIDTH: number = 448;
/** 对话框最大宽度（超过 400vp 不再跟随拉伸）与最大高度系数 */
export const HMOS_DIALOG_MAX_WIDTH: number = 400;
export const HMOS_DIALOG_MAX_HEIGHT_RATIO: number = 0.9;
/** 悬浮式底部页签：内容高 64vp、左右各留 16vp、距手势条 12vp、整条满圆角 */
export const HMOS_NAV_FLOAT_HEIGHT: number = 64;
export const HMOS_NAV_FLOAT_SIDE_MARGIN: number = 24;
/** 底部间距：手势条本身有安全区，这里只补一点点，太大会显得整条飘在半空 */
export const HMOS_NAV_FLOAT_BOTTOM_GAP: number = 10;
/** 悬浮导航条占据的纵向空间（内容区末尾要留这么多，否则最后一项被压住） */
export const HMOS_NAV_FLOAT_RESERVED: number = 76;

/** 底部页签高度：平铺式 48vp / 悬浮式 56vp（HarmonyOS 6.1 起两种形态） */
export const HMOS_TAB_BAR_HEIGHT_PLAIN: number = 48;
export const HMOS_TAB_BAR_HEIGHT_FLOATING: number = 56;
/** 标题栏渐变模糊层比标题栏最底边高 32vp；底部页签渐变层比内容顶边高 16vp */
export const HMOS_HEADER_FADE_EXTEND: number = 32;
export const HMOS_TABBAR_FADE_EXTEND: number = 16;
/** 系统导航条避让：底部提供 28vp 抬高 */
export const HMOS_NAV_BAR_INSET: number = 28;

/* ═══════════════════════ 六、动效（时长 ms / 曲线）═══════════════════════ */

/** 简单动效（仅颜色变化） */
export const HMOS_DURATION_SIMPLE: number = 100;
/** 小范围运动（开关、图标） */
export const HMOS_DURATION_SMALL: number = 150;
/** 局部范围（删除一条列表项） */
export const HMOS_DURATION_LOCAL: number = 200;
/** 复杂动效（旋转、多段） */
export const HMOS_DURATION_COMPLEX: number = 300;
/** 全屏范围（打开大图、页面转场） */
export const HMOS_DURATION_FULLSCREEN: number = 350;

/**
 * 标准曲线 cubic-bezier(0.40, 0.00, 0.20, 1.00) —— 前后静止、峰值在中段。
 * ArkUI 的 `Curve.FastOutSlowIn` 即该贝塞尔，页面用 Curve 枚举即可；
 * 需要显式贝塞尔时用 @ohos.curves 的 cubicBezierCurve(0.40, 0, 0.20, 1)。
 */
export const HMOS_CURVE_STANDARD_X1: number = 0.40;
export const HMOS_CURVE_STANDARD_Y1: number = 0.00;
export const HMOS_CURVE_STANDARD_X2: number = 0.20;
export const HMOS_CURVE_STANDARD_Y2: number = 1.00;

/** 减速曲线 cubic-bezier(0.00, 0.00, 0.40, 1.00) —— 起始即峰值，用于新出现元素（弹框） */
export const HMOS_CURVE_DECELERATE_X1: number = 0.00;
export const HMOS_CURVE_DECELERATE_Y1: number = 0.00;
export const HMOS_CURVE_DECELERATE_X2: number = 0.40;
export const HMOS_CURVE_DECELERATE_Y2: number = 1.00;

/* ═══════════════════════ 七、栅格 / 断点 ═══════════════════════ */

/**
 * 断点（vp）—— 对齐官方「一多」五档：
 *   xs < 320（分屏超窄 / 穿戴）· sm 320–600（手机竖屏）· md 600–840（折叠展开、平板竖屏）
 *   lg 840–1440（平板横屏）· xl ≥ 1440（PC / 超大屏）
 * 区间左闭右开。
 */
export const HMOS_BREAKPOINT_XS: number = 320;
export const HMOS_BREAKPOINT_SM: number = 600;
export const HMOS_BREAKPOINT_MD: number = 840;
export const HMOS_BREAKPOINT_LG: number = 1080;
export const HMOS_BREAKPOINT_XL: number = 1440;

/** 栅格列数 */
export const HMOS_COLUMNS_PHONE: number = 4;
export const HMOS_COLUMNS_TABLET: number = 8;
export const HMOS_COLUMNS_DESKTOP: number = 12;

/** 栅格 gutter */
export const HMOS_GUTTER_PHONE: number = 8;
export const HMOS_GUTTER_TABLET: number = 12;
export const HMOS_GUTTER_DESKTOP: number = 16;

/**
 * 按窗口宽度取列数（响应式布局用；不要在页面里手写 if (width > 600) 判断多套逻辑）。
 */
export function hmosColumnsOf(windowWidthVp: number): number {
  if (windowWidthVp >= HMOS_BREAKPOINT_MD) {
    return HMOS_COLUMNS_DESKTOP;
  }
  if (windowWidthVp >= HMOS_BREAKPOINT_SM) {
    return HMOS_COLUMNS_TABLET;
  }
  return HMOS_COLUMNS_PHONE;
}

/**
 * 按窗口宽度取「等宽卡片网格」列数（封面/图标/卡片网格用）。
 * 与 hmosColumnsOf 的 4/8/12 栅格列区分：这里返回的是「几列等宽格子」。
 * 默认口径与订阅源网格一致：手机 3 / 折叠展开·平板竖 4 / 平板横屏 6。
 */
export function hmosGridColumnsOf(windowWidthVp: number, phone: number = 3,
  tablet: number = 4, desktop: number = 6): number {
  if (windowWidthVp >= HMOS_BREAKPOINT_MD) {
    return desktop;
  }
  if (windowWidthVp >= HMOS_BREAKPOINT_SM) {
    return tablet;
  }
  return phone;
}

/** 按窗口宽度取左右边缘间距 */
export function hmosMarginOf(windowWidthVp: number): number {
  if (windowWidthVp >= HMOS_BREAKPOINT_XL) {
    return 48;
  }
  if (windowWidthVp >= HMOS_BREAKPOINT_MD) {
    return 32;
  }
  if (windowWidthVp >= HMOS_BREAKPOINT_SM) {
    return 24;
  }
  if (windowWidthVp < HMOS_BREAKPOINT_XS) {
    // 分屏超窄：左右各 12，避免内容被挤成一条
    return 12;
  }
  return HMOS_MARGIN_SIDE;
}

/* ═══════════════════════ 八、对比度门槛（自检用）═══════════════════════ */

/** 正文文本最低对比度（浅色 4.5 / 深色 5.0） */
export const HMOS_CONTRAST_BODY_LIGHT: number = 4.5;
export const HMOS_CONTRAST_BODY_DARK: number = 5.0;
/** 大字号 / 辅助文本 */
export const HMOS_CONTRAST_LARGE_TEXT: number = 3.0;
/** 可交互控件背板 vs 背景 */
export const HMOS_CONTRAST_CONTROL_BACKPLATE: number = 2.2;
