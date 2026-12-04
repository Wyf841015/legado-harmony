/*
 * 阅读概览页（对照上游 ui/book/readRecord/ReadRecordOverviewScreen.kt）
 *
 * 上游把阅读记录拆成两个页面：ReadRecordScreen（逐条记录）与
 * ReadRecordOverviewScreen（汇总）。本工程此前只有前者，概览整页缺失。
 *
 * 本页提供三块：
 *   ① 汇总卡：累计时长 / 累计本数 / 今日时长
 *   ② 近 30 天日历热力图：按日总时长分档着色
 *   ③ 阅读排行：按累计时长降序 Top N
 *
 * 数据全部来自 ReadRecordDao 现有聚合方法（getSummary / getDailyTotals /
 * getReadDates / getReadRecordsSortedByLastRead），单设备场景 deviceId 传空串。
 *
 * 未实现（诚实标注）：时间线视图与「聚合/最新」三视图切换、按作者合并同名记录、
 * 阅读字数口径（readWords 已有字段但未在 UI 呈现）。
 */
import { router } from '@kit.ArkUI';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_RADIUS_CARD, HMOS_RADIUS_TAG } from '../theme/HmosTokens';
import { ReadRecordViewModel } from '../viewmodel/ReadRecordViewModel';
import { DailyReadTotal } from '../data/repository/ReadRecordRepository';
import { ReadRecord } from '../core/ReadRecord';
import { HIcon } from '../ui/HarmonyIcon';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const PAGE_PADDING: number = 16;
const CIRCLE_BTN_SIZE: number = 36;
/** 排行最多显示多少本 */
const RANKING_LIMIT: number = 10;
/** 热力图每周列数（30 天约 5 列） */
const HEAT_COLUMNS: number = 6;
/** 热力图色阶：0 格 + 4 档 */
const HEAT_LEVELS: number[] = [0.08, 0.22, 0.42, 0.66, 0.95];

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 把毫秒时长压成 0~4 档（用于热力图上色） */
function heatLevel(ms: number, maxMs: number): number {
  if (ms <= 0 || maxMs <= 0) {
    return 0;
  }
  const ratio: number = ms / maxMs;
  if (ratio < 0.25) {
    return 1;
  }
  if (ratio < 0.5) {
    return 2;
  }
  if (ratio < 0.75) {
    return 3;
  }
  return 4;
}

@Entry
@Component
struct ReadRecordOverviewPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: ReadRecordViewModel = new ReadRecordViewModel(null);
  @State private errorText: string = '';

  /** 首次进入时框架会调；「从子页返回」时由 onPageShow 调同一条链路 */
  aboutToAppear(): void {
    this.reloadPage();
  }

  /**
   * 从子页返回时刷新。
   *
   * 本页是 @Entry 页面，onPageShow 由框架调用；之前缺这个钩子，
   * 所以在子页新增/删除/编辑之后返回，看到的仍是旧列表。
   * 首次显示会紧接着 aboutToAppear 再触发一次，用 firstShowHandled 跳过。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.reloadPage();
  }

  private firstShowHandled: boolean = false;

  /** 原来的 aboutToAppear 实现，原封不动搬过来，保证两条触发路径行为一致 */
  private reloadPage(): void {
      ReadRecordViewModel.create().then((vm: ReadRecordViewModel): Promise<void> => {
        this.vm = vm;
        return vm.loadOverview();
      }).catch((raw: ESObject): void => {
        this.errorText = `${raw}`;
      });
  
  }

  /** 热力图用的最大值（决定色阶上限） */
  private maxDailyMs(): number {
    let max: number = 0;
    const list: DailyReadTotal[] = this.vm.dailies;
    for (let i = 0; i < list.length; i++) {
      if (list[i].readTime > max) {
        max = list[i].readTime;
      }
    }
    return max;
  }

  @Builder
  topBar() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: 'chevron_left', iconSize: 22, color: this.colors.onSurface })
      }
      .width(CIRCLE_BTN_SIZE)
      .height(CIRCLE_BTN_SIZE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .accessibilityDescription('返回')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        router.back();
      })

      Text('阅读概览')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .margin({ left: 12 })
        .layoutWeight(1)

      Button('记录')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .height(CIRCLE_BTN_SIZE)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick((): void => {
          router.back();
        })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    // 沉浸光感（HarmonyOS 7）：顶栏 ULTRA_THIN + 兜底底色（材质生效时底色被忽略）
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
  }

  /** 汇总卡：三格横排 */
  @Builder
  summaryCard() {
    Row() {
      this.summaryCell('累计时长', this.vm.summary.totalReadTimeText, this.colors.primary)
      Divider()
        .vertical(true)
        .height(36)
        .color(this.colors.outlineVariant)
      this.summaryCell('累计本数', `${this.vm.summary.bookCount}`, this.colors.onSurface)
      Divider()
        .vertical(true)
        .height(36)
        .color(this.colors.outlineVariant)
      this.summaryCell('今日', this.vm.summary.todayReadTimeText, this.colors.tertiary)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .justifyContent(FlexAlign.SpaceEvenly)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  summaryCell(label: string, value: string, color: number) {
    Column() {
      Text(value.length > 0 ? value : '—')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(color)
        .maxLines(1)
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ top: 4 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  /** 近 30 天热力图 */
  @Builder
  heatmap() {
    Column() {
      Text(`最近 ${this.vm.dailies.length} 天`)
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 10 })

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.vm.dailies, (d: DailyReadTotal) => {
          Column() {
            Text(d.readTime > 0 ? d.readTimeText : '')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Clip })
          }
          .width(44)
          .height(34)
          .justifyContent(FlexAlign.Center)
          .borderRadius(HMOS_RADIUS_TAG)
          .margin({ right: 6, bottom: 6 })
          .backgroundColor(this.colors.primary)
          .opacity(HEAT_LEVELS[heatLevel(d.readTime, this.maxDailyMs())])
          .accessibilityText(`${d.date}：${d.readTime > 0 ? d.readTimeText : '未阅读'}`)
        }, (d: DailyReadTotal) => `heat-${d.date}`)
      }
      .width('100%')

      if (this.vm.dailies.length === 0) {
        Text('最近没有阅读记录')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .alignItems(HorizontalAlign.Start)
  }

  /** 阅读排行 */
  @Builder
  rankingCard() {
    Column() {
      Text('阅读排行')
        .fontSize(HMOS_FONT_BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .width('100%')
        .margin({ bottom: 8 })

      if (this.vm.ranking.length === 0) {
        Text('还没有排行数据')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
      }

      ForEach(this.vm.ranking.slice(0, RANKING_LIMIT), (r: ReadRecord, i: number) => {
        Row() {
          Text(`${i + 1}`)
            .fontSize(HMOS_FONT_BODY_S)
            .fontWeight(FontWeight.Bold)
            .fontColor(i < 3 ? this.colors.primary : this.colors.onSurfaceVariant)
            .width(24)
          Column() {
            Text(r.bookName.length > 0 ? r.bookName : '未知书名')
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.colors.onSurface)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(r.bookAuthor.length > 0 ? r.bookAuthor : '未知作者')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Text(this.durationOf(r.readTime))
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .width('100%')
        .padding({ top: 8, bottom: 8 })
        .alignItems(VerticalAlign.Center)
      }, (r: ReadRecord) => `rank-${r.bookName}#${r.bookAuthor}`)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .alignItems(HorizontalAlign.Start)
  }

  /** 毫秒 → 「X小时Y分」 */
  private durationOf(ms: number): string {
    if (ms <= 0) {
      return '—';
    }
    const minutes: number = Math.floor(ms / 60000);
    if (minutes < 60) {
      return `${minutes}分`;
    }
    const hours: number = Math.floor(minutes / 60);
    const rest: number = minutes % 60;
    return rest > 0 ? `${hours}小时${rest}分` : `${hours}小时`;
  }

  build() {
    Column() {
      this.topBar()

      if (this.vm.overviewLoading) {
        Column() {
          LoadingProgress()
            .width(40)
            .height(40)
            .color(this.colors.primary)
          Text('统计中…')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 8 })
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.errorText.length > 0) {
        Column() {
          Text('统计失败')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
          Text(this.errorText)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 6 })
            .textAlign(TextAlign.Center)
        }
        .layoutWeight(1)
        .width('100%')
        .padding(PAGE_PADDING)
        .justifyContent(FlexAlign.Center)
      } else {
        Scroll() {
          Column() {
            this.summaryCard()
            Column().height(HMOS_GAP_CARD)
            this.heatmap()
            Column().height(HMOS_GAP_CARD)
            this.rankingCard()
          }
          .width('100%')
          .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 24 })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
  }
}
