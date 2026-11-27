/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/AppSearchBar.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/SearchBar.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/CompactSearchField.kt
 *
 * 差异：
 *   · Compose 侧是 BasicTextField + 外挂 DropdownMenu 关键词历史弹层；鸿蒙侧不用 Menu/Popup
 *     （弹层要自己算锚点、且会与页面 Scroll 抢触摸事件），历史记录改成组件内联下拉面板，
 *     由 focus + 空关键词两个条件控制显隐 —— 语义等价（点历史即填词并触发搜索）；
 *   · 防抖：Compose 侧由 ViewModel 里的 `debounce` 承担；组件层没法依赖 ViewModel，
 *     所以这里收敛成 `debounceMs`（默认 300ms）的 setTimeout 防抖。输入类变更走防抖，
 *     清空 / 取消 / 点历史 / 回车 这些「确定性动作」立即回调，不让用户等 300ms；
 *   · 所有回调都带 SearchChangeSource，页面据此决定是否落历史、是否立即请求：
 *     INPUT(防抖后) / CLEAR / CANCEL / HISTORY / SUBMIT；
 *   · 文本双向绑定用 @Link（清空、取消、点历史都会改写调用方的变量）；
 *   · 颜色全部取 theme token（surfaceContainerHigh / onSurface / onSurfaceVariant /
 *     primary / outlineVariant / scrim），尺寸取 MD3_RADIUS_* / MD3_TOUCH_TARGET_MIN，
 *     无硬编码色值。
 *
 * 用法（页面持有 query，组件负责双向同步 + 防抖）：
 *
 *   @State query: string = '';
 *
 *   SearchBar({
 *     query: $query,
 *     placeholder: '搜索书名或作者',
 *     history: this.keywordHistory,
 *     onQueryChange: (e: SearchQueryEvent) => { this.doSearch(e.query) },
 *     onSubmit: (e: SearchQueryEvent) => { this.saveKeyword(e.query); this.doSearch(e.query) },
 *     onCancel: () => { this.searchMode = false },
 *   })
 */
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_FULL,
  MD3_RADIUS_MEDIUM,
  MD3_TOUCH_TARGET_MIN,
  MD3_STATE_PRESS_OPACITY,
  MD3_ELEVATION_LEVEL2,
} from '../theme/ThemeTokens';

/** 搜索框高度（vp）：比 44 触控基线略矮，外层用 minHeight 兜住可点区域 */
const SEARCH_BAR_HEIGHT: number = 40;
/** 输入文字 / 图标 / 取消 / 历史行字号（fp） */
const SEARCH_BAR_FONT_SIZE: number = 15;
const SEARCH_BAR_ICON_FONT_SIZE: number = 15;
const SEARCH_BAR_CANCEL_FONT_SIZE: number = 15;
const SEARCH_BAR_HISTORY_FONT_SIZE: number = 14;
const SEARCH_BAR_HISTORY_ACTION_FONT_SIZE: number = 13;
/** 左右内边距（vp） */
const SEARCH_BAR_PADDING_H: number = 14;
/** 图标与输入框之间、输入框与清除按钮之间的间距 */
const SEARCH_BAR_ICON_GAP: number = 8;
const SEARCH_BAR_CLEAR_GAP: number = 4;
/** 清除按钮的触控区尺寸（vp）：字形小但可点区域要够 */
const SEARCH_BAR_CLEAR_TOUCH: number = 24;
/** 输入框与「取消」之间的间距 */
const SEARCH_BAR_CANCEL_GAP: number = 10;
/** 输入条与历史面板之间的间距 */
const SEARCH_BAR_PANEL_GAP: number = 6;
/** 历史面板内边距与行高（vp） */
const SEARCH_BAR_PANEL_PADDING: number = 6;
const SEARCH_BAR_PANEL_MAX_HEIGHT: number = 320;
/** 历史记录默认最多展示条数 */
const SEARCH_BAR_HISTORY_DEFAULT_MAX: number = 8;
/** 防抖默认时长（ms）：与 legado ViewModel 的 debounce 一致 */
const SEARCH_BAR_DEBOUNCE_MS: number = 300;
/** 关键词最大长度（防止粘贴超长串把输入框撑爆） */
const SEARCH_BAR_MAX_LENGTH: number = 100;
/** 清除按钮底色不透明度 */
const SEARCH_BAR_CLEAR_BG_OPACITY: number = 0.12;
/** 历史关键词前的字形（不用 SymbolGlyph，避免依赖 sys.symbol 资源是否齐全） */
const SEARCH_BAR_ICON_SEARCH: string = '🔍';
const SEARCH_BAR_ICON_CLEAR: string = '✕';
const SEARCH_BAR_ICON_HISTORY: string = '🕘';
/** 「取消」按钮文案 */
const SEARCH_BAR_CANCEL_TEXT: string = '取消';
/** 「清空历史」按钮文案 */
const SEARCH_BAR_HISTORY_CLEAR_TEXT: string = '清空';

/** 关键词变更来源：页面据此决定「立即请求」还是「防抖请求」、是否落历史 */
export enum SearchChangeSource {
  /** 用户输入（已过防抖） */
  INPUT = 0,
  /** 点了清除按钮（×） */
  CLEAR = 1,
  /** 点了取消按钮（收起搜索态） */
  CANCEL = 2,
  /** 点了历史关键词 */
  HISTORY = 3,
  /** 回车/软键盘搜索键提交 */
  SUBMIT = 4,
}

/** 关键词变更事件 */
export interface SearchQueryEvent {
  /** 当前关键词（SUBMIT 时已 trim） */
  query: string;
  /** 变更来源 */
  source: SearchChangeSource;
}

/** 历史关键词点击事件 */
export interface SearchHistoryEvent {
  /** 被点的关键词 */
  keyword: string;
  /** 在展示列表中的下标（从 0 开始） */
  index: number;
}

/** 焦点变更事件 */
export interface SearchFocusEvent {
  /** true = 获得焦点 */
  focused: boolean;
}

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

/**
 * 搜索输入框：搜索图标 + 输入区 + 清除按钮 +（可选）取消按钮 + 历史记录下拉。
 *
 * 防抖只作用于「输入」这一类变更；清空/取消/历史/回车立即回调，避免用户点完还要干等。
 */
@Component
export struct SearchBar {
  /** 当前关键词（双向绑定：清空、取消、点历史都会改写调用方的变量） */
  @Link query: string;
  /** 占位提示 */
  @Prop placeholder: string = '搜索';
  /** 历史关键词（单向输入：页面替换整个数组时组件跟着刷新） */
  @Prop history: string[] = [];
  /** 是否启用历史下拉 */
  @Prop showHistory: boolean = true;
  /** 历史面板标题 */
  @Prop historyTitle: string = '搜索历史';
  /** 历史下拉最多展示几条（去重后） */
  @Prop maxHistory: number = SEARCH_BAR_HISTORY_DEFAULT_MAX;
  /** 防抖时长（ms）；<= 0 表示不防抖，每次输入都立即回调 */
  @Prop debounceMs: number = SEARCH_BAR_DEBOUNCE_MS;
  /** 是否显示「清空历史」动作 */
  @Prop showHistoryClear: boolean = true;
  /** 是否总是显示「取消」按钮（false 时只在有焦点/有输入时显示） */
  @Prop alwaysShowCancel: boolean = false;
  /** 进入页面就聚焦 */
  @Prop autoFocus: boolean = false;
  /** 当前色板（由页面按主题解析后传入，省略则走 defaultColors()） */
  colors: Md3ColorScheme = defaultColors();
  /** 关键词变更回调（输入类已防抖；清空/取消/历史为立即回调） */
  onQueryChange: (e: SearchQueryEvent) => void = () => {
  };
  /** 回车/软键盘搜索键提交 */
  onSubmit: (e: SearchQueryEvent) => void = () => {
  };
  /** 点「取消」 */
  onCancel: () => void = () => {
  };
  /** 点历史关键词 */
  onHistoryPick: (e: SearchHistoryEvent) => void = () => {
  };
  /** 点「清空历史」 */
  onHistoryClear: () => void = () => {
  };
  /** 焦点变更 */
  onFocusChange: (e: SearchFocusEvent) => void = () => {
  };

  /** 输入区是否聚焦（决定历史下拉与边框高亮） */
  @State private focused: boolean = false;
  /** 历史行按下态下标，-1 表示没有 */
  @State private pressedHistoryIndex: number = -1;
  /** 防抖定时器 id，-1 表示没有待触发的回调 */
  private debounceTimer: number = -1;

  /* ─────────── 以下为逻辑方法（都不叫 build） ─────────── */

  /** 是否有输入内容（决定清除按钮显隐） */
  private hasText(): boolean {
    return this.query.length > 0;
  }

  /** 「取消」按钮是否显示 */
  private cancelVisible(): boolean {
    return this.alwaysShowCancel || this.focused || this.hasText();
  }

  /** 历史面板是否显示：启用 + 聚焦 + 还没输入 + 有历史 */
  private historyVisible(): boolean {
    if (!this.showHistory || !this.focused || this.hasText()) {
      return false;
    }
    return this.historyList().length > 0;
  }

  /** 去重 + 限长后的历史列表（空串跳过，保持原有顺序） */
  private historyList(): string[] {
    const limit: number = this.maxHistory > 0 ? this.maxHistory : SEARCH_BAR_HISTORY_DEFAULT_MAX;
    const out: string[] = [];
    for (let i = 0; i < this.history.length; i++) {
      if (out.length >= limit) {
        break;
      }
      const keyword: string = this.history[i];
      if (keyword.length === 0) {
        continue;
      }
      if (out.indexOf(keyword) >= 0) {
        continue;
      }
      out.push(keyword);
    }
    return out;
  }

  /** 生成本次防抖 id 之外的清理动作：清掉待触发的定时器 */
  private cancelDebounce(): void {
    if (this.debounceTimer >= 0) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
  }

  /** 挂一次防抖：interval <= 0 时退化成同步回调 */
  private scheduleDebounce(next: string): void {
    this.cancelDebounce();
    const delay: number = this.debounceMs > 0 ? this.debounceMs : 0;
    if (delay === 0) {
      this.emitQuery(next, SearchChangeSource.INPUT);
      return;
    }
    this.debounceTimer = setTimeout(() => {
      this.debounceTimer = -1;
      this.emitQuery(next, SearchChangeSource.INPUT);
    }, delay);
  }

  /** 统一出口：组装事件对象后交给调用方 */
  private emitQuery(query: string, source: SearchChangeSource): void {
    const event: SearchQueryEvent = { query: query, source: source };
    this.onQueryChange(event);
  }

  /** 焦点状态变化（去重后回调页面） */
  private updateFocus(focused: boolean): void {
    if (this.focused === focused) {
      return;
    }
    this.focused = focused;
    const event: SearchFocusEvent = { focused: focused };
    this.onFocusChange(event);
  }

  /** 输入变更：改写绑定值，空串立即回调，其余走防抖 */
  private handleTextChange(next: string): void {
    if (next === this.query) {
      return;
    }
    this.query = next;
    if (next.length === 0) {
      this.cancelDebounce();
      this.emitQuery('', SearchChangeSource.INPUT);
      return;
    }
    this.scheduleDebounce(next);
  }

  /** 点清除按钮（×）：清空并立即回调 */
  private handleClear(): void {
    this.cancelDebounce();
    const hadText: boolean = this.hasText();
    this.query = '';
    this.pressedHistoryIndex = -1;
    if (hadText) {
      this.emitQuery('', SearchChangeSource.CLEAR);
    }
  }

  /** 点「取消」：清空 + 收起焦点 + 通知页面退出搜索态 */
  private handleCancel(): void {
    this.cancelDebounce();
    this.query = '';
    this.pressedHistoryIndex = -1;
    this.emitQuery('', SearchChangeSource.CANCEL);
    this.updateFocus(false);
    this.onCancel();
  }

  /** 回车/软键盘搜索键：trim 后提交，并回写绑定值 */
  private handleSubmit(): void {
    this.cancelDebounce();
    const trimmed: string = this.query.trim();
    if (trimmed !== this.query) {
      this.query = trimmed;
    }
    if (trimmed.length === 0) {
      return;
    }
    const event: SearchQueryEvent = { query: trimmed, source: SearchChangeSource.SUBMIT };
    this.onSubmit(event);
  }

  /** 软键盘焦点变化 */
  private handleEditChange(isEditing: boolean): void {
    this.updateFocus(isEditing);
    if (!isEditing) {
      this.pressedHistoryIndex = -1;
    }
  }

  /** 点历史关键词：填词 + 立即回调 + 通知页面 */
  private handleHistoryTap(keyword: string, index: number): void {
    this.cancelDebounce();
    this.query = keyword;
    this.pressedHistoryIndex = -1;
    this.emitQuery(keyword, SearchChangeSource.HISTORY);
    const event: SearchHistoryEvent = { keyword: keyword, index: index };
    this.onHistoryPick(event);
  }

  /** 历史行按下态：只有按下的那一行高亮 */
  private updateHistoryPressed(index: number): void {
    this.pressedHistoryIndex = index;
  }

  /** 输入条边框：聚焦时用 primary，否则弱描边 */
  private fieldBorderColor(): number {
    return this.focused ? this.colors.primary : this.colors.outlineVariant;
  }

  /** 输入条底色：聚焦时提一级，突出当前正在输入 */
  private fieldBackground(): number {
    return this.focused ? this.colors.surfaceContainerHighest : this.colors.surfaceContainerHigh;
  }

  /** 搜索图标颜色：聚焦时用强调色 */
  private iconColor(): number {
    return this.focused ? this.colors.primary : this.colors.onSurfaceVariant;
  }

  /** 清除按钮底色（圆形淡底，避免纯字形太单薄） */
  private clearBackground(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurfaceVariant, SEARCH_BAR_CLEAR_BG_OPACITY);
  }

  /** 取消按钮颜色 */
  private cancelColor(): number {
    return this.colors.onSurfaceVariant;
  }

  /** 历史行底色：按下叠 M3 state layer，其余透明 */
  private historyRowBackground(index: number): number {
    return this.pressedHistoryIndex === index
      ? Md3ColorScheme.withAlpha(this.colors.onSurface, MD3_STATE_PRESS_OPACITY)
      : this.colors.surfaceContainer;
  }

  /** 历史面板投影色：scrim 叠出来的浮层阴影（M3 elevation 2） */
  private panelShadowColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, 0.16);
  }

  aboutToDisappear(): void {
    this.cancelDebounce();
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  @Builder
  searchField() {
    Row() {
      Text(SEARCH_BAR_ICON_SEARCH)
        .fontSize(SEARCH_BAR_ICON_FONT_SIZE)
        .fontColor(this.iconColor())
        .margin({ right: SEARCH_BAR_ICON_GAP })

      TextInput({ text: this.query, placeholder: this.placeholder })
        .layoutWeight(1)
        .height('100%')
        .fontSize(SEARCH_BAR_FONT_SIZE)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .placeholderFont({ size: SEARCH_BAR_FONT_SIZE })
        .caretColor(this.colors.primary)
        .maxLength(SEARCH_BAR_MAX_LENGTH)
        .backgroundColor(Color.Transparent)
        .padding(0)
        .borderRadius(0)
        .enterKeyType(EnterKeyType.Search)
        .defaultFocus(this.autoFocus)
        .onChange((value: string) => {
          this.handleTextChange(value);
        })
        .onSubmit(() => {
          this.handleSubmit();
        })
        .onEditChange((isEditing: boolean) => {
          this.handleEditChange(isEditing);
        })

      if (this.hasText()) {
        Text(SEARCH_BAR_ICON_CLEAR)
          .fontSize(SEARCH_BAR_ICON_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .textAlign(TextAlign.Center)
          .width(SEARCH_BAR_CLEAR_TOUCH)
          .height(SEARCH_BAR_CLEAR_TOUCH)
          .borderRadius(SEARCH_BAR_CLEAR_TOUCH / 2)
          .backgroundColor(this.clearBackground())
          .margin({ left: SEARCH_BAR_CLEAR_GAP })
          .accessibilityDescription('清空搜索内容')
      .stateStyles({
        pressed: { opacity: 0.6 },
        disabled: { opacity: 0.4 }
      })
          .onClick(() => {
            this.handleClear();
          })
      }
    }
    .layoutWeight(1)
    .height(SEARCH_BAR_HEIGHT)
    .padding({ left: SEARCH_BAR_PADDING_H, right: SEARCH_BAR_PADDING_H })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.fieldBackground())
    .borderRadius(MD3_RADIUS_FULL)
    .border({ width: 1, color: this.fieldBorderColor() })
  }

  @Builder
  historyRow(keyword: string, index: number) {
    Row() {
      Text(SEARCH_BAR_ICON_HISTORY)
        .fontSize(SEARCH_BAR_HISTORY_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ right: SEARCH_BAR_ICON_GAP })

      Text(keyword)
        .layoutWeight(1)
        .fontSize(SEARCH_BAR_HISTORY_FONT_SIZE)
        .fontColor(this.colors.onSurface)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .constraintSize({ minHeight: MD3_TOUCH_TARGET_MIN })
    .padding({ left: SEARCH_BAR_PANEL_PADDING, right: SEARCH_BAR_PANEL_PADDING })
    .alignItems(VerticalAlign.Center)
    .borderRadius(MD3_RADIUS_MEDIUM)
    .backgroundColor(this.historyRowBackground(index))
    .accessibilityDescription(`搜索历史：${keyword}`)
    .onClick(() => {
      this.handleHistoryTap(keyword, index);
    })
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.updateHistoryPressed(index);
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.updateHistoryPressed(-1);
      }
    })
  }

  @Builder
  historyPanel() {
    Column() {
      Row() {
        Text(this.historyTitle)
          .layoutWeight(1)
          .fontSize(SEARCH_BAR_HISTORY_ACTION_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)

        if (this.showHistoryClear) {
          Text(SEARCH_BAR_HISTORY_CLEAR_TEXT)
            .fontSize(SEARCH_BAR_HISTORY_ACTION_FONT_SIZE)
            .fontColor(this.colors.primary)
            .constraintSize({ minHeight: SEARCH_BAR_CLEAR_TOUCH })
            .padding({ left: SEARCH_BAR_PANEL_PADDING, right: SEARCH_BAR_PANEL_PADDING })
            .accessibilityDescription('清空搜索历史')
            .onClick(() => {
              this.onHistoryClear();
            })
        }
      }
      .width('100%')
      .height(SEARCH_BAR_CLEAR_TOUCH)
      .alignItems(VerticalAlign.Center)
      .padding({ left: SEARCH_BAR_PANEL_PADDING, right: SEARCH_BAR_PANEL_PADDING })

      // 用 Column 而不是 List：本组件常被放进页面自身的 Scroll 里，
      // 嵌套可滚动容器会跟父级抢滚动手势；历史条数已由 maxHistory 限死，无需内部滚动
      Column() {
        ForEach(this.historyList(), (keyword: string, index: number) => {
          this.historyRow(keyword, index)
        }, (keyword: string, index: number) => `${index}-${keyword}`)
      }
      .width('100%')
      .constraintSize({ maxHeight: SEARCH_BAR_PANEL_MAX_HEIGHT })
    }
    .width('100%')
    .padding(SEARCH_BAR_PANEL_PADDING)
    .backgroundColor(this.colors.surfaceContainer)
    .borderRadius(MD3_RADIUS_MEDIUM)
    .border({ width: 1, color: this.colors.outlineVariant })
    .shadow({
      radius: MD3_ELEVATION_LEVEL2,
      color: this.panelShadowColor(),
      offsetX: 0,
      offsetY: MD3_ELEVATION_LEVEL2,
    })
  }

  build() {
    Column() {
      Row() {
        this.searchField()

        if (this.cancelVisible()) {
          Text(SEARCH_BAR_CANCEL_TEXT)
            .fontSize(SEARCH_BAR_CANCEL_FONT_SIZE)
            .fontColor(this.cancelColor())
            .constraintSize({ minHeight: MD3_TOUCH_TARGET_MIN, minWidth: MD3_TOUCH_TARGET_MIN })
            .textAlign(TextAlign.Center)
            .margin({ left: SEARCH_BAR_CANCEL_GAP })
            .onClick(() => {
              this.handleCancel();
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.historyVisible()) {
        this.historyPanel()
      }
    }
    .width('100%')
    .padding({ top: SEARCH_BAR_PANEL_GAP, bottom: SEARCH_BAR_PANEL_GAP })
  }
}
