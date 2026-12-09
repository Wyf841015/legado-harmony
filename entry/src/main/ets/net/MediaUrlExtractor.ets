/**
 * 视频媒体地址抽取。
 *
 * 场景：视频书（BOOK_TYPE_VIDEO）的章节 url 常常不是媒体文件，而是一个播放页
 * （`https://xxx.com/play/123.html`）。上游靠「正文规则 + AnalyzeUrl.getMediaItem」
 * 拿到真实媒体地址 —— 那条路要走书源规则的 JS 求值，本工程暂不具备。
 *
 * 这里给一条不依赖 JS 的可落地路线：**抓页面 HTML，扫里面的媒体地址**。
 * 覆盖绝大多数站点：
 *   · `<video src="...">` / `<source src="...">`
 *   · 页面脚本里的 `"url":"...m3u8"` / `'file':'...mp4'`
 *   · 任意位置出现的 .m3u8/.mp4/.flv/.mkv/.webm/.mpd 链接
 *   · `//cdn.xxx/a.m3u8` 协议相对地址（按页面协议补全）
 *   · HTML 转义（&amp;）与 JSON 转义（\/）还原
 *
 * 抽不到就如实返回空数组，由调用方提示「可用浏览器打开该页」——不假装能播。
 */

import { safeCompile } from '../rule/SafeRegex';

/** 媒体扩展名（判定候选地址用） */
export const MEDIA_EXTENSIONS: string[] = [
  '.m3u8', '.mp4', '.flv', '.mkv', '.webm', '.mov', '.mpd', '.ts',
  // 音频书章节常见格式（视频页与音频页共用同一个抽取器）
  '.mp3', '.m4a', '.aac', '.flac', '.ogg', '.wav', '.opus'
];

/** 一个候选媒体地址 */
export class MediaCandidate {
  url: string = '';
  /** 来源说明：video 标签 / source 标签 / 脚本 / 裸链接 */
  from: string = '';
  /** 优先级（越小越优先） */
  priority: number = 0;

  constructor(url: string, from: string, priority: number) {
    this.url = url;
    this.from = from;
    this.priority = priority;
  }
}

/**
 * 地址是否像媒体文件。
 *
 * 注意：必须看「路径末段」的扩展名，不能用 indexOf  anywhere ——
 * `/play?id=x.mp3` 这类播放页 URL 里带 .mp3 但不是媒体直链，
 * 误判会跳过「抓页面 → 正文规则解析」链路，导致有声书播不起来。
 */
export function looksLikeMediaUrl(url: string): boolean {
  const lower: string = url.toLowerCase();
  // 去掉 query / fragment，只看路径部分
  const q: number = lower.indexOf('?');
  const f: number = lower.indexOf('#');
  let cut: number = lower.length;
  if (q >= 0) {
    cut = q;
  }
  if (f >= 0 && f < cut) {
    cut = f;
  }
  const path: string = lower.substring(0, cut);
  for (let i = 0; i < MEDIA_EXTENSIONS.length; i++) {
    if (path.endsWith(MEDIA_EXTENSIONS[i])) {
      return true;
    }
  }
  return false;
}

/** 还原转义：&amp; → &，\/ → /，&quot; → " */
function unescapeUrl(raw: string): string {
  let s: string = raw;
  s = s.split('&amp;').join('&');
  s = s.split('&quot;').join('"');
  s = s.split('&#39;').join('\'');
  s = s.split('\\/').join('/');
  s = s.split('\\u002F').join('/');
  return s.trim();
}

/** 取 base 的目录部分（去掉 query/hash，去掉最后一段） */
function dirOf(baseUrl: string): string {
  let s: string = baseUrl;
  const q: number = s.indexOf('?');
  if (q >= 0) {
    s = s.substring(0, q);
  }
  const h: number = s.indexOf('#');
  if (h >= 0) {
    s = s.substring(0, h);
  }
  const schemeEnd: number = s.indexOf('://');
  const slash: number = s.lastIndexOf('/');
  if (slash < 0 || (schemeEnd >= 0 && slash < schemeEnd + 3)) {
    return s;
  }
  return s.substring(0, slash);
}

/** 补全协议相对、根相对、以及普通相对地址（相对 base 的目录） */
function absolutize(url: string, pageUrl: string): string {
  if (url.length === 0) {
    return '';
  }
  const lower: string = url.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return url;
  }
  if (url.startsWith('//')) {
    return (pageUrl.toLowerCase().startsWith('https:') ? 'https:' : 'http:') + url;
  }
  const m: string[] = pageUrl.split('://');
  if (m.length === 2) {
    const host: string = m[1].split('/')[0];
    if (url.startsWith('/')) {
      return `${m[0]}://${host}${url}`;
    }
    // 普通相对路径：相对 base 的目录
    const dir: string = dirOf(pageUrl);
    if (dir.length > 0) {
      return `${dir}/${url}`;
    }
  }
  return '';
}

/** 用正则取第一个捕获组的所有匹配 */
function matchAllGroups(text: string, pattern: string, group: number): string[] {
  const out: string[] = [];
  // P1: 媒体 URL 提取规则走安全编译
  const re: RegExp | null = safeCompile(pattern, 'gi');
  if (re === null) {
    return out;
  }
  let m: RegExpExecArray | null = re.exec(text);
  let guard: number = 0;
  while (m !== null && guard < 500) {
    guard++;
    if (m.length > group && m[group] !== undefined) {
      out.push(m[group]);
    }
    // 零宽匹配保护，避免死循环
    if (m.index === re.lastIndex) {
      re.lastIndex++;
    }
    m = re.exec(text);
  }
  return out;
}

/**
 * 从页面 HTML 里抽取候选媒体地址。
 * @param html 页面 HTML（或含媒体地址的脚本文本）
 * @param pageUrl 页面地址（补全相对地址用）
 */
export function extractMediaCandidates(html: string, pageUrl: string): MediaCandidate[] {
  const found: MediaCandidate[] = [];
  const seen: Set<string> = new Set<string>();
  if (html.length === 0) {
    return found;
  }
  // 大页面只扫前 400KB：媒体地址都在头部脚本里，避免正则跑太久
  const text: string = html.length > 400000 ? html.substring(0, 400000) : html;

  const push = (raw: string, from: string, priority: number): void => {
    const url: string = absolutize(unescapeUrl(raw), pageUrl);
    if (url.length === 0 || !looksLikeMediaUrl(url) || seen.has(url)) {
      return;
    }
    seen.add(url);
    found.push(new MediaCandidate(url, from, priority));
  };

  // ① <video src="..."> / <video><source src="...">
  const videoSrcs: string[] = matchAllGroups(text, '<video[^>]*\\ssrc\\s*=\\s*["\']([^"\']+)["\']', 1);
  for (let i = 0; i < videoSrcs.length; i++) {
    push(videoSrcs[i], 'video 标签', 0);
  }
  const sourceSrcs: string[] = matchAllGroups(text, '<source[^>]*\\ssrc\\s*=\\s*["\']([^"\']+)["\']', 1);
  for (let i = 0; i < sourceSrcs.length; i++) {
    push(sourceSrcs[i], 'source 标签', 1);
  }

  // ② 脚本里的 "url":"xxx.m3u8" / 'file': 'xxx.mp4' / src: "..."
  const scriptKeys: string[] = ['url', 'file', 'src', 'video', 'videoUrl', 'playUrl', 'm3u8', 'source'];
  for (let k = 0; k < scriptKeys.length; k++) {
    const key: string = scriptKeys[k];
    const pattern: string = `["']?${key}["']?\\s*[:=]\\s*["']([^"']+)["']`;
    const hits: string[] = matchAllGroups(text, pattern, 1);
    for (let i = 0; i < hits.length; i++) {
      push(hits[i], '脚本变量', 2);
    }
  }

  // ③ 任意位置的裸媒体链接（兜底）—— 扩展名表必须与 MEDIA_EXTENSIONS 同源，
  //    补上音频格式（mp3/m4a/...），否则 <a href=...mp3> 这类有声书链接抽不到。
  const bare: string[] = matchAllGroups(text, '(https?:[^"\'\\s\\\\<>]+(?:\\.(?:m3u8|mp4|flv|mkv|webm|mpd|mp3|m4a|aac|flac|ogg|wav|opus))[^"\'\\s\\\\<>]*)', 1);
  for (let i = 0; i < bare.length; i++) {
    push(bare[i], '页面链接', 3);
  }
  const bareProto: string[] = matchAllGroups(text, '(["\'\\s(])(//[^"\'\\s\\\\<>]+(?:\\.(?:m3u8|mp4|flv|mp3|m4a|aac|flac|ogg|wav|opus))[^"\'\\s\\\\<>]*)', 2);
  for (let i = 0; i < bareProto.length; i++) {
    push(bareProto[i], '页面链接（协议相对）', 3);
  }

  // 按优先级排序（同优先级保持发现顺序）
  found.sort((a: MediaCandidate, b: MediaCandidate): number => a.priority - b.priority);
  return found;
}

/**
 * m3u8 主播放列表里挑一个子播放列表（多码率）。
 * 拿不到就返回空串，调用方直接用原始地址。
 */
export function pickVariantPlaylist(m3u8Text: string, baseUrl: string): string {
  if (m3u8Text.indexOf('#EXT-X-STREAM-INF') < 0) {
    return '';
  }
  const lines: string[] = m3u8Text.split('\n');
  let bandwidth: number = -1;
  let best: string = '';
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i].trim();
    if (line.length === 0) {
      continue;
    }
    if (line.startsWith('#EXT-X-STREAM-INF')) {
      const m: RegExpMatchArray | null = line.match(/BANDWIDTH=(\d+)/i);
      bandwidth = m === null ? 0 : Number(m[1]);
      continue;
    }
    if (line.startsWith('#')) {
      continue;
    }
    // 下一行的非注释行就是子播放列表地址
    if (bandwidth >= 0) {
      const resolved: string = absolutize(line, baseUrl);
      if (resolved.length > 0 && (best.length === 0 || bandwidth > 0)) {
        best = resolved;
      }
      bandwidth = -1;
    }
  }
  return best;
}
