/**
 * 设置内搜索（设置 → 搜索 / 上游 MainRouteSettingsSearch 与 SettingsTarget、ReadTarget）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/main/settings/SettingsSearchActivity.kt（MainRouteSettingsSearch）
 *   MainRouteSettingsTarget / MainRouteSettingsReadTarget 是它的跳转落点：
 *   搜到某项后把用户带到该项所在位置。
 *
 * 本页行为与上游的差异（诚实标注）：
 *   上游能「跳到设置项所在位置并高亮该项」，因为它的设置页是可滚动定位的 Compose 列表。
 *   本工程设置主页是 4 个 @Builder 分区（阅读/外观/翻页/高级），行级没有锚点，所以：
 *     · 主设置页内的项 → 跳到设置主页并滚到所属分区、点亮分区标题（2026-12-08 起）
 *     · 子页的项 → 直接进该子页
 *   精度是「分区」而不是「具体那一行」：分区内只有 3~7 行，用户一眼能找到。
 *
 * 索引：settings/SettingsSearchIndex.ets（子页项自动生成，主设置页项手工登记）
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { router } from '@kit.ArkUI';
import { ToastHelper } from '../ui/ToastHelper';
import {
  SearchEntry, buildSearchIndex, searchSettings, SETTINGS_SEARCH_SUGGESTIONS
} from '../settings/SettingsSearchIndex';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_FULL, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';
import { AppButton, APP_BTN_SECONDARY, APP_BTN_SM } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct SettingsSearchPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private keyword: string = '';
  @State private results: SearchEntry[] = [];
  /** 全量索引（只在进入时构建一次） */
  private index: SearchEntry[] = [];

  aboutToAppear(): void {
    this.index = buildSearchIndex();
  }

  private doSearch(kw: string): void {
    this.keyword = kw;
    this.results = searchSettings(this.index, kw);
  }

  private open(entry: SearchEntry): void {
    if (entry.route.length === 0) {
      // 主设置页内的项：带上分区名，SettingsPage 会滚到该分区并点亮标题。
      // 主设置页是 4 个 @Builder 分区、行级没有锚点，所以能精确到「分区」而不是「那一行」；
      // 分区里通常 3~7 行，用户一眼就能看到目标项。
      router.pushUrl({
        url: 'pages/SettingsPage',
        params: { focusSection: entry.section, focusLabel: entry.label }
      }).catch((e: Error) => {
        ToastHelper.short(`打开失败：${e.message}`);
      });
      return;
    }
    router.pushUrl({ url: entry.route }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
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
    Navigation() {
      Column() {

        Scroll() {
          Column() {
            if (this.keyword.trim().length === 0) {
              this.suggestionCard()
              this.statsCard()
            } else if (this.results.length === 0) {
              this.emptyCard()
            } else {
              this.resultList()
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
    .title('搜索设置', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }


  @Builder
  suggestionCard() {
    Column() {
      Row() {
        TextInput({ text: this.keyword, placeholder: '搜索设置项，如「字号」「缓存」「深色」' })
          .layoutWeight(1)
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .placeholderColor(this.colors.onSurfaceVariant)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .onChange((v: string): void => {
            this.doSearch(v);
          })
      }
      .width('100%')

      Text('常用')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 14, bottom: 8 })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(SETTINGS_SEARCH_SUGGESTIONS, (s: string) => {
          AppButton({
            label: s,
            colors: this.colors,
            variant: APP_BTN_SECONDARY,
            sizeTier: APP_BTN_SM,
            marginRight: 8,
            marginBottom: 8,
            onTap: (): void => {
              this.doSearch(s);
            }
          })
        }, (s: string) => s)
      }
      .width('100%')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  statsCard() {
    Column() {
      Row() {
        Text('可搜索的设置项')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
        Text(`${this.index.length} 项`)
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.primary)
      }
      .width('100%')
      Text('已索引：设置主页的分区项 + 其它/实验室/翻译/漫画/隐私/气泡/封面/下载 8 个子页的全部设置项')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 6 })
        .lineHeight(17)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  emptyCard() {
    Column() {
      Stack() {
          HIcon({ name: 'search', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .margin({ bottom: 10 })
      Text(`没有找到包含「${this.keyword}」的设置项`)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
      Text('试试更短的关键词，或从设置的各分区里找')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
        .margin({ top: 6 })
    }
    .width('100%')
    .padding({ top: 64, bottom: 64 })
    .alignItems(HorizontalAlign.Center)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  resultList() {
    Column() {
      Row() {
        Text(`找到 ${this.results.length} 项`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
      }
      .width('100%')
      .margin({ bottom: 6 })

      ForEach(this.results, (e: SearchEntry, idx: number) => {
        Column() {
          Row() {
            Column() {
              Text(e.label)
                .fontSize(HMOS_FONT_BODY_L)
                .fontColor(this.colors.onSurface)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Row() {
                Text(e.section)
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(this.colors.primary)
                  .height(18)
                  .padding({ left: 6, right: 6 })
                  .borderRadius(HMOS_RADIUS_TAG)
                  .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
                if (e.detail.length > 0) {
                  Text(e.detail)
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                    .margin({ left: 6 })
                }
                Blank()
              }
              .width('100%')
              .margin({ top: 4 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Text(e.route.length === 0 ? '设置内' : '\u203A')
              .fontSize(e.route.length === 0 ? HMOS_FONT_CAPTION_M : 16)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ left: 8 })
          }
          .width('100%')
          .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .onClick((): void => {
          this.open(e);
        })
        .hoverEffect(HoverEffect.Highlight)
        if (idx < this.results.length - 1) {
          Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
        }
      }, (e: SearchEntry, idx: number) => `${idx}|${e.label}|${e.section}`)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }
}
