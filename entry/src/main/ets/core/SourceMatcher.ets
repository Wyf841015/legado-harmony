/**
 * 按书籍链接匹配书源（上游 ui/association/AddToBookshelfDialog.kt 的核心逻辑）。
 *
 * 场景：扫码 / 外部链接给了一个书籍详情页地址，要在**已启用的书源**里找出能解析它的那个，
 * 才能取到书籍信息并加入书架。上游注释写得很清楚，匹配顺序是：
 *
 *   1. URL 尾部 `,{"origin":"https://xxx"}` 里**显式指定**的书源（分享链接常带这个）
 *   2. 书源 `bookSourceUrl` 的 host 与书籍 URL 的 host 相同
 *   3. 书源 `bookUrlPattern` 正则能匹配书籍 URL
 *
 * 三个都不能丢：只做 ② 会漏掉换过域名的同站源；只做 ③ 会漏掉没写 pattern 的源。
 *
 * 另一个容易踩的点：**带 `,{...}` 后缀的 URL 不能直接拿去请求**。
 * 那段 JSON 是本应用的元信息，不是站点参数，带着它发请求必然 404。
 * 所以这里同时返回剥掉后缀的 `realBookUrl`。
 */
import { safeCompile } from '../rule/SafeRegex';
import { BookSource } from './BookSource';
import { findUrlParamSeparator } from './BookChapter';

/** 匹配方式 */
export const MATCH_BY_ORIGIN_OPTION: string = 'origin-option';
export const MATCH_BY_HOST: string = 'host';
export const MATCH_BY_PATTERN: string = 'pattern';
export const MATCH_NONE: string = 'none';

/** 匹配结果 */
export class SourceMatchResult {
  /** 匹配到的书源；没匹配到时为 null */
  source: BookSource | null = null;
  /** 见 MATCH_* */
  how: string = MATCH_NONE;
  /** 剥掉 `,{...}` 元信息后缀后的真实书籍地址 */
  realBookUrl: string = '';
  /** 原始输入 */
  rawUrl: string = '';

  matched(): boolean {
    return this.source !== null;
  }

  /** 给用户看的说明 */
  describe(): string {
    if (this.source === null) {
      return '没有找到能解析这本书的书源';
    }
    const name: string = this.source.bookSourceName.length > 0
      ? this.source.bookSourceName : this.source.bookSourceUrl;
    switch (this.how) {
      case MATCH_BY_ORIGIN_OPTION:
        return `链接里指定了书源「${name}」`;
      case MATCH_BY_HOST:
        return `按域名匹配到书源「${name}」`;
      case MATCH_BY_PATTERN:
        return `按详情页规则匹配到书源「${name}」`;
      default:
        return `匹配到书源「${name}」`;
    }
  }
}

/**
 * 定位 `,{...}` 分隔符的位置，返回「用哪份文本 + 分隔符下标」。
 *
 * 有的分享链接把整段 JSON 做了 URI 编码，分隔符变成 `,%7B`，
 * 直接找字面 `{` 会找不到 —— 这时解码整串再找一次。
 * 只在**找不到字面分隔符**时才解码，避免把普通 URL 里的 %XX 误解开。
 */
class SourceOptionSplit {
  text: string = '';
  index: number = -1;
}

function locateOption(url: string): SourceOptionSplit {
  const split: SourceOptionSplit = new SourceOptionSplit();
  const raw: string = url === null || url === undefined ? '' : url.trim();
  split.text = raw;
  split.index = findUrlParamSeparator(raw);
  if (split.index < 0) {
    const decoded: string = decodeSafe(raw);
    if (decoded !== raw) {
      const idx: number = findUrlParamSeparator(decoded);
      if (idx >= 0) {
        split.text = decoded;
        split.index = idx;
      }
    }
  }
  return split;
}

/** 去掉 URL 尾部的 `,{"origin":...}` 元信息 */
export function stripUrlOption(url: string): string {
  if (url === null || url === undefined) {
    return '';
  }
  const split: SourceOptionSplit = locateOption(url);
  return (split.index >= 0 ? split.text.substring(0, split.index) : split.text).trim();
}

/**
 * 从 URL 尾部 `,{...}` 里取 `origin`（书源地址）。取不到返回空串。
 *
 * 不用 JSON.parse 直接吃整段：真实分享链接里这段 JSON 常被 URI 编码过，
 * 也可能是残缺的（用户手抄、二维码截断）。取不到就返回空，让后续按 host/pattern 兜底，
 * 不能因为这里解析失败就整体放弃。
 */
export function extractOriginOption(url: string): string {
  if (url === null || url === undefined) {
    return '';
  }
  const split: SourceOptionSplit = locateOption(url);
  if (split.index < 0) {
    return '';
  }
  const raw: string = split.text.substring(split.index + 1).trim();
  if (raw.length === 0) {
    return '';
  }
  // 先按原文试，再按解码后试（有的分享链接把 JSON 整体编码了）
  const candidates: string[] = [raw, decodeSafe(raw)];
  for (let i = 0; i < candidates.length; i++) {
    const text: string = candidates[i];
    try {
      const parsed: Record<string, string> = JSON.parse(text) as Record<string, string>;
      const origin: string = parsed.origin === undefined ? '' : parsed.origin;
      if (typeof origin === 'string' && origin.trim().length > 0) {
        return origin.trim();
      }
    } catch (raw2) {
      // 换下一种形态再试
    }
  }
  // JSON 解析不出来时退回正则兜底（残缺 JSON 也能捞到 origin）
  const m: RegExpMatchArray | null = raw.match(/"origin"\s*:\s*"([^"]+)"/);
  return m !== null && m.length > 1 ? m[1].trim() : '';
}

function decodeSafe(text: string): string {
  try {
    return decodeURIComponent(text);
  } catch (raw) {
    return text;
  }
}

/** 取 scheme://host（忽略端口差异之外的一切） */
export function baseUrlOf(url: string): string {
  const clean: string = stripUrlOption(url);
  const m: RegExpMatchArray | null = clean.match(/^(https?:\/\/[^/?#]+)/i);
  if (m !== null && m.length > 1) {
    return m[1].toLowerCase();
  }
  return '';
}

/** 两个 URL 是否同源（scheme+host 相同） */
export function sameHost(a: string, b: string): boolean {
  const ba: string = baseUrlOf(a);
  const bb: string = baseUrlOf(b);
  return ba.length > 0 && ba === bb;
}

/**
 * 书源能否解析这个 URL（三段匹配，按上游顺序）。
 *
 * @param sources 已启用的书源
 * @param bookUrl 书籍详情页地址（可能带 ,{...} 后缀）
 */
export function matchSourceForUrl(sources: BookSource[], bookUrl: string): SourceMatchResult {
  const result: SourceMatchResult = new SourceMatchResult();
  const raw: string = bookUrl === null || bookUrl === undefined ? '' : bookUrl.trim();
  result.rawUrl = raw;
  result.realBookUrl = stripUrlOption(raw);
  if (result.realBookUrl.length === 0) {
    return result;
  }

  // ① 链接里显式指定的书源
  const origin: string = extractOriginOption(raw);
  if (origin.length > 0) {
    for (let i = 0; i < sources.length; i++) {
      if (sources[i].bookSourceUrl === origin) {
        result.source = sources[i];
        result.how = MATCH_BY_ORIGIN_OPTION;
        return result;
      }
    }
  }

  // ② 书源地址的 host 与书籍 URL 的 host 相同
  const targetBase: string = baseUrlOf(result.realBookUrl);
  if (targetBase.length > 0) {
    for (let i = 0; i < sources.length; i++) {
      if (baseUrlOf(sources[i].bookSourceUrl) === targetBase) {
        result.source = sources[i];
        result.how = MATCH_BY_HOST;
        return result;
      }
    }
  }

  // ③ 用书源的详情页正则匹配
  for (let i = 0; i < sources.length; i++) {
    const s: BookSource = sources[i];
    const pattern: string = s.bookUrlPattern === null || s.bookUrlPattern === undefined
      ? '' : s.bookUrlPattern.trim();
    if (pattern.length === 0) {
      continue;
    }
    if (matchesPattern(result.realBookUrl, pattern)) {
      result.source = s;
      result.how = MATCH_BY_PATTERN;
      return result;
    }
  }
  return result;
}

/**
 * 正则匹配（书源里的 pattern 是用户写的，写错了 new RegExp 会抛）。
 * 单个源的正则坏掉不能影响其他源，所以每处单独 try。
 */
export function matchesPattern(url: string, pattern: string): boolean {
  if (url.length === 0 || pattern.length === 0) {
    return false;
  }
  // P1: 书源匹配规则走安全编译
  const re: RegExp | null = safeCompile(pattern);
  return re !== null && re.test(url);
}

/** 这个 URL 看起来能不能当书籍地址用（http/https） */
export function looksLikeBookUrl(url: string): boolean {
  const clean: string = stripUrlOption(url).toLowerCase();
  return clean.startsWith('http://') || clean.startsWith('https://');
}
