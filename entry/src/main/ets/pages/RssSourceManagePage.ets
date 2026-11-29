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
import { ArrayDataSource } from '../ui/LazyData';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG, HMOS_RADIUS_SMALL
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
    this.rowSource.setItems(this.vm.rows);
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

  build() {
    Stack() {
      Column() {
        this.topBar()
        this.searchBar()

        // 不能套 Scroll：LazyForEach 只有在可滚动容器自身里才按需创建，
        // 被 Scroll 包住时框架会把全部源一次性建出来（等于退回 ForEach）
        List() {
          if (this.vm.isEmpty) {
            ListItem() {
              this.emptyView()
            }
          } else {
            LazyForEach(this.rowSource, (row: RssSourceRow) => {
              ListItem() {
                this.sourceCard(row)
              }
            }, (row: RssSourceRow) => `${row.url}|${row.enabled}`)
          }
          ListItem() {
            Column() {
              Blank().height(HMOS_GAP_SECTION)
            }
          }
        }
        .layoutWeight(1)
        .width('100%')
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_SECTION })
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)

      if (this.showImport) {
        this.importOverlay()
      } else if (this.deleteUrl.length > 0) {
        this.deleteOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /* ─────────── 标题栏 ─────────── */

  @Builder
  topBar() {
    Row() {
      HIcon({ name: 'back', iconSize: 24, color: $r('app.color.font_primary') })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .accessibilityDescription('返回')
        .onClick((): void => {
          router.back();
        })
      Text('订阅源管理')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .margin({ left: 4 })
      Text(` ${this.vm.totalCount}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
      Blank()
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
      Text('导入')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .height(CIRCLE_BTN_SIZE)
        .padding({ left: 6, right: 6 })
        .onClick((): void => {
          this.importText = '';
          this.showImport = true;
        })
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
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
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

  /* ─────────── 订阅源卡 ─────────── */

  @Builder
  sourceCard(row: RssSourceRow) {
    Column() {
      Row() {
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
              .fontSize(16)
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
      this.goEdit(row.url);
    })
    .gesture(LongPressGesture().onAction((): void => {
      this.deleteUrl = row.url;
      this.deleteName = row.name;
    }))
  }

  @Builder
  emptyView() {
    Column() {
      Text('\u25D5')
        .fontSize(48)
        .fontColor(this.colors.onSurfaceVariant)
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
        Text('粘贴 JSON：支持数组、{"sources":[...]} 或单个对象')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ bottom: 12 })

        TextArea({ text: this.importText, placeholder: '[{"sourceUrl":"https://...","sourceName":"..."}]' })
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
