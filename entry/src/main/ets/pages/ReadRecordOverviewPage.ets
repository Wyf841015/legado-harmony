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
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { router } from '@kit.ArkUI';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_RADIUS_CARD, HMOS_RADIUS_TAG, HMOS_MARGIN_SIDE, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { ReadRecordViewModel } from '../viewmodel/ReadRecordViewModel';
import { DailyReadTotal } from '../data/repository/ReadRecordRepository';
import { ReadRecord } from '../core/ReadRecord';
import { ReadReport, ReadReportStats, ReadCalendarCell, ReportBook, ReportMonthCell, REPORT_MODE_MONTH, REPORT_MODE_YEAR } from '../viewmodel/ReadReport';
import { ReadRecordDetailRow } from '../data/dao/ReadRecordDao';
import { ReadingHabitReport, HabitTip, analyzeReadingHabits } from '../core/ReadingHabit';
import { HIcon } from '../ui/HarmonyIcon';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const PAGE_PADDING: number = 16;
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
  /** 月报 / 年报 / 月历状态 */
  @State private reportMode: number = REPORT_MODE_MONTH;
  @State private reportYear: number = new Date().getFullYear();
  @State private reportMonth: number = new Date().getMonth() + 1;
  @State private reportStats: ReadReportStats = new ReadReportStats();
  @State private calendarCells: ReadCalendarCell[] = [];
  @State private habitReport: ReadingHabitReport = new ReadingHabitReport();
  private overviewDetails: ReadRecordDetailRow[] = [];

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
      }).then((): void => {
        this.overviewDetails = this.vm.overviewDetails.slice();
        const now: Date = new Date();
        this.reportYear = now.getFullYear();
        this.reportMonth = now.getMonth() + 1;
        this.rebuildReport();
        this.habitReport = analyzeReadingHabits(this.vm.overviewSessions, Date.now());
      }).catch((raw: ESObject): void => {
        this.errorText = `${raw}`;
      });
  
  }

  private rebuildReport(): void {
    const details: ReadRecordDetailRow[] = this.overviewDetails;
    if (this.reportMode === REPORT_MODE_YEAR) {
      this.reportStats = ReadReport.buildStats(details, this.reportYear, 0, true);
    } else {
      this.reportStats = ReadReport.buildStats(details, this.reportYear, this.reportMonth, false);
    }
    this.calendarCells = ReadReport.calendarCells(details, this.reportYear, this.reportMonth,
      ReadReport.dateKey(new Date()));
  }

  private setReportMode(mode: number): void {
    this.reportMode = mode;
    this.rebuildReport();
  }

  private shiftMonth(delta: number): void {
    let y: number = this.reportYear;
    let m: number = this.reportMonth + delta;
    while (m < 1) {
      m += 12;
      y--;
    }
    while (m > 12) {
      m -= 12;
      y++;
    }
    this.reportYear = y;
    this.reportMonth = m;
    this.rebuildReport();
  }

  private shiftYear(delta: number): void {
    this.reportYear = this.reportYear + delta;
    this.rebuildReport();
  }

  private reportMetricText(value: string): string {
    return value.length > 0 ? value : '—';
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

  /**
   * 标题栏右侧内容（原自绘顶栏的右侧操作）。
   *
   * 自绘顶栏拿不到系统返回手势与标题动效，且 `.systemMaterial()` 挂在普通 Row 上
   * 不生效（`Material inactive: out of scope`）；改由 Navigation 标题栏承载。
   */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Button('记录')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(CIRCLE_BTN_SIZE)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick((): void => {
          router.back();
        })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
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

  /** 阅读习惯体检卡片（近 30 天会话统计 + 休息/护眼提示） */
  @Builder
  habitCard() {
    Column() {
      Row() {
        Text('阅读习惯体检')
          .fontSize(HMOS_FONT_BODY_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text(`近 30 天`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (!this.habitReport.hasData) {
        Text('还没有足够的阅读会话数据')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 8 })
      } else {
        Row() {
          Column() {
            Text(this.habitReport.totalText)
              .fontSize(HMOS_FONT_BODY_S)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.primary)
            Text('累计时长')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Column() {
            Text(this.habitReport.avgPerDayText)
              .fontSize(HMOS_FONT_BODY_S)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
            Text('日均')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Column() {
            Text(`${this.habitReport.readDays} 天`)
              .fontSize(HMOS_FONT_BODY_S)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
            Text('阅读天数')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Column() {
            Text(`${this.habitReport.lateNightPercent}%`)
              .fontSize(HMOS_FONT_BODY_S)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.habitReport.lateNightPercent >= 30 ? this.colors.error : this.colors.onSurface)
            Text('深夜占比')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .margin({ top: 10 })
      }
      ForEach(this.habitReport.tips, (tip: HabitTip) => {
        Row() {
          Text(tip.severity === 'warn' ? '!' : (tip.severity === 'ok' ? '✓' : 'i'))
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(tip.severity === 'warn' ? this.colors.error
              : (tip.severity === 'ok' ? this.colors.tertiary : this.colors.onSurfaceVariant))
            .width(18)
          Column() {
            Text(tip.title)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurface)
            Text(tip.detail)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .margin({ top: 8 })
        .alignItems(VerticalAlign.Top)
      }, (tip: HabitTip) => tip.id)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .alignItems(HorizontalAlign.Start)
  }

  /** 月报 / 年报卡片 */
  @Builder
  reportCard() {
    Column() {
      Row() {
        Text('阅读报告')
          .fontSize(HMOS_FONT_BODY_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text('月报')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.reportMode === REPORT_MODE_MONTH ? this.colors.primary : this.colors.onSurfaceVariant)
          .height(HMOS_TOUCH_TARGET_MIN - 8)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor(this.reportMode === REPORT_MODE_MONTH
            ? this.colors.surfaceContainerHigh : Color.Transparent)
          .borderRadius(HMOS_RADIUS_TAG)
          .responseRegion({ x: 0, y: 0, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .accessibilityDescription('切换为月报')
          .onClick((): void => { this.setReportMode(REPORT_MODE_MONTH); })
        Text('年报')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.reportMode === REPORT_MODE_YEAR ? this.colors.primary : this.colors.onSurfaceVariant)
          .height(HMOS_TOUCH_TARGET_MIN - 8)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor(this.reportMode === REPORT_MODE_YEAR
            ? this.colors.surfaceContainerHigh : Color.Transparent)
          .borderRadius(HMOS_RADIUS_TAG)
          .margin({ left: 4 })
          .responseRegion({ x: 0, y: 0, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .accessibilityDescription('切换为年报')
          .onClick((): void => { this.setReportMode(REPORT_MODE_YEAR); })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row() {
        Row() {
          HIcon({ name: 'chevron_left', iconSize: 18, color: this.colors.primary })
        }
        .width(HMOS_TOUCH_TARGET_MIN - 8).height(HMOS_TOUCH_TARGET_MIN - 8)
        .justifyContent(FlexAlign.Center)
        .accessibilityDescription('上一时间段')
        .onClick((): void => {
          if (this.reportMode === REPORT_MODE_YEAR) {
            this.shiftYear(-1);
          } else {
            this.shiftMonth(-1);
          }
        })
        Text(this.reportMode === REPORT_MODE_YEAR
          ? `${this.reportYear} 年` : `${this.reportYear} 年 ${this.reportMonth} 月`)
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
        Row() {
          HIcon({ name: 'chevron_right', iconSize: 18, color: this.colors.primary })
        }
        .width(HMOS_TOUCH_TARGET_MIN - 8).height(HMOS_TOUCH_TARGET_MIN - 8)
        .justifyContent(FlexAlign.Center)
        .accessibilityDescription('下一时间段')
        .onClick((): void => {
          if (this.reportMode === REPORT_MODE_YEAR) {
            this.shiftYear(1);
          } else {
            this.shiftMonth(1);
          }
        })
      }
      .width('100%')
      .margin({ top: 4, bottom: 4 })
      .alignItems(VerticalAlign.Center)

      if (!this.reportStats.hasData) {
        Text('这个时间段还没有阅读记录')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 8 })
      } else {
        Row() {
          this.reportMetric('阅读时长', this.reportMetricText(this.reportStats.totalReadTimeText), this.colors.primary)
          this.reportMetric('阅读天数', `${this.reportStats.readDays} 天`, this.colors.onSurface)
          this.reportMetric('阅读日均', this.reportMetricText(this.reportStats.avgPerReadDayText), this.colors.secondary)
        }
        .width('100%')
        .margin({ top: 8 })
        Row() {
          this.reportMetric('最长连续', `${this.reportStats.longestStreak} 天`, this.colors.onSurface)
          this.reportMetric('阅读书籍', `${this.reportStats.bookCount} 本`, this.colors.onSurface)
          this.reportMetric('累计字数', this.reportMetricText(this.reportStats.totalReadWordsText), this.colors.tertiary)
        }
        .width('100%')
        .margin({ top: 4 })

        if (this.reportStats.topBooks.length > 0) {
          Text(this.reportMode === REPORT_MODE_YEAR ? '年度最爱书籍' : '本月最爱书籍')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .margin({ top: 12, bottom: 4 })
          ForEach(this.reportStats.topBooks, (b: ReportBook, i: number) => {
            Row() {
              Text(`${i + 1}`)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.primary)
                .width(20)
              Text(b.name)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurface)
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(b.readTimeText)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
            }
            .width('100%')
            .padding({ top: 4, bottom: 4 })
          }, (b: ReportBook, i: number) => `${b.name}#${b.author}#${i}`)
        }

        if (this.reportMode === REPORT_MODE_YEAR) {
          Text('月度分布')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .margin({ top: 10, bottom: 6 })
          Row() {
            ForEach(this.reportStats.months, (m: ReportMonthCell) => {
              Column() {
                Column()
                  .width(8)
                  .height(Math.max(2, Math.round(m.ratio * 40)))
                  .borderRadius(4)
                  .backgroundColor(m.readTime > 0 ? this.colors.primary : this.colors.surfaceContainerHigh)
                Text(`${m.month}`)
                  .fontSize(10)
                  .fontColor(this.colors.onSurfaceVariant)
                  .margin({ top: 4 })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Center)
              .justifyContent(FlexAlign.End)
              .height(66)
              .accessibilityText(`${m.month}月 ${m.readTimeText}`)
            }, (m: ReportMonthCell) => `month-${m.month}`)
          }
          .width('100%')
          .alignItems(VerticalAlign.Bottom)
        }
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  reportMetric(label: string, value: string, color: number) {
    Column() {
      Text(value)
        .fontSize(HMOS_FONT_BODY_S)
        .fontWeight(FontWeight.Medium)
        .fontColor(color)
        .maxLines(1)
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ top: 2 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
  }

  /** 月历热力图（周一开头，7 列） */
  @Builder
  calendarHeatmap() {
    Column() {
      Row() {
        Text('阅读日历')
          .fontSize(HMOS_FONT_BODY_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Row() {
          HIcon({ name: 'chevron_left', iconSize: 16, color: this.colors.primary })
        }
        .width(28).height(28)
        .justifyContent(FlexAlign.Center)
        .responseRegion({ x: -8, y: -8, width: HMOS_TOUCH_TARGET_MIN, height: HMOS_TOUCH_TARGET_MIN })
        .onClick((): void => { this.shiftMonth(-1); })
        Text(`${this.reportYear}年${this.reportMonth}月`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurface)
          .width(96)
          .textAlign(TextAlign.Center)
        Row() {
          HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.primary })
        }
        .width(28).height(28)
        .justifyContent(FlexAlign.Center)
        .responseRegion({ x: -8, y: -8, width: HMOS_TOUCH_TARGET_MIN, height: HMOS_TOUCH_TARGET_MIN })
        .onClick((): void => { this.shiftMonth(1); })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row() {
        ForEach(['一', '二', '三', '四', '五', '六', '日'], (w: string) => {
          Text(w)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
        }, (w: string) => `week-${w}`)
      }
      .width('100%')
      .margin({ top: 8, bottom: 4 })

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.calendarCells, (c: ReadCalendarCell, idx: number) => {
          Column() {
            if (c.inMonth) {
              Text(`${c.day}`)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(c.readTime > 0 ? this.colors.onPrimary : this.colors.onSurfaceVariant)
            }
          }
          .width('14.28%')
          .height(38)
          .justifyContent(FlexAlign.Center)
          .borderRadius(HMOS_RADIUS_TAG)
          .margin({ bottom: 4 })
          .backgroundColor(c.readTime > 0 ? this.colors.primary : this.colors.surfaceContainerHigh)
          .opacity(c.inMonth ? (c.readTime > 0 ? HEAT_LEVELS[c.level] : 0.75) : 0)
          .border({
            width: c.isToday ? 1 : 0,
            color: c.isToday ? this.colors.primary : Color.Transparent
          })
          .accessibilityText(c.inMonth
            ? `${c.date}：${c.readTime > 0 ? ReadReport.formatDuration(c.readTime) : '未阅读'}`
            : '空白')
        }, (c: ReadCalendarCell, idx: number) => `cal-${idx}-${c.date}`)
      }
      .width('100%')

      Row() {
        Text('少')
          .fontSize(10)
          .fontColor(this.colors.onSurfaceVariant)
        Column()
          .width(12).height(12).borderRadius(4)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .margin({ left: 4, right: 4 })
        Column()
          .width(12).height(12).borderRadius(4)
          .backgroundColor(this.colors.primary).opacity(0.42)
          .margin({ right: 4 })
        Column()
          .width(12).height(12).borderRadius(4)
          .backgroundColor(this.colors.primary).opacity(0.95)
        Text('多')
          .fontSize(10)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ left: 4 })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)
      .margin({ top: 4 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .alignItems(HorizontalAlign.Start)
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

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {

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
              this.reportCard()
              Column().height(HMOS_GAP_CARD)
              this.calendarHeatmap()
              Column().height(HMOS_GAP_CARD)
              this.habitCard()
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
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('阅读概览', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
