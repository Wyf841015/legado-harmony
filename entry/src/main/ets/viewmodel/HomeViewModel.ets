/**
 * 首页（阅读仪表盘）ViewModel。
 *
 * 迁移来源：legado app/src/main/java/io/legado/app/ui/main/home/
 *   · HomeViewModel.kt   → 本类（总阅读本数 / 总时长 / 当日时长 / 最近阅读）
 *   · HomeContract.kt    → HomeDashboardUi 的字段就落在这里
 *   · HomeScreen.kt(1463 行) → pages/HomePage.ets 的卡片顺序
 *
 * 统计口径直接复用 data/dao/ReadRecordDao.ets 里已与 Kotlin 对齐的三个查询：
 *   · getTotalReadTime()             → sum(readTime)（毫秒）
 *   · observeTotalReadBookCount()    → 按 (bookName, bookAuthor) 去重的书目数
 *   · observeReadTimeByDate(date)    → 当日总时长
 *   · observeRecentHomeBooks(limit)  → 最近阅读（LEFT JOIN books 取封面与进度）
 * 这些查询此前是已实现未接线（首页缺失），这里正式接上。
 */
import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { DbProvider } from '../data/db/DbProvider';
import { ReadRecordDao, HomeRecentBookRow } from '../data/dao/ReadRecordDao';
import {
  AppPrefs, PREF_READING_GOAL, PREF_LAST_BACKUP_AT, DEFAULT_READING_GOAL_MINUTES
} from '../utils/AppPrefs';

/** 最近阅读卡片展示条数（上游 HomeDashboard 同量级） */
const RECENT_LIMIT: number = 5;

/** 毫秒 → 小时（保留 1 位小数，纯展示） */
function msToHours(ms: number): number {
  return Math.round(ms / 360000) / 10;
}

/** 毫秒 → 分钟（向下取整） */
function msToMinutes(ms: number): number {
  return Math.floor(ms / 60000);
}

/** 今日日期（yyyy-MM-dd，本地时区；与 readRecord 的日期列格式一致） */
function todayText(): string {
  const d: Date = new Date();
  const y: number = d.getFullYear();
  const m: number = d.getMonth() + 1;
  const day: number = d.getDate();
  const mm: string = m < 10 ? `0${m}` : `${m}`;
  const dd: string = day < 10 ? `0${day}` : `${day}`;
  return `${y}-${mm}-${dd}`;
}

@Observed
export class HomeViewModel {
  private recordDao: ReadRecordDao | null = null;

  /* ── 仪表盘数据 ── */

  /** 累计阅读书目数（同名同作者只算一本） */
  totalReadBooks: number = 0;
  /** 累计阅读时长（毫秒） */
  totalReadTimeMs: number = 0;
  /** 今日阅读时长（毫秒） */
  todayReadTimeMs: number = 0;
  /** 最近阅读（最多 RECENT_LIMIT 条） */
  recentBooks: HomeRecentBookRow[] = [];

  /* ── 阅读目标 / 备份时间（preferences，见 utils/AppPrefs.ets） ── */

  /** 今日阅读目标（分钟），默认 30 */
  readingGoalMinutes: number = DEFAULT_READING_GOAL_MINUTES;
  /** 最近一次备份成功时间（毫秒时间戳；0 = 从未备份） */
  lastBackupAtMs: number = 0;

  /* ── 状态 ── */

  isLoading: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';

  constructor(recordDao: ReadRecordDao | null) {
    this.recordDao = recordDao;
  }

  /** 用 DbProvider 的 store 建可用实例 */
  static async create(): Promise<HomeViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new HomeViewModel(new ReadRecordDao(store));
  }

  private requireDao(): ReadRecordDao {
    if (this.recordDao === null) {
      throw new Error('HOME_NO_DAO: 未注入 ReadRecordDao');
    }
    return this.recordDao;
  }

  static reasonOf(raw: Object): string {
    if (raw instanceof Error) {
      return raw.message;
    }
    return String(raw);
  }

  /* ── 加载 ── */

  /** 读取首页偏好（阅读目标 / 最近备份时间）。失败不影响仪表盘其它数据 */
  async loadPrefs(ctx: common.Context): Promise<void> {
    this.readingGoalMinutes = await AppPrefs.getNumber(
      ctx, PREF_READING_GOAL, DEFAULT_READING_GOAL_MINUTES);
    const raw: string = await AppPrefs.getString(ctx, PREF_LAST_BACKUP_AT, '');
    const n: number = raw.length > 0 ? Number(raw) : 0;
    this.lastBackupAtMs = Number.isFinite(n) ? n : 0;
  }

  /** 保存今日阅读目标（分钟）；返回是否成功 */
  async saveReadingGoal(ctx: common.Context, minutes: number): Promise<boolean> {
    const v: number = minutes > 0 ? Math.floor(minutes) : DEFAULT_READING_GOAL_MINUTES;
    try {
      await AppPrefs.setNumber(ctx, PREF_READING_GOAL, v);
      this.readingGoalMinutes = v;
      this.lastMessage = `目标已设为 ${v} 分钟`;
      return true;
    } catch (raw) {
      this.lastMessage = `保存失败：${HomeViewModel.reasonOf(raw)}`;
      return false;
    }
  }

  async loadDashboard(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      const dao: ReadRecordDao = this.requireDao();
      this.totalReadBooks = await dao.observeTotalReadBookCount();
      this.totalReadTimeMs = await dao.getTotalReadTime();
      this.todayReadTimeMs = await dao.observeReadTimeByDate(todayText());
      this.recentBooks = await dao.observeRecentHomeBooks(RECENT_LIMIT);
      this.loadedOnce = true;
      this.lastMessage = '';
      console.info('[HOME] 统计 books=' + this.totalReadBooks + ' total=' + this.totalReadTimeMs
        + 'ms today=' + this.todayReadTimeMs + 'ms date=' + todayText()
        + ' recent=' + this.recentBooks.length);
    } catch (raw) {
      this.loadError = HomeViewModel.reasonOf(raw);
      console.warn('[HOME] 统计加载失败: ' + this.loadError);
      this.totalReadBooks = 0;
      this.totalReadTimeMs = 0;
      this.todayReadTimeMs = 0;
      this.recentBooks = [];
    } finally {
      this.isLoading = false;
    }
  }

  async refresh(): Promise<void> {
    await this.loadDashboard();
  }

  /* ── 派生展示值 ── */

  /** 今日阅读分钟数（整数） */
  todayMinutes(): number {
    return msToMinutes(this.todayReadTimeMs);
  }

  /** 今日目标完成比例 0-100（目标 <= 0 时按 0 处理，避免除零） */
  goalRatio(): number {
    if (this.readingGoalMinutes <= 0) {
      return 0;
    }
    const p: number = (this.todayMinutes() * 100) / this.readingGoalMinutes;
    return p > 100 ? 100 : p;
  }

  /** 环内主文案：`已读 / 目标`（对齐上游「0 / 30」） */
  goalMainText(): string {
    return `${this.todayMinutes()} / ${this.readingGoalMinutes}`;
  }

  /** 是否已完成今日目标 */
  goalReached(): boolean {
    return this.readingGoalMinutes > 0 && this.todayMinutes() >= this.readingGoalMinutes;
  }

  /** 最近备份文案：`最近备份：2026年11月27日 下午12:43`；从未备份时给引导文案 */
  backupText(): string {
    if (this.lastBackupAtMs <= 0) {
      return '尚未备份，点击进入备份页';
    }
    return `最近备份：${HomeViewModel.formatChineseTime(this.lastBackupAtMs)}`;
  }

  /** 毫秒时间戳 → 中文时刻（yyyy年M月d日 上午/下午h:mm），与上游展示一致 */
  static formatChineseTime(ms: number): string {
    const d: Date = new Date(ms);
    const y: number = d.getFullYear();
    const mo: number = d.getMonth() + 1;
    const day: number = d.getDate();
    const h: number = d.getHours();
    const mi: number = d.getMinutes();
    const ampm: string = h < 12 ? '上午' : '下午';
    const h12: number = h % 12 === 0 ? 12 : h % 12;
    const mm: string = mi < 10 ? `0${mi}` : `${mi}`;
    return `${y}年${mo}月${day}日 ${ampm}${h12}:${mm}`;
  }

  /** 累计阅读时长（小时，1 位小数） */
  totalHoursText(): string {
    return msToHours(this.totalReadTimeMs).toFixed(1);
  }

  /**
   * 累计阅读时长的展示值。
   *
   * 不足 1 小时按分钟显示：读了几分钟却显示「0.0 小时」等于没显示。
   * 到 1 小时以上再切回小时（保留一位小数）。
   */
  totalTimeValue(): string {
    const minutes: number = msToMinutes(this.totalReadTimeMs);
    if (minutes >= 60) {
      return msToHours(this.totalReadTimeMs).toFixed(1);
    }
    return `${minutes}`;
  }

  /** 累计阅读时长的单位，与 totalTimeValue 成对使用 */
  totalTimeUnit(): string {
    return msToMinutes(this.totalReadTimeMs) >= 60 ? '小时' : '分钟';
  }

  /** 今日阅读（分钟） */
  todayMinutesText(): string {
    return `${msToMinutes(this.todayReadTimeMs)}`;
  }

  /** 是否有最近阅读 */
  hasRecent(): boolean {
    return this.recentBooks.length > 0;
  }

  /**
   * 最近阅读的进度文本：`第 x / y 章`；书籍已不在书架（bookUrl ''）时退化为章节标题或空串。
   */
  progressText(row: HomeRecentBookRow): string {
    if (row.totalChapterNum > 0) {
      const cur: number = row.chapterIndex + 1;
      return `第 ${cur} / ${row.totalChapterNum} 章`;
    }
    return row.chapterTitle;
  }

  /** 进度百分比 0-100（用于进度条；章数未知时 0） */
  progressPercent(row: HomeRecentBookRow): number {
    if (row.totalChapterNum <= 0) {
      return 0;
    }
    const p: number = ((row.chapterIndex + 1) * 100) / row.totalChapterNum;
    return p > 100 ? 100 : p;
  }

  /** 该行是否还能跳转（书架里仍有此书） */
  canOpen(row: HomeRecentBookRow): boolean {
    return row.bookUrl.length > 0;
  }
}
