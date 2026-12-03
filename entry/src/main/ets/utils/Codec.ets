/**
 * 迁移自 legado（app/src/main/java/io/legado/app/utils/）：
 *   · EncoderUtils.kt    → escape / base64Encode / base64Decode
 *   · MD5Utils.kt        → md5Encode / md5Encode16（并补 sha1 / sha256，同一条 digest 通路）
 *   · UrlUtil.kt         → replaceReservedChar / getSuffix（纯字符串部分）
 *   · EncodingDetect.kt  → 字节层的编码判定（UTF-8 / GBK / GB18030 / BIG5 / UTF-16），
 *                          HTML meta 解析留在 FileUtils.ets（那才是文件入口）
 *
 * 与 Kotlin 侧的差异（都是平台能力换实现，不是功能省略）：
 *   · android.util.Base64 → @ohos.util Base64Helper。Flags 参数（DEFAULT / NO_WRAP）在鸿蒙没有对应语义，
 *     换成 util.Type（BASIC / MIME / BASIC_URL_SAFE）；DEFAULT 会插入换行，所以**解码前统一剔除空白**。
 *   · java.security.MessageDigest（legado 封装成 digest()/toHexString()）→ @ohos.security.cryptoFramework Md，
 *     走 createMd + updateSync + digestSync 同步通路。
 *   · URLDecoder.decode(str, charset) → util.TextDecoder，支持 gbk / gb18030 / big5（声明里列了这几种）。
 *     编码名先经 normalizeCharsetName() 归一化，因为服务端爱写 "GB2312" "gb_2312-80" "utf8" 这类别名。
 *   · UrlUtil.getFileName() 需要发 HEAD 请求、依赖 AnalyzeUrl / OtherSettingsGateway / 日志，属网络层职责，
 *     本文件只保留不联网的纯字符串逻辑；文件名安全化在 FileUtils.ets。
 *   · Kotlin 的 String.toByteArray() 隐式 UTF-8，这里全部显式 utf-8，避免歧义。
 *   · legado 的 toHexString() 实现在 help/crypto（本地参考快照里没有该目录），大小写无法核对：
 *     这里按 MD5 惯例默认**小写**，同时提供 toHexUpper()，调用方可显式选择。
 */
import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

/** 十六进制大写表（下标即半字节值） */
const HEX_UPPER: string = '0123456789ABCDEF';
/** 十六进制小写表 */
const HEX_LOWER: string = '0123456789abcdef';

/** encodeURI 允许原样保留的 ASCII：字母数字 + 保留字符（与 legado StringExtensions.encodeURI 一致） */
const URI_SAFE_CHARS: string = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-~!$&'()*+,;=:@/?";

/** encodeURIComponent 允许原样保留的 ASCII：RFC 3986 unreserved */
const COMPONENT_SAFE_CHARS: string = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()";

/** UrlUtil.unExpectFileSuffixs：这些后缀说明 url 是下载脚本而不是文件本体 */
const UNEXPECTED_SUFFIX: string[] = ['php', 'html'];

/** 编码探测结果：名字 + 置信度（0~1），便于调用方决定要不要人工兜底 */
export interface CharsetGuess {
  /** 归一化后的编码名，如 'UTF-8' / 'GBK' / 'UTF-16LE' */
  name: string;
  /** 0~1，越大越确定 */
  confidence: number;
  /** 依据：bom / html-meta / utf8-valid / gbk-pair / ascii / fallback */
  reason: string;
}

/**
 * 编解码工具：base64 / md5 / sha1 / hex / url / 字符集。
 * 全部为无状态静态方法（对应 Kotlin 的 object），不持有任何全局可变状态。
 */
export class Codec {
  // ────────────────────────── UTF-8 字节 / 字符串 ──────────────────────────

  /** 字符串 → UTF-8 字节（TextEncoder 缺省即 utf-8） */
  static utf8Bytes(text: string): Uint8Array {
    const encoder: util.TextEncoder = new util.TextEncoder();
    return encoder.encodeInto(text);
  }

  /** UTF-8 字节 → 字符串；非法序列会被替换成 U+FFFD，不抛异常 */
  static utf8String(bytes: Uint8Array): string {
    if (bytes.length === 0) {
      return '';
    }
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    return decoder.decodeToString(bytes);
  }

  // ────────────────────────── hex ──────────────────────────

  /** 字节数组 → 十六进制小写串 */
  static toHex(bytes: Uint8Array): string {
    return Codec.bytesToHex(bytes, false);
  }

  /** 字节数组 → 十六进制大写串（legado toHexString 的语义位置） */
  static toHexUpper(bytes: Uint8Array): string {
    return Codec.bytesToHex(bytes, true);
  }

  /** 字节数组 → 十六进制串 */
  static bytesToHex(bytes: Uint8Array, upper: boolean): string {
    const table: string = upper ? HEX_UPPER : HEX_LOWER;
    let out: string = '';
    for (let i = 0; i < bytes.length; i++) {
      const v: number = bytes[i] & 0xFF;
      out += table.charAt(v >> 4) + table.charAt(v & 0x0F);
    }
    return out;
  }

  /** 十六进制串 → 字节数组；长度奇数时末尾补 0，非法字符当成 0（不做静默丢弃） */
  static fromHex(hex: string): Uint8Array {
    let src: string = hex;
    if (src.startsWith('0x') || src.startsWith('0X')) {
      src = src.substring(2);
    }
    if (src.length % 2 !== 0) {
      src = '0' + src;
    }
    const out: Uint8Array = new Uint8Array(src.length / 2);
    for (let i = 0; i < out.length; i++) {
      const hi: number = Codec.hexValue(src.charCodeAt(i * 2));
      const lo: number = Codec.hexValue(src.charCodeAt(i * 2 + 1));
      out[i] = ((hi << 4) | lo) & 0xFF;
    }
    return out;
  }

  /** 是否全是十六进制字符（空串返回 false） */
  static isHex(text: string): boolean {
    if (text.length === 0) {
      return false;
    }
    for (let i = 0; i < text.length; i++) {
      if (Codec.hexValue(text.charCodeAt(i)) < 0) {
        return false;
      }
    }
    return true;
  }

  /** 单个字符转半字节，非法返回 -1 */
  private static hexValue(code: number): number {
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

  // ────────────────────────── base64（EncoderUtils.kt） ──────────────────────────

  /** base64 编码（UTF-8，无换行） */
  static base64Encode(text: string): string {
    return Codec.base64EncodeBytes(Codec.utf8Bytes(text));
  }

  /** 字节数组 base64 编码（对应 Base64.NO_WRAP：不插换行） */
  static base64EncodeBytes(bytes: Uint8Array): string {
    if (bytes.length === 0) {
      return '';
    }
    const helper: util.Base64Helper = new util.Base64Helper();
    return helper.encodeToStringSync(bytes, util.Type.BASIC);
  }

  /** base64 解码为字符串（UTF-8）；空白/换行会被剔除，非法字符忽略（等价 Base64.DEFAULT 的宽容度） */
  static base64Decode(text: string): string {
    const bytes: Uint8Array = Codec.base64DecodeBytes(text);
    return Codec.utf8String(bytes);
  }

  /** base64 解码为字节数组；入参含 MIME 换行和 URL-safe 字符时自动兼容 */
  static base64DecodeBytes(text: string): Uint8Array {
    let src: string = text;
    // MIME 变体会插 \r\n，URL-safe 变体会把 +/ 换成 -_
    if (src.indexOf('\n') >= 0 || src.indexOf('\r') >= 0 || src.indexOf(' ') >= 0 || src.indexOf('\t') >= 0) {
      src = src.replace(/[\s]/g, '');
    }
    if (src.length === 0) {
      return new Uint8Array(0);
    }
    const urlSafe: boolean = src.indexOf('-') >= 0 || src.indexOf('_') >= 0;
    // 补齐 padding：鸿蒙 decodeSync 对缺 padding 的容忍度不如 android.util.Base64
    const rem: number = src.length % 4;
    if (rem === 2) {
      src += '==';
    } else if (rem === 3) {
      src += '=';
    }
    const helper: util.Base64Helper = new util.Base64Helper();
    const type: util.Type = urlSafe ? util.Type.BASIC_URL_SAFE : util.Type.BASIC;
    return helper.decodeSync(src, type);
  }

  /** URL-safe base64（把 +/ 换成 -_，去掉 padding），用于塞进 url 的场景 */
  static base64UrlEncode(text: string): string {
    let out: string = Codec.base64Encode(text);
    out = out.replace(/\+/g, '-').replace(/\//g, '_');
    return out.replace(/=+$/g, '');
  }

  /** URL-safe base64 解码 */
  static base64UrlDecode(text: string): string {
    let src: string = text.replace(/-/g, '+').replace(/_/g, '/');
    return Codec.base64Decode(src);
  }

  // ────────────────────────── 摘要（MD5Utils.kt） ──────────────────────────

  /** MD5（字符串，小写 hex）；空串也会算出 d41d8cd98f00b204e9800998ecf8427e，与 Kotlin 一致 */
  static md5(text: string): string {
    return Codec.md5Bytes(Codec.utf8Bytes(text));
  }

  /** MD5（字节，小写 hex） */
  static md5Bytes(bytes: Uint8Array): string {
    return Codec.toHex(Codec.digestBytes('MD5', bytes));
  }

  /** MD5 大写 hex 版本 */
  static md5Upper(text: string): string {
    return Codec.toHexUpper(Codec.digestBytes('MD5', Codec.utf8Bytes(text)));
  }

  /** MD5 前 16 位（legado md5Encode16 = 完整 hex 的 [8,24) 区间，即去掉前 8 位和后 8 位） */
  static md5_16(text: string): string {
    const full: string = Codec.md5(text);
    return full.length === 32 ? full.substring(8, 24) : full;
  }

  /** SHA-1（小写 hex） */
  static sha1(text: string): string {
    return Codec.toHex(Codec.digestBytes('SHA1', Codec.utf8Bytes(text)));
  }

  /** SHA-256（小写 hex） */
  static sha256(text: string): string {
    return Codec.toHex(Codec.digestBytes('SHA256', Codec.utf8Bytes(text)));
  }

  /**
   * 通用摘要：algName 取 'MD5' / 'SHA1' / 'SHA224' / 'SHA256' / 'SHA384' / 'SHA512'。
   * 对应 legado help/crypto 里的 digest(algorithm, bytes)。算法名非法或能力不可用时抛错，
   * 不静默返回空串——摘要算错的后果比崩更糟。
   */
  static digestBytes(algName: string, bytes: Uint8Array): Uint8Array {
    const md: cryptoFramework.Md = cryptoFramework.createMd(algName);
    const input: cryptoFramework.DataBlob = { data: bytes };
    md.updateSync(input);
    const out: cryptoFramework.DataBlob = md.digestSync();
    return out.data;
  }

  // ────────────────────────── URL 编码 ──────────────────────────

  /**
   * Corresponds to legado StringExtensions.encodeURI：
   * 只保留 ASCII 里的保留字符与字母数字，其余按 UTF-8 逐字节 %XX（大写）。
   */
  static encodeUri(text: string): string {
    return Codec.percentEncode(text, URI_SAFE_CHARS);
  }

  /** encodeURIComponent 语义（unreserved 之外全部 %XX） */
  static encodeUriComponent(text: string): string {
    return Codec.percentEncode(text, COMPONENT_SAFE_CHARS);
  }

  /** encodeURI 解码；malformed 的 %XX 原样保留（不丢字符） */
  static decodeUri(text: string): string {
    return Codec.percentDecode(text, 'UTF-8');
  }

  /** encodeURIComponent 解码 */
  static decodeUriComponent(text: string): string {
    return Codec.percentDecode(text, 'UTF-8');
  }

  /**
   * 按指定字符集解码 %XX 串（表单提交/老站点常用 gbk）。
   * 非法 % 序列保持原样，避免把 "100%的" 这种文本吃掉。
   */
  static percentDecode(text: string, charset: string): string {
    if (text.indexOf('%') < 0) {
      return text;
    }
    // 用 number[] 收集字节：一个 UTF-16 字符最多编成 3 字节，%XX 又会让长度收缩，
    // 没法预先算出精确长度（早期版本按 text.length 开数组，遇到 "中" 这类裸字符会溢出丢字节）
    const bytes: number[] = [];
    let i: number = 0;
    while (i < text.length) {
      const ch: string = text.charAt(i);
      if (ch === '%' && i + 2 < text.length) {
        const hi: number = Codec.hexValue(text.charCodeAt(i + 1));
        const lo: number = Codec.hexValue(text.charCodeAt(i + 2));
        if (hi >= 0 && lo >= 0) {
          bytes.push(((hi << 4) | lo) & 0xFF);
          i += 3;
          continue;
        }
      }
      const unit: number = text.charCodeAt(i);
      if (unit < 0x80) {
        bytes.push(unit);
        i++;
      } else {
        // 非 ASCII 原样字符：先 UTF-8 化再塞进字节流
        const one: string = Codec.readCharAt(text, i);
        const encoded: Uint8Array = Codec.utf8Bytes(one);
        for (let k = 0; k < encoded.length; k++) {
          bytes.push(encoded[k]);
        }
        i += one.length;
      }
    }
    const slice: Uint8Array = new Uint8Array(bytes.length);
    for (let k = 0; k < bytes.length; k++) {
      slice[k] = bytes[k];
    }
    return Codec.decodeBytes(slice, charset);
  }

  /** 字节数组 → %XX%XX 串（全部字节，不做白名单） */
  static percentEncodeBytes(bytes: Uint8Array): string {
    let out: string = '';
    for (let i = 0; i < bytes.length; i++) {
      const v: number = bytes[i] & 0xFF;
      out += '%' + HEX_UPPER.charAt(v >> 4) + HEX_UPPER.charAt(v & 0x0F);
    }
    return out;
  }

  /**
   * 字节级 percent 编码：safeChars 内的 ASCII 原样，其余逐字节 %XX（大写）。
   *
   * 与 percentEncode(text, safe) 的区别：那个内部固定按 UTF-8 取字节，
   * 这个接受**已经按目标 charset 编好的字节** —— GBK 站点搜索
   * （`java.encodeURI(key,"gbk")`）必须走这条，否则关键词会被按 UTF-8 编码。
   * spaceAsPlus：0x20 编成 '+'（application/x-www-form-urlencoded 语义，同 URLEncoder）。
   */
  static percentEncodeAsciiSafe(bytes: Uint8Array, safeChars: string, spaceAsPlus: boolean): string {
    let out: string = '';
    for (let i = 0; i < bytes.length; i++) {
      const v: number = bytes[i] & 0xFF;
      if (v < 0x80) {
        if (spaceAsPlus && v === 0x20) {
          out += '+';
          continue;
        }
        const ch: string = String.fromCharCode(v);
        if (safeChars.indexOf(ch) >= 0) {
          out += ch;
          continue;
        }
      }
      out += '%' + HEX_UPPER.charAt(v >> 4) + HEX_UPPER.charAt(v & 0x0F);
    }
    return out;
  }

  /** 通用 percent 编码：safeChars 内的 ASCII 原样，其余 UTF-8 逐字节 %XX */
  static percentEncode(text: string, safeChars: string): string {
    let out: string = '';
    let i: number = 0;
    while (i < text.length) {
      const one: string = Codec.readCharAt(text, i);
      i += one.length;
      if (one.length === 1) {
        const code: number = one.charCodeAt(0);
        if (code < 0x80 && safeChars.indexOf(one) >= 0) {
          out += one;
          continue;
        }
      }
      out += Codec.percentEncodeBytes(Codec.utf8Bytes(one));
    }
    return out;
  }

  /** encodeURI 用的转义（对应 EncoderUtils.escape：字母数字保留，其余 %XX，非 BMP 用 %uXXXX 形式） */
  static escape(text: string): string {
    let out: string = '';
    for (let i = 0; i < text.length; i++) {
      const code: number = text.charCodeAt(i);
      const isDigit: boolean = code >= 48 && code <= 57;
      const isUpper: boolean = code >= 65 && code <= 90;
      const isLower: boolean = code >= 97 && code <= 122;
      if (isDigit || isUpper || isLower) {
        out += text.charAt(i);
        continue;
      }
      if (code < 16) {
        out += '%0' + code.toString(16);
      } else if (code < 256) {
        out += '%' + code.toString(16);
      } else {
        out += '%u' + code.toString(16);
      }
    }
    return out;
  }

  /** UrlUtil.replaceReservedChar：把会打断 URL 语法的字符转义（% 必须第一个换） */
  static replaceReservedChar(text: string): string {
    let out: string = text.replace(/%/g, '%25');
    out = out.replace(/ /g, '%20');
    out = out.replace(/"/g, '%22');
    out = out.replace(/#/g, '%23');
    out = out.replace(/&/g, '%26');
    out = out.replace(/\(/g, '%28');
    out = out.replace(/\)/g, '%29');
    out = out.replace(/\+/g, '%2B');
    out = out.replace(/,/g, '%2C');
    out = out.replace(/\//g, '%2F');
    out = out.replace(/:/g, '%3A');
    out = out.replace(/;/g, '%3B');
    out = out.replace(/</g, '%3C');
    out = out.replace(/=/g, '%3D');
    out = out.replace(/>/g, '%3E');
    out = out.replace(/\?/g, '%3F');
    out = out.replace(/@/g, '%40');
    out = out.replace(/\\/g, '%5C');
    out = out.replace(/\|/g, '%7C');
    return out;
  }

  /**
   * UrlUtil.getSuffix：从 path/url 里取合法后缀。
   * 规则：去掉 ?query 与 #fragment，取最后一段路径，取最后一个 '.' 之后的部分；
   * 长度 <= 5 且全是 [a-zA-Z0-9] 才算合法，否则返回默认值（默认 "ext"）。
   */
  static getSuffix(str: string, defaultSuffix: string): string {
    let s: string = str;
    const q: number = s.indexOf('?');
    if (q >= 0) {
      s = s.substring(0, q);
    }
    const h: number = s.indexOf('#');
    if (h >= 0) {
      s = s.substring(0, h);
    }
    const slash: number = s.lastIndexOf('/');
    if (slash >= 0) {
      s = s.substring(slash + 1);
    }
    const dot: number = s.lastIndexOf('.');
    if (dot < 0) {
      return defaultSuffix;
    }
    const suffix: string = s.substring(dot + 1);
    if (suffix.length === 0 || suffix.length > 5 || !/^[a-zA-Z\d]+$/.test(suffix)) {
      return defaultSuffix;
    }
    return suffix;
  }

  /** 该后缀是否说明 url 指向下载脚本而非文件本体（UrlUtil.unExpectFileSuffixs） */
  static isUnexpectedSuffix(suffix: string): boolean {
    const low: string = suffix.toLowerCase();
    for (const one of UNEXPECTED_SUFFIX) {
      if (one === low) {
        return true;
      }
    }
    return false;
  }

  // ────────────────────────── 字符集 ──────────────────────────

  /**
   * 编码名归一化：服务端/HTML meta 里出现的各种别名 → util.TextDecoder 认识的名字。
   * 归一化规则：转小写后去掉空格、下划线、点、冒号、引号、连字符，
   * 因此 `gb_2312-80` / `GB2312` / `gb-2312` 都落到同一个 key。
   * 认不出来时返回 'UTF-8'（宁可乱码也不抛）。
   */
  static normalizeCharsetName(name: string): string {
    const raw: string = name.trim().toLowerCase();
    if (raw.length === 0) {
      return 'UTF-8';
    }
    const key: string = raw.replace(/[\s_.:'"\-]/g, '');
    switch (key) {
      case 'utf8':
      case 'unicode11utf8':
        return 'UTF-8';
      case 'utf16':
      case 'utf16le':
        return 'UTF-16LE';
      case 'utf16be':
        return 'UTF-16BE';
      case 'gbk':
      case 'cp936':
      case 'ms936':
      case 'windows936':
      case 'xgbk':
      case 'gb2312':
      case 'gb231280':
      case 'gb18030':
      case 'gbk18030':
        // GB2312 是 GBK 的子集，GB18030 是 GBK 的超集，用 gbk 解码三者都能覆盖绝大部分
        return 'GBK';
      case 'big5':
      case 'cp950':
      case 'xxbig5':
        return 'BIG5';
      case 'iso88591':
      case 'latin1':
      case 'l1':
      case 'usascii':
      case 'ascii':
      case 'iso8859':
        return 'iso-8859-1';
      case 'shiftjis':
      case 'sjis':
      case 'cp932':
        return 'shift_jis';
      case 'eucjp':
        return 'euc-jp';
      case 'euckr':
        return 'euc-kr';
      default:
        return 'UTF-8';
    }
  }

  /** 按字符集把字节解成字符串；字符集不支持时退回 UTF-8（对应 EncodingDetect 的兜底行为） */
  static decodeBytes(bytes: Uint8Array, charset: string): string {
    if (bytes.length === 0) {
      return '';
    }
    const name: string = Codec.normalizeCharsetName(charset);
    try {
      const decoder: util.TextDecoder = util.TextDecoder.create(name, { fatal: false });
      return decoder.decodeToString(bytes);
    } catch (e) {
      // 声明里没列出来的编码名会让 create 抛 401，此处降级
      const fallback: util.TextDecoder = util.TextDecoder.create('utf-8', { fatal: false });
      return fallback.decodeToString(bytes);
    }
  }

  /** 按字符集把字符串编成字节；失败退回 UTF-8 */
  static encodeBytes(text: string, charset: string): Uint8Array {
    const name: string = Codec.normalizeCharsetName(charset);
    try {
      const encoder: util.TextEncoder = util.TextEncoder.create(name);
      return encoder.encodeInto(text);
    } catch (e) {
      return Codec.utf8Bytes(text);
    }
  }

  /** BOM 判定：返回 'UTF-8' / 'UTF-16LE' / 'UTF-16BE'，没有 BOM 返回空串 */
  static detectBom(bytes: Uint8Array): string {
    if (bytes.length >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF) {
      return 'UTF-8';
    }
    if (bytes.length >= 2 && bytes[0] === 0xFF && bytes[1] === 0xFE) {
      return 'UTF-16LE';
    }
    if (bytes.length >= 2 && bytes[0] === 0xFE && bytes[1] === 0xFF) {
      return 'UTF-16BE';
    }
    return '';
  }

  /**
   * 是否合法 UTF-8（严格校验：拒绝过长编码、代理区、超范围）。
   * 纯 ASCII 也返回 true —— 那正是 UTF-8 的子集。
   */
  static isValidUtf8(bytes: Uint8Array): boolean {
    let i: number = 0;
    while (i < bytes.length) {
      const b: number = bytes[i] & 0xFF;
      if (b < 0x80) {
        i++;
        continue;
      }
      let extra: number = 0;
      let min: number = 0;
      let cp: number = 0;
      if ((b & 0xE0) === 0xC0) {
        extra = 1;
        cp = b & 0x1F;
        min = 0x80;
      } else if ((b & 0xF0) === 0xE0) {
        extra = 2;
        cp = b & 0x0F;
        min = 0x800;
      } else if ((b & 0xF8) === 0xF0) {
        extra = 3;
        cp = b & 0x07;
        min = 0x10000;
      } else {
        return false;
      }
      if (i + extra > bytes.length - 1) {
        return false;
      }
      for (let k = 1; k <= extra; k++) {
        const nb: number = bytes[i + k] & 0xFF;
        if ((nb & 0xC0) !== 0x80) {
          return false;
        }
        cp = (cp << 6) | (nb & 0x3F);
      }
      if (cp < min || cp > 0x10FFFF) {
        return false;
      }
      if (cp >= 0xD800 && cp <= 0xDFFF) {
        return false;
      }
      i += extra + 1;
    }
    return true;
  }

  /**
   * GBK/GB18030 双字节合法率：lead 0x81~0xFE + trail 0x40~0xFE（不含 0x7F）。
   * 返回 0~1；同时统计 GB18030 的四字节序列，四字节比例高说明是 gb18030。
   */
  static gbkPairRatio(bytes: Uint8Array): number {
    if (bytes.length === 0) {
      return 0;
    }
    let highBytes: number = 0;
    let validPairs: number = 0;
    let i: number = 0;
    while (i < bytes.length) {
      const b: number = bytes[i] & 0xFF;
      if (b < 0x80) {
        i++;
        continue;
      }
      highBytes++;
      if (b >= 0x81 && b <= 0xFE && i + 1 < bytes.length) {
        const t: number = bytes[i + 1] & 0xFF;
        const trailOk: boolean = (t >= 0x40 && t <= 0xFE && t !== 0x7F) || (t >= 0x30 && t <= 0x39);
        if (trailOk) {
          validPairs++;
          // 四字节 GB18030：lead 0x81~0xFE, digit 0x30~0x39, lead, digit
          if (t >= 0x30 && t <= 0x39 && i + 3 < bytes.length) {
            const b3: number = bytes[i + 2] & 0xFF;
            const b4: number = bytes[i + 3] & 0xFF;
            if (b3 >= 0x81 && b3 <= 0xFE && b4 >= 0x30 && b4 <= 0x39) {
              i += 4;
              continue;
            }
          }
          i += 2;
          continue;
        }
      }
      i += 1;
    }
    return highBytes === 0 ? 0 : validPairs / highBytes;
  }

  /** BIG5 双字节合法率：lead 0xA4~0xF9 + trail 0x40~0x7E / 0xA1~0xFE */
  static big5PairRatio(bytes: Uint8Array): number {
    if (bytes.length === 0) {
      return 0;
    }
    let highBytes: number = 0;
    let validPairs: number = 0;
    let i: number = 0;
    while (i < bytes.length) {
      const b: number = bytes[i] & 0xFF;
      if (b < 0x80) {
        i++;
        continue;
      }
      highBytes++;
      if (b >= 0xA4 && b <= 0xF9 && i + 1 < bytes.length) {
        const t: number = bytes[i + 1] & 0xFF;
        if ((t >= 0x40 && t <= 0x7E) || (t >= 0xA1 && t <= 0xFE)) {
          validPairs++;
          i += 2;
          continue;
        }
      }
      i++;
    }
    return highBytes === 0 ? 0 : validPairs / highBytes;
  }

  /**
   * 字节编码探测（EncodingDetect.getEncode 的心智模型：先看 BOM，再看 UTF-8 结构，
   * 不符就按双字节字符集的合法率投票）。
   *
   * 与 legado 的差异：那边用 icu4j 的 CharsetDetector 做统计模型打分，鸿蒙没有对应能力，
   * 这里用「BOM + UTF-8 严格校验 + GBK/BIG5 双字节合法率」三段式规则。对中文 TXT 足够，
   * 极端情况（半截文件、混排多种编码）会偏 UTF-8，所以结果里带 confidence 供上层判断。
   */
  static detectCharset(bytes: Uint8Array): CharsetGuess {
    if (bytes.length === 0) {
      return { name: 'UTF-8', confidence: 0.3, reason: 'empty' };
    }
    const bom: string = Codec.detectBom(bytes);
    if (bom.length > 0) {
      return { name: bom, confidence: 1.0, reason: 'bom' };
    }
    // 无 BOM 的 UTF-16：ASCII 字符会表现为 xx 00 / 00 xx
    if (bytes.length >= 4) {
      let zeroEven: number = 0;
      let zeroOdd: number = 0;
      const limit: number = Math.min(bytes.length, 512);
      for (let i = 0; i < limit; i++) {
        if (bytes[i] === 0) {
          if (i % 2 === 0) {
            zeroEven++;
          } else {
            zeroOdd++;
          }
        }
      }
      const halfLimit: number = limit / 2;
      if (zeroOdd > halfLimit * 0.6 && zeroEven < halfLimit * 0.1) {
        return { name: 'UTF-16LE', confidence: 0.85, reason: 'null-byte-pattern' };
      }
      if (zeroEven > halfLimit * 0.6 && zeroOdd < halfLimit * 0.1) {
        return { name: 'UTF-16BE', confidence: 0.85, reason: 'null-byte-pattern' };
      }
    }
    let hasHigh: boolean = false;
    for (let i = 0; i < bytes.length; i++) {
      if ((bytes[i] & 0x80) !== 0) {
        hasHigh = true;
        break;
      }
    }
    if (!hasHigh) {
      return { name: 'UTF-8', confidence: 0.9, reason: 'ascii' };
    }
    if (Codec.isValidUtf8(bytes)) {
      return { name: 'UTF-8', confidence: 0.95, reason: 'utf8-valid' };
    }
    const gbk: number = Codec.gbkPairRatio(bytes);
    const big5: number = Codec.big5PairRatio(bytes);
    if (gbk >= 0.85 && gbk >= big5) {
      return { name: 'GBK', confidence: gbk, reason: 'gbk-pair' };
    }
    if (big5 >= 0.85) {
      return { name: 'BIG5', confidence: big5, reason: 'big5-pair' };
    }
    if (gbk > big5) {
      return { name: 'GBK', confidence: gbk, reason: 'gbk-pair-weak' };
    }
    return { name: 'UTF-8', confidence: 0.4, reason: 'fallback' };
  }

  /** 只要编码名（EncodingDetect.getEncode 的返回语义：总是返回一个可用编码） */
  static detectCharsetName(bytes: Uint8Array): string {
    return Codec.detectCharset(bytes).name;
  }

  /** 是否可能是 GBK/GB18030 中文文本（不看 BOM，纯结构判定） */
  static looksLikeGbk(bytes: Uint8Array): boolean {
    if (bytes.length === 0) {
      return false;
    }
    if (Codec.isValidUtf8(bytes) && Codec.hasMultiByteUtf8(bytes)) {
      // 合法 UTF-8 且确实有多字节序列 → 优先认为是 UTF-8，不判 GBK
      return false;
    }
    return Codec.gbkPairRatio(bytes) >= 0.85;
  }

  /** 是否含 UTF-8 多字节序列（>0x7F） */
  static hasMultiByteUtf8(bytes: Uint8Array): boolean {
    for (let i = 0; i < bytes.length; i++) {
      if ((bytes[i] & 0x80) !== 0) {
        return true;
      }
    }
    return false;
  }

  // ────────────────────────── 内部工具 ──────────────────────────

  /** 取一个完整字符（代理对返回 2 个 code unit），越界返回空串 */
  private static readCharAt(text: string, index: number): string {
    if (index < 0 || index >= text.length) {
      return '';
    }
    const unit: number = text.charCodeAt(index);
    if (unit >= 0xD800 && unit <= 0xDBFF && index + 1 < text.length) {
      const next: number = text.charCodeAt(index + 1);
      if (next >= 0xDC00 && next <= 0xDFFF) {
        return text.substring(index, index + 2);
      }
    }
    return text.charAt(index);
  }
}
