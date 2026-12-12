/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/model/cache/CacheDownloadQueue.kt
 *     → 整书离线缓存的排队 / 暂停 / 继续 / 取消 / 失败重试
 *   · app/src/main/java/io/legado/app/model/cache/CacheDownloadRepository.kt
 *     → 单章取正文（downloadContentAwait）与「只调度未缓存章节」的口径
 *   · app/src/main/java/io/legado/app/model/cache/CacheDownloadModels.kt
 *     → CACHE_DOWNLOAD_RETRY_LIMIT（3 次）/ cacheRetryBackoffMs（1s → 2s → 4s）
 *   · app/src/main/java/io/legado/app/model/cache/CacheDownloadStateStore.kt
 *     → 失败章节留痕，供下次续传
 *
 * 与 Kotlin 侧的差异：
 *   1. legado 靠 kotlinx.coroutines 的 Job / CoroutineScope 做取消与暂停；ArkTS 没有结构化并发，
 *      这里改成**显式状态机 + 原生 boolean 标志**（pausedFlag / cancelledFlag），
 *      不用 AbortController（HttpClient 也没有把 signal 透传出来的入口，
 *      真正的「取消」= 不再发起新请求 + 丢弃在飞结果，语义上等价）。
 *   2. 并发限流用 net/Semaphore.ets 的显式信号量，默认 3 —— 离线下载和「阅读时翻页」抢带宽
 *      是最容易被用户骂的点，3 是 legado 侧实测的保守值。
 *   3. 取正文由 `ChapterContentProvider` 注入，本文件**不依赖 rule/ 引擎，也不碰 DB**：
 *      legado 的 WebBook.getContent 要 BookSource + 规则解析，那属于上层；这里只负责
 *      「给定章节地址，拿正文，落缓存」。默认实现 HttpChapterContentProvider 走裸 HTTP
 *      （对纯文本 / 直出正文的书源够用），接规则引擎时由调用方实现该接口注入。
 *   4. 失败重试分两层：网络层（HttpClient 内置指数退避重试，通过 setRetry 配）
 *      + 本层（整章重来，退避 1s/2s/4s，与 legado cacheRetryBackoffMs 对齐）。
 *      两层都失败才记入失败清单，落盘到 `<book>/download.failed`，下次 startResume 只补这些章。
 *   5. 进度用 interface 回调（DownloadProgressSink），本层不认识任何 UI 类型。
 */

import { Semaphore, sleep } from '../net/Semaphore';
import { HttpRequest, HttpClient, RequestMethod, StrResponse } from '../net/HttpClient';
import { FileUtils } from '../utils/FileUtils';
import { ChapterCache } from './ChapterCache';
import { SettingsBridge, KEY_DOWNLOAD_THREADS, KEY_DOWNLOAD_RETRY, KEY_DOWNLOAD_WIFI_ONLY,
  KEY_PARALLEL_PARSE } from '../utils/SettingsBridge';
import { canAutoDownload } from '../utils/NetworkStatus';
import { looksTimeSensitive } from '../net/ChapterUrlRefresher';

/** 默认并发数（同一本书同时下载几章） */
export const DEFAULT_DOWNLOAD_CONCURRENCY: number = 3;

/** 默认整章尝试次数（含首次；网络层内部还有自己的 retry） */
export const DEFAULT_DOWNLOAD_MAX_ATTEMPTS: number = 3;

/** 失败章节记录文件名，落在书籍缓存目录内；不参与章节计数 */
export const DOWNLOAD_FAILED_RECORD_FILE: string = 'download.failed';

/** 暂停期间的轮询间隔（ms）：pausedFlag 没有通知机制，靠短轮询保持响应 */
export const DOWNLOAD_PAUSE_POLL_MS: number = 200;

/** 进度回调节流间隔（ms）：回调里可能触发 UI 刷新，不能每章节都刷 */
export const DOWNLOAD_PROGRESS_THROTTLE_MS: number = 200;

/** 整章重试的退避时长（key = 第几次失败，从 1 开始），对齐 legado cacheRetryBackoffMs */
export const DOWNLOAD_RETRY_BACKOFF_MS: number[] = [1000, 2000, 4000];

/* ═══════════ 数据结构 ═══════════ */

/**
 * 进度回调。刻意不定义成 ViewModel/UI 类型：谁关心进度谁实现它。
 *
 * @param done   已处理完成的章数（**含失败**，进度条用 done/total）
 * @param total  本次计划下载的章数（已排除已缓存章节）
 * @param failed 其中失败的章数（成功数 = done - failed）
 */
export interface DownloadProgressSink {
  onProgress(done: number, total: number, failed: number): void;
}

/** 待下载章节的最小信息。不绑定 core/BookChapter，便于跨层复用与单测 */
export interface ChapterRef {
  /** 章节序号 = BookChapter.index */
  index: number;
  title: string;
  /** 章节地址；空串表示这是卷名/占位章，直接跳过 */
  url: string;
  /** 目录接口地址（签名过期时重解析用，空串则无法刷新） */
  baseUrl?: string;
}

/** 取正文的结果。失败不抛异常（与 HttpClient 的约定一致） */
export class ChapterFetchResult {
  ok: boolean = false;
  content: string = '';
  /** 失败原因；成功时为空串 */
  error: string = '';
  /** 正文实际字符集（缓存落盘统一转 utf-8，这里只是记录） */
  charset: string = 'utf-8';

  static success(content: string, charset: string = 'utf-8'): ChapterFetchResult {
    const r: ChapterFetchResult = new ChapterFetchResult();
    r.ok = content.length > 0;
    r.content = content;
    r.charset = charset.length > 0 ? charset : 'utf-8';
    r.error = r.ok ? '' : '正文为空';
    return r;
  }

  static failure(error: string): ChapterFetchResult {
    const r: ChapterFetchResult = new ChapterFetchResult();
    r.ok = false;
    r.content = '';
    r.error = error.length > 0 ? error : '未知错误';
    return r;
  }
}

/**
 * 章节正文提供者。接书源规则时由上层实现（规则解析 + 正文净化），
 * 默认实现见 HttpChapterContentProvider。
 */
export interface ChapterContentProvider {
  fetch(bookUrl: string, chapter: ChapterRef): Promise<ChapterFetchResult>;
}

/** 下载状态机。IDLE 之外的四个状态互斥，由 BookDownloader 内部维护 */
export enum DownloadState {
  IDLE = 0,
  RUNNING = 1,
  /** 已收到 pause()，在飞章节会跑完，但不再发起新请求 */
  PAUSED = 2,
  /** 跑完（可能有失败章节，看 failed） */
  COMPLETED = 3,
  CANCELLED = 4
}

/** 下载参数 */
export class DownloadOptions {
  /** 并发章节数，默认 3 */
  concurrency: number = DEFAULT_DOWNLOAD_CONCURRENCY;
  /** 单章最多尝试次数（含首次） */
  maxAttempts: number = DEFAULT_DOWNLOAD_MAX_ATTEMPTS;
  /** 跳过已缓存章节（断点续传的基础） */
  skipCached: boolean = true;
  /** 覆盖已有缓存（true 时连已缓存的章也重下） */
  overwrite: boolean = false;
  /** 暂停轮询间隔（ms） */
  pausePollMs: number = DOWNLOAD_PAUSE_POLL_MS;
  /** 进度回调节流（ms） */
  progressThrottleMs: number = DOWNLOAD_PROGRESS_THROTTLE_MS;
}

/** 一次下载的状态快照（不可变副本，适合直接喂给 UI 状态） */
export class DownloadSnapshot {
  bookUrl: string = '';
  bookName: string = '';
  state: DownloadState = DownloadState.IDLE;
  /** 本次计划章数（已排除跳过项） */
  total: number = 0;
  /** 已处理（成功 + 失败） */
  done: number = 0;
  /** 其中失败 */
  failed: number = 0;
  /** 成功 */
  success: number = 0;
  /** 跳过（已缓存 / 卷名 / 无地址） */
  skipped: number = 0;
  /** 当前在飞章节数 */
  running: number = 0;
  /** 失败章节序号（升序） */
  failedIndices: number[] = [];
  /** 最近一次失败原因，便于直接提示用户 */
  lastError: string = '';
  startedAt: number = 0;
  finishedAt: number = 0;

  /** 完成百分比 0~100（整数，total 为 0 时按 100 算） */
  percent(): number {
    if (this.total <= 0) {
      return 100;
    }
    const p: number = Math.floor((this.done * 100) / this.total);
    return p > 100 ? 100 : p;
  }

  /** 是否有失败章节（有就提示「可续传」） */
  hasFailures(): boolean {
    return this.failed > 0;
  }

  /** 是否处于可交互的进行态（能暂停 / 取消） */
  isActive(): boolean {
    return this.state === DownloadState.RUNNING || this.state === DownloadState.PAUSED;
  }
}

/* ═══════════ BookDownloader ═══════════ */

/**
 * 整书离线下载器。**一个实例同时只跑一个任务**（状态机只描述一次运行），
 * 需要并行下多本书就 new 多个实例，或者排队依次 start。
 *
 * 典型用法（页面/ViewModel 侧）：
 * ```typescript
 * const downloader = new BookDownloader(new HttpChapterContentProvider());
 * downloader.start(book.bookUrl, chapters, sink).then((snap) => {
 *   if (snap.hasFailures()) { showRetry(snap.failedIndices.length); }
 * });
 * // 用户点暂停 / 继续 / 取消
 * downloader.pause(); downloader.resumeDownload(); downloader.cancel();
 * // 下次进页面：只补失败的章
 * await downloader.startResume(book.bookUrl, chapters, sink);
 * ```
 */
export class BookDownloader {
  private provider: ChapterContentProvider;
  private options: DownloadOptions;

  // ── 状态机（原生 boolean 标志，不用 AbortController） ──
  private stateValue: DownloadState = DownloadState.IDLE;
  private pausedFlag: boolean = false;
  private cancelledFlag: boolean = false;

  // ── 运行期计数 ──
  private bookUrlValue: string = '';
  private bookNameValue: string = '';
  private totalValue: number = 0;
  private doneValue: number = 0;
  private failedValue: number = 0;
  private skippedValue: number = 0;
  private runningValue: number = 0;
  private failedIndicesValue: number[] = [];
  private lastErrorValue: string = '';
  private startedAtValue: number = 0;
  private finishedAtValue: number = 0;

  // ── 进度回调 ──
  private sinkValue: DownloadProgressSink | null = null;
  private lastReportAt: number = 0;
  private lastReportDone: number = -1;

  /** 当前运行的句柄，供 awaitCompletion 复用 */
  private currentRun: Promise<DownloadSnapshot> | null = null;

  constructor(provider: ChapterContentProvider, options: DownloadOptions = new DownloadOptions()) {
    this.provider = provider;
    this.options = options;
    // 应用「下载」设置：并发线程数 / 重试次数。设置页改值后新建的 downloader 立即生效；
    // 已存在的共享实例通过 SettingsBridge 监听即时更新（见下方 listenSettings）。
    this.applyDownloadSettings();
    this.listenSettings();
  }

  /** 从设置读取 threadCount / retry，钳制到合理区间 */
  private applyDownloadSettings(): void {
    const threads: number = Number.parseInt(SettingsBridge.text(KEY_DOWNLOAD_THREADS, '8'), 10);
    if (Number.isFinite(threads) && threads >= 1 && threads <= 32) {
      this.options.concurrency = threads;
    }
    const retry: number = Number.parseInt(SettingsBridge.text(KEY_DOWNLOAD_RETRY, '3'), 10);
    if (Number.isFinite(retry) && retry >= 0 && retry <= 20) {
      this.options.maxAttempts = retry + 1; // 设置里的「重试次数」= 额外次数，maxAttempts 含首次
    }
  }

  /** 监听设置即时生效 */
  private listenSettings(): void {
    SettingsBridge.onAny((key: string, _value: string): void => {
      if (key === `${KEY_DOWNLOAD_THREADS}` || key === `${KEY_DOWNLOAD_RETRY}`) {
        this.applyDownloadSettings();
      }
    });
  }

  // ────────────────────────── 配置 ──────────────────────────

  /** 换正文来源（比如从裸 HTTP 切成规则引擎实现） */
  setProvider(provider: ChapterContentProvider): void {
    this.provider = provider;
  }

  getOptions(): DownloadOptions {
    return this.options;
  }

  /** 调整并发数：下一轮 start 生效（运行中改会影响排队节奏，不影响已发放的许可） */
  setConcurrency(n: number): void {
    this.options.concurrency = n > 0 ? Math.floor(n) : 1;
  }

  // ────────────────────────── 状态查询 ──────────────────────────

  get state(): DownloadState {
    return this.stateValue;
  }

  /** 是否在跑（含暂停态：暂停态仍然占着这次运行） */
  isActive(): boolean {
    return this.stateValue === DownloadState.RUNNING || this.stateValue === DownloadState.PAUSED;
  }

  isPaused(): boolean {
    return this.pausedFlag;
  }

  /** 可随时取的进度快照 */
  snapshot(): DownloadSnapshot {
    const snap: DownloadSnapshot = new DownloadSnapshot();
    snap.bookUrl = this.bookUrlValue;
    snap.bookName = this.bookNameValue;
    snap.state = this.stateValue;
    snap.total = this.totalValue;
    snap.done = this.doneValue + this.failedValue;
    snap.failed = this.failedValue;
    snap.success = this.doneValue;
    snap.skipped = this.skippedValue;
    snap.running = this.runningValue;
    snap.failedIndices = BookDownloader.sortedCopy(this.failedIndicesValue);
    snap.lastError = this.lastErrorValue;
    snap.startedAt = this.startedAtValue;
    snap.finishedAt = this.finishedAtValue;
    return snap;
  }

  /** 等当前运行结束（没有运行则立刻返回快照）。用于「退出页面前收尾」 */
  async awaitCompletion(): Promise<DownloadSnapshot> {
    const run: Promise<DownloadSnapshot> | null = this.currentRun;
    if (run === null) {
      return this.snapshot();
    }
    return await run;
  }

  // ────────────────────────── 控制 ──────────────────────────

  /**
   * 暂停。在飞章节会自然跑完（不强行打断 HTTP 请求，避免半截响应污染缓存），
   * 只是不再发起新的章节请求；调用后 progress 仍会推进到「在飞章节全部结束」。
   */
  pause(): void {
    if (this.stateValue !== DownloadState.RUNNING) {
      return;
    }
    this.pausedFlag = true;
    this.stateValue = DownloadState.PAUSED;
    this.report(true);
  }

  /** 继续（从暂停恢复）。已完成的章节不重下（skipCached） */
  resumeDownload(): void {
    if (this.stateValue !== DownloadState.PAUSED) {
      return;
    }
    this.pausedFlag = false;
    this.stateValue = DownloadState.RUNNING;
    this.report(true);
  }

  /** 取消。在飞章节的结果会被丢弃（不写缓存、不计入失败），失败清单只保留已发生的 */
  cancel(): void {
    if (!this.isActive()) {
      return;
    }
    this.cancelledFlag = true;
    // 暂停态也要能取消：先解掉暂停闸门，否则工作线程会卡在等 resume
    this.pausedFlag = false;
    this.stateValue = DownloadState.CANCELLED;
    this.report(true);
  }

  // ────────────────────────── 主流程 ──────────────────────────

  /**
   * 开始整书下载。
   * @param bookUrl  书籍地址（缓存目录按它派生）
   * @param chapters 章节列表（顺序即下载顺序；卷名/无 url 的会被跳过）
   * @param sink     进度回调，可省
   * @param bookName 书名，仅用于缓存元信息展示，可省
   * @returns 结束时的快照（completed / cancelled，含失败清单）
   */
  async start(bookUrl: string, chapters: ChapterRef[], sink?: DownloadProgressSink,
    bookName: string = ''): Promise<DownloadSnapshot> {
    if (this.isActive()) {
      // 一个实例只描述一次运行：拒绝并发调用，让调用方排队
      this.lastErrorValue = '已有下载任务在运行，请先 awaitCompletion / cancel';
      return this.snapshot();
    }
    // 「仅 Wi-Fi 下载」开关：移动网络/无网络下拒绝启动，给出可执行的提示
    if (SettingsBridge.bool(KEY_DOWNLOAD_WIFI_ONLY, true) && !canAutoDownload()) {
      this.resetRun(bookUrl, bookName, sink);
      this.lastErrorValue = '当前非 Wi-Fi 网络，「仅 Wi-Fi 下载」已开启，下载未开始';
      this.stateValue = DownloadState.IDLE;
      return this.snapshot();
    }
    if (bookUrl === null || bookUrl === undefined || bookUrl.length === 0) {
      this.resetRun('', bookName, sink);
      this.lastErrorValue = 'bookUrl 为空';
      this.stateValue = DownloadState.IDLE;
      return this.snapshot();
    }
    if (!ChapterCache.isReady()) {
      this.resetRun(bookUrl, bookName, sink);
      this.lastErrorValue = '缓存目录不可用：FileUtils 尚未注入沙箱目录';
      this.stateValue = DownloadState.IDLE;
      return this.snapshot();
    }
    const run: Promise<DownloadSnapshot> = this.run(bookUrl, bookName, chapters, sink);
    this.currentRun = run;
    try {
      return await run;
    } finally {
      this.currentRun = null;
    }
  }

  /**
   * 续传：只补上次失败的章节（读 `<book>/download.failed`）。
   * 没有失败记录时退化成「补齐所有未缓存章节」——即普通 start。
   */
  async startResume(bookUrl: string, chapters: ChapterRef[], sink?: DownloadProgressSink,
    bookName: string = ''): Promise<DownloadSnapshot> {
    const failedIndices: number[] = await this.loadFailedIndices(bookUrl);
    if (failedIndices.length === 0) {
      await this.clearFailedRecord(bookUrl);
      return await this.start(bookUrl, chapters, sink, bookName);
    }
    const chosen: ChapterRef[] = [];
    for (let i = 0; i < chapters.length; i++) {
      const chapter: ChapterRef = chapters[i];
      if (chapter === null || chapter === undefined) {
        continue;
      }
      if (failedIndices.indexOf(chapter.index) >= 0) {
        chosen.push(chapter);
      }
    }
    if (chosen.length === 0) {
      // 记录里的章节已不在当前章节目录中（书源目录变了）→ 记录作废
      await this.clearFailedRecord(bookUrl);
      return this.snapshot();
    }
    // 续传必须真下载（这些章上次就是失败的，缓存里通常也没有，overwrite 逼一遍更稳）
    const oldOverwrite: boolean = this.options.overwrite;
    this.options.overwrite = true;
    try {
      return await this.start(bookUrl, chosen, sink, bookName);
    } finally {
      this.options.overwrite = oldOverwrite;
    }
  }

  /** 读失败章节记录（升序）；没有记录返回空数组 */
  async loadFailedIndices(bookUrl: string): Promise<number[]> {
    const out: number[] = [];
    const path: string = BookDownloader.failedRecordPath(bookUrl);
    if (path.length === 0 || !(await FileUtils.exist(path))) {
      return out;
    }
    const raw: string = await FileUtils.readText(path, 'utf-8');
    if (raw.length === 0) {
      return out;
    }
    const lines: string[] = raw.split('\n');
    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();
      if (line.length === 0) {
        continue;
      }
      const idx: number = Number.parseInt(line, 10);
      if (Number.isNaN(idx)) {
        continue;
      }
      if (out.indexOf(idx) < 0) {
        out.push(idx);
      }
    }
    out.sort((a: number, b: number) => a - b);
    return out;
  }

  /** 清失败记录（续传成功后 / 用户主动重来） */
  async clearFailedRecord(bookUrl: string): Promise<boolean> {
    const path: string = BookDownloader.failedRecordPath(bookUrl);
    if (path.length === 0) {
      return false;
    }
    if (!(await FileUtils.exist(path))) {
      return true;
    }
    return await FileUtils.deletePath(path, true);
  }

  /** 失败记录文件路径（`<bookDir>/download.failed`） */
  static failedRecordPath(bookUrl: string): string {
    const dir: string = ChapterCache.bookDir(bookUrl);
    if (dir.length === 0) {
      return '';
    }
    return FileUtils.getPath(dir, [DOWNLOAD_FAILED_RECORD_FILE]);
  }

  // ────────────────────────── 运行体（内部） ──────────────────────────

  /** 一次运行的完整生命周期：准备 → 并发调度 → 收尾落盘失败清单 */
  private async run(bookUrl: string, bookName: string, chapters: ChapterRef[],
    sink: DownloadProgressSink | undefined): Promise<DownloadSnapshot> {
    this.resetRun(bookUrl, bookName, sink);
    this.stateValue = DownloadState.RUNNING;

    const queue: ChapterRef[] = await this.prepareQueue(bookUrl, chapters);
    this.totalValue = queue.length;
    // 先回调一次 0/N：UI 不必等第一章节下载完才有进度显示
    this.report(true);

    // 「并发解析」开关关闭时把并发钳制为 1：逐章串行抓取+解析，占用内存最少；
    // 开启时用完整 threadCount 并发（占内存但更快）。
    const parallel: boolean = SettingsBridge.bool(KEY_PARALLEL_PARSE, false);
    const concurrency: number = parallel
      ? (this.options.concurrency > 0 ? this.options.concurrency : 1)
      : 1;
    const sem: Semaphore = new Semaphore(concurrency);
    const inFlight: Promise<void>[] = [];
    let cursor: number = 0;

    while (cursor < queue.length) {
      if (this.cancelledFlag) {
        break;
      }
      if (this.pausedFlag) {
        // 暂停闸门放在「取许可之前」：这样暂停时最多只有 concurrency 个在飞任务，
        // 不会把整本书的任务都铺开挂在 await 上
        await this.awaitResume();
        if (this.cancelledFlag) {
          break;
        }
      }
      await sem.acquire();
      if (this.cancelledFlag) {
        sem.release();
        break;
      }
      if (this.pausedFlag) {
        // 拿到许可后可能已经进入暂停态：先把许可还回去再等，
        // 否则会有一个任务挂在 awaitResume 里白占着并发位（快照里 running 恒为 1）
        sem.release();
        await this.awaitResume();
        if (this.cancelledFlag) {
          break;
        }
        continue;
      }
      const chapter: ChapterRef = queue[cursor];
      cursor++;
      inFlight.push(this.runChapter(bookUrl, chapter, sem));
    }

    // 等所有在飞章节收尾（runChapter 内部保证不抛）
    await Promise.all(inFlight);

    this.stateValue = this.cancelledFlag ? DownloadState.CANCELLED : DownloadState.COMPLETED;
    this.finishedAtValue = Date.now();
    this.pausedFlag = false;
    this.report(true);
    await this.persistFailedRecord(bookUrl);
    return this.snapshot();
  }

  /**
   * 过滤出真正要下载的章节：
   *   · 同 index 重复（书源目录常见）只留第一个
   *   · 无 url 的章节（卷名/占位）跳过，不算失败
   *   · 已缓存的按 skipCached / overwrite 决定跳过与否
   */
  private async prepareQueue(bookUrl: string, chapters: ChapterRef[]): Promise<ChapterRef[]> {
    const queue: ChapterRef[] = [];
    const seen: Set<number> = new Set<number>();
    this.skippedValue = 0;
    if (chapters === null || chapters === undefined) {
      return queue;
    }
    for (let i = 0; i < chapters.length; i++) {
      const chapter: ChapterRef = chapters[i];
      if (chapter === null || chapter === undefined) {
        continue;
      }
      if (seen.has(chapter.index)) {
        continue;
      }
      seen.add(chapter.index);
      if (chapter.url === null || chapter.url === undefined || chapter.url.length === 0) {
        this.skippedValue++;
        continue;
      }
      if (this.options.skipCached && !this.options.overwrite) {
        const cached: boolean = await ChapterCache.has(bookUrl, chapter.index);
        if (cached) {
          this.skippedValue++;
          continue;
        }
      }
      queue.push(chapter);
    }
    return queue;
  }

  /**
   * 下载一章（含整章重试）。
   * 无论成功失败都会归还信号量许可，且永不抛异常 —— 单章炸掉不能带走整本书。
   */
  private async runChapter(bookUrl: string, chapter: ChapterRef, sem: Semaphore): Promise<void> {
    this.runningValue++;
    let ok: boolean = false;
    let error: string = '';
    try {
      const maxAttempts: number = this.options.maxAttempts > 0 ? this.options.maxAttempts : 1;
      for (let attempt = 1; attempt <= maxAttempts; attempt++) {
        if (this.cancelledFlag) {
          return;
        }
        await this.awaitResume();
        if (this.cancelledFlag) {
          return;
        }
        let result: ChapterFetchResult;
        try {
          result = await this.provider.fetch(bookUrl, chapter);
        } catch (e) {
          const err = e as Error;
          result = ChapterFetchResult.failure(err.message);
        }
        if (result.ok && result.content.length > 0) {
          const written: boolean = await ChapterCache.write(bookUrl, chapter.index, chapter.title,
            chapter.url, result.content, result.charset, this.bookNameValue);
          if (written) {
            ok = true;
            error = '';
            break;
          }
          error = '正文落盘失败（缓存目录不可写？）';
        } else {
          error = result.error.length > 0 ? result.error : '正文为空';
        }
        if (attempt < maxAttempts) {
          await sleep(BookDownloader.retryBackoffMs(attempt));
        }
      }
    } finally {
      this.runningValue--;
      sem.release();
    }

    if (ok) {
      this.doneValue++;
      // 注意：这里**不清空** lastErrorValue —— 失败信息沿用到本轮结束才复位
      // （resetRun），否则「前半段失败、后半段成功」的书跑完后提示会凭空消失
    } else if (!this.cancelledFlag) {
      // 取消导致的放弃不算失败（用户主动放弃，不该进续传清单）
      this.failedValue++;
      if (this.failedIndicesValue.indexOf(chapter.index) < 0) {
        this.failedIndicesValue.push(chapter.index);
      }
      this.lastErrorValue = '第 ' + chapter.index.toString() + ' 章「' + chapter.title + '」失败：' + error;
    }
    this.report(false);
  }

  /** 暂停闸门：pausedFlag 为真时原地短轮询等待，取消会让它立刻退出 */
  private async awaitResume(): Promise<void> {
    if (!this.pausedFlag || this.cancelledFlag) {
      return;
    }
    const poll: number = this.options.pausePollMs > 0 ? this.options.pausePollMs : DOWNLOAD_PAUSE_POLL_MS;
    while (this.pausedFlag && !this.cancelledFlag) {
      await sleep(poll);
    }
  }

  /** 第 attempt 次失败后的退避毫秒数（1s/2s/4s，超出表长取最后一项） */
  static retryBackoffMs(attempt: number): number {
    if (attempt <= 0) {
      return 0;
    }
    const idx: number = attempt - 1;
    if (idx >= DOWNLOAD_RETRY_BACKOFF_MS.length) {
      return DOWNLOAD_RETRY_BACKOFF_MS[DOWNLOAD_RETRY_BACKOFF_MS.length - 1];
    }
    return DOWNLOAD_RETRY_BACKOFF_MS[idx];
  }

  /** 进度回调（节流 + 回调异常不外溢；force 时立刻发） */
  private report(force: boolean): void {
    const sink: DownloadProgressSink | null = this.sinkValue;
    if (sink === null || sink === undefined) {
      return;
    }
    const done: number = this.doneValue + this.failedValue;
    const now: number = Date.now();
    const throttle: number = this.options.progressThrottleMs > 0
      ? this.options.progressThrottleMs : DOWNLOAD_PROGRESS_THROTTLE_MS;
    if (!force && done === this.lastReportDone && now - this.lastReportAt < throttle) {
      return;
    }
    if (!force && now - this.lastReportAt < throttle) {
      return;
    }
    this.lastReportAt = now;
    this.lastReportDone = done;
    try {
      sink.onProgress(done, this.totalValue, this.failedValue);
    } catch (e) {
      // 回调里的异常（比如 UI 已经销毁）不能反过来打断下载
      const err = e as Error;
      console.warn('BookDownloader 进度回调异常: ' + err.message);
    }
  }

  /** 把失败清单落盘（为空则删掉旧记录，避免下次续传做无用功） */
  private async persistFailedRecord(bookUrl: string): Promise<void> {
    const path: string = BookDownloader.failedRecordPath(bookUrl);
    if (path.length === 0) {
      return;
    }
    if (this.failedIndicesValue.length === 0) {
      if (await FileUtils.exist(path)) {
        await FileUtils.deletePath(path, true);
      }
      return;
    }
    const sorted: number[] = BookDownloader.sortedCopy(this.failedIndicesValue);
    let text: string = '';
    for (let i = 0; i < sorted.length; i++) {
      text += sorted[i].toString() + '\n';
    }
    await FileUtils.writeTextAtomic(path, text, 'utf-8');
  }

  /** 每轮开始时复位计数（sink / 书名 / bookUrl 也在这里落定） */
  private resetRun(bookUrl: string, bookName: string, sink: DownloadProgressSink | undefined): void {
    this.stateValue = DownloadState.IDLE;
    this.pausedFlag = false;
    this.cancelledFlag = false;
    this.bookUrlValue = bookUrl;
    this.bookNameValue = bookName === null || bookName === undefined ? '' : bookName;
    this.sinkValue = sink === null || sink === undefined ? null : sink;
    this.totalValue = 0;
    this.doneValue = 0;
    this.failedValue = 0;
    this.skippedValue = 0;
    this.runningValue = 0;
    this.failedIndicesValue = [];
    this.lastErrorValue = '';
    this.startedAtValue = Date.now();
    this.finishedAtValue = 0;
    this.lastReportAt = 0;
    this.lastReportDone = -1;
  }

  private static sortedCopy(values: number[]): number[] {
    const out: number[] = [];
    for (let i = 0; i < values.length; i++) {
      out.push(values[i]);
    }
    out.sort((a: number, b: number) => a - b);
    return out;
  }
}

/* ═══════════ 默认正文来源：裸 HTTP ═══════════ */

/**
 * 直连 HTTP 的正文提供者：把 `chapter.url` 当正文地址直接抓。
 *
 * 适用：书源章节页本身就是纯文本 / 正文接口直出 txt 的场景。
 * 不适用：需要按 `ruleContent` 从 HTML 里抽正文的书源 —— 那种情况由规则引擎
 * 实现 ChapterContentProvider 注入给 BookDownloader（本类不做 DOM 解析，也不该做）。
 *
 * 重试分两层：HttpClient 的 `setRetry`（网络抖动，内部指数退避）
 * + BookDownloader 的整章重试（解析/空正文等业务失败）。
 */
export class HttpChapterContentProvider implements ChapterContentProvider {
  /** 强制字符集；空串 = 让 HttpClient 按 BOM/Content-Type/meta 自动判定 */
  private charsetValue: string = '';
  /** 网络层额外重试次数（0 = 用 HttpClient 默认） */
  private retryValue: number = 0;
  private userAgentValue: string = '';
  private useCookieValue: boolean = true;
  /** 同书请求共用一个限流桶（多本书并行时不会互相饿死） */
  private bucketByBook: boolean = true;
  /** 签名过期时的换链回调（由上层注入，provider 本身不碰 rule 引擎/DB） */
  private urlRefresher: ((chapter: ChapterRef) => Promise<string>) | null = null;

  /** 注入签名过期换链回调；返回空串表示无法刷新 */
  setUrlRefresher(fn: (chapter: ChapterRef) => Promise<string>): void {
    this.urlRefresher = fn;
  }

  constructor(charset: string = '', retry: number = 0, userAgent: string = '') {
    this.charsetValue = charset;
    this.retryValue = retry > 0 ? retry : 0;
    this.userAgentValue = userAgent;
  }

  setCharset(charset: string): void {
    this.charsetValue = charset;
  }

  setRetry(retry: number): void {
    this.retryValue = retry > 0 ? retry : 0;
  }

  setUserAgent(userAgent: string): void {
    this.userAgentValue = userAgent;
  }

  setUseCookie(use: boolean): void {
    this.useCookieValue = use;
  }

  setBucketByBook(byBook: boolean): void {
    this.bucketByBook = byBook;
  }

  async fetch(bookUrl: string, chapter: ChapterRef): Promise<ChapterFetchResult> {
    if (chapter === null || chapter === undefined) {
      return ChapterFetchResult.failure('章节为空');
    }
    if (chapter.url === null || chapter.url === undefined || chapter.url.length === 0) {
      return ChapterFetchResult.failure('章节地址为空');
    }
    const req: HttpRequest = new HttpRequest(chapter.url)
      .setMethod(RequestMethod.GET)
      .setRetry(this.retryValue)
      .setUseCookie(this.useCookieValue);
    if (this.charsetValue.length > 0) {
      req.setCharset(this.charsetValue);
    }
    if (this.userAgentValue.length > 0) {
      req.header('User-Agent', this.userAgentValue);
    }
    if (this.bucketByBook && bookUrl.length > 0) {
      req.setLimiterKey(bookUrl);
    }
    let resp: StrResponse = await HttpClient.request(req);
    if ((!resp.ok || resp.body.length === 0) && this.urlRefresher !== null
      && looksTimeSensitive(chapter.url)) {
      // 时效签名过期：让上层重解析目录拿新直链，换链后重试一次（整本缓存不因过期全军覆没）
      try {
        const fresh: string = await this.urlRefresher(chapter);
        if (fresh.length > 0 && fresh !== chapter.url) {
          req.url = fresh;
          resp = await HttpClient.request(req);
        }
      } catch (raw) {
        console.warn('[BookDownloader] 章节签名刷新失败: ' + `${raw}`);
      }
    }
    if (!resp.ok) {
      const reason: string = resp.error.length > 0
        ? resp.error : ('HTTP ' + resp.code.toString());
      return ChapterFetchResult.failure(reason);
    }
    if (resp.body.length === 0) {
      return ChapterFetchResult.failure('响应正文为空（HTTP ' + resp.code.toString() + '）');
    }
    return ChapterFetchResult.success(resp.body, resp.charset);
  }
}
