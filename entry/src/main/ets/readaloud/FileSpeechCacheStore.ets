/**
 * 迁移自 legado: app/src/main/java/io/legado/app/help/readaloud/（合成音频的临时文件管理）
 *
 * 与 Kotlin 侧的差异：
 *   1. 目录布局照抄本工程的 ChapterCache.ets：`<filesDir>/read_aloud_cache/<前2位>/<key>.audio`。
 *      分片目录让单目录文件数从 O(总句数) 降到 O(总句数/256)，清理时也能按分片删。
 *   2. 写入走「先写 .tmp 再 rename」：进程被杀不会留下半截音频（半截音频播出来是
 *      一声爆音，比没缓存难查得多）。
 *   3. 读失败一律返回 null 而不是抛：缓存只是加速手段，缓存层的问题不该让朗读中断。
 *   4. 本文件是**文件系统实现**，所以 import FileUtils / Codec（会拉 @kit.CoreFileKit /
 *      @kit.CryptoArchitectureKit）。key 计算在 SpeechCache.ets 里，与这里无关。
 *
 * 真机外无法验证的部分（明确声明）：文件的真实读写、rename 原子性、目录权限。
 * 这些只能在设备上测；本文件只保证逻辑分支与类型正确。
 */

import { FileUtils, BY_NAME_ASC } from '../utils/FileUtils';
import { Codec } from '../utils/Codec';
import {
  SPEECH_CACHE_FILE_SUFFIX,
  SPEECH_CACHE_ROOT_DIR,
  SpeechCache,
  SpeechCacheStore,
  SpeechHasher,
  MemorySpeechCacheStore,
} from './SpeechCache';

/** 相对路径分隔符（与 SpeechCache.relativePath 保持一致） */
const SEP: string = '/';

/** 递归列举的最大深度：root/分片/文件 = 2 层，留 3 层余量 */
const LIST_MAX_DEPTH: number = 3;

/** 文件后缀（listFiles 要的是不带点的扩展名） */
const AUDIO_EXT: string = SPEECH_CACHE_FILE_SUFFIX.charAt(0) === '.'
  ? SPEECH_CACHE_FILE_SUFFIX.substring(1) : SPEECH_CACHE_FILE_SUFFIX;

/**
 * MD5 哈希器（走 utils/Codec 的 cryptoFramework 通路）。
 *
 * 什么时候需要它：缓存目录被用户手动同步/合并过（网盘、备份还原）时，
 * FNV 的 64 位理论上仍可能撞车，MD5 的 128 位不会。默认仍用 FNV —— 它没有原生依赖，
 * 且进程内每句只算一次，不值得为抗碰撞付 Md 实例化的开销。
 */
export class Md5SpeechHasher implements SpeechHasher {
  hash(text: string): string {
    return Codec.md5(text);
  }
}

/**
 * 文件系统缓存后端。
 *
 * 所有方法接收**相对路径**（相对 `baseDir`），由 SpeechCache 统一生成；
 * 内部转成绝对路径再操作，绝不把绝对路径漏给上层（换根目录时上层无感）。
 */
export class FileSpeechCacheStore implements SpeechCacheStore {
  private baseDir: string;

  constructor(baseDir?: string) {
    if (baseDir !== undefined && baseDir.length > 0) {
      this.baseDir = baseDir;
    } else {
      this.baseDir = FileUtils.getPath(FileUtils.filesDir(), [SPEECH_CACHE_ROOT_DIR]);
    }
  }

  /** 绝对根目录（清理整目录、打日志用） */
  base(): string {
    return this.baseDir;
  }

  /** 相对路径 → 绝对路径 */
  absolute(relativePath: string): string {
    const parts: string[] = relativePath.split(SEP);
    const clean: string[] = [];
    for (let i: number = 0; i < parts.length; i++) {
      const p: string = parts[i];
      if (p.length > 0 && p !== '.') {
        clean.push(p);
      }
    }
    return FileUtils.getPath(this.baseDir, clean);
  }

  async read(relativePath: string): Promise<Uint8Array | null> {
    const path: string = this.absolute(relativePath);
    try {
      const exists: boolean = await FileUtils.exist(path);
      if (!exists) {
        return null;
      }
      const bytes: Uint8Array = await FileUtils.readBytes(path);
      return bytes.length === 0 ? null : bytes;
    } catch (e) {
      return null;
    }
  }

  async write(relativePath: string, data: Uint8Array): Promise<void> {
    const path: string = this.absolute(relativePath);
    const lastSep: number = relativePath.lastIndexOf(SEP);
    if (lastSep > 0) {
      await FileUtils.makeDirs(this.absolute(relativePath.substring(0, lastSep)));
    }
    const tempPath: string = path + '.tmp';
    const written: boolean = await FileUtils.writeBytes(tempPath, data);
    if (!written) {
      throw new Error(`写朗读缓存失败: ${tempPath}`);
    }
    const renamed: boolean = await FileUtils.rename(tempPath, path);
    if (!renamed) {
      // rename 失败（目标已存在且平台不允许覆盖等）：就地写一次再删临时文件
      const ok: boolean = await FileUtils.writeBytes(path, data);
      await FileUtils.deletePath(tempPath, true);
      if (!ok) {
        throw new Error(`写朗读缓存失败: ${path}`);
      }
    }
  }

  async remove(relativePath: string): Promise<boolean> {
    const path: string = this.absolute(relativePath);
    try {
      return await FileUtils.deletePath(path, true);
    } catch (e) {
      return false;
    }
  }

  /** 递归列出 root 下的全部缓存文件，返回**相对**路径 */
  async list(relativeDir: string): Promise<string[]> {
    const dir: string = relativeDir.length === 0 ? this.baseDir : this.absolute(relativeDir);
    const out: string[] = [];
    await this.collect(dir, 0, out);
    return out;
  }

  private async collect(dir: string, depth: number, out: string[]): Promise<void> {
    if (depth > LIST_MAX_DEPTH) {
      return;
    }
    const files: string[] = await FileUtils.listFiles(dir, [AUDIO_EXT], BY_NAME_ASC);
    for (let i: number = 0; i < files.length; i++) {
      out.push(this.toRelative(files[i]));
    }
    const dirs: string[] = await FileUtils.listDirs(dir, null, BY_NAME_ASC);
    for (let i: number = 0; i < dirs.length; i++) {
      await this.collect(dirs[i], depth + 1, out);
    }
  }

  /** 绝对路径 → 相对 baseDir 的路径 */
  private toRelative(absolutePath: string): string {
    const prefix: string = this.baseDir.endsWith(SEP) ? this.baseDir : this.baseDir + SEP;
    if (absolutePath.indexOf(prefix) === 0) {
      return absolutePath.substring(prefix.length);
    }
    return absolutePath;
  }
}

/**
 * 装配入口：文件缓存 + FNV 哈希（默认），或内存缓存（预合成/单测）。
 * 上层拿到的是 `SpeechCache`，换后端不用改一行调用代码。
 */
export function createFileSpeechCache(useMd5: boolean = false): SpeechCache {
  const store: SpeechCacheStore = new FileSpeechCacheStore();
  if (useMd5) {
    return new SpeechCache(store, new Md5SpeechHasher());
  }
  return new SpeechCache(store);
}

/** 装配入口：内存缓存（不做磁盘 IO，关掉「保留朗读缓存」时用） */
export function createMemorySpeechCache(): SpeechCache {
  return new SpeechCache(new MemorySpeechCacheStore());
}
