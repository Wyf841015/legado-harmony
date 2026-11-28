/**
 * 目录页（书籍详情 → 目录 / 上游 MainRouteToc）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/book/toc/TocActivity.kt + TocViewModel.kt
 *
 * 覆盖：
 *   · 章节列表（按 tocLevel 缩进；isVolume 的卷标题单独样式）
 *   · 正序 / 倒序切换
 *   · 章节标题搜索（BookChapterDao.searchInRange，不整本扫描）
 *   · 点击章节 → 直接跳到阅读页对应章节
 *   · 顶部显示章节数与卷数（getChapterCount / getVolumeCount）
 *
 * 未覆盖（如实标注，不做假入口）：批量选择下载、章节缓存角标（cacheInfo 已有 DAO 方法，
 * 但需要与缓存服务联动才有意义）、章节规则编辑（属书源调试范畴）。
 *
 * 数据：data/dao/BookChapterDao.ets（既有，本次只接线）
 */
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { BookDao } from '../data/dao/BookDao';
import { Book, BOOK_TYPE_VIDEO, BOOK_TYPE_IMAGE, BOOK_TYPE_AUDIO } from '../core/Book';
import { BookChapter } from '../core/BookChapter';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG, HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 路由参数 */
class TocParams {
  bookUrl: string = '';
  bookName: string = '';
  /** 打开后定位到的章节下标（-1 = 无） */
  chapterIndex: number = -1;
}

@Entry
@Component
struct TocPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  @State private bookName: string = '';
  @State private chapters: BookChapter[] = [];
  @State private keyword: string = '';
  @State private reversed: boolean = false;
  @State private isLoading: boolean = false;
  @State private loadError: string = '';
  @State private chapterCount: number = 0;
  @State private volumeCount: number = 0;
  @State private currentIndex: number = -1;

  /** 书籍类型（决定点章节后去哪个阅读器） */
  @State private bookType: number = 0;

  private dao: BookChapterDao | null = null;
  private bookDao: BookDao | null = null;

  aboutToAppear(): void {
    const params = router.getParams() as TocParams;
    if (params !== undefined && params !== null) {
      this.bookUrl = params.bookUrl !== undefined ? params.bookUrl : '';
      this.bookName = params.bookName !== undefined ? params.bookName : '';
      this.currentIndex = params.chapterIndex !== undefined ? params.chapterIndex : -1;
    }
    if (this.bookUrl.length === 0) {
      this.loadError = '缺少 bookUrl 参数';
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new BookChapterDao(store);
      this.bookDao = new BookDao(store);
      return this.load();
    }).then((): Promise<void> => {
      // 读取书籍类型：漫画(64)/视频(4) 要走各自的阅读器，其余走文字阅读器
      if (this.bookDao === null) {
        return Promise.resolve();
      }
      return this.bookDao.flowGetBook(this.bookUrl).then((b: Book | null): Promise<void> => {
        if (b !== null) {
          this.bookType = b.type;
          if (this.bookName.length === 0) {
            this.bookName = b.name;
          }
        }
        return Promise.resolve();
      });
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
      const kw: string = this.keyword.trim();
      if (kw.length > 0) {
        // 搜索模式：不排序反转（结果按原位次返回更直观）
        this.chapters = await this.dao.search(this.bookUrl, kw);
      } else {
        this.chapters = await this.dao.getChapterList(this.bookUrl);
        this.chapterCount = await this.dao.getChapterCount(this.bookUrl);
        this.volumeCount = await this.dao.getVolumeCount(this.bookUrl);
      }
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
      this.chapters = [];
    } finally {
      this.isLoading = false;
    }
  }

  /** 展示顺序（是否倒序） */
  private visible(): BookChapter[] {
    if (!this.reversed || this.keyword.trim().length > 0) {
      return this.chapters;
    }
    const out: BookChapter[] = [];
    for (let i = this.chapters.length - 1; i >= 0; i--) {
      out.push(this.chapters[i]);
    }
    return out;
  }

  private openChapter(c: BookChapter): void {
    if (c.isVolume) {
      ToastHelper.short('这是卷标题，请选择具体章节');
      return;
    }
    // 按书籍类型分发：漫画 → 漫画阅读器；视频 → 视频播放器；其余 → 文字阅读器
    let route: string = 'pages/ReaderPage';
    if (this.bookType === BOOK_TYPE_IMAGE) {
      route = 'pages/MangaReaderPage';
    } else if (this.bookType === BOOK_TYPE_VIDEO) {
      route = 'pages/VideoPlayPage';
    } else if (this.bookType === BOOK_TYPE_AUDIO) {
      route = 'pages/AudioPlayPage';
    }
    router.pushUrl({
      url: route,
      params: { bookUrl: this.bookUrl, chapterIndex: c.index, chapterTitle: c.title }
    }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  build() {
    Column() {
      this.topBar()
      this.searchBar()

      Scroll() {
        Column() {
          if (this.chapters.length === 0) {
            Column() {
              HIcon({ name: 'list', iconSize: 24, color: $r('app.color.font_primary') })
                .margin({ bottom: 12 })
              Text(this.keyword.trim().length > 0
                ? '没有匹配的章节'
                : '还没有目录\n回到书籍详情刷新一次试试')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurfaceVariant)
                .textAlign(TextAlign.Center)
            }
            .width('100%')
            .padding({ top: 96 })
            .alignItems(HorizontalAlign.Center)
          } else {
            Column() {
              ForEach(this.visible(), (c: BookChapter) => {
                this.chapterRow(c)
              }, (c: BookChapter) => `${c.url}|${c.index}`)
            }
            .width('100%')
            .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD })
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)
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
      Column() {
        Text('目录')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
        if (this.bookName.length > 0 || this.chapterCount > 0) {
          Text(this.chapterCount > 0
            ? `${this.bookName} · ${this.chapterCount} 章${this.volumeCount > 0 ? ` / ${this.volumeCount} 卷` : ''}`
            : this.bookName)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 4 })

      Text(this.reversed ? '倒序' : '正序')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .height(30)
        .padding({ left: 10, right: 10 })
        .borderRadius(HMOS_RADIUS_FULL)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
        .margin({ right: 6 })
        .onClick((): void => {
          this.reversed = !this.reversed;
        })

      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('刷新')
        .onClick((): void => {
          this.load().catch((e: Error) => {
            ToastHelper.short(`刷新失败：${e.message}`);
          });
        })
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
      TextInput({ text: this.keyword, placeholder: '搜索章节标题' })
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
  chapterRow(c: BookChapter) {
    Column() {
      Row() {
        // 缩进反映 tocLevel
        if (c.tocLevel > 0) {
          Blank().width(c.tocLevel * 12)
        }
        Text(c.title.length > 0 ? c.title : '(无标题)')
          .fontSize(c.isVolume ? HMOS_FONT_BODY_L : HMOS_FONT_BODY_M)
          .fontWeight(c.isVolume ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(c.index === this.currentIndex
            ? this.colors.primary
            : (c.isVolume ? this.colors.onSurface : this.colors.onSurfaceVariant))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (c.index === this.currentIndex) {
          Text('在读')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.primary)
            .height(20)
            .padding({ left: 6, right: 6 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
            .margin({ left: 6 })
        }
        if (c.isVip || c.isPay) {
          Text(c.isPay ? '购买' : 'VIP')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.tertiary)
            .height(20)
            .padding({ left: 6, right: 6 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.tertiary, 0.12))
            .margin({ left: 6 })
        }
      }
      .width('100%')
      .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .onClick((): void => {
      this.openChapter(c);
    })
  }
}
