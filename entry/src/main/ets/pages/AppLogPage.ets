/**
 * 应用日志页（书架 → 更多 → 日志 / 设置 → 关于 → 日志导出）。
 *
 * 日志本体在 filesDir/logs/app.log（按 512KB 轮转，保留 app.1~app.3）。
 * 这里只读展示最近一份 + 历史轮转，方便用户/排查直接看到，不再只能去「关于」导出。
 */
import { FileUtils } from '../utils/FileUtils';
import { flush, logDir } from '../service/AppLogger';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_M, HMOS_GAP_CARD, HMOS_MARGIN_SIDE,
  HMOS_RADIUS_CARD, HMOS_TOUCH_TARGET_MIN
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { AppButton, APP_BTN_LG, APP_BTN_TEXT } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const LOG_FILES: string[] = ['app.log', 'app.1.log', 'app.2.log', 'app.3.log'];

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct AppLogPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) private winWidth: number = 360;

  @State private logText: string = '';
  @State private loading: boolean = true;
  @State private emptyHint: string = '';

  aboutToAppear(): void {
    this.reload();
  }

  private async reload(): Promise<void> {
    this.loading = true;
    this.emptyHint = '';
    try {
      await flush();
      const dir: string = logDir();
      if (dir.length === 0) {
        this.logText = '';
        this.emptyHint = '日志目录不可用';
        return;
      }
      const chunks: string[] = [];
      for (let i = 0; i < LOG_FILES.length; i++) {
        const path: string = FileUtils.getPath(dir, [LOG_FILES[i]]);
        if (!await FileUtils.exist(path)) {
          continue;
        }
        const text: string = await FileUtils.readText(path, 'utf-8');
        if (text.length > 0) {
          chunks.push(`===== ${LOG_FILES[i]} =====\n${text}`);
        }
      }
      this.logText = chunks.join('\n\n');
      if (this.logText.length === 0) {
        this.emptyHint = '还没有日志：请先在 设置 → 实验室 打开「详细日志」';
      }
    } catch (raw) {
      this.logText = '';
      this.emptyHint = '读取日志失败：' + (raw instanceof Error ? raw.message : `${raw}`);
    } finally {
      this.loading = false;
    }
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
        Row() {
          Text('应用日志')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .layoutWeight(1)
          AppButton({
            label: '刷新',
            colors: this.colors,
            variant: APP_BTN_TEXT,
            sizeTier: APP_BTN_LG,
            onTap: (): void => {
              this.reload();
            }
          })
        }
        .width('100%')
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
        .alignItems(VerticalAlign.Center)

        if (this.loading) {
          Column() {
            LoadingProgress().width(32).height(32).color(this.colors.primary)
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.logText.length === 0) {
          Column() {
            Text(this.emptyHint.length > 0 ? this.emptyHint : '还没有日志')
              .fontSize(HMOS_FONT_BODY_S)
              .fontColor(this.colors.onSurfaceVariant)
              .textAlign(TextAlign.Center)
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
        } else {
          Scroll() {
            Text(this.logText)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurface)
              .width('100%')
              .copyOption(CopyOptions.LocalDevice)
              .padding(HMOS_GAP_CARD)
              .backgroundColor(this.colors.surfaceContainerLow)
              .borderRadius(HMOS_RADIUS_CARD)
          }
          .layoutWeight(1)
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 16 })
          .scrollBar(BarState.Auto)
          .align(Alignment.Top)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('应用日志', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
