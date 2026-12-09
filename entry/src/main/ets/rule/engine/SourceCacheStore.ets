/**
 * 书源 `cache.*` 的存储层。
 *
 * 上游 legado 的 CacheManager 是「内存 Map + SharedPreferences 落盘」，
 * 书源用它记设备 ID、签到状态、临时 token（4083 个启用源里 `cache.get` 122 处、
 * `cache.put` 89 处）。
 *
 * ## 为什么必须是同步的
 *
 * @js 段是同步求值（`var x = cache.get('k')`），拿不到 Promise。
 * 所以**内存 Map 是主存储**，落盘只能「写后异步批量做」：
 *   put → 改内存 + 记 dirty → 800ms 防抖 → 一次性写 prefs（只 flush 一次）
 *
 * ## 三层结构
 *
 *   内存 Map（同步读写，脚本用这一层）
 *     ↕ 防抖批量落盘
 *   preferences（键带 `sc:` 前缀，跨进程存活）
 *     ↕ 每次落盘后再写一份原子备份（防 prefs 被清/迁移失败）
 *   filesDir/source-cache/backup.json（带时间戳的全量快照）
 *
 * 启动时若 prefs 里没有任何 `sc:` 键而备份文件存在，自动从备份恢复一次
 * （典型场景：用户清过应用数据但文件还在，或 prefs 迁移中断）。
 *
 * ## 键前缀约定
 *
 *   · `loginHeader_<sourceKey>` —— 登录后请求头（source.getLoginHeaderMap 读它）
 *   · `loginInfo_<sourceKey>`   —— 登录信息（source.getLoginInfoMap 读它）
 *   · 其余键由书源自定义，按 `<sourceKey>@<key>` 分源隔离，避免不同源互相覆盖
 */
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppPrefs } from '../../utils/AppPrefs';
import { FileUtils } from '../../utils/FileUtils';

const DOMAIN: number = 0x1A2B;
const TAG: string = 'SourceCacheStore';

/**
 * 日志包装。
 *
 * 为什么不直接调 hilog：`@kit.PerformanceAnalysisKit` 在 Node 单测里是空桩，
 * `hilog` 为 undefined，直接 `.info(...)` 会让**落盘路径**在测试中抛错
 * （表现为 "Cannot read properties of undefined (reading 'info')"）。
 * 日志永远不该影响功能，所以统一吞掉。
 */
function logInfo(message: string): void {
  try {
    hilog.info(DOMAIN, TAG, '%{public}s', message);
  } catch (e) {
    // 测试环境 / 无日志能力：忽略
  }
}

function logError(message: string): void {
  try {
    hilog.error(DOMAIN, TAG, '%{public}s', message);
  } catch (e) {
    // 同上
  }
}

/** prefs 里的键前缀，避免和其它设置项撞名 */
const PREFS_PREFIX: string = 'sc:';
/** 落盘防抖：脚本一次会话里可能连续写几十次，攒起来一次落盘 */
const FLUSH_DELAY_MS: number = 800;
/** 备份节流：落盘很频繁，但备份文件不用每次都重写 */
const BACKUP_MIN_INTERVAL_MS: number = 30000;
/**
 * 内存条目上限。
 *
 * 书源可以往 cache 里写任意 key（`cache.put` / `putFile` 存字体图片的 base64），
 * 之前没有任何上限也没有淘汰策略 —— 4083 个源长时间全扫，内存与 backup.json
 * 单调增长，属于慢性的内存泄漏。
 */
const MAX_ENTRIES: number = 4000;
/** 单值上限：超了就丢弃并记日志，避免一条大 base64 把内存和备份一起拖垮 */
const MAX_VALUE_CHARS: number = 512 * 1024;
/** 连续落盘失败次数上限：超过就放弃这批，避免无限重试耗电 */
const MAX_FLUSH_RETRY: number = 5;
/**
 * 备份文件的总字符上限。
 *
 * backup() 是**主线程同步** JSON.stringify 整个内存表，`putFile` 存的 base64
 * （字体/图片）单条就能有几百 KB。不设上限时条目攒多了，这一步会变成可感知的
 * 卡顿，极端情况下 stringify 本身就 OOM。超限就只备份前面这部分并记日志。
 */
const MAX_BACKUP_CHARS: number = 8 * 1024 * 1024;

export class SourceCacheStore {
  /** 内存主体：完整键 → 字符串值。二进制（putFile）以 base64 存同一张表 */
  private static memory: Map<string, string> = new Map<string, string>();
  /** 已变更、待落盘的键（值为空串表示要删除） */
  private static dirty: Map<string, string> = new Map<string, string>();
  /** 绑定的 Context（未绑定时纯内存，测试与无 Context 环境就是这种状态） */
  private static ctx: common.Context | null = null;
  /** 是否已从 prefs 载入过 */
  private static loaded: boolean = false;
  /** 防抖定时器（-1 = 未启动） */
  private static flushTimer: number = -1;
  /** 连续落盘失败次数（成功后归零） */
  private static flushRetry: number = 0;
  /**
   * 本进程已写过/删过的键（载入水位）。
   *
   * 光用「memory 里没有这个键」判断不够：脚本在 loadAll 完成前就
   * `cache.put(k, '')`（删除语义）时，memory 里没有 k，载入会把磁盘旧值复活。
   * 有水位就能认出「这个键本进程动过，比磁盘新」。
   */
  private static touched: Set<string> = new Set<string>();
  /** 上次写备份的时间（节流用） */
  private static lastBackupAt: number = 0;

  // ────────────────────────── 生命周期 ──────────────────────────

  /**
   * 绑定 Context 并异步载入已落盘的数据。
   *
   * 同步部分只记 ctx；载入是异步的（prefs 读取）。载入时**内存优先** ——
   * 启动早期写入的值不会被磁盘旧值覆盖。
   */
  static attach(ctx: common.Context): void {
    if (ctx === null || ctx === undefined) {
      return;
    }
    SourceCacheStore.ctx = ctx;
    if (!SourceCacheStore.loaded) {
      void SourceCacheStore.loadAll();
    }
    logInfo('attach ok');
  }

  static isAttached(): boolean {
    return SourceCacheStore.ctx !== null;
  }

  /** 从 prefs 载入全部 `sc:` 键；prefs 为空时尝试从备份恢复 */
  static async loadAll(): Promise<void> {
    const ctx: common.Context | null = SourceCacheStore.ctx;
    if (ctx === null) {
      return;
    }
    try {
      const stored: Map<string, string> = await AppPrefs.getByPrefix(ctx, PREFS_PREFIX);
      if (stored.size === 0) {
        // prefs 里没有：可能是首装、或被清了数据。备份还在就恢复一次。
        const restored: number = await SourceCacheStore.restoreFromBackup();
        if (restored > 0) {
          SourceCacheStore.loaded = true;
        }
        return;
      }
      stored.forEach((v: string, k: string): void => {
        // 本进程动过这个键（写入**或删除**）→ 内存状态比磁盘新，不覆盖。
        // 只判 memory.has 会漏掉「启动早期被删掉的键」：删了以后 memory 里没有，
        // 载入就把磁盘旧值复活了。
        if (SourceCacheStore.touched.has(k)) {
          return;
        }
        if (!SourceCacheStore.memory.has(k)) {
          SourceCacheStore.memory.set(k, v);
        }
      });
      SourceCacheStore.loaded = true;
      logInfo(`loadAll ok: ${stored.size}`);
    } catch (e) {
      // 载入失败保持纯内存可用，不影响阅读
    }
  }

  // ────────────────────────── 同步读写（脚本用） ──────────────────────────

  /** 拼完整键：按源隔离，避免同名键在不同书源之间串味 */
  static fullKey(sourceKey: string, key: string): string {
    const s: string = sourceKey.trim();
    return s.length === 0 ? key : `${s}@${key}`;
  }

  /** 直接按**完整键**读（登录头这类键由上游约定了字面量形态，不加源前缀） */
  static getRaw(fullKey: string): string {
    const v: string | undefined = SourceCacheStore.memory.get(fullKey);
    return v === undefined ? '' : v;
  }

  /** 直接按**完整键**写 */
  static putRaw(fullKey: string, value: string): void {
    SourceCacheStore.write(fullKey, value);
  }

  static get(sourceKey: string, key: string): string {
    return SourceCacheStore.getRaw(SourceCacheStore.fullKey(sourceKey, key));
  }

  static put(sourceKey: string, key: string, value: string): void {
    SourceCacheStore.write(SourceCacheStore.fullKey(sourceKey, key), value);
  }

  static delete(sourceKey: string, key: string): void {
    SourceCacheStore.write(SourceCacheStore.fullKey(sourceKey, key), '');
  }

  /** 「登录后请求头」的缓存键（上游就是 `loginHeader_<key>` 这个字面量） */
  static loginHeaderKey(sourceKey: string): string {
    return `loginHeader_${sourceKey}`;
  }

  /** 登录信息缓存键 */
  static loginInfoKey(sourceKey: string): string {
    return `loginInfo_${sourceKey}`;
  }

  /** 唯一的内存写入口：改内存 + 记 dirty + 安排落盘 */
  private static write(fullKey: string, value: string): void {
    if (fullKey.length === 0) {
      return;
    }
    if (value.length > MAX_VALUE_CHARS) {
      // 单条过大直接丢：写进去会把内存和 backup.json 一起拖垮，而且
      // AppPrefs.setBatch 是一批 Promise.all，一条超限会让整批回滚。
      logError(`cache value too large, dropped: ${fullKey} len=${value.length}`);
      return;
    }
    if (value.length === 0) {
      SourceCacheStore.memory.delete(fullKey);
    } else {
      SourceCacheStore.memory.set(fullKey, value);
      SourceCacheStore.evictIfNeeded(fullKey);
    }
    SourceCacheStore.touched.add(fullKey);
    SourceCacheStore.dirty.set(fullKey, value);
    SourceCacheStore.scheduleFlush();
  }

  /**
   * 超出条目上限时按写入顺序淘汰最老的（Map 迭代序 = 插入序）。
   *
   * 淘汰掉的键要同时标记成待删除（dirty 值为空串），否则 prefs 里会留着
   * 一份内存已经没有了的值 —— 下次启动又全被 loadAll 读回来，等于没淘汰。
   */
  private static evictIfNeeded(keepKey: string): void {
    const mem: Map<string, string> = SourceCacheStore.memory;
    if (mem.size <= MAX_ENTRIES) {
      return;
    }
    const keys: string[] = [];
    mem.forEach((v: string, k: string): void => {
      keys.push(k);
    });
    let evicted: number = 0;
    for (let i = 0; i < keys.length && mem.size > MAX_ENTRIES; i++) {
      const k: string = keys[i];
      if (k === keepKey) {
        continue;
      }
      mem.delete(k);
      SourceCacheStore.dirty.set(k, '');
      evicted++;
    }
    if (evicted > 0) {
      logInfo(`cache evicted ${evicted} entries (limit=${MAX_ENTRIES})`);
    }
  }

  // ────────────────────────── 落盘 ──────────────────────────

  /** 防抖安排一次落盘 */
  private static scheduleFlush(delayMs: number = FLUSH_DELAY_MS): void {
    if (SourceCacheStore.ctx === null) {
      return; // 未绑定：纯内存模式
    }
    if (SourceCacheStore.flushTimer >= 0) {
      return; // 已有待执行的落盘
    }
    SourceCacheStore.flushTimer = setTimeout((): void => {
      SourceCacheStore.flushTimer = -1;
      void SourceCacheStore.flushNow();
    }, delayMs);
  }

  /**
   * 立即落盘（进程退到后台 / 页面销毁时可主动调）。
   *
   * 一次 setBatch 只 flush 一次；删除项用 removeKeys 显式删键。
   */
  static async flushNow(): Promise<void> {
    const ctx: common.Context | null = SourceCacheStore.ctx;
    if (ctx === null || SourceCacheStore.dirty.size === 0) {
      return;
    }
    // 取走当前这批，期间新写入会重新排一次
    const batch: Map<string, string> = SourceCacheStore.dirty;
    SourceCacheStore.dirty = new Map<string, string>();
    const toSet: Map<string, string> = new Map<string, string>();
    const toDel: string[] = [];
    batch.forEach((v: string, k: string): void => {
      if (v.length === 0) {
        toDel.push(PREFS_PREFIX + k);
      } else {
        toSet.set(PREFS_PREFIX + k, v);
      }
    });
    try {
      await AppPrefs.setBatch(ctx, toSet);
      await AppPrefs.removeKeys(ctx, toDel);
    } catch (e) {
      // 落盘失败：把本批塞回去
      batch.forEach((v: string, k: string): void => {
        if (!SourceCacheStore.dirty.has(k)) {
          SourceCacheStore.dirty.set(k, v);
        }
      });
      SourceCacheStore.flushRetry = SourceCacheStore.flushRetry + 1;
      logError(`flush failed (${SourceCacheStore.flushRetry}/${MAX_FLUSH_RETRY}): ${e}`);
      // 关键：必须自己重排一次。scheduleFlush 只在 write() 里调，而书源
      // 常常写一次设备 ID / 签到标记就不再写了 —— 不重排的话这批数据会一直
      // 躺在内存里，直到进程被杀才丢（下次搜索重新初始化或直接 403）。
      if (SourceCacheStore.flushRetry < MAX_FLUSH_RETRY) {
        SourceCacheStore.scheduleFlush(FLUSH_DELAY_MS * SourceCacheStore.flushRetry);
      } else {
        logError('flush 连续失败已达上限，放弃这批数据');
      }
      return;
    }
    SourceCacheStore.flushRetry = 0;
    logInfo(`flush ok: set=${toSet.size} del=${toDel.length} total=${SourceCacheStore.memory.size}`);
    SourceCacheStore.maybeBackup();
  }

  // ────────────────────────── 备份 ──────────────────────────

  /** 备份文件路径 */
  static backupPath(): string {
    return `${FileUtils.filesDir()}/source-cache/backup.json`;
  }

  /**
   * 写一份全量备份（原子写，防写一半损坏）。
   *
   * 非强制模式下距上次备份不足 30s 就跳过 —— 落盘很频繁，
   * 每次落盘都重写备份会让写放大好几倍。
   *
   * @returns true = 本次确实写了文件
   */
  static async backup(force: boolean = false): Promise<boolean> {
    const now: number = Date.now();
    if (!force && now - SourceCacheStore.lastBackupAt < BACKUP_MIN_INTERVAL_MS) {
      return false;
    }
    if (!FileUtils.isInited()) {
      return false;
    }
    const entries: Record<string, string> = {};
    let usedChars: number = 0;
    let truncated: boolean = false;
    const keys: string[] = [];
    SourceCacheStore.memory.forEach((v: string, k: string): void => {
      keys.push(k);
    });
    for (let i = 0; i < keys.length; i++) {
      const v: string | undefined = SourceCacheStore.memory.get(keys[i]);
      if (v === undefined) {
        continue;
      }
      if (usedChars + v.length > MAX_BACKUP_CHARS) {
        truncated = true;
        break;
      }
      entries[keys[i]] = v;
      usedChars += v.length;
    }
    if (truncated) {
      logInfo(`backup truncated at ${MAX_BACKUP_CHARS} chars (kept ${Object.keys(entries).length}/${keys.length})`);
    }
    const payload: Record<string, ESObject> = {
      'version': 1,
      'createdAt': now,
      'count': Object.keys(entries).length,
      'entries': entries
    };
    const ok: boolean = await FileUtils.writeTextAtomic(
      SourceCacheStore.backupPath(), JSON.stringify(payload), 'utf-8');
    if (ok) {
      SourceCacheStore.lastBackupAt = now;
    }
    return ok;
  }

  private static maybeBackup(): void {
    void SourceCacheStore.backup(false);
  }

  /**
   * 从备份恢复（写回内存 + 落盘到 prefs）。
   *
   * 只在 prefs 里读不到数据时自动调用（见 loadAll）；也可在设置页手动触发。
   *
   * @returns 恢复的键数（0 = 没有备份或备份损坏）
   */
  static async restoreFromBackup(): Promise<number> {
    if (!FileUtils.isInited()) {
      return 0;
    }
    const p: string = SourceCacheStore.backupPath();
    if (!await FileUtils.exist(p)) {
      return 0;
    }
    let text: string = '';
    try {
      text = await FileUtils.readTextAuto(p);
    } catch (e) {
      return 0;
    }
    if (text.trim().length === 0) {
      return 0;
    }
    let entries: Record<string, ESObject> | null = null;
    try {
      const root: ESObject = JSON.parse(text) as ESObject;
      const rec: Record<string, ESObject> = root as Record<string, ESObject>;
      const inner: ESObject = rec['entries'];
      if (inner === null || inner === undefined) {
        return 0;
      }
      entries = inner as Record<string, ESObject>;
    } catch (e) {
      return 0;
    }
    if (entries === null) {
      return 0;
    }
    let n: number = 0;
    const keys: string[] = Object.keys(entries);
    for (let i: number = 0; i < keys.length; i++) {
      const v: ESObject = entries[keys[i]];
      if (typeof v === 'string' && (v as string).length > 0) {
        // 恢复也要过水位：本进程已经写过/删过的键不能被备份里的旧值覆盖
        if (SourceCacheStore.touched.has(keys[i])) {
          continue;
        }
        SourceCacheStore.memory.set(keys[i], v as string);
        SourceCacheStore.dirty.set(keys[i], v as string);
        n += 1;
      }
    }
    if (n > 0) {
      SourceCacheStore.loaded = true;
      SourceCacheStore.scheduleFlush();
    }
    return n;
  }

  /** 备份文件是否存在（设置页展示/调试用） */
  static async hasBackup(): Promise<boolean> {
    if (!FileUtils.isInited()) {
      return false;
    }
    return FileUtils.exist(SourceCacheStore.backupPath());
  }

  /**
   * 仅测试/调试用：清空内存与待落盘队列（不动 prefs 与备份）。
   * 同时把备份节流时间戳归零 —— 否则同一进程里第二次用例
   * 会因为「30s 内刚备份过」而断言失败。
   */
  static clear(): void {
    SourceCacheStore.memory.clear();
    SourceCacheStore.dirty.clear();
    // 水位与重试计数也要复位：clear() 是「完全重置」语义（测试与清缓存都用它），
    // 留着 touched 会让之后的 loadAll / restore 误以为「本进程动过这些键」而全部跳过。
    SourceCacheStore.touched.clear();
    SourceCacheStore.flushRetry = 0;
    SourceCacheStore.lastBackupAt = 0;
  }

  /** 当前内存条目数（调试用） */
  static size(): number {
    return SourceCacheStore.memory.size;
  }

  /** 待落盘条目数（调试/测试用） */
  static dirtySize(): number {
    return SourceCacheStore.dirty.size;
  }
}
