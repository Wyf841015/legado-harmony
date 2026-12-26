/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/modalBottomSheet/AppModalBottomSheet.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/modalBottomSheet/OptionSheet.kt
 *
 * 差异：
 *   · Compose 的 ModalBottomSheet 自带 Scaffold / window insets / 拖拽锚点；ArkUI 的 bindSheet 只能挂在
 *     具体节点上、且高度锚点由系统枚举（MEDIUM/LARGE/FIT_CONTENT）给定，没法「按内容 + 手指跟手」。
 *     因此这里自己画「遮罩 + 面板」，做成可直接放进页面 Stack 的普通组件：
 *     遮罩自己画（scrim + 透明度）、高度自己算（基础高度 ± 拖拽位移）、关闭走回调。
 *   · Compose 的 rememberBottomSheetState（Hidden / PartiallyExpanded / Expanded）→ 这里用
 *     `show`（由页面持有）+ `dragOffset`（数字，负=上拉变高）两个量表达，松手按阈值吸附：
 *     下拖超过 dragCloseThreshold 关闭，否则回弹到基础高度。
 *   · 圆角只做上两个角（对应 Compose 侧 ContinuousRoundedRectangle(32,32,0,0)）。
 *   · OptionSheet 的「标题 + 选项列表 + 取消」收敛成本组件的 items/onItemClick，选项之间用
 *     outlineVariant 分隔线，破坏性选项用 error 色。
 *   · 颜色全部取 theme token，无硬编码色值。
 *
 * 用法（放进页面最外层的 Stack，作为最后一层）：
 *
 *   Stack() {
 *     Column() { ...页面内容... }
 *     BottomSheet({
 *       show: this.sheetVisible,
 *       title: '选择书源',
 *       sheetHeight: 320,
 *       items: this.sourceItems,
 *       onItemClick: (id: string) => { this.pickSource(id) },
 *       onClose: () => { this.sheetVisible = false },
 *     })
 *   }
 */
import { TYPO_SUBTITLE, TYPO_BODY_L } from '../theme/Typography';
import { HIcon } from './HarmonyIcon';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import uiMaterial from '@ohos.arkui.uiMaterial';
import { curves, display } from '@kit.ArkUI';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_EXTRA_LARGE,
  MD3_TOUCH_TARGET_MIN,
  MD3_STATE_PRESS_OPACITY,
  MD3_ELEVATION_LEVEL3,
  MD3_ELEVATION_LEVEL2,
} from '../theme/ThemeTokens';

/** 遮罩不透明度：Material 3 模态遮罩规范值（scrim @ 32%） */
const MODAL_SCRIM_OPACITY: number = 0.32;
/** 拖拽把手尺寸与不透明度 */
const SHEET_HANDLE_WIDTH: number = 32;
const SHEET_HANDLE_HEIGHT: number = 4;
const SHEET_HANDLE_OPACITY: number = 0.4;
/** 拖拽把手的触控区高度（vp）：手势只挂在这里，宽高都够手指按得住 */
const SHEET_HANDLE_TOUCH_HEIGHT: number = 24;
/** 面板内容左右内边距（vp） */
const SHEET_PADDING_H: number = 16;
/** 标题区上下内边距 */
const SHEET_HEADER_PADDING_V: number = 12;
/** 选项行上下内边距 */
const SHEET_ITEM_PADDING_V: number = 14;
/** 面板最小高度（拖到最矮也不塌成一条） */
const SHEET_MIN_HEIGHT: number = 120;
/** 面板默认最大占屏比例 */
const SHEET_MAX_HEIGHT_RATIO: number = 0.88;
/** 关闭判定阈值（vp）：下拖超过它松手即关闭 */
const SHEET_DRAG_CLOSE_THRESHOLD: number = 96;
/** 上拉展开判定阈值（vp）：上拖超过它松手就停在最大高度 */
const SHEET_EXPAND_THRESHOLD: number = 48;
/** 下拖收起判定阈值（vp）：展开态下拖超过它松手回到基础高度 */
const SHEET_COLLAPSE_THRESHOLD: number = 24;
/** 拖拽手势识别的最小位移（vp） */
const SHEET_DRAG_SLOP: number = 5;
/** 动画时长（ms） */
const SHEET_ENTER_DURATION: number = 300;  // 规范：复杂/大面积浮层 300ms
const SHEET_EXIT_DURATION: number = 200;   // 规范：局部范围 200ms
const SHEET_SNAP_DURATION: number = 200;   // 规范：局部范围 200ms（曲线用 spring 手势回弹）
/** 弹簧动画参数（跟手感） */
const SHEET_SPRING_RESPONSE: number = 0.32;
const SHEET_SPRING_DAMPING: number = 0.86;
/** 取不到屏幕高度时的兜底（vp） */
const FALLBACK_SCREEN_HEIGHT_VP: number = 800;
/** 文案弱化不透明度：副标题 90%、禁用 38%（M3 disabled 规范值） */
const SHEET_DESCRIPTION_OPACITY: number = 0.9;
const SHEET_DISABLED_OPACITY: number = 0.38;
/** 选项副文案与标题的间距、分隔线粗细（vp） */
const SHEET_DESCRIPTION_GAP: number = 2;
const SHEET_DIVIDER_WIDTH: number = 0.5;
/** 字号（fp） */
const SHEET_TITLE_FONT_SIZE: number = TYPO_SUBTITLE;
const SHEET_ITEM_FONT_SIZE: number = TYPO_BODY_L;
/** 投影不透明度 */
const SHEET_SHADOW_OPACITY: number = 0.2;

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

/** 屏幕高度缓存（vp）：拖拽上限要用绝对数值算，不能只靠百分比字符串 */
let cachedScreenHeightVp: number = 0;

function screenHeightVp(): number {
  if (cachedScreenHeightVp > 0) {
    return cachedScreenHeightVp;
  }
  try {
    const info = display.getDefaultDisplaySync();
    cachedScreenHeightVp = px2vp(info.height);
  } catch (err) {
    console.error(`BottomSheet.screenHeightVp failed: ${JSON.stringify(err)}`);
    cachedScreenHeightVp = FALLBACK_SCREEN_HEIGHT_VP;
  }
  return cachedScreenHeightVp;
}

/** 底部弹层里的一个选项（对应 legado 的 SheetAction / OptionSheet 的列表项） */
export interface SheetActionItem {
  /** 稳定 id，点击时回传 */
  id: string;
  /** 选项文案 */
  title: string;
  /** 右侧补充说明，可省略 */
  description?: string;
  /** 破坏性操作（删除/清空）用 error 色 */
  destructive?: boolean;
  /** false = 置灰不可点 */
  enabled?: boolean;
}

/**
 * 通用底部弹层。
 *
 * 可见性由页面持有的 `show` 决定；面板本身可以：
 *   · 点遮罩关闭（dismissOnScrim）
 *   · 点头部关闭按钮关闭（showClose）
 *   · 拖把手那条触控区：下拖超过阈值关闭，下拖未过阈值回弹，上拉变高（最高 maxHeightRatio × 屏高）
 * 拖拽手势刻意只挂在把手的触控条上（不是整个面板）：面板正文是 Scroll，挂在面板上会和滚动抢事件。
 * 所有关闭路径都只调用 onClose()，不自己改 show（单向数据流：页面改 show）。
 */
@Component
export struct BottomSheet {
  /** 是否显示（页面持有；组件只读 + 回调，不反向赋值） */
  @Prop @Watch('onShowChanged') show: boolean = false;
  /** 标题，空串则不占头部 */
  @Prop title: string = '';
  /** 基础高度（vp）：也是初始停靠高度，上拉可在 maxHeightRatio 内继续变高 */
  sheetHeight: number = 360;
  /** 面板最大占屏比例 */
  maxHeightRatio: number = SHEET_MAX_HEIGHT_RATIO;
  /** 关闭判定阈值（vp） */
  dragCloseThreshold: number = SHEET_DRAG_CLOSE_THRESHOLD;
  /** 点遮罩是否关闭 */
  dismissOnScrim: boolean = true;
  /** 是否显示头部关闭按钮 */
  showClose: boolean = true;
  /** 底部安全区内边距（vp）：页面把 safeArea 底部高度传进来，避免压在导航条上 */
  bottomInset: number = 0;
  /** 选项列表：为空则不渲染该段（OptionSheet 形态）
   *  用 @Prop：页面替换整个数组时面板会跟着刷新（数组元素内部属性变化不观察，属 ArkUI 既定行为） */
  @Prop items: SheetActionItem[] = [];
  /** 当前色板（由页面按主题解析后传入，省略则走 defaultColors()） */
  /** @Prop：主题切换时色板是「换整个对象」，普通字段只在创建时赋值一次，不会跟着变（深色下会糊成一片） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /**
   * 面板配色跟随外部色板（阅读器「更多」面板用）：
   * 阅读页内容插槽（moreSheetContent）的文字/图标全部取阅读主题色（vm.textColor 等），
   * 若面板底色与材质仍按 App 深浅色走，「强制深色 App + 浅色阅读主题」时会出现
   * 深玻璃底 + 深色正文（反向「强制浅色 App + 月黑主题」则是浅底浅字）。
   * 开启后：材质赋色混入 panelBg、材质关闭时兜底不透明 panelBg、标题与关闭图标用 panelFg。
   * 默认 false：其它页面保持原有 App 色板行为完全不变。
   */
  @Prop usePanelTheme: boolean = false;
  @Prop panelBg: number = 0;
  @Prop panelFg: number = 0;
  @Prop panelDark: boolean = false;
  /** 是否在选项列表上方显示过滤框（如「搜索范围」里快速找分组/书源） */
  @Prop filterable: boolean = false;
  /** 过滤框占位文案 */
  @Prop filterPlaceholder: string = '搜索';
  /** 过滤结果上限；0 = 不限制（分组需要全部显示时用 0） */
  @Prop maxResults: number = 0;
  /** 点选项回调：回传 SheetActionItem.id */
  onItemClick: (id: string) => void = () => {
  };
  /** 关闭回调：遮罩/关闭按钮/拖拽退出都会走这里，页面在此把 show 置 false */
  onClose: () => void = () => {
  };
  /** 内容插槽：items 之后渲染，放自定义内容 */
  @BuilderParam contentSlot: () => void = this.defaultContent;

  /**
   * items 为空时是否显示「暂无可选项」。
   *
   * 用 contentSlot 承载全部内容的调用方（换源、更多菜单、书架冲突）**必须传 false**：
   * 它们本来就不传 items，若不关掉，面板顶部会挂一句「暂无可选项」而下面列着十几个源
   * —— 真机上就是这个矛盾现象（2026-12-09 实测）。
   */
  @Prop showEmptyHint: boolean = true;

  /** 过滤关键字（打开弹层时清空，避免上次输入残留） */
  @State private filterText: string = '';
  /** 拖拽位移（vp）：正=下拖（关闭手势），负=上拉（变高） */
  @State private dragOffset: number = 0;
  /** 是否已展开到最大高度（上拉松手后停在最大高度） */
  @State private expanded: boolean = false;
  /** 是否正在拖拽（拖拽时抬升阴影层级，M3 规定 dragged sheet 抬高） */
  @State private dragging: boolean = false;

  /* ─────────── 以下为逻辑方法（都不叫 build） ─────────── */

  /** 面板最大高度（vp） */
  private maxPanelHeight(): number {
    const limit: number = screenHeightVp() * this.maxHeightRatio;
    return Math.max(SHEET_MIN_HEIGHT, limit);
  }

  /** 基础停靠高度：不超过上限 */
  private baseHeight(): number {
    return Math.min(this.sheetHeight, this.maxPanelHeight());
  }

  /** 停靠高度：展开态取最大高度，否则取基础高度 */
  private restingHeight(): number {
    return this.expanded ? this.maxPanelHeight() : this.baseHeight();
  }

  /**
   * 当前高度 = 停靠高度 - 上拉位移（只有负位移会增高），
   * 下拖不改高度而是整体下移（见 build 里的 offset），这样才是「跟手下拉关闭」。
   */
  private currentHeight(): number {
    const pulledUp: number = this.dragOffset < 0 ? -this.dragOffset : 0;
    const raw: number = this.restingHeight() + pulledUp;
    return Math.min(this.maxPanelHeight(), Math.max(SHEET_MIN_HEIGHT, raw));
  }

  /** 拖拽时的下移量：只跟随正位移（下拖），上拉不改位置 */
  private dragTranslate(): number {
    return this.dragOffset > 0 ? this.dragOffset : 0;
  }

  /** 遮罩颜色：scrim token 叠透明度 */
  private scrimColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, MODAL_SCRIM_OPACITY);
  }

  /** 拖拽把手颜色 */
  private handleColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurfaceVariant, SHEET_HANDLE_OPACITY);
  }

  /** 面板底色 */
  private panelColor(): number {
    return this.colors.surfaceContainerLow;
  }

  /** 选项按下态底色（M3 state layer） */
  private itemPressedColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, MD3_STATE_PRESS_OPACITY);
  }

  /** 投影色 */
  private shadowColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, SHEET_SHADOW_OPACITY);
  }

  /** 投影层级（vp）：拖拽中抬高一级 */
  private shadowRadius(): number {
    return this.dragging ? MD3_ELEVATION_LEVEL3 + MD3_ELEVATION_LEVEL2 : MD3_ELEVATION_LEVEL3;
  }

  /** 选项文字色：破坏性用 error，置灰用 onSurface 38% */
  private itemTextColor(item: SheetActionItem): number {
    const enabled: boolean = item.enabled === undefined || item.enabled;
    if (!enabled) {
      return Md3ColorScheme.withAlpha(this.colors.onSurface, SHEET_DISABLED_OPACITY);
    }
    return item.destructive === true ? this.colors.error : this.colors.onSurface;
  }

  /** 选项是否可点 */
  private itemEnabled(item: SheetActionItem): boolean {
    return item.enabled === undefined || item.enabled;
  }

  /** 按过滤框内容筛选项；标题或副文案命中即可（不区分大小写） */
  private filteredItems(): SheetActionItem[] {
    if (!this.filterable) {
      return this.items;
    }
    const q: string = this.filterText.trim().toLowerCase();
    const out: SheetActionItem[] = [];
    for (let i = 0; i < this.items.length; i++) {
      const item: SheetActionItem = this.items[i];
      // 未输入时只列分组（id 不以 source: 开头）；输入后分组和书源一起检索
      if (q.length === 0) {
        if (item.id.startsWith('source:')) {
          continue;
        }
        out.push(item);
        continue;
      }
      if (item.title.toLowerCase().includes(q) ||
        (item.description !== undefined && item.description.toLowerCase().includes(q))) {
        out.push(item);
        // 输入结果限制显示条数：全量源有几千个，匹配多时全渲染会卡
        if (this.maxResults > 0 && out.length >= this.maxResults) {
          break;
        }
      }
    }
    return out;
  }

  /** show 变化：从关到开时清掉上一次的拖拽残留、展开态与过滤关键字 */
  private onShowChanged(): void {
    // 把页面驱动的 show 同步给系统半模态
    this.sheetVisible = this.show;
    this.dragOffset = 0;
    this.expanded = false;
    this.dragging = false;
    this.filterText = '';
  }

  /** 拖拽开始 */
  private handleDragStart(): void {
    this.dragging = true;
  }

  /** 拖拽中：offsetY 大于 0 是下拖（关闭手势），小于 0 是上拉（变高） */
  private handleDragUpdate(offsetY: number): void {
    this.dragOffset = offsetY;
  }

  /** 拖拽结束：按阈值吸附到「关闭 / 展开 / 基础高度」三态之一 */
  private handleDragEnd(): void {
    this.dragging = false;
    if (this.dragOffset > this.dragCloseThreshold) {
      this.dragOffset = 0;
      this.requestClose();
      return;
    }
    if (this.dragOffset < -SHEET_EXPAND_THRESHOLD) {
      this.animateToState(true);
      return;
    }
    if (this.expanded && this.dragOffset > SHEET_COLLAPSE_THRESHOLD) {
      this.animateToState(false);
      return;
    }
    this.snapBack();
  }

  /** 拖拽取消：直接回弹，不改展开态 */
  private handleDragCancel(): void {
    this.dragging = false;
    this.snapBack();
  }

  /** 吸附到展开/收起的停靠高度（带弹簧曲线） */
  private animateToState(expand: boolean): void {
    animateTo({
      duration: SHEET_SNAP_DURATION,
      curve: curves.responsiveSpringMotion(SHEET_SPRING_RESPONSE, SHEET_SPRING_DAMPING),
    }, () => {
      this.expanded = expand;
      this.dragOffset = 0;
    });
  }

  /** 回弹到停靠高度（带弹簧曲线） */
  private snapBack(): void {
    animateTo({
      duration: SHEET_SNAP_DURATION,
      curve: curves.responsiveSpringMotion(SHEET_SPRING_RESPONSE, SHEET_SPRING_DAMPING),
    }, () => {
      this.dragOffset = 0;
    });
  }

  /** 请求关闭：只回调，不改 show（单向数据流） */
  private requestClose(): void {
    this.onClose();
  }

  /** 点遮罩 */
  private handleScrimClick(): void {
    if (this.dismissOnScrim) {
      this.requestClose();
    }
  }

  /** 点某个选项 */
  private handleItemClick(item: SheetActionItem): void {
    if (!this.itemEnabled(item)) {
      return;
    }
    this.onItemClick(item.id);
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  /** 默认内容插槽：空容器（调用方不传 contentSlot 时面板只有头部 + 选项） */
  @Builder
  defaultContent() {
    Column() {
    }
    .width('100%')
  }

  @Builder
  header() {
    Row() {
      Text(this.title)
        .fontSize(SHEET_TITLE_FONT_SIZE)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.usePanelTheme ? this.panelFg : this.colors.onSurface)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      if (this.showClose) {
        HIcon({ name: 'close', iconSize: SHEET_TITLE_FONT_SIZE,
          color: this.usePanelTheme ? this.panelFg : this.colors.onSurfaceVariant })
          .width(MD3_TOUCH_TARGET_MIN)
          .height(MD3_TOUCH_TARGET_MIN)
          // 纯图标关闭按钮，没有可见文字可给读屏识别。
          .accessibilityDescription('关闭')
          .onClick(() => {
            this.requestClose();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .width('100%')
    .constraintSize({ minHeight: MD3_TOUCH_TARGET_MIN })
    .padding({ top: SHEET_HEADER_PADDING_V, bottom: SHEET_HEADER_PADDING_V })
  }

  /** 过滤框：内联写法（最早验证过能显示的形态；独立 @Component 会让面板内容整个不渲染） */
  @Builder
  filterBar() {
    Row({ space: 8 }) {
      Stack() {
        HIcon({ name: 'search', iconSize: 18, color: this.colors.onSurfaceVariant })
      }
      .width(20)
      .height(20)

      TextInput({ placeholder: this.filterPlaceholder, text: this.filterText })
        .fontSize(SHEET_ITEM_FONT_SIZE)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(Color.Transparent)
        .layoutWeight(1)
        .height(MD3_TOUCH_TARGET_MIN)
        .onChange((value: string): void => {
          this.filterText = value;
        })
    }
    .width('100%')
    .margin({ bottom: 8 })
  }

  @Builder
  optionList() {
    Column() {
      ForEach(this.filteredItems(), (item: SheetActionItem, index: number) => {
        Column() {
          Row() {
            Column() {
              Text(item.title)
                .fontSize(SHEET_ITEM_FONT_SIZE)
                .fontColor(this.itemTextColor(item))
                .width('100%')
                .textAlign(TextAlign.Start)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })

              if (item.description !== undefined) {
                Text(item.description)
                  .fontSize(SHEET_ITEM_FONT_SIZE - 3)
                  .fontColor(Md3ColorScheme.withAlpha(this.colors.onSurfaceVariant, SHEET_DESCRIPTION_OPACITY))
                  .width('100%')
                  .textAlign(TextAlign.Start)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: SHEET_DESCRIPTION_GAP })
              }
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .constraintSize({ minHeight: MD3_TOUCH_TARGET_MIN })
          .padding({ top: SHEET_ITEM_PADDING_V, bottom: SHEET_ITEM_PADDING_V })
          .backgroundColor(Color.Transparent)
          .stateStyles({
            pressed: {
              .backgroundColor(this.itemPressedColor()),
            },
          })
          .onClick(() => {
            this.handleItemClick(item);
          })

          if (index < this.items.length - 1) {
            Divider()
              .color(this.colors.outlineVariant)
              .strokeWidth(SHEET_DIVIDER_WIDTH)
          }
        }
        .width('100%')
      }, (item: SheetActionItem) => item.id)
    }
    .width('100%')
  }

  /** 过滤无结果时的空提示 */
  @Builder
  emptyFilterResult() {
    Column() {
      Text('没有匹配的选项')
        .fontSize(SHEET_ITEM_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ top: 24, bottom: 24 })
    }
    .width('100%')
  }

  /** 系统半模态的可见性（页面通过 show 单向驱动，关闭时回调 onClose） */
  @State private sheetVisible: boolean = false;

  /**
   * 首帧同步可见性。
   *
   * 页面普遍是「条件挂载」写法：`if (show) { BottomSheet({ show: true }) }`。
   * 这种写法下组件第一次构建时 show 已经是 true，@Watch 只监听「变化」不会触发，
   * 于是 sheetVisible 停在初值 false —— 面板永远不出现（真机实测：分组管理点不开）。
   * 在 aboutToAppear 里补一次同步即可，与 @Watch 并存不冲突。
   */
  aboutToAppear(): void {
    this.sheetVisible = this.show;
  }

  /** 面板内容：过滤框 + 选项列表 + 页面插槽（标题/拖拽把手/关闭按钮由系统半模态提供） */
  @Builder
  sheetBody() {
    Column() {
      // 阅读面板模式下系统标题栏文字跟随系统色模式（强制深色下为白字），
      // 改为自绘标题栏并关闭系统标题/关闭图标，保证标题与内容文字同一套色。
      if (this.usePanelTheme) {
        this.header()
      }
      if (this.filterable) {
        this.filterBar()
      }
      if (this.items.length === 0) {
        if (this.showEmptyHint) {
          Text('暂无可选项')
            .fontSize(SHEET_ITEM_FONT_SIZE)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 20, bottom: 20 })
        }
      } else if (this.filterable && this.filteredItems().length === 0) {
        this.emptyFilterResult()
      } else {
        this.optionList()
      }
      this.contentSlot()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: SHEET_PADDING_H, right: SHEET_PADDING_H, bottom: 16 })
  }

  /**
   * 半模态面板底色。
   *
   * SheetOptions.backgroundColor 的默认值是写死的 Color.White（不跟深浅色）——
   * 深色主题下会变成「白底 + 浅色字」，整张菜单看不清。材质生效时必须透明让材质透上来，
   * 材质关闭/不支持时用 surfaceContainerLow 兜底（与面板内容取的 token 同源）。
   */
  /**
   * 半模态材质：普通调用点保持 App 深浅（materialFor）；
   * usePanelTheme 阅读面板强制返回 undefined —— 真机实测（强制深色 App + 浅色阅读主题）下，
   * 一旦传 systemMaterial，系统 SheetPage 会把 backgroundColor 强制重置为系统深底 #202224，
   * materialColor 叠色也无法提亮，结果「深底 #202224 + 阅读深色字」整页看不清。
   * 阅读面板改用 sheetBackground() 的不透明 panelBg 实底，底字严格同源。
   */
  private sheetSystemMaterial(scene: GlassScene): uiMaterial.Material | undefined {
    if (this.usePanelTheme) {
      return undefined;
    }
    return ImmersiveMaterialConfig.materialFor(scene);
  }

  private sheetBackground(): number {
    if (this.sheetSystemMaterial(GlassScene.BOTTOM_SHEET) === undefined) {
      return this.usePanelTheme ? Md3ColorScheme.withAlpha(this.panelBg, 1) : this.colors.surfaceContainerLow;
    }
    return Color.Transparent;
  }

  /** usePanelTheme 时自绘标题栏，故不再下发系统 title（系统标题字色只跟系统色模式走） */
  private sheetTitleOption(): SheetTitleOptions | undefined {
    return this.usePanelTheme ? undefined : { title: this.title };
  }

  build() {
    // 系统组件：bindSheet 半模态（拖拽、遮罩、关闭按钮、标题栏全部由框架实现）
    Column()
      .width(0)
      .height(0)
      .bindSheet($$this.sheetVisible, this.sheetBody, {
        height: this.sheetHeight,
        dragBar: true,
        showClose: this.usePanelTheme ? false : this.showClose,
        title: this.sheetTitleOption(),
        // 半模态面板的液态玻璃（BOTTOM_SHEET），由 SheetOptions.systemMaterial 提供。
        // 材质关闭/不支持时由 backgroundColor 兜底（不能留默认白底，深色主题会看不清）。
        systemMaterial: this.sheetSystemMaterial(GlassScene.BOTTOM_SHEET),
        backgroundColor: this.sheetBackground(),
        onDisappear: () => {
          this.onClose();
        }
      })
  }
}
