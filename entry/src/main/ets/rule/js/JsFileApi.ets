/**
 * `java.*` 文件族的**同步**实现（对应上游 JsExtensions 的 getFile / readFile /
 * readTxtFile / deleteFile / getTxtInFolder / downloadFile / cacheFile）。
 *
 * ## 为什么单独写一套同步文件操作
 *
 * 规则求值是同步的，而工程里的 `FileUtils` 全是 async（`await fs.open(...)`）。
 * 在解释器里没法 await，所以这里只用 `fs.*Sync` 这套同步 API 重写一遍薄封装，
 * 不与 `FileUtils` 混用（`FileUtils` 保持原样，避免动到主链路）。
 *
 * ## 字节怎么进出脚本
 *
 * 解释器只有字符串/数字/数组/对象几种值，没有 ByteArray/File 这些宿主对象，所以：
 *   · `readFile(path)` → **base64 字符串**（配套 `java.base64DecodeToByteArray` 可还原数字数组）；
 *   · `getFile(path)` → **JSON 快照** `{name, path, length, isDirectory, isFile, exists}`，
 *     **方法调用不可用**（上游是真的 `java.io.File`，脚本里写 `file.length()` 那种在这里会抛
 *     「无法调用 undefined 的方法」，属于解释器能力限制，不是文件读失败）。
 *
 * ## 路径策略
 *
 * 鸿蒙应用本来就在沙箱里，所以这里**不额外做白名单**（上游同样放行任意路径），
 * 只是下载/缓存产物一律落在应用缓存目录，避免把书源给的文件名写进用户可浏览的地方。
 * 书源想读写自己的中间文件时，路径由书源规则自己给，好坏由书源负责 —— 这与上游一致。
 */

import { fileIo as fs } from '@kit.CoreFileKit';
import { Codec } from '../../utils/Codec';
import { FileUtils } from '../../utils/FileUtils';

export class JsFileApi {
  /** 文件是否存在 */
  static exists(path: string): boolean {
    if (path.length === 0) {
      return false;
    }
    try {
      fs.accessSync(path);
      return true;
    } catch (raw) {
      return false;
    }
  }

  /**
   * `java.getFile(path)` —— 返回 JSON 快照（字段对齐 `java.io.File` 的常用读取面）。
   * 不存在时 `exists=false`，其余字段给空值（上游 `File` 对象照样能构造出来）。
   */
  static statJson(path: string): string {
    const name: string = JsFileApi.baseName(path);
    if (!JsFileApi.exists(path)) {
      return JSON.stringify({
        'name': name, 'path': path, 'length': 0,
        'isDirectory': false, 'isFile': false, 'exists': false,
      });
    }
    let length: number = 0;
    let isDir: boolean = false;
    try {
      const st: fs.Stat = fs.statSync(path);
      isDir = st.isDirectory();
      length = isDir ? 0 : st.size;
    } catch (raw) {
      // stat 失败就当空文件
    }
    return JSON.stringify({
      'name': name, 'path': path, 'length': length,
      'isDirectory': isDir, 'isFile': !isDir, 'exists': true,
    });
  }

  /** `java.readFile(path)` → base64（失败给空串） */
  static readBase64(path: string): string {
    const bytes: Uint8Array = JsFileApi.readBytes(path);
    if (bytes.length === 0) {
      return '';
    }
    return Codec.base64EncodeBytes(bytes);
  }

  /** `java.readTxtFile(path[, charset])`；charset 缺省 utf-8 */
  static readText(path: string, charset: string): string {
    const bytes: Uint8Array = JsFileApi.readBytes(path);
    if (bytes.length === 0) {
      return '';
    }
    const enc: string = charset.trim().length === 0 ? 'utf-8' : charset.trim();
    try {
      return Codec.decodeBytes(bytes, enc);
    } catch (raw) {
      return Codec.utf8String(bytes);
    }
  }

  /** `java.deleteFile(path)` —— 文件用 unlink、目录用 rmdir（用错会 EISDIR/EPERM） */
  static delete(path: string): boolean {
    if (path.length === 0 || !JsFileApi.exists(path)) {
      return true;   // 上游 File.delete() 对不存在的目标也返回 false，但书源普遍当"删掉就行"用
    }
    try {
      if (JsFileApi.isDirectory(path)) {
        fs.rmdirSync(path);
      } else {
        fs.unlinkSync(path);
      }
      return true;
    } catch (raw) {
      return false;
    }
  }

  /** 写 base64 内容到文件（自动建父目录）；返回是否成功 */
  static writeBase64(path: string, base64: string): boolean {
    const bytes: Uint8Array = Codec.base64DecodeBytes(base64);
    return JsFileApi.writeBytes(path, bytes);
  }

  /** 写字节到文件（自动建父目录）；返回是否成功 */
  static writeBytes(path: string, data: Uint8Array): boolean {
    if (path.length === 0) {
      return false;
    }
    let file: fs.File | null = null;
    try {
      JsFileApi.ensureDirOf(path);
      file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, data.buffer);
      return true;
    } catch (raw) {
      return false;
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (raw) {
          // 关闭失败不影响已写入内容
        }
      }
    }
  }

  /** 目录下的文件名（只名字，不递归；失败给空数组） */
  static listNames(dirPath: string): string[] {
    if (dirPath.length === 0) {
      return [];
    }
    try {
      return fs.listFileSync(dirPath);
    } catch (raw) {
      return [];
    }
  }

  /**
   * `java.getTxtInFolder(folder)` —— 把目录里所有 .txt 按名称顺序拼起来
   * （上游语义：下载来的整本书被拆成多章 txt，拼成一份）。
   */
  static txtInFolder(folder: string): string {
    const names: string[] = JsFileApi.listNames(folder);
    if (names.length === 0) {
      return '';
    }
    const txt: string[] = [];
    for (let i = 0; i < names.length; i++) {
      const name: string = names[i];
      if (!name.toLowerCase().endsWith('.txt')) {
        continue;
      }
      txt.push(name);
    }
    txt.sort();
    const parts: string[] = [];
    for (let i = 0; i < txt.length; i++) {
      const text: string = JsFileApi.readText(`${folder}/${txt[i]}`, '');
      if (text.length > 0) {
        parts.push(text);
      }
    }
    return parts.join('\n');
  }

  /** 确保目录存在（递归） */
  static ensureDir(dirPath: string): boolean {
    if (dirPath.length === 0) {
      return false;
    }
    try {
      fs.mkdirSync(dirPath, true);
      return true;
    } catch (raw) {
      return JsFileApi.exists(dirPath) && JsFileApi.isDirectory(dirPath);
    }
  }

  /**
   * `java.downloadFile` / `java.cacheFile` 的落盘部分：
   * 把取到的字节写进缓存目录，返回**完整路径**（书源后续用 readTxtFile/unzipFile 读它）。
   */
  static saveToCache(fileName: string, data: Uint8Array): string {
    const dir: string = JsFileApi.cacheDir();
    if (dir.length === 0) {
      return '';
    }
    const safeName: string = JsFileApi.safeName(fileName.length > 0 ? fileName : `js_${Date.now()}.bin`);
    const path: string = `${dir}/${safeName}`;
    return JsFileApi.writeBytes(path, data) ? path : '';
  }

  /** 缓存目录（未初始化时退回空串，调用方据此报错） */
  static cacheDir(): string {
    if (!FileUtils.isInited()) {
      return '';
    }
    const dir: string = FileUtils.cacheDir();
    if (dir.length === 0) {
      return '';
    }
    const sub: string = `${dir}/js`;
    JsFileApi.ensureDir(sub);
    return sub;
  }

  /* ── 内部 ── */

  private static readBytes(path: string): Uint8Array {
    if (path.length === 0) {
      return new Uint8Array(0);
    }
    let file: fs.File | null = null;
    try {
      const st: fs.Stat = fs.statSync(path);
      if (st.isDirectory()) {
        return new Uint8Array(0);
      }
      const size: number = st.size;
      if (size <= 0) {
        return new Uint8Array(0);
      }
      file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      const buf: ArrayBuffer = new ArrayBuffer(size);
      const read: number = fs.readSync(file.fd, buf);
      const out: Uint8Array = new Uint8Array(read);
      out.set(new Uint8Array(buf).subarray(0, read));
      return out;
    } catch (raw) {
      return new Uint8Array(0);
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (raw) {
          // 忽略
        }
      }
    }
  }

  private static isDirectory(path: string): boolean {
    try {
      return fs.statSync(path).isDirectory();
    } catch (raw) {
      return false;
    }
  }

  private static baseName(path: string): string {
    const idx: number = path.lastIndexOf('/');
    return idx >= 0 ? path.substring(idx + 1) : path;
  }

  private static ensureDirOf(path: string): void {
    const idx: number = path.lastIndexOf('/');
    if (idx <= 0) {
      return;
    }
    const dir: string = path.substring(0, idx);
    if (dir.length === 0 || JsFileApi.exists(dir)) {
      return;
    }
    try {
      fs.mkdirSync(dir, true);
    } catch (raw) {
      // 已存在或建不了：写入会给出失败，交给调用方判断
    }
  }

  /** 文件名净化：去掉路径分隔符与控制字符，限制长度 */
  private static safeName(name: string): string {
    let out: string = '';
    for (let i = 0; i < name.length && out.length < 120; i++) {
      const ch: string = name.charAt(i);
      const code: number = ch.charCodeAt(0);
      if (ch === '/' || ch === '\\' || code < 32) {
        out += '_';
      } else {
        out += ch;
      }
    }
    return out.length === 0 ? `js_${Date.now()}.bin` : out;
  }
}
