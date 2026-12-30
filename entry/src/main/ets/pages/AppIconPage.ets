/**
 * 应用图标选择页（参照 tvbox-harmony 的应用图标设置）。
 *
 * - 18 枚图标来自 design/icon-showcase.html（3 套造型 × 6 种色系）；
 * - 当前选中的图标用绿色对勾角标 + 高亮边框 + 「当前」文字明确标记；
 * - 切换走 AppIconManager：桌面 alternateIcons + AppStorage 即时刷新 + AppPrefs 持久化。
 */
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_MARGIN_SIDE,
  HMOS_RADIUS_CARD, HMOS_TOUCH_TARGET_MIN, hmosGridColumnsOf } from '../theme/HmosTokens';
import { HIcon } from '../ui/HarmonyIcon';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { APP_ICONS, APP_ICON_STORAGE_KEY, AppIconItem, DEFAULT_APP_ICON_ID,
  applyAppIcon, getAppIconById, isAlternateIconSupported } from '../utils/AppIconManager';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct AppIconPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) private winWidth: number = 360;
  @StorageLink(APP_ICON_STORAGE_KEY) private appIconId: string = DEFAULT_APP_ICON_ID;
  @State private busy: boolean = false;

  /** 图标网格列数：手机 3 / 折叠展开·平板竖 4 / 平板横屏 6（与订阅源网格同口径） */
  private gridTemplate(): string {
    const n: number = hmosGridColumnsOf(this.winWidth, 3, 4, 6);
    let t: string = '';
    for (let i = 0; i < n; i++) {
      t += (i === 0 ? '1fr' : ' 1fr');
    }
    return t;
  }

  private async onSelect(id: string): Promise<void> {
    if (this.busy || id === this.appIconId) {
      return;
    }
    this.busy = true;
    try {
      const desktopOk: boolean = await applyAppIcon(getContext(this), id);
      if (!isAlternateIconSupported()) {
        ToastHelper.short('已切换应用内图标（当前系统不支持动态桌面图标）');
      } else if (!desktopOk) {
        ToastHelper.short('应用内图标已切换，桌面图标切换失败（可能被主题图标占用）');
      } else {
        ToastHelper.short(`已切换为「${getAppIconById(id).label}」`);
      }
    } catch (raw) {
      ToastHelper.short(`切换图标失败：${raw}`);
    } finally {
      this.busy = false;
    }
  }

  private isSelected(item: AppIconItem): boolean {
    return item.id === this.appIconId;
  }

  @Builder
  iconCell(item: AppIconItem) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column({ space: 6 }) {
        Image(item.res)
          .width(72)
          .height(72)
          .borderRadius(16)
          .objectFit(ImageFit.Cover)
          .border({ width: this.isSelected(item) ? 2 : 0,
            color: this.isSelected(item) ? this.colors.primary : Color.Transparent })
        Text(item.label)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.isSelected(item) ? this.colors.primary : this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .textAlign(TextAlign.Center)
        if (this.isSelected(item)) {
          Text('当前')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onPrimary)
            .backgroundColor(this.colors.primary)
            .borderRadius(HMOS_RADIUS_CARD)
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
        }
      }
      .width('100%')
      .padding({ top: 10, bottom: 8 })
      .backgroundColor(this.isSelected(item) ? this.colors.surfaceContainerHigh : this.colors.surfaceContainerLow)
      .borderRadius(HMOS_RADIUS_CARD)
      .alignItems(HorizontalAlign.Center)

      if (this.isSelected(item)) {
        Stack() {
          HIcon({ name: 'check', iconSize: 14, color: this.colors.onPrimary })
        }
        .width(22)
        .height(22)
        .borderRadius(8)
        .backgroundColor(this.colors.primary)
        .margin({ top: 4, right: 4 })
      }
    }
    .width('100%')
    .height(142)
    .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
    .accessibilityDescription(`${item.label}${this.isSelected(item) ? '，当前已选中' : ''}`)
    .onClick((): void => {
      this.onSelect(item.id);
    })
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
        Text(isAlternateIconSupported()
          ? '选择后立即切换桌面图标与应用内显示；带绿色对勾与「当前」标记的即为当前图标。'
          : '当前系统版本仅支持应用内图标切换，桌面图标保持默认；带对勾的为当前图标。')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .padding(HMOS_GAP_CARD)
          .backgroundColor(this.colors.surfaceContainerLow)
          .borderRadius(HMOS_RADIUS_CARD)
          .margin({ bottom: 12 })

        Scroll() {
          Grid() {
            ForEach(APP_ICONS, (item: AppIconItem) => {
              GridItem() {
                this.iconCell(item)
              }
            }, (item: AppIconItem): string => item.id)
          }
          .columnsTemplate(this.gridTemplate())
          .columnsGap(8)
          .rowsGap(8)
          .width('100%')
          .padding({ bottom: 24 })
        }
        .layoutWeight(1)
        .width('100%')
      }
      .width('100%')
      .height('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('应用图标', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
