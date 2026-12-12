/**
 * 缓存管理页 ViewModel —— 一切会算错的逻辑都在这里。
 *
 * 迁移自 legado: ui/book/booklist 缓存统计 + help/cache/CacheManager.kt
 * （GPL-3.0）。本工程服务层 service/CacheManager.ets 已完成 1099 行实现，
 * 这里只做「UI 状态 + 口径换算 + 保护名单 + 二次确认的前置判断」。
 *
 * 为什么逻辑放这里：检查器会清空 build() 体，树内代码零类型检查（docs/UI-layer-verification-limits.md）。
 * 所以百分比钳制、容量换算、保护名单归一化、清理结果汇总全是普通 class 方法，
 * 可被 .compiler 真检查 + Node 转译断言。页面只做绑定与转发。
 *
 * 端口注入（不直接 import CacheManager）：测试用 FakeCacheStore 跑真逻辑，不碰真文件系统。
 */

import { CacheBookEntry, CacheOverview, ClearResult, CacheManager } from '../service/CacheManager';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/** 缓存服务端口（服务层 CacheManager 的静态 API 子集） */
export interface CacheStore {
  overview(quotaBytes: number): Promise<CacheOverview>;
  listBooks(): Promise<CacheBookEntry[]>;
  clearBook(bookUrl: string): Promise<ClearResult>;
  clearAll(): Promise<ClearResult>;
  clearByAge(days: number, protectBookUrls: string[]): Promise<ClearResult>;
  enforceQuota(maxBytes: number, protectBookUrls: string[]): Promise<ClearResult>;
  /** 自动维护：先按天数清老缓存，再按配额 LRU 清到上限内 */
  autoTrim(maxBytes: number, maxAgeDays: number, protectBookUrls: string[]): Promise<ClearResult>;
}

/** 设置持久化端口（只存 3 个键，不碰 DB） */
export interface CacheSettingsStore {
  readString(key: string, fallback: string): string;
  writeString(key: string, value: string): void;
}

export const CACHE_KEY_PROTECTED: string = 'cacheProtectedBooks';
export const CACHE_KEY_AGE_DAYS: string = 'cacheAgeDays';
export const CACHE_KEY_QUOTA_MB: string = 'cacheQuotaMb';
export const CACHE_DEFAULT_AGE_DAYS: number = 30;
export const CACHE_DEFAULT_QUOTA_MB: number = 0;
export const CACHE_MIN_AGE_DAYS: number = 1;
export const CACHE_MAX_AGE_DAYS: number = 365;
export const CACHE_MIN_QUOTA_MB: number = 0;
export const CACHE_MAX_QUOTA_MB: number = 40960;
export const CACHE_MB_BYTES: number = 1024 * 1024;

/** 单条书缓存的 UI 视图（扁平字段，避免嵌套对象 @Observed 不刷新） */
export class CacheBookRow {
  bookUrl: string = '';
  bookName: string = '';
  sizeText: string = '';
  chapterCount: number = 0;
  lastWriteAt: number = 0;
  protected: boolean = false;
  constructor(entry: CacheBookEntry, protectedUrls: string[]) {
    this.bookUrl = entry.bookUrl;
    this.bookName = entry.bookName.length > 0 ? entry.bookName : '(未命名书籍)';
    this.sizeText = entry.sizeText;
    this.chapterCount = entry.chapterCount;
    this.lastWriteAt = entry.lastWriteAt;
    this.protected = protectedUrls.indexOf(entry.bookUrl) >= 0;
  }
}

/** 清理结果的 UI 展示态 */
export class CacheClearSummary {
  freedText: string = '';
  removedBooks: number = 0;
  removedChapters: number = 0;
  stillOverQuota: boolean = false;
  constructor(result: ClearResult) {
    this.freedText = result.freedText;
    this.removedBooks = result.removedBooks;
    this.removedChapters = result.removedChapters;
    this.stillOverQuota = result.stillOverQuota;
  }
  isEmpty(): boolean {
    return this.removedBooks === 0 && this.removedChapters === 0;
  }
}

/** 容量百分比钳制（0..100；NaN / 无穷一律 0） */
export function clampPercent(value: number): number {
  if (!Number.isFinite(value)) {
    return 0;
  }
  if (value < 0) {
    return 0;
  }
  if (value > 100) {
    return 100;
  }
  return value;
}

/** 天数钳制（脏配置/手改 JSON 不崩） */
export function normalizeAgeDays(value: number): number {
  if (!Number.isFinite(value)) {
    return CACHE_DEFAULT_AGE_DAYS;
  }
  const n: number = Math.floor(value);
  if (n < CACHE_MIN_AGE_DAYS) {
    return CACHE_MIN_AGE_DAYS;
  }
  if (n > CACHE_MAX_AGE_DAYS) {
    return CACHE_MAX_AGE_DAYS;
  }
  return n;
}

/** 配额 MB 钳制（0 = 不限制） */
export function normalizeQuotaMb(value: number): number {
  if (!Number.isFinite(value)) {
    return CACHE_DEFAULT_QUOTA_MB;
  }
  const n: number = Math.floor(value);
  if (n < CACHE_MIN_QUOTA_MB) {
    return CACHE_MIN_QUOTA_MB;
  }
  if (n > CACHE_MAX_QUOTA_MB) {
    return CACHE_MAX_QUOTA_MB;
  }
  return n;
}

export class CacheManageViewModel {
  private store: CacheStore;
  private settings: CacheSettingsStore;

  // ── 概览（扁平字段）──
  totalBytes: number = 0;
  sizeText: string = '0 B';
  bookCount: number = 0;
  chapterCount: number = 0;
  quotaBytes: number = 0;
  quotaText: string = '';
  usagePercent: number = 0;

  // ── 列表与筛选 ──
  rows: CacheBookRow[] = [];
  /** 显示模式：false=全部，true=仅未保护（可在页面切换） */
  onlyUnprotected: boolean = false;
  searchText: string = '';

  // ── 清理设置 ──
  protectedUrls: string[] = [];
  ageDays: number = CACHE_DEFAULT_AGE_DAYS;
  quotaMb: number = CACHE_DEFAULT_QUOTA_MB;

  // ── UI 状态 ──
  busy: boolean = false;
  errorText: string = '';
  toastText: string = '';
  lastClear: CacheClearSummary | null = null;

  constructor(store: CacheStore, settings: CacheSettingsStore) {
    this.store = store;
    this.settings = settings;
    this.loadSettings();
  }

  /** 从持久化端口恢复保护名单与阈值（脏 JSON 兜底，不抛） */
  loadSettings(): void {
    this.protectedUrls = CacheManageViewModel.parseUrls(
      this.settings.readString(CACHE_KEY_PROTECTED, '[]')
    );
    this.ageDays = normalizeAgeDays(
      CacheManageViewModel.parseNumber(this.settings.readString(CACHE_KEY_AGE_DAYS,
        String(CACHE_DEFAULT_AGE_DAYS)))
    );
    this.quotaMb = normalizeQuotaMb(
      CacheManageViewModel.parseNumber(this.settings.readString(CACHE_KEY_QUOTA_MB,
        String(CACHE_DEFAULT_QUOTA_MB)))
    );
  }

  private static parseUrls(json: string): string[] {
    try {
      const parsed: ESObject = JSON.parse(json);
      if (!Array.isArray(parsed)) {
        return [];
      }
      const out: string[] = [];
      const list: ESObject[] = parsed as ESObject[];
      for (let i = 0; i < list.length; i++) {
        const item: ESObject = list[i];
        if (typeof item === 'string') {
          const s: string = item as string;
          if (s.length > 0 && out.indexOf(s) < 0) {
            out.push(s);
          }
        }
      }
      return out;
    } catch (e) {
      return [];
    }
  }

  private static parseNumber(text: string): number {
    const n: number = Number(text);
    return Number.isFinite(n) ? n : Number.NaN;
  }

  /** 当前生效的配额字节数（0 = 不限） */
  quotaBytesFromMb(): number {
    return this.quotaMb * CACHE_MB_BYTES;
  }

  /** 总览数值口径：usagePercent 必须钳制，quotaText 0 时显示「不限」 */
  applyOverview(overview: CacheOverview): void {
    this.totalBytes = overview.totalBytes;
    this.sizeText = overview.sizeText;
    this.bookCount = overview.bookCount;
    this.chapterCount = overview.chapterCount;
    this.quotaBytes = overview.quotaBytes;
    this.quotaText = overview.quotaBytes > 0 ? overview.quotaText : '不限';
    this.usagePercent = clampPercent(overview.usagePercent);
  }

  /** 刷新：总览 + 列表一起拉，两个请求都失败时 errorText 给第一个原因 */
  async refresh(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.errorText = '';
    try {
      const overview: CacheOverview = await this.store.overview(this.quotaBytesFromMb());
      this.applyOverview(overview);
      const entries: CacheBookEntry[] = await this.store.listBooks();
      this.rawEntries = entries;
      this.rows = this.buildRows(entries);
    } catch (raw) {
      this.errorText = '缓存信息读取失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  /** 列表 → 扁平视图行（搜索/筛选在 buildRows 里一次算完） */
  buildRows(entries: CacheBookEntry[]): CacheBookRow[] {
    const out: CacheBookRow[] = [];
    const keyword: string = this.searchText.trim().toLowerCase();
    for (const entry of entries) {
      const row: CacheBookRow = new CacheBookRow(entry, this.protectedUrls);
      if (this.onlyUnprotected && row.protected) {
        continue;
      }
      if (keyword.length > 0 && row.bookName.toLowerCase().indexOf(keyword) < 0) {
        continue;
      }
      out.push(row);
    }
    // 按最后写入时间倒序（最近缓存的在前）
    out.sort((a: CacheBookRow, b: CacheBookRow): number => b.lastWriteAt - a.lastWriteAt);
    return out;
  }

  /** 搜索/筛选变化后只重算行，不重新读盘 */
  refilter(): void {
    this.rows = this.buildRows(this.rawEntries);
  }

  /** 最近一次 listBooks 的原始结果（供 refilter 复用，避免重复 IO） */
  private rawEntries: CacheBookEntry[] = [];

  /** refresh 里把原始结果保存一份（在 buildRows 前调用） */
  setRawEntries(entries: CacheBookEntry[]): void {
    this.rawEntries = entries;
  }

  /** 切换保护状态并落盘（去重；取消保护时从数组移除） */
  toggleProtect(bookUrl: string): void {
    if (bookUrl.length === 0) {
      return;
    }
    const at: number = this.protectedUrls.indexOf(bookUrl);
    if (at >= 0) {
      this.protectedUrls.splice(at, 1);
    } else {
      this.protectedUrls.push(bookUrl);
    }
    this.settings.writeString(CACHE_KEY_PROTECTED, JSON.stringify(this.protectedUrls));
    this.refilter();
  }

  isProtected(bookUrl: string): boolean {
    return this.protectedUrls.indexOf(bookUrl) >= 0;
  }

  setAgeDays(days: number): void {
    const n: number = normalizeAgeDays(days);
    this.ageDays = n;
    this.settings.writeString(CACHE_KEY_AGE_DAYS, String(n));
  }

  setQuotaMb(mb: number): void {
    const n: number = normalizeQuotaMb(mb);
    this.quotaMb = n;
    this.settings.writeString(CACHE_KEY_QUOTA_MB, String(n));
  }

  setSearchText(text: string): void {
    this.searchText = text;
    this.refilter();
  }

  setOnlyUnprotected(value: boolean): void {
    this.onlyUnprotected = value;
    this.refilter();
  }

  /** 清理单本：保护名单里的书拒绝清理（二次确认由页面做，这里再兜一层） */
  async clearBook(bookUrl: string): Promise<void> {
    if (this.busy || bookUrl.length === 0) {
      return;
    }
    if (this.isProtected(bookUrl)) {
      this.toastText = '该书已在保护名单中，取消保护后才能清理';
      return;
    }
    this.busy = true;
    try {
      const result: ClearResult = await this.store.clearBook(bookUrl);
      this.lastClear = new CacheClearSummary(result);
      this.toastText = this.lastClear.isEmpty() ? '无需清理' : `已释放 ${result.freedText}`;
      await this.refreshAfterClear();
    } catch (raw) {
      this.errorText = '清理失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  /** 按天数清理（保护名单传给服务层，页面二次确认后再调） */
  async clearByAge(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const result: ClearResult = await this.store.clearByAge(this.ageDays, this.protectedUrls);
      this.lastClear = new CacheClearSummary(result);
      this.toastText = this.lastClear.isEmpty() ? '无需清理' : `已释放 ${result.freedText}`;
      await this.refreshAfterClear();
    } catch (raw) {
      this.errorText = '按时间清理失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  /**
   * 自动维护：一次把「超龄」和「超配额」都收掉。
   * 服务层早就把两者串成 autoTrim，但页面只有「按时间清理」「配额清理」两个按钮，
   * 用户得自己判断该点哪个 —— 干脆给一个日常维护入口。
   */
  async autoTrim(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const result: ClearResult = await this.store.autoTrim(
        this.quotaMb > 0 ? this.quotaMb * 1024 * 1024 : 0,
        this.ageDays, this.protectedUrls);
      this.lastClear = new CacheClearSummary(result);
      let text: string = this.lastClear.isEmpty()
        ? '缓存已经很干净，无需清理' : `已自动释放 ${result.freedText}`;
      if (result.stillOverQuota) {
        // 保护名单占着空间时清不到配额内，如实说，别让用户以为已经清完了
        text = text + '（受保护的书仍占用，未清到配额内）';
      }
      this.toastText = text;
      await this.refreshAfterClear();
    } catch (raw) {
      this.errorText = '自动清理失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  /** 全部清理（跳过保护名单内的书） */
  async clearAll(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      // 服务层 clearAll 没有保护名单参数：逐本清理受保护的之外的书
      let totalFreed: number = 0;
      let removedBooks: number = 0;
      let removedChapters: number = 0;
      const urls: string[] = [];
      for (const row of this.rows) {
        if (this.isProtected(row.bookUrl)) {
          continue;
        }
        const result: ClearResult = await this.store.clearBook(row.bookUrl);
        totalFreed += result.freedBytes;
        removedBooks += result.removedBooks;
        removedChapters += result.removedChapters;
        for (const u of result.bookUrls) {
          urls.push(u);
        }
      }
      const summary: ClearResult = new ClearResult();
      summary.removedBooks = removedBooks;
      summary.removedChapters = removedChapters;
      summary.freedBytes = totalFreed;
      summary.freedText = formatBytes(totalFreed);
      summary.bookUrls = urls;
      this.lastClear = new CacheClearSummary(summary);
      this.toastText = this.lastClear.isEmpty() ? '无需清理' : `已释放 ${summary.freedText}`;
      await this.refreshAfterClear();
    } catch (raw) {
      this.errorText = '全部清理失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  /** 配额清理（超限才真正删；保护名单兜底） */
  async enforceQuota(): Promise<void> {
    if (this.busy || this.quotaMb <= 0) {
      return;
    }
    this.busy = true;
    try {
      const result: ClearResult = await this.store.enforceQuota(this.quotaBytesFromMb(), this.protectedUrls);
      this.lastClear = new CacheClearSummary(result);
      this.toastText = this.lastClear.isEmpty()
        ? (result.stillOverQuota ? '仍超配额（保护书籍不可清理）' : '未超配额')
        : `已释放 ${result.freedText}`;
      await this.refreshAfterClear();
    } catch (raw) {
      this.errorText = '配额清理失败：' + String(raw);
    } finally {
      this.busy = false;
    }
  }

  /** 清理后刷新：busy 已被 finally 管理，这里直接读（不调 refresh，避免 busy 拦截） */
  private async refreshAfterClear(): Promise<void> {
    try {
      const overview: CacheOverview = await this.store.overview(this.quotaBytesFromMb());
      this.applyOverview(overview);
      const entries: CacheBookEntry[] = await this.store.listBooks();
      this.rawEntries = entries;
      this.rows = this.buildRows(entries);
    } catch (raw) {
      this.errorText = '清理后刷新失败：' + String(raw);
    }
  }
}

/** 字节数 → 人类可读（VM 内的汇总要用；服务层 formatSize 同源口径） */
export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) {
    return '0 B';
  }
  const units: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];
  let value: number = bytes;
  let i: number = 0;
  while (value >= 1024 && i < units.length - 1) {
    value = value / 1024;
    i++;
  }
  const digits: number = i === 0 ? 0 : 1;
  return value.toFixed(digits) + ' ' + units[i];
}

/** 默认装配：委托 service/CacheManager 静态 API（页面 import 用这个） */
export class DefaultCacheStore implements CacheStore {
  overview(quotaBytes: number): Promise<CacheOverview> {
    return CacheManager.overview(quotaBytes);
  }
  listBooks(): Promise<CacheBookEntry[]> {
    return CacheManager.listBooks();
  }
  clearBook(bookUrl: string): Promise<ClearResult> {
    return CacheManager.clearBook(bookUrl);
  }
  clearAll(): Promise<ClearResult> {
    return CacheManager.clearAll();
  }
  clearByAge(days: number, protectBookUrls: string[]): Promise<ClearResult> {
    return CacheManager.clearByAge(days, protectBookUrls);
  }
  enforceQuota(maxBytes: number, protectBookUrls: string[]): Promise<ClearResult> {
    return CacheManager.enforceQuota(maxBytes, protectBookUrls);
  }

  autoTrim(maxBytes: number, maxAgeDays: number, protectBookUrls: string[]): Promise<ClearResult> {
    return CacheManager.autoTrim(maxBytes, maxAgeDays, protectBookUrls);
  }
}

/**
 * 真机持久化实现：同步 Preferences（接口只读/写字符串，无需改成异步）。
 *
 * 为什么不用 AppPrefs：它是 Promise API，而 CacheSettingsStore 是同步端口，
 * 改接口会波及 init/toggleProtect/ageDays/quotaMB 六处调用点。
 * Preferences 有完整同步 API（getPreferencesSync/getSync/putSync/flushSync），
 * 只存 3 个键，每次写后 flushSync 的代价可忽略。
 */
export class PrefsCacheSettingsStore implements CacheSettingsStore {
  private prefs: preferences.Preferences;

  constructor(ctx: common.Context) {
    this.prefs = preferences.getPreferencesSync(ctx, { name: 'legado_cache_settings' });
  }

  readString(key: string, fallback: string): string {
    try {
      const v: preferences.ValueType = this.prefs.getSync(key, fallback);
      return typeof v === 'string' ? v : fallback;
    } catch (raw) {
      console.warn('[CacheSettings] read failed: ' + `${raw}`);
      return fallback;
    }
  }

  writeString(key: string, value: string): void {
    try {
      this.prefs.putSync(key, value);
      this.prefs.flushSync();
    } catch (raw) {
      console.warn('[CacheSettings] write failed: ' + `${raw}`);
    }
  }
}

/** 仅测试用：进程内 KV，重启即失。真机装配见 CacheManagePage 的 PrefsCacheSettingsStore。 */
export class MemoryCacheSettingsStore implements CacheSettingsStore {
  private data: Map<string, string> = new Map<string, string>();
  readString(key: string, fallback: string): string {
    const value: string | undefined = this.data.get(key);
    return value === undefined ? fallback : value;
  }
  writeString(key: string, value: string): void {
    this.data.set(key, value);
  }
}
