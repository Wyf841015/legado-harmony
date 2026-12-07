/**
 * 发现结果页 —— 「某个书源的发现列表」。
 *
 * 对应上游 ExploreShowScreen（点进发现页的某个源后看到的那一屏）：
 *   · 顶部：返回 + 书源名 + 当前分类
 *   · 主体：书籍列表（封面 / 书名 / 作者·分类 / 最新章节）
 *   · 底部：上一页没有内容时给「没有更多了」，可以继续「加载更多」
 *   · 失败/空/加载中都是**真实状态**，不放假按钮
 *
 * 路由参数（router.getParams）：
 *   sourceUrl / sourceName / kindUrl / kindName
 *   kindUrl 为空时用书源自己的 exploreUrl。
 */
import { router } from '@kit.ArkUI';
import { ArrayDataSource } from '../ui/LazyData';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import { HMOS_FONT_BODY_L, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_M,
  HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL,
  HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { ExploreBooksViewModel, ExploreBookRow, ExploreBooksStatus } from '../viewmodel/ExploreBooksViewModel';
import { ExploreKindRow, ExploreKindStatus } from '../viewmodel/ExploreViewModel';
import { SearchBook } from '../core/SearchBook';
import { HiddenWebViewHost } from '../components/HiddenWebViewHost';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const BOOK_INFO_PAGE_URL: string = 'pages/BookInfoPage';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 路由参数读取（ArkTS 不允许直接索引 Object，统一走这里） */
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
struct ExploreBooksPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: ExploreBooksViewModel = new ExploreBooksViewModel();
  /** 发现页书籍列表数据源（探索结果可能上百条，用 LazyForEach 只建可视区） */
  private rowSource: ArrayDataSource<ExploreBookRow> = new ArrayDataSource<ExploreBookRow>([], (): ExploreBookRow => new ExploreBookRow(new SearchBook(), ''));
  @State private sourceUrl: string = '';
  @State private sourceName: string = '';
  @State private kindUrl: string = '';
  @State private kindName: string = '';

  /** 首次显示紧跟 aboutToAppear，跳过一次，避免开页查两遍库 */
  private firstShowHandled: boolean = false;

  /**
   * 从子页返回时刷新。本页是 @Entry 页面，这个钩子由框架调用;
   * 缺了它就是「在子页改完数据，返回看到的还是旧列表」。
   * 这里调用的方法与 aboutToAppear 里是同一个，行为一致。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.reload();
  }

  aboutToAppear(): void {
    const params: ESObject = router.getParams();
    const record: Record<string, ESObject> | null =
      (params === undefined || params === null) ? null : params as Record<string, ESObject>;
    this.sourceUrl = paramText(record, 'sourceUrl');
    this.sourceName = paramText(record, 'sourceName');
    this.kindUrl = paramText(record, 'kindUrl');
    this.kindName = paramText(record, 'kindName');
    this.reload();
  }

  /** 把 vm.rows 推进数据源（LazyForEach 只认数据源，不会自己读 vm） */
  private syncRows(): void {
    this.rowSource.setItems(this.vm.rows);
  }

  private reload(): void {
    if (this.sourceUrl.length === 0) {
      ToastHelper.short('缺少书源参数');
      return;
    }
    this.vm.open(this.sourceUrl, this.sourceName, this.kindUrl, this.kindName)
      .then((): void => {
        this.syncRows();
      })
      .catch((e: Error): void => {
        ToastHelper.short(`加载失败：${e.message}`);
      });
  }

  private subtitle(): string {
    const parts: string[] = [];
    if (this.kindName.length > 0) {
      parts.push(this.kindName);
    }
    if (this.sourceName.length > 0) {
      parts.push(this.sourceName);
    }
    if (this.vm.status === ExploreBooksStatus.READY) {
      parts.push(`第 ${this.vm.page} 页 · ${this.vm.rows.length} 本`);
    }
    return parts.join(' · ');
  }

  /** 打开书籍详情 */
  private openBook(book: SearchBook): void {
    const params: Record<string, ESObject> = {
      'bookUrl': book.bookUrl,
      'origin': book.origin,
      'name': book.name,
      'author': book.author
    };
    const options: router.RouterOptions = { url: BOOK_INFO_PAGE_URL, params: params };
    router.pushUrl(options).catch((raw: ESObject): void => {
      console.warn('[ExploreBooksPage] 打开详情失败: ' + `${raw}`);
      ToastHelper.short(`暂时打不开：${book.name}`);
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
      .accessibilityDescription('返回')
      .onClick((): void => {
        router.back();
      })
      .hoverEffect(HoverEffect.Highlight)

      Column() {
        Text(this.kindName.length > 0 ? this.kindName : (this.sourceName.length > 0 ? this.sourceName : '发现'))
          .fontSize(HMOS_FONT_TITLE_M)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.subtitle())
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 8 })

      Stack() {
        HIcon({ name: 'refresh', iconSize: 20, color: this.colors.onSurfaceVariant })
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .accessibilityDescription('重新加载')
      .onClick((): void => {
        this.reload();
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

  /* ─────────── 分类条 ─────────── */

  @Builder
  kindBar() {
    if (this.vm.kinds.length > 0) {
      Scroll() {
        Row() {
          ForEach(this.vm.kinds, (kind: ExploreKindRow) => {
            Text(kind.name)
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(kind.url === this.vm.kindUrl ? this.colors.onPrimary : this.colors.onSurfaceVariant)
              .height(32)
              .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 14, right: 14 })
              .borderRadius(HMOS_RADIUS_FULL)
              .backgroundColor(kind.url === this.vm.kindUrl
                ? this.colors.primary
                : this.colors.surfaceContainerHigh)
              .margin({ right: 8 })
              .onClick((): void => {
                if (kind.url === this.vm.kindUrl) {
                  return;
                }
                this.vm.open(this.sourceUrl, this.sourceName, kind.url, kind.name).catch((e: Error) => {
                  ToastHelper.short(`切换分类失败：${e.message}`);
                });
              })
              .hoverEffect(HoverEffect.Highlight)
          }, (kind: ExploreKindRow) => `${kind.name}-${kind.url}`)
        }
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      }
      .width('100%')
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .padding({ top: 4, bottom: 8 })
    } else if (this.vm.kindStatus === ExploreKindStatus.JS_REQUIRED) {
      Text('该源的分类需 JS 引擎解析，已直接加载其发现首页')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
    }
  }

  /* ─────────── 书籍行 ─────────── */

  @Builder
  bookRow(row: ExploreBookRow) {
    Row() {
      // 封面：有图就加载，没图用首字占位（不假装有封面）
      if (row.book.coverUrl.length > 0) {
        Image(row.book.coverUrl)
          .width(48)
          .height(64)
          .borderRadius(HMOS_RADIUS_SMALL)
          .objectFit(ImageFit.Cover)
          .alt($r('app.media.app_icon'))
      } else {
        Stack() {
          Text(row.book.name.length > 0 ? row.book.name.substring(0, 1) : '书')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .width(48)
        .height(64)
        .borderRadius(HMOS_RADIUS_SMALL)
        .backgroundColor(this.colors.surfaceContainerHighest)
      }

      Column() {
        Text(row.book.name)
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.metaOf(row.book))
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
        if (row.book.latestChapterTitle.length > 0) {
          Text(row.book.latestChapterTitle)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 12 })
    }
    .width('100%')
    .padding(12)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .margin({ bottom: 8 })
    .onClick((): void => {
      this.openBook(row.book);
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /** 作者 · 分类 · 字数（空字段不占位） */
  private metaOf(book: SearchBook): string {
    const parts: string[] = [];
    if (book.author.length > 0) {
      parts.push(book.author);
    }
    if (book.kind.length > 0) {
      parts.push(book.kind);
    }
    if (book.wordCount.length > 0) {
      parts.push(book.wordCount);
    }
    return parts.length > 0 ? parts.join(' · ') : '未知作者';
  }

  /* ─────────── 状态区 ─────────── */

  @Builder
  statusView() {
    Column() {
      if (this.vm.status === ExploreBooksStatus.LOADING) {
        LoadingProgress()
          .width(40)
          .height(40)
          .color(this.colors.primary)
        Text('正在加载…')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 8 })
      } else if (this.vm.status === ExploreBooksStatus.FAILED) {
        Text(this.vm.error)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.error)
          .textAlign(TextAlign.Center)
        Button('重试')
          .buttonStyle(ButtonStyleMode.NORMAL)
          .height(36)
          .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .margin({ top: 12 })
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.vm.retry().catch((e: Error) => {
              ToastHelper.short(`重试失败：${e.message}`);
            });
          })
      } else if (this.vm.status === ExploreBooksStatus.EMPTY) {
        Text('这个分类下没有书')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurfaceVariant)
        Text('换个分类、或稍后重试')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 6 })
      }
    }
    .width('100%')
    .padding({ top: 64 })
    .alignItems(HorizontalAlign.Center)
  }

  /* ─────────── 底部：加载更多 ─────────── */

  @Builder
  footerView() {
    Column() {
      if (this.vm.rows.length > 0) {
        if (this.vm.hasMore) {
          Button(this.vm.loadingMore ? '加载中…' : '加载更多')
            .buttonStyle(ButtonStyleMode.NORMAL)
            .height(40)
            .responseRegion({ x: 0, y: -2, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .width('100%')
            .enabled(!this.vm.loadingMore)
            .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
            .onClick((): void => {
              this.vm.loadMore()
                .then((): void => {
                  this.syncRows();
                })
                .catch((e: Error): void => {
                  ToastHelper.short(`加载失败：${e.message}`);
                });
            })
        } else {
          Text('没有更多了')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onSurfaceVariant)
        }
      }
    }
    .width('100%')
    .padding({ top: 8, bottom: 24 })
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Column() {
      // 后台 WebView 宿主：发现页的 exploreUrl 也可能带 webView:true
      HiddenWebViewHost()
      this.headerBar()
      this.kindBar()

      List() {
        if (this.vm.status === ExploreBooksStatus.READY) {
          LazyForEach(this.rowSource, (row: ExploreBookRow) => {
            ListItem() {
              this.bookRow(row)
            }
            .accessibilityGroup(true)
          }, (row: ExploreBookRow) => `${row.book.origin}-${row.book.bookUrl}`)

          ListItem() {
            this.footerView()
          }
        } else {
          ListItem() {
            this.statusView()
          }
        }
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 8 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }
}
