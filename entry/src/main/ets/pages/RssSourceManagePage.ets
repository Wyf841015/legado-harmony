/**
 * 订阅源管理页（订阅 → 更多菜单 → 订阅源管理）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/main/rss/RssSourceManageActivity.kt（路由 MainRouteRssSourceManage）
 *   · 订阅源列表：名称 / 地址 / 分组 / 启用开关
 *   · 导入（JSON 粘贴，支持覆盖或跳过同地址）
 *   · 新建 / 编辑（跳 MainRouteRssSourceEdit ↔ RssSourceEditPage）
 *   · 长按删除（二次确认）+ 搜索
 *
 * 数据：RssViewModel（← RssSourceDao）＋ backup/RssSourceIO.ets（本次新建的整源 JSON 解析）
 */
import { router } from '@kit.ArkUI';
import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { ArrayDataSource } from '../ui/LazyData';
import { ToastHelper } from '../ui/ToastHelper';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG, HMOS_RADIUS_SMALL, HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { RssViewModel, RssSourceRow } from '../viewmodel/RssViewModel';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct RssSourceManagePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: RssViewModel = new RssViewModel(null);
  /** 订阅源数据源（可导入几百上千个源，用 LazyForEach 只建可视区） */
  private rowSource: ArrayDataSource<RssSourceRow> = new ArrayDataSource<RssSourceRow>([], (): RssSourceRow => new RssSourceRow('', '', '', '', false, 0, false));

  /* 导入弹窗 */
  @State private showImport: boolean = false;
  @State private importText: string = '';
  @State private importOverwrite: boolean = true;

  /* 删除确认 */
  @State private deleteUrl: string = '';
  @State private deleteName: string = '';

  /* ── 多选（上游 selectedIds / inSelectionMode） ── */
  @State private selectedUrls: string[] = [];
  /* ── 分组过滤（上游 groupFilter：全部/启用/禁用/需登录/无分组/具体分组） ── */
  @State private groupFilter: string = '';
  /** 分组过滤条选项（含特殊过滤项 + 实际分组名） */
  @State private groupChips: string[] = [];
  /* ── 分组管理 Sheet ── */
  @State private showGroupSheet: boolean = false;
  @State private groupOldName: string = '';
  @State private groupNewName: string = '';
  /* ── 批量加/移分组弹窗：'' 关闭 / 'add' / 'remove' ── */
  @State private batchGroupAction: string = '';
  @State private batchGroupDraft: string = '';
  /* ── 批量删除确认 ── */
  @State private confirmBatchDelete: boolean = false;

  aboutToAppear(): void {
    // 从书源页扫码过来时带 qrImport 参数：预填并打开导入弹窗，
    // 让用户看到内容、确认覆盖策略后再导（不静默直接写库）
    const params = router.getParams() as Record<string, string>;
    if (params !== null && params !== undefined) {
      const incoming: string = params.qrImport === undefined ? '' : params.qrImport;
      if (incoming.length > 0) {
        this.importText = incoming;
        this.showImport = true;
      }
    }
    RssViewModel.create().then((vm: RssViewModel) => {
      this.vm = vm;
      return vm.loadSources();
    }).then((): void => {
      this.syncRows();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  onPageShow(): void {
    // 从编辑页返回后刷新
    if (this.vm.loadedOnce) {
      this.vm.refresh().then((): void => {
        this.afterVm();
      }).catch(() => {});
    }
  }

  /** 把 vm.rows 推进 LazyForEach 数据源（所有改动 rows 的路径都过 afterVm） */
  private syncRows(): void {
    this.refreshGroupChips();
    this.rowSource.setItems(this.filteredRows());
  }

  private afterVm(): void {
    this.syncRows();
    if (this.vm.lastMessage.length > 0) {
      ToastHelper.short(this.vm.lastMessage);
    }
  }

  private goEdit(url: string): void {
    router.pushUrl({ url: 'pages/RssSourceEditPage', params: { sourceUrl: url } })
      .then((): void => {
        // 编辑页返回后由 onPageShow 刷新
      })
      .catch((e: Error) => {
        ToastHelper.short(`打开失败：${e.message}`);
      });
  }

  private doImport(): void {
    this.vm.importJson(this.importText, this.importOverwrite).then((): void => {
      this.showImport = false;
      this.importText = '';
      this.afterVm();
    }).catch((e: Error) => {
      ToastHelper.short(`导入失败：${e.message}`);
    });
  }

  /** 导出全部订阅源为 JSON（对照 ReplaceRulePage.exportRules 的文件保存模式） */
  private exportRules(): void {
    const count: number = this.vm.sources.length;
    if (count === 0) {
      ToastHelper.short('还没有订阅源可导出');
      return;
    }
    const content: string = this.vm.exportJson(true);
    const name: string = `rss_sources_${Date.now()}.json`;
    const opts = new picker.DocumentSaveOptions();
    opts.newFileNames = [name];
    const pickerView = new picker.DocumentViewPicker(getContext(this));
    pickerView.save(opts).then((uris: string[]): void => {
      if (uris.length === 0) {
        return;
      }
      const file = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, content);
      fs.closeSync(file);
      ToastHelper.short(`已导出 ${count} 个订阅源`);
    }).catch((raw: ESObject): void => {
      ToastHelper.short(`导出失败：${raw}`);
    });
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.confirmBatchDelete) {
      this.confirmBatchDelete = false;
      return true;
    }
    if (this.showGroupSheet) {
      this.showGroupSheet = false;
      return true;
    }
    if (this.showImport) {
      this.showImport = false;
      return true;
    }
    return false;
  }

  /**
   * 列表项左滑露出的「删除」按钮。
   *
   * 只填 deleteUrl / deleteName，复用页面已有的二次确认遮罩 ——
   * 滑动删除是破坏性操作，不能滑一下就删掉。
   */
  @Builder
  deleteSwipeAction(row: RssSourceRow) {
    Row() {
      HIcon({ name: 'trash', iconSize: 20, color: this.colors.onError })
      Text('删除')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onError)
        .margin({ left: 4 })
    }
    .width(88)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.colors.error)
    .onClick(() => {
      this.deleteUrl = row.url;
      this.deleteName = row.name;
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  build() {
    Stack() {
      Navigation() {
        Column() {
          this.searchBar()
          if (this.groupChips.length > 0) {
            this.groupFilterRow()
          }

          // 不能套 Scroll：LazyForEach 只有在可滚动容器自身里才按需创建，
          // 被 Scroll 包住时框架会把全部源一次性建出来（等于退回 ForEach）
          List() {
            if (this.vm.isEmpty) {
              ListItem() {
                this.emptyView()
              }
              .accessibilityGroup(true)
            } else {
              LazyForEach(this.rowSource, (row: RssSourceRow) => {
                ListItem() {
                  this.sourceCard(row)
                }
                // 左滑显示删除（走二次确认，不直接删）
                .swipeAction({ end: this.deleteSwipeAction.bind(this, row) })
              }, (row: RssSourceRow) => `${row.url}|${row.enabled}`)
            }
            ListItem() {
              Column() {
                Blank().height(HMOS_GAP_SECTION)
              }
            }
            .accessibilityLevel('no')
          }
          .layoutWeight(1)
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_SECTION })
          .scrollBar(BarState.Off)

          if (this.selectedUrls.length > 0) {
            this.batchBar()
          }
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.colors.background)
        .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
      }
      .hideTitleBar(false)
      .title('订阅源管理', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showImport) {
        this.importOverlay()
      } else if (this.deleteUrl.length > 0) {
        this.deleteOverlay()
      } else if (this.confirmBatchDelete) {
        this.batchDeleteOverlay()
      } else if (this.batchGroupAction.length > 0) {
        this.batchGroupOverlay()
      } else if (this.showGroupSheet) {
        this.groupManageOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /* ─────────── 标题栏 ─────────── */

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Text(` ${this.vm.totalCount}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
      Text('调试')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .height(CIRCLE_BTN_SIZE)
        .padding({ left: 6, right: 6 })
        .onClick((): void => {
          router.pushUrl({
            url: 'pages/SourceDebugPage',
            params: { type: 'rss' }
          }).catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
      Text(this.selectedUrls.length > 0 ? '取消' : '选择')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .height(CIRCLE_BTN_SIZE)
        .padding({ left: 6, right: 6 })
        .onClick((): void => {
          this.selectedUrls = this.selectedUrls.length > 0 ? [] : this.selectableUrls();
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('导入')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .height(CIRCLE_BTN_SIZE)
        .padding({ left: 6, right: 6 })
        .onClick((): void => {
          this.importText = '';
          this.showImport = true;
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('导出')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .height(CIRCLE_BTN_SIZE)
        .padding({ left: 6, right: 6 })
        .onClick((): void => {
          this.exportRules();
        })
        .hoverEffect(HoverEffect.Highlight)
      Stack() {
          HIcon({ name: 'add', iconSize: 20,
            color: this.colors.onPrimary })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.primary)
        .accessibilityDescription('新建订阅源')
        .onClick((): void => {
          this.goEdit('');
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.vm.keyword, placeholder: '搜索订阅源名称或地址' })
        .layoutWeight(1)
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .onChange((v: string): void => {
          this.vm.setKeyword(v);
        })
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
  }

  /* ═══════════ 分组过滤 / 多选 / 批量（对照上游 RssSourceScreen） ═══════════ */

  /** 过滤条选项：固定 5 个特殊项 + 实际分组名（上游 groupFilter） */
  private refreshGroupChips(): void {
    const out: string[] = ['全部', '启用', '禁用', '需登录', '无分组'];
    for (let i = 0; i < this.vm.groupOptions.length; i++) {
      const g: string = this.vm.groupOptions[i].group;
      if (g.length > 0 && out.indexOf(g) < 0) {
        out.push(g);
      }
    }
    this.groupChips = out;
    if (this.groupFilter.length === 0) {
      this.groupFilter = '全部';
    }
  }

  /** 按 groupFilter 过滤后的行（列表与「全选」都用它） */
  private filteredRows(): RssSourceRow[] {
    const all: RssSourceRow[] = this.vm.rows;
    const f: string = this.groupFilter;
    if (f.length === 0 || f === '全部') {
      return all;
    }
    const out: RssSourceRow[] = [];
    for (let i = 0; i < all.length; i++) {
      const r: RssSourceRow = all[i];
      let hit: boolean = false;
      if (f === '启用') {
        hit = r.enabled;
      } else if (f === '禁用') {
        hit = !r.enabled;
      } else if (f === '需登录') {
        hit = r.hasLogin;
      } else if (f === '无分组') {
        hit = r.group.trim().length === 0;
      } else {
        hit = RssViewModel.groupMembers(r.group).indexOf(f) >= 0;
      }
      if (hit) {
        out.push(r);
      }
    }
    return out;
  }

  private selectableUrls(): string[] {
    const rows: RssSourceRow[] = this.filteredRows();
    const out: string[] = [];
    for (let i = 0; i < rows.length; i++) {
      out.push(rows[i].url);
    }
    return out;
  }

  private isSelected(url: string): boolean {
    return this.selectedUrls.indexOf(url) >= 0;
  }

  private toggleSelect(url: string): void {
    const next: string[] = this.selectedUrls.slice();
    const at: number = next.indexOf(url);
    if (at >= 0) {
      next.splice(at, 1);
    } else {
      next.push(url);
    }
    this.selectedUrls = next;
  }

  /** 反选（上游 InvertSelection） */
  private invertSelection(): void {
    const all: string[] = this.selectableUrls();
    const next: string[] = [];
    for (let i = 0; i < all.length; i++) {
      if (this.selectedUrls.indexOf(all[i]) < 0) {
        next.push(all[i]);
      }
    }
    this.selectedUrls = next;
  }

  private applyGroupFilter(name: string): void {
    this.groupFilter = name;
    this.rowSource.setItems(this.filteredRows());
  }

  /* ─────────── 分组过滤条 ─────────── */

  @Builder
  groupFilterRow() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.groupChips, (name: string): void => {
          Text(name)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.groupFilter === name ? this.colors.onPrimary : this.colors.onSurfaceVariant)
            .height(30)
            .padding({ left: 12, right: 12 })
            .borderRadius(HMOS_RADIUS_FULL)
            .backgroundColor(this.groupFilter === name ? this.colors.primary
              : this.colors.surfaceContainerHigh)
            .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .onClick((): void => {
              this.applyGroupFilter(name);
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (name: string): string => name)
        Text('分组管理')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .height(30)
          .padding({ left: 12, right: 12 })
          .borderRadius(HMOS_RADIUS_FULL)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
          .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .onClick((): void => {
            this.groupOldName = '';
            this.groupNewName = '';
            this.showGroupSheet = true;
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(38)
    .margin({ bottom: 4 })
  }

  /* ─────────── 批量操作栏 ─────────── */

  @Builder
  batchBar() {
    Column() {
      Row() {
        Text(`已选 ${this.selectedUrls.length}`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text('全选')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .padding({ left: 8, right: 8 })
          .onClick((): void => {
            this.selectedUrls = this.selectableUrls();
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('反选')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .padding({ left: 8, right: 8 })
          .onClick((): void => {
            this.invertSelection();
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 6, bottom: 6 })

      Scroll() {
        Row({ space: 8 }) {
          this.batchBtn('启用', (): void => { this.doBatchEnabled(true); })
          this.batchBtn('禁用', (): void => { this.doBatchEnabled(false); })
          this.batchBtn('加分组', (): void => {
            this.batchGroupAction = 'add';
            this.batchGroupDraft = '';
          })
          this.batchBtn('移出分组', (): void => {
            this.batchGroupAction = 'remove';
            this.batchGroupDraft = '';
          })
          this.batchBtn('删除', (): void => {
            this.confirmBatchDelete = true;
          })
        }
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .height(40)
    }
    .width('100%')
    .backgroundColor(this.colors.surfaceContainerHigh)
  }

  @Builder
  batchBtn(label: string, action: () => void) {
    Text(label)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(this.colors.primary)
      .height(30)
      .padding({ left: 12, right: 12 })
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
      .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .onClick(action).hoverEffect(HoverEffect.Highlight)
  }

  private doBatchEnabled(enabled: boolean): void {
    const urls: string[] = this.selectedUrls.slice();
    if (urls.length === 0) {
      return;
    }
    this.vm.setEnabledBatch(urls, enabled).then((n: number): void => {
      this.selectedUrls = [];
      ToastHelper.short(this.vm.lastMessage);
    }).catch((e: Error) => {
      ToastHelper.short(`操作失败：${e.message}`);
    });
  }

  private doBatchGroup(): void {
    const urls: string[] = this.selectedUrls.slice();
    const name: string = this.batchGroupDraft.trim();
    const isAdd: boolean = this.batchGroupAction === 'add';
    this.batchGroupAction = '';
    this.batchGroupDraft = '';
    if (urls.length === 0) {
      return;
    }
    const task: Promise<number> = isAdd ? this.vm.addGroupBatch(urls, name)
      : this.vm.removeGroupBatch(urls, name);
    task.then((n: number): void => {
      this.selectedUrls = [];
      ToastHelper.short(this.vm.lastMessage);
    }).catch((e: Error) => {
      ToastHelper.short(`操作失败：${e.message}`);
    });
  }

  private doBatchDelete(): void {
    const urls: string[] = this.selectedUrls.slice();
    this.confirmBatchDelete = false;
    if (urls.length === 0) {
      return;
    }
    this.vm.deleteBatch(urls).then((n: number): void => {
      this.selectedUrls = [];
      ToastHelper.short(this.vm.lastMessage);
    }).catch((e: Error) => {
      ToastHelper.short(`删除失败：${e.message}`);
    });
  }

  @Builder
  batchDeleteOverlay() {
    Column() {
      Column() {
        Text('批量删除')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`将删除 ${this.selectedUrls.length} 个订阅源及其文章与收藏，不可撤销。`)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 16 })
        Row() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
            .onClick((): void => {
              this.confirmBatchDelete = false;
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('删除')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onError)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.error)
            .margin({ left: 12 })
            .onClick((): void => {
              this.doBatchDelete();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
      }
      .width('82%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  @Builder
  batchGroupOverlay() {
    Column() {
      Column() {
        Text(this.batchGroupAction === 'add' ? '加入分组' : '移出分组')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 4 })
        Text(`作用于已选的 ${this.selectedUrls.length} 个订阅源`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 12 })
        TextInput({ text: this.batchGroupDraft, placeholder: '输入分组名' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .onChange((v: string): void => {
            this.batchGroupDraft = v;
          })
        Row() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
            .onClick((): void => {
              this.batchGroupAction = '';
              this.batchGroupDraft = '';
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('确定')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .margin({ left: 12 })
            .onClick((): void => {
              this.doBatchGroup();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 16 })
      }
      .width('82%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  /* ─────────── 分组管理（上游 GroupManageBottomSheet） ─────────── */

  @Builder
  groupManageOverlay() {
    Column() {
      Column() {
        Text('分组管理')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: HMOS_GAP_CARD, bottom: 8 })

        Text('重命名 / 删除分组（对全部订阅源生效）')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, bottom: 8 })

        List() {
          ForEach(this.actualGroups(), (name: string): void => {
            ListItem() {
              Row() {
                Text(name)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text('重命名')
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(this.colors.primary)
                  .padding({ left: 8, right: 8 })
                  .onClick((): void => {
                    this.groupOldName = name;
                    this.groupNewName = name;
                  })
                  .hoverEffect(HoverEffect.Highlight)
                Text('删除')
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(this.colors.error)
                  .padding({ left: 8, right: 8 })
                  .onClick((): void => {
                    this.vm.deleteGroup(name).then((): void => {
                      ToastHelper.short(this.vm.lastMessage);
                      this.refreshAfterGroupChange();
                    }).catch((e: Error) => {
                      ToastHelper.short(`删除失败：${e.message}`);
                    });
                  })
                  .hoverEffect(HoverEffect.Highlight)
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
              .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD })
            }
          }, (name: string): string => name)
        }
        .constraintSize({ maxHeight: 260 })
        .scrollBar(BarState.Off)

        if (this.groupOldName.length > 0) {
          Row() {
            TextInput({ text: this.groupNewName, placeholder: '新的分组名' })
              .layoutWeight(1)
              .height(HMOS_TOUCH_TARGET_MIN)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurface)
              .backgroundColor(this.colors.surfaceContainer)
              .borderRadius(HMOS_RADIUS_BUTTON)
              .onChange((v: string): void => {
                this.groupNewName = v;
              })
            Text('保存')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.onPrimary)
              .height(32)
              .padding({ left: 12, right: 12 })
              .borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor(this.colors.primary)
              .margin({ left: 8 })
              .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .onClick((): void => {
                const from: string = this.groupOldName;
                const to: string = this.groupNewName.trim();
                this.groupOldName = '';
                if (to.length === 0 || to === from) {
                  return;
                }
                this.vm.renameGroup(from, to).then((): void => {
                  ToastHelper.short(this.vm.lastMessage);
                  this.refreshAfterGroupChange();
                }).catch((e: Error) => {
                  ToastHelper.short(`重命名失败：${e.message}`);
                });
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          .width('100%')
          .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 8 })
        }

        Text('关闭')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.primary)
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)
          .textAlign(TextAlign.Center)
          .margin({ top: 8 })
          .onClick((): void => {
            this.showGroupSheet = false;
            this.groupOldName = '';
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .padding({ bottom: 8 })
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius({ topLeft: MD3_RADIUS_LARGE, topRight: MD3_RADIUS_LARGE })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    .backgroundColor($r('app.color.scrim'))
    .onClick((): void => {
      this.showGroupSheet = false;
      this.groupOldName = '';
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /** 实际分组名（排除 5 个固定过滤项） */
  private actualGroups(): string[] {
    const fixed: string[] = ['全部', '启用', '禁用', '需登录', '无分组'];
    const out: string[] = [];
    for (let i = 0; i < this.groupChips.length; i++) {
      const g: string = this.groupChips[i];
      if (fixed.indexOf(g) < 0) {
        out.push(g);
      }
    }
    return out;
  }

  private refreshAfterGroupChange(): void {
    this.refreshGroupChips();
    if (this.groupChips.indexOf(this.groupFilter) < 0) {
      this.groupFilter = '全部';
    }
    this.rowSource.setItems(this.filteredRows());
  }

  /* ─────────── 订阅源卡 ─────────── */

  @Builder
  sourceCard(row: RssSourceRow) {
    Column() {
      Row() {
        // 选择模式下的勾选圈（上游 SelectionItemCard）
        if (this.selectedUrls.length > 0) {
          Stack() {
            if (this.isSelected(row.url)) {
              HIcon({ name: 'check', iconSize: 16, color: this.colors.onPrimary })
            }
          }
          .width(22)
          .height(22)
          .borderRadius(HMOS_RADIUS_FULL)
          .borderWidth(2)
          .borderColor(this.isSelected(row.url) ? this.colors.primary : this.colors.outline)
          .backgroundColor(this.isSelected(row.url) ? this.colors.primary : Color.Transparent)
          .margin({ right: 8 })
        }
        // 图标或首字占位
        if (row.icon.length > 0) {
          Image(row.icon)
            .width(32)
            .height(32)
            .borderRadius(HMOS_RADIUS_SMALL)
            .objectFit(ImageFit.Cover)
            .alt($r('app.media.app_icon'))
        } else {
          Column() {
            Text(row.name.length > 0 ? row.name.substring(0, 1) : '?')
              .fontSize(HMOS_FONT_BODY_L)
              .fontColor(this.colors.onSecondaryContainer)
          }
          .width(32)
          .height(32)
          .borderRadius(HMOS_RADIUS_SMALL)
          .backgroundColor(this.colors.secondaryContainer)
          .justifyContent(FlexAlign.Center)
        }

        Column() {
          Text(row.name.length > 0 ? row.name : '(未命名)')
            .fontSize(HMOS_FONT_BODY_L)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.colors.onSurface)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Text(row.url)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 10 })

        Toggle({ type: ToggleType.Switch, isOn: row.enabled })
          .selectedColor(this.colors.primary)
          .onChange((_: boolean): void => {
            this.vm.toggleEnabled(row.url).then((): void => {
              this.afterVm();
            }).catch((e: Error) => {
              ToastHelper.short(`操作失败：${e.message}`);
            });
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (row.group.length > 0) {
        Row() {
          Text(row.group)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.primary)
            .height(22)
            .padding({ left: 8, right: 8 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
          Blank()
        }
        .width('100%')
        .margin({ top: 8 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .onClick((): void => {
      if (this.selectedUrls.length > 0) {
        this.toggleSelect(row.url);
        return;
      }
      this.goEdit(row.url);
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(LongPressGesture().onAction((): void => {
      if (this.selectedUrls.length > 0) {
        this.toggleSelect(row.url);
        return;
      }
      // 长按进入选择模式并选中当前项（上游长按即多选入口）
      this.selectedUrls = [row.url];
    }))
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'circle_fill_half', iconSize: 48, color: this.colors.onSurfaceVariant })
        .margin({ bottom: 12 })
      Text('还没有订阅源\n点右上「导入」粘贴订阅源 JSON，或「+」手动新建')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 96 })
    .alignItems(HorizontalAlign.Center)
  }

  /* ─────────── 导入弹窗 ─────────── */

  @Builder
  importOverlay() {
    Column() {
      Column() {
        Text('导入订阅源')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 4 })
        Text('粘贴 JSON 或网址：JSON 支持数组、{"sources":[...]} 或单个对象；'
          + '只填网址且不是订阅源 JSON 时，会存成单网址源，点开按网页打开')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ bottom: 12 })

        TextArea({
          text: this.importText,
          placeholder: 'URL 或 JSON，例如\nhttps://legado.aoaostar.com\n\n[{"sourceUrl":"https://...","sourceName":"..."}]'
        })
          .height(180)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .onChange((v: string): void => {
            this.importText = v;
          })

        Row() {
          Text('同地址覆盖已有')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.importOverwrite })
            .selectedColor(this.colors.primary)
            .onChange((v: boolean): void => {
              this.importOverwrite = v;
            })
        }
        .width('100%')
        .height(HMOS_TOUCH_TARGET_MIN)
        .margin({ top: 8 })

        Row() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
            .onClick((): void => {
              this.showImport = false;
              this.importText = '';
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('开始导入')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .margin({ left: 12 })
            .onClick((): void => {
              this.doImport();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width('92%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  /* ─────────── 删除确认 ─────────── */

  @Builder
  deleteOverlay() {
    Column() {
      Column() {
        Text('删除订阅源')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`确定删除「${this.deleteName}」？该源的已读记录与收藏会一并移除。`)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 16 })
        Row() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
            .onClick((): void => {
              this.deleteUrl = '';
              this.deleteName = '';
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('删除')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onError)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.error)
            .margin({ left: 12 })
            .onClick((): void => {
              const url: string = this.deleteUrl;
              this.deleteUrl = '';
              this.deleteName = '';
              this.vm.deleteSource(url).then((): void => {
                this.afterVm();
              }).catch((e: Error) => {
                ToastHelper.short(`删除失败：${e.message}`);
              });
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
      }
      .width('82%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }
}
