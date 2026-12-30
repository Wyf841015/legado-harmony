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
import { BottomSheet } from '../ui/BottomSheet';
import { RssReadRecordDao, formatReadTime } from '../data/dao/RssReadRecordDao';
import { RssReadRecord } from '../core/RssReadRecord';
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { HIcon } from '../ui/HarmonyIcon';
import { HIconButton } from '../ui/AppTopBar';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD, HMOS_FONT_TITLE_M,
  HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_M, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { RssArticleListViewModel, RssArticleStatus } from '../viewmodel/RssArticleListViewModel';
import { RssArticle } from '../core/RssArticle';
import { AppButton, APP_BTN_DANGER_TEXT, APP_BTN_LG, APP_BTN_MD, APP_BTN_PRIMARY, APP_BTN_TEXT } from '../ui/AppButton';
import { ArrayDataSource } from '../ui/LazyData';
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
  /** 「阅读记录」抽屉 */
  @State private showHistory: boolean = false;
  @State private historyRows: RssReadRecord[] = [];
  @State private historyTotal: number = 0;
  /** LazyForEach 数据源：文章可能很多，避免一次性创建全部行 */
  private articleSource: ArrayDataSource<RssArticle> = new ArrayDataSource<RssArticle>();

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
      // 上游点订阅源就走 Rss.getArticles() 联网抓；我们原来只读本地库，
      // 首次点开必然是空的（要手动点刷新），这就是「页面打不开」的根因。
      // 先读库显示已有内容，再后台抓取，成功后刷新列表。
      return vm.load(sourceUrl).then((): Promise<void> => {
        this.syncArticles();
        return vm.refresh();
      });
    }).then((): void => {
      this.syncArticles();
      const msg: string = this.vm.refreshMessage;
      if (msg.length > 0 && msg !== '已是最新' && !msg.startsWith('已更新')) {
        ToastHelper.short(`抓取失败：${msg}`);
      }
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  /** 把 vm.articles 推给 LazyForEach 数据源（所有改列表的路径调用） */
  private syncArticles(): void {
    this.articleSource.setItems(this.vm.articles.slice());
  }

  /** 刷新（联网抓这个源） */
  private doRefresh(): void {
    this.vm.refresh().then((): void => {
      this.syncArticles();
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
      this.articleSource.reload();
      ToastHelper.short('已全部标记为已读');
    }).catch((e: Error) => {
      ToastHelper.short(`操作失败：${e.message}`);
    });
  }

  /** 打开文章 */
  private openArticle(article: RssArticle): void {
    this.vm.markRead(article).then((): void => {
      this.articleSource.reload();
    }).catch((): void => {
    });
    // 落阅读记录（「最近阅读」抽屉用）。失败不影响打开文章
    this.recordRead(article).catch((): void => {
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

  /**
   * 写一条阅读记录。
   *
   * 用 RssArticle.toRecordData() 而不是自己拼字段：记录表比文章表少 4 列
   * （description/content/group/variable），转换口径在实体侧已经对齐过。
   */
  private async recordRead(article: RssArticle): Promise<void> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    const dao: RssReadRecordDao = new RssReadRecordDao(store);
    await dao.insertRecord(RssReadRecord.fromData(article.toRecordData(Date.now())));
  }

  /** 打开「阅读记录」抽屉（同时刷新列表与总数） */
  private async openHistory(): Promise<void> {
    this.showHistory = true;
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: RssReadRecordDao = new RssReadRecordDao(store);
      this.historyRows = await dao.getRecords();
      this.historyTotal = await dao.countRecords();
    } catch (raw) {
      const err = raw as Error;
      ToastHelper.short(`读取记录失败：${err.message}`);
      this.historyRows = [];
      this.historyTotal = 0;
    }
  }

  private async clearHistory(): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: RssReadRecordDao = new RssReadRecordDao(store);
      await dao.deleteAllRecord();
      this.historyRows = [];
      this.historyTotal = 0;
      ToastHelper.short('已清空阅读记录');
    } catch (raw) {
      const err = raw as Error;
      ToastHelper.short(`清空失败：${err.message}`);
    }
  }

  /** 从记录里打开文章（记录只存了 link/title，其余靠 RssReadPage 自己去取） */
  private openHistoryRow(row: RssReadRecord): void {
    this.showHistory = false;
    const params: Record<string, ESObject> = {
      'origin': row.origin,
      'link': row.record,
      'title': row.title
    };
    const options: router.RouterOptions = { url: RSS_READ_PAGE_URL, params: params };
    router.pushUrl(options).catch((raw: ESObject): void => {
      ToastHelper.short('打开文章失败：' + `${raw}`);
    });
  }

  /** 阅读记录抽屉内容 */
  @Builder
  historySheetContent() {
    Column() {
      Row() {
        Text(`共 ${this.historyTotal} 篇`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
        if (this.historyRows.length > 0) {
          AppButton({
            label: '清空',
            colors: this.colors,
            variant: APP_BTN_DANGER_TEXT,
            sizeTier: APP_BTN_LG,
            onTap: (): void => {
              this.clearHistory();
            }
          })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })

      if (this.historyRows.length === 0) {
        Text('还没有阅读记录。打开任意一篇文章后会出现在这里。')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .padding(HMOS_MARGIN_SIDE)
          .lineHeight(19)
      } else {
        Scroll() {
          Column() {
            ForEach(this.historyRows, (row: RssReadRecord, i: number) => {
              Row() {
                Column() {
                  Text(row.title.length > 0 ? row.title : row.record)
                    .fontSize(HMOS_FONT_BODY_L)
                    .fontColor(this.colors.onSurface)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Text(formatReadTime(row.readTime, Date.now()))
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .width('100%')
                    .margin({ top: 2 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              }
              .width('100%')
              .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE,
                top: 10, bottom: 10 })
              .alignItems(VerticalAlign.Center)
              .onClick((): void => {
                this.openHistoryRow(row);
              })
              .hoverEffect(HoverEffect.Highlight)
            }, (row: RssReadRecord, i: number) => `hist-${row.record}-${i}`)
          }
          .width('100%')
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
      }
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
  }

  private toggleStar(article: RssArticle): void {
    this.vm.toggleStar(article).then((starred: boolean): void => {
      this.articleSource.reload();
      ToastHelper.short(starred ? '已收藏' : '已取消收藏');
    }).catch((e: Error) => {
      ToastHelper.short(`收藏失败：${e.message}`);
    });
  }

  /* ─────────── 顶栏 ─────────── */

  @Builder
  headerBar() {
    Row() {
      HIconButton({
        name: 'back',
        iconColor: this.colors.onSurface,
        description: '返回',
        onTap: (): void => {
          router.back();
        }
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
        HIconButton({
          name: 'check',
          iconColor: this.colors.primary,
          description: '全部标为已读',
          onTap: (): void => {
            this.doMarkAllRead();
          }
        })
      }

      HIconButton({
        name: 'time',
        iconColor: this.colors.onSurface,
        description: '阅读记录',
        onTap: (): void => {
          this.openHistory();
        }
      })
      Stack() {
        if (this.vm.refreshing) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(this.colors.primary)
        } else {
          HIcon({ name: 'refresh', iconSize: 22, color: this.colors.onSurface })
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
      .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: 8, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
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
            .hoverEffect(HoverEffect.Highlight)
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
    .hoverEffect(HoverEffect.Highlight)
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
        AppButton({
          label: '立即刷新',
          colors: this.colors,
          variant: APP_BTN_PRIMARY,
          sizeTier: APP_BTN_MD,
          isEnabled: !this.vm.refreshing,
          marginTop: 12,
          onTap: (): void => {
            this.doRefresh();
          }
        })
      }
    }
    .width('100%')
    .padding({ top: 80 })
    .alignItems(HorizontalAlign.Center)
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
    Stack() {
      Column() {
        this.headerBar()

      if (this.vm.status === RssArticleStatus.READY) {
        List() {
          LazyForEach(this.articleSource, (article: RssArticle) => {
            ListItem() {
              this.articleRow(article)
            }
          }, (article: RssArticle) => `${article.origin}|${article.link}`)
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
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })

      // 阅读记录抽屉（用已有 BottomSheet 承载，不用自定义浮层）
      BottomSheet({
        show: this.showHistory,
        title: '阅读记录',
        sheetHeight: 420,
        showClose: true,
        colors: this.colors,
        // 内容来自 contentSlot，不显示 items 空态
        showEmptyHint: false,
        onClose: (): void => {
          this.showHistory = false;
        }
      }) {
        this.historySheetContent()
      }
    }
    .width('100%')
    .height('100%')
  }
}
