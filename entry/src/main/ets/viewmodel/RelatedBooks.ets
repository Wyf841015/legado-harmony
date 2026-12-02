/**
 * ruleBookInfo.relatedBooks —— 详情页「关联书籍」。
 *
 * ## 上游语义（RelatedBooks.kt / BookInfo.kt）
 *
 * `ruleBookInfo.relatedBooks` 存的是一段 **JSON 数组**，每个元素：
 * ```json
 * [{ "key": "authorOther", "title": "作者其他作品", "url": "/author/1" }]
 * ```
 * 每个 `url` 是**发现页地址**（可以带 `{{page}}` / `@js:` / 选项段），上游直接把它
 * 丢进发现链路（`WebBook.exploreBookWithResolvedUrl(source, url, 1, book)`）取第 1 页，
 * 用发现规则（`ruleExplore`，为空回退 `ruleSearch`）解析出书列表，再**滤掉当前这本书**，
 * 结果非空的模块才保留。
 *
 * 关键点（照抄上游，不做"优化"）：
 *   · **单模块失败只跳过该模块** —— 关联书籍是可选内容，一个模块挂了不能连累整页；
 *   · `url` 只 trim 首尾空白，**不删中间空格**（JS 字符串里有空格是合法的）；
 *   · `key` 缺省用 `title`，`title` 缺省用 `key`；
 *   · 配置整体不是合法 JSON 数组 → 直接返回空（上游 `fromJsonArray` 失败同样返回空）。
 */

import { BookSource } from '../core/BookSource';
import { SearchBook } from '../core/SearchBook';
import { JsBridgeLike } from '../rule/engine/AnalyzeRule';
import { SearchFetcher, SearchResponse } from './SearchViewModel';
import { ExploreBooksViewModel } from './ExploreBooksViewModel';

/** 配置里的一个模块定义（对应上游 RelatedBooks.Definition） */
export class RelatedBookDefinition {
  key: string = '';
  title: string = '';
  url: string = '';
}

/** 解析完成的一个模块（对应上游 RelatedBooks.Module） */
export class RelatedBooksModule {
  /** 模块标识（配置的 key，缺省 title） */
  key: string = '';
  /** 展示用标题 */
  title: string = '';
  /** 配置里的原始地址（可能带模板） */
  url: string = '';
  /** 实际请求到的地址（跟过重定向后） */
  resolvedUrl: string = '';
  books: SearchBook[] = [];
}

export class RelatedBooks {
  /**
   * 解析配置 JSON。
   *
   * 容错策略与上游 `fromJsonArray` 一致：整体解析失败 → 空数组；
   * 单个元素缺 `url` 或缺 `title`+`key` → 跳过该元素（后续 load 里也会再挡一次空 url）。
   */
  static parseDefinitions(json: string): RelatedBookDefinition[] {
    const out: RelatedBookDefinition[] = [];
    const text: string = json.trim();
    if (text.length === 0) {
      return out;
    }
    let parsed: ESObject = null;
    try {
      parsed = JSON.parse(text) as ESObject;
    } catch (raw) {
      return out;
    }
    if (!Array.isArray(parsed)) {
      return out;
    }
    const list: ESObject[] = parsed as ESObject[];
    for (let i = 0; i < list.length; i++) {
      const item: ESObject = list[i];
      if (item === null || typeof item !== 'object') {
        continue;
      }
      const rec: Record<string, ESObject> = item as Record<string, ESObject>;
      const def: RelatedBookDefinition = new RelatedBookDefinition();
      def.key = RelatedBooks.readField(rec, 'key').trim();
      def.title = RelatedBooks.readField(rec, 'title').trim();
      def.url = RelatedBooks.readField(rec, 'url');
      // 上游只挡 `url` 为空这一种；key/title 都缺也照样加载（标题显示为空）
      if (def.url.trim().length === 0) {
        continue;
      }
      out.push(def);
    }
    return out;
  }

  /**
   * 拉取全部模块。**不抛异常**：任何单模块失败都被吞掉并跳过。
   *
   * @param currentBookUrl 当前详情页这本书的地址，用于滤掉它自己
   * @param fetcher 发现请求用的 fetcher（与搜索/发现同一条链路，保证 header/变量/限流一致）
   */
  static async load(source: BookSource, currentBookUrl: string, fetcher: SearchFetcher,
    jsBridge: JsBridgeLike | null): Promise<RelatedBooksModule[]> {
    const modules: RelatedBooksModule[] = [];
    const definitions: RelatedBookDefinition[] =
      RelatedBooks.parseDefinitions(source.getBookInfoRule().relatedBooks);
    if (definitions.length === 0) {
      return modules;
    }
    const target: string = currentBookUrl.trim();
    for (let i = 0; i < definitions.length; i++) {
      const def: RelatedBookDefinition = definitions[i];
      const url: string = def.url.trim();
      if (url.length === 0) {
        continue;
      }
      let resp: SearchResponse;
      try {
        resp = await fetcher.fetch(ExploreBooksViewModel.buildExploreRequest(source, url, 1));
      } catch (raw) {
        continue;
      }
      if (!resp.ok || resp.body.trim().length === 0) {
        continue;
      }
      let books: SearchBook[] = [];
      try {
        books = ExploreBooksViewModel.parseExploreBooks(source, resp, jsBridge);
      } catch (raw) {
        continue;
      }
      const kept: SearchBook[] = [];
      for (let j = 0; j < books.length; j++) {
        const book: SearchBook = books[j];
        if (target.length > 0 && book.bookUrl === target) {
          continue;
        }
        kept.push(book);
      }
      if (kept.length === 0) {
        continue;
      }
      const module: RelatedBooksModule = new RelatedBooksModule();
      module.key = def.key.length > 0 ? def.key : def.title;
      module.title = def.title.length > 0 ? def.title : def.key;
      module.url = url;
      module.resolvedUrl = resp.finalUrl.length > 0 ? resp.finalUrl : url;
      module.books = kept;
      modules.push(module);
    }
    return modules;
  }

  private static readField(rec: Record<string, ESObject>, key: string): string {
    const v: ESObject = rec[key];
    return typeof v === 'string' ? v as string : '';
  }
}
