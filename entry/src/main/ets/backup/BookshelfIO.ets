/**
 * 书单导入导出（书架 → 更多 → 导出书单/导入书单 / 上游 ExportSheet/ImportSheet）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/main/bookshelf/BookshelfScreen.kt 的 BookshelfOverlay.ExportSheet / ImportSheet
 *   domain/usecase/ExportBookshelfUseCase.kt / ImportBookshelfUseCase.kt
 *
 * 格式：legado 书单 JSON —— 裸数组，每项含 bookUrl/name/author/origin/originName 等。
 * 导入时用 bookUrl 排重，已存在则跳过；只导入基础信息，不导入阅读进度/目录
 * （与上游 ImportBookshelfUseCase 的「书单只带书目，不带进度」一致）。
 *
 * 纯逻辑函数（serialize/parse/merge）不碰 UI 与 DB，可被 Node 转译断言。
 */
import { Book } from '../core/Book';
import { BookShelfItem } from '../data/dao/BookDao';

/** 书单条目（最小字段集，与上游 export 对齐） */
export class BookListItem {
  bookUrl: string = '';
  name: string = '';
  author: string = '';
  origin: string = '';
  originName: string = '';
  kind: string = '';
  wordCount: string = '';
  customTag: string = '';

  constructor(bookUrl: string, name: string, author: string) {
    this.bookUrl = bookUrl;
    this.name = name;
    this.author = author;
  }
}

/** 导入结果 */
export class BookListImportResult {
  items: BookListItem[] = [];
  skipped: number = 0;
  failures: string[] = [];

  static empty(): BookListImportResult {
    return new BookListImportResult();
  }
}

export class BookshelfIO {
  /** 把书架条目序列化为书单 JSON（裸数组，缩进 2 空格） */
  static serialize(books: BookShelfItem[]): string {
    const items: BookListItem[] = [];
    for (let i = 0; i < books.length; i++) {
      const b: BookShelfItem = books[i];
      const item: BookListItem = new BookListItem(b.bookUrl, b.name, b.author);
      item.origin = b.origin;
      item.originName = b.originName;
      item.kind = b.kind;
      item.wordCount = b.wordCount;
      item.customTag = b.customTag;
      items.push(item);
    }
    return JSON.stringify(items, null, 2);
  }

  /** 解析书单 JSON：兼容裸数组 / {books:[...]} / {data:[...]} 三种形态 */
  static parse(text: string): BookListImportResult {
    const result: BookListImportResult = BookListImportResult.empty();
    let trimmed: string = text.trim();
    // 去掉可能的 BOM
    if (trimmed.charCodeAt(0) === 0xFEFF) {
      trimmed = trimmed.substring(1);
    }
    if (trimmed.length === 0) {
      result.failures.push('书单内容为空');
      return result;
    }
    let raw: Object;
    try {
      raw = JSON.parse(trimmed) as Object;
    } catch (e) {
      result.failures.push('JSON 解析失败：' + (e instanceof Error ? e.message : String(e)));
      return result;
    }
    let arr: Object[] = [];
    if (Array.isArray(raw)) {
      arr = raw as Object[];
    } else {
      const obj: Record<string, Object> = raw as Record<string, Object>;
      const books: Object | undefined = obj['books'] ?? obj['data'];
      if (Array.isArray(books)) {
        arr = books as Object[];
      } else {
        result.failures.push('书单格式不对：需要数组或 {books:[...]}');
        return result;
      }
    }
    const seen: Set<string> = new Set<string>();
    for (let i = 0; i < arr.length; i++) {
      const el: Object = arr[i];
      if (el === null || typeof el !== 'object') {
        result.failures.push(`第 ${i + 1} 条不是对象`);
        continue;
      }
      const o: Record<string, Object> = el as Record<string, Object>;
      const url: string = typeof o['bookUrl'] === 'string' ? o['bookUrl'] as string : '';
      const name: string = typeof o['name'] === 'string' ? o['name'] as string : '';
      if (url.length === 0 || name.length === 0) {
        result.failures.push(`第 ${i + 1} 条缺 bookUrl 或 name`);
        continue;
      }
      if (seen.has(url)) {
        result.skipped++;
        continue;
      }
      seen.add(url);
      const item: BookListItem = new BookListItem(url, name,
        typeof o['author'] === 'string' ? o['author'] as string : '');
      item.origin = typeof o['origin'] === 'string' ? o['origin'] as string : '';
      item.originName = typeof o['originName'] === 'string' ? o['originName'] as string : '';
      item.kind = typeof o['kind'] === 'string' ? o['kind'] as string : '';
      item.wordCount = typeof o['wordCount'] === 'string' ? o['wordCount'] as string : '';
      item.customTag = typeof o['customTag'] === 'string' ? o['customTag'] as string : '';
      result.items.push(item);
    }
    return result;
  }

  /** 书单条目 → Book 实体（供 Repository.addBooks 落库；本地书标记 origin=loc_book） */
  static toBook(item: BookListItem): Book {
    const book: Book = new Book();
    book.bookUrl = item.bookUrl;
    book.name = item.name;
    book.author = item.author;
    book.origin = item.origin.length > 0 ? item.origin : 'loc_book';
    book.originName = item.originName;
    book.kind = item.kind;
    book.wordCount = item.wordCount;
    book.customTag = item.customTag;
    return book;
  }

  /** 过滤掉书架上已有的 bookUrl，返回真正要导入的条目 */
  static excludeExisting(items: BookListItem[], existingUrls: string[]): BookListItem[] {
    const exists: Set<string> = new Set<string>(existingUrls);
    const out: BookListItem[] = [];
    for (let i = 0; i < items.length; i++) {
      if (!exists.has(items[i].bookUrl)) {
        out.push(items[i]);
      }
    }
    return out;
  }
}
