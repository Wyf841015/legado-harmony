/**
 * AI 工具执行器：把模型请求的工具调用分派到本工程真实的 DAO / 服务。
 *
 * 与上游 legado 的 AiToolRepository.execute() 对应，但只实现 availableTools()
 * 里暴露的 7 个工具（其余 15 个上游工需要额外 DAO，本工程不支持，绝不暴露给模型）。
 *
 * 设计要点：
 *   · DAO 全部构造参数注入（不 import DbProvider.getStore 的硬依赖），便于 Node 单测注入假对象；
 *     VM 创建时从 DbProvider.awaitStore() 拿同一个 store 构造各 DAO 传进来。
 *   · 只读工具（search_books / get_book_detail / get_reading_stats / search_bookmarks /
 *     list_book_chapters / get_chapter_content）直接执行，不弹确认。
 *   · 写入工具（save_ai_artifact）只做参数解析和"能不能执行"的判定；真正落库在
 *     AiChatViewModel 确认后调用 executeWrite()，把 DAO INSERT 放在确认分支里，
 *     确保"未确认绝不写库"（对齐上游 requiresConfirmation）。
 *   · 所有结果都转成 JSON 字符串（tool 消息 content），失败也回灌错误说明，
 *     让模型知道并改口，而不是抛异常打断整轮对话。
 */
import { relationalStore } from '@kit.ArkData';
import { BookDao } from '../data/dao/BookDao';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { BookmarkDao } from '../data/dao/BookmarkDao';
import { ReadRecordDao } from '../data/dao/ReadRecordDao';
import { ChapterCache } from '../service/ChapterCache';
import { Book } from '../core/Book';
import { BookChapter } from '../core/BookChapter';
import { Bookmark } from '../core/Bookmark';
import { ReadRecord } from '../core/ReadRecord';
import { JsonUtils } from '../utils/JsonUtils';
import {
  AiToolCall, AiToolResult, TOOL_SEARCH_BOOKS, TOOL_GET_BOOK_DETAIL, TOOL_GET_READING_STATS,
  TOOL_SEARCH_BOOKMARKS, TOOL_LIST_BOOK_CHAPTERS, TOOL_GET_CHAPTER_CONTENT,
  TOOL_SAVE_AI_ARTIFACT, requiresConfirmation, isAvailableTool
} from './AiToolCalling';

/** 解析工具实参（坏 JSON → 空对象，不抛） */
function argsOf(call: AiToolCall): Record<string, ESObject> {
  const obj: Record<string, ESObject> | null = JsonUtils.parseObject(call.arguments);
  return obj === null ? {} : obj;
}

/** int 实参（支持字符串数字） */
function argInt(args: Record<string, ESObject>, key: string, def: number): number {
  const raw: ESObject = args[key];
  if (typeof raw === 'number') {
    return Math.trunc(raw as number);
  }
  if (typeof raw === 'string') {
    const n: number = Number.parseInt(raw as string, 10);
    return Number.isNaN(n) ? def : n;
  }
  return def;
}

/** 结果序列化：成功带 ok/data，失败带 ok/error */
function resultJson(ok: boolean, payload: Record<string, ESObject>): string {
  return JsonUtils.stringify(payload);
}

/** 单本书 → 精简 JSON 对象（不给模型塞整个实体，省 token） */
function bookBrief(b: Book): Record<string, ESObject> {
  const out: Record<string, ESObject> = {
    'bookUrl': b.bookUrl, 'name': b.name, 'author': b.author,
    'origin': b.origin, 'originName': b.originName,
    'latestChapterTitle': b.latestChapterTitle, 'totalChapterNum': b.totalChapterNum,
    'durChapterIndex': b.durChapterIndex, 'durChapterTitle': b.durChapterTitle
  };
  return out;
}

export class AiToolExecutor {
  private bookDao: BookDao | null;
  private chapterDao: BookChapterDao | null;
  private bookmarkDao: BookmarkDao | null;
  private readRecordDao: ReadRecordDao | null;

  constructor(store: relationalStore.RdbStore | null) {
    if (store !== null) {
      this.bookDao = new BookDao(store);
      this.chapterDao = new BookChapterDao(store);
      this.bookmarkDao = new BookmarkDao(store);
      this.readRecordDao = new ReadRecordDao(store);
    } else {
      this.bookDao = null;
      this.chapterDao = null;
      this.bookmarkDao = null;
      this.readRecordDao = null;
    }
  }

  /** 只读工具：确认前也能安全执行。写入类工具走 executeWrite()。 */
  async execute(call: AiToolCall): Promise<AiToolResult> {
    if (!isAvailableTool(call.name)) {
      return new AiToolResult(call.id, call.name,
        resultJson(false, { 'error': '工具 ' + call.name + ' 本工程不支持' }), false);
    }
    // 写入工具不允许从这里直接执行（必须先确认）
    if (requiresConfirmation(call.name)) {
      return new AiToolResult(call.id, call.name,
        resultJson(false, { 'error': '工具 ' + call.name + ' 需要用户确认后才能执行' }), false);
    }
    try {
      switch (call.name) {
        case TOOL_SEARCH_BOOKS:
          return await this.searchBooks(call);
        case TOOL_GET_BOOK_DETAIL:
          return await this.getBookDetail(call);
        case TOOL_GET_READING_STATS:
          return await this.getReadingStats(call);
        case TOOL_SEARCH_BOOKMARKS:
          return await this.searchBookmarks(call);
        case TOOL_LIST_BOOK_CHAPTERS:
          return await this.listBookChapters(call);
        case TOOL_GET_CHAPTER_CONTENT:
          return await this.getChapterContent(call);
        default:
          return new AiToolResult(call.id, call.name,
            resultJson(false, { 'error': '工具 ' + call.name + ' 未实现' }), false);
      }
    } catch (raw) {
      const msg: string = raw instanceof Error ? raw.message : String(raw);
      return new AiToolResult(call.id, call.name,
        resultJson(false, { 'error': '工具执行失败：' + msg }), false);
    }
  }

  /** 写入工具：仅在用户确认后由 VM 调用。当前只实现 save_ai_artifact。 */
  async executeWrite(call: AiToolCall, store: relationalStore.RdbStore | null): Promise<AiToolResult> {
    if (call.name !== TOOL_SAVE_AI_ARTIFACT || store === null) {
      return new AiToolResult(call.id, call.name,
        resultJson(false, { 'error': '工具 ' + call.name + ' 的写入未接入' }), false);
    }
    try {
      const args: Record<string, ESObject> = argsOf(call);
      const content: string = JsonUtils.getString(args, 'content', '');
      if (content.length === 0) {
        return new AiToolResult(call.id, call.name,
          resultJson(false, { 'error': 'content 不能为空' }), false);
      }
      const now: number = Date.now();
      const title: string = JsonUtils.getString(args, 'title', 'AI 产物');
      // taskType 用对话摘要类型；有 bookName 时记进 remark 位（产物表没有独立书名列时用 content 前缀）
      const bookName: string = JsonUtils.getString(args, 'bookName', '');
      const outputText: string = bookName.length > 0
        ? `关联书籍：《${bookName}》\n${content}` : content;
      const sql: string = 'INSERT OR REPLACE INTO `ai_artifacts` ' +
        '(`id`,`taskType`,`bookUrl`,`chapterIndex`,`contentHash`,`promptHash`,' +
        '`modelProfileId`,`status`,`output`,`errorMessage`,`schemaVersion`,`createdAt`,`updatedAt`) ' +
        'VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)';
      const id: string = `artifact_${now}_${Math.floor(Math.random() * 100000)}`;
      await store.executeSql(sql, [
        id, 'ai_chat', '', -1, '', '', '', 2, outputText, '', 1, now, now
      ]);
      return new AiToolResult(call.id, call.name,
        resultJson(true, { 'saved': true, 'id': id, 'title': title }), true);
    } catch (raw) {
      const msg: string = raw instanceof Error ? raw.message : String(raw);
      return new AiToolResult(call.id, call.name,
        resultJson(false, { 'error': '保存失败：' + msg }), false);
    }
  }

  private async searchBooks(call: AiToolCall): Promise<AiToolResult> {
    const dao: BookDao | null = this.bookDao;
    if (dao === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '书架数据层未就绪' }), false);
    }
    const args: Record<string, ESObject> = argsOf(call);
    const query: string = JsonUtils.getString(args, 'query', '').trim().toLowerCase();
    let limit: number = argInt(args, 'limit', 20);
    if (limit <= 0 || limit > 50) {
      limit = 20;
    }
    let all: Book[] = await dao.getAll();
    if (query.length > 0) {
      const filtered: Book[] = [];
      for (let i = 0; i < all.length; i++) {
        const b: Book = all[i];
        if (b.name.toLowerCase().indexOf(query) >= 0 ||
          b.author.toLowerCase().indexOf(query) >= 0 ||
          b.originName.toLowerCase().indexOf(query) >= 0) {
          filtered.push(b);
        }
      }
      all = filtered;
    }
    // query 为空 → 最近阅读优先（durChapterTime 倒序）
    if (query.length === 0) {
      all = all.slice().sort((a: Book, b: Book): number => b.durChapterTime - a.durChapterTime);
    }
    const items: Record<string, ESObject>[] = [];
    for (let i = 0; i < Math.min(limit, all.length); i++) {
      items.push(bookBrief(all[i]));
    }
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'count': items.length, 'books': items }), true);
  }

  private async getBookDetail(call: AiToolCall): Promise<AiToolResult> {
    const dao: BookDao | null = this.bookDao;
    if (dao === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '书架数据层未就绪' }), false);
    }
    const args: Record<string, ESObject> = argsOf(call);
    const bookUrl: string = JsonUtils.getString(args, 'bookUrl', '');
    const bookName: string = JsonUtils.getString(args, 'bookName', '');
    const bookAuthor: string = JsonUtils.getString(args, 'bookAuthor', '');
    let book: Book | null = null;
    if (bookUrl.length > 0) {
      book = await dao.getBook(bookUrl);
    } else if (bookName.length > 0) {
      book = await dao.getBookByNameAuthor(bookName, bookAuthor);
    }
    if (book === null) {
      return new AiToolResult(call.id, call.name,
        resultJson(false, { 'error': '找不到这本书（给 bookUrl 或 bookName+bookAuthor）' }), false);
    }
    const detail: Record<string, ESObject> = bookBrief(book);
    detail['intro'] = book.intro;
    detail['readProgress'] = book.totalChapterNum > 0
      ? (Math.round(book.durChapterIndex / book.totalChapterNum * 1000) / 10).toString() + '%' : '未知';
    return new AiToolResult(call.id, call.name, resultJson(true, detail), true);
  }

  private async getReadingStats(call: AiToolCall): Promise<AiToolResult> {
    const dao: ReadRecordDao | null = this.readRecordDao;
    if (dao === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '阅读记录数据层未就绪' }), false);
    }
    const totalMs: number = await dao.getTotalReadTime();
    const bookCount: number = await dao.observeTotalReadBookCount();
    const totalMin: number = Math.round(totalMs / 60000);
    return new AiToolResult(call.id, call.name,
      resultJson(true, {
        'totalReadMinutes': totalMin,
        'totalReadHours': Math.round(totalMin / 6) / 10,
        'bookCount': bookCount
      }), true);
  }

  private async searchBookmarks(call: AiToolCall): Promise<AiToolResult> {
    const dao: BookmarkDao | null = this.bookmarkDao;
    if (dao === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '书签数据层未就绪' }), false);
    }
    const args: Record<string, ESObject> = argsOf(call);
    const query: string = JsonUtils.getString(args, 'query', '').trim();
    let limit: number = argInt(args, 'limit', 20);
    if (limit <= 0 || limit > 50) {
      limit = 20;
    }
    let marks: Bookmark[] = await dao.search(query);
    const bookName: string = JsonUtils.getString(args, 'bookName', '');
    if (bookName.length > 0) {
      const filtered: Bookmark[] = [];
      for (let i = 0; i < marks.length; i++) {
        if (marks[i].bookName.indexOf(bookName) >= 0) {
          filtered.push(marks[i]);
        }
      }
      marks = filtered;
    }
    const items: Record<string, ESObject>[] = [];
    for (let i = 0; i < Math.min(limit, marks.length); i++) {
      const m: Bookmark = marks[i];
      items.push({
        'bookName': m.bookName, 'chapterName': m.chapterName,
        'chapterIndex': m.chapterIndex, 'content': m.content, 'note': m.bookText
      });
    }
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'count': items.length, 'bookmarks': items }), true);
  }

  private async listBookChapters(call: AiToolCall): Promise<AiToolResult> {
    const dao: BookChapterDao | null = this.chapterDao;
    if (dao === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '目录数据层未就绪' }), false);
    }
    const args: Record<string, ESObject> = argsOf(call);
    const bookUrl: string = JsonUtils.getString(args, 'bookUrl', '');
    const bookName: string = JsonUtils.getString(args, 'bookName', '');
    const query: string = JsonUtils.getString(args, 'query', '').trim().toLowerCase();
    let limit: number = argInt(args, 'limit', 30);
    if (limit <= 0 || limit > 100) {
      limit = 30;
    }
    let resolvedUrl: string = bookUrl;
    if (resolvedUrl.length === 0 && bookName.length > 0 && this.bookDao !== null) {
      const b: Book | null = await this.bookDao.getBookByNameAuthor(bookName, '');
      if (b !== null) {
        resolvedUrl = b.bookUrl;
      }
    }
    if (resolvedUrl.length === 0) {
      return new AiToolResult(call.id, call.name,
        resultJson(false, { 'error': '需要 bookUrl 或 bookName' }), false);
    }
    let chapters: BookChapter[] = await dao.getChapterList(resolvedUrl);
    if (query.length > 0) {
      const filtered: BookChapter[] = [];
      for (let i = 0; i < chapters.length; i++) {
        if (chapters[i].title.toLowerCase().indexOf(query) >= 0) {
          filtered.push(chapters[i]);
        }
      }
      chapters = filtered;
    }
    const total: number = chapters.length;
    const items: Record<string, ESObject>[] = [];
    for (let i = 0; i < Math.min(limit, chapters.length); i++) {
      items.push({ 'index': chapters[i].index, 'title': chapters[i].title, 'url': chapters[i].url });
    }
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'total': total, 'chapters': items }), true);
  }

  private async getChapterContent(call: AiToolCall): Promise<AiToolResult> {
    const args: Record<string, ESObject> = argsOf(call);
    const bookUrl: string = JsonUtils.getString(args, 'bookUrl', '');
    const bookName: string = JsonUtils.getString(args, 'bookName', '');
    let chapterIndex: number = argInt(args, 'chapterIndex', 0);
    let maxChars: number = argInt(args, 'maxChars', 3000);
    if (maxChars <= 0 || maxChars > 10000) {
      maxChars = 3000;
    }
    let resolvedUrl: string = bookUrl;
    if (resolvedUrl.length === 0 && bookName.length > 0 && this.bookDao !== null) {
      const b: Book | null = await this.bookDao.getBookByNameAuthor(bookName, '');
      if (b !== null) {
        resolvedUrl = b.bookUrl;
        if (args['chapterIndex'] === undefined) {
          chapterIndex = b.durChapterIndex;
        }
      }
    }
    if (resolvedUrl.length === 0) {
      return new AiToolResult(call.id, call.name,
        resultJson(false, { 'error': '需要 bookUrl 或 bookName' }), false);
    }
    if (!await ChapterCache.isReady()) {
      return new AiToolResult(call.id, call.name,
        resultJson(false, { 'error': '章节缓存目录未就绪' }), false);
    }
    const content: string = await ChapterCache.readContent(resolvedUrl, chapterIndex);
    if (content.length === 0) {
      return new AiToolResult(call.id, call.name,
        resultJson(false, { 'error': '这一章没有缓存正文（本工具不联网下载）' }), false);
    }
    const text: string = content.length > maxChars ? content.substring(0, maxChars) : content;
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'chapterIndex': chapterIndex, 'truncated': content.length > maxChars, 'content': text }),
      true);
  }
}
