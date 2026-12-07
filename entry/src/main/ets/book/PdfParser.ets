/**
 * 迁移自 legado: app/src/main/java/io/legado/app/model/localBook/PdfFile.kt（6583 B）
 *   · getChapterList()  → 按页切章（legado 用 PdfRenderer + PAGE_SIZE=10，这里默认 1 页 1 章）
 *   · getContent()      → 按章取正文
 *   · upBookInfo()/getImage() 渲染页面位图 → 改用「抽内嵌图片流」兜底扫描件（见下）
 *
 * 与 Kotlin 侧的差异（最大的差异是「渲染位图」换成了「抽文本层」）：
 *   · legado 的 PDF 通道其实是**整页位图渲染**：android.graphics.pdf.PdfRenderer 把每页画成
 *     Bitmap，正文是 `<img src="页码">`，阅读器当图片看，没有文本（搜索/朗读/换字号都不可能）。
 *     鸿蒙侧没有等价的本机 PDF 渲染器，与其照抄一个「只能看图片、不能选字」的通道，
 *     本文件按任务要求实现**文本层抽取**：解析 PDF 对象结构 → 解压内容流 → 按内容流的文本
 *     操作符还原文字，页码作章节。因此「PDF 里没有文本层」的扫描件在本文件里得不到正文，
 *     会明确报 scanned + error（见下「明确不支持」）。
 *   · Kotlin 侧靠 PdfRenderer 免掉的全部工作，这里自己做：
 *       xref 表 / xref 流（PDF 1.5+）/ 增量更新（/Prev 链）/ 对象流（/Type /ObjStm）/
 *       FlateDecode（含 PNG·TIFF 预测器）/ ASCIIHexDecode / ASCII85Decode / RunLengthDecode /
 *       ToUnicode CMap / Identity-H 双字节编码 / 简单字体的 WinAnsi 回退 /
 *       内容流的 Tj·TJ·'·" 文本操作符与 Td·TD·Tm·T*·BT·ET 的换行推断 / Form XObject 递归。
 *   · 解压：`@ohos.zlib` 的内存接口只有 `Zip.uncompress(dest, source, sourceLen)`（要预知输出大小），
 *     且它只吃 zlib 包装的数据；PDF 里还有**裸 deflate** 流（无 2 字节头），所以本文件另外
 *     自带一个纯 ArkTS 的 inflate（PdfFlate，含动态/静态 Huffman 与 stored 块）作为兜底 ——
 *     这样「zlib 抛错」不再等于「这页没字」。
 *   · 章节坐标系：PDF 没有「字节偏移」的概念，BookChapter.start/end 在这里是**页索引区间**
 *     [start, end)，不是文件字节偏移（Epub/Markdown 是字节偏移）。正文已随解析产出在
 *     PdfParseResult.pageTexts，阅读器直接按页区间取；需要重读时用 readChapterContent()。
 *   · 不写封面、不落盘图片：任务要求「抽文本层」，位图通道需要系统渲染器，鸿蒙侧没有。
 *
 * 明确不支持（写清原因，不含糊）：
 *   1) 加密 PDF（/Encrypt，含空用户口令的「权限加密」）：需要实现 RC4/AES + 标准安全处理器
 *      （R2~R6 的密钥派生与对象密钥），这是另一个量级的工程；本文件检测到 /Encrypt 就直接
 *      置 encrypted=true 并写 error，**不会**输出一堆乱码。
 *   2) 扫描件 OCR：不做 OCR（鸿蒙无内置引擎）。但已从内嵌 XObject 抽 DCT/JPX 图片流
 *      走图片章节通道：scanned=true + 图片路径写进 resourceUrl，不再写 error。
 *      只有连内嵌图片都没有时才报错。
 *   3) 复杂排版重排：多栏、表格、环绕图片的阅读顺序按内容流顺序拼接，不做版面分析
 *      （版面分析需要字形坐标聚类，超出「抽出文本层」的目标）；命中多栏时给 warning。
 *   4) 字体未内嵌且无 ToUnicode 的 CID 字体（Type0/Identity-H）：PDF 里只存字形编号，
 *      没有映射表就**无法**还原出字符。本文件对这类字体不输出任何字符（宁缺勿乱），
 *      并在 fontWarnings 里写明是哪一页的哪个字体 —— 这是「可识别地报字体不可解」。
 *   5) 内联图片（BI…ID…EI）只跳过不解析；图像/矢量图与文字层无关。
 */
import { BookChapter, md5Encode16 } from '../core/BookChapter';
import { zlib } from '@kit.BasicServicesKit';
import { Codec } from '../utils/Codec';
import { FileUtils } from '../utils/FileUtils';
import { StringUtils } from '../utils/StringUtils';

/* ═══════════ 常量 ═══════════ */

/** PDF 没有章级标题时按页切，每章标题模板（页码从 1 起） */
export const PDF_PAGE_TITLE_PREFIX: string = '第 ';
/** 每章标题后缀 */
export const PDF_PAGE_TITLE_SUFFIX: string = ' 页';

/** 多页一章时（pagesPerChapter > 1）的分隔符：`第 1-10 页` */
export const PDF_PAGE_RANGE_SEP: string = '-';

/** 整文件入内存的上限（256MB）：PDF 的 xref/对象流都要随机访问，只能整读 */
export const PDF_MAX_FILE_BYTES: number = 256 * 1024 * 1024;

/** 默认最多解析的页数（畸形 /Count 会把页树撑爆） */
export const PDF_DEFAULT_MAX_PAGES: number = 5000;

/** 认定「这一页有文本层」的最少字符数（低于它就当只有图） */
export const PDF_MIN_TEXT_CHARS: number = 24;

/** 一次解析最多记录的告警条数 */
export const PDF_MAX_WARNINGS: number = 30;

/** TJ 数组里小于这个值（千分之一 em）就补一个空格 */
export const PDF_TJ_SPACE_THRESHOLD: number = -180;

/** Form XObject 递归深度上限 */
export const PDF_MAX_FORM_DEPTH: number = 4;

/** 一页里「横向大跳」超过这个次数就当疑似多栏/表格（给一条 warning，不做重排） */
export const PDF_COLUMN_JUMP_WARN: number = 20;

/** 页树递归深度上限 */
export const PDF_MAX_TREE_DEPTH: number = 64;

/** 单个流解压后的上限（128MB） */
export const PDF_MAX_STREAM_BYTES: number = 128 * 1024 * 1024;

/** zlib 输出缓冲区的起始猜测 */
const INFLATE_INITIAL: number = 64 * 1024;

/* ═══════════ 选项 / 结果 ═══════════ */

/** 解压器抽象（线上实现是 @ohos.zlib；单测可注入 Node 版） */
export interface PdfInflater {
  inflate(data: Uint8Array): Promise<Uint8Array>;
}

/** PDF 文档级元数据（trailer 的 /Info） */
export class PdfDocInfo {
  title: string = '';
  author: string = '';
  subject: string = '';
  keywords: string = '';
  creator: string = '';
  producer: string = '';
  /** 原始日期字符串（PDF 的 D:YYYYMMDDHHmmSS 格式），不解析成时间 */
  creationDate: string = '';
}

/**
 * PDF 解析参数。全部字段必填，用 defaultOptions() 取默认值再改需要的那几项。
 */
export interface PdfParseOptions {
  /** 写入 BookChapter.bookUrl */
  bookUrl: string;
  /** 书名（参与章节虚拟 url 生成） */
  bookName: string;
  /** 每章页数：1 = 页码作章节（任务要求）；legado 的 PAGE_SIZE 是 10 */
  pagesPerChapter: number;
  /** 整文件入内存上限 */
  maxFileBytes: number;
  /** 最多解析页数 */
  maxPages: number;
  /** 是否抽文本（false 时只按页数建目录，快得多） */
  extractText: boolean;
  /** 注入解压器；null = 用 @ohos.zlib（失败自动退纯 ArkTS inflate） */
  inflater: PdfInflater | null;
  /** 图片输出目录（默认 <filesDir>/pdf-images/<md5>）。扫描页的 JPG/JP2 原样落盘 */
  imageDir?: string;
  /** 是否抽取扫描页内嵌图片（默认 true） */
  extractImages?: boolean;
}

/** 解析结果 */
export class PdfParseResult {
  /** 章节列表（start/end 是**页索引区间**，不是字节偏移） */
  chapters: BookChapter[] = [];
  /** 每页的文本层（与页序一一对应；抽不到文本的页是空串） */
  pageTexts: string[] = [];
  /** 总页数 */
  pageCount: number = 0;
  /** 有文本层的页数 */
  textPageCount: number = 0;
  /** 文件字节数 */
  totalLength: number = 0;
  /** %PDF-x.y 里的版本号 */
  pdfVersion: string = '';
  /** 文档元数据 */
  info: PdfDocInfo = new PdfDocInfo();
  /** 是否加密（加密时不抽文本） */
  encrypted: boolean = false;
  /** 是否疑似扫描件（有页但没有任何文本层） */
  scanned: boolean = false;
  /** 每页抽出的内嵌图片路径（与页序一一对应）；没有图片为空数组 */
  pageImagePaths: string[][] = [];
  /** 走没走 xref 流 / 对象流（排查用） */
  usedXrefStream: boolean = false;
  usedObjectStream: boolean = false;
  /** 字体不可解的清单（每项形如「第 3 页 /SimSun: 无 ToUnicode CMap」） */
  fontWarnings: string[] = [];
  /** 告警：xref 损坏走了重建、字体缺失、多栏排版等 */
  warnings: string[] = [];
  /** 致命错误（不抛异常）；空串 = 成功 */
  error: string = '';
}

/* ═══════════ PDF 值 ═══════════ */

/** PDF 对象的取值类别 */
export enum PdfValueKind {
  NULL = 0,
  BOOLEAN = 1,
  NUMBER = 2,
  STRING = 3,
  NAME = 4,
  ARRAY = 5,
  DICT = 6,
  STREAM = 7,
  REF = 8,
  /** 内容流里的操作符、以及 CMap 里的 beginbfchar 这类关键字 */
  KEYWORD = 9
}

/**
 * 一个 PDF 值。
 * ArkTS 没有 `any`/联合类型走天下这一套（CONVENTIONS §1），所以用「一个类 + kind 判别」，
 * 各字段按 kind 取用。这样既有明确类型，又不用为每种值写一个子类去类型转换。
 */
export class PdfValue {
  kind: PdfValueKind = PdfValueKind.NULL;
  /** NUMBER 的数值 / BOOLEAN 的取值 */
  numValue: number = 0;
  boolValue: boolean = false;
  /** NAME 的名字（不含 `/`）、STRING 解码后的文本、KEYWORD 的关键字 */
  textValue: string = '';
  /** STRING 的原始字节（ToUnicode 里要按字节看） */
  bytesValue: Uint8Array = new Uint8Array(0);
  /** ARRAY 的元素 */
  items: PdfValue[] = [];
  /** DICT / STREAM 的键值表 */
  dict: Map<string, PdfValue> | null = null;
  /** STREAM 在文件里的数据区间（不含 stream/endstream 关键字） */
  dataStart: number = 0;
  dataEnd: number = 0;
  /** REF 指向的对象号与代号 */
  refNum: number = 0;
  refGen: number = 0;

  constructor(kind: PdfValueKind) {
    this.kind = kind;
  }

  static ofNumber(value: number): PdfValue {
    const v: PdfValue = new PdfValue(PdfValueKind.NUMBER);
    v.numValue = value;
    return v;
  }

  static ofName(name: string): PdfValue {
    const v: PdfValue = new PdfValue(PdfValueKind.NAME);
    v.textValue = name;
    return v;
  }

  static ofRef(num: number, gen: number): PdfValue {
    const v: PdfValue = new PdfValue(PdfValueKind.REF);
    v.refNum = num;
    v.refGen = gen;
    return v;
  }

  static ofString(bytes: Uint8Array): PdfValue {
    const v: PdfValue = new PdfValue(PdfValueKind.STRING);
    v.bytesValue = bytes;
    v.textValue = PdfValue.decodeTextBytes(bytes);
    return v;
  }

  static ofKeyword(word: string): PdfValue {
    const v: PdfValue = new PdfValue(PdfValueKind.KEYWORD);
    v.textValue = word;
    return v;
  }

  static ofArray(items: PdfValue[]): PdfValue {
    const v: PdfValue = new PdfValue(PdfValueKind.ARRAY);
    v.items = items;
    return v;
  }

  static ofDict(dict: Map<string, PdfValue>): PdfValue {
    const v: PdfValue = new PdfValue(PdfValueKind.DICT);
    v.dict = dict;
    return v;
  }

  static ofStream(dict: Map<string, PdfValue>, start: number, end: number): PdfValue {
    const v: PdfValue = new PdfValue(PdfValueKind.STREAM);
    v.dict = dict;
    v.dataStart = start;
    v.dataEnd = end;
    return v;
  }

  /** 字典取值；非字典或没有该键返回 null */
  get(key: string): PdfValue | null {
    if (this.dict === null) {
      return null;
    }
    const hit: PdfValue | undefined = this.dict.get(key);
    return hit === undefined ? null : hit;
  }

  /** 是否有某个键 */
  has(key: string): boolean {
    return this.dict !== null && this.dict.has(key);
  }

  /** NAME 是否是 name（`/Type /Page` 这类判定） */
  isName(name: string): boolean {
    return this.kind === PdfValueKind.NAME && this.textValue === name;
  }

  /** 字典里 /Key 是不是指定的名字 */
  keyIsName(key: string, name: string): boolean {
    const v: PdfValue | null = this.get(key);
    return v !== null && v.isName(name);
  }

  /** 取数字；不是数字返回 fallback */
  asNumber(fallback: number): number {
    return this.kind === PdfValueKind.NUMBER ? this.numValue : fallback;
  }

  /** 取文本；NAME/STRING/KEYWORD 都算 */
  asText(): string {
    if (this.kind === PdfValueKind.STRING || this.kind === PdfValueKind.NAME
      || this.kind === PdfValueKind.KEYWORD) {
      return this.textValue;
    }
    return '';
  }

  /**
   * PDF 文本串解码：FE FF 开头是 UTF-16BE，否则按 PDFDocEncoding（低区与 Latin-1 一致，
   * 高区差异极小且只影响元数据，按 Latin-1 处理并注明）。
   */
  static decodeTextBytes(bytes: Uint8Array): string {
    if (bytes.length >= 2 && (bytes[0] & 0xFF) === 0xFE && (bytes[1] & 0xFF) === 0xFF) {
      let out: string = '';
      for (let i = 2; i + 1 < bytes.length; i += 2) {
        out += String.fromCharCode(((bytes[i] & 0xFF) << 8) | (bytes[i + 1] & 0xFF));
      }
      return out;
    }
    let out: string = '';
    for (let i = 0; i < bytes.length; i++) {
      out += String.fromCharCode(bytes[i] & 0xFF);
    }
    return out;
  }
}

/* ═══════════ PDF 词法/语法分析 ═══════════ */

/** 空白与分隔符判定（PDF 1.7 §7.2.2） */
function isPdfWhitespace(code: number): boolean {
  return code === 0x00 || code === 0x09 || code === 0x0A || code === 0x0C || code === 0x0D || code === 0x20;
}

function isPdfDelimiter(code: number): boolean {
  return code === 0x28 || code === 0x29 || code === 0x3C || code === 0x3E || code === 0x5B
    || code === 0x5D || code === 0x7B || code === 0x7D || code === 0x2F || code === 0x25;
}

function hexValueOf(code: number): number {
  if (code >= 48 && code <= 57) {
    return code - 48;
  }
  if (code >= 65 && code <= 70) {
    return code - 55;
  }
  if (code >= 97 && code <= 102) {
    return code - 87;
  }
  return -1;
}

/**
 * PDF 语法分析器：在整份文件字节上按位置解析值。
 * 内容流、CMap、对象体都用它 —— 一套词法，三种用途。
 */
export class PdfLexer {
  data: Uint8Array;
  pos: number = 0;
  /** 解析深度（嵌套数组/字典） */
  private depth: number = 0;

  constructor(data: Uint8Array, pos: number) {
    this.data = data;
    this.pos = pos;
  }

  atEnd(): boolean {
    return this.pos >= this.data.length;
  }

  /** 跳过空白与注释 */
  skipWhitespace(): void {
    while (this.pos < this.data.length) {
      const code: number = this.data[this.pos] & 0xFF;
      if (isPdfWhitespace(code)) {
        this.pos++;
        continue;
      }
      if (code === 0x25) {
        // % 注释到行尾
        while (this.pos < this.data.length) {
          const c: number = this.data[this.pos] & 0xFF;
          this.pos++;
          if (c === 0x0A || c === 0x0D) {
            break;
          }
        }
        continue;
      }
      break;
    }
  }

  peek(): number {
    return this.pos < this.data.length ? (this.data[this.pos] & 0xFF) : -1;
  }

  /** 读一个值；文件尾返回 NULL 值 */
  readValue(): PdfValue {
    if (this.depth > 64) {
      return new PdfValue(PdfValueKind.NULL);
    }
    this.skipWhitespace();
    if (this.pos >= this.data.length) {
      return new PdfValue(PdfValueKind.NULL);
    }
    const code: number = this.data[this.pos] & 0xFF;
    if (code === 0x2F) {
      return PdfValue.ofName(this.readName());
    }
    if (code === 0x28) {
      return PdfValue.ofString(this.readLiteralString());
    }
    if (code === 0x3C) {
      // `<<` 字典 或 `<` 十六进制串
      if (this.pos + 1 < this.data.length && (this.data[this.pos + 1] & 0xFF) === 0x3C) {
        return this.readDictOrStream();
      }
      return PdfValue.ofString(this.readHexString());
    }
    if (code === 0x5B) {
      return this.readArray();
    }
    if (code === 0x5D || code === 0x3E || code === 0x29) {
      // 收尾符号：交给调用方（readArray/readDict 会先判断），这里当空值吞掉一个字节
      this.pos++;
      return new PdfValue(PdfValueKind.NULL);
    }
    if (code === 0x7B || code === 0x7D) {
      this.pos++;
      return new PdfValue(PdfValueKind.NULL);
    }
    // 数字 / 关键字
    if ((code >= 48 && code <= 57) || code === 0x2B || code === 0x2D || code === 0x2E) {
      return this.readNumberOrRef();
    }
    const word: string = this.readKeyword();
    if (word === 'true') {
      const v: PdfValue = new PdfValue(PdfValueKind.BOOLEAN);
      v.boolValue = true;
      v.numValue = 1;
      return v;
    }
    if (word === 'false') {
      const v: PdfValue = new PdfValue(PdfValueKind.BOOLEAN);
      v.boolValue = false;
      return v;
    }
    if (word === 'null' || word.length === 0) {
      return new PdfValue(PdfValueKind.NULL);
    }
    return PdfValue.ofKeyword(word);
  }

  /** `/Name`（支持 `#XX` 转义） */
  readName(): string {
    if (this.peek() === 0x2F) {
      this.pos++;
    }
    let out: string = '';
    while (this.pos < this.data.length) {
      const code: number = this.data[this.pos] & 0xFF;
      if (isPdfWhitespace(code) || isPdfDelimiter(code)) {
        break;
      }
      if (code === 0x23 && this.pos + 2 < this.data.length) {
        const hi: number = hexValueOf(this.data[this.pos + 1] & 0xFF);
        const lo: number = hexValueOf(this.data[this.pos + 2] & 0xFF);
        if (hi >= 0 && lo >= 0) {
          out += String.fromCharCode((hi << 4) | lo);
          this.pos += 3;
          continue;
        }
      }
      out += String.fromCharCode(code);
      this.pos++;
    }
    return out;
  }

  /** `(...)` 字面串（括号配对 + 转义 + 八进制） */
  readLiteralString(): Uint8Array {
    if (this.peek() === 0x28) {
      this.pos++;
    }
    const out: number[] = [];
    let nest: number = 1;
    while (this.pos < this.data.length) {
      const code: number = this.data[this.pos] & 0xFF;
      this.pos++;
      if (code === 0x5C) {
        // 反斜杠转义
        if (this.pos >= this.data.length) {
          break;
        }
        const esc: number = this.data[this.pos] & 0xFF;
        this.pos++;
        if (esc === 0x6E) {
          out.push(0x0A);
        } else if (esc === 0x72) {
          out.push(0x0D);
        } else if (esc === 0x74) {
          out.push(0x09);
        } else if (esc === 0x62) {
          out.push(0x08);
        } else if (esc === 0x66) {
          out.push(0x0C);
        } else if (esc === 0x28 || esc === 0x29 || esc === 0x5C) {
          out.push(esc);
        } else if (esc === 0x0A || esc === 0x0D) {
          // 续行：丢了
          if (esc === 0x0D && this.pos < this.data.length && (this.data[this.pos] & 0xFF) === 0x0A) {
            this.pos++;
          }
        } else if (esc >= 48 && esc <= 55) {
          // 八进制最多 3 位
          let value: number = esc - 48;
          let count: number = 1;
          while (count < 3 && this.pos < this.data.length) {
            const next: number = this.data[this.pos] & 0xFF;
            if (next < 48 || next > 55) {
              break;
            }
            value = value * 8 + (next - 48);
            this.pos++;
            count++;
          }
          out.push(value & 0xFF);
        } else {
          out.push(esc);
        }
        continue;
      }
      if (code === 0x28) {
        nest++;
        out.push(code);
        continue;
      }
      if (code === 0x29) {
        nest--;
        if (nest === 0) {
          break;
        }
        out.push(code);
        continue;
      }
      if (code === 0x0D) {
        // 串里的裸换行统一成 \n
        if (this.pos < this.data.length && (this.data[this.pos] & 0xFF) === 0x0A) {
          this.pos++;
        }
        out.push(0x0A);
        continue;
      }
      out.push(code);
    }
    return toUint8(out);
  }

  /** `<...>` 十六进制串（奇数位补 0） */
  readHexString(): Uint8Array {
    if (this.peek() === 0x3C) {
      this.pos++;
    }
    const nibbles: number[] = [];
    while (this.pos < this.data.length) {
      const code: number = this.data[this.pos] & 0xFF;
      this.pos++;
      if (code === 0x3E) {
        break;
      }
      if (isPdfWhitespace(code)) {
        continue;
      }
      const v: number = hexValueOf(code);
      if (v >= 0) {
        nibbles.push(v);
      }
    }
    if (nibbles.length % 2 !== 0) {
      nibbles.push(0);
    }
    const out: Uint8Array = new Uint8Array(nibbles.length / 2);
    for (let i = 0; i < out.length; i++) {
      out[i] = ((nibbles[i * 2] << 4) | nibbles[i * 2 + 1]) & 0xFF;
    }
    return out;
  }

  /** `[ ... ]` */
  readArray(): PdfValue {
    if (this.peek() === 0x5B) {
      this.pos++;
    }
    this.depth++;
    const items: PdfValue[] = [];
    let guard: number = 0;
    while (this.pos < this.data.length && guard < 1000000) {
      guard++;
      this.skipWhitespace();
      const code: number = this.peek();
      if (code === 0x5D) {
        this.pos++;
        break;
      }
      if (code < 0) {
        break;
      }
      const before: number = this.pos;
      const value: PdfValue = this.readValue();
      if (this.pos === before) {
        this.pos++;
        continue;
      }
      items.push(value);
    }
    this.depth--;
    return PdfValue.ofArray(items);
  }

  /** `<< ... >>`，紧跟 `stream` 关键字时升级成流 */
  readDictOrStream(): PdfValue {
    this.pos += 2;
    this.depth++;
    const dict: Map<string, PdfValue> = new Map<string, PdfValue>();
    let guard: number = 0;
    while (this.pos < this.data.length && guard < 100000) {
      guard++;
      this.skipWhitespace();
      const code: number = this.peek();
      if (code < 0) {
        break;
      }
      if (code === 0x3E && this.pos + 1 < this.data.length
        && (this.data[this.pos + 1] & 0xFF) === 0x3E) {
        this.pos += 2;
        break;
      }
      if (code !== 0x2F) {
        // 非名字键：跳过（损坏的字典）
        this.pos++;
        continue;
      }
      const key: string = this.readName();
      const value: PdfValue = this.readValue();
      dict.set(key, value);
    }
    this.depth--;
    // 紧跟 stream？
    const save: number = this.pos;
    this.skipWhitespace();
    if (this.matchesWord('stream')) {
      let start: number = this.pos + 6;
      // `stream` 之后应跟 CRLF 或 LF
      if (start < this.data.length && (this.data[start] & 0xFF) === 0x0D) {
        start++;
      }
      if (start < this.data.length && (this.data[start] & 0xFF) === 0x0A) {
        start++;
      }
      const declared: PdfValue | null = dict.get('Length') === undefined ? null : dict.get('Length') as PdfValue;
      let end: number = -1;
      if (declared !== null && declared.kind === PdfValueKind.NUMBER) {
        const candidate: number = start + declared.numValue;
        if (candidate <= this.data.length && this.endstreamNear(candidate)) {
          end = candidate;
        }
      }
      if (end < 0) {
        // 退化成向前扫 endstream
        end = this.scanEndstream(start);
      }
      this.pos = end;
      // 跳过 endstream 关键字，让调用方能接着读 `endobj`
      const after: number = this.scanEndstreamEnd(end);
      this.pos = after;
      return PdfValue.ofStream(dict, start, end);
    }
    this.pos = save;
    return PdfValue.ofDict(dict);
  }

  /** 当前位置是否是某关键字（后面必须是分隔符/空白） */
  matchesWord(word: string): boolean {
    if (this.pos + word.length > this.data.length) {
      return false;
    }
    for (let i = 0; i < word.length; i++) {
      if ((this.data[this.pos + i] & 0xFF) !== word.charCodeAt(i)) {
        return false;
      }
    }
    const after: number = this.pos + word.length;
    if (after >= this.data.length) {
      return true;
    }
    const code: number = this.data[after] & 0xFF;
    return isPdfWhitespace(code) || isPdfDelimiter(code);
  }

  /** candidate 之后（允许少量空白）是否就是 endstream */
  private endstreamNear(candidate: number): boolean {
    let pos: number = candidate;
    let guard: number = 0;
    while (pos < this.data.length && guard < 8) {
      guard++;
      const code: number = this.data[pos] & 0xFF;
      if (isPdfWhitespace(code)) {
        pos++;
        continue;
      }
      break;
    }
    const saved: number = this.pos;
    this.pos = pos;
    const ok: boolean = this.matchesWord('endstream');
    this.pos = saved;
    return ok;
  }

  /** 从 start 起找 `endstream`，返回它前面的字节偏移 */
  private scanEndstream(start: number): number {
    const needle: string = 'endstream';
    let i: number = start;
    while (i + needle.length <= this.data.length) {
      if ((this.data[i] & 0xFF) === 0x65) {
        let hit: boolean = true;
        for (let k = 0; k < needle.length; k++) {
          if ((this.data[i + k] & 0xFF) !== needle.charCodeAt(k)) {
            hit = false;
            break;
          }
        }
        if (hit) {
          let end: number = i;
          // 去掉 endstream 前的 EOL
          if (end > start && (this.data[end - 1] & 0xFF) === 0x0A) {
            end--;
          }
          if (end > start && (this.data[end - 1] & 0xFF) === 0x0D) {
            end--;
          }
          return end;
        }
      }
      i++;
    }
    return this.data.length;
  }

  /** endstream 关键字之后的偏移 */
  private scanEndstreamEnd(from: number): number {
    const needle: string = 'endstream';
    let i: number = from;
    while (i + needle.length <= this.data.length) {
      if ((this.data[i] & 0xFF) === 0x65) {
        let hit: boolean = true;
        for (let k = 0; k < needle.length; k++) {
          if ((this.data[i + k] & 0xFF) !== needle.charCodeAt(k)) {
            hit = false;
            break;
          }
        }
        if (hit) {
          return i + needle.length;
        }
      }
      i++;
    }
    return this.data.length;
  }

  /** 数字；若形如 `n g R` 则是间接引用 */
  readNumberOrRef(): PdfValue {
    const first: number = this.readNumberToken();
    const save: number = this.pos;
    // 尝试 `gen R`
    this.skipWhitespace();
    if (this.peek() >= 48 && this.peek() <= 57) {
      const secondStart: number = this.pos;
      const gen: number = this.readNumberToken();
      this.skipWhitespace();
      if (this.peek() === 0x52) {
        this.pos++;
        const after: number = this.peek();
        if (after < 0 || isPdfWhitespace(after) || isPdfDelimiter(after)) {
          return PdfValue.ofRef(Math.trunc(first), Math.trunc(gen));
        }
      }
      this.pos = secondStart;
    }
    this.pos = save;
    return PdfValue.ofNumber(first);
  }

  /** 读一个数字 token（整数或小数） */
  readNumberToken(): number {
    let sign: number = 1;
    if (this.peek() === 0x2D) {
      sign = -1;
      this.pos++;
    } else if (this.peek() === 0x2B) {
      this.pos++;
    }
    let intPart: number = 0;
    let fracPart: number = 0;
    let fracScale: number = 1;
    let seenDigit: boolean = false;
    let seenDot: boolean = false;
    while (this.pos < this.data.length) {
      const code: number = this.data[this.pos] & 0xFF;
      if (code >= 48 && code <= 57) {
        seenDigit = true;
        if (seenDot) {
          fracScale = fracScale * 10;
          fracPart = fracPart * 10 + (code - 48);
        } else {
          intPart = intPart * 10 + (code - 48);
        }
        this.pos++;
        continue;
      }
      if (code === 0x2E && !seenDot) {
        seenDot = true;
        this.pos++;
        continue;
      }
      break;
    }
    if (!seenDigit) {
      return 0;
    }
    return sign * (intPart + (fracScale > 1 ? fracPart / fracScale : 0));
  }

  /** 关键字 / 操作符（读到空白或分隔符为止） */
  readKeyword(): string {
    let out: string = '';
    while (this.pos < this.data.length) {
      const code: number = this.data[this.pos] & 0xFF;
      if (isPdfWhitespace(code) || isPdfDelimiter(code)) {
        break;
      }
      out += String.fromCharCode(code);
      this.pos++;
    }
    if (out.length === 0) {
      this.pos++;
    }
    return out;
  }
}

/** number[] → Uint8Array */
function toUint8(values: number[]): Uint8Array {
  const out: Uint8Array = new Uint8Array(values.length);
  for (let i = 0; i < values.length; i++) {
    out[i] = values[i] & 0xFF;
  }
  return out;
}

/* ═══════════ 纯 ArkTS inflate（FlateDecode 的兜底） ═══════════ */

/** 定长编码表（canonical Huffman，位优先解码） */
class PdfHuffman {
  /** 各码长的码字个数（下标即码长 1..15） */
  counts: number[] = [];
  /** 按码长排序后的符号表 */
  symbols: number[] = [];

  /** 由码长表填好 counts / symbols（canonical Huffman 的标准做法） */
  initTables(lengths: number[]): void {
    const counts: number[] = new Array<number>(16);
    for (let i = 0; i < 16; i++) {
      counts[i] = 0;
    }
    for (let i = 0; i < lengths.length; i++) {
      counts[lengths[i]]++;
    }
    counts[0] = 0;
    const offsets: number[] = new Array<number>(16);
    let sum: number = 0;
    for (let i = 1; i < 16; i++) {
      offsets[i] = sum;
      sum += counts[i];
    }
    const symbols: number[] = new Array<number>(sum);
    for (let i = 0; i < lengths.length; i++) {
      if (lengths[i] !== 0) {
        symbols[offsets[lengths[i]]] = i;
        offsets[lengths[i]]++;
      }
    }
    this.counts = counts;
    this.symbols = symbols;
  }
}

/** 位读取器（低位优先，与 DEFLATE 一致） */
class PdfBitReader {
  data: Uint8Array;
  pos: number = 0;
  bitBuf: number = 0;
  bitCnt: number = 0;

  constructor(data: Uint8Array, pos: number) {
    this.data = data;
    this.pos = pos;
  }

  /** 读 n 位（n <= 24，低位优先） */
  bits(n: number): number {
    while (this.bitCnt < n) {
      if (this.pos >= this.data.length) {
        // 数据不足（截断的流）：已有的位去掉，缺的补 0，能解多少算多少
        const partial: number = this.bitBuf & ((1 << this.bitCnt) - 1);
        this.bitBuf = 0;
        this.bitCnt = 0;
        return partial & ((1 << n) - 1);
      }
      this.bitBuf = (this.bitBuf | ((this.data[this.pos] & 0xFF) << this.bitCnt)) >>> 0;
      this.pos++;
      this.bitCnt += 8;
    }
    const value: number = this.bitBuf & ((1 << n) - 1);
    this.bitBuf = this.bitBuf >>> n;
    this.bitCnt -= n;
    return value;
  }

  /** 对齐到字节边界 */
  align(): void {
    const drop: number = this.bitCnt & 7;
    this.bitBuf = this.bitBuf >>> drop;
    this.bitCnt -= drop;
  }

  /** 直接读一个字节（已对齐） */
  byte(): number {
    if (this.bitCnt >= 8) {
      const v: number = this.bitBuf & 0xFF;
      this.bitBuf = this.bitBuf >>> 8;
      this.bitCnt -= 8;
      return v;
    }
    if (this.pos >= this.data.length) {
      return -1;
    }
    const v: number = this.data[this.pos] & 0xFF;
    this.pos++;
    return v;
  }

  /** 解一个符号 */
  decode(h: PdfHuffman): number {
    let code: number = 0;
    let first: number = 0;
    let index: number = 0;
    for (let len = 1; len < 16; len++) {
      code |= this.bits(1);
      const count: number = h.counts[len];
      if (code - first < count) {
        return h.symbols[index + (code - first)];
      }
      index += count;
      first = (first + count) << 1;
      code = code << 1;
    }
    return -1;
  }
}

/** 可增长的字节输出 */
class PdfByteSink {
  data: Uint8Array = new Uint8Array(4096);
  length: number = 0;

  push(value: number): void {
    if (this.length >= this.data.length) {
      const grown: Uint8Array = new Uint8Array(this.data.length * 2);
      grown.set(this.data, 0);
      this.data = grown;
    }
    this.data[this.length] = value & 0xFF;
    this.length++;
  }

  /** 从 offset 处复制 length 个字节（允许重叠，DEFLATE 的 LZ77 语义） */
  copyBack(distance: number, count: number): void {
    let from: number = this.length - distance;
    if (from < 0) {
      from = 0;
    }
    for (let i = 0; i < count; i++) {
      const value: number = this.data[from + i];
      this.push(value);
    }
  }

  result(): Uint8Array {
    return this.data.subarray(0, this.length);
  }
}

/**
 * FlateDecode 的纯 ArkTS 实现（RFC 1951 的 inflate + zlib 头的可选剥离）。
 * 作用：`@ohos.zlib` 只吃 zlib 包装的数据，而 PDF/UMD 里存在**裸 deflate** 流；
 * 另外它让「解压」这段逻辑可以脱离平台 API 做单测。
 * 支持 stored / 固定 Huffman / 动态 Huffman 三类块，忽略 zlib 尾部的 Adler-32。
 */
export class PdfFlate {
  /** 固定 Huffman 的码长表（先用一次构建） */
  private static fixedLit: PdfHuffman | null = null;
  private static fixedDist: PdfHuffman | null = null;

  /** 长度码的基值与额外位数 */
  private static readonly LENGTH_BASE: number[] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
  ];
  private static readonly LENGTH_EXTRA: number[] = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
  ];
  /** 距离码的基值与额外位数 */
  private static readonly DIST_BASE: number[] = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
  ];
  private static readonly DIST_EXTRA: number[] = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
  ];
  /** 动态块的码长码顺序 */
  private static readonly CODE_LENGTH_ORDER: number[] = [
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
  ];

  /**
   * 解压。自动判断是不是 zlib 包装（0x78 开头且校验位对得上），是就跳过 2 字节头。
   * 失败返回空数组（不抛）。
   */
  static inflate(data: Uint8Array): Uint8Array {
    if (data.length === 0) {
      return new Uint8Array(0);
    }
    const out: Uint8Array = PdfFlate.inflateFrom(data, 0);
    if (out.length > 0) {
      return out;
    }
    if (data.length > 2 && (data[0] & 0xFF) === 0x78) {
      return PdfFlate.inflateFrom(data, 2);
    }
    return new Uint8Array(0);
  }

  /** 从指定偏移开始 inflate */
  private static inflateFrom(data: Uint8Array, start: number): Uint8Array {
    const reader: PdfBitReader = new PdfBitReader(data, start);
    const sink: PdfByteSink = new PdfByteSink();
    let guard: number = 0;
    while (reader.pos <= data.length && guard < 100000) {
      guard++;
      const final: number = reader.bits(1);
      const type: number = reader.bits(2);
      if (type === 0) {
        reader.align();
        const len: number = (reader.byte() & 0xFF) | ((reader.byte() & 0xFF) << 8);
        const nlen: number = (reader.byte() & 0xFF) | ((reader.byte() & 0xFF) << 8);
        if (((len ^ 0xFFFF) & 0xFFFF) !== nlen) {
          return sink.result();
        }
        for (let i = 0; i < len; i++) {
          const b: number = reader.byte();
          if (b < 0) {
            return sink.result();
          }
          sink.push(b);
        }
      } else if (type === 1 || type === 2) {
        let lit: PdfHuffman;
        let dist: PdfHuffman;
        if (type === 1) {
          const built: PdfHuffman[] = PdfFlate.fixedTables();
          lit = built[0];
          dist = built[1];
        } else {
          const dynamic: PdfHuffman[] | null = PdfFlate.readDynamicTables(reader);
          if (dynamic === null) {
            return sink.result();
          }
          lit = dynamic[0];
          dist = dynamic[1];
        }
        if (!PdfFlate.inflateBlock(reader, sink, lit, dist)) {
          return sink.result();
        }
      } else {
        // 非法块类型
        return sink.result();
      }
      if (final === 1) {
        break;
      }
    }
    return sink.result();
  }

  /** 固定 Huffman 表（懒构建：literal/length 288 个，distance 30 个） */
  private static fixedTables(): PdfHuffman[] {
    if (PdfFlate.fixedLit === null || PdfFlate.fixedDist === null) {
      const litLengths: number[] = new Array<number>(288);
      for (let i = 0; i < 288; i++) {
        if (i < 144) {
          litLengths[i] = 8;
        } else if (i < 256) {
          litLengths[i] = 9;
        } else if (i < 280) {
          litLengths[i] = 7;
        } else {
          litLengths[i] = 8;
        }
      }
      const distLengths: number[] = new Array<number>(30);
      for (let i = 0; i < 30; i++) {
        distLengths[i] = 5;
      }
      const lit: PdfHuffman = new PdfHuffman();
      lit.initTables(litLengths);
      const dist: PdfHuffman = new PdfHuffman();
      dist.initTables(distLengths);
      PdfFlate.fixedLit = lit;
      PdfFlate.fixedDist = dist;
    }
    return [PdfFlate.fixedLit, PdfFlate.fixedDist];
  }

  /** 读动态 Huffman 的码长表并构建两棵树 */
  private static readDynamicTables(reader: PdfBitReader): PdfHuffman[] | null {
    const hlit: number = reader.bits(5) + 257;
    const hdist: number = reader.bits(5) + 1;
    const hclen: number = reader.bits(4) + 4;
    const codeLengths: number[] = new Array<number>(19);
    for (let i = 0; i < 19; i++) {
      codeLengths[i] = 0;
    }
    for (let i = 0; i < hclen; i++) {
      codeLengths[PdfFlate.CODE_LENGTH_ORDER[i]] = reader.bits(3);
    }
    const codeTree: PdfHuffman = new PdfHuffman();
    codeTree.initTables(codeLengths);
    const lengths: number[] = new Array<number>(hlit + hdist);
    let index: number = 0;
    while (index < hlit + hdist) {
      const sym: number = reader.decode(codeTree);
      if (sym < 0) {
        return null;
      }
      if (sym < 16) {
        lengths[index] = sym;
        index++;
        continue;
      }
      let repeat: number = 0;
      let value: number = 0;
      if (sym === 16) {
        if (index === 0) {
          return null;
        }
        value = lengths[index - 1];
        repeat = 3 + reader.bits(2);
      } else if (sym === 17) {
        value = 0;
        repeat = 3 + reader.bits(3);
      } else if (sym === 18) {
        value = 0;
        repeat = 11 + reader.bits(7);
      } else {
        return null;
      }
      for (let i = 0; i < repeat && index < hlit + hdist; i++) {
        lengths[index] = value;
        index++;
      }
    }
    const litLengths: number[] = lengths.slice(0, hlit);
    const distLengths: number[] = lengths.slice(hlit, hlit + hdist);
    const lit: PdfHuffman = new PdfHuffman();
    lit.initTables(litLengths);
    const dist: PdfHuffman = new PdfHuffman();
    dist.initTables(distLengths);
    return [lit, dist];
  }

  /** 解一个 Huffman 压缩块（长度/距离对） */
  private static inflateBlock(
    reader: PdfBitReader,
    sink: PdfByteSink,
    lit: PdfHuffman,
    dist: PdfHuffman
  ): boolean {
    let guard: number = 0;
    while (guard < 10000000) {
      guard++;
      const sym: number = reader.decode(lit);
      if (sym < 0) {
        return false;
      }
      if (sym < 256) {
        sink.push(sym);
        continue;
      }
      if (sym === 256) {
        return true;
      }
      const lengthIndex: number = sym - 257;
      if (lengthIndex < 0 || lengthIndex >= PdfFlate.LENGTH_BASE.length) {
        return false;
      }
      const length: number = PdfFlate.LENGTH_BASE[lengthIndex]
        + reader.bits(PdfFlate.LENGTH_EXTRA[lengthIndex]);
      const distSym: number = reader.decode(dist);
      if (distSym < 0 || distSym >= PdfFlate.DIST_BASE.length) {
        return false;
      }
      const distance: number = PdfFlate.DIST_BASE[distSym]
        + reader.bits(PdfFlate.DIST_EXTRA[distSym]);
      if (distance <= 0 || distance > sink.length) {
        // 距离越界：数据坏了，停在这
        return false;
      }
      sink.copyBack(distance, length);
    }
    return true;
  }
}

/**
 * @ohos.zlib 的内存解压（主路径）。
 * `Zip.uncompress(dest, source, sourceLen)` 要求预知输出大小，按「翻倍重试」逼近；
 * zlib 包装不匹配（PDF 里的裸 deflate）时它的抛错会被上层捕获，再退纯 ArkTS 的 PdfFlate。
 */
export class ZlibPdfInflater implements PdfInflater {
  async inflate(data: Uint8Array): Promise<Uint8Array> {
    if (data.length === 0) {
      return new Uint8Array(0);
    }
    if (data.length > 2 && (data[0] & 0xFF) !== 0x78) {
      // 裸 deflate：@ohos.zlib 的 uncompress 只吃 zlib 包装，直接走纯实现
      return PdfFlate.inflate(data);
    }
    const zip: zlib.Zip = zlib.createZipSync();
    const source: ArrayBuffer = toArrayBuffer(data);
    let capacity: number = Math.max(INFLATE_INITIAL, data.length * 4);
    while (capacity <= PDF_MAX_STREAM_BYTES) {
      const dest: ArrayBuffer = new ArrayBuffer(capacity);
      try {
        const info: zlib.ZipOutputInfo = await zip.uncompress(dest, source, data.length);
        const size: number = info.destLen > 0 ? info.destLen : capacity;
        return new Uint8Array(dest, 0, size);
      } catch (e) {
        // 输出缓冲区不够会抛 17800007；其它错误退纯实现
      }
      capacity = capacity * 2;
    }
    return PdfFlate.inflate(data);
  }
}

/** Uint8Array → ArrayBuffer（复制，因为视图可能带偏移） */
function toArrayBuffer(data: Uint8Array): ArrayBuffer {
  const buffer: ArrayBuffer = new ArrayBuffer(data.length);
  const view: Uint8Array = new Uint8Array(buffer);
  view.set(data);
  return buffer;
}


/* ═══════════ 交叉引用 / 文档 ═══════════ */

/** 交叉引用表项：type 0 = free，1 = 文件偏移，2 = 在对象流里 */
export class PdfXrefEntry {
  type: number = 0;
  /** type 1：对象的文件偏移；type 2：所属对象流的对象号 */
  field1: number = 0;
  /** type 2：对象在流里的序号 */
  field2: number = 0;

  constructor(type: number, field1: number, field2: number) {
    this.type = type;
    this.field1 = field1;
    this.field2 = field2;
  }
}

/** 解析好的对象流 */
class PdfObjectStream {
  /** 对象号 → 在解码后流里的偏移 */
  offsets: Map<number, number> = new Map<number, number>();
  /** 解码后的流数据 */
  data: Uint8Array = new Uint8Array(0);
  /** 第一个对象的起始偏移（/First） */
  first: number = 0;
}

/**
 * PDF 文档：交叉引用表 + 对象缓存 + 流解码。
 * 只在内存里持有**整份文件字节**与已解析对象；大文件由 PdfParseOptions.maxFileBytes 兜住。
 */
export class PdfDocument {
  bytes: Uint8Array;
  warnings: string[] = [];
  xref: Map<number, PdfXrefEntry> = new Map<number, PdfXrefEntry>();
  trailer: PdfValue = new PdfValue(PdfValueKind.DICT);
  private cache: Map<number, PdfValue> = new Map<number, PdfValue>();
  private objectStreams: Map<number, PdfObjectStream> = new Map<number, PdfObjectStream>();
  private inflater: PdfInflater;
  usedXrefStream: boolean = false;
  usedObjectStream: boolean = false;

  constructor(bytes: Uint8Array, inflater: PdfInflater) {
    this.bytes = bytes;
    this.inflater = inflater;
  }

  // ────────────────────────── 载入 ──────────────────────────

  /** 依次试：xref(含 /Prev 链) → 全文件扫描重建。都不行也能出对象表。 */
  async load(): Promise<void> {
    let ok: boolean = false;
    const startXref: number = this.findStartXref();
    if (startXref > 0) {
      ok = await this.loadFromXrefChain(startXref);
    }
    if (!ok || this.xref.size === 0) {
      this.warnings.push('交叉引用表读取失败，改为全文件扫描重建对象索引（较慢但能读到内容）');
      this.rebuildByScan();
    }
    await this.expandObjectStreams();
  }

  /** 文件尾找 `startxref` 后面的偏移 */
  private findStartXref(): number {
    const needle: string = 'startxref';
    const from: number = Math.max(0, this.bytes.length - 4096);
    let best: number = -1;
    for (let i = this.bytes.length - needle.length; i >= from; i--) {
      let hit: boolean = true;
      for (let k = 0; k < needle.length; k++) {
        if ((this.bytes[i + k] & 0xFF) !== needle.charCodeAt(k)) {
          hit = false;
          break;
        }
      }
      if (hit) {
        best = i;
        break;
      }
    }
    if (best < 0) {
      return -1;
    }
    const lexer: PdfLexer = new PdfLexer(this.bytes, best + needle.length);
    lexer.skipWhitespace();
    const value: PdfValue = lexer.readValue();
    return value.kind === PdfValueKind.NUMBER ? Math.trunc(value.numValue) : -1;
  }

  /** 顺着 /Prev 链读完全部交叉引用段（增量更新） */
  private async loadFromXrefChain(startOffset: number): Promise<boolean> {
    let offset: number = startOffset;
    let guard: number = 0;
    let first: boolean = true;
    while (offset > 0 && offset < this.bytes.length && guard < 64) {
      guard++;
      const trailer: PdfValue | null = await this.readXrefSection(offset);
      if (trailer === null) {
        return !first;
      }
      if (first) {
        this.trailer = trailer;
        first = false;
      }
      const prev: PdfValue | null = trailer.get('Prev');
      const prevOffset: number = prev === null ? 0 : Math.trunc(prev.asNumber(0));
      offset = prevOffset;
    }
    return true;
  }

  /** 读一段交叉引用（经典表或 xref 流），返回该段的 trailer 字典 */
  private async readXrefSection(offset: number): Promise<PdfValue | null> {
    const lexer: PdfLexer = new PdfLexer(this.bytes, offset);
    lexer.skipWhitespace();
    if (lexer.matchesWord('xref')) {
      return this.readClassicXref(lexer);
    }
    // 不是经典表就是 xref 流：形如 `N G obj << /Type /XRef ... >> stream`
    return await this.readXrefStreamAt(offset);
  }

  /** 经典 `xref` 表 + `trailer` */
  private readClassicXref(lexer: PdfLexer): PdfValue | null {
    // 已经在 `xref` 上
    lexer.pos += 4;
    let guard: number = 0;
    while (guard < 10000) {
      guard++;
      lexer.skipWhitespace();
      if (lexer.matchesWord('trailer')) {
        lexer.pos += 7;
        const trailer: PdfValue = lexer.readValue();
        return trailer.kind === PdfValueKind.DICT ? trailer : null;
      }
      const first: PdfValue = lexer.readValue();
      if (first.kind !== PdfValueKind.NUMBER) {
        return null;
      }
      const count: PdfValue = lexer.readValue();
      if (count.kind !== PdfValueKind.NUMBER) {
        return null;
      }
      const startNum: number = Math.trunc(first.numValue);
      const total: number = Math.trunc(count.numValue);
      for (let i = 0; i < total; i++) {
        const offsetValue: PdfValue = lexer.readValue();
        const genValue: PdfValue = lexer.readValue();
        const flag: PdfValue = lexer.readValue();
        if (offsetValue.kind !== PdfValueKind.NUMBER) {
          break;
        }
        const num: number = startNum + i;
        if (this.xref.has(num)) {
          // 已经在更晚的段里定义过：旧的忽略
          continue;
        }
        if (flag.asText() === 'n' || (flag.kind === PdfValueKind.KEYWORD && flag.textValue === 'n')) {
          this.xref.set(num, new PdfXrefEntry(1, Math.trunc(offsetValue.numValue), Math.trunc(genValue.numValue)));
        } else {
          this.xref.set(num, new PdfXrefEntry(0, 0, 0));
        }
      }
    }
    return null;
  }

  /** xref 流（PDF 1.5+）：`N G obj << /Type /XRef /W [...] /Index [...] >> stream` */
  private async readXrefStreamAt(offset: number): Promise<PdfValue | null> {
    const obj: PdfValue | null = this.parseIndirectObjectAt(offset);
    if (obj === null || obj.kind !== PdfValueKind.STREAM) {
      return null;
    }
    this.usedXrefStream = true;
    const data: Uint8Array = await this.decodeStream(obj);
    const widths: PdfValue | null = obj.get('W');
    const defaultSize: number = obj.get('Size') === null
      ? 0 : Math.trunc((obj.get('Size') as PdfValue).asNumber(0));
    if (widths === null || widths.kind !== PdfValueKind.ARRAY || widths.items.length < 3) {
      return obj;
    }
    const w0: number = Math.trunc(widths.items[0].asNumber(0));
    const w1: number = Math.trunc(widths.items[1].asNumber(0));
    const w2: number = Math.trunc(widths.items[2].asNumber(0));
    const rowLength: number = w0 + w1 + w2;
    if (rowLength <= 0 || data.length < rowLength) {
      return obj;
    }
    // /Index 缺省是 [0 Size]
    const indexPairs: number[] = [];
    const index: PdfValue | null = obj.get('Index');
    if (index !== null && index.kind === PdfValueKind.ARRAY) {
      for (let i = 0; i < index.items.length; i++) {
        indexPairs.push(Math.trunc(index.items[i].asNumber(0)));
      }
    } else {
      indexPairs.push(0);
      indexPairs.push(defaultSize);
    }
    let cursor: number = 0;
    for (let p = 0; p + 1 < indexPairs.length; p += 2) {
      const startNum: number = indexPairs[p];
      const count: number = indexPairs[p + 1];
      for (let i = 0; i < count && cursor + rowLength <= data.length; i++) {
        const type: number = w0 === 0 ? 1 : readBigEndian(data, cursor, w0);
        const f1: number = readBigEndian(data, cursor + w0, w1);
        const f2: number = readBigEndian(data, cursor + w0 + w1, w2);
        cursor += rowLength;
        const num: number = startNum + i;
        if (this.xref.has(num)) {
          continue;
        }
        this.xref.set(num, new PdfXrefEntry(type, f1, f2));
      }
    }
    return obj;
  }

  /**
   * 兜底：全文件扫描 `N G obj`，索引所有对象（后出现的覆盖先出现的，等价于增量更新语义）。
   */
  private rebuildByScan(): void {
    const needle: string = ' obj';
    let i: number = 0;
    const len: number = this.bytes.length;
    while (i + 4 < len) {
      const code: number = this.bytes[i] & 0xFF;
      if (code !== 0x6F) {
        i++;
        continue;
      }
      // 校验 "obj"
      if ((this.bytes[i + 1] & 0xFF) !== 0x62 || (this.bytes[i + 2] & 0xFF) !== 0x6A) {
        i++;
        continue;
      }
      const after: number = this.bytes[i + 3] & 0xFF;
      if (!isPdfWhitespace(after) && !isPdfDelimiter(after)) {
        i++;
        continue;
      }
      // 往前找 `num gen`
      let back: number = i - 1;
      while (back >= 0 && isPdfWhitespace(this.bytes[back] & 0xFF)) {
        back--;
      }
      const genEnd: number = back;
      while (back >= 0 && this.bytes[back] >= 48 && this.bytes[back] <= 57) {
        back--;
      }
      const genStart: number = back + 1;
      while (back >= 0 && isPdfWhitespace(this.bytes[back] & 0xFF)) {
        back--;
      }
      const numEnd: number = back;
      while (back >= 0 && this.bytes[back] >= 48 && this.bytes[back] <= 57) {
        back--;
      }
      const numStart: number = back + 1;
      if (numEnd < numStart || genEnd < genStart) {
        i += 3;
        continue;
      }
      const num: number = Number.parseInt(
        Codec.utf8String(this.bytes.subarray(numStart, numEnd + 1)), 10);
      const gen: number = Number.parseInt(
        Codec.utf8String(this.bytes.subarray(genStart, genEnd + 1)), 10);
      if (Number.isNaN(num) || Number.isNaN(gen)) {
        i += 3;
        continue;
      }
      // 对象体从 `obj` 之后开始
      let objStart: number = i + 3;
      while (objStart < len && isPdfWhitespace(this.bytes[objStart] & 0xFF)) {
        objStart++;
      }
      this.xref.set(num, new PdfXrefEntry(1, numStart, gen));
      i = objStart;
    }
    // trailer：找最后一个 `trailer` 关键字（扫描模式下也可能根本没有）
    const trailerValue: PdfValue | null = this.lastTrailerDict();
    if (trailerValue !== null) {
      this.trailer = trailerValue;
      return;
    }
    // 没有 trailer：找 /Type /Catalog 的对象当 Root
    const root: PdfValue | null = this.findCatalogByScan();
    if (root !== null) {
      const dict: Map<string, PdfValue> = new Map<string, PdfValue>();
      dict.set('Root', root);
      this.trailer = PdfValue.ofDict(dict);
    }
  }

  /** 最后一个 `trailer` 字典 */
  private lastTrailerDict(): PdfValue | null {
    const needle: string = 'trailer';
    let found: number = -1;
    let i: number = this.bytes.length - needle.length;
    while (i >= 0) {
      let hit: boolean = true;
      for (let k = 0; k < needle.length; k++) {
        if ((this.bytes[i + k] & 0xFF) !== needle.charCodeAt(k)) {
          hit = false;
          break;
        }
      }
      if (hit) {
        found = i;
        break;
      }
      i--;
    }
    if (found < 0) {
      return null;
    }
    const lexer: PdfLexer = new PdfLexer(this.bytes, found + needle.length);
    const value: PdfValue = lexer.readValue();
    return value.kind === PdfValueKind.DICT ? value : null;
  }

  /** 扫描模式下找 Catalog（/Type /Catalog） */
  private findCatalogByScan(): PdfValue | null {
    const nums: number[] = [];
    this.xref.forEach((entry: PdfXrefEntry, num: number) => {
      nums.push(num);
    });
    nums.sort((a: number, b: number): number => a - b);
    for (let i = 0; i < nums.length; i++) {
      const obj: PdfValue | null = this.getObject(nums[i]);
      if (obj !== null && obj.keyIsName('Type', 'Catalog')) {
        return PdfValue.ofRef(nums[i], 0);
      }
    }
    return null;
  }

  /** 把对象流里的对象登记进 xref（type 2） */
  private async expandObjectStreams(): Promise<void> {
    const streamNums: number[] = [];
    this.xref.forEach((entry: PdfXrefEntry, num: number) => {
      if (entry.type === 2) {
        streamNums.push(entry.field1);
      }
    });
    const seen: string[] = [];
    for (let i = 0; i < streamNums.length; i++) {
      const key: string = streamNums[i].toString();
      if (seen.indexOf(key) >= 0) {
        continue;
      }
      seen.push(key);
      const stream: PdfObjectStream | null = await this.loadObjectStream(streamNums[i]);
      if (stream !== null) {
        this.usedObjectStream = true;
      }
    }
  }

  /** 解析一个对象流 */
  private async loadObjectStream(num: number): Promise<PdfObjectStream | null> {
    const cached: PdfObjectStream | undefined = this.objectStreams.get(num);
    if (cached !== undefined) {
      return cached;
    }
    const obj: PdfValue | null = this.getObject(num);
    if (obj === null || obj.kind !== PdfValueKind.STREAM) {
      return null;
    }
    const data: Uint8Array = await this.decodeStream(obj);
    if (data.length === 0) {
      return null;
    }
    const count: number = Math.trunc(obj.get('N') === null ? 0 : (obj.get('N') as PdfValue).asNumber(0));
    const first: number = Math.trunc(obj.get('First') === null ? 0 : (obj.get('First') as PdfValue).asNumber(0));
    const stream: PdfObjectStream = new PdfObjectStream();
    stream.data = data;
    stream.first = first;
    const lexer: PdfLexer = new PdfLexer(data, 0);
    for (let i = 0; i < count && !lexer.atEnd(); i++) {
      const objNum: PdfValue = lexer.readValue();
      const offset: PdfValue = lexer.readValue();
      if (objNum.kind !== PdfValueKind.NUMBER || offset.kind !== PdfValueKind.NUMBER) {
        break;
      }
      stream.offsets.set(Math.trunc(objNum.numValue), Math.trunc(offset.numValue));
    }
    this.objectStreams.set(num, stream);
    return stream;
  }

  // ────────────────────────── 对象读取 ──────────────────────────

  /** 取一个对象（带缓存）；失败返回 null */
  getObject(num: number): PdfValue | null {
    const cached: PdfValue | undefined = this.cache.get(num);
    if (cached !== undefined) {
      return cached;
    }
    const entry: PdfXrefEntry | undefined = this.xref.get(num);
    if (entry === undefined) {
      return null;
    }
    let value: PdfValue | null = null;
    if (entry.type === 1) {
      value = this.parseIndirectObjectAt(entry.field1);
    } else if (entry.type === 2) {
      value = this.objectFromStream(entry.field1, num);
    }
    if (value === null) {
      // xref 偏移不对：全文件找一次 `num 0 obj`（增量更新后偏移偏移是常见病）
      value = this.findObjectByScan(num);
    }
    if (value !== null) {
      this.cache.set(num, value);
    }
    return value;
  }

  /** 从对象流里取对象（同步：对象流必须在 load 阶段解完） */
  private objectFromStream(streamNum: number, num: number): PdfValue | null {
    const stream: PdfObjectStream | undefined = this.objectStreams.get(streamNum);
    if (stream === undefined) {
      return null;
    }
    const offset: number | undefined = stream.offsets.get(num);
    if (offset === undefined) {
      return null;
    }
    const lexer: PdfLexer = new PdfLexer(stream.data, stream.first + offset);
    const value: PdfValue = lexer.readValue();
    return value;
  }

  /** 解析 `N G obj ... endobj`（offset 可以是对象号的起点或 `obj` 之后） */
  parseIndirectObjectAt(offset: number): PdfValue | null {
    if (offset < 0 || offset >= this.bytes.length) {
      return null;
    }
    const lexer: PdfLexer = new PdfLexer(this.bytes, offset);
    const numValue: PdfValue = lexer.readValue();
    if (numValue.kind !== PdfValueKind.NUMBER) {
      return null;
    }
    lexer.readValue(); // gen
    const keyword: PdfValue = lexer.readValue();
    if (keyword.kind !== PdfValueKind.KEYWORD || keyword.textValue !== 'obj') {
      return null;
    }
    return lexer.readValue();
  }

  /** 全文件搜 `num gen obj`（xref 失效时的最后手段） */
  private findObjectByScan(num: number): PdfValue | null {
    let i: number = 0;
    const len: number = this.bytes.length;
    while (i + 4 < len) {
      if ((this.bytes[i] & 0xFF) !== 0x6F) {
        i++;
        continue;
      }
      if ((this.bytes[i + 1] & 0xFF) !== 0x62 || (this.bytes[i + 2] & 0xFF) !== 0x6A) {
        i++;
        continue;
      }
      let back: number = i - 1;
      while (back >= 0 && isPdfWhitespace(this.bytes[back] & 0xFF)) {
        back--;
      }
      const genEnd: number = back;
      while (back >= 0 && this.bytes[back] >= 48 && this.bytes[back] <= 57) {
        back--;
      }
      while (back >= 0 && isPdfWhitespace(this.bytes[back] & 0xFF)) {
        back--;
      }
      const numEnd: number = back;
      while (back >= 0 && this.bytes[back] >= 48 && this.bytes[back] <= 57) {
        back--;
      }
      const numStart: number = back + 1;
      if (numEnd > numStart) {
        const text: string = Codec.utf8String(this.bytes.subarray(numStart, numEnd + 1));
        if (text === num.toString()) {
          const found: PdfValue | null = this.parseIndirectObjectAt(numStart);
          if (found !== null) {
            return found;
          }
        }
      }
      i += 3;
    }
    return null;
  }

  /** 解引用（REF → 对象） */
  resolve(value: PdfValue | null): PdfValue | null {
    if (value === null) {
      return null;
    }
    if (value.kind === PdfValueKind.REF) {
      return this.getObject(value.refNum);
    }
    return value;
  }

  // ────────────────────────── 流解码 ──────────────────────────

  /** 解码一个流的字节（处理 /Filter 链与 /DecodeParms 预测器） */
  async decodeStream(stream: PdfValue): Promise<Uint8Array> {
    if (stream.kind !== PdfValueKind.STREAM) {
      return new Uint8Array(0);
    }
    const raw: Uint8Array = this.bytes.subarray(stream.dataStart, Math.min(stream.dataEnd, this.bytes.length));
    let data: Uint8Array = raw;
    const filters: string[] = [];
    const filterValue: PdfValue | null = this.resolve(stream.get('Filter'));
    if (filterValue !== null) {
      if (filterValue.kind === PdfValueKind.NAME) {
        filters.push(filterValue.textValue);
      } else if (filterValue.kind === PdfValueKind.ARRAY) {
        for (let i = 0; i < filterValue.items.length; i++) {
          filters.push(filterValue.items[i].asText());
        }
      }
    }
    if (filters.length === 0) {
      return data;
    }
    const params: PdfValue | null = this.resolve(stream.get('DecodeParms'));
    let parms: PdfValue | null = params;
    if (params !== null && params.kind === PdfValueKind.ARRAY) {
      parms = params.items.length > 0 ? this.resolve(params.items[0]) : null;
    }
    for (let i = 0; i < filters.length; i++) {
      const filter: string = filters[i];
      if (filter === 'FlateDecode' || filter === 'Fl') {
        data = await this.inflateWithFallback(data);
        data = PdfDocument.applyPredictor(data, parms);
      } else if (filter === 'ASCIIHexDecode' || filter === 'AHx') {
        data = PdfDocument.decodeAsciiHex(data);
      } else if (filter === 'ASCII85Decode' || filter === 'A85') {
        data = PdfDocument.decodeAscii85(data);
      } else if (filter === 'RunLengthDecode' || filter === 'RL') {
        data = PdfDocument.decodeRunLength(data);
      } else {
        // 图像类过滤器（DCT/JPX/CCITT/JBIG2）与 LZW：文本层用不到，明确记一条
        if (this.warnings.length < PDF_MAX_WARNINGS) {
          this.warnings.push('流过滤器 ' + filter + ' 未实现（该流已跳过；文本层不受影响）');
        }
        return new Uint8Array(0);
      }
      if (data.length > PDF_MAX_STREAM_BYTES) {
        this.warnings.push('流解压后超过 ' + PDF_MAX_STREAM_BYTES + ' 字节上限，已截断');
        data = data.subarray(0, PDF_MAX_STREAM_BYTES);
      }
    }
    return data;
  }

  /** 先 @ohos.zlib，失败退纯 ArkTS inflate */
  private async inflateWithFallback(data: Uint8Array): Promise<Uint8Array> {
    try {
      const out: Uint8Array = await this.inflater.inflate(data);
      if (out.length > 0) {
        return out;
      }
    } catch (e) {
      // 落到纯实现
    }
    const fallback: Uint8Array = PdfFlate.inflate(data);
    if (fallback.length === 0 && this.warnings.length < PDF_MAX_WARNINGS) {
      this.warnings.push('有 1 个 FlateDecode 流解压失败（数据可能截断）');
    }
    return fallback;
  }

  /** PNG / TIFF 预测器（xref 流几乎必用 PNG Up） */
  private static applyPredictor(data: Uint8Array, parms: PdfValue | null): Uint8Array {
    if (parms === null || parms.kind !== PdfValueKind.DICT) {
      return data;
    }
    const predictor: number = Math.trunc(parms.get('Predictor') === null ? 1 : (parms.get('Predictor') as PdfValue).asNumber(1));
    if (predictor <= 1) {
      return data;
    }
    const colors: number = Math.trunc(parms.get('Colors') === null ? 1 : (parms.get('Colors') as PdfValue).asNumber(1));
    const bpc: number = Math.trunc(parms.get('BitsPerComponent') === null ? 8 : (parms.get('BitsPerComponent') as PdfValue).asNumber(8));
    const columns: number = Math.trunc(parms.get('Columns') === null ? 1 : (parms.get('Columns') as PdfValue).asNumber(1));
    const bpp: number = Math.max(1, Math.trunc((colors * bpc + 7) / 8));
    const rowLength: number = Math.max(1, Math.trunc((columns * colors * bpc + 7) / 8));
    if (predictor === 2) {
      // TIFF 预测器：同一行内按分量累加
      const out: Uint8Array = new Uint8Array(data.length);
      out.set(data, 0);
      const rows: number = Math.trunc(data.length / rowLength);
      for (let r = 0; r < rows; r++) {
        const base: number = r * rowLength;
        for (let i = bpp; i < rowLength; i++) {
          out[base + i] = ((out[base + i] & 0xFF) + (out[base + i - bpp] & 0xFF)) & 0xFF;
        }
      }
      return out;
    }
    // PNG 预测器（10..15）：每行前面多一个 filter 字节
    const stride: number = rowLength + 1;
    const rows: number = Math.trunc(data.length / stride);
    const out: Uint8Array = new Uint8Array(rows * rowLength);
    const prior: Uint8Array = new Uint8Array(rowLength);
    for (let r = 0; r < rows; r++) {
      const filterType: number = data[r * stride] & 0xFF;
      const src: number = r * stride + 1;
      for (let i = 0; i < rowLength; i++) {
        const raw: number = data[src + i] & 0xFF;
        const left: number = i >= bpp ? (out[r * rowLength + i - bpp] & 0xFF) : 0;
        const up: number = prior[i] & 0xFF;
        const upLeft: number = i >= bpp ? (prior[i - bpp] & 0xFF) : 0;
        let value: number = raw;
        if (filterType === 1) {
          value = raw + left;
        } else if (filterType === 2) {
          value = raw + up;
        } else if (filterType === 3) {
          value = raw + Math.trunc((left + up) / 2);
        } else if (filterType === 4) {
          value = raw + PdfDocument.paeth(left, up, upLeft);
        }
        out[r * rowLength + i] = value & 0xFF;
      }
      for (let i = 0; i < rowLength; i++) {
        prior[i] = out[r * rowLength + i];
      }
    }
    return out;
  }

  /** PNG Paeth 预测 */
  private static paeth(a: number, b: number, c: number): number {
    const p: number = a + b - c;
    const pa: number = Math.abs(p - a);
    const pb: number = Math.abs(p - b);
    const pc: number = Math.abs(p - c);
    if (pa <= pb && pa <= pc) {
      return a;
    }
    return pb <= pc ? b : c;
  }

  /** ASCIIHexDecode */
  private static decodeAsciiHex(data: Uint8Array): Uint8Array {
    const nibbles: number[] = [];
    for (let i = 0; i < data.length; i++) {
      const code: number = data[i] & 0xFF;
      if (code === 0x3E) {
        break;
      }
      if (isPdfWhitespace(code)) {
        continue;
      }
      const v: number = hexValueOf(code);
      if (v >= 0) {
        nibbles.push(v);
      }
    }
    if (nibbles.length % 2 !== 0) {
      nibbles.push(0);
    }
    const out: Uint8Array = new Uint8Array(nibbles.length / 2);
    for (let i = 0; i < out.length; i++) {
      out[i] = ((nibbles[i * 2] << 4) | nibbles[i * 2 + 1]) & 0xFF;
    }
    return out;
  }

  /** ASCII85Decode */
  private static decodeAscii85(data: Uint8Array): Uint8Array {
    const out: number[] = [];
    let tuple: number[] = [];
    let i: number = 0;
    if (data.length >= 2 && (data[0] & 0xFF) === 0x3C && (data[1] & 0xFF) === 0x7E) {
      i = 2;
    }
    for (; i < data.length; i++) {
      const code: number = data[i] & 0xFF;
      if (isPdfWhitespace(code)) {
        continue;
      }
      if (code === 0x7E) {
        break;
      }
      if (code === 0x7A && tuple.length === 0) {
        out.push(0, 0, 0, 0);
        continue;
      }
      if (code < 0x21 || code > 0x75) {
        continue;
      }
      tuple.push(code - 33);
      if (tuple.length === 5) {
        let value: number = 0;
        for (let k = 0; k < 5; k++) {
          value = value * 85 + tuple[k];
        }
        out.push((value >>> 24) & 0xFF, (value >>> 16) & 0xFF, (value >>> 8) & 0xFF, value & 0xFF);
        tuple = [];
      }
    }
    if (tuple.length > 0) {
      const missing: number = 5 - tuple.length;
      while (tuple.length < 5) {
        tuple.push(84);
      }
      let value: number = 0;
      for (let k = 0; k < 5; k++) {
        value = value * 85 + tuple[k];
      }
      const bytes: number[] = [(value >>> 24) & 0xFF, (value >>> 16) & 0xFF, (value >>> 8) & 0xFF, value & 0xFF];
      for (let k = 0; k < 4 - missing; k++) {
        out.push(bytes[k]);
      }
    }
    return toUint8(out);
  }

  /**
   * LZWDecode（PDF 规范 7.4.4）。
   *
   * 图像流常用它压缩原始像素（本工程实测：CorelDRAW 导出的折叠说明书就是
   * `/Filter [/LZWDecode]` + 8bit 灰度）。早先只支持 Flate/ASCIIHex/ASCII85/
   * RunLength，LZW 图像一律抽不出来 —— 表现为「扫描页一张图都没有」。
   *
   * @param earlyChange PDF 的 EarlyChange（DecodeParms 里，默认 1）：
   *        1 = 码表满 511/1023/2047 就提前加宽；0 = 晚一个码再加宽
   */
  static decodeLzw(data: Uint8Array, earlyChange: number): Uint8Array {
    const early: number = earlyChange === 0 ? 0 : 1;
    // 码表：258 起是动态项，最多 4096 项
    let dict: number[][] = [];
    const resetDict = (): void => {
      dict = [];
      for (let i = 0; i < 256; i++) {
        dict.push([i]);
      }
      dict.push([]);   // 256 = clear
      dict.push([]);   // 257 = EOD
    };
    resetDict();
    const out: number[] = [];
    let codeLen: number = 9;
    let prev: number[] | null = null;
    let bitBuf: number = 0;
    let bitCount: number = 0;
    let pos: number = 0;
    while (pos < data.length) {
      // 攒够 codeLen 位再取码
      while (bitCount < codeLen && pos < data.length) {
        bitBuf = ((bitBuf << 8) | (data[pos] & 0xFF)) >>> 0;
        bitCount += 8;
        pos++;
      }
      if (bitCount < codeLen) {
        break;
      }
      const code: number = (bitBuf >>> (bitCount - codeLen)) & ((1 << codeLen) - 1);
      bitCount -= codeLen;
      // 高位已消费，掩掉残留避免溢出
      bitBuf = bitBuf & ((1 << bitCount) - 1);
      if (code === 256) {
        resetDict();
        codeLen = 9;
        prev = null;
        continue;
      }
      if (code === 257) {
        break;
      }
      let entry: number[] | null = null;
      if (code < dict.length) {
        entry = dict[code];
      } else if (prev !== null && code === dict.length) {
        // KwKwK 特例：码等于下一项的序号 → prev + prev[0]
        entry = prev.concat([prev[0]]);
      }
      if (entry === null) {
        break;
      }
      for (let i = 0; i < entry.length; i++) {
        out.push(entry[i]);
      }
      if (prev !== null) {
        const next: number[] = prev.concat([entry[0]]);
        dict.push(next);
        const limit: number = (1 << codeLen) - early;
        if (dict.length >= limit && codeLen < 12) {
          codeLen++;
        }
      }
      prev = entry;
    }
    return new Uint8Array(out);
  }

  /** RunLengthDecode */
  private static decodeRunLength(data: Uint8Array): Uint8Array {
    const out: number[] = [];
    let i: number = 0;
    while (i < data.length) {
      const length: number = data[i] & 0xFF;
      i++;
      if (length === 128) {
        break;
      }
      if (length < 128) {
        for (let k = 0; k <= length && i < data.length; k++) {
          out.push(data[i] & 0xFF);
          i++;
        }
        continue;
      }
      const repeat: number = 257 - length;
      if (i >= data.length) {
        break;
      }
      const value: number = data[i] & 0xFF;
      i++;
      for (let k = 0; k < repeat; k++) {
        out.push(value);
      }
    }
    return toUint8(out);
  }
}

/** 大端读 n 字节（xref 流用） */
function readBigEndian(data: Uint8Array, at: number, width: number): number {
  let value: number = 0;
  for (let i = 0; i < width; i++) {
    value = value * 256 + (data[at + i] & 0xFF);
  }
  return value;
}


/* ═══════════ 字体与编码 ═══════════ */

/** WinAnsi（cp1252）0x80–0x9F 区间与 Latin-1 的差异（其余高位与 Latin-1 相同） */
const WIN_ANSI_HIGH: number[] = [
  0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
  0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
  0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
];

/** 常见字形名 → Unicode（/Differences 用；只收拉丁与常用标点，够读正文标题） */
const GLYPH_NAMES: Map<string, number> = (() => {
  const m: Map<string, number> = new Map<string, number>();
  m.set('space', 0x20);
  m.set('exclam', 0x21);
  m.set('quotedbl', 0x22);
  m.set('numbersign', 0x23);
  m.set('dollar', 0x24);
  m.set('percent', 0x25);
  m.set('ampersand', 0x26);
  m.set('quotesingle', 0x27);
  m.set('parenleft', 0x28);
  m.set('parenright', 0x29);
  m.set('asterisk', 0x2A);
  m.set('plus', 0x2B);
  m.set('comma', 0x2C);
  m.set('hyphen', 0x2D);
  m.set('period', 0x2E);
  m.set('slash', 0x2F);
  m.set('zero', 0x30);
  m.set('one', 0x31);
  m.set('two', 0x32);
  m.set('three', 0x33);
  m.set('four', 0x34);
  m.set('five', 0x35);
  m.set('six', 0x36);
  m.set('seven', 0x37);
  m.set('eight', 0x38);
  m.set('nine', 0x39);
  m.set('colon', 0x3A);
  m.set('semicolon', 0x3B);
  m.set('less', 0x3C);
  m.set('equal', 0x3D);
  m.set('greater', 0x3E);
  m.set('question', 0x3F);
  m.set('at', 0x40);
  m.set('bracketleft', 0x5B);
  m.set('backslash', 0x5C);
  m.set('bracketright', 0x5D);
  m.set('asciicircum', 0x5E);
  m.set('underscore', 0x5F);
  m.set('braceleft', 0x7B);
  m.set('bar', 0x7C);
  m.set('braceright', 0x7D);
  m.set('asciitilde', 0x7E);
  m.set('quoteleft', 0x2018);
  m.set('quoteright', 0x2019);
  m.set('quotedblleft', 0x201C);
  m.set('quotedblright', 0x201D);
  m.set('endash', 0x2013);
  m.set('emdash', 0x2014);
  m.set('bullet', 0x2022);
  m.set('ellipsis', 0x2026);
  m.set('dagger', 0x2020);
  m.set('daggerdbl', 0x2021);
  m.set('perthousand', 0x2030);
  m.set('guilsinglleft', 0x2039);
  m.set('guilsinglright', 0x203A);
  m.set('florin', 0x0192);
  m.set('ff', 0xFB00);
  m.set('fi', 0xFB01);
  m.set('fl', 0xFB02);
  m.set('Euro', 0x20AC);
  m.set('trademark', 0x2122);
  m.set('copyright', 0x00A9);
  m.set('registered', 0x00AE);
  m.set('degree', 0x00B0);
  m.set('plusminus', 0x00B1);
  m.set('mu', 0x00B5);
  m.set('multiply', 0x00D7);
  m.set('divide', 0x00F7);
  m.set('germandbls', 0x00DF);
  m.set('AE', 0x00C6);
  m.set('ae', 0x00E6);
  m.set('OE', 0x0152);
  m.set('oe', 0x0153);
  m.set('Oslash', 0x00D8);
  m.set('oslash', 0x00F8);
  const upper: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  const lower: string = 'abcdefghijklmnopqrstuvwxyz';
  for (let i = 0; i < 26; i++) {
    m.set(upper.charAt(i), 0x41 + i);
    m.set(lower.charAt(i), 0x61 + i);
  }
  return m;
})();

/** 字形名 → Unicode（`uniXXXX` / `uXXXXXX` / 直接名字） */
function glyphToUnicode(name: string): number {
  const hit: number | undefined = GLYPH_NAMES.get(name);
  if (hit !== undefined) {
    return hit;
  }
  if (name.length >= 7 && name.startsWith('uni')) {
    const code: number = Number.parseInt(name.substring(3, 7), 16);
    if (!Number.isNaN(code)) {
      return code;
    }
  }
  if (name.length >= 5 && name.charAt(0) === 'u') {
    const code: number = Number.parseInt(name.substring(1), 16);
    if (!Number.isNaN(code)) {
      return code;
    }
  }
  return -1;
}

/** 单字节编码的映射方式 */
export enum PdfSimpleEncoding {
  /** 直接用码点（Latin-1 / 标准编码的 ASCII 部分） */
  LATIN = 0,
  /** WinAnsi（cp1252） */
  WIN_ANSI = 1,
  /** 由 /Differences 指定的字形名表 */
  DIFFERENCES = 2
}

/**
 * 一个字体资源的解码器。
 * 三种来源按优先级：ToUnicode CMap → Type0 的 UCS2 直通 → 简单字体的单字节回退。
 * Type0 + Identity-H 且没有 ToUnicode 时 `decodable = false`：**宁可不出字，也不出乱码**。
 */
export class PdfFontDecoder {
  /** /BaseFont 名字（告警里要指出来） */
  name: string = '';
  /** 是否两字节编码 */
  twoByte: boolean = false;
  /** 是否有 ToUnicode CMap */
  hasToUnicode: boolean = false;
  /** 是否可以直接出字 */
  decodable: boolean = true;
  /** 不可解的原因 */
  reason: string = '';
  /** 已经上报过（避免每页重复告警） */
  reported: boolean = false;
  /** 码 → 文本 */
  map: Map<number, string> = new Map<number, string>();
  /** 简单字体的回退编码 */
  simpleEncoding: PdfSimpleEncoding = PdfSimpleEncoding.LATIN;
  /** /Differences 提供的码 → 码点 */
  differences: Map<number, number> = new Map<number, number>();
  /** Type0 的 UCS2 直通（/Encoding 是 Uni*-UCS2-H / UTF16-H 时编码即 Unicode） */
  ucs2Passthrough: boolean = false;

  /** 解一段字符串字节；解不出的码只计数，不输出 */
  decode(bytes: Uint8Array, unmapped: number[]): string {
    if (!this.decodable) {
      unmapped[0] += this.twoByte ? Math.trunc(bytes.length / 2) : bytes.length;
      return '';
    }
    let out: string = '';
    if (this.twoByte) {
      for (let i = 0; i + 1 < bytes.length; i += 2) {
        const code: number = ((bytes[i] & 0xFF) << 8) | (bytes[i + 1] & 0xFF);
        const hit: string | undefined = this.map.get(code);
        if (hit !== undefined) {
          out += hit;
        } else if (this.ucs2Passthrough) {
          out += String.fromCharCode(code);
        } else {
          unmapped[0]++;
        }
      }
      return out;
    }
    for (let i = 0; i < bytes.length; i++) {
      const code: number = bytes[i] & 0xFF;
      const hit: string | undefined = this.map.get(code);
      if (hit !== undefined) {
        out += hit;
        continue;
      }
      const mapped: string = this.decodeSimpleByte(code);
      if (mapped.length > 0) {
        out += mapped;
      } else {
        unmapped[0]++;
      }
    }
    return out;
  }

  /** 简单字体的单字节回退 */
  private decodeSimpleByte(code: number): string {
    if (this.simpleEncoding === PdfSimpleEncoding.DIFFERENCES) {
      const mapped: number | undefined = this.differences.get(code);
      if (mapped !== undefined && mapped > 0) {
        return String.fromCharCode(mapped);
      }
    }
    if (this.simpleEncoding === PdfSimpleEncoding.WIN_ANSI && code >= 0x80 && code <= 0x9F) {
      return String.fromCharCode(WIN_ANSI_HIGH[code - 0x80]);
    }
    if (code >= 0x20 && code !== 0x7F) {
      return String.fromCharCode(code);
    }
    // 控制字符不输出（PDF 里 0x09/0x0A 之类偶尔出现在串里）
    return '';
  }
}

/* ═══════════ 内容流的文本抽取 ═══════════ */

/** 一页抽文本的中间状态 */
class PdfTextState {
  lines: string[] = [];
  current: string = '';
  /** 上一次的文本矩阵 f（y 方向），用来判断换行 */
  lastY: number = 0;
  /** 是否刚开过 BT（BT 时重置） */
  inText: boolean = false;
  /** 当前字体 */
  font: PdfFontDecoder | null = null;
  fontSize: number = 1;
  /** 解不出的字符数（累计） */
  unmapped: number = 0;
  /** 同一行内横向大跳的次数（多栏/表格的粗略信号） */
  columnJumps: number = 0;
  /** 用到的字体名（去重） */
  fontNames: string[] = [];

  pushText(text: string): void {
    if (text.length === 0) {
      return;
    }
    this.current += text;
  }

  newline(): void {
    const trimmed: string = StringUtils.trim(this.current);
    if (trimmed.length > 0) {
      this.lines.push(trimmed);
    }
    this.current = '';
  }

  finish(): string {
    this.newline();
    return this.lines.join('\n');
  }
}

/**
 * 内容流文本抽取器。
 * 覆盖 PDF 的文本操作符（Tj / TJ / ' / "）与定位操作符（Td / TD / Tm / T* / BT / ET），
 * 遇到 Form XObject 递归进去（很多排版工具把正文放在 Form 里）。
 */
export class PdfTextExtractor {
  doc: PdfDocument;

  constructor(doc: PdfDocument) {
    this.doc = doc;
  }

  /** 抽一页的文本 */
  async extractPage(
    contents: PdfValue | null,
    resources: PdfValue | null,
    pageIndex: number,
    result: PdfParseResult
  ): Promise<string> {
    const data: Uint8Array = await this.contentBytes(contents);
    if (data.length === 0) {
      return '';
    }
    const state: PdfTextState = new PdfTextState();
    const fonts: Map<string, PdfFontDecoder> = new Map<string, PdfFontDecoder>();
    await this.preloadFonts(resources, fonts);
    await this.run(data, resources, fonts, state, 0, pageIndex, result);
    const text: string = PdfTextExtractor.normalize(state.finish());
    this.reportUnmappedFonts(fonts, state, pageIndex, result);
    if (state.columnJumps >= PDF_COLUMN_JUMP_WARN) {
      if (result.warnings.length < PDF_MAX_WARNINGS) {
        result.warnings.push('第 ' + (pageIndex + 1) + ' 页有 ' + state.columnJumps
          + ' 处横向大跳（> ' + state.fontSize.toFixed(1) + ' 倍字号），疑似多栏/表格排版；'
          + '文本按内容流顺序拼接，未做版面重排');
      }
    }
    return text;
  }

  /** 内容流字节（/Contents 可能是单个流，也可能是流的数组） */
  private async contentBytes(contents: PdfValue | null): Promise<Uint8Array> {
    if (contents === null) {
      return new Uint8Array(0);
    }
    const resolved: PdfValue | null = this.doc.resolve(contents);
    if (resolved === null) {
      return new Uint8Array(0);
    }
    if (resolved.kind === PdfValueKind.ARRAY) {
      const parts: Uint8Array[] = [];
      let total: number = 0;
      for (let i = 0; i < resolved.items.length; i++) {
        const one: PdfValue | null = this.doc.resolve(resolved.items[i]);
        if (one === null || one.kind !== PdfValueKind.STREAM) {
          continue;
        }
        const bytes: Uint8Array = await this.doc.decodeStream(one);
        if (bytes.length > 0) {
          parts.push(bytes);
          parts.push(PdfTextExtractor.NEWLINE_BYTES);
          total += bytes.length + 1;
        }
      }
      const merged: Uint8Array = new Uint8Array(total);
      let offset: number = 0;
      for (let i = 0; i < parts.length; i++) {
        merged.set(parts[i], offset);
        offset += parts[i].length;
      }
      return merged;
    }
    if (resolved.kind === PdfValueKind.STREAM) {
      return this.doc.decodeStream(resolved);
    }
    return new Uint8Array(0);
  }

  /** 内容流分段之间补一个换行，避免两段的最后一个 token 与第一个 token 黏在一起 */
  private static readonly NEWLINE_BYTES: Uint8Array = (() => {
    const bytes: Uint8Array = new Uint8Array(1);
    bytes[0] = 0x0A;
    return bytes;
  })();

  /** 预载 /Resources /Font（异步：CMap 流的解压要 await） */
  private async preloadFonts(
    resources: PdfValue | null,
    out: Map<string, PdfFontDecoder>
  ): Promise<void> {
    const res: PdfValue | null = this.doc.resolve(resources);
    if (res === null || res.kind !== PdfValueKind.DICT) {
      return;
    }
    const fontDict: PdfValue | null = this.doc.resolve(res.get('Font'));
    if (fontDict === null || fontDict.kind !== PdfValueKind.DICT || fontDict.dict === null) {
      return;
    }
    const keys: string[] = [];
    fontDict.dict.forEach((value: PdfValue, key: string) => {
      keys.push(key);
    });
    for (let i = 0; i < keys.length; i++) {
      const fontValue: PdfValue | null = this.doc.resolve(fontDict.get(keys[i]));
      if (fontValue === null) {
        continue;
      }
      out.set(keys[i], await this.buildDecoder(fontValue));
    }
  }

  /** 构造一个字体解码器 */
  async buildDecoder(font: PdfValue): Promise<PdfFontDecoder> {
    const decoder: PdfFontDecoder = new PdfFontDecoder();
    const baseFont: PdfValue | null = this.doc.resolve(font.get('BaseFont'));
    decoder.name = baseFont === null ? '(未命名字体)' : baseFont.asText();
    const subtype: PdfValue | null = this.doc.resolve(font.get('Subtype'));
    const subtypeName: string = subtype === null ? '' : subtype.asText();
    const isType0: boolean = subtypeName === 'Type0';
    decoder.twoByte = isType0;
    // ① ToUnicode 优先
    const toUnicode: PdfValue | null = this.doc.resolve(font.get('ToUnicode'));
    if (toUnicode !== null && toUnicode.kind === PdfValueKind.STREAM) {
      const cmap: Uint8Array = await this.doc.decodeStream(toUnicode);
      if (cmap.length > 0) {
        const parsed: Map<number, string> = PdfTextExtractor.parseCMap(cmap);
        if (parsed.size > 0) {
          decoder.map = parsed;
          decoder.hasToUnicode = true;
          // CMap 的码长决定是不是双字节（Type0 一律双字节）
          if (!isType0) {
            decoder.twoByte = PdfTextExtractor.cmapCodeWidth(cmap) >= 2;
          }
        }
      }
    }
    if (isType0) {
      const encoding: PdfValue | null = this.doc.resolve(font.get('Encoding'));
      const encodingName: string = encoding === null ? '' : encoding.asText();
      const ucs2: boolean = encodingName.indexOf('UCS2') >= 0 || encodingName.indexOf('UTF16') >= 0;
      decoder.ucs2Passthrough = ucs2;
      if (!decoder.hasToUnicode && !ucs2) {
        // Identity-H 之类：PDF 里只有字形编号，无映射表 → 明确「字体不可解」
        decoder.decodable = false;
        decoder.reason = '无 ToUnicode CMap（编码 ' + (encodingName.length > 0 ? encodingName : 'Identity-H')
          + '），PDF 里只存字形编号，强行输出会是乱码，故跳过该字体文本';
      }
      return decoder;
    }
    // ② 简单字体
    const encoding: PdfValue | null = this.doc.resolve(font.get('Encoding'));
    if (encoding !== null) {
      if (encoding.kind === PdfValueKind.NAME) {
        if (encoding.textValue === 'WinAnsiEncoding') {
          decoder.simpleEncoding = PdfSimpleEncoding.WIN_ANSI;
        }
      } else if (encoding.kind === PdfValueKind.DICT) {
        const base: PdfValue | null = this.doc.resolve(encoding.get('BaseEncoding'));
        if (base !== null && base.asText() === 'WinAnsiEncoding') {
          decoder.simpleEncoding = PdfSimpleEncoding.WIN_ANSI;
        }
        const differences: PdfValue | null = this.doc.resolve(encoding.get('Differences'));
        if (differences !== null && differences.kind === PdfValueKind.ARRAY) {
          let code: number = 0;
          for (let i = 0; i < differences.items.length; i++) {
            const item: PdfValue = differences.items[i];
            if (item.kind === PdfValueKind.NUMBER) {
              code = Math.trunc(item.numValue);
              continue;
            }
            const glyph: string = item.asText();
            if (glyph.length === 0) {
              continue;
            }
            const mapped: number = glyphToUnicode(glyph);
            if (mapped > 0) {
              decoder.differences.set(code, mapped);
            }
            code++;
          }
          if (decoder.differences.size > 0) {
            decoder.simpleEncoding = PdfSimpleEncoding.DIFFERENCES;
          }
        }
      }
    }
    return decoder;
  }

  /** 主循环：跑一段内容流 */
  private async run(
    data: Uint8Array,
    resources: PdfValue | null,
    fonts: Map<string, PdfFontDecoder>,
    state: PdfTextState,
    depth: number,
    pageIndex: number,
    result: PdfParseResult
  ): Promise<void> {
    const lexer: PdfLexer = new PdfLexer(data, 0);
    const operands: PdfValue[] = [];
    let guard: number = 0;
    while (lexer.pos < data.length && guard < 2000000) {
      guard++;
      lexer.skipWhitespace();
      if (lexer.pos >= data.length) {
        break;
      }
      const before: number = lexer.pos;
      const value: PdfValue = lexer.readValue();
      if (lexer.pos === before) {
        lexer.pos++;
        continue;
      }
      if (value.kind !== PdfValueKind.KEYWORD) {
        operands.push(value);
        if (operands.length > 64) {
          operands.shift();
        }
        continue;
      }
      const op: string = value.textValue;
      // 内联图片：`BI ... ID <二进制> EI`，二进制里可能有任意字节，必须整段跳过
      if (op === 'BI') {
        this.skipInlineImage(lexer);
        operands.length = 0;
        continue;
      }
      await this.applyOperator(op, operands, resources, fonts, state, depth, pageIndex, result);
      operands.length = 0;
    }
  }

  /** 执行一个操作符 */
  private async applyOperator(
    op: string,
    operands: PdfValue[],
    resources: PdfValue | null,
    fonts: Map<string, PdfFontDecoder>,
    state: PdfTextState,
    depth: number,
    pageIndex: number,
    result: PdfParseResult
  ): Promise<void> {
    if (op === 'BT') {
      state.inText = true;
      state.lastY = 0;
      return;
    }
    if (op === 'ET') {
      state.inText = false;
      state.newline();
      return;
    }
    if (op === 'Tf') {
      const name: string = operands.length >= 2 ? operands[operands.length - 2].asText() : '';
      const size: number = operands.length >= 1
        ? operands[operands.length - 1].asNumber(1) : 1;
      state.fontSize = size === 0 ? 1 : Math.abs(size);
      const hit: PdfFontDecoder | undefined = fonts.get(name);
      state.font = hit === undefined ? null : hit;
      if (state.font !== null && state.fontNames.indexOf(state.font.name) < 0) {
        state.fontNames.push(state.font.name);
      }
      return;
    }
    if (op === 'Td' || op === 'TD') {
      const tx: number = operands.length >= 2 ? operands[operands.length - 2].asNumber(0) : 0;
      const ty: number = operands.length >= 1 ? operands[operands.length - 1].asNumber(0) : 0;
      if (Math.abs(ty) > 0.01) {
        state.newline();
        state.lastY = ty;
      } else if (tx > state.fontSize * 1.5) {
        // 同一行里靠右一大截：多半是分栏或表格，插个空格而不是换行
        state.columnJumps++;
        state.pushText(' ');
      }
      return;
    }
    if (op === 'Tm') {
      const f: number = operands.length >= 6 ? operands[operands.length - 1].asNumber(0) : 0;
      const e: number = operands.length >= 6 ? operands[operands.length - 4].asNumber(0) : 0;
      if (state.inText && Math.abs(f - state.lastY) > 0.5) {
        state.newline();
      } else if (state.inText && e > 0 && state.current.length > 0
        && Math.abs(f - state.lastY) <= 0.5 && e > state.fontSize * 1.5) {
        state.columnJumps++;
        state.pushText(' ');
      }
      state.lastY = f;
      return;
    }
    if (op === 'T*') {
      state.newline();
      return;
    }
    if (op === 'Tj') {
      if (operands.length >= 1) {
        this.showString(operands[operands.length - 1], state);
      }
      return;
    }
    if (op === "'" || op === '\u0027') {
      state.newline();
      if (operands.length >= 1) {
        this.showString(operands[operands.length - 1], state);
      }
      return;
    }
    if (op === '"') {
      state.newline();
      if (operands.length >= 1) {
        this.showString(operands[operands.length - 1], state);
      }
      return;
    }
    if (op === 'TJ') {
      if (operands.length < 1) {
        return;
      }
      const array: PdfValue = operands[operands.length - 1];
      if (array.kind !== PdfValueKind.ARRAY) {
        return;
      }
      for (let i = 0; i < array.items.length; i++) {
        const item: PdfValue = array.items[i];
        if (item.kind === PdfValueKind.STRING) {
          this.showString(item, state);
        } else if (item.kind === PdfValueKind.NUMBER) {
          // 负数 = 字距拉开：大到一定程度就当空格
          if (item.numValue <= PDF_TJ_SPACE_THRESHOLD) {
            state.pushText(' ');
          }
        }
      }
      return;
    }
    if (op === 'Do') {
      await this.runFormXObject(operands, resources, fonts, state, depth, pageIndex, result);
      return;
    }
    // 其余操作符（图形状态、路径、颜色…）与文本层无关，忽略
  }

  /** 显示一个字符串（按当前字体解码） */
  private showString(value: PdfValue, state: PdfTextState): void {
    if (value.kind !== PdfValueKind.STRING) {
      return;
    }
    const bytes: Uint8Array = value.bytesValue;
    if (bytes.length === 0) {
      return;
    }
    if (state.font === null) {
      // 没有 Tf 就出字：按 ASCII 兜底（很少见，但坏 PDF 里有）
      let out: string = '';
      for (let i = 0; i < bytes.length; i++) {
        const code: number = bytes[i] & 0xFF;
        if (code >= 0x20 && code < 0x7F) {
          out += String.fromCharCode(code);
        }
      }
      state.pushText(out);
      return;
    }
    const unmapped: number[] = [0];
    const text: string = state.font.decode(bytes, unmapped);
    state.unmapped += unmapped[0];
    state.pushText(text);
  }

  /** Form XObject：递归抽里面的内容（带自己的 /Resources） */
  private async runFormXObject(
    operands: PdfValue[],
    resources: PdfValue | null,
    fonts: Map<string, PdfFontDecoder>,
    state: PdfTextState,
    depth: number,
    pageIndex: number,
    result: PdfParseResult
  ): Promise<void> {
    if (operands.length < 1 || depth >= PDF_MAX_FORM_DEPTH) {
      return;
    }
    const name: string = operands[operands.length - 1].asText();
    const res: PdfValue | null = this.doc.resolve(resources);
    if (res === null) {
      return;
    }
    const xobjects: PdfValue | null = this.doc.resolve(res.get('XObject'));
    if (xobjects === null || xobjects.kind !== PdfValueKind.DICT) {
      return;
    }
    const xobject: PdfValue | null = this.doc.resolve(xobjects.get(name));
    if (xobject === null || xobject.kind !== PdfValueKind.STREAM) {
      return;
    }
    if (!xobject.keyIsName('Subtype', 'Form')) {
      return;
    }
    const data: Uint8Array = await this.doc.decodeStream(xobject);
    if (data.length === 0) {
      return;
    }
    const innerResources: PdfValue | null = xobject.get('Resources') === null
      ? resources : xobject.get('Resources');
    const innerFonts: Map<string, PdfFontDecoder> = new Map<string, PdfFontDecoder>();
    await this.preloadFonts(innerResources, innerFonts);
    // Form 里可能引用页面级字体表，所以把两层合并（内层优先）
    innerFonts.forEach((decoder: PdfFontDecoder, key: string) => {
      fonts.set(key, decoder);
    });
    await this.run(data, innerResources, fonts, state, depth + 1, pageIndex, result);
    state.newline();
  }

  /** 跳过内联图片：`BI ... ID <二进制> EI` */
  private skipInlineImage(lexer: PdfLexer): void {
    const data: Uint8Array = lexer.data;
    // 先找到 ID
    let i: number = lexer.pos;
    let idAt: number = -1;
    while (i + 2 < data.length) {
      if ((data[i] & 0xFF) === 0x49 && (data[i + 1] & 0xFF) === 0x44) {
        const before: number = i === 0 ? 0x20 : (data[i - 1] & 0xFF);
        const after: number = i + 2 < data.length ? (data[i + 2] & 0xFF) : 0x20;
        if (isPdfWhitespace(before) && isPdfWhitespace(after)) {
          idAt = i;
          break;
        }
      }
      if ((data[i] & 0xFF) === 0x45 && (data[i + 1] & 0xFF) === 0x49) {
        // 还没看到 ID 就到了 EI：说明 BI 是假的
        break;
      }
      i++;
    }
    if (idAt < 0) {
      lexer.pos = data.length;
      return;
    }
    // 从 ID 之后找 EI（前后都得是空白）
    let j: number = idAt + 3;
    let eiAt: number = -1;
    while (j + 1 < data.length) {
      if ((data[j] & 0xFF) === 0x45 && (data[j + 1] & 0xFF) === 0x49) {
        const before: number = j === 0 ? 0x20 : (data[j - 1] & 0xFF);
        const after: number = j + 2 < data.length ? (data[j + 2] & 0xFF) : 0x20;
        if (isPdfWhitespace(before) && (isPdfWhitespace(after) || isPdfDelimiter(after))) {
          eiAt = j;
          break;
        }
      }
      j++;
    }
    lexer.pos = eiAt < 0 ? data.length : eiAt + 2;
  }

  /** 把解不出的字体汇总成可读告警（每种字体只报一次） */
  private reportUnmappedFonts(
    fonts: Map<string, PdfFontDecoder>,
    state: PdfTextState,
    pageIndex: number,
    result: PdfParseResult
  ): void {
    fonts.forEach((decoder: PdfFontDecoder) => {
      if (decoder.decodable || decoder.reported) {
        return;
      }
      decoder.reported = true;
      if (result.fontWarnings.length < PDF_MAX_WARNINGS) {
        result.fontWarnings.push('第 ' + (pageIndex + 1) + ' 页 /' + decoder.name + '：' + decoder.reason);
      }
    });
    if (state.unmapped > 0 && result.warnings.length < PDF_MAX_WARNINGS) {
      result.warnings.push('第 ' + (pageIndex + 1) + ' 页有 ' + state.unmapped
        + ' 个字符因字体缺 ToUnicode 映射无法解码（已跳过，不会输出乱码）');
    }
  }

  /**
   * 解析 ToUnicode CMap：bfchar（成对）与 bfrange（三元组，目标可以是串或数组）。
   * CMap 是纯 ASCII 的 PostScript 片段，用同一个 PdfLexer 读值、按关键字驱动状态机。
   */
  static parseCMap(cmap: Uint8Array): Map<number, string> {
    const out: Map<number, string> = new Map<number, string>();
    const lexer: PdfLexer = new PdfLexer(cmap, 0);
    let mode: string = '';
    // bfchar: 0=等源码 1=等目标；bfrange: 0=等 lo 1=等 hi 2=等目标
    let stage: number = 0;
    let srcCode: number = 0;
    let lo: number = 0;
    let hi: number = 0;
    let guard: number = 0;
    while (lexer.pos < cmap.length && guard < 400000) {
      guard++;
      lexer.skipWhitespace();
      if (lexer.pos >= cmap.length) {
        break;
      }
      const before: number = lexer.pos;
      const value: PdfValue = lexer.readValue();
      if (lexer.pos === before) {
        lexer.pos++;
        continue;
      }
      if (value.kind === PdfValueKind.KEYWORD) {
        const word: string = value.textValue;
        if (word === 'beginbfchar') {
          mode = 'bfchar';
          stage = 0;
        } else if (word === 'beginbfrange') {
          mode = 'bfrange';
          stage = 0;
        } else if (word === 'endbfchar' || word === 'endbfrange') {
          mode = '';
          stage = 0;
        }
        continue;
      }
      if (mode === 'bfchar') {
        if (value.kind !== PdfValueKind.STRING) {
          continue;
        }
        if (stage === 0) {
          srcCode = PdfTextExtractor.codeFromBytes(value.bytesValue);
          stage = 1;
        } else {
          out.set(srcCode, PdfTextExtractor.unicodeFromBytes(value.bytesValue));
          stage = 0;
        }
        continue;
      }
      if (mode === 'bfrange') {
        if (stage === 0) {
          if (value.kind === PdfValueKind.STRING) {
            lo = PdfTextExtractor.codeFromBytes(value.bytesValue);
            stage = 1;
          }
          continue;
        }
        if (stage === 1) {
          if (value.kind === PdfValueKind.STRING) {
            hi = PdfTextExtractor.codeFromBytes(value.bytesValue);
            stage = 2;
          }
          continue;
        }
        // stage === 2：目标是串（递增）或数组（逐个对应）
        if (value.kind === PdfValueKind.STRING) {
          PdfTextExtractor.fillRange(out, lo, hi, PdfTextExtractor.unicodeFromBytes(value.bytesValue));
          stage = 0;
          continue;
        }
        if (value.kind === PdfValueKind.ARRAY) {
          for (let i = 0; i < value.items.length; i++) {
            const code: number = lo + i;
            if (code > hi) {
              break;
            }
            const item: PdfValue = value.items[i];
            if (item.kind === PdfValueKind.STRING) {
              out.set(code, PdfTextExtractor.unicodeFromBytes(item.bytesValue));
            }
          }
          stage = 0;
          continue;
        }
        stage = 0;
        continue;
      }
    }
    return out;
  }

  /** 把 <lo>..<hi> 映射到 base，按最后一个码元递增（CMap 的 bfrange 规则） */
  private static fillRange(out: Map<number, string>, lo: number, hi: number, base: string): void {
    if (base.length === 0) {
      return;
    }
    const head: string = base.substring(0, base.length - 1);
    const last: number = base.charCodeAt(base.length - 1);
    for (let code = lo; code <= hi; code++) {
      const offset: number = code - lo;
      if (last + offset > 0xFFFF) {
        break;
      }
      out.set(code, head + String.fromCharCode(last + offset));
    }
  }

  /** CMap 源串 → 码值（1..4 字节大端） */
  private static codeFromBytes(bytes: Uint8Array): number {
    let value: number = 0;
    for (let i = 0; i < bytes.length && i < 4; i++) {
      value = value * 256 + (bytes[i] & 0xFF);
    }
    return value;
  }

  /** CMap 目标串 → Unicode（UTF-16BE） */
  private static unicodeFromBytes(bytes: Uint8Array): string {
    if (bytes.length < 2) {
      if (bytes.length === 1) {
        return String.fromCharCode(bytes[0] & 0xFF);
      }
      return '';
    }
    let out: string = '';
    for (let i = 0; i + 1 < bytes.length; i += 2) {
      out += String.fromCharCode(((bytes[i] & 0xFF) << 8) | (bytes[i + 1] & 0xFF));
    }
    return out;
  }

  /** CMap 的码长（codespacerange / bfchar 源串的字节数） */
  static cmapCodeWidth(cmap: Uint8Array): number {
    const needle: string = 'begincodespacerange';
    const text: string = Codec.utf8String(cmap);
    const at: number = text.indexOf(needle);
    if (at < 0) {
      return 2;
    }
    const lexer: PdfLexer = new PdfLexer(cmap, at + needle.length);
    const value: PdfValue = lexer.readValue();
    if (value.kind === PdfValueKind.STRING && value.bytesValue.length > 0) {
      return value.bytesValue.length;
    }
    return 2;
  }

  /** 收口：控制字符清掉、连续空白合并、连续空行折成一个 */
  static normalize(text: string): string {
    if (text.length === 0) {
      return '';
    }
    let s: string = text;
    // 控制字符（除换行/制表）丢掉：PDF 里常残留 \u0000
    s = s.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '');
    s = s.replace(/\u00A0/g, ' ');
    // 行内连续空白合并
    s = s.replace(/[ \t]{2,}/g, ' ');
    s = s.replace(/ *\n */g, '\n');
    s = s.replace(/\n{3,}/g, '\n\n');
    return StringUtils.trim(s);
  }
}


/* ═══════════ 页树 ═══════════ */

/** 一个页面节点 */
export class PdfPageNode {
  /** 页对象本身 */
  value: PdfValue = new PdfValue(PdfValueKind.DICT);
  /** 继承下来的 /Resources */
  resources: PdfValue | null = null;
}

/* ═══════════ PdfParser ═══════════ */

/**
 * PDF 本地书解析器：抽文本层 + 按页切章。
 * 全部静态方法；失败一律写 error/warnings，不抛异常。
 */
export class PdfParser {
  // ────────────────────────── 对外入口 ──────────────────────────

  /** 默认参数 */
  static defaultOptions(bookUrl: string): PdfParseOptions {
    return {
      bookUrl: bookUrl,
      bookName: '',
      pagesPerChapter: 1,
      maxFileBytes: PDF_MAX_FILE_BYTES,
      maxPages: PDF_DEFAULT_MAX_PAGES,
      extractText: true,
      inflater: null,
      imageDir: FileUtils.getPath(FileUtils.filesDir(), ['pdf-images', Codec.md5(bookUrl)]),
      extractImages: true
    };
  }

  /** 解析 PDF 文件（推荐入口） */
  static async parseFile(filePath: string, options: PdfParseOptions): Promise<PdfParseResult> {
    const opts: PdfParseOptions = PdfParser.normalizeOptions(options);
    const result: PdfParseResult = new PdfParseResult();
    const size: number = await FileUtils.getLength(filePath);
    result.totalLength = size;
    if (size <= 0) {
      result.error = '文件为空或不存在：' + filePath;
      result.warnings.push(result.error);
      return result;
    }
    if (size > opts.maxFileBytes) {
      result.error = 'PDF 文件 ' + size + ' 字节，超过 ' + opts.maxFileBytes
        + ' 字节上限（文本层抽取需要整份文件入内存做随机访问）';
      result.warnings.push(result.error);
      return result;
    }
    const bytes: Uint8Array = await FileUtils.readBytes(filePath);
    if (bytes.length === 0) {
      result.error = '读取文件失败：' + filePath;
      result.warnings.push(result.error);
      return result;
    }
    return PdfParser.parseBytes(bytes, opts);
  }

  /** 解析内存里的 PDF 字节 */
  static async parseBytes(bytes: Uint8Array, options: PdfParseOptions): Promise<PdfParseResult> {
    const opts: PdfParseOptions = PdfParser.normalizeOptions(options);
    const result: PdfParseResult = new PdfParseResult();
    result.totalLength = bytes.length;
    const headerVersion: string = PdfParser.readHeaderVersion(bytes);
    if (headerVersion.length === 0) {
      result.error = '不是 PDF 文件：找不到 %PDF- 文件头';
      result.warnings.push(result.error);
      return result;
    }
    result.pdfVersion = headerVersion;
    const inflater: PdfInflater = opts.inflater === null ? new ZlibPdfInflater() : opts.inflater;
    const doc: PdfDocument = new PdfDocument(bytes, inflater);
    try {
      await doc.load();
    } catch (e) {
      const err = e as Error;
      result.error = 'PDF 结构解析失败：' + err.message;
      result.warnings.push(result.error);
      return result;
    }
    for (let i = 0; i < doc.warnings.length && result.warnings.length < PDF_MAX_WARNINGS; i++) {
      result.warnings.push(doc.warnings[i]);
    }
    result.usedXrefStream = doc.usedXrefStream;
    result.usedObjectStream = doc.usedObjectStream;

    // ① 加密：明确拒绝（不输出乱码）
    const encrypt: PdfValue | null = doc.resolve(doc.trailer.get('Encrypt'));
    if (encrypt !== null) {
      result.encrypted = true;
      result.error = 'PDF 已加密（/Encrypt），本解析器不实现 RC4/AES 解密，无法读取文本层';
      result.warnings.push(result.error);
      return result;
    }

    // ② 元数据
    result.info = PdfParser.readInfo(doc);

    // ③ 页树
    const pages: PdfPageNode[] = [];
    const root: PdfValue | null = doc.resolve(doc.trailer.get('Root'));
    const pagesRoot: PdfValue | null = root === null ? null : doc.resolve(root.get('Pages'));
    if (pagesRoot !== null) {
      PdfParser.collectPages(doc, pagesRoot, null, pages, 0, opts.maxPages);
    }
    if (pages.length === 0) {
      // 页树坏了：退化成「所有 /Type /Page 的对象按对象号排」
      PdfParser.collectPagesByScan(doc, pages, opts.maxPages, result.warnings);
    }
    result.pageCount = pages.length;
    if (result.pageCount === 0) {
      result.error = 'PDF 里没有找到页面（页树与对象表都不可用）';
      result.warnings.push(result.error);
      return result;
    }
    if (pages.length >= opts.maxPages) {
      result.warnings.push('页数达到上限 ' + opts.maxPages + '，只解析了前 ' + pages.length + ' 页');
    }

    // ④ 逐页抽文本
    const extractor: PdfTextExtractor = new PdfTextExtractor(doc);
    if (opts.extractText) {
      for (let i = 0; i < pages.length; i++) {
        const page: PdfPageNode = pages[i];
        let text: string = '';
        try {
          const contents: PdfValue | null = page.value.get('Contents');
          text = await extractor.extractPage(contents, page.resources, i, result);
        } catch (e) {
          const err = e as Error;
          if (result.warnings.length < PDF_MAX_WARNINGS) {
            result.warnings.push('第 ' + (i + 1) + ' 页抽文本失败：' + err.message);
          }
        }
        result.pageTexts.push(text);
        if (text.length >= PDF_MIN_TEXT_CHARS) {
          result.textPageCount++;
        }
      }
    }

    // ④b 扫描页图片兜底：每页从 /Resources /XObject 里找 /Subtype /Image 且
    //     /Filter 为 DCTDecode(JPG)/JPXDecode(JP2)，取**原始流字节**原样落盘（不解码），
    //     没有 PDF 渲染 API 也能让扫描件走图片通道显示。
    if (opts.extractImages !== false && opts.imageDir !== undefined && opts.imageDir.length > 0) {
      for (let i = 0; i < pages.length; i++) {
        const page: PdfPageNode = pages[i];
        const paths: string[] = await PdfParser.extractPageImages(
          doc, page.resources, opts.imageDir, i, result.warnings);
        result.pageImagePaths.push(paths);
      }
    }

    // ⑤ 扫描件判定（全文一个字都没抽到才算扫描件；短页/标题页不算）
    let totalChars: number = 0;
    for (let i = 0; i < result.pageTexts.length; i++) {
      totalChars += result.pageTexts[i].length;
    }
    if (opts.extractText && totalChars === 0) {
      result.scanned = true;
      let imageCount: number = 0;
      for (let i = 0; i < result.pageImagePaths.length; i++) {
        imageCount += result.pageImagePaths[i].length;
      }
      if (imageCount > 0) {
        // 有内嵌图片：走图片章节通道，不再是致命错误
        result.warnings.push('PDF 没有文本层，已抽取 ' + imageCount + ' 张内嵌图片作为图片章节（不做 OCR）');
      } else {
        result.error = 'PDF 没有文本层（' + result.pageCount + ' 页全部抽不到文字，疑似扫描件/纯图片 PDF）。'
          + '未找到可抽取的内嵌图片，本解析器不做 OCR';
        result.warnings.push(result.error);
      }
    } else if (opts.extractText && result.textPageCount > 0 && result.textPageCount < result.pageCount) {
      result.warnings.push('有 ' + (result.pageCount - result.textPageCount)
        + ' 页没有文本层（扫描页或纯图片页），这些页是空的');
    }

    // ⑥ 章节
    PdfParser.fillChapters(result, opts);
    // 扫描页图片兜底：把每章页区间内的图片路径 JSON 写进 resourceUrl，
    // 上层图片通道据此显示（文本型页没有图片，resourceUrl 保持空）。
    if (result.pageImagePaths.length > 0) {
      for (let i = 0; i < result.chapters.length; i++) {
        const ch: BookChapter = result.chapters[i];
        const imgs: string[] = [];
        for (let pg = ch.start; pg < ch.end && pg < result.pageImagePaths.length; pg++) {
          for (let q = 0; q < result.pageImagePaths[pg].length; q++) {
            imgs.push(result.pageImagePaths[pg][q]);
          }
        }
        if (imgs.length > 0) {
          ch.resourceUrl = JSON.stringify(imgs);
        }
      }
    }
    return result;
  }

  /**
   * 读一章正文（阅读页用）。
   * 章的 start/end 是页索引区间，会重新解析整份 PDF 再取这些页 —— 调用方请按 chapter.url 缓存。
   */
  static async readChapterContent(
    filePath: string,
    chapter: BookChapter,
    options: PdfParseOptions
  ): Promise<string> {
    const result: PdfParseResult = await PdfParser.parseFile(filePath, options);
    if (result.pageTexts.length === 0) {
      return '';
    }
    return PdfParser.pagesText(result.pageTexts, chapter.start, chapter.end);
  }

  /** 取 [start, end) 页的正文（拼接成一段） */
  static pagesText(pageTexts: string[], start: number, end: number): string {
    const from: number = Math.max(0, start);
    const to: number = Math.min(pageTexts.length, end);
    if (to <= from) {
      return '';
    }
    const parts: string[] = [];
    for (let i = from; i < to; i++) {
      const text: string = pageTexts[i];
      if (text.length > 0) {
        parts.push(text);
      }
    }
    return parts.join('\n\n');
  }

  /**
   * 把页文本转成阅读器能直接渲染的 HTML（段落化）。
   * 阅读器一期用纯文本，二期要富文本时用这个，不必再让调用方拼 `textToHtml`。
   */
  static pagesHtml(pageTexts: string[], start: number, end: number): string {
    const text: string = PdfParser.pagesText(pageTexts, start, end);
    if (text.length === 0) {
      return '';
    }
    const lines: string[] = text.split('\n');
    let html: string = '';
    for (let i = 0; i < lines.length; i++) {
      const line: string = StringUtils.trim(lines[i]);
      if (line.length === 0) {
        continue;
      }
      html += '<p>' + PdfParser.escapeHtml(line) + '</p>';
    }
    return html;
  }

  // ────────────────────────── 内部：头/元数据 ──────────────────────────

  /** `%PDF-x.y` 的版本号；找不到返回空串 */
  private static readHeaderVersion(bytes: Uint8Array): string {
    const limit: number = Math.min(bytes.length - 5, 1024);
    for (let i = 0; i <= limit; i++) {
      if ((bytes[i] & 0xFF) !== 0x25) {
        continue;
      }
      if ((bytes[i + 1] & 0xFF) !== 0x50 || (bytes[i + 2] & 0xFF) !== 0x44
        || (bytes[i + 3] & 0xFF) !== 0x46 || (bytes[i + 4] & 0xFF) !== 0x2D) {
        continue;
      }
      let version: string = '';
      for (let k = i + 5; k < bytes.length && k < i + 12; k++) {
        const code: number = bytes[k] & 0xFF;
        if ((code >= 48 && code <= 57) || code === 0x2E) {
          version += String.fromCharCode(code);
          continue;
        }
        break;
      }
      return version;
    }
    return '';
  }

  /** trailer 的 /Info */
  private static readInfo(doc: PdfDocument): PdfDocInfo {
    const info: PdfDocInfo = new PdfDocInfo();
    const dict: PdfValue | null = doc.resolve(doc.trailer.get('Info'));
    if (dict === null) {
      return info;
    }
    const read = (key: string): string => {
      const value: PdfValue | null = doc.resolve(dict.get(key));
      return value === null ? '' : StringUtils.trim(value.asText());
    };
    info.title = read('Title');
    info.author = read('Author');
    info.subject = read('Subject');
    info.keywords = read('Keywords');
    info.creator = read('Creator');
    info.producer = read('Producer');
    info.creationDate = read('CreationDate');
    return info;
  }

  // ────────────────────────── 内部：页树 ──────────────────────────

  /** 递归收集 /Pages 树里的页（按 Kids 顺序） */
  private static collectPages(
    doc: PdfDocument,
    node: PdfValue | null,
    inheritedResources: PdfValue | null,
    out: PdfPageNode[],
    depth: number,
    maxPages: number
  ): void {
    if (node === null || depth > PDF_MAX_TREE_DEPTH || out.length >= maxPages) {
      return;
    }
    if (node.kind !== PdfValueKind.DICT && node.kind !== PdfValueKind.STREAM) {
      return;
    }
    const resources: PdfValue | null = node.get('Resources') !== null
      ? node.get('Resources') : inheritedResources;
    const typeName: string = node.get('Type') === null ? '' : (node.get('Type') as PdfValue).asText();
    if (typeName === 'Page') {
      const page: PdfPageNode = new PdfPageNode();
      page.value = node;
      page.resources = resources;
      out.push(page);
      return;
    }
    const kids: PdfValue | null = doc.resolve(node.get('Kids'));
    if (kids === null || kids.kind !== PdfValueKind.ARRAY) {
      // 没有 Kids 但有 /Contents 的内联页
      if (node.get('Contents') !== null) {
        const page: PdfPageNode = new PdfPageNode();
        page.value = node;
        page.resources = resources;
        out.push(page);
      }
      return;
    }
    for (let i = 0; i < kids.items.length; i++) {
      if (out.length >= maxPages) {
        return;
      }
      const kidRef: PdfValue = kids.items[i];
      const kid: PdfValue | null = doc.resolve(kidRef);
      PdfParser.collectPages(doc, kid, resources, out, depth + 1, maxPages);
    }
  }

  /** 页树坏掉时的兜底：扫所有对象里 /Type /Page 的，按对象号排 */
  private static collectPagesByScan(
    doc: PdfDocument,
    out: PdfPageNode[],
    maxPages: number,
    warnings: string[]
  ): void {
    const nums: number[] = [];
    doc.xref.forEach((entry: PdfXrefEntry, num: number) => {
      nums.push(num);
    });
    nums.sort((a: number, b: number): number => a - b);
    for (let i = 0; i < nums.length && out.length < maxPages; i++) {
      const obj: PdfValue | null = doc.getObject(nums[i]);
      if (obj === null) {
        continue;
      }
      if (!obj.keyIsName('Type', 'Page')) {
        continue;
      }
      const page: PdfPageNode = new PdfPageNode();
      page.value = obj;
      const resources: PdfValue | null = obj.get('Resources');
      page.resources = resources;
      out.push(page);
    }
    if (out.length > 0) {
      warnings.push('页树不可用，按对象号顺序兜底收集到 ' + out.length + ' 页（顺序可能与实际不同）');
    }
  }

  // ────────────────────────── 内部：章节 ──────────────────────────

  /**
   * 从一页的 /Resources /XObject 里抽内嵌图片（DCTDecode=JPG / JPXDecode=JP2）。
   * 取**原始流字节**原样落盘——JPG/JP2 本身已是压缩格式，不需要（也没有）解码器。
   * 返回落盘后的绝对路径数组。
   */
  private static async extractPageImages(
    doc: PdfDocument, resources: PdfValue | null, imageDir: string,
    pageIndex: number, warnings: string[]
  ): Promise<string[]> {
    const out: string[] = [];
    if (resources === null) {
      return out;
    }
    const xobjects: PdfValue | null = doc.resolve(resources.get('XObject'));
    if (xobjects === null || xobjects.kind !== PdfValueKind.DICT || xobjects.dict === null) {
      return out;
    }
    if (!(await FileUtils.makeDirs(imageDir))) {
      if (warnings.length < PDF_MAX_WARNINGS) {
        warnings.push('PDF 图片目录创建失败：' + imageDir);
      }
      return out;
    }
    const keys: string[] = Array.from(xobjects.dict.keys());
    for (let k = 0; k < keys.length; k++) {
      const obj: PdfValue | null = doc.resolve(xobjects.dict.get(keys[k]) ?? null);
      if (obj === null || obj.kind !== PdfValueKind.STREAM) {
        continue;
      }
      const subtype: PdfValue | null = doc.resolve(obj.get('Subtype'));
      if (subtype === null || subtype.textValue !== 'Image') {
        continue;
      }
      const filter: PdfValue | null = doc.resolve(obj.get('Filter'));
      const fname: string = PdfParser.imageFilterName(filter);
      // 原始流字节（不经过 decodeStream —— 图像 filter 它不认，会返回空）
      const raw: Uint8Array = doc.bytes.subarray(obj.dataStart, Math.min(obj.dataEnd, doc.bytes.length));
      if (raw.length < 4) {
        continue;
      }
      // ① JPG / JP2：本身已是完整图片文件，原样落盘
      if (fname === 'DCTDecode' || fname === 'JPXDecode') {
        const dest: string = FileUtils.getPath(imageDir,
          ['p' + pageIndex + '_' + k + (fname === 'DCTDecode' ? '.jpg' : '.jp2')]);
        if (await FileUtils.writeBytes(dest, raw)) {
          out.push(dest);
        }
        continue;
      }
      // ② LZW / Flate / 无压缩：解出来是**裸像素**，包成 BMP 才能显示
      if (fname.length > 0 && fname !== 'LZWDecode' && fname !== 'FlateDecode') {
        if (warnings.length < PDF_MAX_WARNINGS) {
          warnings.push('跳过不支持的图像编码 ' + fname + '（第 ' + pageIndex + ' 页）');
        }
        continue;
      }
      const width: number = PdfParser.intOf(doc, obj, 'Width');
      const height: number = PdfParser.intOf(doc, obj, 'Height');
      const bpc: number = PdfParser.intOf(doc, obj, 'BitsPerComponent');
      if (width <= 0 || height <= 0 || width * height > 40000000) {
        continue;
      }
      if (bpc !== 8 && bpc !== 0) {
        if (warnings.length < PDF_MAX_WARNINGS) {
          warnings.push('跳过 ' + bpc + ' bit 深的图像（第 ' + pageIndex + ' 页）');
        }
        continue;
      }
      let pixels: Uint8Array;
      if (fname === 'LZWDecode') {
        pixels = PdfDocument.decodeLzw(raw, PdfParser.earlyChangeOf(doc, obj));
      } else if (fname === 'FlateDecode') {
        pixels = await doc.decodeStream(obj);
      } else {
        pixels = raw;
      }
      if (pixels.length < width * height) {
        if (warnings.length < PDF_MAX_WARNINGS) {
          warnings.push('图像像素不足，已跳过（第 ' + pageIndex + ' 页 ' + width + 'x' + height + '）');
        }
        continue;
      }
      const components: number = Math.round(pixels.length / (width * height));
      if (components !== 1 && components !== 3 && components !== 4) {
        if (warnings.length < PDF_MAX_WARNINGS) {
          warnings.push('无法判定色彩分量数（' + components + '），已跳过第 ' + pageIndex + ' 页一张图');
        }
        continue;
      }
      const bmp: Uint8Array = PdfParser.encodeBmp(pixels, width, height, components);
      const bmpDest: string = FileUtils.getPath(imageDir, ['p' + pageIndex + '_' + k + '.bmp']);
      if (await FileUtils.writeBytes(bmpDest, bmp)) {
        out.push(bmpDest);
      }
    }
    return out;
  }

  /** 取一个整数型字典字段（缺省/非数字 → 0） */
  private static intOf(doc: PdfDocument, dict: PdfValue, key: string): number {
    const v: PdfValue | null = doc.resolve(dict.get(key));
    if (v === null || v.kind !== PdfValueKind.NUMBER) {
      return 0;
    }
    return Math.trunc(v.numValue);
  }

  /** LZW 的 EarlyChange（DecodeParms 里，缺省 1） */
  private static earlyChangeOf(doc: PdfDocument, dict: PdfValue): number {
    const parms: PdfValue | null = doc.resolve(dict.get('DecodeParms'));
    if (parms === null) {
      return 1;
    }
    let target: PdfValue | null = parms;
    if (parms.kind === PdfValueKind.ARRAY && parms.items.length > 0) {
      target = doc.resolve(parms.items[0]);
    }
    if (target === null || target.kind !== PdfValueKind.DICT) {
      return 1;
    }
    const ec: PdfValue | null = doc.resolve(target.get('EarlyChange'));
    if (ec === null || ec.kind !== PdfValueKind.NUMBER) {
      return 1;
    }
    return Math.trunc(ec.numValue) === 0 ? 0 : 1;
  }

  /**
   * 原始像素 → 24bit 无压缩 BMP。
   *
   * LZW/Flate 压缩的图像流解出来是**裸像素**（灰度/RGB/CMYK），不是图片文件，
   * 直接落盘 Image 组件读不了。BMP 头简单、无需压缩库，鸿蒙 Image 原生支持，
   * 是最省事的容器。行序自下而上、BGR、每行 4 字节对齐（BMP 规范）。
   */
  private static encodeBmp(pixels: Uint8Array, width: number, height: number,
    components: number): Uint8Array {
    const rowRaw: number = width * 3;
    const rowSize: number = (rowRaw + 3) & ~3;
    const pixelBytes: number = rowSize * height;
    const headerBytes: number = 54;
    const total: number = headerBytes + pixelBytes;
    const out: Uint8Array = new Uint8Array(total);
    // ── 文件头 ──
    out[0] = 0x42;  // 'B'
    out[1] = 0x4D;  // 'M'
    PdfParser.writeLe32(out, 2, total);
    PdfParser.writeLe32(out, 10, headerBytes);
    // ── DIB 头（BITMAPINFOHEADER）──
    PdfParser.writeLe32(out, 14, 40);
    PdfParser.writeLe32(out, 18, width);
    PdfParser.writeLe32(out, 22, height);       // 正数 = 自下而上
    out[26] = 1;                      // planes = 1
    out[28] = 24;                     // 24 bit
    PdfParser.writeLe32(out, 34, pixelBytes);
    PdfParser.writeLe32(out, 38, 2835);         // 72 DPI
    PdfParser.writeLe32(out, 42, 2835);
    // ── 像素 ──
    const totalPx: number = width * height;
    for (let y = 0; y < height; y++) {
      const srcRow: number = (height - 1 - y) * width;   // 倒序写入
      const dstRow: number = headerBytes + y * rowSize;
      for (let x = 0; x < width; x++) {
        const si: number = (srcRow + x) * components;
        const di: number = dstRow + x * 3;
        if (si + components - 1 >= pixels.length) {
          break;
        }
        if (components === 1) {
          const g: number = pixels[si];
          out[di] = g;
          out[di + 1] = g;
          out[di + 2] = g;
        } else if (components === 3) {
          out[di] = pixels[si + 2];      // B
          out[di + 1] = pixels[si + 1];  // G
          out[di + 2] = pixels[si];      // R
        } else {
          // CMYK → RGB（无色彩管理，够看内容）
          const c: number = pixels[si];
          const m: number = pixels[si + 1];
          const ye: number = pixels[si + 2];
          const k: number = pixels[si + 3];
          out[di] = Math.trunc((255 - ye) * (255 - k) / 255);
          out[di + 1] = Math.trunc((255 - m) * (255 - k) / 255);
          out[di + 2] = Math.trunc((255 - c) * (255 - k) / 255);
        }
      }
    }
    return out;
  }

  /** BMP 用的小端 32 位写入 */
  private static writeLe32(buf: Uint8Array, at: number, value: number): void {
    buf[at] = value & 0xFF;
    buf[at + 1] = (value >>> 8) & 0xFF;
    buf[at + 2] = (value >>> 16) & 0xFF;
    buf[at + 3] = (value >>> 24) & 0xFF;
  }

  /** 取图像 filter 名（DCTDecode / JPXDecode / LZWDecode / FlateDecode / ''）；复合 filter 取第一个 */
  private static imageFilterName(filter: PdfValue | null): string {
    if (filter === null) {
      return '';
    }
    if (filter.kind === PdfValueKind.NAME) {
      return filter.textValue;
    }
    if (filter.kind === PdfValueKind.ARRAY && filter.items.length > 0) {
      return filter.items[0].asText();
    }
    return '';
  }


  /** 页 → 章节（默认 1 页 1 章；pagesPerChapter > 1 时按区间合并） */
  private static fillChapters(result: PdfParseResult, opts: PdfParseOptions): void {
    const perChapter: number = opts.pagesPerChapter > 0 ? Math.trunc(opts.pagesPerChapter) : 1;
    const urlSeed: string = opts.bookName.length > 0 ? opts.bookName : opts.bookUrl;
    const total: number = result.pageCount;
    let index: number = 0;
    let pageIndex: number = 0;
    while (pageIndex < total) {
      const end: number = Math.min(total, pageIndex + perChapter);
      const chapter: BookChapter = new BookChapter();
      chapter.title = perChapter === 1
        ? PDF_PAGE_TITLE_PREFIX + (pageIndex + 1) + PDF_PAGE_TITLE_SUFFIX
        : PDF_PAGE_TITLE_PREFIX + (pageIndex + 1) + PDF_PAGE_RANGE_SEP + end + PDF_PAGE_TITLE_SUFFIX;
      chapter.index = index;
      chapter.bookUrl = opts.bookUrl;
      chapter.url = md5Encode16(urlSeed + index + chapter.title);
      // PDF 没有字节偏移：start/end 是页索引区间
      chapter.start = pageIndex;
      chapter.end = end;
      chapter.wordCount = StringUtils.wordCountFormat(StringUtils.countWords(
        PdfParser.pagesText(result.pageTexts, pageIndex, end)));
      result.chapters.push(chapter);
      index++;
      pageIndex = end;
    }
  }

  // ────────────────────────── 内部：杂项 ──────────────────────────

  /** HTML 转义 */
  static escapeHtml(text: string): string {
    let s: string = text.replace(/&/g, '&amp;');
    s = s.replace(/</g, '&lt;');
    s = s.replace(/>/g, '&gt;');
    return s;
  }

  /** 参数归一化 */
  private static normalizeOptions(options: PdfParseOptions): PdfParseOptions {
    const base: PdfParseOptions = PdfParser.defaultOptions(
      options === null || options === undefined ? '' : options.bookUrl);
    if (options === null || options === undefined) {
      return base;
    }
    base.bookName = options.bookName === undefined || options.bookName === null ? '' : options.bookName;
    base.pagesPerChapter = options.pagesPerChapter !== undefined && options.pagesPerChapter > 0
      ? Math.trunc(options.pagesPerChapter) : 1;
    base.maxFileBytes = options.maxFileBytes !== undefined && options.maxFileBytes > 0
      ? options.maxFileBytes : PDF_MAX_FILE_BYTES;
    base.maxPages = options.maxPages !== undefined && options.maxPages > 0
      ? Math.trunc(options.maxPages) : PDF_DEFAULT_MAX_PAGES;
    base.extractText = options.extractText !== false;
    base.inflater = options.inflater === undefined ? null : options.inflater;
    base.imageDir = options.imageDir === undefined ? '' : options.imageDir;
    base.extractImages = options.extractImages !== false;
    return base;
  }
}
