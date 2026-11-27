/**
 * 下载管理页 ViewModel —— 一切会算错的逻辑都在这里。
 *
 * 迁移自 legado: ui/download/DownloadViewModel.kt + model/download/BookDownload.kt
 * （GPL-3.0）。本工程服务层 service/BookDownloader.ets 已完成 793 行实现，
 * 这里只做「快照 → UI 扁平字段 + 并发钳制 + 失败续传决策 + 二次确认前置判断」。
 *
 * 端口注入（不直接 new BookDownloader）：测试用 FakeDownloader 跑真逻辑，不发真请求。
 */

import { BookDownloader, DownloadOptions, DownloadSnapshot, DownloadState,
  ChapterRef, HttpChapterContentProvider } from '../service/BookDownloader';

/** 页面需要的类型从 VM 文件统一 re-export（页面只 import 本文件） */
export { DownloadSnapshot, ChapterRef, DownloadState, DownloadOptions };

/** 下载器端口（BookDownloader 的 UI 所需子集） */
export interface DownloaderPort {
  getOptions(): DownloadOptions;
  setConcurrency(n: number): void;
  snapshot(): DownloadSnapshot;
  isActive(): boolean;
  isPaused(): boolean;
  pause(): void;
  resumeDownload(): void;
  cancel(): void;
  awaitCompletion(): Promise<DownloadSnapshot>;
  start(bookUrl: string, chapters: ChapterRef[]): Promise<DownloadSnapshot>;
  startResume(bookUrl: string, chapters: ChapterRef[]): Promise<DownloadSnapshot>;
  loadFailedIndices(bookUrl: string): Promise<number[]>;
  clearFailedRecord(bookUrl: string): Promise<boolean>;
}

/** 并发上限钳制（1..32；NaN 回退默认 3） */
export function normalizeConcurrency(value: number, fallback: number = 3): number {
  if (!Number.isFinite(value)) {
    return fallback;
  }
  const n: number = Math.floor(value);
  if (n < 1) {
    return 1;
  }
  if (n > 32) {
    return 32;
  }
  return n;
}

/** 状态枚举 → 中文展示（UI 只调这一个函数） */
export function downloadStateLabel(state: DownloadState): string {
  switch (state) {
    case DownloadState.IDLE:
      return '空闲';
    case DownloadState.RUNNING:
      return '下载中';
    case DownloadState.PAUSED:
      return '已暂停';
    case DownloadState.COMPLETED:
      return '已完成';
    case DownloadState.CANCELLED:
      return '已取消';
    default:
      return '未知';
  }
}

/** 进度文本（done/total + 百分比；分母 0 时显示 0%） */
export function progressText(done: number, total: number): string {
  const d: number = Number.isFinite(done) && done > 0 ? Math.floor(done) : 0;
  const t: number = Number.isFinite(total) && total > 0 ? Math.floor(total) : 0;
  const pct: number = t > 0 ? Math.min(100, Math.floor(d * 100 / t)) : 0;
  return `${pct}% (${d}/${t})`;
}

/** 失败序号 → 展示文本（超过 12 个截尾） */
export function failedIndicesText(indices: number[]): string {
  if (indices.length === 0) {
    return '无';
  }
  const shown: number[] = indices.slice(0, 12);
  const tail: string = indices.length > shown.length ? ` 等 ${indices.length} 章` : '';
  return shown.map((n: number): string => String(n + 1)).join('、') + tail;
}

export class DownloadViewModel {
  private downloader: DownloaderPort;

  // 当前快照（扁平字段：@Observed 只看顶层，嵌套对象改内层不刷新）
  state: DownloadState = DownloadState.IDLE;
  stateLabel: string = '空闲';
  bookUrl: string = '';
  bookName: string = '';
  total: number = 0;
  done: number = 0;
  failed: number = 0;
  success: number = 0;
  skipped: number = 0;
  running: number = 0;
  percent: number = 0;
  progressText: string = '0% (0/0)';
  failedIndices: number[] = [];
  failedText: string = '无';
  lastError: string = '';

  // 设置
  concurrency: number = 3;

  // UI 状态
  busy: boolean = false;
  errorText: string = '';
  toastText: string = '';

  // 当前书的章节（由页面在启动下载前填入）
  private chapters: ChapterRef[] = [];

  constructor(downloader: DownloaderPort) {
    this.downloader = downloader;
    this.concurrency = normalizeConcurrency(downloader.getOptions().concurrency);
    this.applySnapshot(downloader.snapshot());
  }

  /** 快照 → 扁平字段（所有百分比/文本在这里算，页面只绑定） */
  applySnapshot(snapshot: DownloadSnapshot): void {
    this.state = snapshot.state;
    this.stateLabel = downloadStateLabel(snapshot.state);
    this.bookUrl = snapshot.bookUrl;
    this.bookName = snapshot.bookName;
    this.total = snapshot.total;
    this.done = snapshot.done;
    this.failed = snapshot.failed;
    this.success = snapshot.success;
    this.skipped = snapshot.skipped;
    this.running = snapshot.running;
    this.percent = clampProgress(snapshot.percent());
    this.progressText = progressText(snapshot.done, snapshot.total);
    this.failedIndices = snapshot.failedIndices.slice();
    this.failedText = failedIndicesText(this.failedIndices);
    this.lastError = snapshot.lastError;
  }

  /** 刷新快照（不阻塞；下载器运行中也可读） */
  refresh(): void {
    try {
      this.applySnapshot(this.downloader.snapshot());
    } catch (raw) {
      this.errorText = '下载状态读取失败：' + String(raw);
    }
  }

  /** 设置并发（钳制后立即同步到服务层，页面滑杆拖完调一次） */
  setConcurrency(value: number): void {
    const n: number = normalizeConcurrency(value);
    this.concurrency = n;
    try {
      this.downloader.setConcurrency(n);
      this.toastText = `并发数已设为 ${n}`;
    } catch (raw) {
      this.errorText = '并发设置失败：' + String(raw);
    }
  }

  /** 页面注入当前书章节（启动/续传时用） */
  setChapters(chapters: ChapterRef[]): void {
    this.chapters = chapters.slice();
  }

  hasChapters(): boolean {
    return this.chapters.length > 0;
  }

  /** 启动下载（busy 期间拒绝重复提交） */
  async start(bookUrl: string, bookName: string = ''): Promise<void> {
    if (this.busy || bookUrl.length === 0 || this.chapters.length === 0) {
      return;
    }
    this.busy = true;
    this.errorText = '';
    try {
      const result: DownloadSnapshot = await this.downloader.start(bookUrl, this.chapters);
      this.applySnapshot(result);
      this.bookName = bookName.length > 0 ? bookName : result.bookName;
      this.toastText = result.hasFailures()
        ? `完成，${result.failed} 章失败（可点失败续传）`
        : '下载完成';
    } catch (raw) {
      this.errorText = '下载失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  /** 失败续传：只重下失败章节；没有失败记录时提示并直接返回 */
  async retryFailed(bookUrl: string): Promise<void> {
    if (this.busy || bookUrl.length === 0) {
      return;
    }
    const failed: number[] = this.failedIndices.length > 0
      ? this.failedIndices.slice()
      : await this.safeLoadFailedIndices(bookUrl);
    if (failed.length === 0) {
      this.toastText = '没有可续传的失败章节';
      return;
    }
    const retryChapters: ChapterRef[] = [];
    for (const idx of failed) {
      if (idx >= 0 && idx < this.chapters.length) {
        retryChapters.push(this.chapters[idx]);
      }
    }
    if (retryChapters.length === 0) {
      this.toastText = '失败章节不在当前目录中，请重新打开该书';
      return;
    }
    this.busy = true;
    this.errorText = '';
    try {
      const result: DownloadSnapshot = await this.downloader.startResume(bookUrl, retryChapters);
      this.applySnapshot(result);
      this.toastText = result.hasFailures()
        ? `续传完成，仍有 ${result.failed} 章失败`
        : '续传完成';
      // 成功后清失败记录
      if (!result.hasFailures()) {
        await this.downloader.clearFailedRecord(bookUrl);
      }
    } catch (raw) {
      this.errorText = '续传失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  private async safeLoadFailedIndices(bookUrl: string): Promise<number[]> {
    try {
      return await this.downloader.loadFailedIndices(bookUrl);
    } catch (raw) {
      this.errorText = '失败记录读取失败：' + String(raw);
      return [];
    }
  }

  /** 暂停/继续（运行中才允许暂停，isPaused 才允许继续） */
  pause(): void {
    if (!this.downloader.isActive() || this.downloader.isPaused()) {
      return;
    }
    this.downloader.pause();
    this.refresh();
    this.toastText = '已暂停';
  }

  resume(): void {
    if (!this.downloader.isPaused()) {
      return;
    }
    this.downloader.resumeDownload();
    this.refresh();
    this.toastText = '已继续';
  }

  /** 取消（危险操作，页面必须二次确认后再调） */
  cancel(): void {
    if (!this.downloader.isActive()) {
      return;
    }
    this.downloader.cancel();
    this.refresh();
    this.toastText = '已取消下载';
  }

  /** 页面控制行按钮文案：暂停中显示「继续」，否则「暂停」 */
  pausedLabel(): string {
    return this.downloaderPaused() ? '继续' : '暂停';
  }

  /** 页面判断当前是否处于暂停态（转发到端口，不重复实现） */
  downloaderPaused(): boolean {
    return this.downloader.isPaused();
  }

  /** 清除失败记录（清完 UI 失败列表立即归零） */
  async clearFailed(bookUrl: string): Promise<void> {
    if (bookUrl.length === 0) {
      return;
    }
    try {
      await this.downloader.clearFailedRecord(bookUrl);
      this.failedIndices = [];
      this.failedText = '无';
      this.toastText = '失败记录已清除';
    } catch (raw) {
      this.errorText = '清除失败记录失败：' + String(raw);
    }
  }
}

/** 百分比钳制（DownloadSnapshot.percent() 可能为 NaN 或越界） */
export function clampProgress(value: number): number {
  if (!Number.isFinite(value)) {
    return 0;
  }
  if (value < 0) {
    return 0;
  }
  if (value > 100) {
    return 100;
  }
  return Math.floor(value);
}

/** 默认装配：真 BookDownloader + Http 内容提供者（页面 import 用这个） */

/** 全局共享下载器（书详情页发起 + 下载页监控必须看到同一份状态） */
let sharedPort: DefaultDownloaderPort | null = null;

export function sharedDownloader(): DefaultDownloaderPort {
  if (sharedPort === null) {
    sharedPort = new DefaultDownloaderPort();
  }
  return sharedPort;
}

export class DefaultDownloaderPort implements DownloaderPort {
  private downloader: BookDownloader;
  constructor() {
    this.downloader = new BookDownloader(new HttpChapterContentProvider());
  }
  getOptions(): DownloadOptions {
    return this.downloader.getOptions();
  }
  setConcurrency(n: number): void {
    this.downloader.setConcurrency(n);
  }
  snapshot(): DownloadSnapshot {
    return this.downloader.snapshot();
  }
  isActive(): boolean {
    return this.downloader.isActive();
  }
  isPaused(): boolean {
    return this.downloader.isPaused();
  }
  pause(): void {
    this.downloader.pause();
  }
  resumeDownload(): void {
    this.downloader.resumeDownload();
  }
  cancel(): void {
    this.downloader.cancel();
  }
  awaitCompletion(): Promise<DownloadSnapshot> {
    return this.downloader.awaitCompletion();
  }
  start(bookUrl: string, chapters: ChapterRef[]): Promise<DownloadSnapshot> {
    return this.downloader.start(bookUrl, chapters);
  }
  startResume(bookUrl: string, chapters: ChapterRef[]): Promise<DownloadSnapshot> {
    return this.downloader.startResume(bookUrl, chapters);
  }
  loadFailedIndices(bookUrl: string): Promise<number[]> {
    return this.downloader.loadFailedIndices(bookUrl);
  }
  clearFailedRecord(bookUrl: string): Promise<boolean> {
    return this.downloader.clearFailedRecord(bookUrl);
  }
}
