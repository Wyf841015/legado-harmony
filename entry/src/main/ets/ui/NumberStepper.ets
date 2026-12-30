/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/ValueStepper.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/settingItem/InputSettingItem.kt（中间可输入）
 *              + app/src/main/java/io/legado/app/ui/widget/components/settingItem/SliderSettingItem.kt（字号等数值项用法）
 *
 * 差异：
 *   · Compose 侧 ValueStepper 是「两个 SmallOutlinedButton + 中间任意 content 插槽」，
 *     数值输入由调用方自己塞 TextField；鸿蒙侧把「± 中间可输入」做成一体：
 *     中间默认是只读数值，editable=true 时可点进去直接敲数字（回车/失焦提交，
 *     非法输入回滚到上一个合法值而不是留一坨乱码）；
 *   · 长按连续：Compose 侧靠 IconButton 的 onClick 只跳一格；这里补了
 *     「按下 delay 后开始连发，之后按 interval 反复」的定时器实现，
 *     并抑制长按抬手时那一次多余的 click（否则会多跳一格）；到边界自动停；
 *   · coerceIn(valueRange) 语义逐字保留：第一步只做 range 钳制（不强行对齐到
 *     step 的整数倍），与上游 ValueStepper 的 (value ± stepSize).coerceIn(range) 一致；
 *   · 按钮视觉 32vp 但用 responseRegion 把可点区域扩到 44vp，满足无障碍基线；
 *   · 颜色全部取 theme token（surfaceContainerHigh / onSurface / onSurfaceVariant /
 *     outlineVariant / primary / onSurface state layer），无硬编码色值。
 *
 * 用法：
 *   @State fontSize: number = 18;
 *
 *   NumberStepper({
 *     value: $fontSize,
 *     min: 12,
 *     max: 36,
 *     step: 1,
 *     suffix: 'sp',
 *     onChange: (e: StepperValueEvent) => { this.applyFontSize(e.value) },
 *   })
 */
import { TYPO_SUBTITLE, TYPO_BODY_L, TYPO_CAPTION } from '../theme/Typography';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_FULL,
  MD3_RADIUS_SMALL,
  MD3_TOUCH_TARGET_MIN,
} from '../theme/ThemeTokens';

/** 按钮视觉尺寸（vp）：比 44 触控基线小，靠 responseRegion 补齐可点区域 */
const STEPPER_BUTTON_SIZE: number = 32;
/** 可点区域相对视觉尺寸的外扩量（vp）：(32 + 6×2) = 44 */
const STEPPER_TOUCH_EXPAND: number = 6;
/** 中间数值区最小宽度（vp） */
const STEPPER_VALUE_MIN_WIDTH: number = 48;
/** 紧凑模式下「数值 + 后缀」区定宽（vp）：40 fp 最多 2 位数字，留足后缀与输入光标空间 */
const STEPPER_COMPACT_VALUE_WIDTH: number = 64;
/** ± / 数值字号（fp） */
const STEPPER_BUTTON_FONT_SIZE: number = TYPO_SUBTITLE;
const STEPPER_VALUE_FONT_SIZE: number = TYPO_BODY_L;
const STEPPER_SUFFIX_FONT_SIZE: number = TYPO_CAPTION;
/** 整行高度（vp） */
const STEPPER_HEIGHT: number = MD3_TOUCH_TARGET_MIN;
/** 行内边距（vp） */
const STEPPER_PADDING_H: number = 4;
/** 后缀与数值之间的间距（vp） */
const STEPPER_SUFFIX_GAP: number = 2;
/** 长按开始连发前的等待时长（ms） */
const STEPPER_REPEAT_DELAY_MS: number = 400;
/** 连发间隔（ms） */
const STEPPER_REPEAT_INTERVAL_MS: number = 80;
/** 默认步长（step <= 0 时兜底，避免原地不动） */
const STEPPER_DEFAULT_STEP: number = 1;
/** 数值最多显示几位小数（防止 step=0.001 时字数撑爆中间区） */
const STEPPER_MAX_DECIMALS: number = 3;
/** 禁用/不可用不透明度（M3 disabled content 38%） */
const STEPPER_DISABLED_OPACITY: number = 0.38;
/** 按钮字形 */
const STEPPER_MINUS_TEXT: string = '−';
const STEPPER_PLUS_TEXT: string = '+';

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

/** 取值变更来源 */
export enum StepperChangeSource {
  /** 点了一次 ± 按钮 */
  BUTTON = 0,
  /** 长按连发 */
  LONG_PRESS = 1,
  /** 中间输入框提交 */
  INPUT = 2,
}

/** 取值变更事件 */
export interface StepperValueEvent {
  /** 变更后的值（已按步长取整并钳制在 [min, max]） */
  value: number;
  /** 变更前的值 */
  previous: number;
  /** 变更来源 */
  source: StepperChangeSource;
}

/**
 * 数字步进器：− / 数值（可输入）/ + ，支持长按连续与范围钳制。
 */
@Component
export struct NumberStepper {
  /** 当前值（双向绑定） */
  @Link @Watch('onValueSynced') value: number;
  /** 下界 */
  @Prop min: number = 0;
  /** 上界（<= min 时按 min 处理） */
  @Prop max: number = 100;
  /** 步长；<= 0 时回退到 1 */
  @Prop step: number = 1;
  /** 小数位数；-1 = 由 step 的字面量自动推断（0.5 → 1 位） */
  @Prop decimalPlaces: number = -1;
  /** 数值后缀（如 'sp' / 'px' / '%'） */
  @Prop suffix: string = '';
  /** 是否允许点中间区域直接输入 */
  @Prop editable: boolean = true;
  /** 输入过程中是否实时提交（false = 回车/失焦才提交） */
  @Prop liveUpdate: boolean = false;
  /** 是否允许长按连发 */
  @Prop longPressRepeat: boolean = true;
  /**
   * 紧凑模式（默认 false）：中间数值区定宽而非 layoutWeight(1)。
   * 用于 AppListItem 尾随插槽等父容器给出无界宽度的场景——
   * 否则 layoutWeight(1) 会一路吃光剩余空间，把同行的 A+ / 按钮挤出屏幕。
   */
  @Prop compact: boolean = false;
  /** 长按开始连发的等待时长（ms） */
  @Prop repeatDelayMs: number = STEPPER_REPEAT_DELAY_MS;
  /** 连发间隔（ms） */
  @Prop repeatIntervalMs: number = STEPPER_REPEAT_INTERVAL_MS;
  /** 是否可交互 */
  @Prop isEnabled: boolean = true;
  /** 当前色板（由页面按主题解析后传入，省略则走 defaultColors()） */
  /** @Prop：主题切换时色板是「换整个对象」，普通字段只在创建时赋值一次，不会跟着变（深色下会糊成一片） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 取值变更回调（值没变不回调） */
  onChange: (e: StepperValueEvent) => void = () => {
  };

  /** 是否处于输入态（决定中间区显示草稿还是格式化值） */
  @State private editing: boolean = false;
  /** 输入草稿 */
  @State private editingText: string = '';
  /** 长按起手定时器 id */
  private repeatDelayTimer: number = -1;
  /** 长按连发定时器 id */
  private repeatTimer: number = -1;
  /** 当前连发方向 */
  private repeatDir: number = 0;

  /* ─────────── 以下为逻辑方法（都不叫 build） ─────────── */

  /** 上界：max <= min 时退化，避免区间为负 */
  private effectiveMax(): number {
    return this.max > this.min ? this.max : this.min;
  }

  /** 有效步长（step <= 0 时兜底，避免原地不动） */
  private stepSize(): number {
    return this.step > 0 ? this.step : STEPPER_DEFAULT_STEP;
  }

  /** 小数位数：显式指定优先，否则按 step 字面量推断 */
  private decimalsOf(n: number): number {
    const text: string = Math.abs(n).toString();
    const dot: number = text.indexOf('.');
    if (dot < 0) {
      return 0;
    }
    return text.length - dot - 1;
  }

  /** 实际显示的小数位数（受 STEPPER_MAX_DECIMALS 上限约束） */
  private displayDecimals(): number {
    const raw: number = this.decimalPlaces >= 0 ? this.decimalPlaces : this.decimalsOf(this.stepSize());
    return raw > STEPPER_MAX_DECIMALS ? STEPPER_MAX_DECIMALS : raw;
  }

  /** 按显示位数四舍五入，消掉浮点尾数 */
  private fixed(v: number): number {
    const power: number = Math.pow(10, this.displayDecimals());
    return Math.round(v * power) / power;
  }

  /** 钳制到 [min, max]；非有限值一律回落到当前值（不把 NaN 写进绑定值） */
  private clampValue(v: number): number {
    if (!Number.isFinite(v)) {
      return this.value;
    }
    const hi: number = this.effectiveMax();
    if (v < this.min) {
      return this.min;
    }
    return v > hi ? hi : v;
  }

  /** 显示用的数值文本：按小数位数格式化 */
  private formatValue(v: number): string {
    const decimals: number = this.displayDecimals();
    const rounded: number = this.fixed(v);
    return decimals > 0 ? rounded.toFixed(decimals) : `${Math.round(rounded)}`;
  }

  /** 中间区当前应显示的文本 */
  private displayValue(): string {
    return this.formatValue(this.value);
  }

  /** 中间输入框里的文本：输入态显示草稿，否则显示格式化值 */
  private inputText(): string {
    return this.editing ? this.editingText : this.displayValue();
  }

  /** 能否再减 */
  private canDecrease(): boolean {
    return this.isEnabled && this.value > this.min;
  }

  /** 能否再加 */
  private canIncrease(): boolean {
    return this.isEnabled && this.value < this.effectiveMax();
  }

  /**
   * 写值 + 回调：值没变（例如已在边界）就直接返回，避免页面收到噪声事件。
   */
  private setValue(next: number, source: StepperChangeSource): void {
    const clamped: number = this.clampValue(this.fixed(next));
    const previous: number = this.value;
    if (clamped === previous) {
      return;
    }
    this.value = clamped;
    // 按钮/长按改值时，若中间输入框仍处于编辑态，草稿也必须同步，否则 UI 仍显示旧值
    if (this.editing && source !== StepperChangeSource.INPUT) {
      this.editingText = this.displayValue();
    }
    const event: StepperValueEvent = {
      value: clamped,
      previous: previous,
      source: source,
    };
    this.onChange(event);
  }

  /** 走一步：与上游 (value ± stepSize).coerceIn(range) 一致，只钳制不对齐 */
  private applyDelta(dir: number, source: StepperChangeSource): void {
    if (!this.isEnabled || dir === 0) {
      return;
    }
    this.setValue(this.value + this.stepSize() * dir, source);
  }

  /** 输入态切换：进入时把当前值抄成草稿 */
  private handleEditChange(isEditing: boolean): void {
    if (!this.isEnabled) {
      this.editing = false;
      return;
    }
    if (isEditing) {
      this.editing = true;
      this.editingText = this.displayValue();
      return;
    }
    this.commitInput();
  }

  /**
   * 输入变化：草稿始终保留（否则光标位置会被格式化值打断）；
   * liveUpdate 时只对「合法数字」顺手提交一次，非法中间态（如 '-'、'1.'）留在草稿里。
   */
  private handleInputChange(text: string): void {
    if (!this.editing) {
      this.editing = true;
    }
    this.editingText = text;
    if (!this.liveUpdate) {
      return;
    }
    const trimmed: string = text.trim();
    if (trimmed.length === 0) {
      return;
    }
    const parsed: number = Number(trimmed);
    if (!Number.isFinite(parsed)) {
      return;
    }
    this.setValue(parsed, StepperChangeSource.INPUT);
  }

  /**
   * 提交草稿：空串 / 非数字一律回滚（不留乱码），合法值按步长取整 + 钳制后写入。
   */
  private commitInput(): void {
    const text: string = this.editingText.trim();
    this.editing = false;
    this.editingText = '';
    if (text.length === 0) {
      return;
    }
    const parsed: number = Number(text);
    if (!Number.isFinite(parsed)) {
      return;
    }
    this.setValue(parsed, StepperChangeSource.INPUT);
  }

  /**
   * @Watch：@Link 的值发生变化时被框架调用 —— 注意它**也会被本组件自己的写值触发**，所以：
   *   · 不能在这里 stopRepeat()：长按连发每跳一步都会写一次 value，
   *     那样第一次连发就会把自己打断；
   *   · 不能在这里清编辑草稿：liveUpdate 实时提交时同样会触发，会把用户正在敲的字抹掉。
   * 这里只做低风险兜底：非输入态下把已失效的草稿清掉。
   */
  private onValueSynced(changedPropertyName: string): void {
    if (changedPropertyName !== 'value') {
      return;
    }
    if (!this.editing) {
      this.editingText = '';
    }
  }

  /** 清掉两个定时器 */
  private stopRepeat(): void {
    if (this.repeatDelayTimer >= 0) {
      clearTimeout(this.repeatDelayTimer);
      this.repeatDelayTimer = -1;
    }
    if (this.repeatTimer >= 0) {
      clearInterval(this.repeatTimer);
      this.repeatTimer = -1;
    }
    this.repeatDir = 0;
  }

  /** 按下按钮：delay 之后开始连发，到边界自动停 */
  private beginRepeat(dir: number): void {
    if (!this.isEnabled) {
      return;
    }
    this.stopRepeat();
    // 按下立即走一步：不依赖 onClick/UP 结算（onTouch 中改状态或父滚动容器都可能吞掉 click/up）
    this.applyDelta(dir, StepperChangeSource.BUTTON);
    if (!this.longPressRepeat) {
      return;
    }
    this.repeatDir = dir;
    const delay: number = this.repeatDelayMs > 0 ? this.repeatDelayMs : STEPPER_REPEAT_DELAY_MS;
    this.repeatDelayTimer = setTimeout(() => {
      this.repeatDelayTimer = -1;
      if (this.repeatDir !== dir) {
        return;
      }
      this.applyDelta(dir, StepperChangeSource.LONG_PRESS);
      const interval: number = this.repeatIntervalMs > 0
        ? this.repeatIntervalMs
        : STEPPER_REPEAT_INTERVAL_MS;
      this.repeatTimer = setInterval(() => {
        const before: number = this.value;
        this.applyDelta(dir, StepperChangeSource.LONG_PRESS);
        if (this.value === before) {
          // 已到边界：停掉连发，免得空转
          this.stopRepeat();
        }
      }, interval);
    }, delay);
  }

  /** 抬手/取消：只清定时器；单步已在按下时结算 */
  private endTouch(): void {
    this.stopRepeat();
  }

  /** 按钮字形颜色：不可用方向按 38% 降透明度 */
  private buttonColor(dir: number): number {
    const available: boolean = dir < 0 ? this.canDecrease() : this.canIncrease();
    const base: number = this.colors.onSurface;
    return available ? base : Md3ColorScheme.withAlpha(base, STEPPER_DISABLED_OPACITY);
  }

  aboutToDisappear(): void {
    this.stopRepeat();
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  @Builder
  stepButton(dir: number, glyph: string) {
    Text(glyph)
      .width(STEPPER_BUTTON_SIZE)
      .height(STEPPER_BUTTON_SIZE)
      .fontSize(STEPPER_BUTTON_FONT_SIZE)
      .fontColor(this.buttonColor(dir))
      .textAlign(TextAlign.Center)
      .borderRadius(MD3_RADIUS_FULL)
      // 用 Color.Transparent 而不是 withAlpha(onSurface, 0)（后者在 ArkUI 数字色值上会渲染成黑实心圆）；
      // 按下反馈交给下面的 stateStyles opacity，避免在 onTouch Down 里改 @State 触发重绘打断触摸序列
      .backgroundColor(Color.Transparent)
      // 视觉 32vp、可点 44vp：只扩响应区，不改布局尺寸
      .responseRegion({
        x: -STEPPER_TOUCH_EXPAND,
        y: -STEPPER_TOUCH_EXPAND,
        width: STEPPER_BUTTON_SIZE + STEPPER_TOUCH_EXPAND * 2,
        height: STEPPER_BUTTON_SIZE + STEPPER_TOUCH_EXPAND * 2,
      })
      .accessibilityDescription(dir > 0 ? '增加数值' : '减少数值')
      .stateStyles({
        pressed: { opacity: 0.6 },
        disabled: { opacity: 0.4 }
      })
      // 直接走 onTouch Down 结算：不要 onClick（onTouch 更新状态或父滚动容器都会吞 click），
      // 也不要等 UP 才结算——按下即有反馈，即使父容器取消了手势也已经生效。
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) {
          this.beginRepeat(dir);
        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
          this.endTouch();
        }
      })
  }

  @Builder
  valueView() {
    Row() {
      Stack() {
        if (this.editable) {
          TextInput({ text: this.inputText() })
            .width('100%')
            .height('100%')
            .fontSize(STEPPER_VALUE_FONT_SIZE)
            .fontColor(this.colors.onSurface)
            .textAlign(TextAlign.Center)
            .caretColor(this.colors.primary)
            .backgroundColor(Color.Transparent)
            .padding(0)
            .borderRadius(0)
            .enterKeyType(EnterKeyType.Done)
            .onChange((text: string) => {
              this.handleInputChange(text);
            })
            .onSubmit(() => {
              this.commitInput();
            })
            .onEditChange((isEditing: boolean) => {
              this.handleEditChange(isEditing);
            })
        }
        // 非编辑态盖一层纯 Text 显示格式化值：TextInput 的 text 参数在部分 API 上
        // 不会随 @Link 变化立刻刷新，用 Text 保证 ±/长按改值后 UI 同步更新。
        // None 命中测试让点击穿透到下面的 TextInput 触发编辑。
        if (!this.editable || !this.editing) {
          Row() {
            Text(this.displayValue())
              .fontSize(STEPPER_VALUE_FONT_SIZE)
              .fontColor(this.colors.onSurface)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .hitTestBehavior(this.editable ? HitTestMode.None : HitTestMode.Default)
        }
      }
      .width(this.compact ? STEPPER_VALUE_MIN_WIDTH : '100%')
      .layoutWeight(this.compact ? 0 : 1)
      .height('100%')
      .constraintSize({ minWidth: STEPPER_VALUE_MIN_WIDTH })

      if (this.suffix.length > 0) {
        Text(this.suffix)
          .fontSize(STEPPER_SUFFIX_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ left: STEPPER_SUFFIX_GAP })
      }
    }
    .width(this.compact ? STEPPER_COMPACT_VALUE_WIDTH : '100%')
    .layoutWeight(this.compact ? 0 : 1)
    .height('100%')
    .constraintSize({ minWidth: STEPPER_VALUE_MIN_WIDTH })
    .alignItems(VerticalAlign.Center)
  }
  build() {
    // 自绘 Row 而不是系统 Counter：Counter 内部对子 Text 的布局不可控，
    // textAlign(Center) 不生效，数字会右偏并在多字符时被右侧按钮裁切。
    Row() {
      this.stepButton(-1, STEPPER_MINUS_TEXT)
      Divider()
        .vertical(true)
        .height(20)
        .color(this.colors.outlineVariant)
      this.valueView()
      Divider()
        .vertical(true)
        .height(20)
        .color(this.colors.outlineVariant)
      this.stepButton(1, STEPPER_PLUS_TEXT)
    }
    .height(STEPPER_HEIGHT)
    .padding({ left: STEPPER_PADDING_H, right: STEPPER_PADDING_H })
    .borderRadius(MD3_RADIUS_SMALL)
    .border({ width: 1, color: this.colors.outlineVariant })
    .backgroundColor(Color.Transparent)
    .alignItems(VerticalAlign.Center)
    .opacity(this.isEnabled ? 1 : STEPPER_DISABLED_OPACITY)
    .accessibilityText(this.suffix.length > 0 ? `数值${this.displayValue()}${this.suffix}` : `数值${this.displayValue()}`)
  }
}
