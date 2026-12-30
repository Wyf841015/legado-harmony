/**
 * 迁移自 legado: app/src/main/java/io/legado/app/ui/widget/components/menu/AppChoiceDropdown.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/menu/AppAnchoredPanel.kt
 *              + app/src/main/java/io/legado/app/ui/widget/components/menu/AppMenuModels.kt
 *
 * 差异：
 *   · 鸿蒙 7 统一操作风格：所有菜单/动作面板都从屏幕底部半模态弹出，与书架页「更多」一致，
 *     不再用锚点下拉的系统 Menu()/bindMenu，也不调用 promptAction.showActionMenu；
 *     弹层、遮罩、拖拽把手、标题栏、关闭按钮、液态玻璃与返回键由 ui/BottomSheet 承载；
 *   · AppMenuModels 的「分组 + 组内选项」结构 → DropDownMenuGroup / DropDownOption；
 *     选中态不由组件持有：组件只按 `selectedIds` 渲染 ✓，点选后把
 *     { 组 id、选项 id、选中与否 } 交给页面，由页面决定单选替换还是多选追加
 *     （对应 legado 里 onCheckedChange 只发事件、状态在 ViewModel 的写法）；
 *   · 展开状态用 @Link 暴露：页面持有的 expanded 同时控制底部面板的挂载与收起；
 *   · 菜单行复用 ui/ListItem（AppListItem），与书架更多菜单同一套行高、分隔线与按下态；
 *   · 颜色全部取 theme token（surfaceContainerLow / onSurface / onSurfaceVariant /
 *     primary / error / outlineVariant / scrim），无硬编码色值。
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
import { TYPO_BODY, TYPO_CAPTION } from '../theme/Typography';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_FULL,
  MD3_TOUCH_TARGET_MIN,
} from '../theme/ThemeTokens';
import { HMOS_FONT_BODY_S } from '../theme/HmosTokens';
import { HIcon } from './HarmonyIcon';
import { AppListItem } from './ListItem';
import { BottomSheet } from './BottomSheet';
import { AppButton, APP_BTN_DANGER_TEXT, APP_BTN_LG } from './AppButton';
/** 触发条高度（vp）：≡ 触控基线下限 */
const DROP_DOWN_TRIGGER_HEIGHT: number = MD3_TOUCH_TARGET_MIN;
/** 触发条左右内边距（vp） */
const DROP_DOWN_TRIGGER_PADDING_H: number = 14;
/** 触发条文字 / 箭头字号（fp） */
const DROP_DOWN_TRIGGER_FONT_SIZE: number = TYPO_BODY;
const DROP_DOWN_ARROW_FONT_SIZE: number = TYPO_CAPTION;
/** 箭头与文字之间的间距 */
const DROP_DOWN_ARROW_GAP: number = 6;
/** 触发条描边不透明度：比纯 outlineVariant 更可辨识，又不抢主色 */
const DROP_DOWN_TRIGGER_BORDER_OPACITY: number = 0.22;
/** 禁用态不透明度（M3 disabled content 38%） */
const DROP_DOWN_DISABLED_OPACITY: number = 0.38;
/** 多选已选多项时的触发条文案模板（{n} 替换为已选数量） */
const DROP_DOWN_MULTI_SUFFIX: string = ' 等 ';
const DROP_DOWN_MULTI_TAIL: string = ' 项';
/** 底部面板行高 / 头尾预留 / 高度上下限（vp）：按菜单条目数自适应，超出后内部滚动 */
const DROP_DOWN_SHEET_ROW_HEIGHT: number = 52;
const DROP_DOWN_SHEET_CHROME_HEIGHT: number = 96;
const DROP_DOWN_SHEET_MIN_HEIGHT: number = 180;
const DROP_DOWN_SHEET_MAX_HEIGHT: number = 560;
const DROP_DOWN_GROUP_TAB_HEIGHT: number = 36;
const DROP_DOWN_GROUP_HEAD_HEIGHT: number = 32;
/** 选中勾尺寸（vp） */
const DROP_DOWN_CHECK_SIZE: number = 20;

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

/**
 * 动作菜单项：点击立即执行，无选中态。
 * 用于替换页面里散落的「value + action 数组菜单」—— 数组形式无法给菜单文字/底板
 * 指定主题 token，深色主题下会退回系统色模式导致看不清。
 */
export interface DropDownAction {
  /** 稳定 id（ForEach key） */
  id: string;
  /** 展示文案 */
  title: string;
  /** 破坏性动作（清空/删除）用 error 色 */
  destructive?: boolean;
  /** 点击立即执行 */
  action: () => void;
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
 * 菜单：一个触发条 + 从屏幕底部弹出的半模态动作/筛选面板。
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
  /** 动作菜单项（非空时进入动作模式：无选中态，点完即执行并收起） */
  @Prop actions: DropDownAction[] = [];
  /** 强制动作模式（actions 可能为空时避免掉回筛选模式显示「暂无可选项」） */
  @Prop actionMode: boolean = false;
  /** 动作模式下触发区在父 Row 中的 layoutWeight（0 = 按内容宽度，1 = 撑满剩余空间） */
  @Prop triggerLayoutWeight: number = 0;
  /** 筛选模式下也使用 triggerSlot 自定义触发区（而非默认胶囊 Button） */
  @Prop customTrigger: boolean = false;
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
  /** 触发区插槽：动作模式下用尾随闭包传入，保留页面原有的图标/文字按钮外观 */
  @BuilderParam triggerSlot: () => void = this.defaultTrigger;

  /** 当前激活的分组下标 */
  @State private activeGroupIndex: number = 0;

  /* ─────────── 以下为逻辑方法（都不叫 build） ─────────── */

  /** 是否动作菜单模式（actions 非空或显式声明） */
  private isActionMode(): boolean {
    return this.actionMode || this.actions.length > 0;
  }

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
    if (!this.isEnabled || (!this.isActionMode() && !this.hasGroups())) {
      return;
    }
    if (this.expanded === next) {
      return;
    }
    this.expanded = next;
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
  }

  /** 点某个选项：报告给页面（优先用调用方传入的所属分组，避免多组弹层时错用激活标签下标）；单选点完收起 */
  private handleOptionTap(option: DropDownOption, groupHint?: DropDownMenuGroup): void {
    if (!this.isEnabled) {
      return;
    }
    const group: DropDownMenuGroup | undefined = groupHint !== undefined ? groupHint : this.activeGroup();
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
    if (!this.multiSelect) {
      this.setExpanded(false);
    }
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

  /** 触发条底色：展开态换成 secondaryContainer 明确「面板已打开」；
   *  收起态用 surfaceContainerHighest（比 surfaceContainerHigh 高一档），
   *  强制深色下与页面底色拉开可辨识的层次，不再「按钮融进背景」。 */
  private triggerBackground(): number {
    return this.expanded ? this.colors.secondaryContainer : this.colors.surfaceContainerHighest;
  }

  /** 触发条描边：收起态用 onSurface 低透明度自适应描边，深浅主题都能看清按钮轮廓；展开态用 secondary */
  private triggerBorderColor(): number {
    return this.expanded
      ? this.colors.secondary
      : Md3ColorScheme.withAlpha(this.colors.onSurface, DROP_DOWN_TRIGGER_BORDER_OPACITY);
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

  /** 点动作项：先收起再执行（避免动作里打开新弹层与菜单重叠） */
  private handleAction(action: DropDownAction): void {
    if (!this.isEnabled) {
      return;
    }
    this.setExpanded(false);
    action.action();
  }

  /** 底部面板标题：动作模式固定「更多」，筛选模式沿用触发条标签 */
  private sheetTitle(): string {
    return this.isActionMode() ? '更多' : this.label;
  }

  /** 底部面板基础高度：按条目数估算，避免两三项时一大片空白、十几项时挤成一屏 */
  private sheetHeight(): number {
    let rows: number = 0;
    if (this.isActionMode()) {
      rows = this.actions.length;
    } else {
      if (this.groups.length > 1) {
        rows += 1;
      }
      for (let i = 0; i < this.groups.length; i++) {
        rows += 1 + this.groups[i].options.length;
      }
      if (this.showReset && this.hasSelection()) {
        rows += 1;
      }
    }
    const raw: number = DROP_DOWN_SHEET_CHROME_HEIGHT + rows * DROP_DOWN_SHEET_ROW_HEIGHT;
    return Math.min(DROP_DOWN_SHEET_MAX_HEIGHT, Math.max(DROP_DOWN_SHEET_MIN_HEIGHT, raw));
  }

  /* ─────────── 以下为 UI 片段 ─────────── */

  /** 筛选模式默认触发条（动作模式由调用方用尾随闭包覆盖） */
  @Builder
  defaultTrigger() {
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

  /** 分组标签行（只在筛选模式存在多组时显示） */
  @Builder
  groupTabsView() {
    Row() {
      ForEach(this.groups, (group: DropDownMenuGroup, index: number) => {
        Text(group.title)
          .layoutWeight(1)
          .height(DROP_DOWN_GROUP_TAB_HEIGHT)
          .fontSize(DROP_DOWN_TRIGGER_FONT_SIZE)
          .fontColor(this.groupTabColor(index))
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .border({
            width: { bottom: 2 },
            color: this.groupTabUnderlineColor(index),
          })
          .onClick(() => {
            this.switchGroup(index);
          })
          .hoverEffect(HoverEffect.Highlight)
      }, (group: DropDownMenuGroup, index: number) => `${group.id}-${index}`)
    }
    .width('100%')
  }

  /** 分组标题（与书架更多菜单同一套弱化文字色） */
  @Builder
  groupHeaderText(title: string) {
    Text(title)
      .fontSize(HMOS_FONT_BODY_S)
      .fontColor(this.colors.onSurfaceVariant)
      .width('100%')
      .height(DROP_DOWN_GROUP_HEAD_HEIGHT)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  /** 选中勾 */
  @Builder
  selectedCheck() {
    HIcon({ name: 'checkmark', iconSize: DROP_DOWN_CHECK_SIZE, color: this.colors.primary })
  }

  /** 底部弹出面板内容：动作列表或分组筛选列表，行样式复用 AppListItem（书架更多菜单同款） */
  @Builder
  sheetContent() {
    Scroll() {
      Column() {
        if (this.isActionMode()) {
          ForEach(this.actions, (a: DropDownAction, index: number) => {
            AppListItem({
              title: a.title,
              destructive: a.destructive === true,
              showDivider: index < this.actions.length - 1,
              colors: this.colors,
              onItemClick: (): void => {
                this.handleAction(a);
              },
            })
          }, (a: DropDownAction) => a.id)
        } else {
          if (this.groups.length > 1) {
            this.groupTabsView()
          }
          ForEach(this.groups, (g: DropDownMenuGroup) => {
            this.groupHeaderText(g.title)
            ForEach(g.options, (o: DropDownOption) => {
              AppListItem({
                title: o.title,
                colors: this.colors,
                onItemClick: (): void => {
                  this.handleOptionTap(o, g);
                },
              }) {
                if (this.isSelected(o.id)) {
                  this.selectedCheck()
                }
              }
            }, (o: DropDownOption) => g.id + '|' + o.id)
          }, (g: DropDownMenuGroup) => g.id)

          if (this.showReset && this.hasSelection()) {
            AppListItem({
              title: this.resetText,
              destructive: true,
              colors: this.colors,
              onItemClick: (): void => {
                this.handleReset();
              },
            })
          }
        }
      }
      .width('100%')
    }
    .width('100%')
    .scrollBar(BarState.Auto)
  }

  /**
   * 底部半模态面板：展开时才挂载，与书架更多菜单的写法完全一致；
   * 零宽高的 BottomSheet 节点不影响触发条所在 Row/Stack 的布局。
   */
  @Builder
  bottomSheetNode() {
    if (this.expanded) {
      BottomSheet({
        show: true,
        title: this.sheetTitle(),
        sheetHeight: this.sheetHeight(),
        showClose: true,
        showEmptyHint: false,
        colors: this.colors,
        onClose: (): void => {
          this.setExpanded(false);
        },
      }) {
        this.sheetContent()
      }
    }
  }

  build() {
    if (this.isActionMode()) {
      // 动作模式：保留调用方原本的图标/文字触发按钮外观，点击后从底部弹出 ActionSheet
      Stack() {
        this.triggerSlot()
        this.bottomSheetNode()
      }
      .layoutWeight(this.triggerLayoutWeight)
      .onClick(() => {
        this.toggleExpanded();
      })
      .hoverEffect(HoverEffect.Highlight)
    } else if (this.customTrigger && this.hasGroups()) {
      // 筛选模式 + 自定义触发器：触发按钮外观交给页面插槽，筛选面板从底部弹出
      Stack() {
        this.triggerSlot()
        this.bottomSheetNode()
      }
      .layoutWeight(this.triggerLayoutWeight)
      .enabled(this.isEnabled)
      .onClick(() => {
        this.toggleExpanded();
      })
      .hoverEffect(HoverEffect.Highlight)
    } else {
      Column() {
        if (this.hasGroups()) {
          Button(this.triggerText())
            .buttonStyle(ButtonStyleMode.NORMAL)
            .height(MD3_TOUCH_TARGET_MIN)
            .fontSize(DROP_DOWN_TRIGGER_FONT_SIZE)
            .fontColor(this.triggerColor())
            .backgroundColor(this.triggerBackground())
            .borderRadius(MD3_RADIUS_FULL)
            .border({ width: 1, color: this.triggerBorderColor() })
            .enabled(this.isEnabled)
            .onClick(() => {
              this.toggleExpanded();
            })
          this.bottomSheetNode()
        } else {
          Text(this.emptyText)
            .fontSize(DROP_DOWN_TRIGGER_FONT_SIZE)
            .fontColor(this.colors.onSurfaceVariant)
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }
}
