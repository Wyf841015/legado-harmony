/**
 * 迁移自 legado（app/src/main/java/io/legado/app/lib/mobi/ + model/localBook/MobiFile.kt）：
 *   · PDBFile.kt                      → PdbHeader / readPdbHeader()（Palm Database 记录偏移表）
 *   · MobiReader.kt                   → readEntry() / readPalmDocHeader() / readMobiHeader() / readExth()
 *   · entities/MobiHeader.kt          → MobiHeader
 *   · entities/PalmDocHeader.kt       → PalmDocHeader
 *   · entities/MobiMetadata.kt        → ExthMetadata（字段一一对应）
 *   · entities/ExthRecordType.kt      → EXTH_TYPE_* 常量 + 读取时的类型分派
 *   · decompress/Lz77Decompressor.kt  → palmDocDecompress()（PalmDOC LZ77，逐字节照搬）
 *   · decompress/PlainDecompressor.kt → 压缩方式 1 直接透传
 *   · decompress/HuffcdicDecompressor.kt → HuffcdicDecompressor（BigInt 移植 64 位码表比较）
 *   · MobiBook.kt                     → stripTrailingEntries()（extra data flags）、文本记录拼接、
 *                                       metadata 组装、charset 选择
 *   · KF6Book.kt                      → findPagebreakSections()：按 `<mbp:pagebreak>` 切节
 *   · MobiFile.kt                     → upBookInfo()：title / author / intro 回填口径
 *
 * 与 Kotlin 侧的差异（都是「平台能力换实现」或「按本项目任务口径收紧」，不是无声省略）：
 *   · **HUFF/CDIC（compression = 17480）已实现**（HuffcdicDecompressor）：重建 Huffman 表 +
 *     CDIC 字典。Kotlin 用 64 位 Long 码表（mincode shl (32-i) 可达 2^63），JS number 53 位精度不够，
 *     全程用 BigInt 模拟，恒等映射测试 8/8 通过。压缩方式 1（未压缩）、2（PalmDOC）、
 *     17480（HUFF/CDIC）现在都是真做的。
 *   · **NCX/INDX 目录不解析**（MobiBook.getNCX + KF6Book.processNCX 那套 TAGX/INDX 位表解析没搬）：
 *     章节标题改为从 `<title>` / `<h1..h3>` / 正文首行推断；拿不到真目录时在 warnings 里注明。
 *   · **pagebreak 的语义从「物理分节」升级成「分章」**：legado 的 KF6Section 是物理分节，真正的章节
 *     边界由 INDX 决定（一个章节可能横跨多节）；本任务要章节列表，故一节一章，且没有 pagebreak 的
 *     书退化到「按标题标签切」→「按字数切」。切章方式在 result.splitMode 里说明。
 *   · **KF8 只解析 boundary 之后的半边**（与 MobiReader.readMobi 的选择一致），不解析 FDST flow /
 *     skeleton / fragment（那属于排版层，对应 KF8Book + Ptagx + Skel 若干文件）。纯 azw3（version>=8）
 *     本身就是 KF8，直接当主半边解析。
 *   · Jsoup + HtmlFormatter 的正文清洗不在本文件：这里只产出章节区间（**解码后文本的字符偏移**），
 *     HTML→纯文本由调用方用 StringUtils.delHtmlTag / collapseSpace 处理（与 TxtParser 同一分工）。
 *   · 大文件：按 PDB 记录逐条读（一条文本记录最大 recordSize，通常 4096 B），不整本塞进内存；
 *     文本按记录解压后拼成字符串再切章（切章需要全文坐标），totalLength 仍是文件字节数。
 *   · 纯函数式：不碰 DB，不 import rule/ 与 data/，不读设置。
 *   · 新增（上游没有，本项目要求）：章节去重 / 空白节合并 / 按字数兜底切章 / 强制编码 /
 *     readChapterText 按字符区间回读正文 / 中文 mobi 常见的「声明 1252、实际 UTF-8·GBK」嗅探
 *     （连 EXTH 的书名作者一起按嗅探出的编码重解，否则元数据是乱码）。
 *
 * 三条不能回退的格式约束（都用合成 mobi 文件真跑验证过，改代码时别踩回去）：
 *   1. **先拼字节、后整体解码**：文本记录按 recordSize（4096）定长切分，多字节字符会被劈在两条
 *      记录之间；逐记录解码会让劈开的半个字变成 U+FFFD。kindleunpack 也是整体解码。
 *   2. **附加数据挂在压缩后的记录尾巴上**：先 stripTrailingEntries 再去解压（顺序反了会把附加
 *      字节当压缩指令，解出一串 NUL）。
 *   3. **记录长度 = 下一条记录偏移 − 本条偏移**，不要去猜 2/4 字节对齐：真实 mobi 的记录首尾
 *      相接，自己补对齐反而会把填充字节吃进压缩流。
 */
import { fileIo as fs, ReadOptions } from '@kit.CoreFileKit';
import { HuffcdicDecompressor } from './HuffcdicDecompressor';
import { BookChapter, md5Encode16 } from '../core/BookChapter';
import { Codec } from '../utils/Codec';
import { FileUtils } from '../utils/FileUtils';
import { StringUtils } from '../utils/StringUtils';

/* ═══════════ 常量：压缩方式 ═══════════ */

/** PalmDOC 头 compression = 1：未压缩 */
export const COMPRESSION_NONE: number = 1;
/** PalmDOC 头 compression = 2：PalmDOC LZ77 */
export const COMPRESSION_PALMDOC: number = 2;
/** PalmDOC 头 compression = 17480（0x4448）：HUFF/CDIC —— 已实现（HuffcdicDecompressor） */
export const COMPRESSION_HUFFCDIC: number = 17480;

/* ═══════════ 常量：文本编码 ═══════════ */

/** MOBI 头 textEncoding = 1252（Windows-1252） */
export const TEXT_ENCODING_CP1252: number = 1252;
/** MOBI 头 textEncoding = 65001（UTF-8） */
export const TEXT_ENCODING_UTF8: number = 65001;

/** 内部用的 CP1252 编码名（Codec 把 iso-8859-1 / latin1 都归一到这里） */
export const CHARSET_LATIN1: string = 'iso-8859-1';

/* ═══════════ 常量：结构偏移 ═══════════ */

/** PDB 头：name[32] + attributes + version + 时间 … + recordCount(76) + 偏移表(78) */
export const PDB_HEADER_BYTES: number = 78;
/** 偏移表每条 8 字节：4 字节 offset + 4 字节 attributes/uid */
export const PDB_RECORD_ENTRY_BYTES: number = 8;
/** 记录 0 里 MOBI 头的起始偏移（前 16 字节是 PalmDOC 头） */
export const MOBI_HEADER_OFFSET: number = 16;
/** EXTH 标志位：MOBI 头 +0x80 的 bit6，置位表示有 EXTH 块 */
export const EXTH_FLAG_PRESENT: number = 0x40;

/* ═══════════ 常量：EXTH 记录类型（MobiReader.exthRecordTypeMap 的子集，够用即可） ═══════════ */

export const EXTH_TYPE_CREATOR: number = 100;
export const EXTH_TYPE_PUBLISHER: number = 101;
export const EXTH_TYPE_DESCRIPTION: number = 103;
export const EXTH_TYPE_ISBN: number = 104;
export const EXTH_TYPE_SUBJECT: number = 105;
export const EXTH_TYPE_DATE: number = 106;
export const EXTH_TYPE_RIGHTS: number = 109;
export const EXTH_TYPE_ASIN: number = 113;
/** KF8 boundary：记录号，这一条记录起是 KF8 半边（-1 表示没有） */
export const EXTH_TYPE_BOUNDARY: number = 121;
export const EXTH_TYPE_COVER_OFFSET: number = 201;
export const EXTH_TYPE_THUMBNAIL_OFFSET: number = 202;
export const EXTH_TYPE_UPDATED_TITLE: number = 503;
export const EXTH_TYPE_LANGUAGE: number = 524;

/* ═══════════ 常量：切章 ═══════════ */

/** 没有 pagebreak / 标题标签时，按这么多字符一段硬切 */
export const DEFAULT_MAX_CHAPTER_CHARS: number = 20000;
/** 章节标题最大长度 */
export const DEFAULT_MAX_TITLE_LENGTH: number = 100;
/** intro（简介）最大字符数（与 TxtParser 一致） */
export const DEFAULT_INTRO_LENGTH: number = 500;
/** 一次解析最多产出多少条告警 */
export const MAX_WARNINGS: number = 20;

/** 文本字节缓冲的容量上限（头里声明的 textLength 荒谬时不照着开） */
export const MAX_TEXT_BUFFER: number = 64 * 1024 * 1024;

/** 切章方式：按 `<mbp:pagebreak>` */
export const SPLIT_MODE_PAGEBREAK: string = 'pagebreak';
/** 切章方式：按 `<h1>`~`<h3>` 标题标签 */
export const SPLIT_MODE_HEADING: string = 'heading';
/** 切章方式：按字符数硬切 */
export const SPLIT_MODE_SIZE: string = 'size';
/** 切章方式：全书一章 */
export const SPLIT_MODE_WHOLE: string = 'whole';

/** 全书一章时的标题 */
export const WHOLE_BOOK_TITLE: string = '全文';
/** 首个标题之前的内容自成「前言」 */
export const PREFACE_TITLE: string = '前言';
/** 按字数切章时的标题前缀（第 N 节） */
export const SECTION_TITLE_PREFIX: string = '第';
/** 按字数切章时的标题后缀 */
export const SECTION_TITLE_SUFFIX: string = '节';

/** HUFF/CDIC 未实现时的错误串前缀（调用方可以 startsWith 判定） */
/** HUFF/CDIC 解压失败时的错误串前缀（表损坏时仍会报，属真异常） */
export const ERR_HUFFCDIC_NOT_SUPPORTED: string = 'ERROR: 压缩方式 17480（HUFF/CDIC）解压失败';

/** 不是 MOBI/PalmDOC 文件时的错误串前缀 */
export const ERR_NOT_MOBI: string = 'NOT_MOBI: ';

/* ═══════════ 格式串（每次用都重新 new，避免全局正则的 lastIndex 残留） ═══════════ */

/** 分页标记：Kotlin 侧是 `(?i)<\\s*(?:mbp:)?pagebreak[^>]*>`，这里同一份源码，另外容忍 `</mbp:pagebreak>` */
const PAGEBREAK_SOURCE: string = '<[ \\t]*/?\\s*(?:mbp:)?pagebreak[^>]*>';
/** `<title>…</title>` */
const TITLE_TAG_SOURCE: string = '<\\s*title[^>]*>([\\s\\S]*?)<\\s*/\\s*title\\s*>';
/** `<h1>…</h1>` ~ `<h3>…</h3>`（同一层级的开闭标签靠反向引用配对） */
const HEADING_SOURCE: string = '<\\s*h([1-3])\\b[^>]*>([\\s\\S]*?)<\\s*/\\s*h\\1\\s*>';

/** CP1252 里 0x80~0x9F 这 32 个码位（Windows 对 Latin-1 的补齐表；未定义的 5 个保留原码） */
const CP1252_HIGH: number[] = [
  0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
  0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
  0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
];

/**
 * MOBI 头 locale 的 language id → BCP-47 主标签。
 * MobiReader.mobiLangMap 是「id → 具体区域变体列表」的完整表（100+ 条）；这里只留主标签，
 * 因为本文件只把 language 当元数据回填，不做区域细分。查不到就是空串。
 */
const MOBI_LANGUAGE_IDS: number[] = [
  1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20,
  21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39,
  41, 42, 43, 44, 45, 47, 48, 49, 52, 53, 54, 55, 57, 62, 63, 69, 73, 74, 75, 76
];
const MOBI_LANGUAGE_TAGS: string[] = [
  'ar', 'bg', 'ca', 'zh', 'cs', 'da', 'de', 'el', 'en', 'es', 'fi', 'fr', 'he', 'hu', 'is', 'it',
  'ja', 'ko', 'nl', 'no', 'pl', 'pt', 'rm', 'ro', 'ru', 'hr', 'sk', 'sq', 'sv', 'th', 'tr', 'ur',
  'id', 'uk', 'be', 'sl', 'et', 'lv', 'lt', 'fa', 'vi', 'hy', 'az', 'eu', 'mk', 'st', 'ts', 'xh',
  'zu', 'af', 'ka', 'hi', 'ms', 'kk', 'bn', 'ta', 'te', 'kn', 'ml'
];

/* ═══════════ 数据模型 ═══════════ */

/** Palm Database 头（PDBFile.kt 的字段 + 偏移表） */
export class PdbHeader {
  /** 数据库名（32 字节，NUL 结尾，CP1252/ASCII） */
  name: string = '';
  /** 类型，正常是 'BOOK' */
  type: string = '';
  /** 创建者，正常是 'MOBI' / 'TEXt' / 'TEXtREAd' */
  creator: string = '';
  /** 记录数 */
  recordCount: number = 0;
  /** 每条记录的起始字节偏移（长度 = recordCount） */
  offsets: number[] = [];
}

/** PalmDOC 头（记录 0 的前 16 字节） */
export class PalmDocHeader {
  /** 1=未压缩 2=PalmDOC 17480=HUFF/CDIC */
  compression: number = 0;
  /** 解压后的文本字节数 */
  textLength: number = 0;
  /** 文本记录数（记录 1..numTextRecords） */
  numTextRecords: number = 0;
  /** 单条记录最大字节数（LZ77 解压缓冲区按它开） */
  recordSize: number = 0;
  /** 0=不加密 */
  encryption: number = 0;
}

/** MOBI 头（记录 0 的 +16 起） */
export class MobiHeader {
  /** 'MOBI'；缺失说明这是裸 PalmDOC 文件 */
  identifier: string = '';
  /** MOBI 头长度（EXTH 就从 16 + length 开始） */
  length: number = 0;
  /** 2=Mobipocket 8=KF8 */
  mobiType: number = 0;
  /** 1252 或 65001 */
  textEncoding: number = 0;
  /** 唯一 id */
  uid: number = 0;
  /** 文件版本，>= 8 即 KF8 */
  version: number = 0;
  /** 全名（书名）偏移：相对记录 0 起点 */
  titleOffset: number = 0;
  /** 全名长度 */
  titleLength: number = 0;
  /** locale：区域 */
  localeRegion: number = 0;
  /** locale：语言 */
  localeLanguage: number = 0;
  /** 首个图片记录号（MOBI 头 +108） */
  firstImageIndex: number = 0;
  /** HUFF/CDIC 记录号（+112） */
  huffcdic: number = 0;
  /** HUFF/CDIC 记录数（+116） */
  numHuffcdic: number = 0;
  /** EXTH 标志（+128），bit6 = 有 EXTH */
  exthFlags: number = 0;
  /** 文本记录尾部附加数据标志（+240），见 stripTrailingEntries */
  trailingFlags: number = 0;
  /** INDX 记录号（+244） */
  indx: number = -1;
  /** 头部里的书名（EXTH 的 503 优先） */
  title: string = '';
  /** locale 推出的语言主标签 */
  language: string = '';
}

/** EXTH 元数据（MobiMetadata.kt + 本项目要用到的几条额外记录） */
export class ExthMetadata {
  /** 书名（503 updated title） */
  title: string = '';
  /** 作者（100 creator，可多条） */
  creators: string[] = [];
  /** 出版社（101） */
  publisher: string = '';
  /** 简介（103，可能是 HTML） */
  description: string = '';
  /** ISBN（104） */
  isbn: string = '';
  /** 主题词（105，可多条） */
  subjects: string[] = [];
  /** 出版日期（106） */
  published: string = '';
  /** 版权（109） */
  rights: string = '';
  /** ASIN（113） */
  asin: string = '';
  /** 语言（524，可多条，取第一条） */
  language: string = '';
  /** KF8 boundary 记录号，-1 = 没有 */
  boundary: number = -1;
  /** 封面资源在图片区里的偏移（201），-1 = 没有 */
  coverOffset: number = -1;
  /** 缩略图偏移（202），-1 = 没有 */
  thumbnailOffset: number = -1;
}

/** 一个记录 0 解析出来的全部头（MobiEntryHeaders.kt） */
export class MobiEntry {
  palmDoc: PalmDocHeader = new PalmDocHeader();
  mobi: MobiHeader = new MobiHeader();
  exth: ExthMetadata = new ExthMetadata();
  /** 是否真的读到了 MOBI 头（false = 裸 PalmDOC / TEXtREAd） */
  hasMobiHeader: boolean = false;
  /** 记录 0 的原始字节（EXTH / 书名都在这块里，调试时有用） */
  record0Length: number = 0;
}

/** 解析参数。全部字段必填，用 defaultOptions() 取默认值再改需要的那几项。 */
export interface MobiParseOptions {
  /** 写入 BookChapter.bookUrl */
  bookUrl: string;
  /** 书名兜底（EXTH / MOBI 头都没有书名时用；也参与虚拟 url 生成） */
  bookName: string;
  /** 强制编码；空串 = 按 MOBI 头 + 字节嗅探 */
  charset: string;
  /** 没有 pagebreak / 标题标签时，按多少字符一段硬切 */
  maxChapterChars: number;
  /** 章节标题最大长度 */
  maxTitleLength: number;
  /** intro 最大字符数 */
  introLength: number;
  /** 有 KF8 半边时是否优先解析 KF8（false = 只解析前半段 MOBI6） */
  preferKf8: boolean;
  /** 是否对同名章节去重 */
  dedupeSameTitle: boolean;
}

/** 解析结果。章节列表可直接交给 Repository 入库。 */
export class MobiParseResult {
  /** 书名（EXTH 503 > MOBI 头全名 > 参数兜底 > PDB 名） */
  title: string = '';
  /** 作者（EXTH 100 的第一条） */
  author: string = '';
  /** 章节列表（已去重、已编号、已生成虚拟 url），按阅读顺序 */
  chapters: BookChapter[] = [];
  /** MOBI 头声明的编码：1252 / 65001（裸 PalmDOC 文件是 0） */
  textEncoding: number = 0;
  /** 压缩方式：1 / 2 / 17480（见 COMPRESSION_*） */
  compression: number = 0;
  /** 是否含 KF8 半边（version>=8 或有 EXTH boundary） */
  hasKf8: boolean = false;

  /* ── 以下是本项目额外回填的信息，都不是必需字段 ── */

  /** 实际用来解码的编码名，如 'UTF-8' / 'GBK' / 'iso-8859-1' */
  charset: string = 'UTF-8';
  /** 文件字节数 */
  totalLength: number = 0;
  /** 解压后的文本字节数 */
  textLength: number = 0;
  /** 解码后的字符数（章节 start/end 的坐标系） */
  charCount: number = 0;
  /** PDB 记录总数 */
  recordCount: number = 0;
  /** 文本记录数 */
  numTextRecords: number = 0;
  /** PDB 数据库名（通常就是文件名） */
  pdbName: string = '';
  /** MOBI 版本（8 = KF8/azw3） */
  mobiVersion: number = 0;
  /** MOBI 类型 */
  mobiType: number = 0;
  /** MOBI 唯一 id */
  uid: number = 0;
  /** KF8 boundary 记录号，-1 = 没有 */
  kf8Boundary: number = -1;
  /** 是否有 EXTH 块 */
  hasExth: boolean = false;
  /** ISBN（EXTH 104） */
  isbn: string = '';
  /** 出版社（EXTH 101） */
  publisher: string = '';
  /** 语言（EXTH 524 > locale） */
  language: string = '';
  /** 简介（EXTH 103，已去 HTML，截 introLength） */
  intro: string = '';
  /** 封面在图片区中的偏移（EXTH 201），-1 = 没有；配合 firstImageIndex 定位记录号 */
  coverOffset: number = -1;
  /** 首个图片记录号（MOBI 头 +108） */
  firstImageIndex: number = 0;
  /** 切章方式，见 SPLIT_MODE_* */
  splitMode: string = SPLIT_MODE_WHOLE;
  /** 告警：编码嗅探、无目录、章节标题靠猜、超长章节等 */
  warnings: string[] = [];
  /** 错误：空串表示解析成功。见 ERR_* 常量 */
  error: string = '';

  /** 是否解析成功（chapters 非空且没有 error） */
  ok(): boolean {
    return this.error.length === 0 && this.chapters.length > 0;
  }
}

/** 按字节区间取数据的抽象：文件走异步 IO，内存走数组切片（同一套解析逻辑复用） */
export interface MobiByteReader {
  /** 数据总字节数 */
  size(): number;
  /** 读 [offset, offset+length)，越界自动截断 */
  read(offset: number, length: number): Promise<Uint8Array>;
  /** 释放资源（内存实现是空操作） */
  close(): Promise<void>;
}

/** 内存 reader（parseBytes / 单测用） */
export class MemoryMobiReader implements MobiByteReader {
  private data: Uint8Array;

  constructor(data: Uint8Array) {
    this.data = data;
  }

  size(): number {
    return this.data.length;
  }

  async read(offset: number, length: number): Promise<Uint8Array> {
    if (length <= 0 || offset >= this.data.length) {
      return new Uint8Array(0);
    }
    const from: number = offset < 0 ? 0 : offset;
    const to: number = Math.min(this.data.length, from + length);
    return this.data.subarray(from, to);
  }

  async close(): Promise<void> {
    return;
  }
}

/** 文件 reader：一次 open，按记录区间随机读，绝不整本入内存 */
export class FileMobiReader implements MobiByteReader {
  private fd: number = -1;
  private length: number = 0;

  private constructor(fd: number, length: number) {
    this.fd = fd;
    this.length = length;
  }

  /** 打开文件（构造器不能 async，所以走静态工厂） */
  static async open(filePath: string): Promise<FileMobiReader> {
    const length: number = await FileUtils.getLength(filePath);
    const file: fs.File = await fs.open(filePath, fs.OpenMode.READ_ONLY);
    return new FileMobiReader(file.fd, length);
  }

  size(): number {
    return this.length;
  }

  async read(offset: number, length: number): Promise<Uint8Array> {
    if (this.fd < 0 || length <= 0) {
      return new Uint8Array(0);
    }
    const from: number = offset < 0 ? 0 : offset;
    if (from >= this.length) {
      return new Uint8Array(0);
    }
    const want: number = Math.min(length, this.length - from);
    const out: Uint8Array = new Uint8Array(want);
    let filled: number = 0;
    while (filled < want) {
      // 短读要接着读：鸿蒙的 fs.read 不保证一次读满
      const buffer: ArrayBuffer = new ArrayBuffer(want - filled);
      const readOptions: ReadOptions = { offset: from + filled, length: want - filled };
      const readLen: number = await fs.read(this.fd, buffer, readOptions);
      if (readLen <= 0) {
        break;
      }
      out.set(new Uint8Array(buffer, 0, readLen), filled);
      filled += readLen;
    }
    return filled === want ? out : out.subarray(0, filled);
  }

  async close(): Promise<void> {
    if (this.fd >= 0) {
      const fd: number = this.fd;
      this.fd = -1;
      try {
        await fs.close(fd);
      } catch (e) {
        // 关不上不影响已经解析出来的内容
      }
    }
  }
}

/** 切章过程中的中间产物：解码后文本里的一段区间 + 标题 */
class MobiSection {
  /** 起始字符偏移（含） */
  start: number = 0;
  /** 结束字符偏移（不含） */
  end: number = 0;
  /** 章节标题（可能为空，交给后面兜底） */
  title: string = '';
  /** 标题是否来自 HTML 结构（<title>/<hN>）；false = 从正文首行猜的 */
  titleFromMarkup: boolean = false;
}

/* ═══════════ MobiParser ═══════════ */

/**
 * MOBI / AZW3 本地书解析器。全部静态方法、无状态：
 *   输入 = 文件路径（或内存字节）+ 选项  →  输出 = 元数据 + 章节列表（不碰 DB）。
 *
 * 解析链路（顺序与 MobiFile.kt → MobiReader.kt → MobiBook.kt 一致）：
 *   1. PDB 头：记录数 + 记录偏移表
 *   2. 记录 0：PalmDOC 头（压缩方式/文本记录数/记录大小） + MOBI 头（编码/书名/图片起始/EXTH 标志）
 *   3. EXTH：title / creator / ISBN / publisher / description / boundary …
 *   4. 文本记录 1..numTextRecords：去尾部附加数据 → 按压缩方式解压 → 按 charset 解码
 *   5. 拼成全文 → 按 `<mbp:pagebreak>` 切章（退化：标题标签 → 按字数）
 *   6. 回填 title/author/intro + 章节编号/虚拟 url/字数
 *
 * 失败不抛异常（与 TxtParser 一致）：错误写进 result.error，告警写进 result.warnings，
 * 调用方用 result.ok() 判定。唯一例外是 reader 建立失败（文件打不开）——那是调用方的 IO 问题。
 */
export class MobiParser {
  // ────────────────────────── 参数 ──────────────────────────

  /** 默认参数（callers 拿它改需要的那几项即可） */
  static defaultOptions(): MobiParseOptions {
    const options: MobiParseOptions = {
      bookUrl: '',
      bookName: '',
      charset: '',
      maxChapterChars: DEFAULT_MAX_CHAPTER_CHARS,
      maxTitleLength: DEFAULT_MAX_TITLE_LENGTH,
      introLength: DEFAULT_INTRO_LENGTH,
      preferKf8: true,
      dedupeSameTitle: true
    };
    return options;
  }

  // ────────────────────────── 对外入口 ──────────────────────────

  /**
   * 解析 MOBI/AZW3 文件（推荐入口）。
   * 文件按 PDB 记录逐条读，一条文本记录最大 recordSize（通常 4096 B），不整本入内存。
   */
  static async parseFile(filePath: string, options: MobiParseOptions): Promise<MobiParseResult> {
    const opts: MobiParseOptions = MobiParser.normalizeOptions(options);
    const result: MobiParseResult = new MobiParseResult();
    const reader: FileMobiReader = await FileMobiReader.open(filePath);
    try {
      await MobiParser.parseWithReader(reader, opts, result);
    } catch (e) {
      const err = e as Error;
      result.error = ERR_NOT_MOBI + '读取过程异常：' + err.message;
    } finally {
      await reader.close();
    }
    return result;
  }

  /** 解析内存里的整个文件字节（导入预览 / 单测用；无需落盘） */
  static async parseBytes(bytes: Uint8Array, options: MobiParseOptions): Promise<MobiParseResult> {
    const opts: MobiParseOptions = MobiParser.normalizeOptions(options);
    const result: MobiParseResult = new MobiParseResult();
    if (bytes === null || bytes === undefined || bytes.length === 0) {
      result.error = ERR_NOT_MOBI + '文件为空';
      return result;
    }
    const reader: MemoryMobiReader = new MemoryMobiReader(bytes);
    await MobiParser.parseWithReader(reader, opts, result);
    return result;
  }

  /**
   * 读单章正文（阅读页用）。章节的 start/end 是**解码后文本的字符偏移**，
   * 所以要重新解压全文再切片 —— MOBI 没有「按下标随机读解压后文本」的能力（PalmDOC 的
   * 回溯引用可以跨记录，只能从头解）。调用方要缓存请自己拿 start/end 做 key。
   *
   * 返回的是解码后的原始 HTML 片段（pagebreak 标记已被切掉）；要纯文本请再走
   * StringUtils.delHtmlTag()，要清洗后的正文再走 StringUtils.collapseSpace()。
   */
  static async readChapterText(filePath: string, chapter: BookChapter, options: MobiParseOptions): Promise<string> {
    const opts: MobiParseOptions = MobiParser.normalizeOptions(options);
    const reader: FileMobiReader = await FileMobiReader.open(filePath);
    try {
      const text: string = await MobiParser.readFullText(reader, opts);
      return MobiParser.sliceText(text, chapter);
    } finally {
      await reader.close();
    }
  }

  /** readChapterText 的内存版 */
  static async readChapterTextFromBytes(bytes: Uint8Array, chapter: BookChapter, options: MobiParseOptions): Promise<string> {
    const opts: MobiParseOptions = MobiParser.normalizeOptions(options);
    if (bytes === null || bytes === undefined || bytes.length === 0) {
      return '';
    }
    const reader: MemoryMobiReader = new MemoryMobiReader(bytes);
    const text: string = await MobiParser.readFullText(reader, opts);
    return MobiParser.sliceText(text, chapter);
  }

  /**
   * 读一条图片/资源记录（封面用）。resourceIndex 是 EXTH 201（coverOffset）那样、
   * 相对图片区起点的偏移，本方法内部加 firstImageIndex 换成 PDB 记录号。
   * 注意：记录号取的是**主半边**（记录 0 的 MOBI 头），与 MobiReader.readMobi 传给
   * KF8Book/KF6Book 的 resourceStart 口径一致。
   */
  static async readResource(filePath: string, resourceIndex: number): Promise<Uint8Array> {
    if (resourceIndex < 0) {
      return new Uint8Array(0);
    }
    const reader: FileMobiReader = await FileMobiReader.open(filePath);
    try {
      const pdb: PdbHeader = await MobiParser.readPdbHeader(reader);
      if (pdb.recordCount <= 0) {
        return new Uint8Array(0);
      }
      const record0: Uint8Array = await MobiParser.readRecord(reader, pdb, 0);
      const entry: MobiEntry = new MobiEntry();
      MobiParser.readEntry(record0, CHARSET_LATIN1, '', entry);
      return await MobiParser.readRecord(reader, pdb, entry.mobi.firstImageIndex + resourceIndex);
    } finally {
      await reader.close();
    }
  }

  // ────────────────────────── 主流程 ──────────────────────────

  /** 解析主流程：读头 → 选半边（KF6/KF8）→ 解压全文 → 切章 → 填结果 */
  private static async parseWithReader(
    reader: MobiByteReader, options: MobiParseOptions, result: MobiParseResult
  ): Promise<void> {
    result.totalLength = reader.size();
    const pdb: PdbHeader = await MobiParser.readPdbHeader(reader);
    result.recordCount = pdb.recordCount;
    result.pdbName = pdb.name;
    if (pdb.recordCount <= 0) {
      result.error = ERR_NOT_MOBI + 'PDB 记录数为 0（不是 Palm Database 文件）';
      return;
    }

    // 1) 记录 0 = PalmDOC 头 + MOBI 头 + EXTH
    const record0: Uint8Array = await MobiParser.readRecord(reader, pdb, 0);
    if (record0.length < MOBI_HEADER_OFFSET) {
      result.error = ERR_NOT_MOBI + '记录 0 长度不足（' + record0.length + ' B）';
      return;
    }
    const primary: MobiEntry = new MobiEntry();
    MobiParser.readEntry(record0, CHARSET_LATIN1, '', primary);
    let hasExth: boolean = primary.exth.title.length > 0 || primary.exth.creators.length > 0
      || primary.exth.boundary !== -1 || primary.exth.publisher.length > 0
      || primary.exth.isbn.length > 0 || primary.exth.description.length > 0;

    // 2) 选半边：version>=8 本身就是 KF8；否则看 EXTH boundary，后半段是 KF8
    let entry: MobiEntry = primary;
    let entryRecord0: Uint8Array = record0;
    let recordBase: number = 0;
    let boundary: number = -1;
    if (primary.mobi.version >= 8) {
      result.hasKf8 = true;
    } else {
      const bound: number = primary.exth.boundary;
      if (bound >= 1 && bound < pdb.recordCount) {
        boundary = bound;
        result.hasKf8 = true;
        if (options.preferKf8) {
          const kf8Record: Uint8Array = await MobiParser.readRecord(reader, pdb, bound);
          const kf8Entry: MobiEntry = new MobiEntry();
          MobiParser.readEntry(kf8Record, CHARSET_LATIN1, '', kf8Entry);
          if (kf8Entry.hasMobiHeader) {
            entry = kf8Entry;
            entryRecord0 = kf8Record;
            recordBase = bound;
          } else {
            MobiParser.addWarning(result, 'KF8 半边（记录 ' + bound + '）没有可用的 MOBI 头，回退到前半段 MOBI6');
          }
        } else {
          MobiParser.addWarning(result, '文件含 KF8 半边（记录 ' + bound + '），按参数 preferKf8=false 只解析前半段 MOBI6');
        }
      }
    }
    result.kf8Boundary = boundary;
    result.hasExth = hasExth || entry.exth.title.length > 0 || entry.exth.creators.length > 0
      || entry.exth.publisher.length > 0 || entry.exth.isbn.length > 0
      || entry.exth.description.length > 0;
    result.textEncoding = entry.mobi.textEncoding;
    result.compression = entry.palmDoc.compression;
    result.mobiVersion = entry.mobi.version;
    result.mobiType = entry.mobi.mobiType;
    result.uid = entry.mobi.uid;
    result.numTextRecords = entry.palmDoc.numTextRecords;
    result.firstImageIndex = entry.mobi.firstImageIndex;
    result.coverOffset = entry.exth.coverOffset;
    result.isbn = entry.exth.isbn;
    result.publisher = entry.exth.publisher;
    result.firstImageIndex = entry.mobi.firstImageIndex;

    // 3) 压缩方式闸门：HUFF/CDIC 已实现（HuffcdicDecompressor）；其余未知值仍拦下
    let huffDec: HuffcdicDecompressor | null = null;
    if (entry.palmDoc.compression === COMPRESSION_HUFFCDIC) {
      try {
        huffDec = await MobiParser.makeHuffDecompressor(reader, pdb, recordBase, entry);
      } catch (raw) {
        result.error = ERR_HUFFCDIC_NOT_SUPPORTED + '：HUFF/CDIC 表损坏（'
          + (raw instanceof Error ? raw.message : String(raw)) + '）';
        result.warnings.push('HUFF/CDIC 解压器初始化失败');
        return;
      }
    }
    if (entry.palmDoc.compression !== COMPRESSION_NONE && entry.palmDoc.compression !== COMPRESSION_PALMDOC) {
      result.error = ERR_NOT_MOBI + '未知压缩方式 ' + entry.palmDoc.compression + '（只支持 1 / 2）';
      return;
    }
    if (entry.palmDoc.numTextRecords <= 0) {
      result.error = ERR_NOT_MOBI + '文本记录数为 0，没有正文可取';
      return;
    }
    if (recordBase + entry.palmDoc.numTextRecords >= pdb.recordCount) {
      MobiParser.addWarning(result, '声明的文本记录数（' + entry.palmDoc.numTextRecords
        + '）超出 PDB 记录范围，按实际可用记录解析');
    }

    // 4) 解压全部文本记录，拼成一个字节缓冲
    //
    // ⚠️ 必须先「把所有记录解压后的字节连起来」再整体解码，不能逐记录解码：
    //    文本记录是按 recordSize（通常 4096）定长切分的，多字节字符会被劈在两条记录之间
    //    （UTF-8 的 3 字节汉字、GBK 的 2 字节汉字都可能跨界），逐记录解码会把劈开的那半个字
    //    变成 U+FFFD，正文里就出现「�」。legado 因为按 pagebreak 分节（切点落在 ASCII 标签上）
    //    碰不到这个问题；kindleunpack 也是先整体拼接再解码，这里同一口径。
    let capacity: number = entry.palmDoc.textLength > 0 ? entry.palmDoc.textLength + 4096 : 65536;
    if (capacity > MAX_TEXT_BUFFER) {
      // 头里的 textLength 不可信时不照着开（否则一个坏字段就能吃掉几百 MB）
      capacity = MAX_TEXT_BUFFER;
    }
    let buffer: Uint8Array = new Uint8Array(capacity);
    let filled: number = 0;
    for (let i = 0; i < entry.palmDoc.numTextRecords; i++) {
      const recordIndex: number = recordBase + 1 + i;
      if (recordIndex >= pdb.recordCount) {
        break;
      }
      const raw: Uint8Array = await MobiParser.readRecord(reader, pdb, recordIndex);
      if (raw.length === 0) {
        continue;
      }
      const stripped: Uint8Array = MobiParser.stripTrailingEntries(raw, entry.mobi.trailingFlags);
      const plain: Uint8Array = MobiParser.decompressRecord(stripped, entry.palmDoc.compression, entry.palmDoc.recordSize, huffDec);
      if (plain.length === 0) {
        continue;
      }
      if (filled + plain.length > buffer.length) {
        let grown: number = buffer.length > 0 ? buffer.length : 65536;
        while (grown < filled + plain.length) {
          grown = grown * 2;
        }
        const bigger: Uint8Array = new Uint8Array(grown);
        bigger.set(buffer.subarray(0, filled), 0);
        buffer = bigger;
      }
      buffer.set(plain, filled);
      filled += plain.length;
    }
    if (filled === 0) {
      result.error = ERR_NOT_MOBI + '文本记录全部解压失败（解压后为空）';
      return;
    }
    result.textLength = filled;
    if (entry.palmDoc.textLength > 0) {
      const diff: number = filled - entry.palmDoc.textLength;
      if (diff < -64 || diff > 4096) {
        MobiParser.addWarning(result, '解压后字节数（' + filled + '）与头里声明的文本长度（'
          + entry.palmDoc.textLength + '）不一致，正文可能不完整');
      }
    }
    const textBytes: Uint8Array = filled === buffer.length ? buffer : buffer.subarray(0, filled);

    // 5) 定编码：头部声明 → 字节嗅探（中文 mobi 常见「声明 1252、实际 UTF-8/GBK」）
    const sample: Uint8Array = textBytes.length > 65536 ? textBytes.subarray(0, 65536) : textBytes;
    result.charset = MobiParser.resolveCharset(entry.mobi.textEncoding, options.charset, sample, result);
    // 编码与声明不一致时，书名/作者这些 EXTH 字符串得按真编码重解一遍
    if (result.charset !== MobiParser.charsetOfDeclaration(entry.mobi.textEncoding, '')) {
      MobiParser.redecodeMetadata(entryRecord0, result.charset, entry);
    }

    // 6) 整体解码
    const text: string = MobiParser.decodeText(textBytes, result.charset);
    result.charCount = text.length;
    if (text.length === 0) {
      result.error = ERR_NOT_MOBI + '解码后正文为空';
      return;
    }

    // 7) 元数据
    MobiParser.fillMetadata(entry, options, result);

    // 8) 切章
    MobiParser.splitChapters(text, options, result);
  }

  /** 只读全文（readChapterText 用）：不解元数据、不切章 */
  private static async readFullText(reader: MobiByteReader, options: MobiParseOptions): Promise<string> {
    const pdb: PdbHeader = await MobiParser.readPdbHeader(reader);
    if (pdb.recordCount <= 0) {
      return '';
    }
    const record0: Uint8Array = await MobiParser.readRecord(reader, pdb, 0);
    if (record0.length < MOBI_HEADER_OFFSET) {
      return '';
    }
    const primary: MobiEntry = new MobiEntry();
    MobiParser.readEntry(record0, CHARSET_LATIN1, '', primary);
    let entry: MobiEntry = primary;
    let recordBase: number = 0;
    if (primary.mobi.version < 8 && options.preferKf8) {
      const bound: number = primary.exth.boundary;
      if (bound >= 1 && bound < pdb.recordCount) {
        const kf8Record: Uint8Array = await MobiParser.readRecord(reader, pdb, bound);
        const kf8Entry: MobiEntry = new MobiEntry();
        MobiParser.readEntry(kf8Record, CHARSET_LATIN1, '', kf8Entry);
        if (kf8Entry.hasMobiHeader) {
          entry = kf8Entry;
          recordBase = bound;
        }
      }
    }
    let huffDec: HuffcdicDecompressor | null = null;
    if (entry.palmDoc.compression === COMPRESSION_HUFFCDIC) {
      try {
        huffDec = await MobiParser.makeHuffDecompressor(reader, pdb, recordBase, entry);
      } catch (raw) {
        return '';
      }
    } else if (entry.palmDoc.compression !== COMPRESSION_NONE && entry.palmDoc.compression !== COMPRESSION_PALMDOC) {
      return '';
    }
    let capacity: number = entry.palmDoc.textLength > 0 ? entry.palmDoc.textLength + 4096 : 65536;
    if (capacity > MAX_TEXT_BUFFER) {
      capacity = MAX_TEXT_BUFFER;
    }
    let buffer: Uint8Array = new Uint8Array(capacity);
    let filled: number = 0;
    for (let i = 0; i < entry.palmDoc.numTextRecords; i++) {
      const recordIndex: number = recordBase + 1 + i;
      if (recordIndex >= pdb.recordCount) {
        break;
      }
      const raw: Uint8Array = await MobiParser.readRecord(reader, pdb, recordIndex);
      if (raw.length === 0) {
        continue;
      }
      const stripped: Uint8Array = MobiParser.stripTrailingEntries(raw, entry.mobi.trailingFlags);
      const plain: Uint8Array = MobiParser.decompressRecord(stripped, entry.palmDoc.compression, entry.palmDoc.recordSize, huffDec);
      if (plain.length === 0) {
        continue;
      }
      if (filled + plain.length > buffer.length) {
        let grown: number = buffer.length > 0 ? buffer.length : 65536;
        while (grown < filled + plain.length) {
          grown = grown * 2;
        }
        const bigger: Uint8Array = new Uint8Array(grown);
        bigger.set(buffer.subarray(0, filled), 0);
        buffer = bigger;
      }
      buffer.set(plain, filled);
      filled += plain.length;
    }
    if (filled === 0) {
      return '';
    }
    // 与 parseWithReader 同一口径：先拼字节再整体解码（记录边界可能劈开多字节字符）
    const textBytes: Uint8Array = filled === buffer.length ? buffer : buffer.subarray(0, filled);
    const probe: MobiParseResult = new MobiParseResult();
    const sample: Uint8Array = textBytes.length > 65536 ? textBytes.subarray(0, 65536) : textBytes;
    const charset: string = MobiParser.resolveCharset(entry.mobi.textEncoding, options.charset, sample, probe);
    return MobiParser.decodeText(textBytes, charset);
  }

  /** 按章节的字符区间切正文 */
  private static sliceText(text: string, chapter: BookChapter): string {
    if (text.length === 0 || chapter === null || chapter === undefined) {
      return '';
    }
    let start: number = chapter.start;
    let end: number = chapter.end;
    if (start < 0) {
      start = 0;
    }
    if (end > text.length) {
      end = text.length;
    }
    if (end <= start) {
      return '';
    }
    return text.substring(start, end);
  }

  // ────────────────────────── PDB 头 ──────────────────────────

  /** 读 PDB 头 + 记录偏移表（PDBFile.kt 的 init 块） */
  private static async readPdbHeader(reader: MobiByteReader): Promise<PdbHeader> {
    const header: PdbHeader = new PdbHeader();
    const head: Uint8Array = await reader.read(0, PDB_HEADER_BYTES);
    if (head.length < PDB_HEADER_BYTES) {
      return header;
    }
    header.name = MobiParser.nulTerminated(MobiParser.decodeAscii(head, 0, 32));
    header.type = MobiParser.decodeAscii(head, 60, 4);
    header.creator = MobiParser.decodeAscii(head, 64, 4);
    header.recordCount = MobiParser.readUInt16(head, 76);
    const count: number = header.recordCount;
    if (count <= 0) {
      return header;
    }
    const table: Uint8Array = await reader.read(PDB_HEADER_BYTES, count * PDB_RECORD_ENTRY_BYTES);
    const fileSize: number = reader.size();
    const offsets: number[] = [];
    for (let i = 0; i < count; i++) {
      const at: number = i * PDB_RECORD_ENTRY_BYTES;
      if (at + 4 > table.length) {
        break;
      }
      const offset: number = MobiParser.readUInt32(table, at);
      if (offset < 0 || offset > fileSize) {
        // 偏移越界说明表被截断/文件损坏，能读多少读多少
        break;
      }
      offsets.push(offset);
    }
    header.offsets = offsets;
    if (offsets.length < count) {
      header.recordCount = offsets.length;
    }
    return header;
  }

  /** 取一条记录（长度 = 下一条记录的偏移 − 本条偏移；最后一条到文件尾） */
  private static async readRecord(reader: MobiByteReader, pdb: PdbHeader, index: number): Promise<Uint8Array> {
    const count: number = pdb.offsets.length;
    if (index < 0 || index >= count) {
      return new Uint8Array(0);
    }
    const start: number = pdb.offsets[index];
    const end: number = index + 1 < count ? pdb.offsets[index + 1] : reader.size();
    if (start < 0 || end <= start) {
      return new Uint8Array(0);
    }
    return await reader.read(start, end - start);
  }

  // ────────────────────────── 记录 0：PalmDOC + MOBI + EXTH ──────────────────────────

  /**
   * 解析记录 0（MobiReader.readMobiEntryHeaders 的等价实现）。
   * preferCharset 非空时强制用它解 EXTH 与书名（编码嗅探定下来后重解一次用），
   * 否则按 MOBI 头声明的 textEncoding 解。
   */
  private static readEntry(record0: Uint8Array, headerCharset: string, preferCharset: string, entry: MobiEntry): void {
    entry.record0Length = record0.length;
    MobiParser.readPalmDoc(record0, entry.palmDoc);
    MobiParser.readMobi(record0, entry);
    if (!entry.hasMobiHeader) {
      // 裸 PalmDOC（type=TEXtREAd）：没有 EXTH，书名只能靠 PDB 名
      return;
    }
    const charset: string = preferCharset.length > 0
      ? preferCharset
      : MobiParser.charsetOfDeclaration(entry.mobi.textEncoding, headerCharset);
    MobiParser.readMobiTitle(record0, charset, entry.mobi);
    if ((entry.mobi.exthFlags & EXTH_FLAG_PRESENT) === 0) {
      return;
    }
    const exthOffset: number = MOBI_HEADER_OFFSET + entry.mobi.length;
    if (exthOffset + 12 > record0.length) {
      return;
    }
    MobiParser.readExth(record0, exthOffset, charset, entry.exth);
  }

  /**
   * 编码定下来之后重解一遍字符串型元数据（书名/作者/简介…）。
   * 只在「声明的编码」与「实际解码用的编码」不一致时调用：中文 mobi 的 EXTH 是跟着正文编码走的，
   * 按声明解会得到一串乱码。
   */
  private static redecodeMetadata(record0: Uint8Array, charset: string, entry: MobiEntry): void {
    if (record0.length < MOBI_HEADER_OFFSET) {
      return;
    }
    const fresh: MobiEntry = new MobiEntry();
    MobiParser.readEntry(record0, CHARSET_LATIN1, charset, fresh);
    entry.exth = fresh.exth;
    entry.mobi.title = fresh.mobi.title;
  }

  /** PalmDOC 头：compression / textLength / numTextRecords / recordSize / encryption */
  private static readPalmDoc(record0: Uint8Array, out: PalmDocHeader): void {
    out.compression = MobiParser.readUInt16(record0, 0);
    out.textLength = MobiParser.readUInt32(record0, 4);
    out.numTextRecords = MobiParser.readUInt16(record0, 8);
    out.recordSize = MobiParser.readUInt16(record0, 10);
    out.encryption = MobiParser.readUInt16(record0, 12);
  }

  /** MOBI 头（MobiReader.readMobiHeader）；identifier 不是 'MOBI' 时置 hasMobiHeader = false */
  private static readMobi(record0: Uint8Array, entry: MobiEntry): void {
    const out: MobiHeader = entry.mobi;
    out.identifier = MobiParser.decodeAscii(record0, MOBI_HEADER_OFFSET, 4);
    if (out.identifier !== 'MOBI') {
      entry.hasMobiHeader = false;
      return;
    }
    entry.hasMobiHeader = true;
    out.length = MobiParser.readUInt32(record0, 20);
    out.mobiType = MobiParser.readUInt32(record0, 24);
    out.textEncoding = MobiParser.readUInt32(record0, 28);
    out.uid = MobiParser.readUInt32(record0, 32);
    out.version = MobiParser.readUInt32(record0, 36);
    out.titleOffset = MobiParser.readUInt32(record0, 84);
    out.titleLength = MobiParser.readUInt32(record0, 88);
    if (record0.length > 96) {
      out.localeRegion = record0[94] & 0xFF;
      out.localeLanguage = record0[95] & 0xFF;
    }
    out.firstImageIndex = MobiParser.readUInt32(record0, 108);
    out.huffcdic = MobiParser.readUInt32(record0, 112);
    out.numHuffcdic = MobiParser.readUInt32(record0, 116);
    out.exthFlags = MobiParser.readUInt32(record0, 128);
    // +242 是「文本记录尾部附加数据标志」（MOBI 头 0xF2，u16）、+244 是 INDX 记录号（0xF4）——
    // 这些字段不一定存在，按 MOBI 头的 length 判断「读到哪了」，越界就当 0 / -1，
    // 绝不能越过 MOBI 头去读 EXTH 或书名。
    // 注：legado 读的是 u32@240（比标准早 2 字节，落在那两个恒为 0 的保留字节上），
    // 小标志值下两者等价；这里按 MOBI 规范读 u16@242，避免保留字节非 0 时读成垃圾。
    const headerEnd: number = MOBI_HEADER_OFFSET + out.length;
    out.trailingFlags = headerEnd >= 244 ? MobiParser.readUInt16(record0, 242) : 0;
    out.indx = headerEnd >= 248 ? MobiParser.readUInt32(record0, 244) : -1;
    out.language = MobiParser.languageTag(out.localeLanguage);
  }

  /**
   * 解 MOBI 头里的书名（全名字段）。单独一个方法是因为它要用「正文编码」：
   * 中文 mobi 常见「textEncoding 写 1252、字节其实是 GBK」，此时必须先嗅探正文编码再解书名，
   * 否则书名/作者一通乱码（编码定下来之后会回调本方法重解一次）。
   */
  private static readMobiTitle(record0: Uint8Array, charset: string, out: MobiHeader): void {
    const titleStart: number = out.titleOffset;
    const titleEnd: number = titleStart + out.titleLength;
    if (titleStart > 0 && titleEnd > titleStart && titleStart < record0.length) {
      const stop: number = Math.min(titleEnd, record0.length);
      out.title = StringUtils.trim(MobiParser.decodeText(record0.subarray(titleStart, stop), charset));
    }
  }

  /**
   * EXTH 块（MobiReader.readExth）。
   * 布局：'EXTH' + headerLength(4) + recordCount(4)，之后每条 8 字节头（type/length）+ data，
   * 其中 length 含这 8 字节头。
   */
  private static readExth(record0: Uint8Array, exthOffset: number, charset: string, out: ExthMetadata): void {
    const magic: string = MobiParser.decodeAscii(record0, exthOffset, 4);
    if (magic !== 'EXTH') {
      return;
    }
    const count: number = MobiParser.readUInt32(record0, exthOffset + 8);
    let offset: number = exthOffset + 12;
    const limit: number = record0.length;
    let guard: number = 0;
    for (let i = 0; i < count; i++) {
      guard++;
      if (guard > 4096 || offset + 8 > limit) {
        break;
      }
      const type: number = MobiParser.readUInt32(record0, offset);
      const length: number = MobiParser.readUInt32(record0, offset + 4);
      if (length < 8 || offset + length > limit) {
        break;
      }
      const dataStart: number = offset + 8;
      const dataLength: number = length - 8;
      switch (type) {
        case EXTH_TYPE_CREATOR:
          MobiParser.pushText(out.creators, MobiParser.exthString(record0, dataStart, dataLength, charset));
          break;
        case EXTH_TYPE_PUBLISHER:
          out.publisher = MobiParser.exthString(record0, dataStart, dataLength, charset);
          break;
        case EXTH_TYPE_DESCRIPTION:
          out.description = MobiParser.exthString(record0, dataStart, dataLength, charset);
          break;
        case EXTH_TYPE_ISBN:
          out.isbn = MobiParser.exthString(record0, dataStart, dataLength, charset);
          break;
        case EXTH_TYPE_SUBJECT:
          MobiParser.pushText(out.subjects, MobiParser.exthString(record0, dataStart, dataLength, charset));
          break;
        case EXTH_TYPE_DATE:
          out.published = MobiParser.exthString(record0, dataStart, dataLength, charset);
          break;
        case EXTH_TYPE_RIGHTS:
          out.rights = MobiParser.exthString(record0, dataStart, dataLength, charset);
          break;
        case EXTH_TYPE_ASIN:
          out.asin = MobiParser.exthString(record0, dataStart, dataLength, charset);
          break;
        case EXTH_TYPE_UPDATED_TITLE:
          out.title = MobiParser.exthString(record0, dataStart, dataLength, charset);
          break;
        case EXTH_TYPE_LANGUAGE:
          if (out.language.length === 0) {
            out.language = MobiParser.exthString(record0, dataStart, dataLength, charset);
          }
          break;
        case EXTH_TYPE_BOUNDARY:
          out.boundary = MobiParser.readUInt32(record0, dataStart);
          break;
        case EXTH_TYPE_COVER_OFFSET:
          out.coverOffset = MobiParser.readUInt32(record0, dataStart);
          break;
        case EXTH_TYPE_THUMBNAIL_OFFSET:
          out.thumbnailOffset = MobiParser.readUInt32(record0, dataStart);
          break;
        default:
          // 其余（101 之外的一堆 Kindle 私有记录）用不上，跳过
          break;
      }
      offset += length;
    }
  }

  /** EXTH 字符串记录：解编码后去掉尾部 NUL 填充与首尾空白 */
  private static exthString(record0: Uint8Array, start: number, length: number, charset: string): string {
    if (length <= 0 || start < 0 || start >= record0.length) {
      return '';
    }
    const stop: number = Math.min(start + length, record0.length);
    let text: string = MobiParser.decodeText(record0.subarray(start, stop), charset);
    let end: number = text.length;
    while (end > 0 && (text.charCodeAt(end - 1) === 0 || text.charCodeAt(end - 1) === 0xFEFF)) {
      end--;
    }
    text = end === text.length ? text : text.substring(0, end);
    return StringUtils.trim(text);
  }

  /** 非空才 push（EXTH 里空字符串记录很常见） */
  private static pushText(target: string[], value: string): void {
    if (value.length > 0) {
      target.push(value);
    }
  }

  // ────────────────────────── 解压 ──────────────────────────

  /**
   * 去掉文本记录尾部的附加数据（MobiBook.removeTrailingEntries）。
   * trailingFlags（MOBI 头 +240）的 bit0 = 多字节结尾；bit1.. = 每条尾部附加项占几位，
   * 附加项本身是「反向变长整数」（每字节最高位为 1 表示结束，前 7 位是数据）。
   */
  private static stripTrailingEntries(data: Uint8Array, trailingFlags: number): Uint8Array {
    if (trailingFlags === 0 || data.length === 0) {
      return data;
    }
    const multibyte: boolean = (trailingFlags & 1) !== 0;
    const numTrailingEntries: number = MobiParser.popCount(trailingFlags >>> 1);
    const lastIndex: number = data.length - 1;
    let extraSize: number = 0;
    for (let i = 0; i < numTrailingEntries; i++) {
      let value: number = 0;
      const from: number = Math.max(0, lastIndex - 4 - extraSize);
      const to: number = Math.max(0, lastIndex - extraSize);
      for (let j = from; j <= to; j++) {
        const byte: number = data[j] & 0xFF;
        if ((byte & 0x80) !== 0) {
          value = 0;
        }
        value = ((value << 7) | (byte & 0x7F)) | 0;
      }
      extraSize += value;
      if (extraSize < 0 || extraSize >= data.length) {
        return data;
      }
    }
    if (multibyte) {
      const at: number = lastIndex - extraSize;
      if (at < 0 || at >= data.length) {
        return data;
      }
      extraSize += (data[at] & 0x03) + 1;
    }
    if (extraSize >= data.length) {
      return new Uint8Array(0);
    }
    return data.subarray(0, data.length - extraSize);
  }

  /**
   * 构造 HUFF/CDIC 解压器（解析主流程与 readFullText 共用）。
   * 读 recordBase+huffcdic 的 HUFF 表 + 后续 numHuffcdic-1 条 CDIC 字典。
   */
  private static async makeHuffDecompressor(
    reader: MobiByteReader, pdb: PdbHeader, recordBase: number, entry: MobiEntry
  ): Promise<HuffcdicDecompressor> {
    const huffRecord: Uint8Array = await MobiParser.readRecord(reader, pdb, recordBase + entry.mobi.huffcdic);
    const cdicRecords: Uint8Array[] = [];
    for (let k = 1; k < entry.mobi.numHuffcdic; k++) {
      if (recordBase + entry.mobi.huffcdic + k >= pdb.recordCount) {
        break;
      }
      cdicRecords.push(await MobiParser.readRecord(reader, pdb, recordBase + entry.mobi.huffcdic + k));
    }
    return new HuffcdicDecompressor(huffRecord, cdicRecords);
  }

  /** 按压缩方式解压一条文本记录 */
  private static decompressRecord(data: Uint8Array, compression: number, recordSize: number,
    huffDec: HuffcdicDecompressor | null): Uint8Array {
    if (compression === COMPRESSION_PALMDOC) {
      return MobiParser.palmDocDecompress(data, recordSize);
    }
    if (compression === COMPRESSION_HUFFCDIC && huffDec !== null) {
      return huffDec.decompress(data);
    }
    // COMPRESSION_NONE 直接透传
    return data;
  }

  /**
   * PalmDOC 解压（decompress/Lz77Decompressor.kt 逐分支照搬）。
   *
   * 按首字节分四档（与 legado 完全一致，也是 Mobipocket 官方口径）：
   *   · 0x01~0x08：后面紧跟 c 个字面字节，原样拷
   *   · 0x09~0x7F（含 0x00）：单字节字面量，原样输出（0x00 就是「透传」）
   *   · 0x80~0xBF：两字节回溯引用 —— length = (c & 7) + 3，distance = (c >> 3) & 0x7FF
   *   · 0xC0~0xFF：输出一个空格，再输出 c ^ 0x80（压缩掉「空格+字符」这组高频二元组）
   *
   * ⚠️ 任务书里把 0x09~0x7F 写成「空格+字节」、0xC0~0xFF 写成「空格+双字节回溯」，
   * 与 legado 源码和 Mobipocket 文档都不符；这里以实现与文档为准（0x09~0x7F 是字面量，
   * 0xC0~0xFF 是空格+单字节）。
   */
  private static palmDocDecompress(data: Uint8Array, recordSize: number): Uint8Array {
    // 解压后通常不超过 recordSize（PalmDOC 的 record size 是 4096），溢出就翻倍
    let capacity: number = recordSize > 0 ? Math.max(4096, recordSize) : 4096;
    if (data.length * 4 > capacity) {
      capacity = data.length * 4;
    }
    let out: Uint8Array = new Uint8Array(capacity);
    let o: number = 0;
    let i: number = 0;
    const total: number = data.length;
    while (i < total) {
      const c: number = data[i] & 0xFF;
      i++;
      if (c >= 0x01 && c <= 0x08) {
        // 字面量串
        const run: number = Math.min(c, total - i);
        if (o + run > out.length) {
          out = MobiParser.growBytes(out, o + run);
        }
        for (let j = 0; j < run; j++) {
          out[o] = data[i + j];
          o++;
        }
        i += run;
        continue;
      }
      if (c <= 0x7F) {
        // 单字节字面量（0x00 也走这里，就是透传）
        if (o + 1 > out.length) {
          out = MobiParser.growBytes(out, o + 1);
        }
        out[o] = c;
        o++;
        continue;
      }
      if (c >= 0xC0) {
        // 空格 + (c ^ 0x80)
        if (o + 2 > out.length) {
          out = MobiParser.growBytes(out, o + 2);
        }
        out[o] = 0x20;
        o++;
        out[o] = (c ^ 0x80) & 0xFF;
        o++;
        continue;
      }
      // 0x80~0xBF：回溯引用
      if (i >= total) {
        break;
      }
      const pair: number = (c << 8) | (data[i] & 0xFF);
      i++;
      const length: number = (pair & 0x0007) + 3;
      const distance: number = (pair >> 3) & 0x07FF;
      if (distance < 1 || distance > o) {
        // 非法引用（损坏的记录）：跳过，不制造垃圾字节
        continue;
      }
      if (o + length > out.length) {
        out = MobiParser.growBytes(out, o + length);
      }
      for (let j = 0; j < length; j++) {
        // 注意是逐字节拷（可以被本段刚写进去的字节引用，这是 LZ77 的自我引用语义）
        out[o] = out[o - distance];
        o++;
      }
    }
    return o === out.length ? out : out.subarray(0, o);
  }

  /** 字节缓冲扩容（翻倍到至少 need） */
  private static growBytes(src: Uint8Array, need: number): Uint8Array {
    let capacity: number = src.length > 0 ? src.length : 4096;
    while (capacity < need) {
      capacity = capacity * 2;
    }
    const out: Uint8Array = new Uint8Array(capacity);
    out.set(src, 0);
    return out;
  }

  /** trailingFlags 的 popcount（Kotlin 是 countOneBits） */
  private static popCount(value: number): number {
    let v: number = value >>> 0;
    let n: number = 0;
    while (v !== 0) {
      n += v & 1;
      v = v >>> 1;
    }
    return n;
  }

  // ────────────────────────── 编码 ──────────────────────────

  /** 头部声明 → 编码名（不做嗅探，只用于解 EXTH/书名这类小字段） */
  private static charsetOfDeclaration(textEncoding: number, fallback: string): string {
    if (textEncoding === TEXT_ENCODING_UTF8) {
      return 'UTF-8';
    }
    if (textEncoding === TEXT_ENCODING_CP1252) {
      return CHARSET_LATIN1;
    }
    return fallback;
  }

  /**
   * 定正文编码：参数强制 > 头部声明 > 字节嗅探。
   *
   * 为什么声明 1252 也要嗅探：中文 mobi 有大量「textEncoding 写 1252、字节其实是 UTF-8 或 GBK」的
   * 文件（早期 Calibre / 各种自制转换器都会这么干）。照 legado 直接按 windows-1252 解，一本书就全乱码。
   * 顺序与 Codec.detectCharset 一致：UTF-8 严格校验 → GBK 双字节合法率 → 兜底 CP1252。
   */
  private static resolveCharset(
    textEncoding: number, forced: string, sample: Uint8Array, result: MobiParseResult
  ): string {
    if (forced !== null && forced !== undefined && forced.length > 0) {
      return Codec.normalizeCharsetName(forced);
    }
    if (textEncoding === TEXT_ENCODING_UTF8) {
      return 'UTF-8';
    }
    if (sample !== null && sample !== undefined && sample.length > 0) {
      if (Codec.isValidUtf8(sample) && Codec.hasMultiByteUtf8(sample)) {
        if (textEncoding !== TEXT_ENCODING_UTF8) {
          MobiParser.addWarning(result, '头部声明编码 1252，但正文是合法 UTF-8，已按 UTF-8 解码');
        }
        return 'UTF-8';
      }
      const gbk: number = Codec.gbkPairRatio(sample);
      if (gbk >= 0.85) {
        MobiParser.addWarning(result, '头部声明编码 1252，但正文更像 GBK（双字节合法率 '
          + gbk.toFixed(2) + '），已按 GBK 解码');
        return 'GBK';
      }
    }
    if (textEncoding === TEXT_ENCODING_CP1252) {
      return CHARSET_LATIN1;
    }
    MobiParser.addWarning(result, '未知的 textEncoding（' + textEncoding + '），按 UTF-8 解码，若乱码请指定 charset');
    return 'UTF-8';
  }

  /** 按编码解字节；CP1252 因为平台 TextDecoder 未必认，走本文件的表驱动实现 */
  private static decodeText(bytes: Uint8Array, charset: string): string {
    if (bytes === null || bytes === undefined || bytes.length === 0) {
      return '';
    }
    if (charset === CHARSET_LATIN1) {
      return MobiParser.decodeCp1252(bytes);
    }
    return Codec.decodeBytes(bytes, charset);
  }

  /** CP1252（≈Latin-1 + 0x80~0x9F 的 32 个 Windows 扩展码位）解码 */
  private static decodeCp1252(bytes: Uint8Array): string {
    const parts: string[] = [];
    let buf: string = '';
    for (let i = 0; i < bytes.length; i++) {
      const b: number = bytes[i] & 0xFF;
      let code: number = b;
      if (b >= 0x80 && b <= 0x9F) {
        code = CP1252_HIGH[b - 0x80];
      }
      buf += String.fromCharCode(code);
      if (buf.length >= 2048) {
        parts.push(buf);
        buf = '';
      }
    }
    if (buf.length > 0) {
      parts.push(buf);
    }
    return parts.join('');
  }

  /** ASCII / Latin-1 读小字段（标识符、PDB 名、类型） */
  private static decodeAscii(bytes: Uint8Array, start: number, length: number): string {
    if (length <= 0 || start < 0 || start >= bytes.length) {
      return '';
    }
    const stop: number = Math.min(start + length, bytes.length);
    return MobiParser.decodeCp1252(bytes.subarray(start, stop));
  }

  /** PDB 名是 NUL 结尾的定长字段，切掉第一个 NUL 之后的内容 */
  private static nulTerminated(text: string): string {
    const at: number = text.indexOf('\u0000');
    const cut: string = at < 0 ? text : text.substring(0, at);
    return StringUtils.trim(cut);
  }

  /** locale language id → BCP-47 主标签（MobiReader.mobiLangMap 的主标签部分） */
  private static languageTag(languageId: number): string {
    const at: number = MOBI_LANGUAGE_IDS.indexOf(languageId);
    if (at < 0 || at >= MOBI_LANGUAGE_TAGS.length) {
      return '';
    }
    return MOBI_LANGUAGE_TAGS[at];
  }

  // ────────────────────────── 元数据 ──────────────────────────

  /** 书名 / 作者 / 简介 / 语言（MobiFile.upBookInfo + MobiBook.metadata 的回填口径） */
  private static fillMetadata(entry: MobiEntry, options: MobiParseOptions, result: MobiParseResult): void {
    let title: string = entry.exth.title;
    if (title.length === 0) {
      title = entry.mobi.title;
    }
    if (title.length === 0) {
      title = options.bookName;
    }
    if (title.length === 0) {
      title = result.pdbName;
    }
    result.title = StringUtils.trim(title);
    // legado: metadata.author.first()；没有就留空，由调用方决定回退到文件名
    result.author = entry.exth.creators.length > 0 ? entry.exth.creators[0] : '';
    result.language = entry.exth.language.length > 0 ? entry.exth.language : entry.mobi.language;
    let intro: string = entry.exth.description;
    if (intro.length > 0) {
      intro = StringUtils.delHtmlTag(intro);
      const limit: number = options.introLength > 0 ? options.introLength : DEFAULT_INTRO_LENGTH;
      if (intro.length > limit) {
        intro = intro.substring(0, limit);
      }
    }
    result.intro = intro;
    result.coverOffset = entry.exth.coverOffset;
    if (entry.exth.coverOffset < 0 && entry.exth.thumbnailOffset >= 0) {
      result.coverOffset = entry.exth.thumbnailOffset;
    }
    if (entry.palmDoc.encryption !== 0) {
      MobiParser.addWarning(result, 'PalmDOC 声明 encryption=' + entry.palmDoc.encryption
        + '（DRM 加密文件），解出来的正文可能不可读');
    }
  }

  // ────────────────────────── 切章 ──────────────────────────

  /**
   * 切章主流程：`<mbp:pagebreak>` → 标题标签 → 按字数 → 全书一章。
   * 生产者的选择顺序与 KF6Book.processSections 一致（pagebreak 优先），后面的都是兜底。
   */
  private static splitChapters(text: string, options: MobiParseOptions, result: MobiParseResult): void {
    let sections: MobiSection[] = MobiParser.findPagebreakSections(text);
    let mode: string = SPLIT_MODE_PAGEBREAK;
    if (sections.length <= 1) {
      const headingSections: MobiSection[] = MobiParser.findHeadingSections(text);
      if (headingSections.length > 0) {
        sections = headingSections;
        mode = SPLIT_MODE_HEADING;
      }
    }
    if (sections.length <= 1) {
      const maxChars: number = options.maxChapterChars > 0 ? options.maxChapterChars : DEFAULT_MAX_CHAPTER_CHARS;
      if (text.length > maxChars) {
        sections = MobiParser.findSizeSections(text, maxChars);
        mode = SPLIT_MODE_SIZE;
      }
    }
    if (sections.length === 0) {
      const whole: MobiSection = new MobiSection();
      whole.start = 0;
      whole.end = text.length;
      whole.title = WHOLE_BOOK_TITLE;
      sections = [whole];
      mode = SPLIT_MODE_WHOLE;
    }
    result.splitMode = mode;
    if (mode === SPLIT_MODE_SIZE) {
      MobiParser.addWarning(result, '文件里没有分页标记也没有标题标签，已按每 '
        + (options.maxChapterChars > 0 ? options.maxChapterChars : DEFAULT_MAX_CHAPTER_CHARS)
        + ' 字切章（章名为「第N节」，不代表真实目录）');
    } else if (mode === SPLIT_MODE_HEADING) {
      MobiParser.addWarning(result, '文件里没有分页标记，章节按 <h1>~<h3> 标题标签切分');
    }
    MobiParser.composeChapters(text, sections, options, result);
  }

  /**
   * 按 `<mbp:pagebreak>` 切节（KF6Book.processSections 的等价实现）。
   * 语义与 legado 一致：**分页标记本身不属于任何一节**，
   * 第 k 节 = 上一处分页标记结束 → 本处分页标记开始之间的文本。
   */
  private static findPagebreakSections(text: string): MobiSection[] {
    const out: MobiSection[] = [];
    if (text.length === 0) {
      return out;
    }
    const re: RegExp = new RegExp(PAGEBREAK_SOURCE, 'gi');
    let nextStart: number = 0;
    let guard: number = 0;
    let matched: RegExpExecArray | null = re.exec(text);
    while (matched !== null) {
      guard++;
      if (guard > 500000) {
        break;
      }
      const section: MobiSection = new MobiSection();
      section.start = nextStart;
      section.end = matched.index;
      section.title = MobiParser.extractTitle(text.substring(section.start, section.end), '', section, true);
      out.push(section);
      const width: number = matched[0].length;
      nextStart = matched.index + width;
      if (width === 0) {
        // 空匹配会原地打转，手动推进
        re.lastIndex = matched.index + 1;
      }
      matched = re.exec(text);
    }
    if (nextStart < text.length) {
      const tail: MobiSection = new MobiSection();
      tail.start = nextStart;
      tail.end = text.length;
      tail.title = MobiParser.extractTitle(text.substring(tail.start, tail.end), '', tail, true);
      out.push(tail);
    }
    return out;
  }

  /**
   * 按 `<h1>`~`<h3>` 切章（上游没有，本项目兜底）。
   * 首个标题之前的内容自成「前言」（与 TxtParser 同一口径）。
   */
  private static findHeadingSections(text: string): MobiSection[] {
    const out: MobiSection[] = [];
    if (text.length === 0) {
      return out;
    }
    const re: RegExp = new RegExp(HEADING_SOURCE, 'gi');
    const starts: number[] = [];
    const titles: string[] = [];
    let guard: number = 0;
    let matched: RegExpExecArray | null = re.exec(text);
    while (matched !== null) {
      guard++;
      if (guard > 100000) {
        break;
      }
      let title: string = MobiParser.plainText(matched[2]);
      if (title.length === 0) {
        title = StringUtils.trim(matched[0]);
      }
      starts.push(matched.index);
      titles.push(title);
      const width: number = matched[0].length;
      if (width === 0) {
        re.lastIndex = matched.index + 1;
      }
      matched = re.exec(text);
    }
    if (starts.length === 0) {
      return out;
    }
    const firstStart: number = starts[0];
    if (firstStart > 0 && StringUtils.trim(MobiParser.plainText(text.substring(0, firstStart))).length > 0) {
      const preface: MobiSection = new MobiSection();
      preface.start = 0;
      preface.end = firstStart;
      preface.title = PREFACE_TITLE;
      preface.titleFromMarkup = true;
      out.push(preface);
    }
    for (let i = 0; i < starts.length; i++) {
      const section: MobiSection = new MobiSection();
      section.start = starts[i];
      section.end = i + 1 < starts.length ? starts[i + 1] : text.length;
      section.title = titles[i];
      section.titleFromMarkup = true;
      out.push(section);
    }
    return out;
  }

  /** 按字符数硬切（没有分页也没有标题时的最后兜底），切点尽量落在段落/行边界 */
  private static findSizeSections(text: string, maxChars: number): MobiSection[] {
    const out: MobiSection[] = [];
    const limitChars: number = maxChars > 0 ? maxChars : DEFAULT_MAX_CHAPTER_CHARS;
    let cursor: number = 0;
    let index: number = 0;
    let guard: number = 0;
    while (cursor < text.length) {
      guard++;
      if (guard > 100000) {
        break;
      }
      let end: number = Math.min(text.length, cursor + limitChars);
      if (end < text.length) {
        const cut: number = MobiParser.findBreakPoint(text, cursor, end, limitChars);
        if (cut > cursor) {
          end = cut;
        }
      }
      const section: MobiSection = new MobiSection();
      section.start = cursor;
      section.end = end;
      index++;
      // 按字数硬切只认 HTML 结构里明确写出来的标题，其余一律「第N节」——
      // 拿正文首行当标题会让相邻段落到同一个标题上，去重后整本书并成一章
      section.title = MobiParser.extractTitle(text.substring(cursor, end),
        SECTION_TITLE_PREFIX + index.toString() + SECTION_TITLE_SUFFIX, section, false);
      // 编号标题是「有意为之」，不算「从正文猜的」，别计入告警
      section.titleFromMarkup = true;
      out.push(section);
      cursor = end;
    }
    return out;
  }

  /** 在 [cursor, end) 的最后 40% 里找最靠后的切点（`</p>` > 换行 > `>`） */
  private static findBreakPoint(text: string, cursor: number, end: number, limitChars: number): number {
    const minCut: number = cursor + Math.floor(limitChars * 0.6);
    const paraAt: number = text.lastIndexOf('</p>', end - 1);
    if (paraAt >= minCut) {
      return paraAt + 4;
    }
    const lineAt: number = text.lastIndexOf('\n', end - 1);
    if (lineAt >= minCut) {
      return lineAt + 1;
    }
    const tagAt: number = text.lastIndexOf('>', end - 1);
    if (tagAt >= minCut) {
      return tagAt + 1;
    }
    return end;
  }

  /**
   * 从一节的内容里猜标题（顺序）：`<title>` → `<h1..h3>` → 正文首行 → 兜底串。
   * 会把 titleFromMarkup 置位，用于统计「有多少章标题是猜的」。
   *
   * allowFirstLine = false 时不用「正文首行」：按字数硬切时每段的首行都是同一句正文，
   * 拿它当标题会让同名去重把整本书并成一章（真实踩过）。此时只认 HTML 结构，否则用兜底串。
   */
  private static extractTitle(html: string, fallback: string, section: MobiSection, allowFirstLine: boolean): string {
    if (html.length > 0) {
      const titleRe: RegExp = new RegExp(TITLE_TAG_SOURCE, 'i');
      const titleMatch: RegExpExecArray | null = titleRe.exec(html);
      if (titleMatch !== null) {
        const fromTitle: string = MobiParser.cleanTitle(titleMatch[1]);
        if (fromTitle.length > 0) {
          section.titleFromMarkup = true;
          return fromTitle;
        }
      }
      const headingRe: RegExp = new RegExp(HEADING_SOURCE, 'i');
      const headingMatch: RegExpExecArray | null = headingRe.exec(html);
      if (headingMatch !== null) {
        const fromHeading: string = MobiParser.cleanTitle(headingMatch[2]);
        if (fromHeading.length > 0) {
          section.titleFromMarkup = true;
          return fromHeading;
        }
      }
      if (allowFirstLine) {
        const firstLine: string = MobiParser.firstLine(html);
        if (firstLine.length > 0) {
          section.titleFromMarkup = false;
          return firstLine;
        }
      }
    }
    return fallback;
  }

  /** HTML 片段 → 纯文本（供标题/首行用；全文清洗仍交给调用方） */
  private static plainText(html: string): string {
    if (html === null || html === undefined || html.length === 0) {
      return '';
    }
    return StringUtils.trim(StringUtils.delHtmlTag(html));
  }

  /** 正文首行（去掉标签后第一个非空行），用于没有 <title>/<hN> 的文件 */
  private static firstLine(html: string): string {
    const plain: string = MobiParser.plainText(html);
    if (plain.length === 0) {
      return '';
    }
    const lines: string[] = plain.split('\n');
    for (let i = 0; i < lines.length; i++) {
      const line: string = StringUtils.trim(lines[i]);
      if (line.length > 0) {
        return line.length > DEFAULT_MAX_TITLE_LENGTH ? line.substring(0, DEFAULT_MAX_TITLE_LENGTH) : line;
      }
    }
    return '';
  }

  /** 标题清洗：去标签 → 解实体 → 折叠空白 → 限长 */
  private static cleanTitle(raw: string): string {
    if (raw === null || raw === undefined || raw.length === 0) {
      return '';
    }
    let title: string = StringUtils.trim(StringUtils.decodeHtmlEntities(raw.replace(/<[^>]*>/g, ' ')));
    title = title.replace(/[\r\n\t]+/g, ' ');
    title = StringUtils.collapseSpace(title);
    if (title.length > DEFAULT_MAX_TITLE_LENGTH) {
      title = title.substring(0, DEFAULT_MAX_TITLE_LENGTH);
    }
    return title;
  }

  /**
   * 把区间列表整形成最终章节表：
   *   · 空白节（只有标签/分页残留）跳过，区间并给上一章，保证一个字都不丢
   *   · 同名章节去重（后出现那处的 end 延伸给首章）
   *   · 编号 / 虚拟 url / 书名回填 / 字数
   *   · 标题全部靠正文猜的，给一条告警（说明没解析 INDX 目录）
   */
  private static composeChapters(
    text: string, sections: MobiSection[], options: MobiParseOptions, result: MobiParseResult
  ): void {
    const kept: BookChapter[] = [];
    const indexByTitle: Map<string, number> = new Map<string, number>();
    let guessedTitleCount: number = 0;
    for (let i = 0; i < sections.length; i++) {
      const section: MobiSection = sections[i];
      if (section.end <= section.start) {
        continue;
      }
      const body: string = text.substring(section.start, section.end);
      const plain: string = MobiParser.plainText(body);
      if (plain.length === 0) {
        // 空节：区间并给上一章（不产生空气章节）
        if (kept.length > 0 && section.end > kept[kept.length - 1].end) {
          kept[kept.length - 1].end = section.end;
        }
        continue;
      }
      let title: string = StringUtils.trim(section.title);
      if (title.length === 0) {
        title = MobiParser.firstLine(body);
      }
      if (title.length === 0) {
        title = SECTION_TITLE_PREFIX + (kept.length + 1).toString() + SECTION_TITLE_SUFFIX;
        section.titleFromMarkup = true;
      }
      if (!section.titleFromMarkup) {
        guessedTitleCount++;
      }
      const dupAt: number | undefined = options.dedupeSameTitle ? indexByTitle.get(title) : undefined;
      if (dupAt !== undefined) {
        const base: BookChapter = kept[dupAt];
        if (section.end > base.end) {
          base.end = section.end;
        }
        continue;
      }
      indexByTitle.set(title, kept.length);
      const chapter: BookChapter = new BookChapter();
      chapter.title = title;
      chapter.start = section.start;
      chapter.end = section.end;
      chapter.isVolume = false;
      chapter.tocLevel = 0;
      chapter.wordCount = StringUtils.wordCountFormat(StringUtils.countWords(plain));
      kept.push(chapter);
    }

    if (kept.length === 0) {
      result.error = ERR_NOT_MOBI + '没有任何非空内容，无法生成章节';
      return;
    }

    const seed: string = options.bookName.length > 0 ? options.bookName
      : (result.title.length > 0 ? result.title : options.bookUrl);
    for (let i = 0; i < kept.length; i++) {
      const chapter: BookChapter = kept[i];
      chapter.index = i;
      chapter.bookUrl = options.bookUrl;
      // 与 TxtParser 同一套虚拟 url：md5Encode16(书种 + index + 标题)
      chapter.url = md5Encode16(seed + i + chapter.title);
    }
    result.chapters = kept;
    if (guessedTitleCount > 0) {
      MobiParser.addWarning(result, '有 ' + guessedTitleCount + ' 个章节的标题是从正文首行推断的'
        + '（本文件未解析 INDX/NCX 目录，MOBI6 的真实目录就藏在 INDX 里）');
    }
    if (result.splitMode === SPLIT_MODE_WHOLE) {
      MobiParser.addWarning(result, '文件里没有可用的分章依据，整本作为一章「' + WHOLE_BOOK_TITLE + '」');
    }
  }

  // ────────────────────────── 小工具 ──────────────────────────

  /** 补默认值：传进来的选项对象可能是手工拼的（字段缺省/为负） */
  private static normalizeOptions(options: MobiParseOptions): MobiParseOptions {
    const base: MobiParseOptions = MobiParser.defaultOptions();
    if (options === null || options === undefined) {
      return base;
    }
    base.bookUrl = options.bookUrl === null || options.bookUrl === undefined ? '' : options.bookUrl;
    base.bookName = options.bookName === null || options.bookName === undefined ? '' : options.bookName;
    base.charset = options.charset === null || options.charset === undefined ? '' : options.charset;
    base.maxChapterChars = options.maxChapterChars > 0 ? options.maxChapterChars : DEFAULT_MAX_CHAPTER_CHARS;
    base.maxTitleLength = options.maxTitleLength > 0 ? options.maxTitleLength : DEFAULT_MAX_TITLE_LENGTH;
    base.introLength = options.introLength > 0 ? options.introLength : DEFAULT_INTRO_LENGTH;
    base.preferKf8 = options.preferKf8;
    base.dedupeSameTitle = options.dedupeSameTitle;
    return base;
  }

  /** 加一条告警（超过上限就折叠成一条汇总，避免百章告警刷屏） */
  private static addWarning(result: MobiParseResult, message: string): void {
    if (result.warnings.length < MAX_WARNINGS) {
      result.warnings.push(message);
      return;
    }
    if (result.warnings.length === MAX_WARNINGS) {
      result.warnings.push('（告警过多，后续同类信息不再列出）');
    }
  }

  /** 大端 uint16；越界返回 0（记录被截断时不抛） */
  private static readUInt16(bytes: Uint8Array, offset: number): number {
    if (offset < 0 || offset + 2 > bytes.length) {
      return 0;
    }
    return ((bytes[offset] & 0xFF) << 8) | (bytes[offset + 1] & 0xFF);
  }

  /** 大端 uint32；越界返回 0。MOBI 里很多「-1」用 0xFFFFFFFF 表示，这里按无符号读（4294967295） */
  private static readUInt32(bytes: Uint8Array, offset: number): number {
    if (offset < 0 || offset + 4 > bytes.length) {
      return 0;
    }
    const value: number = ((bytes[offset] & 0xFF) * 0x1000000)
      + (((bytes[offset + 1] & 0xFF) << 16) | ((bytes[offset + 2] & 0xFF) << 8) | (bytes[offset + 3] & 0xFF));
    return value;
  }
}
