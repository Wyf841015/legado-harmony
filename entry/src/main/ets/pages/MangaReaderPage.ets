/**
 * 漫画阅读页（书籍详情/目录 → 漫画章节 / 上游 MainRouteReadManga）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/book/read/MangaReaderActivity.kt + ui/book/read/page/MangaPageView.kt
 *
 * 阅读形态：上游是 ViewPager 一页一屏（可切左右/上下、双页、裁边）。
 * 本工程第一版用**竖向连续滚动**（条漫模式）—— 这是中文网络漫画的主流排版，
 * 且不需要分页测量就能保证不裁切；横向翻页/双页/裁边属于后续增强，配置项已在
 * settings/ 里占位（SettingsMangaPage）。
 *
 * 数据链路（全部复用既有模块，不新造）：
 *   章节正文 ← service/ChapterCache.readContent(bookUrl, chapterIndex)
 *     （正文里是 <img src> 列表；若未缓存则明确提示先打开一次）
 *   图片地址解析 ← comic/MangaPageParser.parse(content, baseUrl)
 *     （负责相对地址 / 协议相对地址 / data: 直通）
 *
 * 未覆盖（如实标注）：图片磁盘缓存（comic/MangaLoader 已具备能力，但需要与预加载策略
 * 一起设计才有意义）、缩放拖拽、长按保存。
 */
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { BookChapter } from '../core/BookChapter';
import { ChapterCache } from '../service/ChapterCache';
import { MangaPageParser, MangaPage } from '../comic/MangaPageParser';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L, HMOS_FONT_BODY_M,
  HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON, HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

class MangaParams {
  bookUrl: string = '';
  chapterIndex: number = 0;
  chapterTitle: string = '';
}

@Entry
@Component
struct MangaReaderPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  @State private chapterIndex: number = 0;
  @State private chapterTitle: string = '';
  @State private pages: MangaPage[] = [];
  @State private isLoading: boolean = false;
  @State private loadError: string = '';
  @State private hasPrev: boolean = false;
  @State private hasNext: boolean = false;

  private chapterDao: BookChapterDao | null = null;

  aboutToAppear(): void {
    const params = router.getParams() as MangaParams;
    if (params !== undefined && params !== null) {
      this.bookUrl = params.bookUrl !== undefined ? params.bookUrl : '';
      this.chapterIndex = params.chapterIndex !== undefined ? params.chapterIndex : 0;
      this.chapterTitle = params.chapterTitle !== undefined ? params.chapterTitle : '';
    }
    if (this.bookUrl.length === 0) {
      this.loadError = '缺少 bookUrl 参数';
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.chapterDao = new BookChapterDao(store);
      return this.load();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async load(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    this.pages = [];
    try {
      // ① 相邻章节可用性（决定上一章/下一章按钮）
      if (this.chapterDao !== null) {
        const prev: BookChapter | null = await this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex - 1);
        const next: BookChapter | null = await this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex + 1);
        this.hasPrev = prev !== null && !prev.isVolume;
        this.hasNext = next !== null && !next.isVolume;
      }

      // ② 章节自身信息（标题 + baseUrl）
      let baseUrl: string = '';
      if (this.chapterDao !== null) {
        const cur: BookChapter | null = await this.chapterDao.getChapterByIndex(this.bookUrl, this.chapterIndex);
        if (cur !== null) {
          if (this.chapterTitle.length === 0) {
            this.chapterTitle = cur.title;
          }
          baseUrl = cur.url;
          if (baseUrl.length === 0) {
            baseUrl = cur.baseUrl;
          }
        }
      }

      // ③ 正文（缓存里存的是含 <img> 的 HTML）
      const cached: boolean = await ChapterCache.has(this.bookUrl, this.chapterIndex);
      if (!cached) {
        this.loadError = '这一章还没有缓存内容\n先在阅读页打开一次，再回到这里看图';
        return;
      }
      const content: string = await ChapterCache.readContent(this.bookUrl, this.chapterIndex);
      if (content.length === 0) {
        this.loadError = '章节内容为空';
        return;
      }

      // ④ 解析图片地址（相对地址按章节 URL 补全）
      const parsed: MangaPage[] = MangaPageParser.parse(content, baseUrl);
      if (parsed.length === 0) {
        this.loadError = '这一章没有解析到图片\n可能不是漫画章节，或图片地址需要登录后才可见';
        return;
      }
      this.pages = parsed;
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
    } finally {
      this.isLoading = false;
    }
  }

  private jump(delta: number): void {
    const target: number = this.chapterIndex + delta;
    if (target < 0) {
      return;
    }
    router.replaceUrl({
      url: 'pages/MangaReaderPage',
      params: { bookUrl: this.bookUrl, chapterIndex: target, chapterTitle: '' }
    }).catch((e: Error) => {
      ToastHelper.short(`翻章失败：${e.message}`);
    });
  }

  build() {
    Column() {
      this.topBar()

      if (this.loadError.length > 0) {
        Column() {
          Text('\u25A3')
            .fontSize(48)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ bottom: 12 })
          Text(this.loadError)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
            .textAlign(TextAlign.Center)
          Text('重试')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .padding({ left: 20, right: 20 })
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
            .margin({ top: 16 })
            .onClick((): void => {
              this.load().catch((e: Error) => {
                ToastHelper.short(`重试失败：${e.message}`);
              });
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .padding(HMOS_MARGIN_SIDE)
      } else if (this.pages.length > 0) {
        // 竖向连续滚动（条漫模式）
        List() {
          ForEach(this.pages, (p: MangaPage) => {
            ListItem() {
              Column() {
                Image(p.url)
                  .width('100%')
                  .objectFit(ImageFit.Contain)
                  .alt($r('app.media.app_icon'))
                  .borderRadius(4)
                Text(`${p.index + 1} / ${this.pages.length}`)
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.35))
                  .margin({ top: 4, bottom: 8 })
              }
              .width('100%')
            }
          }, (p: MangaPage) => `${p.index}|${p.url}`)
          ListItem() {
            this.bottomBar()
          }
        }
        .layoutWeight(1)
        .width('100%')
        .padding({ left: 4, right: 4 })
        .scrollBar(BarState.Off)
        .backgroundColor(this.colors.surfaceContainerLow)
      } else {
        // 首次加载中
        Column() {
          Text(this.isLoading ? '正在解析图片…' : '没有内容')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
  }

  @Builder
  topBar() {
    Row() {
      Text('\u2039')
        .fontSize(24)
        .fontColor(this.colors.onSurface)
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .textAlign(TextAlign.Center)
        .accessibilityDescription('返回')
        .onClick((): void => {
          router.back();
        })
      Column() {
        Text(this.chapterTitle.length > 0 ? this.chapterTitle : '漫画阅读')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (this.pages.length > 0) {
          Text(`${this.pages.length} 页 · 第 ${this.chapterIndex + 1} 章`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 4 })
      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('重新解析')
        .onClick((): void => {
          this.load().catch((e: Error) => {
            ToastHelper.short(`重试失败：${e.message}`);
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
  bottomBar() {
    Row() {
      Text('上一章')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.hasPrev ? this.colors.primary : this.colors.onSurfaceVariant)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.hasPrev
          ? Md3ColorScheme.withAlpha(this.colors.primary, 0.10)
          : this.colors.surfaceContainer)
        .onClick((): void => {
          if (this.hasPrev) {
            this.jump(-1);
          } else {
            ToastHelper.short('已经是第一章');
          }
        })
      Text('下一章')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.hasNext ? this.colors.onPrimary : this.colors.onSurfaceVariant)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.hasNext ? this.colors.primary : this.colors.surfaceContainer)
        .margin({ left: 12 })
        .onClick((): void => {
          if (this.hasNext) {
            this.jump(1);
          } else {
            ToastHelper.short('已经是最后一章');
          }
        })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: 8, bottom: HMOS_GAP_SECTION })
  }
}
