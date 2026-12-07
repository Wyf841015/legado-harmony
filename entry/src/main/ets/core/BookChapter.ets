import { safeCompile } from '../rule/SafeRegex';
import { chineseToSimplified, chineseToTraditional } from '../utils/CjkConvert';

/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookChapter.kt（6612 B）
 * 差异：
 *   · Kotlin data class + Parcelable → 普通 class（ArkTS 无 parcelize；跨页传参走 JSON）
 *   · Room @Entity("chapters") 复合主键 (url, bookUrl) → 注释标注「主键」；索引 bookUrl、
 *     唯一索引 (bookUrl, index)、外键 bookUrl → books.bookUrl ON DELETE CASCADE，
 *     relationalStore 建表时按这些约束手写 DDL（见 data/db）
 *   · String? → string 默认 ''（null ≡ ''）；Long? → number 默认 0。
 *     注意 start/end 在 Kotlin 里 null 表示「未定位」，这里 0 也当未定位用（EPUB 偏移从 0 起，
 *     故用 startFragmentId/endFragmentId 非空来细分，见 hasLocation()）
 *   · `by lazy variableMap` → 覆写 variableMap() 带惰性缓存，缓存随 variable 变化失效
 *   · RuleDataInterface 的 putVariable / putBigVariable / getBigVariable → 基类 + 章节级覆写
 *   · @Ignore 的 titleMD5 → 普通字段（不入库），ensureTitleMd5() 惰性算
 *   · ChineseUtils.t2s/s2t → 本文件内置繁简对照表（1513 对，覆盖章节标题与书名高频字）；
 *     完整 hanzi 表落地 utils/ChineseUtils 后可替换实现，签名不变
 *   · getDisplayTitle 的 ReplaceRule 依赖 → 用 ChapterReplaceRule 接口解耦（rule 层实现它即可），
 *     正则超时在 legado 是靠可中断线程实现的，同步执行无法中断，故失败一律停用该规则并把原因
 *     收进 ReplaceApplyResult，由调用方决定回写 DB / 提示
 *   · MD5Utils.md5Encode16 → 本文件内置 md5Hex / md5Encode16（无三方依赖，已与 node crypto 对拍）
 *   · AnalyzeUrl.paramPattern → findUrlParamSeparator()；NetworkUtils.getAbsoluteURL →
 *     resolveAbsoluteUrl()（纯字符串解析，不引 @ohos.url）
 */
import {
  RuleVariableEntity,
  BigVariableHub,
  parseVariableMap,
  serializeVariableMap
} from './BaseBook';

/** 章节标题里的换行清洗，对应 AppPattern.rnRegex */
export const CHAPTER_TITLE_RN_REGEX: RegExp = /\s*[\r\n]+\s*/g;

/** 繁简转换开关，对应 getDisplayTitle 的 chineseConverterType 入参（legado 里就是裸 int） */
export const CHINESE_CONVERT_NONE: number = 0;
export const CHINESE_CONVERT_T2S: number = 1;
export const CHINESE_CONVERT_S2T: number = 2;

/* ═══════════ 替换规则（ReplaceRule 的依赖倒置） ═══════════ */

/**
 * getDisplayTitle 只用到 ReplaceRule 的这五个成员。
 * rule 层的 ReplaceRule 实体实现本接口即可，避免 core → rule 的反向依赖。
 */
export interface ChapterReplaceRule {
  name: string;
  pattern: string;
  replacement: string;
  /** true=按正则替换，false=纯文本替换 */
  isRegex: boolean;
  /** 执行出错时会被置 false（对应 Kotlin 里 item.isEnabled = false + dao 更新） */
  isEnabled: boolean;
}

/** getDisplayTitle 的完整结果：标题 + 被停用的规则 + 出错信息 */
export class ReplaceApplyResult {
  title: string = '';
  /** 被自动停用的规则名 */
  disabledRules: string[] = [];
  /** 出错信息，形如「规则名: 原因」 */
  errors: string[] = [];

  constructor(title: string) {
    this.title = title;
  }
}

/* ═══════════ MD5（MD5Utils 的等价物） ═══════════ */

/** 按 UTF-8 编码成字节数组（不引 TextEncoder，保持纯函数、可在任意 ArkTS 运行时跑） */
function utf8Bytes(text: string): number[] {
  const out: number[] = [];
  for (let i = 0; i < text.length; i++) {
    const cp = text.codePointAt(i);
    const code: number = cp === undefined ? 0 : cp;
    if (code > 0xFFFF) {
      i += 1; // 代理对占两个 code unit
    }
    if (code < 0x80) {
      out.push(code);
    } else if (code < 0x800) {
      out.push(0xC0 | (code >> 6));
      out.push(0x80 | (code & 0x3F));
    } else if (code < 0x10000) {
      out.push(0xE0 | (code >> 12));
      out.push(0x80 | ((code >> 6) & 0x3F));
      out.push(0x80 | (code & 0x3F));
    } else {
      out.push(0xF0 | (code >> 18));
      out.push(0x80 | ((code >> 12) & 0x3F));
      out.push(0x80 | ((code >> 6) & 0x3F));
      out.push(0x80 | (code & 0x3F));
    }
  }
  return out;
}

/** MD5 每轮左移位数 */
const MD5_SHIFT: number[] = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
];

/** MD5 常量表 K[i] = floor(|sin(i+1)| * 2^32) */
const MD5_K: number[] = [
  3614090360, 3905402710, 606105819, 3250441966, 4118548399, 1200080426, 2821735955,
  4249261313, 1770035416, 2336552879, 4294925233, 2304563134, 1804603682, 4254626195,
  2792965006, 1236535329, 4129170786, 3225465664, 643717713, 3921069994, 3593408605, 38016083,
  3634488961, 3889429448, 568446438, 3275163606, 4107603335, 1163531501, 2850285829,
  4243563512, 1735328473, 2368359562, 4294588738, 2272392833, 1839030562, 4259657740,
  2763975236, 1272893353, 4139469664, 3200236656, 681279174, 3936430074, 3572445317, 76029189,
  3654602809, 3873151461, 530742520, 3299628645, 4096336452, 1126891415, 2878612391,
  4237533241, 1700485571, 2399980690, 4293915773, 2240044497, 1873313359, 4264355552,
  2734768916, 1309151649, 4149444226, 3174756917, 718787259, 3951481745
];

/** 32 位小写十六进制 MD5 */
export function md5Hex(text: string): string {
  const msg = utf8Bytes(text);
  const bitLen = msg.length * 8;
  const buf: number[] = [];
  for (let i = 0; i < msg.length; i++) {
    buf.push(msg[i]);
  }
  buf.push(0x80);
  while (buf.length % 64 !== 56) {
    buf.push(0);
  }
  const lo = bitLen % 4294967296;
  const hi = Math.floor(bitLen / 4294967296);
  for (let i = 0; i < 4; i++) {
    buf.push((lo >>> (8 * i)) & 0xFF);
  }
  for (let i = 0; i < 4; i++) {
    buf.push((hi >>> (8 * i)) & 0xFF);
  }

  let a0 = 0x67452301;
  let b0 = 0xEFCDAB89;
  let c0 = 0x98BADCFE;
  let d0 = 0x10325476;
  const m: number[] = new Array<number>(16);

  for (let off = 0; off < buf.length; off += 64) {
    for (let j = 0; j < 16; j++) {
      const p = off + j * 4;
      m[j] = (buf[p] | (buf[p + 1] << 8) | (buf[p + 2] << 16) | (buf[p + 3] << 24)) | 0;
    }
    let a = a0;
    let b = b0;
    let c = c0;
    let d = d0;
    for (let i = 0; i < 64; i++) {
      let f = 0;
      let g = 0;
      if (i < 16) {
        f = (b & c) | (~b & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | (~d & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | ~d);
        g = (7 * i) % 16;
      }
      const tmp = d;
      d = c;
      c = b;
      const sum = (a + f + MD5_K[i] + m[g]) | 0;
      const rot = (sum << MD5_SHIFT[i]) | (sum >>> (32 - MD5_SHIFT[i]));
      b = (b + rot) | 0;
      a = tmp;
    }
    a0 = (a0 + a) | 0;
    b0 = (b0 + b) | 0;
    c0 = (c0 + c) | 0;
    d0 = (d0 + d) | 0;
  }

  let hex: string = '';
  const words: number[] = [a0, b0, c0, d0];
  for (let w = 0; w < words.length; w++) {
    for (let i = 0; i < 4; i++) {
      const byteVal = (words[w] >>> (8 * i)) & 0xFF;
      hex += (byteVal < 16 ? '0' : '') + byteVal.toString(16);
    }
  }
  return hex;
}

/** 对应 MD5Utils.md5Encode16：32 位 MD5 取第 8~23 位 */
export function md5Encode16(text: string): string {
  return md5Hex(text).substring(8, 24);
}

/* ═══════════ 绝对 URL 解析（NetworkUtils.getAbsoluteURL 的等价物） ═══════════ */

/** baseUrl 的 scheme:// 前缀；无 scheme 返回 '' */
function splitScheme(url: string): string {
  const idx = url.indexOf('://');
  if (idx <= 0) {
    return '';
  }
  return url.substring(0, idx + 3);
}

/** 消掉路径里的 "." / ".." 段（RFC 3986 remove_dot_segments 的简化实现） */
function removeDotSegments(path: string): string {
  const leading = path.startsWith('/');
  const trailing = path.endsWith('/');
  const segs = path.split('/');
  const out: string[] = [];
  for (let i = 0; i < segs.length; i++) {
    const s = segs[i];
    if (s === '..') {
      if (out.length > 0) {
        out.pop();
      }
    } else if (s !== '.' && s.length > 0) {
      out.push(s);
    }
  }
  let res: string = out.join('/');
  if (leading) {
    res = '/' + res;
  }
  if (trailing && res.length > 0) {
    res += '/';
  }
  return res;
}

/**
 * 把 url 相对 baseUrl 解析成绝对地址，等价于 `java.net.URL(URL(baseUrl), url)`。
 * 覆盖：已有 scheme、协议相对 //host、根路径 /x、相对路径 a/b、./ ../、query、fragment。
 */
export function resolveAbsoluteUrl(baseUrl: string, url: string): string {
  const rel = url.trim();
  const base = baseUrl.trim();
  if (rel.length === 0) {
    return base;
  }
  if (splitScheme(rel).length > 0) {
    return rel;
  }
  const baseScheme = splitScheme(base);
  if (baseScheme.length === 0) {
    return rel;
  }
  if (rel.startsWith('//')) {
    // 协议相对：沿用 base 的 scheme
    return baseScheme.substring(0, baseScheme.length - 2) + rel;
  }
  const restOfBase = base.substring(baseScheme.length);
  const slashInRest = restOfBase.indexOf('/');
  const authority = slashInRest < 0 ? restOfBase : restOfBase.substring(0, slashInRest);
  const basePath = slashInRest < 0 ? '' : restOfBase.substring(slashInRest);
  const qPos = basePath.search(/[?#]/);
  const basePathOnly = qPos < 0 ? basePath : basePath.substring(0, qPos);

  if (rel.startsWith('/') || rel.startsWith('?') || rel.startsWith('#')) {
    if (rel.startsWith('/')) {
      return baseScheme + authority + removeDotSegments(rel);
    }
    return baseScheme + authority + basePathOnly + rel;
  }
  const lastSlash = basePathOnly.lastIndexOf('/');
  const dir = lastSlash <= 0 ? '/' : basePathOnly.substring(0, lastSlash + 1);
  const merged = dir + rel;
  const mergedQ = merged.search(/[?#]/);
  if (mergedQ < 0) {
    return baseScheme + authority + removeDotSegments(merged);
  }
  return baseScheme + authority + removeDotSegments(merged.substring(0, mergedQ)) + merged.substring(mergedQ);
}

/** 找出 URL 里「后接 {」的那个逗号（AnalyzeUrl.paramPattern = Regex(",(?=\\{)"）的下标 */
export function findUrlParamSeparator(url: string): number {
  for (let i = 0; i < url.length; i++) {
    if (url.charAt(i) === ',' && url.charAt(i + 1) === '{') {
      return i;
    }
  }
  return -1;
}

/** 纯文本全量替换（String.replace(pattern, replacement) 的等价物，不走正则） */
function replaceAllLiteral(text: string, pattern: string, replacement: string): string {
  if (pattern.length === 0) {
    return text;
  }
  return text.split(pattern).join(replacement);
}

/** 数字左补零，等价于 printf 的 %0Nd */
function padNumber(value: number, width: number): string {
  let s: string = Math.trunc(value).toString();
  while (s.length < width) {
    s = '0' + s;
  }
  return s;
}

/* ═══════════ BookChapter ═══════════ */

export class BookChapter extends RuleVariableEntity {
  /** 章节地址。**主键**（与 bookUrl 组成复合主键） */
  url: string = '';

  /** 章节标题 */
  title: string = '';

  /** 是否是卷名 */
  isVolume: boolean = false;

  /** 目录层级，0 为顶层。入库列，默认 0 */
  tocLevel: number = 0;

  /** 用来拼接相对 url */
  baseUrl: string = '';

  /** 书籍地址。**主键**；外键 → books.bookUrl，级联删除 */
  bookUrl: string = '';

  /** 章节序号；唯一索引 (bookUrl, index) */
  index: number = 0;

  /** 是否 VIP */
  isVip: boolean = false;

  /** 是否已购买 */
  isPay: boolean = false;

  /** 音频真实 URL（Kotlin 侧 String?） */
  resourceUrl: string = '';

  /** 更新时间或其他章节附加信息（Kotlin 侧 String?） */
  tag: string = '';

  /** 本章节字数描述（Kotlin 侧 String?，是字符串） */
  wordCount: string = '';

  /** 章节起始位置（EPUB 字符偏移，Kotlin 侧 Long?） */
  start: number = 0;

  /** 章节终止位置（Kotlin 侧 Long?） */
  end: number = 0;

  /** EPUB 书籍当前章节的 fragmentId */
  startFragmentId: string = '';

  /** EPUB 书籍下一章节的 fragmentId */
  endFragmentId: string = '';

  /** 段评图标 */
  reviewImg: string = '';

  /** 标题 MD5（@Ignore，不入库） */
  titleMD5: string = '';

  private variableCache: Map<string, string> = new Map<string, string>();
  private variableCacheSource: string = '';
  private variableCacheValid: boolean = false;

  /**
   * 变量表。对应 Kotlin `by lazy { GSON.fromJsonObject(...) ?: hashMapOf() }`：
   * 惰性解析并缓存，与当前 variable 字符串绑定，variable 一变就重算。
   */
  variableMap(): Map<string, string> {
    if (!this.variableCacheValid || this.variableCacheSource !== this.variable) {
      this.variableCache = parseVariableMap(this.variable);
      this.variableCacheSource = this.variable;
      this.variableCacheValid = true;
    }
    return this.variableCache;
  }

  /** 写变量并同步缓存（Kotlin：super 写 map，然后 variable = toJson(map)） */
  putVariable(key: string, value: string): boolean {
    if (key.length === 0) {
      return false;
    }
    const map = this.variableMap();
    if (value.length > 0) {
      map.set(key, value);
    }
    this.variable = serializeVariableMap(map);
    this.variableCacheSource = this.variable;
    this.variableCacheValid = true;
    return true;
  }

  /** 章节级大变量（RuleBigDataHelp.putChapterVariable） */
  putBigVariable(key: string, value: string): void {
    BigVariableHub.putChapterVariable(this.bookUrl, this.url, key, value);
  }

  /** 章节级大变量（RuleBigDataHelp.getChapterVariable） */
  getBigVariable(key: string): string {
    return BigVariableHub.getChapterVariable(this.bookUrl, this.url, key);
  }

  /** 对应 Kotlin equals：只比 url */
  equals(other: BookChapter): boolean {
    return other.url === this.url;
  }

  /** 对应 Kotlin hashCode() = url.hashCode()（Java String 的 31 进制实现） */
  hashCode(): number {
    let h = 0;
    for (let i = 0; i < this.url.length; i++) {
      h = (h * 31 + this.url.charCodeAt(i)) | 0;
    }
    return h;
  }

  /** 复合主键拼串，对应 Kotlin primaryStr() */
  primaryStr(): string {
    return this.bookUrl + this.url;
  }

  /** 是否已有正文定位信息（区分 Kotlin 里 start == null 的语义） */
  hasLocation(): boolean {
    return this.start > 0 || this.end > 0
      || this.startFragmentId.length > 0 || this.endFragmentId.length > 0;
  }

  /**
   * 展示用标题。顺序与 legado 一致：去换行 → 繁简转换 → 逐条替换规则。
   * 规则执行失败时停用该规则（isEnabled = false），调用方拿 disabledRules 回写 DB。
   */
  getDisplayTitle(
    replaceRules: ChapterReplaceRule[] = [],
    useReplace: boolean = true,
    chineseConvert: boolean = true,
    chineseConverterType: number = CHINESE_CONVERT_NONE
  ): string {
    return this.displayTitleResult(replaceRules, useReplace, chineseConvert, chineseConverterType).title;
  }

  /** 与 getDisplayTitle 同流程，但把停用规则与出错原因一并返回 */
  displayTitleResult(
    replaceRules: ChapterReplaceRule[] = [],
    useReplace: boolean = true,
    chineseConvert: boolean = true,
    chineseConverterType: number = CHINESE_CONVERT_NONE
  ): ReplaceApplyResult {
    let displayTitle: string = this.title.replace(CHAPTER_TITLE_RN_REGEX, '');
    if (chineseConvert) {
      if (chineseConverterType === CHINESE_CONVERT_T2S) {
        displayTitle = chineseToSimplified(displayTitle);
      } else if (chineseConverterType === CHINESE_CONVERT_S2T) {
        displayTitle = chineseToTraditional(displayTitle);
      }
    }
    const result = new ReplaceApplyResult(displayTitle);
    if (!useReplace || replaceRules.length === 0) {
      return result;
    }
    for (let i = 0; i < replaceRules.length; i++) {
      const rule = replaceRules[i];
      if (rule.pattern.length === 0) {
        continue;
      }
      // legado 侧不判 isEnabled（调用方传的是已过滤的列表）；这里显式跳过，
      // 免得规则被自动停用后下一轮还生效
      if (!rule.isEnabled) {
        continue;
      }
      try {
        // P1: 用户替换规则走安全编译，高危正则跳过（原直接 new RegExp 绕过 ReDoS 闸门）
        const safeRe: RegExp | null = rule.isRegex ? safeCompile(rule.pattern, 'g') : null;
        if (rule.isRegex && safeRe === null) {
          continue;
        }
        const replaced: string = safeRe !== null
          ? displayTitle.replace(safeRe, rule.replacement)
          : replaceAllLiteral(displayTitle, rule.pattern, rule.replacement);
        // 替换成空白的规则不采用（legado: if (mDisplayTitle.isNotBlank()) displayTitle = it）
        if (replaced.trim().length > 0) {
          displayTitle = replaced;
        }
      } catch (e) {
        const err = e as Error;
        rule.isEnabled = false;
        result.disabledRules.push(rule.name);
        result.errors.push(rule.name + ': ' + err.message);
      }
    }
    result.title = displayTitle;
    return result;
  }

  /**
   * 章节的绝对 URL。卷名为空链接时回落到目录页 baseUrl；
   * URL 里可能带 `,{...}` 的请求参数尾巴（AnalyzeUrl.paramPattern），只解析逗号前的部分。
   */
  getAbsoluteURL(): string {
    if (this.url.startsWith(this.title) && this.isVolume) {
      return this.baseUrl;
    }
    const sep = findUrlParamSeparator(this.url);
    if (sep < 0) {
      return resolveAbsoluteUrl(this.baseUrl, this.url);
    }
    const before = this.url.substring(0, sep);
    const after = this.url.substring(sep + 1);
    return resolveAbsoluteUrl(this.baseUrl, before) + ',' + after;
  }

  /** 缓存导出文件名用的 16 位 MD5 */
  private ensureTitleMd5(): void {
    if (this.titleMD5.length === 0) {
      this.titleMD5 = md5Encode16(this.title);
    }
  }

  /** 导出文件的基本名，对应 Kotlin getFileName()：`%05d-<md5_16>.<suffix>` */
  getFileName(suffix: string = 'nb'): string {
    this.ensureTitleMd5();
    return padNumber(this.index, 5) + '-' + this.titleMD5 + '.' + suffix;
  }

  /** 导出字体文件名，对应 Kotlin getFontName()：`%05d-<md5_16>.ttf` */
  getFontName(): string {
    this.ensureTitleMd5();
    return padNumber(this.index, 5) + '-' + this.titleMD5 + '.ttf';
  }
}
