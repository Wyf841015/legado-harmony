/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/help/readaloud/（合成音频的临时文件与复用判断）
 *   · app/src/main/java/io/legado/app/data/entities/ReadAloudAudioDownload.kt
 *     → 「按书 + 章节 + 句序 记音频」的缓存口径（那张表是**预下载**用的，
 *       这里是**播过就留**的运行时缓存，所以不落 DB，直接落文件系统）
 *   · app/src/main/java/io/legado/app/service/ChapterCache.ets（本工程）
 *     → 目录分层、稳定哈希、原子写入的整体套路照抄一份，保持一致
 *
 * 与 Kotlin 侧的差异：
 *   1. legado 的朗读音频缓存以「章节 + 句下标」为 key 存在固定目录里，换引擎/换音色
 *      会命中旧音频（听起来像「设置没生效」）。这里把 **引擎 + 音色 + 倍速** 一起纳入 key，
 *      换任何一项都是新 key —— 宁可多合成一次，也不要放错声音。
 *   2. key 的计算与落盘彻底分开：`SpeechCache` 只算 key/path 并调注入的 `SpeechCacheStore`；
 *      文件系统实现见 FileSpeechCacheStore.ets。好处是 key 规则可以在 Node 里跑断言，
 *      而真机上换实现（内存 / 文件 / 将来的 SQLite blob）不用改调用方。
 *   3. 哈希用 FNV-1a 双通道（16 hex = 64 bit），不用 MD5：缓存 key 只需要「撞车概率够低」，
 *      不需要抗碰撞；FNV 是纯算术，能在没有 cryptoFramework 的环境（Node 断言、单测）跑。
 *      要改用 MD5 只需注入另一个 SpeechHasher，key 规则不变。
 *
 * 本文件零 import（不碰 @kit.*），可被 Node 转译执行。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 缓存目录名（落在调用方给的文件系统根下） */
export const SPEECH_CACHE_ROOT_DIR: string = 'read_aloud_cache';

/** 音频文件后缀；实际编码（mp3/wav/pcm）由引擎决定，缓存层不关心 */
export const SPEECH_CACHE_FILE_SUFFIX: string = '.audio';

/** key 版本号：key 规则一旦改动就加一，旧缓存自然失效（不会放错声音） */
export const SPEECH_CACHE_KEY_VERSION: string = 'v1';

/** 分片目录名长度：key 前 2 位做子目录，单目录文件数从 O(n) 降到 O(n/256) */
export const SPEECH_CACHE_SHARD_LEN: number = 2;

/** 哈希输出长度（16 hex = 64 bit） */
export const SPEECH_CACHE_KEY_LEN: number = 16;

/* ══════════════════════════ 哈希 ══════════════════════════ */

/** 哈希器接口：允许换 MD5/SHA1（真机要抗碰撞时可以换，key 规则不受影响） */
export interface SpeechHasher {
  hash(text: string): string;
}

/**
 * FNV-1a 双通道哈希：两个不同初始值的 32 位 FNV-1a 并行，拼成 16 个 hex 字符。
 *
 * 为什么不是单个 32 位：一次朗读一章 100+ 句，32 位在几万条缓存上有可感知的撞车概率；
 * 64 位（两条独立 32 位链）在同样规模下可以忽略。
 */
export class FnvSpeechHasher implements SpeechHasher {

  static hash(text: string): string {
    let h1: number = 0x811c9dc5; // FNV-1a 32 标准起始值
    let h2: number = 0x01000193; // 与 h1 不同的起始值，保证两条链独立
    const bytes: Uint8Array = FnvSpeechHasher.utf8Bytes(text);
    for (let i: number = 0; i < bytes.length; i++) {
      const b: number = bytes[i];
      h1 = Math.imul(h1 ^ b, 0x01000193) >>> 0;
      h2 = Math.imul(h2 ^ ((b + 0x9e) & 0xff), 0x85ebca6b) >>> 0;
      h2 = (h2 ^ (h2 >>> 13)) >>> 0;
    }
    return FnvSpeechHasher.hex8(h1) + FnvSpeechHasher.hex8(h2);
  }

  hash(text: string): string {
    return FnvSpeechHasher.hash(text);
  }

  /** UTF-8 字节（自实现，保持零依赖） */
  static utf8Bytes(text: string): Uint8Array {
    const out: number[] = [];
    let i: number = 0;
    const n: number = text.length;
    while (i < n) {
      let cp: number = text.charCodeAt(i);
      i++;
      if (cp >= 0xd800 && cp <= 0xdbff && i < n) {
        const low: number = text.charCodeAt(i);
        if (low >= 0xdc00 && low <= 0xdfff) {
          cp = 0x10000 + ((cp - 0xd800) << 10) + (low - 0xdc00);
          i++;
        }
      }
      if (cp < 0x80) {
        out.push(cp);
      } else if (cp < 0x800) {
        out.push(0xc0 | (cp >> 6), 0x80 | (cp & 0x3f));
      } else if (cp < 0x10000) {
        out.push(0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
      } else {
        out.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f),
          0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
      }
    }
    const bytes: Uint8Array = new Uint8Array(out.length);
    for (let k: number = 0; k < out.length; k++) {
      bytes[k] = out[k];
    }
    return bytes;
  }

  /** 32 位整数 → 8 位小写 hex */
  static hex8(value: number): string {
    const table: string = '0123456789abcdef';
    let out: string = '';
    for (let shift: number = 28; shift >= 0; shift -= 4) {
      out += table.charAt((value >>> shift) & 0x0f);
    }
    return out;
  }
}

/* ══════════════════════════ 缓存 key ══════════════════════════ */

/**
 * 一条缓存的定位依据。
 *
 * 必含：书 + 章 + 句 + 引擎 + 音色（任务口径）。
 * 额外含 `speedPercent`：0.8 倍与 1.5 倍合成出来是**不同音频**，不纳入 key 会放错速。
 * `textSignature` 可选（正文改动时旧缓存失效），默认空串表示不参与。
 */
export class SpeechCacheKeySpec {
  bookUrl: string = '';
  /** 章节序号（BookChapter.index） */
  chapterIndex: number = 0;
  /** 段序号（SpeechSegment.index） */
  segmentIndex: number = 0;
  /** 引擎标识（`httpTts:12` / `cloud:abc`） */
  engineKey: string = '';
  /** 音色标识（speakerId / voice name / 空串表示引擎默认） */
  voice: string = '';
  /** 倍速 ×100 的整数（100 = 1.0 倍）；用整数避免浮点格式差异导致 key 抖动 */
  speedPercent: number = 100;
  /** 正文签名（可选，防止正文被替换后复用旧音频） */
  textSignature: string = '';

  constructor(bookUrl: string = '', chapterIndex: number = 0, segmentIndex: number = 0,
    engineKey: string = '', voice: string = '', speedPercent: number = 100,
    textSignature: string = '') {
    this.bookUrl = bookUrl;
    this.chapterIndex = chapterIndex;
    this.segmentIndex = segmentIndex;
    this.engineKey = engineKey;
    this.voice = voice;
    this.speedPercent = speedPercent;
    this.textSignature = textSignature;
  }

  /** 倍速 → 整数百分比（1.5 → 150，四舍五入） */
  static percentOf(multiplier: number): number {
    const m: number = multiplier > 0 ? multiplier : 1;
    return Math.round(m * 100);
  }
}

/**
 * 正文签名：取 FNV 的前 8 位。
 * 用途：正文被替换（换源重下）后旧音频不该再被复用，把它塞进 key 的 textSignature。
 * 只取 8 位是因为它只是「顺手加一层保险」，主键仍是书+章+句+引擎+音色。
 */
export function headSignatureOf(text: string): string {
  return FnvSpeechHasher.hash(text).substring(0, 8);
}

/* ══════════════════════════ 存储接口 ══════════════════════════ */

/**
 * 缓存存储后端。所有 IO 都在这一层，业务侧只认接口。
 * 路径一律是**相对路径**（相对缓存根目录），由 `SpeechCache.relativePath()` 生成。
 */
export interface SpeechCacheStore {
  read(relativePath: string): Promise<Uint8Array | null>;
  write(relativePath: string, data: Uint8Array): Promise<void>;
  remove(relativePath: string): Promise<boolean>;
  /** 列出某个目录下的相对路径（用于统计/清理）；目录不存在返回空数组 */
  list(relativeDir: string): Promise<string[]>;
}

/** 内存存储：单测与「预合成到内存」两用 */
export class MemorySpeechCacheStore implements SpeechCacheStore {
  private files: Map<string, Uint8Array> = new Map<string, Uint8Array>();

  async read(relativePath: string): Promise<Uint8Array | null> {
    const hit: Uint8Array | undefined = this.files.get(relativePath);
    if (hit === undefined) {
      return null;
    }
    const copy: Uint8Array = new Uint8Array(hit.length);
    copy.set(hit);
    return copy;
  }

  async write(relativePath: string, data: Uint8Array): Promise<void> {
    const copy: Uint8Array = new Uint8Array(data.length);
    copy.set(data);
    this.files.set(relativePath, copy);
  }

  async remove(relativePath: string): Promise<boolean> {
    return this.files.delete(relativePath);
  }

  async list(relativeDir: string): Promise<string[]> {
    const prefix: string = relativeDir.length === 0 ? '' : relativeDir + '/';
    const out: string[] = [];
    this.files.forEach((value: Uint8Array, key: string) => {
      if (prefix.length === 0 || key.indexOf(prefix) === 0) {
        out.push(key);
      }
    });
    return out;
  }

  /** 当前条目数（测试用） */
  size(): number {
    return this.files.size;
  }
}

/* ══════════════════════════ 缓存 ══════════════════════════ */

/** 缓存统计（设置页「清理朗读缓存」那一栏要显示） */
export class SpeechCacheStats {
  entries: number = 0;
  /** 字节总数 */
  bytes: number = 0;
  /** 进程内命中次数 */
  hits: number = 0;
  /** 进程内未命中次数 */
  misses: number = 0;

  /** 人类可读的体积（1.2 MB / 340 KB） */
  sizeText(): string {
    const bytes: number = this.bytes;
    if (bytes < 1024) {
      return `${bytes} B`;
    }
    if (bytes < 1024 * 1024) {
      return `${Math.round(bytes / 1024)} KB`;
    }
    return `${(Math.round(bytes / (1024 * 1024) * 10) / 10)} MB`;
  }
}

/**
 * 合成音频缓存：key 计算 + 读写编排。
 *
 * 典型用法（ReadAloudController 里）：
 * ```typescript
 * const hit = await cache.get(spec);
 * if (hit !== null) { return hit; }
 * const audio = await engine.synthesize(text, voice, speed);
 * await cache.put(spec, audio);
 * ```
 */
export class SpeechCache {
  private store: SpeechCacheStore;
  private hasher: SpeechHasher;
  private rootDir: string;
  private hitCount: number = 0;
  private missCount: number = 0;

  constructor(store: SpeechCacheStore, hasher?: SpeechHasher, rootDir?: string) {
    this.store = store;
    this.hasher = hasher === undefined ? new FnvSpeechHasher() : hasher;
    const dir: string = rootDir === undefined || rootDir.length === 0
      ? SPEECH_CACHE_ROOT_DIR : rootDir;
    this.rootDir = dir;
  }

  /* ── key / 路径（纯函数，可断言） ── */

  /**
   * 把 spec 序列化成稳定字符串。
   *
   * 每个字段写成「长度:内容」，这样字段里含分隔符、换行、甚至含另一个字段的原文时
   * 也不会串味（简单的 `a|b` 拼接会让 `bookUrl='x|1'` 与 `bookUrl='x',chapter=1` 撞车）。
   */
  static canonical(spec: SpeechCacheKeySpec): string {
    const fields: string[] = [
      SPEECH_CACHE_KEY_VERSION,
      spec.bookUrl,
      `${spec.chapterIndex}`,
      `${spec.segmentIndex}`,
      spec.engineKey,
      spec.voice,
      `${spec.speedPercent}`,
      spec.textSignature,
    ];
    let out: string = '';
    for (let i: number = 0; i < fields.length; i++) {
      const v: string = fields[i];
      out += `${v.length}:` + v;
    }
    return out;
  }

  /** spec → 16 hex 的缓存 key */
  keyOf(spec: SpeechCacheKeySpec): string {
    return this.hasher.hash(SpeechCache.canonical(spec));
  }

  /** key → 相对路径：`read_aloud_cache/a1/a1b2c3....audio` */
  relativePath(key: string): string {
    const shard: string = key.length >= SPEECH_CACHE_SHARD_LEN
      ? key.substring(0, SPEECH_CACHE_SHARD_LEN) : key;
    return `${this.rootDir}/${shard}/${key}${SPEECH_CACHE_FILE_SUFFIX}`;
  }

  /** 缓存根目录名（清理时按它整目录删） */
  root(): string {
    return this.rootDir;
  }

  /* ── 读写 ── */

  /** 读缓存；未命中返回 null（不抛：缓存坏了等同于没缓存，朗读不能因此中断） */
  async get(spec: SpeechCacheKeySpec): Promise<ArrayBuffer | null> {
    const key: string = this.keyOf(spec);
    const path: string = this.relativePath(key);
    let bytes: Uint8Array | null = null;
    try {
      bytes = await this.store.read(path);
    } catch (e) {
      bytes = null;
    }
    if (bytes === null || bytes.length === 0) {
      this.missCount++;
      return null;
    }
    this.hitCount++;
    const copy: Uint8Array = new Uint8Array(bytes.length);
    copy.set(bytes);
    return copy.buffer;
  }

  /** 写缓存；返回 key（日志里能对上）。写失败不抛 —— 缓存不是朗读的前置条件 */
  async put(spec: SpeechCacheKeySpec, data: ArrayBuffer): Promise<string> {
    const key: string = this.keyOf(spec);
    if (data.byteLength === 0) {
      return key;
    }
    const path: string = this.relativePath(key);
    try {
      await this.store.write(path, new Uint8Array(data));
    } catch (e) {
      // 磁盘满 / 权限问题：丢掉这次缓存即可，下次重新合成
    }
    return key;
  }

  /** 是否存在 */
  async has(spec: SpeechCacheKeySpec): Promise<boolean> {
    const key: string = this.keyOf(spec);
    try {
      const bytes: Uint8Array | null = await this.store.read(this.relativePath(key));
      return bytes !== null && bytes.length > 0;
    } catch (e) {
      return false;
    }
  }

  /** 删一条 */
  async remove(spec: SpeechCacheKeySpec): Promise<boolean> {
    try {
      return await this.store.remove(this.relativePath(this.keyOf(spec)));
    } catch (e) {
      return false;
    }
  }

  /** 清空整个缓存目录，返回删掉的条数 */
  async clear(): Promise<number> {
    let paths: string[] = [];
    try {
      paths = await this.store.list(this.rootDir);
    } catch (e) {
      paths = [];
    }
    let removed: number = 0;
    for (let i: number = 0; i < paths.length; i++) {
      try {
        const okRemoved: boolean = await this.store.remove(paths[i]);
        if (okRemoved) {
          removed++;
        }
      } catch (e) {
        // 单条失败不影响其余
      }
    }
    this.hitCount = 0;
    this.missCount = 0;
    return removed;
  }

  /** 统计（条数 + 体积 + 进程内命中率） */
  async stats(): Promise<SpeechCacheStats> {
    const out: SpeechCacheStats = new SpeechCacheStats();
    out.hits = this.hitCount;
    out.misses = this.missCount;
    let paths: string[] = [];
    try {
      paths = await this.store.list(this.rootDir);
    } catch (e) {
      paths = [];
    }
    out.entries = paths.length;
    let total: number = 0;
    for (let i: number = 0; i < paths.length; i++) {
      try {
        const bytes: Uint8Array | null = await this.store.read(paths[i]);
        if (bytes !== null) {
          total += bytes.length;
        }
      } catch (e) {
        // 统计失败忽略
      }
    }
    out.bytes = total;
    return out;
  }
}
