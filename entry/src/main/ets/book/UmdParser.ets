/**
 * 迁移自 legado: app/src/main/java/io/legado/app/model/localBook/UmdFile.kt（3461 B）
 *   · getChapterList()      → 章节表（标题 + index + url）
 *   · getContent(chapter)   → 按章节序号取正文
 *   · upBookInfo()          → 书名 / 作者 / 分类 / 封面
 *
 * 与 Kotlin 侧的差异（关键：Kotlin 侧把解析全交给了第三方库 me.ag2s.umdlib.UmdReader）：
 *   · umdlib 是纯 JVM 库，鸿蒙侧没有等价实现且**不允许引第三方依赖**（CONVENTIONS §8），
 *     所以本文件按 UMD 文件格式自己实现读取（封面/元数据/章节偏移/章节标题/正文 zlib 块）。
 *     格式依据两份互相印证的文献：
 *       - https://www.cnblogs.com/xianghang123/archive/2010/05/19/1739023.html
 *       - https://zhuanlan.zhihu.com/p/572973436
 *     任务描述里给的「段类型字节（1=正文 2=标题 3=图片 9=章节结束 0x0c=分页）」是早期粗略说法：
 *     实测/文献一致的布局是「'#'(0x23) 分节 + 2 字节大端节类型」——
 *     0x02..0x0B 是元数据（标题/作者/年/月/日/类型/出版社/零售商/正文总长度），
 *     0x83 章节偏移、0x84 章节标题、0x81 正文结束、0x82 封面、0x0C 文件结束；
 *     正文是若干 zlib 压缩块（每块以 0x24 开头）。本文件按这个真实布局实现，
 *     同时把「1=文本 2=漫画」做成 isComic 判定（漫画型 JPG 块抽到 imageDir，写进首章 resourceUrl）。
 *   · Kotlin 侧 UTF-16LE 解码交给 JVM 的 Charset；这里手写 decodeUtf16Le()，
 *     因为鸿蒙 util.TextDecoder 对 'utf-16le' 的支持在不同版本声明不一致，手写更确定。
 *   · 章节 start/end 语义在这里是**解压后正文的字节偏移**（UMD 的章节偏移表就是这么存的），
 *     不是文件字节偏移。真正的章节正文已随解析一起产出（chapterTexts），阅读页直接取用即可。
 *   · 封面不落盘：只记 coverOffset/coverLength，字节由 readCover() 按需回读（不碰 FileUtils 写接口政策）。
 *   · 加密/DRM：UMD 没有加密机制，不做相关分支；损坏文件一律「不抛、写 error/warnings」。
 *
 * 明确不支持（写清原因）：
 *   1) 漫画型 UMD（kind = 0x02）：已支持——未引用的数据块是 JPG（不压缩），
 *      原样抽到 imageDir/umd-images/<md5>/，路径 JSON 写进首章 resourceUrl。
 *   2) UMD 的 0x87（PageOffset）段：只是给分页器推荐的显示偏移，跳过不影响正文与目录
 *      （文献亦指出「这部分不写入也能正常解析」）。
 *   3) 正文里的 HTML 标签：UMD 正文是纯文本（最多夹 `<br>`），不做 HTML 渲染，
 *      原样保留为文本（阅读器真需要 HTML 时走 Markdown/EPUB 通道）。
 */
import { fileIo as fs, ReadOptions } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { BookChapter, md5Encode16 } from '../core/BookChapter';
import { Codec } from '../utils/Codec';
import { FileUtils } from '../utils/FileUtils';
import { StringUtils } from '../utils/StringUtils';

/* ═══════════ 常量 ═══════════ */

/** 文件头：0x89 0x9B 0x9A 0xDE（按大端读是 0xDE9A9B89） */
export const UMD_MAGIC: number[] = [0x89, 0x9B, 0x9A, 0xDE];

/** 分节符，ASCII '#'；UMD 用它切分所有功能块 */
export const UMD_MARKER: number = 0x23;

/** 书籍类型：1 = 文本 */
export const UMD_KIND_TEXT: number = 0x01;
/** 书籍类型：2 = 漫画（本解析器不支持） */
export const UMD_KIND_COMIC: number = 0x02;

/* ── 功能块标识（bioask 表-1；功能块布局：'#' + 标识(2) + 未知(1) + 长度(1) + 内容） ── */

/** 0x01 文件头（内容 = 类型 1 字节 + 2 字节随机数） */
export const UMD_ID_HEADER: number = 0x01;
/** 0x02 文件标题 */
export const UMD_META_TITLE: number = 0x02;
/** 0x03 作者 */
export const UMD_META_AUTHOR: number = 0x03;
/** 0x04 出版年 */
export const UMD_META_YEAR: number = 0x04;
/** 0x05 出版月 */
export const UMD_META_MONTH: number = 0x05;
/** 0x06 出版日 */
export const UMD_META_DAY: number = 0x06;
/** 0x07 小说类型 */
export const UMD_META_GENRE: number = 0x07;
/** 0x08 出版商 */
export const UMD_META_PUBLISHER: number = 0x08;
/** 0x09 零售商 */
export const UMD_META_RETAILER: number = 0x09;
/** 0x0B 未压缩正文总长度（内容 = 4 字节小端） */
export const UMD_META_CONTENT_LENGTH: number = 0x0B;
/** 0x0C 文件结束（内容 = 4 字节文件长度） */
export const UMD_ID_FILE_END: number = 0x0C;
/** 0x81 正文结束（内容末尾是正文索引数据块的 RandVal） */
export const UMD_ID_CONTENT_END: number = 0x81;
/** 0x82 封面（内容 = JPG 类型标志 1 字节 + RandVal 4 字节） */
export const UMD_ID_COVER: number = 0x82;
/** 0x83 章节偏移（内容末尾是章节偏移数据块的 RandVal） */
export const UMD_ID_CHAPTER_OFFSETS: number = 0x83;
/** 0x84 章节标题（内容末尾是章节标题数据块的 RandVal） */
export const UMD_ID_CHAPTER_TITLES: number = 0x84;
/** 0x87 页面偏移（内容 = 字号 1 + 屏宽 1 + RandVal 4），与阅读无关，跳过 */
export const UMD_ID_PAGE_OFFSET: number = 0x87;
/** 0xF0 CDS KEY（DRM，本解析器不处理） */
export const UMD_ID_CDS_KEY: number = 0xF0;
/** 0xF1 许可证 KEY（DRM，本解析器不处理） */
export const UMD_ID_LICENSE_KEY: number = 0xF1;

/** 功能块头长度：'#'(1) + 标识(2) + 未知(1) + 长度(1) */
export const UMD_FUNC_HEADER_SIZE: number = 5;
/** 数据块头长度：0x24(1) + RandVal(4) + 长度(4) */
export const UMD_DATA_HEADER_SIZE: number = 9;

/** 正文块起始字节（数据块） */
export const UMD_BLOCK_START: number = 0x24;

/**
 * 解压后的正文里的段落分隔符 U+2029。
 * bioask 原文：「解压出来的正文中，换行字符并非 Windows 下的 \r\n，而是 0x2029」——
 * 不换成 \n 的话整章正文在阅读器里会是一整行。
 */
export const UMD_PARAGRAPH_SEP_CODE: number = 0x2029;

/** 没有章节表时的占位章节标题 *//** 没有章节表时的占位章节标题 */
export const UMD_WHOLE_BOOK_TITLE: string = '全文';

/** 章节标题为空时的兜底前缀 */
export const UMD_FALLBACK_CHAPTER_PREFIX: string = '第 ';

/** 单次解压的输出上限（64MB，防止畸形块把内存吃光） */
export const UMD_MAX_INFLATE_BYTES: number = 64 * 1024 * 1024;

/** 整本书解压后的上限（256MB） */
export const UMD_MAX_CONTENT_BYTES: number = 256 * 1024 * 1024;

/** 解压输出缓冲区的起始猜测（不够就翻倍重试） */
const INFLATE_INITIAL: number = 64 * 1024;

/** 一次解析最多记录的告警条数 */
export const UMD_MAX_WARNINGS: number = 20;

/** 分块读文件时的块大小（UMD 一般 < 10MB，1MB 块足够） */
export const UMD_READ_CHUNK: number = 1 << 20;

/* ═══════════ 选项 / 结果 ═══════════ */

/** 解压器抽象：线上实现是 @ohos.zlib，单测可注入 Node 版（接口方法一律 async） */
export interface UmdInflater {
  inflate(data: Uint8Array): Promise<Uint8Array>;
}

/**
 * @ohos.zlib 的内存解压实现。
 * 声明里 `decompressFile` 是**整包/整目录**接口（要落盘），只有 `Zip.uncompress(dest, source, sourceLen)`
 * 是内存态；输出缓冲区大小必须预知，所以按「拿不准就翻倍重试」的策略逼近。
 */
export class ZlibUmdInflater implements UmdInflater {
  async inflate(data: Uint8Array): Promise<Uint8Array> {
    if (data.length === 0) {
      return new Uint8Array(0);
    }
    const zip: zlib.Zip = zlib.createZipSync();
    const source: ArrayBuffer = toArrayBufferOf(data);
    let capacity: number = Math.max(INFLATE_INITIAL, data.length * 4);
    while (capacity <= UMD_MAX_INFLATE_BYTES) {
      const dest: ArrayBuffer = new ArrayBuffer(capacity);
      try {
        const info: zlib.ZipOutputInfo = await zip.uncompress(dest, source, data.length);
        const size: number = info.destLen > 0 ? info.destLen : capacity;
        return new Uint8Array(dest, 0, size);
      } catch (e) {
        // 输出缓冲区不够会抛 17800007；数据本身坏了则翻倍也没用，交给上层记告警
      }
      capacity = capacity * 2;
    }
    return new Uint8Array(0);
  }
}

/**
 * UMD 解析参数。全部字段必填，用 defaultOptions() 取默认值再改需要的那几项。
 */
export interface UmdParseOptions {
  /** 写入 BookChapter.bookUrl */
  bookUrl: string;
  /** 书名（参与章节虚拟 url 生成；头部元数据里有标题时以头部为准） */
  bookName: string;
  /** 注入解压器；null = 用 @ohos.zlib */
  inflater: UmdInflater | null;
  /** 整本书解压后的字节上限 */
  maxContentBytes: number;
  /** 是否顺带把每章正文解出来（false 时只出目录，省内存） */
  extractText: boolean;
  /** 漫画图片输出目录（默认 <workDir>/umd-images）；漫画型 UMD 的 JPG 块复制到这里 */
  imageDir?: string;
  /** 是否抽取漫画图片（默认 true） */
  extractImages?: boolean;
}

/** UMD 头部元数据 */
export class UmdBookInfo {
  title: string = '';
  author: string = '';
  year: string = '';
  month: string = '';
  day: string = '';
  /** 小说类型（玄幻/言情…） */
  genre: string = '';
  publisher: string = '';
  retailer: string = '';
  /** 头部声称的未压缩正文长度（字节）；仅作校验用 */
  declaredContentLength: number = 0;
  /** 书籍类型，见 UMD_KIND_* */
  kind: number = UMD_KIND_TEXT;
}

/** 解析结果。 */
export class UmdParseResult {
  /** 章节列表（已编号、已生成虚拟 url） */
  chapters: BookChapter[] = [];
  /** 头部元数据 */
  info: UmdBookInfo = new UmdBookInfo();
  /** 与 chapters 一一对应的正文（options.extractText = false 时为空数组） */
  chapterTexts: string[] = [];
  /** 解压后整本正文（UTF-16LE 解码后的字符串）；extractText = false 时为空串 */
  content: string = '';
  /** 解压后的正文字节数（章节 start/end 的坐标系） */
  contentLength: number = 0;
  /** 正文块个数 */
  blockCount: number = 0;
  /** 封面在文件里的偏移（-1 = 没有封面） */
  coverOffset: number = -1;
  /** 封面字节数（0 = 没有封面） */
  coverLength: number = 0;
  /** 是否漫画型 UMD（图片块；已支持，图片路径见 imagePaths） */
  isComic: boolean = false;
  /** 漫画型 UMD 的图片绝对路径（按出现顺序）；文本型为空 */
  imagePaths: string[] = [];
  /** 告警：块解压失败、章节表缺失、正文长度与头部不符等 */
  warnings: string[] = [];
  /** 致命错误（不抛异常，写在这里）；空串 = 成功 */
  error: string = '';
}

/* ═══════════ 字节游标 ═══════════ */

/**
 * 顺序读游标。
 * UMD 的块结构允许「读几个字节判类型 → 整块跳过」，所以只保留 peek / peekAt / skip / has
 * 这几个按块扫描需要的操作；数字字段统一用 UmdParser.u32leAt() 按绝对偏移取。
 */
class UmdCursor {
  data: Uint8Array;
  pos: number = 0;

  constructor(data: Uint8Array) {
    this.data = data;
  }

  /** 剩余字节数 */
  remaining(): number {
    return this.data.length - this.pos;
  }

  /** 后面还有 count 个字节吗 */
  has(count: number): boolean {
    return this.pos + count <= this.data.length;
  }

  /** 当前字节；越界返回 -1 */
  peek(): number {
    if (!this.has(1)) {
      return -1;
    }
    return this.data[this.pos] & 0xFF;
  }

  /** 相对当前位的第 offset 个字节；越界返回 -1 */
  peekAt(offset: number): number {
    const at: number = this.pos + offset;
    if (at < 0 || at >= this.data.length) {
      return -1;
    }
    return this.data[at] & 0xFF;
  }

  /** 跳过 count 字节（越界就停在末尾） */
  skip(count: number): void {
    this.pos += count;
    if (this.pos > this.data.length) {
      this.pos = this.data.length;
    }
  }
}

/* ═══════════ UmdParser ═══════════ */

/**
 * UMD（掌上书苑）本地书解析器。
 * 全部静态方法；不持有共享可变状态，可并发调用。失败一律写 error/warnings，不抛。
 */
export class UmdParser {
  // ────────────────────────── 对外入口 ──────────────────────────

  /** 默认参数 */
  static defaultOptions(bookUrl: string): UmdParseOptions {
    const imageDir: string = FileUtils.getPath(FileUtils.filesDir(), ['umd-images', Codec.md5(bookUrl)]);
    return {
      bookUrl: bookUrl,
      bookName: '',
      inflater: null,
      maxContentBytes: UMD_MAX_CONTENT_BYTES,
      extractText: true,
      imageDir: imageDir,
      extractImages: true
    };
  }

  /** 解析 UMD 文件（推荐入口） */
  static async parseFile(filePath: string, options: UmdParseOptions): Promise<UmdParseResult> {
    const opts: UmdParseOptions = UmdParser.normalizeOptions(options);
    const size: number = await FileUtils.getLength(filePath);
    if (size <= 0) {
      const empty: UmdParseResult = new UmdParseResult();
      empty.error = '文件为空或不存在：' + filePath;
      empty.warnings.push(empty.error);
      return empty;
    }
    const bytes: Uint8Array = await UmdParser.readWholeFile(filePath, size);
    if (bytes.length === 0) {
      const failed: UmdParseResult = new UmdParseResult();
      failed.error = '读取文件失败：' + filePath;
      failed.warnings.push(failed.error);
      return failed;
    }
    return UmdParser.parseBytes(bytes, opts);
  }

  /** 解析内存里的字节（导入预览 / 单测用） */
  static async parseBytes(bytes: Uint8Array, options: UmdParseOptions): Promise<UmdParseResult> {
    const opts: UmdParseOptions = UmdParser.normalizeOptions(options);
    const result: UmdParseResult = new UmdParseResult();
    if (bytes.length < 16) {
      result.error = '不是 UMD 文件：长度不足 16 字节';
      result.warnings.push(result.error);
      return result;
    }
    if (!UmdParser.checkMagic(bytes)) {
      result.error = '不是 UMD 文件：文件头应为 89 9B 9A DE';
      result.warnings.push(result.error);
      return result;
    }
    const cursor: UmdCursor = new UmdCursor(bytes);
    cursor.skip(4);

    // ── 引用键：功能块把「真实数据在哪」写成 4 字节 RandVal，
    //    紧跟其后的数据块头部带着同样的 RandVal（bioask 表-2/表-3）──
    let chapterOffsetKey: string = '';
    let chapterTitleKey: string = '';
    let coverKey: string = '';
    let contentIndexKey: string = '';
    let pageOffsetKeys: string[] = [];
    let bodyEnded: boolean = false;
    let sawFileEnd: boolean = false;

    const offsets: number[] = [];
    const titles: string[] = [];
    let sawOffsets: boolean = false;
    let sawTitles: boolean = false;
    const chunks: Uint8Array[] = [];
    let contentBytes: number = 0;
    let overLimit: boolean = false;

    // ── 逐块扫描：只有 0x23（功能块）与 0x24（数据块）是块起始，其余字节是填充 ──
    while (cursor.pos < bytes.length) {
      const mark: number = cursor.peek();
      if (mark === UMD_MARKER) {
        if (cursor.pos + UMD_FUNC_HEADER_SIZE > bytes.length) {
          result.warnings.push('文件尾部残留 ' + (bytes.length - cursor.pos) + ' 字节不完整的功能块');
          break;
        }
        const id: number = cursor.peekAt(1);
        const length: number = cursor.peekAt(4);
        if (length < UMD_FUNC_HEADER_SIZE || cursor.pos + length > bytes.length) {
          result.warnings.push('功能块 0x' + id.toString(16) + ' 长度字段异常（' + length + '），停止解析');
          break;
        }
        const contentStart: number = cursor.pos + UMD_FUNC_HEADER_SIZE;
        const contentEnd: number = cursor.pos + length;
        if (id === UMD_ID_HEADER) {
          // 文件头：Content = 类型(1) + 2 字节随机数
          if (contentEnd > contentStart) {
            result.info.kind = bytes[contentStart] & 0xFF;
          }
          if (result.info.kind === UMD_KIND_COMIC) {
            // 漫画型：正文是 JPG 图片块（不压缩），继续扫描把图片抽到 imageDir
            result.isComic = true;
          }
        } else if (id >= UMD_META_TITLE && id <= UMD_META_RETAILER) {
          UmdParser.applyMetaText(id, bytes, contentStart, contentEnd, result.info);
        } else if (id === UMD_META_CONTENT_LENGTH) {
          result.info.declaredContentLength =
            contentEnd - contentStart >= 4 ? UmdParser.u32leAt(bytes, contentStart) : 0;
        } else if (id === UMD_ID_CHAPTER_OFFSETS) {
          chapterOffsetKey = UmdParser.randKeyOf(bytes, contentStart, contentEnd);
        } else if (id === UMD_ID_CHAPTER_TITLES) {
          chapterTitleKey = UmdParser.randKeyOf(bytes, contentStart, contentEnd);
        } else if (id === UMD_ID_CONTENT_END) {
          contentIndexKey = UmdParser.randKeyOf(bytes, contentStart, contentEnd);
          bodyEnded = true;
        } else if (id === UMD_ID_COVER) {
          coverKey = UmdParser.randKeyOf(bytes, contentStart, contentEnd);
        } else if (id === UMD_ID_PAGE_OFFSET) {
          // Content = fontSize(1) + screenWidth(1) + BlockRandom(4)
          const key: string = UmdParser.randKeyOf(bytes, contentStart + 2, contentEnd);
          if (key.length > 0) {
            pageOffsetKeys.push(key);
          }
        } else if (id === UMD_ID_FILE_END) {
          sawFileEnd = true;
          cursor.pos = contentEnd;
          break;
        }
        cursor.pos = contentEnd;
        continue;
      }
      if (mark === UMD_BLOCK_START) {
        if (cursor.pos + UMD_DATA_HEADER_SIZE > bytes.length) {
          result.warnings.push('文件尾部残留 ' + (bytes.length - cursor.pos) + ' 字节不完整的数据块');
          break;
        }
        const randVal: string = UmdParser.randKeyOf(bytes, cursor.pos + 1, cursor.pos + 5);
        const length: number = UmdParser.u32leAt(bytes, cursor.pos + 5);
        if (length < UMD_DATA_HEADER_SIZE || cursor.pos + length > bytes.length) {
          result.warnings.push('数据块长度字段异常（' + length + '），停止解析');
          break;
        }
        const dataStart: number = cursor.pos + UMD_DATA_HEADER_SIZE;
        const dataEnd: number = cursor.pos + length;
        if (chapterOffsetKey.length > 0 && randVal === chapterOffsetKey) {
          sawOffsets = UmdParser.readChapterOffsets(bytes, dataStart, dataEnd, offsets, result.warnings);
        } else if (chapterTitleKey.length > 0 && randVal === chapterTitleKey) {
          sawTitles = UmdParser.readChapterTitles(bytes, dataStart, dataEnd, titles, result.warnings);
        } else if (coverKey.length > 0 && randVal === coverKey) {
          result.coverOffset = dataStart;
          result.coverLength = dataEnd - dataStart;
        } else if ((contentIndexKey.length > 0 && randVal === contentIndexKey)
          || pageOffsetKeys.indexOf(randVal) >= 0) {
          // 正文索引块 / 页面偏移块：与阅读无关，跳过
        } else if (!bodyEnded && !overLimit) {
          if (result.isComic) {
            // 漫画型：未被引用的数据块是 JPG 图片（不压缩），直接落盘
            if (opts.extractImages !== false && opts.imageDir !== undefined && opts.imageDir.length > 0) {
              await UmdParser.saveComicImage(bytes.subarray(dataStart, dataEnd),
                opts.imageDir, result.imagePaths.length, opts, result);
            }
          } else {
            // 文本型：未被引用的数据块是 zlib 压缩的 UTF-16LE 正文
            const block: Uint8Array = await UmdParser.inflateOrWarn(
              bytes.subarray(dataStart, dataEnd), opts, result);
            if (block.length > 0) {
              if (contentBytes + block.length > opts.maxContentBytes) {
                result.warnings.push('正文解压后超过 ' + opts.maxContentBytes + ' 字节上限，后续块已丢弃');
                overLimit = true;
              } else {
                chunks.push(block);
                contentBytes += block.length;
                result.blockCount++;
              }
            }
          }
        }
        cursor.pos = dataEnd;
        continue;
      }
      cursor.skip(1);
    }

    if (!sawFileEnd && !bodyEnded && contentBytes === 0) {
      result.warnings.push('没读到正文块，也没读到文件结束标记（0x0C）：文件可能被截断或不是文本型 UMD');
    }

    // ⑤ 拼正文 + 解码
    result.contentLength = contentBytes;
    const merged: Uint8Array = UmdParser.concat(chunks, contentBytes);
    if (opts.extractText && merged.length > 0) {
      result.content = UmdParser.decodeContent(merged, result.warnings);
    }
    if (result.info.declaredContentLength > 0 && contentBytes > 0
      && Math.abs(result.info.declaredContentLength - contentBytes) > 16) {
      result.warnings.push('正文实际解压 ' + contentBytes + ' 字节，与头部声明的 '
        + result.info.declaredContentLength + ' 字节不一致（可能截断或块损坏）');
    }

    // ⑥ 章节表（正文按偏移表的**字节**偏移切，切完再解码，中文不会被切坏）
    UmdParser.fillChapters(result, offsets, titles, sawOffsets, sawTitles, opts, merged);
    // 漫画型：抽出的 JPG 路径写进首章 resourceUrl（JSON），供上层图片通道读取；
    // 文本型 imagePaths 为空，不动 resourceUrl。
    if (result.isComic && result.imagePaths.length > 0 && result.chapters.length > 0) {
      result.chapters[0].resourceUrl = JSON.stringify(result.imagePaths);
      result.chapters[0].wordCount = StringUtils.wordCountFormat(result.imagePaths.length) + ' 图';
    }
    return result;
  }

  /** 取某一章的正文（已随 parseBytes 解出；这里只做边界处理） */
  static chapterTextAt(result: UmdParseResult, index: number): string {
    if (index < 0 || index >= result.chapterTexts.length) {
      return '';
    }
    return result.chapterTexts[index];
  }

  /**
   * 按需重读某一章正文（大书不想整本留在内存时用）。
   * 代价是重新解析一遍文件；调用方要缓存就按 chapter.url 缓存。
   */
  static async readChapterContent(
    filePath: string,
    chapter: BookChapter,
    options: UmdParseOptions
  ): Promise<string> {
    const result: UmdParseResult = await UmdParser.parseFile(filePath, options);
    if (result.error.length > 0) {
      return '';
    }
    return UmdParser.chapterTextAt(result, chapter.index);
  }

  /**
   * 漫画型 UMD 的图片块落盘：JPG 字节原样写 imageDir，路径追加到 out。
   * 图片块不带扩展名，按 FF D8 魔数判定，是 JPG 就存 .jpg，否则存 .bin。
   */
  private static async saveComicImage(
    bytes: Uint8Array, imageDir: string, index: number,
    opts: UmdParseOptions, result: UmdParseResult
  ): Promise<void> {
    if (!(await FileUtils.makeDirs(imageDir))) {
      if (result.warnings.length < 20) {
        result.warnings.push('漫画图片目录创建失败：' + imageDir);
      }
      return;
    }
    const isJpg: boolean = bytes.length >= 2 && bytes[0] === 0xff && bytes[1] === 0xd8;
    const ext: string = isJpg ? 'jpg' : 'bin';
    const dest: string = FileUtils.getPath(imageDir, ['page' + index + '.' + ext]);
    if (await FileUtils.writeBytes(dest, bytes)) {
      result.imagePaths.push(dest);
    } else if (result.warnings.length < 20) {
      result.warnings.push('漫画图片写入失败：' + dest);
    }
  }

  /** 取封面字节（按 coverOffset/coverLength 回读；没有封面返回空数组） */
  static async readCover(filePath: string, result: UmdParseResult): Promise<Uint8Array> {
    if (result.coverLength <= 0 || result.coverOffset < 0) {
      return new Uint8Array(0);
    }
    const bytes: Uint8Array = await UmdParser.readWholeFile(filePath, result.coverOffset + result.coverLength);
    if (bytes.length < result.coverOffset + result.coverLength) {
      return new Uint8Array(0);
    }
    return bytes.subarray(result.coverOffset, result.coverOffset + result.coverLength);
  }

  /** 头部魔数校验 */
  static checkMagic(bytes: Uint8Array): boolean {
    if (bytes.length < UMD_MAGIC.length) {
      return false;
    }
    for (let i = 0; i < UMD_MAGIC.length; i++) {
      if ((bytes[i] & 0xFF) !== UMD_MAGIC[i]) {
        return false;
      }
    }
    return true;
  }

  // ────────────────────────── 块内数据解析 ──────────────────────────

  /** 字符串元数据（UTF-16LE，不带结尾符） */
  private static applyMetaText(
    id: number,
    bytes: Uint8Array,
    start: number,
    end: number,
    info: UmdBookInfo
  ): void {
    if (end <= start) {
      return;
    }
    const text: string = StringUtils.trim(UmdParser.decodeUtf16Le(bytes.subarray(start, end)));
    if (id === UMD_META_TITLE) {
      info.title = text;
    } else if (id === UMD_META_AUTHOR) {
      info.author = text;
    } else if (id === UMD_META_YEAR) {
      info.year = text;
    } else if (id === UMD_META_MONTH) {
      info.month = text;
    } else if (id === UMD_META_DAY) {
      info.day = text;
    } else if (id === UMD_META_GENRE) {
      info.genre = text;
    } else if (id === UMD_META_PUBLISHER) {
      info.publisher = text;
    } else if (id === UMD_META_RETAILER) {
      info.retailer = text;
    }
  }

  /**
   * 引用键：功能块 Content 末尾的 4 字节 RandVal。
   * 转成十六进制串做 Map/比较的键（ArkTS 里 byte 数组没有值语义，字符串最稳）。
   */
  private static randKeyOf(bytes: Uint8Array, start: number, end: number): string {
    if (end - start < 4) {
      return '';
    }
    return Codec.toHex(bytes.subarray(end - 4, end));
  }

  /** 小端 4 字节（UMD 的偏移/长度字段都是小端） */
  private static u32leAt(bytes: Uint8Array, at: number): number {
    if (at + 4 > bytes.length) {
      return 0;
    }
    const b0: number = bytes[at] & 0xFF;
    const b1: number = bytes[at + 1] & 0xFF;
    const b2: number = bytes[at + 2] & 0xFF;
    const b3: number = bytes[at + 3] & 0xFF;
    return b0 + b1 * 0x100 + b2 * 0x10000 + b3 * 0x1000000;
  }

  /**
   * 章节偏移数据块：每 4 字节一个小端整数，表示该章在**解压后正文**里的起始字节偏移
   * （章数 = 内容长度 / 4）。
   */
  private static readChapterOffsets(
    bytes: Uint8Array,
    start: number,
    end: number,
    out: number[],
    warnings: string[]
  ): boolean {
    const contentLength: number = end - start;
    if (contentLength < 4) {
      warnings.push('章节偏移块长度异常（' + contentLength + ' 字节），按无章节表处理');
      return false;
    }
    const count: number = Math.trunc(contentLength / 4);
    for (let i = 0; i < count; i++) {
      out.push(UmdParser.u32leAt(bytes, start + i * 4));
    }
    if (contentLength % 4 !== 0) {
      warnings.push('章节偏移块长度不是 4 的倍数（' + contentLength + '），末尾 ' + (contentLength % 4) + ' 字节已忽略');
    }
    return out.length > 0;
  }

  /**
   * 章节标题数据块：连续重复「1 字节长度(=字符数*2) + UTF-16LE 标题内容」（bioask 表-5 的 0x84）。
   * 条数以偏移表的章数为准；万一偏移表缺失，就靠「长度字节 + 内容」的结构一路读下去。
   */
  private static readChapterTitles(
    bytes: Uint8Array,
    start: number,
    end: number,
    out: string[],
    warnings: string[]
  ): boolean {
    let pos: number = start;
    let guard: number = 0;
    while (pos < end && guard < 10000) {
      guard++;
      const length: number = bytes[pos] & 0xFF;
      if (length === 0) {
        // 空标题：占位后继续（长度字节 0 也可能是填充结束）
        out.push('');
        pos++;
        if (pos >= end) {
          break;
        }
        continue;
      }
      if (length % 2 !== 0 || pos + 1 + length > end) {
        warnings.push('章节标题块在第 ' + (out.length + 1) + ' 条处结构异常（长度字节 ' + length
          + '），后续标题已放弃');
        break;
      }
      out.push(StringUtils.trim(UmdParser.decodeUtf16Le(bytes.subarray(pos + 1, pos + 1 + length))));
      pos += 1 + length;
    }
    return out.length > 0;
  }

  /** 解压一块；失败记告警并返回空（不让整本书因为一块坏掉就没了） */
  private static async inflateOrWarn(
    compressed: Uint8Array,
    opts: UmdParseOptions,
    result: UmdParseResult
  ): Promise<Uint8Array> {
    if (compressed.length === 0) {
      return new Uint8Array(0);
    }
    const inflater: UmdInflater = opts.inflater === null ? new ZlibUmdInflater() : opts.inflater;
    try {
      const out: Uint8Array = await inflater.inflate(compressed);
      if (out.length === 0) {
        if (result.warnings.length < UMD_MAX_WARNINGS) {
          result.warnings.push('有 1 个正文块解压为空（压缩数据 ' + compressed.length + ' 字节）');
        }
        return new Uint8Array(0);
      }
      return out;
    } catch (e) {
      const err = e as Error;
      if (result.warnings.length < UMD_MAX_WARNINGS) {
        result.warnings.push('正文块解压失败：' + err.message + '（已跳过该块）');
      }
      return new Uint8Array(0);
    }
  }

  // ────────────────────────── 章节表 ──────────────────────────

  /** 偏移表 + 标题 → BookChapter[] + chapterTexts[]（正文从解压后的字节里按章切） */
  private static fillChapters(
    result: UmdParseResult,
    offsets: number[],
    titles: string[],
    sawOffsets: boolean,
    sawTitles: boolean,
    opts: UmdParseOptions,
    content: Uint8Array
  ): void {
    // 漫画型：抽出的 JPG 按文档顺序连续排列，没有「哪几张属于哪一章」的信息，
    // 强行按文本章节表切会让后续章没有图片。整本按一章处理最诚实。
    const count: number = result.isComic ? 0
      : (sawOffsets ? offsets.length : (sawTitles ? titles.length : 0));
    if (count <= 0) {
      // 没有章节表（或漫画型）：整本正文一章
      result.warnings.push(result.isComic
        ? '漫画型 UMD 按整本一章处理（图片按顺序连续显示）'
        : 'UMD 没有章节表（0x83/0x84 段缺失），整本书按一章处理');
      const whole: string = opts.extractText ? UmdParser.normalizeLineBreaks(result.content) : '';
      const chapter: BookChapter = new BookChapter();
      chapter.title = UMD_WHOLE_BOOK_TITLE;
      chapter.index = 0;
      chapter.bookUrl = opts.bookUrl;
      chapter.url = md5Encode16(UmdParser.seedOf(opts) + '0' + chapter.title);
      chapter.start = 0;
      chapter.end = result.contentLength;
      chapter.wordCount = StringUtils.wordCountFormat(StringUtils.countWords(whole));
      result.chapters.push(chapter);
      if (opts.extractText) {
        result.chapterTexts.push(whole);
      }
      return;
    }
    if (sawOffsets && !sawTitles) {
      result.warnings.push('UMD 缺少章节标题段（0x84），章节名按序号生成');
    }
    if (!sawOffsets && sawTitles) {
      result.warnings.push('UMD 缺少章节偏移段（0x83），正文无法按章切分，只给出目录');
    }
    for (let i = 0; i < count; i++) {
      const chapter: BookChapter = new BookChapter();
      const rawTitle: string = i < titles.length ? StringUtils.trim(titles[i]) : '';
      chapter.title = rawTitle.length > 0
        ? rawTitle
        : UMD_FALLBACK_CHAPTER_PREFIX + (i + 1) + ' 章';
      chapter.index = i;
      chapter.bookUrl = opts.bookUrl;
      chapter.url = md5Encode16(UmdParser.seedOf(opts) + i + chapter.title);
      const start: number = i < offsets.length ? offsets[i] : 0;
      const end: number = i + 1 < offsets.length ? offsets[i + 1] : result.contentLength;
      chapter.start = start;
      chapter.end = end >= start ? end : result.contentLength;
      let text: string = '';
      if (opts.extractText && content.length > 0) {
        text = UmdParser.sliceChapterText(content, start, chapter.end);
        result.chapterTexts.push(text);
      }
      chapter.wordCount = StringUtils.wordCountFormat(StringUtils.countWords(text));
      result.chapters.push(chapter);
    }
  }

  /**
   * 按**解压后字节偏移**切一章正文。
   * 偏移表存的是字节偏移，所以先按字节切、再按章节解码 —— 直接按字符下标切会把
   * 一个汉字的两个字节劈开（UTF-16LE 一个汉字 2 字节，字符下标与字节下标不成比例）。
   */
  private static sliceChapterText(content: Uint8Array, start: number, end: number): string {
    if (end <= start || start < 0 || start >= content.length) {
      return '';
    }
    const stop: number = Math.min(end, content.length);
    return UmdParser.normalizeLineBreaks(UmdParser.decodeUtf16Le(content.subarray(start, stop)));
  }

  // ────────────────────────── 编解码 ──────────────────────────

  /**
   * UTF-16LE 字节 → 字符串。
   * 不引 util.TextDecoder：鸿蒙各版本对 'utf-16le' 的声明不一致，手写更确定
   * （代理对天然按两个 code unit 拼回，与 JS 字符串模型一致）。
   */
  static decodeUtf16Le(bytes: Uint8Array): string {
    if (bytes.length < 2) {
      return '';
    }
    let start: number = 0;
    // 跳过 BOM
    if ((bytes[0] & 0xFF) === 0xFF && (bytes[1] & 0xFF) === 0xFE) {
      start = 2;
    }
    let out: string = '';
    for (let i = start; i + 1 < bytes.length; i += 2) {
      const code: number = (bytes[i] & 0xFF) | ((bytes[i + 1] & 0xFF) << 8);
      if (code === 0) {
        continue; // 正文里的 NUL 没有意义
      }
      out += String.fromCharCode(code);
    }
    return out;
  }

  /**
   * 正文解码：正常是 UTF-16LE；少数工具写 UTF-8，用「奇数位 NUL 比例」判定后兜底，
   * 并在 warnings 里说明用了哪种（不然用户只会看到乱码而不知道原因）。
   */
  private static decodeContent(bytes: Uint8Array, warnings: string[]): string {
    if (UmdParser.looksLikeUtf16Le(bytes)) {
      let text: string = UmdParser.decodeUtf16Le(bytes);
      text = UmdParser.normalizeLineBreaks(text);
      return text;
    }
    warnings.push('正文不是 UTF-16LE（奇数位几乎没有 0x00），按 UTF-8 解码');
    const text: string = Codec.utf8String(bytes);
    return UmdParser.normalizeLineBreaks(text);
  }

  /**
   * 判断正文是不是 UTF-16LE。
   * 只看「奇数位是否 0x00」在纯中文正文上会失效（汉字的两个字节都不是 0），
   * 所以按**码元是否有意义**打分：落在 ASCII / 常用标点 / CJK / 全角 / 代理对区间里的比例
   * ≥ 85% 就按 UTF-16LE；否则若整体是合法 UTF-8 就按 UTF-8（少数工具确实这么写）。
   */
  private static looksLikeUtf16Le(bytes: Uint8Array): boolean {
    const limit: number = Math.min(bytes.length, 8192);
    if (limit < 4) {
      return true;
    }
    const units: number = Math.trunc(limit / 2);
    let plausible: number = 0;
    for (let i = 0; i < units; i++) {
      const code: number = (bytes[i * 2] & 0xFF) | ((bytes[i * 2 + 1] & 0xFF) << 8);
      if (UmdParser.isPlausibleCodeUnit(code)) {
        plausible++;
      }
    }
    const ratio: number = units === 0 ? 1 : plausible / units;
    if (ratio >= 0.85) {
      return true;
    }
    // 码元多半讲不通：再看是不是合法 UTF-8（合法就认 UTF-8，否则仍按 UTF-16LE 硬解）
    return !Codec.isValidUtf8(bytes.subarray(0, limit));
  }

  /** 一个 UTF-16 码元是否像正文里的字符（用于编码判定） */
  private static isPlausibleCodeUnit(code: number): boolean {
    if (code === 0x09 || code === 0x0A || code === 0x0D) {
      return true;
    }
    if (code >= 0x20 && code <= 0x7E) {
      return true;
    }
    if (code >= 0xA0 && code <= 0x24F) {
      return true;
    }
    if (code >= 0x2000 && code <= 0x206F) {
      // 通用标点（含 U+2029 段落分隔符、弯引号、破折号）
      return true;
    }
    if (code >= 0x2E80 && code <= 0x303F) {
      // CJK 部首 + 中日韩标点（、。「」等）
      return true;
    }
    if (code >= 0x3040 && code <= 0x9FFF) {
      // 假名 + CJK 基本区
      return true;
    }
    if (code >= 0xD800 && code <= 0xDFFF) {
      // 代理对（emoji 等）
      return true;
    }
    if (code >= 0xF900 && code <= 0xFAFF) {
      return true;
    }
    return code >= 0xFF00 && code <= 0xFFEF;
  }

  /**
   * 换行归一：UMD 正文用 U+2029 当换行（bioask 的原文结论），个别工具写 \r\n；
   * 统一成 \n，并把 3 个以上连续换行折成 1 个空行。
   */
  private static normalizeLineBreaks(text: string): string {
    let s: string = text.replace(/\u2029/g, '\n');
    s = s.replace(/\u2028/g, '\n');
    s = s.replace(/\r\n?/g, '\n');
    s = s.replace(/\n{3,}/g, '\n\n');
    return StringUtils.trim(s);
  }

  // ────────────────────────── 内部工具 ──────────────────────────

  /** 分块读整个文件（大文件也不一次性申请 ArrayBuffer） */
  private static async readWholeFile(filePath: string, expectedSize: number): Promise<Uint8Array> {
    const size: number = expectedSize > 0 ? expectedSize : await FileUtils.getLength(filePath);
    if (size <= 0) {
      return new Uint8Array(0);
    }
    const out: Uint8Array = new Uint8Array(size);
    const file: fs.File = await fs.open(filePath, fs.OpenMode.READ_ONLY);
    try {
      let pos: number = 0;
      while (pos < size) {
        const want: number = Math.min(UMD_READ_CHUNK, size - pos);
        const buffer: ArrayBuffer = new ArrayBuffer(want);
        const readOptions: ReadOptions = { offset: pos, length: want };
        const readLen: number = await fs.read(file.fd, buffer, readOptions);
        if (readLen <= 0) {
          break;
        }
        out.set(new Uint8Array(buffer, 0, readLen), pos);
        pos += readLen;
      }
      return pos === size ? out : out.subarray(0, pos);
    } finally {
      try {
        await fs.close(file);
      } catch (e) {
        // 忽略
      }
    }
  }

  /** 拼接块（按已知总长一次分配） */
  private static concat(chunks: Uint8Array[], total: number): Uint8Array {
    if (total <= 0) {
      return new Uint8Array(0);
    }
    const out: Uint8Array = new Uint8Array(total);
    let offset: number = 0;
    for (let i = 0; i < chunks.length; i++) {
      const chunk: Uint8Array = chunks[i];
      out.set(chunk, offset);
      offset += chunk.length;
    }
    return subarrayOf(out, offset);
  }

  /** 章节虚拟 url 的种子（书名优先） */
  private static seedOf(opts: UmdParseOptions): string {
    return opts.bookName.length > 0 ? opts.bookName : opts.bookUrl;
  }

  /** 参数归一化 */
  private static normalizeOptions(options: UmdParseOptions): UmdParseOptions {
    const base: UmdParseOptions = UmdParser.defaultOptions(
      options === null || options === undefined ? '' : options.bookUrl
    );
    if (options === null || options === undefined) {
      return base;
    }
    base.bookName = options.bookName === undefined || options.bookName === null ? '' : options.bookName;
    base.inflater = options.inflater === undefined ? null : options.inflater;
    base.maxContentBytes = options.maxContentBytes !== undefined && options.maxContentBytes > 0
      ? options.maxContentBytes : UMD_MAX_CONTENT_BYTES;
    base.extractText = options.extractText !== false;
    base.imageDir = options.imageDir === undefined ? '' : options.imageDir;
    base.extractImages = options.extractImages !== false;
    return base;
  }

}

/** Uint8Array → ArrayBuffer（zlib 只吃 ArrayBuffer；必须复制，view 的 buffer 可能带偏移） */
function toArrayBufferOf(data: Uint8Array): ArrayBuffer {
  const buffer: ArrayBuffer = new ArrayBuffer(data.length);
  const view: Uint8Array = new Uint8Array(buffer);
  view.set(data);
  return buffer;
}

/** subarray 的小包装（避免在表达式里直接 subarray 产生共享视图的误用） */
function subarrayOf(data: Uint8Array, length: number): Uint8Array {
  if (length >= data.length) {
    return data;
  }
  return data.subarray(0, length);
}
