/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/TranslationCache.kt（888 字节）
 *
 * ⚠️ 上游**没有 @Entity**（只有 @Keep）：分块级翻译缓存不落 Room，
 * 而是写进每本书每章每个目标语言一个 `.chunks.jsonl` 文件（一行一条记录）。
 * 本仓库的 data/db/Schema.ets 里同样**没有对应表**（已逐表核对：表名清单与建表 DDL 均无
 * translation_cache 之类的表）—— 所以本类**只作 DTO**，不要为它建表。
 *
 * 谁在用它：
 *   · translate/TranslateCache.ets 是**内存 LRU 实现**（阅读器一次只翻一章，够用）；
 *     需要跨进程/跨会话续翻时，用它导出的 JSON 快照落文件，本类就是那一行的强类型形状。
 *   · 文件路径里已经含 bookUrl / chapterIndex / targetLanguage，
 *     所以记录内**只需要 chunkIndex 当键**（上游注释原话：「chunkIndex is the key」）。
 *
 * 差异（逐条对照 Kotlin）：
 *   · `@Keep data class` → 普通 class，无参 + 字段全默认值（构造后逐字段赋值）
 *   · `translatedChunkContent: String?` / `errorMessage: String?` → `string`，
 *     '' ≡ Kotlin null（未翻译 / 无错误信息）。**不用 undefined**：JSONL 里这两个键要么有字符串、
 *     要么写 null，用 '' 能让写出侧统一（不会因为字段缺失被 JSON.stringify 吞掉）
 *   · `originalContentHash: String` 必填：原文变了，同 chunkIndex 的旧译文就作废
 *   · Kotlin 的 `isSuccess/isFailed/isPending` 派生属性 → 同名方法（ArkTS 无属性 getter 简写）
 *   · `xxxToJson()` + `static xxxFromJson()`：JSONL 单行读写（写一行 = toJson + '\n'）
 *
 * 本文件零 import。
 */

// ═══════════════════════ 状态（status 列） ═══════════════════════

/** 待翻译（占位已写，还没发起请求） */
export const TRANSLATION_CACHE_STATUS_PENDING: number = 0;
/** 翻译中（进程意外退出会残留这个状态，加载时视同待翻译重试） */
export const TRANSLATION_CACHE_STATUS_TRANSLATING: number = 1;
/** 翻译成功 */
export const TRANSLATION_CACHE_STATUS_SUCCESS: number = 2;
/** 翻译失败（errorMessage 有内容） */
export const TRANSLATION_CACHE_STATUS_FAILED: number = 3;

/** 从 JSON 对象里取字符串；缺失/类型不符返回 '' */
function readStr(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  return typeof v === 'string' ? v as string : '';
}

/** 取数值；缺失/类型不符返回 def */
function readNum(obj: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = obj[key];
  return typeof v === 'number' ? v as number : def;
}

/**
 * 分块翻译缓存记录（**DTO，无表**）。
 */
export class TranslationCache {
  /** 块序号（在同一章 + 同一目标语言的文件里唯一，即本记录的键） */
  chunkIndex: number = 0;

  /** 原文分块内容 */
  originalChunkContent: string = '';

  /** 译文分块内容；'' = 还没翻出来（≡ Kotlin null） */
  translatedChunkContent: string = '';

  /** 状态，见 TRANSLATION_CACHE_STATUS_* */
  status: number = TRANSLATION_CACHE_STATUS_PENDING;

  /** 失败原因；'' = 无错误（≡ Kotlin null） */
  errorMessage: string = '';

  /** 原文哈希：原文变了要重翻（同 chunkIndex 也不能复用旧译文） */
  originalContentHash: string = '';

  /** 提供译文的引擎标识（如 'openai:gpt-4o-mini'、'microsoft'），便于排查质量问题 */
  provider: string = '';

  /** 是否已有译文 */
  isSuccess(): boolean {
    return this.status === TRANSLATION_CACHE_STATUS_SUCCESS;
  }

  /** 是否失败 */
  isFailed(): boolean {
    return this.status === TRANSLATION_CACHE_STATUS_FAILED;
  }

  /** 是否待翻译 */
  isPending(): boolean {
    return this.status === TRANSLATION_CACHE_STATUS_PENDING;
  }

  /**
   * 是否还需要发起翻译。
   * 「翻译中」也算需要：上次跑到一半退出的残留行，重进阅读器要重试。
   */
  needsTranslate(): boolean {
    return this.status === TRANSLATION_CACHE_STATUS_PENDING
      || this.status === TRANSLATION_CACHE_STATUS_TRANSLATING;
  }

  /** 原文是否与记录时一致（原文变了就得重翻） */
  matchOriginal(hash: string): boolean {
    return this.originalContentHash === hash;
  }

  /** 标成功 */
  markSuccess(translated: string, provider: string): void {
    this.translatedChunkContent = translated;
    this.status = TRANSLATION_CACHE_STATUS_SUCCESS;
    this.errorMessage = '';
    this.provider = provider;
  }

  /** 标失败（保留原文与哈希，下次重试只需要重发请求） */
  markFailed(message: string): void {
    this.status = TRANSLATION_CACHE_STATUS_FAILED;
    this.errorMessage = message;
  }

  /** 序列化成一行 JSONL */
  translationCacheToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static translationCacheFromJson(json: string): TranslationCache | null {
    if (json.length === 0) {
      return null;
    }
    let obj: Record<string, ESObject>;
    try {
      obj = JSON.parse(json) as Record<string, ESObject>;
    } catch (e) {
      return null;
    }
    if (obj === null || obj === undefined) {
      return null;
    }
    const c = new TranslationCache();
    c.chunkIndex = readNum(obj, 'chunkIndex', 0);
    c.originalChunkContent = readStr(obj, 'originalChunkContent');
    c.translatedChunkContent = readStr(obj, 'translatedChunkContent');
    c.status = readNum(obj, 'status', TRANSLATION_CACHE_STATUS_PENDING);
    c.errorMessage = readStr(obj, 'errorMessage');
    c.originalContentHash = readStr(obj, 'originalContentHash');
    c.provider = readStr(obj, 'provider');
    return c;
  }

  /**
   * 解析整个 .chunks.jsonl（一行一条；空行跳过，坏行跳过不整体失败）。
   * 同一 chunkIndex 出现多次时**后者覆盖前者**（JSONL 追加写 + 更新会留重复行）。
   */
  static translationCacheListFromJsonl(text: string): TranslationCache[] {
    const byIndex = new Map<number, TranslationCache>();
    const lines: string[] = text.split('\n');
    for (let i: number = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();
      if (line.length === 0) {
        continue;
      }
      const one: TranslationCache | null = TranslationCache.translationCacheFromJson(line);
      if (one !== null) {
        byIndex.set(one.chunkIndex, one);
      }
    }
    const out: TranslationCache[] = [];
    byIndex.forEach((v: TranslationCache) => {
      out.push(v);
    });
    out.sort((a: TranslationCache, b: TranslationCache) => a.chunkIndex - b.chunkIndex);
    return out;
  }
}
