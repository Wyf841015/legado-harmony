/**
 * 订阅文章列表页 —— 点订阅源后看到的那一屏。
 *
 * 对照上游 feature/rss 的文章列表：
 *   · 顶栏：返回 + 源名 + 未读数；右上「全部已读」「刷新」
 *   · 列表：标题（未读加粗）/ 发布时间 / 摘要 / 收藏星标
 *   · 点一条 → 阅读页（并把该条标记已读）
 *   · 刷新是**真的联网抓取**，结果如实显示「已更新 N 条 / 已是最新 / 失败原因」
 *
 * 路由参数：sourceUrl
 */
import { router } from '@kit.ArkUI';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD, HMOS_FONT_TITLE_M,
  HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_L, HMOS_FONT_CAPTION_M, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { RssArticleListViewModel, RssArticleStatus } from '../viewmodel/RssArticleListViewModel';
import { RssArticle } from '../core/RssArticle';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const RSS_READ_PAGE_URL: string = 'pages/RssReadPage';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

function paramText(record: Record<string, ESObject> | null, key: string): string {
  if (record === null) {
    return '';
  }
  const v: ESObject = record[key];
  if (v === undefined || v === null) {
    return '';
  }
  return `${v}`;
}

@Entry
@Component
struct RssArticleListPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: RssArticleListViewModel = new RssArticleListViewModel();
  @State private ready: boolean = false;

  aboutToAppear(): void {
    const params: ESObject = router.getParams();
    const record: Record<string, ESObject> | null =
      (params === undefined || params === null) ? null : params as Record<string, ESObject>;
    const sourceUrl: string = paramText(record, 'sourceUrl');
    if (sourceUrl.length === 0) {
      ToastHelper.short('缺少订阅源参数');
      return;
    }
    RssArticleListViewModel.create().then((vm: RssArticleListViewModel) => {
      this.vm = vm;
      this.ready = true;
      return vm.load(sourceUrl);
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  /** 刷新（联网抓这个源） */
  private doRefresh(): void {
    this.vm.refresh().then((): void => {
      if (this.vm.refreshMessage.length > 0) {
        ToastHelper.short(this.vm.refreshMessage);
      }
    }).catch((e: Error) => {
      ToastHelper.short(`刷新失败：${e.message}`);
    });
  }

  /** 全部已读 */
  private doMarkAllRead(): void {
    this.vm.markAllRead().then((): void => {
      ToastHelper.short('已全部标记为已读');
    }).catch((e: Error) => {
      ToastHelper.short(`操作失败：${e.message}`);
    });
  }

  /** 打开文章 */
  private openArticle(article: RssArticle): void {
    this.vm.markRead(article).catch((): void => {
    });
    const params: Record<string, ESObject> = {
      'origin': article.origin,
      'link': article.link,
      'title': article.title
    };
    const options: router.RouterOptions = { url: RSS_READ_PAGE_URL, params: params };
    router.pushUrl(options).catch((raw: ESObject): void => {
      ToastHelper.short('打开文章失败：' + `${raw}`);
    });
  }

  private toggleStar(article: RssArticle): void {
    this.vm.toggleStar(article).then((starred: boolean): void => {
      ToastHelper.short(starred ? '已收藏' : '已取消收藏');
    }).catch((e: Error) => {
      ToastHelper.short(`收藏失败：${e.message}`);
    });
  }

  /* ─────────── 顶栏 ─────────── */

  @Builder
  headerBar() {
    Row() {
      Stack() {
        HIcon({ name: 'back', iconSize: 20, color: this.colors.onSurface })
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .onClick((): void => {
        router.back();
      })

      Column() {
        Text(this.vm.sourceName.length > 0 ? this.vm.sourceName : '订阅文章')
          .fontSize(HMOS_FONT_TITLE_M)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.vm.unread > 0 ? `${this.vm.unread} 条未读 · 共 ${this.vm.articles.length} 条`
          : `共 ${this.vm.articles.length} 条`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 8 })

      if (this.vm.unread > 0) {
        Text('全部已读')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .height(HMOS_TOUCH_TARGET_MIN)
          .padding({ left: 8, right: 8 })
          .onClick((): void => {
            this.doMarkAllRead();
          })
      }

      Stack() {
        if (this.vm.refreshing) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(this.colors.primary)
        } else {
          HIcon({ name: 'refresh', iconSize: 20, color: this.colors.onSurfaceVariant })
        }
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .margin({ left: 4 })
      .accessibilityDescription('刷新')
      .onClick((): void => {
        this.doRefresh();
      })
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: 8, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
  }

  /* ─────────── 文章行 ─────────── */

  @Builder
  articleRow(article: RssArticle) {
    Row() {
      // 未读指示点
      Circle()
        .width(6)
        .height(6)
        .fill(article.read ? Color.Transparent : this.colors.primary)
        .margin({ right: 10, top: 6 })

      Column() {
        Text(article.title.length > 0 ? article.title : '（无标题）')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(article.read ? this.colors.onSurfaceVariant : this.colors.onSurface)
          .fontWeight(article.read ? FontWeight.Normal : FontWeight.Medium)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        if (article.description.length > 0) {
          Text(article.description)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 4 })
        }

        Row() {
          if (article.pubDate.length > 0) {
            Text(article.pubDate)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
          }
          Blank()
          HIcon({
            name: this.vm.isStarred(article) ? 'star' : 'star_outline',
            iconSize: 18,
            color: this.vm.isStarred(article) ? this.colors.primary : this.colors.onSurfaceVariant
          })
            .onClick((): void => {
              this.toggleStar(article);
            })
        }
        .width('100%')
        .margin({ top: 6 })
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding(12)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .margin({ bottom: 8 })
    .onClick((): void => {
      this.openArticle(article);
    })
  }

  /* ─────────── 状态 ─────────── */

  @Builder
  statusView() {
    Column() {
      if (!this.ready || this.vm.status === RssArticleStatus.LOADING) {
        LoadingProgress()
          .width(40)
          .height(40)
          .color(this.colors.primary)
        Text('正在读取…')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 8 })
      } else if (this.vm.status === RssArticleStatus.FAILED) {
        Text(this.vm.error)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.error)
          .textAlign(TextAlign.Center)
      } else {
        Text('还没有抓到文章')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurfaceVariant)
        Text('点右上角刷新，从该订阅源抓取')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 6 })
        Button('立即刷新')
          .buttonStyle(ButtonStyleMode.NORMAL)
          .height(36)
          .margin({ top: 12 })
          .enabled(!this.vm.refreshing)
          .onClick((): void => {
            this.doRefresh();
          })
      }
    }
    .width('100%')
    .padding({ top: 80 })
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Column() {
      this.headerBar()

      if (this.vm.status === RssArticleStatus.READY) {
        List() {
          ForEach(this.vm.articles, (article: RssArticle, index: number) => {
            ListItem() {
              this.articleRow(article)
            }
          }, (article: RssArticle, index: number) => `${article.origin}-${article.link}-${index}-${article.read}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 8 })
      } else {
        Column() {
          this.statusView()
        }
        .width('100%')
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
  }
}
