/**
 * TTS DAO：云 TTS 引擎（cloud_tts_engines）+ 朗读音色（read_aloud_voices）。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3）：
 *   data/dao/CloudTtsEngineDao.kt  → CloudTtsEngineDao（表 cloud_tts_engines）
 *   data/dao/ReadAloudVoiceDao.kt  → ReadAloudVoiceDao（表 read_aloud_voices）
 *
 * 路由对应：MainRouteCloudTtsEngines / MainRouteTtsCache。
 *   · CloudTtsEngines 页会用本文件的 CloudTtsEngineDao + ReadAloudVoiceDao
 *   · TtsCache 页不碰 DB，直接用 readaloud/SpeechCache（音频文件缓存），
 *     因为朗读缓存是文件而非表记录 —— 这点与上游一致。
 *
 * 实体类名注意：read_aloud_voices 表的实体是 core/ReadAloudSpeech.ets 里的
 * `ReadAloudSpeech`（不是「ReadAloudVoice」）。按 TABLE_* 常量查表名，
 * 不按实体类名猜（本项目已因猜表名踩过两次坑）。
 *
 * 凭据处理：apiKey / secretKey 只落库、只回传给引擎构造，界面上打码显示；
 * 任何日志/导出都不写入明文。
 */
import { relationalStore } from '@kit.ArkData';
import { CloudTtsEngineEntity } from '../../core/CloudTtsEngineEntity';
import { ReadAloudSpeech } from '../../core/ReadAloudSpeech';
import { TABLE_CLOUD_TTS_ENGINE, TABLE_READ_ALOUD_VOICE } from '../db/Schema';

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

function boolOr(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string, def: boolean): boolean {
  const i = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? def : rs.getLong(i) !== 0;
}

function b01(v: boolean): number {
  return v ? 1 : 0;
}

// ═══════════════════════ 云 TTS 引擎 ═══════════════════════

export class CloudTtsEngineDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): CloudTtsEngineEntity {
    const e = new CloudTtsEngineEntity();
    e.id = str(rs, idx, 'id');
    e.name = str(rs, idx, 'name');
    e.provider = str(rs, idx, 'provider');
    e.baseUrl = str(rs, idx, 'baseUrl');
    e.apiKey = str(rs, idx, 'apiKey');
    e.secretKey = str(rs, idx, 'secretKey');
    e.region = str(rs, idx, 'region');
    e.appId = str(rs, idx, 'appId');
    e.model = str(rs, idx, 'model');
    e.optionsJson = str(rs, idx, 'optionsJson');
    e.enabled = boolOr(rs, idx, 'enabled', true);
    e.createdAt = num(rs, idx, 'createdAt');
    e.updatedAt = num(rs, idx, 'updatedAt');
    return e;
  }

  async all(): Promise<CloudTtsEngineEntity[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_CLOUD_TTS_ENGINE} order by name asc`, []);
    const out: CloudTtsEngineEntity[] = [];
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

  async enabledOnly(): Promise<CloudTtsEngineEntity[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_CLOUD_TTS_ENGINE} where enabled = 1 order by name asc`, []);
    const out: CloudTtsEngineEntity[] = [];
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

  async upsert(e: CloudTtsEngineEntity): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_CLOUD_TTS_ENGINE}` +
      `(id, name, provider, baseUrl, apiKey, secretKey, region, appId, model, optionsJson, ` +
      `enabled, createdAt, updatedAt) values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [e.id, e.name, e.provider, e.baseUrl, e.apiKey, e.secretKey, e.region, e.appId,
        e.model, e.optionsJson, b01(e.enabled), e.createdAt, e.updatedAt]);
  }

  async setEnabled(id: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_CLOUD_TTS_ENGINE} set enabled = ?, updatedAt = ? where id = ?`,
      [b01(enabled), Date.now(), id]);
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_CLOUD_TTS_ENGINE} where id = ?`, [id]);
    // 引擎删了，挂在它名下的音色也要一并清掉（避免孤儿音色留在选择器里）
    await this.store.executeSql(
      `delete from ${TABLE_READ_ALOUD_VOICE} where engineId = ?`, [id]);
  }
}

// ═══════════════════════ 朗读音色 ═══════════════════════

export class ReadAloudVoiceDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): ReadAloudSpeech {
    const v = new ReadAloudSpeech();
    v.id = str(rs, idx, 'id');
    v.engineType = str(rs, idx, 'engineType');
    v.engineId = str(rs, idx, 'engineId');
    v.speakerId = str(rs, idx, 'speakerId');
    v.displayName = str(rs, idx, 'displayName');
    v.traitsJson = str(rs, idx, 'traitsJson');
    v.emotionCatalogJson = str(rs, idx, 'emotionCatalogJson');
    v.managedBy = str(rs, idx, 'managedBy');
    v.enabled = boolOr(rs, idx, 'enabled', true);
    v.available = boolOr(rs, idx, 'available', true);
    v.excluded = boolOr(rs, idx, 'excluded', false);
    v.revision = num(rs, idx, 'revision');
    v.createdAt = num(rs, idx, 'createdAt');
    v.updatedAt = num(rs, idx, 'updatedAt');
    return v;
  }

  /** 全部音色（可按引擎过滤，engineId 传空串表示不过滤） */
  async list(engineId: string): Promise<ReadAloudSpeech[]> {
    const useEngine: boolean = engineId.length > 0;
    const rs = useEngine
      ? await this.store.querySql(
        `select * from ${TABLE_READ_ALOUD_VOICE} where engineId = ? order by displayName asc`,
        [engineId])
      : await this.store.querySql(
        `select * from ${TABLE_READ_ALOUD_VOICE} order by engineId asc, displayName asc`, []);
    const out: ReadAloudSpeech[] = [];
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

  /** 可选音色（启用 + 可用 + 未排除）—— 供「书籍语音绑定」的选择器用 */
  async selectable(engineId: string): Promise<ReadAloudSpeech[]> {
    const base: string = `select * from ${TABLE_READ_ALOUD_VOICE} ` +
      `where enabled = 1 and available = 1 and excluded = 0`;
    const useEngine: boolean = engineId.length > 0;
    const rs = useEngine
      ? await this.store.querySql(`${base} and engineId = ? order by displayName asc`, [engineId])
      : await this.store.querySql(`${base} order by engineId asc, displayName asc`, []);
    const out: ReadAloudSpeech[] = [];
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

  async upsert(v: ReadAloudSpeech): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_READ_ALOUD_VOICE}` +
      `(id, engineType, engineId, speakerId, displayName, traitsJson, emotionCatalogJson, ` +
      `managedBy, enabled, available, excluded, revision, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [v.id, v.engineType, v.engineId, v.speakerId, v.displayName, v.traitsJson,
        v.emotionCatalogJson, v.managedBy, b01(v.enabled), b01(v.available), b01(v.excluded),
        v.revision, v.createdAt, v.updatedAt]);
  }

  async setEnabled(id: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_READ_ALOUD_VOICE} set enabled = ?, updatedAt = ? where id = ?`,
      [b01(enabled), Date.now(), id]);
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_READ_ALOUD_VOICE} where id = ?`, [id]);
  }
}
