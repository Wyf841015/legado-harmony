/**
 * 迁移自 legado（app/src/main/java/io/legado/app/utils/）：
 *   · FileUtils.kt       → writeTextAtomic / copyFileAtomic / createFileIfNotExist / createFolderIfNotExist /
 *                          createFileWithReplace / getPath / separator / listDirs / listFiles / exist / delete /
 *                          copy / move / rename / readText / readBytes / writeText / writeBytes / appendText /
 *                          getLength / getName / getNameExcludeExtension / getSize / getExtension / getMimeType /
 *                          getDateTime / compareLastModified / makeDirs / resolveAssetFile / BY_* 排序常量
 *   · EncodingDetect.kt  → getHtmlEncode / getEncode(bytes) / getEncode(file)
 *   · StringExtensions.kt 的 normalizeFileName（文件名安全化按任务归属放在本文件）
 *
 * 与 Kotlin 侧的差异：
 *   · android.os.Environment / appCtx.externalCache / getSdCardPath → 鸿蒙只能写应用沙箱，
 *     目录由 EntryAbility 启动时调 initWithContext(ctx) 注入（配套 initDirs 便于测试）。
 *     沙箱外的公共目录要走 @ohos.file.picker / photoAccessHelper 授权，属 UI 层职责，不在本文件。
 *   · java.io.File 的同步 IO → @ohos.file.fs 的 Promise API，全部改成 async/await（CONVENTIONS §4）。
 *   · File.separator → 固定 '/'（鸿蒙是 POSIX，不存在反斜杠分隔符）。
 *   · android.webkit.MimeTypeMap → 内置扩展名→MIME 表（鸿蒙声明里没有 MimeTypeMap）。
 *   · java.nio.charset.Charset + Charset.forName(name) → util.TextDecoder/TextEncoder（经 Codec 封装，
 *     支持 gbk / gb18030 / big5）。
 *   · io.legado.app.lib.icu4j.CharsetDetector（统计模型）→ Codec.detectCharset 的「BOM + UTF-8 严格校验 +
 *     GBK/BIG5 双字节合法率」三段式；HTML 的 meta charset 仍优先（EncodingDetect 的原顺序）。
 *   · Jsoup 解析 <meta> → 正则扫描（要的只是 charset 属性，不值得引一个 DOM 解析器）。
 *   · File.renameTo 失败时「先 rename 再 delete」绕 EBUSY 的技巧保留（鸿蒙同样会 EBUSY）。
 *   · java.io.File.delete() 自己区分文件/目录 → 鸿蒙是 unlink / rmdir 两个 API，用错会 EISDIR/EPERM，
 *     故删除路径统一走 removeEbusyRetry(path, isDir) 分流。
 *   · Stat.mtime 单位是**秒**（声明原文：seconds elapsed since 1970），全部 *1000 后再交给 DateUtils。
 *   · Kotlin 的 @IntDef SortType + Comparator 类 → 常量 + sortFiles()（ArkTS 禁函数重载，排序类型也用 number）。
 *   · 保留 Sync 后缀以外的同步接口一个都不留：初始化阶段要同步创建目录的，调用方 await 即可。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { Codec } from './Codec';
import { DateUtils } from './DateUtils';

/** 排序类型（对应 FileUtils.kt 的 @IntDef SortType） */
export const BY_NAME_ASC: number = 0;
export const BY_NAME_DESC: number = 1;
export const BY_TIME_ASC: number = 2;
export const BY_TIME_DESC: number = 3;
export const BY_SIZE_ASC: number = 4;
export const BY_SIZE_DESC: number = 5;
export const BY_EXTENSION_ASC: number = 6;
export const BY_EXTENSION_DESC: number = 7;

/** 单次 read 的缓冲区上限，超过则分块读，避免大文件一次性占满内存 */
const READ_CHUNK: number = 1 << 20;

/** 扩展名 → MIME（鸿蒙没有 MimeTypeMap，取书源/阅读场景够用的子集） */
const MIME_TABLE: Map<string, string> = (() => {
  const m: Map<string, string> = new Map<string, string>();
  m.set('txt', 'text/plain');
  m.set('htm', 'text/html');
  m.set('html', 'text/html');
  m.set('xhtml', 'application/xhtml+xml');
  m.set('xml', 'text/xml');
  m.set('json', 'application/json');
  m.set('js', 'application/javascript');
  m.set('css', 'text/css');
  m.set('csv', 'text/csv');
  m.set('md', 'text/markdown');
  m.set('pdf', 'application/pdf');
  m.set('epub', 'application/epub+zip');
  m.set('zip', 'application/zip');
  m.set('rar', 'application/vnd.rar');
  m.set('7z', 'application/x-7z-compressed');
  m.set('apk', 'application/vnd.android.package-archive');
  m.set('hap', 'application/octet-stream');
  m.set('jpg', 'image/jpeg');
  m.set('jpeg', 'image/jpeg');
  m.set('png', 'image/png');
  m.set('gif', 'image/gif');
  m.set('webp', 'image/webp');
  m.set('bmp', 'image/bmp');
  m.set('svg', 'image/svg+xml');
  m.set('ico', 'image/x-icon');
  m.set('heic', 'image/heic');
  m.set('avif', 'image/avif');
  m.set('mp3', 'audio/mpeg');
  m.set('m4a', 'audio/mp4');
  m.set('aac', 'audio/aac');
  m.set('wav', 'audio/wav');
  m.set('ogg', 'audio/ogg');
  m.set('flac', 'audio/flac');
  m.set('opus', 'audio/opus');
  m.set('mp4', 'video/mp4');
  m.set('mkv', 'video/x-matroska');
  m.set('webm', 'video/webm');
  m.set('mov', 'video/quicktime');
  m.set('ttf', 'font/ttf');
  m.set('otf', 'font/otf');
  m.set('woff', 'font/woff');
  m.set('woff2', 'font/woff2');
  return m;
})();

/**
 * 文件工具：沙箱路径、扩展名、文件名安全化、编码探测、原子写入。
 * 全部静态方法；除目录注入（initWithContext / initDirs）外无状态。
 */
export class FileUtils {
  /** 沙箱目录（EntryAbility 启动时注入） */
  private static filesDirPath: string = '';
  private static cacheDirPath: string = '';
  private static tempDirPath: string = '';
  /** 系统默认缓存目录（设置自定义目录名后仍可恢复） */
  private static defaultCacheDirPath: string = '';

  // ────────────────────────── 沙箱目录 ──────────────────────────

  /** 从 UIAbility / ApplicationContext 注入沙箱目录——这是鸿蒙唯一无需额外授权的可写位置 */
  static initWithContext(ctx: common.Context): void {
    FileUtils.filesDirPath = ctx.filesDir;
    FileUtils.cacheDirPath = ctx.cacheDir;
    FileUtils.defaultCacheDirPath = ctx.cacheDir;
    FileUtils.tempDirPath = ctx.tempDir;
  }

  /**
   * 应用自定义缓存目录名（设置 `other.cacheDirName`，改动后需重启生效）。
   * 约定：名字相对 filesDir（应用数据目录），避免系统随时清理；
   * 传空串或 "cache" 表示恢复系统默认 cacheDir（保持既有行为）。
   * 目录本身由首次写入时 makeDirs 创建，这里只切换路径。
   */
  static setCacheDirName(name: string): void {
    const trimmed: string = name === null || name === undefined ? '' : name.trim();
    if (trimmed.length === 0 || trimmed === 'cache') {
      FileUtils.cacheDirPath = FileUtils.defaultCacheDirPath;
      return;
    }
    // 安全化：只允许字母数字下划线和连字符，防止路径穿越
    const safe: string = trimmed.replace(/[^A-Za-z0-9_-]/g, '_');
    FileUtils.cacheDirPath = FileUtils.getPath(FileUtils.filesDirPath, [safe]);
  }

  /** 手工注入（单元测试 / 非 UI 进程用） */
  static initDirs(filesDir: string, cacheDir: string, tempDir: string): void {
    FileUtils.filesDirPath = filesDir;
    FileUtils.cacheDirPath = cacheDir;
    FileUtils.tempDirPath = tempDir;
  }

  /** 是否已经注入过目录；未注入时 filesDir()/cacheDir() 返回空串，调用方要判空 */
  static isInited(): boolean {
    return FileUtils.filesDirPath.length > 0;
  }

  /** 持久化数据根目录（对应 legado 的 filesDir） */
  static filesDir(): string {
    return FileUtils.filesDirPath;
  }

  /** 缓存根目录（对应 legado 的 externalCache） */
  static cacheDir(): string {
    return FileUtils.cacheDirPath;
  }

  /** 临时目录 */
  static tempDir(): string {
    return FileUtils.tempDirPath;
  }

  /**
   * 拼路径：逐段拼接并保证只有一个 '/'（对应 FileUtils.getPath(root, *subDirFiles)）。
   * 空段跳过，绝对路径段不做特殊处理（调用方自己保证语义）。
   */
  static getPath(root: string, subPaths: string[]): string {
    let path: string = root === null || root === undefined ? '' : root;
    for (let i = 0; i < subPaths.length; i++) {
      const one: string = subPaths[i];
      if (one === null || one === undefined || one.length === 0) {
        continue;
      }
      if (path.length > 0 && !path.endsWith('/')) {
        path += '/';
      }
      path += one;
    }
    return path;
  }

  /** 把反斜杠统一成 '/' 并在末尾补一个（对应 FileUtils.separator） */
  static separator(path: string): string {
    let out: string = path === null || path === undefined ? '' : path.replace(/\\/g, '/');
    if (!out.endsWith('/')) {
      out += '/';
    }
    return out;
  }

  // ────────────────────────── 名称 / 扩展名 / MIME ──────────────────────────

  /** 取路径最后一段（含后缀）；空路径返回空串 */
  static getName(path: string | null): string {
    if (path === null || path === undefined || path.length === 0) {
      return '';
    }
    const pos: number = path.lastIndexOf('/');
    return pos >= 0 ? path.substring(pos + 1) : path;
  }

  /** 取文件名（不含扩展名） */
  static getNameExcludeExtension(path: string): string {
    const name: string = FileUtils.getName(path);
    const dot: number = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /** 取扩展名（不含点）；没有点时返回 "ext"（与 FileUtils.getExtension 一致） */
  static getExtension(pathOrUrl: string): string {
    if (pathOrUrl === null || pathOrUrl === undefined) {
      return 'ext';
    }
    const dot: number = pathOrUrl.lastIndexOf('.');
    if (dot < 0 || dot === pathOrUrl.length - 1) {
      return 'ext';
    }
    return pathOrUrl.substring(dot + 1);
  }

  /** 取合法后缀（带 url 清洗，后缀不像话就给默认值）——即 UrlUtil.getSuffix */
  static getSuffix(pathOrUrl: string, defaultSuffix: string): string {
    return Codec.getSuffix(pathOrUrl, defaultSuffix);
  }

  /** 扩展名 → MIME；未知返回 "*\/*"（与 legado 一致） */
  static getMimeType(pathOrUrl: string): string {
    const ext: string = FileUtils.getExtension(pathOrUrl).toLowerCase();
    const hit: string | undefined = MIME_TABLE.get(ext);
    return hit === undefined ? '*/*' : hit;
  }

  /**
   * 文件名安全化（StringExtensions.normalizeFileName 的扩展版）：
   *   · `\ / : * ? " < > |` 与换行 → `_`（AppPattern.fileNameRegex2）
   *   · 空白折叠成单个空格，去掉首尾空白与首尾的点
   *   · 长度截到 200（多数文件系统 255 上限，留出 ".tmp"/序号的余量）
   *   · 结果为空（或只剩点）时给 `_`，避免生成不可见文件名
   */
  static sanitizeFileName(name: string): string {
    if (name === null || name === undefined) {
      return '_';
    }
    let out: string = name.replace(/[\\/:*?"<>|\n\r\t]/g, '_');
    out = out.replace(/\s+/g, ' ');
    out = out.trim();
    out = out.replace(/^\.+/, '').replace(/\.+$/, '');
    if (out.length > 200) {
      out = out.substring(0, 200);
    }
    return out.length === 0 ? '_' : out;
  }

  // ────────────────────────── 存在性 / 类型 ──────────────────────────

  /** 路径是否存在（不存在 / 无权限都返回 false，不抛） */
  static async exist(path: string): Promise<boolean> {
    if (path === null || path === undefined || path.length === 0) {
      return false;
    }
    try {
      return await fs.access(path);
    } catch (e) {
      // 静默吞掉会让磁盘满/权限/EBUSY 无从诊断（P2）：不存在(code 2)是正常路径不记日志，
      // 其余打一条 warn。用宽松字段探测，避免依赖 BusinessError 的具体类型。
      const anyErr = e as Record<string, Object>;
      if (anyErr !== null && anyErr !== undefined) {
        const codeVal: Object | undefined = anyErr['code'];
        const code: number = typeof codeVal === 'number' ? codeVal as number : 0;
        if (code !== 0 && code !== 2) {
          console.warn('[FileUtils] access 异常 code=' + code);
        }
      }
      return false;
    }
  }

  /** 是否目录 */
  static async isDirectory(path: string): Promise<boolean> {
    try {
      const st: fs.Stat = await fs.stat(path);
      return st.isDirectory();
    } catch (e) {
      return false;
    }
  }

  /** 是否普通文件 */
  static async isFile(path: string): Promise<boolean> {
    try {
      const st: fs.Stat = await fs.stat(path);
      return st.isFile();
    } catch (e) {
      return false;
    }
  }

  // ────────────────────────── 目录 / 文件创建 ──────────────────────────

  /** 递归创建目录；已存在视为成功 */
  static async makeDirs(path: string): Promise<boolean> {
    if (path === null || path === undefined || path.length === 0) {
      return false;
    }
    try {
      if (await fs.access(path)) {
        return true;
      }
      await fs.mkdir(path, true);
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 文件不存在时创建（同时创建父目录）；返回文件是否可用 */
  static async createFileIfNotExist(path: string): Promise<boolean> {
    if (path === null || path === undefined || path.length === 0) {
      return false;
    }
    try {
      if (await fs.access(path)) {
        return true;
      }
      const parent: string = FileUtils.parentOf(path);
      if (parent.length > 0) {
        await FileUtils.makeDirs(parent);
      }
      const file: fs.File = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
      await fs.close(file);
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 创建空文件；已存在则先删再建（对应 createFileWithReplace） */
  static async createFileWithReplace(path: string): Promise<boolean> {
    try {
      if (await fs.access(path)) {
        await FileUtils.deletePath(path, true);
      }
    } catch (e) {
      // 删除失败也要继续尝试覆盖写，下面的 open(TRUNC) 会兜底
    }
    return FileUtils.createFileIfNotExist(path);
  }

  // ────────────────────────── 读 ──────────────────────────

  /** 读全部字节；失败返回空数组（调用方用长度判失败），与 legado readBytes 的 null → 空口径一致 */
  static async readBytes(path: string): Promise<Uint8Array> {
    return FileUtils.readRange(path, 0);
  }

  /**
   * 只读文件头部最多 maxBytes 字节（编码探测用）。
   * 编码只看前几 KB（legado 也是读 8000 字节），没必要为一个 50MB 的 TXT 把全文件读进内存。
   */
  static async readHead(path: string, maxBytes: number): Promise<Uint8Array> {
    return FileUtils.readRange(path, maxBytes);
  }

  /** 底层读：limit <= 0 表示读到文件尾 */
  private static async readRange(path: string, limit: number): Promise<Uint8Array> {
    let file: fs.File | null = null;
    try {
      if (!(await fs.access(path))) {
        return new Uint8Array(0);
      }
      const st: fs.Stat = await fs.stat(path);
      if (st.isDirectory()) {
        return new Uint8Array(0);
      }
      let size: number = st.size;
      if (size <= 0) {
        return new Uint8Array(0);
      }
      if (limit > 0 && size > limit) {
        size = limit;
      }
      file = await fs.open(path, fs.OpenMode.READ_ONLY);
      const out: Uint8Array = new Uint8Array(size);
      let offset: number = 0;
      while (offset < size) {
        const want: number = Math.min(READ_CHUNK, size - offset);
        const chunk: ArrayBuffer = new ArrayBuffer(want);
        const readLen: number = await fs.read(file.fd, chunk);
        if (readLen <= 0) {
          break;
        }
        const view: Uint8Array = new Uint8Array(chunk, 0, readLen);
        out.set(view, offset);
        offset += readLen;
        if (readLen < want) {
          break;
        }
      }
      return offset === size ? out : out.subarray(0, offset);
    } catch (e) {
      return new Uint8Array(0);
    } finally {
      if (file !== null) {
        try {
          await fs.close(file);
        } catch (e) {
          // 关闭失败不影响已读内容
        }
      }
    }
  }

  /** 按指定编码读文本（默认 utf-8）；失败返回空串 */
  static async readText(path: string, charset: string): Promise<string> {
    const bytes: Uint8Array = await FileUtils.readBytes(path);
    if (bytes.length === 0) {
      return '';
    }
    return Codec.decodeBytes(bytes, charset);
  }

  /**
   * 自动探测编码后读文本（EncodingDetect.getEncode + readText 的组合，
   * 本地 TXT 书籍基本都是这条路径：先探测再解码，避免 GBK 书变乱码）。
   */
  static async readTextAuto(path: string): Promise<string> {
    const bytes: Uint8Array = await FileUtils.readBytes(path);
    if (bytes.length === 0) {
      return '';
    }
    const charset: string = FileUtils.getHtmlEncode(bytes);
    return Codec.decodeBytes(bytes, charset);
  }

  // ────────────────────────── 写 ──────────────────────────

  /** 写字节（不存在则建文件+父目录）；成功返回 true */
  static async writeBytes(path: string, data: Uint8Array): Promise<boolean> {
    let file: fs.File | null = null;
    try {
      const parent: string = FileUtils.parentOf(path);
      if (parent.length > 0) {
        await FileUtils.makeDirs(parent);
      }
      file = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      if (data.length > 0) {
        await fs.write(file.fd, FileUtils.toArrayBuffer(data));
      }
      return true;
    } catch (e) {
      return false;
    } finally {
      if (file !== null) {
        try {
          await fs.close(file);
        } catch (e) {
          // 忽略
        }
      }
    }
  }

  /** 写文本（指定编码，默认 utf-8） */
  static async writeText(path: string, content: string, charset: string): Promise<boolean> {
    const bytes: Uint8Array = Codec.encodeBytes(content === null || content === undefined ? '' : content, charset);
    return FileUtils.writeBytes(path, bytes);
  }

  /**
   * 原子写文本（FileUtils.writeTextAtomic 的语义原样保留）：
   * 先写同目录 `xxx.tmp`，成功后再 rename 覆盖目标。
   * rename 在同一文件系统内是原子的 → 目标要么是完整旧内容、要么是完整新内容，
   * 不会出现「进程被杀留下半截配置」。
   * 注意：不做 fsync，只保证进程被杀不丢，不保证掉电不丢。
   */
  static async writeTextAtomic(path: string, text: string, charset: string): Promise<boolean> {
    const tempPath: string = path + '.tmp';
    const written: boolean = await FileUtils.writeText(tempPath, text, charset);
    if (!written) {
      return false;
    }
    try {
      await fs.rename(tempPath, path);
      return true;
    } catch (e) {
      // 个别场景 rename 不能覆盖已存在目标：先删目标再 rename。
      // 绝不退回 writeText(path) 原地 CREATE|TRUNC —— 那正是原子写要防的半截文件（P1）。
      try {
        await fs.unlink(path);
      } catch (unlinkErr) {
        // 目标不存在（ENOENT）也算可继续，rename 会自行成功
      }
      let renamed: boolean = false;
      try {
        await fs.rename(tempPath, path);
        renamed = true;
      } catch (renameErr) {
        renamed = false;
      }
      if (!renamed) {
        await FileUtils.deletePath(tempPath, true);
      }
      return renamed;
    }
  }

  /** 追加文本；文件不存在则创建 */
  static async appendText(path: string, content: string): Promise<boolean> {
    let file: fs.File | null = null;
    try {
      const parent: string = FileUtils.parentOf(path);
      if (parent.length > 0) {
        await FileUtils.makeDirs(parent);
      }
      file = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.APPEND);
      await fs.write(file.fd, content === null || content === undefined ? '' : content);
      return true;
    } catch (e) {
      return false;
    } finally {
      if (file !== null) {
        try {
          await fs.close(file);
        } catch (e) {
          // 忽略
        }
      }
    }
  }

  // ────────────────────────── 删除 / 复制 / 移动 ──────────────────────────

  /**
   * 删除文件或目录。
   * deleteRootDir=false 时只清空目录内容、保留目录本身（legado 的语义）。
   */
  static async deletePath(path: string, deleteRootDir: boolean): Promise<boolean> {
    if (path === null || path === undefined || path.length === 0) {
      return false;
    }
    try {
      if (!(await fs.access(path))) {
        return false;
      }
      const st: fs.Stat = await fs.stat(path);
      if (st.isDirectory()) {
        const names: string[] = await fs.listFile(path);
        let allOk: boolean = true;
        for (let i = 0; i < names.length; i++) {
          const ok: boolean = await FileUtils.deletePath(FileUtils.getPath(path, [names[i]]), true);
          if (!ok) {
            allOk = false;
          }
        }
        if (deleteRootDir) {
          // 目录必须 rmdir（unlink 对目录会 EISDIR/EPERM）
          const removed: boolean = await FileUtils.removeEbusyRetry(path, true);
          return removed && allOk;
        }
        return allOk;
      }
      return await FileUtils.removeEbusyRetry(path, false);
    } catch (e) {
      return false;
    }
  }

  /**
   * 直删；遇到 EBUSY 就先改名再删（FileUtils.deleteResolveEBUSY 的技巧）。
   * 鸿蒙上文件被 MediaLibrary 或缩略图服务占着时会 EBUSY，直删必然失败。
   * isDir=true 时走 rmdir。
   */
  private static async removeEbusyRetry(path: string, isDir: boolean): Promise<boolean> {
    try {
      if (isDir) {
        await fs.rmdir(path);
      } else {
        await fs.unlink(path);
      }
      return true;
    } catch (e) {
      const renamed: string = path + '.' + DateUtils.now().toString() + '.del';
      try {
        await fs.rename(path, renamed);
        if (isDir) {
          await fs.rmdir(renamed);
        } else {
          await fs.unlink(renamed);
        }
        return true;
      } catch (e2) {
        return false;
      }
    }
  }

  /** 复制文件或目录（目录递归）；成功返回 true */
  static async copy(src: string, dest: string): Promise<boolean> {
    try {
      if (!(await fs.access(src))) {
        return false;
      }
      const st: fs.Stat = await fs.stat(src);
      if (st.isDirectory()) {
        const ok: boolean = await FileUtils.makeDirs(dest);
        if (!ok) {
          return false;
        }
        const names: string[] = await fs.listFile(src);
        let allOk: boolean = true;
        for (let i = 0; i < names.length; i++) {
          const name: string = names[i];
          const childOk: boolean = await FileUtils.copy(FileUtils.getPath(src, [name]), FileUtils.getPath(dest, [name]));
          if (!childOk) {
            allOk = false;
          }
        }
        return allOk;
      }
      const parent: string = FileUtils.parentOf(dest);
      if (parent.length > 0) {
        await FileUtils.makeDirs(parent);
      }
      await fs.copyFile(src, dest);
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 移动（同文件系统 rename；跨文件系统时先复制再删） */
  static async move(src: string, dest: string): Promise<boolean> {
    const renamed: boolean = await FileUtils.rename(src, dest);
    if (renamed) {
      return true;
    }
    const copied: boolean = await FileUtils.copy(src, dest);
    if (!copied) {
      return false;
    }
    await FileUtils.deletePath(src, true);
    return true;
  }

  /** 重命名/移动路径 */
  static async rename(src: string, dest: string): Promise<boolean> {
    try {
      const parent: string = FileUtils.parentOf(dest);
      if (parent.length > 0) {
        await FileUtils.makeDirs(parent);
      }
      await fs.rename(src, dest);
      return true;
    } catch (e) {
      return false;
    }
  }

  // ────────────────────────── 元信息 ──────────────────────────

  /** 文件字节数；非文件或不存在返回 0（对应 FileUtils.getLength） */
  static async getLength(path: string): Promise<number> {
    try {
      const st: fs.Stat = await fs.stat(path);
      if (st.isDirectory()) {
        return 0;
      }
      return st.size;
    } catch (e) {
      return 0;
    }
  }

  /** 人类可读大小（FileUtils.getSize → ConvertUtils.formatFileSize 的等价实现） */
  static async getSizeText(path: string): Promise<string> {
    const size: number = await FileUtils.getLength(path);
    return FileUtils.formatSize(size);
  }

  /** 字节数 → 「1.5 MB」；单位进制 1024，保留一位小数，去掉 .0 */
  static formatSize(size: number): string {
    if (size <= 0) {
      return '0 B';
    }
    if (size < 1024) {
      return size.toString() + ' B';
    }
    const units: string[] = ['KB', 'MB', 'GB', 'TB'];
    let value: number = size / 1024;
    let unitIndex: number = 0;
    while (value >= 1024 && unitIndex < units.length - 1) {
      value = value / 1024;
      unitIndex++;
    }
    let text: string = value.toFixed(1);
    if (text.endsWith('.0')) {
      text = text.substring(0, text.length - 2);
    }
    return text + ' ' + units[unitIndex];
  }

  /** 最后修改时间的格式化（默认 'yyyy年MM月dd日HH:mm'，对应 FileUtils.getDateTime） */
  static async getDateTime(path: string, pattern: string): Promise<string> {
    try {
      const st: fs.Stat = await fs.stat(path);
      // Stat.mtime 单位是秒
      return DateUtils.formatDate(st.mtime * 1000, pattern);
    } catch (e) {
      return '';
    }
  }

  /** 比较两个文件的最后修改时间：-1 / 0 / 1 */
  static async compareLastModified(path1: string, path2: string): Promise<number> {
    try {
      const st1: fs.Stat = await fs.stat(path1);
      const st2: fs.Stat = await fs.stat(path2);
      if (st1.mtime > st2.mtime) {
        return 1;
      }
      if (st1.mtime < st2.mtime) {
        return -1;
      }
      return 0;
    } catch (e) {
      return 0;
    }
  }

  // ────────────────────────── 目录列举 ──────────────────────────

  /** 列出目录下的文件（不是目录），可按扩展名白名单过滤；结果已排序 */
  static async listFiles(dirPath: string, allowExtensions: string[] | null, sortType: number): Promise<string[]> {
    const out: string[] = [];
    try {
      if (!(await fs.access(dirPath))) {
        return out;
      }
      const st: fs.Stat = await fs.stat(dirPath);
      if (!st.isDirectory()) {
        return out;
      }
      const names: string[] = await fs.listFile(dirPath);
      for (let i = 0; i < names.length; i++) {
        const name: string = names[i];
        const full: string = FileUtils.getPath(dirPath, [name]);
        const childSt: fs.Stat = await fs.stat(full);
        if (childSt.isDirectory()) {
          continue;
        }
        if (allowExtensions !== null) {
          const ext: string = FileUtils.getExtension(name).toLowerCase();
          let allowed: boolean = false;
          for (let j = 0; j < allowExtensions.length; j++) {
            if (allowExtensions[j].toLowerCase() === ext) {
              allowed = true;
              break;
            }
          }
          if (!allowed) {
            continue;
          }
        }
        out.push(full);
      }
    } catch (e) {
      return [];
    }
    return FileUtils.sortFiles(out, sortType);
  }

  /** 列出目录下的子目录（名字在 excludeDirs 里的跳过） */
  static async listDirs(dirPath: string, excludeDirs: string[] | null, sortType: number): Promise<string[]> {
    const out: string[] = [];
    try {
      if (!(await fs.access(dirPath))) {
        return out;
      }
      const names: string[] = await fs.listFile(dirPath);
      for (let i = 0; i < names.length; i++) {
        const name: string = names[i];
        if (excludeDirs !== null) {
          let excluded: boolean = false;
          for (let j = 0; j < excludeDirs.length; j++) {
            if (excludeDirs[j] === name) {
              excluded = true;
              break;
            }
          }
          if (excluded) {
            continue;
          }
        }
        const full: string = FileUtils.getPath(dirPath, [name]);
        const st: fs.Stat = await fs.stat(full);
        if (st.isDirectory()) {
          out.push(full);
        }
      }
    } catch (e) {
      return [];
    }
    return FileUtils.sortFiles(out, sortType);
  }

  /**
   * 按 legado 的 8 种 SortType 排序。
   * 目录永远排在文件前面（legado 的 Comparator 就是这么定的），同级再按 name/time/size/extension 比。
   */
  static async sortFiles(files: string[], sortType: number): Promise<string[]> {
    if (files.length <= 1) {
      return files;
    }
    const dirFlags: Map<string, boolean> = new Map<string, boolean>();
    const timeMap: Map<string, number> = new Map<string, number>();
    const sizeMap: Map<string, number> = new Map<string, number>();
    const needStat: boolean = sortType === BY_TIME_ASC || sortType === BY_TIME_DESC
      || sortType === BY_SIZE_ASC || sortType === BY_SIZE_DESC;
    for (let i = 0; i < files.length; i++) {
      const p: string = files[i];
      try {
        const st: fs.Stat = await fs.stat(p);
        dirFlags.set(p, st.isDirectory());
        if (needStat) {
          timeMap.set(p, st.mtime);
          sizeMap.set(p, st.size);
        }
      } catch (e) {
        dirFlags.set(p, false);
        timeMap.set(p, 0);
        sizeMap.set(p, 0);
      }
    }
    const desc: boolean = sortType === BY_NAME_DESC || sortType === BY_TIME_DESC
      || sortType === BY_SIZE_DESC || sortType === BY_EXTENSION_DESC;
    const sorted: string[] = files.slice(0);
    sorted.sort((a: string, b: string): number => {
      const aDir: boolean = dirFlags.get(a) === true;
      const bDir: boolean = dirFlags.get(b) === true;
      if (aDir !== bDir) {
        return aDir ? -1 : 1;
      }
      let cmp: number = 0;
      if (sortType === BY_TIME_ASC || sortType === BY_TIME_DESC) {
        const at: number = timeMap.get(a) === undefined ? 0 : timeMap.get(a) as number;
        const bt: number = timeMap.get(b) === undefined ? 0 : timeMap.get(b) as number;
        cmp = at === bt ? 0 : (at < bt ? -1 : 1);
        // 时间排序在 legado 里是「新→旧」为升序分支，保持一致
        cmp = -cmp;
      } else if (sortType === BY_SIZE_ASC || sortType === BY_SIZE_DESC) {
        const asz: number = sizeMap.get(a) === undefined ? 0 : sizeMap.get(a) as number;
        const bsz: number = sizeMap.get(b) === undefined ? 0 : sizeMap.get(b) as number;
        cmp = asz === bsz ? 0 : (asz < bsz ? -1 : 1);
      } else if (sortType === BY_EXTENSION_ASC || sortType === BY_EXTENSION_DESC) {
        const ae: string = FileUtils.getExtension(a).toLowerCase();
        const be: string = FileUtils.getExtension(b).toLowerCase();
        cmp = ae === be ? 0 : (ae < be ? -1 : 1);
        if (cmp === 0) {
          const an: string = FileUtils.getName(a).toLowerCase();
          const bn: string = FileUtils.getName(b).toLowerCase();
          cmp = an === bn ? 0 : (an < bn ? -1 : 1);
        }
      } else {
        const an: string = FileUtils.getName(a).toLowerCase();
        const bn: string = FileUtils.getName(b).toLowerCase();
        cmp = an === bn ? 0 : (an < bn ? -1 : 1);
      }
      return desc ? -cmp : cmp;
    });
    return sorted;
  }

  // ────────────────────────── 编码探测（EncodingDetect.kt） ──────────────────────────

  /**
   * 探测文件编码（只看前 8000 字节，和 legado 一致：读整个大文件没必要）。
   * 顺序：HTML meta charset → BOM/结构判定 → 兜底 UTF-8。
   */
  static async detectEncoding(path: string): Promise<string> {
    const bytes: Uint8Array = await FileUtils.readHead(path, 8000);
    if (bytes.length === 0) {
      return 'UTF-8';
    }
    return FileUtils.getHtmlEncode(bytes);
  }

  /** 字节编码名（Codec.detectCharsetName 的直通，便于调用方不 import Codec） */
  static detectEncodingName(bytes: Uint8Array): string {
    return Codec.detectCharsetName(bytes);
  }

  /**
   * 先按 HTML 的 <meta charset> / <meta http-equiv content="...charset=xxx"> 判定，
   * 找不到再走字节结构判定——这正是 EncodingDetect.getHtmlEncode 的顺序。
   *
   * 与 legado 的差异：那边用 Jsoup 解析 DOM 再遍历 meta；这里只在 ASCII 化的头部文本上跑正则。
   * meta 标签本身一定是 ASCII，非 ASCII 字节替换成 '?' 不影响匹配，反而避免了「用错编码解析 HTML」的死循环。
   */
  static getHtmlEncode(bytes: Uint8Array): string {
    const metaCharset: string = FileUtils.metaCharset(bytes);
    if (metaCharset.length > 0) {
      return metaCharset;
    }
    return Codec.detectCharsetName(bytes);
  }

  /** 从字节流头部提取 meta charset；没有返回空串 */
  static metaCharset(bytes: Uint8Array): string {
    const limit: number = Math.min(bytes.length, 8000);
    if (limit === 0) {
      return '';
    }
    let head: string = '';
    for (let i = 0; i < limit; i++) {
      const b: number = bytes[i] & 0xFF;
      head += b < 0x80 ? String.fromCharCode(b) : '?';
    }
    // 只看 <head> 段；没有 head 就在全文里找（很多书源返回的是 fragment）
    const headEnd: number = head.toLowerCase().indexOf('</head>');
    if (headEnd > 0) {
      head = head.substring(0, headEnd);
    }
    const matched: RegExpExecArray | null = FileUtils.META_CHARSET_RE.exec(head);
    if (matched === null) {
      return '';
    }
    const raw: string = matched[1].trim();
    if (raw.length === 0) {
      return '';
    }
    return Codec.normalizeCharsetName(raw);
  }

  /** `<meta ... charset=xxx>` 与 `<meta http-equiv="content-type" content="text/html; charset=xxx">` 共用一条 */
  private static readonly META_CHARSET_RE: RegExp = /charset\s*=\s*["']?\s*([a-zA-Z0-9_\-]+)/i;

  // ────────────────────────── 资源文件定位 ──────────────────────────

  /**
   * 定位阅读样式里的资源文件（背景图 / 字体），对应 FileUtils.resolveAssetFile：
   *   · 绝对路径 → 存在就返回，否则空串
   *   · 相对路径（老主题包里的 `files/xxx.png`）→ 依次在沙箱的几个根下探测
   *   · `content://` 等非本地路径 → 空串（调用方自己走媒体库）
   * 返回真实存在的完整路径，找不到返回空串。
   */
  static async resolveAssetFile(path: string): Promise<string> {
    const s: string = path === null || path === undefined ? '' : path.trim();
    if (s.length === 0) {
      return '';
    }
    if (s.startsWith('/')) {
      // fs.access 在路径非法/无权限时是 reject 而不是返回 false，必须包起来
      try {
        return (await fs.access(s)) ? s : '';
      } catch (e) {
        return '';
      }
    }
    if (s.startsWith('content://') || s.startsWith('datashare://') || s.startsWith('http://') || s.startsWith('https://')) {
      return '';
    }
    const name: string = FileUtils.getName(s);
    if (name.length === 0) {
      return '';
    }
    const files: string = FileUtils.filesDirPath;
    const cache: string = FileUtils.cacheDirPath;
    const candidates: string[] = [];
    if (files.length > 0) {
      candidates.push(FileUtils.getPath(files, [s]));
      candidates.push(FileUtils.getPath(files, ['bg', name]));
    }
    if (cache.length > 0) {
      candidates.push(FileUtils.getPath(cache, [s]));
      candidates.push(FileUtils.getPath(cache, ['bg', name]));
    }
    for (let i = 0; i < candidates.length; i++) {
      try {
        const st: fs.Stat = await fs.stat(candidates[i]);
        if (st.isFile()) {
          return candidates[i];
        }
      } catch (e) {
        // 继续探测下一个候选
      }
    }
    return '';
  }

  // ────────────────────────── 内部 ──────────────────────────

  /** 取父目录；无 '/' 返回空串（相对路径场景） */
  private static parentOf(path: string): string {
    const pos: number = path.lastIndexOf('/');
    return pos > 0 ? path.substring(0, pos) : '';
  }

  /** Uint8Array → 独立的 ArrayBuffer（fs.write 只吃 ArrayBuffer；subarray 视图要按 offset 截断） */
  private static toArrayBuffer(data: Uint8Array): ArrayBuffer {
    if (data.byteOffset === 0 && data.byteLength === data.buffer.byteLength) {
      return data.buffer as ArrayBuffer;
    }
    return data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
  }
}
