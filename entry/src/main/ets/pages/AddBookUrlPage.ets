/**
 * 添加网址页（书架 → 更多 → 添加网址 / 上游 BookshelfOverlay.AddUrlDialog）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/main/bookshelf/BookshelfScreen.kt 的 BookshelfOverlay.AddUrlDialog
 *
 * 上游行为：输入一个网址 → 交给书源解析，若识别为书籍详情页则直接加书架。
 * 本工程落地：输入网址 → 走「书源搜索页」用该 URL 作为关键词发起网络搜索，
 * 用户在搜索结果里选书加书架。不做「假装识别成功」的假动作。
 */
import { router } from '@kit.ArkUI';
import { ToastHelper } from '../ui/ToastHelper';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD,
  HMOS_FONT_TITLE_S, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON
} from '../theme/HmosTokens';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { AppButton, APP_BTN_LG, APP_BTN_PRIMARY, APP_BTN_TEXT } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct AddBookUrlPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @State private url: string = '';

  private searchByUrl(): void {
    const target: string = this.url.trim();
    if (target.length === 0) {
      ToastHelper.short('请输入网址');
      return;
    }
    if (!target.startsWith('http://') && !target.startsWith('https://')) {
      ToastHelper.short('请输入 http(s) 开头的网址');
      return;
    }
    const params: Record<string, Object> = { 'keyword': target };
    router.pushUrl({ url: 'pages/SearchPage', params: params }).catch((e: Error): void => {
      ToastHelper.long('打开搜索失败：' + e.message);
    });
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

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
    Column() {
      Row() {
        Text('添加网址')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        AppButton({
          label: '返回',
          colors: this.colors,
          variant: APP_BTN_TEXT,
          sizeTier: APP_BTN_LG,
          onTap: () => { router.back(); }
        })
      }
      .width('100%')
      .height(HMOS_TITLE_BAR_HEIGHT)
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      .backgroundColor(this.colors.surface)
      .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))

      Text('粘贴小说详情页网址，交给书源搜索并加入书架')
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_CARD })

      TextInput({ text: this.url, placeholder: 'https://...' })
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .backgroundColor(this.colors.surfaceVariant)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .height(HMOS_TOUCH_TARGET_MIN)
        .width('100%')
        .padding({ left: 12, right: 12 })
        .onChange((v: string): void => { this.url = v; })

      AppButton({
        label: '从书源搜索',
        colors: this.colors,
        variant: APP_BTN_PRIMARY,
        sizeTier: APP_BTN_LG,
        fullWidth: true,
        marginTop: 12,
        onTap: () => { this.searchByUrl(); }
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }
}
