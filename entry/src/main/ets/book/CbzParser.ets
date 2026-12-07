/**
 * CBZ 解析器 —— ZIP 打包的漫画（Comic Book ZIP）。
 *
 * 迁移自 legado 上游的「本地漫画」语义（`Book.isLocalImage` / `MangaReader`），
 * 但不移植任何第三方代码：CBZ 只是「ZIP 里放图片」，解压用鸿蒙原生 `@ohos.zlib`，
 * 排序与分章是本工程自研，**没有引入任何外部解析库，无新增许可证义务**。
 *
 * 章节划分规则：
 *   · ZIP 内图片都在根目录 → 整本一章（与 UMD 漫画型一致）
 *   · 有子目录 → 每个子目录一章，按目录名自然排序（常见于「第01话/001.jpg」结构）
 *
 * 图片落盘位置：`<filesDir>/cbz-images/<md5(bookUrl)>/<章序号>/`，
 * 解压临时目录用完即删（CBZ 可能几百 MB，不能两份都留）。
 */
import { zlib } from '@kit.BasicServicesKit';
import fs from '@ohos.file.fs';
import { BookChapter } from '../core/BookChapter';
import { Codec } from '../utils/Codec';
import { FileUtils } from '../utils/FileUtils';

/** 认识的图片后缀（小写，不带点） */
const CBZ_IMAGE_EXTS: string[] = ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'avif'];
/** 解压临时目录名 */
const CBZ_EXTRACT_DIR: string = 'cbz-extract';
/** 图片持久目录名 */
const CBZ_IMAGE_DIR: string = 'cbz-images';
/** 单本图片数上限（防一个畸形 ZIP 把内存/目录撑爆） */
const CBZ_MAX_IMAGES: number = 5000;
/** 整本一章时的章标题 */
const CBZ_WHOLE_TITLE: string = '全本';

export class CbzParseResult {
  /** 书名（ZIP 内没有书名信息，调用方回退文件名） */
  title: string = '';
  chapters: BookChapter[] = [];
  /** 是否图片书（CBZ 恒为 true） */
  imageBook: boolean = true;
  /** 抽出的图片总数 */
  imageCount: number = 0;
  /** 非空 = 解析失败 */
  error: string = '';
  warnings: string[] = [];
}

export class CbzParseOptions {
  bookUrl: string = '';
  bookName: string = '';
  /** 图片持久目录（默认 <filesDir>/cbz-images/<md5>） */
  imageDir: string = '';
  /** 单本图片数上限 */
  maxImages: number = CBZ_MAX_IMAGES;
}

/** 一章的临时结构（分组用） */
class CbzGroup {
  /** 章标题（子目录名；根目录为空串） */
  title: string = '';
  /** 该组的图片（解压后的绝对路径） */
  paths: string[] = [];
}

export class CbzParser {
  static defaultOptions(bookUrl: string): CbzParseOptions {
    const opts: CbzParseOptions = new CbzParseOptions();
    opts.bookUrl = bookUrl;
    opts.imageDir = FileUtils.getPath(FileUtils.filesDir(),
      [CBZ_IMAGE_DIR, Codec.md5(bookUrl)]);
    return opts;
  }

  static async parseFile(filePath: string, options: CbzParseOptions | null): Promise<CbzParseResult> {
    const opts: CbzParseOptions = CbzParser.normalize(options, filePath);
    const result: CbzParseResult = new CbzParseResult();
    const size: number = await FileUtils.getLength(filePath);
    if (size <= 0) {
      result.error = '文件为空或不存在：' + filePath;
      return result;
    }
    // ① 解压（zlib 只认 .zip 后缀，cbz 要换个名字再解）
    const extractDir: string = FileUtils.getPath(FileUtils.cacheDir(),
      [CBZ_EXTRACT_DIR, Codec.md5(filePath)]);
    let ok: boolean = await CbzParser.unzip(filePath, extractDir, result.warnings);
    if (!ok) {
      result.error = 'CBZ 解压失败（文件可能损坏，或不是标准 ZIP）';
      return result;
    }
    // ② 收集图片并按目录分组
    const files: string[] = CbzParser.listImages(extractDir);
    if (files.length === 0) {
      await FileUtils.deletePath(extractDir, true);
      result.error = 'CBZ 里没有图片（支持 jpg/jpeg/png/webp/gif/bmp/avif）';
      return result;
    }
    if (files.length > opts.maxImages) {
      result.warnings.push('图片数 ' + files.length + ' 超过上限 ' + opts.maxImages + '，只取前 ' + opts.maxImages + ' 张');
    }
    const groups: CbzGroup[] = CbzParser.groupByDir(extractDir, files, opts.maxImages);
    // ③ 图片搬到持久目录（临时目录随后删掉，不能留两份）
    if (!(await FileUtils.makeDirs(opts.imageDir))) {
      await FileUtils.deletePath(extractDir, true);
      result.error = '图片目录创建失败：' + opts.imageDir;
      return result;
    }
    const chapters: BookChapter[] = [];
    let total: number = 0;
    for (let g = 0; g < groups.length; g++) {
      const group: CbzGroup = groups[g];
      const chapterDir: string = FileUtils.getPath(opts.imageDir, ['c' + g]);
      if (!(await FileUtils.makeDirs(chapterDir))) {
        continue;
      }
      const moved: string[] = [];
      for (let i = 0; i < group.paths.length; i++) {
        const ext: string = FileUtils.getExtension(group.paths[i]).toLowerCase();
        const dest: string = FileUtils.getPath(chapterDir, ['p' + i + '.' + ext]);
        if (await CbzParser.moveFile(group.paths[i], dest)) {
          moved.push(dest);
        }
      }
      if (moved.length === 0) {
        continue;
      }
      const chapter: BookChapter = new BookChapter();
      chapter.index = chapters.length;
      chapter.bookUrl = opts.bookUrl;
      chapter.title = group.title.length > 0 ? group.title : CBZ_WHOLE_TITLE;
      chapter.url = Codec.md5(opts.bookUrl + '#' + chapter.index + chapter.title);
      // 图片路径 JSON 交给 MangaReaderPage（与 EPUB/UMD/PDF 同一口径）
      chapter.resourceUrl = JSON.stringify(moved);
      chapter.wordCount = moved.length + ' 图';
      chapters.push(chapter);
      total += moved.length;
    }
    // ④ 清临时目录
    await FileUtils.deletePath(extractDir, true);
    if (chapters.length === 0) {
      result.error = 'CBZ 图片全部搬运失败（磁盘空间不足？）';
      return result;
    }
    result.chapters = chapters;
    result.imageCount = total;
    result.title = opts.bookName;
    return result;
  }

  /** 参数归一 */
  private static normalize(options: CbzParseOptions | null, filePath: string): CbzParseOptions {
    const base: CbzParseOptions = CbzParser.defaultOptions(filePath);
    if (options === null || options === undefined) {
      return base;
    }
    if (options.bookUrl.length > 0) {
      base.bookUrl = options.bookUrl;
      base.imageDir = options.imageDir.length > 0
        ? options.imageDir
        : FileUtils.getPath(FileUtils.filesDir(), [CBZ_IMAGE_DIR, Codec.md5(options.bookUrl)]);
    }
    base.bookName = options.bookName;
    base.imageDir = options.imageDir.length > 0 ? options.imageDir : base.imageDir;
    if (options.maxImages > 0) {
      base.maxImages = options.maxImages;
    }
    return base;
  }

  /** 整包解压；zlib 要求 .zip 后缀，cbz 先复制一份 */
  private static async unzip(src: string, destDir: string, warnings: string[]): Promise<boolean> {
    await FileUtils.deletePath(destDir, true);
    await FileUtils.makeDirs(destDir);
    const zipOptions: zlib.Options = { keepTopLevelFolder: false };
    // 先按原路径试（部分设备的 zlib 不校验后缀）
    try {
      await zlib.decompressFile(src, destDir, zipOptions);
      return true;
    } catch (first) {
      // 换 .zip 后缀重试
    }
    const zipCopy: string = FileUtils.getPath(FileUtils.cacheDir(),
      ['cbz-' + Date.now() + '.zip']);
    try {
      const srcFile = fs.openSync(src, fs.OpenMode.READ_ONLY);
      try {
        fs.copyFileSync(srcFile.fd, zipCopy);
      } finally {
        fs.closeSync(srcFile);
      }
      await zlib.decompressFile(zipCopy, destDir, zipOptions);
      return true;
    } catch (raw) {
      const e = raw as Error;
      if (warnings.length < 10) {
        warnings.push('解压失败：' + e.message);
      }
      return false;
    } finally {
      await FileUtils.deletePath(zipCopy, true);
    }
  }

  /** 递归列出所有图片（按自然序） */
  private static listImages(dir: string): string[] {
    const out: string[] = [];
    const walk = (current: string): void => {
      let names: string[] = [];
      try {
        names = fs.listFileSync(current);
      } catch (e) {
        return;
      }
      names.sort();
      for (let i = 0; i < names.length; i++) {
        const full: string = FileUtils.getPath(current, [names[i]]);
        let isDir: boolean = false;
        try {
          isDir = fs.statSync(full).isDirectory();
        } catch (e) {
          continue;
        }
        if (isDir) {
          walk(full);
          continue;
        }
        const ext: string = FileUtils.getExtension(full).toLowerCase();
        if (CBZ_IMAGE_EXTS.indexOf(ext) >= 0) {
          out.push(full);
        }
      }
    };
    walk(dir);
    return out;
  }

  /**
   * 按目录分组。
   * 根目录的图片归入「全本」组；子目录各成一组。
   * 每组内部用**自然序**（page2 在 page10 前，字符串排序会反过来）。
   */
  private static groupByDir(root: string, files: string[], maxImages: number): CbzGroup[] {
    const map: Map<string, string[]> = new Map<string, string[]>();
    const order: string[] = [];
    const rootPrefix: string = root.endsWith('/') ? root : root + '/';
    for (let i = 0; i < files.length && i < maxImages; i++) {
      const full: string = files[i];
      const rel: string = full.startsWith(rootPrefix) ? full.substring(rootPrefix.length) : full;
      const slash: number = rel.lastIndexOf('/');
      const dirKey: string = slash > 0 ? rel.substring(0, slash) : '';
      let bucket: string[] | undefined = map.get(dirKey);
      if (bucket === undefined) {
        bucket = [];
        map.set(dirKey, bucket);
        order.push(dirKey);
      }
      bucket.push(full);
    }
    // 只有根目录 → 整本一章；否则每个目录一章（根目录组排最后，避免和子目录混）
    const onlyRoot: boolean = order.length === 1 && order[0].length === 0;
    const groups: CbzGroup[] = [];
    const keys: string[] = [];
    if (onlyRoot) {
      keys.push('');
    } else {
      for (let i = 0; i < order.length; i++) {
        if (order[i].length > 0) {
          keys.push(order[i]);
        }
      }
      if (map.has('') && (map.get('') as string[]).length > 0) {
        keys.push('');
      }
    }
    keys.sort((a: string, b: string): number => CbzParser.naturalCompare(a, b));
    for (let i = 0; i < keys.length; i++) {
      const paths: string[] | undefined = map.get(keys[i]);
      if (paths === undefined || paths.length === 0) {
        continue;
      }
      paths.sort((a: string, b: string): number => CbzParser.naturalCompare(
        FileUtils.getName(a), FileUtils.getName(b)));
      const group: CbzGroup = new CbzGroup();
      group.title = keys[i];
      group.paths = paths;
      groups.push(group);
    }
    return groups;
  }

  /** 自然序比较：把连续数字当数值比（page2 < page10） */
  private static naturalCompare(a: string, b: string): number {
    let i: number = 0;
    let j: number = 0;
    while (i < a.length && j < b.length) {
      const ca: string = a.charAt(i);
      const cb: string = b.charAt(j);
      const da: boolean = ca >= '0' && ca <= '9';
      const db: boolean = cb >= '0' && cb <= '9';
      if (da && db) {
        let na: number = 0;
        while (i < a.length && a.charAt(i) >= '0' && a.charAt(i) <= '9') {
          na = na * 10 + (a.charCodeAt(i) - 48);
          i++;
        }
        let nb: number = 0;
        while (j < b.length && b.charAt(j) >= '0' && b.charAt(j) <= '9') {
          nb = nb * 10 + (b.charCodeAt(j) - 48);
          j++;
        }
        if (na !== nb) {
          return na - nb;
        }
        continue;
      }
      if (ca !== cb) {
        return ca < cb ? -1 : 1;
      }
      i++;
      j++;
    }
    return (a.length - i) - (b.length - j);
  }

  /** 搬文件（跨目录 rename 失败时退回 copy+delete） */
  private static async moveFile(src: string, dest: string): Promise<boolean> {
    try {
      fs.renameSync(src, dest);
      return true;
    } catch (e) {
      // 跨设备 rename 会失败，退回复制
    }
    try {
      const srcFile = fs.openSync(src, fs.OpenMode.READ_ONLY);
      try {
        fs.copyFileSync(srcFile.fd, dest);
      } finally {
        fs.closeSync(srcFile);
      }
      fs.unlinkSync(src);
      return true;
    } catch (e) {
      return false;
    }
  }
}
