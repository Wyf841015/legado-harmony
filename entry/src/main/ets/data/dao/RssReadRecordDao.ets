/**
 * RSS 阅读记录 DAO。
 *
 * 上游对应（GPL-3.0，legado）：data/dao/RssReadRecordDao.kt
 *   insertRecord(vararg)  @Insert(onConflict = IGNORE) — 同一篇重复打开不覆盖首次时间
 *   getRecords()          order by readTime desc
 *   countRecords
 *   deleteAllRecord()
 *
 * 用途：RSS 文章列表的「阅读记录」抽屉（上游 RssReadRecordSheet）——
 * 列最近读过的文章，点一条能直接打开；同时给出「已读多少篇」。
 *
 * 实体侧早已备好双向转换（RssArticle.toRecordData() / RssReadRecord.fromData()），
 * 缺的一直是这层 DAO 与页面接线，所以 rssReadRecords 表此前是零读写的。
 */
import { relationalStore } from '@kit.ArkData';
import { RssReadRecord } from '../../core/RssReadRecord';
import { RssReadRecordData } from '../../core/BaseRssArticle';
import { TABLE_RSS_READ_RECORD } from '../db/Schema';

function colIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const m: Map<string, number> = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    m.set(names[i], i);
  }
  return m;
}

function s(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): string {
  const i: number | undefined = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? '' : rs.getString(i);
}

function n(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  const i: number | undefined = idx.get(name);
  return (i === undefined || rs.isColumnNull(i)) ? 0 : rs.getLong(i);
}

export class RssReadRecordDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): RssReadRecord {
    const d: RssReadRecordData = {
      record: s(rs, idx, 'record'),
      title: s(rs, idx, 'title'),
      readTime: n(rs, idx, 'readTime'),
      // DDL 是 INTEGER 0/1；只有 1 才算已读
      read: n(rs, idx, 'read') === 1,
      origin: s(rs, idx, 'origin'),
      sort: s(rs, idx, 'sort'),
      image: s(rs, idx, 'image'),
      type: n(rs, idx, 'type'),
      durPos: n(rs, idx, 'durPos'),
      pubDate: s(rs, idx, 'pubDate')
    };
    return RssReadRecord.fromData(d);
  }

  /**
   * 落一条阅读记录（主键 record 已存在则**不覆盖**）。
   *
   * 用 insert or ignore 而不是 replace：上游是 @Insert(onConflict = IGNORE)。
   * 若用 replace，同一篇反复打开会把 readTime 一直刷新，
   * 「最近阅读」列表就变成「刚刚点过的排在前面」，看不出真正的首次阅读顺序。
   */
  async insertRecord(record: RssReadRecord): Promise<void> {
    await this.store.executeSql(
      `insert or ignore into ${TABLE_RSS_READ_RECORD} `
        + '(record, title, readTime, read, origin, sort, image, type, durPos, pubDate) '
        + 'values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [record.record, record.title, record.readTime, record.read ? 1 : 0, record.origin,
        record.sort, record.image, record.type, record.durPos, record.pubDate]);
  }

  /** 全部记录，按阅读时间倒序（最新读的在前） */
  async getRecords(): Promise<RssReadRecord[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_RSS_READ_RECORD} order by readTime desc`);
    const out: RssReadRecord[] = [];
    try {
      const idx: Map<string, number> = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 某个 RSS 源的记录（按阅读时间倒序） */
  async getRecordsOfOrigin(origin: string): Promise<RssReadRecord[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_RSS_READ_RECORD} where origin = ? order by readTime desc`,
      [origin]);
    const out: RssReadRecord[] = [];
    try {
      const idx: Map<string, number> = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async countRecords(): Promise<number> {
    const rs = await this.store.querySql(
      `select count(1) as c from ${TABLE_RSS_READ_RECORD}`);
    try {
      if (!rs.goToFirstRow()) {
        return 0;
      }
      return n(rs, colIndex(rs), 'c');
    } finally {
      rs.close();
    }
  }

  async deleteAllRecord(): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_RSS_READ_RECORD}`);
  }

  async deleteRecord(record: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_RSS_READ_RECORD} where record = ?`, [record]);
  }

  /** 删除某个订阅源下的全部阅读记录（删源时一并清理） */
  async deleteByOrigin(origin: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_RSS_READ_RECORD} where origin = ?`, [origin]);
  }
}

/**
 * 时间显示（列表右侧）：今天显示时分，今年显示月日，更早显示年月日。
 * 抽成纯函数是为了能单测——时间格式化最容易在跨年/跨天边界出错。
 */
export function formatReadTime(readTime: number, now: number): string {
  if (readTime <= 0) {
    return '';
  }
  const d: Date = new Date(readTime);
  const t: Date = new Date(now);
  const sameDay: boolean = d.getFullYear() === t.getFullYear()
    && d.getMonth() === t.getMonth() && d.getDate() === t.getDate();
  const pad = (v: number): string => (v < 10 ? '0' : '') + `${v}`;
  if (sameDay) {
    return `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }
  if (d.getFullYear() === t.getFullYear()) {
    return `${d.getMonth() + 1}月${d.getDate()}日`;
  }
  return `${d.getFullYear()}年${d.getMonth() + 1}月${d.getDate()}日`;
}
