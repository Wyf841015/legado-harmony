/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/AppSlider.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/settingItem/SliderSettingItem.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/AppVerticalSlider.kt（同套取值语义）
 *
 * 差异：
 *   · Compose 侧 AppSlider 是「四引擎分支 + Material Slider 内建气泡」；ArkUI 的 Slider 气泡
 *     （showTips）样式不可定制、也不便叠主题色，所以这里自绘轨道 + 拇指 + 数值气泡，
 *     数值格式化（小数位、后缀）完全由本组件负责；
 *   · Compose 的 valueRange: ClosedFloatingPointRange + steps → min / max / step；
 *     另外补了 legado 里靠调用方四舍五入实现的「吸附」：snapToStep（按步长量化）+ 
 *     ticks / snapToTicks（松手吸附到预设刻度，如字号档位 12/14/16/18）；
 *   · 手势只挂在轨道那一条 44vp 高的横条上，且限定 PanDirection.Horizontal ——
 *     标题、气泡、上下空白都不吃触摸，避免与父级 Scroll 的竖向滑动抢事件
 *     （BottomSheet 就是踩过「整块面板挂手势」的坑）；
 *   · 气泡位置需要知道轨道真实宽度，用 onAreaChange 记录到 @State（trackWidth），
 *     位移计算全部落在普通方法里，因此这套数学是**能被静态检查覆盖**的；
 *   · 颜色全部取 theme token（surfaceVariant / primary / surface / onSurface /
 *     onSurfaceVariant / onPrimary），尺寸取 MD3_RADIUS_*，无硬编码色值。
 *
 * 用法：
 *   @State fontSize: number = 18;
 *
 *   AppSlider({
 *     value: $fontSize,
 *     title: '字号',
 *     min: 12,
 *     max: 36,
 *     step: 1,
 *     ticks: [12, 14, 16, 18, 20, 24, 30, 36],
 *     snapToTicks: true,
 *     suffix: 'sp',
 *     onChange: (e: SliderChangeEvent) => { this.applyFontSize(e.value) },
 *   })
 */
import { TYPO_BODY, TYPO_CAPTION } from '../theme/Typography';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_FULL,
  MD3_RADIUS_SMALL,
} from '../theme/ThemeTokens';

/** 轨道高度（vp） */
const SLIDER_TRACK_HEIGHT: number = 4;
/** 拇指直径（vp） */
const SLIDER_THUMB_SIZE: number = 20;
/** 拇指外圈描边宽度（vp）：用 surface 色描出与轨道的分离感 */
const SLIDER_THUMB_BORDER: number = 2;
/** 手势热区高度（vp）：整条 44vp 都能拖，但视觉轨道只有 4vp */
const SLIDER_TOUCH_HEIGHT: number = 44;
/** 数值气泡宽高（vp）：定宽才能纯数值算居中位移，不依赖文字测量 */
const SLIDER_BUBBLE_WIDTH: number = 56;
const SLIDER_BUBBLE_HEIGHT: number = 26;
/** 气泡与轨道之间的空隙（vp） */
const SLIDER_BUBBLE_GAP: number = 4;
/** 气泡字号 / 标题字号 / 右侧数值字号（fp） */
const SLIDER_BUBBLE_FONT_SIZE: number = TYPO_CAPTION;
const SLIDER_TITLE_FONT_SIZE: number = TYPO_BODY;
const SLIDER_VALUE_FONT_SIZE: number = TYPO_BODY;
/** 数值最多显示几位小数（防止 step=0.001 时气泡被撑爆） */
const SLIDER_MAX_DECIMALS: number = 3;
/** 禁用态不透明度（M3 disabled content 38%） */
const SLIDER_DISABLED_OPACITY: number = 0.38;
/** 轨道宽度变化的抖动阈值（vp）：小于它不更新，避免 onAreaChange 反复触发重绘 */
const SLIDER_WIDTH_EPSILON: number = 0.5;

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

/** 取值变更事件 */
export interface SliderChangeEvent {
  /** 当前值（已按 step 量化、已钳制在 [min, max]） */
  value: number;
  /** 归一化进度 0..1，页面画进度条/预览时直接用 */
  ratio: number;
  /** 是否由用户操作引起（当前恒为 true，留字段便于将来程序化赋值区分） */
  fromUser: boolean;
  /** true = 松手/点击后的最终值；false = 拖拽过程中的中间值 */
  finished: boolean;
}

/** 拖拽开始/结束事件（页面可据此延迟重负载操作，如实时预览排版） */
export interface SliderDragEvent {
  /** true = 手指按下开始拖拽 */
  dragging: boolean;
}

/**
 * 带数值气泡的滑块。
 *
 * 支持：步长量化（snapToStep）、预设刻度吸附（ticks + snapToTicks）、范围钳制、
 * 点轨道跳转、拖拽手柄跟手、拖拽中气泡跟随。
 */
@Component
export struct AppSlider {
  /** 当前值（双向绑定：拖拽/点击都会改写调用方的变量） */
  @Link value: number;
  /** 下界 */
  @Prop min: number = 0;
  /** 上界（<= min 时按 min 处理，避免除零） */
  @Prop max: number = 100;
  /** 步长；<= 0 表示连续取值（仅按显示位数取整） */
  @Prop step: number = 1;
  /** 是否按 step 量化取值 */
  @Prop snapToStep: boolean = true;
  /** 预设刻度（如字号档位）；配合 snapToTicks 使用 */
  @Prop ticks: number[] = [];
  /** 松手时是否吸附到最近的刻度 */
  @Prop snapToTicks: boolean = false;
  /** 吸附容差（占整个区间的比例）；<= 0 时不做吸附 */
  @Prop snapDistanceRatio: number = 0.03;
  /** 是否显示数值气泡 */
  @Prop showBubble: boolean = true;
  /** 是否常驻气泡（false = 只在拖拽中显示） */
  @Prop alwaysShowBubble: boolean = false;
  /** 数值后缀（如 'sp' / '%'） */
  @Prop suffix: string = '';
  /**
   * 显示缩放：内部值 × 该系数后再展示（默认 1）。
   * 典型场景：音量内部用 0..1，界面要显示「80%」——传 100 + suffix '%'，
   * 小数位数跟着 step × displayScale 走（0.05 → 缩放后 5，0 位小数）。
   */
  @Prop displayScale: number = 1;
  /** 标题；空串则不画标题行 */
  @Prop title: string = '';
  /** 是否可交互 */
  @Prop isEnabled: boolean = true;
  /** 强调色覆盖（省略用 colors.primary） */
  accentColor?: number;
  /** 当前色板（由页面按主题解析后传入，省略则走 defaultColors()） */
  /** @Prop：主题切换时色板是「换整个对象」，普通字段只在创建时赋值一次，不会跟着变（深色下会糊成一片） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 取值变更回调 */
  onChange: (e: SliderChangeEvent) => void = () => {
  };
  /** 拖拽开始/结束回调 */
  onDragStateChange: (e: SliderDragEvent) => void = () => {
  };

  /** 轨道实测宽度（vp），0 表示还没测到 */
  @State private trackWidth: number = 0;
  /** 是否正在拖拽（决定气泡显隐） */
  @State private dragging: boolean = false;
  /** 本次拖拽起始值：PanGesture 只给相对位移，得自己加基准 */
  private dragStartValue: number = 0;

  /* ─────────── 以下为逻辑方法（都不叫 build） ─────────── */

  /** 上界：max <= min 时退化成 min，避免区间为负导致归一化反相 */
  private effectiveMax(): number {
    return this.max > this.min ? this.max : this.min;
  }

  /** 区间宽度（> 0） */
  private rangeSpan(): number {
    const span: number = this.effectiveMax() - this.min;
    return span > 0 ? span : 1;
  }

  /** 钳制到 [min, max]；NaN/Infinity 一律回落到 min */
  private clampValue(v: number): number {
    if (!Number.isFinite(v)) {
      return this.min;
    }
    const hi: number = this.effectiveMax();
    if (v < this.min) {
      return this.min;
    }
    return v > hi ? hi : v;
  }

  /** 小数位数：按 step 的字面量判断（0.5 → 1 位，0.25 → 2 位） */
  private decimalsOf(n: number): number {
    const text: string = Math.abs(n).toString();
    const dot: number = text.indexOf('.');
    if (dot < 0) {
      return 0;
    }
    return text.length - dot - 1;
  }

  /** 显示保留的小数位数（受 SLIDER_MAX_DECIMALS 上限约束） */
  private displayDecimals(): number {
    const base: number = this.step > 0 ? this.step : 1;
    // 先按 displayScale 缩放再取小数位：0.05 × 100 = 5（先四舍五入消浮点尾数，否则会算成 15 位）
    const scaled: number = Math.round(base * this.displayScale * 1000000) / 1000000;
    const stepDecimals: number = this.decimalsOf(scaled);
    return stepDecimals > SLIDER_MAX_DECIMALS ? SLIDER_MAX_DECIMALS : stepDecimals;
  }

  /** 按显示位数四舍五入，消掉 0.30000000000000004 这类浮点尾数 */
  private fixed(v: number): number {
    const power: number = Math.pow(10, this.displayDecimals());
    return Math.round(v * power) / power;
  }

  /** 按 step 量化并钳制；snapToStep=false 时只做取整与钳制 */
  private quantize(raw: number): number {
    const clamped: number = this.clampValue(raw);
    if (!this.snapToStep || this.step <= 0) {
      return this.clampValue(this.fixed(clamped));
    }
    const steps: number = Math.round((clamped - this.min) / this.step);
    return this.clampValue(this.fixed(this.min + steps * this.step));
  }

  /** 最近的预设刻度；超出吸附容差、或没开吸附时原样返回 */
  private nearestTick(raw: number): number {
    if (!this.snapToTicks || this.ticks.length === 0) {
      return raw;
    }
    let best: number = this.ticks[0];
    let bestDistance: number = Math.abs(raw - best);
    for (let i = 1; i < this.ticks.length; i++) {
      const distance: number = Math.abs(raw - this.ticks[i]);
      if (distance < bestDistance) {
        best = this.ticks[i];
        bestDistance = distance;
      }
    }
    const tolerance: number = this.snapDistanceRatio > 0
      ? this.rangeSpan() * this.snapDistanceRatio
      : 0;
    return bestDistance <= tolerance ? best : raw;
  }

  /**
   * 松手/点按时的最终值：先看刻度吸附，再看步长量化。
   * 刻度命中时只做钳制（不再按 step 量化），否则刻度本身会被拉偏。
   */
  private snapOnRelease(raw: number): number {
    const tick: number = this.nearestTick(raw);
    if (tick !== raw) {
      return this.clampValue(this.fixed(tick));
    }
    return this.quantize(raw);
  }

  /** 归一化进度 0..1 */
  private ratioOf(v: number): number {
    const ratio: number = (this.clampValue(v) - this.min) / this.rangeSpan();
    if (!Number.isFinite(ratio)) {
      return 0;
    }
    if (ratio < 0) {
      return 0;
    }
    return ratio > 1 ? 1 : ratio;
  }

  /** 轨道实测宽度（未测到返回 0） */
  private measuredWidth(): number {
    return this.trackWidth > 0 ? this.trackWidth : 0;
  }

  /** 拇指可走的有效行程 = 轨道宽 - 拇指直径（拇指圆心不越界） */
  private usableWidth(): number {
    const usable: number = this.measuredWidth() - SLIDER_THUMB_SIZE;
    return usable > 0 ? usable : 0;
  }

  /** 已填充部分宽度百分比（含半个拇指，视觉上才对得齐圆心） */
  private filledWidthPercent(): string {
    const width: number = this.measuredWidth();
    if (width <= 0) {
      return '0%';
    }
    const filled: number = this.ratioOf(this.value) * this.usableWidth() + SLIDER_THUMB_SIZE / 2;
    const percent: number = filled / width * 100;
    return `${Math.round(percent * 100) / 100}%`;
  }

  /** 拇指左位移（vp） */
  private thumbOffsetX(): number {
    return this.ratioOf(this.value) * this.usableWidth();
  }

  /** 气泡左位移（vp）：以拇指圆心为中心，并夹在轨道范围内 */
  private bubbleOffsetX(): number {
    const width: number = this.measuredWidth();
    if (width <= 0) {
      return 0;
    }
    const center: number = this.ratioOf(this.value) * this.usableWidth() + SLIDER_THUMB_SIZE / 2;
    const x: number = center - SLIDER_BUBBLE_WIDTH / 2;
    const maxX: number = width - SLIDER_BUBBLE_WIDTH;
    if (x < 0) {
      return 0;
    }
    if (x > maxX) {
      return maxX > 0 ? maxX : 0;
    }
    return x;
  }

  /** 气泡是否可见 */
  private bubbleVisible(): boolean {
    if (!this.showBubble || !this.isEnabled) {
      return false;
    }
    return this.dragging || this.alwaysShowBubble;
  }

  /** 气泡/右侧数值的文字：定宽气泡里过长会被省略，所以先按位数收敛 */
  private formatValue(v: number): string {
    const decimals: number = this.displayDecimals();
    const rounded: number = this.fixed(v * this.displayScale);
    return decimals > 0 ? rounded.toFixed(decimals) : `${Math.round(rounded)}`;
  }

  /** 气泡文案 */
  private bubbleText(): string {
    return this.formatValue(this.value) + this.suffix;
  }

  /** 强调色：显式传了就用传入值 */
  private resolvedAccent(): number {
    const explicit: number | undefined = this.accentColor;
    return explicit !== undefined ? explicit : this.colors.primary;
  }

  /** 记录轨道宽度（含抖动过滤） */
  private updateTrackWidth(width: number): void {
    if (!Number.isFinite(width) || width <= 0) {
      return;
    }
    if (Math.abs(width - this.trackWidth) < SLIDER_WIDTH_EPSILON) {
      return;
    }
    this.trackWidth = width;
  }

  /** 写值 + 回调；值没变且不是最终值时不打扰页面 */
  private applyValue(next: number, finished: boolean): void {
    const clamped: number = this.clampValue(this.fixed(next));
    const changed: boolean = clamped !== this.value;
    if (changed) {
      this.value = clamped;
    }
    if (changed || finished) {
      this.emitChange(clamped, finished);
    }
  }

  /** 统一出口 */
  private emitChange(v: number, finished: boolean): void {
    const event: SliderChangeEvent = {
      value: v,
      ratio: this.ratioOf(v),
      fromUser: true,
      finished: finished,
    };
    this.onChange(event);
  }

  /** 拖拽状态切换（去重后回调） */
  private setDragging(dragging: boolean): void {
    if (this.dragging === dragging) {
      return;
    }
    this.dragging = dragging;
    const event: SliderDragEvent = { dragging: dragging };
    this.onDragStateChange(event);
  }

  /** 拖拽开始：记下基准值 */
  private beginDrag(): void {
    if (!this.isEnabled) {
      return;
    }
    console.info(`[AppSlider] drag-start '${this.title}' w=${Math.round(this.measuredWidth())}`);
    this.dragStartValue = this.value;
    this.setDragging(true);
  }

  /** 拖拽中：PanGesture 给的是相对位移，换算成区间上的增量 */
  private updateDrag(offsetX: number): void {
    if (!this.isEnabled) {
      return;
    }
    const usable: number = this.usableWidth();
    if (usable <= 0) {
      return;
    }
    const raw: number = this.dragStartValue + (offsetX / usable) * this.rangeSpan();
    this.applyValue(this.quantize(raw), false);
  }

  /** 拖拽结束/取消：按吸附规则落最终值 */
  private endDrag(): void {
    const finalValue: number = this.snapOnRelease(this.clampValue(this.value));
    this.applyValue(finalValue, true);
    this.setDragging(false);
  }

  /** 点轨道跳转：x 是相对轨道左边缘的 vp 坐标 */
  private handleTrackTap(x: number): void {
    if (!this.isEnabled) {
      return;
    }
    const width: number = this.measuredWidth();
    console.info(`[AppSlider] tap '${this.title}' x=${Math.round(x)} w=${Math.round(width)}`);
    if (width <= 0) {
      return;
    }
    const raw: number = this.min + (x / width) * this.rangeSpan();
    this.applyValue(this.snapOnRelease(this.quantize(raw)), true);
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  @Builder
  titleView() {
    Row() {
      Text(this.title)
        .layoutWeight(1)
        .fontSize(SLIDER_TITLE_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Text(this.bubbleText())
        .fontSize(SLIDER_VALUE_FONT_SIZE)
        .fontColor(this.resolvedAccent())
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  bubbleView() {
    Stack({ alignContent: Alignment.TopStart }) {
      Text(this.bubbleText())
        .width(SLIDER_BUBBLE_WIDTH)
        .height(SLIDER_BUBBLE_HEIGHT)
        .fontSize(SLIDER_BUBBLE_FONT_SIZE)
        .fontColor(this.colors.onPrimary)
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .backgroundColor(this.resolvedAccent())
        .borderRadius(MD3_RADIUS_SMALL)
        .translate({ x: this.bubbleOffsetX() })
    }
    .width('100%')
    .height(this.bubbleVisible() ? SLIDER_BUBBLE_HEIGHT + SLIDER_BUBBLE_GAP : 0)
  }

  @Builder
  trackView() {
    Stack({ alignContent: Alignment.Start }) {
      // 空文本当「着色块」：Text 是叶子组件，能直接吃宽高 + 圆角 + 底色；
      // 内容留空（不是空格）以免字形溢出 4vp 的轨道高度
      Text('')
        .width('100%')
        .height(SLIDER_TRACK_HEIGHT)
        .backgroundColor(this.colors.surfaceVariant)
        .borderRadius(MD3_RADIUS_FULL)

      Text('')
        .width(this.filledWidthPercent())
        .height(SLIDER_TRACK_HEIGHT)
        .backgroundColor(this.resolvedAccent())
        .borderRadius(MD3_RADIUS_FULL)

      Text('')
        .width(SLIDER_THUMB_SIZE)
        .height(SLIDER_THUMB_SIZE)
        .backgroundColor(this.resolvedAccent())
        .borderRadius(SLIDER_THUMB_SIZE / 2)
        .border({ width: SLIDER_THUMB_BORDER, color: this.colors.surface })
        .translate({ x: this.thumbOffsetX() })
    }
    .width('100%')
    .height(SLIDER_TOUCH_HEIGHT)
    .enabled(this.isEnabled)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.updateTrackWidth(Number(newValue.width));
    })
    .accessibilityDescription('点击轨道调节数值')
    .onClick((event: ClickEvent) => {
      this.handleTrackTap(event.x);
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(
      // 手势只挂这条轨道，且限定横向：标题/气泡/上下留白不吃触摸，
      // 父级 Scroll 的竖向滑动不会被抢走
      PanGesture({ fingers: 1, direction: PanDirection.Horizontal })
        .onActionStart(() => {
          this.beginDrag();
        })
        .onActionUpdate((event: GestureEvent) => {
          this.updateDrag(event.offsetX);
        })
        .onActionEnd(() => {
          this.endDrag();
        })
        .onActionCancel(() => {
          this.endDrag();
        })
    )
  }
  build() {
    Column() {
      if (this.title.length > 0) {
        Row() {
          Text(this.title)
            .fontSize(14)
            .fontColor(this.colors.onSurfaceVariant)
          Blank()
          Text(this.formatValue(this.value) + this.suffix)
            .fontSize(12)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .width('100%')
        .margin({ bottom: 4 })
      }

      // 系统组件：Slider（气泡提示由 showTips 提供，不再自绘 track/thumb/bubble）
      Slider({
        value: this.clampValue(this.value),
        min: this.min,
        max: this.effectiveMax(),
        step: this.snapToStep && this.step > 0 ? this.step : 0.0001,
        style: SliderStyle.OutSet
      })
        .width('100%')
        .selectedColor(this.resolvedAccent())
        .blockColor(this.resolvedAccent())
        .trackColor(this.colors.surfaceContainerHighest)
        .showTips(this.showBubble || this.alwaysShowBubble || this.dragging,
          this.formatValue(this.value) + this.suffix)
        .enabled(this.isEnabled)
        .onChange((v: number, mode: SliderChangeMode) => {
          const q: number = this.quantize(v);
          if (mode === SliderChangeMode.Begin) {
            this.setDragging(true);
            this.emitChange(q, false);
            return;
          }
          if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
            this.applyValue(this.snapOnRelease(q), true);
            this.setDragging(false);
            return;
          }
          this.applyValue(q, false);
        })
    }
    .width('100%')
    .opacity(this.isEnabled ? 1 : SLIDER_DISABLED_OPACITY)
  }
}
