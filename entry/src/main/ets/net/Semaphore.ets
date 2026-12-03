/**
 * 迁移自 legado: app/src/main/java/io/legado/app/help/ConcurrentRateLimiter.kt
 *   （该文件未纳入本次参考集，语义按 help/http/HttpHelper.kt 里的用法重写：
 *     `ConcurrentRateLimiter(chain.request().tag(BaseSource::class.java)).withLimitBlocking { chain.proceed(...) }`
 *    即「同一书源的请求排队、并发数受限」）
 * 差异：
 *   · Kotlin 用阻塞线程的 Semaphore/BlockingQueue；ArkTS 没有阻塞语义，
 *     改成 Promise 等待队列（FIFO，先到先得，不会饿死）
 *   · legado 按 BaseSource 限流；这里做成通用「全局 + 按 key」两级限流，
 *     key 由调用方给（HttpClient 传二级域名），网络层因此不依赖 core/ 的类型
 *   · 额外支持 per-key 最小请求间隔（legado 的 rateLimit），默认 0 = 不限
 *   · 许可数可在运行期调整（resize），不需要重建实例
 *
 * 用法：
 *   const sem = new Semaphore(8);
 *   const text = await sem.withPermit(() => doIo());
 *
 *   const limiter = new DomainLimiter(16, 4);           // 全局 16 / 单域 4
 *   const resp = await limiter.run('example.com', () => request(...));
 */

/** 等待中的许可申请；resolve(true) 表示拿到许可 */
class Waiter {
  resolve: (granted: boolean) => void;
  /** setTimeout 句柄，-1 表示无超时定时器 */
  timerId: number = -1;

  constructor(resolve: (granted: boolean) => void) {
    this.resolve = resolve;
  }
}

/**
 * 计数信号量。许可用尽时 acquire() 挂起，release() 时按 FIFO 转让给下一个等待者。
 *
 * 不变量：inUse ∈ [0, maxPermits]，available = maxPermits - inUse。
 * 所有等待者都靠 release()/resize() 里的 pump() 唤醒，不存在"许可凭空多出来"的路径。
 */
export class Semaphore {
  private maxPermitsValue: number;
  private inUse: number = 0;
  private waiters: Array<Waiter> = [];
  /** 观测用：历史最大同时占用数 */
  private peak: number = 0;

  constructor(permits: number) {
    this.maxPermitsValue = permits > 0 ? Math.floor(permits) : 1;
  }

  /** 许可上限 */
  get maxPermits(): number {
    return this.maxPermitsValue;
  }

  /** 当前空闲许可数 */
  get available(): number {
    const n = this.maxPermitsValue - this.inUse;
    return n > 0 ? n : 0;
  }

  /** 当前占用许可数 */
  get active(): number {
    return this.inUse;
  }

  /** 排队等待的任务数 */
  get waiting(): number {
    return this.waiters.length;
  }

  /** 历史最大同时占用数（调参用） */
  get peakUsage(): number {
    return this.peak;
  }

  /** 立即尝试拿许可，失败返回 false（不排队） */
  tryAcquire(): boolean {
    if (this.inUse < this.maxPermitsValue) {
      this.inUse++;
      if (this.inUse > this.peak) {
        this.peak = this.inUse;
      }
      return true;
    }
    return false;
  }

  /** 拿许可，拿不到就排队等（无超时） */
  async acquire(): Promise<void> {
    if (this.tryAcquire()) {
      return;
    }
    // 这里是"包一层外部回调"的合法场景：唤醒源只有 release()/resize()，
    // 没有更简单的 await 表达方式。
    await new Promise<void>((resolve: () => void) => {
      this.waiters.push(new Waiter((granted: boolean) => {
        resolve();
      }));
    });
  }

  /**
   * 拿许可，超时放弃（返回 false）。超时后不会泄漏等待者。
   */
  async acquireTimeout(timeoutMs: number): Promise<boolean> {
    if (this.tryAcquire()) {
      return true;
    }
    if (timeoutMs <= 0) {
      return false;
    }
    const ok: boolean = await new Promise<boolean>((resolve: (granted: boolean) => void) => {
      const w = new Waiter(resolve);
      w.timerId = setTimeout(() => {
        const idx = this.waiters.indexOf(w);
        if (idx >= 0) {
          this.waiters.splice(idx, 1);
        }
        w.timerId = -1;
        resolve(false);
      }, timeoutMs);
      this.waiters.push(w);
    });
    return ok;
  }

  /** 归还许可，立刻转让给最早等待者（若有） */
  release(): void {
    if (this.inUse > 0) {
      this.inUse--;
    }
    this.pump();
  }

  /** 调整许可上限。扩容立刻唤醒等待者；缩容只影响后续发放，不回收已发出的许可 */
  resize(permits: number): void {
    const n = permits > 0 ? Math.floor(permits) : 1;
    this.maxPermitsValue = n;
    this.pump();
  }

  /** 把当前所有等待者以「取消」方式清空（用于 shutdown / 测试） */
  drainWaiters(): void {
    const list = this.waiters;
    this.waiters = [];
    for (let i = 0; i < list.length; i++) {
      const w = list[i];
      if (w.timerId >= 0) {
        clearTimeout(w.timerId);
        w.timerId = -1;
      }
      w.resolve(false);
    }
  }

  /** 拿许可执行任务，无论成功失败都归还 */
  async withPermit<T>(task: () => Promise<T>): Promise<T> {
    await this.acquire();
    try {
      return await task();
    } finally {
      this.release();
    }
  }

  /** 空闲许可 > 0 时，把许可直接转让给队首等待者（inUse 不回落，保持不变量） */
  private pump(): void {
    while (this.waiters.length > 0 && this.inUse < this.maxPermitsValue) {
      const w = this.waiters.shift();
      if (w === undefined) {
        return;
      }
      if (w.timerId >= 0) {
        clearTimeout(w.timerId);
        w.timerId = -1;
      }
      this.inUse++;
      if (this.inUse > this.peak) {
        this.peak = this.inUse;
      }
      w.resolve(true);
    }
  }
}

/** DomainLimiter 的结构快照，给日志/调试面板用 */
export interface LimiterStats {
  globalLimit: number;
  globalActive: number;
  globalWaiting: number;
  domainLimit: number;
  /** 已建过桶的 key 数量（同域 + 书源 key 合计） */
  bucketCount: number;
}

/** 每个 key 的桶：信号量 + 上次请求完成时间（用于最小间隔） */
class LimitBucket {
  sem: Semaphore;
  /** 上次请求结束的时间戳（ms） */
  lastFinish: number = 0;
  /** 该 key 自定义的并发上限（0 = 用 DomainLimiter 的全局单 key 值） */
  customLimit: number = 0;
  /** 该 key 自定义的最小请求间隔（ms，0 = 用全局值） */
  customInterval: number = 0;

  constructor(sem: Semaphore) {
    this.sem = sem;
  }
}

/**
 * 两级并发限流 + 可选的按 key 最小间隔。
 * 先拿全局许可再拿桶许可，两层都在 finally 里归还，串行化路径不会泄漏许可。
 */
export class DomainLimiter {
  /**
   * 桶数量上限。全扫几千个书源时，每个书源 url / 每个域名都会建一个桶，
   * 而桶**从来不会被回收**（dropBucket 没人调）—— 扫几轮下来 Map 只增不减。
   * 超过上限就淘汰空闲桶（没有在飞请求、没有排队、没有自定义并发率）。
   */
  private static readonly BUCKET_LIMIT: number = 2000;
  private globalSem: Semaphore;
  private globalLimitValue: number;
  private bucketLimitValue: number;
  private minIntervalValue: number;
  private buckets: Map<string, LimitBucket> = new Map<string, LimitBucket>();

  /**
   * @param globalLimit 全局并发上限（<=0 时取 1）
   * @param bucketLimit 单 key（同域/同书源）并发上限（<=0 时取 1）
   * @param minIntervalMs 同 key 两次请求的最小间隔（ms，0 = 不限）
   */
  constructor(globalLimit: number, bucketLimit: number, minIntervalMs: number = 0) {
    this.globalLimitValue = globalLimit > 0 ? Math.floor(globalLimit) : 1;
    this.bucketLimitValue = bucketLimit > 0 ? Math.floor(bucketLimit) : 1;
    this.minIntervalValue = minIntervalMs > 0 ? minIntervalMs : 0;
    this.globalSem = new Semaphore(this.globalLimitValue);
  }

  get globalLimit(): number {
    return this.globalLimitValue;
  }

  get bucketLimit(): number {
    return this.bucketLimitValue;
  }

  /** 全局并发 */
  setGlobalLimit(n: number): void {
    this.globalLimitValue = n > 0 ? Math.floor(n) : 1;
    this.globalSem.resize(this.globalLimitValue);
  }

  /** 单 key 并发（只影响之后新取到的桶许可发放；已有桶就地 resize） */
  setBucketLimit(n: number): void {
    const v = n > 0 ? Math.floor(n) : 1;
    this.bucketLimitValue = v;
    this.buckets.forEach((bucket: LimitBucket) => {
      // 有自定义并发率的桶（书源设过 concurrentRate）不受全局单域上限影响
      if (bucket.customLimit <= 0) {
        bucket.sem.resize(v);
      }
    });
  }

  /** 同 key 最小间隔（ms） */
  setMinInterval(ms: number): void {
    this.minIntervalValue = ms > 0 ? ms : 0;
  }

  /**
   * 按 key 设置并发率（书源 concurrentRate 用）。
   * @param key 限流桶 key（通常是书源 url / 域名）
   * @param limit 该 key 允许的并发数（<=0 表示恢复默认）
   * @param intervalMs 同 key 两次请求的最小间隔（<=0 表示恢复默认）
   */
  setRateFor(key: string, limit: number, intervalMs: number): void {
    if (key.length === 0) {
      return;
    }
    const bucket: LimitBucket = this.bucketOf(key);
    bucket.customLimit = limit > 0 ? Math.floor(limit) : 0;
    bucket.customInterval = intervalMs > 0 ? intervalMs : 0;
    bucket.sem.resize(bucket.customLimit > 0 ? bucket.customLimit : this.bucketLimitValue);
  }

  /**
   * 在限流下执行任务。
   * @param key 限流桶 key；传空串表示只受全局限制
   */
  async run<T>(key: string, task: () => Promise<T>): Promise<T> {
    await this.globalSem.acquire();
    try {
      if (key.length === 0) {
        return await task();
      }
      const bucket = this.bucketOf(key);
      await bucket.sem.acquire();
      try {
        await this.waitMinInterval(bucket);
        const result = await task();
        return result;
      } finally {
        bucket.lastFinish = Date.now();
        bucket.sem.release();
      }
    } finally {
      this.globalSem.release();
    }
  }

  /** 不排队：能立刻拿到两层许可就执行，否则返回 fallback */
  async tryRun<T>(key: string, task: () => Promise<T>, fallback: T): Promise<T> {
    if (!this.globalSem.tryAcquire()) {
      return fallback;
    }
    try {
      if (key.length === 0) {
        return await task();
      }
      const bucket = this.bucketOf(key);
      if (!bucket.sem.tryAcquire()) {
        return fallback;
      }
      try {
        await this.waitMinInterval(bucket);
        const result = await task();
        return result;
      } finally {
        bucket.lastFinish = Date.now();
        bucket.sem.release();
      }
    } finally {
      this.globalSem.release();
    }
  }

  /**
   * 淘汰空闲桶，把桶数量压到 limit 以内。
   * 只删「没有在飞请求 / 没有排队 / 没有自定义并发率」的桶，删了不影响限流语义。
   * @returns 实际删掉的数量
   */
  pruneIdleBuckets(limit: number): number {
    if (this.buckets.size <= limit) {
      return 0;
    }
    let removed: number = 0;
    const keys: string[] = Array.from(this.buckets.keys());
    for (let i = 0; i < keys.length; i++) {
      if (this.buckets.size <= limit) {
        break;
      }
      const bucket: LimitBucket | undefined = this.buckets.get(keys[i]);
      if (bucket === undefined) {
        continue;
      }
      if (bucket.sem.active === 0 && bucket.sem.waiting === 0 && bucket.customLimit <= 0) {
        this.buckets.delete(keys[i]);
        removed++;
      }
    }
    return removed;
  }

  /** 丢掉某个 key 的桶（书源删除/域名切换时回收内存） */
  dropBucket(key: string): void {
    this.buckets.delete(key);
  }

  /** 清空全部桶（桶里还有在飞请求时不要调用） */
  dropAllBuckets(): void {
    this.buckets.clear();
  }

  stats(): LimiterStats {
    const s: LimiterStats = {
      globalLimit: this.globalLimitValue,
      globalActive: this.globalSem.active,
      globalWaiting: this.globalSem.waiting,
      domainLimit: this.bucketLimitValue,
      bucketCount: this.buckets.size
    };
    return s;
  }

  private bucketOf(key: string): LimitBucket {
    if (this.buckets.size >= DomainLimiter.BUCKET_LIMIT) {
      this.pruneIdleBuckets(DomainLimiter.BUCKET_LIMIT - 1);
    }
    const exist = this.buckets.get(key);
    if (exist !== undefined) {
      return exist;
    }
    const created = new LimitBucket(new Semaphore(this.bucketLimitValue));
    this.buckets.set(key, created);
    return created;
  }

  /** 同 key 最小间隔：距上次请求完成不足 interval 时补 sleep（优先用该 key 自定义值） */
  private async waitMinInterval(bucket: LimitBucket): Promise<void> {
    const interval: number = bucket.customInterval > 0 ? bucket.customInterval : this.minIntervalValue;
    if (interval <= 0 || bucket.lastFinish <= 0) {
      return;
    }
    const elapsed = Date.now() - bucket.lastFinish;
    const gap = interval - elapsed;
    if (gap > 0) {
      await sleep(gap);
    }
  }
}

/** 毫秒级延时（包 setTimeout，网络层的退避/限速都用它） */
export function sleep(ms: number): Promise<void> {
  if (ms <= 0) {
    return Promise.resolve();
  }
  return new Promise<void>((resolve: () => void) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}
