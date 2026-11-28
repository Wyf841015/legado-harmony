/**
 * 订阅收藏页（订阅 → 收藏）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/main/rss/RssFavoritesActivity.kt（路由 MainRouteRssFavorites）
 *   · 列表：标题 / 来源订阅源 / 收藏时间 / 描述
 *   · 搜索（标题 / 来源 / 描述）+ 分组筛选
 *   · 单条取消收藏、清空全部（均二次确认）
 *
 * 数据：data/dao/RssExtraDaos.ets → RssStarDao（rssStars，联合主键 origin+link）
 */
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { RssStarDao } from '../data/dao/RssExtraDaos';
import { RssStar } from '../core/RssStar';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG, HMOS_RADIUS_SMALL, HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

function timeText(ms: number): string {
  if (ms <= 0) {
    return '—';
  }
  const d: Date = new Date(ms);
  const mo: string = d.getMonth() + 1 < 10 ? `0${d.getMonth() + 1}` : `${d.getMonth() + 1}`;
  const da: string = d.getDate() < 10 ? `0${d.getDate()}` : `${d.getDate()}`;
  return `${mo}-${da}`;
}

@Entry
@Component
struct RssFavoritesPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private stars: RssStar[] = [];
  @State private keyword: string = '';
  @State private isLoading: boolean = false;
  @State private loadError: string = '';
  @State private groupFilter: string = '';
  @State private groups: string[] = [];

  /* 删除确认 */
  @State private deleteOrigin: string = '';
  @State private deleteLink: string = '';
  @State private deleteTitle: string = '';
  @State private showClearConfirm: boolean = false;

  private dao: RssStarDao | null = null;

  aboutToAppear(): void {
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new RssStarDao(store);
      return this.load();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async load(): Promise<void> {
    if (this.dao === null) {
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      this.stars = this.keyword.trim().length > 0
        ? await this.dao.search(this.keyword.trim())
        : await this.dao.all();
      this.groups = await this.dao.groupNames();
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
      this.stars = [];
    } finally {
      this.isLoading = false;
    }
  }

  /** 按分组过滤后的可见列表 */
  private visible(): RssStar[] {
    if (this.groupFilter.length === 0) {
      return this.stars;
    }
    const out: RssStar[] = [];
    for (let i = 0; i < this.stars.length; i++) {
      if (this.stars[i].group === this.groupFilter) {
        out.push(this.stars[i]);
      }
    }
    return out;
  }

  private removeOne(): void {
    const origin: string = this.deleteOrigin;
    const link: string = this.deleteLink;
    this.deleteOrigin = '';
    this.deleteLink = '';
    this.deleteTitle = '';
    if (this.dao === null) {
      return;
    }
    this.dao.deleteOne(origin, link).then(() => {
      return this.load();
    }).then(() => {
      ToastHelper.short('已取消收藏');
    }).catch((e: Error) => {
      ToastHelper.short(`取消收藏失败：${e.message}`);
    });
  }

  build() {
    Stack() {
      Column() {
        this.topBar()
        this.searchBar()
        if (this.groups.length > 0) {
          this.groupBar()
        }

        Scroll() {
          Column() {
            if (this.stars.length === 0) {
              this.emptyView()
            } else {
              ForEach(this.visible(), (s: RssStar) => {
                this.starCard(s)
              }, (s: RssStar) => `${s.origin}|${s.link}`)
            }
            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_SECTION })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)

      if (this.deleteLink.length > 0) {
        this.deleteOverlay()
      } else if (this.showClearConfirm) {
        this.clearOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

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
      Text('收藏')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .margin({ left: 4 })
      Text(` ${this.stars.length}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
      Blank()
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
          { value: '刷新', action: () => {
            this.load().catch((e: Error) => {
              ToastHelper.short(`刷新失败：${e.message}`);
            });
          } },
          { value: '清空全部收藏', action: () => {
            this.showClearConfirm = true;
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

  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.keyword, placeholder: '搜索标题 / 来源 / 描述' })
        .layoutWeight(1)
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .onChange((v: string): void => {
          this.keyword = v;
          this.load().catch(() => {});
        })
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
  }

  @Builder
  groupBar() {
    Scroll() {
      Row() {
        Text('全部')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.groupFilter.length === 0 ? this.colors.onPrimary : this.colors.onSurfaceVariant)
          .height(30)
          .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .padding({ left: 12, right: 12 })
          .borderRadius(HMOS_RADIUS_FULL)
          .backgroundColor(this.groupFilter.length === 0
            ? this.colors.primary : this.colors.surfaceContainerHigh)
          .margin({ right: 8 })
          .onClick((): void => {
            this.groupFilter = '';
          })
        ForEach(this.groups, (g: string) => {
          Text(g)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.groupFilter === g ? this.colors.onPrimary : this.colors.onSurfaceVariant)
            .height(30)
            .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 12, right: 12 })
            .borderRadius(HMOS_RADIUS_FULL)
            .backgroundColor(this.groupFilter === g
              ? this.colors.primary : this.colors.surfaceContainerHigh)
            .margin({ right: 8 })
            .onClick((): void => {
              this.groupFilter = g;
            })
        }, (g: string) => g)
      }
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    }
    .width('100%')
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .padding({ bottom: 8 })
  }

  @Builder
  starCard(s: RssStar) {
    Column() {
      Row() {
        Text(s.title.length > 0 ? s.title : '(无标题)')
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(timeText(s.starTime))
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Row() {
        if (s.origin.length > 0) {
          Text(s.origin)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.primary)
            .height(22)
            .padding({ left: 8, right: 8 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
            .margin({ right: 6 })
        }
        if (s.group.length > 0) {
          Text(s.group)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.secondary)
            .height(22)
            .padding({ left: 8, right: 8 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.secondary, 0.12))
        }
        Blank()
      }
      .width('100%')
      .margin({ top: 6 })

      if (s.description.length > 0) {
        Text(s.description)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 6 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .onClick((): void => {
      const params: Record<string, ESObject> = {
        'origin': s.origin, 'link': s.link, 'title': s.title
      };
      const options: router.RouterOptions = { url: 'pages/RssReadPage', params: params };
      router.pushUrl(options).catch((raw: ESObject): void => {
        ToastHelper.short('打开文章失败：' + `${raw}`);
      });
    })
    .gesture(LongPressGesture().onAction((): void => {
      this.deleteOrigin = s.origin;
      this.deleteLink = s.link;
      this.deleteTitle = s.title;
    }))
  }

  @Builder
  emptyView() {
    Column() {
      Text('\u2605')
        .fontSize(48)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ bottom: 12 })
      Text(this.keyword.length > 0 ? '没有匹配的收藏' : '还没有收藏\n在订阅文章里点收藏后出现在这里')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 96 })
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  deleteOverlay() {
    Column() {
      Column() {
        Text('取消收藏')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`确定取消收藏「${this.deleteTitle}」？`)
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
              this.deleteOrigin = '';
              this.deleteLink = '';
              this.deleteTitle = '';
            })
          Text('取消收藏')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onError)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.error)
            .margin({ left: 12 })
            .onClick((): void => {
              this.removeOne();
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

  @Builder
  clearOverlay() {
    Column() {
      Column() {
        Text('清空全部收藏')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`将删除 ${this.stars.length} 条收藏，不可撤销。`)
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
              this.showClearConfirm = false;
            })
          Text('清空')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onError)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.error)
            .margin({ left: 12 })
            .onClick((): void => {
              this.showClearConfirm = false;
              if (this.dao === null) {
                return;
              }
              this.dao.clear().then(() => {
                return this.load();
              }).then(() => {
                ToastHelper.short('已清空收藏');
              }).catch((e: Error) => {
                ToastHelper.short(`清空失败：${e.message}`);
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
