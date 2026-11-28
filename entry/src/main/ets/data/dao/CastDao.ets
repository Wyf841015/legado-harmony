/**
 * 多角色朗读 DAO：角色表 + 章节角色分配表。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   data/dao/CastCharacterDao.kt        → CastCharacterDao（cast_characters）
 *   data/dao/ChapterRoleAssignmentDao.kt → ChapterRoleAssignmentDao（chapter_role_assignments）
 *
 * 为什么单独一个文件：这两张表在多角色朗读里是「一对主外」——
 *   角色（谁、用哪个音色） ←→ 分配（哪一句归谁）。
 * 之前两张表都只有 DDL、没有任何读写，所以多角色配音整条链路没法跑起来。
 *
 * 约定：只做 SQL，不做业务编排；表名用 Schema 里的 TABLE_* 常量。
 */
import { relationalStore } from '@kit.ArkData';
import { CastCharacter } from '../../core/CastCharacter';
import { ChapterRoleAssignment } from '../../core/ChapterRoleAssignment';
import { TABLE_CAST_CHARACTER, TABLE_CHAPTER_ROLE_ASSIGNMENT } from '../db/Schema';

function colIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const m = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    m.set(names[i], i);
  }
  return m;
}

function colStr(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): string {
  const i = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? '' : rs.getString(i);
}

function colNum(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): number {
  const i = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? 0 : rs.getLong(i);
}

/* ══════════════════════════ 角色 ══════════════════════════ */

export class CastCharacterDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): CastCharacter {
    const c = new CastCharacter();
    c.id = colStr(rs, idx, 'id');
    c.bookUrl = colStr(rs, idx, 'bookUrl');
    c.name = colStr(rs, idx, 'name');
    c.poolLabel = colStr(rs, idx, 'poolLabel');
    c.voiceId = colStr(rs, idx, 'voiceId');
    c.voiceEffect = colStr(rs, idx, 'voiceEffect');
    c.sortOrder = colNum(rs, idx, 'sortOrder');
    c.bubbleRuleJson = colStr(rs, idx, 'bubbleRuleJson');
    c.createdAt = colNum(rs, idx, 'createdAt');
    c.updatedAt = colNum(rs, idx, 'updatedAt');
    return c;
  }

  /** 一本书的全部角色（排过序的在前） */
  async byBook(bookUrl: string): Promise<CastCharacter[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_CAST_CHARACTER} where bookUrl = ? `
        + 'order by sortOrder asc, name asc', [bookUrl]);
    const out: CastCharacter[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 按身份（书 + 名字 + 声音池）取一个角色；没有返回 null */
  async byIdentity(bookUrl: string, name: string, poolLabel: string): Promise<CastCharacter | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_CAST_CHARACTER} where bookUrl = ? and name = ? and poolLabel = ?`,
      [bookUrl, name, poolLabel]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.mapRow(rs, colIndex(rs));
    } finally {
      rs.close();
    }
  }

  async byId(id: string): Promise<CastCharacter | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_CAST_CHARACTER} where id = ?`, [id]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.mapRow(rs, colIndex(rs));
    } finally {
      rs.close();
    }
  }

  async countByBook(bookUrl: string): Promise<number> {
    const rs = await this.store.querySql(
      `select count(*) as c from ${TABLE_CAST_CHARACTER} where bookUrl = ?`, [bookUrl]);
    try {
      return rs.goToFirstRow() ? colNum(rs, colIndex(rs), 'c') : 0;
    } finally {
      rs.close();
    }
  }

  /** 插入或按 id 覆盖（id 空则视为新增，调用方先给 id） */
  async upsert(c: CastCharacter): Promise<void> {
    const now: number = Date.now();
    const createdAt: number = c.createdAt > 0 ? c.createdAt : now;
    await this.store.executeSql(
      `insert into ${TABLE_CAST_CHARACTER} `
        + '(id, bookUrl, name, poolLabel, voiceId, voiceEffect, sortOrder, bubbleRuleJson, createdAt, updatedAt) '
        + 'values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
        + 'on conflict(id) do update set bookUrl = excluded.bookUrl, name = excluded.name, '
        + 'poolLabel = excluded.poolLabel, voiceId = excluded.voiceId, '
        + 'voiceEffect = excluded.voiceEffect, sortOrder = excluded.sortOrder, '
        + 'bubbleRuleJson = excluded.bubbleRuleJson, updatedAt = excluded.updatedAt',
      [c.id, c.bookUrl, c.name, c.poolLabel, c.voiceId, c.voiceEffect, c.sortOrder,
        c.bubbleRuleJson, createdAt, now]);
  }

  /** 按身份覆盖音色（存在则只改 voiceId，不存在则插入一行） */
  async bindVoice(bookUrl: string, name: string, poolLabel: string, voiceId: string,
    voiceEffect: string, newId: string): Promise<string> {
    const exists: CastCharacter | null = await this.byIdentity(bookUrl, name, poolLabel);
    const row: CastCharacter = exists === null ? new CastCharacter() : exists;
    if (exists === null) {
      row.id = newId;
      row.bookUrl = bookUrl;
      row.name = name;
      row.poolLabel = poolLabel;
      row.createdAt = Date.now();
    }
    row.voiceId = voiceId;
    row.voiceEffect = voiceEffect;
    await this.upsert(row);
    return row.id;
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_CAST_CHARACTER} where id = ?`, [id]);
    await this.store.executeSql(
      `delete from ${TABLE_CHAPTER_ROLE_ASSIGNMENT} where characterId = ?`, [id]);
  }
}

/* ══════════════════════════ 章节角色分配 ══════════════════════════ */

export class ChapterRoleAssignmentDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): ChapterRoleAssignment {
    const a = new ChapterRoleAssignment();
    a.bookUrl = colStr(rs, idx, 'bookUrl');
    a.chapterIndex = colNum(rs, idx, 'chapterIndex');
    a.quoteOrdinal = colNum(rs, idx, 'quoteOrdinal');
    a.characterId = colStr(rs, idx, 'characterId');
    a.characterName = colStr(rs, idx, 'characterName');
    a.voicePoolLabel = colStr(rs, idx, 'voicePoolLabel');
    a.voiceEffect = colStr(rs, idx, 'voiceEffect');
    a.createdAt = colNum(rs, idx, 'createdAt');
    a.updatedAt = colNum(rs, idx, 'updatedAt');
    return a;
  }

  /** 一章的全部分配（按开引号序号升序） */
  async byChapter(bookUrl: string, chapterIndex: number): Promise<ChapterRoleAssignment[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_CHAPTER_ROLE_ASSIGNMENT} where bookUrl = ? and chapterIndex = ? `
        + 'order by quoteOrdinal asc', [bookUrl, chapterIndex]);
    const out: ChapterRoleAssignment[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 下单条分配（按联合主键覆盖） */
  async upsert(a: ChapterRoleAssignment): Promise<void> {
    const now: number = Date.now();
    const createdAt: number = a.createdAt > 0 ? a.createdAt : now;
    await this.store.executeSql(
      `insert into ${TABLE_CHAPTER_ROLE_ASSIGNMENT} `
        + '(bookUrl, chapterIndex, quoteOrdinal, characterId, characterName, voicePoolLabel, '
        + 'voiceEffect, createdAt, updatedAt) values (?, ?, ?, ?, ?, ?, ?, ?, ?) '
        + 'on conflict(bookUrl, chapterIndex, quoteOrdinal) do update set '
        + 'characterId = excluded.characterId, characterName = excluded.characterName, '
        + 'voicePoolLabel = excluded.voicePoolLabel, voiceEffect = excluded.voiceEffect, '
        + 'updatedAt = excluded.updatedAt',
      [a.bookUrl, a.chapterIndex, a.quoteOrdinal, a.characterId, a.characterName,
        a.voicePoolLabel, a.voiceEffect, createdAt, now]);
  }

  /** 一批分配整体覆盖（先清同章再插，用于「AI 识别结果落库」） */
  async replaceChapter(bookUrl: string, chapterIndex: number,
    rows: ChapterRoleAssignment[]): Promise<void> {
    await this.clearChapter(bookUrl, chapterIndex);
    for (let i = 0; i < rows.length; i++) {
      const one: ChapterRoleAssignment = rows[i];
      one.bookUrl = bookUrl;
      one.chapterIndex = chapterIndex;
      await this.upsert(one);
    }
  }

  /** 清掉一章的分配 */
  async clearChapter(bookUrl: string, chapterIndex: number): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_CHAPTER_ROLE_ASSIGNMENT} where bookUrl = ? and chapterIndex = ?`,
      [bookUrl, chapterIndex]);
  }

  async countByBook(bookUrl: string): Promise<number> {
    const rs = await this.store.querySql(
      `select count(*) as c from ${TABLE_CHAPTER_ROLE_ASSIGNMENT} where bookUrl = ?`, [bookUrl]);
    try {
      return rs.goToFirstRow() ? colNum(rs, colIndex(rs), 'c') : 0;
    } finally {
      rs.close();
    }
  }
}
