/**
 * 迁移自 legado: app/src/main/java/io/legado/app/model/localBook/EpubFile.kt（17545 B）
 *
 * 与 Kotlin 侧的差异（都是「平台能力换实现」或「按本项目要求收窄」，不是功能省略）：
 *
 *   · ZIP 解压：epublib（me.ag2s.epublib）+ AndroidZipFile + ParcelFileDescriptor
 *     → 鸿蒙原生 @ohos.zlib（`zlib.decompressFile`）。该声明只有**整包解压**、没有按条目读取的接口，
 *     所以链路是「解压到调用方给的沙箱目录 → 全部按普通文件读 → 可选清理」。
 *     代价是解压期间占用磁盘，换来的是零三方依赖；`cleanupExtractDir` 控制解析完是否删临时目录。
 *     另：声明里 inFile「后缀必须是 .zip」，epub 是 .epub，故失败时会复制成 `.zip` 再试一次
 *     （见 extractArchive 的注释，真机上这一步是必需的而不是保险）。
 *     Kotlin 侧用 fileDescriptor 懒读，本文件不做懒读（解析完就删，没有必要懒）。
 *
 *   · 解析器：Jsoup → rule/html/HtmlParser + HtmlNode（本项目自研的 jsoup 等价物）。
 *     `META-INF/container.xml` / `content.opf` / `toc.ncx` 走 `HtmlParser.parseXml`（XML 模式，
 *     标签大小写敏感、只有 `/>` 才自闭合）；正文 XHTML 走 `HtmlParser.parse`（HTML 容错模式），
 *     与 Kotlin 的 `Jsoup.parse` 一致 —— epub 里的 XHTML 经常有未闭合标签，XML 模式会解析成空文档。
 *     ⚠️ 这是本文件**唯一**的 rule 层依赖，且只用到「HTML/XML 解析」这一层纯工具能力，
 *     不碰书源规则、不碰 JS 引擎；解析器本身不反向依赖 book/，无循环 import。
 *
 *   · 正文输出：Kotlin 返回 HTML（再交给 LocalBookSemanticHtml.plainText 转换）；
 *     本文件直接产出**纯文本**：按 `<p>` / `<br>` / `<div>` / `<h1..h6>` / `<li>` / `<tr>` 等
 *     块级标签切段，一段一行。`<rt>` / `<rp>`（注音）、`<script>` / `<style>` / `<nav>`
 *     （导航页）等一律丢弃，避免把拼音和目录串进正文。
 *
 *   · 图片暂不抽取（本任务明确排除）：正文里的 `<img>` / `<image>` 直接忽略，既不解析 src
 *     也不落盘。图片管线（href → 解压目录 → 读字节喂给阅读器）留给后续实现；
 *     为此 `EpubChapter.archivePath` 保留了该章 XHTML 在压缩包内的相对路径，
 *     后续按「章 XHTML 所在目录 + img 的 src」就能定位图片，不用把书重解一遍。
 *     同理，只有图片的封面页会被解析成「空正文 + 目录标题」，不会报错。
 *
 *   · 目录：Kotlin 用 epublib 的 TOCReference 树（带卷层级）；本文件自己解析
 *     `toc.ncx`（EPUB2）与 `nav.xhtml`（EPUB3），保留 level 层级，但**章节仍按 spine
 *     一项一章产出** —— spine 才是「整本书的阅读顺序」，TOC 可能漏项，也可能把同一个 XHTML
 *     用不同锚点指向多次（那种书 TOC 条目数 ≠ 章节数）。TOC 在这里只负责提供
 *     章节标题 / 层级 / fragmentId。
 *
 *   · 封面：Kotlin 解码 Bitmap 再压成 JPEG 写进 books.coverUrl；本文件不碰 Bitmap，
 *     只把封面图片**原样复制**到独立目录（默认 `<workDir>/epub-cover/cover.<ext>`）并返回路径。
 *     必须另存：解压目录默认会被删掉，把 coverUrl 指向它就成了死链接。
 *
 *   · 封面定位顺序（上游 epublib 内部顺序，这里显式化并加了兜底）：
 *     metadata 的 `<meta name="cover" content="id"/>` → manifest 里 properties 含 `cover-image`
 *     的 item → id 形如 cover / cover-image 的图片 → href 含 `cover` 的图片
 *     → 「封面页 XHTML 里的第一张图」兜底。
 *
 *   · 不碰 DB、不读设置：`Book` / `BookChapter` 只在最后的转换助手里出现，
 *     数据层要不要入库、要不要覆盖已有字段由 Repository 决定。
 *
 *   · 新增（上游没有，本项目要求）：warnings 诊断、纯文本分段、EpubParseResult →
 *     BookChapter[] / Book 的转换助手（`toBookChapters` / `applyToBook`）。
 *
 * 链路总览：
 *   1. zlib 解压整包 → 临时目录
 *   2. `META-INF/container.xml` → rootfile（通常是 `OEBPS/content.opf`）
 *   3. `content.opf` → metadata（title/creator/language/description/cover）+ manifest（id→href+media-type）
 *      + spine（阅读顺序）
 *   4. `toc.ncx` → `nav.xhtml` → 目录条目（标题 / href / fragmentId / 层级）
 *   5. 按 spine 逐项读 XHTML → HtmlParser.parse → body → 纯文本 + 章节标题
 *   6. 封面图片复制到独立目录
 *   7. 清理解压目录（可选）
 */
import { zlib } from '@kit.BasicServicesKit';
import { Book } from '../core/Book';
import { BookChapter } from '../core/BookChapter';
import { Codec } from '../utils/Codec';
import { FileUtils, BY_NAME_ASC } from '../utils/FileUtils';
import { StringUtils } from '../utils/StringUtils';
import { HtmlParser } from '../rule/html/HtmlParser';
import { HtmlNode, HtmlNodeType } from '../rule/html/HtmlNode';

/* ═══════════ 常量 ═══════════ */

/** 目录清单文件（EPUB OCF 规范固定路径，大小写敏感） */
export const EPUB_CONTAINER_PATH: string = 'META-INF/container.xml';

/** 无 rootfile 时的兜底：直接在解压目录里找这个后缀的包文件 */
export const EPUB_OPF_SUFFIX: string = 'opf';

/** OPF 的 media-type（container.xml 的 rootfile 用它标识，扫包时也用它挑） */
export const EPUB_OPF_MEDIA_TYPE: string = 'application/oebps-package+xml';

/** NCX 的 media-type（`<spine toc="...">` 指向的 id 缺失时用它找） */
export const EPUB_NCX_MEDIA_TYPE: string = 'application/x-dtbncx+xml';

/** 解压目录名（拼在 workDir 下） */
export const EPUB_EXTRACT_DIR_NAME: string = 'epub-extract';

/** 封面输出目录名（拼在 workDir 下）——必须独立于解压目录，否则会被清理掉 */
export const EPUB_COVER_DIR_NAME: string = 'epub-cover';

/** 封面文件名主干（后缀跟着原图走） */
export const EPUB_COVER_FILE_BASE: string = 'cover';

/** 正文图片输出目录名（与解压目录分开，解析完仍有效） */
export const EPUB_IMAGE_DIR_NAME: string = 'epub-images';

/** 首个 spine 项没有标题时的默认名（Kotlin 里也是硬编码「封面」） */
export const EPUB_COVER_TITLE: string = '封面';

/** 章节标题最大长度（超长截断，防止把整段正文当成标题塞进目录） */
export const EPUB_MAX_TITLE_LENGTH: number = 120;

/** 一次解析最多收集多少条告警（其余折叠掉，避免脏书刷出上千条） */
export const EPUB_MAX_WARNINGS: number = 30;

/** 单章纯文本最大字符数（0 = 不限制）。畸形书把整本塞进一个 XHTML 时用来兜底 */
export const EPUB_MAX_CHAPTER_CHARS: number = 2000000;

/** 节点树遍历深度上限（畸形 / 深层嵌套的 XHTML 会打爆递归栈） */
export const EPUB_MAX_NODE_DEPTH: number = 256;

/** XML 元素搜索深度上限（比正文浅，元数据不会有深嵌套） */
export const EPUB_MAX_SEARCH_DEPTH: number = 64;

/** 找封面页 XHTML 时最多试几个候选（每个都要读文件 + 解析，不能无限试） */
export const EPUB_MAX_COVER_PAGES: number = 3;

/** 兜底扫 OPF 的最大目录深度（正常 epub 是 0~1 层，超过 3 层基本不是书） */
export const EPUB_MAX_OPF_SCAN_DEPTH: number = 3;

/** 纯文本分段：这些标签前后各断一行 */
const TEXT_BLOCK_TAGS: Set<string> = new Set<string>([
  'p', 'div', 'section', 'article', 'header', 'footer', 'aside', 'main', 'nav',
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'hgroup', 'blockquote', 'pre', 'address',
  'ul', 'ol', 'dl', 'dt', 'dd', 'li', 'table', 'thead', 'tbody', 'tfoot', 'tr',
  'td', 'th', 'caption', 'figure', 'figcaption', 'hr', 'center', 'fieldset', 'form'
]);

/**
 * 纯文本抽取时**整棵子树丢弃**的标签：
 *   script/style —— 代码与样式，不是正文
 *   title/head/meta/link —— 元信息，legado 也明确把 title 从正文里去掉
 *   nav —— 导航页（目录、分页按钮），epub 里常混在 spine 里
 *   rt/rp —— 注音与注音括号，中文书里是拼音/假名，串进正文会读不通
 *   img/image/svg/canvas/video/audio/object/iframe —— 图片/媒体，本任务不抽取
 */
const TEXT_SKIP_TAGS: Set<string> = new Set<string>([
  'script', 'style', 'head', 'title', 'meta', 'link', 'nav', 'rt', 'rp',
  'img', 'image', 'svg', 'canvas', 'video', 'audio', 'object', 'iframe',
  'input', 'button', 'select', 'textarea', 'template', 'noscript'
]);

/** XML 声明里的 encoding（`<?xml version="1.0" encoding="GBK"?>`） */
const XML_ENCODING_RE: RegExp = /encoding\s*=\s*["']([a-zA-Z0-9_\-]+)["']/i;

/** 行内空白（不含全角空格 U+3000 —— 那是中文书的段落缩进，必须保留） */
const INLINE_SPACE_RE: RegExp = /[ \t\f\v\u00a0]+/g;

/** MIME 判定：image/* */
const IMAGE_MEDIA_PREFIX: string = 'image/';

/* ═══════════ 选项 / 结果 ═══════════ */

/**
 * 解析参数。字段全可选，用 `EpubParser.defaultOptions(workDir)` 取默认值再改需要的那几项。
 */
export interface EpubParseOptions {
  /** 解压目录（默认 `<workDir>/epub-extract`）。必须可写，且会被清空重建 */
  extractDir?: string;
  /** 封面输出目录（默认 `<workDir>/epub-cover`）。与解压目录分开，解析完仍然有效。建议每本书一个目录 */
  coverDir?: string;
  /** 解析完是否删掉解压目录（默认 true）。要自己取图片/字体时传 false */
  cleanupExtractDir?: boolean;
  /** 是否抽出封面文件（默认 true） */
  extractCover?: boolean;
  /** 正文图片输出目录（默认 `<workDir>/epub-images`）。与解压目录分开，解析完仍有效 */
  imageDir?: string;
  /** 是否抽取正文里的图片到 imageDir（默认 true）。图片路径写进 EpubChapter.imagePaths */
  extractImages?: boolean;
}

/** 章节。正文是纯文本，一段一行。 */
export class EpubChapter {
  /** 章节序号（从 0 起，按 spine 阅读顺序重排过） */
  index: number = 0;
  /** 章节标题（优先取目录里的标题，其次 h1/h2，再次 `<title>`，最后退回文件名） */
  title: string = '';
  /** 资源 href，相对 **OPF 所在目录**（与 legado 的 `chapter.url` 同口径，如 `text/ch1.xhtml`）。
   *  已百分号解码（`my%20chapter.xhtml` → `my chapter.xhtml`），与解压出来的文件名一致 */
  href: string = '';
  /** 纯文本正文（按块级标签分段，一段一行；不含 HTML 标签） */
  text: string = '';
  /** 资源相对**压缩包根目录**的规范路径（如 `OEBPS/text/ch1.xhtml`），定位图片/资源用 */
  archivePath: string = '';
  /** 目录里该章的锚点 id（没有为空串） */
  fragmentId: string = '';
  /** 目录层级，0 为顶层（该章不在目录里也是 0） */
  level: number = 0;
  /** 正文图片抽取后的绝对路径（按文档出现顺序）。imageDir 未配置或没图时为空数组 */
  imagePaths: string[] = [];
  /** 脚注/尾注文字（按出现顺序），正文引用处用 [n] 标注；无脚注时为空数组 */
  notes: string[] = [];
}

/** 解析结果。章节列表与元数据都可直接交给 Repository 入库。 */
export class EpubParseResult {
  /** 书名（`dc:title`） */
  title: string = '';
  /** 作者（`dc:creator`，多个只取第一个 —— 与 Kotlin 侧 `metadata.authors[0]` 一致） */
  author: string = '';
  /** 语言（`dc:language`） */
  language: string = '';
  /** 封面图片的绝对路径；没抽到封面为空串。文件已复制出解压目录，可长期使用 */
  coverPath: string = '';
  /** 章节列表（按 spine 阅读顺序） */
  chapters: EpubChapter[] = [];
  /** 目录标题（toc.ncx / nav.xhtml 里的全部条目，按文档顺序展平；没有目录时退回章节标题） */
  tocTitles: string[] = [];
  /** 简介（`dc:description` 的纯文本），可用于回填 `book.intro` */
  description: string = '';
  /** 实际使用的 OPF 相对路径（`OEBPS/content.opf`），排障用 */
  opfPath: string = '';
  /** 解压目录（`cleanupExtractDir=false` 时目录仍在，调用方用完自己删） */
  tempDir: string = '';
  /** 告警：解压失败、缺 container.xml、spine 为空、封面缺失等 */
  warnings: string[] = [];
}

/** href 拆分结果（`text/ch1.xhtml#p3` → path + fragmentId） */
export class EpubHrefParts {
  /** 去掉 fragment / query 并经百分号解码的路径 */
  path: string = '';
  /** `#` 之后的部分（没有为空串） */
  fragmentId: string = '';
}

/** 目录条目（toc.ncx 的 navPoint 或 nav.xhtml 的 li） */
export class EpubTocEntry {
  /** 目录标题 */
  title: string = '';
  /** 资源相对**压缩包根目录**的规范路径（已按 NCX/nav 自身位置解析成绝对，可直接比对 spine 项） */
  archivePath: string = '';
  /** 锚点 id（没有为空串） */
  fragmentId: string = '';
  /** 层级，0 为顶层 */
  level: number = 0;
}

/** manifest 里的一项 */
export class EpubManifestItem {
  /** `<item id="...">` 的 id（spine 的 idref 与 metadata 的 cover 都按它查） */
  id: string = '';
  /** href，相对 OPF 目录（已去 fragment/query，已百分号解码） */
  href: string = '';
  /** 相对压缩包根目录的规范路径（查表、定位文件都用它） */
  archivePath: string = '';
  /** media-type，如 `application/xhtml+xml` / `image/jpeg` */
  mediaType: string = '';
  /** EPUB3 的 properties（`nav` / `cover-image` / `scripted` …），空串表示没有 */
  properties: string = '';

  /** 是否图片 */
  isImage(): boolean {
    if (this.mediaType.toLowerCase().startsWith(IMAGE_MEDIA_PREFIX)) {
      return true;
    }
    // media-type 缺失的脏书：退回看后缀
    const ext: string = FileUtils.getExtension(this.href).toLowerCase();
    return ext === 'jpg' || ext === 'jpeg' || ext === 'png' || ext === 'gif'
      || ext === 'webp' || ext === 'bmp' || ext === 'svg';
  }

  /** 是否可当正文解析的文档（xhtml / html，以及极少数把正文写成 text/xml 的书） */
  isHtml(): boolean {
    const type: string = this.mediaType.toLowerCase();
    if (type.length > 0) {
      // NCX / OPF 也是 xml，但它们不是正文
      if (type === EPUB_NCX_MEDIA_TYPE || type === EPUB_OPF_MEDIA_TYPE) {
        return false;
      }
      return type.indexOf('xhtml') >= 0 || type.indexOf('html') >= 0
        || type === 'text/xml' || type === 'application/xml';
    }
    // media-type 缺失的脏书：退回看后缀
    const ext: string = FileUtils.getExtension(this.href).toLowerCase();
    return ext === 'xhtml' || ext === 'html' || ext === 'htm';
  }

  /** properties 里是否含某个标记（空格分隔的列表，大小写不敏感） */
  hasProperty(name: string): boolean {
    if (this.properties.length === 0 || name.length === 0) {
      return false;
    }
    const wanted: string = name.toLowerCase();
    for (const token of this.properties.toLowerCase().split(/\s+/)) {
      if (token === wanted) {
        return true;
      }
    }
    return false;
  }
}

/** 解析出来的 OPF 包（内部结构，也 export 出来便于单测 / 排障） */
export class EpubPackage {
  title: string = '';
  author: string = '';
  language: string = '';
  description: string = '';
  /** metadata 的 `<meta name="cover" content="...">` 指向的 manifest id */
  coverId: string = '';
  /** OPF 相对压缩包根目录的路径 */
  opfPath: string = '';
  /** OPF 所在目录（相对压缩包根，根目录为空串） */
  opfDir: string = '';
  /** spine 的 `toc` 属性指向的 NCX id */
  ncxId: string = '';
  /** manifest 里 properties 含 `nav` 的 EPUB3 导航文档路径（相对压缩包根） */
  navPath: string = '';
  /** id → manifest 项 */
  manifest: Map<string, EpubManifestItem> = new Map<string, EpubManifestItem>();
  /** 压缩包内相对路径（小写）→ manifest 项，按 href 反查用 */
  byArchivePath: Map<string, EpubManifestItem> = new Map<string, EpubManifestItem>();
  /** spine 解析出来的阅读顺序（已剔除 idref 悬空 / linear="no" / 非文档项） */
  spineItems: EpubManifestItem[] = [];
}

/* ═══════════ EpubParser ═══════════ */

/**
 * EPUB 本地书解析器。全部静态方法、无状态：
 *   输入 = epub 文件路径 + 可写的工作目录  →  输出 = 元数据 + 章节纯文本（不碰 DB）。
 */
export class EpubParser {
  // ────────────────────────── 参数 ──────────────────────────

  /** 默认参数（callers 拿它改需要的那几项即可） */
  static defaultOptions(workDir: string): EpubParseOptions {
    const base: string = workDir === null || workDir === undefined ? '' : workDir;
    const options: EpubParseOptions = {
      extractDir: FileUtils.getPath(base, [EPUB_EXTRACT_DIR_NAME]),
      coverDir: FileUtils.getPath(base, [EPUB_COVER_DIR_NAME]),
      cleanupExtractDir: true,
      extractCover: true,
      imageDir: FileUtils.getPath(base, [EPUB_IMAGE_DIR_NAME]),
      extractImages: true
    };
    return options;
  }

  // ────────────────────────── 对外入口 ──────────────────────────

  /**
   * 解析一个 epub 文件。
   *
   * 失败不抛：文件不存在 / 不是合法 ZIP / 缺 container.xml / 缺 OPF → 返回空 chapters + warnings，
   * 调用方看 `warnings` 就能把「为什么导入不出章节」原样展示给用户。
   *
   * @param filePath epub 文件路径（沙箱内路径；content:// 之类请调用方先复制到沙箱）
   * @param workDir  可写的工作目录（解压目录与封面目录都建在它下面）
   * @param options  参数，null 表示全用默认值
   */
  static async parse(filePath: string, workDir: string, options: EpubParseOptions | null = null): Promise<EpubParseResult> {
    const opts: EpubParseOptions = EpubParser.normalizeOptions(workDir, options);
    const result: EpubParseResult = new EpubParseResult();
    const extractDir: string = opts.extractDir === undefined ? '' : opts.extractDir;
    if (extractDir.length === 0) {
      result.warnings.push('没有可用的解压目录（workDir 为空？）');
      return result;
    }
    result.tempDir = extractDir;

    // 1) 源文件检查
    const srcPath: string = StringUtils.trim(filePath);
    if (srcPath.length === 0) {
      result.warnings.push('epub 文件路径为空');
      return result;
    }
    const size: number = await FileUtils.getLength(srcPath);
    if (size <= 0) {
      result.warnings.push('文件为空或不存在：' + srcPath);
      return result;
    }

    // 2) 解压（先清空目录，zlib 遇到非空目录会失败）
    await FileUtils.deletePath(extractDir, true);
    const made: boolean = await FileUtils.makeDirs(extractDir);
    if (!made) {
      result.warnings.push('解压目录创建失败（检查权限）：' + extractDir);
      return result;
    }
    const extracted: boolean = await EpubParser.extractArchive(srcPath, extractDir, result.warnings);
    if (!extracted) {
      await EpubParser.cleanup(opts);
      return result;
    }

    // 3) container.xml → OPF
    const opfPath: string = await EpubParser.locateOpf(extractDir, result.warnings);
    if (opfPath.length === 0) {
      EpubParser.warn(result.warnings, '没有找到 OPF 包文件（container.xml 缺失且目录里也没有 .opf）');
      await EpubParser.cleanup(opts);
      return result;
    }
    result.opfPath = opfPath;

    // 4) OPF → metadata + manifest + spine
    const pkg: EpubPackage | null = await EpubParser.parsePackage(extractDir, opfPath, result.warnings);
    if (pkg === null) {
      await EpubParser.cleanup(opts);
      return result;
    }
    result.title = pkg.title;
    result.author = pkg.author;
    result.language = pkg.language;
    result.description = pkg.description;

    // 5) 目录（ncx 优先，退回 nav.xhtml）
    const toc: EpubTocEntry[] = await EpubParser.readToc(pkg, extractDir, result.warnings);
    for (let i = 0; i < toc.length; i++) {
      result.tocTitles.push(toc[i].title);
    }

    // 6) spine 逐章解析
    await EpubParser.readSpineChapters(pkg, toc, extractDir, result, opts);

    // 目录一条都没解析出来（或全书没章节）时，用章节标题兜底，保证 tocTitles 不空
    if (result.tocTitles.length === 0) {
      for (let i = 0; i < result.chapters.length; i++) {
        result.tocTitles.push(result.chapters[i].title);
      }
    }

    // 7) 封面（必须在清理解压目录之前复制出去）
    if (opts.extractCover === false) {
      result.coverPath = '';
    } else {
      await EpubParser.extractCover(pkg, opts, extractDir, result.warnings, result);
    }

    // 8) 清理
    await EpubParser.cleanup(opts);
    return result;
  }

  // ────────────────────────── 解压 ──────────────────────────

  /**
   * 用鸿蒙原生 zlib 整包解压。
   *
   * `keepTopLevelFolder: false` 是**显式**写出来的（默认就是 false）：解压结果要按
   * `META-INF/container.xml` 这种「相对压缩包根」的路径去拼，多套一层源目录会让所有路径都错位。
   *
   * ⚠️ 真机坑：`@ohos.zlib` 的声明里写着 inFile「文件后缀必须是 .zip」，epub 的正式后缀是 .epub，
   * 有些版本会直接回 900001（input source file is invalid）。所以第一次失败、且路径不是 .zip 时，
   * 把同一份字节复制成 `<解压目录>.zip` 再试一次，成功与否都把这个临时 zip 删掉。
   */
  static async extractArchive(epubPath: string, destDir: string, warnings: string[]): Promise<boolean> {
    const zipOptions: zlib.Options = { keepTopLevelFolder: false };
    let firstError: string = '';
    try {
      await zlib.decompressFile(epubPath, destDir, zipOptions);
      return true;
    } catch (e) {
      firstError = (e as Error).message;
    }
    if (epubPath.toLowerCase().endsWith('.zip')) {
      warnings.push('解压 epub 失败（文件是 .zip 后缀也不成功，可能已损坏或含加密条目）：' + firstError);
      return false;
    }
    // 换个后缀重试：zlib 只认 .zip
    const zipCopy: string = destDir + '.zip';
    const copied: boolean = await FileUtils.copy(epubPath, zipCopy);
    if (!copied) {
      warnings.push('解压 epub 失败（不是 ZIP，或含加密/不支持的条目）：' + firstError);
      return false;
    }
    let secondError: string = '';
    let ok: boolean = false;
    try {
      // 上一次失败可能留下半个目录，重试前清干净
      await FileUtils.deletePath(destDir, true);
      await FileUtils.makeDirs(destDir);
      await zlib.decompressFile(zipCopy, destDir, zipOptions);
      ok = true;
    } catch (e) {
      secondError = (e as Error).message;
    }
    await FileUtils.deletePath(zipCopy, true);
    if (!ok) {
      warnings.push('解压 epub 失败：' + firstError + ' / 复制成 .zip 重试也失败：' + secondError);
    }
    return ok;
  }

  // ────────────────────────── container.xml → OPF ──────────────────────────

  /**
   * 找到 OPF 包文件，返回它**相对压缩包根**的规范路径（如 `OEBPS/content.opf`）。
   *
   * 顺序：`META-INF/container.xml` 的 rootfile 的 full-path → container.xml 里任意带 `.opf`
   * 的 full-path → 在解压目录里按深度扫 `.opf`（极少数书根本没有 container.xml）。
   */
  static async locateOpf(extractDir: string, warnings: string[]): Promise<string> {
    const containerPath: string = FileUtils.getPath(extractDir, EPUB_CONTAINER_PATH.split('/'));
    const containerText: string = await EpubParser.readMarkup(containerPath);
    if (containerText.length === 0) {
      warnings.push('缺少或读不到 ' + EPUB_CONTAINER_PATH + '，改为在解压目录里扫 OPF');
    } else {
      const doc: HtmlNode = HtmlParser.parseXml(containerText, '');
      const rootFiles: HtmlNode[] = EpubParser.findByLocalName(doc, 'rootfile');
      for (let i = 0; i < rootFiles.length; i++) {
        const fullPath: string = EpubParser.normalizeArchivePath(EpubParser.attrOf(rootFiles[i], 'full-path'));
        if (fullPath.length > 0) {
          const abs: string = EpubParser.absIn(extractDir, fullPath);
          if (await FileUtils.isFile(abs)) {
            return fullPath;
          }
          warnings.push('container.xml 指向的 ' + fullPath + ' 不存在');
        }
      }
    }
    // 兜底：扫目录
    const scanned: string = await EpubParser.scanForOpf(extractDir, '', 0);
    if (scanned.length > 0) {
      warnings.push('用扫描结果当 OPF：' + scanned);
    }
    return scanned;
  }

  /** 递归扫 `.opf`，返回相对压缩包根的第一个命中（深度上限 EPUB_MAX_OPF_SCAN_DEPTH） */
  private static async scanForOpf(root: string, relDir: string, depth: number): Promise<string> {
    if (depth > EPUB_MAX_OPF_SCAN_DEPTH) {
      return '';
    }
    const dir: string = relDir.length === 0 ? root : EpubParser.absIn(root, relDir);
    const files: string[] = await FileUtils.listFiles(dir, [EPUB_OPF_SUFFIX], BY_NAME_ASC);
    if (files.length > 0) {
      const name: string = FileUtils.getName(files[0]);
      return relDir.length === 0 ? name : relDir + '/' + name;
    }
    const subDirs: string[] = await FileUtils.listDirs(dir, null, BY_NAME_ASC);
    for (let i = 0; i < subDirs.length; i++) {
      const subName: string = FileUtils.getName(subDirs[i]);
      // 跳过绝不会放 OPF 的目录，省掉整棵 OEBPS/images 之类的遍历
      if (subName.length === 0 || subName === EPUB_EXTRACT_DIR_NAME) {
        continue;
      }
      const subRel: string = relDir.length === 0 ? subName : relDir + '/' + subName;
      const hit: string = await EpubParser.scanForOpf(root, subRel, depth + 1);
      if (hit.length > 0) {
        return hit;
      }
    }
    return '';
  }

  // ────────────────────────── OPF → 元数据 + manifest + spine ──────────────────────────

  /**
   * 解析 OPF 包文件。读不到 / 没有 manifest 返回 null。
   */
  static async parsePackage(extractDir: string, opfPath: string, warnings: string[]): Promise<EpubPackage | null> {
    const pkg: EpubPackage = new EpubPackage();
    pkg.opfPath = opfPath;
    pkg.opfDir = EpubParser.dirOfArchivePath(opfPath);
    const text: string = await EpubParser.readMarkup(EpubParser.absIn(extractDir, opfPath));
    if (text.length === 0) {
      warnings.push('OPF 读不到内容：' + opfPath);
      return null;
    }
    const doc: HtmlNode = HtmlParser.parseXml(text, '');

    // ── metadata：dc:title / dc:creator / dc:language / dc:description，外加 name="cover" ──
    pkg.title = EpubParser.textOfFirst(doc, 'title');
    pkg.author = EpubParser.firstAuthor(doc);
    pkg.language = EpubParser.textOfFirst(doc, 'language');
    pkg.description = EpubParser.plainDescription(EpubParser.textOfFirst(doc, 'description'));

    const metaNodes: HtmlNode[] = EpubParser.findByLocalName(doc, 'meta');
    for (let i = 0; i < metaNodes.length; i++) {
      const name: string = EpubParser.attrOf(metaNodes[i], 'name').toLowerCase();
      if (name === 'cover') {
        const content: string = StringUtils.trim(EpubParser.attrOf(metaNodes[i], 'content'));
        if (content.length > 0) {
          pkg.coverId = content;
          break;
        }
      }
    }

    // ── manifest：id → href / media-type / properties ──
    const manifestNodes: HtmlNode[] = EpubParser.findByLocalName(doc, 'manifest');
    const manifestRoot: HtmlNode = manifestNodes.length > 0 ? manifestNodes[0] : doc;
    const itemNodes: HtmlNode[] = EpubParser.findByLocalName(manifestRoot, 'item');
    for (let i = 0; i < itemNodes.length; i++) {
      const node: HtmlNode = itemNodes[i];
      const id: string = StringUtils.trim(EpubParser.attrOf(node, 'id'));
      const hrefRaw: string = EpubParser.attrOf(node, 'href');
      const parts: EpubHrefParts = EpubParser.splitHref(hrefRaw);
      if (parts.path.length === 0) {
        continue;
      }
      const item: EpubManifestItem = new EpubManifestItem();
      item.id = id;
      item.href = parts.path;
      item.archivePath = EpubParser.joinArchivePath(pkg.opfDir, parts.path);
      item.mediaType = StringUtils.trim(EpubParser.attrOf(node, 'media-type'));
      item.properties = StringUtils.trim(EpubParser.attrOf(node, 'properties'));
      if (id.length > 0) {
        pkg.manifest.set(id, item);
      }
      // 同一路径可能在 manifest 里出现多次（脏书），保留第一项即可
      const key: string = item.archivePath.toLowerCase();
      if (!pkg.byArchivePath.has(key)) {
        pkg.byArchivePath.set(key, item);
      }
      if (item.hasProperty('nav')) {
        pkg.navPath = item.archivePath;
      }
    }
    if (pkg.manifest.size === 0) {
      warnings.push('OPF 里没有可用的 manifest 项：' + opfPath);
      return null;
    }

    // ── spine：阅读顺序 ──
    const spineNodes: HtmlNode[] = EpubParser.findByLocalName(doc, 'spine');
    if (spineNodes.length === 0) {
      warnings.push('OPF 里没有 spine，按 manifest 里的 XHTML 顺序兜底');
      EpubParser.spineFromManifest(pkg);
      return pkg;
    }
    const spineNode: HtmlNode = spineNodes[0];
    pkg.ncxId = StringUtils.trim(EpubParser.attrOf(spineNode, 'toc'));
    const itemRefs: HtmlNode[] = EpubParser.findByLocalName(spineNode, 'itemref');
    let dangling: number = 0;
    for (let i = 0; i < itemRefs.length; i++) {
      const idref: string = StringUtils.trim(EpubParser.attrOf(itemRefs[i], 'idref'));
      const linear: string = StringUtils.trim(EpubParser.attrOf(itemRefs[i], 'linear')).toLowerCase();
      if (linear === 'no') {
        // 脚注 / 目录 / 弹窗页：不是阅读顺序的一部分（Kotlin 的 epublib 也按 linear 处理）
        continue;
      }
      const item: EpubManifestItem | undefined = pkg.manifest.get(idref);
      if (item === undefined) {
        dangling++;
        continue;
      }
      if (!item.isHtml()) {
        continue;
      }
      pkg.spineItems.push(item);
    }
    if (dangling > 0) {
      warnings.push('spine 里有 ' + dangling + ' 个 idref 在 manifest 里找不到（已跳过）');
    }
    if (pkg.spineItems.length === 0) {
      warnings.push('spine 里没有可解析的 XHTML，按 manifest 里的 XHTML 顺序兜底');
      EpubParser.spineFromManifest(pkg);
    }
    return pkg;
  }

  /** spine 不可用时的兜底：manifest 里所有可解析文档按出现顺序当章节 */
  private static spineFromManifest(pkg: EpubPackage): void {
    const items: EpubManifestItem[] = [];
    pkg.manifest.forEach((item: EpubManifestItem) => {
      if (item.isHtml()) {
        items.push(item);
      }
    });
    pkg.spineItems = items;
  }

  // ────────────────────────── 目录：toc.ncx / nav.xhtml ──────────────────────────

  /**
   * 解析目录。EPUB2 的 `toc.ncx` 优先（legado 用的 epublib 同样优先 NCX），
   * 没有才读 EPUB3 的 `nav.xhtml`。两者都没有时返回空数组（调用方退回章节标题）。
   */
  static async readToc(pkg: EpubPackage, extractDir: string, warnings: string[]): Promise<EpubTocEntry[]> {
    const ncx: EpubTocEntry[] = await EpubParser.readNcxToc(pkg, extractDir, warnings);
    if (ncx.length > 0) {
      return ncx;
    }
    const nav: EpubTocEntry[] = await EpubParser.readNavToc(pkg, extractDir, warnings);
    if (nav.length > 0) {
      return nav;
    }
    warnings.push('没有解析出目录（toc.ncx / nav.xhtml 都不可用），章节标题退回正文 h1/h2 或文件名');
    return [];
  }

  /** 找 NCX 项：spine 的 toc 属性 → media-type → href 以 .ncx 结尾 */
  private static findNcxItem(pkg: EpubPackage): EpubManifestItem | null {
    if (pkg.ncxId.length > 0) {
      const byId: EpubManifestItem | undefined = pkg.manifest.get(pkg.ncxId);
      if (byId !== undefined) {
        return byId;
      }
    }
    const hits: EpubManifestItem[] = [];
    pkg.manifest.forEach((item: EpubManifestItem) => {
      if (hits.length > 0) {
        return;
      }
      if (item.mediaType.toLowerCase() === EPUB_NCX_MEDIA_TYPE
        || item.href.toLowerCase().endsWith('.ncx')) {
        hits.push(item);
      }
    });
    return hits.length > 0 ? hits[0] : null;
  }

  /** 解析 toc.ncx 的 navMap */
  static async readNcxToc(pkg: EpubPackage, extractDir: string, warnings: string[]): Promise<EpubTocEntry[]> {
    const item: EpubManifestItem | null = EpubParser.findNcxItem(pkg);
    if (item === null) {
      return [];
    }
    const text: string = await EpubParser.readMarkup(EpubParser.absIn(extractDir, item.archivePath));
    if (text.length === 0) {
      warnings.push('NCX 读不到内容：' + item.archivePath);
      return [];
    }
    const doc: HtmlNode = HtmlParser.parseXml(text, '');
    const navMaps: HtmlNode[] = EpubParser.findByLocalName(doc, 'navMap');
    const root: HtmlNode = navMaps.length > 0 ? navMaps[0] : doc;
    const baseDir: string = EpubParser.dirOfArchivePath(item.archivePath);
    const out: EpubTocEntry[] = [];
    EpubParser.collectNavPoints(root, 0, baseDir, out, 0);
    return out;
  }

  /**
   * 递归收集 navPoint。
   * navPoint 之间可能夹着 `<navMap>` / 自定义容器（不规范但常见），所以遇到非 navPoint 的元素
   * 继续下探但**不加层级**；层级只随 navPoint 嵌套递增。
   */
  private static collectNavPoints(
    parent: HtmlNode, level: number, baseDir: string, out: EpubTocEntry[], depth: number
  ): void {
    if (depth > EPUB_MAX_SEARCH_DEPTH) {
      return;
    }
    for (const child of parent.childList) {
      if (child.type !== HtmlNodeType.ELEMENT) {
        continue;
      }
      if (EpubParser.localName(child) !== 'navpoint') {
        EpubParser.collectNavPoints(child, level, baseDir, out, depth + 1);
        continue;
      }
      // navLabel 里的 <text>；找不到就退回 navLabel 的整段文本
      const label: HtmlNode | null = EpubParser.findFirst(child, 'navlabel', 'navpoint', 0);
      let title: string = '';
      if (label !== null) {
        const textNode: HtmlNode | null = EpubParser.findFirst(label, 'text', '', 0);
        title = StringUtils.trim(textNode !== null ? textNode.text() : label.text());
      }
      // content 的 src（注意不能扫到嵌套 navPoint 的 content）
      const content: HtmlNode | null = EpubParser.findFirst(child, 'content', 'navpoint', 0);
      const src: string = content === null ? '' : EpubParser.attrOf(content, 'src');
      const parts: EpubHrefParts = EpubParser.splitHref(src);
      if (title.length > 0) {
        const entry: EpubTocEntry = new EpubTocEntry();
        entry.title = EpubParser.limitTitle(title);
        entry.archivePath = parts.path.length === 0
          ? '' : EpubParser.joinArchivePath(baseDir, parts.path);
        entry.fragmentId = parts.fragmentId;
        entry.level = level;
        out.push(entry);
      }
      EpubParser.collectNavPoints(child, level + 1, baseDir, out, depth + 1);
    }
  }

  /** 解析 EPUB3 的 nav.xhtml */
  static async readNavToc(pkg: EpubPackage, extractDir: string, warnings: string[]): Promise<EpubTocEntry[]> {
    const item: EpubManifestItem | null = EpubParser.findNavItem(pkg);
    if (item === null) {
      return [];
    }
    const text: string = await EpubParser.readMarkup(EpubParser.absIn(extractDir, item.archivePath));
    if (text.length === 0) {
      warnings.push('nav 文档读不到内容：' + item.archivePath);
      return [];
    }
    // nav.xhtml 是 XHTML5，用容错 HTML 模式解析（有书把 <li> 写成未闭合）
    const doc: HtmlNode = HtmlParser.parse(text, '');
    const navs: HtmlNode[] = EpubParser.findByLocalName(doc, 'nav');
    if (navs.length === 0) {
      return [];
    }
    // 优先 `epub:type="toc"` 的 nav；没有标记就用第一个
    let nav: HtmlNode = navs[0];
    for (let i = 0; i < navs.length; i++) {
      const type: string = EpubParser.attrOf(navs[i], 'type').toLowerCase();
      if (type.indexOf('toc') >= 0) {
        nav = navs[i];
        break;
      }
    }
    const baseDir: string = EpubParser.dirOfArchivePath(item.archivePath);
    const out: EpubTocEntry[] = [];
    EpubParser.collectNavList(nav, 0, baseDir, out, 0);
    return out;
  }

  /** 找 nav 项：manifest 的 properties 含 nav → 文件名是 nav.xhtml / toc.xhtml */
  private static findNavItem(pkg: EpubPackage): EpubManifestItem | null {
    if (pkg.navPath.length > 0) {
      const byPath: EpubManifestItem | undefined = pkg.byArchivePath.get(pkg.navPath.toLowerCase());
      if (byPath !== undefined) {
        return byPath;
      }
    }
    const byProperty: EpubManifestItem[] = [];
    const byName: EpubManifestItem[] = [];
    pkg.manifest.forEach((item: EpubManifestItem) => {
      if (item.hasProperty('nav')) {
        byProperty.push(item);
        return;
      }
      const name: string = FileUtils.getName(item.href).toLowerCase();
      if (name === 'nav.xhtml' || name === 'nav.html' || name === 'toc.xhtml') {
        byName.push(item);
      }
    });
    if (byProperty.length > 0) {
      return byProperty[0];
    }
    return byName.length > 0 ? byName[0] : null;
  }

  /** 递归收集 EPUB3 目录的 `<ol><li><a>`；`<ol>` 每深一层 level + 1 */
  private static collectNavList(
    parent: HtmlNode, level: number, baseDir: string, out: EpubTocEntry[], depth: number
  ): void {
    if (depth > EPUB_MAX_SEARCH_DEPTH) {
      return;
    }
    for (const child of parent.childList) {
      if (child.type !== HtmlNodeType.ELEMENT) {
        continue;
      }
      const name: string = EpubParser.localName(child);
      if (name === 'ol' || name === 'ul' || name === 'menu') {
        EpubParser.collectNavList(child, level + 1, baseDir, out, depth + 1);
        continue;
      }
      if (name !== 'li') {
        EpubParser.collectNavList(child, level, baseDir, out, depth + 1);
        continue;
      }
      // li 的标题取它**自己的** a / span（不下探到嵌套列表里别人家的 a）
      let anchor: HtmlNode | null = null;
      for (const sub of child.childList) {
        if (sub.type !== HtmlNodeType.ELEMENT) {
          continue;
        }
        const subName: string = EpubParser.localName(sub);
        if (subName === 'a' || subName === 'span') {
          anchor = sub;
          break;
        }
      }
      let title: string = '';
      let href: string = '';
      if (anchor !== null) {
        title = StringUtils.trim(anchor.text());
        href = EpubParser.attrOf(anchor, 'href');
      } else {
        title = StringUtils.trim(child.ownText());
      }
      if (title.length > 0) {
        const parts: EpubHrefParts = EpubParser.splitHref(href);
        const entry: EpubTocEntry = new EpubTocEntry();
        entry.title = EpubParser.limitTitle(title);
        entry.archivePath = parts.path.length === 0
          ? '' : EpubParser.joinArchivePath(baseDir, parts.path);
        entry.fragmentId = parts.fragmentId;
        entry.level = level;
        out.push(entry);
      }
      // 嵌套列表
      for (const sub of child.childList) {
        if (sub.type !== HtmlNodeType.ELEMENT) {
          continue;
        }
        const subName: string = EpubParser.localName(sub);
        if (subName === 'ol' || subName === 'ul' || subName === 'menu') {
          EpubParser.collectNavList(sub, level + 1, baseDir, out, depth + 1);
        }
      }
    }
  }

  // ────────────────────────── spine → 章节 ──────────────────────────

  /**
   * 按 spine 逐项读 XHTML，产出章节（纯文本）。
   *
   * 标题优先级：目录里指向同一资源的条目 → 正文第一个 h1/h2/h3 → `<title>` → 文件名
   * → 首个 spine 项叫「封面」，其余叫「第 N 章」。
   */
  static async readSpineChapters(
    pkg: EpubPackage, toc: EpubTocEntry[], extractDir: string, result: EpubParseResult,
    opts?: EpubParseOptions
  ): Promise<void> {
    if (pkg.spineItems.length === 0) {
      EpubParser.warn(result.warnings, 'spine 为空，这本书没有可解析的正文');
      return;
    }
    let index: number = 0;
    let readFailed: number = 0;
    for (let i = 0; i < pkg.spineItems.length; i++) {
      const item: EpubManifestItem = pkg.spineItems[i];
      const abs: string = EpubParser.absIn(extractDir, item.archivePath);
      const raw: string = await EpubParser.readMarkup(abs);
      if (raw.length === 0) {
        readFailed++;
        continue;
      }
      const doc: HtmlNode = HtmlParser.parse(raw, '');
      const body: HtmlNode = EpubParser.bodyOf(doc);
      const hit: EpubTocEntry | null = EpubParser.matchToc(toc, item.archivePath);
      const title: string = EpubParser.resolveChapterTitle(hit, doc, item, index);

      const chapter: EpubChapter = new EpubChapter();
      chapter.index = index;
      chapter.title = title;
      chapter.href = item.href;
      chapter.archivePath = item.archivePath;
      chapter.fragmentId = hit === null ? '' : hit.fragmentId;
      chapter.level = hit === null ? 0 : hit.level;
      const notes: string[] = [];
      chapter.text = EpubParser.stripLeadingTitle(EpubParser.plainText(body, notes), title);
      chapter.notes = notes;
      // 纯图片封面页（如 Gutenberg 的 coverpage-wrapper：文字=0、只有 <image>）跳过，
      // 不产成章节——否则打开书默认第 0 章是空正文，用户看到「本章正文为空」。
      // 封面图已由 extractCover 独立提取，跳过不影响封面显示。
      if (chapter.text.length === 0 && EpubParser.countBodyImages(body, doc) > 0) {
        EpubParser.warn(result.warnings, '跳过纯图片封面页：' + item.archivePath);
        continue;
      }
      // 大 chunk 多 fragment（Gutenberg 百回塞进少数 chunk）：按 fragment 切成多章，
      // 让目录显示每一回，而不是跳着显示「第一回/第十六回/第三十回」。
      const frags: EpubTocEntry[] = EpubParser.matchTocFragments(toc, item.archivePath);
      const split: EpubChapter[] = frags.length >= 2
        ? await EpubParser.splitChunkByFragments(raw, item, frags, pkg, extractDir, result, opts)
        : [];
      if (split.length > 0) {
        for (let k = 0; k < split.length; k++) {
          const sc: EpubChapter = split[k];
          sc.index = index++;
          if (EPUB_MAX_CHAPTER_CHARS > 0 && sc.text.length > EPUB_MAX_CHAPTER_CHARS) {
            sc.text = sc.text.substring(0, EPUB_MAX_CHAPTER_CHARS);
          }
          result.chapters.push(sc);
        }
        continue;
      }
      if (EPUB_MAX_CHAPTER_CHARS > 0 && chapter.text.length > EPUB_MAX_CHAPTER_CHARS) {
        chapter.text = chapter.text.substring(0, EPUB_MAX_CHAPTER_CHARS);
        EpubParser.warn(result.warnings, '章节「' + title + '」超过 ' + EPUB_MAX_CHAPTER_CHARS + ' 字，已截断');
      }
      // 正文图片抽取：<img src>/<image href> 按章 XHTML 目录解析，复制到 imageDir
      if (opts === undefined || opts.extractImages !== false) {
        chapter.imagePaths = await EpubParser.extractChapterImages(
          doc, pkg, item.archivePath, extractDir, opts, result.warnings);
      }
      result.chapters.push(chapter);
      index++;
    }
    if (readFailed > 0) {
      EpubParser.warn(result.warnings, '有 ' + readFailed + ' 个 spine 文档读不到内容（已跳过）');
    }
  }

  /**
   * 找同一资源下的所有带 fragment 的目录条目（按文档顺序）。
   * Gutenberg 这类 epub 把上百回塞进少数几个大 chunk，每回一个 #chapter-NNN。
   * 返回 >=2 条时就按 fragment 把 chunk 切成多章。
   */
  private static matchTocFragments(toc: EpubTocEntry[], archivePath: string): EpubTocEntry[] {
    const key: string = archivePath.toLowerCase();
    const out: EpubTocEntry[] = [];
    for (let i = 0; i < toc.length; i++) {
      const e: EpubTocEntry = toc[i];
      if (e.archivePath.toLowerCase() === key && e.fragmentId.length > 0 && e.title.length > 0) {
        out.push(e);
      }
    }
    return out;
  }

  /** 在 HTML 源码里定位 fragment 标签（id="xxx" 或 id='xxx'）的位置 */
  private static findFragmentTag(raw: string, fragmentId: string): number {
    const needle: string = 'id="' + fragmentId + '"';
    const single: string = "id='" + fragmentId + "'";
    const i1: number = raw.indexOf(needle);
    const i2: number = raw.indexOf(single);
    if (i1 < 0) return i2;
    if (i2 < 0) return i1;
    return Math.min(i1, i2);
  }

  /** 按 fragment 标签把大 chunk 切成多章；不适用（<2 fragment）返回空数组 */
  private static async splitChunkByFragments(
    raw: string, item: EpubManifestItem, frags: EpubTocEntry[], pkg: EpubPackage,
    extractDir: string, result: EpubParseResult, opts?: EpubParseOptions
  ): Promise<EpubChapter[]> {
    const out: EpubChapter[] = [];
    if (frags.length < 2) return out;
    // 每个 fragment 在源码里的位置；找不到就跳过该 fragment（不切断）
    const positions: number[] = [];
    for (let i = 0; i < frags.length; i++) {
      positions.push(EpubParser.findFragmentTag(raw, frags[i].fragmentId));
    }
    // 至少要有 2 个有效锚点才切
    let valid: number = 0;
    for (let i = 0; i < positions.length; i++) { if (positions[i] >= 0) valid++; }
    if (valid < 2) return out;
    for (let i = 0; i < frags.length; i++) {
      const start: number = positions[i];
      if (start < 0) continue;
      // 下一段起点（有效锚点）作为本段终点
      let end: number = raw.length;
      for (let j = i + 1; j < positions.length; j++) {
        if (positions[j] > start) { end = positions[j]; break; }
      }
      const segmentHtml: string = raw.substring(start, end);
      const doc: HtmlNode = HtmlParser.parse(segmentHtml, '');
      const body: HtmlNode = EpubParser.bodyOf(doc);
      const notes: string[] = [];
      const ch: EpubChapter = new EpubChapter();
      ch.index = 0; // 主循环统一重排
      ch.title = frags[i].title;
      ch.href = item.href;
      ch.archivePath = item.archivePath;
      ch.fragmentId = frags[i].fragmentId;
      ch.level = frags[i].level;
      ch.text = EpubParser.stripLeadingTitle(EpubParser.plainText(body, notes), ch.title);
      ch.notes = notes;
      if (opts === undefined || opts.extractImages !== false) {
        ch.imagePaths = await EpubParser.extractChapterImages(
          doc, pkg, item.archivePath, extractDir, opts, result.warnings);
      }
      out.push(ch);
    }
    return out;
  }

  /** 目录里找第一个指向该资源的条目（比较压缩包内相对路径，忽略大小写） */
  private static matchToc(toc: EpubTocEntry[], archivePath: string): EpubTocEntry | null {
    const key: string = archivePath.toLowerCase();
    for (let i = 0; i < toc.length; i++) {
      if (toc[i].archivePath.toLowerCase() === key && toc[i].title.length > 0) {
        return toc[i];
      }
    }
    return null;
  }

  /** 章节标题：目录 → h1/h2/h3 → `<title>` → 文件名 → 「封面」/「第 N 章」 */
  private static resolveChapterTitle(
    hit: EpubTocEntry | null, doc: HtmlNode, item: EpubManifestItem, index: number
  ): string {
    if (hit !== null && hit.title.length > 0) {
      return hit.title;
    }
    const headings: string[] = ['h1', 'h2', 'h3', 'h4'];
    for (let i = 0; i < headings.length; i++) {
      const nodes: HtmlNode[] = EpubParser.findByLocalName(doc, headings[i]);
      for (let j = 0; j < nodes.length; j++) {
        const text: string = StringUtils.trim(nodes[j].text());
        if (text.length > 0) {
          return EpubParser.limitTitle(text);
        }
      }
    }
    const titleNodes: HtmlNode[] = EpubParser.findByLocalName(doc, 'title');
    for (let i = 0; i < titleNodes.length; i++) {
      const text: string = StringUtils.trim(titleNodes[i].text());
      if (text.length > 0) {
        return EpubParser.limitTitle(text);
      }
    }
    const name: string = StringUtils.trim(FileUtils.getNameExcludeExtension(item.href));
    if (name.length > 0) {
      return EpubParser.limitTitle(name);
    }
    return index === 0 ? EPUB_COVER_TITLE : ('第 ' + (index + 1) + ' 章');
  }

  /** 正文里的第一个 `<body>`（HTML 模式解析一定会有；XML 模式可能没有，退回文档根） */
  /** 统计 body 内的图片数（<img> / <image> / svg <image>），用于识别纯图片封面页 */
  private static countBodyImages(body: HtmlNode, doc: HtmlNode): number {
    const imgs: HtmlNode[] = EpubParser.findByLocalName(body, 'img');
    const imageEls: HtmlNode[] = EpubParser.findByLocalName(body, 'image');
    return imgs.length + imageEls.length;
  }

  private static bodyOf(doc: HtmlNode): HtmlNode {
    const bodies: HtmlNode[] = EpubParser.findByLocalName(doc, 'body');
    return bodies.length > 0 ? bodies[0] : doc;
  }

  // ────────────────────────── 纯文本抽取 ──────────────────────────

  /**
   * HTML 子树 → 纯文本。
   *
   * 规则：块级标签（`<p>/<div>/<br>/<h*>/<li>/<tr>` …）前后各断一行，行内标签不打断；
   * script/style/nav/注音/图片走 TEXT_SKIP_TAGS 整棵丢弃；
   * 逐行 trim 并把行内连续空白折成一个空格、丢掉空行（全角空格除外，它是段落缩进）。
   *
   * 不做的事：`<pre>` 的原样排版保留不了（空白会被折），表格不补制表结构 ——
   * 阅读器要的是可重排的纯文本，不是保真还原。
   */
  static plainText(body: HtmlNode, notes?: string[]): string {
    const parts: string[] = [];
    EpubParser.collectPlainText(body, parts, 0, notes);
    return EpubParser.normalizeText(parts.join(''));
  }

  /**
   * 脚注识别：EPUB3 `epub:type="footnote/note"` 或常见 class 含 footnote/note。
   * 命中元素的内容移到 notes（正文引用处留 [n]），不让注文打断正文阅读。
   */
  private static isFootnote(node: HtmlNode): boolean {
    const t: string = EpubParser.attrAny(node, 'type').toLowerCase();
    if (t === 'footnote' || t === 'note' || t === 'endnote') {
      return true;
    }
    const cls: string = EpubParser.attrAny(node, 'class').toLowerCase();
    return cls.indexOf('footnote') >= 0 || cls.indexOf('note') >= 0;
  }

  /** 取属性（含命名空间前缀，如 epub:type / xlink:href）的本地名匹配值 */
  private static attrAny(node: HtmlNode, local: string): string {
    const direct: string = node.attrValue(local);
    if (direct.length > 0) {
      return direct;
    }
    const attrs: Map<string, string> = node.attributes();
    for (const entry of attrs) {
      const key: string = entry[0];
      if (key === local || key.endsWith(':' + local)) {
        return entry[1];
      }
    }
    return '';
  }

  /** 把脚注子树的纯文字抽出来（不套 [n] 标记，供章末列表用） */
  private static noteText(node: HtmlNode): string {
    const parts: string[] = [];
    EpubParser.collectPlainText(node, parts, 0, undefined);
    return EpubParser.normalizeText(parts.join(''));
  }

  private static collectPlainText(node: HtmlNode, out: string[], depth: number, notes?: string[]): void {
    if (depth > EPUB_MAX_NODE_DEPTH) {
      return;
    }
    for (const child of node.childList) {
      if (child.type === HtmlNodeType.TEXT || child.type === HtmlNodeType.CDATA) {
        out.push(child.content);
        continue;
      }
      if (child.type !== HtmlNodeType.ELEMENT) {
        // 注释 / 声明 / 原始数据：不是正文
        continue;
      }
      const name: string = EpubParser.localName(child);
      if (TEXT_SKIP_TAGS.has(name)) {
        continue;
      }
      if (name === 'br') {
        out.push('\n');
        continue;
      }
      // 脚注：移到章末列表，正文引用处留 [n]
      if (notes !== undefined && EpubParser.isFootnote(child)) {
        const text: string = EpubParser.noteText(child);
        if (text.length > 0) {
          notes.push(text);
          out.push('[' + notes.length + ']');
        }
        continue;
      }
      const block: boolean = TEXT_BLOCK_TAGS.has(name);
      if (block) {
        out.push('\n');
      }
      EpubParser.collectPlainText(child, out, depth + 1, notes);
      if (block) {
        out.push('\n');
      }
    }
  }

  /** 逐行清理：trim（含全角空格）→ 行内连续空白折成一个空格 → 丢掉空行 */
  private static normalizeText(raw: string): string {
    if (raw.length === 0) {
      return '';
    }
    const lines: string[] = raw.split('\n');
    const out: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const trimmed: string = StringUtils.trim(lines[i]);
      if (trimmed.length === 0) {
        continue;
      }
      out.push(trimmed.replace(INLINE_SPACE_RE, ' '));
    }
    return out.join('\n');
  }

  /**
   * 掐掉正文首行 == 章节标题的情况。
   * 很多 epub 的 XHTML 里 `<h1>` 和目录标题重复，阅读器会显示成「标题 + 正文第一个标题」两遍
   * （Kotlin 侧是靠 `book.getDelTag(Book.hTag)` 删掉整棵 h 标签解决的，更粗暴）。
   */
  private static stripLeadingTitle(text: string, title: string): string {
    if (text.length === 0 || title.length === 0) {
      return text;
    }
    const breakPos: number = text.indexOf('\n');
    const firstLine: string = StringUtils.trim(breakPos < 0 ? text : text.substring(0, breakPos));
    if (firstLine !== StringUtils.trim(title)) {
      return text;
    }
    return breakPos < 0 ? '' : text.substring(breakPos + 1);
  }

  // ────────────────────────── 封面 ──────────────────────────

  /**
   * 抽一章正文里的图片到 imageDir，返回绝对路径数组（按文档出现顺序）。
   * 图片不存在 / 复制失败只留 warning，不打断正文解析。
   */
  private static async extractChapterImages(
    doc: HtmlNode, pkg: EpubPackage, chapterArchivePath: string,
    extractDir: string, opts: EpubParseOptions | undefined, warnings: string[]
  ): Promise<string[]> {
    const out: string[] = [];
    const imageDir: string = opts === undefined || opts.imageDir === undefined ? '' : opts.imageDir;
    if (imageDir.length === 0) {
      return out;
    }
    const imageNodes: HtmlNode[] = EpubParser.findByLocalName(doc, 'img');
    const svgImages: HtmlNode[] = EpubParser.findByLocalName(doc, 'image');
    for (let k = 0; k < svgImages.length; k++) {
      imageNodes.push(svgImages[k]);
    }
    if (imageNodes.length === 0) {
      return out;
    }
    if (!(await FileUtils.makeDirs(imageDir))) {
      EpubParser.warn(warnings, '正文图片目录创建失败：' + imageDir);
      return out;
    }
    const baseDir: string = EpubParser.dirOfArchivePath(chapterArchivePath);
    let chapterNo: number = 0;
    for (let k = 0; k < pkg.spineItems.length; k++) {
      if (pkg.spineItems[k].archivePath === chapterArchivePath) {
        chapterNo = k;
        break;
      }
    }
    for (let i = 0; i < imageNodes.length; i++) {
      let src: string = EpubParser.attrOf(imageNodes[i], 'src');
      if (src.length === 0) {
        src = EpubParser.attrOf(imageNodes[i], 'href');
      }
      const parts: EpubHrefParts = EpubParser.splitHref(src);
      if (parts.path.length === 0) {
        continue;
      }
      const target: string = EpubParser.joinArchivePath(baseDir, parts.path);
      const found: EpubManifestItem | undefined = pkg.byArchivePath.get(target.toLowerCase());
      if (found === undefined || !found.isImage()) {
        continue;
      }
      const srcAbs: string = EpubParser.absIn(extractDir, found.archivePath);
      if (!(await FileUtils.isFile(srcAbs))) {
        continue;
      }
      let ext: string = FileUtils.getExtension(found.archivePath).toLowerCase();
      if (ext.length === 0 || ext.length > 5 || ext === 'ext') {
        ext = 'jpg';
      }
      const dest: string = FileUtils.getPath(imageDir, [
        'ch' + chapterNo + '_' + i + '.' + ext]);
      if (await FileUtils.copy(srcAbs, dest)) {
        out.push(dest);
      }
    }
    return out;
  }

  /**
   * 找封面并复制到独立目录，路径写进 `result.coverPath`。
   * 找不到不算错误（很多书就是没有封面），只留一条 warning。
   */
  static async extractCover(
    pkg: EpubPackage, opts: EpubParseOptions, extractDir: string,
    warnings: string[], result: EpubParseResult
  ): Promise<void> {
    let item: EpubManifestItem | null = EpubParser.findCoverItem(pkg);
    if (item === null) {
      item = await EpubParser.findCoverPageImage(pkg, extractDir);
    }
    if (item === null) {
      EpubParser.warn(warnings, '没有找到封面图片');
      return;
    }
    const src: string = EpubParser.absIn(extractDir, item.archivePath);
    if (!(await FileUtils.isFile(src))) {
      EpubParser.warn(warnings, '封面文件不存在：' + item.archivePath);
      return;
    }
    // normalizeOptions 保证 coverDir 非空（默认 `<workDir>/epub-cover`）；
    // 万一调用方把 workDir 和 coverDir 都给空了，宁可不出封面，也不要往解压目录里写
    // —— 那个目录解析完就被删了，写进去等于给调用方一个死路径。
    const coverDir: string = opts.coverDir === undefined ? '' : opts.coverDir;
    if (coverDir.length === 0) {
      EpubParser.warn(warnings, '没有封面输出目录（coverDir 为空），跳过封面提取');
      return;
    }
    if (!(await FileUtils.makeDirs(coverDir))) {
      EpubParser.warn(warnings, '封面目录创建失败：' + coverDir);
      return;
    }
    let ext: string = FileUtils.getExtension(item.archivePath).toLowerCase();
    if (ext.length === 0 || ext.length > 5 || ext === 'ext') {
      ext = 'jpg';
    }
    const dest: string = FileUtils.getPath(coverDir, [EPUB_COVER_FILE_BASE + '.' + ext]);
    const copied: boolean = await FileUtils.copy(src, dest);
    if (!copied) {
      EpubParser.warn(warnings, '封面复制失败：' + src + ' → ' + dest);
      return;
    }
    result.coverPath = dest;
  }

  /** 按元数据找封面图：
   * metadata 的 cover id → properties 含 cover-image → id 形如 cover 的图片 → href 含 cover 的图片
   */
  private static findCoverItem(pkg: EpubPackage): EpubManifestItem | null {
    if (pkg.coverId.length > 0) {
      const byId: EpubManifestItem | undefined = pkg.manifest.get(pkg.coverId);
      if (byId !== undefined && byId.isImage()) {
        return byId;
      }
    }
    const byProperty: EpubManifestItem[] = [];
    const byIdName: EpubManifestItem[] = [];
    const byHref: EpubManifestItem[] = [];
    pkg.manifest.forEach((item: EpubManifestItem) => {
      if (byProperty.length === 0 && item.hasProperty('cover-image') && item.isImage()) {
        byProperty.push(item);
        return;
      }
      if (item.isImage()) {
        const id: string = item.id.toLowerCase();
        if (byIdName.length === 0
          && (id === 'cover' || id === 'cover-image' || id === 'cover-img' || id === 'coverimage')) {
          byIdName.push(item);
          return;
        }
        if (byHref.length === 0 && item.href.toLowerCase().indexOf('cover') >= 0) {
          byHref.push(item);
        }
      }
    });
    if (byProperty.length > 0) {
      return byProperty[0];
    }
    if (byIdName.length > 0) {
      return byIdName[0];
    }
    return byHref.length > 0 ? byHref[0] : null;
  }

  /**
   * 兜底：有些书只有「封面页 XHTML」（`<img src="cover.jpeg"/>`），元数据里没有封面 id。
   * 取 href 含 cover / titlepage 的前几个文档，解析出第一张图，再按路径反查 manifest。
   */
  private static async findCoverPageImage(pkg: EpubPackage, extractDir: string): Promise<EpubManifestItem | null> {
    const candidates: EpubManifestItem[] = [];
    pkg.manifest.forEach((item: EpubManifestItem) => {
      if (candidates.length >= EPUB_MAX_COVER_PAGES) {
        return;
      }
      if (!item.isHtml()) {
        return;
      }
      const href: string = item.href.toLowerCase();
      if (href.indexOf('cover') >= 0 || href.indexOf('titlepage') >= 0) {
        candidates.push(item);
      }
    });
    for (let i = 0; i < candidates.length; i++) {
      const page: EpubManifestItem = candidates[i];
      const text: string = await EpubParser.readMarkup(EpubParser.absIn(extractDir, page.archivePath));
      if (text.length === 0) {
        continue;
      }
      const doc: HtmlNode = HtmlParser.parse(text, '');
      const imageNodes: HtmlNode[] = EpubParser.findByLocalName(doc, 'img');
      const svgImages: HtmlNode[] = EpubParser.findByLocalName(doc, 'image');
      for (let j = 0; j < svgImages.length; j++) {
        imageNodes.push(svgImages[j]);
      }
      for (let j = 0; j < imageNodes.length; j++) {
        // <image xlink:href="..."/> 与 <img src="..."/> 都能被 attrOf 按本地名读到
        let src: string = EpubParser.attrOf(imageNodes[j], 'src');
        if (src.length === 0) {
          src = EpubParser.attrOf(imageNodes[j], 'href');
        }
        const parts: EpubHrefParts = EpubParser.splitHref(src);
        if (parts.path.length === 0) {
          continue;
        }
        const target: string = EpubParser.joinArchivePath(EpubParser.dirOfArchivePath(page.archivePath), parts.path);
        const found: EpubManifestItem | undefined = pkg.byArchivePath.get(target.toLowerCase());
        if (found !== undefined && found.isImage()) {
          return found;
        }
      }
    }
    return null;
  }

  // ────────────────────────── 结果 → 实体 ──────────────────────────

  /**
   * EpubParseResult → BookChapter[]（交给 Repository 入库）。
   *
   * `url` 用 chapter.href（与 legado 的本地书口径一致：url 就是压缩包内资源路径），
   * 同一 href 被多章共用时（少见，通常是书自身 href 重复）追加 `#序号` 保证 (bookUrl, url) 唯一。
   */
  static toBookChapters(result: EpubParseResult, bookUrl: string): BookChapter[] {
    const out: BookChapter[] = [];
    const used: Map<string, boolean> = new Map<string, boolean>();
    for (let i = 0; i < result.chapters.length; i++) {
      const src: EpubChapter = result.chapters[i];
      const chapter: BookChapter = new BookChapter();
      chapter.index = i;
      chapter.bookUrl = bookUrl;
      chapter.title = src.title;
      chapter.url = EpubParser.uniqueUrl(src.href, i, used);
      chapter.baseUrl = bookUrl;
      chapter.isVolume = false;
      chapter.tocLevel = src.level;
      chapter.startFragmentId = src.fragmentId;
      chapter.wordCount = StringUtils.wordCountFormat(StringUtils.charCount(src.text));
      // 正文图片：抽出的本地路径序列化进 resourceUrl（DAO 有列、业务层目前只音频用，
      // 文本章可安全复用）。阅读器/漫画通道可按 JSON 数组读取显示。
      if (src.imagePaths.length > 0) {
        chapter.resourceUrl = JSON.stringify(src.imagePaths);
      }
      out.push(chapter);
    }
    return out;
  }

  private static uniqueUrl(href: string, index: number, used: Map<string, boolean>): string {
    const base: string = href.length > 0 ? href : ('epub-chapter-' + index);
    if (!used.has(base)) {
      used.set(base, true);
      return base;
    }
    const unique: string = base + '#' + index;
    used.set(unique, true);
    return unique;
  }

  /**
   * 把解析结果回填到 Book（只在目标字段为空时写，避免覆盖用户改过的书名/封面）。
   * `bookUrl` / `origin` / `originName` 由导入方自己设置 —— 那是「这本书在哪儿」的信息，
   * 解析器不知道也不该猜。
   */
  static applyToBook(result: EpubParseResult, book: Book): void {
    if (book.name.length === 0 && result.title.length > 0) {
      book.name = result.title;
    }
    if (book.author.length === 0 && result.author.length > 0) {
      book.author = result.author;
    }
    if (book.intro.length === 0 && result.description.length > 0) {
      book.intro = result.description;
    }
    if (book.coverUrl.length === 0 && result.coverPath.length > 0) {
      book.coverUrl = result.coverPath;
    }
    book.totalChapterNum = result.chapters.length;
    if (result.chapters.length > 0) {
      const last: EpubChapter = result.chapters[result.chapters.length - 1];
      book.latestChapterTitle = last.title;
    }
  }

  // ────────────────────────── 内部工具：路径 ──────────────────────────

  /** 压缩包内相对路径 → 沙箱绝对路径 */
  private static absIn(root: string, archivePath: string): string {
    return FileUtils.getPath(root, archivePath.split('/'));
  }

  /** 取压缩包内相对路径的目录部分（`OEBPS/text/a.xhtml` → `OEBPS/text`；根目录返回空串） */
  private static dirOfArchivePath(path: string): string {
    const pos: number = path.lastIndexOf('/');
    return pos > 0 ? path.substring(0, pos) : '';
  }

  /** 规范成「相对压缩包根、无反斜杠、无 ./、无前导 /」的路径 */
  private static normalizeArchivePath(raw: string): string {
    return EpubParser.joinArchivePath('', EpubParser.splitHref(raw).path);
  }

  /**
   * 把 baseDir（压缩包内相对目录）与 relative（相对 href）合成压缩包内规范路径。
   * 处理 `./` `../`、反斜杠与重复斜杠；相对 href 以 `/` 开头时按「压缩包根」解析。
   */
  private static joinArchivePath(baseDir: string, relative: string): string {
    const raw: string = relative === null || relative === undefined ? '' : relative.replace(/\\/g, '/');
    const absolute: boolean = raw.startsWith('/');
    const stack: string[] = [];
    if (!absolute && baseDir !== null && baseDir !== undefined && baseDir.length > 0) {
      const baseSegs: string[] = baseDir.replace(/\\/g, '/').split('/');
      for (let i = 0; i < baseSegs.length; i++) {
        const seg: string = baseSegs[i];
        if (seg.length > 0 && seg !== '.') {
          stack.push(seg);
        }
      }
    }
    const segs: string[] = raw.split('/');
    for (let i = 0; i < segs.length; i++) {
      const seg: string = segs[i];
      if (seg.length === 0 || seg === '.') {
        continue;
      }
      if (seg === '..') {
        if (stack.length > 0) {
          stack.pop();
        }
        continue;
      }
      stack.push(seg);
    }
    return stack.join('/');
  }

  /** href 拆成「路径 + fragmentId」，路径做百分号解码（`my%20chapter.xhtml` 是合法 epub） */
  private static splitHref(raw: string): EpubHrefParts {
    const parts: EpubHrefParts = new EpubHrefParts();
    let href: string = StringUtils.trim(raw === null || raw === undefined ? '' : raw);
    if (href.length === 0) {
      return parts;
    }
    const hash: number = href.indexOf('#');
    if (hash >= 0) {
      parts.fragmentId = href.substring(hash + 1);
      href = href.substring(0, hash);
    }
    const query: number = href.indexOf('?');
    if (query >= 0) {
      href = href.substring(0, query);
    }
    parts.path = Codec.percentDecode(href, 'UTF-8');
    return parts;
  }

  // ────────────────────────── 内部工具：阅读 ──────────────────────────

  /**
   * 读一个 XML/XHTML 文件并按声明解码。
   *
   * 顺序：`<meta charset>` → XML 声明的 `encoding="..."` → 字节结构探测（Codec.detectCharsetName）。
   * 不用 FileUtils.readTextAuto 的原因：那套只看 `<meta charset>`，而 epub 的 XHTML 绝大多数
   * 只在 `<?xml ... encoding="..."?>` 里声明编码，GBK 书会被当成 UTF-8 解成乱码。
   */
  private static async readMarkup(path: string): Promise<string> {
    const bytes: Uint8Array = await FileUtils.readBytes(path);
    if (bytes.length === 0) {
      return '';
    }
    let charset: string = FileUtils.metaCharset(bytes);
    if (charset.length === 0) {
      const head: string = EpubParser.asciiHead(bytes, 256);
      const matched: RegExpExecArray | null = XML_ENCODING_RE.exec(head);
      if (matched !== null) {
        charset = Codec.normalizeCharsetName(matched[1]);
      }
    }
    if (charset.length === 0) {
      charset = Codec.detectCharsetName(bytes);
    }
    let text: string = Codec.decodeBytes(bytes, charset);
    if (text.length > 0 && text.charCodeAt(0) === 0xFEFF) {
      text = text.substring(1);
    }
    return text;
  }

  /** 把字节头部 ASCII 化成字符串（非 ASCII 换成 '?'），专门喂给 encoding 正则 */
  private static asciiHead(bytes: Uint8Array, limit: number): string {
    const end: number = Math.min(bytes.length, limit);
    let out: string = '';
    for (let i = 0; i < end; i++) {
      const b: number = bytes[i] & 0xFF;
      out += b < 0x80 ? String.fromCharCode(b) : '?';
    }
    return out;
  }

  // ────────────────────────── 内部工具：XML 查询 ──────────────────────────

  /**
   * 标签本地名，小写。
   * XML 模式解析（`parseXml`）**保留原始大小写**，且 epub 里常见 `dc:` / `opf:` / `epub:` 前缀，
   * 所以统一取「去掉前缀 + 小写」再比较 —— 否则 `dc:title` 永远匹配不到。
   */
  private static localName(node: HtmlNode): string {
    const tag: string = node.tagName;
    const pos: number = tag.indexOf(':');
    const local: string = pos >= 0 ? tag.substring(pos + 1) : tag;
    return local.toLowerCase();
  }

  /** 递归找全部同名元素（含自身），文档顺序 */
  private static findByLocalName(root: HtmlNode, local: string): HtmlNode[] {
    const wanted: string = local.toLowerCase();
    const out: HtmlNode[] = [];
    EpubParser.collectByLocalName(root, wanted, out, 0);
    return out;
  }

  private static collectByLocalName(node: HtmlNode, wanted: string, out: HtmlNode[], depth: number): void {
    if (depth > EPUB_MAX_SEARCH_DEPTH) {
      return;
    }
    if (node.type === HtmlNodeType.ELEMENT && EpubParser.localName(node) === wanted) {
      out.push(node);
    }
    for (const child of node.childList) {
      EpubParser.collectByLocalName(child, wanted, out, depth + 1);
    }
  }

  /**
   * 找第一个同名后代元素，遇到 `stopLocal` 就整棵跳过（防止读到嵌套结构里的同名节点 ——
   * NCX 的 `content` / `navLabel` 都只属于**自己那一层** navPoint）。
   * `stopLocal` 传空串表示不设边界。
   */
  private static findFirst(node: HtmlNode, local: string, stopLocal: string, depth: number): HtmlNode | null {
    if (depth > EPUB_MAX_SEARCH_DEPTH) {
      return null;
    }
    const wanted: string = local.toLowerCase();
    for (const child of node.childList) {
      if (child.type !== HtmlNodeType.ELEMENT) {
        continue;
      }
      const name: string = EpubParser.localName(child);
      if (name === wanted) {
        return child;
      }
      if (stopLocal.length > 0 && name === stopLocal.toLowerCase()) {
        continue;
      }
      const found: HtmlNode | null = EpubParser.findFirst(child, local, stopLocal, depth + 1);
      if (found !== null) {
        return found;
      }
    }
    return null;
  }

  /**
   * 属性读取。`HtmlNode.attrValue` 会把 key 小写后直接查表，而 XML 模式保留原始大小写、
   * 属性还可能带命名空间前缀（`xlink:href` / `epub:type`），所以先常规查，未命中再按本地名扫一遍。
   */
  private static attrOf(node: HtmlNode, name: string): string {
    const wanted: string = name.toLowerCase();
    const direct: string = node.attrValue(wanted);
    if (direct.length > 0) {
      return direct;
    }
    let found: string = '';
    node.attrs.forEach((value: string, key: string) => {
      if (found.length > 0) {
        return;
      }
      const lower: string = key.toLowerCase();
      if (lower === wanted) {
        found = value;
        return;
      }
      const pos: number = lower.indexOf(':');
      if (pos >= 0 && lower.substring(pos + 1) === wanted) {
        found = value;
      }
    });
    return found;
  }

  /** 第一个同名元素的文本（元数据用：dc:title 之类） */
  private static textOfFirst(root: HtmlNode, local: string): string {
    const nodes: HtmlNode[] = EpubParser.findByLocalName(root, local);
    for (let i = 0; i < nodes.length; i++) {
      const text: string = StringUtils.trim(nodes[i].text());
      if (text.length > 0) {
        return text;
      }
    }
    return '';
  }

  /**
   * 第一个 `dc:creator`。Kotlin 取 `metadata.authors[0]` 并去掉首尾的 ", "；
   * 多作者的书这里同样只取第一个（其余的丢掉，与上游一致）。
   */
  private static firstAuthor(root: HtmlNode): string {
    const nodes: HtmlNode[] = EpubParser.findByLocalName(root, 'creator');
    for (let i = 0; i < nodes.length; i++) {
      let text: string = StringUtils.trim(nodes[i].text());
      if (text.length === 0) {
        continue;
      }
      while (text.startsWith(',')) {
        text = StringUtils.trim(text.substring(1));
      }
      while (text.endsWith(',')) {
        text = StringUtils.trim(text.substring(0, text.length - 1));
      }
      if (text.length > 0) {
        return text;
      }
    }
    return '';
  }

  /** 简介可能是 HTML/XML 片段（legado: `if (desc.isXml()) Jsoup.parse(desc).text()`），这里统一转纯文本 */
  private static plainDescription(raw: string): string {
    const text: string = StringUtils.trim(raw);
    if (text.length === 0) {
      return '';
    }
    if (text.indexOf('<') < 0 && text.indexOf('&') < 0) {
      return text;
    }
    return StringUtils.trim(HtmlParser.parse(text, '').text());
  }

  /** 标题限长（并去掉换行） */
  private static limitTitle(title: string): string {
    let out: string = StringUtils.trim(title.replace(/\s*[\r\n]+\s*/g, ' '));
    if (out.length > EPUB_MAX_TITLE_LENGTH) {
      out = out.substring(0, EPUB_MAX_TITLE_LENGTH);
    }
    return out;
  }

  // ────────────────────────── 内部工具：收尾 ──────────────────────────

  /** 告警收集（按 EPUB_MAX_WARNINGS 截断，防止脏书刷出上千条） */
  private static warn(warnings: string[], message: string): void {
    if (warnings.length < EPUB_MAX_WARNINGS) {
      warnings.push(message);
    } else if (warnings.length === EPUB_MAX_WARNINGS) {
      warnings.push('（更多告警已折叠）');
    }
  }

  /** 按参数清理解压目录（解析结束时等它删完，免得调用方紧接着重解压时撞上残留文件） */
  private static async cleanup(opts: EpubParseOptions): Promise<void> {
    if (opts.cleanupExtractDir === false) {
      return;
    }
    const dir: string = opts.extractDir === undefined ? '' : opts.extractDir;
    if (dir.length === 0) {
      return;
    }
    // deletePath 内部吞掉所有异常并返回 false，删不掉不该影响已经解析出来的结果
    await FileUtils.deletePath(dir, true);
  }

  /** 补默认值（调用方可能只传了一个 `{}`） */
  private static normalizeOptions(workDir: string, options: EpubParseOptions | null): EpubParseOptions {
    const base: EpubParseOptions = EpubParser.defaultOptions(workDir);
    if (options === null || options === undefined) {
      return base;
    }
    const extractDir: string | undefined = options.extractDir;
    if (extractDir !== undefined && extractDir.length > 0) {
      base.extractDir = extractDir;
    }
    const coverDir: string | undefined = options.coverDir;
    if (coverDir !== undefined && coverDir.length > 0) {
      base.coverDir = coverDir;
    }
    const cleanup: boolean | undefined = options.cleanupExtractDir;
    if (cleanup !== undefined) {
      base.cleanupExtractDir = cleanup;
    }
    const cover: boolean | undefined = options.extractCover;
    if (cover !== undefined) {
      base.extractCover = cover;
    }
    const imageDir: string | undefined = options.imageDir;
    if (imageDir !== undefined) {
      base.imageDir = imageDir;
    }
    const extractImages: boolean | undefined = options.extractImages;
    if (extractImages !== undefined) {
      base.extractImages = extractImages;
    }
    return base;
  }
}
