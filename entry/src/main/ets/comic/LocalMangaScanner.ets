/**
 * 本地漫画目录扫描：递归找图 → **自然排序** → 子目录各成一章
 *
 * 迁移自 legado: app/src/main/java/io/legado/app/model/localBook/LocalMangaFiles.kt（14187 B）
 *   · chapters() / visitDirectory() / visitFiles() / visitResolvedDirectory() → scanDirectory() + walk()
 *   · groupLocalMangaPages() / localMangaChapterTitle()                        → groupPagesIntoChapters()
 *   · pickMangaCoverEntry() / isMangaCoverName()                              → pickCoverPath()
 *   · isLocalMangaImage()                                                     → isMangaImagePath()
 *   · utils/AlphanumComparator.kt（自然排序）                                  → naturalCompare()
 *
 * 与 Kotlin 侧的差异：
 *   · legado 走 SAF（content:// + DocumentsContract）与 java.io.File 双路径。鸿蒙侧没有
 *     DocumentFile，`content://` 授权由 UI 层换成沙箱路径后再进来，故这里统一走
 *     FileUtils.listFiles / listDirs（它们是 @ohos.file.fs 的 Promise 封装，CONVENTIONS §4）。
 *   · legado 的 CBZ/ZIP（isLocalMangaArchive）与 archiveImageEntries 属于归档解压层，
 *     不在本文件：本文件只扫**目录**。归档扫描接的是同一个 groupPagesIntoChapters()。
 *   · legado 用 Files.isSymbolicLink 跳过符号链接目录。鸿蒙 fs.stat 跟随链接且没有稳定的
 *     lstat 语义，改用 maxDepth（默认 8）兜底：环形链接最多走 8 层就停，不会把栈打爆。
 *   · 排序不是字典序：`page2` 必须排在 `page10` 前面。AlphanumComparator 逐字符块比较，
 *     数字块按「长度优先、再逐位」比较，非数字块按 UTF-16 码元比较。逐行照搬，未改语义。
 *   · 章节标题 = 页相对路径的父目录；根目录下的图（无父目录）用书名/根目录名兜底，
 *     与 legado localMangaChapterTitle 一致。
 *
 * 纯函数部分（naturalCompare / groupPagesIntoChapters / pickCoverPath）不碰 IO，
 * 可直接在 Node 里跑断言；只有 scanDirectory / walk 需要 FileUtils。
 */
import { FileUtils, BY_NAME_ASC } from '../utils/FileUtils';
import { MANGA_IMAGE_EXTENSIONS } from './MangaPageParser';

/** 递归深度上限（防环形符号链接；正常漫画目录 3~4 层足够） */
export const DEFAULT_MAX_SCAN_DEPTH: number = 8;

/** 是否数字字符（'0'..'9'，与 Kotlin `ch in '0'..'9'` 等价，不含全角数字） */
function isDigitCharCode(code: number): boolean {
  return code >= 48 && code <= 57;
}

/**
 * 取一个比较块：首字符是数字 → 连续数字；否则 → 连续非数字。
 * 对应 AlphanumComparator.getChunk。
 */
function chunkOf(text: string, marker: number): string {
  const length: number = text.length;
  if (marker >= length) {
    return '';
  }
  let current: number = marker;
  const first: number = text.charCodeAt(current);
  current++;
  if (isDigitCharCode(first)) {
    while (current < length && isDigitCharCode(text.charCodeAt(current))) {
      current++;
    }
  } else {
    while (current < length && !isDigitCharCode(text.charCodeAt(current))) {
      current++;
    }
  }
  return text.substring(marker, current);
}

/**
 * 自然排序（AlphanumComparator 的逐行移植）：
 *   'page2' < 'page10'、'2.jpg' < '10.jpg'、'vol1/ch2' < 'vol1/ch10'
 * 数字块按「块长度 → 逐位码元」比较（因此 '007' > '7'，与上游一致）；非数字块按码元比较。
 * 全部相等时用字符串长度收尾（与 Kotlin `s1Length - s2Length` 一致）。
 */
export function naturalCompare(a: string, b: string): number {
  const s1: string = a === null || a === undefined ? '' : a;
  const s2: string = b === null || b === undefined ? '' : b;
  const s1Length: number = s1.length;
  const s2Length: number = s2.length;
  let thisMarker: number = 0;
  let thatMarker: number = 0;

  while (thisMarker < s1Length && thatMarker < s2Length) {
    const thisChunk: string = chunkOf(s1, thisMarker);
    thisMarker += thisChunk.length;
    const thatChunk: string = chunkOf(s2, thatMarker);
    thatMarker += thatChunk.length;

    let result: number = 0;
    const thisDigit: boolean = thisChunk.length > 0 && isDigitCharCode(thisChunk.charCodeAt(0));
    const thatDigit: boolean = thatChunk.length > 0 && isDigitCharCode(thatChunk.charCodeAt(0));
    if (thisDigit && thatDigit) {
      // 数字块：先比长度（"10" 比 "9" 长 → 更大），长度相同再逐位比
      result = thisChunk.length - thatChunk.length;
      if (result === 0) {
        for (let i = 0; i < thisChunk.length; i++) {
          result = thisChunk.charCodeAt(i) - thatChunk.charCodeAt(i);
          if (result !== 0) {
            return result;
          }
        }
      }
    } else if (thisChunk === thatChunk) {
      result = 0;
    } else {
      result = thisChunk < thatChunk ? -1 : 1;
    }

    if (result !== 0) {
      return result;
    }
  }
  return s1Length - s2Length;
}

/** 自然排序比较器（Array.sort 用） */
export function naturalSort(paths: string[]): string[] {
  const sorted: string[] = paths.slice(0);
  sorted.sort((x: string, y: string): number => naturalCompare(x, y));
  return sorted;
}

/** 本地漫画里的一页 */
export class LocalMangaPage {
  /** 绝对路径（rootPath 为空时等于 relativePath） */
  path: string = '';

  /** 相对 rootPath 的路径，分隔符固定 '/'，即章节内排序与去重的键 */
  relativePath: string = '';

  /** 文件名（含扩展名） */
  name: string = '';

  constructor(path: string, relativePath: string, name: string) {
    this.path = path;
    this.relativePath = relativePath;
    this.name = name;
  }
}

/** 本地漫画的一章（= 一个子目录；根目录下的散图也算一章） */
export class LocalMangaChapter {
  /** 章序号，0 起，按自然序 */
  index: number = 0;

  /** 章标题（相对目录路径；根目录散图用书名） */
  title: string = '';

  /** 章对应的相对目录（根目录散图为空串） */
  relativePath: string = '';

  /** 章内各页，已按自然序排好 */
  pages: LocalMangaPage[] = [];

  constructor(index: number, title: string, relativePath: string) {
    this.index = index;
    this.title = title;
    this.relativePath = relativePath;
  }

  /** 页数 */
  pageCount(): number {
    return this.pages.length;
  }
}

/** 扫描选项 */
export interface MangaScanOptions {
  /** 最大递归深度（默认 DEFAULT_MAX_SCAN_DEPTH） */
  maxDepth: number;
  /** 是否收录以 '.' 开头的隐藏文件/目录（默认 false） */
  includeHidden: boolean;
}

/** 扫描结果 */
export class LocalMangaScanResult {
  /** 扫描的根目录 */
  rootPath: string = '';

  /** 书名（根目录散图的章节标题兜底值） */
  bookName: string = '';

  /** 章列表，按自然序 */
  chapters: LocalMangaChapter[] = [];

  /** 失败原因（成功为空串）：目录不可读 / 目录里没有图片 */
  error: string = '';

  // ────────────────────────── 便捷查询 ──────────────────────────

  /** 总页数 */
  pageCount(): number {
    let total: number = 0;
    for (let i = 0; i < this.chapters.length; i++) {
      total += this.chapters[i].pages.length;
    }
    return total;
  }

  /** 是否什么都没扫到 */
  isEmpty(): boolean {
    return this.pageCount() === 0;
  }

  /** 取某一章的页绝对路径列表（越界返回空数组） */
  pagesOf(chapterIndex: number): string[] {
    const out: string[] = [];
    if (chapterIndex < 0 || chapterIndex >= this.chapters.length) {
      return out;
    }
    const chapter: LocalMangaChapter = this.chapters[chapterIndex];
    for (let i = 0; i < chapter.pages.length; i++) {
      out.push(chapter.pages[i].path);
    }
    return out;
  }

  /** 章标题列表（目录 UI 用） */
  chapterTitles(): string[] {
    const out: string[] = [];
    for (let i = 0; i < this.chapters.length; i++) {
      out.push(this.chapters[i].title);
    }
    return out;
  }
}

/**
 * 本地漫画目录扫描器。全部静态方法：无状态，随时可重入。
 */
export class LocalMangaScanner {
  /** 默认扫描选项 */
  static defaultOptions(): MangaScanOptions {
    const options: MangaScanOptions = {
      maxDepth: DEFAULT_MAX_SCAN_DEPTH,
      includeHidden: false
    };
    return options;
  }

  // ────────────────────────── 路径判定 ──────────────────────────

  /** 后缀（小写、无点）；无后缀返回空串 */
  static extensionOf(pathOrName: string): string {
    const s: string = pathOrName === null || pathOrName === undefined ? '' : pathOrName;
    const slash: number = s.lastIndexOf('/');
    const name: string = slash >= 0 ? s.substring(slash + 1) : s;
    const dot: number = name.lastIndexOf('.');
    if (dot < 0 || dot === name.length - 1) {
      return '';
    }
    return name.substring(dot + 1).toLowerCase();
  }

  /** 是否漫画图片（后缀在 MANGA_IMAGE_EXTENSIONS 里） */
  static isMangaImagePath(path: string): boolean {
    const ext: string = LocalMangaScanner.extensionOf(path);
    if (ext.length === 0) {
      return false;
    }
    for (let i = 0; i < MANGA_IMAGE_EXTENSIONS.length; i++) {
      if (MANGA_IMAGE_EXTENSIONS[i] === ext) {
        return true;
      }
    }
    return false;
  }

  /** 统一分隔符为 '/'（Windows 上的反斜杠会把整本书并成一章） */
  static normalizeRelativePath(path: string): string {
    const s: string = path === null || path === undefined ? '' : path.replace(/\\/g, '/');
    let start: number = 0;
    while (start < s.length && s.charAt(start) === '/') {
      start++;
    }
    return s.substring(start);
  }

  /** 文件名（最后一段） */
  static nameOf(path: string): string {
    const s: string = path === null || path === undefined ? '' : path;
    const slash: number = s.lastIndexOf('/');
    return slash >= 0 ? s.substring(slash + 1) : s;
  }

  /** 章节标题：父目录相对路径；根目录散图用 bookName 兜底 */
  static chapterTitleOf(bookName: string, relativePath: string): string {
    const rel: string = LocalMangaScanner.normalizeRelativePath(relativePath);
    const slash: number = rel.lastIndexOf('/');
    const dir: string = slash >= 0 ? rel.substring(0, slash) : '';
    return dir.length > 0 ? dir : bookName;
  }

  // ────────────────────────── 纯函数分组（可在 Node 里直接断言） ──────────────────────────

  /**
   * 把一批相对路径分组成章。
   *
   * 规则（与 legado groupLocalMangaPages 同口径）：
   *   1. 只保留图片后缀的项
   *   2. 按自然序排全量路径（不是字典序，也不是「先按目录再按文件」的两级排序）
   *   3. 章标题 = 父目录相对路径（根目录散图 → bookName）
   *   4. 章顺序 = 该章第一页在自然序里的位置（因此 ch2 一定在 ch10 前）
   *   5. 章内页序 = 上述自然序（页序绝不重排）
   *
   * @param rootPath 根目录绝对路径；传空串则 LocalMangaPage.path 等于相对路径（纯测试用）
   * @param bookName 书名（根目录散图的章标题）
   * @param relativePaths 相对 rootPath 的路径（可乱序，可含非图片项）
   */
  static groupPagesIntoChapters(rootPath: string, bookName: string,
    relativePaths: string[]): LocalMangaChapter[] {
    const images: string[] = [];
    for (let i = 0; i < relativePaths.length; i++) {
      const rel: string = LocalMangaScanner.normalizeRelativePath(relativePaths[i]);
      if (rel.length === 0) {
        continue;
      }
      if (!LocalMangaScanner.isMangaImagePath(rel)) {
        continue;
      }
      images.push(rel);
    }
    if (images.length === 0) {
      return [];
    }
    const sorted: string[] = naturalSort(images);
    const chapters: LocalMangaChapter[] = [];
    const indexByTitle: Map<string, number> = new Map<string, number>();
    for (let i = 0; i < sorted.length; i++) {
      const rel: string = sorted[i];
      const title: string = LocalMangaScanner.chapterTitleOf(bookName, rel);
      let chapterIndex: number = indexByTitle.has(title) ? indexByTitle.get(title) as number : -1;
      if (chapterIndex < 0) {
        const slash: number = rel.lastIndexOf('/');
        const dir: string = slash >= 0 ? rel.substring(0, slash) : '';
        const created: LocalMangaChapter = new LocalMangaChapter(chapters.length, title, dir);
        chapters.push(created);
        chapterIndex = created.index;
        indexByTitle.set(title, chapterIndex);
      }
      const full: string = rootPath !== null && rootPath !== undefined && rootPath.length > 0
        ? FileUtils.getPath(rootPath, [rel])
        : rel;
      chapters[chapterIndex].pages.push(
        new LocalMangaPage(full, rel, LocalMangaScanner.nameOf(rel)));
    }
    return chapters;
  }

  /**
   * 选封面：文件名是 `cover.<图片后缀>` 的优先（层数最浅、再自然序），
   * 否则退到自然序第一页——与章节排序同一口径，保证封面就是阅读器第一页。
   * 返回相对路径；空列表返回空串。
   */
  static pickCoverPathFrom(relativePaths: string[]): string {
    const images: string[] = [];
    for (let i = 0; i < relativePaths.length; i++) {
      const rel: string = LocalMangaScanner.normalizeRelativePath(relativePaths[i]);
      if (rel.length > 0 && LocalMangaScanner.isMangaImagePath(rel)) {
        images.push(rel);
      }
    }
    if (images.length === 0) {
      return '';
    }
    const sorted: string[] = naturalSort(images);
    let best: string = '';
    let bestDepth: number = Number.MAX_VALUE;
    for (let i = 0; i < sorted.length; i++) {
      if (!LocalMangaScanner.isCoverName(sorted[i])) {
        continue;
      }
      const depth: number = LocalMangaScanner.depthOf(sorted[i]);
      if (depth < bestDepth) {
        best = sorted[i];
        bestDepth = depth;
      }
    }
    return best.length > 0 ? best : sorted[0];
  }

  /** 从章列表里选封面（等价对所有页的相对路径调 pickCoverPathFrom） */
  static pickCoverPath(chapters: LocalMangaChapter[]): string {
    const relatives: string[] = [];
    for (let i = 0; i < chapters.length; i++) {
      for (let k = 0; k < chapters[i].pages.length; k++) {
        relatives.push(chapters[i].pages[k].relativePath);
      }
    }
    return LocalMangaScanner.pickCoverPathFrom(relatives);
  }

  /** 文件名（去后缀）是否叫 cover */
  static isCoverName(relativePath: string): boolean {
    const name: string = LocalMangaScanner.nameOf(LocalMangaScanner.normalizeRelativePath(relativePath));
    const dot: number = name.lastIndexOf('.');
    if (dot <= 0) {
      return false;
    }
    const base: string = name.substring(0, dot).toLowerCase();
    return base === 'cover' && LocalMangaScanner.isMangaImagePath(name);
  }

  /** 路径层数（'/' 个数） */
  static depthOf(relativePath: string): number {
    const rel: string = LocalMangaScanner.normalizeRelativePath(relativePath);
    let depth: number = 0;
    for (let i = 0; i < rel.length; i++) {
      if (rel.charAt(i) === '/') {
        depth++;
      }
    }
    return depth;
  }

  // ────────────────────────── 目录扫描（需要 FileUtils） ──────────────────────────

  /**
   * 递归扫描漫画目录。
   *
   * 不抛异常：目录不存在/不可读/没有图片都通过 result.error 返回，调用方据此提示。
   * 单层目录读失败（权限/IO）也只丢这一层，不影响其他层——漫画目录里混进一个
   * 无权限子目录不该让整本打不开。
   */
  static async scanDirectory(rootPath: string, bookName: string,
    options?: MangaScanOptions): Promise<LocalMangaScanResult> {
    const opts: MangaScanOptions = options === undefined
      ? LocalMangaScanner.defaultOptions() : options;
    const result: LocalMangaScanResult = new LocalMangaScanResult();
    result.rootPath = rootPath === null || rootPath === undefined ? '' : rootPath;
    result.bookName = bookName === null || bookName === undefined ? '' : bookName;

    if (result.rootPath.length === 0) {
      result.error = '漫画目录为空';
      return result;
    }
    const isDir: boolean = await FileUtils.isDirectory(result.rootPath);
    if (!isDir) {
      result.error = '漫画目录不存在或不可读: ' + result.rootPath;
      return result;
    }
    if (result.bookName.length === 0) {
      // 书名缺省时用根目录名（legado 也是用 book.name，这里退一层）
      result.bookName = LocalMangaScanner.nameOf(result.rootPath);
    }
    const relatives: string[] = [];
    await LocalMangaScanner.walk(result.rootPath, '', 0, opts, relatives);
    result.chapters = LocalMangaScanner.groupPagesIntoChapters(
      result.rootPath, result.bookName, relatives);
    if (result.chapters.length === 0) {
      result.error = '漫画目录里没有图片: ' + result.rootPath;
    }
    return result;
  }

  /** 递归收集图片的相对路径（子目录作为章，此处不分组，交给 groupPagesIntoChapters） */
  private static async walk(rootPath: string, relativeDir: string, depth: number,
    options: MangaScanOptions, out: string[]): Promise<void> {
    if (depth > options.maxDepth) {
      return;
    }
    const dirPath: string = relativeDir.length === 0
      ? rootPath
      : FileUtils.getPath(rootPath, [relativeDir]);
    const files: string[] = await FileUtils.listFiles(dirPath, MANGA_IMAGE_EXTENSIONS, BY_NAME_ASC);
    for (let i = 0; i < files.length; i++) {
      const name: string = FileUtils.getName(files[i]);
      if (name.length === 0) {
        continue;
      }
      if (!options.includeHidden && name.charAt(0) === '.') {
        continue;
      }
      out.push(relativeDir.length === 0 ? name : relativeDir + '/' + name);
    }
    const dirs: string[] = await FileUtils.listDirs(dirPath, null, BY_NAME_ASC);
    for (let i = 0; i < dirs.length; i++) {
      const name: string = FileUtils.getName(dirs[i]);
      if (name.length === 0) {
        continue;
      }
      if (!options.includeHidden && name.charAt(0) === '.') {
        continue;
      }
      const childRel: string = relativeDir.length === 0 ? name : relativeDir + '/' + name;
      await LocalMangaScanner.walk(rootPath, childRel, depth + 1, options, out);
    }
  }
}
