/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/AccentColorButton.kt
 *              + app/src/main/java/io/legado/app/ui/config/readConfig/（阅读背景色 / 高亮色的色块选择）
 *              + app/src/main/java/io/legado/app/ui/theme/CustomColorScheme.kt（自定义配色的取色入口）
 *
 * 差异：
 *   · Compose 侧取色走 Material 的 ColorPicker 弹窗 / 预设色列表；鸿蒙侧没有等价弹窗，
 *     这里做「色块网格 + 最近使用」的纯展示型选择器：色板由页面给（阅读器背景色表、
 *     高亮色表都从各自配置里来），组件只负责渲染选中态与回传，
 *     最近使用列表用导出的 pushRecentColor() 由页面维护（组件不偷偷改数据）；
 *   · 选中态不画白色勾：勾的颜色如果写死就违反「不硬编码色值」，如果取主题前景色，
 *     在任意用户色块上又不保证对比度。这里改成「primary 描边 + primary 底/onPrimary 字的
 *     角标」，两个颜色都来自 token，任何色块上都读得出来；
 *   · 调色板为空时回退到「主题语义色派生的色板」，让组件在没配置时也不至于空着，
 *     而且派生色同样全部来自 token，不引入任何色值字面量；
 *   · 比较颜色时忽略 alpha（ARGB_MASK_ALPHA 取反做掩码）：阅读背景常带 alpha，
 *     但选中的是「同一个色」就应当显示选中态。
 *
 * 用法：
 *   @State bgColor: number = this.colors.surface;
 *
 *   ColorPicker({
 *     selectedColor: $bgColor,
 *     palette: this.readerBgPalette,
 *     recentColors: this.recentBgColors,
 *     onSelect: (e: ColorSelectEvent) => {
 *       this.applyBg(e.color);
 *       this.recentBgColors = pushRecentColor(this.recentBgColors, e.color, 8);
 *     },
 *   })
 */
import { TYPO_BODY } from '../theme/Typography';
import { foregroundOn } from '../theme/CustomThemeRegistry';
import { SemanticColors } from '../theme/SemanticColors';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_SMALL,
  ARGB_MASK_ALPHA,
} from '../theme/ThemeTokens';

/** 默认色块边长（vp）：6 列在 360vp 屏上刚好排满一行 */
const COLOR_PICKER_SWATCH_SIZE: number = 40;
/** 最近使用色块边长（vp）：比主色板小一号，视觉上从属 */
const COLOR_PICKER_RECENT_SWATCH_SIZE: number = 32;
/** 色块圆角（vp） */
const COLOR_PICKER_SWATCH_RADIUS: number = MD3_RADIUS_SMALL;
/** 色块之间的间距（vp） */
const COLOR_PICKER_SWATCH_GAP: number = 8;
/** 选中描边宽度（vp） */
const COLOR_PICKER_SELECTED_BORDER: number = 2;
/** 分组标题字号（fp） */
const COLOR_PICKER_TITLE_FONT_SIZE: number = TYPO_BODY;
/** 标题与色块网格之间的间距（vp） */
const COLOR_PICKER_TITLE_GAP: number = 8;
/** 禁用态不透明度（M3 disabled content 38%） */
const COLOR_PICKER_DISABLED_OPACITY: number = 0.38;
/** 默认最多保留几个最近使用色 */
const COLOR_PICKER_DEFAULT_MAX_RECENT: number = 8;
/**
 * 全局色板缓存键：P4 的主题切换把解析结果写进 AppStorage 的该键，
 * 组件在没收到显式 `colors` 时读它，从而不必每个调用点都传一遍色板。
 */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 未显式传入色板时的兜底：优先 AppStorage 里的全局色板，否则用 MD3 亮色基准 */
function defaultColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 颜色选中事件 */
export interface ColorSelectEvent {
  /** 选中的颜色（AARRGGBB 数值形态，可直接当 ResourceColor 用） */
  color: number;
  /** '#RRGGBB' 形态，页面要写配置/展示时直接用 */
  hex: string;
  /** true = 来自「最近使用」，false = 来自主色板 */
  fromRecent: boolean;
  /** 在对应列表中的下标（从 0 开始） */
  index: number;
}

/**
 * 把颜色插到最近使用列表最前面（已存在则先移除），并裁到 maxCount。
 * 纯函数：不修改入参，返回新数组 —— 页面把它赋值回自己的 @State 即可。
 */
export function pushRecentColor(list: number[], color: number, maxCount: number): number[] {
  const limit: number = maxCount > 0 ? maxCount : COLOR_PICKER_DEFAULT_MAX_RECENT;
  const out: number[] = [color];
  for (let i = 0; i < list.length; i++) {
    if (out.length >= limit) {
      break;
    }
    if (sameColorIgnoringAlpha(list[i], color)) {
      continue;
    }
    out.push(list[i]);
  }
  return out;
}

/** 忽略 alpha 的颜色相等判断（阅读背景色常带 alpha） */
export function sameColorIgnoringAlpha(a: number, b: number): boolean {
  return ((a & ~ARGB_MASK_ALPHA) >>> 0) === ((b & ~ARGB_MASK_ALPHA) >>> 0);
}

/**
 * 选中勾（✓），Canvas 绘制。
 *
 * 为什么不用现成的图标组件，一路试下来都不行：
 *   1) `HIcon('check')` → SymbolGlyph：字形自带 bearing，在 fontSize 框里不是几何居中，
 *      实测整体偏左上约 6vp，且不同系统版本字形会变；
 *   2) `Path` + commands：Shape 类组件既不吃 Stack 的 alignContent，也不吃 position，
 *      两笔各画各的、贴着色块左上角跑（两轮真机复现）；
 *   3) 两根 `rotate` 的 Column 拼：position 与 rotate 在 Stack 里叠加后仍有 ~5vp 漂移。
 * Canvas 的绘制坐标系原点就是组件自身左上角，与布局无关，坐标给多少画多少。
 * 组件尺寸 = 色块边长，Canvas 由 Stack 居中，所以归一化坐标 (0..1) 直接就是「相对色块」。
 */
@Component
struct SwatchCheckMark {
  /** 绘制框边长（vp），与色块边长一致 */
  @Prop markSize: number = COLOR_PICKER_SWATCH_SIZE;
  /** 勾的颜色（AARRGGBB），默认按浅色底取深墨 */
  @Prop markColor: number = SemanticColors.onColor(ThemeTokens.forDark(false).surface);
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);

  build() {
    Canvas(this.ctx)
      .width(this.markSize)
      .height(this.markSize)
      // 勾不该抢色块本身的点击：让它对事件透明
      .hitTestBehavior(HitTestMode.None)
      .onReady((): void => {
        this.drawMark();
      })
  }

  /**
   * 画勾：三个归一化点（起笔 → 拐点 → 收笔），圆头圆角。
   *
   * 取点原则：勾的 bbox（含 lineWidth/2 的圆帽外扩）中心必须落在 (0.5, 0.5)，
   * 否则视觉上会「偏左上」—— 勾本身左短右长，重心天然偏左下，只能靠 bbox 对齐，
   * 不能靠手感调。当前 bbox：x 0.19~0.81、y 0.26~0.74，中心正好 (0.5, 0.5)。
   * 勾宽占色块 62%：再大会糊满整个色块（74% 时真机上明显「太满」），
   * 再小则在 6 列小色块上分不清。
   */
  private drawMark(): void {
    const s: number = this.markSize;
    this.ctx.clearRect(0, 0, s, s);
    this.ctx.strokeStyle = this.markColor;
    this.ctx.lineWidth = s * 0.08;
    this.ctx.lineCap = 'round';
    this.ctx.lineJoin = 'round';
    this.ctx.beginPath();
    this.ctx.moveTo(s * 0.24, s * 0.50);
    this.ctx.lineTo(s * 0.44, s * 0.69);
    this.ctx.lineTo(s * 0.76, s * 0.31);
    this.ctx.stroke();
  }
}

/**
 * 颜色方块选择器：主色板网格 +（可选）最近使用行。
 *
 * 选中态由 `selectedColor` 决定（@Link，双向），点色块回写并触发 onSelect；
 * 组件自身不维护最近使用列表 —— 那属于页面/配置层的数据。
 */
@Component
export struct AppColorPicker {
  /** 当前选中的颜色（双向绑定） */
  @Link selectedColor: number;
  /** 主色板（单向输入：页面替换数组时组件跟着刷新） */
  @Prop palette: number[] = [];
  /** 最近使用色（单向输入） */
  @Prop recentColors: number[] = [];
  /** 是否显示最近使用行 */
  @Prop showRecent: boolean = true;
  /** 色块边长（vp）；<= 0 用默认值 */
  @Prop swatchSize: number = COLOR_PICKER_SWATCH_SIZE;
  /** 色块间距（vp） */
  @Prop swatchGap: number = COLOR_PICKER_SWATCH_GAP;
  /** 主色板标题；空串不画 */
  @Prop paletteTitle: string = '';
  /** 最近使用标题 */
  @Prop recentTitle: string = '最近使用';
  /** 主色板为空且不允许回退时显示的文案 */
  @Prop emptyText: string = '暂无可选颜色';
  /** 主色板为空时是否用主题语义色派生的色板兜底 */
  @Prop fallbackToThemePalette: boolean = true;
  /** 是否可交互 */
  @Prop isEnabled: boolean = true;
  /** 当前色板（由页面按主题解析后传入，省略则走 defaultColors()） */
  /** @Prop：主题切换时色板是「换整个对象」，普通字段只在创建时赋值一次，不会跟着变（深色下会糊成一片） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 颜色选中回调 */
  onSelect: (e: ColorSelectEvent) => void = () => {
  };

  /* ─────────── 以下为逻辑方法（都不叫 build） ─────────── */

  /**
   * 实际渲染的主色板：优先用页面给的 palette；
   * 为空且允许回退时，用主题语义色派生（全是 token，没有色值字面量）。
   */
  private resolvedPalette(): number[] {
    if (this.palette.length > 0) {
      return this.palette;
    }
    if (!this.fallbackToThemePalette) {
      return [];
    }
    const derived: number[] = [
      this.colors.primary,
      this.colors.secondary,
      this.colors.tertiary,
      this.colors.error,
      this.colors.primaryContainer,
      this.colors.secondaryContainer,
      this.colors.tertiaryContainer,
      this.colors.primaryFixedDim,
      this.colors.secondaryFixedDim,
      this.colors.tertiaryFixedDim,
      this.colors.surfaceVariant,
      this.colors.surfaceContainerHighest,
    ];
    return derived;
  }

  /** 是否有主色板（决定空态显隐） */
  private hasPalette(): boolean {
    return this.resolvedPalette().length > 0;
  }

  /** 是否显示最近使用行 */
  private recentVisible(): boolean {
    return this.showRecent && this.recentColors.length > 0;
  }

  /** 某颜色是否处于选中态（忽略 alpha 比较） */
  private isSelected(color: number): boolean {
    return sameColorIgnoringAlpha(this.selectedColor, color);
  }

  /** 色块边长（<= 0 回退默认） */
  private resolvedSwatchSize(): number {
    return this.swatchSize > 0 ? this.swatchSize : COLOR_PICKER_SWATCH_SIZE;
  }

  /** 最近使用色块的边长：比主色板小一号 */
  private recentSwatchSize(): number {
    const size: number = this.resolvedSwatchSize();
    const scaled: number = size - COLOR_PICKER_SWATCH_GAP;
    return scaled > 0 ? scaled : size;
  }

  /** 色块描边色：选中用 primary，未选中用透明（alpha=0 的 token 色） */
  private swatchBorderColor(color: number): number {
    return this.isSelected(color)
      ? this.colors.primary
      : Md3ColorScheme.withAlpha(this.colors.primary, 0);
  }

  /** 色块描边宽度 */
  private swatchBorderWidth(color: number): number {
    return this.isSelected(color) ? COLOR_PICKER_SELECTED_BORDER : 0;
  }

  /** 勾的颜色：按色块自身亮度取黑/白，浅色块（柠檬黄）与深色块（墨黑）上都读得出 */
  private checkInk(color: number): number {
    return foregroundOn(color);
  }

  /** 点色块：回写选中值 + 回传事件（含 hex，省得页面自己转） */
  private handleSelect(color: number, fromRecent: boolean, index: number): void {
    if (!this.isEnabled) {
      return;
    }
    this.selectedColor = color;
    const event: ColorSelectEvent = {
      color: color,
      hex: Md3ColorScheme.toRgbHex(color),
      fromRecent: fromRecent,
      index: index,
    };
    this.onSelect(event);
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  @Builder
  swatchView(color: number, size: number, fromRecent: boolean, index: number) {
    Stack({ alignContent: Alignment.Center }) {
      // 色块本体：空文本当着色块（Text 是叶子组件，宽高/圆角/底色都能直接吃）
      Text('')
        .width(size)
        .height(size)
        .backgroundColor(color)
        .borderRadius(COLOR_PICKER_SWATCH_RADIUS)
        .border({
          width: this.swatchBorderWidth(color),
          color: this.swatchBorderColor(color),
        })

      if (this.isSelected(color)) {
        // 选中勾：Canvas 绘制，坐标原点即组件左上角，绝对居中（见 SwatchCheckMark 注释）。
        // 颜色按色块亮度取黑/白（foregroundOn）：柠檬黄上黑勾、墨黑上白勾，都读得出；
        // 原来用主题 primary 做圆底，选 Sora 时 primary 与色块同色，选中标识直接「消失」。
        SwatchCheckMark({ markSize: size, markColor: this.checkInk(color) })
      }
    }
    .width(size)
    .height(size)
    .margin({ right: this.swatchGap, bottom: this.swatchGap })
    .responseRegion({ x: -2, y: -2, width: size + 4, height: size + 4 })
    .onClick(() => {
      this.handleSelect(color, fromRecent, index);
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .width('100%')
      .fontSize(COLOR_PICKER_TITLE_FONT_SIZE)
      .fontColor(this.colors.onSurfaceVariant)
      .margin({ bottom: COLOR_PICKER_TITLE_GAP })
  }

  @Builder
  paletteGrid() {
    Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
      ForEach(this.resolvedPalette(), (color: number, index: number) => {
        this.swatchView(color, this.resolvedSwatchSize(), false, index)
      }, (color: number, index: number) => `p-${index}-${color}`)
    }
    .width('100%')
  }

  @Builder
  recentGrid() {
    Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
      ForEach(this.recentColors, (color: number, index: number) => {
        this.swatchView(color, this.recentSwatchSize(), true, index)
      }, (color: number, index: number) => `r-${index}-${color}`)
    }
    .width('100%')
  }

  build() {
    Column() {
      if (this.paletteTitle.length > 0) {
        this.sectionTitle(this.paletteTitle)
      }

      if (this.hasPalette()) {
        this.paletteGrid()
      } else {
        Text(this.emptyText)
          .width('100%')
          .fontSize(COLOR_PICKER_TITLE_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: COLOR_PICKER_TITLE_GAP })
      }

      if (this.recentVisible()) {
        this.sectionTitle(this.recentTitle)
        this.recentGrid()
      }
    }
    .width('100%')
    .opacity(this.isEnabled ? 1 : COLOR_PICKER_DISABLED_OPACITY)
  }
}
