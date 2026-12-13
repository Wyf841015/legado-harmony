/**
 * OPDS 后台下载管理器
 *
 * 下载在单例里跑，OPDS 页面退出后仍继续（只要应用进程在）。
 * 任务状态经 AppStorage 以「整体替换数组」的方式发布 —— @Observed 只观察顶层字段，
 * 改数组里对象的内层字段不会触发 UI 刷新，必须 publish() 换一个新数组引用。
 *
 * 每个任务支持：暂停 / 继续 / 停止（取消）/ 删除 / 重试。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { HttpClient } from './HttpClient';
import { LocalBookLoader, LocalBookTocResult } from '../book/LocalBookLoader';
import { FileUtils } from '../utils/FileUtils';
import { DbProvider } from '../data/db/DbProvider';
import { BookRepository } from '../data/repository/BookRepository';
import { Book, BOOK_LOCAL_TAG, BOOK_TYPE_TEXT, BOOK_TYPE_LOCAL } from '../core/Book';
import { resolveExt } from './OpdsParser';

export const OPDS_TASKS_KEY: string = 'opdsDownloadTasks';
const LOCAL_BOOK_DIR_NAME: string = 'books';
const WAIT_LIMIT_MS: number = 180000; // 源站异步生成 epub，最长等 3 分钟

/** 任务状态（字符串常量，便于 UI 直接显示） */
export const OPDS_TASK_WAITING: string = '等待中';
export const OPDS_TASK_DOWNLOADING: string = '下载中';
export const OPDS_TASK_PAUSED: string = '已暂停';
export const OPDS_TASK_SAVING: string = '入库中';
export const OPDS_TASK_DONE: string = '已完成';
export const OPDS_TASK_FAILED: string = '失败';
export const OPDS_TASK_CANCELLED: string = '已停止';

/** 扁平任务字段（@Observed 只看顶层，UI 直接绑定） */
export class OpdsTask {
  id: string = '';
  title: string = '';
  url: string = '';
  coverUrl: string = '';
  author: string = '';
  summary: string = '';
  sourceName: string = '';
  /** acquisition link 的 MIME */
  format: string = '';
  /** 已确定的本地扩展名（由解析层 resolveExt 算出，避免 MIME 误判） */
  ext: string = '';
  state: string = OPDS_TASK_WAITING;
  phase: string = '';
  percent: number = 0;
  error: string = '';
  bookPath: string = '';
  chapterCount: number = 0;
  createdAt: number = 0;

  constructor(id: string, title: string, url: string) {
    this.id = id;
    this.title = title;
    this.url = url;
    this.createdAt = Date.now();
    this.state = OPDS_TASK_WAITING;
    this.phase = '排队中';
  }

  get isActive(): boolean {
    return this.state === OPDS_TASK_WAITING || this.state === OPDS_TASK_DOWNLOADING
      || this.state === OPDS_TASK_PAUSED || this.state === OPDS_TASK_SAVING;
  }

  /** 深拷贝：@StorageLink 的 ForEach 靠「元素引用变化」才重渲染该行 */
  copy(): OpdsTask {
    const t: OpdsTask = new OpdsTask(this.id, this.title, this.url);
    t.coverUrl = this.coverUrl;
    t.author = this.author;
    t.summary = this.summary;
    t.sourceName = this.sourceName;
    t.format = this.format;
    t.ext = this.ext;
    t.state = this.state;
    t.phase = this.phase;
    t.percent = this.percent;
    t.error = this.error;
    t.bookPath = this.bookPath;
    t.chapterCount = this.chapterCount;
    t.createdAt = this.createdAt;
    return t;
  }
}

/** 单个任务的控制标志（不发布到 UI） */
class TaskControl {
  paused: boolean = false;
  cancelled: boolean = false;
}

export class OpdsDownloadManager {
  private static instance: OpdsDownloadManager | null = null;
  private tasks: OpdsTask[] = [];
  private controls: Map<string, TaskControl> = new Map<string, TaskControl>();
  private running: Set<string> = new Set<string>();
  private ctx: common.UIAbilityContext | null = null;

  static shared(): OpdsDownloadManager {
    if (OpdsDownloadManager.instance === null) {
      OpdsDownloadManager.instance = new OpdsDownloadManager();
    }
    return OpdsDownloadManager.instance;
  }

  /** 页面启动时注入 context（写文件/Preferences 需要） */
  attach(ctx: common.UIAbilityContext): void {
    this.ctx = ctx;
    this.publish();
  }

  /** 从 AppStorage 恢复已发布的任务（应用重启后 AppStorage 不清） */
  tasksSnapshot(): OpdsTask[] {
    const stored: OpdsTask[] | undefined = AppStorage.get<OpdsTask[]>(OPDS_TASKS_KEY);
    if (stored !== undefined && stored.length > this.tasks.length) {
      this.tasks = stored.map((t: OpdsTask): OpdsTask => t.copy());
    }
    return this.tasks.map((t: OpdsTask): OpdsTask => t.copy());
  }

  /** 加入任务并立即开始（后台异步，不阻塞 UI） */
  enqueue(task: OpdsTask): void {
    if (this.tasks.some((t: OpdsTask): boolean => t.id === task.id)) {
      return;
    }
    this.tasks.push(task);
    this.controls.set(task.id, new TaskControl());
    this.publish();
    void this.run(task);
  }

  /** 暂停：在请求间隙生效，已发出的请求会跑完但不再发新请求 */
  pause(id: string): void {
    const c: TaskControl | undefined = this.controls.get(id);
    if (c !== undefined) {
      c.paused = true;
    }
    this.update(id, OPDS_TASK_PAUSED, '已暂停', -1);
  }

  /** 继续 */
  resume(id: string): void {
    const c: TaskControl | undefined = this.controls.get(id);
    if (c !== undefined) {
      c.paused = false;
    }
    this.update(id, OPDS_TASK_DOWNLOADING, '继续下载', -1);
  }

  /** 停止（取消）：下载循环检测到后终止，不写文件不入书 */
  stop(id: string): void {
    const c: TaskControl | undefined = this.controls.get(id);
    if (c !== undefined) {
      c.cancelled = true;
    }
    this.update(id, OPDS_TASK_CANCELLED, '已停止', -1);
  }

  /** 删除任务记录（运行中的先 stop 再删） */
  remove(id: string): void {
    const c: TaskControl | undefined = this.controls.get(id);
    if (c !== undefined && !c.cancelled) {
      c.cancelled = true;
    }
    this.tasks = this.tasks.filter((t: OpdsTask): boolean => t.id !== id);
    this.controls.delete(id);
    this.publish();
  }

  /** 清除已完成/失败/停止的任务 */
  clearFinished(): void {
    this.tasks = this.tasks.filter((t: OpdsTask): boolean => t.isActive);
    this.publish();
  }

  /** 重试失败/停止的任务 */
  retry(id: string): void {
    const t: OpdsTask | undefined = this.tasks.find((x: OpdsTask): boolean => x.id === id);
    if (t === undefined || t.isActive) {
      return;
    }
    const c: TaskControl = new TaskControl();
    this.controls.set(id, c);
    t.state = OPDS_TASK_WAITING;
    t.phase = '准备重试';
    t.percent = 0;
    t.error = '';
    this.publish();
    void this.run(t);
  }

  private update(id: string, state: string, phase: string, percent: number): void {
    const t: OpdsTask | undefined = this.tasks.find((x: OpdsTask): boolean => x.id === id);
    if (t === undefined) return;
    t.state = state;
    t.phase = phase;
    if (percent >= 0) t.percent = percent;
    this.publish();
  }

  /** 整体替换数组引用，触发 @StorageLink 刷新 */
  private publish(): void {
    AppStorage.setOrCreate<OpdsTask[]>(OPDS_TASKS_KEY, this.tasks.map((t: OpdsTask): OpdsTask => t.copy()));
  }

  private delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      setTimeout((): void => { resolve(); }, ms);
    });
  }

  /** 等待暂停结束；返回 false 表示期间被取消 */
  private async waitWhilePaused(control: TaskControl): Promise<boolean> {
    while (control.paused && !control.cancelled) {
      await this.delay(500);
    }
    return !control.cancelled;
  }

  /** 下载主流程 */
  private async run(task: OpdsTask): Promise<void> {
    if (this.running.has(task.id)) return;
    this.running.add(task.id);
    const control: TaskControl | undefined = this.controls.get(task.id);
    if (control === undefined) {
      this.running.delete(task.id);
      return;
    }
    try {
      if (!(await this.waitWhilePaused(control))) return;
      task.state = OPDS_TASK_DOWNLOADING;
      this.publish();

      // 1. 下载（5xx/空响应重试，最长 3 分钟；暂停/停止可中断）
      const bytes: Uint8Array | null = await this.downloadWithWait(task, control);
      if (bytes === null) return; // 取消或失败（状态已更新）

      if (!(await this.waitWhilePaused(control))) return;
      task.state = OPDS_TASK_SAVING;
      task.percent = 60;
      task.phase = '正在写入';
      this.publish();

      // 2. 写沙箱 books/
      if (this.ctx === null) {
        throw new Error('未初始化应用上下文');
      }
      const dirPath: string = `${FileUtils.filesDir()}/${LOCAL_BOOK_DIR_NAME}`;
      if (!fs.accessSync(dirPath)) fs.mkdirSync(dirPath);
      const safeName: string = `${Date.now()}_${task.title.replace(/[\\/:*?"<>|]/g, '_')}.${this.suffixOf(task)}`;
      const target: string = `${dirPath}/${safeName}`;
      const file = fs.openSync(target, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      try {
        // 鸿蒙 fs.writeSync 对大 Uint8Array 视图（byteOffset/byteLength）会报
        // "Invalid argument. Write failed. Invalid arraybuffer or options"。
        // 分块写：每块用独立 ArrayBuffer（slice 掉视图偏移），规避该限制。
        const CHUNK: number = 1024 * 1024;
        let written: number = 0;
        while (written < bytes.length) {
          const end: number = Math.min(written + CHUNK, bytes.length);
          const chunk: Uint8Array = bytes.subarray(written, end);
          const buf: ArrayBuffer = chunk.buffer.slice(chunk.byteOffset,
            chunk.byteOffset + chunk.byteLength) as ArrayBuffer;
          fs.writeSync(file.fd, buf);
          written = end;
        }
      } finally {
        fs.closeSync(file);
      }
      if (control.cancelled) return;

      // 3. EPUB 解析 + 入库（本地书路径）
      task.percent = 75;
      task.phase = '正在解析目录';
      this.publish();
      const toc: LocalBookTocResult = await LocalBookLoader.loadToc(target);
      if (toc.chapters.length === 0) {
        throw new Error(toc.error.length > 0 ? toc.error : '没有解析到章节');
      }
      if (control.cancelled) return;

      task.percent = 90;
      task.phase = '正在加入书架';
      this.publish();
      const store = await DbProvider.awaitStore();
      const repo: BookRepository = new BookRepository(store);
      const book: Book = new Book();
      book.bookUrl = target;
      book.name = task.title;
      book.author = task.author;
      book.intro = task.summary;
      book.origin = BOOK_LOCAL_TAG;
      book.originName = task.sourceName.length > 0 ? task.sourceName : 'OPDS';
      // OPDS 条目的远程封面 URL 优先：书架 Image 对 http 封面支持最稳；
      // 本地 epub 内嵌封面（toc.coverPath）作兜底（无 OPDS 封面时）。
      book.coverUrl = task.coverUrl.length > 0 ? task.coverUrl : toc.coverPath;
      book.type = (toc.imageBook ? 2 : BOOK_TYPE_TEXT) | BOOK_TYPE_LOCAL;
      book.charset = toc.charset;
      book.totalChapterNum = toc.chapters.length;
      book.latestChapterTitle = toc.chapters[toc.chapters.length - 1].title;
      book.latestChapterTime = Date.now();
      book.canUpdate = false;
      book.customTag = task.sourceName.length > 0 ? task.sourceName : 'OPDS';
      await repo.addBook(book, toc.chapters);

      task.state = OPDS_TASK_DONE;
      task.phase = `完成，共 ${toc.chapters.length} 章`;
      task.percent = 100;
      task.bookPath = target;
      task.chapterCount = toc.chapters.length;
      this.publish();
    } catch (e) {
      task.state = OPDS_TASK_FAILED;
      task.phase = '失败';
      task.error = (e as Error).message;
      this.publish();
    } finally {
      this.running.delete(task.id);
    }
  }

  /** 本地扩展名：优先用解析层算好的 ext，否则兜底 resolveExt（已修复 epub+zip 误判） */
  private suffixOf(task: OpdsTask): string {
    if (task.ext.length > 0) return task.ext;
    const ext: string = resolveExt(task.url, task.format);
    return ext.length > 0 ? ext : 'epub';
  }

  /** 带 3 分钟等待的重试下载；被取消/失败返回 null（状态已写好） */
  private async downloadWithWait(task: OpdsTask, control: TaskControl): Promise<Uint8Array | null> {
    const deadline: number = Date.now() + WAIT_LIMIT_MS;
    let attempt: number = 0;
    let resp = await HttpClient.get(task.url);
    while (true) {
      if (control.cancelled) {
        this.update(task.id, OPDS_TASK_CANCELLED, '已停止', -1);
        return null;
      }
      const empty: boolean = resp.bytes === undefined || resp.bytes.length === 0;
      const retryable: boolean = !resp.ok && resp.code >= 500 && resp.code < 600;
      if (!retryable && !empty) {
        if (!resp.ok) {
          this.update(task.id, OPDS_TASK_FAILED, '失败', -1);
          task.error = `HTTP ${resp.code} ${resp.error}`;
          this.publish();
          return null;
        }
        return resp.bytes as Uint8Array;
      }
      if (!retryable && empty && resp.ok) {
        this.update(task.id, OPDS_TASK_FAILED, '空响应', -1);
        task.error = '空响应';
        this.publish();
        return null;
      }
      if (Date.now() >= deadline) {
        this.update(task.id, OPDS_TASK_FAILED, '超时', -1);
        task.error = `等待 3 分钟后源站仍未生成（HTTP ${resp.code}）`;
        this.publish();
        return null;
      }
      attempt++;
      const waited: number = Math.round((Date.now() - (deadline - WAIT_LIMIT_MS)) / 1000);
      this.update(task.id, OPDS_TASK_DOWNLOADING,
        `源站正在生成 epub，已等待 ${waited}s（第 ${attempt} 次重试）`,
        Math.min(50, 10 + Math.round(waited / 3)));
      if (!(await this.waitWhilePaused(control))) return null;
      await this.delay(Math.min(10000, 2000 + attempt * 1000));
      if (!(await this.waitWhilePaused(control))) return null;
      resp = await HttpClient.get(task.url);
    }
  }
}
