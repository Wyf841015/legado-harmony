/**
 * ZIP 同步读取（N-API 封装）—— 对应上游 `java.unzipFile` / `getZipStringContent` /
 * `getZipByteArrayContent` / `getTxtInFolder` 那一族。
 *
 * ## 为什么要下沉到 C++
 *
 * 这三个接口在规则里都是**同步**调用（`java.unzipFile(path)` 直接把解压目录当字符串用），
 * 而鸿蒙 `@ohos.zlib` 的解压接口全是异步 Promise —— 同步求值里没法等。
 * NDK 自带 zlib（`native/sysroot/usr/lib/<arch>/libz.so`），所以 `cpp/zip_reader.cpp`
 * 直接解析中央目录 + raw-inflate，N-API 暴露 `zipList` / `zipReadEntry` / `zipExtractAll`。
 *
 * ## 能力边界
 *
 * · 支持存储(0)/deflate(8)；不支持 ZIP64、加密条目、RAR（上游靠 junrar，这里没有对应库）；
 * · 条目名按 UTF-8 处理（GBK 名字的包会显示乱码，内容不受影响）；
 * · 解压路径做了 `..` 丢弃处理，不会逃出目标目录。
 *
 * ## Node 单测
 *
 * `libentry.so` 在 Node 里加载不到 —— 这里所有入口都 catch 住返回空值，
 * 单测覆盖的是上层"没有 native 时也安全降级"这条路径。
 */

import entry from 'libentry.so';
import { fileIo } from '@kit.CoreFileKit';
import { FileUtils } from '../../utils/FileUtils';

export class ZipNative {
  /** 包内条目名列表（不含目录条目）；失败给空数组 */
  static list(zipPath: string): string[] {
    if (zipPath.length === 0) {
      return [];
    }
    try {
      const json: string = entry.zipList(zipPath) as string;
      if (json === null || json === undefined || json.length === 0) {
        return [];
      }
      const parsed: ESObject = JSON.parse(json) as ESObject;
      if (!Array.isArray(parsed)) {
        return [];
      }
      const list: ESObject[] = parsed as ESObject[];
      const out: string[] = [];
      for (let i = 0; i < list.length; i++) {
        const item: ESObject = list[i];
        if (typeof item === 'string') {
          out.push(item as string);
        }
      }
      return out;
    } catch (raw) {
      return [];
    }
  }

  /** 读单个条目原始字节（base64）；失败给空串 */
  static readEntryBase64(zipPath: string, entryName: string): string {
    if (zipPath.length === 0 || entryName.length === 0) {
      return '';
    }
    try {
      const b64: string = entry.zipReadEntry(zipPath, entryName) as string;
      return b64 === null || b64 === undefined ? '' : b64;
    } catch (raw) {
      return '';
    }
  }

  /** 全量解压到目标目录；返回解出的文件数（0 = 失败/空包） */
  static extractAll(zipPath: string, destDir: string): number {
    if (zipPath.length === 0 || destDir.length === 0) {
      return 0;
    }
    try {
      const count: number = entry.zipExtractAll(zipPath, destDir) as number;
      return typeof count === 'number' && count > 0 ? count : 0;
    } catch (raw) {
      return 0;
    }
  }

  /**
   * 看文件是不是 zip（按魔数 `PK\x03\x04`，不看扩展名）。
   * 上游 `unArchiveFile/unrarFile/un7zFile` 都走同一个按内容判格式的解压器，
   * 所以「.rar 扩展名但其实是 zip」这种源也能解开。
   */
  static looksLikeZip(path: string): boolean {
    try {
      const head: Uint8Array = FileUtils.isInited() ? ZipNative.headBytes(path) : new Uint8Array(0);
      if (head.length < 4) {
        return false;
      }
      return head[0] === 0x50 && head[1] === 0x4B && head[2] === 0x03 && head[3] === 0x04;
    } catch (raw) {
      return false;
    }
  }

  private static headBytes(path: string): Uint8Array {
    try {
      const stat: ESObject = fileIo.statSync(path) as ESObject;
      const size: number = stat.size as number;
      if (size < 4) {
        return new Uint8Array(0);
      }
      const file: ESObject = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY) as ESObject;
      try {
        const buf: ArrayBuffer = new ArrayBuffer(4);
        fileIo.readSync(file.fd as number, buf);
        return new Uint8Array(buf);
      } finally {
        try {
          fileIo.closeSync(file as ESObject);
        } catch (raw2) {
          // 忽略
        }
      }
    } catch (raw) {
      return new Uint8Array(0);
    }
  }

  /** 包里第一个符合后缀的条目（书源常见诉求：包里就一个 txt/一张图） */
  static firstEntryOf(zipPath: string, suffixes: string[]): string {
    const names: string[] = ZipNative.list(zipPath);
    for (let i = 0; i < names.length; i++) {
      const lower: string = names[i].toLowerCase();
      for (let j = 0; j < suffixes.length; j++) {
        if (lower.endsWith(suffixes[j])) {
          return names[i];
        }
      }
    }
    return '';
  }
}
