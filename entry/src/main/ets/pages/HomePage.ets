/**
 * 首页 —— 阅读仪表盘。
 *
 * **逐项对照** legado-with-MD3 上游（本地参考 /vol2/1000/legado-ref）：
 *   app/src/main/java/io/legado/app/ui/main/home/HomeScreen.kt（1463 行）
 *   · 标题 = R.string.home（首页）
 *   · 右上角：首页组件（home_dashboard_settings）+ 更多菜单（more_menu）
 *   · HomeDashboardContent 卡片顺序：
 *       RecentBookCard（home_recent_reading / home_no_recent_reading + 阅读进度）
 *       StatisticCard × 2（home_total_read_books「累计阅读」unit_books「本」
 *                          home_total_reading_time「阅读时长」unit_hours「小时」）
 *       ReadingGoalCard / WebDavBackupCard（备份入口）
 *   · 文案取自上游 values-zh-rCN/strings.xml，逐字一致。
 *
 * 数据来自 viewmodel/HomeViewModel.ets → ReadRecordDao 的四个统计查询
 * （此前已实现但无页面引用，属于「已实现未接线」，本次正式接上）。
 *
 * HarmonyOS 7 规范落地：左右边缘 16vp、区块间距 24vp、卡片圆角 16vp、触控 ≥44vp、
 * 顶部标题栏沉浸光感 ULTRA_THIN、底部页签 THIN、数字用 Display 档。
 */
import { router } from '@kit.ArkUI';
import { BottomNav, MainTab, routeOfTab, labelOfTab } from '../ui/BottomNav';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_DISPLAY_S, HMOS_FONT_TITLE_M,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_SMALL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HomeViewModel } from '../viewmodel/HomeViewModel';
import { HomeRecentBookRow } from '../data/dao/ReadRecordDao';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct HomePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: HomeViewModel = new HomeViewModel(null);

  aboutToAppear(): void {
    this.boot();
  }

  onPageShow(): void {
    if (this.vm.loadedOnce) {
      this.vm.refresh().catch((e: Error) => {
        ToastHelper.short(`刷新失败：${e.message}`);
      });
    }
  }

  private boot(): void {
    HomeViewModel.create().then((vm: HomeViewModel) => {
      this.vm = vm;
      return vm.loadDashboard();
    }).catch((e: Error) => {
      ToastHelper.short(`首页数据加载失败：${e.message}`);
    });
  }

  private go(route: string): void {
    router.pushUrl({ url: route }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  build() {
    Column() {
      this.topBar()

      Scroll() {
        Column() {
          // ── 最近阅读 ──
          this.recentCard()

          // ── 两个统计卡片并排 ──
          Row() {
            this.statCard('累计阅读', `${this.vm.totalReadBooks}`, '本')
            Blank().width(HMOS_GAP_CARD)
            this.statCard('阅读时长', this.vm.totalHoursText(), '小时')
          }
          .width('100%')
          .margin({ top: HMOS_GAP_CARD })

          // ── 今日阅读 ──
          this.todayCard()

          // ── WebDAV 备份入口（上游 WebDavBackupCard）──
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
  }

  /* ─────────── 标题栏 ─────────── */

  @Builder
  topBar() {
    Row() {
      Text('首页')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
      Blank()
      Text('首页组件')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(HMOS_TOUCH_TARGET_MIN)
        .padding({ left: 8, right: 8 })
        .accessibilityDescription('首页组件')
        .onClick((): void => {
          ToastHelper.short('首页模块管理即将开放（自定义卡片显隐与排序）');
        })
      Text('\u22EE')
        .fontSize(20)
        .fontColor(this.colors.onSurfaceVariant)
        .width(HMOS_TOUCH_TARGET_MIN)
        .height(HMOS_TOUCH_TARGET_MIN)
        .textAlign(TextAlign.Center)
        .accessibilityDescription('更多菜单')
        .onClick((): void => {
          ToastHelper.short('更多菜单即将开放');
        })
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
      Row() {
        Text('最近阅读')
          .fontSize(HMOS_FONT_TITLE_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
        Blank()
      }
      .width('100%')
      .padding({ bottom: 8 })

      if (this.vm.hasRecent()) {
        ForEach(this.vm.recentBooks, (row: HomeRecentBookRow, index: number) => {
          this.recentRow(row, index === this.vm.recentBooks.length - 1)
        }, (row: HomeRecentBookRow) => `${row.recordName}-${row.recordAuthor}`)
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

  @Builder
  recentRow(row: HomeRecentBookRow, isLast: boolean) {
    Column() {
      Row() {
        // 封面（无封面用首字占位）
        if (row.coverUrl.length > 0 || row.customCoverUrl.length > 0) {
          Image(row.customCoverUrl.length > 0 ? row.customCoverUrl : row.coverUrl)
            .width(36)
            .height(48)
            .borderRadius(HMOS_RADIUS_SMALL)
            .objectFit(ImageFit.Cover)
        } else {
          Column() {
            Text(row.recordName.length > 0 ? row.recordName.substring(0, 1) : '?')
              .fontSize(18)
              .fontColor(this.colors.onSecondaryContainer)
          }
          .width(36)
          .height(48)
          .borderRadius(HMOS_RADIUS_SMALL)
          .backgroundColor(this.colors.secondaryContainer)
          .justifyContent(FlexAlign.Center)
        }

        Column() {
          Text(row.recordName)
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onSurface)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Text(row.recordAuthor.length > 0 ? row.recordAuthor : '佚名')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 2 })
          // 进度：第 x / y 章 + 细进度条
          Text(this.vm.progressText(row))
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 2 })
          if (this.vm.progressPercent(row) > 0) {
            Progress({ value: this.vm.progressPercent(row), total: 100, type: ProgressType.Linear })
              .width('100%')
              .height(3)
              .color(this.colors.primary)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.15))
              .margin({ top: 4 })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 12 })
      }
      .width('100%')
      .padding({ top: 8, bottom: 8 })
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

      if (!isLast) {
        Divider()
          .color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
      }
    }
    .width('100%')
  }

  /* ─────────── 统计卡片 ─────────── */

  @Builder
  statCard(label: string, value: string, unit: string) {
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
      .margin({ top: 6 })
    }
    .layoutWeight(1)
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 今日阅读 ─────────── */

  @Builder
  todayCard() {
    Row() {
      Column() {
        Text('今日阅读')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
        Row() {
          Text(this.vm.todayMinutesText())
            .fontSize(HMOS_FONT_TITLE_M)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.onSurface)
          Text('分钟')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ left: 4, bottom: 2 })
          Blank()
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)
        .margin({ top: 4 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── WebDAV 备份入口 ─────────── */

  @Builder
  backupCard() {
    Row() {
      Text('\u2601')
        .fontSize(20)
        .fontColor(this.colors.primary)
        .width(36)
        .textAlign(TextAlign.Center)
      Column() {
        Text('WebDAV 备份')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .width('100%')
        Text('备份书架与阅读进度到云端')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 4 })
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
}
