/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/model/cache/CacheDownloadStateStore.kt
 *     → 缓存占用/状态的统一出口口径（哪些书有缓存、多少章、多大）
 *   · app/src/main/java/io/legado/app/model/cache/CacheDownloadQueue.kt
 *     → 清理时机（整本删、按时间淘汰、超配额淘汰）
 *   · app/src/main/java/io/legado/app/model/cache/ExplicitCacheBookFifo.kt
 *     → 「哪本书该先被清」的排序思路，这里换成按「最近阅读时间」的 LRU
 *
 * 与 Kotlin 侧的差异：
 *   1. legado 的缓存正文在 DB 里，清理 = DELETE + 触发 VACUUM；这里是文件，清理 = 删目录，
 *      不需要 VACUUM，但必须自己算「删掉了多少字节」给用户看，故每次清理前先扫描。
 *   2. 「最久未读」的时间来源：`ChapterCache` 在每次读命中时把 lastReadAt 写进
 *      `<book>/book.meta`（节流 60s）；从未读过的书 lastReadAt = 0，退化为按 lastWriteAt 排，
 *      保证「下完就没再打开的书」优先被清。
 *   3. 本层不碰 DB、不碰 UI、不认识 Book 实体：需要书名/封面请调用方自己按 bookUrl 关联，
 *      书名可以通过 setBookName 反写进缓存元信息（仅用于展示）。
 *   4. 配额策略是「保守淘汰」：优先按时间过期，再按 LRU 删到配额以内；
 *      业务上正在读/正在下的书可以通过 protectBookUrls 保护，避免「边读边被清」。
 */

import { FileUtils } from '../utils/FileUtils';
import { ChapterCache, BookCacheEntry } from './ChapterCache';

/** 缓存书籍目录名格式：<safeName>_<16位hex hash>；其它名字一律不是我们创建的缓存目录（P1 删除守卫） */
const BOOK_CACHE_DIR_PATTERN: RegExp = /^[A-Za-z0-9_-]+_[0-9a-f]{16}$/;

/** 默认的缓存保留天数（超过则视为过期）。0 表示不按时间淘汰 */
export const CACHE_DEFAULT_MAX_AGE_DAYS: number = 30;

/** 一天毫秒数 */
const MS_PER_DAY: number = 24 * 60 * 60 * 1000;

/* ═══════════ 数据结构 ═══════════ */

/** 缓存里的一本书（含展示用的格式化字段） */
export class CacheBookEntry {
  bookUrl: string = '';
  bookName: string = '';
  /** 磁盘目录名 */
  dirName: string = '';
  chapterCount: number = 0;
  bytes: number = 0;
  /** 人类可读大小，如 `12.3 MB` */
  sizeText: string = '';
  /** 最近阅读时间（ms，0 = 从未读过） */
  lastReadAt: number = 0;
  lastWriteAt: number = 0;

  /** LRU 排序键：优先最近阅读，没读过退回最近写入 */
  accessTime(): number {
    return this.lastReadAt > 0 ? this.lastReadAt : this.lastWriteAt;
  }
}

/** 缓存总览（缓存管理页直接展示这几个字段） */
export class CacheOverview {
  totalBytes: number = 0;
  bookCount: number = 0;
  chapterCount: number = 0;
  /** 人类可读总大小 */
  sizeText: string = '';
  /** 当前配额（0 = 未设） */
  quotaBytes: number = 0;
  quotaText: string = '';
  /** 占用率 0~100；未设配额时为 0 */
  usagePercent: number = 0;
}

/** 一次清理的结果 */
export class ClearResult {
  /** 删掉的书数 */
  removedBooks: number = 0;
  /** 删掉的章节数 */
  removedChapters: number = 0;
  /** 释放的字节数 */
  freedBytes: number = 0;
  /** 人类可读的释放量 */
  freedText: string = '';
  /** 被清理的 bookUrl（meta 缺失时为空串，按目录删的） */
  bookUrls: string[] = [];
  /** 清理后仍超出配额（保护名单占着，或剩余书都受保护） */
  stillOverQuota: boolean = false;

  isEmpty(): boolean {
    return this.removedBooks === 0;
  }
}

/* ═══════════ CacheManager ═══════════ */

/**
 * 章节缓存总控：统计、按书/按时间/超配额清理。
 * 全静态（与 ChapterCache 一致），无实例状态，任何页面可随时调用。
 *
 * 典型用法：
 * ```typescript
 * const overview = await CacheManager.overview(1024 * 1024 * 512); // 配额 512MB
 * const books = await CacheManager.listBooks();                    // 已按 LRU 排好，最该清的在最后
 * await CacheManager.clearBook(book.bookUrl);                       // 单本清理
 * const r = await CacheManager.clearByAge(30);                      // 30 天没读过 → 清
 * const r2 = await CacheManager.enforceQuota(512 * 1024 * 1024, [currentBookUrl]); // 超配额 LRU 淘汰
 * ```
 */
export class CacheManager {
  // ────────────────────────── 统计 ──────────────────────────

  /** 缓存总览；quotaBytes 传 0 表示不算占用率 */
  static async overview(quotaBytes: number = 0): Promise<CacheOverview> {
    const books: CacheBookEntry[] = await CacheManager.listBooks();
    const out: CacheOverview = new CacheOverview();
    for (let i = 0; i < books.length; i++) {
      out.totalBytes += books[i].bytes;
      out.chapterCount += books[i].chapterCount;
    }
    out.bookCount = books.length;
    out.sizeText = FileUtils.formatSize(out.totalBytes);
    out.quotaBytes = quotaBytes > 0 ? quotaBytes : 0;
    out.quotaText = out.quotaBytes > 0 ? FileUtils.formatSize(out.quotaBytes) : '';
    if (out.quotaBytes > 0) {
      const p: number = Math.floor((out.totalBytes * 100) / out.quotaBytes);
      out.usagePercent = p > 100 ? 100 : p;
    }
    return out;
  }

  /**
   * 已缓存的书列表，**按「最近访问」降序**（最该清理的排最后，用 pop 就能拿到）。
   * 访问时间 = lastReadAt > 0 ? lastReadAt : lastWriteAt。
   */
  static async listBooks(): Promise<CacheBookEntry[]> {
    const raw: BookCacheEntry[] = await ChapterCache.bookEntries();
    const out: CacheBookEntry[] = [];
    for (let i = 0; i < raw.length; i++) {
      const one: BookCacheEntry = raw[i];
      const entry: CacheBookEntry = new CacheBookEntry();
      entry.bookUrl = one.bookUrl;
      entry.bookName = one.bookName;
      entry.dirName = one.dirName;
      entry.chapterCount = one.chapterCount;
      entry.bytes = one.bytes;
      entry.sizeText = FileUtils.formatSize(one.bytes);
      entry.lastReadAt = one.lastReadAt;
      entry.lastWriteAt = one.lastWriteAt;
      out.push(entry);
    }
    out.sort((a: CacheBookEntry, b: CacheBookEntry) => b.accessTime() - a.accessTime());
    return out;
  }

  /** 单本书的缓存用量；没有缓存时返回空条目（bookUrl 已填） */
  static async bookUsage(bookUrl: string): Promise<CacheBookEntry> {
    const raw: BookCacheEntry = await ChapterCache.measureBook(bookUrl);
    const entry: CacheBookEntry = new CacheBookEntry();
    entry.bookUrl = bookUrl;
    entry.bookName = raw.bookName;
    entry.dirName = raw.dirName;
    entry.chapterCount = raw.chapterCount;
    entry.bytes = raw.bytes;
    entry.sizeText = FileUtils.formatSize(raw.bytes);
    entry.lastReadAt = raw.lastReadAt;
    entry.lastWriteAt = raw.lastWriteAt;
    return entry;
  }

  /** 缓存总字节数 */
  static async totalBytes(): Promise<number> {
    const books: CacheBookEntry[] = await CacheManager.listBooks();
    let total: number = 0;
    for (let i = 0; i < books.length; i++) {
      total += books[i].bytes;
    }
    return total;
  }

  // ────────────────────────── 清理 ──────────────────────────

  /** 清掉一本书的缓存（幂等：本来就没缓存也算成功） */
  static async clearBook(bookUrl: string): Promise<ClearResult> {
    const result: ClearResult = new ClearResult();
    if (bookUrl === null || bookUrl === undefined || bookUrl.length === 0) {
      return result;
    }
    const before: CacheBookEntry = await CacheManager.bookUsage(bookUrl);
    const ok: boolean = await ChapterCache.removeBook(bookUrl);
    if (!ok) {
      return result;
    }
    result.removedBooks = 1;
    result.removedChapters = before.chapterCount;
    result.freedBytes = before.bytes;
    result.freedText = FileUtils.formatSize(before.bytes);
    result.bookUrls.push(bookUrl);
    return result;
  }

  /** 清空全部章节缓存 */
  static async clearAll(): Promise<ClearResult> {
    const result: ClearResult = new ClearResult();
    const books: CacheBookEntry[] = await CacheManager.listBooks();
    for (let i = 0; i < books.length; i++) {
      result.removedChapters += books[i].chapterCount;
      result.freedBytes += books[i].bytes;
    }
    await ChapterCache.clearAll();
    result.removedBooks = books.length;
    result.freedText = FileUtils.formatSize(result.freedBytes);
    for (let i = 0; i < books.length; i++) {
      result.bookUrls.push(books[i].bookUrl);
    }
    return result;
  }

  /**
   * 按时间清理：清掉「最近访问时间早于 cutoffMs」的书。
   * 从未读过也从没写过时间（0）的目录同样会被清掉 —— 那是残留垃圾。
   */
  static async clearBefore(cutoffMs: number, protectBookUrls: string[] = []): Promise<ClearResult> {
    const result: ClearResult = new ClearResult();
    if (cutoffMs <= 0) {
      return result;
    }
    const protect: Set<string> = CacheManager.protectSet(protectBookUrls);
    const books: CacheBookEntry[] = await CacheManager.listBooks();
    for (let i = 0; i < books.length; i++) {
      const book: CacheBookEntry = books[i];
      if (book.bookUrl.length > 0 && protect.has(book.bookUrl)) {
        continue;
      }
      if (book.accessTime() >= cutoffMs) {
        continue;
      }
      const ok: boolean = await CacheManager.removeEntry(book, protect);
      if (!ok) {
        continue;
      }
      result.removedBooks++;
      result.removedChapters += book.chapterCount;
      result.freedBytes += book.bytes;
      result.bookUrls.push(book.bookUrl);
    }
    result.freedText = FileUtils.formatSize(result.freedBytes);
    return result;
  }

  /** 按天数清理：days <= 0 视为不清理 */
  static async clearByAge(days: number, protectBookUrls: string[] = []): Promise<ClearResult> {
    if (days <= 0) {
      return new ClearResult();
    }
    const cutoff: number = Date.now() - Math.floor(days) * MS_PER_DAY;
    return await CacheManager.clearBefore(cutoff, protectBookUrls);
  }

  /**
   * 超配额清理：从「最久未访问」开始整本删，直到总量 <= maxBytes。
   * @param maxBytes        配额上限（<=0 视为不限，直接返回空结果）
   * @param protectBookUrls 保护名单（正在读 / 正在下的书），不会被删
   */
  static async enforceQuota(maxBytes: number, protectBookUrls: string[] = []): Promise<ClearResult> {
    const result: ClearResult = new ClearResult();
    if (maxBytes <= 0) {
      return result;
    }
    const protect: Set<string> = CacheManager.protectSet(protectBookUrls);
    // listBooks 已按访问时间降序 → 从尾部开始删就是 LRU
    const books: CacheBookEntry[] = await CacheManager.listBooks();
    let total: number = 0;
    for (let i = 0; i < books.length; i++) {
      total += books[i].bytes;
    }
    if (total <= maxBytes) {
      return result;
    }
    for (let i = books.length - 1; i >= 0; i--) {
      if (total <= maxBytes) {
        break;
      }
      const book: CacheBookEntry = books[i];
      if (book.bookUrl.length === 0) {
        // 没有 meta 的目录：无从得知是否受保护，直接当垃圾清掉
        const okOrphan: boolean = await CacheManager.removeEntry(book, protect);
        if (okOrphan) {
          total -= book.bytes;
          result.removedBooks++;
          result.removedChapters += book.chapterCount;
          result.freedBytes += book.bytes;
          result.bookUrls.push('');
        }
        continue;
      }
      if (protect.has(book.bookUrl)) {
        continue;
      }
      const ok: boolean = await CacheManager.removeEntry(book, protect);
      if (!ok) {
        continue;
      }
      total -= book.bytes;
      result.removedBooks++;
      result.removedChapters += book.chapterCount;
      result.freedBytes += book.bytes;
      result.bookUrls.push(book.bookUrl);
    }
    result.freedText = FileUtils.formatSize(result.freedBytes);
    result.stillOverQuota = total > maxBytes;
    return result;
  }

  /**
   * 组合策略（推荐入口）：先按时间过期，再按配额 LRU 淘汰。
   * @param maxBytes     配额上限（<=0 不限）
   * @param maxAgeDays   保留天数（<=0 不按时间清）
   * @param protectBookUrls 保护名单
   */
  static async autoTrim(maxBytes: number, maxAgeDays: number = CACHE_DEFAULT_MAX_AGE_DAYS,
    protectBookUrls: string[] = []): Promise<ClearResult> {
    const result: ClearResult = new ClearResult();
    const aged: ClearResult = await CacheManager.clearByAge(maxAgeDays, protectBookUrls);
    CacheManager.merge(result, aged);
    const quota: ClearResult = await CacheManager.enforceQuota(maxBytes, protectBookUrls);
    CacheManager.merge(result, quota);
    result.stillOverQuota = quota.stillOverQuota;
    return result;
  }

  // ────────────────────────── 元信息维护 ──────────────────────────

  /** 标记「这本书刚被读过/刚被下载过」，LRU 依赖它（强制写盘，无视 60s 节流） */
  static async touch(bookUrl: string): Promise<void> {
    await ChapterCache.touchRead(bookUrl, true);
  }

  /** 记书名（只写缓存元信息，书籍元数据仍归 Repository） */
  static async setBookName(bookUrl: string, bookName: string): Promise<void> {
    await ChapterCache.setBookName(bookUrl, bookName);
  }

  /** 字节数 → 人类可读（`FileUtils.formatSize` 的统一出口，UI 不必自己拼） */
  static formatSize(bytes: number): string {
    return FileUtils.formatSize(bytes);
  }

  // ────────────────────────── 内部 ──────────────────────────

  /** 删一条缓存记录：优先按 bookUrl 走 ChapterCache；meta 缺失时按目录名删 */
  private static async removeEntry(entry: CacheBookEntry, protect: Set<string>): Promise<boolean> {
    if (entry.bookUrl.length > 0) {
      // 保护名单里的书（含正在读/正在下）绝不因 meta 缺失被误删
      if (protect.has(entry.bookUrl)) {
        return false;
      }
      return await ChapterCache.removeBook(entry.bookUrl);
    }
    // bookUrl 为空 = meta 缺失的孤儿目录。只删「确实是我们生成的」名字，
    // 避免 root 被 setRootDir 指向任意目录时把无关内容一起删掉（P1）
    if (!BOOK_CACHE_DIR_PATTERN.test(entry.dirName)) {
      return false;
    }
    const root: string = ChapterCache.rootDir();
    if (root.length === 0) {
      return false;
    }
    return await FileUtils.deletePath(FileUtils.getPath(root, [entry.dirName]), true);
  }

  private static protectSet(bookUrls: string[]): Set<string> {
    const set: Set<string> = new Set<string>();
    if (bookUrls === null || bookUrls === undefined) {
      return set;
    }
    for (let i = 0; i < bookUrls.length; i++) {
      if (bookUrls[i].length > 0) {
        set.add(bookUrls[i]);
      }
    }
    return set;
  }

  private static merge(target: ClearResult, one: ClearResult): void {
    target.removedBooks += one.removedBooks;
    target.removedChapters += one.removedChapters;
    target.freedBytes += one.freedBytes;
    for (let i = 0; i < one.bookUrls.length; i++) {
      target.bookUrls.push(one.bookUrls[i]);
    }
    target.freedText = FileUtils.formatSize(target.freedBytes);
  }
}
