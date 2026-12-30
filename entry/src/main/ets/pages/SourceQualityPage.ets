/**
 * 书源搜索质量统计页（V-20 的可视化与重置入口）。
 *
 * 背景：SourceQualityStore 在后台按搜索结果给每个书源记成功/空/失败与耗时，
 * 连续失败 >=3 时同权重排后（软熔断，不删除书源）。此前统计完全不可见、
 * 也不能重置，用户/验收数据一旦写入真实 preferences 就无法清除。
 *
 * 本页只读展示当前统计 + 提供「重置统计」（只清统计，不动书源与权重）。
 */
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { SourceQualityRecord, SourceQualityStore,
  SOURCE_DEFER_FAILURE_THRESHOLD } from '../service/SourceQualityStore';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { AppButton, APP_BTN_LG, APP_BTN_NEUTRAL, APP_BTN_PRIMARY, APP_BTN_TEXT } from '../ui/AppButton';
import { HIconButton } from '../ui/AppTopBar';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct SourceQualityPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) private winWidth: number = 360;
  @State private rows: SourceQualityRecord[] = [];
  @State private store: SourceQualityStore = SourceQualityStore.load();
  @State private confirmReset: boolean = false;

  aboutToAppear(): void {
    this.reload();
  }

  private reload(): void {
    this.store = SourceQualityStore.load();
    const list: SourceQualityRecord[] = this.store.allRecords();
    list.sort((a: SourceQualityRecord, b: SourceQualityRecord): number => {
      return this.store.scoreFor(b.sourceUrl) - this.store.scoreFor(a.sourceUrl);
    });
    this.rows = list;
  }

  private resetStats(): void {
    this.store.clear();
    this.confirmReset = false;
    this.reload();
    ToastHelper.short('已重置书源搜索质量统计');
  }

  @Builder
  navMenus() {
    Row() {
      HIconButton({
        name: 'refresh',
        iconColor: this.colors.onSurface,
        description: this.rows.length > 0 ? '重置统计' : '统计为空',
        onTap: (): void => {
          this.confirmReset = true;
        }
      })
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  recordRow(rec: SourceQualityRecord) {
    Column({ space: 4 }) {
      Row() {
        Text(rec.sourceUrl)
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`质量 ${this.store.scoreFor(rec.sourceUrl)}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.store.shouldDefer(rec.sourceUrl)
            ? this.colors.error : this.colors.primary)
          .margin({ left: 8 })
      }
      .width('100%')
      Row() {
        Text(`成功 ${rec.successes} · 空 ${rec.empties} · 失败 ${rec.failures} · 连续失败 ${rec.consecutiveFailures}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
        if (this.store.shouldDefer(rec.sourceUrl)) {
          Text(`已降权（≥${SOURCE_DEFER_FAILURE_THRESHOLD}）`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.error)
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(12)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
    .margin({ bottom: 8 })
  }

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
    Navigation() {
      Column() {
        Text('搜索时按成功/空/失败与耗时给书源打分；权重永远第一优先，同权重下质量分高者靠前，'
          + `连续失败 ≥${SOURCE_DEFER_FAILURE_THRESHOLD} 的源排到末尾（软熔断，不删除书源）。`
          + '取消或暂停的请求不计入统计。')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .padding(HMOS_GAP_CARD)
          .backgroundColor(this.colors.surfaceContainerLow)
          .borderRadius(HMOS_RADIUS_CARD)
          .margin({ bottom: 12 })

        if (this.rows.length === 0) {
          Column() {
            Text('还没有搜索质量统计')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurfaceVariant)
            Text('做几次书源搜索后，这里会显示每个书源的成功率与降权状态')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ top: 6 })
          }
          .width('100%')
          .padding(24)
          .justifyContent(FlexAlign.Center)
        } else {
          Scroll() {
            Column() {
              ForEach(this.rows, (rec: SourceQualityRecord) => {
                this.recordRow(rec)
              }, (rec: SourceQualityRecord) => rec.sourceUrl)
            }
            .width('100%')
            .padding({ bottom: 24 })
          }
          .layoutWeight(1)
          .width('100%')
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('书源搜索质量', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
    .bindSheet($$this.confirmReset, this.resetConfirmDialog(), {
      height: 220,
      dragBar: true,
      showClose: true,
      backgroundColor: this.colors.surfaceContainerLow
    })
  }

  @Builder
  resetConfirmDialog() {
    Column({ space: 16 }) {
      Text('重置搜索质量统计？')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontColor(this.colors.onSurface)
      Text('只清除成功率、耗时与连续失败记录，不删除书源、不改权重。')
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.colors.onSurfaceVariant)
      Row({ space: 8 }) {
        AppButton({
          label: '取消',
          colors: this.colors,
          variant: APP_BTN_NEUTRAL,
          sizeTier: APP_BTN_LG,
          fill: true,
          onTap: (): void => { this.confirmReset = false; }
        })
        AppButton({
          label: '重置',
          colors: this.colors,
          variant: APP_BTN_PRIMARY,
          sizeTier: APP_BTN_LG,
          fill: true,
          onTap: (): void => { this.resetStats(); }
        })
      }
      .width('100%')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(HMOS_RADIUS_CARD)
  }
}
