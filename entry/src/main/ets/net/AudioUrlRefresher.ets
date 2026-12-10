/**
 * 音频章节直链「签名过期」重解析。
 *
 * 背景（2026-12-10 真机）：
 *   喜马拉雅一类有声书源的 ruleToc.chapterUrl 取的是 playPathAacv / playUrl 系列字段，
 *   这些是**带签名的时效直链**（vod.xmcdn.com/...?sign=...&timestamp=...），
 *   刷新目录时写死进 chapters.url。签名几小时后就过期，再播时服务端返回
 *   403 + HTML，AVPlayer 探测到非音频容器 →
 *   `Unsupported Format: CONTAINER_ERR`，用户看到「昨天还能听，今天不能听」。
 *
 * 修法：播放失败时用 chapter.baseUrl（保存的**目录接口地址**）重新请求一次
 *   目录，跑 ruleToc 解析出该章最新直链。新签名通常有效，静默重播即可。
 *
 * 边界：
 *   · 只对「原本是媒体直链（looksLikeMediaUrl）」的章做重解析 ——
 *     动态接口/网页章本来就走抓页面解析链路，不在这里处理。
 *   · 按 index 对齐章节；对齐不上（源改了目录顺序）就放弃，不猜。
 *   · 这是**尽力而为**的兜底：任何一步失败都返回空串，由调用方按原样报错。
 */
import { BookSource } from '../core/BookSource';
import { HttpClient, StrResponse } from './HttpClient';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { BookChapter } from '../core/BookChapter';
import { BookInfoViewModel } from '../viewmodel/BookInfoViewModel';
import { looksLikeMediaUrl } from './MediaUrlExtractor';

const TAG: string = '[AudioUrlRefresher]';

/** 重解析结果 */
export class AudioRefreshResult {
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
 * @param source      书源（提供 ruleToc / header / cookie）
 * @param tocBaseUrl  章节的 baseUrl，即当初抓目录的接口地址
 * @param bookName    书名（buildAnalyzer 变量）
 * @param bookAuthor  作者
 * @param bookUrl     书 URL
 * @param chapterIndex 目标章节下标
 * @param chapterTitle 目标章节标题（用于目录顺序变化时的兜底匹配）
 * @param headers     播放用的 header（含 Referer/Cookie），复用避免重复拼
 */
export async function refreshAudioUrl(source: BookSource | null, tocBaseUrl: string,
  bookName: string, bookAuthor: string, bookUrl: string, chapterIndex: number,
  chapterTitle: string, headers: Map<string, string>): Promise<AudioRefreshResult> {
  if (source === null || tocBaseUrl.length === 0) {
    return new AudioRefreshResult('', '缺少书源或目录地址');
  }
  try {
    const resp: StrResponse = await HttpClient.get(tocBaseUrl, headers);
    if (!resp.ok || resp.body.length === 0) {
      return new AudioRefreshResult('', `目录请求失败 code=${resp.code}`);
    }
    const pageUrl: string = resp.finalUrl.length > 0 ? resp.finalUrl : tocBaseUrl;
    const analyzer: AnalyzeRule = BookInfoViewModel.buildAnalyzer(resp.body, pageUrl, source,
      bookName, bookAuthor, bookUrl);
    const chapters: BookChapter[] = await BookInfoViewModel.parseChapters(analyzer,
      source.ruleToc, bookUrl, pageUrl);
    if (chapters.length === 0) {
      return new AudioRefreshResult('', '目录解析出 0 章');
    }
    // 优先按 index 对齐；index 越界时退回按标题找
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
      return new AudioRefreshResult('', '目录里找不到对应章节');
    }
    if (!looksLikeMediaUrl(fresh.url)) {
      return new AudioRefreshResult('', '重解析结果不是媒体直链');
    }
    console.info(`${TAG} index=${chapterIndex} 重解析新直链 ${fresh.url.substring(0, 120)}`);
    return new AudioRefreshResult(fresh.url, '');
  } catch (e) {
    return new AudioRefreshResult('', `重解析异常：${e}`);
  }
}
