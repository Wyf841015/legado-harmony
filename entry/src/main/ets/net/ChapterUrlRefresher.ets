/**
 * 文字章节直链「签名/时间戳过期」重解析。
 *
 * 背景：
 *   很多书源的 chapter.url 是带签名的时效直链（?sign=...&timestamp=... 或
 *   ?auth_key=...&t=...），刷新目录时写死进 chapters.url。过几小时/几天后
 *   签名过期，服务端返回 403 或空正文 —— 用户看到「昨天能读，今天不行」。
 *
 * 修法（照搬 net/AudioUrlRefresher.ets 的音频版成功经验）：
 *   请求失败或正文为空时，用 chapter.baseUrl（当初抓目录的接口地址）重新
 *   请求目录、跑 ruleToc 解析，按 index/标题对齐取该章最新直链，再重试一次。
 *
 * 边界：
 *   · 只对「章节 URL 看起来是时效直链」的章做重解析（含 sign/timestamp/token/
 *     auth_key/expires 等参数），避免对普通章无谓重拉目录。
 *   · 按 index 优先、标题兜底对齐；对齐不上就放弃，不猜。
 *   · 尽力而为：任何一步失败返回空串，由调用方按原样报错。
 */
import { BookSource } from '../core/BookSource';
import { BookChapter } from '../core/BookChapter';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { HttpClient, StrResponse, DEFAULT_USER_AGENT } from './HttpClient';
import { BookInfoViewModel } from '../viewmodel/BookInfoViewModel';

const TAG: string = '[ChapterUrlRefresher]';

/** 时效 URL 的 query 参数特征（小写匹配） */
const TIME_SENSITIVE_PARAMS: string[] = [
  'sign', 'signature', 'timestamp', 'time', 't', 'token', 'auth_key', 'authkey',
  'auth', 'expires', 'expire', 'deadline', 'key', 'nonce', 'access_token', 'st', 'e',
  'ts', '_tk', 'k', 's', 'v', 'hash', 'md5', 'salt', 'secret',
];

/** 时效 URL 的路径段特征（如 /auth/<hash>/<id>/chapter） */
const TIME_SENSITIVE_PATHS: string[] = [
  '/auth/', '/sign/', '/token/', '/expire', '/timestamp/', '/signature/',
];

/**
 * URL 是否看起来带时效签名（query 参数 or 路径段）。
 * 先剥离 AnalyzeUrl 的 `{…}` 选项段，避免 body/headers 里的 JSON 干扰判断。
 */
export function looksTimeSensitive(url: string): boolean {
  let clean: string = url;
  const brace: number = clean.indexOf('{');
  if (brace >= 0) {
    clean = clean.substring(0, brace);
  }
  const lower: string = clean.toLowerCase();
  // 路径段特征
  for (const seg of TIME_SENSITIVE_PATHS) {
    if (lower.indexOf(seg) >= 0) {
      return true;
    }
  }
  // query 参数特征
  const q: number = lower.indexOf('?');
  if (q < 0) {
    return false;
  }
  const query: string = lower.substring(q + 1);
  for (const key of TIME_SENSITIVE_PARAMS) {
    if (query.indexOf(key + '=') === 0 || query.indexOf('&' + key + '=') >= 0) {
      return true;
    }
  }
  return false;
}

export class ChapterRefreshResult {
  url: string = '';
  reason: string = '';

  constructor(url: string, reason: string) {
    this.url = url;
    this.reason = reason;
  }
}

/**
 * 用目录接口重新解析指定章节的最新直链。
 *
 * @param source        书源（ruleToc / header / cookie）
 * @param tocBaseUrl    章节的 baseUrl，即当初抓目录的接口地址
 * @param bookName      书名（buildAnalyzer 变量）
 * @param bookAuthor    作者
 * @param bookUrl       书 URL
 * @param chapterIndex  目标章节下标
 * @param chapterTitle  目标章节标题（目录顺序变化时的兜底匹配）
 * @param headers       请求头（复用，避免重复拼）
 */
export async function refreshChapterUrl(source: BookSource | null, tocBaseUrl: string,
  bookName: string, bookAuthor: string, bookUrl: string, chapterIndex: number,
  chapterTitle: string, headers: Map<string, string>): Promise<ChapterRefreshResult> {
  if (source === null || tocBaseUrl.length === 0) {
    return new ChapterRefreshResult('', '缺少书源或目录地址');
  }
  try {
    const resp: StrResponse = await HttpClient.get(tocBaseUrl, headers);
    if (!resp.ok || resp.body.length === 0) {
      return new ChapterRefreshResult('', `目录请求失败 code=${resp.code}`);
    }
    const pageUrl: string = resp.finalUrl.length > 0 ? resp.finalUrl : tocBaseUrl;
    const analyzer: AnalyzeRule = BookInfoViewModel.buildAnalyzer(resp.body, pageUrl, source,
      bookName, bookAuthor, bookUrl);
    const chapters: BookChapter[] = await BookInfoViewModel.parseChapters(analyzer,
      source.ruleToc, bookUrl, pageUrl);
    if (chapters.length === 0) {
      return new ChapterRefreshResult('', '目录解析出 0 章');
    }
    let fresh: BookChapter | null = null;
    if (chapterIndex >= 0 && chapterIndex < chapters.length) {
      fresh = chapters[chapterIndex];
    }
    if (fresh === null && chapterTitle.length > 0) {
      for (let i = 0; i < chapters.length; i++) {
        if (chapters[i].title === chapterTitle) {
          fresh = chapters[i];
          break;
        }
      }
    }
    if (fresh === null) {
      return new ChapterRefreshResult('', '目录里找不到对应章节');
    }
    const newUrl: string = fresh.getAbsoluteURL();
    if (newUrl.length === 0 || newUrl === tocBaseUrl) {
      return new ChapterRefreshResult('', '重解析未得到新地址');
    }
    console.info(`${TAG} index=${chapterIndex} 重解析新直链 ${newUrl.substring(0, 120)}`);
    return new ChapterRefreshResult(newUrl, '');
  } catch (e) {
    return new ChapterRefreshResult('', `重解析异常：${e}`);
  }
}
