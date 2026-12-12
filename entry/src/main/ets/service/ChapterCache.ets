/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/help/book/BookHelp.kt
 *     → hasContent / getContent / saveContent / delContent / delBookContent 的文件落盘分支
 *   · app/src/main/java/io/legado/app/model/cache/CacheDownloadModels.kt
 *     → CacheBookDownloadState 的「已缓存章节 / 失败章节」口径
 *
 * 与 Kotlin 侧的差异（都是为了鸿蒙侧能真跑起来）：
 *   1. legado 把整章正文塞进 SQLite 的 `chapter_contents` 大字段表；这里改成
 *      「一本书一个目录、一章一个文件」。原因：正文是 MB 级文本，混在 DB 里会让
 *      RDB 页缓存被大字段挤占、且整本清理要扫表；文件系统天然支持按书 rm -r 与 du 式统计。
 *      DB 里仍然只有章节元信息（chapters 表），本文件**不写任何 DB**。
 *   2. 目录名不能直接用 bookUrl：bookUrl 里带 `http://`、`/`、`?`、`#`、`%`，
 *      在 POSIX 下 `/` 会被当路径分隔符（等于把 cache 写散到任意目录），且 URL 长度
 *      可能超过 255 字节的文件名上限。故用「安全化前缀 + 稳定短哈希」双段命名：
 *         `https___www.example.com_book_12345_a1b2c3d4e5f60718`
 *      前缀保证人肉可读（排查问题一眼看出是哪本书），哈希保证唯一（前缀被截断后不撞车）。
 *   3. 章节文件里带一小段自描述头部（index / title / url / savedAt / charset），
 *      这样即使 chapters 表被重建，缓存文件本身仍能回答「我是哪一章、什么时候存的」。
 *      没有头部的旧纯文本文件按「整体即正文」兼容读取。
 *   4. Kotlin 的 `File` 同步 IO → `@ohos.file.fs` Promise API，全部 async/await（CONVENTIONS §4）。
 *   5. 写入走 FileUtils.writeTextAtomic（先写 .tmp 再 rename）：进程被杀不会留下半截正文，
 *      阅读器永远读不到不完整的章节。
 *
 * 命名约定：本文件的「index」= `BookChapter.index`（章节序号，不是 DB 主键 id）。
 */

import { fileIo as fs } from '@kit.CoreFileKit';
import { FileUtils, BY_NAME_ASC } from '../utils/FileUtils';

/** 缓存根目录名，落在 FileUtils.filesDir() 下（持久化目录，不会被系统当临时缓存清掉） */
export const CHAPTER_CACHE_ROOT_DIR: string = 'chapter_cache';

/** 章节文件后缀；正文一律以 utf-8 明文存 */
export const CHAPTER_CACHE_FILE_SUFFIX: string = '.txt';

/** 章节文件首行魔数，用于区分「带头部的新格式」与「无头部的旧纯文本」 */
export const CHAPTER_CACHE_FILE_MAGIC: string = '#LGC1';

/** 头部与正文的分隔行（前后各一个换行） */
export const CHAPTER_CACHE_CONTENT_MARK: string = '#---content---';

/** 单本书目录内的元信息文件名（不是章节文件，不参与章节计数） */
export const CHAPTER_CACHE_META_FILE: string = 'book.meta';

/** 元信息文件首行魔数 */
export const CHAPTER_CACHE_META_MAGIC: string = '#LGM1';

/** 章节文件名里序号的补零宽度（8 位 → 目录内按文件名排序即章节顺序） */
export const CHAPTER_CACHE_INDEX_WIDTH: number = 8;

/** 目录名中文/英文前缀的最大长度（留出哈希段与分隔符的余量） */
export const CHAPTER_CACHE_NAME_MAX: number = 48;

/** 目录名里稳定哈希段的长度（16 个 hex 字符 = 64 bit，撞车概率可忽略） */
export const CHAPTER_CACHE_NAME_HASH_LEN: number = 16;

/** touchRead 的最小写盘间隔：阅读时每翻一章都改 meta 会造成无谓 IO */
export const CHAPTER_CACHE_TOUCH_INTERVAL_MS: number = 60000;

/** 章节正文文件名：`00000012.txt`，负数序号写作 `n0000003.txt`（章节序号理论上不会负，防御式） */
const CHAPTER_FILE_REGEX: RegExp = /^n?\d{8,}\.txt$/;

/**
 * 目录名白名单：字母 / 数字 / 中日韩汉字 / `.` `_` `-`，其余一律换成 `_`。
 * FileUtils.sanitizeFileName 只处理 `\ / : * ? " < > |` 与控制符，`# % & = $ ! ' , ;`
 * 这些在 POSIX 下虽然是合法文件名字符，但会坑到 adb shell / 备份脚本 / 用户手敲路径，
 * 且不同文件系统与同步工具（WebDAV、第三方文件管理器）对这些字符的容忍度不一致。
 * 章节序号是数字、唯一性靠末尾哈希兜底，所以这里可以放心收紧到白名单。
 */
const SAFE_NAME_REGEX: RegExp = /[^0-9A-Za-z\u4e00-\u9fff._-]/g;

/** 连续下划线折叠（`a//b` 会被洗成 `a__b`，折叠后更好认） */
const REPEAT_UNDERSCORE_REGEX: RegExp = /_{2,}/g;

/* ═══════════ 数据结构 ═══════════ */

/**
 * 一章的缓存条目（读结果 / 写载荷共用）。
 * 字段全部给默认值，便于 `new` 出来按需赋值（ArkTS 禁裸对象字面量赋给 class 类型）。
 */
export class ChapterCacheEntry {
  bookUrl: string = '';
  /** 章节序号 = BookChapter.index */
  index: number = 0;
  title: string = '';
  /** 章节地址；缓存命中时可用于校验「同一 index 是否换了 url」 */
  url: string = '';
  /** 正文（不含头部） */
  content: string = '';
  /** 落盘使用的字符集；本实现恒为 utf-8，保留字段以便将来兼容外链 txt */
  charset: string = 'utf-8';
  /** 写盘时间（ms）；无头部的旧文件为 0 */
  savedAt: number = 0;
  /** 书名，写 meta 时顺带记录，便于缓存管理页展示 */
  bookName: string = '';

  /** 正文是否为空（空正文一律不落盘，读出来也算未命中） */
  isEmpty(): boolean {
    return this.content.length === 0;
  }
}

/** 单本书的缓存元信息（存在 `<book>/book.meta`，key=value 文本格式） */
export class BookCacheMeta {
  bookUrl: string = '';
  bookName: string = '';
  /** 首次缓存时间（ms） */
  createdAt: number = 0;
  /** 最近一次写入章节的时间（ms） */
  lastWriteAt: number = 0;
  /**
   * 最近一次阅读本缓存的时间（ms）。
   * 超配额清理按它做 LRU：0 表示从未读过（最该被清）。
   */
  lastReadAt: number = 0;
}

/** 缓存扫描结果的一本书（BookCacheEntry 用于统计/清理决策，不含正文） */
export class BookCacheEntry {
  bookUrl: string = '';
  bookName: string = '';
  /** 磁盘目录名（= ChapterCache.bookDirName(bookUrl)） */
  dirName: string = '';
  chapterCount: number = 0;
  bytes: number = 0;
  lastWriteAt: number = 0;
  lastReadAt: number = 0;

  /** LRU 排序键：优先「最近阅读」，没读过则退回「最近写入」 */
  accessTime(): number {
    return this.lastReadAt > 0 ? this.lastReadAt : this.lastWriteAt;
  }
}

/** 全局缓存统计 */
export class ChapterCacheStats {
  totalBytes: number = 0;
  bookCount: number = 0;
  chapterCount: number = 0;
}

/** 内部：目录测量的累加器 */
class DirMeasure {
  bytes: number = 0;
  fileCount: number = 0;
  chapterCount: number = 0;
  /** 目录内文件的最大 mtime（ms），meta 缺失时当写入时间用 */
  newestMtime: number = 0;
}

/* ═══════════ 小工具 ═══════════ */

/** 数字左补零（不用 padStart，避免依赖 lib 版本） */
function padNumber(value: number, width: number): string {
  let s: string = Math.trunc(value).toString();
  while (s.length < width) {
    s = '0' + s;
  }
  return s;
}

/**
 * 头部值的单行转义：章节标题可能带换行（不少书源目录里就有），
 * 不转义会直接把 key=value 结构打断。
 */
function escapeHeaderValue(value: string): string {
  let out: string = value.replace(/\\/g, '\\\\');
  out = out.replace(/\n/g, '\\n');
  out = out.replace(/\r/g, '\\r');
  out = out.replace(/\t/g, '\\t');
  return out;
}

/** 与 escapeHeaderValue 对称的反向还原 */
function unescapeHeaderValue(value: string): string {
  let out: string = '';
  let i = 0;
  while (i < value.length) {
    const ch: string = value.charAt(i);
    if (ch === '\\' && i + 1 < value.length) {
      const next: string = value.charAt(i + 1);
      if (next === 'n') {
        out += '\n';
        i += 2;
        continue;
      }
      if (next === 'r') {
        out += '\r';
        i += 2;
        continue;
      }
      if (next === 't') {
        out += '\t';
        i += 2;
        continue;
      }
      if (next === '\\') {
        out += '\\';
        i += 2;
        continue;
      }
    }
    out += ch;
    i++;
  }
  return out;
}

/**
 * 稳定的 64 位 FNV-1a（按 UTF-16 码元喂入），输出 16 位小写 hex。
 * 不用 Codec.md5：目录命名是高频路径，没必要为它拉起 cryptoFramework；
 * FNV-1a 纯算术、无平台依赖、结果稳定（同样的 bookUrl 永远同一个目录名）。
 */
function stableHash64(text: string): string {
  let h1: number = 0xcbf29ce4;
  let h2: number = 0x84222325;
  for (let i = 0; i < text.length; i++) {
    const c: number = text.charCodeAt(i);
    h1 = h1 ^ (c & 0xff);
    // 乘法用移位+加法实现 32 位环绕（ArkTS 的 * 会丢精度到 double）
    h1 = (h1 + ((h1 << 1) + (h1 << 4) + (h1 << 7) + (h1 << 8) + (h1 << 24))) >>> 0;
    h2 = h2 ^ ((c >>> 8) & 0xff);
    h2 = (h2 + ((h2 << 1) + (h2 << 4) + (h2 << 7) + (h2 << 8) + (h2 << 24))) >>> 0;
    h2 = (h2 ^ (h1 >>> 13)) >>> 0;
  }
  const hi: string = (h1 >>> 0).toString(16);
  const lo: string = (h2 >>> 0).toString(16);
  return padHex(hi) + padHex(lo);
}

/** 单段 hex 补到 8 位 */
function padHex(text: string): string {
  let s: string = text;
  while (s.length < 8) {
    s = '0' + s;
  }
  return s.substring(s.length - 8);
}

/* ═══════════ ChapterCache ═══════════ */

/**
 * 章节正文的文件缓存。全静态（无实例状态），路径由 bookUrl 派生，调用方不需要持有句柄。
 *
 * 目录布局：
 * ```
 * <filesDir>/chapter_cache/
 *   └─ <safeName>_<hash16>/          ← 一本书一个目录
 *        ├─ book.meta                ← BookCacheMeta（lastReadAt 供 LRU 清理）
 *        ├─ 00000000.txt             ← 第 0 章正文（带自描述头部）
 *        ├─ 00000001.txt
 *        └─ ...
 * ```
 */
export class ChapterCache {
  /** 测试/多账号场景可改根目录；默认走 FileUtils.filesDir() */
  private static rootOverride: string = '';

  /** bookUrl → BookCacheMeta 的进程内缓存，避免每章都读一次 meta 文件 */
  private static metaCache: Map<string, BookCacheMeta> = new Map<string, BookCacheMeta>();

  // ────────────────────────── 路径 ──────────────────────────

  /** 覆盖缓存根目录（传空串恢复默认） */
  static setRootDir(dir: string): void {
    ChapterCache.rootOverride = dir === null || dir === undefined ? '' : dir;
    ChapterCache.metaCache.clear();
  }

  /**
   * 缓存根目录。FileUtils 未注入沙箱目录时返回空串 ——
   * 调用方据此判断「缓存不可用」，而不是往相对路径乱写。
   */
  static rootDir(): string {
    if (ChapterCache.rootOverride.length > 0) {
      return ChapterCache.rootOverride;
    }
    const base: string = FileUtils.filesDir();
    if (base.length === 0) {
      return '';
    }
    return FileUtils.getPath(base, [CHAPTER_CACHE_ROOT_DIR]);
  }

  /** 缓存是否可用（沙箱目录已注入或已手工 setRootDir） */
  static isReady(): boolean {
    return ChapterCache.rootDir().length > 0;
  }

  /**
   * bookUrl → 目录名。两道清洗：
   *   ① FileUtils.sanitizeFileName：`\ / : * ? " < > |` 与控制符 → `_`（防止路径穿越，
   *      `/` 不换掉的话 `http://a/b` 会被当成 `http:` + `a` + `b` 三层目录）；
   *   ② 白名单 SAFE_NAME_REGEX：字母/数字/汉字/`._-` 之外的字符（`# % & = $ ! , ;` 等）→ `_`，
   *      避免路径里出现 shell 元字符。
   * 再截断到 48 字符，末尾接 16 位稳定哈希，保证：
   *   · 不含路径分隔符 → 不会被写到缓存根之外；
   *   · 空串/纯特殊字符的 bookUrl 也会得到 `_<hash>` 而不是 `.`；
   *   · 不同 bookUrl 即使前缀相同（或被截断成同一前缀）也不会共用目录。
   */
  static bookDirName(bookUrl: string): string {
    if (bookUrl === null || bookUrl === undefined || bookUrl.length === 0) {
      return '';
    }
    let prefix: string = FileUtils.sanitizeFileName(bookUrl).replace(SAFE_NAME_REGEX, '_');
    prefix = prefix.replace(REPEAT_UNDERSCORE_REGEX, '_');
    if (prefix.length > CHAPTER_CACHE_NAME_MAX) {
      prefix = prefix.substring(0, CHAPTER_CACHE_NAME_MAX);
    }
    const hash: string = stableHash64(bookUrl).substring(0, CHAPTER_CACHE_NAME_HASH_LEN);
    return prefix + '_' + hash;
  }

  /** 单本书的缓存目录绝对路径；缓存不可用或 bookUrl 为空时返回空串 */
  static bookDir(bookUrl: string): string {
    const name: string = ChapterCache.bookDirName(bookUrl);
    if (name.length === 0) {
      return '';
    }
    const root: string = ChapterCache.rootDir();
    if (root.length === 0) {
      return '';
    }
    return FileUtils.getPath(root, [name]);
  }

  /** 章节文件名：序号补零 8 位 + `.txt`（按名排序即按章节排序） */
  static chapterFileName(index: number): string {
    const n: number = Math.trunc(index);
    if (n < 0) {
      return 'n' + padNumber(-n, CHAPTER_CACHE_INDEX_WIDTH) + CHAPTER_CACHE_FILE_SUFFIX;
    }
    return padNumber(n, CHAPTER_CACHE_INDEX_WIDTH) + CHAPTER_CACHE_FILE_SUFFIX;
  }

  /** 单章缓存文件绝对路径；缓存不可用时返回空串 */
  static chapterPath(bookUrl: string, index: number): string {
    const dir: string = ChapterCache.bookDir(bookUrl);
    if (dir.length === 0) {
      return '';
    }
    return FileUtils.getPath(dir, [ChapterCache.chapterFileName(index)]);
  }

  /** meta 文件路径 */
  static metaPath(bookUrl: string): string {
    const dir: string = ChapterCache.bookDir(bookUrl);
    if (dir.length === 0) {
      return '';
    }
    return FileUtils.getPath(dir, [CHAPTER_CACHE_META_FILE]);
  }

  // ────────────────────────── 读写 ──────────────────────────

  /** 某章是否已缓存（只看文件在不在，不读内容） */
  static async has(bookUrl: string, index: number): Promise<boolean> {
    const path: string = ChapterCache.chapterPath(bookUrl, index);
    if (path.length === 0) {
      return false;
    }
    return await FileUtils.exist(path);
  }

  /**
   * 读一章。未缓存 / 读失败 / 空正文都返回 null（调用方不需要区分，统统当未命中重新下载）。
   */
  static async read(bookUrl: string, index: number, expectedUrl: string = ''): Promise<ChapterCacheEntry | null> {
    const path: string = ChapterCache.chapterPath(bookUrl, index);
    if (path.length === 0) {
      return null;
    }
    if (!(await FileUtils.exist(path))) {
      return null;
    }
    const raw: string = await FileUtils.readText(path, 'utf-8');
    const entry: ChapterCacheEntry | null = ChapterCache.parseEntry(bookUrl, index, raw);
    if (entry === null) {
      return null;
    }
    // 换章/换源/插章位移后同一 index 可能是另一章：缓存头 url 与当前章不符即视为未命中。
    // 只有调用方传了 expectedUrl 且缓存头 url 非空时才校验（兼容旧格式无 url 头的缓存）。
    if (expectedUrl.length > 0 && entry.url.length > 0 && entry.url !== expectedUrl) {
      return null;
    }
    // 命中即刷新「最近阅读」，供 CacheManager 的 LRU 清理用（节流写盘）
    await ChapterCache.touchRead(bookUrl, false);
    return entry;
  }

  /** 只要正文；未命中返回空串 */
  static async readContent(bookUrl: string, index: number, expectedUrl: string = ''): Promise<string> {
    const entry: ChapterCacheEntry | null = await ChapterCache.read(bookUrl, index, expectedUrl);
    return entry === null ? '' : entry.content;
  }

  /** 用条目写缓存（entry.bookName 会记进 meta） */
  static async put(entry: ChapterCacheEntry): Promise<boolean> {
    return await ChapterCache.write(entry.bookUrl, entry.index, entry.title, entry.url,
      entry.content, entry.charset, entry.bookName);
  }

  /**
   * 写一章。空正文拒绝落盘（离线缓存里出现空文件 = 读者面前一片白，
   * 宁可算失败让下载器重试）。写入是原子的，成功后才更新 meta。
   */
  static async write(bookUrl: string, index: number, title: string, url: string,
    content: string, charset: string = 'utf-8', bookName: string = ''): Promise<boolean> {
    if (bookUrl === null || bookUrl === undefined || bookUrl.length === 0) {
      return false;
    }
    if (content === null || content === undefined || content.length === 0) {
      return false;
    }
    const path: string = ChapterCache.chapterPath(bookUrl, index);
    if (path.length === 0) {
      return false;
    }
    const savedAt: number = Date.now();
    const text: string = ChapterCache.formatEntry(bookUrl, index, title, url, content,
      charset, savedAt);
    const ok: boolean = await FileUtils.writeTextAtomic(path, text, 'utf-8');
    if (!ok) {
      return false;
    }
    await ChapterCache.markWritten(bookUrl, bookName, savedAt);
    return true;
  }

  /** 删一章。返回是否真的删掉了存在的东西 */
  static async removeChapter(bookUrl: string, index: number): Promise<boolean> {
    const path: string = ChapterCache.chapterPath(bookUrl, index);
    if (path.length === 0) {
      return false;
    }
    return await FileUtils.deletePath(path, true);
  }

  /** 已缓存章节序号（升序、去重） */
  static async listCachedIndices(bookUrl: string): Promise<number[]> {
    const dir: string = ChapterCache.bookDir(bookUrl);
    const out: number[] = [];
    if (dir.length === 0) {
      return out;
    }
    const files: string[] = await FileUtils.listFiles(dir, [CHAPTER_CACHE_FILE_SUFFIX.substring(1)],
      BY_NAME_ASC);
    const seen: Set<number> = new Set<number>();
    for (let i = 0; i < files.length; i++) {
      const name: string = FileUtils.getName(files[i]);
      if (!CHAPTER_FILE_REGEX.test(name)) {
        continue;
      }
      const idx: number = ChapterCache.parseFileName(name);
      if (idx < -2147483648 || idx > 2147483647) {
        continue;
      }
      if (!seen.has(idx)) {
        seen.add(idx);
        out.push(idx);
      }
    }
    out.sort((a: number, b: number) => a - b);
    return out;
  }

  /** 已缓存章节数 */
  static async chapterCount(bookUrl: string): Promise<number> {
    const indices: number[] = await ChapterCache.listCachedIndices(bookUrl);
    return indices.length;
  }

  /** 单本书缓存占用字节数 */
  static async bookSize(bookUrl: string): Promise<number> {
    const entry: BookCacheEntry = await ChapterCache.measureBook(bookUrl);
    return entry.bytes;
  }

  // ────────────────────────── 清理 ──────────────────────────

  /** 清掉单本缓存目录（含 meta），返回是否删除成功；不存在也算成功（幂等） */
  static async removeBook(bookUrl: string): Promise<boolean> {
    const dir: string = ChapterCache.bookDir(bookUrl);
    if (dir.length === 0) {
      return false;
    }
    ChapterCache.metaCache.delete(bookUrl);
    if (!(await FileUtils.exist(dir))) {
      return true;
    }
    return await FileUtils.deletePath(dir, true);
  }

  /**
   * 把一个 bookUrl 的缓存目录整体搬到另一个 bookUrl 下（换源 / 换地址时用）。
   *
   * 对应上游 `BookHelp.updateCacheFolder(oldBook, newBook)`。不做这一步的后果：
   * 换源后缓存目录仍挂在旧 bookUrl 上 —— 用户已下载的章节在新书下全部「消失」，
   * 旧目录还留成孤儿（缓存管理页看不到、LRU 也清不掉）。
   *
   * 三种情况返回 false（都算「没搬」而不是失败，调用方不需要报错）：
   *   · 缓存未就绪 / 任一 bookUrl 为空 / 新旧相同；
   *   · 旧目录不存在（本来就没缓存过）；
   *   · 新目录已存在（新书自己已有缓存，不能覆盖）。
   *
   * @param newBookName 新书名（给了就顺手更新 meta，缓存页展示用）
   * @returns 是否真的搬了
   */
  static async migrateBook(oldBookUrl: string, newBookUrl: string,
    newBookName: string = ''): Promise<boolean> {
    if (oldBookUrl === null || oldBookUrl === undefined || oldBookUrl.length === 0) {
      return false;
    }
    if (newBookUrl === null || newBookUrl === undefined || newBookUrl.length === 0
      || oldBookUrl === newBookUrl) {
      return false;
    }
    const from: string = ChapterCache.bookDir(oldBookUrl);
    const to: string = ChapterCache.bookDir(newBookUrl);
    if (from.length === 0 || to.length === 0) {
      return false;
    }
    if (!(await FileUtils.exist(from))) {
      return false;
    }
    if (await FileUtils.exist(to)) {
      return false;
    }
    const moved: boolean = await FileUtils.rename(from, to);
    if (!moved) {
      return false;
    }
    ChapterCache.metaCache.delete(oldBookUrl);
    const meta: BookCacheMeta = await ChapterCache.readBookMeta(newBookUrl);
    meta.bookUrl = newBookUrl;
    if (newBookName.length > 0) {
      meta.bookName = newBookName;
    }
    await ChapterCache.writeBookMeta(meta);
    return true;
  }

  /** 清空全部缓存，返回被删掉的书籍目录数 */
  static async clearAll(): Promise<number> {
    ChapterCache.metaCache.clear();
    const root: string = ChapterCache.rootDir();
    if (root.length === 0) {
      return 0;
    }
    const dirs: string[] = await FileUtils.listDirs(root, null, BY_NAME_ASC);
    let removed: number = 0;
    for (let i = 0; i < dirs.length; i++) {
      const ok: boolean = await FileUtils.deletePath(dirs[i], true);
      if (ok) {
        removed++;
      }
    }
    // 顺手清掉根目录下的散落文件（历史版本/手工调试留下的）
    const looseFiles: string[] = await FileUtils.listFiles(root, null, BY_NAME_ASC);
    for (let i = 0; i < looseFiles.length; i++) {
      await FileUtils.deletePath(looseFiles[i], true);
    }
    return removed;
  }

  // ────────────────────────── 统计 ──────────────────────────

  /** 全局统计：总大小 / 书数 / 章数 */
  static async stats(): Promise<ChapterCacheStats> {
    const books: BookCacheEntry[] = await ChapterCache.bookEntries();
    const out: ChapterCacheStats = new ChapterCacheStats();
    for (let i = 0; i < books.length; i++) {
      out.totalBytes += books[i].bytes;
      out.chapterCount += books[i].chapterCount;
    }
    out.bookCount = books.length;
    return out;
  }

  /** 所有已缓存的书（未排序；CacheManager 负责按 LRU 排） */
  static async bookEntries(): Promise<BookCacheEntry[]> {
    const out: BookCacheEntry[] = [];
    const root: string = ChapterCache.rootDir();
    if (root.length === 0) {
      return out;
    }
    const dirs: string[] = await FileUtils.listDirs(root, null, BY_NAME_ASC);
    for (let i = 0; i < dirs.length; i++) {
      out.push(await ChapterCache.measureDirEntry(dirs[i]));
    }
    return out;
  }

  /** 单本书的用量（章数 / 字节 / 时间）；bookUrl 对应的目录不存在时返回空统计 */
  static async measureBook(bookUrl: string): Promise<BookCacheEntry> {
    const dir: string = ChapterCache.bookDir(bookUrl);
    if (dir.length === 0 || !(await FileUtils.exist(dir))) {
      const empty: BookCacheEntry = new BookCacheEntry();
      empty.bookUrl = bookUrl;
      empty.dirName = ChapterCache.bookDirName(bookUrl);
      return empty;
    }
    return await ChapterCache.measureDirEntry(dir);
  }

  // ────────────────────────── meta ──────────────────────────

  /** 读 meta（进程内带缓存）。目录不存在或文件损坏时返回只填了 bookUrl 的空 meta */
  static async readBookMeta(bookUrl: string): Promise<BookCacheMeta> {
    const cached: BookCacheMeta | undefined = ChapterCache.metaCache.get(bookUrl);
    if (cached !== undefined) {
      return ChapterCache.copyMeta(cached);
    }
    const path: string = ChapterCache.metaPath(bookUrl);
    let meta: BookCacheMeta;
    if (path.length === 0 || !(await FileUtils.exist(path))) {
      meta = new BookCacheMeta();
      meta.bookUrl = bookUrl;
      return meta;
    }
    const raw: string = await FileUtils.readText(path, 'utf-8');
    meta = ChapterCache.parseMeta(raw, bookUrl);
    ChapterCache.metaCache.set(bookUrl, meta);
    return ChapterCache.copyMeta(meta);
  }

  /** 写 meta（原子写 + 更新进程内缓存） */
  static async writeBookMeta(meta: BookCacheMeta): Promise<boolean> {
    if (meta === null || meta === undefined || meta.bookUrl.length === 0) {
      return false;
    }
    const path: string = ChapterCache.metaPath(meta.bookUrl);
    if (path.length === 0) {
      return false;
    }
    const text: string = ChapterCache.formatMeta(meta);
    const ok: boolean = await FileUtils.writeTextAtomic(path, text, 'utf-8');
    if (ok) {
      ChapterCache.metaCache.set(meta.bookUrl, ChapterCache.copyMeta(meta));
    }
    return ok;
  }

  /** 记书名（书籍元数据仍归 Repository 管，这里只是缓存页展示用的副本） */
  static async setBookName(bookUrl: string, bookName: string): Promise<void> {
    if (bookUrl.length === 0) {
      return;
    }
    const dir: string = ChapterCache.bookDir(bookUrl);
    if (dir.length === 0 || !(await FileUtils.exist(dir))) {
      return;
    }
    const meta: BookCacheMeta = await ChapterCache.readBookMeta(bookUrl);
    if (meta.bookName === bookName) {
      return;
    }
    meta.bookName = bookName;
    await ChapterCache.writeBookMeta(meta);
  }

  /**
   * 标记「这本书的缓存刚被读过」，供 CacheManager 做 LRU。
   * 目录不存在时直接跳过（读缓存没命中还去建 meta 文件是多余 IO）。
   * @param force true 时无视节流间隔立刻写盘
   */
  static async touchRead(bookUrl: string, force: boolean = false): Promise<void> {
    if (bookUrl === null || bookUrl === undefined || bookUrl.length === 0) {
      return;
    }
    const dir: string = ChapterCache.bookDir(bookUrl);
    if (dir.length === 0 || !(await FileUtils.exist(dir))) {
      return;
    }
    const meta: BookCacheMeta = await ChapterCache.readBookMeta(bookUrl);
    const now: number = Date.now();
    if (!force && meta.lastReadAt > 0 && now - meta.lastReadAt < CHAPTER_CACHE_TOUCH_INTERVAL_MS) {
      return;
    }
    meta.lastReadAt = now;
    if (meta.bookUrl.length === 0) {
      meta.bookUrl = bookUrl;
    }
    await ChapterCache.writeBookMeta(meta);
  }

  // ────────────────────────── 序列化（内部） ──────────────────────────

  /** 组装章节文件内容：头部 + 分隔行 + 正文 */
  private static formatEntry(bookUrl: string, index: number, title: string, url: string,
    content: string, charset: string, savedAt: number): string {
    let text: string = CHAPTER_CACHE_FILE_MAGIC + '\n';
    text += 'index=' + Math.trunc(index).toString() + '\n';
    text += 'title=' + escapeHeaderValue(title) + '\n';
    text += 'url=' + escapeHeaderValue(url) + '\n';
    text += 'savedAt=' + savedAt.toString() + '\n';
    text += 'charset=' + escapeHeaderValue(charset.length > 0 ? charset : 'utf-8') + '\n';
    text += 'bookUrl=' + escapeHeaderValue(bookUrl) + '\n';
    text += CHAPTER_CACHE_CONTENT_MARK + '\n';
    text += content;
    return text;
  }

  /** 解析章节文件；空文件返回 null，无头部的旧纯文本整体当正文 */
  private static parseEntry(bookUrl: string, index: number, raw: string): ChapterCacheEntry | null {
    if (raw === null || raw === undefined || raw.length === 0) {
      return null;
    }
    const entry: ChapterCacheEntry = new ChapterCacheEntry();
    entry.bookUrl = bookUrl;
    entry.index = index;
    entry.charset = 'utf-8';

    if (!raw.startsWith(CHAPTER_CACHE_FILE_MAGIC)) {
      entry.content = raw;
      return entry;
    }

    const marker: string = '\n' + CHAPTER_CACHE_CONTENT_MARK;
    const markerAt: number = raw.indexOf(marker);
    if (markerAt < 0) {
      // 头部残缺（写一半被杀）：整份当正文，总比让读者看到一片白强
      entry.content = raw;
      return entry;
    }
    const headerText: string = raw.substring(0, markerAt);
    let contentAt: number = markerAt + marker.length;
    if (raw.charAt(contentAt) === '\n') {
      contentAt++;
    }
    entry.content = raw.substring(contentAt);

    const lines: string[] = headerText.split('\n');
    for (let i = 1; i < lines.length; i++) {
      const line: string = lines[i];
      const eq: number = line.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const key: string = line.substring(0, eq);
      const value: string = line.substring(eq + 1);
      if (key === 'title') {
        entry.title = unescapeHeaderValue(value);
      } else if (key === 'url') {
        entry.url = unescapeHeaderValue(value);
      } else if (key === 'charset') {
        const cs: string = unescapeHeaderValue(value);
        entry.charset = cs.length > 0 ? cs : 'utf-8';
      } else if (key === 'savedAt') {
        entry.savedAt = Number.parseInt(value, 10) || 0;
      } else if (key === 'index') {
        const fileIndex: number = Number.parseInt(value, 10);
        if (!Number.isNaN(fileIndex)) {
          entry.index = fileIndex;
        }
      }
    }
    if (entry.content.length === 0) {
      return null;
    }
    return entry;
  }

  /** meta → 文本 */
  private static formatMeta(meta: BookCacheMeta): string {
    let text: string = CHAPTER_CACHE_META_MAGIC + '\n';
    text += 'bookUrl=' + escapeHeaderValue(meta.bookUrl) + '\n';
    text += 'bookName=' + escapeHeaderValue(meta.bookName) + '\n';
    text += 'createdAt=' + Math.trunc(meta.createdAt).toString() + '\n';
    text += 'lastWriteAt=' + Math.trunc(meta.lastWriteAt).toString() + '\n';
    text += 'lastReadAt=' + Math.trunc(meta.lastReadAt).toString() + '\n';
    return text;
  }

  /** 文本 → meta（任何解析不出的行都跳过，坏文件退化成空 meta） */
  private static parseMeta(raw: string, bookUrl: string): BookCacheMeta {
    const meta: BookCacheMeta = new BookCacheMeta();
    meta.bookUrl = bookUrl;
    if (raw === null || raw === undefined || raw.length === 0) {
      return meta;
    }
    const lines: string[] = raw.split('\n');
    const start: number = raw.startsWith(CHAPTER_CACHE_META_MAGIC) ? 1 : 0;
    for (let i = start; i < lines.length; i++) {
      const line: string = lines[i];
      const eq: number = line.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const key: string = line.substring(0, eq);
      const value: string = line.substring(eq + 1);
      if (key === 'bookUrl') {
        const v: string = unescapeHeaderValue(value);
        if (v.length > 0) {
          meta.bookUrl = v;
        }
      } else if (key === 'bookName') {
        meta.bookName = unescapeHeaderValue(value);
      } else if (key === 'createdAt') {
        meta.createdAt = Number.parseInt(value, 10) || 0;
      } else if (key === 'lastWriteAt') {
        meta.lastWriteAt = Number.parseInt(value, 10) || 0;
      } else if (key === 'lastReadAt') {
        meta.lastReadAt = Number.parseInt(value, 10) || 0;
      }
    }
    return meta;
  }

  /** 文件名 → 章节序号 */
  private static parseFileName(name: string): number {
    const dot: number = name.indexOf('.');
    const body: string = dot > 0 ? name.substring(0, dot) : name;
    if (body.length > 1 && body.charAt(0) === 'n') {
      return (Number.parseInt(body.substring(1), 10) || 0) * -1;
    }
    return Number.parseInt(body, 10) || 0;
  }

  private static copyMeta(meta: BookCacheMeta): BookCacheMeta {
    const out: BookCacheMeta = new BookCacheMeta();
    out.bookUrl = meta.bookUrl;
    out.bookName = meta.bookName;
    out.createdAt = meta.createdAt;
    out.lastWriteAt = meta.lastWriteAt;
    out.lastReadAt = meta.lastReadAt;
    return out;
  }

  // ────────────────────────── 目录测量（内部） ──────────────────────────

  /** 递归测量一个目录（缓存只两层，递归是为了容忍历史版本留下的嵌套目录） */
  private static async measureDir(dir: string, out: DirMeasure): Promise<void> {
    const files: string[] = await FileUtils.listFiles(dir, null, BY_NAME_ASC);
    for (let i = 0; i < files.length; i++) {
      const file: string = files[i];
      out.bytes += await FileUtils.getLength(file);
      out.fileCount++;
      const mtime: number = await ChapterCache.modifiedMs(file);
      if (mtime > out.newestMtime) {
        out.newestMtime = mtime;
      }
      if (CHAPTER_FILE_REGEX.test(FileUtils.getName(file))) {
        out.chapterCount++;
      }
    }
    const subDirs: string[] = await FileUtils.listDirs(dir, null, BY_NAME_ASC);
    for (let i = 0; i < subDirs.length; i++) {
      await ChapterCache.measureDir(subDirs[i], out);
    }
  }

  /** 把一个目录测成 BookCacheEntry（meta 里的 bookUrl/bookName 优先，缺失时退回目录名） */
  private static async measureDirEntry(dir: string): Promise<BookCacheEntry> {
    const dirName: string = FileUtils.getName(dir);
    const measure: DirMeasure = new DirMeasure();
    await ChapterCache.measureDir(dir, measure);

    const meta: BookCacheMeta = new BookCacheMeta();
    const metaFile: string = FileUtils.getPath(dir, [CHAPTER_CACHE_META_FILE]);
    if (await FileUtils.exist(metaFile)) {
      const raw: string = await FileUtils.readText(metaFile, 'utf-8');
      const parsed: BookCacheMeta = ChapterCache.parseMeta(raw, '');
      meta.bookUrl = parsed.bookUrl;
      meta.bookName = parsed.bookName;
      meta.createdAt = parsed.createdAt;
      meta.lastWriteAt = parsed.lastWriteAt;
      meta.lastReadAt = parsed.lastReadAt;
    }

    const entry: BookCacheEntry = new BookCacheEntry();
    entry.dirName = dirName;
    entry.bookUrl = meta.bookUrl;
    entry.bookName = meta.bookName;
    entry.chapterCount = measure.chapterCount;
    entry.bytes = measure.bytes;
    // meta 记录的时间更权威（最后一次写入的语义时间）；meta 缺失时用目录内最新 mtime 兜底，
    // 避免「文件还在、meta 被删」的缓存永远排在最该清理的位置
    entry.lastWriteAt = meta.lastWriteAt > 0 ? meta.lastWriteAt : measure.newestMtime;
    entry.lastReadAt = meta.lastReadAt;
    return entry;
  }

  /** 文件 mtime（ms）；鸿蒙 Stat.mtime 单位是秒，统一 ×1000 */
  private static async modifiedMs(path: string): Promise<number> {
    try {
      const st: fs.Stat = await fs.stat(path);
      return st.mtime * 1000;
    } catch (e) {
      return 0;
    }
  }

  /** 写成功后更新 meta（首次写填 createdAt） */
  private static async markWritten(bookUrl: string, bookName: string, savedAt: number): Promise<void> {
    const meta: BookCacheMeta = await ChapterCache.readBookMeta(bookUrl);
    meta.bookUrl = bookUrl;
    if (bookName.length > 0) {
      meta.bookName = bookName;
    }
    if (meta.createdAt <= 0) {
      meta.createdAt = savedAt;
    }
    if (savedAt > meta.lastWriteAt) {
      meta.lastWriteAt = savedAt;
    }
    await ChapterCache.writeBookMeta(meta);
  }
}
