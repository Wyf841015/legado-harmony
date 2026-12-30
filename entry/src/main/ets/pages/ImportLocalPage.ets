/**
 * 导入本地书籍（我的 → 文件管理旁 / 书架 → 导入本地 / 上游 MainRouteImportLocal）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/main/ImportLocalActivity.kt + ImportLocalViewModel.kt
 *
 * 流程：选文件 → 解析目录 → 核对信息 → 入库 → 进详情页
 *
 * **关键工程细节（与上游不同的必要处理）**：
 *   文件选择器返回的是「临时授权 URI」，进程重启或授权到期后就读不到了。
 *   上游是 Android 的 SAF 长期授权，鸿蒙这里的做法是：**选完立刻把文件复制进
 *   应用沙箱**（filesDir/books/），把沙箱路径当作 bookUrl 持久化。
 *   否则会出现「导入成功、重启后打不开」这种最难查的问题。
 *
 * 解析：book/LocalBookLoader.loadToc（txt/epub/mobi/pdf/umd 五种格式，统一返回 BookChapter[]）
 * 入库：data/repository/BookRepository.addBook（书籍 + 目录一次写入）
 *
 * 已覆盖：单本导入（可编辑书名/作者）、批量多选导入（一次最多 20 个文件）、从 WebDAV 导入。
 * 封面：EPUB 优先用包内封面图；TXT/MOBI/PDF/UMD 及 EPUB 提取失败时按书名查豆瓣兜底，
 *       网络失败就留空（书架显示书名首字占位），不影响入库。
 * 未覆盖（如实标注）：导入后自动分组的规则（上游按书名关键字分组）。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { router } from '@kit.ArkUI';
import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookRepository } from '../data/repository/BookRepository';
import { LocalBookLoader, LocalBookTocResult, LocalBookKind } from '../book/LocalBookLoader';
import { Book, BOOK_LOCAL_TAG, BOOK_TYPE_TEXT, BOOK_TYPE_IMAGE, BOOK_TYPE_LOCAL } from '../core/Book';
import { coverWithDouban } from '../core/bookmeta/DoubanBookMeta';
import { BookChapter } from '../core/BookChapter';
import { FileUtils } from '../utils/FileUtils';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_FONT_DISPLAY_S,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';
import { AppButton, APP_BTN_LG, APP_BTN_MD, APP_BTN_PRIMARY } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 沙箱内存书的子目录 */
const LOCAL_BOOK_DIR_NAME: string = 'books';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 解析阶段的状态 */
enum ImportPhase {
  IDLE = 0,
  PARSING = 1,
  PARSED = 2,
  SAVING = 3,
  DONE = 4
}

function kindLabel(k: LocalBookKind): string {
  if (k === LocalBookKind.TXT) {
    return 'TXT';
  }
  if (k === LocalBookKind.EPUB) {
    return 'EPUB';
  }
  if (k === LocalBookKind.MOBI) {
    return 'MOBI';
  }
  if (k === LocalBookKind.PDF) {
    return 'PDF';
  }
  if (k === LocalBookKind.UMD) {
    return 'UMD';
  }
  if (k === LocalBookKind.MARKDOWN) {
    return 'Markdown';
  }
  return '未知';
}

/**
 * 取文件名（兼容 file:// URI 与普通路径）。
 *
 * 文件选择器回来的 URI 是百分号编码的（file://.../盗墓笔记.txt 实际是
 * %E7%9B%97%E5%A2%93...），不解码的话书架上就是一串 %XX —— 用户看到的
 * 「文件名中文被编码了」就是这个。解码失败（非法转义）时退回原串，不能抛。
 */
function baseNameOf(path: string): string {
  let p: string = path;
  const q: number = p.indexOf('?');
  if (q >= 0) {
    p = p.substring(0, q);
  }
  const slash: number = p.lastIndexOf('/');
  const raw: string = slash >= 0 ? p.substring(slash + 1) : p;
  try {
    return decodeURIComponent(raw);
  } catch (e) {
    return raw;
  }
}

@Entry
@Component
struct ImportLocalPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private phase: ImportPhase = ImportPhase.IDLE;
  @State private pickedUri: string = '';
  @State private sandboxPath: string = '';
  @State private fileName: string = '';
  @State private kind: LocalBookKind = LocalBookKind.UNKNOWN;
  @State private title: string = '';
  @State private author: string = '';
  @State private chapterCount: number = 0;
  @State private warnings: string[] = [];
  @State private errorText: string = '';
  /** 可编辑的导入书名（默认取解析结果） */
  @State private editTitle: string = '';
  @State private editAuthor: string = '';

  private toc: LocalBookTocResult | null = null;
  private repo: BookRepository | null = null;

  aboutToAppear(): void {
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.repo = new BookRepository(store);
    }).catch((e: Error) => {
      this.errorText = `准备数据库失败：${e.message}`;
    });
  }

  /** 选择文件 → 复制进沙箱 → 解析目录 */
  private async pickAndParse(): Promise<void> {
    this.errorText = '';
    this.warnings = [];
    this.toc = null;
    this.phase = ImportPhase.IDLE;
    try {
      // 兜底：EntryAbility 没有统一注入 FileUtils 目录，这里不初始化的话
      // filesDir() 返回空串 → mkdirSync('/books') → Permission denied（真机实测）。
      if (!FileUtils.isInited()) {
        FileUtils.initWithContext(getContext(this) as common.Context);
      }
      const ctx = getContext(this) as common.UIAbilityContext;
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = ['.txt', '.epub', '.mobi', '.pdf', '.umd', '.cbz', '.fb2', '.md'];
      const documentPicker = new picker.DocumentViewPicker(ctx);
      const selected: string[] = await documentPicker.select(options);
      if (selected.length === 0) {
        return;
      }
      this.pickedUri = selected[0];
      this.fileName = baseNameOf(this.pickedUri);

      // ① 复制进沙箱（否则重启后临时授权失效）
      const target: string = this.copyIntoBox(this.pickedUri, this.fileName);
      this.sandboxPath = target;

      // ② 解析
      this.phase = ImportPhase.PARSING;
      const result: LocalBookTocResult = await LocalBookLoader.loadToc(target);
      this.toc = result;
      this.kind = result.kind;
      if (result.error.length > 0) {
        this.errorText = result.error;
        this.phase = ImportPhase.IDLE;
        return;
      }
      this.chapterCount = result.chapters.length;
      // 解析不出书名时退回文件名（去扩展名）
      const fallback: string = this.fileName.lastIndexOf('.') > 0
        ? this.fileName.substring(0, this.fileName.lastIndexOf('.'))
        : this.fileName;
      this.title = result.title.length > 0 ? result.title : fallback;
      this.author = result.author;
      this.editTitle = this.title;
      this.editAuthor = this.author;
      this.warnings = result.warnings;
      this.phase = ImportPhase.PARSED;
    } catch (raw) {
      this.errorText = `选择文件失败：${raw instanceof Error ? raw.message : String(raw)}`;
      this.phase = ImportPhase.IDLE;
    }
  }

  /** 把选中文件复制到 filesDir/books/，返回沙箱路径 */
  private copyIntoBox(srcUri: string, name: string): string {
    const dir: string = `${FileUtils.filesDir()}/${LOCAL_BOOK_DIR_NAME}`;
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir);
    }
    const target: string = `${dir}/${name}`;
    // 同名已存在时覆盖（重复导入同一本不应产生两份）
    if (fs.accessSync(target)) {
      fs.unlinkSync(target);
    }
    const src = fs.openSync(srcUri, fs.OpenMode.READ_ONLY);
    try {
      fs.copyFileSync(src.fd, target);
    } finally {
      fs.closeSync(src);
    }
    return target;
  }

  /** 批量补封面时给豆瓣留请求间隔，避免连续 20 次瞬时请求触发风控 */
  private static delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      setTimeout((): void => { resolve(); }, ms);
    });
  }

  /** 入库（封面可能要走一次豆瓣查询，所以是异步） */
  private async save(): Promise<void> {
    const repo: BookRepository | null = this.repo;
    const toc: LocalBookTocResult | null = this.toc;
    if (repo === null || toc === null) {
      return;
    }
    const name: string = this.editTitle.trim();
    if (name.length === 0) {
      ToastHelper.short('书名不能为空');
      return;
    }
    const chapters: BookChapter[] = toc.chapters;
    if (chapters.length === 0) {
      ToastHelper.short('没有解析到章节');
      return;
    }
    this.phase = ImportPhase.SAVING;

    const now: number = Date.now();
    const book = new Book();
    // 本地书约定：bookUrl 用沙箱路径，origin 用 BOOK_LOCAL_TAG
    book.bookUrl = this.sandboxPath;
    book.name = name;
    book.author = this.editAuthor.trim();
    book.origin = BOOK_LOCAL_TAG;
    book.originName = '本地';
    // 必须把 BOOK_TYPE_LOCAL 位或进去：上游是 `BookType.local or BookType.text`（264）。
    // 只写 BOOK_TYPE_TEXT(8) 的话 isLocal() 里 (type & 256) == 0 判不出本地书，
    // 阅读时就会拿书源去要正文 —— 本地书打开一片空白。
    book.type = (toc.imageBook ? BOOK_TYPE_IMAGE : BOOK_TYPE_TEXT) | BOOK_TYPE_LOCAL;
    book.charset = toc.charset;
    book.intro = toc.intro;
    // 本地提取的先用；TXT / MOBI / PDF / EPUB 无封面时按书名查豆瓣
    book.coverUrl = await coverWithDouban(name, toc.coverPath);
    book.totalChapterNum = chapters.length;
    book.latestChapterTitle = chapters[chapters.length - 1].title;
    book.canUpdate = false;
    book.latestChapterTime = now;
    book.order = 0;

    try {
      await repo.addBook(book, chapters);
      this.phase = ImportPhase.DONE;
      ToastHelper.short(`已导入《${name}》，共 ${chapters.length} 章`);
      router.replaceUrl({
        url: 'pages/BookInfoPage',
        params: { bookUrl: book.bookUrl }
      }).catch(() => {});
    } catch (raw) {
      this.phase = ImportPhase.PARSED;
      this.errorText = `入库失败：${raw instanceof Error ? raw.message : String(raw)}`;
    }
  }

  /**
   * 批量导入：一次最多选 20 个文件，逐个「复制进沙箱 → 解析目录 → 入库」。
   * 任一文件失败不影响其他文件，最后汇总成功/失败条数。
   * 与单选流程的区别：不逐本编辑书名/作者，书名取解析结果或文件名，作者取解析结果。
   */
  private async batchImport(): Promise<void> {
    if (this.repo === null) {
      ToastHelper.short('数据库还没就绪');
      return;
    }
    if (this.batching) {
      return;
    }
    this.errorText = '';
    this.batchResults = [];
    this.batching = true;
    try {
      if (!FileUtils.isInited()) {
        FileUtils.initWithContext(getContext(this) as common.Context);
      }
      const ctx = getContext(this) as common.UIAbilityContext;
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 20;
      options.fileSuffixFilters = ['.txt', '.epub', '.mobi', '.pdf', '.umd', '.cbz', '.fb2', '.md'];
      const documentPicker = new picker.DocumentViewPicker(ctx);
      const selected: string[] = await documentPicker.select(options);
      if (selected.length === 0) {
        return;
      }
      let okCount: number = 0;
      let failCount: number = 0;
      for (let i = 0; i < selected.length; i++) {
        const uri: string = selected[i];
        const name: string = baseNameOf(uri);
        try {
          const target: string = this.copyIntoBox(uri, name);
          const result: LocalBookTocResult = await LocalBookLoader.loadToc(target);
          if (result.error.length > 0 || result.chapters.length === 0) {
            failCount++;
            this.batchResults = this.batchResults.concat(
              [`✗ ${name}：${result.error.length > 0 ? result.error : '没有解析到章节'}`]);
            continue;
          }
          const book: Book = new Book();
          book.bookUrl = target;
          const fallback: string = name.lastIndexOf('.') > 0 ? name.substring(0, name.lastIndexOf('.')) : name;
          book.name = result.title.length > 0 ? result.title : fallback;
          book.author = result.author;
          book.origin = BOOK_LOCAL_TAG;
          book.originName = '本地';
          book.type = (result.imageBook ? BOOK_TYPE_IMAGE : BOOK_TYPE_TEXT)
            | BOOK_TYPE_LOCAL;
          book.charset = result.charset;
          book.intro = result.intro;
          book.coverUrl = await coverWithDouban(book.name, result.coverPath);
          // 走了豆瓣的给个请求间隔；本地已提取到封面的不留白等
          if (result.coverPath.length === 0) {
            await ImportLocalPage.delay(250);
          }
          book.totalChapterNum = result.chapters.length;
          book.latestChapterTitle = result.chapters[result.chapters.length - 1].title;
          book.canUpdate = false;
          book.latestChapterTime = Date.now();
          book.order = 0;
          await this.repo.addBook(book, result.chapters);
          okCount++;
          this.batchResults = this.batchResults.concat(
            [`✓ ${book.name}（${result.chapters.length} 章）`]);
        } catch (raw) {
          failCount++;
          this.batchResults = this.batchResults.concat(
            [`✗ ${name}：${raw instanceof Error ? raw.message : String(raw)}`]);
        }
      }
      ToastHelper.short(`批量导入完成：成功 ${okCount} 本，失败 ${failCount} 本`);
    } catch (raw) {
      this.errorText = `批量导入失败：${raw instanceof Error ? raw.message : String(raw)}`;
    } finally {
      this.batching = false;
    }
  }

  @Builder
  remoteCard() {
    Row() {
      Column() {
        Text('从 WebDAV 导入')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .width('100%')
        Text('浏览远程书库目录，支持多 WebDAV 源与加密保存密码')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.onSurfaceVariant })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      router.pushUrl({ url: 'pages/RemoteBookPage' }).catch((e: Error) => {
        ToastHelper.short(`打开失败：${e.message}`);
      });
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  batchCard() {
    Column() {
      Row() {
        Text('批量导入')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        if (this.batching) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(this.colors.primary)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text('一次最多选 20 个文件；书名取解析结果或文件名，不逐本编辑')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 4, bottom: 10 })

      AppButton({
        label: this.batching ? '正在导入…' : '选择多个文件',
        colors: this.colors,
        variant: APP_BTN_PRIMARY,
        sizeTier: APP_BTN_MD,
        isEnabled: !this.batching,
        fullWidth: true,
        onTap: (): void => {
          this.batchImport();
        }
      })

      if (this.batchResults.length > 0) {
        ForEach(this.batchResults, (line: string) => {
          Text(line)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(line.startsWith('✓') ? this.colors.onSurfaceVariant : this.colors.error)
            .width('100%')
            .margin({ top: 6 })
        }, (line: string, idx: number) => `batch-${idx}-${line.length}`)
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Start)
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
            this.pickCard()
            this.batchCard()
            this.remoteCard()

            if (this.phase === ImportPhase.PARSING) {
              this.hintCard('正在解析目录…', '大文件（几十 MB 的 TXT / EPUB）需要几秒')
            } else if (this.phase === ImportPhase.PARSED) {
              this.infoCard()
              if (this.warnings.length > 0) {
                this.warningCard()
              }
              this.saveButton()
            } else if (this.phase === ImportPhase.SAVING) {
              this.hintCard('正在写入书籍与目录…', '章节很多时会稍慢')
            } else if (this.errorText.length > 0) {
              this.errorCard()
            }

            this.formatsCard()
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
    .title('导入本地书籍', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }


  @Builder
  pickCard() {
    Column() {
      Stack() {
          HIcon({ name: 'add', iconSize: 20,
            color: this.colors.primary })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .margin({ bottom: 8 })
      Text(this.fileName.length > 0 ? this.fileName : '选择本地文件')
        .fontSize(HMOS_FONT_BODY_L)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.fileName.length > 0 ? '点此重新选择' : '支持 TXT / EPUB / MOBI / PDF / UMD / Markdown')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
        .margin({ top: 4 })
    }
    .width('100%')
    .padding({ top: 28, bottom: 28 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(HorizontalAlign.Center)
    .accessibilityDescription('添加')
    .onClick((): void => {
      if (this.phase !== ImportPhase.PARSING && this.phase !== ImportPhase.SAVING) {
        this.pickAndParse().catch((e: Error) => {
          ToastHelper.short(`操作失败：${e.message}`);
        });
      }
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  infoCard() {
    Column() {
      Row() {
        Text('已解析')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .height(22)
          .padding({ left: 8, right: 8 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
        Text(kindLabel(this.kind))
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.secondary)
          .height(22)
          .padding({ left: 8, right: 8 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.secondary, 0.12))
          .margin({ left: 6 })
        Blank()
      }
      .width('100%')
      .margin({ bottom: 10 })

      Row() {
        Text('章节数')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
        Text(`${this.chapterCount}`)
          .fontSize(HMOS_FONT_DISPLAY_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.primary)
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)
      .margin({ bottom: 10 })

      Text('书名')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
      TextInput({ text: this.editTitle, placeholder: '书名' })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .width('100%')
        .margin({ top: 4, bottom: 10 })
        .onChange((v: string): void => {
          this.editTitle = v;
        })

      Text('作者')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
      TextInput({ text: this.editAuthor, placeholder: '可留空' })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .width('100%')
        .margin({ top: 4 })
        .onChange((v: string): void => {
          this.editAuthor = v;
        })

      if (this.sandboxPath.length > 0) {
        Text(`已复制到应用目录：${this.sandboxPath}`)
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 10 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  warningCard() {
    Column() {
      Text(`解析提示（${this.warnings.length}）`)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 4 })
      ForEach(this.warnings, (w: string) => {
        Text(`· ${w}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ bottom: 2 })
      }, (w: string, i: number) => `${i}|${w}`)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  saveButton() {
    AppButton({
      label: '导入到书架',
      colors: this.colors,
      variant: APP_BTN_PRIMARY,
      sizeTier: APP_BTN_LG,
      fullWidth: true,
      marginTop: 12,
      onTap: (): void => {
        this.save().catch((raw: Object): void => {
          this.phase = ImportPhase.PARSED;
          this.errorText = `导入失败：${raw instanceof Error ? raw.message : String(raw)}`;
        });
      }
    })
  }

  @Builder
  hintCard(title: string, desc: string) {
    Column() {
      Text(title)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .width('100%')
      Text(desc)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 4 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  errorCard() {
    Column() {
      Text('出现问题')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.error)
        .width('100%')
        .margin({ bottom: 4 })
      Text(this.errorText)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .width('100%')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.08))
  }

  /** 批量导入结果行 */
  @State private batchResults: string[] = [];
  @State private batching: boolean = false;

  @Builder
  formatsCard() {
    Column() {
      Text('说明')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 4 })
      Text('· 选中的文件会被复制进应用目录，之后不再依赖原文件位置\n'
        + '· TXT 按「第X章 / 卷」等规则切分，规则可在 我的 → TXT 目录规则 调整\n'
        + '· PDF 按页切分并以图片方式阅读；EPUB 保留其自带目录\n'
        + '· 批量导入不提供逐本编辑，需要改书名请用上面的单本导入')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(17)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }
}
