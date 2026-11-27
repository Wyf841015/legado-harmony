/**
 * 首页 —— 阅读仪表盘。
 *
 * **逐项对照** legado-with-MD3 上游（本地参考 /vol2/1000/legado-ref）：
 *   app/src/main/java/io/legado/app/ui/main/home/HomeScreen.kt（1463 行）
 *   卡片顺序与真机截图一致：最近阅读 → 累计阅读/阅读时长（带图标并排）
 *   → 今日阅读目标（环形进度 + 铅笔编辑）→ WebDAV 备份（显示最近备份时间）
 *
 * 文案（取自上游 values-zh-rCN/strings.xml）：
 *   home（首页）、home_recent_reading（最近阅读）、home_no_recent_reading（暂无阅读记录）
 *   home_total_read_books（累计阅读）+ unit_books（本）
 *   home_total_reading_time（阅读时长）+ unit_hours（小时）
 *   home_dashboard_settings（首页组件，截图里是齿轮按钮）
 *   今日阅读目标卡与 WebDAV 卡片文案按截图对齐。
 *
 * 数据来源：
 *   · viewmodel/HomeViewModel.ets → ReadRecordDao 的四个统计查询（此前孤儿，本次接线）
 *   · 阅读目标与最近备份时间 → utils/AppPrefs.ets（preferences 落盘，重启不丢）
 *
 * HarmonyOS 7 规范落地：左右边缘 16vp、区块间距 24vp、卡片圆角 16vp、触控 ≥44vp、
 * 顶部标题栏沉浸光感 ULTRA_THIN、数字用 Display 档、圆形按钮 36vp。
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BottomNav, MainTab, routeOfTab, labelOfTab } from '../ui/BottomNav';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_DISPLAY_S, HMOS_FONT_TITLE_M,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_SMALL, HMOS_RADIUS_BUTTON, HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HomeViewModel } from '../viewmodel/HomeViewModel';
import { HomeRecentBookRow } from '../data/dao/ReadRecordDao';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 顶部圆形按钮尺寸（对齐截图的圆形图标按钮） */
const CIRCLE_BTN_SIZE: number = 36;
/** 环形进度直径 */
const RING_SIZE: number = 132;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct HomePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: HomeViewModel = new HomeViewModel(null);
  /** 阅读目标编辑弹窗 */
  @State private showGoalEditor: boolean = false;
  @State private goalInput: string = '';

  aboutToAppear(): void {
    this.boot();
  }

  onPageShow(): void {
    if (this.vm.loadedOnce) {
      const ctx = getContext(this) as common.UIAbilityContext;
      this.vm.loadPrefs(ctx).then(() => this.vm.refresh()).catch((e: Error) => {
        ToastHelper.short(`刷新失败：${e.message}`);
      });
    }
  }

  private boot(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    HomeViewModel.create().then((vm: HomeViewModel) => {
      this.vm = vm;
      return vm.loadPrefs(ctx);
    }).then(() => {
      return this.vm.loadDashboard();
    }).catch((e: Error) => {
      ToastHelper.short(`首页数据加载失败：${e.message}`);
    });
  }

  private go(route: string): void {
    router.pushUrl({ url: route }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  /** 打开阅读目标编辑弹窗（预填当前目标） */
  private openGoalEditor(): void {
    this.goalInput = `${this.vm.readingGoalMinutes}`;
    this.showGoalEditor = true;
  }

  /** 保存阅读目标 */
  private saveGoal(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const n: number = Number(this.goalInput);
    if (!Number.isFinite(n) || n <= 0) {
      ToastHelper.short('请输入大于 0 的分钟数');
      return;
    }
    this.vm.saveReadingGoal(ctx, n).then((ok: boolean) => {
      if (ok) {
        this.showGoalEditor = false;
        ToastHelper.short(this.vm.lastMessage);
      } else {
        ToastHelper.short(this.vm.lastMessage);
      }
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  build() {
    Stack() {
      Column() {
        this.topBar()

        Scroll() {
          Column() {
            // ── 最近阅读 ──
            this.recentCard()

            // ── 累计阅读 / 阅读时长（带图标并排）──
            Row() {
              this.statCard('\u25A5', '累计阅读', `${this.vm.totalReadBooks}`, '本')
              Blank().width(HMOS_GAP_CARD)
              this.statCard('\u25F4', '阅读时长', this.vm.totalHoursText(), '小时')
            }
            .width('100%')
            .margin({ top: HMOS_GAP_CARD })

            // ── 今日阅读目标（环形 + 铅笔编辑）──
            this.goalCard()

            // ── WebDAV 备份（显示最近备份时间）──
            this.backupCard()

            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)

        BottomNav({
          current: MainTab.HOME,
          colors: this.colors,
          onSelect: (tab: MainTab): void => {
            if (tab === MainTab.HOME) {
              return;
            }
            const route: string = routeOfTab(tab);
            if (route.length === 0) {
              ToastHelper.short(`「${labelOfTab(tab)}」尚未实现`);
              return;
            }
            router.replaceUrl({ url: route }).catch((e: Error) => {
              ToastHelper.short(`切换失败：${e.message}`);
            });
          }
        })
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)

      if (this.showGoalEditor) {
        this.goalEditorOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /* ─────────── 标题栏（首页 + 齿轮 + 更多） ─────────── */

  @Builder
  topBar() {
    Row() {
      Text('首页')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
      Blank()
      // 齿轮 = 首页组件（上游 home_dashboard_settings）
      Text('\u2699')
        .fontSize(18)
        .fontColor(this.colors.onSurfaceVariant)
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .textAlign(TextAlign.Center)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .margin({ right: 8 })
        .accessibilityDescription('首页组件')
        .onClick((): void => {
          ToastHelper.short('首页组件管理即将开放（自定义卡片显隐与排序）');
        })
      Stack() {
          HIcon({ name: 'more', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('更多菜单')
        .bindMenu([
          { value: '刷新数据', action: () => {
            this.vm.refresh().catch((e: Error) => {
              ToastHelper.short(`刷新失败：${e.message}`);
            });
          } },
          { value: '阅读目标', action: () => {
            this.openGoalEditor();
          } },
          { value: '设置', action: () => {
            this.go('pages/SettingsPage');
          } },
          { value: '备份与恢复', action: () => {
            this.go('pages/BackupPage');
          } }
        ])
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
  }

  /* ─────────── 最近阅读 ─────────── */

  @Builder
  recentCard() {
    Column() {
      // 卡片内标题：书签图标 + 最近阅读
      Row() {
        Text('\u25C7')
          .fontSize(16)
          .fontColor(this.colors.primary)
          .margin({ right: 6 })
        Text('最近阅读')
          .fontSize(HMOS_FONT_TITLE_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
        Blank()
      }
      .width('100%')
      .padding({ bottom: 10 })

      if (this.vm.hasRecent()) {
        // 第一本用大行展示（封面 + 大书名 + 作者）
        this.recentPrimary(this.vm.recentBooks[0])
        // 其余本用小封面横排（对齐截图统计卡上方的封面缩略图区）
        if (this.vm.recentBooks.length > 1) {
          Row() {
            ForEach(this.vm.recentBooks.slice(1, 5), (row: HomeRecentBookRow) => {
              this.recentThumb(row)
            }, (row: HomeRecentBookRow) => `${row.recordName}-${row.recordAuthor}`)
            Blank()
          }
          .width('100%')
          .margin({ top: 12 })
        }
      } else {
        Text('暂无阅读记录')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .padding({ top: 16, bottom: 16 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /** 最近在读的第一本：封面 + 书名 + 作者（上游此卡不带阅读进度） */
  @Builder
  recentPrimary(row: HomeRecentBookRow) {
    Row() {
      this.coverOf(row, 56, 76)
      Column() {
        Text(row.recordName)
          .fontSize(HMOS_FONT_TITLE_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(row.recordAuthor.length > 0 ? row.recordAuthor : '佚名')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 4 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 12 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .onClick((): void => {
      if (this.vm.canOpen(row)) {
        router.pushUrl({ url: 'pages/BookInfoPage', params: { bookUrl: row.bookUrl } })
          .catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
      } else {
        ToastHelper.short('该书已不在书架');
      }
    })
  }

  /** 其余最近阅读：小封面 + 单行书名 */
  @Builder
  recentThumb(row: HomeRecentBookRow) {
    Column() {
      this.coverOf(row, 44, 60)
      Text(row.recordName)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width(60)
        .margin({ top: 4 })
    }
    .width(60)
    .margin({ right: 12 })
    .onClick((): void => {
      if (this.vm.canOpen(row)) {
        router.pushUrl({ url: 'pages/BookInfoPage', params: { bookUrl: row.bookUrl } })
          .catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
      } else {
        ToastHelper.short('该书已不在书架');
      }
    })
  }

  /** 封面：有图用图，无图用首字占位 */
  @Builder
  coverOf(row: HomeRecentBookRow, w: number, h: number) {
    if (row.coverUrl.length > 0 || row.customCoverUrl.length > 0) {
      Image(row.customCoverUrl.length > 0 ? row.customCoverUrl : row.coverUrl)
        .width(w)
        .height(h)
        .borderRadius(HMOS_RADIUS_SMALL)
        .objectFit(ImageFit.Cover)
        .backgroundColor(this.colors.surfaceVariant)
    } else {
      Column() {
        Text(row.recordName.length > 0 ? row.recordName.substring(0, 1) : '?')
          .fontSize(18)
          .fontColor(this.colors.onSecondaryContainer)
      }
      .width(w)
      .height(h)
      .borderRadius(HMOS_RADIUS_SMALL)
      .backgroundColor(this.colors.secondaryContainer)
      .justifyContent(FlexAlign.Center)
    }
  }

  /* ─────────── 统计卡片（左图标 + 标签 + 大数字 + 单位） ─────────── */

  @Builder
  statCard(glyph: string, label: string, value: string, unit: string) {
    Row() {
      Text(glyph)
        .fontSize(20)
        .fontColor(this.colors.primary)
        .width(28)
        .textAlign(TextAlign.Center)
        .margin({ right: 8 })
      Column() {
        Text(label)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        Row() {
          Text(value)
            .fontSize(HMOS_FONT_DISPLAY_S)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.onSurface)
          Text(unit)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ left: 4, bottom: 4 })
          Blank()
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)
        .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .layoutWeight(1)
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 今日阅读目标（环形进度 + 铅笔） ─────────── */

  @Builder
  goalCard() {
    Column() {
      Row() {
        Text('\u25CE')
          .fontSize(16)
          .fontColor(this.colors.primary)
          .margin({ right: 6 })
        Text('今日阅读目标')
          .fontSize(HMOS_FONT_TITLE_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
        Blank()
        // 铅笔：编辑目标分钟数
        Text('\u270E')
          .fontSize(16)
          .fontColor(this.colors.onSurfaceVariant)
          .width(CIRCLE_BTN_SIZE)
          .height(CIRCLE_BTN_SIZE)
          .textAlign(TextAlign.Center)
          .borderRadius(CIRCLE_BTN_SIZE / 2)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .accessibilityDescription('编辑阅读目标')
          .onClick((): void => {
            this.openGoalEditor();
          })
      }
      .width('100%')

      // 环形进度（Ring 全环；环内「已读 / 目标」+「分钟」）
      Stack() {
        Progress({ value: this.vm.goalRatio(), total: 100, type: ProgressType.Ring })
          .width(RING_SIZE)
          .height(RING_SIZE)
          .color(this.colors.primary)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
          .style({ strokeWidth: 12 })
        Column() {
          Text(this.vm.goalMainText())
            .fontSize(HMOS_FONT_DISPLAY_S)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.vm.goalReached() ? this.colors.primary : this.colors.onSurface)
          Text('分钟')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 2 })
        }
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .height(RING_SIZE + 12)
      .margin({ top: 8 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── WebDAV 备份（显示最近备份时间） ─────────── */

  @Builder
  backupCard() {
    Row() {
      Text('\u2601')
        .fontSize(20)
        .fontColor(this.colors.primary)
        .width(28)
        .textAlign(TextAlign.Center)
      Column() {
        Text('WebDAV 备份')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .width('100%')
        Text(this.vm.backupText())
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 8 })
      Text('\u203A')
        .fontSize(18)
        .fontColor(this.colors.onSurfaceVariant)
    }
    .width('100%')
    .height(HMOS_TOUCH_TARGET_MIN + 16)
    .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD })
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.go('pages/BackupPage');
    })
  }

  /* ─────────── 阅读目标编辑弹窗 ─────────── */

  @Builder
  goalEditorOverlay() {
    Column() {
      Column() {
        Text('今日阅读目标')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 4 })
        Text('设定每天想阅读的分钟数')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 16 })
        TextInput({ text: this.goalInput, placeholder: '例如 30' })
          .type(InputType.Number)
          .height(44)
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .onChange((v: string): void => {
            this.goalInput = v;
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
              this.showGoalEditor = false;
            })
          Text('保存')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .margin({ left: 12 })
            .onClick((): void => {
              this.saveGoal();
            })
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
    .onClick((): void => {
      this.showGoalEditor = false;
    })
  }
}
