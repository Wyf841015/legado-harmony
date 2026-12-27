/**
 * 章节仓储层 —— 目录读写、按 index 取章、字数统计、正文缓存指针
 *
 * 迁移自 legado:
 *   · data/dao/BookChapterDao.kt 的对外能力（上层原先直接从 ViewModel/help 调 DAO）
 *   · data/repository/BookRepository.kt 里的目录维护部分
 *     （getChapters / getChapterCount / insertChapters / deleteChaptersByBook）
 *   · help/book/BookHelp.kt 的章节正文缓存定位口径
 *     （book_cache/<书目录>/<章节文件名去扩展名>/<getFileName(suffix)>）
 *
 * 差异：
 *   · 本层不写 SQL（全部下沉 data/dao/BookChapterDao.ets），只做编排/事务/统计口径
 *   · Kotlin 的 `getChapterList(bookUrl)` 与 `getChapterList(bookUrl, start, end)` 重载
 *     → 拆名 getChapterList / getChapterListInRange
 *   · 缓存被抽象成「指针对象」ChapterCachePointer：只描述定位信息（bookUrl / 章节 url /
 *     index / 文件名 / 后缀），**不碰文件系统**。真实路径拼装、读写、清理属于 book/ 层
 *     （BookHelp/CacheManager）职责，本层不 import 它，避免与 net/rule 形成环。
 *   · 字数统计口径（新增）：书源给的 wordCount 是字符串（"3000字" / "1.2万字" / "1234"），
 *     本层提供 parseWordCount 与 countWords 把它折成数字，供阅读统计/榜单用；
 *     字符串本身仍原样存表（与 legado 一致，跨端备份可比）。
 */
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../db/DbProvider';
import { runStoreTransaction } from '../db/StoreTransaction';
import {
  BookChapterDao,
  BookChapterCacheInfo,
  ChapterWordCount,
  ChapterWordCountUpdate
} from '../dao/BookChapterDao';
import { BookChapter } from '../../core/BookChapter';
import { StringUtils } from '../../utils/StringUtils';

/** SQLite 绑定参数上限（保守取值，对齐 legado SQLITE_MAX_BIND_PARAMETERS） */
export const CHAPTER_MAX_BIND_PARAMETERS: number = 900;

/** 缓存后缀：正文原文（legado 默认 "nb"） */
export const CHAPTER_CACHE_SUFFIX_CONTENT: string = 'nb';
/** 缓存后缀：净化/替换规则处理后的正文（legado "nr"） */
export const CHAPTER_CACHE_SUFFIX_CLEAN: string = 'nr';
/** 缓存后缀：章节自定义字体（legado "ttf"） */
export const CHAPTER_CACHE_SUFFIX_FONT: string = 'ttf';

/** 抽错误原因：Error.message 优先，非 Error 抛出的值走字符串化兜底 */
function reasonOf(raw: ESObject): string {
  const e = raw as Error;
  if (e !== null && e !== undefined && e.message !== undefined && e.message.length > 0) {
    return e.message;
  }
  return `${raw}`;
}

/** 数组分块 */
function chunkOf<T>(list: T[], size: number): T[][] {
  const out: T[][] = [];
  let i = 0;
  while (i < list.length) {
    out.push(list.slice(i, i + size));
    i += size;
  }
  return out;
}

/** 去重（保序，过滤空串） */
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
 * 章节正文缓存的定位指针（不含绝对路径）。
 *
 * 落盘布局（与 legado BookHelp.getChapterContentFile 一致）：
 *   <downloadDir>/book_cache/<book 目录名>/<subject>/<fileName>
 * 其中 subject = fileName 去掉扩展名的部分，fileName = `<5 位序号>-<标题 md5_16>.<suffix>`。
 * 本类只提供 subject/fileName/index/url/bookUrl，目录名与根路径由 book/ 层拼。
 */
export class ChapterCachePointer {
  /** 所属书籍 */
  bookUrl: string = '';
  /** 章节序号（= BookChapter.index，落库后由目录顺序决定） */
  chapterIndex: number = 0;
  /** 章节 url（chapters 复合主键的一半） */
  chapterUrl: string = '';
  /** 章节标题（缓存命中校验用） */
  title: string = '';
  /** 缓存后缀：nb / nr / ttf，见 CHAPTER_CACHE_SUFFIX_* */
  suffix: string = CHAPTER_CACHE_SUFFIX_CONTENT;
  /** 缓存文件名 `<5 位序号>-<md5_16>.<suffix>` */
  fileName: string = '';
  /** 缓存子目录名 = fileName 去扩展名 */
  subject: string = '';

  constructor(bookUrl: string = '', chapterIndex: number = 0, chapterUrl: string = '',
    title: string = '', suffix: string = CHAPTER_CACHE_SUFFIX_CONTENT) {
    this.bookUrl = bookUrl;
    this.chapterIndex = chapterIndex;
    this.chapterUrl = chapterUrl;
    this.title = title;
    this.suffix = suffix;
  }

  /**
   * 由章节实体组装指针。fileName 直接取 BookChapter.getFileName（core 层已对齐
   * Kotlin 的 `%05d-<md5_16>.<suffix>`），保证与旧版本缓存文件名互通。
   */
  static of(bookUrl: string, chapter: BookChapter, suffix: string): ChapterCachePointer {
    const pointer: ChapterCachePointer =
      new ChapterCachePointer(bookUrl, chapter.index, chapter.url, chapter.title, suffix);
    const name: string = chapter.getFileName(suffix);
    pointer.fileName = name;
    pointer.subject = name.substring(0, name.lastIndexOf('.'));
    return pointer;
  }

  /** 缓存身份键：bookUrl + 章节 url + 后缀（跨 index 变动的失效比对用） */
  key(): string {
    return `${this.bookUrl}\u0001${this.chapterUrl}\u0001${this.suffix}`;
  }

  /** 文件名主体是否可用（标题为空等情况 getFileName 仍可生成，这里只挡住未组装的情况） */
  isValid(): boolean {
    return this.bookUrl.length > 0 && this.fileName.length > 0;
  }
}

/** 整本书的字数统计结果 */
export class ChapterWordCountSummary {
  /** 章节总数（含卷名） */
  chapterCount: number = 0;
  /** 有字数记录的章节数 */
  countedChapters: number = 0;
  /** 合计字数（按 parseWordCount 折算后的数字） */
  totalWords: number = 0;
  /** 合计字数的展示串（如 "12.3万字"） */
  totalWordsText: string = '';
}

/**
 * 章节仓储。DAO 由注入的 RdbStore 构造；省掉注入可用 `ChapterRepository.fromProvider()`。
 */
export class ChapterRepository {

  private store: relationalStore.RdbStore;
  private chapterDao: BookChapterDao;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
    this.chapterDao = new BookChapterDao(store);
  }

  /** 用 DbProvider 已打开的库构造 */
  static fromProvider(): ChapterRepository {
    try {
      return new ChapterRepository(DbProvider.getStore());
    } catch (raw) {
      throw new Error('ChapterRepository.fromProvider: ' + reasonOf(raw));
    }
  }

  /** 连接级事务（DAO 语句都走同一个 store，见 BookRepository 文件头说明） */
  private async runInTransaction(work: () => Promise<void>): Promise<void> {
    // 统一走共享事务守卫：可安全嵌套，不会二次 beginTransaction（P0-1）
    await runStoreTransaction(this.store, work);
  }

  /* ═══════════════════════ 读：目录 / 单章 ═══════════════════════ */

  /** 整份目录，按 index 升序 */
  async getChapterList(bookUrl: string): Promise<BookChapter[]> {
    try {
      return await this.chapterDao.getChapterList(bookUrl);
    } catch (raw) {
      throw new Error('ChapterRepository.getChapterList: ' + reasonOf(raw));
    }
  }

  /** 区间目录 [start, end]（阅读器预加载/分页取用） */
  async getChapterListInRange(bookUrl: string, start: number, end: number): Promise<BookChapter[]> {
    try {
      if (end < start) {
        return [];
      }
      return await this.chapterDao.getChapterListInRange(bookUrl, start, end);
    } catch (raw) {
      throw new Error('ChapterRepository.getChapterListInRange: ' + reasonOf(raw));
    }
  }

  /** 多本书的目录（缓存维护/搜索命中回填用），分批查询 */
  async getChapterListByBooks(bookUrls: string[]): Promise<BookChapter[]> {
    try {
      const urls: string[] = distinctStrings(bookUrls);
      if (urls.length === 0) {
        return [];
      }
      const out: BookChapter[] = [];
      const chunks: string[][] = chunkOf<string>(urls, CHAPTER_MAX_BIND_PARAMETERS);
      for (const part of chunks) {
        const rows: BookChapter[] = await this.chapterDao.getChapterListByBooks(part);
        for (const row of rows) {
          out.push(row);
        }
      }
      return out;
    } catch (raw) {
      throw new Error('ChapterRepository.getChapterListByBooks: ' + reasonOf(raw));
    }
  }

  /** 目录缓存维护用的轻量行（url / 标题 / 是否卷 / index） */
  async getChapterCacheInfos(bookUrl: string): Promise<BookChapterCacheInfo[]> {
    try {
      return await this.chapterDao.getChapterCacheInfoList(bookUrl);
    } catch (raw) {
      throw new Error('ChapterRepository.getChapterCacheInfos: ' + reasonOf(raw));
    }
  }

  /** 按 index 取章；越界返回 null */
  async getChapterByIndex(bookUrl: string, index: number): Promise<BookChapter | null> {
    try {
      if (index < 0) {
        return null;
      }
      return await this.chapterDao.getChapterByIndex(bookUrl, index);
    } catch (raw) {
      throw new Error('ChapterRepository.getChapterByIndex: ' + reasonOf(raw));
    }
  }

  /** 按标题取章（书签/进度恢复定位） */
  async getChapterByTitle(bookUrl: string, title: string): Promise<BookChapter | null> {
    try {
      if (title.length === 0) {
        return null;
      }
      return await this.chapterDao.getChapterByTitle(bookUrl, title);
    } catch (raw) {
      throw new Error('ChapterRepository.getChapterByTitle: ' + reasonOf(raw));
    }
  }

  /** 章节总数 */
  async getChapterCount(bookUrl: string): Promise<number> {
    try {
      return await this.chapterDao.getChapterCount(bookUrl);
    } catch (raw) {
      throw new Error('ChapterRepository.getChapterCount: ' + reasonOf(raw));
    }
  }

  /** 卷名数量 */
  async getVolumeCount(bookUrl: string): Promise<number> {
    try {
      return await this.chapterDao.getVolumeCount(bookUrl);
    } catch (raw) {
      throw new Error('ChapterRepository.getVolumeCount: ' + reasonOf(raw));
    }
  }

  /** 某本书第 index 章的标题；没有返回 null（阅读记录时间线用） */
  async getChapterTitle(bookUrl: string, index: number): Promise<string | null> {
    try {
      return await this.chapterDao.getChapterTitleByUrlAndIndex(bookUrl, index);
    } catch (raw) {
      throw new Error('ChapterRepository.getChapterTitle: ' + reasonOf(raw));
    }
  }

  /** 全书内搜索章节名 */
  async searchChapters(bookUrl: string, key: string): Promise<BookChapter[]> {
    try {
      const keyword: string = StringUtils.trim(key);
      if (keyword.length === 0) {
        return [];
      }
      return await this.chapterDao.search(bookUrl, keyword);
    } catch (raw) {
      throw new Error('ChapterRepository.searchChapters: ' + reasonOf(raw));
    }
  }

  /** 区间内搜索章节名 */
  async searchChaptersInRange(bookUrl: string, key: string, start: number, end: number): Promise<BookChapter[]> {
    try {
      const keyword: string = StringUtils.trim(key);
      if (keyword.length === 0 || end < start) {
        return [];
      }
      return await this.chapterDao.searchInRange(bookUrl, keyword, start, end);
    } catch (raw) {
      throw new Error('ChapterRepository.searchChaptersInRange: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 写：目录整替换 / 追加 / 删除 ═══════════════════════ */

  /**
   * 整份目录替换（不含书籍信息写回 —— 需要同时更新书籍走
   * BookRepository.saveToc）。一个事务里：
   *   1. 先按章节 url 保留已统计好的字数（EPUB/MOBI 的字数不因重载目录丢失）
   *   2. 清空该书目录
   *   3. 分批重插
   * @returns 写入的章节数
   */
  async replaceChapterList(bookUrl: string, chapters: BookChapter[]): Promise<number> {
    try {
      const kept: Map<string, string> = new Map<string, string>();
      const counts: ChapterWordCount[] = await this.chapterDao.getChapterWordCounts(bookUrl);
      for (const item of counts) {
        if (item.wordCount.length > 0) {
          kept.set(item.url, item.wordCount);
        }
      }
      for (const chapter of chapters) {
        // 本地书拆分/占位章自愈后的目录由解析器产出，bookUrl 可能为空；
        // 与 appendChapters 同口径回填，避免目录页按 bookUrl 查不到章节。
        if (chapter.bookUrl.length === 0) {
          chapter.bookUrl = bookUrl;
        }
        if (chapter.wordCount.length === 0) {
          const old: string | undefined = kept.get(chapter.url);
          if (old !== undefined) {
            chapter.wordCount = old;
          }
        }
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.chapterDao.delByBook(bookUrl);
        const chunks: BookChapter[][] = chunkOf<BookChapter>(chapters, CHAPTER_MAX_BIND_PARAMETERS);
        for (const part of chunks) {
          await this.chapterDao.insert(part);
        }
      });
      return chapters.length;
    } catch (raw) {
      throw new Error('ChapterRepository.replaceChapterList: ' + reasonOf(raw));
    }
  }

  /**
   * 追加目录（追更：只插新章节，不动已有章节）。
   * 章节主键是 (url, bookUrl)，重复插入按 REPLACE 覆盖，天然幂等。
   * @returns 写入的章节数
   */
  async appendChapters(bookUrl: string, chapters: BookChapter[]): Promise<number> {
    try {
      if (chapters.length === 0) {
        return 0;
      }
      for (const chapter of chapters) {
        if (chapter.bookUrl.length === 0) {
          chapter.bookUrl = bookUrl;
        }
      }
      await this.runInTransaction(async (): Promise<void> => {
        const chunks: BookChapter[][] = chunkOf<BookChapter>(chapters, CHAPTER_MAX_BIND_PARAMETERS);
        for (const part of chunks) {
          await this.chapterDao.insert(part);
        }
      });
      return chapters.length;
    } catch (raw) {
      throw new Error('ChapterRepository.appendChapters: ' + reasonOf(raw));
    }
  }

  /** 整行更新若干章节（标题/正文偏移等字段被外部改过时） */
  async updateChapters(chapters: BookChapter[]): Promise<void> {
    try {
      if (chapters.length === 0) {
        return;
      }
      const chunks: BookChapter[][] = chunkOf<BookChapter>(chapters, CHAPTER_MAX_BIND_PARAMETERS);
      for (const part of chunks) {
        await this.chapterDao.update(part);
      }
    } catch (raw) {
      throw new Error('ChapterRepository.updateChapters: ' + reasonOf(raw));
    }
  }

  /**
   * 章节直链签名过期、重解析拿到新 URL 后，把旧主键行换成新主键行。
   * chapters 复合主键是 (url, bookUrl)，无法原地改 url —— 删旧行+插新行，
   * chapter.url 须已改成新 URL（调用方先改），本方法删旧主键行后整行重插。
   */
  async replaceChapterUrl(bookUrl: string, chapter: BookChapter, oldUrl: string): Promise<void> {
    const newUrl: string = chapter.url;
    if (oldUrl.length === 0 || newUrl.length === 0 || oldUrl === newUrl) {
      return;
    }
    try {
      await this.runInTransaction(async (): Promise<void> => {
        await this.chapterDao.deleteByUrl(bookUrl, oldUrl);
        await this.chapterDao.insert([chapter]);
      });
    } catch (raw) {
      throw new Error('ChapterRepository.replaceChapterUrl: ' + reasonOf(raw));
    }
  }

  /** 删除某本书的全部目录（删书/换源前调用） */
  async deleteChapterList(bookUrl: string): Promise<void> {
    try {
      await this.chapterDao.delByBook(bookUrl);
    } catch (raw) {
      throw new Error('ChapterRepository.deleteChapterList: ' + reasonOf(raw));
    }
  }

  /**
   * 目录插入/删除后修正后续章节的 index 偏移（legado 的 updateOffsets）。
   * diff 为正表示从 fromIndex 起整体后移，为负表示前移。
   */
  async shiftChapterIndexes(bookUrl: string, fromIndex: number, diff: number): Promise<void> {
    try {
      if (diff === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.chapterDao.updateOffsets(bookUrl, fromIndex, diff);
      });
    } catch (raw) {
      throw new Error('ChapterRepository.shiftChapterIndexes: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 字数统计 ═══════════════════════ */

  /** 单章字数写回（目录加载时书源给了新字数） */
  async updateWordCount(bookUrl: string, chapterUrl: string, wordCount: string): Promise<void> {
    try {
      if (bookUrl.length === 0 || chapterUrl.length === 0) {
        return;
      }
      await this.chapterDao.upWordCount(bookUrl, chapterUrl, wordCount);
    } catch (raw) {
      throw new Error('ChapterRepository.updateWordCount: ' + reasonOf(raw));
    }
  }

  /** 批量字数写回（一次事务，避免逐条写放大） */
  async updateWordCounts(updates: ChapterWordCountUpdate[]): Promise<number> {
    try {
      if (updates.length === 0) {
        return 0;
      }
      await this.runInTransaction(async (): Promise<void> => {
        const chunks: ChapterWordCountUpdate[][] =
          chunkOf<ChapterWordCountUpdate>(updates, CHAPTER_MAX_BIND_PARAMETERS);
        for (const part of chunks) {
          await this.chapterDao.updateWordCounts(part);
        }
      });
      return updates.length;
    } catch (raw) {
      throw new Error('ChapterRepository.updateWordCounts: ' + reasonOf(raw));
    }
  }

  /** 该书每章的字数字符串（目录重插前保留字数用，也供统计页展示） */
  async getChapterWordCounts(bookUrl: string): Promise<ChapterWordCount[]> {
    try {
      return await this.chapterDao.getChapterWordCounts(bookUrl);
    } catch (raw) {
      throw new Error('ChapterRepository.getChapterWordCounts: ' + reasonOf(raw));
    }
  }

  /** 全书字数汇总（章节数 / 有字数的章节数 / 折算后的总字数与展示串） */
  async summarizeWordCount(bookUrl: string): Promise<ChapterWordCountSummary> {
    try {
      const summary: ChapterWordCountSummary = new ChapterWordCountSummary();
      summary.chapterCount = await this.chapterDao.getChapterCount(bookUrl);
      const counts: ChapterWordCount[] = await this.chapterDao.getChapterWordCounts(bookUrl);
      let total: number = 0;
      let counted: number = 0;
      for (const item of counts) {
        const words: number = ChapterRepository.parseWordCount(item.wordCount);
        if (words > 0) {
          total += words;
          counted++;
        }
      }
      summary.totalWords = total;
      summary.countedChapters = counted;
      summary.totalWordsText = StringUtils.wordCountFormat(total);
      return summary;
    } catch (raw) {
      throw new Error('ChapterRepository.summarizeWordCount: ' + reasonOf(raw));
    }
  }

  /**
   * 字数字符串 → 数字。支持 "1234" / "3000字" / "1.2万字" / "12万" / "1,234"。
   * 认不出返回 0（不抛错：书源给的脏值不该打断目录渲染）。
   */
  static parseWordCount(text: string): number {
    if (text === null || text === undefined) {
      return 0;
    }
    let raw: string = text.trim();
    if (raw.length === 0) {
      return 0;
    }
    // 去掉千分位逗号与空白
    raw = raw.replace(/,/g, '').replace(/\s/g, '');
    // 去掉尾部中文单位「字」
    if (raw.endsWith('字')) {
      raw = raw.substring(0, raw.length - 1);
    }
    let scale: number = 1;
    if (raw.endsWith('万字') || raw.endsWith('万')) {
      scale = 10000;
      raw = raw.endsWith('万字') ? raw.substring(0, raw.length - 2) : raw.substring(0, raw.length - 1);
    } else if (raw.endsWith('千字') || raw.endsWith('k') || raw.endsWith('K')) {
      scale = 1000;
      raw = raw.endsWith('千字') ? raw.substring(0, raw.length - 2) : raw.substring(0, raw.length - 1);
    }
    const value: number = Number.parseFloat(raw);
    if (Number.isNaN(value)) {
      return 0;
    }
    return Math.round(value * scale);
  }

  /* ═══════════════════════ 正文缓存指针 ═══════════════════════ */

  /**
   * 单章缓存指针。
   * @param suffix nb=正文原文（默认）/ nr=净化后 / ttf=章节字体，见 CHAPTER_CACHE_SUFFIX_*
   */
  chapterCachePointer(bookUrl: string, chapter: BookChapter,
    suffix: string = CHAPTER_CACHE_SUFFIX_CONTENT): ChapterCachePointer {
    try {
      return ChapterCachePointer.of(bookUrl, chapter, suffix);
    } catch (raw) {
      throw new Error('ChapterRepository.chapterCachePointer: ' + reasonOf(raw));
    }
  }

  /** 整份目录的缓存指针（缓存清理/预下载按这份清单算目标文件） */
  chapterCachePointers(bookUrl: string, chapters: BookChapter[],
    suffix: string = CHAPTER_CACHE_SUFFIX_CONTENT): ChapterCachePointer[] {
    try {
      const out: ChapterCachePointer[] = [];
      for (const chapter of chapters) {
        if (chapter.isVolume) {
          // 卷名没有正文，也就没有缓存文件
          continue;
        }
        out.push(ChapterCachePointer.of(bookUrl, chapter, suffix));
      }
      return out;
    } catch (raw) {
      throw new Error('ChapterRepository.chapterCachePointers: ' + reasonOf(raw));
    }
  }

  /** 直接按 index 取章再算指针（阅读器跳章时省一次查询拼装） */
  async chapterCachePointerAt(bookUrl: string, index: number,
    suffix: string = CHAPTER_CACHE_SUFFIX_CONTENT): Promise<ChapterCachePointer | null> {
    try {
      const chapter: BookChapter | null = await this.chapterDao.getChapterByIndex(bookUrl, index);
      if (chapter === null) {
        return null;
      }
      return ChapterCachePointer.of(bookUrl, chapter, suffix);
    } catch (raw) {
      throw new Error('ChapterRepository.chapterCachePointerAt: ' + reasonOf(raw));
    }
  }

  /**
   * 判断缓存指针是否仍然对应当前章节（标题变了说明缓存内容可能过期）。
   * 只做元数据比对，不读文件。
   */
  pointerMatchesChapter(pointer: ChapterCachePointer, chapter: BookChapter): boolean {
    if (pointer.bookUrl !== chapter.bookUrl || pointer.chapterUrl !== chapter.url) {
      return false;
    }
    return pointer.chapterIndex === chapter.index && pointer.title === chapter.title;
  }
}
