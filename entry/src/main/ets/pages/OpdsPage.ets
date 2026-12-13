/**
 * OPDS / Calibre 书库接入页（B1，功能建议 2026-12-12）
 *
 * 只连用户自己填写的 OPDS 地址，不内置任何公共书库（版权口径）。
 * 流程：输入地址 → HttpClient 取 Atom → OpdsParser 解析 → 目录列表 → 下一页 →
 * 点「加入书架」把条目以 origin='opds' 落库（bookUrl=详情页，单章节指向下载链接）。
 *
 * 诚实标注：OPDS 条目多数是 EPUB/PDF 下载链接，加进书架后阅读器能否直接打开
 * 取决于格式支持（本项目 EPUB 部分支持、PDF 图片型支持），不是所有条目都能读。
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import {
  HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_RADIUS_CARD,
  HMOS_TOUCH_TARGET_MIN, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HttpClient } from '../net/HttpClient';
import { parseOpdsFeed, OpdsEntry, OpdsFeed } from '../net/OpdsParser';
import { DbProvider } from '../data/db/DbProvider';
import { BookRepository } from '../data/repository/BookRepository';
import { Book, BOOK_TYPE_TEXT } from '../core/Book';
import { BookChapter } from '../core/BookChapter';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const OPDS_ORIGIN: string = 'opds';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct OpdsPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private urlInput: string = '';
  @State private currentUrl: string = '';
  @State private feed: OpdsFeed = new OpdsFeed();
  @State private busy: boolean = false;
  /** 已加入书架的 bookUrl，避免重复点 */
  private added: Set<string> = new Set<string>();

  aboutToAppear(): void {
    const params: Record<string, Object> = router.getParams() as Record<string, Object>;
    if (params !== undefined && params !== null && typeof params['url'] === 'string') {
      this.urlInput = params['url'] as string;
      void this.load(this.urlInput);
    }
  }

  private async load(url: string): Promise<void> {
    const clean: string = url.trim();
    if (clean.length === 0) {
      ToastHelper.short('请输入 OPDS 地址');
      return;
    }
    if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
      ToastHelper.short('OPDS 地址需以 http:// 或 https:// 开头');
      return;
    }
    this.busy = true;
    try {
      const body: string = await HttpClient.getText(clean);
      if (body.length === 0) {
        ToastHelper.short('拉取失败：空响应');
      } else {
        const parsed: OpdsFeed = parseOpdsFeed(body, clean);
        if (parsed.entries.length === 0 && parsed.nextUrl.length === 0) {
          ToastHelper.short('不是有效的 OPDS 目录（没有 entry）');
        } else {
          this.feed = parsed;
          this.currentUrl = clean;
        }
      }
    } catch (e) {
      ToastHelper.short(`拉取失败：${(e as Error).message}`);
    } finally {
      this.busy = false;
    }
  }

  /** 站外链接（如反馈群）用浏览器打开，不当 catalog 加载 */
  private openExternal(item: OpdsEntry): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.startAbility({
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: item.detailUrl
    }).catch((e: Error): void => {
      ToastHelper.short(`打开链接失败：${e.message}`);
    });
  }

  /** 把一条 OPDS 条目加入书架 */
  private async addToShelf(item: OpdsEntry): Promise<void> {
    if (item.detailUrl.length === 0) {
      ToastHelper.short('该条目没有可用的详情链接，无法加入');
      return;
    }
    if (this.added.has(item.detailUrl)) {
      ToastHelper.short('这条已在本次会话加入过');
      return;
    }
    this.busy = true;
    try {
      const store = await DbProvider.awaitStore();
      const repo: BookRepository = new BookRepository(store);
      const book: Book = new Book();
      book.bookUrl = item.detailUrl;
      book.name = item.title;
      book.author = item.author;
      book.intro = item.summary;
      book.coverUrl = item.coverUrl;
      book.origin = OPDS_ORIGIN;
      book.originName = this.feed.title.length > 0 ? this.feed.title : 'OPDS';
      book.customTag = item.format.length > 0 ? item.format : 'OPDS';
      book.type = BOOK_TYPE_TEXT;
      book.canUpdate = false;
      book.totalChapterNum = 1;
      book.latestChapterTitle = item.title;
      book.latestChapterTime = Date.now();

      const ch: BookChapter = new BookChapter();
      ch.bookUrl = item.detailUrl;
      ch.url = item.downloadUrl.length > 0 ? item.downloadUrl : item.detailUrl;
      ch.title = item.title;
      ch.index = 0;
      await repo.addBook(book, [ch]);
      this.added.add(item.detailUrl);
      ToastHelper.short(`已加入书架：《${item.title}》`);
    } catch (e) {
      ToastHelper.short(`加入失败：${(e as Error).message}`);
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column() {
      // 顶栏
      Row() {
        Row({ space: 8 }) {
          HIcon({ name: 'arrow_back', iconSize: 22, color: this.colors.onSurface });
          Text('OPDS 书库')
            .fontSize(HMOS_FONT_TITLE_S)
            .fontColor(this.colors.onSurface)
            .fontWeight(FontWeight.Medium);
        }
        .onClick((): void => { router.back(); })
        .height(HMOS_TOUCH_TARGET_MIN);
        Blank();
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      .height(56);

      // 地址输入
      Row({ space: 8 }) {
        TextInput({ text: this.urlInput, placeholder: '输入 OPDS 地址（http/https）' })
          .layoutWeight(1)
          .onChange((v: string): void => { this.urlInput = v; })
        Button(this.busy ? '…' : '打开')
          .enabled(!this.busy)
          .onClick((): void => { void this.load(this.urlInput); });
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE });

      Scroll() {
        Column({ space: HMOS_GAP_SECTION }) {
          if (this.feed.title.length > 0) {
            Text(this.feed.title)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%');
          }
          ForEach(this.feed.entries, (item: OpdsEntry) => {
            Row({ space: 12 }) {
              if (item.coverUrl.length > 0) {
                Image(item.coverUrl)
                  .width(40)
                  .height(56)
                  .borderRadius(HMOS_RADIUS_CARD)
                  .objectFit(ImageFit.Cover)
                  .alt($r('app.media.app_icon'))
              } else {
                Stack() {
                  Text(item.title.length > 0 ? item.title.substring(0, 1) : '书')
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.colors.onSurfaceVariant)
                }
                .width(40).height(56)
                .borderRadius(HMOS_RADIUS_CARD)
                .backgroundColor(this.colors.surfaceContainerHigh)
              }
              Column({ space: 4 }) {
                Text(item.title).fontSize(HMOS_FONT_BODY_M).fontColor(this.colors.onSurface);
                Text(item.isExternal ? '站外链接' : item.isCatalog ? '目录'
                  : (item.author.length > 0 ? item.author : '佚名'))
                  .fontSize(HMOS_FONT_CAPTION_M).fontColor(this.colors.onSurfaceVariant);
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start);
              if (item.isExternal) {
                Button('打开')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .onClick((): void => { this.openExternal(item); });
              } else if (item.isCatalog) {
                Button('进入')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .onClick((): void => { void this.load(item.detailUrl); });
              } else {
                Button(this.added.has(item.detailUrl) ? '已加' : '加入')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .enabled(!this.added.has(item.detailUrl))
                  .onClick((): void => { void this.addToShelf(item); });
              }
            }
            .width('100%')
            .padding(10)
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)
          }, (item: OpdsEntry): string => item.id.length > 0 ? item.id : item.title);

          if (this.feed.nextUrl.length > 0) {
            Button('下一页')
              .width('100%')
              .onClick((): void => { void this.load(this.feed.nextUrl); });
          }

          if (this.feed.entries.length === 0 && !this.busy) {
            Text('输入 OPDS 地址后点「打开」。只连接你自己填写的目录，应用不内置任何书库。')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding(24);
          }
        }
        .width('100%')
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
  }
}
