/**
 * 分组管理页（书架 → 更多 → 分组管理 / 上游 BookshelfOverlay.GroupManageSheet）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/main/bookshelf/BookshelfScreen.kt 的 BookshelfOverlay.GroupManageSheet
 *   entities/BookGroup.kt（book_groups 表）
 *
 * 功能：列出全部分组（内置 + 自定义），新增 / 重命名 / 删除自定义分组。
 * 内置分组（groupId < 1000）只读，不可改名/删除，与上游一致。
 * 新增分组的 groupId 取现有最大值 + 1，避免与内置分组冲突。
 *
 * 数据层：直接走 relationalStore 读写 book_groups（工程此前没有 BookGroupDao），
 * 逻辑全在本文件外的 GroupManager 普通类里，便于 Node 转译断言。
 */
import { relationalStore } from '@kit.ArkData';
import { router } from '@kit.ArkUI';
import { DbProvider } from '../data/db/DbProvider';
import { GroupManager, GroupRow } from '../viewmodel/GroupManager';
import { ToastHelper } from '../ui/ToastHelper';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD,
  HMOS_FONT_TITLE_S, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD
} from '../theme/HmosTokens';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { AppButton, APP_BTN_DANGER_TEXT, APP_BTN_LG, APP_BTN_PRIMARY, APP_BTN_SM, APP_BTN_TEXT, APP_BTN_TEXT_SUBTLE } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct GroupManagePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @State private groups: GroupRow[] = [];
  @State private newName: string = '';
  @State private editingId: number = 0; // 0 = 无编辑中（内置分组是负数，「全部」就是 -1，绝不能用 -1 当哨兵）
  @State private editingName: string = '';
  @State private isLoading: boolean = true;

  private manager: GroupManager | null = null;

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
    // 等 DB 初始化完成（EntryAbility 里是异步 init，直接 getStore 会 DB_NOT_INITIALIZED）
    DbProvider.awaitStore().then((store): void => {
      this.manager = new GroupManager(store);
      this.reload();
    }).catch((e: Error): void => {
      ToastHelper.long('分组管理初始化失败：' + e.message);
      this.isLoading = false;
    });
  }

  private reload(): void {
    if (this.manager === null) {
      return;
    }
    const mgr: GroupManager = this.manager;
    mgr.list().then((rows: GroupRow[]): void => {
      this.groups = rows;
      this.isLoading = false;
    }).catch((e: Error): void => {
      ToastHelper.long('读取分组失败：' + e.message);
      this.isLoading = false;
    });
  }

  private addGroup(): void {
    if (this.manager === null || this.newName.trim().length === 0) {
      return;
    }
    const mgr: GroupManager = this.manager;
    const name: string = this.newName.trim();
    mgr.add(name).then((): void => {
      this.newName = '';
      this.reload();
      ToastHelper.short(`已新建分组「${name}」`);
    }).catch((e: Error): void => {
      ToastHelper.long('新建失败：' + e.message);
    });
  }

  private saveRename(id: number): void {
    if (this.manager === null || this.editingName.trim().length === 0) {
      return;
    }
    const mgr: GroupManager = this.manager;
    const name: string = this.editingName.trim();
    mgr.rename(id, name).then((): void => {
      this.editingId = 0;
      this.reload();
      ToastHelper.short('已重命名');
    }).catch((e: Error): void => {
      ToastHelper.long('重命名失败：' + e.message);
    });
  }

  private togglePrivate(row: GroupRow): void {
    if (this.manager === null || row.isBuiltIn) {
      return;
    }
    const mgr: GroupManager = this.manager;
    const next: boolean = !row.isPrivate;
    mgr.setPrivate(row.groupId, next).then((): void => {
      this.reload();
      ToastHelper.short(next ? `已设为私密分组「${row.groupName}」` : `已取消私密「${row.groupName}」`);
    }).catch((e: Error): void => {
      ToastHelper.long('设置私密失败：' + e.message);
    });
  }

  private removeGroup(row: GroupRow): void {
    if (this.manager === null) {
      return;
    }
    const mgr: GroupManager = this.manager;
    mgr.remove(row.groupId).then((): void => {
      this.reload();
      ToastHelper.short(`已删除分组「${row.groupName}」（书籍未删除）`);
    }).catch((e: Error): void => {
      ToastHelper.long('删除失败：' + e.message);
    });
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  // HarmonyOS 7 标准页面转场：新页淡入并轻微上移，返回时加速淡出
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: 300, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: 16 })
    PageTransitionExit({ type: RouteType.None, duration: 200, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: -8 })
  }

  build() {
    Column() {
      // 顶栏
      Row() {
        Text('分组管理')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        AppButton({
          label: '返回',
          colors: this.colors,
          variant: APP_BTN_TEXT,
          sizeTier: APP_BTN_LG,
          onTap: () => { router.back(); }
        })
      }
      .width('100%')
      .height(HMOS_TITLE_BAR_HEIGHT)
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      .backgroundColor(this.colors.surface)
      .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))

      // 新增分组
      Row() {
        TextInput({ text: this.newName, placeholder: '输入新分组名' })
          .fontSize(HMOS_FONT_BODY_M)
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceVariant)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .layoutWeight(1)
          .onChange((v: string): void => { this.newName = v; })
        AppButton({
          label: '新建',
          colors: this.colors,
          variant: APP_BTN_PRIMARY,
          sizeTier: APP_BTN_LG,
          marginLeft: 8,
          onTap: () => { this.addGroup(); }
        })
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_CARD })

      if (this.isLoading) {
        Text('加载中…')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 60 })
      } else if (this.groups.length === 0) {
        Text('还没有分组')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 60 })
      } else {
        Scroll() {
          Column() {
            ForEach(this.groups, (row: GroupRow): void => {
              Row() {
                if (GroupManager.isEditingRow(this.editingId, row)) {
                  TextInput({ text: this.editingName })
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.colors.onSurface)
                    .backgroundColor(this.colors.surfaceVariant)
                    .borderRadius(HMOS_RADIUS_BUTTON)
                    .layoutWeight(1)
                    .onChange((v: string): void => { this.editingName = v; })
                  AppButton({
                    label: '保存',
                    colors: this.colors,
                    variant: APP_BTN_TEXT,
                    sizeTier: APP_BTN_SM,
                    onTap: () => { this.saveRename(row.groupId); }
                  })
                } else {
                  Text(row.groupName)
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.colors.onSurface)
                    .layoutWeight(1)
                  if (!row.isBuiltIn) {
                    AppButton({
                      label: row.isPrivate ? '私密' : '公开',
                      colors: this.colors,
                      variant: row.isPrivate ? APP_BTN_DANGER_TEXT : APP_BTN_TEXT_SUBTLE,
                      sizeTier: APP_BTN_SM,
                      marginLeft: 8,
                      onTap: () => { this.togglePrivate(row); }
                    })
                    AppButton({
                      label: '改名',
                      colors: this.colors,
                      variant: APP_BTN_TEXT,
                      sizeTier: APP_BTN_SM,
                      onTap: () => {
                        this.editingId = row.groupId;
                        this.editingName = row.groupName;
                      }
                    })
                    AppButton({
                      label: '删除',
                      colors: this.colors,
                      variant: APP_BTN_DANGER_TEXT,
                      sizeTier: APP_BTN_SM,
                      onTap: () => { this.removeGroup(row); }
                    })
                  } else {
                    Text('内置')
                      .fontSize(HMOS_FONT_BODY_S)
                      .fontColor(this.colors.onSurfaceVariant)
                  }
                }
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
              .padding({ left: 12, right: 12 })
              .borderRadius(HMOS_RADIUS_CARD)
              .backgroundColor(this.colors.surfaceContainerLow)
              .margin({ bottom: 6 })
            // key 必须带上 isPrivate：GroupRow 是普通类（非 @Observed），
            // 只靠 groupId 作 key 时，切换私密后 key 不变 → ArkUI 不重建该行，
            // 标签会一直停在旧值（真机实测：Toast 已提示成功，按钮仍是「公开」）
            }, (row: GroupRow): string => `${row.groupId}-${row.isPrivate ? 1 : 0}`)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
        }
        .layoutWeight(1)
        .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }
}
