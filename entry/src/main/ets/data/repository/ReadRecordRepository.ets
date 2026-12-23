/**
 * 阅读记录仓储层 —— 会话写入/合并、天粒度汇总、最近在读
 *
 * 迁移自 legado: app/src/main/java/io/legado/app/data/repository/ReadRecordRepository.kt
 * （saveReadSession / updateReadRecord / updateReadRecordDetail / mergeSingleReadRecordInto /
 *   updateReadRecordTotal / getLatestReadRecords / getTotalReadTime / getBookSessions …）
 *
 * 数据模型三张表（DAO 已就绪，本层只编排不写 SQL）：
 *   · readRecord         设备 × 书（书名+作者）一条，累计 readTime + lastRead
 *                        **主键是 (deviceId, bookName, bookAuthor) 三字段联合主键**
 *   · readRecordDetail   设备 × 书 × 日期（YYYY-MM-DD）一条，天粒度时长/字数/首末次时间
 *   · readRecordSession  单次连续阅读区间（startTime…endTime），可跨天
 * 写入一份 session 时三张表联动：插 session → 按天累加 detail → 累加 readRecord 汇总，
 * 全部在一个事务里，任一步失败整体回滚（否则统计会永久偏斜）。
 *
 * 差异（与 Kotlin 侧）：
 *   · Kotlin 的 `ReadRecordIdentity.bookName/author` 规范化（空白折叠 + trim）落在本层
 *     normalizeIdentity 里，写库前统一做，读回来的键才可比。
 *   · 设备标识（deviceId）在 Kotlin 侧从 SettingsRepository 取，本层不依赖设置层：
 *     凡是设备维度的接口都显式收 deviceId 参数，调用方（UI/同步层）自己传。
 *   · 「保留独立记录」的别名决策（LocalPreferencesKeys.READ_RECORD_ALIAS_DECISIONS）
 *     属于设置层，尚未落地，所以 saveSession **不会**自动把「未知作者记录」并进来；
 *     需要合并时调用方显式调 mergeRecords / mergeUnknownAuthorRecord。
 *   · Kotlin 用 Room 的关系查询现算总量；这里保留同样的口径：
 *     detail 是 session 的聚合结果，readRecord 是 session 的累计结果，
 *     删除会话/记录时按「剩余会话 + 历史残值」重算（见 deleteSessionWithRollup）。
 *   · Kotlin 的 readRecordEnabled / skipDeleteConfirm 开关属设置层，不在本层。
 */
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../db/DbProvider';
import { runStoreTransaction } from '../db/StoreTransaction';
import {
  ReadRecordDao,
  ReadRecordDetailRow,
  HomeRecentBookRow
} from '../dao/ReadRecordDao';
import { ReadRecord } from '../../core/ReadRecord';
import { ReadRecordSession } from '../../core/ReadRecordSession';
import { DateUtils } from '../../utils/DateUtils';
import { StringUtils } from '../../utils/StringUtils';

/** 日期串格式（与 legado 的 YYYY-MM-DD 一致，本地时区） */
export const READ_RECORD_DATE_PATTERN: string = 'yyyy-MM-dd';

/** 一天的毫秒数（仅用于跨天切分；本地时区有夏令时的地区请用 nextDayStart） */
const MILLIS_PER_DAY: number = 24 * 60 * 60 * 1000;

/** 天粒度汇总行（阅读统计页/日历） */
export class DailyReadTotal {
  /** 日期 YYYY-MM-DD */
  date: string = '';
  /** 当天总时长（毫秒） */
  readTime: number = 0;
  /** 当天总字数 */
  readWords: number = 0;
  /** 当天读过的书数 */
  bookCount: number = 0;
  /** 时长展示串（"1小时20分"） */
  readTimeText: string = '';

  constructor(date: string = '', readTime: number = 0, readWords: number = 0, bookCount: number = 0) {
    this.date = date;
    this.readTime = readTime;
    this.readWords = readWords;
    this.bookCount = bookCount;
    this.readTimeText = DateUtils.formatReadDuration(readTime);
  }
}

/** 阅读总量概览 */
export class ReadRecordSummary {
  /** 累计阅读时长（毫秒） */
  totalReadTime: number = 0;
  /** 累计时长展示串 */
  totalReadTimeText: string = '';
  /** 有阅读记录的书数 */
  bookCount: number = 0;
  /** 今天已读时长（毫秒） */
  todayReadTime: number = 0;
  /** 今天时长展示串 */
  todayReadTimeText: string = '';
}

/** 抽错误原因 */
function reasonOf(raw: ESObject): string {
  const e = raw as Error;
  if (e !== null && e !== undefined && e.message !== undefined && e.message.length > 0) {
    return e.message;
  }
  return `${raw}`;
}

/** 时间戳 → 本地日期串 YYYY-MM-DD */
function dateStringOf(millis: number): string {
  return DateUtils.formatDate(millis, READ_RECORD_DATE_PATTERN);
}

/** 某时刻所在自然日的次日零点（毫秒），跨天切分用；避免直接 +24h 踩夏令时 */
function nextDayStart(millis: number): number {
  const dayStart: number = DateUtils.startOfDay(millis);
  const d: Date = new Date(dayStart);
  d.setDate(d.getDate() + 1);
  const next: number = d.getTime();
  return next > dayStart ? next : dayStart + MILLIS_PER_DAY;
}

/** 书名/作者规范化：连续空白折叠成单空格 + 去首尾空白（对应 Kotlin ReadRecordIdentity.normalize） */
function normalizeIdentity(value: string): string {
  if (value === null || value === undefined) {
    return '';
  }
  return value.replace(/[\s\u3000]+/g, ' ').trim();
}

/** 会话按天切分出各天的时长（毫秒）；跨零点的会话会被拆成多段 */
function durationByDate(session: ReadRecordSession): Map<string, number> {
  const out: Map<string, number> = new Map<string, number>();
  let cursor: number = session.startTime;
  const end: number = session.endTime;
  while (cursor < end) {
    const date: string = dateStringOf(cursor);
    const dayEnd: number = nextDayStart(cursor);
    const segmentEnd: number = end < dayEnd ? end : dayEnd;
    const duration: number = segmentEnd - cursor;
    if (duration > 0) {
      const old: number | undefined = out.get(date);
      out.set(date, (old === undefined ? 0 : old) + duration);
    }
    cursor = segmentEnd;
  }
  return out;
}

/**
 * 阅读记录仓储。DAO 由注入的 RdbStore 构造；省掉注入可用
 * `ReadRecordRepository.fromProvider()`。
 */
export class ReadRecordRepository {

  private store: relationalStore.RdbStore;
  private recordDao: ReadRecordDao;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
    this.recordDao = new ReadRecordDao(store);
  }

  /** 用 DbProvider 已打开的库构造 */
  static fromProvider(): ReadRecordRepository {
    try {
      return new ReadRecordRepository(DbProvider.getStore());
    } catch (raw) {
      throw new Error('ReadRecordRepository.fromProvider: ' + reasonOf(raw));
    }
  }

  /** 连接级事务（DAO 语句都走同一个 store） */
  private async runInTransaction(work: () => Promise<void>): Promise<void> {
    // 统一走共享事务守卫：可安全嵌套，不会二次 beginTransaction（P0-1）
    await runStoreTransaction(this.store, work);
  }

  /* ═══════════════════════ 会话写入（三表联动） ═══════════════════════ */

  /**
   * 保存一段阅读会话，并联动刷新天粒度汇总与设备×书汇总。
   *
   * 规则（与 legado saveReadSession 对齐）：
   *   · endTime <= startTime 的会话直接丢弃（返回 false）
   *   · 同一身份（设备+书名+作者+副本+起止+字数）已存在则不重复计（返回 false）
   *   · 时长只按 endTime - startTime 计，结束时所在章节序号（words）计入开始那天的字数
   *
   * @returns 是否真的写入并汇总
   */
  async saveSession(newSession: ReadRecordSession): Promise<boolean> {
    try {
      if (newSession.endTime <= newSession.startTime) {
        return false;
      }
      const session: ReadRecordSession = newSession.copyAsNew();
      session.bookName = normalizeIdentity(newSession.bookName);
      session.bookAuthor = normalizeIdentity(newSession.bookAuthor);
      session.bookUrl = newSession.bookUrl;
      session.deviceId = newSession.deviceId;
      if (session.bookName.length === 0) {
        throw new Error('bookName 为空，无法记录阅读会话');
      }
      const existing: ReadRecordSession | null = await this.recordDao.getSession(session.deviceId,
        session.bookName, session.bookAuthor, session.bookUrl, session.startTime, session.endTime,
        session.words);
      if (existing !== null) {
        return false;
      }
      const startDate: string = dateStringOf(session.startTime);
      const perDate: Map<string, number> = durationByDate(session);
      const totalDuration: number = session.endTime - session.startTime;
      await this.runInTransaction(async (): Promise<void> => {
        await this.recordDao.insertSession(session);
        const dates: string[] = Array.from(perDate.keys());
        for (const date of dates) {
          const duration: number | undefined = perDate.get(date);
          const words: number = date === startDate ? session.words : 0;
          await this.accumulateDetail(session, date, duration === undefined ? 0 : duration, words);
        }
        await this.accumulateRecord(session, totalDuration);
      });
      return true;
    } catch (raw) {
      throw new Error('ReadRecordRepository.saveSession: ' + reasonOf(raw));
    }
  }

  /** 批量保存会话（导入/同步落库），逐条走 saveSession 的同一套规则 */
  async saveSessions(sessions: ReadRecordSession[]): Promise<number> {
    try {
      let saved: number = 0;
      for (const session of sessions) {
        const ok: boolean = await this.saveSession(session);
        if (ok) {
          saved++;
        }
      }
      return saved;
    } catch (raw) {
      throw new Error('ReadRecordRepository.saveSessions: ' + reasonOf(raw));
    }
  }

  /** 累加设备×书汇总（readRecord 三字段联合主键 upsert） */
  private async accumulateRecord(session: ReadRecordSession, duration: number): Promise<void> {
    if (duration <= 0) {
      return;
    }
    const existing: ReadRecord | null = await this.recordDao.getReadRecord(session.deviceId,
      session.bookName, session.bookAuthor);
    if (existing === null) {
      const record: ReadRecord = new ReadRecord();
      record.deviceId = session.deviceId;
      record.bookName = session.bookName;
      record.bookAuthor = session.bookAuthor;
      record.readTime = duration;
      record.lastRead = session.endTime;
      await this.recordDao.insert(record);
      return;
    }
    existing.readTime = existing.readTime + duration;
    if (session.endTime > existing.lastRead) {
      existing.lastRead = session.endTime;
    }
    await this.recordDao.update(existing);
  }

  /** 累加某天的 detail（联合主键 upsert：首末次时间只扩张不收缩） */
  private async accumulateDetail(session: ReadRecordSession, date: string, duration: number,
    words: number): Promise<void> {
    if (duration <= 0 && words <= 0) {
      return;
    }
    const dayStart: number = DateUtils.parseDate(date, READ_RECORD_DATE_PATTERN);
    const dayEnd: number = nextDayStart(dayStart);
    const segmentStart: number = session.startTime > dayStart ? session.startTime : dayStart;
    const segmentEnd: number = session.endTime < dayEnd ? session.endTime : dayEnd;
    if (segmentEnd <= segmentStart) {
      return;
    }
    const existing: ReadRecordDetailRow | null = await this.recordDao.getDetail(session.deviceId,
      session.bookName, session.bookAuthor, date);
    if (existing === null) {
      const row: ReadRecordDetailRow = new ReadRecordDetailRow();
      row.deviceId = session.deviceId;
      row.bookName = session.bookName;
      row.bookAuthor = session.bookAuthor;
      row.date = date;
      row.readTime = duration;
      row.readWords = words;
      row.firstReadTime = segmentStart;
      row.lastReadTime = segmentEnd;
      await this.recordDao.insertDetail(row);
      return;
    }
    existing.readTime = existing.readTime + duration;
    existing.readWords = existing.readWords + words;
    if (existing.firstReadTime <= 0 || existing.firstReadTime > segmentStart) {
      existing.firstReadTime = segmentStart;
    }
    if (existing.lastReadTime < segmentEnd) {
      existing.lastReadTime = segmentEnd;
    }
    await this.recordDao.insertDetail(existing);
  }

  /**
   * 删除一段会话，并按「剩余会话 + 历史残值」重算该书当天的 detail 与 readRecord 汇总。
   *
   * 历史残值 = 旧汇总 - 旧会话合计（≥0）。早期版本没有 session 表，那些时长只存在
   * detail / readRecord 里，重算时必须保留，否则删一条会话会把历史统计一起抹掉。
   *
   * @returns 是否真删到了会话
   */
  async deleteSessionWithRollup(session: ReadRecordSession): Promise<boolean> {
    try {
      const deviceId: string = session.deviceId;
      const bookName: string = normalizeIdentity(session.bookName);
      const bookAuthor: string = normalizeIdentity(session.bookAuthor);
      const beforeSessions: ReadRecordSession[] =
        await this.recordDao.getSessionsByBook(deviceId, bookName, bookAuthor);
      if (beforeSessions.length === 0) {
        return false;
      }
      const oldByDate: Map<string, number> = ReadRecordRepository.sumDurationByDate(beforeSessions);
      const oldSessionTime: number = ReadRecordRepository.sumDuration(beforeSessions);
      const oldRecord: ReadRecord | null =
        await this.recordDao.getReadRecord(deviceId, bookName, bookAuthor);
      const oldDetails: ReadRecordDetailRow[] =
        await this.recordDao.getDetailsByBook(deviceId, bookName, bookAuthor);
      await this.runInTransaction(async (): Promise<void> => {
        if (session.id > 0) {
          await this.recordDao.deleteSession(session);
        } else {
          await this.recordDao.deleteSessionByIdentity(bookName, bookAuthor,
            session.startTime, session.endTime, session.words);
        }
        const remaining: ReadRecordSession[] =
          await this.recordDao.getSessionsByBook(deviceId, bookName, bookAuthor);
        const newByDate: Map<string, number> = ReadRecordRepository.sumDurationByDate(remaining);
        // 天粒度重算
        const worked: Set<string> = new Set<string>();
        for (const detail of oldDetails) {
          worked.add(detail.date);
        }
        const newDates: string[] = Array.from(newByDate.keys());
        for (const date of newDates) {
          worked.add(date);
        }
        const dates: string[] = Array.from(worked);
        for (const date of dates) {
          const oldDetail: ReadRecordDetailRow | null =
            await this.recordDao.getDetail(deviceId, bookName, bookAuthor, date);
          const oldSessionOfDate: number | undefined = oldByDate.get(date);
          const newSessionOfDate: number | undefined = newByDate.get(date);
          const oldSessionValue: number = oldSessionOfDate === undefined ? 0 : oldSessionOfDate;
          const newSessionValue: number = newSessionOfDate === undefined ? 0 : newSessionOfDate;
          let legacy: number = 0;
          let legacyWords: number = 0;
          let firstRead: number = 0;
          let lastRead: number = 0;
          if (oldDetail !== null) {
            legacy = oldDetail.readTime - oldSessionValue;
            if (legacy < 0) {
              legacy = 0;
            }
            legacyWords = oldDetail.readWords;
            firstRead = oldDetail.firstReadTime;
            lastRead = oldDetail.lastReadTime;
          }
          const readTime: number = legacy + newSessionValue;
          if (readTime <= 0 && legacyWords <= 0) {
            if (oldDetail !== null) {
              await this.recordDao.deleteDetail(oldDetail);
            }
            continue;
          }
          const row: ReadRecordDetailRow = new ReadRecordDetailRow();
          row.deviceId = deviceId;
          row.bookName = bookName;
          row.bookAuthor = bookAuthor;
          row.date = date;
          row.readTime = readTime;
          row.readWords = legacyWords;
          row.firstReadTime = ReadRecordRepository.firstStartOf(remaining, date, firstRead);
          row.lastReadTime = ReadRecordRepository.lastEndOf(remaining, date, lastRead);
          await this.recordDao.insertDetail(row);
        }
        // 设备×书汇总重算
        const newSessionTime: number = ReadRecordRepository.sumDuration(remaining);
        let legacyTotal: number = 0;
        if (oldRecord !== null) {
          legacyTotal = oldRecord.readTime - oldSessionTime;
          if (legacyTotal < 0) {
            legacyTotal = 0;
          }
        }
        const total: number = legacyTotal + newSessionTime;
        let lastRead: number = 0;
        for (const s of remaining) {
          if (s.endTime > lastRead) {
            lastRead = s.endTime;
          }
        }
        if (oldRecord !== null && oldRecord.lastRead > lastRead) {
          lastRead = oldRecord.lastRead;
        }
        if (total <= 0) {
          if (oldRecord !== null) {
            await this.recordDao.delete(oldRecord);
          }
          return;
        }
        if (oldRecord === null) {
          const record: ReadRecord = new ReadRecord();
          record.deviceId = deviceId;
          record.bookName = bookName;
          record.bookAuthor = bookAuthor;
          record.readTime = total;
          record.lastRead = lastRead;
          await this.recordDao.insert(record);
        } else {
          oldRecord.readTime = total;
          oldRecord.lastRead = lastRead;
          await this.recordDao.update(oldRecord);
        }
      });
      return true;
    } catch (raw) {
      throw new Error('ReadRecordRepository.deleteSessionWithRollup: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 记录合并 ═══════════════════════ */

  /**
   * 把多个同设备、同书的重复记录并入 target（对应 Kotlin mergeIndependentReadRecordsInto）。
   * 会话与天粒度汇总一起搬过去，搬完删源记录；跨设备的记录不动（统计按设备分开算）。
   *
   * @returns 合并后的 target（readTime / lastRead 已更新）
   */
  async mergeRecords(target: ReadRecord, sources: ReadRecord[]): Promise<ReadRecord> {
    try {
      const merged: ReadRecord = target.copy();
      merged.bookName = normalizeIdentity(merged.bookName);
      merged.bookAuthor = normalizeIdentity(merged.bookAuthor);
      const candidates: ReadRecord[] = [];
      for (const source of sources) {
        if (source.deviceId !== merged.deviceId) {
          continue;
        }
        if (source.bookName === merged.bookName && source.bookAuthor === merged.bookAuthor) {
          continue;
        }
        candidates.push(source);
      }
      if (candidates.length === 0) {
        return merged;
      }
      const existing: ReadRecord | null = await this.recordDao.getReadRecord(merged.deviceId,
        merged.bookName, merged.bookAuthor);
      if (existing !== null) {
        merged.readTime = existing.readTime;
        merged.lastRead = existing.lastRead;
      } else {
        // 目标原本不存在：从 0 起算，lastRead 取各源的最大值（不能用 ReadRecord 的默认 now）
        merged.readTime = 0;
        merged.lastRead = 0;
      }
      await this.runInTransaction(async (): Promise<void> => {
        for (const source of candidates) {
          const sourceName: string = normalizeIdentity(source.bookName);
          const sourceAuthor: string = normalizeIdentity(source.bookAuthor);
          // 1. 会话改挂到 target 身份
          const sessions: ReadRecordSession[] =
            await this.recordDao.getSessionsByBook(source.deviceId, sourceName, sourceAuthor);
          for (const session of sessions) {
            const moved: ReadRecordSession = session.copyAsNew();
            moved.bookName = merged.bookName;
            moved.bookAuthor = merged.bookAuthor;
            await this.recordDao.insertSession(moved);
          }
          // 2. 天数汇总并入 target
          const sourceDetails: ReadRecordDetailRow[] =
            await this.recordDao.getDetailsByBook(source.deviceId, sourceName, sourceAuthor);
          for (const row of sourceDetails) {
            const old: ReadRecordDetailRow | null = await this.recordDao.getDetail(merged.deviceId,
              merged.bookName, merged.bookAuthor, row.date);
            const mergedRow: ReadRecordDetailRow = old === null
              ? new ReadRecordDetailRow()
              : old;
            mergedRow.deviceId = merged.deviceId;
            mergedRow.bookName = merged.bookName;
            mergedRow.bookAuthor = merged.bookAuthor;
            mergedRow.date = row.date;
            mergedRow.readTime = (old === null ? 0 : old.readTime) + row.readTime;
            mergedRow.readWords = (old === null ? 0 : old.readWords) + row.readWords;
            const firstA: number = old === null ? 0 : old.firstReadTime;
            mergedRow.firstReadTime = ReadRecordRepository.minPositive(firstA, row.firstReadTime);
            const lastA: number = old === null ? 0 : old.lastReadTime;
            mergedRow.lastReadTime = Math.max(lastA, row.lastReadTime);
            await this.recordDao.insertDetail(mergedRow);
          }
          // 3. 累计时长/最后阅读时间
          merged.readTime = merged.readTime + source.readTime;
          if (source.lastRead > merged.lastRead) {
            merged.lastRead = source.lastRead;
          }
          // 4. 清掉源记录（会话与 detail 已搬走）
          await this.recordDao.deleteSessionsByBook(source.deviceId, sourceName, sourceAuthor);
          for (const row of sourceDetails) {
            await this.recordDao.deleteDetail(row);
          }
          await this.recordDao.delete(source);
        }
        if (merged.readTime <= 0 && merged.lastRead <= 0) {
          return;
        }
        if (existing === null) {
          await this.recordDao.insert(merged);
        } else {
          await this.recordDao.update(merged);
        }
      });
      return merged;
    } catch (raw) {
      throw new Error('ReadRecordRepository.mergeRecords: ' + reasonOf(raw));
    }
  }

  /**
   * 把「未知作者」记录并入有作者的记录（旧版数据升级后第一次读此书时用）。
   * @returns 合并后的记录；没有未知作者记录时返回 null
   */
  async mergeUnknownAuthorRecord(deviceId: string, bookName: string,
    bookAuthor: string): Promise<ReadRecord | null> {
    try {
      const name: string = normalizeIdentity(bookName);
      const author: string = normalizeIdentity(bookAuthor);
      if (author.length === 0) {
        return null;
      }
      const unknown: ReadRecord | null = await this.recordDao.getReadRecord(deviceId, name, '');
      if (unknown === null) {
        return null;
      }
      const target: ReadRecord = new ReadRecord();
      target.deviceId = deviceId;
      target.bookName = name;
      target.bookAuthor = author;
      return await this.mergeRecords(target, [unknown]);
    } catch (raw) {
      throw new Error('ReadRecordRepository.mergeUnknownAuthorRecord: ' + reasonOf(raw));
    }
  }

  /**
   * 书换地址/改名后把会话改挂到新身份（对应 Kotlin reassignSessionOwnership）。
   * 不计汇总，只搬归属 —— 汇总由 saveSession/deleteSessionWithRollup 维护。
   */
  async reassignSessionOwnership(oldBookUrl: string, newBookUrl: string, newBookName: string,
    newBookAuthor: string): Promise<void> {
    try {
      if (oldBookUrl.length === 0 || newBookUrl.length === 0) {
        return;
      }
      await this.runInTransaction(async (): Promise<void> => {
        await this.recordDao.reassignSessionOwnership(oldBookUrl, newBookUrl,
          normalizeIdentity(newBookName), normalizeIdentity(newBookAuthor));
      });
    } catch (raw) {
      throw new Error('ReadRecordRepository.reassignSessionOwnership: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 汇总 / 查询 ═══════════════════════ */

  /** 单条记录（设备 × 书名 × 作者） */
  async getReadRecord(deviceId: string, bookName: string, bookAuthor: string): Promise<ReadRecord | null> {
    try {
      return await this.recordDao.getReadRecord(deviceId, normalizeIdentity(bookName),
        normalizeIdentity(bookAuthor));
    } catch (raw) {
      throw new Error('ReadRecordRepository.getReadRecord: ' + reasonOf(raw));
    }
  }

  /** 全部记录（未排序） */
  async getAllRecords(): Promise<ReadRecord[]> {
    try {
      return await this.recordDao.all();
    } catch (raw) {
      throw new Error('ReadRecordRepository.getAllRecords: ' + reasonOf(raw));
    }
  }

  /** 「最近阅读」列表（按最后阅读时间倒序，含跨设备） */
  async getRecordsSortedByLastRead(): Promise<ReadRecord[]> {
    try {
      return await this.recordDao.getReadRecordsSortedByLastRead();
    } catch (raw) {
      throw new Error('ReadRecordRepository.getRecordsSortedByLastRead: ' + reasonOf(raw));
    }
  }

  /** 在「最近阅读」里搜书名/作者 */
  async searchRecords(query: string): Promise<ReadRecord[]> {
    try {
      const key: string = StringUtils.trim(query);
      if (key.length === 0) {
        return await this.recordDao.getReadRecordsSortedByLastRead();
      }
      return await this.recordDao.searchReadRecordsByLastRead(key);
    } catch (raw) {
      throw new Error('ReadRecordRepository.searchRecords: ' + reasonOf(raw));
    }
  }

  /** 首页「最近在读」卡片（联合 books 取封面与进度；bookUrl 为空表示书架已无此书） */
  async getRecentBooks(limit: number): Promise<HomeRecentBookRow[]> {
    try {
      const size: number = limit <= 0 ? 3 : limit;
      return await this.recordDao.observeRecentHomeBooks(size);
    } catch (raw) {
      throw new Error('ReadRecordRepository.getRecentBooks: ' + reasonOf(raw));
    }
  }

  /** 累计阅读时长（全部设备） */
  async getTotalReadTime(): Promise<number> {
    try {
      return await this.recordDao.getTotalReadTime();
    } catch (raw) {
      throw new Error('ReadRecordRepository.getTotalReadTime: ' + reasonOf(raw));
    }
  }

  /** 某天的阅读时长（按 detail 的日期聚合，全部设备） */
  async getReadTimeByDate(date: string): Promise<number> {
    try {
      if (date.length === 0) {
        return 0;
      }
      return await this.recordDao.observeReadTimeByDate(date);
    } catch (raw) {
      throw new Error('ReadRecordRepository.getReadTimeByDate: ' + reasonOf(raw));
    }
  }

  /** 某本书（书名+作者，跨设备）的累计时长 */
  async getBookReadTime(bookName: string, bookAuthor: string): Promise<number> {
    try {
      return await this.recordDao.getReadTimeOfBook(normalizeIdentity(bookName),
        normalizeIdentity(bookAuthor));
    } catch (raw) {
      throw new Error('ReadRecordRepository.getBookReadTime: ' + reasonOf(raw));
    }
  }

  /** 阅读总量概览（累计时长 / 书数 / 今日时长） */
  async getSummary(deviceId: string): Promise<ReadRecordSummary> {
    try {
      const summary: ReadRecordSummary = new ReadRecordSummary();
      summary.totalReadTime = await this.recordDao.getTotalReadTime();
      summary.totalReadTimeText = DateUtils.formatReadDuration(summary.totalReadTime);
      summary.bookCount = await this.recordDao.observeTotalReadBookCount();
      const today: string = dateStringOf(Date.now());
      summary.todayReadTime = deviceId.length === 0
        ? await this.recordDao.observeReadTimeByDate(today)
        : await ReadRecordRepository.sumDeviceTimeOfDate(
          await this.recordDao.getDetailsByDate(deviceId, today));
      summary.todayReadTimeText = DateUtils.formatReadDuration(summary.todayReadTime);
      return summary;
    } catch (raw) {
      throw new Error('ReadRecordRepository.getSummary: ' + reasonOf(raw));
    }
  }

  /** 有阅读记录的日期（倒序，日历打点用）；deviceId 为空 = 单设备视角聚合所有设备 */
  async getReadDates(deviceId: string): Promise<string[]> {
    try {
      if (deviceId.length === 0) {
        return await this.recordDao.getAllReadDatesAllDevices();
      }
      return await this.recordDao.getAllReadDates(deviceId);
    } catch (raw) {
      throw new Error('ReadRecordRepository.getReadDates: ' + reasonOf(raw));
    }
  }

  /**
   * 按天汇总（阅读统计/日历网格）：取该设备最近 limit 天，逐天累计时长、字数与书数。
   * @param limit <=0 时默认 30 天
   */
  async getDailyTotals(deviceId: string, limit: number): Promise<DailyReadTotal[]> {
    try {
      const size: number = limit <= 0 ? 30 : limit;
      const allDevices: boolean = deviceId.length === 0;
      const dates: string[] = allDevices
        ? await this.recordDao.getAllReadDatesAllDevices()
        : await this.recordDao.getAllReadDates(deviceId);
      const out: DailyReadTotal[] = [];
      const count: number = dates.length < size ? dates.length : size;
      for (let i = 0; i < count; i++) {
        const date: string = dates[i];
        const rows: ReadRecordDetailRow[] = allDevices
          ? await this.recordDao.getDetailsByDateAllDevices(date)
          : await this.recordDao.getDetailsByDate(deviceId, date);
        let readTime: number = 0;
        let readWords: number = 0;
        for (const row of rows) {
          readTime += row.readTime;
          readWords += row.readWords;
        }
        out.push(new DailyReadTotal(date, readTime, readWords, rows.length));
      }
      return out;
    } catch (raw) {
      throw new Error('ReadRecordRepository.getDailyTotals: ' + reasonOf(raw));
    }
  }

  /** 某天所有书的明细（日历点开某天）；deviceId 为空 = 聚合所有设备 */
  async getDetailsByDate(deviceId: string, date: string): Promise<ReadRecordDetailRow[]> {
    try {
      if (date.length === 0) {
        return [];
      }
      if (deviceId.length === 0) {
        return await this.recordDao.getDetailsByDateAllDevices(date);
      }
      return await this.recordDao.getDetailsByDate(deviceId, date);
    } catch (raw) {
      throw new Error('ReadRecordRepository.getDetailsByDate: ' + reasonOf(raw));
    }
  }

  /** 某天明细里搜索书名/作者 */
  async searchDetailsByDate(deviceId: string, date: string,
    query: string): Promise<ReadRecordDetailRow[]> {
    try {
      const key: string = StringUtils.trim(query);
      if (deviceId.length === 0 || date.length === 0) {
        return [];
      }
      if (key.length === 0) {
        return await this.recordDao.getDetailsByDate(deviceId, date);
      }
      return await this.recordDao.searchDetailsByDate(deviceId, date, key);
    } catch (raw) {
      throw new Error('ReadRecordRepository.searchDetailsByDate: ' + reasonOf(raw));
    }
  }

  /** 全部天粒度明细（统计导出） */
  async getAllDetails(): Promise<ReadRecordDetailRow[]> {
    try {
      return await this.recordDao.getAllDetails();
    } catch (raw) {
      throw new Error('ReadRecordRepository.getAllDetails: ' + reasonOf(raw));
    }
  }

  /** 某本书的明细（按日期） */
  async getDetailsByBook(deviceId: string, bookName: string,
    bookAuthor: string): Promise<ReadRecordDetailRow[]> {
    try {
      return await this.recordDao.getDetailsByBook(deviceId, normalizeIdentity(bookName),
        normalizeIdentity(bookAuthor));
    } catch (raw) {
      throw new Error('ReadRecordRepository.getDetailsByBook: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 会话查询 ═══════════════════════ */

  /** 某书全部会话（按开始时间升序） */
  async getSessionsByBook(deviceId: string, bookName: string,
    bookAuthor: string): Promise<ReadRecordSession[]> {
    try {
      return await this.recordDao.getSessionsByBook(deviceId, normalizeIdentity(bookName),
        normalizeIdentity(bookAuthor));
    } catch (raw) {
      throw new Error('ReadRecordRepository.getSessionsByBook: ' + reasonOf(raw));
    }
  }

  /** 某书会话（倒序，时间线展示） */
  async getSessionsByBookDesc(deviceId: string, bookName: string,
    bookAuthor: string): Promise<ReadRecordSession[]> {
    try {
      return await this.recordDao.getSessionsByBookDesc(deviceId, normalizeIdentity(bookName),
        normalizeIdentity(bookAuthor));
    } catch (raw) {
      throw new Error('ReadRecordRepository.getSessionsByBookDesc: ' + reasonOf(raw));
    }
  }

  /** 某天的会话 */
  async getSessionsByDate(deviceId: string, date: string): Promise<ReadRecordSession[]> {
    try {
      if (deviceId.length === 0 || date.length === 0) {
        return [];
      }
      return await this.recordDao.getSessionsByDate(deviceId, date);
    } catch (raw) {
      throw new Error('ReadRecordRepository.getSessionsByDate: ' + reasonOf(raw));
    }
  }

  /** 某本书最近一段会话 */
  async getLatestSession(bookName: string, bookAuthor: string): Promise<ReadRecordSession | null> {
    try {
      return await this.recordDao.getLatestSessionByBook(normalizeIdentity(bookName),
        normalizeIdentity(bookAuthor));
    } catch (raw) {
      throw new Error('ReadRecordRepository.getLatestSession: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 删除 ═══════════════════════ */

  /** 删一条记录：会话、天明细、汇总一起删（对应 legado deleteReadRecord） */
  async deleteRecord(record: ReadRecord): Promise<boolean> {
    try {
      const bookName: string = normalizeIdentity(record.bookName);
      const bookAuthor: string = normalizeIdentity(record.bookAuthor);
      await this.runInTransaction(async (): Promise<void> => {
        await this.recordDao.deleteSessionsByBook(record.deviceId, bookName, bookAuthor);
        await this.recordDao.deleteDetailsByBook(record.deviceId, bookName, bookAuthor);
        await this.recordDao.delete(record);
      });
      return true;
    } catch (raw) {
      throw new Error('ReadRecordRepository.deleteRecord: ' + reasonOf(raw));
    }
  }

  /** 按书名+作者删（不分设备） */
  async deleteRecordByName(bookName: string, bookAuthor: string): Promise<void> {
    try {
      const name: string = normalizeIdentity(bookName);
      const author: string = normalizeIdentity(bookAuthor);
      await this.runInTransaction(async (): Promise<void> => {
        await this.recordDao.deleteSessionByName(name, author);
        await this.recordDao.deleteDetailByName(name, author);
        await this.recordDao.deleteByName(name, author);
      });
    } catch (raw) {
      throw new Error('ReadRecordRepository.deleteRecordByName: ' + reasonOf(raw));
    }
  }

  /** 清空全部阅读记录（三张表一起） */
  async clearAll(): Promise<void> {
    try {
      await this.runInTransaction(async (): Promise<void> => {
        await this.recordDao.clearReadRecordSessions();
        await this.recordDao.clearReadRecordDetails();
        await this.recordDao.clearReadRecords();
      });
    } catch (raw) {
      throw new Error('ReadRecordRepository.clearAll: ' + reasonOf(raw));
    }
  }

  /** 清理重复会话（导入/同步造成的重复段） */
  async deleteDuplicateSessions(): Promise<void> {
    try {
      await this.runInTransaction(async (): Promise<void> => {
        await this.recordDao.deleteDuplicateSessions();
      });
    } catch (raw) {
      throw new Error('ReadRecordRepository.deleteDuplicateSessions: ' + reasonOf(raw));
    }
  }

  /* ═══════════════════════ 内部工具 ═══════════════════════ */

  /** 会话列表的时长合计 */
  private static sumDuration(sessions: ReadRecordSession[]): number {
    let total: number = 0;
    for (const session of sessions) {
      total += session.duration();
    }
    return total;
  }

  /** 会话列表按天切分后的时长合计（与写入时的切分口径一致） */
  private static sumDurationByDate(sessions: ReadRecordSession[]): Map<string, number> {
    const out: Map<string, number> = new Map<string, number>();
    for (const session of sessions) {
      const per: Map<string, number> = durationByDate(session);
      const dates: string[] = Array.from(per.keys());
      for (const date of dates) {
        const value: number | undefined = per.get(date);
        const old: number | undefined = out.get(date);
        out.set(date, (old === undefined ? 0 : old) + (value === undefined ? 0 : value));
      }
    }
    return out;
  }

  /** 某天剩余会话里最早开始时间；没有则用兜底值 */
  private static firstStartOf(sessions: ReadRecordSession[], date: string, fallback: number): number {
    let best: number = 0;
    const dayStart: number = DateUtils.parseDate(date, READ_RECORD_DATE_PATTERN);
    const dayEnd: number = nextDayStart(dayStart);
    for (const session of sessions) {
      if (session.endTime <= dayStart || session.startTime >= dayEnd) {
        continue;
      }
      const start: number = session.startTime > dayStart ? session.startTime : dayStart;
      if (best === 0 || start < best) {
        best = start;
      }
    }
    return best === 0 ? fallback : best;
  }

  /** 某天剩余会话里最晚结束时间；没有则用兜底值 */
  private static lastEndOf(sessions: ReadRecordSession[], date: string, fallback: number): number {
    let best: number = 0;
    const dayStart: number = DateUtils.parseDate(date, READ_RECORD_DATE_PATTERN);
    const dayEnd: number = nextDayStart(dayStart);
    for (const session of sessions) {
      if (session.endTime <= dayStart || session.startTime >= dayEnd) {
        continue;
      }
      const end: number = session.endTime < dayEnd ? session.endTime : dayEnd;
      if (end > best) {
        best = end;
      }
    }
    return best === 0 ? fallback : best;
  }

  /** 明细行的时长合计 */
  private static sumDeviceTimeOfDate(rows: ReadRecordDetailRow[]): number {
    let total: number = 0;
    for (const row of rows) {
      total += row.readTime;
    }
    return total;
  }

  /** 两个「首次时间」取较小的那个；0 表示未知 */
  private static minPositive(a: number, b: number): number {
    if (a <= 0) {
      return b;
    }
    if (b <= 0) {
      return a;
    }
    return a < b ? a : b;
  }

  /** 某时刻的日期串（供调用方构造 detail 的 date，避免重复实现时区口径） */
  static dateOf(millis: number): string {
    return dateStringOf(millis);
  }

  /** 会话按天切分（导出统计时复用同一口径） */
  static splitByDate(session: ReadRecordSession): Map<string, number> {
    return durationByDate(session);
  }
}
