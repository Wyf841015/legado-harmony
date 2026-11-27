/**
 * 翻译段落缓存：段落哈希 → 译文
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/data/entities/TranslationCache.kt
 *     （上游把「分块缓存」落库：chunkIndex / chunkContentHash / translatedChunkContent / status）
 *   · app/src/main/java/io/legado/app/data/repository/TranslationCacheRepositoryImpl.kt
 *     （上游按 contentHash + chunkIndex 取/存；这里按段落文本哈希取/存）
 *
 * 差异（都是「在没有 DB 依赖的纯逻辑层」该有的收窄）：
 *   1. 存储介质：上游 Room 表 → 本文件是**内存 LRU + 可序列化快照**。
 *      落库由 data/ 层负责（TranslateCache.toJson() / fromJson() 是给它用的接口），
 *      本文件不碰 relationalStore，因此可以被 .compiler 完整类型检查，也能在 Node 里跑断言。
 *   2. 哈希：上游用 MD5（java.security.MessageDigest）→ 这里用 **纯 TS 的 FNV-1a 32 位双通道**。
 *      原因不是偷懒，是三条硬约束：
 *        · utils/Codec.md5 依赖 @kit.CryptoArchitectureKit，转译到 Node 后无法求值 → 断言写不出来
 *        · 缓存键只是「段落文本 → 译文」的索引，不需要密码学强度
 *        · 双通道（FNV-1a + djb2-xor，各 32 位）拼成 16 位 hex，碰撞概率对几千段正文可忽略
 *      为了把「万一碰撞」的代价降到零，条目里同时存了 srcLength，命中时比对长度不吃亏。
 *   3. 键包含 (from, to)：同一段原文翻成不同目标语言是不同缓存项（上游靠目录名区分语言）。
 *   4. 容量：上游不限（DB 长期增长）；这里 LRU 上限默认 2000 条，
 *      避免长章节连续翻译把内存吃穿（阅读器一次只翻一章，2000 段 ≈ 3~5 章）。
 *
 * 不变式（测试逐条断言）：
 *   · get() 命中后 size() 不变（不会因为读而膨胀），且该条目变成「最新」
 *   · put() 后 size() ≤ maxEntries（超了按 LRU 淘汰，淘汰数落在 stats().evictions）
 *   · toJson() → fromJson() 往返后，所有 (text, from, to) → 译文 的映射保持不变
 *   · 空串段落不入缓存（put('') 是 no-op），避免把「没翻」当成「翻成空」
 */

/** LRU 默认容量（条） */
export const TRANSLATE_CACHE_DEFAULT_MAX_ENTRIES: number = 2000;

/** 序列化格式版本号：以后改字段时靠它判断要不要丢弃旧快照 */
export const TRANSLATE_CACHE_JSON_VERSION: number = 1;

/** 单条缓存记录 */
export class CacheEntry {
  /** 完整键 = srcHash|from|to */
  key: string = '';
  /** 原文哈希（16 位 hex） */
  srcHash: string = '';
  /** 原文长度（UTF-16 码元）；与哈希一起构成「同一段」的判定，抵消碰撞风险 */
  srcLength: number = 0;
  /** 源语言 / 目标语言 */
  from: string = '';
  to: string = '';
  /** 译文 */
  translated: string = '';
  /** 命中次数（统计「缓存省了多少次请求」） */
  hits: number = 0;
  /** 首次写入时间（ms） */
  savedAt: number = 0;
  /** 最后一次使用时间（ms），LRU 语义上的「新旧」 */
  usedAt: number = 0;

  constructor() {
  }

  /** 命中一次 */
  touch(): void {
    this.hits++;
    this.usedAt = Date.now();
  }
}

/** 缓存统计快照 */
export interface TranslateCacheStats {
  size: number;
  maxEntries: number;
  /** 读命中次数（get 返回非 null） */
  hits: number;
  /** 读未命中次数 */
  misses: number;
  /** 因容量淘汰掉的条目数 */
  evictions: number;
  /** 累计写入次数（覆盖写也算一次） */
  puts: number;
}

/* ══════════════════════════ 哈希（纯 TS，可转译断言） ══════════════════════════ */

/** 32 位 → 8 位小写 hex */
function hex8(value: number): string {
  const text: string = (value >>> 0).toString(16);
  let pad: string = '';
  for (let i = text.length; i < 8; i++) {
    pad += '0';
  }
  return pad + text;
}

/**
 * 段落哈希：FNV-1a 32 位 + djb2-xor 32 位，拼成 16 位 hex。
 *
 * FNV-1a 的乘法写成 `h += (h<<1)+(h<<4)+(h<<7)+(h<<8)+(h<<24)`，
 * 展开正好是 h * 16777619（2^24+2^8+0x93），避免 Math.imul 的平台差异。
 * 长度也折进去，保证 'ab' 与 'ba' / '' 与 ' ' 不会撞在一起。
 */
export function hashText(text: string): string {
  let h1: number = 0x811c9dc5;
  let h2: number = 5381;
  const len: number = text.length;
  for (let i = 0; i < len; i++) {
    const c: number = text.charCodeAt(i);
    h1 = (h1 ^ c) >>> 0;
    h1 = (h1 + ((h1 << 1) + (h1 << 4) + (h1 << 7) + (h1 << 8) + (h1 << 24))) >>> 0;
    h2 = ((((h2 << 5) + h2) >>> 0) ^ c) >>> 0;
  }
  h2 = ((((h2 << 5) + h2) >>> 0) ^ len) >>> 0;
  return hex8(h1) + hex8(h2);
}

/** 缓存键：哈希 + 语言对。'|' 不在 hash 的字符集里，拼起来不会歧义 */
export function cacheKeyOf(text: string, from: string, to: string): string {
  return hashText(text) + '|' + from + '|' + to;
}

/* ══════════════════════════ 缓存本体 ══════════════════════════ */

/**
 * 段落级翻译缓存（LRU）。
 *
 * 用 Map 的插入顺序当 LRU 链：命中就 delete + set 挪到队尾，淘汰时取队首。
 * 不另建链表，是因为 ArkTS 里手写双向链表换来的只有常数因子，还多一处可能写错的地方。
 */
export class TranslateCache {
  private entries: Map<string, CacheEntry> = new Map<string, CacheEntry>();
  private maxEntriesValue: number;
  private hits: number = 0;
  private misses: number = 0;
  private evictions: number = 0;
  private puts: number = 0;

  constructor(maxEntries: number = TRANSLATE_CACHE_DEFAULT_MAX_ENTRIES) {
    this.maxEntriesValue = maxEntries > 0 ? Math.floor(maxEntries) : 1;
  }

  /** 容量上限 */
  get maxEntries(): number {
    return this.maxEntriesValue;
  }

  /** 当前条目数 */
  get size(): number {
    return this.entries.size;
  }

  /** 调容量（缩容立即淘汰多余的旧条目） */
  setMaxEntries(maxEntries: number): void {
    this.maxEntriesValue = maxEntries > 0 ? Math.floor(maxEntries) : 1;
    this.evictToCapacity();
  }

  /**
   * 取译文。
   * @returns 命中返回译文；未命中返回 null（**不要**用空串表示未命中：空译文是非法值）
   */
  get(text: string, from: string, to: string): string | null {
    const key: string = cacheKeyOf(text, from, to);
    const entry: CacheEntry | undefined = this.entries.get(key);
    if (entry === undefined || entry.srcLength !== text.length) {
      this.misses++;
      return null;
    }
    entry.touch();
    // 挪到队尾 = 最近使用
    this.entries.delete(key);
    this.entries.set(key, entry);
    this.hits++;
    return entry.translated;
  }

  /** 是否命中（不改变统计，也不影响 LRU 顺序；给「要不要发请求」的预判用） */
  has(text: string, from: string, to: string): boolean {
    const entry: CacheEntry | undefined = this.entries.get(cacheKeyOf(text, from, to));
    return entry !== undefined && entry.srcLength === text.length;
  }

  /**
   * 写入译文。空原文 / 空译文都是 no-op（翻成空串等于丢内容，不缓存）。
   * @returns true = 真的写入了
   */
  put(text: string, translated: string, from: string, to: string): boolean {
    if (text.length === 0 || translated.length === 0) {
      return false;
    }
    const key: string = cacheKeyOf(text, from, to);
    const now: number = Date.now();
    const exist: CacheEntry | undefined = this.entries.get(key);
    if (exist !== undefined) {
      exist.translated = translated;
      exist.srcLength = text.length;
      exist.usedAt = now;
      // 覆盖写也要挪队尾，否则「刚更新的条目」会被当成最旧的淘汰
      this.entries.delete(key);
      this.entries.set(key, exist);
      this.puts++;
      return true;
    }
    const entry: CacheEntry = new CacheEntry();
    entry.key = key;
    entry.srcHash = hashText(text);
    entry.srcLength = text.length;
    entry.from = from;
    entry.to = to;
    entry.translated = translated;
    entry.savedAt = now;
    entry.usedAt = now;
    this.entries.set(key, entry);
    this.puts++;
    this.evictToCapacity();
    return true;
  }

  /** 删掉一条 */
  remove(text: string, from: string, to: string): boolean {
    return this.entries.delete(cacheKeyOf(text, from, to));
  }

  /** 清空（统计计数一并归零：调用方通常是「换书了」，旧计数没有意义） */
  clear(): void {
    this.entries.clear();
    this.hits = 0;
    this.misses = 0;
    this.evictions = 0;
    this.puts = 0;
  }

  /** 命中率（0~1；没有读操作时为 0） */
  hitRate(): number {
    const total: number = this.hits + this.misses;
    return total === 0 ? 0 : this.hits / total;
  }

  stats(): TranslateCacheStats {
    const s: TranslateCacheStats = {
      size: this.entries.size,
      maxEntries: this.maxEntriesValue,
      hits: this.hits,
      misses: this.misses,
      evictions: this.evictions,
      puts: this.puts
    };
    return s;
  }

  /** 现有条目（按 LRU 顺序，旧 → 新）；给落库层批量写用 */
  entryList(): CacheEntry[] {
    const out: CacheEntry[] = [];
    this.entries.forEach((entry: CacheEntry) => {
      out.push(entry);
    });
    return out;
  }

  /** 序列化成 JSON 快照（字段名短，但保留可读性） */
  toJson(): string {
    const items: CacheEntry[] = this.entryList();
    return JSON.stringify(items);
  }

  /**
   * 从 JSON 快照恢复。坏数据一律**当空缓存**处理，不抛：
   * 缓存是加速手段，读坏了让它自己重建，比让阅读器启动失败强。
   */
  static fromJson(json: string, maxEntries: number = TRANSLATE_CACHE_DEFAULT_MAX_ENTRIES): TranslateCache {
    const cache: TranslateCache = new TranslateCache(maxEntries);
    if (json.length === 0) {
      return cache;
    }
    let parsed: ESObject = null;
    try {
      parsed = JSON.parse(json) as ESObject;
    } catch (e) {
      return cache;
    }
    if (parsed === null || parsed === undefined) {
      return cache;
    }
    const items: ESObject[] = parsed as ESObject[];
    if (!Array.isArray(items)) {
      return cache;
    }
    for (let i = 0; i < items.length; i++) {
      const raw: ESObject = items[i];
      if (raw === null || raw === undefined) {
        continue;
      }
      const rec: Record<string, ESObject> = raw as Record<string, ESObject>;
      const key: ESObject = rec.key;
      const translated: ESObject = rec.translated;
      if (typeof key !== 'string' || typeof translated !== 'string') {
        continue;
      }
      const entry: CacheEntry = new CacheEntry();
      entry.key = key as string;
      entry.translated = translated as string;
      const hash: ESObject = rec.srcHash;
      entry.srcHash = typeof hash === 'string' ? hash as string : '';
      const srcLen: ESObject = rec.srcLength;
      entry.srcLength = typeof srcLen === 'number' ? srcLen as number : 0;
      const from: ESObject = rec.from;
      entry.from = typeof from === 'string' ? from as string : '';
      const to: ESObject = rec.to;
      entry.to = typeof to === 'string' ? to as string : '';
      const hits: ESObject = rec.hits;
      entry.hits = typeof hits === 'number' ? hits as number : 0;
      const saved: ESObject = rec.savedAt;
      entry.savedAt = typeof saved === 'number' ? saved as number : 0;
      const used: ESObject = rec.usedAt;
      entry.usedAt = typeof used === 'number' ? used as number : entry.savedAt;
      if (entry.key.length === 0 || entry.translated.length === 0) {
        continue;
      }
      cache.entries.set(entry.key, entry);
    }
    cache.evictToCapacity();
    return cache;
  }

  /** 按 LRU 淘汰到容量以内 */
  private evictToCapacity(): void {
    while (this.entries.size > this.maxEntriesValue) {
      // Map 迭代顺序 = 插入顺序，队首就是最久未用
      const first: IteratorResult<string> = this.entries.keys().next();
      if (first.done === true || first.value === undefined) {
        return;
      }
      this.entries.delete(first.value);
      this.evictions++;
    }
  }
}
