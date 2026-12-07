/**
 * 文件管理页（我的 → 其它 → 文件管理）。
 *
 * 职责：查看应用自身占用的文件（备份 / 听书音频 / 应用数据 / 缓存 / 临时），并清理。
 * 对照 legado-with-MD3 上游的本地导入与缓存/下载目录管理入口（MainRouteImportLocal 等）。
 *
 * **安全边界**：所有路径必须位于进程沙箱（filesDir / cacheDir / tempDir）内，
 * 判断单点在 FileManageViewModel.isAllowedPath()；根目录本身禁止删除。
 * 本页不做任何沙箱外的读写。
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { ToastHelper } from '../ui/ToastHelper';
import { FileUtils } from '../utils/FileUtils';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_DISPLAY_S, HMOS_FONT_SUBTITLE_L, HMOS_FONT_TITLE_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD,
  HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { FileManageViewModel, FileRow, FileGroup, BreadcrumbItem } from '../viewmodel/FileManageViewModel';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct FileManagePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: FileManageViewModel = new FileManageViewModel();
  /** 待删路径（'' = 无） */
  @State private deletePath: string = '';
  @State private deleteName: string = '';
  @State private deleteIsDir: boolean = false;

  aboutToAppear(): void {
    // FileUtils 需要 context 才能拿到沙箱目录；EntryAbility 已初始化过，这里兜底
    if (!FileUtils.isInited()) {
      FileUtils.initWithContext(getContext(this) as common.UIAbilityContext);
      this.vm = new FileManageViewModel();
    }
    this.vm.loadDir().then((): void => {
      this.afterVm();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private afterVm(): void {
    if (this.vm.lastMessage.length > 0) {
      ToastHelper.short(this.vm.lastMessage);
    }
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Stack() {
      Navigation() {
        Column() {
          this.groupBar()
          this.searchBar()
          this.breadcrumbBar()

          Scroll() {
            Column() {
              this.summaryCard()

              if (this.vm.isEmpty) {
                this.emptyView()
              } else {
                ForEach(this.vm.visibleRows(), (row: FileRow) => {
                  this.fileCard(row)
                }, (row: FileRow) => row.fullPath)
              }
              Blank().height(HMOS_GAP_SECTION)
            }
            .width('100%')
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.colors.background)
        .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
      }
      .hideTitleBar(false)
      .title('文件管理', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.deletePath.length > 0) {
        this.deleteOverlay()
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
      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('刷新')
        .onClick((): void => {
          this.vm.loadDir().then((): void => {
            this.afterVm();
          }).catch((e: Error) => {
            ToastHelper.short(`刷新失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /* ─────────── 分组 chips ─────────── */

  @Builder
  groupBar() {
    Scroll() {
      Row() {
        ForEach(this.vm.groups, (g: FileGroup) => {
          Text(g.label)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(g.key === this.vm.activeKey ? this.colors.onPrimary : this.colors.onSurfaceVariant)
            .height(32)
            .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 14, right: 14 })
            .borderRadius(HMOS_RADIUS_FULL)
            .backgroundColor(g.key === this.vm.activeKey
              ? this.colors.primary
              : this.colors.surfaceContainerHigh)
            .margin({ right: 8 })
            .onClick((): void => {
              this.vm.switchGroup(g.key);
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (g: FileGroup) => g.key)
      }
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    }
    .width('100%')
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .padding({ top: 8, bottom: 8 })
  }

  /* ─────────── 文件名搜索（上游 SearchView） ─────────── */

  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.vm.keyword, placeholder: '搜索当前目录的文件名' })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurface)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .layoutWeight(1)
        .onChange((v: string): void => {
          this.vm.setKeyword(v);
        })
      if (this.vm.keyword.length > 0) {
        Text('清除')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
          .padding({ left: 8 })
          .onClick((): void => {
            this.vm.setKeyword('');
          })
          .hoverEffect(HoverEffect.Highlight)
      }
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 6 })
  }

  /* ─────────── 面包屑（上游 PathAdapter，点任意级直达） ─────────── */

  @Builder
  breadcrumbBar() {
    if (this.vm.breadcrumbs().length > 1) {
      Scroll() {
        Row() {
          ForEach(this.vm.breadcrumbs(), (crumb: BreadcrumbItem, i: number) => {
            Row() {
              if (i > 0) {
                Text('/')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .margin({ left: 4, right: 4 })
              }
              Text(crumb.name)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(i === this.vm.breadcrumbs().length - 1
                  ? this.colors.primary : this.colors.onSurfaceVariant)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .onClick((): void => {
                  if (crumb.path !== this.vm.currentPath) {
                    this.vm.enter(crumb.path);
                    this.afterVm();
                  }
                })
                .hoverEffect(HoverEffect.Highlight)
            }
          }, (crumb: BreadcrumbItem, i: number): string => `${crumb.path}|${i}`)
        }
        .width('100%')
      }
      .scrollBar(BarState.Off)
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 4 })
    }
  }

  /* ─────────── 汇总卡 ─────────── */

  @Builder
  summaryCard() {
    Column() {
      Row() {
        Text(this.vm.activeLabel())
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
        Blank()
        Text(`${this.vm.fileCount} 个文件`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')

      Row() {
        Text(this.vm.totalSizeText)
          .fontSize(HMOS_FONT_DISPLAY_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.primary)
        Text(' 占用')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 4 })
        Blank()
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)
      .margin({ top: 4 })

      // 当前路径（截断显示，太长只留尾部）
      Text(this.vm.currentPath)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 6 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .margin({ bottom: HMOS_GAP_CARD })
  }

  /* ─────────── 文件行 ─────────── */

  @Builder
  fileCard(row: FileRow) {
    Row() {
      Column() {
        Text(row.isDir ? '\u25B8' : '\u25A4')
          .fontSize(HMOS_FONT_SUBTITLE_L)
          .fontColor(row.isDir ? this.colors.primary : this.colors.onSurfaceVariant)
      }
      .width(32)
      .height(32)
      .borderRadius(HMOS_RADIUS_SMALL)
      .backgroundColor(row.isDir
        ? Md3ColorScheme.withAlpha(this.colors.primary, 0.10)
        : this.colors.surfaceContainerHigh)
      .justifyContent(FlexAlign.Center)

      Column() {
        Text(row.name)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Row() {
          Text(row.sizeText)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
          Text(' · ')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
          Text(row.timeText)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .width('100%')
        .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 10 })

      if (row.isDir) {
        HIcon({ name: 'chevron_right', iconSize: 18, color: this.colors.onSurfaceVariant })
      }
    }
    .width('100%')
    .height(HMOS_TOUCH_TARGET_MIN + 8)
    .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD })
    .margin({ bottom: 6 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      if (row.isDir) {
        this.vm.enter(row.fullPath);
      } else {
        ToastHelper.short(`${row.name} · ${row.sizeText} · ${row.timeText}`);
      }
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(LongPressGesture().onAction((): void => {
      this.deletePath = row.fullPath;
      this.deleteName = row.name;
      this.deleteIsDir = row.isDir;
    }))
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'square', iconSize: 48, color: this.colors.onSurfaceVariant })
        .margin({ bottom: 12 })
      Text(this.vm.emptyText)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 64 })
    .alignItems(HorizontalAlign.Center)
  }

  /* ─────────── 删除确认 ─────────── */

  @Builder
  deleteOverlay() {
    Column() {
      Column() {
        Text(this.deleteIsDir ? '删除目录' : '删除文件')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`确定删除「${this.deleteName}」？${this.deleteIsDir ? '目录内所有文件会一并删除。' : ''}此操作不可撤销。`)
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
              this.resetDelete();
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
              const path: string = this.deletePath;
              this.resetDelete();
              let target: FileRow | null = null;
              for (let i = 0; i < this.vm.rows.length; i++) {
                if (this.vm.rows[i].fullPath === path) {
                  target = this.vm.rows[i];
                  break;
                }
              }
              if (target !== null) {
                this.vm.deletePath(target).then((): void => {
                  this.afterVm();
                }).catch((e: Error) => {
                  ToastHelper.short(`删除失败：${e.message}`);
                });
              }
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

  private resetDelete(): void {
    this.deletePath = '';
    this.deleteName = '';
    this.deleteIsDir = false;
  }
}
