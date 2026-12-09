/**
 * 有声书源：播放地址解析器。
 *
 * 对齐 legado 上游 AudioPlay.loadPlayUrl() 的权威语义：
 *   · 音频章节的「正文」就是播放地址 —— 必须走书源 ruleContent.content 解析，
 *     而不是直接拿 chapter.url（那往往是播放页/API，不是媒体文件）。
 *   · 歌词来自 ruleContent.subContent 的取值，写进 chapter 的 `lyric` 变量
 *     （上游 BookContent.analyzeContent：`bookChapter.putVariable("lyric", subContent)`）。
 *   · 音频/视频的正文不做 HTML 净化（上游 `!book.isAudio && !book.isVideo` 才格式化）。
 *
 * 本模块只做「规则 → 地址/歌词」的纯解析，不发起 HTTP：页面负责取章节页 HTML，
 * 再调本模块；这样规则逻辑能在 Node 单测里用真实书源规则断言。
 *
 * 用法（AudioPlayPage）：
 *   1. chapter.url 直接就是媒体文件 → 直接播（现有快速路径）
 *   2. 否则抓 chapter.url 的 HTML → resolveFromHtml(html, url, source, chapter, book)
 *      → result.playUrl 播放；result.lyric 已写入 chapter.variable
 *   3. 解析不出 → 再降级到通用 HTML 媒体地址抽取（MediaUrlExtractor）
 */
import { BookSource } from '../core/BookSource';
import { Book } from '../core/Book';
import { BookChapter } from '../core/BookChapter';
import { AnalyzeRule, RuleVariableStore } from '../rule/engine/AnalyzeRule';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { injectSourceContext } from '../rule/engine/SourceContext';
import { JsObjects } from '../rule/js/JsObjects';

/** 一次解析的产物 */
export class AudioResolveResult {
  /** 播放地址（已补绝对地址）；空串 = 规则没取到 */
  playUrl: string = '';
  /** 歌词文本（来自 subContent）；空串 = 没有 */
  lyric: string = '';
}

/** 地址是否是 http(s) 绝对地址 */
function isAbsoluteHttp(url: string): boolean {
  const lower: string = url.toLowerCase();
  return lower.startsWith('http://') || lower.startsWith('https://');
}

/**
 * 用书源正文规则从章节页 HTML 解析播放地址 + 歌词。
 *
 * @param html     章节页响应体（或含播放地址的脚本文本）
 * @param pageUrl  章节页地址（相对地址补全基准）
 * @param source   书源
 * @param chapter  章节（歌词写回它的 variable）
 * @param book     书籍（供 @js 里的 book.* 使用；可为 null）
 * @param ruleOverride 可选：覆盖 ruleContent.content（测试/特殊场景用）；空串用书源默认
 */
export function resolveFromHtml(html: string, pageUrl: string, source: BookSource,
  chapter: BookChapter, book: Book | null, ruleOverride: string = ''): AudioResolveResult {
  const out = new AudioResolveResult();
  if (html.length === 0 || pageUrl.length === 0) {
    return out;
  }
  const rule: string = ruleOverride.length > 0
    ? ruleOverride.trim()
    : (source.ruleContent === null || source.ruleContent === undefined
      ? '' : source.ruleContent.content.trim());
  if (rule.length === 0) {
    return out;
  }

  try {
    const analyzer = new AnalyzeRule(SHARED_JS_EVALUATOR);
    analyzer.setVariableStore(chapter as RuleVariableStore);
    injectSourceContext(analyzer, source);
    JsObjects.inject(analyzer, source, book, chapter);
    analyzer.setContent(html, pageUrl);

    // 播放地址：音频源正文规则取到的就是 URL，不做 HTML 净化
    let raw: string = analyzer.getString(rule).trim();
    if (raw.length > 0) {
      // 规则没匹配到时 getString 可能兜底返回整页 HTML 或标签片段 → 不当作播放地址。
      // 播放地址绝不会带 HTML 标签，所以见到常见标签即判失败（比只查 <!doctype 更稳）。
      const head: string = raw.substring(0, 300).toLowerCase();
      const looksLikeHtml: boolean = head.indexOf('<!doctype') >= 0 || head.indexOf('<html') >= 0
        || head.indexOf('<body') >= 0 || head.indexOf('<div') >= 0
        || head.indexOf('<script') >= 0 || head.indexOf('<audio') >= 0;
      if (!looksLikeHtml) {
        out.playUrl = isAbsoluteHttp(raw) ? raw : analyzer.getAbsoluteUrl(raw);
      }
    }

    // 歌词：subContent 规则取值 → 写进 chapter.variable["lyric"]
    const subRule: string = (source.ruleContent === null || source.ruleContent === undefined
      || source.ruleContent.subContent === null
      || source.ruleContent.subContent === undefined)
      ? '' : source.ruleContent.subContent.trim();
    if (subRule.length > 0) {
      let lyric: string = analyzer.getString(subRule).trim();
      if (lyric.length > 0 && (lyric.toLowerCase().startsWith('http://')
        || lyric.toLowerCase().startsWith('https://'))) {
        // subContent 给的是歌词文件地址时，本模块不抓正文（保持纯解析），
        // 地址本身作为歌词文本交回，由调用方决定是否再取。
      }
      if (lyric.length > 0) {
        chapter.putVariable('lyric', lyric);
        out.lyric = lyric;
      }
    }
  } catch (e) {
    // 规则求值失败不抛给播放器：返回空，让上层走通用抽取兜底
    out.playUrl = '';
  }
  return out;
}
