/**
 * 迁移自 legado（app/src/main/java/io/legado/app/model/localBook/）：
 *   · MarkdownFile.kt      → getChapterList() / scan() 的章节切分主流程（标题切章、前言、围栏与 HTML 块跳过、
 *                            frontmatter 跳过、超长章切块、charset/UTF-16 换行步进、章节内首行剥离）
 *   · MarkdownToHtml.kt    → convert() / emitBlock / emitInline 的全部发射规则（h1-h6、p、em/strong/del、
 *                            code/pre、blockquote、ul/ol/li、hr、a、img、表格拍平、原生 HTML 白名单、
 *                            危险容器剥离、闭合 `#` 序列、frontmatter 剥离、行内换行 → <br/>）
 *   · LocalBookSemanticHtml.kt → plainText() 的等价物：纯文本通道与 HTML 通道**出自同一次渲染**
 *                            （legado 是先出 HTML 再用 formatKeepImg 反推纯文本，这里在同一遍 AST 走查里
 *                             同时写两个缓冲区，语义等价且少一遍正则扫描，两条通道天然绑定）
 *
 * 与 Kotlin 侧的差异（都是「平台能力换实现」或「按本项目要求收紧」，不是功能省略）：
 *   · org.intellij.markdown（AST 解析器）→ 本文件的行式块解析器 + 递归下降行内解析器。
 *     Kotlin 侧依赖 intellij-markdown 库，鸿蒙侧没有等价声明也**不引第三方依赖**（CONVENTIONS §8），
 *     故按 CommonMark / GFM 的规则手写；能力边界见下面「明确不支持」。
 *   · 章节正文用**字节区间**（start/end）表达，与 legado 一致：扫描阶段只按块走字节流，
 *     不入内存整本书；章节内容由 readChapterContent() 按区间回读再渲染。
 *   · 章节级输出从 `Pair<String, String>`（HTML to 纯文本）改成 MarkdownChapterContent（含 title/url/
 *     charCount），因为本项目的阅读器一期要「纯文本直接渲染」、二期要「HTML 渲染」，两份都要落到
 *     结果对象里给调用方，不能再藏在 MarkdownFile 的私有缓存里。
 *   · legado 的 getChapterList() 会回写 book.charset / tocUrl / wordCount（走 DB 与 LocalBook）；
 *     本文件**不碰 DB、不读设置**（任务硬要求）。编码由调用方传入或由 Codec.detectCharset 探测后
 *     放进 MarkdownParseResult.charset，由 Repository 决定要不要回写。
 *   · legado 的 `book.getSplitLongChapter()`（读阅读设置）→ options.splitLongChapter；
 *     `book.intro` 截 500 字 → MarkdownParseResult.intro（由调用方回填）。
 *   · MarkdownToHtml 里的 `MarkdownImageSource.inlineDataUri`（data URI 缩短占位）→ 保留 data URI 原文，
 *     但截断到 MAX_DATA_URI_KEEP 字符并置 warning：本项目没有 .nb 缓存通道，data URI 只影响本页内存。
 *   · Ruby（注音）标签的 `rt/rp` 剥离逻辑（LocalBookSemanticHtml.stripRubyAnnotations）→
 *     html 通道原样保留、纯文本通道在 stripHtml 时丢掉 rt/rp 内容，效果等价。
 *
 * 明确不支持（写清原因，不含糊）：
 *   1) 数学公式渲染：GFM 数学块按行内 code 输出（与 legado 的 INLINE_MATH/BLOCK_MATH 处理一致），
 *      不做 KaTeX 排版 —— 鸿蒙侧没有 KaTeX 运行时，也不允许引 JS 引擎（rule/engine 之外的依赖被禁）。
 *   2) 脚注 / 定义列表 / 目录（TOC 扩展）/ 缩写：CommonMark 之外的扩展，legado 的 intellij-markdown
 *      GFM flavour 同样不产出，按普通段落处理。
 *   3) 引用式图片的 `title` 属性丢弃（只保留 src/alt），与 MarkdownToHtml.emitImage 一致。
 *   4) 裸 URL 自动识别（GFM autolink extension）：MarkdownToHtml 用 GFMFlavourDescriptor 的
 *      `makeHttpsAutoLinks`，本文件只认 `<http://x>` 与 `[t](url)` 两种显式链接形式，
 *      因为裸 URL 识别需要完整的 GFM 分隔符状态机，误判代价（把普通文本变链接）大于收益。
 */
import { fileIo as fs, ReadOptions } from '@kit.CoreFileKit';
import { BookChapter, md5Encode16 } from '../core/BookChapter';
import { Codec } from '../utils/Codec';
import { FileUtils } from '../utils/FileUtils';
import { StringUtils } from '../utils/StringUtils';

/* ═══════════ 常量 ═══════════ */

/** 章级标题的最小层级（默认 H1 起） */
export const MD_DEFAULT_MIN_LEVEL: number = 1;

/** 章级标题的最大层级（默认到 H2；H3 及更深只当正文里的子标题） */
export const MD_DEFAULT_MAX_LEVEL: number = 2;

/** 没有任何章级标题时的整书章节标题（MarkdownFile.scan 里的「全文」） */
export const MD_WHOLE_BOOK_TITLE: string = '全文';

/** 首个标题之前的内容成的章节标题（MarkdownFile.scan 里的「前言」） */
export const MD_PREFACE_TITLE: string = '前言';

/** 超长章节切块阈值（字节），对应 MarkdownFile.maxLengthWithToc = 102400 */
export const MD_DEFAULT_MAX_CHAPTER_BYTES: number = 102400;

/** 扫描时的读块大小，对应 MarkdownFile.readChunkSize = 512 * 1024 */
export const MD_DEFAULT_CHUNK_SIZE: number = 512 * 1024;

/** 编码探测样本字节数，对应 MarkdownFile.scanBufferSize = 512000 */
export const MD_DEFAULT_SAMPLE_BYTES: number = 512000;

/** 简介截取长度（legado 也是 500） */
export const MD_MAX_INTRO_LENGTH: number = 500;

/** 一次解析里「顺带渲染正文」的字符上限（超出后只出目录，正文按需 readChapterContent） */
export const MD_DEFAULT_MAX_CONTENT_CHARS: number = 4000000;

/** 章节里「首行是标题」的标记变量名（MarkdownFile 用 putVariable("mdHeading","1")） */
export const MD_HEADING_VARIABLE_KEY: string = 'mdHeading';

/** legado 给本地 md 写的占位目录规则（MarkdownFile.getChapterList 里的 tocUrl） */
export const MD_TOC_HINT: string = '^#{1,2}\\s+\\S';

/** data URI 图片源保留的最大字符数（超出截断并告警，避免整段 base64 进正文） */
export const MD_MAX_DATA_URI_KEEP: number = 2048;

/** 行内解析的最大递归深度（防止病态嵌套把栈打穿） */
const INLINE_MAX_DEPTH: number = 8;

/** 块解析的最大递归深度（引用/列表嵌套） */
const BLOCK_MAX_DEPTH: number = 8;

/** 行内 HTML 白名单（与 MarkdownToHtml.allowedInlineHtmlRegex 一致） */
const ALLOWED_INLINE_HTML: RegExp =
  /^<\/?(?:h[1-6]|p|em|strong|del|code|pre|blockquote|ul|ol|li|hr|br|a|img|span|sub|sup|b|i|s|mark)\b[^>]*\/?>$/i;

/** 两条通道都不呈现的危险容器：连内容一起删（MarkdownToHtml.unsafeHtmlContainerRegex） */
const UNSAFE_HTML_CONTAINER: RegExp =
  /<(script|style|noscript|template|iframe|object|embed|svg|math|video|audio|canvas)\b[^>]*>[\s\S]*?<\/\1\s*>/gi;

/** 未闭合的危险容器：删到结尾 */
const UNSAFE_HTML_UNCLOSED: RegExp =
  /<(?:script|style|noscript|template|iframe|object|embed|svg|math|video|audio|canvas)\b[^>]*>[\s\S]*$/i;

/** 残余的危险标签（开/闭/自闭合） */
const UNSAFE_HTML_TAG: RegExp =
  /<\/?(?:script|style|noscript|template|iframe|object|embed|svg|math|video|audio|canvas)\b[^>]*\/?>/gi;

/** HTML 块起始（与 MarkdownFile.htmlBlockStartRegex 同义，覆盖未闭合形态） */
const HTML_BLOCK_START: RegExp =
  /^ {0,3}<(?:[a-zA-Z][a-zA-Z0-9-]*|\/[a-zA-Z][a-zA-Z0-9-]*|!--|\?xml|!\[CDATA\[)/;

/** HTML 块结束（MarkdownFile.htmlBlockEndRegex 同义） */
const HTML_BLOCK_END: RegExp =
  /<\/(?:[a-zA-Z][a-zA-Z0-9-]*)>\s*$|^\s*$/;

/** ATX 标题：`^ {0,3}(#{1,6})[ \t]+(.*)$`（MarkdownFile.headingRegex） */
const ATX_HEADING: RegExp = /^ {0,3}(#{1,6})(?:[ \t]+(.*)|[ \t]*)$/;

/** 闭合 `#` 序列：只有前面有空白才是闭合标记（`使用 C#` 里的 # 是内容） */
const CLOSING_HASHES: RegExp = /[ \t]+#+[ \t]*$/;

/** Setext 标题下划线 */
const SETEXT_UNDERLINE: RegExp = /^ {0,3}(=+|-+)[ \t]*$/;

/** 围栏起始 ``^(`{3,}|~{3,})``（MarkdownFile.fenceRegex 同义） */
const FENCE_START: RegExp = /^ {0,3}(`{3,}|~{3,})(.*)$/;

/** 分隔线 */
const HORIZONTAL_RULE: RegExp = /^ {0,3}((?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$/;

/** 列表项：`(缩进)(标记)(空白|行尾)(内容)` */
const LIST_ITEM: RegExp = /^( *)([-*+]|\d{1,9}[.)])(?:([ \t]+)(.*)|$)/;

/** 引用行 */
const QUOTE_LINE: RegExp = /^ {0,3}>[ \t]?(.*)$/;

/** 表格分隔行：`|---|:--:|` */
const TABLE_DELIMITER: RegExp = /^ {0,3}\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$/;

/** 链接引用定义：`[id]: url "title"` */
const LINK_DEFINITION: RegExp = /^ {0,3}\[([^\]]{1,128})\]:[ \t]*(<[^>]*>|\S+)(?:[ \t]+["'(](.*)["')])?[ \t]*$/;

/** YAML frontmatter（只在文件开头；`---` 行之间的内容不进正文） */
const FRONT_MATTER: RegExp = /^---[ \t]*\r?\n[\s\S]*?\r?\n---[ \t]*(?:\r?\n|$)/;

/* ═══════════ 选项 / 结果 ═══════════ */

/**
 * Markdown 解析参数。全部字段必填，用 defaultOptions() 取默认值再改需要的那几项。
 */
export interface MarkdownParseOptions {
  /** 写入 BookChapter.bookUrl */
  bookUrl: string;
  /** 书名（参与章节虚拟 url 生成，对应 legado 的 book.originName） */
  bookName: string;
  /** 指定编码；空串 = 自动探测 */
  charset: string;
  /** 章级标题最小层级 1..6（默认 1） */
  minHeadingLevel: number;
  /** 章级标题最大层级 1..6（默认 2；等于 minHeadingLevel 时只有那一级算章） */
  maxHeadingLevel: number;
  /** 超长章节是否切块（legado 的 getSplitLongChapter） */
  splitLongChapter: boolean;
  /** 超长章节切块阈值（字节） */
  maxChapterBytes: number;
  /** 扫描读块大小（字节） */
  chunkSize: number;
  /** 编码探测样本字节数 */
  sampleBytes: number;
  /** 是否顺带把每章正文（纯文本 + HTML）渲染进结果 */
  renderContents: boolean;
  /** 顺带渲染正文的总字符上限 */
  maxContentChars: number;
}

/**
 * 单章正文的两种形态。
 * 纯文本给阅读器一期直接渲染（段落以 \n 分隔，空行分段），HTML 给二期富文本通道。
 */
export class MarkdownChapterContent {
  /** 章节序号（= BookChapter.index） */
  index: number = 0;
  /** 章节 url（= BookChapter.url） */
  url: string = '';
  /** 章节标题 */
  title: string = '';
  /** 纯文本正文（已剥掉标题行） */
  text: string = '';
  /** 语义 HTML 正文（已剥掉标题行） */
  html: string = '';
  /** 正文字数（与 BookChapter.wordCount 同一口径：StringUtils.countWords） */
  charCount: number = 0;
  /** 正文来自哪个字节区间，便于排查 */
  start: number = 0;
  end: number = 0;
}

/** 解析结果。章节列表可直接交给 Repository 入库。 */
export class MarkdownParseResult {
  /** 章节列表（已编号、已生成虚拟 url），按阅读顺序 */
  chapters: BookChapter[] = [];
  /** 与 chapters 一一对应的正文（options.renderContents = false 时为空数组） */
  contents: MarkdownChapterContent[] = [];
  /** 实际使用的编码名，如 'UTF-8' / 'GBK' / 'UTF-16LE' */
  charset: string = 'UTF-8';
  /** 文件字节长度（与章节 start/end 同一坐标系） */
  totalLength: number = 0;
  /** 解码后的全文字符数 */
  charCount: number = 0;
  /** 前言/简介（首个章级标题之前的内容，截 500 字），可用于回填 book.intro */
  intro: string = '';
  /** 给 book.tocUrl 的占位规则（提醒调用方：这个 md 的目录靠标题切） */
  tocHint: string = MD_TOC_HINT;
  /** 告警：编码置信度低、超长章节、疑似围栏未闭合等 */
  warnings: string[] = [];
  /** 致命错误（不抛异常，写在这里）；空串 = 成功 */
  error: string = '';
}

/** 章节区间（内部用，也 export 出来便于单测） */
export class MdChapterRange {
  /** 起始字节偏移 */
  start: number = 0;
  /** 结束字节偏移（不含） */
  end: number = 0;
  /** 最终标题 */
  title: string = '';
  /** 切块前的原始标题（超长切块时用来加 (1)(2) 后缀） */
  baseTitle: string = '';
  /** 本章是否以标题行开头（正文渲染时要剥掉首行） */
  startsWithHeading: boolean = false;
  /** 切块序号（0 = 没被切过） */
  subNumber: number = 0;
  /** 本章字符数（由扫描阶段累计，口径 = 行字符数 + 1 个换行） */
  charCount: number = 0;

  constructor(start: number, baseTitle: string, title: string, startsWithHeading: boolean) {
    this.start = start;
    this.end = start;
    this.baseTitle = baseTitle;
    this.title = title;
    this.startsWithHeading = startsWithHeading;
  }
}

/** 扫描状态机（内部用） */
class MdScanState {
  ranges: MdChapterRange[] = [];
  /** 上一行是标题：新章从标题行开始，正文从下一行算起 */
  pending: MdChapterRange | null = null;
  cur: MdChapterRange | null = null;
  /** 首个章级标题之前的切块结果（只有真的切块时才会被采用） */
  prefixRanges: MdChapterRange[] = [];
  prefixCur: MdChapterRange | null = null;
  prefixAdopted: boolean = false;
  prefixStart: number = -1;
  prefixChars: number = 0;
  prefixSample: string = '';
  inFence: boolean = false;
  fenceChar: number = 96;
  fenceLen: number = 0;
  inHtmlBlock: boolean = false;
  frontMatterChecked: boolean = false;
  frontMatterActive: boolean = false;
  lineNo: number = 0;
  totalChars: number = 0;
  blankTitleCount: number = 0;
  unclosedFenceAt: number = -1;
  // ── 分块读的搬运状态 ──
  carry: Uint8Array = new Uint8Array(0);
  carryLen: number = 0;
  /** carry[0] 在文件中的绝对字节偏移 */
  carryBase: number = 0;
}

/** 行内渲染的双通道输出（export 出去：renderInline 的公开签名用到它） */
export class MdInlineOut {
  html: string = '';
  text: string = '';
}

/** 块级渲染的双通道输出（export 出去：renderBlocks 的公开签名用到它） */
export class MdWriter {
  html: string = '';
  text: string = '';

  /** 段落分隔：HTML 由块标签自己收口，纯文本靠空行分段 */
  textBreak(): void {
    if (this.text.length === 0) {
      return;
    }
    if (!this.text.endsWith('\n')) {
      this.text += '\n';
    }
    if (!this.text.endsWith('\n\n')) {
      this.text += '\n';
    }
  }
}

/* ═══════════ MarkdownParser ═══════════ */

/**
 * Markdown 本地书解析器：标题切章 + 双通道渲染。
 * 全部静态方法；不持有共享可变状态（每次 parse 新建内部状态对象），可并发调用。
 */
export class MarkdownParser {
  // ────────────────────────── 对外入口 ──────────────────────────

  /** 默认参数（bookUrl 之外的字段都有确定默认值） */
  static defaultOptions(bookUrl: string): MarkdownParseOptions {
    return {
      bookUrl: bookUrl,
      bookName: '',
      charset: '',
      minHeadingLevel: MD_DEFAULT_MIN_LEVEL,
      maxHeadingLevel: MD_DEFAULT_MAX_LEVEL,
      splitLongChapter: true,
      maxChapterBytes: MD_DEFAULT_MAX_CHAPTER_BYTES,
      chunkSize: MD_DEFAULT_CHUNK_SIZE,
      sampleBytes: MD_DEFAULT_SAMPLE_BYTES,
      renderContents: true,
      maxContentChars: MD_DEFAULT_MAX_CONTENT_CHARS
    };
  }

  /**
   * 解析 Markdown 文件（推荐入口）。
   * 失败不抛：文件不存在 / 空文件 → chapters 为空 + warnings + error，调用方据此提示。
   */
  static async parseFile(filePath: string, options: MarkdownParseOptions): Promise<MarkdownParseResult> {
    const opts: MarkdownParseOptions = MarkdownParser.normalizeOptions(options);
    const result: MarkdownParseResult = new MarkdownParseResult();
    const size: number = await FileUtils.getLength(filePath);
    result.totalLength = size;
    if (size <= 0) {
      result.error = '文件为空或不存在：' + filePath;
      result.warnings.push(result.error);
      return result;
    }
    // 1) 编码：显式指定优先，否则按头部样本探测
    const charset: string = await MarkdownParser.resolveCharset(filePath, opts, result.warnings);
    result.charset = charset;
    // 2) 分块扫描切章
    const state: MdScanState = new MdScanState();
    try {
      await MarkdownParser.scanFile(filePath, charset, opts, state);
    } catch (e) {
      const err = e as Error;
      result.error = '扫描文件失败：' + err.message;
      result.warnings.push(result.error);
      return result;
    }
    MarkdownParser.closeLastLine(state, charset, opts);
    MarkdownParser.finishScan(state, size, opts, result.warnings);
    MarkdownParser.fillChapters(result, state, opts);
    // 3) 按区间回读正文（大文件只在内存里留一章）
    if (opts.renderContents && result.chapters.length > 0) {
      await MarkdownParser.fillContentsFromFile(filePath, result, opts);
    }
    return result;
  }

  /**
   * 解析内存里的文本（导入预览 / 单测用；章节偏移按 UTF-8 字节算）。
   * 与 parseFile 共用同一套扫描与渲染代码，差别只是字节来源。
   */
  static parseText(markdown: string, options: MarkdownParseOptions): MarkdownParseResult {
    const opts: MarkdownParseOptions = MarkdownParser.normalizeOptions(options);
    const result: MarkdownParseResult = new MarkdownParseResult();
    let text: string = markdown === null || markdown === undefined ? '' : markdown;
    if (text.charCodeAt(0) === 0xFEFF) {
      text = text.substring(1);
    }
    const charset: string = opts.charset.length > 0 ? Codec.normalizeCharsetName(opts.charset) : 'UTF-8';
    result.charset = charset;
    const bytes: Uint8Array = Codec.encodeBytes(text, charset);
    result.totalLength = bytes.length;
    if (bytes.length === 0) {
      result.error = '文本内容为空';
      result.warnings.push(result.error);
      return result;
    }
    const state: MdScanState = new MdScanState();
    MarkdownParser.consumeChunk(state, bytes, charset, opts);
    MarkdownParser.closeLastLine(state, charset, opts);
    MarkdownParser.finishScan(state, bytes.length, opts, result.warnings);
    MarkdownParser.fillChapters(result, state, opts);
    if (opts.renderContents && result.chapters.length > 0) {
      let total: number = 0;
      let stopped: boolean = false;
      for (let i = 0; i < result.chapters.length; i++) {
        const chapter: BookChapter = result.chapters[i];
        if (stopped) {
          break;
        }
        const slice: Uint8Array = bytes.subarray(chapter.start, chapter.end);
        const body: string = MarkdownParser.chapterBody(Codec.decodeBytes(slice, charset), chapter);
        const content: MarkdownChapterContent = MarkdownParser.renderChapterContent(body, chapter);
        total += content.text.length;
        if (total > opts.maxContentChars) {
          stopped = true;
          result.warnings.push('正文渲染到第 ' + (i + 1) + ' 章时超过 ' + opts.maxContentChars
            + ' 字符上限，余下章节请按需调 readChapterContent()');
        }
        result.contents.push(content);
      }
    }
    return result;
  }

  /**
   * 读单章正文（阅读页用）：按章节的字节区间回读，剥掉标题行后同时渲染纯文本与 HTML。
   * 不做缓存：调用方要缓存请自己拿 chapter.url 做 key。
   */
  static async readChapterContent(
    filePath: string,
    chapter: BookChapter,
    options: MarkdownParseOptions
  ): Promise<MarkdownChapterContent> {
    const opts: MarkdownParseOptions = MarkdownParser.normalizeOptions(options);
    const charset: string = opts.charset.length > 0
      ? Codec.normalizeCharsetName(opts.charset)
      : await MarkdownParser.resolveCharset(filePath, opts, []);
    const start: number = chapter.start;
    const end: number = chapter.end;
    if (end <= start) {
      return MarkdownParser.renderChapterContent('', chapter);
    }
    const bytes: Uint8Array = await MarkdownParser.readByteRange(filePath, start, end);
    const raw: string = Codec.decodeBytes(bytes, charset);
    return MarkdownParser.renderChapterContent(MarkdownParser.chapterBody(raw, chapter), chapter);
  }

  /** 把一段 markdown 渲染成双通道正文（不切章；预览/单章转换用） */
  static renderChapterContent(markdown: string, chapter: BookChapter): MarkdownChapterContent {
    const content: MarkdownChapterContent = new MarkdownChapterContent();
    content.index = chapter.index;
    content.url = chapter.url;
    content.title = chapter.title;
    content.start = chapter.start;
    content.end = chapter.end;
    const writer: MdWriter = new MdWriter();
    MarkdownParser.renderBlocks(markdown, writer, 0);
    content.html = MarkdownParser.stripUnsafeHtml(writer.html);
    content.text = StringUtils.trim(writer.text);
    content.charCount = StringUtils.countWords(content.text);
    return content;
  }

  /** markdown → HTML（只出 HTML 通道） */
  static toHtml(markdown: string): string {
    const writer: MdWriter = new MdWriter();
    MarkdownParser.renderBlocks(markdown, writer, 0);
    return MarkdownParser.stripUnsafeHtml(writer.html);
  }

  /** markdown → 纯文本（只出纯文本通道；与 toHtml 同一套规则，不会漂移） */
  static toPlainText(markdown: string): string {
    const writer: MdWriter = new MdWriter();
    MarkdownParser.renderBlocks(markdown, writer, 0);
    return StringUtils.trim(writer.text);
  }

  /** 兜底：已有 HTML 想拿纯文本时用（等价于 LocalBookSemanticHtml.plainText 的收口） */
  static plainTextOfHtml(html: string): string {
    if (html === null || html === undefined || html.length === 0) {
      return '';
    }
    let s: string = html;
    s = s.replace(UNSAFE_HTML_CONTAINER, '');
    s = s.replace(/<rt\b[^>]*>[\s\S]*?<\/rt\s*>/gi, '');
    s = s.replace(/<rp\b[^>]*>[\s\S]*?<\/rp\s*>/gi, '');
    s = s.replace(/<img\b[^>]*>/gi, (tag: string): string => MarkdownParser.imagePlaceholderFromTag(tag));
    s = s.replace(/<br\s*\/?>/gi, '\n');
    s = s.replace(/<\/(?:p|div|h[1-6]|li|blockquote|pre|tr)>/gi, '\n');
    s = s.replace(/<(?:p|div|h[1-6]|li|blockquote|pre|tr)\b[^>]*>/gi, '\n');
    s = s.replace(/<[^>]*>/g, '');
    s = StringUtils.decodeHtmlEntities(s);
    return StringUtils.collapseSpace(s);
  }

  // ────────────────────────── 章节扫描 ──────────────────────────

  /** 从文件头部探测编码（显式指定则直接用） */
  private static async resolveCharset(
    filePath: string,
    opts: MarkdownParseOptions,
    warnings: string[]
  ): Promise<string> {
    if (opts.charset.length > 0) {
      return Codec.normalizeCharsetName(opts.charset);
    }
    const headBytes: number = opts.sampleBytes > 0 ? opts.sampleBytes : MD_DEFAULT_SAMPLE_BYTES;
    const head: Uint8Array = await FileUtils.readHead(filePath, headBytes);
    if (head.length === 0) {
      warnings.push('文件头读取失败，按 UTF-8 处理：' + filePath);
      return 'UTF-8';
    }
    const guess = Codec.detectCharset(head);
    if (guess.confidence < 0.6) {
      warnings.push('编码探测置信度较低（' + guess.name + '，依据 ' + guess.reason
        + '），如出现乱码请指定编码后重扫目录');
    }
    return guess.name;
  }

  /** 分块读文件并喂给扫描状态机（>50MB 的 md 也只占一块 + 残余行） */
  private static async scanFile(
    filePath: string,
    charset: string,
    opts: MarkdownParseOptions,
    state: MdScanState
  ): Promise<void> {
    const size: number = await FileUtils.getLength(filePath);
    const chunkSize: number = opts.chunkSize > 0 ? opts.chunkSize : MD_DEFAULT_CHUNK_SIZE;
    const file: fs.File = await fs.open(filePath, fs.OpenMode.READ_ONLY);
    try {
      let pos: number = 0;
      while (pos < size) {
        const want: number = Math.min(chunkSize, size - pos);
        const buffer: ArrayBuffer = new ArrayBuffer(want);
        const readOptions: ReadOptions = { offset: pos, length: want };
        const readLen: number = await fs.read(file.fd, buffer, readOptions);
        if (readLen <= 0) {
          break;
        }
        const chunk: Uint8Array = new Uint8Array(buffer, 0, readLen);
        MarkdownParser.consumeChunk(state, chunk, charset, opts);
        pos += readLen;
      }
    } finally {
      try {
        await fs.close(file);
      } catch (e) {
        // 忽略
      }
    }
  }

  /**
   * 吃一块字节：按当前编码的换行单元切行，逐行交给 processLine()。
   * UTF-16 的换行占两个字节（LE `0A 00` / BE `00 0A`），只按单字节 0A 切会把尾字节留给
   * 下一行，后续每行都解码错位、标题随之漏识别（MarkdownFile 也踩过这个坑）。
   */
  private static consumeChunk(
    state: MdScanState,
    chunk: Uint8Array,
    charset: string,
    opts: MarkdownParseOptions
  ): void {
    if (chunk.length === 0) {
      return;
    }
    const unit: number = MarkdownParser.breakUnit(charset);
    const merged: Uint8Array = new Uint8Array(state.carryLen + chunk.length);
    if (state.carryLen > 0) {
      merged.set(state.carry.subarray(0, state.carryLen), 0);
    }
    merged.set(chunk, state.carryLen);
    let lineBegin: number = 0;
    let i: number = 0;
    while (i + unit <= merged.length) {
      if (MarkdownParser.isBreakAt(merged, i, unit, charset)) {
        const lineEnd: number = i + unit;
        MarkdownParser.processLine(
          state,
          Codec.decodeBytes(merged.subarray(lineBegin, lineEnd), charset),
          state.carryBase + lineBegin,
          state.carryBase + lineEnd,
          opts
        );
        lineBegin = lineEnd;
        i = lineEnd;
        continue;
      }
      i += unit;
    }
    if (lineBegin > 0) {
      state.carry = merged.subarray(lineBegin);
      state.carryLen = merged.length - lineBegin;
      state.carryBase += lineBegin;
    } else {
      state.carry = merged;
      state.carryLen = merged.length;
    }
  }

  /** 收尾：最后一行没有换行符时单独处理一次 */
  private static closeLastLine(state: MdScanState, charset: string, opts: MarkdownParseOptions): void {
    if (state.carryLen <= 0) {
      return;
    }
    const tail: Uint8Array = state.carry.subarray(0, state.carryLen);
    MarkdownParser.processLineOnly(state, Codec.decodeBytes(tail, charset), state.carryBase,
      state.carryBase + state.carryLen, opts);
    state.carryLen = 0;
    state.carry = new Uint8Array(0);
  }

  /** processLine 的「不需要 opts」版本（收尾时用；切块逻辑在收尾阶段已无意义） */
  private static processLineOnly(
    state: MdScanState,
    line: string,
    lineStart: number,
    lineEnd: number,
    opts: MarkdownParseOptions
  ): void {
    MarkdownParser.handleLine(state, line, lineStart, lineEnd, false, MD_DEFAULT_MAX_CHAPTER_BYTES,
      opts.minHeadingLevel, opts.maxHeadingLevel);
  }

  /** 写一行到状态机 */
  private static processLine(
    state: MdScanState,
    line: string,
    lineStart: number,
    lineEnd: number,
    opts: MarkdownParseOptions
  ): void {
    const splitLong: boolean = opts.splitLongChapter;
    const maxBytes: number = opts.maxChapterBytes > 0 ? opts.maxChapterBytes : MD_DEFAULT_MAX_CHAPTER_BYTES;
    MarkdownParser.handleLine(state, line, lineStart, lineEnd, splitLong, maxBytes,
      opts.minHeadingLevel, opts.maxHeadingLevel);
  }

  /**
   * 单行状态机（对应 MarkdownFile.processLine）。
   * 顺序刻意如此：frontmatter → HTML 块 → 待定标题落位 → 围栏开关 → 标题识别 → 正文累计/切块。
   */
  private static handleLine(
    state: MdScanState,
    rawLine: string,
    lineStart: number,
    lineEnd: number,
    splitLong: boolean,
    maxBytes: number,
    minLevel: number,
    maxLevel: number
  ): void {
    let line: string = rawLine;
    if (line.charCodeAt(0) === 0xFEFF) {
      line = line.substring(1);
    }
    while (line.endsWith('\n') || line.endsWith('\r')) {
      line = line.substring(0, line.length - 1);
    }
    state.lineNo++;
    const normalized: string = StringUtils.trim(line);
    const lineLen: number = line.length + 1;
    state.totalChars += lineLen;

    // ① YAML frontmatter 只在文件开头；其中的 # 是配置注释，不是章节标题
    if (!state.frontMatterChecked) {
      state.frontMatterChecked = true;
      state.frontMatterActive = normalized === '---';
    }
    const inFrontMatter: boolean = state.frontMatterActive;
    if (state.frontMatterActive && state.lineNo > 1 && (normalized === '---' || normalized.length === 0)) {
      state.frontMatterActive = false;
    }

    // ② HTML 块/注释里的 # 行是内容，不是 ATX 标题
    if (state.inHtmlBlock) {
      if (normalized.length === 0 || HTML_BLOCK_END.test(line)) {
        state.inHtmlBlock = false;
      }
    } else if (!state.inFence && HTML_BLOCK_START.test(line)) {
      state.inHtmlBlock = true;
    }

    // ③ 上一行是章节标题：新章从标题行开始，本行起计入正文
    if (state.pending !== null) {
      state.cur = state.pending;
      state.pending = null;
    }

    // ④ 围栏开关（围栏里的 # 是代码）
    const trimmedLeft: string = line.replace(/^[ \t]+/, '');
    const fenceMatch: RegExpExecArray | null = FENCE_START.exec(line);
    if (fenceMatch !== null) {
      const marker: string = fenceMatch[1];
      const charCode: number = marker.charCodeAt(0);
      if (!state.inFence) {
        state.inFence = true;
        state.fenceChar = charCode;
        state.fenceLen = marker.length;
        state.unclosedFenceAt = lineStart;
      } else if (charCode === state.fenceChar && marker.length >= state.fenceLen
        && StringUtils.trim(fenceMatch[2]).length === 0) {
        state.inFence = false;
        state.unclosedFenceAt = -1;
      }
    }

    // ⑤ 章级标题识别
    if (!state.inFence && !state.inHtmlBlock && !inFrontMatter) {
      const heading: number = MarkdownParser.headingLevel(line);
      if (heading >= minLevel && heading <= maxLevel) {
        const title: string = MarkdownParser.headingTitle(line);
        if (title.length === 0) {
          // 空标题（只有 `##`，没有文字）：不生成空标题章节，只计数
          state.blankTitleCount++;
        }
        if (title.length > 0) {
          MarkdownParser.closeCurrent(state, lineStart);
          if (state.ranges.length === 0) {
            const adopted: boolean = MarkdownParser.adoptPrefixRanges(state, MD_PREFACE_TITLE);
            if (!adopted && state.prefixStart >= 0) {
              // 第一个标题前的独立内容作为前言
              const preface: MdChapterRange =
                new MdChapterRange(state.prefixStart, MD_PREFACE_TITLE, MD_PREFACE_TITLE, false);
              preface.end = lineStart;
              preface.charCount = state.prefixChars;
              state.ranges.push(preface);
            }
          }
          state.pending = new MdChapterRange(lineStart, title, title, true);
          return;
        }
      }
    }

    // ⑥ 正文累计
    if (state.cur === null) {
      // 首个标题前的内容：frontmatter 不进简介、也不作为前言起点
      if (normalized.length > 0 && !inFrontMatter) {
        if (state.prefixStart < 0) {
          state.prefixStart = lineStart;
        }
        state.prefixChars += lineLen;
        if (state.prefixSample.length <= MD_MAX_INTRO_LENGTH) {
          state.prefixSample += line + '\n';
        }
      }
      // 无标题文件或超长前言也要切块：用隐式章跟踪空行切点
      if (splitLong) {
        let active: MdChapterRange | null = state.prefixCur;
        if (active === null) {
          active = new MdChapterRange(0, MD_WHOLE_BOOK_TITLE, MD_WHOLE_BOOK_TITLE, false);
          state.prefixCur = active;
        }
        active.charCount += lineLen;
        active.end = lineEnd;
        const used: number = lineEnd - active.start;
        // 围栏代码块内不切章：切片会被独立解析，切在代码块中间会让后半段代码变成正文
        if (!state.inFence && used > maxBytes && (normalized.length === 0 || used > maxBytes * 2)) {
          const nextSub: number = active.subNumber === 0 ? 2 : active.subNumber + 1;
          if (active.subNumber === 0) {
            active.title = active.baseTitle + '(1)';
          }
          state.prefixRanges.push(active);
          const fresh: MdChapterRange =
            new MdChapterRange(lineEnd, active.baseTitle, active.baseTitle + '(' + nextSub + ')', false);
          fresh.subNumber = nextSub;
          state.prefixCur = fresh;
        }
      }
      return;
    }

    const current: MdChapterRange = state.cur;
    current.charCount += lineLen;
    current.end = lineEnd;
    const usedBytes: number = lineEnd - current.start;
    if (splitLong && !state.inFence && usedBytes > maxBytes
      && (normalized.length === 0 || usedBytes > maxBytes * 2)) {
      const nextSub: number = current.subNumber === 0 ? 2 : current.subNumber + 1;
      if (current.subNumber === 0) {
        current.title = current.baseTitle + '(1)';
      }
      state.ranges.push(current);
      const fresh: MdChapterRange =
        new MdChapterRange(lineEnd, current.baseTitle, current.baseTitle + '(' + nextSub + ')', false);
      fresh.subNumber = nextSub;
      state.cur = fresh;
    }
  }

  /** 关闭当前章（end = 传入的偏移） */
  private static closeCurrent(state: MdScanState, end: number): void {
    if (state.cur !== null) {
      state.cur.end = end;
      state.ranges.push(state.cur);
      state.cur = null;
    }
  }

  /** 把「第一个标题前」的切块结果作为前言/全文收录；只有发生切块时才生效 */
  private static adoptPrefixRanges(state: MdScanState, label: string): boolean {
    if (state.prefixAdopted || state.prefixRanges.length === 0) {
      return false;
    }
    state.prefixAdopted = true;
    const active: MdChapterRange | null = state.prefixCur;
    if (active !== null && active.end > active.start) {
      state.prefixRanges.push(active);
    }
    const count: number = state.prefixRanges.length;
    for (let i = 0; i < count; i++) {
      const block: MdChapterRange = state.prefixRanges[i];
      block.title = count === 1 ? label : label + '(' + (i + 1) + ')';
      state.ranges.push(block);
    }
    state.prefixCur = null;
    return true;
  }

  /** 扫描收尾：补尾部章区间、兜底「全文一章」 */
  private static finishScan(
    state: MdScanState,
    totalBytes: number,
    opts: MarkdownParseOptions,
    warnings: string[]
  ): void {
    if (state.pending !== null) {
      // 尾部标题章也必须给出有效范围，避免 start == end 的零长度章节
      state.pending.end = totalBytes;
      state.ranges.push(state.pending);
      state.pending = null;
    }
    MarkdownParser.closeCurrent(state, totalBytes);
    if (state.ranges.length === 0 && !MarkdownParser.adoptPrefixRanges(state, MD_WHOLE_BOOK_TITLE)) {
      if (totalBytes > 0) {
        const whole: MdChapterRange = new MdChapterRange(0, MD_WHOLE_BOOK_TITLE, MD_WHOLE_BOOK_TITLE, false);
        whole.end = totalBytes;
        whole.charCount = state.totalChars;
        state.ranges.push(whole);
        warnings.push('没有任何 ' + opts.minHeadingLevel + '~' + opts.maxHeadingLevel
          + ' 级标题，整本书按一章处理');
      }
    }
    if (state.inFence) {
      warnings.push('围栏代码块到文件结尾仍未闭合（起始偏移 ' + Math.max(0, state.unclosedFenceAt)
        + '），其后的 # 行按代码处理、未参与切章');
    }
    if (state.blankTitleCount > 0) {
      warnings.push('有 ' + state.blankTitleCount + ' 个标题行内容为空，已跳过（不生成空标题章节）');
    }
  }

  /** 章节区间 → BookChapter（编号 / 虚拟 url / tocLevel / wordCount） */
  private static fillChapters(
    result: MarkdownParseResult,
    state: MdScanState,
    opts: MarkdownParseOptions
  ): void {
    const urlSeed: string = opts.bookName.length > 0 ? opts.bookName : opts.bookUrl;
    const minLevel: number = opts.minHeadingLevel;
    const chapters: BookChapter[] = [];
    for (let i = 0; i < state.ranges.length; i++) {
      const range: MdChapterRange = state.ranges[i];
      if (range.end <= range.start) {
        continue;
      }
      const chapter: BookChapter = new BookChapter();
      chapter.title = range.title;
      chapter.start = range.start;
      chapter.end = range.end;
      chapter.index = chapters.length;
      chapter.bookUrl = opts.bookUrl;
      // legado: MD5Utils.md5Encode16(book.originName + index + chapter.title)
      chapter.url = md5Encode16(urlSeed + chapter.index + chapter.title);
      chapter.wordCount = StringUtils.wordCountFormat(range.charCount);
      chapter.tocLevel = MarkdownParser.tocLevelOf(range.title, minLevel);
      if (range.startsWithHeading) {
        // 正文范围包含标题行，阅读时要剥掉首行（MarkdownFile.readChapterBody 的 stripHeadingLine）
        chapter.putVariable(MD_HEADING_VARIABLE_KEY, '1');
      }
      chapters.push(chapter);
    }
    result.chapters = chapters;
    result.charCount = state.totalChars;
    let intro: string = StringUtils.trim(state.prefixSample);
    if (intro.length > MD_MAX_INTRO_LENGTH) {
      intro = intro.substring(0, MD_MAX_INTRO_LENGTH);
    }
    result.intro = intro;
  }

  /** 章节层级：按标题里的 # 个数折算（前言/全文这类无标题章为 0） */
  private static tocLevelOf(title: string, minLevel: number): number {
    const level: number = MarkdownParser.headingLevel(title);
    if (level <= 0) {
      return 0;
    }
    const value: number = level - minLevel;
    return value > 0 ? value : 0;
  }

  /** 逐章回读文件区间并渲染（parseFile 用） */
  private static async fillContentsFromFile(
    filePath: string,
    result: MarkdownParseResult,
    opts: MarkdownParseOptions
  ): Promise<void> {
    let total: number = 0;
    for (let i = 0; i < result.chapters.length; i++) {
      const chapter: BookChapter = result.chapters[i];
      const bytes: Uint8Array = await MarkdownParser.readByteRange(filePath, chapter.start, chapter.end);
      const raw: string = Codec.decodeBytes(bytes, result.charset);
      const body: string = MarkdownParser.chapterBody(raw, chapter);
      const content: MarkdownChapterContent = MarkdownParser.renderChapterContent(body, chapter);
      total += content.text.length;
      result.contents.push(content);
      if (total > opts.maxContentChars && i + 1 < result.chapters.length) {
        result.warnings.push('正文渲染到第 ' + (i + 1) + ' 章时超过 ' + opts.maxContentChars
          + ' 字符上限，余下 ' + (result.chapters.length - i - 1) + ' 章请按需调 readChapterContent()');
        break;
      }
    }
  }

  /**
   * 章节正文 = 区间解码结果；标题章再剥掉首行（标题行包含在章节范围内）。
   * 对应 MarkdownFile.readChapterBody 的 stripHeadingLine。
   */
  private static chapterBody(raw: string, chapter: BookChapter): string {
    let text: string = raw;
    if (text.charCodeAt(0) === 0xFEFF) {
      text = text.substring(1);
    }
    if (chapter.getVariable(MD_HEADING_VARIABLE_KEY) === '1') {
      const nl: number = text.indexOf('\n');
      if (nl >= 0) {
        return text.substring(nl + 1);
      }
      return '';
    }
    return text;
  }

  // ────────────────────────── 块级渲染 ──────────────────────────

  /**
   * 块级渲染入口：把整篇 markdown 逐块写进 writer（HTML + 纯文本同步产出）。
   * 块识别顺序按「行首特征的最长匹配」排：frontmatter → 表格 → 围栏 → 标题 → setext →
   * 分隔线 → 引用 → 列表 → 缩进代码 → HTML 块 → 段落。
   */
  static renderBlocks(markdown: string, writer: MdWriter, depth: number): void {
    if (markdown === null || markdown === undefined || markdown.length === 0) {
      return;
    }
    if (depth > BLOCK_MAX_DEPTH) {
      // 嵌套过深（病态文件）：整段按纯文本段落收口，不再往下递归
      MarkdownParser.emitPlainParagraph(markdown, writer);
      return;
    }
    let text: string = markdown;
    if (text.charCodeAt(0) === 0xFEFF) {
      text = text.substring(1);
    }
    if (depth === 0) {
      // YAML frontmatter 不进入正文（MarkdownToHtml.convert 的 frontMatterRegex）
      text = text.replace(FRONT_MATTER, '');
    }
    text = text.replace(/\r\n?/g, '\n');
    const lines: string[] = text.split('\n');
    const defs: Map<string, string> = MarkdownParser.collectLinkDefinitions(lines);
    let i: number = 0;
    while (i < lines.length) {
      const line: string = lines[i];
      if (StringUtils.trim(line).length === 0) {
        i++;
        continue;
      }
      // 表格：表头 + 分隔行
      if (i + 1 < lines.length && line.indexOf('|') >= 0 && TABLE_DELIMITER.test(lines[i + 1])
        && StringUtils.trim(lines[i + 1]).indexOf('-') >= 0) {
        const next: number = MarkdownParser.emitTable(lines, i, writer, defs);
        if (next > i) {
          i = next;
          continue;
        }
      }
      // 围栏代码块
      const fence: RegExpExecArray | null = FENCE_START.exec(line);
      if (fence !== null) {
        i = MarkdownParser.emitFence(lines, i, fence, writer);
        continue;
      }
      // ATX 标题
      const level: number = MarkdownParser.headingLevel(line);
      if (level > 0) {
        MarkdownParser.emitHeading(level, MarkdownParser.headingTitle(line), writer, defs);
        i++;
        continue;
      }
      // Setext 标题（下一行是 === 或 ---）
      if (i + 1 < lines.length && SETEXT_UNDERLINE.test(lines[i + 1])
        && StringUtils.trim(line).length > 0 && !LIST_ITEM.test(line)) {
        const marker: string = StringUtils.trim(lines[i + 1]);
        const setextLevel: number = marker.startsWith('=') ? 1 : 2;
        MarkdownParser.emitHeading(setextLevel, StringUtils.trim(line), writer, defs);
        i += 2;
        continue;
      }
      // 分隔线
      if (HORIZONTAL_RULE.test(line)) {
        writer.html += '<hr/>';
        writer.textBreak();
        i++;
        continue;
      }
      // 引用
      if (QUOTE_LINE.test(line)) {
        i = MarkdownParser.emitQuote(lines, i, writer, depth);
        continue;
      }
      // 列表
      if (LIST_ITEM.test(line)) {
        i = MarkdownParser.emitList(lines, i, writer, depth);
        continue;
      }
      // 缩进代码块（4 空格 / 1 tab）
      if (MarkdownParser.indentWidth(line) >= 4 && !MarkdownParser.isBlankLine(line)) {
        i = MarkdownParser.emitIndentedCode(lines, i, writer);
        continue;
      }
      // HTML 块（原样直通，危险标签在收口处统一剥）
      if (HTML_BLOCK_START.test(line)) {
        i = MarkdownParser.emitHtmlBlock(lines, i, writer);
        continue;
      }
      // 链接引用定义行本身不产出内容
      if (LINK_DEFINITION.test(line)) {
        i++;
        continue;
      }
      // 段落：吃到空行或下一个块起始为止
      i = MarkdownParser.emitParagraph(lines, i, writer, defs);
    }
  }

  /** 段落：连续非空行（单换行 → `<br/>`，与 MarkdownToHtml 的 EOL 处理一致） */
  private static emitParagraph(
    lines: string[],
    from: number,
    writer: MdWriter,
    defs: Map<string, string>
  ): number {
    const parts: string[] = [];
    let i: number = from;
    while (i < lines.length) {
      const line: string = lines[i];
      if (StringUtils.trim(line).length === 0) {
        break;
      }
      if (i > from && MarkdownParser.startsNewBlock(lines, i)) {
        break;
      }
      parts.push(StringUtils.trim(line));
      i++;
    }
    const source: string = parts.join('\n');
    const out: MdInlineOut = new MdInlineOut();
    MarkdownParser.renderInline(source, defs, out, 0);
    if (out.html.length > 0) {
      writer.html += '<p>' + out.html + '</p>';
    }
    if (out.text.length > 0) {
      writer.text += out.text;
      writer.textBreak();
    }
    return i;
  }

  /** 嵌套解析时用的「整段当一个段落」 */
  private static emitPlainParagraph(text: string, writer: MdWriter): void {
    const out: MdInlineOut = new MdInlineOut();
    MarkdownParser.renderInline(text, new Map<string, string>(), out, INLINE_MAX_DEPTH);
    if (out.html.length > 0) {
      writer.html += '<p>' + out.html + '</p>';
    }
    if (out.text.length > 0) {
      writer.text += out.text;
      writer.textBreak();
    }
  }

  /** 该行是否开启一个新块（段落中途遇到就断开） */
  private static startsNewBlock(lines: string[], i: number): boolean {
    const line: string = lines[i];
    if (FENCE_START.test(line) || MarkdownParser.headingLevel(line) > 0) {
      return true;
    }
    if (HORIZONTAL_RULE.test(line) || QUOTE_LINE.test(line) || LIST_ITEM.test(line)) {
      return true;
    }
    if (HTML_BLOCK_START.test(line)) {
      return true;
    }
    if (MarkdownParser.indentWidth(line) >= 4) {
      return true;
    }
    if (i + 1 < lines.length && SETEXT_UNDERLINE.test(lines[i + 1])) {
      return true;
    }
    return false;
  }

  /** 标题：HTML 走 `<hN>`，纯文本只留标题文字（再补一个空行分段） */
  private static emitHeading(level: number, title: string, writer: MdWriter, defs: Map<string, string>): void {
    const clean: string = StringUtils.trim(title.replace(CLOSING_HASHES, ''));
    if (clean.length === 0) {
      return;
    }
    const out: MdInlineOut = new MdInlineOut();
    MarkdownParser.renderInline(clean, defs, out, 0);
    const tag: string = 'h' + level;
    writer.html += '<' + tag + '>' + out.html + '</' + tag + '>';
    if (out.text.length > 0) {
      writer.text += out.text;
      writer.textBreak();
    }
  }

  /** 围栏代码块：保留原文（不解析行内），HTML 里转义 */
  private static emitFence(lines: string[], from: number, fence: RegExpExecArray, writer: MdWriter): number {
    const marker: string = fence[1];
    const markerChar: number = marker.charCodeAt(0);
    const markerLen: number = marker.length;
    const code: string[] = [];
    let i: number = from + 1;
    let closed: boolean = false;
    while (i < lines.length) {
      const line: string = lines[i];
      const closeMatch: RegExpExecArray | null = FENCE_START.exec(line);
      if (closeMatch !== null) {
        const closeMarker: string = closeMatch[1];
        if (closeMarker.charCodeAt(0) === markerChar && closeMarker.length >= markerLen
          && StringUtils.trim(closeMatch[2]).length === 0) {
          closed = true;
          i++;
          break;
        }
      }
      code.push(line);
      i++;
    }
    if (!closed) {
      writer.textBreak();
    }
    const body: string = code.join('\n');
    if (StringUtils.trim(body).length > 0) {
      writer.html += '<pre><code>' + MarkdownParser.escapeHtml(body) + '</code></pre>';
      writer.text += body;
      writer.textBreak();
    }
    return i;
  }

  /** 缩进代码块（4 空格） */
  private static emitIndentedCode(lines: string[], from: number, writer: MdWriter): number {
    const code: string[] = [];
    let i: number = from;
    while (i < lines.length) {
      const line: string = lines[i];
      if (StringUtils.trim(line).length === 0) {
        code.push('');
        i++;
        continue;
      }
      if (MarkdownParser.indentWidth(line) < 4) {
        break;
      }
      code.push(line.replace(/^(?: {4}|\t)/, ''));
      i++;
    }
    while (code.length > 0 && code[code.length - 1].length === 0) {
      code.pop();
    }
    const body: string = code.join('\n');
    if (body.length > 0) {
      writer.html += '<pre><code>' + MarkdownParser.escapeHtml(body) + '</code></pre>';
      writer.text += body;
      writer.textBreak();
    }
    return i;
  }

  /** 引用：剥掉一层 `>` 后递归按块解析 */
  private static emitQuote(lines: string[], from: number, writer: MdWriter, depth: number): number {
    const inner: string[] = [];
    let i: number = from;
    while (i < lines.length) {
      const line: string = lines[i];
      const match: RegExpExecArray | null = QUOTE_LINE.exec(line);
      if (match === null) {
        if (StringUtils.trim(line).length === 0) {
          break;
        }
        // 懒惰续行：引用段落里的裸行也算引用内容
        if (inner.length > 0 && !MarkdownParser.startsNewBlock(lines, i)) {
          inner.push(line);
          i++;
          continue;
        }
        break;
      }
      inner.push(match[1]);
      i++;
    }
    const innerWriter: MdWriter = new MdWriter();
    MarkdownParser.renderBlocks(inner.join('\n'), innerWriter, depth + 1);
    if (innerWriter.html.length > 0) {
      writer.html += '<blockquote>' + innerWriter.html + '</blockquote>';
    }
    if (innerWriter.text.length > 0) {
      writer.text += innerWriter.text;
      writer.textBreak();
    }
    return i;
  }

  /**
   * 列表：按标记类型出 `<ul>` / `<ol>`（有序列表保留 start），
   * 列表项内容包一层 `<p>`（MarkdownToHtml.emitListItem 的约定：没有 `<p>` 时
   * 相邻列表项在纯文本通道会黏成一行）。
   */
  private static emitList(lines: string[], from: number, writer: MdWriter, depth: number): number {
    const first: RegExpExecArray | null = LIST_ITEM.exec(lines[from]);
    if (first === null) {
      return from + 1;
    }
    const baseIndent: number = first[1].length;
    const ordered: boolean = /\d/.test(first[2]);
    let start: number = 1;
    if (ordered) {
      const digits: string = first[2].replace(/[.)]$/, '');
      const parsed: number = Number.parseInt(digits, 10);
      start = Number.isNaN(parsed) ? 1 : parsed;
    }
    const items: string[][] = [];
    const itemMarks: string[] = [];
    let i: number = from;
    let looseFollow: boolean = false;
    while (i < lines.length) {
      const line: string = lines[i];
      const match: RegExpExecArray | null = LIST_ITEM.exec(line);
      if (match !== null && match[1].length <= baseIndent + 1) {
        const isOrdered: boolean = /\d/.test(match[2]);
        if (isOrdered !== ordered && items.length > 0) {
          break;
        }
        const content: string = match.length > 4 && match[4] !== undefined ? match[4] : '';
        items.push([content]);
        itemMarks.push(match[2]);
        i++;
        continue;
      }
      if (StringUtils.trim(line).length === 0) {
        // 空行：后面还有列表项就继续（松散列表）
        if (i + 1 < lines.length && LIST_ITEM.test(lines[i + 1]) && items.length > 0) {
          looseFollow = true;
          i++;
          continue;
        }
        break;
      }
      if (items.length === 0) {
        break;
      }
      if (MarkdownParser.indentWidth(line) > baseIndent) {
        // 续行（含嵌套列表）
        const stripped: string = line.replace(/^[ \t]{0,9}/, '');
        items[items.length - 1].push(stripped);
        i++;
        continue;
      }
      break;
    }
    const htmlOpen: string = ordered
      ? (start > 1 ? '<ol start="' + start + '">' : '<ol>')
      : '<ul>';
    const htmlClose: string = ordered ? '</ol>' : '</ul>';
    let html: string = htmlOpen;
    for (let k = 0; k < items.length; k++) {
      const itemLines: string[] = items[k];
      const itemWriter: MdWriter = new MdWriter();
      MarkdownParser.renderBlocks(itemLines.join('\n'), itemWriter, depth + 1);
      let itemHtml: string = itemWriter.html;
      if (itemHtml.length === 0) {
        itemHtml = '<p></p>';
      } else if (!itemHtml.startsWith('<p>') && !itemHtml.startsWith('<ul>') && !itemHtml.startsWith('<ol>')) {
        itemHtml = '<p>' + itemHtml + '</p>';
      }
      html += '<li>' + itemHtml + '</li>';
      const bullet: string = ordered
        ? (start + k) + '. '
        : MarkdownParser.listBulletOf(itemMarks[k]);
      const itemText: string = StringUtils.trim(itemWriter.text);
      if (itemText.length > 0) {
        // 纯文本通道：一项一行（空行留给整张列表结束），嵌套项按符号宽度缩进
        const lines: string[] = itemText.split('\n');
        let firstLine: boolean = true;
        for (let l = 0; l < lines.length; l++) {
          const one: string = StringUtils.trim(lines[l]);
          if (one.length === 0) {
            continue;
          }
          writer.text += (firstLine ? bullet : StringUtils.repeat(' ', bullet.length)) + one + '\n';
          firstLine = false;
        }
      }
    }
    html += htmlClose;
    if (looseFollow) {
      // 松散列表不改变标签，只是提示：段落间距在阅读器侧统一处理
    }
    writer.html += html;
    if (writer.text.length > 0) {
      writer.textBreak();
    }
    return i;
  }

  /** 列表符号（纯文本通道用实心点，和 mobi/txt 的观感一致） */
  private static listBulletOf(marker: string): string {
    const ch: string = marker.charAt(0);
    if (ch === '-' || ch === '*' || ch === '+') {
      return '· ';
    }
    return '· ';
  }

  /**
   * GFM 表格：**按行拍平**成「列1 | 列2」文本行。
   * 阅读器没有表格网格渲染（MarkdownToHtml.emitTable 同样拍平），拍平后两条通道一致。
   */
  private static emitTable(
    lines: string[],
    from: number,
    writer: MdWriter,
    defs: Map<string, string>
  ): number {
    const header: string[] = MarkdownParser.splitTableRow(lines[from]);
    const aligns: number[] = MarkdownParser.tableAligns(lines[from + 1]);
    let i: number = from + 2;
    const rows: string[][] = [];
    while (i < lines.length) {
      const line: string = lines[i];
      if (StringUtils.trim(line).length === 0 || line.indexOf('|') < 0) {
        break;
      }
      rows.push(MarkdownParser.splitTableRow(line));
      i++;
    }
    if (header.length === 0 && rows.length === 0) {
      return from;
    }
    MarkdownParser.emitTableRow(header, aligns, true, writer, defs);
    for (let r = 0; r < rows.length; r++) {
      MarkdownParser.emitTableRow(rows[r], aligns, false, writer, defs);
    }
    return i;
  }

  /** 表格行 → `<p>` + ` | ` 分隔（表头加粗） */
  private static emitTableRow(
    cells: string[],
    aligns: number[],
    strong: boolean,
    writer: MdWriter,
    defs: Map<string, string>
  ): void {
    if (cells.length === 0) {
      return;
    }
    let html: string = '<p>';
    let text: string = '';
    for (let c = 0; c < cells.length; c++) {
      if (c > 0) {
        html += ' | ';
        text += ' | ';
      }
      const out: MdInlineOut = new MdInlineOut();
      MarkdownParser.renderInline(cells[c], defs, out, 0);
      const align: number = c < aligns.length ? aligns[c] : 0;
      let cellHtml: string = out.html;
      if (strong) {
        cellHtml = '<strong>' + cellHtml + '</strong>';
      }
      if (align === 1) {
        cellHtml = '<span style="text-align:center">' + cellHtml + '</span>';
      } else if (align === 2) {
        cellHtml = '<span style="text-align:right">' + cellHtml + '</span>';
      }
      html += cellHtml;
      text += out.text;
    }
    html += '</p>';
    writer.html += html;
    if (StringUtils.trim(text).length > 0) {
      writer.text += text;
      writer.textBreak();
    }
  }

  /** 拆表格行：去掉首尾竖线、按未转义竖线切 */
  private static splitTableRow(line: string): string[] {
    let s: string = StringUtils.trim(line);
    if (s.startsWith('|')) {
      s = s.substring(1);
    }
    if (s.endsWith('|') && !s.endsWith('\\|')) {
      s = s.substring(0, s.length - 1);
    }
    const out: string[] = [];
    let buf: string = '';
    for (let i = 0; i < s.length; i++) {
      const c: string = s.charAt(i);
      if (c === '\\' && i + 1 < s.length && s.charAt(i + 1) === '|') {
        buf += '|';
        i++;
        continue;
      }
      if (c === '|') {
        out.push(StringUtils.trim(buf));
        buf = '';
        continue;
      }
      buf += c;
    }
    out.push(StringUtils.trim(buf));
    return out;
  }

  /** 对齐方式：0=默认 1=居中 2=右对齐 3=左对齐 */
  private static tableAligns(line: string): number[] {
    const cells: string[] = MarkdownParser.splitTableRow(line);
    const out: number[] = [];
    for (let i = 0; i < cells.length; i++) {
      const cell: string = cells[i];
      const left: boolean = cell.startsWith(':');
      const right: boolean = cell.endsWith(':');
      if (left && right) {
        out.push(1);
      } else if (right) {
        out.push(2);
      } else if (left) {
        out.push(3);
      } else {
        out.push(0);
      }
    }
    return out;
  }

  /** HTML 块：直通（危险标签留到 stripUnsafeHtml 统一处理），纯文本通道去标签 */
  private static emitHtmlBlock(lines: string[], from: number, writer: MdWriter): number {
    const raw: string[] = [];
    let i: number = from;
    while (i < lines.length) {
      const line: string = lines[i];
      if (i > from && StringUtils.trim(line).length === 0) {
        break;
      }
      raw.push(line);
      i++;
    }
    const block: string = StringUtils.trim(raw.join('\n'));
    if (block.length > 0) {
      writer.html += block;
      const plain: string = MarkdownParser.plainTextOfHtml(block);
      if (plain.length > 0) {
        writer.text += plain;
        writer.textBreak();
      }
    }
    return i;
  }

  // ────────────────────────── 行内渲染 ──────────────────────────

  /** 收集链接引用定义（`[id]: url`），供 `[text][id]` 使用 */
  private static collectLinkDefinitions(lines: string[]): Map<string, string> {
    const defs: Map<string, string> = new Map<string, string>();
    for (let i = 0; i < lines.length; i++) {
      const match: RegExpExecArray | null = LINK_DEFINITION.exec(lines[i]);
      if (match !== null) {
        let url: string = match[2];
        if (url.startsWith('<') && url.endsWith('>')) {
          url = url.substring(1, url.length - 1);
        }
        defs.set(match[1].toLowerCase(), url);
      }
    }
    return defs;
  }

  /**
   * 行内渲染：一次走查同时写 HTML 与纯文本。
   * 覆盖：转义、代码 span、图片、链接（行内/引用/简写）、自动链接、白名单行内 HTML、
   *      强/斜/删除线、HTML 实体、软换行（→ `<br/>`）、兜底文本。
   */
  static renderInline(src: string, defs: Map<string, string>, out: MdInlineOut, depth: number): void {
    if (src === null || src === undefined || src.length === 0) {
      return;
    }
    if (depth > INLINE_MAX_DEPTH) {
      out.html += MarkdownParser.escapeHtml(src);
      out.text += src;
      return;
    }
    const n: number = src.length;
    let i: number = 0;
    let buf: string = '';
    while (i < n) {
      const code: number = src.charCodeAt(i);
      // ① 反斜杠转义
      if (code === 92) {
        if (i + 1 < n && MarkdownParser.isAsciiPunct(src.charCodeAt(i + 1))) {
          buf += src.charAt(i + 1);
          i += 2;
          continue;
        }
        buf += '\\';
        i++;
        continue;
      }
      // ② 代码 span
      if (code === 96) {
        let run: number = 0;
        while (i + run < n && src.charCodeAt(i + run) === 96) {
          run++;
        }
        const marker: string = src.substring(i, i + run);
        const close: number = src.indexOf(marker, i + run);
        if (close >= 0) {
          let span: string = src.substring(i + run, close);
          if (span.length > 1 && span.startsWith(' ') && span.endsWith(' ')) {
            span = span.substring(1, span.length - 1);
          }
          span = span.replace(/\n/g, ' ');
          MarkdownParser.flushText(buf, out);
          buf = '';
          out.html += '<code>' + MarkdownParser.escapeHtml(span) + '</code>';
          out.text += span;
          i = close + run;
          continue;
        }
        buf += marker;
        i += run;
        continue;
      }
      // ③ 图片 `![alt](src)`
      if (code === 33 && i + 1 < n && src.charCodeAt(i + 1) === 91) {
        const parsed: MdLinkParse | null = MarkdownParser.parseLink(src, i + 1, defs, true);
        if (parsed !== null) {
          MarkdownParser.flushText(buf, out);
          buf = '';
          MarkdownParser.emitImage(parsed, out);
          i = parsed.endIndex;
          continue;
        }
      }
      // ④ 链接 `[text](url)` / `[text][id]` / `[text]`
      if (code === 91) {
        const parsed: MdLinkParse | null = MarkdownParser.parseLink(src, i, defs, false);
        if (parsed !== null) {
          MarkdownParser.flushText(buf, out);
          buf = '';
          MarkdownParser.emitLink(parsed, defs, out, depth);
          i = parsed.endIndex;
          continue;
        }
      }
      // ⑤ 自动链接 / 白名单行内 HTML
      if (code === 60) {
        const close: number = src.indexOf('>', i + 1);
        if (close > i) {
          const inner: string = src.substring(i + 1, close);
          if (MarkdownParser.isAutolink(inner)) {
            MarkdownParser.flushText(buf, out);
            buf = '';
            const href: string = inner.indexOf('@') >= 0 && inner.indexOf('://') < 0
              ? 'mailto:' + inner : inner;
            out.html += '<a href="' + MarkdownParser.escapeAttr(href) + '">'
              + MarkdownParser.escapeHtml(inner) + '</a>';
            out.text += inner;
            i = close + 1;
            continue;
          }
          const tagText: string = src.substring(i, close + 1);
          if (ALLOWED_INLINE_HTML.test(tagText)) {
            MarkdownParser.flushText(buf, out);
            buf = '';
            out.html += tagText;
            i = close + 1;
            continue;
          }
        }
        buf += '<';
        i++;
        continue;
      }
      // ⑥ 强调 / 删除线
      if (code === 42 || code === 95) {
        const ch: string = src.charAt(i);
        const doubleBefore: boolean = i + 1 < n && src.charCodeAt(i + 1) === code;
        // `_` 不做词中强调（与 CommonMark 的 intraword 规则一致）
        const prev: number = i > 0 ? src.charCodeAt(i - 1) : 32;
        const intrawordBlock: boolean = ch === '_' && MarkdownParser.isWordChar(prev);
        if (!intrawordBlock) {
          const marker: string = doubleBefore ? ch + ch : ch;
          const openAt: number = MarkdownParser.findClosingMarker(src, i + marker.length, marker);
          if (openAt > i + marker.length) {
            const inner: string = src.substring(i + marker.length, openAt);
            if (inner.length > 0 && StringUtils.trim(inner).length > 0) {
              MarkdownParser.flushText(buf, out);
              buf = '';
              const innerOut: MdInlineOut = new MdInlineOut();
              MarkdownParser.renderInline(inner, defs, innerOut, depth + 1);
              const tag: string = doubleBefore ? 'strong' : 'em';
              out.html += '<' + tag + '>' + innerOut.html + '</' + tag + '>';
              out.text += innerOut.text;
              i = openAt + marker.length;
              continue;
            }
          }
        }
        buf += src.charAt(i);
        i++;
        continue;
      }
      if (code === 126 && i + 1 < n && src.charCodeAt(i + 1) === 126) {
        const openAt: number = MarkdownParser.findClosingMarker(src, i + 2, '~~');
        if (openAt > i + 2) {
          const inner: string = src.substring(i + 2, openAt);
          MarkdownParser.flushText(buf, out);
          buf = '';
          const innerOut: MdInlineOut = new MdInlineOut();
          MarkdownParser.renderInline(inner, defs, innerOut, depth + 1);
          out.html += '<del>' + innerOut.html + '</del>';
          out.text += innerOut.text;
          i = openAt + 2;
          continue;
        }
      }
      // ⑦ HTML 实体
      if (code === 38) {
        const entity: string = MarkdownParser.matchEntity(src, i);
        if (entity.length > 0) {
          MarkdownParser.flushText(buf, out);
          buf = '';
          out.html += entity;
          out.text += StringUtils.decodeHtmlEntities(entity);
          i += entity.length;
          continue;
        }
        buf += '&';
        i++;
        continue;
      }
      // ⑧ 软换行：段内换行按可见换行发射（笔记类 md 普遍把单换行当换行用）
      if (code === 10) {
        MarkdownParser.flushText(buf, out);
        buf = '';
        out.html += '<br/>';
        out.text += '\n';
        i++;
        continue;
      }
      buf += src.charAt(i);
      i++;
    }
    MarkdownParser.flushText(buf, out);
  }

  /** 把累积的普通文本转义后写进两个通道 */
  private static flushText(buf: string, out: MdInlineOut): void {
    if (buf.length === 0) {
      return;
    }
    out.html += MarkdownParser.escapeHtml(buf);
    out.text += buf;
  }

  /** 链接/图片解析结果 */
  private static emitImage(link: MdLinkParse, out: MdInlineOut): void {
    const src: string = link.url;
    const alt: string = link.label;
    if (src.length === 0) {
      return;
    }
    let srcAttr: string = src;
    if (src.startsWith('data:') && src.length > MD_MAX_DATA_URI_KEEP) {
      srcAttr = src.substring(0, MD_MAX_DATA_URI_KEEP);
    }
    out.html += '<img src="' + MarkdownParser.escapeAttr(srcAttr) + '" alt="'
      + MarkdownParser.escapeAttr(alt) + '"/>';
    const label: string = alt.length > 0 ? alt : src;
    out.text += '[图片: ' + label + ']';
  }

  /** 链接：标签文字走行内渲染，URL 只进 href */
  private static emitLink(link: MdLinkParse, defs: Map<string, string>, out: MdInlineOut, depth: number): void {
    const innerOut: MdInlineOut = new MdInlineOut();
    MarkdownParser.renderInline(link.label, defs, innerOut, depth + 1);
    if (link.url.length === 0) {
      out.html += innerOut.html;
      out.text += innerOut.text;
      return;
    }
    out.html += '<a href="' + MarkdownParser.escapeAttr(link.url) + '">' + innerOut.html + '</a>';
    // 纯文本通道只留链接文字（URL 会污染正文阅读；需要 URL 时走 HTML 通道）
    out.text += innerOut.text;
  }

  /**
   * 解析 `[label](url "title")` / `[label][id]` / `[label]`（start 指向 `[`）。
   * isImage = true 时 start 指向 `!` 后一个字符（即 `[`）。
   */
  private static parseLink(
    src: string,
    start: number,
    defs: Map<string, string>,
    isImage: boolean
  ): MdLinkParse | null {
    const n: number = src.length;
    if (start >= n || src.charCodeAt(start) !== 91) {
      return null;
    }
    // 找配对的 `]`（允许内层嵌套方括号）
    let depth: number = 0;
    let i: number = start;
    let close: number = -1;
    while (i < n) {
      const c: number = src.charCodeAt(i);
      if (c === 92) {
        i += 2;
        continue;
      }
      if (c === 91) {
        depth++;
      } else if (c === 93) {
        depth--;
        if (depth === 0) {
          close = i;
          break;
        }
      }
      i++;
    }
    if (close < 0) {
      return null;
    }
    // 图片的 label 从 `![` 之后开始，`!` 由调用方跳过
    const label: string = src.substring(start + 1, close);
    const after: number = close + 1;
    if (after < n && src.charCodeAt(after) === 40) {
      // 行内形式 `(url "title")`
      let j: number = after + 1;
      let parenDepth: number = 1;
      let urlEnd: number = -1;
      while (j < n) {
        const c: number = src.charCodeAt(j);
        if (c === 92) {
          j += 2;
          continue;
        }
        if (c === 40) {
          parenDepth++;
        } else if (c === 41) {
          parenDepth--;
          if (parenDepth === 0) {
            urlEnd = j;
            break;
          }
        }
        j++;
      }
      if (urlEnd < 0) {
        return null;
      }
      let inner: string = StringUtils.trim(src.substring(after + 1, urlEnd));
      let url: string = inner;
      // 去掉 title（`url "t"` / `url 't'` / `url (t)`）
      const spaceAt: number = MarkdownParser.firstSpaceOutsideAngle(inner);
      if (spaceAt > 0) {
        url = inner.substring(0, spaceAt);
      }
      if (url.startsWith('<') && url.endsWith('>')) {
        url = url.substring(1, url.length - 1);
      }
      url = MarkdownParser.unescapeUrl(url);
      return new MdLinkParse(label, url, urlEnd + 1, isImage);
    }
    if (after < n && src.charCodeAt(after) === 91) {
      // 引用形式 `[label][id]` / `[label][]`
      const refClose: number = src.indexOf(']', after + 1);
      if (refClose > after) {
        let id: string = src.substring(after + 1, refClose);
        if (id.length === 0) {
          id = label;
        }
        const hit: string | undefined = defs.get(id.toLowerCase());
        const url: string = hit === undefined ? '' : hit;
        return new MdLinkParse(label, url, refClose + 1, isImage);
      }
    }
    // 简写形式 `[label]`
    const hit: string | undefined = defs.get(label.toLowerCase());
    if (hit !== undefined) {
      return new MdLinkParse(label, hit, after, isImage);
    }
    return null;
  }

  /** 第一个不在 `<...>` 里的空白（用来切掉行内链接的 title） */
  private static firstSpaceOutsideAngle(text: string): number {
    let inAngle: boolean = false;
    for (let i = 0; i < text.length; i++) {
      const c: string = text.charAt(i);
      if (c === '<') {
        inAngle = true;
      } else if (c === '>') {
        inAngle = false;
      } else if (!inAngle && (c === ' ' || c === '\t' || c === '\n')) {
        return i;
      }
    }
    return -1;
  }

  /** URL 里的反斜杠转义（`\)` → `)`） */
  private static unescapeUrl(url: string): string {
    let out: string = '';
    for (let i = 0; i < url.length; i++) {
      const c: string = url.charAt(i);
      if (c === '\\' && i + 1 < url.length) {
        out += url.charAt(i + 1);
        i++;
        continue;
      }
      out += c;
    }
    return out;
  }

  /** 找闭合强调标记（要求内部非空且首尾不是空白） */
  private static findClosingMarker(src: string, from: number, marker: string): number {
    let i: number = from;
    while (i < src.length) {
      const at: number = src.indexOf(marker, i);
      if (at < 0) {
        return -1;
      }
      const before: string = src.charAt(at - 1);
      const after: string = at + marker.length < src.length ? src.charAt(at + marker.length) : ' ';
      const innerOk: boolean = StringUtils.trim(src.substring(from, at)).length > 0;
      if (innerOk && before !== ' ' && before !== '\n' && after !== marker.charAt(0)) {
        return at;
      }
      i = at + marker.length;
    }
    return -1;
  }

  /** 匹配一个 HTML 实体（`&name;` / `&#123;` / `&#x1F600;`），返回原文或空串 */
  private static matchEntity(src: string, at: number): string {
    const semi: number = src.indexOf(';', at + 1);
    if (semi < 0 || semi - at > 12) {
      return '';
    }
    const body: string = src.substring(at + 1, semi);
    if (body.length === 0) {
      return '';
    }
    if (body.charAt(0) === '#') {
      const digits: string = body.substring(1);
      if (digits.length === 0) {
        return '';
      }
      const isHex: boolean = digits.charAt(0) === 'x' || digits.charAt(0) === 'X';
      const value: string = isHex ? digits.substring(1) : digits;
      if (!/^[0-9a-fA-F]+$/.test(value)) {
        return '';
      }
      return src.substring(at, semi + 1);
    }
    if (!/^[a-zA-Z][a-zA-Z0-9]*$/.test(body)) {
      return '';
    }
    return src.substring(at, semi + 1);
  }

  /** 是否自动链接内容（`http://x` / `mailto:x` / `a@b.c`） */
  private static isAutolink(inner: string): boolean {
    if (/^(?:https?|ftp|mailto):/i.test(inner)) {
      return true;
    }
    return /^[^\s@<>]+@[^\s@<>]+\.[a-zA-Z]{2,}$/.test(inner);
  }

  /** ASCII 标点（可被反斜杠转义的那批） */
  private static isAsciiPunct(code: number): boolean {
    if (code >= 33 && code <= 47) {
      return true;
    }
    if (code >= 58 && code <= 64) {
      return true;
    }
    if (code >= 91 && code <= 96) {
      return true;
    }
    return code >= 123 && code <= 126;
  }

  /** 单词字符（字母/数字/下划线，用于 `_` 的词中判定） */
  private static isWordChar(code: number): boolean {
    if ((code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122)) {
      return true;
    }
    return code === 95;
  }

  // ────────────────────────── 小工具 ──────────────────────────

  /** 行首缩进宽度（tab 记 4） */
  private static indentWidth(line: string): number {
    let width: number = 0;
    for (let i = 0; i < line.length; i++) {
      const c: string = line.charAt(i);
      if (c === ' ') {
        width++;
        continue;
      }
      if (c === '\t') {
        width += 4;
        continue;
      }
      break;
    }
    return width;
  }

  private static isBlankLine(line: string): boolean {
    return StringUtils.trim(line).length === 0;
  }

  /** ATX 标题层级；不是标题返回 0 */
  private static headingLevel(line: string): number {
    const match: RegExpExecArray | null = ATX_HEADING.exec(line);
    if (match === null) {
      return 0;
    }
    return match[1].length;
  }

  /** ATX 标题内容（去掉闭合 `#` 序列） */
  private static headingTitle(line: string): string {
    const match: RegExpExecArray | null = ATX_HEADING.exec(line);
    if (match === null) {
      return '';
    }
    const body: string = match[2] === undefined ? '' : match[2];
    return StringUtils.trim(body.replace(CLOSING_HASHES, ''));
  }

  /** HTML 文本转义 */
  static escapeHtml(text: string): string {
    if (text === null || text === undefined || text.length === 0) {
      return '';
    }
    let s: string = text.replace(/&/g, '&amp;');
    s = s.replace(/</g, '&lt;');
    s = s.replace(/>/g, '&gt;');
    return s;
  }

  /** HTML 属性值转义 */
  static escapeAttr(text: string): string {
    return MarkdownParser.escapeHtml(text).replace(/"/g, '&quot;');
  }

  /** 去掉危险容器/标签（MarkdownToHtml.stripUnsafeHtmlBlocks 的等价物） */
  static stripUnsafeHtml(html: string): string {
    if (html === null || html === undefined || html.length === 0) {
      return '';
    }
    let s: string = html.replace(UNSAFE_HTML_CONTAINER, '');
    s = s.replace(UNSAFE_HTML_UNCLOSED, '');
    s = s.replace(UNSAFE_HTML_TAG, '');
    return s;
  }

  /** 从 `<img src="..." alt="...">` 生成纯文本占位 */
  private static imagePlaceholderFromTag(tag: string): string {
    const srcMatch: RegExpExecArray | null = /src\s*=\s*"([^"]*)"/i.exec(tag);
    const altMatch: RegExpExecArray | null = /alt\s*=\s*"([^"]*)"/i.exec(tag);
    const src: string = srcMatch === null ? '' : srcMatch[1];
    const alt: string = altMatch === null ? '' : altMatch[1];
    const label: string = alt.length > 0 ? alt : src;
    if (label.length === 0) {
      return '';
    }
    return '[图片: ' + label + ']';
  }

  /** 换行单元字节数：UTF-16 是 2，其余按单字节 0A */
  private static breakUnit(charset: string): number {
    const upper: string = charset.toUpperCase();
    return upper.indexOf('UTF-16') === 0 ? 2 : 1;
  }

  /** 该位置是否是换行 */
  private static isBreakAt(data: Uint8Array, index: number, unit: number, charset: string): boolean {
    if (unit === 1) {
      return data[index] === 0x0A;
    }
    const upper: string = charset.toUpperCase();
    if (upper.endsWith('BE')) {
      return data[index] === 0x00 && data[index + 1] === 0x0A;
    }
    // UTF-16LE 以及未指明字节序的 UTF-16（BOM 已在解码侧处理）
    return data[index] === 0x0A && data[index + 1] === 0x00;
  }

  /** 读文件的一段字节（大文件只取当前章） */
  private static async readByteRange(filePath: string, start: number, end: number): Promise<Uint8Array> {
    const total: number = end - start;
    if (total <= 0) {
      return new Uint8Array(0);
    }
    const file: fs.File = await fs.open(filePath, fs.OpenMode.READ_ONLY);
    try {
      const out: Uint8Array = new Uint8Array(total);
      let pos: number = start;
      let offset: number = 0;
      while (pos < end) {
        const want: number = Math.min(MD_DEFAULT_CHUNK_SIZE, end - pos);
        const buffer: ArrayBuffer = new ArrayBuffer(want);
        const readOptions: ReadOptions = { offset: pos, length: want };
        const readLen: number = await fs.read(file.fd, buffer, readOptions);
        if (readLen <= 0) {
          break;
        }
        out.set(new Uint8Array(buffer, 0, readLen), offset);
        offset += readLen;
        pos += readLen;
      }
      return offset === total ? out : out.subarray(0, offset);
    } finally {
      try {
        await fs.close(file);
      } catch (e) {
        // 忽略
      }
    }
  }

  /** 参数归一化：手工拼的选项对象可能字段缺省/越界 */
  private static normalizeOptions(options: MarkdownParseOptions): MarkdownParseOptions {
    const base: MarkdownParseOptions = MarkdownParser.defaultOptions(
      options === null || options === undefined ? '' : options.bookUrl
    );
    if (options === null || options === undefined) {
      return base;
    }
    base.bookName = options.bookName === undefined || options.bookName === null ? '' : options.bookName;
    base.charset = options.charset === undefined || options.charset === null ? '' : options.charset;
    base.minHeadingLevel = MarkdownParser.clampLevel(options.minHeadingLevel, MD_DEFAULT_MIN_LEVEL);
    base.maxHeadingLevel = MarkdownParser.clampLevel(options.maxHeadingLevel, MD_DEFAULT_MAX_LEVEL);
    if (base.maxHeadingLevel < base.minHeadingLevel) {
      base.maxHeadingLevel = base.minHeadingLevel;
    }
    base.splitLongChapter = options.splitLongChapter !== false;
    base.maxChapterBytes = options.maxChapterBytes !== undefined && options.maxChapterBytes > 0
      ? options.maxChapterBytes : MD_DEFAULT_MAX_CHAPTER_BYTES;
    base.chunkSize = options.chunkSize !== undefined && options.chunkSize > 0
      ? options.chunkSize : MD_DEFAULT_CHUNK_SIZE;
    base.sampleBytes = options.sampleBytes !== undefined && options.sampleBytes > 0
      ? options.sampleBytes : MD_DEFAULT_SAMPLE_BYTES;
    base.renderContents = options.renderContents !== false;
    base.maxContentChars = options.maxContentChars !== undefined && options.maxContentChars > 0
      ? options.maxContentChars : MD_DEFAULT_MAX_CONTENT_CHARS;
    return base;
  }

  private static clampLevel(value: number, fallback: number): number {
    if (value === undefined || value === null || Number.isNaN(value)) {
      return fallback;
    }
    const v: number = Math.trunc(value);
    if (v < 1) {
      return 1;
    }
    if (v > 6) {
      return 6;
    }
    return v;
  }
}

/* ═══════════ 行内解析的中间结果 ═══════════ */

/** 一个链接/图片的解析结果（内部用） */
class MdLinkParse {
  label: string = '';
  url: string = '';
  endIndex: number = 0;
  isImage: boolean = false;

  constructor(label: string, url: string, endIndex: number, isImage: boolean) {
    this.label = label;
    this.url = url;
    this.endIndex = endIndex;
    this.isImage = isImage;
  }
}
