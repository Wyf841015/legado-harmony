/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/tabRow/AppTabRow.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/tabRow/CardTabRow.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/tabRow/PagerTabSync.kt（选中项与分页同步）
 *
 * 差异：
 *   · Compose 侧 AppTabRow 是 ScrollableTabRow + 四引擎分支，宽度按文字自适应、可横向滚动；
 *     鸿蒙侧做「等分固定项数」的分段控制器（Segmented Button 语义）：项数少时不需要滚动，
 *     等分也让滑动指示器的位移可以纯数值算出（槽宽 = 100% / 项数）；
 *   · 指示器：Compose 用 TabRow 内建的 animateTabIndicatorOffset；ArkUI 没有等价物，
 *     这里在 Stack 里叠一个等宽胶囊 + `translate` 百分比位移（百分比相对自身宽度，
 *     所以位移恰为 index × 槽宽），配合 `.animation()` 得到滑动效果；
 *   · 选中项用 @Link 双向绑定（页面里的 tab 下标可直接被组件改写，反之亦然）；
 *   · 文字宽度不参与测量：全部 layoutWeight(1) 等分，避免文字长短导致指示器错位；
 *   · 颜色全部取 theme token（surfaceContainerHighest 底 / secondaryContainer 指示器 /
 *     onSecondaryContainer 选中前景 / onSurfaceVariant 未选中前景），无硬编码色值。
 *
 * 用法：
 *   @State tabIndex: number = 0;
 *
 *   SegmentedControl({
 *     labels: ['书籍', '章节', '书签'],
 *     selectedIndex: $tabIndex,
 *     onChange: (e: SegmentChangeEvent) => { this.switchTab(e.index) },
 *   })
 */
import { TYPO_BODY } from '../theme/Typography';
import { SegmentButton, SegmentButtonOptions, SegmentButtonTextItem, ItemRestriction } from '@kit.ArkUI';
import { motionSpring } from '../theme/MotionSpring';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_FULL,
  MD3_RADIUS_SMALL,
  MD3_STATE_PRESS_OPACITY,
} from '../theme/ThemeTokens';

/** 控件高度（vp）：≥44 触控基线 */
const SEGMENT_HEIGHT: number = 44;
/** 指示器相对控件的外扩内缩量（vp）：留出 3vp 的内边距，胶囊才不会顶到边框 */
const SEGMENT_INDICATOR_INSET: number = 3;
/** 指示器滑动时长（ms） */
const SEGMENT_INDICATOR_DURATION: number = 200;  // 规范：Tab 切换属局部范围 200ms
/** 指示器阴影高度（vp） */
const SEGMENT_INDICATOR_ELEVATION: number = 2;
/** 指示器阴影不透明度 */
const SEGMENT_INDICATOR_SHADOW_OPACITY: number = 0.14;
/** 标签字号（fp） */
const SEGMENT_FONT_SIZE: number = TYPO_BODY;
/** 左右内边距（vp） */
const SEGMENT_PADDING_H: number = 4;
/** 控件禁用时不透明度（M3 disabled content 38%） */
const SEGMENT_DISABLED_OPACITY: number = 0.38;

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

/** 分段切换事件 */
export interface SegmentChangeEvent {
  /** 新的下标（从 0 开始） */
  index: number;
  /** 新下标对应的文案 */
  label: string;
  /** 变化前的下标 */
  previousIndex: number;
}

/**
 * 分段控制器（Tab 切换），带滑动指示器。
 *
 * 选中等分槽位后，指示器宽度 = 100% / 项数，位移 = index × 槽宽（百分比写法），
 * 因此既不用测量容器宽度，也不会因为容器宽度变化而错位。
 */
@Component
export struct SegmentedControl {
  /** 各段文案（单向输入：页面替换数组时组件跟着刷新） */
  @Prop labels: string[] = [];
  /** 当前选中下标（双向绑定） */
  @Link selectedIndex: number;
  /** 是否显示滑块指示器（false = 只靠文字颜色区分选中） */
  @Prop showIndicator: boolean = true;
  /** 是否可交互 */
  @Prop isEnabled: boolean = true;
  /** 分段内文字统一字号覆盖；<= 0 用默认字号 */
  @Prop fontSize: number = SEGMENT_FONT_SIZE;
  /** 控件高度覆盖；<= 0 用默认高度 */
  @Prop controlHeight: number = SEGMENT_HEIGHT;
  /** 当前色板（由页面按主题解析后传入，省略则走 defaultColors()） */
  /** @Prop：主题切换时色板是「换整个对象」，普通字段只在创建时赋值一次，不会跟着变（深色下会糊成一片） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 切换回调（下标没变不回调） */
  onChange: (e: SegmentChangeEvent) => void = () => {
  };

  /** 按下态下标，-1 表示没有（只用于叠 state layer） */
  @State private pressedIndex: number = -1;

  /* ─────────── 以下为逻辑方法（都不叫 build） ─────────── */

  /** 段数（空数组返回 0，调用方需先判 0） */
  private segmentCount(): number {
    return this.labels.length;
  }

  /** 合法下标：越界/NaN 一律夹到 [0, count-1]；没有段时返回 -1 */
  private clampIndex(index: number): number {
    const count: number = this.segmentCount();
    if (count <= 0) {
      return -1;
    }
    if (!Number.isFinite(index)) {
      return 0;
    }
    const i: number = Math.floor(index);
    if (i < 0) {
      return 0;
    }
    return i > count - 1 ? count - 1 : i;
  }

  /** 实际生效的选中下标（@Link 越界时按夹取后的值渲染，不回写以免父组件抖动） */
  private activeIndex(): number {
    return this.clampIndex(this.selectedIndex);
  }

  /** 某段是否选中 */
  private isSelected(index: number): boolean {
    return index === this.activeIndex() && this.segmentCount() > 0;
  }

  /** 槽宽百分比字符串：等分 */
  private slotWidthPercent(): string {
    const count: number = this.segmentCount();
    if (count <= 0) {
      return '100%';
    }
    // 保留 2 位小数：33.3333% 这类长尾既没意义，也会让日志难读
    return `${Math.round(10000 / count) / 100}%`;
  }

  /** 指示器位移：百分比相对指示器自身宽度，所以 index × 100% 正好移动 index 个槽 */
  private indicatorTranslate(): string {
    const index: number = this.activeIndex();
    return `${index < 0 ? 0 : index * 100}%`;
  }

  /** 控件高度（<= 0 时回退默认） */
  private resolvedHeight(): number {
    return this.controlHeight > 0 ? this.controlHeight : SEGMENT_HEIGHT;
  }

  /** 指示器高度：控件高度扣掉上下内缩 */
  private indicatorHeight(): number {
    const h: number = this.resolvedHeight() - SEGMENT_INDICATOR_INSET * 2;
    return h > 0 ? h : 0;
  }

  /** 字号（<= 0 时回退默认） */
  private resolvedFontSize(): number {
    return this.fontSize > 0 ? this.fontSize : SEGMENT_FONT_SIZE;
  }

  /** 点击某段：不变就吞掉，变了才回写 + 回调 */
  private handleSelect(index: number): void {
    console.info('[SEG] handleSelect index=' + index + ' enabled=' + this.isEnabled +
      ' prev=' + this.activeIndex());
    this.pressedIndex = -1;
    if (!this.isEnabled) {
      return;
    }
    const target: number = this.clampIndex(index);
    const previous: number = this.activeIndex();
    if (target < 0 || target === previous) {
      return;
    }
    this.selectedIndex = target;
    const event: SegmentChangeEvent = {
      index: target,
      label: this.labels[target],
      previousIndex: previous,
    };
    this.onChange(event);
  }

  /** 按下态：只记录按下的那一段 */
  private updatePressed(index: number): void {
    if (!this.isEnabled) {
      this.pressedIndex = -1;
      return;
    }
    this.pressedIndex = index;
  }

  /** 段底色：按下叠 state layer，其余全透明（alpha=0 的 token 色，避免引入色值字面量） */
  private segmentBackground(index: number): number {
    if (this.pressedIndex === index && !this.isSelected(index)) {
      return Md3ColorScheme.withAlpha(this.colors.onSurface, MD3_STATE_PRESS_OPACITY);
    }
    return Md3ColorScheme.withAlpha(this.colors.onSurface, 0);
  }

  /** 段文字色：选中用 onSecondaryContainer，未选中用 onSurfaceVariant */
  private labelColor(index: number): number {
    if (!this.isEnabled) {
      return Md3ColorScheme.withAlpha(this.colors.onSurfaceVariant, SEGMENT_DISABLED_OPACITY);
    }
    return this.isSelected(index) ? this.colors.onSecondaryContainer : this.colors.onSurfaceVariant;
  }

  /** 指示器底色 */
  private indicatorColor(): number {
    return this.colors.secondaryContainer;
  }

  /** 指示器投影色 */
  private indicatorShadowColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, SEGMENT_INDICATOR_SHADOW_OPACITY);
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  @Builder
  indicatorView() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 空文本当「着色胶囊」用：ArkUI 里 Text 是叶子组件，
      // 能直接吃 width/height/backgroundColor/borderRadius，不需要再套容器
      Text('')
        .width(this.slotWidthPercent())
        .height(this.indicatorHeight())
        .backgroundColor(this.indicatorColor())
        .borderRadius(MD3_RADIUS_FULL)
        .translate({ x: this.indicatorTranslate() })
        .shadow({
          radius: SEGMENT_INDICATOR_ELEVATION,
          color: this.indicatorShadowColor(),
          offsetX: 0,
          offsetY: SEGMENT_INDICATOR_ELEVATION / 2,
        })
        // 指示器滑动换成弹簧：离散段位切换，过冲表现为「吸附回弹」，正是分段控件的常见手感。
        .animation({ duration: SEGMENT_INDICATOR_DURATION, curve: motionSpring() })
    }
    .width('100%')
    .height('100%')
    .padding(SEGMENT_INDICATOR_INSET)
  }

  @Builder
  labelsView() {
    Row() {
      ForEach(this.labels, (label: string, index: number) => {
        Text(label)
          .layoutWeight(1)
          .height('100%')
          .fontSize(this.resolvedFontSize())
          .fontColor(this.labelColor(index))
          .fontWeight(this.isSelected(index) ? FontWeight.Medium : FontWeight.Normal)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .borderRadius(MD3_RADIUS_SMALL)
          .backgroundColor(this.segmentBackground(index))
          .accessibilityDescription(this.labels[index])
      .stateStyles({
        pressed: { opacity: 0.6 },
        disabled: { opacity: 0.4 }
      })
      // 第二层①：与底部导航同一套原生点击缩放反馈。
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick(() => {
        this.handleSelect(index);
      })
          .hoverEffect(HoverEffect.Highlight)
          .onTouch((event: TouchEvent) => {
            if (event.type === TouchType.Down) {
              this.updatePressed(index);
            } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
              this.updatePressed(-1);
            }
          })
      }, (label: string, index: number) => `${index}-${label}`)
    }
    .width('100%')
    .height('100%')
    .alignItems(VerticalAlign.Center)
  }
  /** 系统 SegmentButton 的选中下标数组（框架要求数组形态） */
  @State private selectedIndexes: number[] = [0];

  aboutToAppear(): void {
    const i: number = this.clampIndex(this.selectedIndex);
    this.selectedIndexes = i >= 0 ? [i] : [0];
  }

  @Builder
  systemSegments() {
    SegmentButton({
      options: SegmentButtonOptions.tab({
        buttons: this.buttonsTuple(),
        // 系统 SegmentButton 默认选中底是系统浅灰（强制深色下变成 #E5E5E5 亮块），
        // 显式接主题 token，保持鸿蒙原生形态的同时深浅主题都协调。
        backgroundColor: this.colors.surfaceContainerLow,
        selectedBackgroundColor: this.colors.secondaryContainer,
        fontColor: this.colors.onSurfaceVariant,
        selectedFontColor: this.colors.onSecondaryContainer,
      }),
      selectedIndexes: this.selectedIndexes,
      onItemClicked: (index: number) => {
        this.handleSelect(index);
        this.selectedIndexes = [index];
      }
    })
      .width('100%')
      .opacity(this.isEnabled ? 1 : SEGMENT_DISABLED_OPACITY)
  }

  /**
   * labels → 系统 SegmentButton 的按钮元组。
   * 框架的 ItemRestriction 上限是 5 段（[T,T,T?,T?,T?]），超出部分不再展示。
   */
  private buttonsTuple(): ItemRestriction<SegmentButtonTextItem> {
    const l0: string = this.labels.length > 0 ? this.labels[0] : '';
    const l1: string = this.labels.length > 1 ? this.labels[1] : '';
    const l2: string = this.labels.length > 2 ? this.labels[2] : '';
    const l3: string = this.labels.length > 3 ? this.labels[3] : '';
    const l4: string = this.labels.length > 4 ? this.labels[4] : '';
    const n: number = this.labels.length;
    if (n >= 5) {
      return [{ text: l0 }, { text: l1 }, { text: l2 }, { text: l3 }, { text: l4 }];
    }
    if (n === 4) {
      return [{ text: l0 }, { text: l1 }, { text: l2 }, { text: l3 }];
    }
    if (n === 3) {
      return [{ text: l0 }, { text: l1 }, { text: l2 }];
    }
    return [{ text: l0 }, { text: l1 }];
  }

  build() {
    Column() {
      this.systemSegments()
    }
    .width('100%')
    .height(this.resolvedHeight())
  }
}
