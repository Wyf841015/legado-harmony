/**
 * OPDS / Calibre 书库接入页（B1，功能建议 2026-12-12）
 *
 * 只连用户自己填写的 OPDS 地址，不内置任何公共书库（版权口径）。
 * 流程：输入地址 → HttpClient 取 Atom → OpdsParser 解析 → 目录列表 → 下一页 →
 * 点「加入书架」把 epub 下载到沙箱 books/，按**本地书**入库
 * （origin='loc_book' + BOOK_TYPE_LOCAL + bookUrl=本地路径），走 LocalBookLoader 解析，
 * 不能用 origin='opds' —— 项目里没有这个书源，阅读时会报「书源不存在：opds」。
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import {
  HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_RADIUS_CARD,
  HMOS_TOUCH_TARGET_MIN, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HttpClient } from '../net/HttpClient';
import { LocalBookLoader, LocalBookTocResult } from '../book/LocalBookLoader';
import { FileUtils } from '../utils/FileUtils';
import { parseOpdsFeed, OpdsEntry, OpdsFeed } from '../net/OpdsParser';
import { DbProvider } from '../data/db/DbProvider';
import { BookRepository } from '../data/repository/BookRepository';
import { Book, BOOK_LOCAL_TAG, BOOK_TYPE_TEXT, BOOK_TYPE_LOCAL } from '../core/Book';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const LOCAL_BOOK_DIR_NAME: string = 'books';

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
    if (item.downloadUrl.length === 0) {
      ToastHelper.short('该条目没有可下载的文件链接，无法加入书架');
      return;
    }
    const key: string = item.id.length > 0 ? item.id : item.detailUrl;
    if (this.added.has(key)) {
      ToastHelper.short('这条已在本次会话加入过');
      return;
    }
    this.busy = true;
    try {
      // 1. 下载 epub 二进制（HttpClient 默认 ARRAY_BUFFER，resp.bytes 是原始字节）
      const resp = await HttpClient.get(item.downloadUrl);
      if (!resp.ok || resp.bytes === undefined || resp.bytes.length === 0) {
        ToastHelper.short(`下载失败：${resp.error.length > 0 ? resp.error : `HTTP ${resp.code}`}`);
        return;
      }
      // 2. 写进沙箱 books/（与本地导入同一目录）
      const dirPath: string = `${FileUtils.filesDir()}/${LOCAL_BOOK_DIR_NAME}`;
      if (!fs.accessSync(dirPath)) {
        fs.mkdirSync(dirPath);
      }
      const safeName: string = `${Date.now()}_${item.title.replace(/[\\:*?"<>|]/g, '_')}.epub`;
      const target: string = `${dirPath}/${safeName}`;
      const file = fs.openSync(target, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      try {
        fs.writeSync(file.fd, resp.bytes);
      } finally {
        fs.closeSync(file);
      }

      // 3. 用本地书解析链取真实目录（章节、封面）
      const toc: LocalBookTocResult = await LocalBookLoader.loadToc(target);
      if (toc.chapters.length === 0) {
        ToastHelper.short(toc.error.length > 0 ? toc.error : '没有解析到章节');
        return;
      }

      // 4. 按本地书入库：origin=loc_book + type 带 BOOK_TYPE_LOCAL 位
      const store = await DbProvider.awaitStore();
      const repo: BookRepository = new BookRepository(store);
      const book: Book = new Book();
      book.bookUrl = target;
      book.name = item.title;
      book.author = item.author;
      book.intro = item.summary;
      book.origin = BOOK_LOCAL_TAG;
      book.originName = this.feed.title.length > 0 ? this.feed.title : 'OPDS';
      book.coverUrl = toc.coverPath.length > 0 ? toc.coverPath : item.coverUrl;
      book.type = (toc.imageBook ? 2 : BOOK_TYPE_TEXT) | BOOK_TYPE_LOCAL;
      book.charset = toc.charset;
      book.totalChapterNum = toc.chapters.length;
      book.latestChapterTitle = toc.chapters[toc.chapters.length - 1].title;
      book.latestChapterTime = Date.now();
      book.canUpdate = false;
      book.customTag = this.feed.title.length > 0 ? this.feed.title : 'OPDS';

      await repo.addBook(book, toc.chapters);
      this.added.add(key);
      ToastHelper.short(`已加入书架：《${item.title}》，共 ${toc.chapters.length} 章`);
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
