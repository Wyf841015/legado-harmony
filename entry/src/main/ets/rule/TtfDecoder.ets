/**
 * 迁移自 legado: app/src/main/java/io/legado/app/model/analyzeRule/QueryTTF.java（37897 B / 1055 行）
 *
 * 解决的问题（字体反爬）：书源站点把正文用自定义字体渲染，HTML 里拿到的是乱码码点
 * （通常是 PUA 区 U+E000~U+F8FF），直接抓下来是「」这种，
 * 浏览器因为加载了站点字体所以显示正常。要还原，只能按**字形轮廓**反查：
 * 乱码码点 → 字形轮廓签名 → 在正常字体里找同样轮廓的码点 → 真实字符。
 *
 * 本文件分三层：
 *   1. TtfByteReader + TtfDecoder：解析 TTF/OTF 二进制
 *      文件头 → table directory → head(unitsPerEm/indexToLocFormat) / maxp(numGlyphs) /
 *      cmap(=unicode→glyphId) / loca(字形偏移) / glyf(轮廓) / post(字形名) / name(字体名)
 *   2. 字形签名索引：unicode → signature、signature → unicode
 *      （对应 QueryTTF.unicodeToGlyph / glyphToUnicode / unicodeToGlyphId 三个 HashMap）
 *   3. TtfDecodeMap：拿一份「参考字体」反查乱码字体，得到 乱码码点 → 真实码点，
 *      再逐字符还原整段正文；带覆盖率/未命中/歧义统计，不猜、不编造映射
 *
 * 与 QueryTTF.java 的差异（都是有意为之，逐条说明）：
 *   · 越界读取：Java 侧 ByteBuffer 抛 BufferUnderflowException，没人接就整页解析失败。
 *     这里所有读取都做边界检查并抛出带**表名 + 偏移**的 Error；对外入口 parse() 折成
 *     TtfParseResult（ok / decoder / error），不把异常漏进书源解析流程——
 *     解不出字体顶多是正文乱码，不该让整个阅读流程崩。
 *   · cmap 子表选择：QueryTTF 声明了 `pps = {{3,10},{0,4},{3,1},{1,0},{0,3},{0,1}}` 却从未使用，
 *     实际是「按 directory 顺序全部解析、后写覆盖先写」。字体里若带 (3,0) Symbol 子表，
 *     它会把整份映射覆盖成 PUA 乱码。这里把 pps 真正用起来：按优先级从高到低合并，
 *     高优先级先入、低优先级只补空缺。常见字体结果与 QueryTTF 一致，带 Symbol 子表的更稳。
 *   · cmap format 4 的 idRangeOffset != 0 分支：OpenType 规范明确写了
 *     「the value of idDelta is not added to the glyphIdArray values」，QueryTTF 加了 idDelta
 *     （只有 idDelta==0 时才等价）。这里按规范实现。
 *   · 复合字形（composite）签名：QueryTTF 的签名串里含**子字形索引** glyphIndex，而两个字体里
 *     同一字符的字形索引通常不同（站点字体是 subset 后重排的），于是复合字形（带声调的拉丁字母、
 *     部分汉字部件组合）跨字体永远对不上。这里把 glyphIndex 换成**子字形自己的签名**（递归展开，
 *     带环检测与深度上限），跨字体比较才成立；简单字形的签名格式与 QueryTTF 完全一致
 *     （`x,y|x,y|...` 相邻点相对坐标，用 `|` 连接），所以两边可互相核对。
 *   · 补齐 QueryTTF 只做 0/4/6 的 cmap：这里支持 format 0 / 4 / 6 / 12 / 13。
 *     format 12/13 是 CJK 大字体的主用表（BMP 以外 + 大子集），也是任务要求。
 *   · OTF（`OTTO`，CFF 轮廓，没有 glyf/loca）优雅降级：用 post 表自定义字形名当弱签名；
 *     连字形名也没有就明确报「无法匹配」，不做任何伪造映射。
 *   · WOFF/WOFF2 是 zlib/brotli 压缩容器，本实现不内建解压（鸿蒙无流式 inflate 声明），
 *     遇到会明确报错而不是静默返回空映射。
 *   · TTC（`ttcf`）容器：取第 0 个子字体的表目录（站点偶有整包分享的字体集）。
 *   · 增加 base64 / data URL 入口：站点字体经常是
 *     `@font-face { src: url(data:font/ttf;base64,AAEAAA...) }` 内联在 CSS 里。
 *   · 增加 cjkRatio / 覆盖率统计：还原前后汉字占比变化是判断「映射是否真的解开了」的
 *     最直接指标（乱码是 PUA，汉字占比≈0；解开后占比接近 1）。legado 靠人眼看，这里给数。
 *   · 空字形（空格这类没有轮廓的 glyph）单列成 `blank` 统计：结构上没有可比的东西，
 *     默认**原样保留**而不是瞎猜；需要时用 blankAsSpace=true 显式按空格处理
 *     （对应 QueryTTF.isBlankUnicode 想解决的场景）。这是唯一带启发式的地方，且默认关闭。
 *   · 同形字择一：一份轮廓可能对应多个码点（DejaVu 就把 C1 控制符 U+0083/U+0095 映射到和
 *     é/É 同一个字形）。QueryTTF 的 glyphToUnicode 是「后写覆盖」，取哪个码点完全看哈希顺序；
 *     这里按 unicodeRank() 选「更像正文的字符」（空格 < 常规字符 < nbsp < 控制符 < PUA），
 *     否则还原出来的正文会变成一串不可见控制字符。
 *
 * 内存与性能（诚实说明）：
 *   · cmap 解析后常驻的是 unicode→glyphId（CJK 全字库约 2~4 万条），字形轮廓只在第一次
 *     需要签名时才解析并缓存，所以「只解一段正文」不会为整本字体付出代价。
 *   · reference.buildSignatureIndex() 是**全量**索引（参考字体通常是完整 CJK 字体，
 *     2~4 万字形，首次约 1~3 秒 + 数十 MB）。它按设计应在书源级别缓存复用，
 *     不要每章重建；buildSignatureIndex 会给出 entries 数与截断标记。
 */

import { StringUtils } from '../utils/StringUtils';

/* ═══════════════════════════ 常量 ═══════════════════════════ */

/** sfntVersion：0x00010000 = TrueType 轮廓（glyf/loca） */
export const SFNT_VERSION_TRUETYPE: number = 0x00010000;
/** sfntVersion：'true'，旧式 Apple TrueType */
export const SFNT_VERSION_APPLE_TRUE: number = 0x74727565;
/** sfntVersion：'OTTO' = PostScript CFF 轮廓（无 glyf/loca） */
export const SFNT_VERSION_CFF: number = 0x4F54544F;
/** 集合容器 'ttcf' */
export const SFNT_VERSION_COLLECTION: number = 0x74746366;

/** post 表 version 2.0（唯一带自定义字形名的版本） */
export const POST_VERSION_2: number = 0x00020000;
/** post 表里内置的标准 Macintosh 字形名个数（index < 258 表示标准名，非自定义） */
export const POST_STANDARD_NAME_COUNT: number = 258;

/** 解析选项默认值 */
export const DEFAULT_MAX_UNICODE_ENTRIES: number = 131072;
export const DEFAULT_MAX_INDEX_ENTRIES: number = 200000;
/** 复合字形递归展开的最大深度（防坏字体自引用） */
export const MAX_COMPONENT_DEPTH: number = 16;

/** 表标签 */
export const TTF_TABLE_HEAD: string = 'head';
export const TTF_TABLE_MAXP: string = 'maxp';
export const TTF_TABLE_CMAP: string = 'cmap';
export const TTF_TABLE_LOCA: string = 'loca';
export const TTF_TABLE_GLYF: string = 'glyf';
export const TTF_TABLE_HEAD_POST: string = 'post';
export const TTF_TABLE_NAME: string = 'name';
export const TTF_TABLE_CFF: string = 'CFF ';
export const TTF_TABLE_CFF2: string = 'CFF2';

/* ═══════════════════════════ 基础结构 ═══════════════════════════ */

/** 表目录项（对应 QueryTTF.Directory） */
export class TtfTableRecord {
  tag: string = '';
  checkSum: number = 0;
  offset: number = 0;
  length: number = 0;
}

/** 字体元信息汇总（head / maxp / name / cmap 选表结果） */
export class TtfFontInfo {
  /** 0x00010000 / 'true' / 'OTTO' */
  sfntVersion: number = 0;
  numTables: number = 0;
  familyName: string = '';
  subfamilyName: string = '';
  fullName: string = '';
  postScriptName: string = '';
  revision: string = '';
  unitsPerEm: number = 0;
  /** head.indexToLocFormat：0=short 偏移（×2），1=long 偏移 */
  indexToLocFormat: number = 0;
  numGlyphs: number = 0;
  maxContours: number = 0;
  maxComponentDepth: number = 0;
  hasGlyf: boolean = false;
  hasLoca: boolean = false;
  /** CFF / CFF2（OTF，PostScript 轮廓） */
  hasCff: boolean = false;
  /** post 表是否有自定义字形名可用 */
  hasGlyphNames: boolean = false;
  /** 最终选中的 cmap 子表 */
  cmapPlatformID: number = -1;
  cmapEncodingID: number = -1;
  cmapFormat: number = -1;
  cmapEntryCount: number = 0;
  /** 非致命的异常情况（不影响主流程，但要让人看见） */
  warnings: string[] = [];

  addWarning(msg: string): void {
    if (this.warnings.length < 16) {
      this.warnings.push(msg);
    }
  }
}

/** 大端二进制读取器（对应 QueryTTF.BufferReader，但每次读取都做边界检查） */
export class TtfByteReader {
  private data: Uint8Array;
  private view: DataView;
  private pos: number = 0;

  constructor(data: Uint8Array) {
    this.data = data;
    // Uint8Array 可能是某个大 ArrayBuffer 的视图，必须带上 byteOffset，否则 DataView 会从 0 开始
    this.view = new DataView(data.buffer as ArrayBuffer, data.byteOffset, data.byteLength);
  }

  getPosition(): number {
    return this.pos;
  }

  position(p: number): void {
    this.pos = p;
  }

  size(): number {
    return this.data.length;
  }

  remaining(): number {
    return this.data.length - this.pos;
  }

  skip(n: number): void {
    this.ensure(n);
    this.pos += n;
  }

  /** 边界检查；失败时抛出的消息带偏移与原因，便于定位坏字体 */
  ensure(n: number): void {
    if (this.pos < 0 || this.pos + n > this.data.length) {
      throw new Error('TTF_EOF: 需要 ' + n + ' 字节 @' + this.pos + '，表长 ' + this.data.length);
    }
  }

  readUint8(): number {
    this.ensure(1);
    const v: number = this.view.getUint8(this.pos);
    this.pos += 1;
    return v;
  }

  readInt8(): number {
    this.ensure(1);
    const v: number = this.view.getInt8(this.pos);
    this.pos += 1;
    return v;
  }

  readUint16(): number {
    this.ensure(2);
    const v: number = this.view.getUint16(this.pos, false);
    this.pos += 2;
    return v;
  }

  readInt16(): number {
    this.ensure(2);
    const v: number = this.view.getInt16(this.pos, false);
    this.pos += 2;
    return v;
  }

  readUint32(): number {
    this.ensure(4);
    const v: number = this.view.getUint32(this.pos, false);
    this.pos += 4;
    return v;
  }

  readInt32(): number {
    this.ensure(4);
    const v: number = this.view.getInt32(this.pos, false);
    this.pos += 4;
    return v;
  }

  readUint8Array(n: number): number[] {
    const out: number[] = new Array<number>(n <= 0 ? 0 : n);
    for (let i = 0; i < n; i++) {
      out[i] = this.readUint8();
    }
    return out;
  }

  readUint16Array(n: number): number[] {
    const out: number[] = new Array<number>(n <= 0 ? 0 : n);
    for (let i = 0; i < n; i++) {
      out[i] = this.readUint16();
    }
    return out;
  }

  readInt16Array(n: number): number[] {
    const out: number[] = new Array<number>(n <= 0 ? 0 : n);
    for (let i = 0; i < n; i++) {
      out[i] = this.readInt16();
    }
    return out;
  }

  /** 4 字节标签（ASCII），对应 QueryTTF 的 new String(..., US_ASCII) */
  readTag(): string {
    let s: string = '';
    for (let i = 0; i < 4; i++) {
      s += String.fromCharCode(this.readUint8());
    }
    return s;
  }

  readAscii(n: number): string {
    let s: string = '';
    for (let i = 0; i < n; i++) {
      s += String.fromCharCode(this.readUint8());
    }
    return s;
  }
}

/* ═══════════════════════════ 字形轮廓 ═══════════════════════════ */

/** 简单字形的轮廓数据（对应 QueryTTF.GlyphTableBySimple） */
class TtfGlyphSimple {
  /** 每条轮廓的最后一个点索引 */
  endPtsOfContours: number[] = [];
  instructionLength: number = 0;
  /** 点标志位 */
  flags: number[] = [];
  /** X 相邻点**相对**增量（QueryTTF 也没还原成绝对坐标） */
  xDeltas: number[] = [];
  yDeltas: number[] = [];
}

/** 复合字形的一个组件（对应 QueryTTF.GlyphTableComponent） */
class TtfGlyphComponent {
  flags: number = 0;
  glyphIndex: number = 0;
  argument1: number = 0;
  argument2: number = 0;
  xScale: number = 0;
  scale01: number = 0;
  scale10: number = 0;
  yScale: number = 0;
}

/** 一个字形（对应 QueryTTF.GlyfLayout） */
class TtfGlyph {
  numberOfContours: number = 0;
  xMin: number = 0;
  yMin: number = 0;
  xMax: number = 0;
  yMax: number = 0;
  simple: TtfGlyphSimple | null = null;
  components: TtfGlyphComponent[] = [];
}

/* ═══════════════════════════ 解析选项 / 结果 ═══════════════════════════ */

/** 解析选项 */
export class TtfParseOptions {
  /** cmap 最多收多少条 unicode 映射（防坏字体声明 format 12 的超大区间把内存打爆） */
  maxUnicodeEntries: number = DEFAULT_MAX_UNICODE_ENTRIES;
  /** 签名索引最多多少条（参考字体全量索引时的上限） */
  maxIndexEntries: number = DEFAULT_MAX_INDEX_ENTRIES;
  /** 是否解析 name 表（字体族名，日志/诊断用） */
  parseFontNames: boolean = true;
  /** 是否解析 post 表自定义字形名（CFF 字体的兜底签名） */
  parseGlyphNames: boolean = true;
}

/** parse() 的结果：不抛异常给调用方 */
export class TtfParseResult {
  ok: boolean = false;
  decoder: TtfDecoder | null = null;
  error: string = '';

  static failure(error: string): TtfParseResult {
    const r = new TtfParseResult();
    r.ok = false;
    r.decoder = null;
    r.error = error;
    return r;
  }

  static success(decoder: TtfDecoder): TtfParseResult {
    const r = new TtfParseResult();
    r.ok = true;
    r.decoder = decoder;
    r.error = '';
    return r;
  }
}

/* ═══════════════════════════ TtfDecoder ═══════════════════════════ */

/**
 * TTF/OTF 解析器，对应 QueryTTF。
 * 构造即完成 table directory / head / maxp / cmap / loca / post / name 的解析；
 * glyf 轮廓按需（惰性）解析并缓存。
 */
export class TtfDecoder {
  private data: Uint8Array = new Uint8Array(0);
  private tables: Map<string, TtfTableRecord> = new Map<string, TtfTableRecord>();
  private options: TtfParseOptions = new TtfParseOptions();
  /** unicode → glyphId（对应 QueryTTF.unicodeToGlyphId） */
  private unicodeToGid: Map<number, number> = new Map<number, number>();
  /** glyphId → unicode（首个命中的 unicode，用于反查） */
  private gidToUnicode: Map<number, number> = new Map<number, number>();
  /** unicode → 字形签名（惰性填充，对应 QueryTTF.unicodeToGlyph） */
  private unicodeToSignature: Map<number, string> = new Map<number, string>();
  /** glyphId → 签名缓存（含 null 结果，用空串表示「无签名」） */
  private signatureCache: Map<number, string> = new Map<number, string>();
  /** 签名 → unicode 全量索引（惰性构建，对应 QueryTTF.glyphToUnicode 的反向） */
  private signatureIndex: Map<string, number> | null = null;
  /** loca 表：字形 i 的数据在 glyf 表内的偏移 */
  private loca: number[] = [];
  /** 表内绝对基址（TTC 时指向子字体目录） */
  private tableBase: number = 0;
  private info: TtfFontInfo = new TtfFontInfo();

  /**
   * 安全入口：解析失败不抛异常（书源解析流程不该被坏字体带崩）。
   */
  static parse(data: Uint8Array, options: TtfParseOptions | null = null): TtfParseResult {
    try {
      const decoder = new TtfDecoder(data, options);
      return TtfParseResult.success(decoder);
    } catch (e) {
      const err = e as Error;
      return TtfParseResult.failure(err.message);
    }
  }

  /** 严格入口：失败抛 Error（单测 / 诊断用） */
  static parseOrThrow(data: Uint8Array, options: TtfParseOptions | null = null): TtfDecoder {
    return new TtfDecoder(data, options);
  }

  /**
   * 从 `data:font/ttf;base64,...` 或纯 base64 解出字体。
   * 站点字体经常内联在 CSS 的 @font-face 里，没有独立 URL。
   */
  static fromBase64(base64: string, options: TtfParseOptions | null = null): TtfParseResult {
    const bytes = TtfDecoder.base64ToBytes(base64);
    if (bytes === null) {
      return TtfParseResult.failure('BASE64: 不是合法的 base64（长度为 0 或含非法字符）');
    }
    return TtfDecoder.parse(bytes, options);
  }

  /**
   * 从 CSS 文本里抽出所有 @font-face 的字体 URL（url(...) 里的内容，可能是 data: 内联）。
   * 只用字符串扫描，不引 CSS 解析器（rule/html 那层不归本文件管）。
   */
  static extractFontFaceUrls(css: string): string[] {
    const out: string[] = [];
    if (css === null || css === undefined || css.length === 0) {
      return out;
    }
    let from: number = 0;
    while (from < css.length) {
      const idx: number = css.indexOf('url(', from);
      if (idx < 0) {
        break;
      }
      let p: number = idx + 4;
      while (p < css.length && (css.charAt(p) === ' ' || css.charAt(p) === '\t'
        || css.charAt(p) === '\'' || css.charAt(p) === '"')) {
        p++;
      }
      let end: number = p;
      while (end < css.length) {
        const c: string = css.charAt(end);
        if (c === ')' || c === '\'' || c === '"' || c === ' ' || c === '\t' || c === '\n' || c === '\r') {
          break;
        }
        end++;
      }
      if (end > p) {
        out.push(css.substring(p, end));
      }
      from = end + 1;
    }
    return out;
  }

  /**
   * base64 → 字节。容忍空白/换行、URL-safe 变体（`-_`）与缺省 padding。
   * 返回 null 表示输入不是 base64。
   */
  static base64ToBytes(base64: string): Uint8Array | null {
    if (base64 === null || base64 === undefined) {
      return null;
    }
    let src: string = base64;
    const comma: number = src.indexOf('base64,');
    if (comma >= 0) {
      src = src.substring(comma + 7);
    }
    const clean: string[] = [];
    for (let i = 0; i < src.length; i++) {
      const c: string = src.charAt(i);
      if (c === ' ' || c === '\n' || c === '\r' || c === '\t' || c === '"' || c === '\'') {
        continue;
      }
      if (c === '=') {
        break;
      }
      clean.push(c === '-' ? '+' : (c === '_' ? '/' : c));
    }
    if (clean.length === 0) {
      return null;
    }
    const digits: number[] = [];
    for (let i = 0; i < clean.length; i++) {
      const v: number = TtfDecoder.base64Value(clean[i]);
      if (v < 0) {
        return null;
      }
      digits.push(v);
    }
    const outLen: number = Math.floor(digits.length * 6 / 8);
    const out = new Uint8Array(outLen);
    let acc: number = 0;
    let bits: number = 0;
    let o: number = 0;
    for (let i = 0; i < digits.length; i++) {
      acc = (acc << 6) | digits[i];
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        if (o < outLen) {
          out[o] = (acc >> bits) & 0xFF;
          o++;
        }
      }
    }
    return out;
  }

  private static base64Value(c: string): number {
    const code: number = c.charCodeAt(0);
    if (code >= 65 && code <= 90) {
      return code - 65;          // A-Z
    }
    if (code >= 97 && code <= 122) {
      return code - 97 + 26;     // a-z
    }
    if (code >= 48 && code <= 57) {
      return code - 48 + 52;     // 0-9
    }
    if (c === '+') {
      return 62;
    }
    if (c === '/') {
      return 63;
    }
    return -1;
  }

  /** 单字符的 code point 汉字占比（判断「解码是否真的生效」用） */
  static cjkRatio(text: string): number {
    const total: number = StringUtils.codePointLength(text);
    if (total === 0) {
      return 0;
    }
    return StringUtils.chineseCount(text) / total;
  }

  constructor(data: Uint8Array, options: TtfParseOptions | null = null) {
    if (data === null || data === undefined || data.length < 12) {
      throw new Error('TTF_HEADER: 数据长度 ' + (data === null || data === undefined ? 0 : data.length) + ' 字节，不足以构成字体头');
    }
    this.data = data;
    this.options = options === null ? new TtfParseOptions() : options;
    const reader = new TtfByteReader(data);
    const tag4: number = reader.readUint32();
    if (tag4 === 0x774F4646) {         // 'wOFF'
      throw new Error('TTF_WOFF: WOFF 是 zlib 压缩容器，需先解压成 TTF/OTF（本实现不内建 inflate）');
    }
    if (tag4 === 0x774F4632) {         // 'wOF2'
      throw new Error('TTF_WOFF2: WOFF2 是 brotli 压缩容器，需先解压成 TTF/OTF（本实现不内建解压）');
    }
    if (tag4 === SFNT_VERSION_COLLECTION) {
      // TTC：head 之后是 version + numFonts + 各子字体目录偏移，取第 0 个
      reader.position(8);
      const numFonts: number = reader.readUint32();
      if (numFonts <= 0) {
        throw new Error('TTF_TTC: 字体集合里没有子字体');
      }
      this.tableBase = reader.readUint32();
      reader.position(this.tableBase);
      this.info.sfntVersion = reader.readUint32();
      this.info.addWarning('TTC 字体集合：只解析第 0 个子字体');
    } else {
      this.tableBase = 0;
      this.info.sfntVersion = tag4;
    }
    if (this.info.sfntVersion !== SFNT_VERSION_TRUETYPE
      && this.info.sfntVersion !== SFNT_VERSION_APPLE_TRUE
      && this.info.sfntVersion !== SFNT_VERSION_CFF) {
      throw new Error('TTF_SFNT: 未知的 sfntVersion 0x' + this.info.sfntVersion.toString(16));
    }
    // 表目录（对应 QueryTTF 构造函数里的 directorys 填充）
    reader.position(this.tableBase + 4);
    const numTables: number = reader.readUint16();
    this.info.numTables = numTables;
    reader.skip(6);                    // searchRange / entrySelector / rangeShift：解析不需要
    for (let i = 0; i < numTables; i++) {
      const rec = new TtfTableRecord();
      rec.tag = reader.readTag();
      rec.checkSum = reader.readUint32();
      rec.offset = reader.readUint32();
      rec.length = reader.readUint32();
      if (rec.offset + rec.length > data.length) {
        this.info.addWarning('表 ' + rec.tag + ' 声明范围超出文件（offset=' + rec.offset
          + ' len=' + rec.length + ' fileLen=' + data.length + '），按实际长度截断');
        rec.length = Math.max(0, data.length - rec.offset);
      }
      this.tables.set(rec.tag, rec);
    }
    this.info.hasGlyf = this.tables.has(TTF_TABLE_GLYF);
    this.info.hasLoca = this.tables.has(TTF_TABLE_LOCA);
    this.info.hasCff = this.tables.has(TTF_TABLE_CFF) || this.tables.has(TTF_TABLE_CFF2);
    if (this.options.parseFontNames) {
      this.readNameTable(reader);
    }
    this.readHeadTable(reader);
    this.readMaxpTable(reader);
    this.readCmapTable(reader);
    if (this.info.hasGlyf && this.info.hasLoca) {
      this.readLocaTable(reader);
    }
    if (this.options.parseGlyphNames) {
      this.readPostNames(reader);
    }
    if (!this.info.hasGlyf) {
      this.info.addWarning(this.info.hasCff
        ? 'OTF：CFF 轮廓需要 charstring 解释器（QueryTTF 也未实现），只能用 post 自定义字形名做弱签名'
        : '没有 glyf 表：无法取得轮廓签名');
    }
  }

  /* ─────────────── 元信息访问器 ─────────────── */

  fontInfo(): TtfFontInfo {
    return this.info;
  }

  tableList(): TtfTableRecord[] {
    const out: TtfTableRecord[] = [];
    this.tables.forEach((rec: TtfTableRecord) => {
      out.push(rec);
    });
    out.sort((a: TtfTableRecord, b: TtfTableRecord): number => StringUtils.compareByCodePoint(a.tag, b.tag));
    return out;
  }

  hasTable(tag: string): boolean {
    return this.tables.has(tag);
  }

  /** 是否有可比较的轮廓数据（glyf+loca 或自定义字形名） */
  canCompareGlyphs(): boolean {
    return (this.info.hasGlyf && this.loca.length > 0) || this.info.hasGlyphNames;
  }

  unicodeEntryCount(): number {
    return this.unicodeToGid.size;
  }

  /** unicode → glyphId；找不到返回 0（对应 QueryTTF.getGlyfIdByUnicode 的默认值） */
  glyphIdByUnicode(unicode: number): number {
    const gid: number | undefined = this.unicodeToGid.get(unicode);
    return gid === undefined ? 0 : gid;
  }

  /** glyphId → 首个映射到它的 unicode；找不到返回 0 */
  unicodeByGlyphId(gid: number): number {
    const u: number | undefined = this.gidToUnicode.get(gid);
    return u === undefined ? 0 : u;
  }

  /** 该码点是否在 cmap 里（有真实字形） */
  hasUnicode(unicode: number): boolean {
    return this.unicodeToGid.has(unicode);
  }

  /**
   * 码点 → 字形签名。乱码字体与参考字体之间**唯一可比较**的东西就是它。
   * 取不到（空字形 / 无 glyf 且无字形名）返回 null。
   */
  signatureByUnicode(unicode: number): string | null {
    const cached: string | undefined = this.unicodeToSignature.get(unicode);
    if (cached !== undefined) {
      return cached.length === 0 ? null : cached;
    }
    const gid: number | undefined = this.unicodeToGid.get(unicode);
    if (gid === undefined) {
      return null;
    }
    const sig: string | null = this.signatureByGlyphId(gid);
    // 用空串当「查过但没有」的哨兵，避免坏码点被反复解析
    this.unicodeToSignature.set(unicode, sig === null ? '' : sig);
    return sig;
  }

  /* ─────────────── name / head / maxp ─────────────── */

  private readNameTable(reader: TtfByteReader): void {
    const rec: TtfTableRecord | undefined = this.tables.get(TTF_TABLE_NAME);
    if (rec === undefined) {
      return;
    }
    try {
      reader.position(rec.offset);
      reader.skip(2);                    // format 0/1，与取值无关
      const count: number = reader.readUint16();
      const stringOffset: number = reader.readUint16();
      const best: Map<number, string> = new Map<number, string>();
      const bestScore: Map<number, number> = new Map<number, number>();
      for (let i = 0; i < count; i++) {
        const platformID: number = reader.readUint16();
        reader.skip(2);                  // encodingID：选名时只用平台+语言
        const languageID: number = reader.readUint16();
        const nameID: number = reader.readUint16();
        const length: number = reader.readUint16();
        const offset: number = reader.readUint16();
        if (nameID !== 1 && nameID !== 2 && nameID !== 4 && nameID !== 5 && nameID !== 6) {
          continue;
        }
        // 平台优先级：3(Windows)+英文 > 0(Unicode) > 1(Mac)
        let score: number = 0;
        if (platformID === 3) {
          score = (languageID === 0x409) ? 30 : 20;
        } else if (platformID === 0) {
          score = 15;
        } else if (platformID === 1) {
          score = (languageID === 0) ? 10 : 5;
        } else {
          score = 1;
        }
        const prev: number | undefined = bestScore.get(nameID);
        if (prev !== undefined && prev >= score) {
          continue;
        }
        const start: number = rec.offset + stringOffset + offset;
        if (start + length > this.data.length) {
          continue;
        }
        const text: string = (platformID === 1)
          ? this.readLatin1(start, length)
          : this.readUtf16Be(start, length);
        if (text.length > 0) {
          best.set(nameID, text);
          bestScore.set(nameID, score);
        }
      }
      this.info.familyName = best.get(1) === undefined ? '' : (best.get(1) as string);
      this.info.subfamilyName = best.get(2) === undefined ? '' : (best.get(2) as string);
      this.info.fullName = best.get(4) === undefined ? '' : (best.get(4) as string);
      this.info.postScriptName = best.get(6) === undefined ? '' : (best.get(6) as string);
      this.info.revision = best.get(5) === undefined ? '' : (best.get(5) as string);
    } catch (e) {
      const err = e as Error;
      this.info.addWarning('name 表解析失败：' + err.message);
    }
  }

  private readUtf16Be(start: number, length: number): string {
    let s: string = '';
    for (let i = 0; i + 1 < length; i += 2) {
      const code: number = (this.data[start + i] << 8) | this.data[start + i + 1];
      s += String.fromCharCode(code);
    }
    return s;
  }

  private readLatin1(start: number, length: number): string {
    let s: string = '';
    for (let i = 0; i < length; i++) {
      s += String.fromCharCode(this.data[start + i]);
    }
    return s;
  }

  private readHeadTable(reader: TtfByteReader): void {
    const rec: TtfTableRecord | undefined = this.tables.get(TTF_TABLE_HEAD);
    if (rec === undefined) {
      throw new Error('TTF_HEAD: 缺 head 表');
    }
    reader.position(rec.offset);
    reader.skip(4);                        // majorVersion / minorVersion
    reader.skip(4);                        // fontRevision
    reader.skip(4);                        // checkSumAdjustment
    const magic: number = reader.readUint32();
    if (magic !== 0x5F0F3CF5) {
      this.info.addWarning('head.magicNumber 异常（0x' + magic.toString(16) + '）');
    }
    reader.skip(2);                        // flags
    this.info.unitsPerEm = reader.readUint16();
    reader.skip(16);                       // created / modified（8+8 字节）
    reader.skip(8);                        // xMin yMin xMax yMax
    reader.skip(2);                        // macStyle
    reader.skip(2);                        // lowestRecPPEM
    reader.skip(2);                        // fontDirectionHint
    this.info.indexToLocFormat = reader.readInt16();
    if (this.info.indexToLocFormat !== 0 && this.info.indexToLocFormat !== 1) {
      this.info.addWarning('head.indexToLocFormat=' + this.info.indexToLocFormat + '（应 0/1），按 1 处理');
      this.info.indexToLocFormat = 1;
    }
  }

  private readMaxpTable(reader: TtfByteReader): void {
    const rec: TtfTableRecord | undefined = this.tables.get(TTF_TABLE_MAXP);
    if (rec === undefined) {
      throw new Error('TTF_MAXP: 缺 maxp 表');
    }
    reader.position(rec.offset);
    const version: number = reader.readUint32();
    this.info.numGlyphs = reader.readUint16();
    // version 0.5（0x00005000，CFF 字体）只有 numGlyphs，后面 13 个字段不存在
    if (version === 0x00010000 && rec.length >= 32) {
      try {
        reader.skip(2);                    // maxPoints
        this.info.maxContours = reader.readUint16();
        reader.skip(18);                   // maxCompositePoints … maxSizeOfInstructions（9 个 uint16）
        reader.skip(2);                    // maxComponentElements
        this.info.maxComponentDepth = reader.readUint16();
      } catch (e) {
        const err = e as Error;
        this.info.addWarning('maxp 表扩展字段解析失败：' + err.message);
      }
    }
  }

  private readCmapTable(reader: TtfByteReader): void {
    const rec: TtfTableRecord | undefined = this.tables.get(TTF_TABLE_CMAP);
    if (rec === undefined) {
      throw new Error('TTF_CMAP: 缺 cmap 表（拿不到 unicode→glyphId，字体反爬无从下手）');
    }
    reader.position(rec.offset);
    reader.skip(2);                        // version
    const numTables: number = reader.readUint16();
    const platforms: number[] = [];
    const encodings: number[] = [];
    const offsets: number[] = [];
    for (let i = 0; i < numTables; i++) {
      platforms.push(reader.readUint16());
      encodings.push(reader.readUint16());
      offsets.push(reader.readUint32());
    }
    // 按优先级排序（QueryTTF 里那个从未使用的 pps 数组就是这张优先级表）
    const order: number[] = [];
    for (let i = 0; i < numTables; i++) {
      order.push(i);
    }
    order.sort((a: number, b: number): number => {
      const pa: number = TtfDecoder.cmapPriority(platforms[a], encodings[a]);
      const pb: number = TtfDecoder.cmapPriority(platforms[b], encodings[b]);
      if (pa !== pb) {
        return pb - pa;
      }
      return a - b;
    });
    let chosen: number = -1;
    for (let k = 0; k < order.length; k++) {
      const idx: number = order[k];
      const sub: Map<number, number> | null = this.readCmapSubtable(reader, rec.offset + offsets[idx]);
      if (sub === null || sub.size === 0) {
        continue;
      }
      let added: number = 0;
      const before: number = this.unicodeToGid.size;
      sub.forEach((gid: number, unicode: number) => {
        if (this.unicodeToGid.has(unicode)) {
          return;                          // 高优先级已给出映射，低优先级不覆盖
        }
        if (this.unicodeToGid.size >= this.options.maxUnicodeEntries) {
          return;
        }
        this.unicodeToGid.set(unicode, gid);
        if (!this.gidToUnicode.has(gid)) {
          this.gidToUnicode.set(gid, unicode);
        }
        added++;
      });
      if (chosen < 0 && added > 0) {
        chosen = idx;
        this.info.cmapPlatformID = platforms[idx];
        this.info.cmapEncodingID = encodings[idx];
      }
      if (before + added >= this.options.maxUnicodeEntries) {
        this.info.addWarning('cmap 映射条数达到上限 ' + this.options.maxUnicodeEntries + '，其余码点未收录');
        break;
      }
    }
    if (this.unicodeToGid.size === 0) {
      throw new Error('TTF_CMAP: 没有可用的 unicode 子表（format 0/4/6/12/13 全未命中）');
    }
    this.info.cmapEntryCount = this.unicodeToGid.size;
    if (chosen < 0) {
      chosen = 0;
    }
    this.info.cmapFormat = this.readCmapFormatNumber(reader, rec.offset + offsets[chosen]);
  }

  /** 对应 QueryTTF 的 pps = {{3,10},{0,4},{3,1},{1,0},{0,3},{0,1}}，数值越大越优先 */
  private static cmapPriority(platformID: number, encodingID: number): number {
    if (platformID === 3 && encodingID === 10) {
      return 60;                          // Windows UCS-4（format 12，最全）
    }
    if (platformID === 0 && encodingID === 4) {
      return 50;                          // Unicode 2.0+ full repertoire
    }
    if (platformID === 3 && encodingID === 1) {
      return 40;                          // Windows BMP（format 4，最常见）
    }
    if (platformID === 1 && encodingID === 0) {
      return 30;                          // Mac Roman
    }
    if (platformID === 0 && encodingID === 3) {
      return 20;                          // Unicode BMP
    }
    if (platformID === 0 && encodingID === 1) {
      return 10;                          // Unicode 1.1
    }
    return 0;                             // (3,0) Symbol 等：最低优先级，只补空缺
  }

  private readCmapFormatNumber(reader: TtfByteReader, subtableOffset: number): number {
    try {
      reader.position(subtableOffset);
      return reader.readUint16();
    } catch (e) {
      return -1;
    }
  }

  /**
   * 解析一个 cmap 子表，返回 unicode→glyphId。
   * 未支持的 format 返回 null（含 format 2/8/10/14，站点字体基本不出现）。
   */
  private readCmapSubtable(reader: TtfByteReader, subtableOffset: number): Map<number, number> | null {
    const out: Map<number, number> = new Map<number, number>();
    try {
      reader.position(subtableOffset);
      const format: number = reader.readUint16();
      if (format === 0) {
        // format 0：256 个 byte 的 glyphIdArray（Mac Roman 老表）
        const length: number = reader.readUint16();
        reader.skip(2);                   // language
        const count: number = Math.max(0, Math.min(256, length - 6));
        const cells: number[] = reader.readUint8Array(count);
        for (let unicode = 0; unicode < cells.length; unicode++) {
          if (cells[unicode] === 0) {
            continue;                     // glyphId 0 = .notdef，QueryTTF 也跳过
          }
          out.set(unicode, cells[unicode]);
        }
        return out;
      }
      if (format === 4) {
        // format 4：BMP 分段映射
        const length: number = reader.readUint16();
        reader.skip(2);                   // language
        const segCountX2: number = reader.readUint16();
        const segCount: number = Math.floor(segCountX2 / 2);
        reader.skip(6);                   // searchRange / entrySelector / rangeShift
        const endCodes: number[] = reader.readUint16Array(segCount);
        reader.skip(2);                   // reservedPad
        const startCodes: number[] = reader.readUint16Array(segCount);
        const idDeltas: number[] = reader.readInt16Array(segCount);
        const idRangeOffsets: number[] = reader.readUint16Array(segCount);
        // idRangeOffsets 之后紧跟的就是 glyphIdArray，长度由子表总长反推
        const glyphIdCount: number = Math.max(0, Math.floor((length - 16 - segCount * 8) / 2));
        const glyphIds: number[] = reader.readUint16Array(glyphIdCount);
        for (let seg = 0; seg < segCount; seg++) {
          const start: number = startCodes[seg];
          const end: number = endCodes[seg];
          const delta: number = idDeltas[seg];
          const rangeOffset: number = idRangeOffsets[seg];
          if (start > end) {
            continue;
          }
          for (let unicode = start; unicode <= end; unicode++) {
            let glyphId: number = 0;
            if (rangeOffset === 0) {
              glyphId = (unicode + delta) & 0xFFFF;
            } else {
              // 规范：从 idRangeOffsets[seg] 本身起算的字节偏移，换算成 glyphIdArray 下标
              const gIndex: number = Math.floor(rangeOffset / 2) + (unicode - start) + seg - segCount;
              if (gIndex < 0 || gIndex >= glyphIds.length) {
                continue;
              }
              // 规范原文：idDelta 不参与 glyphIdArray 路径（QueryTTF 加了，只有 delta==0 时等价）
              glyphId = glyphIds[gIndex] & 0xFFFF;
            }
            if (glyphId === 0) {
              continue;
            }
            out.set(unicode, glyphId);
          }
        }
        return out;
      }
      if (format === 6) {
        // format 6：连续区间的 trimmed table
        reader.skip(2);                   // length
        reader.skip(2);                   // language
        const firstCode: number = reader.readUint16();
        const entryCount: number = reader.readUint16();
        const ids: number[] = reader.readUint16Array(entryCount);
        for (let i = 0; i < ids.length; i++) {
          if (ids[i] === 0) {
            continue;
          }
          out.set(firstCode + i, ids[i]);
        }
        return out;
      }
      if (format === 12 || format === 13) {
        // format 12：分段连续映射（CJK 大字体的主用表）；format 13：多对一映射
        reader.skip(2);                   // reserved
        reader.skip(4);                   // length (uint32)
        reader.skip(4);                   // language (uint32)
        const numGroups: number = reader.readUint32();
        if (numGroups > 0x100000) {
          this.info.addWarning('cmap format ' + format + ' 声明 ' + numGroups + ' 个组，超出合理范围，忽略');
          return null;
        }
        for (let g = 0; g < numGroups; g++) {
          const startChar: number = reader.readUint32();
          const endChar: number = reader.readUint32();
          const startGlyph: number = reader.readUint32();
          if (startChar > endChar || endChar > 0x10FFFF) {
            continue;
          }
          for (let unicode = startChar; unicode <= endChar; unicode++) {
            if (out.size >= this.options.maxUnicodeEntries) {
              this.info.addWarning('cmap format ' + format + ' 映射条数达上限，剩余组跳过');
              return out;
            }
            const glyphId: number = format === 12 ? (startGlyph + (unicode - startChar)) : startGlyph;
            if (glyphId === 0) {
              continue;
            }
            out.set(unicode, glyphId & 0xFFFF);
          }
        }
        return out;
      }
      return null;
    } catch (e) {
      const err = e as Error;
      this.info.addWarning('cmap 子表 @' + subtableOffset + ' 解析失败：' + err.message);
      return out.size > 0 ? out : null;
    }
  }

  private readLocaTable(reader: TtfByteReader): void {
    const rec: TtfTableRecord | undefined = this.tables.get(TTF_TABLE_LOCA);
    if (rec === undefined) {
      return;
    }
    const needed: number = this.info.numGlyphs + 1;
    const shortFormat: boolean = this.info.indexToLocFormat === 0;
    const unit: number = shortFormat ? 2 : 4;
    const available: number = Math.floor(rec.length / unit);
    const count: number = Math.min(needed, available);
    if (count < needed) {
      this.info.addWarning('loca 表只够 ' + count + ' 项（需要 ' + needed + '），末尾字形按空处理');
    }
    reader.position(rec.offset);
    this.loca = [];
    for (let i = 0; i < count; i++) {
      // short 格式存的是「实际偏移 / 2」，读出来要翻倍（QueryTTF 同样处理）
      this.loca.push(shortFormat ? reader.readUint16() * 2 : reader.readUint32());
    }
  }

  private readPostNames(reader: TtfByteReader): void {
    const rec: TtfTableRecord | undefined = this.tables.get(TTF_TABLE_HEAD_POST);
    if (rec === undefined) {
      return;
    }
    try {
      reader.position(rec.offset);
      const version: number = reader.readUint32();
      if (version !== POST_VERSION_2) {
        return;                          // 只有 2.0 带自定义字形名
      }
      const numGlyphs: number = reader.readUint16();
      const indices: number[] = reader.readUint16Array(numGlyphs);
      const poolEnd: number = rec.offset + rec.length;
      const custom: string[] = [];
      while (reader.getPosition() < poolEnd) {
        const len: number = reader.readUint8();
        if (len === 0) {
          custom.push('');
          continue;
        }
        if (reader.getPosition() + len > poolEnd) {
          break;
        }
        custom.push(reader.readAscii(len));
      }
      const names: Map<number, string> = new Map<number, string>();
      for (let gid = 0; gid < indices.length; gid++) {
        const idx: number = indices[gid];
        if (idx < POST_STANDARD_NAME_COUNT) {
          continue;                      // 标准 Macintosh 名，对反查没意义
        }
        const ci: number = idx - POST_STANDARD_NAME_COUNT;
        if (ci >= 0 && ci < custom.length && custom[ci].length > 0) {
          names.set(gid, custom[ci]);
        }
      }
      this.glyphNames = names;
      this.info.hasGlyphNames = names.size > 0;
    } catch (e) {
      const err = e as Error;
      this.info.addWarning('post 表解析失败：' + err.message);
    }
  }

  /** post 表自定义字形名（gid → name）；没有则空 Map */
  private glyphNames: Map<number, string> = new Map<number, string>();

  glyphNameByGlyphId(gid: number): string {
    const name: string | undefined = this.glyphNames.get(gid);
    return name === undefined ? '' : name;
  }

  /* ─────────────── glyf 惰性解析 ─────────────── */

  /** 解析指定 glyphId 的字形；不存在（loca 相邻相等 / 空字形）返回 null */
  private parseGlyph(gid: number): TtfGlyph | null {
    if (!this.info.hasGlyf || this.loca.length === 0) {
      return null;
    }
    if (gid < 0 || gid + 1 >= this.loca.length) {
      return null;
    }
    const glyfRec: TtfTableRecord | undefined = this.tables.get(TTF_TABLE_GLYF);
    if (glyfRec === undefined) {
      return null;
    }
    const start: number = this.loca[gid];
    const end: number = this.loca[gid + 1];
    // loca 相同 = 该字形没有轮廓数据（空格等）；QueryTTF 也是直接 continue
    if (end <= start) {
      return null;
    }
    const reader = new TtfByteReader(this.data);
    const absOffset: number = glyfRec.offset + start;
    const absEnd: number = Math.min(glyfRec.offset + end, this.data.length);
    if (absOffset >= absEnd) {
      return null;
    }
    reader.position(absOffset);
    const glyph = new TtfGlyph();
    glyph.numberOfContours = reader.readInt16();
    // 轮廓数超过 maxp.maxContours 说明不是非复合字形（QueryTTF 同样判定为无效）
    if (glyph.numberOfContours > 0 && this.info.maxContours > 0
      && glyph.numberOfContours > this.info.maxContours) {
      return null;
    }
    glyph.xMin = reader.readInt16();
    glyph.yMin = reader.readInt16();
    glyph.xMax = reader.readInt16();
    glyph.yMax = reader.readInt16();
    if (glyph.numberOfContours === 0) {
      return null;                       // 空字形：QueryTTF 也是 continue（不产生签名）
    }
    if (glyph.numberOfContours > 0) {
      const simple = new TtfGlyphSimple();
      simple.endPtsOfContours = reader.readUint16Array(glyph.numberOfContours);
      simple.instructionLength = reader.readUint16();
      if (simple.instructionLength > 0) {
        reader.skip(simple.instructionLength);
      }
      const last: number = simple.endPtsOfContours.length > 0
        ? simple.endPtsOfContours[simple.endPtsOfContours.length - 1] : 0;
      const pointCount: number = last + 1;
      simple.flags = new Array<number>(pointCount);
      // 标志位带 0x08（REPEAT）时后面的字节是重复次数
      let n: number = 0;
      while (n < pointCount) {
        const flag: number = reader.readUint8();
        simple.flags[n] = flag;
        n++;
        if ((flag & 0x08) === 0x08) {
          const repeat: number = reader.readUint8();
          for (let m = 0; m < repeat && n < pointCount; m++) {
            simple.flags[n] = flag;
            n++;
          }
        }
      }
      simple.xDeltas = new Array<number>(pointCount);
      for (let i = 0; i < pointCount; i++) {
        const mask: number = simple.flags[i] & 0x12;
        if (mask === 0x02) {
          simple.xDeltas[i] = -1 * reader.readUint8();      // X_SHORT_VECTOR，正负号在 bit4=0
        } else if (mask === 0x12) {
          simple.xDeltas[i] = reader.readUint8();           // X_SHORT_VECTOR | POSITIVE
        } else if (mask === 0x10) {
          simple.xDeltas[i] = 0;                            // X_SAME：与上一点相同
        } else {
          simple.xDeltas[i] = reader.readInt16();           // 有符号 16 位增量
        }
      }
      simple.yDeltas = new Array<number>(pointCount);
      for (let i = 0; i < pointCount; i++) {
        const mask: number = simple.flags[i] & 0x24;
        if (mask === 0x04) {
          simple.yDeltas[i] = -1 * reader.readUint8();
        } else if (mask === 0x24) {
          simple.yDeltas[i] = reader.readUint8();
        } else if (mask === 0x20) {
          simple.yDeltas[i] = 0;
        } else {
          simple.yDeltas[i] = reader.readInt16();
        }
      }
      glyph.simple = simple;
      return glyph;
    }
    // 复合字形：一串组件，MORE_COMPONENTS(0x20) 置位表示后面还有
    const components: TtfGlyphComponent[] = [];
    let guard: number = 0;
    while (true) {
      guard++;
      if (guard > 64 || reader.getPosition() >= absEnd) {
        this.info.addWarning('复合字形 ' + gid + ' 组件循环异常，提前结束');
        break;
      }
      const comp = new TtfGlyphComponent();
      comp.flags = reader.readUint16();
      comp.glyphIndex = reader.readUint16();
      // flags & 0b11 同时编码了「字宽」（bit0）与「是偏移还是点号」（bit1），
      // 四种组合读的字节数刚好对应规范要求
      const argMode: number = comp.flags & 0x03;
      if (argMode === 0x00) {
        comp.argument1 = reader.readUint8();
        comp.argument2 = reader.readUint8();
      } else if (argMode === 0x01) {
        comp.argument1 = reader.readUint16();
        comp.argument2 = reader.readUint16();
      } else if (argMode === 0x02) {
        comp.argument1 = reader.readInt8();
        comp.argument2 = reader.readInt8();
      } else {
        comp.argument1 = reader.readInt16();
        comp.argument2 = reader.readInt16();
      }
      const scaleMode: number = comp.flags & 0x00C8;
      if (scaleMode === 0x0008) {
        comp.xScale = reader.readUint16() / 16384.0;        // F2Dot14 单一比例
        comp.yScale = comp.xScale;
      } else if (scaleMode === 0x0040) {
        comp.xScale = reader.readUint16() / 16384.0;        // X/Y 独立比例
        comp.yScale = reader.readUint16() / 16384.0;
      } else if (scaleMode === 0x0080) {
        comp.xScale = reader.readUint16() / 16384.0;        // 2x2 变换矩阵
        comp.scale01 = reader.readUint16() / 16384.0;
        comp.scale10 = reader.readUint16() / 16384.0;
        comp.yScale = reader.readUint16() / 16384.0;
      }
      components.push(comp);
      if ((comp.flags & 0x20) === 0) {
        break;
      }
    }
    glyph.components = components;
    return glyph;
  }

  /* ─────────────── 字形签名 ─────────────── */

  /**
   * glyphId → 签名。
   * 简单字形：`x,y|x,y|...`（相邻点相对增量，与 QueryTTF.getGlyfById 完全一致的格式）
   * 复合字形：`[{flags:..,glyph:<子字形签名>,arg1:..,arg2:..,xScale:..,scale01:..,scale10:..,yScale:..}]`
   * 无 glyf（OTF/CFF）时退化为 `name:<post 自定义字形名>`；都没有返回 null。
   */
  private signatureByGlyphId(gid: number): string | null {
    const cached: string | undefined = this.signatureCache.get(gid);
    if (cached !== undefined) {
      return cached.length === 0 ? null : cached;
    }
    const stack: Set<number> = new Set<number>();
    const sig: string | null = this.computeSignature(gid, 0, stack);
    this.signatureCache.set(gid, sig === null ? '' : sig);
    return sig;
  }

  private computeSignature(gid: number, depth: number, stack: Set<number>): string | null {
    if (depth > MAX_COMPONENT_DEPTH) {
      return null;
    }
    if (!this.info.hasGlyf || this.loca.length === 0) {
      // CFF 轮廓：只能靠 post 自定义字形名（弱签名，务必配合 TtfDecodeMap 的覆盖率自检）
      const name: string = this.glyphNameByGlyphId(gid);
      return name.length === 0 ? null : 'name:' + name;
    }
    if (stack.has(gid)) {
      return null;                       // 自引用：坏字体，直接放弃该分支
    }
    let glyph: TtfGlyph | null = null;
    try {
      glyph = this.parseGlyph(gid);
    } catch (e) {
      // 单个坏字形（偏移越界/数据截断）只影响它自己，不能连累整段解码
      const err = e as Error;
      this.info.addWarning('字形 ' + gid + ' 解析失败：' + err.message);
      return null;
    }
    if (glyph === null) {
      // 空字形（空格等）：轮廓上没有可比的东西，但 post 表可能给了字形名，
      // 两份字体都带同样的名字时仍然能对上（弱签名，仅次于轮廓）
      const emptyName: string = this.glyphNameByGlyphId(gid);
      return emptyName.length === 0 ? null : 'name:' + emptyName;
    }
    if (glyph.numberOfContours > 0 && glyph.simple !== null) {
      const simple: TtfGlyphSimple = glyph.simple;
      let out: string = '';
      for (let i = 0; i < simple.flags.length; i++) {
        if (i > 0) {
          out += '|';
        }
        out += simple.xDeltas[i].toString() + ',' + simple.yDeltas[i].toString();
      }
      return out;
    }
    if (glyph.components.length === 0) {
      return null;
    }
    stack.add(gid);
    let parts: string = '';
    for (let i = 0; i < glyph.components.length; i++) {
      const comp: TtfGlyphComponent = glyph.components[i];
      if (i > 0) {
        parts += ',';
      }
      // 子字形用**它自己的签名**而不是索引：跨字体比较时索引必然不同，签名才稳定
      const childSig: string | null = this.computeSignature(comp.glyphIndex, depth + 1, stack);
      const childKey: string = childSig === null ? ('#' + comp.glyphIndex.toString()) : childSig;
      parts += '{flags:' + comp.flags.toString()
        + ',glyph:' + childKey
        + ',arg1:' + comp.argument1.toString()
        + ',arg2:' + comp.argument2.toString()
        + ',xScale:' + TtfDecoder.f2dot14Key(comp.xScale)
        + ',scale01:' + TtfDecoder.f2dot14Key(comp.scale01)
        + ',scale10:' + TtfDecoder.f2dot14Key(comp.scale10)
        + ',yScale:' + TtfDecoder.f2dot14Key(comp.yScale) + '}';
    }
    stack.delete(gid);
    return '[' + parts + ']';
  }

  /** F2Dot14 浮点还原成原始整数，保证签名逐字节可复现 */
  private static f2dot14Key(v: number): string {
    return Math.round(v * 16384).toString();
  }

  /**
   * 构建「签名 → unicode」全量索引（对应 QueryTTF.glyphToUnicode）。
   * 一份签名对应多个码点（同形字）时取第一个命中的码点，其余记入歧义集。
   */
  buildSignatureIndex(): Map<string, number> {
    if (this.signatureIndex !== null) {
      return this.signatureIndex;
    }
    const index: Map<string, number> = new Map<string, number>();
    const unicodeList: number[] = [];
    this.unicodeToGid.forEach((gid: number, unicode: number) => {
      unicodeList.push(unicode);
    });
    // 按码点升序，保证「同形字取哪个」是确定行为（而不是依赖 Map 插入顺序）
    unicodeList.sort((a: number, b: number): number => a - b);
    for (let i = 0; i < unicodeList.length; i++) {
      const unicode: number = unicodeList[i];
      const sig: string | null = this.signatureByUnicode(unicode);
      if (sig === null) {
        continue;
      }
      const existing: number | undefined = index.get(sig);
      if (existing === undefined) {
        index.set(sig, unicode);
        if (index.size >= this.options.maxIndexEntries) {
          this.info.addWarning('签名索引达上限 ' + this.options.maxIndexEntries + '，其余码点未索引');
          break;
        }
        continue;
      }
      // 一份轮廓对应多个码点（同形字）时，按「更像正文的字符」优先，而不是按码点大小：
      // DejaVu 之类字体会把 C1 控制符（U+0083 / U+0095 …）映射到和 é/É 同一个字形，
      // 若只取最小码点，还原出来的正文会变成一堆不可见的控制字符。
      if (TtfDecoder.unicodeRank(unicode) < TtfDecoder.unicodeRank(existing)) {
        index.set(sig, unicode);
      }
    }
    this.signatureIndex = index;
    return index;
  }

  /**
   * 同形字择一用的「可读性」权重（越小越优先）：
   * 空格 0 < 常规字符 1 < 不换行空格 2 < C0/C1 控制符与特殊区 3 < PUA 4。
   * 依据：反爬字体还原的是正文，正文里该出现的是常规字符；
   * 控制码点只可能和它碰巧同形，绝不能反客为主。
   */
  static unicodeRank(u: number): number {
    if (u === 0x20) {
      return 0;
    }
    if (u < 0x20 || (u >= 0x7F && u <= 0x9F)) {
      return 3;
    }
    if (u === 0xA0) {
      return 2;
    }
    if (u >= 0xE000 && u <= 0xF8FF) {
      return 4;
    }
    if (u >= 0xFFF0 || (u >= 0xFDD0 && u <= 0xFDEF)) {
      return 3;
    }
    return 1;
  }

  /** 已建索引条目数（未建时为 0） */
  signatureIndexSize(): number {
    return this.signatureIndex === null ? 0 : this.signatureIndex.size;
  }

  /**
   * 用参考字体反查本字体：乱码码点 → 真实码点。
   * 本字体是「站点那份乱码字体」（scrambled），reference 是正常字体。
   */
  buildDecodeMap(reference: TtfDecoder, blankAsSpace: boolean = false): TtfDecodeMap {
    const map = new TtfDecodeMap();
    map.scrambledFamily = this.info.familyName;
    map.referenceFamily = reference.info.familyName;
    map.blankAsSpace = blankAsSpace;
    if (!reference.canCompareGlyphs() || !this.canCompareGlyphs()) {
      map.unsupportedReason = '字体缺少可比较的字形数据（需要 glyf+loca，或 post 自定义字形名）';
      return map;
    }
    const index: Map<string, number> = reference.buildSignatureIndex();
    const unicodeList: number[] = [];
    this.unicodeToGid.forEach((gid: number, unicode: number) => {
      unicodeList.push(unicode);
    });
    unicodeList.sort((a: number, b: number): number => a - b);
    const seenSignature: Map<string, number> = new Map<string, number>();
    for (let i = 0; i < unicodeList.length; i++) {
      const scrambledCp: number = unicodeList[i];
      const sig: string | null = this.signatureByUnicode(scrambledCp);
      if (sig === null) {
        // 没有任何轮廓（空格这类空字形）：结构上没有可比的东西。
        // 默认原样保留（不猜），调用方可以开 blankAsSpace 把它当空格处理。
        map.addBlank(scrambledCp);
        continue;
      }
      // 同一份乱码字体里两个码点共用一份签名 → 无法区分，记歧义
      const prev: number | undefined = seenSignature.get(sig);
      if (prev !== undefined && prev !== scrambledCp) {
        map.addAmbiguous(prev);
        map.addAmbiguous(scrambledCp);
      } else {
        seenSignature.set(sig, scrambledCp);
      }
      const real: number | undefined = index.get(sig);
      if (real === undefined) {
        map.addUnmatched(scrambledCp);
        continue;
      }
      map.put(scrambledCp, real);
    }
    return map;
  }

  /** 一步到位：用参考字体还原整段文本 */
  decodeTextWithReference(text: string, reference: TtfDecoder, blankAsSpace: boolean = false): string {
    return this.buildDecodeMap(reference, blankAsSpace).decodeText(text, true);
  }
}

/* ═══════════════════════════ 解码映射 ═══════════════════════════ */

/**
 * 乱码码点 → 真实码点的映射表 + 应用逻辑。
 * 覆盖率 / 未命中 / 歧义三组统计是「这份映射能不能用」的唯一依据，不要绕开它直接取 map。
 */
export class TtfDecodeMap {
  private mapping: Map<number, number> = new Map<number, number>();
  private unmatchedCodePoints: number[] = [];
  private ambiguousCodePoints: number[] = [];
  /** 空字形（无轮廓）对应的码点：结构上无法判定，默认保留原字符 */
  private blankCodePoints: number[] = [];
  /** 未命中码点的替换字符（keepUnmapped=false 时使用） */
  private placeholder: string = '';
  /** 空字形是否按空格处理（启发式，默认关闭：不猜） */
  blankAsSpace: boolean = false;
  scrambledFamily: string = '';
  referenceFamily: string = '';
  /** 无法构建映射时的原因（如 CFF 字体），空串表示没有致命问题 */
  unsupportedReason: string = '';

  put(scrambled: number, real: number): void {
    this.mapping.set(scrambled, real);
  }

  addUnmatched(cp: number): void {
    if (this.unmatchedCodePoints.length < 512) {
      this.unmatchedCodePoints.push(cp);
    }
  }

  addAmbiguous(cp: number): void {
    if (this.ambiguousCodePoints.length < 512 && this.ambiguousCodePoints.indexOf(cp) < 0) {
      this.ambiguousCodePoints.push(cp);
    }
  }

  /** 记录空字形码点；开了 blankAsSpace 就直接映射成 U+0020 */
  addBlank(cp: number): void {
    if (this.blankCodePoints.length < 512 && this.blankCodePoints.indexOf(cp) < 0) {
      this.blankCodePoints.push(cp);
    }
    if (this.blankAsSpace) {
      this.mapping.set(cp, 0x20);
    }
  }

  blank(): number[] {
    return this.blankCodePoints;
  }

  setPlaceholder(s: string): void {
    this.placeholder = s;
  }

  size(): number {
    return this.mapping.size;
  }

  isMapped(cp: number): boolean {
    return this.mapping.has(cp);
  }

  /** 真实码点；未映射返回 -1 */
  realCodePoint(cp: number): number {
    const v: number | undefined = this.mapping.get(cp);
    return v === undefined ? -1 : v;
  }

  unmatched(): number[] {
    return this.unmatchedCodePoints;
  }

  ambiguous(): number[] {
    return this.ambiguousCodePoints;
  }

  /**
   * 覆盖率 = 命中 / (命中 + 未命中 + 未处理的空字形)。
   * 开了 blankAsSpace 时空字形算命中（它们已经落到空格上）。
   */
  coverage(): number {
    const blanks: number = this.blankAsSpace ? 0 : this.blankCodePoints.length;
    const total: number = this.mapping.size + this.unmatchedCodePoints.length + blanks;
    if (total === 0) {
      return 0;
    }
    return this.mapping.size / total;
  }

  /**
   * 还原文本：按 code point 逐个查表（代理对不会被劈开）。
   * keepUnmapped=true（默认）保留原字符——宁可留着乱码也不要吞字，
   * 正文少字比多乱码更难排查。
   */
  decodeText(text: string, keepUnmapped: boolean = true): string {
    if (text === null || text === undefined || text.length === 0 || this.mapping.size === 0) {
      return text === null || text === undefined ? '' : text;
    }
    let out: string = '';
    let i: number = 0;
    while (i < text.length) {
      const unit: number = text.charCodeAt(i);
      let cp: number = unit;
      let width: number = 1;
      if (unit >= 0xD800 && unit <= 0xDBFF && i + 1 < text.length) {
        const next: number = text.charCodeAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          cp = (unit - 0xD800) * 0x400 + (next - 0xDC00) + 0x10000;
          width = 2;
        }
      }
      const real: number | undefined = this.mapping.get(cp);
      if (real === undefined) {
        out += keepUnmapped ? text.substring(i, i + width) : this.placeholder;
      } else {
        out += String.fromCodePoint(real);
      }
      i += width;
    }
    return out;
  }

  /** 诊断报告（打日志 / 回传给书源调试面板） */
  report(): TtfDecodeReport {
    const r = new TtfDecodeReport();
    r.scrambledFamily = this.scrambledFamily;
    r.referenceFamily = this.referenceFamily;
    r.mapped = this.mapping.size;
    r.unmatched = this.unmatchedCodePoints.length;
    r.ambiguous = this.ambiguousCodePoints.length;
    r.blank = this.blankCodePoints.length;
    r.blankAsSpace = this.blankAsSpace;
    r.coverage = this.coverage();
    r.unmatchedCodePoints = this.unmatchedCodePoints;
    r.ambiguousCodePoints = this.ambiguousCodePoints;
    r.blankCodePoints = this.blankCodePoints;
    r.unsupportedReason = this.unsupportedReason;
    return r;
  }
}

/** 解码质量报告 */
export class TtfDecodeReport {
  scrambledFamily: string = '';
  referenceFamily: string = '';
  mapped: number = 0;
  unmatched: number = 0;
  ambiguous: number = 0;
  /** 空字形（无轮廓）码点数：结构上无法判定，空格通常落在这里 */
  blank: number = 0;
  blankAsSpace: boolean = false;
  coverage: number = 0;
  unsupportedReason: string = '';
  unmatchedCodePoints: number[] = [];
  ambiguousCodePoints: number[] = [];
  blankCodePoints: number[] = [];

  /** 一句话摘要（含可信度判定） */
  summary(): string {
    if (this.unsupportedReason.length > 0) {
      return '映射不可用：' + this.unsupportedReason;
    }
    let level: string = '低';
    if (this.coverage >= 0.95 && this.ambiguous === 0) {
      level = '高';
    } else if (this.coverage >= 0.7) {
      level = '中';
    }
    return '字体 ' + (this.scrambledFamily.length > 0 ? this.scrambledFamily : '(未命名)')
      + ' ← ' + (this.referenceFamily.length > 0 ? this.referenceFamily : '(未命名)')
      + '：映射 ' + this.mapped.toString() + ' 条，未命中 ' + this.unmatched.toString()
      + '，空字形 ' + this.blank.toString() + (this.blankAsSpace ? '(已按空格处理)' : '(保持原字符)')
      + '，歧义 ' + this.ambiguous.toString() + '，覆盖率 '
      + (this.coverage * 100).toFixed(1) + '%，可信度 ' + level;
  }

  /** 是否可直接用于正文还原（覆盖率 ≥ 90% 且无歧义） */
  isUsable(): boolean {
    return this.unsupportedReason.length === 0 && this.coverage >= 0.9 && this.ambiguous === 0;
  }
}
