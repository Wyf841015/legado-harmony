/**
 * 书籍「叙事资料」DAO：角色 / 角色事件 / 角色关系 / 知识条目 / 大纲节点。
 *
 * 迁移来源（GPL-3.0，legado 上游，HapeLee/legado-with-MD3 分支的 AI 增强实体）：
 *   · entities/BookCharacterProfile.kt   → CharacterProfileDao（book_character_profiles，主键 id）
 *   · entities/BookCharacterEvent.kt     → CharacterEventDao（book_character_events，主键 id）
 *   · entities/BookCharacterRelation.kt  → CharacterRelationDao（book_character_relations）
 *   · entities/BookKnowledgeEntry.kt     → KnowledgeEntryDao（book_knowledge_entries）
 *   · entities/BookOutlineNode.kt        → OutlineNodeDao（book_outline_nodes）
 *
 * 对应页面路由：MainRouteBookCharacterList / Detail / Network、MainRouteBookKnowledgeList / Detail、
 * MainRouteBookEventList / Detail。
 *
 * 说明：实体集中在 core/BookKnowledge.ets（一个文件 5 个 class），本 DAO 只做 SQL 映射，
 * 不在这里做任何 JSON 字段（aliasesJson/tagsJson/keywordsJson/evidenceJson）的解析 ——
 * 解析留给各自 ViewModel，避免把展示逻辑混进持久化层。
 */
import { relationalStore } from '@kit.ArkData';
import {
  BookCharacterProfile, BookCharacterEvent, BookCharacterRelation,
  BookKnowledgeEntry, BookOutlineNode
} from '../../core/BookKnowledge';
import {
  TABLE_BOOK_CHARACTER_PROFILE, TABLE_BOOK_CHARACTER_EVENT, TABLE_BOOK_CHARACTER_RELATION,
  TABLE_BOOK_KNOWLEDGE_ENTRY, TABLE_BOOK_OUTLINE_NODE
} from '../db/Schema';

function buildColumnIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const index = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    index.set(names[i], i);
  }
  return index;
}

function readStr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): string {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return '';
  }
  return rs.getString(i);
}

function readNum(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return 0;
  }
  return rs.getLong(i);
}

/** 可空整数列：NULL 返回 fallback（如 chapterIndex 可能为空） */
function readNumOr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string,
  fallback: number): number {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return fallback;
  }
  return rs.getLong(i);
}

function readReal(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return 0;
  }
  return rs.getDouble(i);
}

// ═══════════════════════════ 角色 ═══════════════════════════

export class CharacterProfileDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): BookCharacterProfile {
    const c = new BookCharacterProfile();
    c.id = readStr(rs, idx, 'id');
    c.bookUrl = readStr(rs, idx, 'bookUrl');
    c.name = readStr(rs, idx, 'name');
    c.aliasesJson = readStr(rs, idx, 'aliasesJson');
    c.avatarUri = readStr(rs, idx, 'avatarUri');
    c.tagsJson = readStr(rs, idx, 'tagsJson');
    c.role = readStr(rs, idx, 'role');
    c.voiceGender = readStr(rs, idx, 'voiceGender');
    c.voiceAgeBand = readStr(rs, idx, 'voiceAgeBand');
    c.personality = readStr(rs, idx, 'personality');
    c.summary = readStr(rs, idx, 'summary');
    c.status = readNum(rs, idx, 'status');
    c.source = readStr(rs, idx, 'source');
    c.confidence = readReal(rs, idx, 'confidence');
    c.schemaVersion = readNum(rs, idx, 'schemaVersion');
    c.createdAt = readNum(rs, idx, 'createdAt');
    c.updatedAt = readNum(rs, idx, 'updatedAt');
    return c;
  }

  /**
   * 某本书的角色列表。
   * deleted 状态默认排除（上游用 status 标记软删），includeDeleted 可显式包含。
   */
  async byBook(bookUrl: string, includeDeleted: boolean): Promise<BookCharacterProfile[]> {
    const sql: string = includeDeleted
      ? `select * from ${TABLE_BOOK_CHARACTER_PROFILE} where bookUrl = ? order by updatedAt desc`
      : `select * from ${TABLE_BOOK_CHARACTER_PROFILE} where bookUrl = ? and status != 3 order by updatedAt desc`;
    const rs = await this.store.querySql(sql, [bookUrl]);
    const out: BookCharacterProfile[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async byId(id: string): Promise<BookCharacterProfile | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_CHARACTER_PROFILE} where id = ?`, [id]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.mapRow(rs, buildColumnIndex(rs));
    } finally {
      rs.close();
    }
  }

  async count(bookUrl: string): Promise<number> {
    const rs = await this.store.querySql(
      `select count(*) from ${TABLE_BOOK_CHARACTER_PROFILE} where bookUrl = ? and status != 3`, [bookUrl]);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async insert(c: BookCharacterProfile): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_BOOK_CHARACTER_PROFILE}` +
      `(id, bookUrl, name, aliasesJson, avatarUri, tagsJson, role, voiceGender, voiceAgeBand, ` +
      `personality, summary, status, source, confidence, schemaVersion, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [c.id, c.bookUrl, c.name, c.aliasesJson, c.avatarUri, c.tagsJson, c.role, c.voiceGender,
        c.voiceAgeBand, c.personality, c.summary, c.status, c.source, c.confidence,
        c.schemaVersion, c.createdAt, c.updatedAt]);
  }

  async update(c: BookCharacterProfile): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BOOK_CHARACTER_PROFILE} set name = ?, aliasesJson = ?, avatarUri = ?, ` +
      `tagsJson = ?, role = ?, voiceGender = ?, voiceAgeBand = ?, personality = ?, summary = ?, ` +
      `status = ?, source = ?, confidence = ?, updatedAt = ? where id = ?`,
      [c.name, c.aliasesJson, c.avatarUri, c.tagsJson, c.role, c.voiceGender, c.voiceAgeBand,
        c.personality, c.summary, c.status, c.source, c.confidence, c.updatedAt, c.id]);
  }

  /** 软删（status = DELETED），保留数据供关系网引用 */
  async softDelete(id: string, deletedStatus: number, now: number): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BOOK_CHARACTER_PROFILE} set status = ?, updatedAt = ? where id = ?`,
      [deletedStatus, now, id]);
  }

  async hardDelete(id: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_BOOK_CHARACTER_PROFILE} where id = ?`, [id]);
  }
}

// ═══════════════════════════ 角色事件 ═══════════════════════════

export class CharacterEventDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): BookCharacterEvent {
    const e = new BookCharacterEvent();
    e.id = readStr(rs, idx, 'id');
    e.bookUrl = readStr(rs, idx, 'bookUrl');
    e.characterId = readStr(rs, idx, 'characterId');
    e.chapterIndex = readNumOr(rs, idx, 'chapterIndex', -1);
    e.chapterTitle = readStr(rs, idx, 'chapterTitle');
    e.eventTimeText = readStr(rs, idx, 'eventTimeText');
    e.content = readStr(rs, idx, 'content');
    e.importance = readNum(rs, idx, 'importance');
    e.sourceTextHash = readStr(rs, idx, 'sourceTextHash');
    e.evidenceJson = readStr(rs, idx, 'evidenceJson');
    e.source = readStr(rs, idx, 'source');
    e.confidence = readReal(rs, idx, 'confidence');
    e.schemaVersion = readNum(rs, idx, 'schemaVersion');
    e.createdAt = readNum(rs, idx, 'createdAt');
    e.updatedAt = readNum(rs, idx, 'updatedAt');
    return e;
  }

  /** 某角色的全部事件，按章节序 + 重要度排序 */
  async byCharacter(characterId: string): Promise<BookCharacterEvent[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_CHARACTER_EVENT} where characterId = ? ` +
      `order by chapterIndex asc, importance desc`, [characterId]);
    const out: BookCharacterEvent[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 整本书的事件（事件列表页用） */
  async byBook(bookUrl: string): Promise<BookCharacterEvent[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_CHARACTER_EVENT} where bookUrl = ? ` +
      `order by chapterIndex asc, importance desc`, [bookUrl]);
    const out: BookCharacterEvent[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async count(bookUrl: string): Promise<number> {
    const rs = await this.store.querySql(
      `select count(*) from ${TABLE_BOOK_CHARACTER_EVENT} where bookUrl = ?`, [bookUrl]);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async insert(e: BookCharacterEvent): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_BOOK_CHARACTER_EVENT}` +
      `(id, bookUrl, characterId, chapterIndex, chapterTitle, eventTimeText, content, importance, ` +
      `sourceTextHash, evidenceJson, source, confidence, schemaVersion, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [e.id, e.bookUrl, e.characterId, e.chapterIndex, e.chapterTitle, e.eventTimeText, e.content,
        e.importance, e.sourceTextHash, e.evidenceJson, e.source, e.confidence,
        e.schemaVersion, e.createdAt, e.updatedAt]);
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_BOOK_CHARACTER_EVENT} where id = ?`, [id]);
  }
}

// ═══════════════════════════ 角色关系 ═══════════════════════════

export class CharacterRelationDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): BookCharacterRelation {
    const r = new BookCharacterRelation();
    r.id = readStr(rs, idx, 'id');
    r.bookUrl = readStr(rs, idx, 'bookUrl');
    r.fromCharacterId = readStr(rs, idx, 'fromCharacterId');
    r.toCharacterId = readStr(rs, idx, 'toCharacterId');
    r.relationType = readStr(rs, idx, 'relationType');
    r.summary = readStr(rs, idx, 'summary');
    r.attitude = readStr(rs, idx, 'attitude');
    r.evidenceJson = readStr(rs, idx, 'evidenceJson');
    r.chapterIndex = readNumOr(rs, idx, 'chapterIndex', -1);
    r.status = readNum(rs, idx, 'status');
    r.source = readStr(rs, idx, 'source');
    r.confidence = readReal(rs, idx, 'confidence');
    r.schemaVersion = readNum(rs, idx, 'schemaVersion');
    r.createdAt = readNum(rs, idx, 'createdAt');
    r.updatedAt = readNum(rs, idx, 'updatedAt');
    return r;
  }

  /** 整本书的关系（关系网页用） */
  async byBook(bookUrl: string): Promise<BookCharacterRelation[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_CHARACTER_RELATION} where bookUrl = ? order by updatedAt desc`,
      [bookUrl]);
    const out: BookCharacterRelation[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 与某角色相关的全部关系（from 或 to） */
  async byCharacter(characterId: string): Promise<BookCharacterRelation[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_CHARACTER_RELATION} ` +
      `where fromCharacterId = ? or toCharacterId = ? order by updatedAt desc`,
      [characterId, characterId]);
    const out: BookCharacterRelation[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async insert(r: BookCharacterRelation): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_BOOK_CHARACTER_RELATION}` +
      `(id, bookUrl, fromCharacterId, toCharacterId, relationType, summary, attitude, evidenceJson, ` +
      `chapterIndex, status, source, confidence, schemaVersion, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [r.id, r.bookUrl, r.fromCharacterId, r.toCharacterId, r.relationType, r.summary, r.attitude,
        r.evidenceJson, r.chapterIndex, r.status, r.source, r.confidence,
        r.schemaVersion, r.createdAt, r.updatedAt]);
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_BOOK_CHARACTER_RELATION} where id = ?`, [id]);
  }
}

// ═══════════════════════════ 知识条目 ═══════════════════════════

export class KnowledgeEntryDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): BookKnowledgeEntry {
    const k = new BookKnowledgeEntry();
    k.id = readStr(rs, idx, 'id');
    k.bookUrl = readStr(rs, idx, 'bookUrl');
    k.type = readStr(rs, idx, 'type');
    k.title = readStr(rs, idx, 'title');
    k.keywordsJson = readStr(rs, idx, 'keywordsJson');
    k.content = readStr(rs, idx, 'content');
    k.scopeStartChapter = readNumOr(rs, idx, 'scopeStartChapter', -1);
    k.scopeEndChapter = readNumOr(rs, idx, 'scopeEndChapter', -1);
    k.priority = readNum(rs, idx, 'priority');
    k.source = readStr(rs, idx, 'source');
    k.confidence = readReal(rs, idx, 'confidence');
    k.evidenceJson = readStr(rs, idx, 'evidenceJson');
    k.schemaVersion = readNum(rs, idx, 'schemaVersion');
    k.createdAt = readNum(rs, idx, 'createdAt');
    k.updatedAt = readNum(rs, idx, 'updatedAt');
    return k;
  }

  /** 整本书的知识条目，按优先级倒序 */
  async byBook(bookUrl: string): Promise<BookKnowledgeEntry[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_KNOWLEDGE_ENTRY} where bookUrl = ? ` +
      `order by priority desc, updatedAt desc`, [bookUrl]);
    const out: BookKnowledgeEntry[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 关键字搜索（标题 / 内容 / 关键词） */
  async search(bookUrl: string, keyword: string): Promise<BookKnowledgeEntry[]> {
    const like: string = `%${keyword}%`;
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_KNOWLEDGE_ENTRY} where bookUrl = ? ` +
      `and (title like ? or content like ? or keywordsJson like ?) ` +
      `order by priority desc, updatedAt desc`, [bookUrl, like, like, like]);
    const out: BookKnowledgeEntry[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async byId(id: string): Promise<BookKnowledgeEntry | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_KNOWLEDGE_ENTRY} where id = ?`, [id]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.mapRow(rs, buildColumnIndex(rs));
    } finally {
      rs.close();
    }
  }

  async count(bookUrl: string): Promise<number> {
    const rs = await this.store.querySql(
      `select count(*) from ${TABLE_BOOK_KNOWLEDGE_ENTRY} where bookUrl = ?`, [bookUrl]);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async insert(k: BookKnowledgeEntry): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_BOOK_KNOWLEDGE_ENTRY}` +
      `(id, bookUrl, type, title, keywordsJson, content, scopeStartChapter, scopeEndChapter, ` +
      `priority, source, confidence, evidenceJson, schemaVersion, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [k.id, k.bookUrl, k.type, k.title, k.keywordsJson, k.content,
        k.scopeStartChapter, k.scopeEndChapter, k.priority, k.source, k.confidence,
        k.evidenceJson, k.schemaVersion, k.createdAt, k.updatedAt]);
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_BOOK_KNOWLEDGE_ENTRY} where id = ?`, [id]);
  }
}

// ═══════════════════════════ 大纲节点 ═══════════════════════════

export class OutlineNodeDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): BookOutlineNode {
    const n = new BookOutlineNode();
    n.id = readStr(rs, idx, 'id');
    n.bookUrl = readStr(rs, idx, 'bookUrl');
    n.parentId = readStr(rs, idx, 'parentId');
    n.nodeType = readStr(rs, idx, 'nodeType');
    n.title = readStr(rs, idx, 'title');
    n.summary = readStr(rs, idx, 'summary');
    n.order = readNum(rs, idx, 'order');
    n.source = readStr(rs, idx, 'source');
    n.createdAt = readNum(rs, idx, 'createdAt');
    n.updatedAt = readNum(rs, idx, 'updatedAt');
    return n;
  }

  async byBook(bookUrl: string): Promise<BookOutlineNode[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_OUTLINE_NODE} where bookUrl = ? order by \`order\` asc`, [bookUrl]);
    const out: BookOutlineNode[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }
}
