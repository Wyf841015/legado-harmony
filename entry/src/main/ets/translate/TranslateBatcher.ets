/**
 * 翻译批处理器：长文本切块 → 并发限流 → 失败重试 → 去重 → 拼回
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/domain/model/ContentChunker.kt
 *     → planText()：按段落聚合、超长段落降级按句子切、单块不超上限
 *   · app/src/main/java/io/legado/app/domain/model/PartialTranslationAssembler.kt
 *     → assemblePlan()：按原块顺序拼回，缺译文就用原文
 *   · app/src/main/java/io/legado/app/domain/usecase/TranslateChapterUseCase.kt
 *     → translateText() 的重试循环 + 失败语义
 *
 * 差异（每一处都是为了让逻辑可断言）：
 *   1. 上游 ContentChunker 把多段落**拼成一个 chunk**（3000 字），靠提示词要求模型保持段数。
 *      Google gtx 做不到（上游 GoogleTranslateClient 注释原话：它会重写空白与标点，
 *      调用方必须一次只送一段并自己维护对齐）。所以这里的**切块单位 = 段落**，
 *      多段落不再合并；只有**单个段落本身超上限**时才按句子切成多块（切点落在句末标点后，
 *      实在找不到才硬切）。这样「拼回」是结构上必然正确的，不依赖模型听话。
 *   2. 上游靠 Room 分块表做缓存；这里用 TranslateCache（段落哈希 → 译文）——
 *      同一个 chunk 的原文哈希就是天然缓存键，跨章节重复段（"他说完就走了。"）也能命中。
 *   3. 上游任一 chunk 失败 → 整章失败（`if (result.isFailure) return failure`）。
 *      这里按任务要求做**失败隔离**：失败块保留原文，其余照常翻，结果是 partial 而不是失败。
 *      理由：阅读场景里「翻好 95% + 5% 原文」比「整章空白 + 报错」有用得多。
 *   4. 并发：上游串行（一次一块）；这里用 net/Semaphore 限流（默认 2），
 *      并统计峰值并发，测试可以断言「峰值 ≤ 上限」。
 *   5. 去重：同一次调用内相同段落只请求一次（Map 归并），跨调用靠 TranslateCache。
 *      这两个计数分开统计（dedupeHits / cacheHits），否则调参时看不出收益来自哪层。
 *
 * 不变式（test/translate_batcher_test.js 逐条断言）：
 *   · 拼回结果的行数 / 段落数与原文一致，且段落分隔符（单个 \n 与空行 \n\n）原样保留
 *   · 全部块失败时，拼回结果 === 原文（`\r\n` 归一化后），不丢一个字
 *   · 每个块的待翻文本长度 ≤ 生效上限（配置与引擎上限取小）
 *   · 切点不落在句子中间：正常句子整句一块；只有单句超上限时才降级到逗号/硬切
 *   · 峰值并发 ≤ 配置并发；失败块数与失败段落数一致，失败不影响其他段
 *   · 去重：相同段落只发一次请求；命中缓存的不发请求
 */

import { Semaphore, sleep } from '../net/Semaphore';
import { TranslateCache } from './TranslateCache';
import { TranslateEngine, hasTranslatableText } from './TranslateEngine';
import { SpeechSegment, SpeechSplitter, SpeechSplitterConfig } from '../readaloud/SpeechSplitter';

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 单块默认字符上限（与 GOOGLE_MAX_CHARS_PER_REQUEST 的关系见 TranslateEngine 注释） */
export const DEFAULT_MAX_CHARS_PER_CHUNK: number = 1200;

/** 默认并发（任务要求：默认 2） */
export const DEFAULT_CONCURRENCY: number = 2;

/** 并发硬上限：再大只会更快触发免费接口限流 */
export const MAX_CONCURRENCY_LIMIT: number = 8;

/** 默认重试次数（额外重试，不含首次） */
export const DEFAULT_MAX_RETRIES: number = 2;

/** 退避基数（ms） */
export const DEFAULT_RETRY_BASE_DELAY_MS: number = 300;

/** 退避上限（ms） */
export const DEFAULT_RETRY_MAX_DELAY_MS: number = 4000;

/** 结果里最多保留多少条错误信息（全留会把 out 撑爆） */
export const MAX_ERROR_MESSAGES: number = 5;

/* ══════════════════════════ 切块数据结构 ══════════════════════════ */

/**
 * 原文的一行（段）。
 * `sep` 是这一行**后面**的换行串（"\n" 或 "\n\n" 或 …），原样保留才能无损拼回。
 */
export class SourceLine {
  /** 行内容（不含换行） */
  text: string = '';
  /** 行后分隔符（'\n' 的连续串；最后一行通常是 ''） */
  sep: string = '';

  constructor(text: string = '', sep: string = '') {
    this.text = text;
    this.sep = sep;
  }

  /** 纯空白行（含空串） */
  isBlank(): boolean {
    return this.text.trim().length === 0;
  }

  /** 是否有需要翻译的内容（纯数字/纯符号行不值得发请求） */
  isTranslatable(): boolean {
    return !this.isBlank() && hasTranslatableText(this.text);
  }
}

/**
 * 一个待翻块。
 *
 * 三种区间要分清（拼回的正确性全靠这个区分）：
 *   · `text`  : 送给引擎的文本（已 trim，长度 ≤ 上限）
 *   · `raw`   : 该块在原文里覆盖的**完整**区间（含块尾空白），失败时用它原样补回
 *   · [start,end) : `raw` 在所属行内的位置；同一行的所有块首尾相接，正好盖满整行
 */
export class PlanChunk {
  /** 全局序号（拼回顺序 + 结果表键） */
  id: number = 0;
  /** 所属行下标 */
  lineIndex: number = 0;
  /** 本行内的第几块 */
  partIndex: number = 0;
  /** 本行共切了几块 */
  partCount: number = 1;
  /** 送引擎的文本（trim 后） */
  text: string = '';
  /** 原文区间起点（行内偏移，含空白） */
  start: number = 0;
  /** 原文区间终点（行内偏移，不含） */
  end: number = 0;
  /** 原文区间文本（= 失败时的兜底文本） */
  raw: string = '';

  constructor(id: number = 0, lineIndex: number = 0, partIndex: number = 0, partCount: number = 1,
    text: string = '', start: number = 0, end: number = 0, raw: string = '') {
    this.id = id;
    this.lineIndex = lineIndex;
    this.partIndex = partIndex;
    this.partCount = partCount;
    this.text = text;
    this.start = start;
    this.end = end;
    this.raw = raw;
  }

  /** 送引擎的字符数 */
  length(): number {
    return this.text.length;
  }

  /** 是否跨行首尾（长段落被切成多块时才可能 true） */
  isSplitPart(): boolean {
    return this.partCount > 1;
  }

  describe(): string {
    return `#${this.id} L${this.lineIndex}.${this.partIndex}/${this.partCount} `
      + `[${this.start},${this.end}) ${this.text.length}字`;
  }
}

/** 一次切块计划（纯数据，planText 的产物） */
export class TextPlan {
  /** 归一化（\r\n → \n）后的原文 */
  original: string = '';
  /** 原文结构：行 + 分隔符 */
  lines: SourceLine[] = [];
  /** 待翻块（按行序、段内序排列） */
  chunks: PlanChunk[] = [];
  /** 本次生效的单块上限 */
  maxCharsPerChunk: number = 0;

  /** 需要真正发请求的「不同文本」的最低数量（去重的理论上界） */
  distinctTextCount(): number {
    const seen: Map<string, number> = new Map<string, number>();
    for (let i = 0; i < this.chunks.length; i++) {
      seen.set(this.chunks[i].text, 1);
    }
    return seen.size;
  }

  /** 被切开的行数（partCount > 1 的行） */
  splitLineCount(): number {
    const seen: Map<number, number> = new Map<number, number>();
    for (let i = 0; i < this.chunks.length; i++) {
      const c: PlanChunk = this.chunks[i];
      if (c.partCount > 1) {
        seen.set(c.lineIndex, 1);
      }
    }
    return seen.size;
  }
}

/** 单块翻译结果（ok=false 时 text 是原文） */
export interface ChunkOutput {
  text: string;
  ok: boolean;
}

/** 批处理配置 */
export class BatchConfig {
  /** 单块字符上限（还会与引擎的 maxCharsPerRequest 取小） */
  maxCharsPerChunk: number = DEFAULT_MAX_CHARS_PER_CHUNK;
  /** 并发上限 */
  concurrency: number = DEFAULT_CONCURRENCY;
  /** 额外重试次数（0 = 只试一次） */
  maxRetries: number = DEFAULT_MAX_RETRIES;
  /** 退避基数（ms） */
  retryBaseDelayMs: number = DEFAULT_RETRY_BASE_DELAY_MS;
  /** 退避上限（ms） */
  retryMaxDelayMs: number = DEFAULT_RETRY_MAX_DELAY_MS;

  clone(): BatchConfig {
    const c: BatchConfig = new BatchConfig();
    c.maxCharsPerChunk = this.maxCharsPerChunk;
    c.concurrency = this.concurrency;
    c.maxRetries = this.maxRetries;
    c.retryBaseDelayMs = this.retryBaseDelayMs;
    c.retryMaxDelayMs = this.retryMaxDelayMs;
    return c;
  }

  /** 生效并发（钳到 [1, MAX_CONCURRENCY_LIMIT]） */
  effectiveConcurrency(): number {
    const n: number = Math.floor(this.concurrency);
    if (!(n > 0)) {
      return 1;
    }
    return n > MAX_CONCURRENCY_LIMIT ? MAX_CONCURRENCY_LIMIT : n;
  }

  /** 生效单块上限（<= 0 回落默认） */
  effectiveMaxChars(): number {
    const n: number = Math.floor(this.maxCharsPerChunk);
    return n > 0 ? n : DEFAULT_MAX_CHARS_PER_CHUNK;
  }

  /** 第 attempt 次重试前等多久（指数退避，封顶 retryMaxDelayMs） */
  backoffDelay(attempt: number): number {
    const base: number = this.retryBaseDelayMs > 0 ? this.retryBaseDelayMs : 0;
    const cap: number = this.retryMaxDelayMs > 0 ? this.retryMaxDelayMs : DEFAULT_RETRY_MAX_DELAY_MS;
    if (base === 0) {
      return 0;
    }
    let delay: number = base;
    for (let i = 1; i < attempt; i++) {
      delay = delay * 2;
      if (delay >= cap) {
        return cap;
      }
    }
    return delay > cap ? cap : delay;
  }
}

/** 一次批处理的结果 */
export interface TranslateOutcome {
  /** 拼回后的文本（结构与原文一致） */
  text: string;
  /** 引擎名 */
  engine: string;
  from: string;
  to: string;
  /** 行数（与原文一致） */
  lineCount: number;
  /** 段落数（非空白行，与原文一致） */
  paragraphCount: number;
  /** 切出的块数（含重复段落） */
  totalChunks: number;
  /** 不同文本数（去重后应发的请求数上界） */
  uniqueTexts: number;
  /** 实际发出的请求次数（含重试） */
  requestCount: number;
  /** 重试次数 */
  retryCount: number;
  /** 因「本次调用内文本重复」而省掉的块数 */
  dedupeHits: number;
  /** 因「命中 TranslateCache」而省掉的块数 */
  cacheHits: number;
  /** 最终失败的块数（这些块保留原文） */
  failedChunks: number;
  /** 是否有失败块 */
  partial: boolean;
  /** 峰值并发 */
  peakConcurrency: number;
  /** 耗时（ms） */
  elapsedMs: number;
  /** 错误摘要（去重、最多 MAX_ERROR_MESSAGES 条） */
  errors: string[];
}

/* ══════════════════════════ 纯函数：切块 / 拼回 ══════════════════════════ */

/** `\r\n` / `\r` 一律归一成 `\n`（上游 ContentChunker 同样只处理 `\r\n`） */
export function normalizeNewlines(text: string): string {
  return text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
}

/**
 * 拆行 + 保留分隔符。不变式：`lines.map(l => l.text + l.sep).join('') === normalized`。
 * 空行不会变成独立的 line，而是并进上一行的 sep（"a\n\nb" → ["a"|"\n\n", "b"|""]），
 * 这样段落数 = lines 数量，语义与「段落」一致。
 */
export function splitLines(normalized: string): SourceLine[] {
  const out: SourceLine[] = [];
  const len: number = normalized.length;
  let i: number = 0;
  while (i < len) {
    const nl: number = normalized.indexOf('\n', i);
    if (nl < 0) {
      out.push(new SourceLine(normalized.substring(i), ''));
      break;
    }
    let j: number = nl;
    while (j < len && normalized.charAt(j) === '\n') {
      j++;
    }
    out.push(new SourceLine(normalized.substring(i, nl), normalized.substring(nl, j)));
    i = j;
  }
  return out;
}

/** 行数（等价于「\n 数 + 1」，空文本为 0） */
export function countLines(text: string): number {
  return splitLines(normalizeNewlines(text)).length;
}

/** 段落数 = 非空白行数（空行只是分隔符） */
export function countParagraphs(text: string): number {
  const lines: SourceLine[] = splitLines(normalizeNewlines(text));
  let n: number = 0;
  for (let i = 0; i < lines.length; i++) {
    if (!lines[i].isBlank()) {
      n++;
    }
  }
  return n;
}

/**
 * 一行内的一个区间（行内偏移，已去掉首尾空白）
 */
export class LineSpan {
  start: number = 0;
  end: number = 0;

  constructor(start: number = 0, end: number = 0) {
    this.start = start;
    this.end = end;
  }

  length(): number {
    return this.end - this.start;
  }
}

/**
 * 把「一行」切成一串 [start,end) 区间（行内偏移，已 trim）。
 *
 * 关键取舍：**只有整行超上限时才切**。一行放得下就整行一块 ——
 * 否则 5 句的短段会变成 5 次请求，白白多烧 4 倍配额（还可能触发免费接口限流）。
 * 真需要切时复用 readaloud/SpeechSplitter：它是零 import 的纯函数集合，
 * 已覆盖括号内不断句、小数/缩写/域名不拆、省略号不拆、引号收尾归本句等 5 类误切保护，
 * 也有现成断言。绝不为了「翻译用」再抄第二份切句实现（两份迟早不一致）。
 */
export function splitLineIntoSpans(line: string, limit: number): LineSpan[] {
  const out: LineSpan[] = [];
  if (line.length === 0) {
    return out;
  }
  if (line.length <= limit) {
    let s: number = 0;
    let e: number = line.length;
    while (s < e && isSpaceChar(line.charAt(s))) {
      s++;
    }
    while (e > s && isSpaceChar(line.charAt(e - 1))) {
      e--;
    }
    if (e > s) {
      out.push(new LineSpan(s, e));
    }
    return out;
  }
  const cfg: SpeechSplitterConfig = new SpeechSplitterConfig();
  cfg.maxSegmentLength = limit;
  cfg.hardCutLength = limit;
  const segs: SpeechSegment[] = SpeechSplitter.split(line, cfg);
  for (let i = 0; i < segs.length; i++) {
    out.push(new LineSpan(segs[i].start, segs[i].end));
  }
  return out;
}

/**
 * 生成切块计划（纯函数，不发请求）。
 *
 * 规则：
 *   1. 行内无内容字符（空白/纯数字/纯符号）→ 不切块，原样留着
 *   2. 一行 ≤ 上限 → 整行一块（**一句都不拆**）
 *   3. 一行 > 上限 → 按句切成多块，切点落在句末标点之后；单句本身超上限才降级
 *      （先逗号/顿号，再按上限硬切）
 */
export function planText(text: string, maxCharsPerChunk: number): TextPlan {
  const plan: TextPlan = new TextPlan();
  const limit: number = maxCharsPerChunk > 0 ? Math.floor(maxCharsPerChunk) : DEFAULT_MAX_CHARS_PER_CHUNK;
  plan.maxCharsPerChunk = limit;
  const normalized: string = normalizeNewlines(text);
  plan.original = normalized;
  if (normalized.length === 0) {
    return plan;
  }
  plan.lines = splitLines(normalized);
  let id: number = 0;
  for (let li = 0; li < plan.lines.length; li++) {
    const line: SourceLine = plan.lines[li];
    if (!line.isTranslatable()) {
      continue;
    }
    const spans: LineSpan[] = splitLineIntoSpans(line.text, limit);
    if (spans.length === 0) {
      continue;
    }
    for (let k = 0; k < spans.length; k++) {
      // raw 区间：起点沿用上一块的终点（首块从行首 0 开始），终点取下一块的起点（末块到行尾）。
      // 这样同一行的块区间首尾相接、正好盖满整行 —— 全部失败时能逐字还原原文。
      const start: number = k === 0 ? 0 : spans[k].start;
      const end: number = k + 1 < spans.length ? spans[k + 1].start : line.text.length;
      const requestText: string = line.text.substring(spans[k].start, spans[k].end);
      if (requestText.length === 0) {
        continue;
      }
      plan.chunks.push(new PlanChunk(id, li, k, spans.length, requestText, start, end,
        line.text.substring(start, end)));
      id++;
    }
  }
  return plan;
}

/**
 * 按计划拼回全文。
 *
 * 每个块：有译文用译文，没有（失败/未跑）用 `raw` 原文。
 * 行尾分隔符永远取原文的 `sep`，所以段落结构与空行不会因为翻译而被改写。
 *
 * 细节：块原文尾部若有空白（"Hello. World." 切句后第一块 raw 是 "Hello. "），
 * 译文后面要把这段空白补回来 —— 否则英文之间会粘成 "Hello.World."。
 * 中文正文句末没有空白，所以这条规则对中文无副作用。
 */
export function assemblePlan(plan: TextPlan, outputs: Map<number, ChunkOutput>): string {
  let out: string = '';
  let ci: number = 0;
  const chunks: PlanChunk[] = plan.chunks;
  for (let li = 0; li < plan.lines.length; li++) {
    const line: SourceLine = plan.lines[li];
    while (ci < chunks.length && chunks[ci].lineIndex === li) {
      const chunk: PlanChunk = chunks[ci];
      const output: ChunkOutput | undefined = outputs.get(chunk.id);
      const usable: boolean = output !== undefined && output.ok && output.text.length > 0;
      if (usable) {
        out += (output as ChunkOutput).text + trailingSpaces(chunk.raw);
      } else {
        out += chunk.raw;
      }
      ci++;
    }
    out += line.sep;
  }
  // 计划里若有「挂在不存在行上的块」（正常不会发生），剩余部分直接按 raw 追加，宁可多字不丢字
  while (ci < chunks.length) {
    out += chunks[ci].raw;
    ci++;
  }
  return out;
}

/** 取出字符串尾部的空白串（块间空白保持用） */
function trailingSpaces(text: string): string {
  let i: number = text.length;
  while (i > 0 && isSpaceChar(text.charAt(i - 1))) {
    i--;
  }
  return i === text.length ? '' : text.substring(i);
}

function isSpaceChar(ch: string): boolean {
  return ch === ' ' || ch === '\t' || ch === '\u00a0' || ch === '\u3000';
}

/* ══════════════════════════ 批处理器 ══════════════════════════ */

/**
 * 翻译批处理器。
 *
 * 一次 translateText() 的流程：
 *   切块（planText）
 *   → 相同文本归并（去重，记 dedupeHits）
 *   → 查 TranslateCache（命中不发请求，记 cacheHits）
 *   → 其余文本进 Semaphore 限流并发请求（失败按指数退避重试）
 *   → 失败块保留原文（记 failedChunks）
 *   → assemblePlan 拼回
 */
export class TranslateBatcher {
  private engine: TranslateEngine;
  private cache: TranslateCache;
  private config: BatchConfig;

  constructor(engine: TranslateEngine, cache?: TranslateCache, config?: BatchConfig) {
    this.engine = engine;
    this.cache = cache === undefined ? new TranslateCache() : cache;
    this.config = config === undefined ? new BatchConfig() : config;
  }

  /** 共享缓存（调用方可以拿去看命中率 / 落库） */
  getCache(): TranslateCache {
    return this.cache;
  }

  /** 配置（改了立即生效；想保持不变请传 clone()） */
  getConfig(): BatchConfig {
    return this.config;
  }

  getEngineName(): string {
    return this.engine.name;
  }

  /** 生效的单块上限：配置值与引擎上限取小（引擎没声明上限就用配置值） */
  effectiveMaxChars(): number {
    const cfgLimit: number = this.config.effectiveMaxChars();
    const engineLimit: number | undefined = this.engine.maxCharsPerRequest;
    if (engineLimit === undefined || engineLimit === null || engineLimit <= 0) {
      return cfgLimit;
    }
    return engineLimit < cfgLimit ? engineLimit : cfgLimit;
  }

  /** 只切块不发请求（预览块边界 / 统计块数用） */
  plan(text: string): TextPlan {
    return planText(text, this.effectiveMaxChars());
  }

  /**
   * 翻译整段文本。
   *
   * 不抛异常：任何单块失败都落在 outcome（failedChunks / partial / errors）里，
   * 失败块保留原文。只有「配置本身非法」才可能抛（例如引擎为空）。
   */
  async translateText(text: string, from: string, to: string): Promise<TranslateOutcome> {
    const startedAt: number = Date.now();
    const plan: TextPlan = this.plan(text);
    const outcome: TranslateOutcome = {
      text: plan.original,
      engine: this.engine.name,
      from: from,
      to: to,
      lineCount: plan.lines.length,
      paragraphCount: countParagraphs(plan.original),
      totalChunks: plan.chunks.length,
      uniqueTexts: 0,
      requestCount: 0,
      retryCount: 0,
      dedupeHits: 0,
      cacheHits: 0,
      failedChunks: 0,
      partial: false,
      peakConcurrency: 0,
      elapsedMs: 0,
      errors: []
    };
    if (plan.chunks.length === 0) {
      outcome.elapsedMs = Date.now() - startedAt;
      return outcome;
    }

    const outputs: Map<number, ChunkOutput> = new Map<number, ChunkOutput>();
    // ① 相同文本归并：同一段只翻一次
    const groups: Map<string, PlanChunk[]> = new Map<string, PlanChunk[]>();
    const order: string[] = [];
    for (let i = 0; i < plan.chunks.length; i++) {
      const chunk: PlanChunk = plan.chunks[i];
      const exist: PlanChunk[] | undefined = groups.get(chunk.text);
      if (exist === undefined) {
        const list: PlanChunk[] = [chunk];
        groups.set(chunk.text, list);
        order.push(chunk.text);
      } else {
        exist.push(chunk);
        outcome.dedupeHits++;
      }
    }
    outcome.uniqueTexts = order.length;

    // ② 查缓存（命中直接落结果）
    const pending: string[] = [];
    for (let i = 0; i < order.length; i++) {
      const key: string = order[i];
      const cached: string | null = this.cache.get(key, from, to);
      const members: PlanChunk[] = groups.get(key) as PlanChunk[];
      if (cached !== null && cached.length > 0) {
        for (let k = 0; k < members.length; k++) {
          outputs.set(members[k].id, { text: cached, ok: true });
          outcome.cacheHits++;
        }
        continue;
      }
      pending.push(key);
    }

    // ③ 并发请求（信号量限流）
    const concurrency: number = this.config.effectiveConcurrency();
    const sem: Semaphore = new Semaphore(concurrency);
    let active: number = 0;
    let peak: number = 0;
    const errorSeen: Map<string, number> = new Map<string, number>();
    const tasks: Promise<void>[] = [];
    for (let i = 0; i < pending.length; i++) {
      const key: string = pending[i];
      const members: PlanChunk[] = groups.get(key) as PlanChunk[];
      const task: Promise<void> = sem.withPermit(async (): Promise<void> => {
        active++;
        if (active > peak) {
          peak = active;
        }
        let translated: string | null = null;
        let attempt: number = 0;
        const maxRetries: number = this.config.maxRetries > 0 ? Math.floor(this.config.maxRetries) : 0;
        while (attempt <= maxRetries) {
          if (attempt > 0) {
            const delay: number = this.config.backoffDelay(attempt);
            if (delay > 0) {
              await sleep(delay);
            }
          }
          outcome.requestCount++;
          try {
            const result: string = await this.engine.translate(key, from, to);
            if (result !== undefined && result !== null && result.length > 0) {
              translated = result;
              break;
            }
            this.noteError(outcome, errorSeen, '翻译返回空结果');
          } catch (e) {
            this.noteError(outcome, errorSeen, TranslateBatcher.errorLine(key, e));
          }
          if (attempt < maxRetries) {
            outcome.retryCount++;
          }
          attempt++;
        }
        active--;
        for (let k = 0; k < members.length; k++) {
          const chunk: PlanChunk = members[k];
          if (translated !== null) {
            outputs.set(chunk.id, { text: translated, ok: true });
          } else {
            // 失败隔离：这一块退回原文，其他块不受影响
            outputs.set(chunk.id, { text: chunk.raw, ok: false });
            outcome.failedChunks++;
          }
        }
        if (translated !== null) {
          this.cache.put(key, translated, from, to);
        }
      });
      tasks.push(task);
    }
    if (tasks.length > 0) {
      await Promise.all(tasks);
    }

    // ④ 拼回
    outcome.peakConcurrency = peak;
    outcome.partial = outcome.failedChunks > 0;
    outcome.text = assemblePlan(plan, outputs);
    outcome.elapsedMs = Date.now() - startedAt;
    return outcome;
  }

  /** 记一条错误摘要（同类只留一条，总量封顶） */
  private noteError(outcome: TranslateOutcome, seen: Map<string, number>, message: string): void {
    if (seen.has(message) || outcome.errors.length >= MAX_ERROR_MESSAGES) {
      return;
    }
    seen.set(message, 1);
    outcome.errors.push(message);
  }

  /** 错误 + 出问题的文本片段（截断，便于定位是哪一段） */
  private static errorLine(text: string, e: ESObject): string {
    const err: Error = e as Error;
    const msg: string = err !== null && err !== undefined && err.message !== undefined
      && err.message !== null && err.message.length > 0 ? err.message : '未知错误';
    const head: string = text.length > 16 ? text.substring(0, 16) + '…' : text;
    return msg + '（段落：' + head + '）';
  }
}
