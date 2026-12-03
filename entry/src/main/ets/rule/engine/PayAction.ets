/**
 * `ruleContent.payAction` —— 书源付费/购买操作。
 *
 * ## 上游语义（MangaReaderActionRepository.payCurrentChapter + ReaderChapterInput.isPayable）
 *
 * **什么时候可付**：
 * ```
 * !book.isLocal && payAction 非空 && chapter.isVip && !chapter.isPay
 * ```
 *
 * **执行**：以 `baseUrl = chapter.url` 跑 `payAction` 这段 JS（绑定里有 source/book/chapter），
 * 按返回值分三种：
 *   · 是**绝对地址** → 打开那个地址（通常是要用户去网页登录/付款）；
 *   · 是 **true** → 视为已购买：删掉该章缓存内容 + 重拉目录（章节的 isPay 会变成 true）；
 *   · 其它 → 失败，把返回值写进错误信息。
 *
 * 这里只做**判定与执行**（纯逻辑，可单测）；打开网页 / 重拉目录由调用方按结果做。
 */

import { Book } from '../../core/Book';
import { BookChapter } from '../../core/BookChapter';
import { BookSource } from '../../core/BookSource';
import { AnalyzeRule } from './AnalyzeRule';
import { injectSourceContext } from './SourceContext';
import { SHARED_JS_EVALUATOR } from '../js/JsEvaluatorAdapter';
import { JsObjects } from '../js/JsObjects';

export enum PayKind {
  /** 不可付 / 没有可执行的动作 */
  NONE = 'none',
  /** 结果是要打开的地址（登录/付款页） */
  OPEN_URL = 'openUrl',
  /** 返回 true：已购买，需要重拉目录 */
  REFRESHED = 'refreshed',
  /** 执行失败或返回值无法识别 */
  FAILED = 'failed',
}

export class PayOutcome {
  kind: PayKind = PayKind.NONE;
  /** OPEN_URL 时有值 */
  url: string = '';
  /** FAILED 时的说明（直接给用户看） */
  message: string = '';
}

export class PayAction {
  /** 该书源配的 payAction 脚本（剥掉可选的 `@js:` 前缀）；没配返回空串 */
  static ruleOf(source: BookSource | null): string {
    if (source === null) {
      return '';
    }
    const raw: string = source.getContentRule().payAction.trim();
    if (raw.startsWith('@js:')) {
      return raw.substring(4).trim();
    }
    return raw;
  }

  /** 上游 `ReaderChapterInput.isPayable` 的判定 */
  static isPayable(book: Book | null, source: BookSource | null, chapter: BookChapter | null): boolean {
    if (book === null || source === null || chapter === null) {
      return false;
    }
    if (book.isLocal()) {
      return false;
    }
    if (PayAction.ruleOf(source).length === 0) {
      return false;
    }
    return chapter.isVip && !chapter.isPay;
  }

  /**
   * 执行 payAction。
   *
   * 不抛异常：所有失败都落在 `PayOutcome.kind = FAILED` 并带可展示的说明。
   */
  static run(source: BookSource | null, book: Book | null, chapter: BookChapter | null): PayOutcome {
    const outcome: PayOutcome = new PayOutcome();
    if (source === null || chapter === null) {
      outcome.kind = PayKind.FAILED;
      outcome.message = '书源或章节缺失';
      return outcome;
    }
    const script: string = PayAction.ruleOf(source);
    if (script.length === 0) {
      outcome.kind = PayKind.NONE;
      outcome.message = '该书源没有配置付费操作';
      return outcome;
    }
    const analyzer: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
    try {
      analyzer.setRuleName(source.bookSourceName);
      injectSourceContext(analyzer, source);
      JsObjects.inject(analyzer, source, book, chapter);
      const base: string = chapter.url.length > 0 ? chapter.url
        : (book === null ? source.bookSourceUrl : book.bookUrl);
      analyzer.setBaseUrl(base);
    } catch (raw) {
      outcome.kind = PayKind.FAILED;
      outcome.message = '付费规则初始化失败：' + PayAction.reasonOf(raw);
      return outcome;
    }
    let text: string = '';
    try {
      text = analyzer.evalJS(script).trim();
    } catch (raw) {
      outcome.kind = PayKind.FAILED;
      outcome.message = '付费规则执行失败：' + PayAction.reasonOf(raw);
      return outcome;
    }
    if (PayAction.isAbsoluteUrl(text)) {
      outcome.kind = PayKind.OPEN_URL;
      outcome.url = text;
      return outcome;
    }
    if (text.toLowerCase() === 'true') {
      outcome.kind = PayKind.REFRESHED;
      return outcome;
    }
    outcome.kind = PayKind.FAILED;
    outcome.message = text.length === 0
      ? '付费规则没有返回结果'
      : `付费规则返回了无法识别的结果：${text}`;
    return outcome;
  }

  private static isAbsoluteUrl(text: string): boolean {
    const lower: string = text.toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }

  private static reasonOf(raw: ESObject): string {
    const err: Error = raw as Error;
    const message: string = err !== null && err !== undefined && err.message ? err.message : `${raw}`;
    return message;
  }
}
