/**
 * `@js` 段里的 `source` / `book` / `chapter` 三个对象绑定。
 *
 * ## 为什么需要这个文件
 *
 * 上游 `AnalyzeRule.evalJS` 把 Kotlin 对象直接塞进脚本绑定，Rhino 能把
 * `book.name` / `chapter.title` / `source.bookSourceName` 都映射出来。
 * 本工程的解释器只有 JSON 值，所以 `AnalyzeRule` 里预留给这三个绑定的
 * `jsSourceJson` / `jsBookJson` / `jsChapterJson` 得由调用方显式填 ——
 * 而这一整条链路**此前从来没被调用过**（`setJsObjects` 全工程零调用点），
 * 结果书源里凡是用 `book.xxx` / `chapter.xxx` / `source.xxx` 的 `@js` 规则
 * 拿到的都是空对象，取出来是 `undefined`。
 *
 * ## 能力边界（必须说清楚，否则会被误以为是 bug）
 *
 * 这里给的是**只读属性快照**，不是活对象：
 *   · `book.name` / `chapter.title` / `source.bookSourceUrl` 这类**属性读取**可用；
 *   · `source.getKey()` / `book.isLocal()` 这类**方法调用**不可用（JSON 里没有函数），
 *     脚本里这类调用会抛「无法读取…的属性」。上游能跑，这里跑不了 —— 属于解释器
 *     能力限制，不是本轮遗漏。
 *   · 快照是**生成时刻**的值，脚本改动它不会回写实体。
 */

import { Book } from '../../core/Book';
import { BookChapter } from '../../core/BookChapter';
import { BaseSource } from '../../core/BaseSource';
import { BookSource } from '../../core/BookSource';

export class JsObjects {
  /** `source` 绑定：书源只读快照 */
  static sourceJson(source: BaseSource | null): string {
    if (source === null) {
      return '{}';
    }
    // BaseSource 只有 getKey/getTag；其余字段在具体的书源上，取不到就留默认值
    const bookSource: BookSource | null = source instanceof BookSource ? source as BookSource : null;
    const out: Record<string, ESObject> = {
      'bookSourceUrl': source.getKey(),
      'bookSourceName': source.getTag(),
      // getKey 在书源上就是 bookSourceUrl，脚本里两个名字都常见
      'key': source.getKey(),
      'tag': source.getTag(),
    };
    if (bookSource !== null) {
      out['bookSourceGroup'] = bookSource.bookSourceGroup;
      out['bookSourceType'] = bookSource.bookSourceType;
      out['bookSourceComment'] = bookSource.bookSourceComment;
      out['customOrder'] = bookSource.customOrder;
      out['enabled'] = bookSource.enabled;
      out['searchUrl'] = bookSource.searchUrl;
      out['exploreUrl'] = bookSource.exploreUrl;
      out['weight'] = bookSource.weight;
      out['variable'] = bookSource.getVariable();
    }
    return JSON.stringify(out);
  }

  /** `book` 绑定：书籍只读快照 */
  static bookJson(book: Book | null): string {
    if (book === null) {
      return '{}';
    }
    const out: Record<string, ESObject> = {
      'name': book.name,
      'author': book.author,
      'bookUrl': book.bookUrl,
      'origin': book.origin,
      'originName': book.originName,
      'kind': book.kind,
      'intro': book.intro,
      'coverUrl': book.coverUrl,
      'tocUrl': book.tocUrl,
      'latestChapterTitle': book.latestChapterTitle,
      'totalChapterNum': book.totalChapterNum,
      'durChapterTitle': book.durChapterTitle,
      'durChapterIndex': book.durChapterIndex,
      'type': book.type,
      'group': book.group,
      'wordCount': book.wordCount,
      'canUpdate': book.canUpdate,
      'order': book.order,
    };
    return JSON.stringify(out);
  }

  /** `chapter` 绑定：章节只读快照 */
  static chapterJson(chapter: BookChapter | null): string {
    if (chapter === null) {
      return '{}';
    }
    const out: Record<string, ESObject> = {
      'url': chapter.url,
      'title': chapter.title,
      'bookUrl': chapter.bookUrl,
      'index': chapter.index,
      'isVip': chapter.isVip,
      'isPay': chapter.isPay,
      'isVolume': chapter.isVolume,
      'baseUrl': chapter.baseUrl,
    };
    return JSON.stringify(out);
  }

  /**
   * 一次性把三个绑定塞进 analyzer（哪一项没有就传 null，写成 `{}`）。
   * 返回 analyzer 本身，便于链式调用。
   */
  static inject(analyzer: ESObject, source: BaseSource | null, book: Book | null,
    chapter: BookChapter | null): void {
    const target: AnalyzeRuleLike = analyzer as AnalyzeRuleLike;
    target.setJsObjects(JsObjects.sourceJson(source), JsObjects.bookJson(book),
      JsObjects.chapterJson(chapter));
  }
}

/** 只声明本文件用到的那一个方法，避免和 AnalyzeRule 循环 import */
interface AnalyzeRuleLike {
  setJsObjects(sourceJson: string, bookJson: string, chapterJson: string): void;
}
