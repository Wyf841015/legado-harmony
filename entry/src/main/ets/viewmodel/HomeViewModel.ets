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
import { DoubanMetaCacheDao, DoubanMetaCacheRow } from '../data/dao/DoubanMetaCacheDao';
import { DoubanPriceAggregator, PriceSum } from '../core/bookmeta/DoubanPriceAggregator';
import { BookMeta, fetchBookMetaFull } from '../core/bookmeta/DoubanBookMeta';
import { fetchMangaMeta } from '../core/bookmeta/MangaMetaChain';
import { BOOK_TYPE_IMAGE } from '../core/Book';
import {
  AppPrefs, PREF_READING_GOAL, PREF_LAST_BACKUP_AT, DEFAULT_READING_GOAL_MINUTES
} from '../utils/AppPrefs';
import { SettingsBridge, KEY_COVER_STRICT_MATCH } from '../utils/SettingsBridge';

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

  /* ── 累计阅读书籍价格（豆瓣定价之和） ── */

  /** 聚合结果（首屏来自缓存，后台补齐后刷新） */
  priceSum: PriceSum = new PriceSum();
  /** 价格统计是否还在后台补齐 */
  priceLoading: boolean = false;
  /**
   * 统计进度回调（页面接到就实时刷新卡片）。
   * priceSum 是普通字段，页面 @State 读不到它的变化，所以必须显式通知。
   */
  onPriceUpdate: (() => void) | null = null;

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

  /** 豆瓣缓存 DAO（价格统计用；可为 null，退化为"只显示已有缓存"） */
  private metaCacheDao: DoubanMetaCacheDao | null;

  constructor(recordDao: ReadRecordDao | null, metaCacheDao: DoubanMetaCacheDao | null = null) {
    this.recordDao = recordDao;
    this.metaCacheDao = metaCacheDao;
  }

  /** 用 DbProvider 的 store 建可用实例 */
  static async create(): Promise<HomeViewModel> {
    const store: relationalStore.RdbStore = await DbProvider.awaitStore();
    return new HomeViewModel(new ReadRecordDao(store), new DoubanMetaCacheDao(store));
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

  /**
   * 累计阅读书籍价格：先出缓存结果（微秒级），再后台补齐缺失的书。
   *
   * 不放在 loadDashboard 里 await，是为了不拖慢首页其它统计：
   * 首屏立刻拿到「已有缓存算出的数」，剩下的交给后台。
   */
  async loadPriceSum(): Promise<void> {
    if (this.metaCacheDao === null) {
      return;
    }
    try {
      const titles: string[] = await this.requireDao().observeAllReadBookNames();
      if (titles.length === 0) {
        this.priceSum = new PriceSum();
        return;
      }
      const cache: Map<string, DoubanMetaCacheRow> = await this.metaCacheDao.all();
      // 「严格匹配书名和作者」开关：开=双字段严格校验，关（默认）=模糊
      const strict: boolean = SettingsBridge.bool(KEY_COVER_STRICT_MATCH, false);
      // 漫画在豆瓣常查不到条目，定价要从 Bangumi/当当取（与详情页同一条链）；
      // 文字书仍走豆瓣。类型位从 books 表回查，读记录里没有类型。
      const types: Map<string, number> = await this.requireDao().observeAllReadBookTypes();
      // 严格模式需要作者字段定位书名+作者的缓存键；模糊模式留空即可
      const authors: Map<string, string> = strict
        ? await this.requireDao().observeReadBookAuthors()
        : new Map<string, string>();
      const agg: DoubanPriceAggregator = new DoubanPriceAggregator(
        cache, (key: string, author?: string, isStrict?: boolean): Promise<BookMeta | null> => {
          // key 在严格模式下是「书名+作者」编码串，拆出书名再查类型/取数据
          const q = DoubanPriceAggregator.decodeKey(key);
          const title: string = q.title;
          const a: string = isStrict ? (author ?? q.author) : '';
          const type: number = types.get(DoubanPriceAggregator.keyOf(title)) ?? 0;
          if ((type & BOOK_TYPE_IMAGE) > 0) {
            return fetchMangaMeta(title, false, a, isStrict === true);
          }
          return fetchBookMetaFull(title, a, isStrict === true);
        },
        (row: DoubanMetaCacheRow): void => {
          this.metaCacheDao?.put(row).catch((): void => {
          });
        }, 2, Date.now(), strict, authors);
      this.priceSum = agg.computeFromCache(titles);
      this.notifyPrice();
      if (this.priceSum.pending === 0) {
        return;
      }
      this.priceLoading = true;
      const final: PriceSum = await agg.fetchMissing(titles, (sum: PriceSum): void => {
        this.priceSum = sum;
        this.notifyPrice();
      });
      this.priceSum = final;
      this.notifyPrice();
    } catch (raw) {
      // 价格统计失败不影响首页其它卡片：留着上次的数或 0
      console.warn('[HOME] 价格统计失败: ' + HomeViewModel.reasonOf(raw));
    } finally {
      this.priceLoading = false;
    }
  }

  private notifyPrice(): void {
    if (this.onPriceUpdate !== null) {
      try {
        this.onPriceUpdate();
      } catch (e) {
        // 页面回调异常不影响统计
      }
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
