/**
 * 书架仓储层 —— 增删改查 / 分组 / 筛选 / 进度 / 阅读信息 / 搜索快照转书籍
 *
 * 迁移自 legado:
 *   · data/repository/BookRepository.kt（书架查询、进度、目录整替换）
 *   · data/repository/BookshelfRepository.kt（书架排序 sortBooks）
 *   · data/repository/BookGroupMutationRepository.kt（分组增删里的书籍侧动作）
 *   · ui/main/bookshelf/BookshelfViewModel.kt 的 saveBookOrder / moveBooksToGroup
 *
 * 差异（与 Kotlin 侧）：
 *   · Room @Dao 里内联的 SQL 全部下沉在 data/dao/BookDao.ets；本层**不写任何 SQL**，
 *     只做「多表编排 + 事务 + 业务规则」。因为本层不写 SQL，所以也拿不到 DAO 的私有
 *     事务封装，事务改由 store 的连接级 beginTransaction/commit/rollBack 包一层
 *     （DAO 的每条语句都走同一个 store，天然落在同一事务里；DbProvider.createTransaction
 *     返回的 Transaction 对象只对「用该对象执行的语句」生效，包不住 DAO，见 DbProvider 注释）
 *   · Kotlin Flow<T> → Promise<T>：需要观察的调用方自行重复查询（DAO 已保留 flow* 语义的
 *     一次性版本）。
 *   · Kotlin 的重载（getBook(url) / getBook(name, author)）→ 拆名 getBook / getBookByNameAuthor
 *   · 方法名不用 build 前缀（项目约定），组装类动作统一用 convert / apply / save 命名。
 *   · 「隐藏」在本层按 legado 的两种语义分别落地：
 *       setBooksHidden   → 私密（isPrivate / 私密分组掩码），公开书架不显示（DAO setBooksPrivate）
 *       hideBooksFromGroup → 从某个自定义分组里摘掉（清 `group` 位，书还在别的分组/归档里）
 *   · BookGroup 表没有对应 DAO（本次 P1 范围外），所以分组本身的新增/改名/删除不在本层；
 *     detachGroup 只负责「分组被删掉后把书从该组摘干净」。
 */
import { relationalStore } from '@kit.ArkData';
import { DataChangeBus, DataChangeDomain } from '../../core/DataChangeBus';
import { DbProvider } from '../db/DbProvider';
import { runStoreTransaction } from '../db/StoreTransaction';
import {
  BookDao,
  BookShelfItem,
  CacheableBook,
  GroupBookCount,
  PrivateBookFacts,
  ShelfBookSummary
} from '../dao/BookDao';
import { BookChapterDao, ChapterWordCount } from '../dao/BookChapterDao';
import { Book, BOOK_TYPE_NOT_SHELF } from '../../core/Book';
import { BookChapter } from '../../core/BookChapter';
import { SearchBook } from '../../core/SearchBook';
import { BookGroup, BOOK_GROUP_ID_ROOT } from '../../core/BookGroup';
import { BookSource } from '../../core/BookSource';
import { StringUtils } from '../../utils/StringUtils';
import { prefetchShelfTocInBackground } from '../../service/ShelfTocPrefetchRegistry';

/** SQLite 单条语句的绑定参数上限（保守取 900，对齐 legado 的 SQLITE_MAX_BIND_PARAMETERS） */
export const SHELF_MAX_BIND_PARAMETERS: number = 900;

/**
 * 书架筛选条（对应 legado 书架顶部的「未读 / 在读 / 已读完 …」）
 * 与分组是互斥入口：有 filter 时忽略 groupId，有 keyword 时忽略 filter（见 queryShelf 注释）。
 */
export enum ShelfFilter {
  ALL = 0,
  UNREAD = 1,
  READING = 2,
  READ_FINISHED = 3,
  READ_FINISHED_UPDATE = 4,
  READ_FINISHED_COMPLETE = 5,
  UPDATE_ERROR = 6,
  MANGA = 7,
  VIDEO = 8,
  TEXT = 9,
  AUDIO = 10,
  LOCAL = 11
}

/** 书架排序方式（对应 legado 设置项 bookshelfSort + BookGroup.bookSort，-1 = 跟随全局） */
export enum ShelfSort {
  /** 按最近阅读时间 */
  DUR_CHAPTER_TIME = 0,
  /** 按最新章发布时间 */
  LATEST_CHAPTER_TIME = 1,
  /** 按书名（中文序） */
  NAME = 2,
  /** 按手动 order */
  ORDER = 3,
  /** 按「最新章 / 最近阅读」两者较大值 */
  LATEST_OR_DUR = 4,
  /** 按作者（中文序） */
  AUTHOR = 5
}

/** 书架查询条件（groupId 走系统分组/自定义分组派发，见 core/BookGroup 的 BOOK_GROUP_ID_*） */
export class ShelfQuery {
  /** 分组 ID：负值 = 内置虚拟分组，正值 = 自定义分组 */
  groupId: number = BOOK_GROUP_ID_ROOT;

  /** 书架搜索关键字（书名 / 作者 / 文件名），空串表示不搜索 */
  keyword: string = '';

  /** 筛选条 */
  filter: ShelfFilter = ShelfFilter.ALL;

  constructor(groupId: number = BOOK_GROUP_ID_ROOT, keyword: string = '',
    filter: ShelfFilter = ShelfFilter.ALL) {
    this.groupId = groupId;
    this.keyword = keyword;
    this.filter = filter;
  }
}

/** 抽错误原因：Error.message 优先，非 Error 抛出的值（字符串/对象）走字符串化兜底 */
function reasonOf(raw: ESObject): string {
  const e = raw as Error;
  if (e !== null && e !== undefined && e.message !== undefined && e.message.length > 0) {
    return e.message;
  }
  return `${raw}`;
}

/** 数组按 size 分块（IN (...) 的绑定参数会展开，必须分批） */
function chunkOf<T>(list: T[], size: number): T[][] {
  const out: T[][] = [];
  let i = 0;
  while (i < list.length) {
    out.push(list.slice(i, i + size));
    i += size;
  }
  return out;
}

/** 去重（保序，空串过滤掉） */
function distinctStrings(list: string[]): string[] {
  const seen: Set<string> = new Set<string>();
  const out: string[] = [];
  for (const item of list) {
    if (item.length === 0 || seen.has(item)) {
      continue;
    }
    seen.add(item);
    out.push(item);
  }
  return out;
}

/**
 * 书架仓储。DAO 全部由外部注入的 RdbStore 构造（DAO 不依赖 DbProvider），
 * 想省掉注入直接用 `BookRepository.fromProvider()`。
 */
export class BookRepository {

  private store: relationalStore.RdbStore;
  private bookDao: BookDao;
  private chapterDao: BookChapterDao;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
    this.bookDao = new BookDao(store);
    this.chapterDao = new BookChapterDao(store);
  }

  /** 用 DbProvider 已打开的库构造（DbProvider.init 之后可用） */
  static fromProvider(): BookRepository {
    try {
      return new BookRepository(DbProvider.getStore());
    } catch (raw) {
      throw new Error('BookRepository.fromProvider: ' + reasonOf(raw));
    }
  }

  /**
   * 连接级事务：DAO 的每条语句都在 `store` 上执行，所以用 store 的 beginTransaction
   * 就能把多张表的写入包成原子操作（见文件头差异说明）。
   */
  private async runInTransaction(work: () => Promise<void>): Promise<void> {
    // 统一走共享事务守卫：可安全嵌套，不会二次 beginTransaction（P0-1）
    await runStoreTransaction(this.store, work);
  }

  /* ═══════════════════════ 单本 / 批量查询 ═══════════════════════ */

  /** 按 bookUrl 取书 */
  async getBook(bookUrl: string): Promise<Book | null> {
    try {
      return await this.bookDao.getBook(bookUrl);
    } catch (raw) {
      throw new Error('BookRepository.getBook: ' + reasonOf(raw));
    }
  }

  /** 按书名 + 作者取书（对应 Kotlin getBook(name, author)，ArkTS 禁重载故拆名） */
  async getBookByNameAuthor(name: string, author: string): Promise<Book | null> {
    try {
      return await this.bookDao.getBookByNameAuthor(name, author);
    } catch (raw) {
      throw new Error('BookRepository.getBookByNameAuthor: ' + reasonOf(raw));
    }
  }

  /** 按书名 + 书源取书 */
  async getBookByOrigin(name: string, origin: string): Promise<Book | null> {
    try {
      return await this.bookDao.getBookByOrigin(name, origin);
    } catch (raw) {
      throw new Error('BookRepository.getBookByOrigin: ' + reasonOf(raw));
    }
  }

  /** 批量取书；超过绑定参数上限自动分块，返回顺序按 urls 入参顺序 */
  async getBooksByUrls(bookUrls: string[]): Promise<Book[]> {
    try {
      const urls: string[] = distinctStrings(bookUrls);
      if (urls.length === 0) {
        return [];
      }
      const byUrl: Map<string, Book> = new Map<string, Book>();
      const chunks: string[][] = chunkOf<string>(urls, SHELF_MAX_BIND_PARAMETERS);
      for (const part of chunks) {
        const rows: Book[] = await this.bookDao.getBooksByUrls(part);
        for (const row of rows) {
          byUrl.set(row.bookUrl, row);
        }
      }
      const out: Book[] = [];
      for (const url of urls) {
        const book: Book | undefined = byUrl.get(url);
        if (book !== undefined) {
          out.push(book);
        }
      }
      return out;
    } catch (raw) {
      throw new Error('BookRepository.getBooksByUrls: ' + reasonOf(raw));
    }
  }

  /** 全部书籍（含未上架，按 durChapterTime 倒序） */
  async getAllBooks(): Promise<Book[]> {
    try {
      return await this.bookDao.getAll();
    } catch (raw) {
      throw new Error('BookRepository.getAllBooks: ' + reasonOf(raw));
    }
  }

  /**
   * 书架**可见**的书（搜索结果查重、任何「这本书在不在书架」判断都该用它）。
   *
   * 口径 = 公开分组（`PUBLIC_BOOK_FILTER`）+ 非 notShelf 位。
   * 和书架页面看到的一致；`getAllBooks()` 是**全表**，会把私有分组、
   * 缓存下载等用户看不见的书也返回出来，拿它做「在不在书架」判断会误判。
   */
  async getPublicShelfBooks(): Promise<Book[]> {
    try {
      const all: Book[] = await this.bookDao.getAllPublic();
      const out: Book[] = [];
      for (const book of all) {
        if (!book.isNotShelf()) {
          out.push(book);
        }
      }
      return out;
    } catch (raw) {
      throw new Error('BookRepository.getPublicShelfBooks: ' + reasonOf(raw));
    }
  }

  /** 全部书籍的 bookUrl（导入去重、缓存清理用） */
  async getAllBookUrls(): Promise<string[]> {
    try {
      return await this.bookDao.getAllBookUrls();
    } catch (raw) {
      throw new Error('BookRepository.getAllBookUrls: ' + reasonOf(raw));
    }
  }

  /** 书名批量匹配（Kotlin findByName(vararg names)） */
  async findByName(names: string[]): Promise<Book[]> {
    try {
      if (names.length === 0) {
        return [];
      }
      const out: Book[] = [];
      const chunks: string[][] = chunkOf<string>(names, SHELF_MAX_BIND_PARAMETERS);
      for (const part of chunks) {
        const rows: Book[] = await this.bookDao.findByName(part);
        for (const row of rows) {
          out.push(row);
        }
      }
      return out;
    } catch (raw) {
      throw new Error('BookRepository.findByName: ' + reasonOf(raw));
    }
  }

  /** 书架里是否已有此书 */
  async hasBook(bookUrl: string): Promise<boolean> {
    try {
      return await this.bookDao.has(bookUrl);
    } catch (raw) {
      throw new Error('BookRepository.hasBook: ' + reasonOf(raw));
    }
  }

  /** 书架里是否已有同名同作者的书 */
  async hasBookByNameAuthor(name: string, author: string): Promise<boolean> {
    try {
      return await this.bookDao.hasByNameAuthor(name, author);
    } catch (raw) {
      throw new Error('BookRepository.hasBookByNameAuthor: ' + reasonOf(raw));
    }
  }

  /** 上次阅读的书（书架快捷入口） */
  async getLastReadBook(): Promise<Book | null> {
    try {
      return await this.bookDao.getLastReadBook();
    } catch (raw) {
      throw new Error('BookRepository.getLastReadBook: ' + reasonOf(raw));
    }
  }

  /** 阅读器快捷入口用的「上次阅读」，包含本地漫画 */
  async getLastReadBookForReader(): Promise<Book | null> {
    try {
      return await this.bookDao.getLastReadBookForReader();
    } catch (raw) {
      throw new Error('BookRepository.getLastReadBookForReader: ' + reasonOf(raw));
    }
  }

  /** 有新章节可更新的书 */
  async getHasUpdateBooks(): Promise<Book[]> {
    try {
      return await this.bookDao.getHasUpdateBooks();
    } catch (raw) {
      throw new Error('BookRepository.getHasUpdateBooks: ' + reasonOf(raw));
    }
  }

  /** 书架用到的书源（distinct，排除本地与 webDav 书源） */
  async getAllUseBookSource(): Promise<BookSource[]> {
    try {
      return await this.bookDao.getAllUseBookSource();
    } catch (raw) {
      throw new Error('BookRepository.getAllUseBookSource: ' + reasonOf(raw));
    }
  }

  /** 「未分组」分类的书数 */
  async getNoGroupSize(): Promise<number> {
    try {
      return await this.bookDao.getNoGroupSize();
    } catch (raw) {
      throw new Error('BookRepository.getNoGroupSize: ' + reasonOf(raw));
    }
  }

  /** 书架总书数（失效信号用） */
  async getShelfBookCount(): Promise<number> {
    try {
      return await this.bookDao.flowAllBookShelfCount();
    } catch (raw) {
      throw new Error('BookRepository.getShelfBookCount: ' + reasonOf(raw));
    }
  }

  /** 整表行数（含未上架，备份/维护用） */
  async getBookRowCount(): Promise<number> {
    try {
      return await this.bookDao.getAllBookCount();
    } catch (raw) {
      throw new Error('BookRepository.getBookRowCount: ' + reasonOf(raw));
    }
  }

  /** 加书架查重用的轻量快照 */
  async getShelfBookSummaries(): Promise<ShelfBookSummary[]> {
    try {
      return await this.bookDao.getShelfBookSummaries();
    } catch (raw) {
      throw new Error('BookRepository.getShelfBookSummaries: ' + reasonOf(raw));
    }
  }

  /** 缓存维护用：每本书的类型位与章节进度 */
  async getCacheableBooks(bookUrls: string[]): Promise<CacheableBook[]> {
    try {
      if (bookUrls.length === 0) {
        return [];
      }
      return await this.bookDao.getCacheableBooks(bookUrls);
    } catch (raw) {
      throw new Error('BookRepository.getCacheableBooks: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 书架列表：分组 / 筛选 / 关键字 ═══════════════════════ */

  /**
   * 书架列表查询。优先级：keyword > filter > groupId
   * （搜索框展开时筛选项不可用；筛选条选中时分组入口收起 —— 与 legado 交互一致）。
   * 返回结果未排序，调用方用 sortShelfItems 按当前分组/全局设置排序。
   */
  async queryShelf(query: ShelfQuery): Promise<BookShelfItem[]> {
    try {
      const keyword: string = StringUtils.trim(query.keyword);
      if (keyword.length > 0) {
        return await this.bookDao.flowBookShelfSearch(keyword);
      }
      if (query.filter !== ShelfFilter.ALL) {
        return await this.queryShelfByFilter(query.filter);
      }
      return await this.bookDao.flowBookShelfByGroup(query.groupId);
    } catch (raw) {
      throw new Error('BookRepository.queryShelf: ' + reasonOf(raw));
    }
  }

  /** 按筛选条取书架列表 */
  async queryShelfByFilter(filter: ShelfFilter): Promise<BookShelfItem[]> {
    try {
      switch (filter) {
        case ShelfFilter.UNREAD:
          return await this.bookDao.flowBookShelfUnread();
        case ShelfFilter.READING:
          return await this.bookDao.flowBookShelfReading();
        case ShelfFilter.READ_FINISHED:
          return await this.bookDao.flowBookShelfReadFinished();
        case ShelfFilter.READ_FINISHED_UPDATE:
          return await this.bookDao.flowBookShelfReadFinishedUpdate();
        case ShelfFilter.READ_FINISHED_COMPLETE:
          return await this.bookDao.flowBookShelfReadFinishedComplete();
        case ShelfFilter.UPDATE_ERROR:
          return await this.bookDao.flowBookShelfUpdateError();
        case ShelfFilter.MANGA:
          return await this.bookDao.flowBookShelfManga();
        case ShelfFilter.VIDEO:
          return await this.bookDao.flowBookShelfVideo();
        case ShelfFilter.TEXT:
          return await this.bookDao.flowBookShelfText();
        case ShelfFilter.AUDIO:
          return await this.bookDao.flowBookShelfAudio();
        case ShelfFilter.LOCAL:
          return await this.bookDao.flowBookShelfLocal();
        default:
          return await this.bookDao.flowBookShelf();
      }
    } catch (raw) {
      throw new Error('BookRepository.queryShelfByFilter: ' + reasonOf(raw));
    }
  }

  /** 按分组取书架列表（负值走内置虚拟分组的派发） */
  async queryShelfByGroup(groupId: number): Promise<BookShelfItem[]> {
    try {
      return await this.bookDao.flowBookShelfByGroup(groupId);
    } catch (raw) {
      throw new Error('BookRepository.queryShelfByGroup: ' + reasonOf(raw));
    }
  }

  /** 书架搜索（书名 / 作者 / 文件名） */
  async searchShelf(keyword: string): Promise<BookShelfItem[]> {
    try {
      const key: string = StringUtils.trim(keyword);
      if (key.length === 0) {
        return [];
      }
      return await this.bookDao.flowBookShelfSearch(key);
    } catch (raw) {
      throw new Error('BookRepository.searchShelf: ' + reasonOf(raw));
    }
  }

  /** 系统分组的书数（角标） */
  async getSystemGroupCounts(): Promise<GroupBookCount[]> {
    try {
      return await this.bookDao.flowSystemGroupCounts();
    } catch (raw) {
      throw new Error('BookRepository.getSystemGroupCounts: ' + reasonOf(raw));
    }
  }

  /** 某个自定义分组的书数 */
  async getUserGroupBookCount(groupId: number): Promise<number> {
    try {
      return await this.bookDao.flowUserGroupBookCount(groupId);
    } catch (raw) {
      throw new Error('BookRepository.getUserGroupBookCount: ' + reasonOf(raw));
    }
  }

  /** 分组封面用的前若干本书 */
  async getGroupPreview(groupId: number): Promise<BookShelfItem[]> {
    try {
      return await this.bookDao.flowGroupPreview(groupId);
    } catch (raw) {
      throw new Error('BookRepository.getGroupPreview: ' + reasonOf(raw));
    }
  }

  /**
   * 书架排序（对应 BookshelfRepository.sortBooks）。
   * 分组自带 bookSort（>=0 时优先于全局设置），sortOrder == 1 表示降序。
   */
  static sortShelfItems(list: BookShelfItem[], bookSort: number, descending: boolean): BookShelfItem[] {
    const out: BookShelfItem[] = list.slice();
    out.sort((a: BookShelfItem, b: BookShelfItem): number => {
      let diff: number = 0;
      if (bookSort === ShelfSort.LATEST_CHAPTER_TIME) {
        diff = a.latestChapterTime - b.latestChapterTime;
      } else if (bookSort === ShelfSort.NAME) {
        diff = StringUtils.cnCompare(a.name, b.name);
      } else if (bookSort === ShelfSort.ORDER) {
        diff = a.order - b.order;
      } else if (bookSort === ShelfSort.LATEST_OR_DUR) {
        const av: number = Math.max(a.latestChapterTime, a.durChapterTime);
        const bv: number = Math.max(b.latestChapterTime, b.durChapterTime);
        diff = av - bv;
      } else if (bookSort === ShelfSort.AUTHOR) {
        diff = StringUtils.cnCompare(a.author, b.author);
      } else {
        diff = a.durChapterTime - b.durChapterTime;
      }
      return descending ? -diff : diff;
    });
    return out;
  }

  /** 解析排序方式：分组自带 bookSort（>=0）优先，否则跟随全局设置 */
  static resolveBookSort(group: BookGroup | null, globalSort: number): number {
    if (group !== null && group.bookSort >= 0) {
      return group.bookSort;
    }
    return globalSort;
  }

  /* ═══════════════════════ 新增 / 更新 / 删除 ═══════════════════════ */

  /** 加入书架（可选一并写入目录）：book 与 chapters 同事务落库 */
  async addBook(book: Book, chapters: BookChapter[]): Promise<void> {
    try {
      if (book.bookUrl.length === 0) {
        throw new Error('bookUrl 为空，无法加入书架');
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.bookDao.insert([book]);
        if (chapters.length > 0) {
          // 本地书解析器（TXT/EPUB/MOBI 等）只填 chapter.url，不填 bookUrl；
          // 落库前统一回填，否则 chapters.bookUrl 为空，目录页按 bookUrl 查不到任何章节。
          for (const chapter of chapters) {
            if (chapter.bookUrl.length === 0) {
              chapter.bookUrl = book.bookUrl;
            }
          }
          const chunks: BookChapter[][] = chunkOf<BookChapter>(chapters, SHELF_MAX_BIND_PARAMETERS);
          for (const part of chunks) {
            await this.chapterDao.insert(part);
          }
        }
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.addBook: ' + reasonOf(raw));
    }
  }

  /** 批量加入书架（导入/恢复用），同一事务 */
  async addBooks(books: Book[]): Promise<void> {
    try {
      if (books.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        const chunks: Book[][] = chunkOf<Book>(books, SHELF_MAX_BIND_PARAMETERS);
        for (const part of chunks) {
          await this.bookDao.insert(part);
        }
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.addBooks: ' + reasonOf(raw));
    }
  }

  /** 整行更新单本书 */
  async updateBook(book: Book): Promise<void> {
    try {
      await this.bookDao.update([book]);
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.updateBook: ' + reasonOf(raw));
    }
  }

  /** 整行批量更新 */
  async updateBooks(books: Book[]): Promise<void> {
    try {
      if (books.length === 0) {
        return;
      }
      const chunks: Book[][] = chunkOf<Book>(books, SHELF_MAX_BIND_PARAMETERS);
      for (const part of chunks) {
        await this.bookDao.update(part);
      }
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.updateBooks: ' + reasonOf(raw));
    }
  }

  /**
   * 删书：先删该书的章节再删书本身（Schema 里外键不生效，级联必须在仓储层做）。
   * 阅读记录 / 书签的清理分别由 ReadRecordRepository 负责（书签 DAO 未落地）。
   */
  async deleteBook(book: Book): Promise<void> {
    try {
      await this.runInTransaction(async (): Promise<void> => {
        await this.chapterDao.delByBook(book.bookUrl);
        await this.bookDao.delete([book]);
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.deleteBook: ' + reasonOf(raw));
    }
  }

  /** 批量删书（章节一并清掉），同一事务 */
  async deleteBooks(books: Book[]): Promise<void> {
    try {
      if (books.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        for (const book of books) {
          await this.chapterDao.delByBook(book.bookUrl);
        }
        const chunks: Book[][] = chunkOf<Book>(books, SHELF_MAX_BIND_PARAMETERS);
        for (const part of chunks) {
          await this.bookDao.delete(part);
        }
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.deleteBooks: ' + reasonOf(raw));
    }
  }

  /** 清空书架（章节一并清掉） */
  async deleteAllBooks(): Promise<void> {
    try {
      const urls: string[] = await this.bookDao.getAllBookUrls();
      await this.runInTransaction(async (): Promise<void> => {
        for (const url of urls) {
          await this.chapterDao.delByBook(url);
        }
        await this.bookDao.deleteAll();
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.deleteAllBooks: ' + reasonOf(raw));
    }
  }

  /**
   * 换源/换地址：删旧书插新书，bookUrl 变化时清掉旧 URL 的孤儿章节。
   * 章节本身不搬（源变了目录必然要重取），重取走 saveToc。
   */
  async replaceBook(oldBook: Book, newBook: Book): Promise<void> {
    try {
      await this.runInTransaction(async (): Promise<void> => {
        if (oldBook.bookUrl !== newBook.bookUrl) {
          await this.chapterDao.delByBook(oldBook.bookUrl);
        }
        await this.bookDao.replace(oldBook, newBook);
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.replaceBook: ' + reasonOf(raw));
    }
  }

  /** 清理未上架的临时书籍（type 带 NOT_SHELF 位的） */
  async deleteNotShelfBooks(): Promise<void> {
    try {
      const all: Book[] = await this.bookDao.getEveryBook();
      const urls: string[] = [];
      for (const book of all) {
        if ((book.type & BOOK_TYPE_NOT_SHELF) > 0) {
          urls.push(book.bookUrl);
        }
      }
      await this.runInTransaction(async (): Promise<void> => {
        for (const url of urls) {
          await this.chapterDao.delByBook(url);
        }
        await this.bookDao.deleteNotShelfBook();
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.deleteNotShelfBooks: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 阅读进度 / 阅读信息 ═══════════════════════ */

  /** 阅读进度（章节序号 + 页内位置 + 时间），同时清零「发现新章数」 */
  async updateReadProgress(bookUrl: string, chapterIndex: number, chapterPos: number,
    readTime: number): Promise<void> {
    try {
      await this.bookDao.upReadProgress(bookUrl, chapterIndex, chapterPos, readTime);
    } catch (raw) {
      throw new Error('BookRepository.updateReadProgress: ' + reasonOf(raw));
    }
  }

  /** 只更新页内位置（同章翻页，不刷新章节信息） */
  async updateProgressPos(bookUrl: string, pos: number): Promise<void> {
    try {
      await this.bookDao.upProgress(bookUrl, pos);
    } catch (raw) {
      throw new Error('BookRepository.updateProgressPos: ' + reasonOf(raw));
    }
  }

  /** 朗读进度（含章节标题） */
  async updateReadAloudProgress(bookUrl: string, chapterIndex: number, chapterPosition: number,
    chapterTitle: string, updatedAt: number): Promise<void> {
    try {
      const title: string | null = chapterTitle.length === 0 ? null : chapterTitle;
      await this.bookDao.upReadAloudProgress(bookUrl, chapterIndex, chapterPosition, title, updatedAt);
    } catch (raw) {
      throw new Error('BookRepository.updateReadAloudProgress: ' + reasonOf(raw));
    }
  }

  /** 视频播放进度 */
  async updateVideoPlayProgress(bookUrl: string, index: number, pos: number,
    chapterTitle: string, time: number): Promise<void> {
    try {
      const title: string | null = chapterTitle.length === 0 ? null : chapterTitle;
      await this.bookDao.upVideoPlayProgress(bookUrl, index, pos, title, time);
    } catch (raw) {
      throw new Error('BookRepository.updateVideoPlayProgress: ' + reasonOf(raw));
    }
  }

  /** 同步时间（只前进不后退） */
  async updateSyncTime(bookUrl: string, syncTime: number): Promise<void> {
    try {
      await this.bookDao.upSyncTime(bookUrl, syncTime);
    } catch (raw) {
      throw new Error('BookRepository.updateSyncTime: ' + reasonOf(raw));
    }
  }

  /** 书源给出的字数字符串（只在原值为空时写入） */
  async updateWordCount(bookUrl: string, wordCount: string): Promise<void> {
    try {
      await this.bookDao.upWordCount(bookUrl, wordCount);
    } catch (raw) {
      throw new Error('BookRepository.updateWordCount: ' + reasonOf(raw));
    }
  }

  /** 单独某本书的阅读记录开关 */
  async setReadRecordDisabled(bookUrl: string, disabled: boolean): Promise<Book | null> {
    try {
      await this.bookDao.setReadRecordDisabled(bookUrl, disabled);

      DataChangeBus.bump(DataChangeDomain.BOOKS);
      return await this.bookDao.getBook(bookUrl);
    } catch (raw) {
      throw new Error('BookRepository.setReadRecordDisabled: ' + reasonOf(raw));
    }
  }

  /**
   * 刷新检查结果落库：只写 lastCheckTime / lastCheckCount（不改目录、不改进度）。
   * 有新章时同步推进 latestChapterTime，供书架排序与「有更新」筛选使用。
   */
  async markChecked(bookUrl: string, checkTime: number, newChapterCount: number): Promise<Book | null> {
    try {
      const book: Book | null = await this.bookDao.getBook(bookUrl);
      if (book === null) {
        return null;
      }
      book.lastCheckTime = checkTime;
      book.lastCheckCount = newChapterCount > 0 ? newChapterCount : 0;
      if (newChapterCount > 0) {
        book.latestChapterTime = checkTime;
      }
      await this.bookDao.update([book]);

      DataChangeBus.bump(DataChangeDomain.BOOKS);
      return book;
    } catch (raw) {
      throw new Error('BookRepository.markChecked: ' + reasonOf(raw));
    }
  }

  /**
   * 目录整替换 + 书籍阅读信息落库（对应 Kotlin replaceChaptersAndUpdateBook）。
   *
   * 一个事务里做四件事：
   *   1. 若 bookUrl 变过，先清旧 URL 的章节（否则变成没有书籍行的孤儿数据）
   *   2. 保留已统计好的章节字数（按章节 url 对齐，避免每次重载目录把 EPUB/MOBI 字数字清零）
   *   3. 重插整份目录
   *   4. 按新目录推导书籍信息：latestChapterTitle / totalChapterNum / lastCheckTime /
   *      lastCheckCount（新增章数）/ latestChapterTime，然后整行更新书籍
   *
   * @param oldBookUrl 刷新后 bookUrl 可能变化，传旧值以便清理
   * @returns 落库后的书籍对象（已带新计数）
   */
  async saveToc(book: Book, chapters: BookChapter[], oldBookUrl: string): Promise<Book> {
    try {
      let oldWordCounts: Map<string, string> = new Map<string, string>();
      const counts: ChapterWordCount[] = await this.chapterDao.getChapterWordCounts(oldBookUrl);
      for (const item of counts) {
        if (item.wordCount.length > 0) {
          oldWordCounts.set(item.url, item.wordCount);
        }
      }
      for (const chapter of chapters) {
        // 本地书刷新目录时解析器只给 chapter.url，bookUrl 由仓储层回填（与 appendChapters 同口径）
        if (chapter.bookUrl.length === 0) {
          chapter.bookUrl = book.bookUrl;
        }
        if (chapter.wordCount.length === 0) {
          const kept: string | undefined = oldWordCounts.get(chapter.url);
          if (kept !== undefined) {
            chapter.wordCount = kept;
          }
        }
      }
      const latestTitle: string = BookRepository.lastChapterTitle(chapters);
      const newCount: number = chapters.length > book.totalChapterNum
        ? chapters.length - book.totalChapterNum
        : 0;
      const checkTime: number = Date.now();
      book.latestChapterTitle = latestTitle;
      book.totalChapterNum = chapters.length;
      book.lastCheckTime = checkTime;
      book.lastCheckCount = newCount;
      if (newCount > 0) {
        book.latestChapterTime = checkTime;
      }
      await this.runInTransaction(async (): Promise<void> => {
        if (oldBookUrl !== book.bookUrl) {
          await this.chapterDao.delByBook(oldBookUrl);
        }
        await this.chapterDao.delByBook(book.bookUrl);
        const chunks: BookChapter[][] = chunkOf<BookChapter>(chapters, SHELF_MAX_BIND_PARAMETERS);
        for (const part of chunks) {
          await this.chapterDao.insert(part);
        }
        await this.bookDao.update([book]);
      });

      DataChangeBus.bump(DataChangeDomain.BOOKS);
      return book;
    } catch (raw) {
      throw new Error('BookRepository.saveToc: ' + reasonOf(raw));
    }
  }

  /**
   * 目录里最后一个「非卷名」章节的标题（对应 Kotlin latestChapterTitle 取值口径）。
   * 全是卷名或空目录时返回 ''。
   */
  static lastChapterTitle(chapters: BookChapter[]): string {
    for (let i = chapters.length - 1; i >= 0; i--) {
      const chapter: BookChapter = chapters[i];
      if (!chapter.isVolume && chapter.title.length > 0) {
        return chapter.title;
      }
    }
    return '';
  }

  /* ═══════════════════════ 分组 / 隐藏 / 置顶 ═══════════════════════ */

  /**
   * 把若干本书加入某个分组（`group` 掩码置位），同事务。
   * @returns 实际更新的书数
   */
  async moveBooksToGroup(bookUrls: string[], groupId: number): Promise<number> {
    try {
      if (bookUrls.length === 0 || groupId <= 0) {
        return 0;
      }
      const changedCount: number = await this.applyGroupBit(bookUrls, groupId, true);
      // 写库已完成才广播：先广播再写，观察者可能查到旧数据且不会再有第二次信号
      DataChangeBus.bump(DataChangeDomain.BOOKS);
      return changedCount;
    } catch (raw) {
      throw new Error('BookRepository.moveBooksToGroup: ' + reasonOf(raw));
    }
  }

  /** 把若干本书从某个分组里摘掉（清 `group` 位），同事务 */
  async hideBooksFromGroup(bookUrls: string[], groupId: number): Promise<number> {
    try {
      if (bookUrls.length === 0 || groupId <= 0) {
        return 0;
      }
      const changedCount: number = await this.applyGroupBit(bookUrls, groupId, false);
      DataChangeBus.bump(DataChangeDomain.BOOKS);
      return changedCount;
    } catch (raw) {
      throw new Error('BookRepository.hideBooksFromGroup: ' + reasonOf(raw));
    }
  }

  /** group 掩码置位/清位并整行写回的公共实现 */
  private async applyGroupBit(bookUrls: string[], groupId: number, added: boolean): Promise<number> {
    const books: Book[] = await this.getBooksByUrls(bookUrls);
    const changed: Book[] = [];
    for (const book of books) {
      const mask: number = book.group;
      const next: number = added ? (mask | groupId) : (mask & ~groupId);
      if (next !== mask) {
        book.group = next;
        changed.push(book);
      }
    }
    if (changed.length > 0) {
      await this.runInTransaction(async (): Promise<void> => {
        await this.bookDao.update(changed);
      });
    }
    return changed.length;
  }

  /** 分组被删除后，把该组从所有书的掩码里清掉（对应 Kotlin bookDao.removeGroup） */
  async detachGroup(groupId: number): Promise<void> {
    try {
      if (groupId <= 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.bookDao.removeGroup(groupId);
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.detachGroup: ' + reasonOf(raw));
    }
  }

  /**
   * 隐藏 / 取消隐藏（私密语义）：私密书在非私密模式的书架里不显示。
   * 单本标记与私密分组掩码由 DAO 统一折算（等价 Kotlin PrivateBookFacts）。
   */
  async setBooksHidden(bookUrls: string[], hidden: boolean): Promise<void> {
    try {
      if (bookUrls.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.bookDao.setBooksPrivate(bookUrls, hidden);
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.setBooksHidden: ' + reasonOf(raw));
    }
  }

  /** 当前处于私密（隐藏）状态的书 */
  /**
   * 被单本隐藏的书（书架上看不见，但库里有）。
   *
   * 与 `getHiddenBookUrls()` 的区别：这个带完整 Book（名称、封面、作者），
   * 给「显示隐藏的书」列表用；那个只给一串 URL（判定用）。
   */
  async getHiddenBooks(): Promise<Book[]> {
    try {
      return await this.bookDao.flowHiddenBooks();
    } catch (raw) {
      throw new Error('BookRepository.getHiddenBooks: ' + reasonOf(raw));
    }
  }

  async getHiddenBookUrls(): Promise<string[]> {
    try {
      return await this.bookDao.flowPrivateBookUrls();
    } catch (raw) {
      throw new Error('BookRepository.getHiddenBookUrls: ' + reasonOf(raw));
    }
  }

  /** 单本书的私密判定事实（含分组掩码） */
  async getPrivateFacts(bookUrl: string): Promise<PrivateBookFacts> {
    try {
      return await this.bookDao.privateFacts(bookUrl);
    } catch (raw) {
      throw new Error('BookRepository.getPrivateFacts: ' + reasonOf(raw));
    }
  }

  /**
   * 置顶：把选中的书按当前相对顺序排到最前面。
   * order 取 [minOrder - n, minOrder - 1]，升序排序时这些书自然落在最前。
   * @returns 实际改动的书数
   */
  async moveBooksToTop(bookUrls: string[]): Promise<number> {
    try {
      if (bookUrls.length === 0) {
        return 0;
      }
      const books: Book[] = await this.getBooksByUrls(bookUrls);
      if (books.length === 0) {
        return 0;
      }
      books.sort((a: Book, b: Book): number => a.order - b.order);
      const minOrder: number = await this.bookDao.getMinOrder();
      const base: number = minOrder - books.length;
      for (let i = 0; i < books.length; i++) {
        books[i].order = base + i;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.bookDao.update(books);
      });

      DataChangeBus.bump(DataChangeDomain.BOOKS);
      return books.length;
    } catch (raw) {
      throw new Error('BookRepository.moveBooksToTop: ' + reasonOf(raw));
    }
  }

  /** 置底：order 取 [maxOrder + 1, maxOrder + n]，升序排序时落在最后 */
  async moveBooksToBottom(bookUrls: string[]): Promise<number> {
    try {
      if (bookUrls.length === 0) {
        return 0;
      }
      const books: Book[] = await this.getBooksByUrls(bookUrls);
      if (books.length === 0) {
        return 0;
      }
      books.sort((a: Book, b: Book): number => a.order - b.order);
      const maxOrder: number = await this.bookDao.getMaxOrder();
      for (let i = 0; i < books.length; i++) {
        books[i].order = maxOrder + 1 + i;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.bookDao.update(books);
      });

      DataChangeBus.bump(DataChangeDomain.BOOKS);
      return books.length;
    } catch (raw) {
      throw new Error('BookRepository.moveBooksToBottom: ' + reasonOf(raw));
    }
  }

  /**
   * 保存书架拖拽后的顺序（对应 Kotlin saveBookOrder）。
   * 升序：order = index + 1；降序：order = size - index（保持视觉顺序稳定）。
   * @returns 实际写入的书数
   */
  async saveShelfOrder(items: BookShelfItem[], descending: boolean): Promise<number> {
    try {
      if (items.length === 0) {
        return 0;
      }
      const urls: string[] = [];
      for (const item of items) {
        urls.push(item.bookUrl);
      }
      const books: Book[] = await this.getBooksByUrls(urls);
      const byUrl: Map<string, Book> = new Map<string, Book>();
      for (const book of books) {
        byUrl.set(book.bookUrl, book);
      }
      const changed: Book[] = [];
      const size: number = items.length;
      for (let i = 0; i < items.length; i++) {
        const book: Book | undefined = byUrl.get(items[i].bookUrl);
        if (book === undefined) {
          continue;
        }
        const nextOrder: number = descending ? size - i : i + 1;
        if (book.order !== nextOrder) {
          book.order = nextOrder;
          changed.push(book);
        }
      }
      if (changed.length > 0) {
        await this.runInTransaction(async (): Promise<void> => {
          await this.bookDao.update(changed);
        });
      }

      DataChangeBus.bump(DataChangeDomain.BOOKS);
      return changed.length;
    } catch (raw) {
      throw new Error('BookRepository.saveShelfOrder: ' + reasonOf(raw));
    }
  }

  /** 单本书直接设 order（置顶/置底的底层写法，UI 少用） */
  async setBookOrder(bookUrl: string, order: number): Promise<void> {
    try {
      const book: Book | null = await this.bookDao.getBook(bookUrl);
      if (book === null) {
        return;
      }
      book.order = order;
      await this.bookDao.update([book]);
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.setBookOrder: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 系列（多卷本合集） ═══════════════════════ */

  /** 按传入顺序连续写卷序，同事务 */
  async assignSeries(bookUrls: string[], seriesId: string, startOrder: number): Promise<void> {
    try {
      if (bookUrls.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.bookDao.assignSeries(bookUrls, seriesId, startOrder);
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.assignSeries: ' + reasonOf(raw));
    }
  }

  /** 系列改名（整组同步） */
  async renameSeries(oldName: string, newName: string): Promise<void> {
    try {
      if (oldName.length === 0 || newName.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.bookDao.renameSeries(oldName, newName);
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.renameSeries: ' + reasonOf(raw));
    }
  }

  /** 解散系列（seriesId 置空） */
  async clearSeries(seriesName: string): Promise<void> {
    try {
      await this.runInTransaction(async (): Promise<void> => {
        await this.bookDao.clearSeries(seriesName);
      });
      DataChangeBus.bump(DataChangeDomain.BOOKS);
    } catch (raw) {
      throw new Error('BookRepository.clearSeries: ' + reasonOf(raw));
    }
  }

  /** 全部系列名 */
  async getAllSeriesNames(): Promise<string[]> {
    try {
      return await this.bookDao.getAllSeriesNames();
    } catch (raw) {
      throw new Error('BookRepository.getAllSeriesNames: ' + reasonOf(raw));
    }
  }

  /** 系列内最大卷序；无成员时 -1 */
  async getMaxSeriesOrder(seriesName: string): Promise<number> {
    try {
      return await this.bookDao.maxSeriesOrder(seriesName);
    } catch (raw) {
      throw new Error('BookRepository.getMaxSeriesOrder: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 搜索快照 → 书籍 ═══════════════════════ */

  /**
   * 搜索快照转书籍实体（对应 Kotlin SearchBook.toBook()）。
   * 只做对象转换，不落库；落库走 addSearchBook。
   */
  convertSearchBook(searchBook: SearchBook): Book {
    const book: Book = new Book();
    book.name = searchBook.name;
    book.author = searchBook.author;
    book.kind = searchBook.kind;
    book.bookUrl = searchBook.bookUrl;
    book.origin = searchBook.origin;
    book.originName = searchBook.originName;
    book.type = searchBook.type;
    book.wordCount = searchBook.wordCount;
    book.latestChapterTitle = searchBook.latestChapterTitle;
    book.coverUrl = searchBook.coverUrl;
    book.intro = searchBook.intro;
    book.listIntro = searchBook.intro;
    book.tocUrl = searchBook.tocUrl;
    book.originOrder = searchBook.originOrder;
    book.infoHtml = searchBook.infoHtml;
    book.tocHtml = searchBook.tocHtml;
    book.variable = searchBook.variable;
    book.order = 0;
    book.group = 0;
    book.durChapterIndex = 0;
    book.durChapterPos = 0;
    book.durChapterTime = 0;
    book.lastCheckCount = 0;
    return book;
  }

  /**
   * 搜索快照直接加入书架：转换 → 指定分组 → 与目录同事务落库。
   * @param chapters 搜索页可能已经拿到目录；没有就传空数组，之后 saveToc 再取
   * @returns 落库后的 Book（含分组掩码）
   */
  async addSearchBook(searchBook: SearchBook, chapters: BookChapter[], groupId: number): Promise<Book> {
    try {
      const book: Book = this.convertSearchBook(searchBook);
      if (groupId > 0) {
        book.group = groupId;
      }
      // 目录随书入库时同步写总章数。角标公式是
      // max(totalChapterNum - durChapterIndex - 1, 0)，而 convertSearchBook 不带这个字段：
      // 旧实现即使存了 12 章，totalChapterNum 仍是 0 → 书架「未读章节数」永远不显示。
      if (chapters.length > 0) {
        book.totalChapterNum = chapters.length;
      }
      await this.addBook(book, chapters);

      DataChangeBus.bump(DataChangeDomain.BOOKS);
      // 搜索页直接加书架时 chapters 为空：后台补一次目录，拉到后由
      // DefaultShelfTocPrefetcher.saveToc 更新 totalChapterNum 并通知书架刷新。
      // 不 await、不抛 —— 失败不影响加书架成功，也不拖慢点击响应。
      if (chapters.length === 0) {
        prefetchShelfTocInBackground(book.bookUrl);
      }
      return book;
    } catch (raw) {
      throw new Error('BookRepository.addSearchBook: ' + reasonOf(raw));
    }
  }
}
