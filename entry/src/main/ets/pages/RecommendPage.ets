/**
 * 推荐页 —— QQ 读书首页热门/榜单/新书，点击带书名跳书源搜索页。
 *
 * 排版借鉴 QQ 读书首页：
 *   · 顶部「搜索书名」提示条（点进书源搜索）
 *   · 热门推荐：横滑大卡片（渐变色块 + 书名 + 作者 + 简介）
 *   · 分类榜单：下划线 tab 切男生/女生/出版，每行「排名徽标 + 书名 + 作者」
 *   · 新书速递：图文列表（标题 + 摘要）
 * 点击任意书 → router.pushUrl('pages/SearchPage', { keyword: 书名 })，由 SearchPage 并发搜各书源。
 *
 * 数据：viewmodel/QQRecommendViewModel（HttpClient 抓 book.qq.com + __NUXT__ 解析）。
 */

import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { QQRecommendViewModel } from '../viewmodel/QQRecommendViewModel';
import { QQBook, QQGroup, QQNews } from '../core/qqrecommend/QQRecommendParser';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HIcon } from '../ui/HarmonyIcon';
import {
  HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_SUBTITLE_L, HMOS_FONT_TITLE_M, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL,
  HMOS_TOUCH_TARGET_MIN
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { BreakpointObserver, BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 热门卡片尺寸 */
const HOT_CARD_WIDTH: number = 148;
const HOT_CARD_HEIGHT: number = 168;
/** 排名徽标尺寸 */
const RANK_BADGE_SIZE: number = 22;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 热门卡片渐变色（按序轮换，纯展示不写组件色值——用主题色不同透明度近似 QQ 的彩色卡片） */
function hotCardAlpha(i: number): number {
  return [0.16, 0.10, 0.20, 0.13, 0.18][i % 5];
}

@Component
export struct RecommendPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) private winWidth: number = 360;
  @Prop isActive: boolean = false;

  @State private vm: QQRecommendViewModel = new QQRecommendViewModel();
  @State private dataTick: number = 0;
  @State private showRefresh: boolean = false;

  aboutToAppear(): void {
    this.loadData(false);
  }

  /** 从其它 tab 切回来（MainTabsPage.onPageShow 广播）：缓存新鲜则不重抓 */
  public refreshIfStale(): void {
    if (this.isActive && !this.vm.isFresh()) {
      this.loadData(false);
    }
  }

  private async loadData(force: boolean): Promise<void> {
    const ok: boolean = await this.vm.load(force);
    this.dataTick += 1; // VM 是普通 class，手动 tick 触发 UI 重算
    if (!ok && this.vm.error.length > 0 && !this.vm.hasCache()) {
      ToastHelper.short(this.vm.error);
    }
  }

  /** 用系统浏览器打开资讯原文 */
  private openNews(url: string): void {
    if (!url.startsWith('https://') && !url.startsWith('http://')) {
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.startAbility({
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: url
    }).catch((e: Error): void => {
      ToastHelper.short(`打开资讯失败：${e.message}`);
    });
  }

  /** 带书名跳书源搜索页 */
  private searchBook(title: string): void {
    if (title.length === 0) {
      return;
    }
    router.pushUrl({
      url: 'pages/SearchPage',
      params: { 'keyword': title }
    }).catch((e: Error): void => {
      ToastHelper.short(`打开搜索失败：${e.message}`);
    });
  }

  build() {
    Stack() {
      Navigation() {
        Column() {
          if (this.vm.loading && !this.vm.hasCache()) {
            this.loadingView()
          } else if (!this.vm.hasCache()) {
            this.emptyView()
          } else {
            Scroll() {
              Column() {
                this.searchHint()
                this.hotSection()
                this.rankSection()
                this.newsSection()
                this.sourceNote()
                Blank().height(HMOS_GAP_SECTION)
              }
              .width('100%')
              .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
              .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
            }
            .layoutWeight(1)
            .width('100%')
            .align(Alignment.Top)
            .scrollBar(BarState.Off)
          }
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.colors.background)
      }
      .hideTitleBar(false)
      .title(this.navTitle, {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .hideBackButton(true)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  navTitle() {
    Row() {
      Text('推荐')
        .fontSize(HMOS_FONT_TITLE_M)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  navMenus() {
    Row() {
      Stack() {
        HIcon({ name: 'refresh', iconSize: 20, color: this.colors.onSurfaceVariant })
      }
      .width(36)
      .height(36)
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .alignContent(Alignment.Center)
      .accessibilityDescription('刷新推荐')
      .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => { this.loadData(true); })
    }
  }

  @Builder
  loadingView() {
    Column() {
      LoadingProgress()
        .width(40)
        .height(40)
        .color(this.colors.primary)
      Text('正在获取 QQ 读书推荐…')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ top: 12 })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'book', iconSize: 48, color: this.colors.onSurfaceVariant })
      Text(this.vm.error.length > 0 ? this.vm.error : '暂无推荐数据')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ top: 12 })
        .textAlign(TextAlign.Center)
      Button('重试')
        .margin({ top: 20 })
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick((): void => { this.loadData(true); })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  /** 搜索提示条 */
  @Builder
  searchHint() {
    Row() {
      HIcon({ name: 'search', iconSize: 18, color: this.colors.onSurfaceVariant })
      Text('搜索书名，全网书源找书')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ left: 8 })
      Blank()
      Text('搜索 ›')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainer)
    .onClick((): void => { router.pushUrl({ url: 'pages/SearchPage' }); })
    .accessibilityDescription('打开书源搜索')
  }

  /** 热门推荐：横滑卡片 */
  @Builder
  hotSection() {
    Column() {
      this.sectionTitle('热门推荐', 'QQ 读书')
      Scroll() {
        Row({ space: 12 }) {
          ForEach(this.vm.hotBooks(), (b: QQBook, idx: number) => {
            this.hotCard(b, idx)
          }, (b: QQBook, idx: number) => `${b.bid}-${idx}`)
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .margin({ top: 12 })
    }
    .width('100%')
    .margin({ top: HMOS_GAP_SECTION })
  }

  @Builder
  hotCard(b: QQBook, idx: number) {
    Column() {
      Stack() {
        // 色块底：封面加载前的占位，保持 QQ 读书彩色卡片的观感
        Column()
          .width('100%')
          .height(96)
          .borderRadius({ topLeft: HMOS_RADIUS_CARD, topRight: HMOS_RADIUS_CARD })
          .backgroundColor(this.colors.primary)
          .opacity(hotCardAlpha(idx))
        if (b.coverUrl.length > 0) {
          Image(b.coverUrl)
            .width('100%')
            .height(96)
            .borderRadius({ topLeft: HMOS_RADIUS_CARD, topRight: HMOS_RADIUS_CARD })
            .objectFit(ImageFit.Cover)
            .alt(b.title.substring(0, 2))
            .syncLoad(false)
        } else {
          Text(b.title.substring(0, 2))
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.primary)
        }
      }
      .width('100%')
      .height(96)
      .alignContent(Alignment.Center)
      .clip(true)

      Text(b.title)
        .fontSize(HMOS_FONT_BODY_M)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 10 })
      Text(b.author.length > 0 ? b.author : '佚名')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
        .width('100%')
        .margin({ top: 2 })
    }
    .width(HOT_CARD_WIDTH)
    .height(HOT_CARD_HEIGHT)
    .padding(8)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .stateStyles({ pressed: { opacity: 0.7 } })
    .onClick((): void => { this.searchBook(b.title); })
    .accessibilityDescription(`搜索《${b.title}》`)
  }

  /** 分类榜单：下划线 tab + 排名列表 */
  @Builder
  rankSection() {
    Column() {
      this.sectionTitle('分类榜单', 'QQ 读书')
      Row() {
        ForEach(this.vm.data === null ? [] : this.vm.data!.rankGroups,
          (g: QQGroup, idx: number) => {
            Column() {
              Text(g.title)
                .fontSize(HMOS_FONT_BODY_M)
                .fontWeight(this.vm.rankGroupIndex === idx ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(this.vm.rankGroupIndex === idx ? this.colors.primary : this.colors.onSurfaceVariant)
              if (this.vm.rankGroupIndex === idx) {
                Row()
                  .width(20)
                  .height(2)
                  .backgroundColor(this.colors.primary)
                  .margin({ top: 4 })
              }
            }
            .height(40)
            .justifyContent(FlexAlign.Center)
            .margin({ right: 16 })
            .onClick((): void => {
              this.vm.rankGroupIndex = idx;
              this.dataTick += 1;
            })
          }, (g: QQGroup, idx: number) => `${g.title}-${idx}`)
      }
      .width('100%')
      .margin({ top: 4 })

      // 榜单书列（取当前分组前 10 本）
      Column() {
        ForEach(this.currentRankBooks(), (b: QQBook, idx: number) => {
          this.rankRow(b, idx)
        }, (b: QQBook, idx: number) => `${b.bid}-${idx}`)
      }
      .width('100%')
      .margin({ top: 8 })
    }
    .width('100%')
    .margin({ top: HMOS_GAP_SECTION })
  }

  private currentRankBooks(): QQBook[] {
    const g = this.vm.currentRankGroup();
    return g === null ? [] : g.books.slice(0, 10);
  }

  @Builder
  rankRow(b: QQBook, idx: number) {
    Row() {
      Stack() {
        Text(`${idx + 1}`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontWeight(FontWeight.Bold)
          .fontColor(idx < 3 ? this.colors.onPrimary : this.colors.onSurfaceVariant)
      }
      .width(RANK_BADGE_SIZE)
      .height(RANK_BADGE_SIZE)
      .borderRadius(HMOS_RADIUS_SMALL)
      .backgroundColor(idx < 3 ? this.colors.primary : this.colors.surfaceContainerHigh)
      .alignContent(Alignment.Center)

      if (b.coverUrl.length > 0) {
        Image(b.coverUrl)
          .width(34)
          .height(46)
          .borderRadius(HMOS_RADIUS_SMALL)
          .objectFit(ImageFit.Cover)
          .alt(b.title.substring(0, 1))
          .syncLoad(false)
          .margin({ left: 8 })
      }
      Column() {
        Text(b.title)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (b.author.length > 0) {
          Text(b.author)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .margin({ top: 2 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 12 })

      Text('搜索 ›')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .stateStyles({ pressed: { opacity: 0.7 } })
    .onClick((): void => { this.searchBook(b.title); })
    .accessibilityDescription(`搜索《${b.title}》`)
  }

  /** 新书速递 */
  @Builder
  newsSection() {
    Column() {
      this.sectionTitle('新书速递', '')
      ForEach(this.vm.newsList(), (n: QQNews, idx: number) => {
        Row() {
          if (n.coverUrl.length > 0) {
            Image(n.coverUrl)
              .width(52)
              .height(70)
              .borderRadius(HMOS_RADIUS_SMALL)
              .objectFit(ImageFit.Cover)
              .alt(n.title.substring(0, 1))
              .syncLoad(false)
          } else {
            // 资讯类（无 bid）：用图标占位，保持卡片高度一致
            Column()
              .width(52)
              .height(70)
              .borderRadius(HMOS_RADIUS_SMALL)
              .backgroundColor(this.colors.surfaceContainerHigh)
          }
          Column() {
            Text(n.title)
              .fontSize(HMOS_FONT_BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            Text(n.bid.length > 0 ? '点击搜索此书' : '点击查看相关资讯')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.primary)
              .margin({ top: 6 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          .margin({ left: 12 })
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
        .margin({ bottom: 8 })
        .stateStyles({ pressed: { opacity: 0.7 } })
        .onClick((): void => {
          if (n.bid.length > 0) {
            // 书籍：带书名跳书源搜索
            this.searchBook(n.title);
          } else if (n.url.length > 0) {
            // 资讯：用系统浏览器打开原文
            this.openNews(n.url);
          }
        })
        .accessibilityDescription(n.bid.length > 0 ? `搜索《${n.title}》` : `打开资讯 ${n.title}`)
      }, (n: QQNews, idx: number) => `${idx}-${n.title}`)
    }
    .width('100%')
    .margin({ top: HMOS_GAP_SECTION })
  }

  /** 数据来源标注（合规：明确告知内容来自 QQ 读书，非本应用自有数据） */
  @Builder
  sourceNote() {
    Row() {
      Text('数据来源：QQ 读书 · 书名与封面仅用于检索展示，版权归原作者及平台所有')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
        .width('100%')
    }
    .width('100%')
    .padding({ top: HMOS_GAP_SECTION, bottom: HMOS_GAP_SECTION })
  }

  @Builder
  sectionTitle(title: string, subtitle: string) {
    Row() {
      Text(title)
        .fontSize(HMOS_FONT_SUBTITLE_L)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
      if (subtitle.length > 0) {
        Text(subtitle)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ left: 8 })
      }
      Blank()
    }
    .width('100%')
  }
}
