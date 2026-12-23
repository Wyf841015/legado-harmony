/**
 * 阅读记录 ViewModel。
 *
 * 迁移来源：legado app/src/main/java/io/legado/app/ui/book/readRecord/
 *   ReadRecordViewModel.kt / ReadRecordActivity.kt
 *   路由 MainRouteReadRecord（我的 → 其它 → 阅读记录）与 MainRouteReadRecordOverview（总览）
 *
 * 数据层复用 data/dao/ReadRecordDao.ets：
 *   getReadRecordsSortedByLastRead() / searchReadRecordsByLastRead() / deleteByName() / clear()
 *   getTotalReadTime()（总时长汇总，首页也在用）
 */
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { ReadRecordDao, ReadRecordDetailRow } from '../data/dao/ReadRecordDao';
import { ReadRecordRepository, ReadRecordSummary, DailyReadTotal } from '../data/repository/ReadRecordRepository';
import { ReadRecord } from '../core/ReadRecord';
import { ReadRecordSession } from '../core/ReadRecordSession';

/** 空列表文案 */
export /** 概览页统计最近多少天 */
const OVERVIEW_DAILY_DAYS: number = 30;

const READ_RECORD_EMPTY_TEXT: string = '还没有阅读记录\n打开一本书读一会儿就会出现在这里';

/** 一条记录 + 派生展示字段（@Observed 只观察顶层，故扁平化） */
export class ReadRecordRow {
  /** 书名 */
  bookName: string = '';
  /** 作者 */
  bookAuthor: string = '';
  /** 阅读时长（毫秒） */
  readTimeMs: number = 0;
  /** 最后阅读时间（毫秒时间戳） */
  lastReadMs: number = 0;
  /** 时长展示：`1 小时 23 分` / `23 分` / `不到 1 分` */
  durationText: string = '';
  /** 最后阅读展示：`今天 14:05` / `昨天 09:12` / `11月26日 20:31` */
  lastReadText: string = '';
  /** 多选唯一键（书名+作者+最后阅读时间） */
  key: string = '';
  /** 行来源视图：book / day / session（点击行为与多选可见性按它区分） */
  viewKind: string = 'book';

  constructor(bookName: string, bookAuthor: string, readTimeMs: number, lastReadMs: number,
    durationText: string, lastReadText: string, viewKind: string = 'book',
    key: string = '') {
    this.bookName = bookName;
    this.bookAuthor = bookAuthor;
    this.readTimeMs = readTimeMs;
    this.lastReadMs = lastReadMs;
    this.durationText = durationText;
    this.lastReadText = lastReadText;
    this.viewKind = viewKind;
    this.key = key.length > 0 ? key : `${bookName}|${bookAuthor}|${lastReadMs}`;
  }
}

/** 三视图常量（0 按书 / 1 按天 / 2 按会话） */
export const READ_RECORD_VIEW_BOOK: number = 0;
export const READ_RECORD_VIEW_DAY: number = 1;
export const READ_RECORD_VIEW_SESSION: number = 2;
export const READ_RECORD_VIEW_LABELS: string[] = ['按书', '按天', '按会话'];

/** YYYY-MM-DD → M月D日 */
function dateTextOf(date: string): string {
  const parts: string[] = date.split('-');
  if (parts.length !== 3) {
    return date;
  }
  return `${Number(parts[1])}月${Number(parts[2])}日`;
}

/** 毫秒 → 中文时长 */
function durationTextOf(ms: number): string {
  const totalMin: number = Math.floor(ms / 60000);
  if (totalMin <= 0) {
    return '不到 1 分';
  }
  const h: number = Math.floor(totalMin / 60);
  const m: number = totalMin % 60;
  if (h <= 0) {
    return `${m} 分`;
  }
  return m > 0 ? `${h} 小时 ${m} 分` : `${h} 小时`;
}

/** 毫秒时间戳 → 中文相对时间 */
function lastReadTextOf(ms: number, nowMs: number): string {
  if (ms <= 0) {
    return '—';
  }
  const d: Date = new Date(ms);
  const now: Date = new Date(nowMs);
  const hh: string = d.getHours() < 10 ? `0${d.getHours()}` : `${d.getHours()}`;
  const mm: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
  const sameDay: boolean = d.getFullYear() === now.getFullYear()
    && d.getMonth() === now.getMonth() && d.getDate() === now.getDate();
  if (sameDay) {
    return `今天 ${hh}:${mm}`;
  }
  const yest: Date = new Date(nowMs - 86400000);
  const isYest: boolean = d.getFullYear() === yest.getFullYear()
    && d.getMonth() === yest.getMonth() && d.getDate() === yest.getDate();
  if (isYest) {
    return `昨天 ${hh}:${mm}`;
  }
  return `${d.getMonth() + 1}月${d.getDate()}日 ${hh}:${mm}`;
}

@Observed
export class ReadRecordViewModel {
  private dao: ReadRecordDao | null = null;

  /* ── 数据 ── */

  /** 原始记录（删除/跳转要用） */
  records: ReadRecord[] = [];
  /** 展示行 */
  rows: ReadRecordRow[] = [];

  /* ── 查询态 ── */

  keyword: string = '';
  isSearch: boolean = false;
  /** 视图模式：READ_RECORD_VIEW_BOOK / DAY / SESSION */
  viewMode: number = READ_RECORD_VIEW_BOOK;
  /** 多选集合（key = bookName|bookAuthor|lastRead，避免同名书混淆），对齐上游 selectedItemKeys */
  selectedKeys: string[] = [];
  isMultiSelect: boolean = false;

  /* ── 状态 ── */

  isLoading: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';

  /* ── 汇总 ── */

  totalCount: number = 0;
  totalReadTimeMs: number = 0;
  totalDurationText: string = '0 分';
  isEmpty: boolean = false;
  emptyText: string = READ_RECORD_EMPTY_TEXT;

  constructor(dao: ReadRecordDao | null) {
    this.dao = dao;
  }

  static async create(): Promise<ReadRecordViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new ReadRecordViewModel(new ReadRecordDao(store));
  }

  private requireDao(): ReadRecordDao {
    if (this.dao === null) {
      throw new Error('READ_RECORD_NO_DAO: 未注入 ReadRecordDao');
    }
    return this.dao;
  }

  static reasonOf(raw: Object): string {
    if (raw instanceof Error) {
      return raw.message;
    }
    return String(raw);
  }

  /* ── 加载 ── */

  async load(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      const dao: ReadRecordDao = this.requireDao();
      if (this.viewMode === READ_RECORD_VIEW_DAY) {
        // 按天：readRecordDetail 表按 date 聚合
        const details: ReadRecordDetailRow[] = await dao.getAllDetails();
        this.records = [];
        this.rebuildDayRows(details);
      } else if (this.viewMode === READ_RECORD_VIEW_SESSION) {
        // 按会话：readRecordSession 表一条一行
        const sessions: ReadRecordSession[] = await dao.getAllSessionsAllDevices();
        this.records = [];
        this.rebuildSessionRows(sessions);
      } else {
        const list: ReadRecord[] = this.keyword.trim().length > 0
          ? await dao.searchReadRecordsByLastRead(this.keyword.trim())
          : await dao.getReadRecordsSortedByLastRead();
        this.records = list;
        this.rebuildRows();
      }
      this.loadedOnce = true;
      // 总时长走独立聚合（不受视图/搜索结果影响）
      this.totalReadTimeMs = await dao.getTotalReadTime();
      this.totalDurationText = durationTextOf(this.totalReadTimeMs);
    } catch (raw) {
      this.loadError = ReadRecordViewModel.reasonOf(raw);
      this.records = [];
      this.rows = [];
      this.totalCount = 0;
      this.isEmpty = true;
    } finally {
      this.isLoading = false;
    }
  }

  async refresh(): Promise<void> {
    await this.load();
  }

  /* ═══════════ 阅读概览（对照上游 ReadRecordOverviewScreen） ═══════════ */

  /** 汇总卡数据 */
  summary: ReadRecordSummary = new ReadRecordSummary();
  /** 最近 N 天每日合计（新→旧） */
  dailies: DailyReadTotal[] = [];
  /** 有阅读记录的日期集合（YYYY-MM-DD），用于日历热力图 */
  readDates: string[] = [];
  /** 概览加载中 */
  overviewLoading: boolean = false;
  /** 概览口径的排行（按累计时长降序） */
  ranking: ReadRecord[] = [];
  /** 全量天粒度明细（月报 / 年报 / 月历用；loadOverview 时加载） */
  overviewDetails: ReadRecordDetailRow[] = [];
  /** 全量时段明细（阅读习惯体检用；loadOverview 时加载） */
  overviewSessions: ReadRecordSession[] = [];

  /**
   * 加载概览数据。
   * 单设备场景 deviceId 恒为空串（与 ReaderPage 写 session 时一致），
   * 所以聚合方法直接传 ''。
   */
  async loadOverview(): Promise<void> {
    this.overviewLoading = true;
    try {
      // 聚合口径在 ReadRecordRepository（ReadRecordDao 只有明细读写）
      const repo: ReadRecordRepository = ReadRecordRepository.fromProvider();
      this.summary = await repo.getSummary('');
      this.dailies = await repo.getDailyTotals('', OVERVIEW_DAILY_DAYS);
      this.readDates = await repo.getReadDates('');
      const all: ReadRecord[] = await this.requireDao().getReadRecordsSortedByLastRead();
      const sorted: ReadRecord[] = all.slice();
      sorted.sort((a: ReadRecord, b: ReadRecord): number => b.readTime - a.readTime);
      this.ranking = sorted;
      // 月报 / 年报需要跨月明细；单设备视角 deviceId 为空，DAO 直接读全表
      try {
        this.overviewDetails = await this.requireDao().getAllDetails();
      } catch (e) {
        this.overviewDetails = [];
      }
      try {
        this.overviewSessions = await this.requireDao().getAllSessionsAllDevices();
      } catch (e) {
        this.overviewSessions = [];
      }
    } finally {
      this.overviewLoading = false;
    }
  }

  setKeyword(kw: string): void {
    this.keyword = kw;
    this.load().catch((e: Error) => {
      this.loadError = ReadRecordViewModel.reasonOf(e);
    });
  }

  toggleSearch(): void {
    this.isSearch = !this.isSearch;
    if (!this.isSearch && this.keyword.length > 0) {
      this.keyword = '';
      this.load().catch(() => {});
    }
  }

  /** 记录 → 展示行 */
  rebuildRows(): void {
    const now: number = Date.now();
    const rows: ReadRecordRow[] = [];
    for (let i = 0; i < this.records.length; i++) {
      const r: ReadRecord = this.records[i];
      rows.push(new ReadRecordRow(
        r.bookName, r.bookAuthor, r.readTime, r.lastRead,
        durationTextOf(r.readTime), lastReadTextOf(r.lastRead, now)));
    }
    this.rows = rows;
    this.totalCount = rows.length;
    this.isEmpty = rows.length === 0;
  }

  /** 切换三视图；清搜索与多选后重新加载 */
  async setViewMode(mode: number): Promise<void> {
    if (mode === this.viewMode) {
      return;
    }
    this.viewMode = mode;
    this.keyword = '';
    this.isSearch = false;
    this.isMultiSelect = false;
    this.selectedKeys = [];
    await this.load();
  }

  /** 明细按日期聚合为「按天」展示行（纯函数，单测可直接喂明细） */
  static rebuildDayRowsOf(details: ReadRecordDetailRow[]): ReadRecordRow[] {
    const buckets: Map<string, ReadRecordDetailRow[]> = new Map<string, ReadRecordDetailRow[]>();
    for (let i = 0; i < details.length; i++) {
      const d: ReadRecordDetailRow = details[i];
      const arr: ReadRecordDetailRow[] | undefined = buckets.get(d.date);
      if (arr === undefined) {
        buckets.set(d.date, [d]);
      } else {
        arr.push(d);
      }
    }
    const rows: ReadRecordRow[] = [];
    const dates: string[] = Array.from(buckets.keys());
    for (let i = 0; i < dates.length; i++) {
      const date: string = dates[i];
      const items: ReadRecordDetailRow[] = buckets.get(date) ?? [];
      let time: number = 0;
      let words: number = 0;
      let last: number = 0;
      for (let j = 0; j < items.length; j++) {
        time += items[j].readTime;
        words += items[j].readWords;
        if (items[j].lastReadTime > last) {
          last = items[j].lastReadTime;
        }
      }
      rows.push(new ReadRecordRow(dateTextOf(date), `${items.length} 本书 · ${words} 字`,
        time, last, durationTextOf(time), dateTextOf(date), 'day', `day:${date}`));
    }
    rows.sort((a: ReadRecordRow, b: ReadRecordRow): number => b.lastReadMs - a.lastReadMs);
    return rows;
  }

  /** 会话流 →「按会话」展示行（纯函数） */
  static rebuildSessionRowsOf(sessions: ReadRecordSession[]): ReadRecordRow[] {
    const now: number = Date.now();
    const rows: ReadRecordRow[] = [];
    for (let i = 0; i < sessions.length; i++) {
      const s: ReadRecordSession = sessions[i];
      const dur: number = Math.max(0, s.endTime - s.startTime);
      const name: string = s.bookName.length > 0 ? s.bookName : '未命名书籍';
      rows.push(new ReadRecordRow(name, `第 ${s.words + 1} 章`, dur, s.startTime,
        durationTextOf(dur), lastReadTextOf(s.startTime, now), 'session', `session:${s.id}`));
    }
    rows.sort((a: ReadRecordRow, b: ReadRecordRow): number => b.lastReadMs - a.lastReadMs);
    return rows;
  }

  private rebuildDayRows(details: ReadRecordDetailRow[]): void {
    const rows: ReadRecordRow[] = ReadRecordViewModel.rebuildDayRowsOf(details);
    this.rows = rows;
    this.totalCount = rows.length;
    this.isEmpty = rows.length === 0;
  }

  private rebuildSessionRows(sessions: ReadRecordSession[]): void {
    const rows: ReadRecordRow[] = ReadRecordViewModel.rebuildSessionRowsOf(sessions);
    this.rows = rows;
    this.totalCount = rows.length;
    this.isEmpty = rows.length === 0;
  }

  /* ── 多选删除（对齐上游 selectedItemKeys / deleteSelectedReadRecords） ── */

  isSelected(key: string): boolean {
    return this.selectedKeys.indexOf(key) >= 0;
  }

  toggleSelect(key: string): void {
    const i: number = this.selectedKeys.indexOf(key);
    const next: string[] = this.selectedKeys.slice();
    if (i >= 0) {
      next.splice(i, 1);
    } else {
      next.push(key);
    }
    this.selectedKeys = next;
  }

  selectAll(): void {
    const keys: string[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      keys.push(this.rows[i].key);
    }
    this.selectedKeys = keys;
  }

  clearSelection(): void {
    this.selectedKeys = [];
  }

  toggleMultiSelect(): void {
    this.isMultiSelect = !this.isMultiSelect;
    if (!this.isMultiSelect) {
      this.selectedKeys = [];
    }
  }

  selectedCount(): number {
    return this.selectedKeys.length;
  }

  /** 删除选中的记录（按 key 匹配原始 entity，走 DAO.delete 批量删） */
  async deleteSelected(): Promise<boolean> {
    if (this.selectedKeys.length === 0) {
      this.lastMessage = '请先选择要删除的记录';
      return false;
    }
    const targets: ReadRecord[] = [];
    for (let i = 0; i < this.records.length; i++) {
      const r: ReadRecord = this.records[i];
      const key: string = `${r.bookName}|${r.bookAuthor}|${r.lastRead}`;
      if (this.selectedKeys.indexOf(key) >= 0) {
        targets.push(r);
      }
    }
    if (targets.length === 0) {
      this.lastMessage = '选中的记录已不存在';
      return false;
    }
    try {
      await this.requireDao().delete(...targets);
      this.selectedKeys = [];
      this.isMultiSelect = false;
      await this.load();
      this.lastMessage = `已删除 ${targets.length} 条记录`;
      return true;
    } catch (raw) {
      this.lastMessage = `删除失败：${ReadRecordViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /* ── 删除 ── */

  /** 删除单条（按书名+作者，对齐 DAO 的 deleteByName） */
  async deleteOne(row: ReadRecordRow): Promise<boolean> {
    try {
      await this.requireDao().deleteByName(row.bookName, row.bookAuthor);
      await this.load();
      this.lastMessage = '已删除记录';
      return true;
    } catch (raw) {
      this.lastMessage = `删除失败：${ReadRecordViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  /** 清空全部记录 */
  async clearAll(): Promise<boolean> {
    try {
      await this.requireDao().clear();
      await this.load();
      this.lastMessage = '已清空阅读记录';
      return true;
    } catch (raw) {
      this.lastMessage = `清空失败：${ReadRecordViewModel.reasonOf(raw)}`;
      return false;
    }
  }
}
