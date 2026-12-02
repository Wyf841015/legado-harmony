/**
 * `bookSource.eventListener` + `ruleContent.callBackJs` —— 书源事件回调。
 *
 * ## 上游语义（SourceCallBack.kt）
 *
 * 只有 **`eventListener == true`** 且 `callBackJs` **非空** 时才派发。脚本绑定：
 * ```
 * event   —— 事件名（addBookShelf / startRead / clickAuthor … 共 20 来个）
 * result  —— 与该事件相关的值（可能为 null）
 * book    —— 当前书（可能为 null）
 * chapter —— 当前章节（可能为 null）
 * java    —— SourceLoginJsExtensions（登录/浏览器相关能力）
 * ```
 * 返回值语义（`callBackBtn`）：返回 **true** 表示"脚本接管了"，调用方**不执行**默认动作；
 * 其它值（含空）照常执行默认动作。
 *
 * ## 本工程的实现范围（诚实标注）
 *
 * * 已实现：判定（eventListener + callBackJs）、绑定注入（event/result/book/chapter）、
 *   返回值判定、超时兜底（脚本自身由解释器限步，这里再加一道 try/catch）。
 * * **未实现：`java` 绑定**。上游脚本里的 `java.login()` / `java.open()` / `java.startBrowser()`
 *   这些登录能力本工程没有（没有按书源的登录会话子系统）。脚本若调它们会抛
 *   「无法读取…的属性」，被这里捕获后按"未接管"处理 —— 默认动作照常执行，不会卡死。
 *   能用纯 `java.put/java.get/java.ajax/java.getCookie` 完成逻辑的回调脚本不受影响。
 * * 已挂钩的事件：`addBookShelf` / `delBookShelf` / `startRead` / `endRead`。
 *   其余事件（clickAuthor 等）没有消费点就没挂钩 —— 挂了也永远不会被触发。
 */

import { Book } from '../../core/Book';
import { BookChapter } from '../../core/BookChapter';
import { BookSource } from '../../core/BookSource';
import { AnalyzeRule } from './AnalyzeRule';
import { injectSourceContext } from './SourceContext';
import { SHARED_JS_EVALUATOR } from '../js/JsEvaluatorAdapter';
import { JsObjects } from '../js/JsObjects';

export class SourceCallback {
  /* ── 事件名（与上游常量逐字一致）── */
  static readonly ADD_BOOK_SHELF: string = 'addBookShelf';
  static readonly DEL_BOOK_SHELF: string = 'delBookShelf';
  static readonly START_READ: string = 'startRead';
  static readonly END_READ: string = 'endRead';
  static readonly CLICK_AUTHOR: string = 'clickAuthor';
  static readonly LONG_CLICK_AUTHOR: string = 'longClickAuthor';
  static readonly CLICK_BOOK_NAME: string = 'clickBookName';
  static readonly LONG_CLICK_BOOK_NAME: string = 'longClickBookName';
  static readonly CLICK_CUSTOM_BUTTON: string = 'clickCustomButton';
  static readonly LONG_CLICK_CUSTOM_BUTTON: string = 'longClickCustomButton';
  static readonly CLICK_SHARE_BOOK: string = 'clickShareBook';
  static readonly CLICK_CLEAR_CACHE: string = 'clickClearCache';
  static readonly CLICK_COPY_BOOK_URL: string = 'clickCopyBookUrl';
  static readonly CLICK_COPY_TOC_URL: string = 'clickCopyTocUrl';
  static readonly CLICK_COPY_PLAY_URL: string = 'clickCopyPlayUrl';

  /** 该书源是否参与事件回调（开关打开 + 配了脚本） */
  static isEnabled(source: BookSource | null): boolean {
    if (source === null || !source.eventListener) {
      return false;
    }
    return source.getContentRule().callBackJs.trim().length > 0;
  }

  /**
   * 派发一次事件，返回脚本原文结果。
   *
   * **不抛异常**：书源脚本坏掉不能影响 App 自身的动作。
   * @returns 脚本返回的字符串；未启用/出错返回空串
   */
  static dispatch(event: string, source: BookSource | null, book: Book | null,
    chapter: BookChapter | null, result: string = ''): string {
    if (!SourceCallback.isEnabled(source)) {
      return '';
    }
    const script: string = SourceCallback.scriptOf(source);
    const analyzer: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
    try {
      analyzer.setRuleName(source === null ? '' : source.bookSourceName);
      if (source !== null) {
        injectSourceContext(analyzer, source);
      }
      JsObjects.inject(analyzer, source, book, chapter);
      // event 用普通变量注入；result 必须走 evalJS 的第二个参数 ——
      // buildJsBindings 里 result 是由 evalJS 的入参决定的，put('result', ...) 会被覆盖掉
      analyzer.put('event', event);
      analyzer.setContent('', chapter !== null && chapter.url.length > 0 ? chapter.url : '');
      return analyzer.evalJS(script, result).trim();
    } catch (raw) {
      console.warn(`[SourceCallback] 事件 ${event} 执行失败：${SourceCallback.reasonOf(raw)}`);
      return '';
    }
  }

  /**
   * 派发并回答「脚本是否接管了默认动作」。
   * 上游 `callBackBtn`：结果 isTrue → 不执行默认动作。
   */
  static takeOver(event: string, source: BookSource | null, book: Book | null,
    chapter: BookChapter | null, result: string = ''): boolean {
    const out: string = SourceCallback.dispatch(event, source, book, chapter, result);
    return out.toLowerCase() === 'true';
  }

  private static scriptOf(source: BookSource | null): string {
    if (source === null) {
      return '';
    }
    const raw: string = source.getContentRule().callBackJs.trim();
    if (raw.startsWith('@js:')) {
      return raw.substring(4).trim();
    }
    return raw;
  }

  private static reasonOf(raw: ESObject): string {
    const err: Error = raw as Error;
    if (err !== null && err !== undefined && err.message) {
      return err.message;
    }
    return `${raw}`;
  }
}
