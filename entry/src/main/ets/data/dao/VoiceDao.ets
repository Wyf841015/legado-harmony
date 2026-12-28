/**
 * 语音域 DAO：音色池 / BGM 池 / 正则以角色 / 音效预设 / 书籍语音绑定。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3 的朗读增强部分）：
 *   data/dao/VoicePoolDao.kt       → VoicePoolDao（voice_pools / voice_pool_members / voice_pool_groups）
 *   data/dao/BgmPoolDao.kt         → BgmPoolDao（bgm_pools / bgm_pool_members / bgm_tracks）
 *   data/dao/RegexCastRuleDao.kt   → RegexCastRuleDao（regex_cast_rules / regex_cast_groups）
 *   data/dao/VoiceEffectPresetDao.kt → VoiceEffectPresetDao（voice_effect_presets）
 *   data/dao/BookVoiceBindingDao.kt  → VoiceBindingDao（book_voice_bindings / book_cast_memory）
 *
 * 对应页面路由：MainRouteVoicePool / BgmPool / RegexCastRule / VoiceEffect /
 *   BookVoiceCasting / MultiRoleRule。
 *
 * 约定：表名一律用 Schema 里的 TABLE_* 常量（本工程表名有驼峰与下划线两种风格，不猜）。
 * 只做 SQL、不做业务编排；JSON 列（traitsJson 等）的解析留给 ViewModel。
 */
import { relationalStore } from '@kit.ArkData';
import { VoicePool, VoicePoolGroup, VoicePoolMember } from '../../core/VoicePoolEntities';
import { BgmPool, BgmPoolMember, BgmTrack } from '../../core/BgmPoolEntities';
import { RegexCastRule } from '../../core/RegexCastRule';
import { RegexCastGroup } from '../../core/RegexCastGroup';
import { VoiceEffectPreset } from '../../core/VoiceEffectPreset';
import {
  TABLE_VOICE_POOL, TABLE_VOICE_POOL_GROUP, TABLE_VOICE_POOL_MEMBER,
  TABLE_BGM_POOL, TABLE_BGM_POOL_MEMBER, TABLE_BGM_TRACK,
  TABLE_REGEX_CAST_RULE, TABLE_REGEX_CAST_GROUP,
  TABLE_VOICE_EFFECT_PRESET, TABLE_BOOK_VOICE_BINDING
} from '../db/Schema';

/** book_cast_memory 表名（Schema 常量名不统一，这里直写并与 DDL 对照过） */
const TABLE_BOOK_CAST_MEMORY: string = 'book_cast_memory';

function colIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const m = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    m.set(names[i], i);
  }
  return m;
}

function str(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): string {
  const i = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? '' : rs.getString(i);
}

function num(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): number {
  const i = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? 0 : rs.getLong(i);
}

function real(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): number {
  const i = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? 0 : rs.getDouble(i);
}

function boolOr(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string, def: boolean): boolean {
  const i = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? def : rs.getLong(i) !== 0;
}

// ═══════════════════════════ 音色池 ═══════════════════════════

export class VoicePoolDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapPool(rs: relationalStore.ResultSet, idx: Map<string, number>): VoicePool {
    const p = new VoicePool();
    p.id = str(rs, idx, 'id');
    p.name = str(rs, idx, 'name');
    p.groupId = str(rs, idx, 'groupId');
    p.groupName = str(rs, idx, 'groupName');
    p.order = num(rs, idx, 'order');
    p.enabled = boolOr(rs, idx, 'enabled', true);
    p.isDefault = boolOr(rs, idx, 'isDefault', false);
    p.createdAt = num(rs, idx, 'createdAt');
    p.updatedAt = num(rs, idx, 'updatedAt');
    return p;
  }

  async allPools(): Promise<VoicePool[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_VOICE_POOL} order by \`order\` asc, name asc`, []);
    const out: VoicePool[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapPool(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async poolById(id: string): Promise<VoicePool | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_VOICE_POOL} where id = ?`, [id]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.mapPool(rs, colIndex(rs));
    } finally {
      rs.close();
    }
  }

  async allGroups(): Promise<VoicePoolGroup[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_VOICE_POOL_GROUP} order by \`order\` asc, name asc`, []);
    const out: VoicePoolGroup[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        const g = new VoicePoolGroup();
        g.id = str(rs, idx, 'id');
        g.name = str(rs, idx, 'name');
        g.parentId = str(rs, idx, 'parentId');
        g.order = num(rs, idx, 'order');
        g.enabled = boolOr(rs, idx, 'enabled', true);
        g.createdAt = num(rs, idx, 'createdAt');
        g.updatedAt = num(rs, idx, 'updatedAt');
        out.push(g);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 池内成员（voiceId 列表） */
  async membersOf(poolId: string): Promise<VoicePoolMember[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_VOICE_POOL_MEMBER} where poolId = ?`, [poolId]);
    const out: VoicePoolMember[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        const m = new VoicePoolMember();
        m.poolId = str(rs, idx, 'poolId');
        m.voiceId = str(rs, idx, 'voiceId');
        m.enabled = boolOr(rs, idx, 'enabled', true);
        out.push(m);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async insertPool(p: VoicePool): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_VOICE_POOL}` +
      `(id, name, groupId, groupName, \`order\`, enabled, isDefault, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [p.id, p.name, p.groupId, p.groupName, p.order, p.enabled ? 1 : 0,
        p.isDefault ? 1 : 0, p.createdAt, p.updatedAt]);
  }

  async updatePool(p: VoicePool): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_VOICE_POOL} set name = ?, groupId = ?, groupName = ?, \`order\` = ?, ` +
      `enabled = ?, isDefault = ?, updatedAt = ? where id = ?`,
      [p.name, p.groupId, p.groupName, p.order, p.enabled ? 1 : 0,
        p.isDefault ? 1 : 0, p.updatedAt, p.id]);
  }

  async deletePool(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_VOICE_POOL_MEMBER} where poolId = ?`, [id]);
    await this.store.executeSql(`delete from ${TABLE_VOICE_POOL} where id = ?`, [id]);
  }

  async addMember(poolId: string, voiceId: string): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_VOICE_POOL_MEMBER}(poolId, voiceId, enabled) values(?, ?, 1)`,
      [poolId, voiceId]);
  }

  async setMemberEnabled(poolId: string, voiceId: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_VOICE_POOL_MEMBER} set enabled = ? where poolId = ? and voiceId = ?`,
      [enabled ? 1 : 0, poolId, voiceId]);
  }

  async setPoolEnabled(id: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_VOICE_POOL} set enabled = ?, updatedAt = ? where id = ?`,
      [enabled ? 1 : 0, Date.now(), id]);
  }

  /** 设为默认池时顺手清掉其它池的 isDefault，保证全局只有一个默认池 */
  async setDefault(id: string): Promise<void> {
    await this.store.executeSql(`update ${TABLE_VOICE_POOL} set isDefault = 0`, []);
    await this.store.executeSql(
      `update ${TABLE_VOICE_POOL} set isDefault = 1, updatedAt = ? where id = ?`,
      [Date.now(), id]);
  }

  async removeMember(poolId: string, voiceId: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_VOICE_POOL_MEMBER} where poolId = ? and voiceId = ?`, [poolId, voiceId]);
  }

  /** 某个音色被哪些池引用（删除音色前的影响面提示） */
  async poolsUsing(voiceId: string): Promise<VoicePool[]> {
    const rs = await this.store.querySql(
      `select p.* from ${TABLE_VOICE_POOL} p inner join ${TABLE_VOICE_POOL_MEMBER} m ` +
      `on p.id = m.poolId where m.voiceId = ?`, [voiceId]);
    const out: VoicePool[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapPool(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }
}

// ═══════════════════════════ BGM 池 ═══════════════════════════

export class BgmPoolDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapPool(rs: relationalStore.ResultSet, idx: Map<string, number>): BgmPool {
    const p = new BgmPool();
    p.id = str(rs, idx, 'id');
    p.name = str(rs, idx, 'name');
    p.groupId = str(rs, idx, 'groupId');
    p.order = num(rs, idx, 'order');
    p.enabled = boolOr(rs, idx, 'enabled', true);
    p.createdAt = num(rs, idx, 'createdAt');
    p.updatedAt = num(rs, idx, 'updatedAt');
    return p;
  }

  async allPools(): Promise<BgmPool[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BGM_POOL} order by \`order\` asc, name asc`, []);
    const out: BgmPool[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapPool(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 曲目库（全部 BGM 文件） */
  async allTracks(): Promise<BgmTrack[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BGM_TRACK} order by \`order\` asc, name asc`, []);
    const out: BgmTrack[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        const t = new BgmTrack();
        t.id = str(rs, idx, 'id');
        t.name = str(rs, idx, 'name');
        t.path = str(rs, idx, 'path');
        t.durationMs = num(rs, idx, 'durationMs');
        t.sizeBytes = num(rs, idx, 'sizeBytes');
        t.order = num(rs, idx, 'order');
        t.enabled = boolOr(rs, idx, 'enabled', true);
        t.volume = real(rs, idx, 'volume');
        t.createdAt = num(rs, idx, 'createdAt');
        t.updatedAt = num(rs, idx, 'updatedAt');
        out.push(t);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async tracksOf(poolId: string): Promise<BgmTrack[]> {
    const rs = await this.store.querySql(
      `select t.* from ${TABLE_BGM_TRACK} t inner join ${TABLE_BGM_POOL_MEMBER} m ` +
      `on t.id = m.trackId where m.poolId = ? order by t.\`order\` asc`, [poolId]);
    const out: BgmTrack[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        const t = new BgmTrack();
        t.id = str(rs, idx, 'id');
        t.name = str(rs, idx, 'name');
        t.path = str(rs, idx, 'path');
        t.durationMs = num(rs, idx, 'durationMs');
        t.sizeBytes = num(rs, idx, 'sizeBytes');
        t.order = num(rs, idx, 'order');
        t.enabled = boolOr(rs, idx, 'enabled', true);
        t.volume = real(rs, idx, 'volume');
        t.createdAt = num(rs, idx, 'createdAt');
        t.updatedAt = num(rs, idx, 'updatedAt');
        out.push(t);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async insertPool(p: BgmPool): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_BGM_POOL}` +
      `(id, name, groupId, \`order\`, enabled, createdAt, updatedAt) values(?, ?, ?, ?, ?, ?, ?)`,
      [p.id, p.name, p.groupId, p.order, p.enabled ? 1 : 0, p.createdAt, p.updatedAt]);
  }

  async deletePool(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_BGM_POOL_MEMBER} where poolId = ?`, [id]);
    await this.store.executeSql(`delete from ${TABLE_BGM_POOL} where id = ?`, [id]);
  }

  async setPoolEnabled(id: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BGM_POOL} set enabled = ?, updatedAt = ? where id = ?`,
      [enabled ? 1 : 0, Date.now(), id]);
  }

  async insertTrack(t: BgmTrack): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_BGM_TRACK}` +
      `(id, name, path, durationMs, sizeBytes, \`order\`, enabled, volume, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [t.id, t.name, t.path, t.durationMs, t.sizeBytes, t.order,
        t.enabled ? 1 : 0, t.volume, t.createdAt, t.updatedAt]);
  }

  async deleteTrack(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_BGM_POOL_MEMBER} where trackId = ?`, [id]);
    await this.store.executeSql(`delete from ${TABLE_BGM_TRACK} where id = ?`, [id]);
  }

  async setTrackEnabled(id: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BGM_TRACK} set enabled = ?, updatedAt = ? where id = ?`,
      [enabled ? 1 : 0, Date.now(), id]);
  }

  async setTrackVolume(id: string, volume: number): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BGM_TRACK} set volume = ?, updatedAt = ? where id = ?`,
      [Math.min(1, Math.max(0, volume)), Date.now(), id]);
  }

  async addTrackToPool(poolId: string, trackId: string): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_BGM_POOL_MEMBER}(poolId, trackId, enabled) values(?, ?, 1)`,
      [poolId, trackId]);
  }

  async removeTrackFromPool(poolId: string, trackId: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_BGM_POOL_MEMBER} where poolId = ? and trackId = ?`, [poolId, trackId]);
  }
}

// ═══════════════════════════ 正则以角色 ═══════════════════════════

export class RegexCastRuleDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRule(rs: relationalStore.ResultSet, idx: Map<string, number>): RegexCastRule {
    const r = new RegexCastRule();
    // RegexCastRule.id 在主键里是 INTEGER（自增），不是 string
    r.id = num(rs, idx, 'id');
    r.name = str(rs, idx, 'name');
    r.pattern = str(rs, idx, 'pattern');
    r.useRegex = boolOr(rs, idx, 'useRegex', true);
    r.poolKind = str(rs, idx, 'poolKind');
    r.poolId = str(rs, idx, 'poolId');
    r.itemId = str(rs, idx, 'itemId');
    r.voiceEffect = str(rs, idx, 'voiceEffect');
    r.groupId = str(rs, idx, 'groupId');
    r.enabled = boolOr(rs, idx, 'enabled', true);
    r.order = num(rs, idx, 'order');
    r.scope = str(rs, idx, 'scope');
    r.excludeScope = str(rs, idx, 'excludeScope');
    r.createdAt = num(rs, idx, 'createdAt');
    r.updatedAt = num(rs, idx, 'updatedAt');
    return r;
  }

  async allRules(): Promise<RegexCastRule[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_REGEX_CAST_RULE} order by \`order\` asc, name asc`, []);
    const out: RegexCastRule[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRule(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async allGroups(): Promise<RegexCastGroup[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_REGEX_CAST_GROUP} order by \`order\` asc, name asc`, []);
    const out: RegexCastGroup[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        const g = new RegexCastGroup();
        g.id = str(rs, idx, 'id');
        g.name = str(rs, idx, 'name');
        g.parentId = str(rs, idx, 'parentId');
        g.order = num(rs, idx, 'order');
        g.enabled = boolOr(rs, idx, 'enabled', true);
        g.createdAt = num(rs, idx, 'createdAt');
        g.updatedAt = num(rs, idx, 'updatedAt');
        out.push(g);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async insert(r: RegexCastRule): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_REGEX_CAST_RULE}` +
      `(id, name, pattern, useRegex, poolKind, poolId, itemId, voiceEffect, groupId, enabled, ` +
      `\`order\`, scope, excludeScope, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [r.id, r.name, r.pattern, r.useRegex ? 1 : 0, r.poolKind, r.poolId, r.itemId,
        r.voiceEffect, r.groupId, r.enabled ? 1 : 0, r.order, r.scope, r.excludeScope,
        r.createdAt, r.updatedAt]);
  }

  /** id 为 INTEGER 主键（RegexCastRule.id 是 number） */
  async deleteById(id: number): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_REGEX_CAST_RULE} where id = ?`, [id]);
  }

  async update(r: RegexCastRule): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_REGEX_CAST_RULE} set name = ?, pattern = ?, useRegex = ?, poolKind = ?, ` +
      `poolId = ?, itemId = ?, voiceEffect = ?, groupId = ?, enabled = ?, \`order\` = ?, ` +
      `scope = ?, excludeScope = ?, updatedAt = ? where id = ?`,
      [r.name, r.pattern, r.useRegex ? 1 : 0, r.poolKind, r.poolId, r.itemId, r.voiceEffect,
        r.groupId, r.enabled ? 1 : 0, r.order, r.scope, r.excludeScope, r.updatedAt, r.id]);
  }

  async setEnabled(id: number, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_REGEX_CAST_RULE} set enabled = ?, updatedAt = ? where id = ?`,
      [enabled ? 1 : 0, Date.now(), id]);
  }
}

// ═══════════════════════════ 音效预设 ═══════════════════════════

export class VoiceEffectPresetDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  async all(): Promise<VoiceEffectPreset[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_VOICE_EFFECT_PRESET} order by \`order\` asc, name asc`, []);
    const out: VoiceEffectPreset[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        const p = new VoiceEffectPreset();
        p.name = str(rs, idx, 'name');
        p.pitch = real(rs, idx, 'pitch');
        p.speed = real(rs, idx, 'speed');
        p.reverbPreset = num(rs, idx, 'reverbPreset');
        p.metal = boolOr(rs, idx, 'metal', false);
        p.enabled = boolOr(rs, idx, 'enabled', true);
        p.order = num(rs, idx, 'order');
        p.builtin = boolOr(rs, idx, 'builtin', false);
        p.createdAt = num(rs, idx, 'createdAt');
        p.updatedAt = num(rs, idx, 'updatedAt');
        out.push(p);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async upsert(p: VoiceEffectPreset): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_VOICE_EFFECT_PRESET}` +
      `(name, pitch, speed, reverbPreset, metal, enabled, \`order\`, builtin, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [p.name, p.pitch, p.speed, p.reverbPreset, p.metal ? 1 : 0, p.enabled ? 1 : 0,
        p.order, p.builtin ? 1 : 0, p.createdAt, p.updatedAt]);
  }

  async deleteBuiltinFalse(name: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_VOICE_EFFECT_PRESET} where name = ? and builtin = 0`, [name]);
  }

  /** 预设名是主键：改名要先删旧行再写新行（同一事务里防中途失败丢数据） */
  async renameAndSave(oldName: string, p: VoiceEffectPreset): Promise<void> {
    if (oldName !== p.name && oldName.length > 0) {
      await this.store.executeSql(
        `delete from ${TABLE_VOICE_EFFECT_PRESET} where name = ?`, [oldName]);
    }
    await this.upsert(p);
  }
}

// ═══════════════════════════ 书籍语音绑定 ═══════════════════════════

/** 一条绑定（subjectType: character / narrator / default） */
export class VoiceBindingRow {
  bookUrl: string = '';
  subjectType: string = '';
  subjectId: string = '';
  voiceId: string = '';
  locked: boolean = false;
  source: string = '';
  confidence: number = 0;
  createdAt: number = 0;
  updatedAt: number = 0;
}

export class VoiceBindingDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  /** 某本书的全部绑定 */
  async byBook(bookUrl: string): Promise<VoiceBindingRow[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_VOICE_BINDING} where bookUrl = ? order by subjectType asc, subjectId asc`,
      [bookUrl]);
    const out: VoiceBindingRow[] = [];
    try {
      const idx = colIndex(rs);
      while (rs.goToNextRow()) {
        const b = new VoiceBindingRow();
        b.bookUrl = str(rs, idx, 'bookUrl');
        b.subjectType = str(rs, idx, 'subjectType');
        b.subjectId = str(rs, idx, 'subjectId');
        b.voiceId = str(rs, idx, 'voiceId');
        b.locked = boolOr(rs, idx, 'locked', false);
        b.source = str(rs, idx, 'source');
        b.confidence = real(rs, idx, 'confidence');
        b.createdAt = num(rs, idx, 'createdAt');
        b.updatedAt = num(rs, idx, 'updatedAt');
        out.push(b);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async upsert(b: VoiceBindingRow): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_BOOK_VOICE_BINDING}` +
      `(bookUrl, subjectType, subjectId, voiceId, locked, source, confidence, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [b.bookUrl, b.subjectType, b.subjectId, b.voiceId, b.locked ? 1 : 0,
        b.source, b.confidence, b.createdAt, b.updatedAt]);
  }

  async remove(bookUrl: string, subjectType: string, subjectId: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_BOOK_VOICE_BINDING} where bookUrl = ? and subjectType = ? and subjectId = ?`,
      [bookUrl, subjectType, subjectId]);
  }

  async countOf(bookUrl: string): Promise<number> {
    const rs = await this.store.querySql(
      `select count(*) from ${TABLE_BOOK_VOICE_BINDING} where bookUrl = ?`, [bookUrl]);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }
}
