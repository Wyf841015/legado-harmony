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
import { CharacterProfileDao, CharacterEventDao, CharacterRelationDao,
  KnowledgeEntryDao, OutlineNodeDao } from '../data/dao/BookLoreDao';
import { ChapterCache } from '../service/ChapterCache';
import { Book } from '../core/Book';
import { BookChapter } from '../core/BookChapter';
import { Bookmark } from '../core/Bookmark';
import { BookCharacterProfile, BookCharacterEvent, BookCharacterRelation,
  BookKnowledgeEntry, BookOutlineNode } from '../core/BookKnowledge';
import { ReadRecord } from '../core/ReadRecord';
import { JsonUtils } from '../utils/JsonUtils';
import {
  AiToolCall, AiToolResult, TOOL_SEARCH_BOOKS, TOOL_GET_BOOK_DETAIL, TOOL_GET_READING_STATS,
  TOOL_SEARCH_BOOKMARKS, TOOL_LIST_BOOK_CHAPTERS, TOOL_GET_CHAPTER_CONTENT,
  TOOL_SAVE_AI_ARTIFACT, TOOL_GET_CHAPTER_WINDOW, TOOL_SEARCH_CHAPTER_CONTENT,
  TOOL_GET_AI_ARTIFACTS, TOOL_SEARCH_BOOK_CHARACTERS, TOOL_GET_CHARACTER_PROFILE,
  TOOL_SEARCH_BOOK_KNOWLEDGE, TOOL_GET_BOOK_OUTLINE, TOOL_RECALL_MEMORY,
  requiresConfirmation, isAvailableTool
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
  private store: relationalStore.RdbStore | null;
  private bookDao: BookDao | null;
  private chapterDao: BookChapterDao | null;
  private bookmarkDao: BookmarkDao | null;
  private readRecordDao: ReadRecordDao | null;
  private characterDao: CharacterProfileDao | null;
  private eventDao: CharacterEventDao | null;
  private relationDao: CharacterRelationDao | null;
  private knowledgeDao: KnowledgeEntryDao | null;
  private outlineDao: OutlineNodeDao | null;

  constructor(store: relationalStore.RdbStore | null) {
    this.store = store;
    if (store !== null) {
      this.bookDao = new BookDao(store);
      this.chapterDao = new BookChapterDao(store);
      this.bookmarkDao = new BookmarkDao(store);
      this.readRecordDao = new ReadRecordDao(store);
      this.characterDao = new CharacterProfileDao(store);
      this.eventDao = new CharacterEventDao(store);
      this.relationDao = new CharacterRelationDao(store);
      this.knowledgeDao = new KnowledgeEntryDao(store);
      this.outlineDao = new OutlineNodeDao(store);
    } else {
      this.bookDao = null;
      this.chapterDao = null;
      this.bookmarkDao = null;
      this.readRecordDao = null;
      this.characterDao = null;
      this.eventDao = null;
      this.relationDao = null;
      this.knowledgeDao = null;
      this.outlineDao = null;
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
        case TOOL_GET_CHAPTER_WINDOW:
          return await this.getChapterWindow(call);
        case TOOL_SEARCH_CHAPTER_CONTENT:
          return await this.searchChapterContent(call);
        case TOOL_GET_AI_ARTIFACTS:
          return await this.getAiArtifacts(call);
        case TOOL_SEARCH_BOOK_CHARACTERS:
          return await this.searchBookCharacters(call);
        case TOOL_GET_CHARACTER_PROFILE:
          return await this.getCharacterProfile(call);
        case TOOL_SEARCH_BOOK_KNOWLEDGE:
          return await this.searchBookKnowledge(call);
        case TOOL_GET_BOOK_OUTLINE:
          return await this.getBookOutline(call);
        case TOOL_RECALL_MEMORY:
          return await this.recallMemory(call);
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
  /** 工具通用：解析出 bookUrl（没有则用最近阅读的书兜底） */
  private async resolveBook(call: AiToolCall, args: Record<string, ESObject>): Promise<Book | null> {
    const bookUrl: string = JsonUtils.getString(args, 'bookUrl', '');
    if (bookUrl.length > 0 && this.bookDao !== null) {
      return await this.bookDao.getBook(bookUrl);
    }
    const name: string = JsonUtils.getString(args, 'bookName', '');
    if (name.length > 0 && this.bookDao !== null) {
      return await this.bookDao.getBookByNameAuthor(name, JsonUtils.getString(args, 'bookAuthor', ''));
    }
    if (this.bookDao !== null) {
      const all: Book[] = await this.bookDao.getAll();
      let recent: Book | null = null;
      for (let i = 0; i < all.length; i++) {
        if (recent === null || all[i].durChapterTime > recent.durChapterTime) {
          recent = all[i];
        }
      }
      return recent;
    }
    return null;
  }

  private async getChapterWindow(call: AiToolCall): Promise<AiToolResult> {
    const args: Record<string, ESObject> = argsOf(call);
    const book: Book | null = await this.resolveBook(call, args);
    if (book === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '找不到这本书' }), false);
    }
    if (!await ChapterCache.isReady()) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '章节缓存目录未就绪' }), false);
    }
    const before: number = Math.min(3, Math.max(0, argInt(args, 'before', 1)));
    const after: number = Math.min(3, Math.max(0, argInt(args, 'after', 1)));
    let maxChars: number = argInt(args, 'maxCharsPerChapter', 2000);
    if (maxChars <= 0 || maxChars > 10000) {
      maxChars = 2000;
    }
    const center: number = args['chapterIndex'] === undefined
      ? book.durChapterIndex : Math.max(0, argInt(args, 'chapterIndex', 0));
    const chapters: Record<string, ESObject>[] = [];
    for (let idx = Math.max(0, center - before); idx <= center + after; idx++) {
      if (idx >= book.totalChapterNum && book.totalChapterNum > 0) {
        break;
      }
      const text: string = await ChapterCache.readContent(book.bookUrl, idx);
      if (text.length === 0) {
        continue;
      }
      const cut: string = text.length > maxChars ? text.substring(0, maxChars) : text;
      chapters.push({ 'chapterIndex': idx, 'truncated': text.length > maxChars, 'content': cut });
    }
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'bookName': book.name, 'count': chapters.length, 'chapters': chapters }), true);
  }

  private async searchChapterContent(call: AiToolCall): Promise<AiToolResult> {
    const args: Record<string, ESObject> = argsOf(call);
    const query: string = JsonUtils.getString(args, 'query', '').trim().toLowerCase();
    if (query.length === 0) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': 'query 不能为空' }), false);
    }
    const book: Book | null = await this.resolveBook(call, args);
    if (book === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '找不到这本书' }), false);
    }
    if (!await ChapterCache.isReady()) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '章节缓存目录未就绪' }), false);
    }
    let limit: number = argInt(args, 'limit', 10);
    if (limit <= 0 || limit > 30) {
      limit = 10;
    }
    let maxChars: number = argInt(args, 'maxChars', 300);
    if (maxChars <= 0 || maxChars > 2000) {
      maxChars = 300;
    }
    const around: number = args['aroundChapterIndex'] === undefined
      ? book.durChapterIndex : Math.max(0, argInt(args, 'aroundChapterIndex', 0));
    const hits: Record<string, ESObject>[] = [];
    // 有界扫描：最多 200 章，避免大书把 UI 卡住
    const total: number = book.totalChapterNum > 0 ? Math.min(book.totalChapterNum, 200) : 200;
    for (let idx = 0; idx < total && hits.length < limit; idx++) {
      const text: string = await ChapterCache.readContent(book.bookUrl, idx);
      if (text.length === 0) {
        continue;
      }
      const pos: number = text.toLowerCase().indexOf(query);
      if (pos < 0) {
        continue;
      }
      const start: number = Math.max(0, pos - maxChars / 2);
      const excerpt: string = text.substring(start, Math.min(text.length, start + maxChars));
      hits.push({ 'chapterIndex': idx, 'distance': Math.abs(idx - around), 'excerpt': excerpt });
    }
    hits.sort((a: Record<string, ESObject>, b: Record<string, ESObject>): number =>
      Number(a['distance']) - Number(b['distance']));
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'count': hits.length, 'bookName': book.name, 'matches': hits }), true);
  }

  private async getAiArtifacts(call: AiToolCall): Promise<AiToolResult> {
    const store: relationalStore.RdbStore | null = this.store;
    if (store === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '数据库未就绪' }), false);
    }
    const args: Record<string, ESObject> = argsOf(call);
    let limit: number = argInt(args, 'limit', 20);
    if (limit <= 0 || limit > 50) {
      limit = 20;
    }
    let sql: string = 'SELECT `id`,`taskType`,`chapterIndex`,`output`,`createdAt` FROM `ai_artifacts` WHERE 1=1';
    const binds: (string | number)[] = [];
    const book: Book | null = await this.resolveBook(call, args);
    if (book !== null) {
      sql += ' AND `bookUrl`=?';
      binds.push(book.bookUrl);
    }
    const taskType: string = JsonUtils.getString(args, 'taskType', '');
    if (taskType.length > 0) {
      sql += ' AND `taskType`=?';
      binds.push(taskType);
    }
    if (args['chapterIndex'] !== undefined) {
      sql += ' AND `chapterIndex`=?';
      binds.push(argInt(args, 'chapterIndex', 0));
    }
    sql += ' ORDER BY `createdAt` DESC LIMIT ?';
    binds.push(limit);
    const rows: relationalStore.ResultSet = await store.querySql(sql, binds);
    const items: Record<string, ESObject>[] = [];
    try {
      while (rows.goToNextRow()) {
        items.push({
          'id': rows.getString(0), 'taskType': rows.getString(1),
          'chapterIndex': rows.getLong(2), 'output': rows.getString(3),
          'createdAt': rows.getLong(4)
        });
      }
    } finally {
      rows.close();
    }
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'count': items.length, 'artifacts': items }), true);
  }

  private async searchBookCharacters(call: AiToolCall): Promise<AiToolResult> {
    const dao: CharacterProfileDao | null = this.characterDao;
    if (dao === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '人物数据层未就绪' }), false);
    }
    const args: Record<string, ESObject> = argsOf(call);
    const book: Book | null = await this.resolveBook(call, args);
    if (book === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '找不到这本书' }), false);
    }
    let limit: number = argInt(args, 'limit', 20);
    if (limit <= 0 || limit > 50) {
      limit = 20;
    }
    const query: string = JsonUtils.getString(args, 'query', '').trim().toLowerCase();
    const all: BookCharacterProfile[] = await dao.byBook(book.bookUrl, false);
    const out: Record<string, ESObject>[] = [];
    for (let i = 0; i < all.length && out.length < limit; i++) {
      const c: BookCharacterProfile = all[i];
      if (query.length > 0 && c.name.toLowerCase().indexOf(query) < 0
        && c.aliasesJson.toLowerCase().indexOf(query) < 0
        && c.summary.toLowerCase().indexOf(query) < 0
        && c.personality.toLowerCase().indexOf(query) < 0) {
        continue;
      }
      out.push({ 'id': c.id, 'name': c.name, 'aliasesJson': c.aliasesJson,
        'role': c.role, 'personality': c.personality, 'summary': c.summary,
        'updatedAt': c.updatedAt });
    }
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'count': out.length, 'characters': out }), true);
  }

  private async getCharacterProfile(call: AiToolCall): Promise<AiToolResult> {
    const dao: CharacterProfileDao | null = this.characterDao;
    const eventDao: CharacterEventDao | null = this.eventDao;
    const relationDao: CharacterRelationDao | null = this.relationDao;
    if (dao === null || eventDao === null || relationDao === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '人物数据层未就绪' }), false);
    }
    const args: Record<string, ESObject> = argsOf(call);
    const book: Book | null = await this.resolveBook(call, args);
    if (book === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '找不到这本书' }), false);
    }
    const id: string = JsonUtils.getString(args, 'characterId', '');
    let profile: BookCharacterProfile | null = id.length > 0 ? await dao.byId(id) : null;
    if (profile === null) {
      const name: string = JsonUtils.getString(args, 'characterName', '').trim().toLowerCase();
      const all: BookCharacterProfile[] = await dao.byBook(book.bookUrl, false);
      for (let i = 0; i < all.length; i++) {
        if (all[i].name.trim().toLowerCase() === name
          || all[i].aliasesJson.toLowerCase().indexOf(name) >= 0) {
          profile = all[i];
          break;
        }
      }
    }
    if (profile === null || profile.bookUrl !== book.bookUrl) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '找不到这个人物' }), false);
    }
    let limit: number = argInt(args, 'limit', 20);
    if (limit <= 0 || limit > 50) {
      limit = 20;
    }
    const maxChapter: number = args['maxChapterIndex'] !== undefined
      ? argInt(args, 'maxChapterIndex', Number.MAX_SAFE_INTEGER)
      : (args['chapterIndex'] !== undefined ? argInt(args, 'chapterIndex', Number.MAX_SAFE_INTEGER)
        : Number.MAX_SAFE_INTEGER);
    const events: BookCharacterEvent[] = await eventDao.byCharacter(profile.id);
    const evOut: Record<string, ESObject>[] = [];
    for (let i = 0; i < events.length && evOut.length < limit; i++) {
      const e: BookCharacterEvent = events[i];
      if ((e.chapterIndex ?? -1) > maxChapter) {
        continue;
      }
      evOut.push({ 'chapterIndex': e.chapterIndex, 'chapterTitle': e.chapterTitle,
        'eventTimeText': e.eventTimeText, 'content': e.content, 'importance': e.importance });
    }
    const rels: BookCharacterRelation[] = await relationDao.byCharacter(profile.id);
    const relOut: Record<string, ESObject>[] = [];
    for (let i = 0; i < rels.length && relOut.length < limit; i++) {
      const r: BookCharacterRelation = rels[i];
      relOut.push({ 'fromCharacterId': r.fromCharacterId, 'toCharacterId': r.toCharacterId,
        'relationType': r.relationType, 'summary': r.summary, 'attitude': r.attitude });
    }
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'id': profile.id, 'name': profile.name, 'aliasesJson': profile.aliasesJson,
        'personality': profile.personality, 'summary': profile.summary,
        'events': evOut, 'relations': relOut }), true);
  }

  private async searchBookKnowledge(call: AiToolCall): Promise<AiToolResult> {
    const dao: KnowledgeEntryDao | null = this.knowledgeDao;
    if (dao === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '知识数据层未就绪' }), false);
    }
    const args: Record<string, ESObject> = argsOf(call);
    const book: Book | null = await this.resolveBook(call, args);
    if (book === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '找不到这本书' }), false);
    }
    const query: string = JsonUtils.getString(args, 'query', '').trim();
    const type: string = JsonUtils.getString(args, 'type', '').trim();
    const all: BookKnowledgeEntry[] = query.length > 0
      ? await dao.search(book.bookUrl, query) : await dao.byBook(book.bookUrl);
    let limit: number = argInt(args, 'limit', 20);
    if (limit <= 0 || limit > 50) {
      limit = 20;
    }
    const chapterFilter: number = args['chapterIndex'] === undefined
      ? Number.MAX_SAFE_INTEGER : argInt(args, 'chapterIndex', 0);
    const out: Record<string, ESObject>[] = [];
    for (let i = 0; i < all.length && out.length < limit; i++) {
      const k: BookKnowledgeEntry = all[i];
      if (type.length > 0 && k.type !== type) {
        continue;
      }
      const scopeStart: number = k.scopeStartChapter ?? -1;
      const scopeEnd: number = k.scopeEndChapter ?? -1;
      if (scopeStart >= 0 && scopeStart > chapterFilter) {
        continue;
      }
      if (scopeEnd >= 0 && scopeEnd < chapterFilter) {
        continue;
      }
      out.push({ 'id': k.id, 'type': k.type, 'title': k.title,
        'keywordsJson': k.keywordsJson, 'content': k.content,
        'priority': k.priority, 'confidence': k.confidence });
    }
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'count': out.length, 'entries': out }), true);
  }

  private async getBookOutline(call: AiToolCall): Promise<AiToolResult> {
    const dao: OutlineNodeDao | null = this.outlineDao;
    if (dao === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '大纲数据层未就绪' }), false);
    }
    const args: Record<string, ESObject> = argsOf(call);
    const book: Book | null = await this.resolveBook(call, args);
    if (book === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '找不到这本书' }), false);
    }
    const all: BookOutlineNode[] = await dao.byBook(book.bookUrl);
    const type: string = JsonUtils.getString(args, 'nodeType', '').trim();
    const chapter: number = args['chapterIndex'] === undefined
      ? Number.MAX_SAFE_INTEGER : argInt(args, 'chapterIndex', 0);
    let limit: number = argInt(args, 'limit', 50);
    if (limit <= 0 || limit > 100) {
      limit = 50;
    }
    const out: Record<string, ESObject>[] = [];
    for (let i = 0; i < all.length && out.length < limit; i++) {
      const n: BookOutlineNode = all[i];
      if (type.length > 0 && n.nodeType !== type) {
        continue;
      }
      const startChapter: number = n.startChapterIndex ?? -1;
      const endChapter: number = n.endChapterIndex ?? -1;
      if (startChapter >= 0 && startChapter > chapter) {
        continue;
      }
      if (endChapter >= 0 && endChapter < chapter) {
        continue;
      }
      out.push({ 'id': n.id, 'parentId': n.parentId, 'nodeType': n.nodeType,
        'title': n.title, 'summary': n.summary,
        'startChapterIndex': n.startChapterIndex, 'endChapterIndex': n.endChapterIndex });
    }
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'count': out.length, 'nodes': out }), true);
  }

  private async recallMemory(call: AiToolCall): Promise<AiToolResult> {
    const store: relationalStore.RdbStore | null = this.store;
    if (store === null) {
      return new AiToolResult(call.id, call.name, resultJson(false, { 'error': '数据库未就绪' }), false);
    }
    const args: Record<string, ESObject> = argsOf(call);
    const conversationId: string = JsonUtils.getString(args, 'conversationId', '');
    const rows: relationalStore.ResultSet = await store.querySql(
      'SELECT `key`,`value`,`updatedAt` FROM `ai_memory` WHERE `conversationId`=? ORDER BY `updatedAt` DESC',
      [conversationId]);
    const out: Record<string, ESObject>[] = [];
    try {
      while (rows.goToNextRow()) {
        out.push({ 'key': rows.getString(0), 'value': rows.getString(1), 'updatedAt': rows.getLong(2) });
      }
    } finally {
      rows.close();
    }
    return new AiToolResult(call.id, call.name,
      resultJson(true, { 'count': out.length, 'memories': out }), true);
  }

}
