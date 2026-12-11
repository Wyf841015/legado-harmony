/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/menu/AppChoiceDropdown.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/menu/AppAnchoredPanel.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/menu/AppMenuModels.kt
 *
 * 差异：
 *   · Compose 侧用 Popup(alignment = 锚点) 弹面板，鸿蒙侧不弹浮层：这里把面板内联渲染在
 *     触发条下方（与第一批 BottomSheet 同样的理由 —— 自算锚点要拿窗口坐标，而内联面板在
 *     页面 Stack/Column 里天然跟着父布局走，不会因为父级滚动而错位）；
 *   · AppMenuModels 的「分组 + 组内选项」结构 → DropDownMenuGroup / DropDownOption；
 *     选中态不由组件持有：组件只按 `selectedIds` 渲染 ✓，点选后把
 *     { 组 id、选项 id、选中与否 } 交给页面，由页面决定单选替换还是多选追加
 *     （对应 legado 里 onCheckedChange 只发事件、状态在 ViewModel 的写法）；
 *   · 展开状态用 @Link 暴露：面板没有遮罩，页面需要在「滚动/点其他地方」时把它收起；
 *   · 颜色全部取 theme token（surfaceContainerHigh / secondaryContainer / onSurface /
 *     onSurfaceVariant / primary / outlineVariant / scrim），无硬编码色值。
 *
 * 用法（分组筛选 + 组内多选）：
 *
 *   @State filterExpanded: boolean = false;
 *   @State filterIds: string[] = [];
 *
 *   DropDownMenu({
 *     label: '筛选',
 *     groups: this.filterGroups,
 *     selectedIds: this.filterIds,
 *     multiSelect: true,
 *     expanded: $filterExpanded,
 *     onSelect: (e: DropDownSelectEvent) => { this.toggleFilter(e) },
 *   })
 */
import { TYPO_BODY_L, TYPO_BODY, TYPO_CAPTION } from '../theme/Typography';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_FULL,
  MD3_RADIUS_MEDIUM,
  MD3_RADIUS_SMALL,
  MD3_TOUCH_TARGET_MIN,
  MD3_STATE_PRESS_OPACITY,
  MD3_ELEVATION_LEVEL3,
} from '../theme/ThemeTokens';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HIcon } from './HarmonyIcon';

/** 触发条高度（vp）：≡ 触控基线下限 */
const DROP_DOWN_TRIGGER_HEIGHT: number = MD3_TOUCH_TARGET_MIN;
/** 触发条左右内边距（vp） */
const DROP_DOWN_TRIGGER_PADDING_H: number = 14;
/** 触发条文字 / 箭头字号（fp） */
const DROP_DOWN_TRIGGER_FONT_SIZE: number = TYPO_BODY;
const DROP_DOWN_ARROW_FONT_SIZE: number = TYPO_CAPTION;
/** 箭头与文字之间的间距 */
const DROP_DOWN_ARROW_GAP: number = 6;
/** 触发条与面板之间的间距 */
const DROP_DOWN_PANEL_GAP: number = 6;
/** 面板内边距（vp） */
const DROP_DOWN_PANEL_PADDING: number = 6;
/** 面板默认最大高度（vp）：超出后选项区自己滚 */
const DROP_DOWN_PANEL_MAX_HEIGHT: number = 320;
/** 分组标签行高度 / 字号（vp / fp） */
const DROP_DOWN_GROUP_TAB_HEIGHT: number = 36;
const DROP_DOWN_GROUP_TAB_FONT_SIZE: number = TYPO_BODY;
/** 分组标签选中下划线厚度（vp） */
const DROP_DOWN_GROUP_UNDERLINE: number = 2;
/** 选项行高度 / 字号（vp / fp） */
const DROP_DOWN_OPTION_HEIGHT: number = MD3_TOUCH_TARGET_MIN;
const DROP_DOWN_OPTION_FONT_SIZE: number = TYPO_BODY;
/** 选中勾字号（fp） */
const DROP_DOWN_CHECK_FONT_SIZE: number = TYPO_BODY_L;
/** 面板投影不透明度 */
const DROP_DOWN_SHADOW_OPACITY: number = 0.16;
/** 禁用态不透明度（M3 disabled content 38%） */
const DROP_DOWN_DISABLED_OPACITY: number = 0.38;
/** 多选已选多项时的触发条文案模板（{n} 替换为已选数量） */
const DROP_DOWN_MULTI_SUFFIX: string = ' 等 ';
const DROP_DOWN_MULTI_TAIL: string = ' 项';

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

/** 菜单里的一个可选项 */
export interface DropDownOption {
  /** 稳定 id，点选时回传 */
  id: string;
  /** 展示文案 */
  title: string;
}

/** 菜单分组：一组筛选维度（如「状态」「排序」），每组内独立选中 */
export interface DropDownMenuGroup {
  /** 稳定 id */
  id: string;
  /** 分组标题（同时用作分组标签） */
  title: string;
  /** 组内选项 */
  options: DropDownOption[];
}

/** 选项点选事件：状态留在页面，组件只报告「点了谁、点完是不是选中」 */
export interface DropDownSelectEvent {
  /** 所属分组 id */
  groupId: string;
  /** 所属分组标题 */
  groupTitle: string;
  /** 被点的选项 id */
  optionId: string;
  /** 被点的选项文案 */
  optionTitle: string;
  /** 点完之后该选项是否处于选中（单选恒为 true，多选是取反后的值） */
  selected: boolean;
}

/** 展开/收起事件（页面可据此锁底稿滚动、埋点等） */
export interface DropDownExpandEvent {
  /** true = 已展开 */
  expanded: boolean;
}

/**
 * 下拉菜单：一个触发条 + 内联展开的面板（分组标签 + 组内选项）。
 *
 * 单选（multiSelect = false）点完自动收起；多选保持展开，方便连续勾选。
 */
@Component
export struct DropDownMenu {
  /** 触发条文案（没有任何选中项时显示它） */
  @Prop label: string = '筛选';
  /** 分组与选项 */
  @Prop groups: DropDownMenuGroup[] = [];
  /** 当前已选中的选项 id 列表（单向输入：页面是唯一真相源） */
  @Prop selectedIds: string[] = [];
  /** true = 多选（点选不收起），false = 单选（点完收起） */
  @Prop multiSelect: boolean = false;
  /** 触发条是否显示「已选什么」（多项时显示首项 + 数量） */
  @Prop showTriggerSelection: boolean = true;
  /** 面板选项区最大高度（vp） */
  @Prop maxPanelHeight: number = DROP_DOWN_PANEL_MAX_HEIGHT;
  /** 是否可交互 */
  @Prop isEnabled: boolean = true;
  /** 面板底部是否显示「重置」 */
  @Prop showReset: boolean = false;
  /** 重置按钮文案 */
  @Prop resetText: string = '重置';
  /** 空态文案（groups 为空时触发条不可用，不会展示面板） */
  @Prop emptyText: string = '暂无可选项';
  /** 当前色板（由页面按主题解析后传入，省略则走 defaultColors()） */
  /** @Prop：主题切换时色板是「换整个对象」，普通字段只在创建时赋值一次，不会跟着变（深色下会糊成一片） */
  @Prop colors: Md3ColorScheme = defaultColors();
  /** 展开状态（双向绑定：组件点触发条会改它，页面也可主动收起） */
  @Link expanded: boolean;
  /** 选项点选回调 */
  onSelect: (e: DropDownSelectEvent) => void = () => {
  };
  /** 展开/收起回调 */
  onExpandedChange: (e: DropDownExpandEvent) => void = () => {
  };
  /** 点「重置」 */
  onReset: () => void = () => {
  };

  /** 当前激活的分组下标 */
  @State private activeGroupIndex: number = 0;
  /** 选项行按下态 id，空串表示没有 */
  @State private pressedOptionId: string = '';

  /* ─────────── 以下为逻辑方法（都不叫 build） ─────────── */

  /** 是否分组（决定触发条是否可用） */
  private hasGroups(): boolean {
    return this.groups.length > 0;
  }

  /** 分组下标夹取 */
  private clampGroupIndex(index: number): number {
    const count: number = this.groups.length;
    if (count <= 0) {
      return 0;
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

  /** 当前激活的分组；没有分组时返回 undefined */
  private activeGroup(): DropDownMenuGroup | undefined {
    if (!this.hasGroups()) {
      return undefined;
    }
    return this.groups[this.clampGroupIndex(this.activeGroupIndex)];
  }

  /** 当前激活分组的选项（无分组时返回空数组，build 里可直接 ForEach） */
  private activeOptions(): DropDownOption[] {
    const group: DropDownMenuGroup | undefined = this.activeGroup();
    return group === undefined ? [] : group.options;
  }

  /** 某选项是否已选中 */
  private isSelected(optionId: string): boolean {
    return this.selectedIds.indexOf(optionId) >= 0;
  }

  /** 按 id 在全部组里找选项文案（触发条展示已选内容用） */
  private titleOfOption(optionId: string): string {
    for (let i = 0; i < this.groups.length; i++) {
      const options: DropDownOption[] = this.groups[i].options;
      for (let j = 0; j < options.length; j++) {
        if (options[j].id === optionId) {
          return options[j].title;
        }
      }
    }
    return '';
  }

  /**
   * 触发条文案：
   *   无选中 → label；一个选中 → 该选项文案；多个选中 → 首项 + 「等 n 项」
   * 找不到文案时回退 label，避免触发条变成空白。
   */
  private triggerText(): string {
    if (!this.showTriggerSelection || this.selectedIds.length === 0) {
      return this.label;
    }
    const first: string = this.titleOfOption(this.selectedIds[0]);
    if (first.length === 0) {
      return this.label;
    }
    if (this.selectedIds.length === 1) {
      return first;
    }
    return first + DROP_DOWN_MULTI_SUFFIX + this.selectedIds.length + DROP_DOWN_MULTI_TAIL;
  }

  /** 触发条是否有「已选内容」的高亮语义 */
  private hasSelection(): boolean {
    return this.selectedIds.length > 0;
  }

  /** 展开/收起：状态没变就不回调 */
  private setExpanded(next: boolean): void {
    if (!this.isEnabled || !this.hasGroups()) {
      return;
    }
    if (this.expanded === next) {
      return;
    }
    this.expanded = next;
    this.pressedOptionId = '';
    const event: DropDownExpandEvent = { expanded: next };
    this.onExpandedChange(event);
  }

  /** 点触发条 */
  private toggleExpanded(): void {
    this.setExpanded(!this.expanded);
  }

  /** 切换分组标签 */
  private switchGroup(index: number): void {
    if (!this.isEnabled) {
      return;
    }
    this.activeGroupIndex = this.clampGroupIndex(index);
    this.pressedOptionId = '';
  }

  /** 点某个选项：报告给页面；单选点完收起，多选保持展开 */
  private handleOptionTap(option: DropDownOption): void {
    if (!this.isEnabled) {
      return;
    }
    const group: DropDownMenuGroup | undefined = this.activeGroup();
    if (group === undefined) {
      return;
    }
    const wasSelected: boolean = this.isSelected(option.id);
    const event: DropDownSelectEvent = {
      groupId: group.id,
      groupTitle: group.title,
      optionId: option.id,
      optionTitle: option.title,
      selected: !wasSelected,
    };
    this.onSelect(event);
    this.pressedOptionId = '';
    if (!this.multiSelect) {
      this.setExpanded(false);
    }
  }

  /** 选项行按下态 */
  private updatePressed(optionId: string): void {
    this.pressedOptionId = optionId;
  }

  /** 点「重置」 */
  private handleReset(): void {
    this.onReset();
    if (!this.multiSelect) {
      this.setExpanded(false);
    }
  }

  /** 触发条文字色：展开态用 onSecondaryContainer，有选中用 primary，否则 onSurface */
  private triggerColor(): number {
    if (!this.isEnabled || !this.hasGroups()) {
      return Md3ColorScheme.withAlpha(this.colors.onSurface, DROP_DOWN_DISABLED_OPACITY);
    }
    if (this.expanded) {
      return this.colors.onSecondaryContainer;
    }
    return this.hasSelection() ? this.colors.primary : this.colors.onSurface;
  }

  /** 触发条底色：展开态换成 secondaryContainer 明确「面板已打开」 */
  private triggerBackground(): number {
    return this.expanded ? this.colors.secondaryContainer : this.colors.surfaceContainerHigh;
  }

  /** 触发条描边 */
  private triggerBorderColor(): number {
    return this.expanded ? this.colors.secondary : this.colors.outlineVariant;
  }

  /** 分组标签色 */
  private groupTabColor(index: number): number {
    return index === this.clampGroupIndex(this.activeGroupIndex)
      ? this.colors.primary
      : this.colors.onSurfaceVariant;
  }

  /** 分组标签下划线色（未选中给全透明，避免引入色值字面量） */
  private groupTabUnderlineColor(index: number): number {
    return index === this.clampGroupIndex(this.activeGroupIndex)
      ? this.colors.primary
      : Md3ColorScheme.withAlpha(this.colors.primary, 0);
  }

  /** 选项文字色：选中 primary，其余 onSurface */
  private optionColor(optionId: string): number {
    return this.isSelected(optionId) ? this.colors.primary : this.colors.onSurface;
  }

  /** 选项行底色：按下叠 state layer，其余透明 */
  private optionBackground(optionId: string): number {
    if (this.pressedOptionId === optionId) {
      return Md3ColorScheme.withAlpha(this.colors.onSurface, MD3_STATE_PRESS_OPACITY);
    }
    return Md3ColorScheme.withAlpha(this.colors.onSurface, 0);
  }

  /** 面板投影色 */
  private panelShadowColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, DROP_DOWN_SHADOW_OPACITY);
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  @Builder
  triggerView() {
    Row() {
      Text(this.triggerText())
        .layoutWeight(1)
        .fontSize(DROP_DOWN_TRIGGER_FONT_SIZE)
        .fontColor(this.triggerColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      HIcon({ name: this.expanded ? 'chevron_up' : 'chevron_down',
        iconSize: DROP_DOWN_ARROW_FONT_SIZE, color: this.triggerColor() })
        .margin({ left: DROP_DOWN_ARROW_GAP })
    }
    .height(DROP_DOWN_TRIGGER_HEIGHT)
    .constraintSize({ minWidth: MD3_TOUCH_TARGET_MIN * 2 })
    .padding({ left: DROP_DOWN_TRIGGER_PADDING_H, right: DROP_DOWN_TRIGGER_PADDING_H })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.triggerBackground())
    .borderRadius(MD3_RADIUS_FULL)
    .border({ width: 1, color: this.triggerBorderColor() })
    .onClick(() => {
      this.toggleExpanded();
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  groupTabsView() {
    Row() {
      ForEach(this.groups, (group: DropDownMenuGroup, index: number) => {
        Text(group.title)
          .layoutWeight(1)
          .height(DROP_DOWN_GROUP_TAB_HEIGHT)
          .fontSize(DROP_DOWN_GROUP_TAB_FONT_SIZE)
          .fontColor(this.groupTabColor(index))
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .border({
            width: { bottom: DROP_DOWN_GROUP_UNDERLINE },
            color: this.groupTabUnderlineColor(index),
          })
          .onClick(() => {
            this.switchGroup(index);
          })
          .hoverEffect(HoverEffect.Highlight)
      }, (group: DropDownMenuGroup, index: number) => `${group.id}-${index}`)
    }
    .width('100%')
    .margin({ bottom: DROP_DOWN_PANEL_PADDING })
  }

  @Builder
  optionRow(option: DropDownOption) {
    Row() {
      Text(option.title)
        .layoutWeight(1)
        .fontSize(DROP_DOWN_OPTION_FONT_SIZE)
        .fontColor(this.optionColor(option.id))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      if (this.isSelected(option.id)) {
        HIcon({ name: 'checkmark', iconSize: DROP_DOWN_CHECK_FONT_SIZE,
          color: this.colors.primary })
      }
    }
    .width('100%')
    .height(DROP_DOWN_OPTION_HEIGHT)
    .padding({ left: DROP_DOWN_PANEL_PADDING, right: DROP_DOWN_PANEL_PADDING })
    .alignItems(VerticalAlign.Center)
    .borderRadius(MD3_RADIUS_SMALL)
    .backgroundColor(this.optionBackground(option.id))
    .onClick(() => {
      this.handleOptionTap(option);
    })
    .hoverEffect(HoverEffect.Highlight)
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.updatePressed(option.id);
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.updatePressed('');
      }
    })
  }

  @Builder
  panelView() {
    Column() {
      if (this.groups.length > 1) {
        this.groupTabsView()
      }

      Scroll() {
        Column() {
          ForEach(this.activeOptions(), (option: DropDownOption) => {
            this.optionRow(option)
          }, (option: DropDownOption) => option.id)
        }
        .width('100%')
      }
      .width('100%')
      .constraintSize({ maxHeight: this.maxPanelHeight })
      .scrollBar(BarState.Auto)

      if (this.showReset) {
        Divider()
          .color(this.colors.outlineVariant)
          .margin({ top: DROP_DOWN_PANEL_PADDING })

        Text(this.resetText)
          .width('100%')
          .height(DROP_DOWN_OPTION_HEIGHT)
          .fontSize(DROP_DOWN_OPTION_FONT_SIZE)
          .fontColor(this.colors.error)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.handleReset();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .width('100%')
    .padding(DROP_DOWN_PANEL_PADDING)
    .backgroundColor(this.colors.surfaceContainerHigh)
    .borderRadius(MD3_RADIUS_MEDIUM)
    .border({ width: 1, color: this.colors.outlineVariant })
    .shadow({
      radius: MD3_ELEVATION_LEVEL3,
      color: this.panelShadowColor(),
      offsetX: 0,
      offsetY: MD3_ELEVATION_LEVEL3,
    })
  }
  /** 系统菜单内容：分组 + 选项（选中态用 HIcon checkmark，不再拼 Unicode 勾号） */
  @Builder
  systemMenu() {
    Menu() {
      ForEach(this.groups, (g: DropDownMenuGroup) => {
        MenuItemGroup({ header: g.title }) {
          ForEach(g.options, (o: DropDownOption) => {
            MenuItem() {
              Row({ space: 6 }) {
                Text(o.title)
                if (this.isSelected(o.id)) {
                  HIcon({ name: 'checkmark', iconSize: 14, color: this.colors.primary })
                }
              }
            }
              .onClick(() => {
                this.handleOptionTap(o);
              })
              .hoverEffect(HoverEffect.Highlight)
          }, (o: DropDownOption) => g.id + '|' + o.id)
        }
      }, (g: DropDownMenuGroup) => g.id)

      if (this.showReset && this.hasSelection()) {
        MenuItem({
          content: this.resetText
        })
          .onClick(() => {
            this.handleReset();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
  }

  build() {
    Column() {
      if (this.hasGroups()) {
        // 系统组件：Button + bindMenu（弹出层、遮罩、关闭、键盘可达性由框架实现）
        Button(this.triggerText())
          .buttonStyle(ButtonStyleMode.NORMAL)
          .height(MD3_TOUCH_TARGET_MIN)
          .fontSize(DROP_DOWN_TRIGGER_FONT_SIZE)
          .fontColor(this.triggerColor())
          .backgroundColor(this.triggerBackground())
          .borderRadius(MD3_RADIUS_FULL)
          .border({ width: 1, color: this.triggerBorderColor() })
          .enabled(this.isEnabled)
          .bindMenu(this.systemMenu, {
            onDisappear: () => {
              this.setExpanded(false);
            },
            // 下拉菜单的液态玻璃（POPUP_MENU）：MenuOptions 继承 ContextMenuOptions，
            // 后者带 systemMaterial 字段。
            // 材质关闭/设备不支持时 materialFor 返回 undefined，等价于不设置，行为不变。
            systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.POPUP_MENU)
          })
      } else {
        Text(this.emptyText)
          .fontSize(DROP_DOWN_GROUP_TAB_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: DROP_DOWN_PANEL_GAP })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: DROP_DOWN_PANEL_GAP })
  }
}
