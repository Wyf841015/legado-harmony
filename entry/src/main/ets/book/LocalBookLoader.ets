/**
 * 本地书统一加载器（迁移自上游 androidBook/LocalBook.kt 语义，一期适配 6 种格式）。
 *
 * 迁移来源：legado-with-MD3 app/src/main/java/io/legado/app/model/localBook/LocalBook.kt
 * （GPL-3.0）。上游按 ContentProcessor 分 TXT/Audio/Video/Image/ZIP 等形态；本工程
 * 6 个解析器（Txt/Epub/Mobi/Pdf/Umd/Markdown）已各自完成格式解析，本文件只做
 * 「统一分发 + 章节定位语义隔离」，不重复实现任何格式逻辑。
 *
 * 各格式章节定位语义（为什么 start/end 不能混用）：
 * · TXT     start/end = 字节偏移区间（正文按字节区间随机回读，charset 需持久化到 book.charset）
 * · MOBI    start/end = PDB 文本记录换算后的字符偏移（readChapterText 每次重读全文再切片）
 * · PDF     start/end = 页索引（0 起，readChapterContent 会重新解析整份 PDF 再按页区间拼接）
 * · UMD     定位键 = chapter.index（正文块在解析结果 chapterTexts[] 里的序号）
 * · EPUB    定位键 = chapter.index（解析结果 chapters[] 的 spine 顺序，正文在 EpubChapter.text）
 * · Markdown start/end = 字节偏移区间（同 TXT）
 * 本层不翻译这些语义——loadContent 把 chapter 原样交给对应解析器，由解析器自己解释。
 *
 * 性能取舍（一期诚实声明）：EPUB/UMD/PDF/MOBI 的单章回读都是「重新解析整个文件再定位」，
 * 依赖 ReadBookViewModel 三路链的 ① 章节缓存（ChapterCache）兜住重复解析；真正支持字节区间
 * 随机访问的只有 TXT 和 Markdown。
 *
 * 转换约定：上游 LocalBook 会把解析结果回填 book（name/author/charset/intro/封面）。
 * 本层把回填放进 LocalBookTocResult，由调用方（导入流程 / ViewModel）写回 Book 实体。
 */

import { Book } from '../core/Book';
import { BookChapter } from '../core/BookChapter';
import { FileUtils } from '../utils/FileUtils';
import { TxtParser } from './TxtParser';
import { EpubParser, EpubChapter, EpubParseOptions } from './EpubParser';
import { Codec } from '../utils/Codec';
import { MobiParser } from './MobiParser';
import { PdfParser } from './PdfParser';
import { UmdParser } from './UmdParser';
import { MarkdownParser } from './MarkdownParser';
import { CbzParser, CbzParseOptions, CbzParseResult } from './CbzParser';
import { Fb2Parser, Fb2ParseOptions, Fb2ParseResult } from './Fb2Parser';
import { PdfRenderService, PdfRenderOptions, PdfRenderResult } from './PdfRenderService';

/** 本地书格式种类 */
export enum LocalBookKind {
  TXT = 'TXT',
  EPUB = 'EPUB',
  MOBI = 'MOBI',
  PDF = 'PDF',
  UMD = 'UMD',
  /** ZIP 打包的漫画（Comic Book ZIP） */
  CBZ = 'CBZ',
  /** FictionBook 2.0（XML 单文件） */
  FB2 = 'FB2',
  MARKDOWN = 'MARKDOWN',
  /** 未识别扩展名（loadToc/loadContent 会直接报错而不是猜格式） */
  UNKNOWN = 'UNKNOWN'
}

/**
 * loadToc 的统一结果。chapters 之外的字段是给调用方回填 Book 实体用的
 * （上游 LocalBook.kt 的 getBookInfo 语义）。
 */
export class LocalBookTocResult {
  kind: LocalBookKind = LocalBookKind.UNKNOWN;
  chapters: BookChapter[] = [];
  /** 各格式解析结果里的书名（TXT 无 → 空串，调用方回退文件名） */
  title: string = '';
  author: string = '';
  /** TXT/Markdown 探测出的字符集（回填 book.charset，正文回读要用） */
  charset: string = '';
  /** 简介（EPUB 的 dc:description / Markdown 的导语；其余格式为空） */
  intro: string = '';
  /** EPUB 封面落盘后的绝对路径（其余格式为空串） */
  coverPath: string = '';
  /** 非空 = 解析失败（各解析器 error 字段的透传） */
  error: string = '';
  /** 解析过程产生的非致命警告（zip 重试、编码回退等） */
  warnings: string[] = [];
  /**
   * 是否图片书（应分发到 MangaReaderPage）。
   * 由各格式按明确信号判定：UMD 看 kind=漫画、PDF 看 scanned+有内嵌图、
   * EPUB 看「图多字少」（避免正文里几张插图的小说被误判成漫画）。
   */
  imageBook: boolean = false;
}

/** loadContent 失败时抛出的错误（消息带格式与原因，调用方直接展示） */
export class LocalBookLoadError extends Error {
  kind: LocalBookKind;
  constructor(kind: LocalBookKind, message: string) {
    super(message);
    this.name = 'LocalBookLoadError';
    this.kind = kind;
  }
}

const KIND_LABELS: Map<LocalBookKind, string> = new Map<LocalBookKind, string>([
  [LocalBookKind.TXT, 'TXT 文本'],
  [LocalBookKind.EPUB, 'EPUB 电子书'],
  [LocalBookKind.MOBI, 'MOBI 电子书'],
  [LocalBookKind.PDF, 'PDF 文档'],
  [LocalBookKind.UMD, 'UMD 电子书'],
  [LocalBookKind.CBZ, 'CBZ 漫画包'],
  [LocalBookKind.FB2, 'FB2 电子书'],
  [LocalBookKind.MARKDOWN, 'Markdown 文档'],
  [LocalBookKind.UNKNOWN, '未知格式']
]);

/** 小写扩展名 → 格式。EPUB 在上游也是 zip 的一种，但有自己的解析器，优先于通用 zip 判定 */
const EXT_TO_KIND: Map<string, LocalBookKind> = new Map<string, LocalBookKind>([
  ['txt', LocalBookKind.TXT],
  ['epub', LocalBookKind.EPUB],
  ['mobi', LocalBookKind.MOBI],
  ['prc', LocalBookKind.MOBI],
  ['azw', LocalBookKind.MOBI],
  ['azw3', LocalBookKind.MOBI],
  ['pdf', LocalBookKind.PDF],
  ['umd', LocalBookKind.UMD],
  ['cbz', LocalBookKind.CBZ],
  ['fb2', LocalBookKind.FB2],
  ['md', LocalBookKind.MARKDOWN],
  ['markdown', LocalBookKind.MARKDOWN]
]);

/** EPUB 封面根目录名（`<filesDir>/book-cover/<md5(书路径)>/cover.jpg`，按书隔离） */
const EPUB_COVER_ROOT: string = 'book-cover';
/** 扫描件 PDF 单本渲染页数上限（渲染是重活，防一本千页扫描书把首屏拖死） */
const PDF_RENDER_MAX_PAGES: number = 500;
/** 正文图片目录：按书 md5 隔离，避免多本 EPUB 的 ch0_0.jpg 互相覆盖 */
const EPUB_IMAGE_ROOT: string = 'epub-images';

export class LocalBookLoader {
  /** 按扩展名判定格式；大小写不敏感；带查询串/锚点的 URL 形态先剥掉 */
  static detectKind(path: string): LocalBookKind {
    const clean: string = path.split('?')[0].split('#')[0];
    const dot: number = clean.lastIndexOf('.');
    if (dot < 0 || dot === clean.length - 1) {
      return LocalBookKind.UNKNOWN;
    }
    const ext: string = clean.slice(dot + 1).toLowerCase();
    const kind: LocalBookKind | undefined = EXT_TO_KIND.get(ext);
    return kind === undefined ? LocalBookKind.UNKNOWN : kind;
  }

  /** 格式的展示名（错误提示用） */
  static kindLabel(kind: LocalBookKind): string {
    const label: string | undefined = KIND_LABELS.get(kind);
    return label === undefined ? '未知格式' : label;
  }

  /** 是否可被本加载器处理 */
  static isSupported(path: string): boolean {
    return LocalBookLoader.detectKind(path) !== LocalBookKind.UNKNOWN;
  }

  /**
   * 统一目录解析入口。按扩展名分发到对应解析器，把「解析器各自的 Result」归一成
   * LocalBookTocResult（BookChapter[] 已是公共实体，EPUB 的 EpubChapter 在此转换）。
   * 失败不抛异常——error 字段非空即失败（与各解析器 Result.error 的口径一致）。
   */
  static async loadToc(path: string, splitLongChapter: boolean = true): Promise<LocalBookTocResult> {
    const result: LocalBookTocResult = new LocalBookTocResult();
    const kind: LocalBookKind = LocalBookLoader.detectKind(path);
    result.kind = kind;
    if (kind === LocalBookKind.UNKNOWN) {
      result.error = '不支持的本地书格式：' + path;
      return result;
    }
    try {
      switch (kind) {
        case LocalBookKind.TXT:
          return await LocalBookLoader.loadTxtToc(path, result, splitLongChapter);
        case LocalBookKind.EPUB:
          return await LocalBookLoader.loadEpubToc(path, result);
        case LocalBookKind.MOBI:
          return await LocalBookLoader.loadMobiToc(path, result);
        case LocalBookKind.PDF:
          return await LocalBookLoader.loadPdfToc(path, result);
        case LocalBookKind.UMD:
          return await LocalBookLoader.loadUmdToc(path, result);
        case LocalBookKind.CBZ:
          return await LocalBookLoader.loadCbzToc(path, result);
        case LocalBookKind.FB2:
          return await LocalBookLoader.loadFb2Toc(path, result);
        case LocalBookKind.MARKDOWN:
          return await LocalBookLoader.loadMarkdownToc(path, result, splitLongChapter);
        default:
          result.error = '不支持的本地书格式：' + path;
          return result;
      }
    } catch (raw) {
      const err = raw as Error;
      result.error = LocalBookLoader.kindLabel(kind) + ' 解析异常：' + err.message;
      return result;
    }
  }

  /**
   * 统一单章正文回读。path/charset 都从 book 实体取（loadToc 时已回填 charset），
   * kind 由路径现场判定，不要求调用方存 kind。
   * @returns 正文；解析器报错时返回空串（不抛异常，错误原因走 errorText 由调用方看）
   */
  static async loadContent(book: Book, chapter: BookChapter): Promise<string> {
    const path: string = book.bookUrl;
    const kind: LocalBookKind = LocalBookLoader.detectKind(path);
    if (kind === LocalBookKind.UNKNOWN) {
      throw new LocalBookLoadError(kind, '不支持的本地书格式：' + path);
    }
    switch (kind) {
      case LocalBookKind.TXT: {
        const charset: string = book.charset.length > 0 ? book.charset : 'utf-8';
        return await TxtParser.readChapterContent(path, charset, chapter);
      }
      case LocalBookKind.EPUB:
        return await LocalBookLoader.readEpubChapter(path, chapter);
      case LocalBookKind.MOBI:
        return await MobiParser.readChapterText(path, chapter, MobiParser.defaultOptions());
      case LocalBookKind.PDF:
        return await PdfParser.readChapterContent(path, chapter, PdfParser.defaultOptions(path));
      case LocalBookKind.UMD:
        return await UmdParser.readChapterContent(path, chapter, UmdParser.defaultOptions(path));
      case LocalBookKind.FB2:
        return await Fb2Parser.readChapterContent(path, chapter, Fb2Parser.defaultOptions(path));
      case LocalBookKind.MARKDOWN: {
        const mdContent = await MarkdownParser.readChapterContent(
          path,
          chapter,
          MarkdownParser.defaultOptions(path)
        );
        return mdContent.text;
      }
      default:
        throw new LocalBookLoadError(kind, '不支持的本地书格式：' + path);
    }
  }

  /* ─────────────── 各格式目录装载 ─────────────── */

  private static async loadTxtToc(path: string, result: LocalBookTocResult,
    splitLongChapter: boolean = true): Promise<LocalBookTocResult> {
    // TxtParseResult 无 error 字段：解析失败走 throw（由 loadToc 外层 catch 收敛），失败时不进这行
    const options = TxtParser.defaultOptions();
    options.splitLongChapter = splitLongChapter;
    const parsed = await TxtParser.parseFile(path, options);
    result.chapters = parsed.chapters;
    result.charset = parsed.charset;
    result.intro = parsed.intro;
    result.warnings = parsed.warnings;
    return result;
  }

  private static async loadEpubToc(path: string, result: LocalBookTocResult): Promise<LocalBookTocResult> {
    // 解压目录可以全项目共用（解析完即清）；封面目录必须按书隔离：
    // 共用 <filesDir>/epub-extract/epub-cover 会让后导入的书覆盖前一本书的 cover.jpg，
    // 且任何一次目录重建都会把旧书的封面一起抹掉（书架上变成空白框）。
    const workDir: string = FileUtils.getPath(FileUtils.filesDir(), ['epub-extract']);
    const coverDir: string = FileUtils.getPath(FileUtils.filesDir(), [EPUB_COVER_ROOT, Codec.md5(path)]);
    const imageDir: string = FileUtils.getPath(FileUtils.filesDir(), [EPUB_IMAGE_ROOT, Codec.md5(path)]);
    const options: EpubParseOptions = EpubParser.defaultOptions(workDir);
    options.coverDir = coverDir;
    // 覆盖默认的工作目录下路径：extractDir 与 imageDir 虽是兄弟目录不会被清理，
    // 但默认值是全局共用的，多本书的 ch0_0.jpg 会互相覆盖。
    options.imageDir = imageDir;
    const parsed = await EpubParser.parse(path, workDir, options);
    // EpubParser.parse 失败走 throw（EpubParseResult 无 error 字段），由 loadToc 外层 catch 收敛
    result.chapters = EpubParser.toBookChapters(parsed, path);
    result.title = parsed.title;
    result.author = parsed.author;
    result.intro = parsed.description;
    result.coverPath = parsed.coverPath;
    result.warnings = parsed.warnings;
    // 图多字少 = 漫画型 EPUB；正文里偶尔有插图的小说不会命中
    let images: number = 0;
    let chars: number = 0;
    let chaptersWithImages: number = 0;
    for (let i = 0; i < parsed.chapters.length; i++) {
      const ch: EpubChapter = parsed.chapters[i];
      images += ch.imagePaths.length;
      chars += ch.text.length;
      if (ch.imagePaths.length > 0) {
        chaptersWithImages++;
      }
    }
    result.imageBook = chaptersWithImages > 0 && images >= parsed.chapters.length
      && chars < images * 200;
    return result;
  }

  private static async loadMobiToc(path: string, result: LocalBookTocResult): Promise<LocalBookTocResult> {
    const parsed = await MobiParser.parseFile(path, MobiParser.defaultOptions());
    if (parsed.error.length > 0) {
      result.error = parsed.error;
      return result;
    }
    result.chapters = parsed.chapters;
    result.title = parsed.title;
    result.author = parsed.author;
    return result;
  }

  private static async loadPdfToc(path: string, result: LocalBookTocResult): Promise<LocalBookTocResult> {
    const parsed = await PdfParser.parseFile(path, PdfParser.defaultOptions(path));
    if (parsed.error.length > 0) {
      result.error = parsed.error;
      return result;
    }
    result.chapters = parsed.chapters;
    if (parsed.info.title.length > 0) {
      result.title = parsed.info.title;
    }
    if (parsed.info.author.length > 0) {
      result.author = parsed.info.author;
    }
    // 有文本层的 PDF 仍走文字阅读器（可搜索、可调字号，体验最好）
    if (!parsed.scanned) {
      return result;
    }
    // ── 扫描件 / 转曲稿：必须光栅化才能显示 ──
    // 优先用系统 PDF Kit 整本渲染（页面完整）；能力缺失或渲染失败才退回「抽内嵌图片」。
    if (PdfRenderService.isSupported()) {
      const renderOptions: PdfRenderOptions = PdfRenderService.defaultOptions(path);
      renderOptions.maxPages = PDF_RENDER_MAX_PAGES;
      const rendered: PdfRenderResult = await PdfRenderService.renderAll(path, renderOptions);
      if (rendered.paths.length > 0) {
        result.chapters = LocalBookLoader.toPageChapters(rendered.paths, path);
        result.imageBook = true;
        for (let i = 0; i < rendered.warnings.length; i++) {
          result.warnings.push(rendered.warnings[i]);
        }
        return result;
      }
      result.warnings.push('系统 PDF 渲染失败，退回内嵌图片：' + rendered.error);
    } else {
      result.warnings.push('当前设备不支持 PDF 渲染，退回内嵌图片');
    }
    // 回退路径：抽内嵌图片流（装饰图居多，但聊胜于无）
    let pdfImages: number = 0;
    for (let i = 0; i < result.chapters.length; i++) {
      pdfImages += result.chapters[i].resourceUrl.length > 0 ? 1 : 0;
    }
    result.imageBook = pdfImages > 0;
    return result;
  }

  /**
   * 页面缓存自愈：PDF 的页图丢了（清过缓存 / 旧版本遗留）就按源文件重建。
   *
   * 为什么不用改库：渲染输出目录是 `pdf-render/<md5(源文件路径)>`，文件名固定
   * `pageN.png`，重建会覆盖到**同一批路径**上，DB 里的 resourceUrl 依然有效。
   * 返回重建出的页数（0 = 不支持或失败）。
   */
  static async rebuildPdfPages(pdfPath: string): Promise<number> {
    if (pdfPath.length === 0 || !PdfRenderService.isSupported()) {
      return 0;
    }
    const options: PdfRenderOptions = PdfRenderService.defaultOptions(pdfPath);
    options.maxPages = PDF_RENDER_MAX_PAGES;
    const rendered: PdfRenderResult = await PdfRenderService.renderAll(pdfPath, options);
    return rendered.paths.length;
  }

  /** 渲染出的每页图片 → 一章（PDF 按页翻，与漫画页的「一章一组图」口径一致） */
  private static toPageChapters(paths: string[], bookUrl: string): BookChapter[] {
    const chapters: BookChapter[] = [];
    for (let i = 0; i < paths.length; i++) {
      const ch: BookChapter = new BookChapter();
      ch.index = i;
      ch.bookUrl = bookUrl;
      ch.title = '第 ' + (i + 1) + ' 页';
      ch.url = Codec.md5(bookUrl + '#page' + i);
      ch.resourceUrl = JSON.stringify([paths[i]]);
      ch.wordCount = '1 图';
      chapters.push(ch);
    }
    return chapters;
  }

  private static async loadUmdToc(path: string, result: LocalBookTocResult): Promise<LocalBookTocResult> {
    const parsed = await UmdParser.parseFile(path, UmdParser.defaultOptions(path));
    if (parsed.error.length > 0) {
      result.error = parsed.error;
      return result;
    }
    result.chapters = parsed.chapters;
    result.title = parsed.info.title;
    result.author = parsed.info.author;
    result.imageBook = parsed.isComic;
    return result;
  }

  /**
   * CBZ：ZIP 漫画包。
   * 图片搬到 `<filesDir>/cbz-images/<md5>/`，每章 resourceUrl 存图片路径 JSON，
   * 与 EPUB/UMD/PDF 的图片通道同一口径（MangaReaderPage 直接读）。
   */
  private static async loadCbzToc(path: string, result: LocalBookTocResult): Promise<LocalBookTocResult> {
    const options: CbzParseOptions = CbzParser.defaultOptions(path);
    const parsed: CbzParseResult = await CbzParser.parseFile(path, options);
    if (parsed.error.length > 0) {
      result.error = parsed.error;
      return result;
    }
    result.chapters = parsed.chapters;
    result.title = parsed.title;
    result.warnings = parsed.warnings;
    result.imageBook = true;
    return result;
  }

  /**
   * FB2：XML 单文件电子书。
   * 正文不缓存（FB2 是单文件 XML，没有字节偏移可切），readChapterContent 重新建树取该章。
   */
  private static async loadFb2Toc(path: string, result: LocalBookTocResult): Promise<LocalBookTocResult> {
    const options: Fb2ParseOptions = Fb2Parser.defaultOptions(path);
    const parsed: Fb2ParseResult = await Fb2Parser.parseFile(path, options);
    if (parsed.error.length > 0) {
      result.error = parsed.error;
      return result;
    }
    result.chapters = parsed.chapters;
    result.title = parsed.title;
    result.author = parsed.author;
    result.intro = parsed.intro;
    result.coverPath = parsed.coverPath;
    result.warnings = parsed.warnings;
    result.imageBook = parsed.imageBook;
    return result;
  }

  private static async loadMarkdownToc(path: string, result: LocalBookTocResult,
    splitLongChapter: boolean = true): Promise<LocalBookTocResult> {
    const options = MarkdownParser.defaultOptions(path);
    options.splitLongChapter = splitLongChapter;
    const parsed = await MarkdownParser.parseFile(path, options);
    if (parsed.error.length > 0) {
      result.error = parsed.error;
      return result;
    }
    result.chapters = parsed.chapters;
    result.charset = parsed.charset;
    result.intro = parsed.intro;
    return result;
  }

  /** EPUB 单章正文：重解析取 spine 顺序第 index 章（章节缓存层兜住重复解析） */
  private static async readEpubChapter(path: string, chapter: BookChapter): Promise<string> {
    const workDir: string = FileUtils.getPath(FileUtils.filesDir(), ['epub-extract']);
    const parsed = await EpubParser.parse(path, workDir);
    const target: EpubChapter | undefined = parsed.chapters[chapter.index];
    if (target === undefined) {
      throw new LocalBookLoadError(
        LocalBookKind.EPUB,
        `章节序号越界：${chapter.index} / 共 ${parsed.chapters.length} 章`
      );
    }
    // 脚注：正文里引用处已标 [n]，把注文集中附在章末，不打断正文阅读
    if (target.notes.length > 0) {
      const tail: string[] = [];
      for (let i = 0; i < target.notes.length; i++) {
        tail.push('[' + (i + 1) + '] ' + target.notes[i]);
      }
      return target.text + '\n\n── 注释 ──\n' + tail.join('\n');
    }
    return target.text;
  }

  /** EpubChapter[] → BookChapter[] 的转换已由 EpubParser.toBookChapters 提供，本层直接复用 */
}
