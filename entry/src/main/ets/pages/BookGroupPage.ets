/**
 * 书架分组管理（对照上游 ui/main/bookshelf/group/）。
 *
 * 之前 `book_groups` 只有建表语句，BookDao 里也只是拿它算私密/公开分组掩码，
 * 没有任何 CRUD —— 用户建不了自定义分组，书架永远只有内置分组那几个 tab。
 *
 * 本页做三件事：
 *   · 建组 / 改名 / 显示开关 / 删除（删组会把该位从所有书的掩码里摘掉）
 *   · 显示每组多少本书（按位拆开计数，一本书可属多组）
 *   · 「按标签规则自动分组」：一条按钮把 tag_group_rules 应用到全库，报处理结果
 *
 * 位值语义：`groupId` 本身就是位值（1、2、4…），由 DAO 自动分配。
 */
import { HIcon } from '../ui/HarmonyIcon';
import { DropDownMenu, DropDownAction } from '../ui/DropDownMenu';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookGroupDao, AutoGroupService, AutoGroupResult } from '../data/dao/BookGroupDao';
import { BookGroup } from '../core/BookGroup';
import { isGroupBit } from '../core/BookGroupBits';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_RADIUS_FULL, HMOS_FONT_TITLE_S,
  HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON, HMOS_BUTTON_HEIGHT_NORMAL} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

/** 本组排序的可选方式（-1 跟随全局 / 0 最新阅读 / 1 书名 / 2 作者 / 3 手动） */
const SORT_LABELS: string[] = ['跟随全局', '最新阅读', '书名', '作者', '手动'];

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct BookGroupPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private groupMoreExpanded: boolean = false;
  @State private groups: BookGroup[] = [];
  @State private counts: string = '';
  @State private newName: string = '';
  @State private editingId: number = 0;
  @State private editingName: string = '';
  @State private busy: boolean = false;

  private dao: BookGroupDao | null = null;

  /** 首次显示紧跟 aboutToAppear，跳过一次，避免开页查两遍库 */
  private firstShowHandled: boolean = false;

  /**
   * 从子页返回时刷新。本页是 @Entry 页面，这个钩子由框架调用;
   * 缺了它就是「在子页改完数据，返回看到的还是旧列表」。
   * 这里调用的方法与 aboutToAppear 里是同一个，行为一致。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.reload();
  }

  aboutToAppear(): void {
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new BookGroupDao(store);
      return this.reload();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async reload(): Promise<void> {
    const dao: BookGroupDao | null = this.dao;
    if (dao === null) {
      return;
    }
    this.groups = await dao.all();
    const map: Map<number, number> = await dao.bookCounts();
    const parts: string[] = [];
    for (let i = 0; i < this.groups.length; i++) {
      const g: BookGroup = this.groups[i];
      const c: number | undefined = map.get(g.groupId);
      parts.push(`${g.groupName} ${c === undefined ? 0 : c} 本`);
    }
    this.counts = parts.length === 0 ? '还没有自定义分组' : parts.join(' · ');
  }

  private async createGroup(): Promise<void> {
    const dao: BookGroupDao | null = this.dao;
    if (dao === null) {
      return;
    }
    const name: string = this.newName.trim();
    if (name.length === 0) {
      ToastHelper.short('分组名不能为空');
      return;
    }
    try {
      const existed: BookGroup | null = await dao.byName(name);
      if (existed !== null) {
        ToastHelper.short('同名分组已存在');
        return;
      }
      const id: number = await dao.insert(name);
      this.newName = '';
      await this.reload();
      ToastHelper.short(`已建分组「${name}」（位值 ${id}）`);
    } catch (raw) {
      ToastHelper.short(`建组失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  private async saveRename(group: BookGroup): Promise<void> {
    const dao: BookGroupDao | null = this.dao;
    if (dao === null) {
      return;
    }
    const name: string = this.editingName.trim();
    if (name.length === 0) {
      ToastHelper.short('分组名不能为空');
      return;
    }
    try {
      await dao.rename(group.groupId, name);
      this.editingId = 0;
      this.editingName = '';
      await this.reload();
      ToastHelper.short('已改名');
    } catch (raw) {
      ToastHelper.short(`改名失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  /** 私密分组：切换后给出明确提示（用户需要知道去哪儿看回来） */
  private async togglePrivate(group: BookGroup): Promise<void> {
    const dao: BookGroupDao | null = this.dao;
    if (dao === null || this.busy) {
      return;
    }
    this.busy = true;
    try {
      const next: boolean = !group.isPrivate;
      await dao.setPrivate(group.groupId, next);
      ToastHelper.short(next ? '已设为私密分组（书架需二次确认展开）' : '已取消私密');
      await this.reload();
    } catch (raw) {
      ToastHelper.short(`操作失败：${raw}`);
    } finally {
      this.busy = false;
    }
  }

  /** 下拉刷新开关 */
  private async toggleRefresh(group: BookGroup): Promise<void> {
    const dao: BookGroupDao | null = this.dao;
    if (dao === null || this.busy) {
      return;
    }
    this.busy = true;
    try {
      const next: boolean = !group.enableRefresh;
      await dao.setEnableRefresh(group.groupId, next);
      ToastHelper.short(next ? '已允许下拉刷新' : '已关闭下拉刷新');
      await this.reload();
    } catch (raw) {
      ToastHelper.short(`操作失败：${raw}`);
    } finally {
      this.busy = false;
    }
  }

  /** 本组排序方式 */
  private async setSort(group: BookGroup, bookSort: number): Promise<void> {
    const dao: BookGroupDao | null = this.dao;
    if (dao === null || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await dao.setBookSort(group.groupId, bookSort);
      ToastHelper.short(`已设为${SORT_LABELS[this.sortIndexOf(bookSort)]}`);
      await this.reload();
    } catch (raw) {
      ToastHelper.short(`操作失败：${raw}`);
    } finally {
      this.busy = false;
    }
  }

  /** bookSort 值 → SORT_LABELS 下标 */
  private sortIndexOf(bookSort: number): number {
    if (bookSort === 0) {
      return 1;
    }
    if (bookSort === 1) {
      return 2;
    }
    if (bookSort === 2) {
      return 3;
    }
    if (bookSort === 3) {
      return 4;
    }
    return 0;
  }

  private async toggleShow(group: BookGroup): Promise<void> {
    const dao: BookGroupDao | null = this.dao;
    if (dao === null) {
      return;
    }
    try {
      await dao.setShow(group.groupId, !group.show);
      await this.reload();
    } catch (raw) {
      ToastHelper.short(`操作失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  private async deleteGroup(group: BookGroup): Promise<void> {
    const dao: BookGroupDao | null = this.dao;
    if (dao === null) {
      return;
    }
    try {
      await dao.delete(group.groupId);
      await this.reload();
      ToastHelper.short(`已删除「${group.groupName}」，书已从该组摘出`);
    } catch (raw) {
      ToastHelper.short(`删除失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  /** 把「标签分组规则」应用到全库 */
  private async applyTagRules(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const service: AutoGroupService = new AutoGroupService(store);
      const result: AutoGroupResult = await service.apply();
      await this.reload();
      if (result.ruleCount === 0) {
        ToastHelper.long('没有可用的分组规则。先在上一个页面加一条「标签分组规则」');
      } else {
        ToastHelper.long(`规则 ${result.ruleCount} 条：新建分组 ${result.createdGroups} 个，`
          + `更新 ${result.updatedBooks} 本书`);
      }
    } catch (raw) {
      ToastHelper.long(`应用失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    } finally {
      this.busy = false;
    }
  }

  /**
   * 标题栏右侧内容（原自绘顶栏的右侧操作）。
   *
   * 自绘顶栏拿不到系统返回手势与标题动效，且 `.systemMaterial()` 挂在普通 Row 上
   * 不生效（`Material inactive: out of scope`）；改由 Navigation 标题栏承载。
   */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Text('标签规则')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .padding({ left: 10, right: 10, top: 4, bottom: 4 })
        .borderRadius(HMOS_RADIUS_TAG)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .onClick((): void => {
          router.pushUrl({ url: 'pages/HighlightGroupRulePage' });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  groupRow(group: BookGroup) {
    Row() {
      Column() {
        if (this.editingId === group.groupId) {
          TextInput({ text: this.editingName, placeholder: '新分组名' })
            .height(36)
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurface)
            .placeholderColor(this.colors.onSurfaceVariant)
            .onChange((v: string): void => {
              this.editingName = v;
            })
        } else {
          Text(group.groupName)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .width('100%')
        }
        Text(`位值 ${group.groupId} · ${group.show ? '书架显示' : '书架隐藏'}`
          + `${isGroupBit(group.groupId) ? '' : ' · ⚠ 非法位值'}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(group.show ? this.colors.onSurfaceVariant : this.colors.error)
          .width('100%')
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.editingId === group.groupId) {
        Text('保存')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onPrimary)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(this.colors.primary)
          .onClick((): void => {
            this.saveRename(group);
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('取消')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .margin({ left: 6 })
          .onClick((): void => {
            this.editingId = 0;
            this.editingName = '';
          })
          .hoverEffect(HoverEffect.Highlight)
      } else {
        Text('改名')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .onClick((): void => {
            this.editingId = group.groupId;
            this.editingName = group.groupName;
          })
          .hoverEffect(HoverEffect.Highlight)
        Text(group.show ? '隐藏' : '显示')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .margin({ left: 6 })
          .onClick((): void => {
            this.toggleShow(group);
          })
          .hoverEffect(HoverEffect.Highlight)
        DropDownMenu({
          actions: [
            { id: 'private', title: group.isPrivate ? '取消私密分组' : '设为私密分组',
              action: () => { this.togglePrivate(group); } },
            { id: 'refresh', title: group.enableRefresh ? '关闭下拉刷新' : '允许下拉刷新',
              action: () => { this.toggleRefresh(group); } },
            { id: 'sort_global', title: `排序：${SORT_LABELS[this.sortIndexOf(group.bookSort)]} ▸ 跟随全局`,
              action: () => { this.setSort(group, -1); } },
            { id: 'sort_recent', title: '排序：最新阅读', action: () => { this.setSort(group, 0); } },
            { id: 'sort_name', title: '排序：书名', action: () => { this.setSort(group, 1); } },
            { id: 'sort_author', title: '排序：作者', action: () => { this.setSort(group, 2); } },
            { id: 'sort_manual', title: '排序：手动', action: () => { this.setSort(group, 3); } }
          ] as DropDownAction[],
          expanded: $groupMoreExpanded,
          colors: this.colors,
        }) {
          Text('更多')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.colors.surfaceContainerHigh)
            .margin({ left: 6 })
        }
        Text('删除')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.error)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .margin({ left: 6 })
          .onClick((): void => {
            this.deleteGroup(group);
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {
        Scroll() {
          Column() {
            // 新建
            Column() {
              Text('新建分组')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.tertiary)
                .width('100%')
                .margin({ bottom: 8 })
              Row() {
                TextInput({ text: this.newName, placeholder: '分组名，如 玄幻小说' })
                  .height(40)
                  .layoutWeight(1)
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.colors.onSurface)
                  .placeholderColor(this.colors.onSurfaceVariant)
                  .onChange((v: string): void => {
                    this.newName = v;
                  })
                Button('新建')
                  .buttonStyle(ButtonStyleMode.EMPHASIZED)
                  .height(HMOS_BUTTON_HEIGHT_NORMAL)
                  .responseRegion({ x: 0, y: -3, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .margin({ left: 8 })
                  .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                  .onClick((): void => {
                    this.createGroup();
                  })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
            .padding(HMOS_GAP_CARD)
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)
            .alignItems(HorizontalAlign.Start)

            // 自动分组
            Column() {
              Text('按标签规则自动分组')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.tertiary)
                .width('100%')
                .margin({ bottom: 6 })
              Text('把「标签分组规则」应用到全库：命中的书追加对应分组位，'
                + '手动归的组不受影响（只增不减）。规则里写了新分组名会自动建组。')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .lineHeight(18)
              Button(this.busy ? '处理中…' : '立即应用')
                .buttonStyle(ButtonStyleMode.EMPHASIZED)
                .height(HMOS_BUTTON_HEIGHT_NORMAL)
                .responseRegion({ x: 0, y: -3, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .width('100%')
                .margin({ top: 10 })
                .enabled(!this.busy)
                .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
                .onClick((): void => {
                  this.applyTagRules();
                })
            }
            .width('100%')
            .padding(HMOS_GAP_CARD)
            .margin({ top: HMOS_GAP_CARD })
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)
            .alignItems(HorizontalAlign.Start)

            // 列表
            Column() {
              Text(this.counts)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 6 })
              if (this.groups.length === 0) {
                Text('还没有自定义分组。上面建一个，或者在「标签规则」里定规则后回来点「立即应用」。')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
                  .lineHeight(18)
              } else {
                ForEach(this.groups, (group: BookGroup) => {
                  this.groupRow(group)
                }, (group: BookGroup) => `g-${group.groupId}`)
              }
            }
            .width('100%')
            .padding(HMOS_GAP_CARD)
            .margin({ top: HMOS_GAP_CARD })
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)
            .alignItems(HorizontalAlign.Start)

            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('书架分组', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
