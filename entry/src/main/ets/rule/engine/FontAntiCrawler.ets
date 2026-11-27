/**
 * 字体反爬适配层（迁移自上游书源 JS 手工用法：java.queryTTF(url) + 双字体映射）。
 *
 * 迁移来源：legado-with-MD3 app/src/main/java/io/legado/app/help/JsExtensions.kt 的
 * queryTTF / queryBase64TTF（GPL-3.0）+ app/model/analyzeRule/QueryTTF.java。
 * 上游把字体解析做成 QueryTTF 实例交给书源 JS 自己手工映射；本工程 TtfDecoder.ets
 * 已把解析/签名/映射全部完成（buildDecodeMap / decodeTextWithReference），本文件只做
 * 「获取 → 缓存 → 一键还原」的适配层，并给 AnalyzeRule 提供可选注入的解码钩子。
 *
 * 字体来源（spec 三态，与上游 queryTTF 的自动判断对齐）：
 *   · data:font/ttf;base64,xxx 或纯 base64 → 直接解码（书源 CSS 里内嵌字体的常见形态）
 *   · file://path 或绝对路径 → FileUtils.readBytes（沙箱内已下载的字体）
 *   · http(s):// URL → 一期不支持（HttpClient 只出 string，二进制会被字符集解码搞坏；
 *     等 HttpClient 提供字节接口后在 fetchFontBytes 里补一个分支，其余代码不动）
 *
 * 与上游的语义差异（有意为之）：
 *   · 上游 AppCacheManager 把 QueryTTF 持久化到磁盘；这里用进程内 Map（key = SHA-256(spec)
 *     + 参考字体），映射构建是纯 CPU（几 ms~几十 ms），重启后重建的成本可忽略。
 *   · 上游书源 JS 手工遍历 unicodeToGlyph 做映射；这里 makeDecoder 直接返回可塞进
 *     AnalyzeRule.textDecoder 的闭包，书源/调用方一行接入，不暴露内部结构。
 *   · 失败一律降级：解析不出字体、参考字体缺失、映射覆盖率 0 —— 都返回 null 或原文，
 *     宁可正文乱码也不让阅读流程崩（与 TtfDecoder 头注释「不把异常漏进书源解析流程」同口径）。
 */

import { TtfDecoder, TtfDecodeMap, TtfParseResult } from '../TtfDecoder';
import { FileUtils } from '../../utils/FileUtils';
import { Crypto } from '../../utils/Crypto';

/** AnalyzeRule.textDecoder 的钩子形态：正文进 → 还原文本出 */
export type TextDecoderHook = (text: string) => string;

/** 一份字体（乱码+参考）的映射缓存条目 */
class FontMapCacheEntry {
  map: TtfDecodeMap;
  builtAt: number;
  constructor(map: TtfDecodeMap) {
    this.map = map;
    this.builtAt = Date.now();
  }
}

/** PUA 区间（Private Use Area）BMP 段：U+E000 ~ U+F8FF */
const PUA_START: number = 0xE000;
const PUA_END: number = 0xF8FF;
/** PUA 占比达到该值才值得跑一次反查（正文里几个 PUA 字符不值得建映射） */
export const DEFAULT_MIN_PUA_RATIO: number = 0.02;
/** 进程内映射缓存上限（LRU 语义：超限删最旧的） */
const MAX_CACHE_ENTRIES: number = 8;

export class FontAntiCrawler {
  /** key = sha256(fontSpec)+'|'+sha256(refSpec) → 映射 */
  private static cache: Map<string, FontMapCacheEntry> = new Map<string, FontMapCacheEntry>();

  /* ─────────────── 字体获取 ─────────────── */

  /** 按三态 spec 取字体字节；失败返回 null（不抛，调用方据此降级） */
  static async fetchFontBytes(spec: string): Promise<Uint8Array | null> {
    if (spec === null || spec === undefined) {
      return null;
    }
    const clean: string = spec.trim();
    if (clean.length === 0) {
      return null;
    }
    try {
      // ① data URI：data:font/ttf;base64,xxx（逗号后是 base64）
      const dataIdx: number = clean.indexOf('base64,');
      if (clean.startsWith('data:') && dataIdx > 0) {
        return TtfDecoder.base64ToBytes(clean.slice(dataIdx + 'base64,'.length));
      }
      // ② http(s) URL：一期不支持（HttpClient 只有 string 出口，见文件头说明）
      if (clean.startsWith('http://') || clean.startsWith('https://')) {
        // 明确告警，避免正文永久乱码却无从定位（P2）
        console.warn('[FontAntiCrawler] 远程字体 URL 一期未支持，反爬跳过: ' + clean.substring(0, 80));
        return null;
      }
      // ③ 本地文件：file:// 前缀剥掉，或直接当路径
      let path: string = clean;
      if (path.startsWith('file://')) {
        path = path.slice('file://'.length);
      }
      if (!(await FileUtils.exist(path))) {
        return null;
      }
      const bytes: Uint8Array = await FileUtils.readBytes(path);
      return bytes.length > 0 ? bytes : null;
    } catch (e) {
      return null;
    }
  }

  /** base64 快捷通道（书源 JS 拿到内嵌字体直接传 base64 串，不必自己拼 data:） */
  static fromBase64(b64: string): TtfParseResult {
    return TtfDecoder.fromBase64(b64);
  }

  /* ─────────────── 判定：要不要跑 ─────────────── */

  /**
   * PUA 字符占比是否达到阈值（默认 2%）。正文全是正常字符时直接跳过反查，
   * 避免「为几个未映射字符建一份映射」的开销。
   */
  static needsDecode(text: string, minRatio: number = DEFAULT_MIN_PUA_RATIO): boolean {
    if (text === null || text === undefined || text.length === 0) {
      return false;
    }
    let pua: number = 0;
    for (let i = 0; i < text.length; i++) {
      const cp: number = text.charCodeAt(i);
      if (cp >= PUA_START && cp <= PUA_END) {
        pua++;
      }
    }
    if (pua === 0) {
      return false;
    }
    return pua / text.length >= minRatio;
  }

  /* ─────────────── 映射构建与缓存 ─────────────── */

  private static cacheKey(fontSpec: string, refSpec: string, blankAsSpace: boolean): string {
    const f: string = Crypto.digestHex('SHA-256', fontSpec);
    const r: string = Crypto.digestHex('SHA-256', refSpec);
    return f + '|' + r + (blankAsSpace ? '|b' : '');
  }

  /** 拿映射（带缓存）；任何一步失败返回 null */
  static async ensureMap(
    fontSpec: string,
    refSpec: string,
    blankAsSpace: boolean = false
  ): Promise<TtfDecodeMap | null> {
    if (fontSpec === null || refSpec === null || fontSpec.length === 0 || refSpec.length === 0) {
      return null;
    }
    const key: string = FontAntiCrawler.cacheKey(fontSpec, refSpec, blankAsSpace);
    const hit: FontMapCacheEntry | undefined = FontAntiCrawler.cache.get(key);
    if (hit !== undefined) {
      return hit.map;
    }
    const fontBytes: Uint8Array | null = await FontAntiCrawler.fetchFontBytes(fontSpec);
    if (fontBytes === null) {
      return null;
    }
    const refBytes: Uint8Array | null = await FontAntiCrawler.fetchFontBytes(refSpec);
    if (refBytes === null) {
      return null;
    }
    const scrambled: TtfParseResult = TtfDecoder.parse(fontBytes);
    const reference: TtfParseResult = TtfDecoder.parse(refBytes);
    if (!scrambled.ok || !reference.ok || scrambled.decoder === null || reference.decoder === null) {
      return null;
    }
    const map: TtfDecodeMap = scrambled.decoder.buildDecodeMap(reference.decoder, blankAsSpace);
    if (map === null || map.size() === 0) {
      return null;
    }
    // LRU 语义：超限删最旧
    if (FontAntiCrawler.cache.size >= MAX_CACHE_ENTRIES) {
      let oldestKey: string = '';
      let oldestAt: number = Number.MAX_SAFE_INTEGER;
      FontAntiCrawler.cache.forEach((entry: FontMapCacheEntry, k: string) => {
        if (entry.builtAt < oldestAt) {
          oldestAt = entry.builtAt;
          oldestKey = k;
        }
      });
      if (oldestKey.length > 0) {
        FontAntiCrawler.cache.delete(oldestKey);
      }
    }
    FontAntiCrawler.cache.set(key, new FontMapCacheEntry(map));
    return map;
  }

  /** 测试/换源时清缓存 */
  static clearCache(): void {
    FontAntiCrawler.cache.clear();
  }

  /* ─────────────── 一键还原 ─────────────── */

  /**
   * 一站式还原：取字体 → 建映射 → 逐字符替换。任何失败原样返回入参文本（降级不抛）。
   * keepUnmapped 固定 true：未映射字符保留原样（宁可乱码也不吞字）。
   */
  static async decodeText(
    text: string,
    fontSpec: string,
    refSpec: string,
    blankAsSpace: boolean = false
  ): Promise<string> {
    if (text === null || text === undefined || text.length === 0) {
      return text === null || text === undefined ? '' : text;
    }
    const map: TtfDecodeMap | null = await FontAntiCrawler.ensureMap(fontSpec, refSpec, blankAsSpace);
    if (map === null) {
      return text;
    }
    return map.decodeText(text, true);
  }

  /**
   * 造一个可直接赋给 AnalyzeRule.textDecoder 的钩子（这就是「可选注入」的胶水）。
   * 返回 null = 字体/映射不可用，调用方不要注入（AnalyzeRule.textDecoder 保持 null 即关）。
   * 钩子内部自带 needsDecode 短路 + try/catch：正文没 PUA 或映射挂掉都原样返回。
   */
  static async makeDecoder(
    fontSpec: string,
    refSpec: string,
    blankAsSpace: boolean = false,
    minRatio: number = DEFAULT_MIN_PUA_RATIO
  ): Promise<TextDecoderHook | null> {
    const map: TtfDecodeMap | null = await FontAntiCrawler.ensureMap(fontSpec, refSpec, blankAsSpace);
    if (map === null) {
      return null;
    }
    const frozenMap: TtfDecodeMap = map;
    const threshold: number = minRatio;
    return (text: string): string => {
      if (text === null || text === undefined || text.length === 0) {
        return text === null || text === undefined ? '' : text;
      }
      if (!FontAntiCrawler.needsDecode(text, threshold)) {
        return text;
      }
      try {
        return frozenMap.decodeText(text, true);
      } catch (e) {
        return text;
      }
    };
  }
}
