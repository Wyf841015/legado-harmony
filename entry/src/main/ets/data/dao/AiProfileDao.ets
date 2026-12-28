/**
 * AI 配置三表 DAO：模型档案 / 提示词预设 / 任务预设。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3 的 AI 增强部分）：
 *   data/dao/AiModelProfileDao.kt   → ModelProfileDao（ai_model_profiles）
 *   data/dao/AiPromptPresetDao.kt   → PromptPresetDao（ai_prompt_presets）
 *   data/dao/AiTaskPresetDao.kt     → TaskPresetDao（ai_task_presets）
 *
 * 对应路由：MainRouteSettingsAiModelEdit / SettingsAiPrompt / SettingsAiSummary，
 * 与已实现的 AiSettingsPage（服务商）同属 AI 设置域，共用 ai_provider_profiles 的外键概念。
 *
 * 表名一律用 Schema 的 TABLE_* 常量。布尔列在 SQLite 里是 0/1，DAO 负责转换。
 * 三张表的主键都是 TEXT id（与 ai_provider_profiles 一致），不是自增整数。
 */
import { relationalStore } from '@kit.ArkData';
import { AiModelProfile } from '../../core/AiModelProfile';
import { AiAvailableModel } from '../../ai/AiProvider';
import { AiPromptPreset } from '../../core/AiPromptPreset';
import { AiTaskPreset } from '../../core/AiTaskPreset';
import {
  TABLE_AI_MODEL_PROFILE, TABLE_AI_PROMPT_PRESET, TABLE_AI_TASK_PRESET
} from '../db/Schema';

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

// ═══════════════════════════ 模型档案 ═══════════════════════════

export class ModelProfileDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): AiModelProfile {
    const m = new AiModelProfile();
    m.id = str(rs, idx, 'id');
    m.providerId = str(rs, idx, 'providerId');
    m.displayName = str(rs, idx, 'displayName');
    m.modelId = str(rs, idx, 'modelId');
    m.contextWindow = num(rs, idx, 'contextWindow');
    m.maxOutputTokens = num(rs, idx, 'maxOutputTokens');
    m.capabilities = str(rs, idx, 'capabilities');
    m.defaultParamsJson = str(rs, idx, 'defaultParamsJson');
    m.enabled = boolOr(rs, idx, 'enabled', true);
    m.sortNumber = num(rs, idx, 'sortNumber');
    m.createdAt = num(rs, idx, 'createdAt');
    m.updatedAt = num(rs, idx, 'updatedAt');
    return m;
  }

  async all(): Promise<AiModelProfile[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_AI_MODEL_PROFILE} order by sortNumber asc, displayName asc`, []);
    const out: AiModelProfile[] = [];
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

  /** 某服务商下的模型 */
  async byProvider(providerId: string): Promise<AiModelProfile[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_AI_MODEL_PROFILE} where providerId = ? ` +
      `order by sortNumber asc, displayName asc`, [providerId]);
    const out: AiModelProfile[] = [];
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

  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(*) from ${TABLE_AI_MODEL_PROFILE}`, []);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async upsert(m: AiModelProfile): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_AI_MODEL_PROFILE}` +
      `(id, providerId, displayName, modelId, contextWindow, maxOutputTokens, capabilities, ` +
      `defaultParamsJson, enabled, sortNumber, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [m.id, m.providerId, m.displayName, m.modelId, m.contextWindow, m.maxOutputTokens,
        m.capabilities, m.defaultParamsJson, b01(m.enabled), m.sortNumber, m.createdAt, m.updatedAt]);
  }

  async setEnabled(id: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_AI_MODEL_PROFILE} set enabled = ?, updatedAt = ? where id = ?`,
      [b01(enabled), Date.now(), id]);
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_AI_MODEL_PROFILE} where id = ?`, [id]);
  }

  /**
   * 把 /models 拉到的模型导入为档案（上游 importProviderModels 的等价实现）。
   * 只 upsert 不删除：手工添加的模型不会被同步误删。
   * 能力位按模型名做保守推断（与上游 AiModelRegistry.inferCapabilities 同类思路），
   * 用户可在编辑页改。
   */
  async importModels(providerId: string, models: AiAvailableModel[]): Promise<number> {
    const now: number = Date.now();
    const all: AiModelProfile[] = await this.all();
    let order: number = all.length;
    for (let i = 0; i < models.length; i++) {
      const fetched: AiAvailableModel = models[i];
      if (fetched.id.trim().length === 0) {
        continue;
      }
      const m = new AiModelProfile();
      m.id = `mp_${providerId}_${fetched.id}`.replace(/[^A-Za-z0-9_\-]/g, '_');
      m.providerId = providerId;
      m.displayName = fetched.name.length > 0 ? fetched.name : fetched.id;
      m.modelId = fetched.id;
      m.contextWindow = fetched.contextWindow;
      m.maxOutputTokens = fetched.maxOutputTokens;
      const lower: string = fetched.id.toLowerCase();
      const caps: string[] = ['chat'];
      if (lower.indexOf('vision') >= 0 || lower.indexOf('gpt-4o') >= 0 ||
        lower.indexOf('gemini') >= 0 || lower.indexOf('claude') >= 0) {
        caps.push('vision');
      }
      if (lower.indexOf('r1') >= 0 || lower.indexOf('reasoning') >= 0 ||
        lower.indexOf('o1') >= 0 || lower.indexOf('o3') >= 0) {
        caps.push('reasoning');
      }
      m.setCapabilities(caps);
      m.enabled = true;
      m.sortNumber = order++;
      m.createdAt = now;
      m.updatedAt = now;
      await this.upsert(m);
    }
    return models.length;
  }
}

// ═══════════════════════════ 提示词预设 ═══════════════════════════

export class PromptPresetDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): AiPromptPreset {
    const p = new AiPromptPreset();
    p.id = str(rs, idx, 'id');
    p.taskType = str(rs, idx, 'taskType');
    p.name = str(rs, idx, 'name');
    p.instruction = str(rs, idx, 'instruction');
    p.enabled = boolOr(rs, idx, 'enabled', true);
    p.builtIn = boolOr(rs, idx, 'builtIn', false);
    p.sortNumber = num(rs, idx, 'sortNumber');
    p.createdAt = num(rs, idx, 'createdAt');
    p.updatedAt = num(rs, idx, 'updatedAt');
    return p;
  }

  async all(): Promise<AiPromptPreset[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_AI_PROMPT_PRESET} order by sortNumber asc, name asc`, []);
    const out: AiPromptPreset[] = [];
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

  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(*) from ${TABLE_AI_PROMPT_PRESET}`, []);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async upsert(p: AiPromptPreset): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_AI_PROMPT_PRESET}` +
      `(id, taskType, name, instruction, enabled, builtIn, sortNumber, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [p.id, p.taskType, p.name, p.instruction, b01(p.enabled), b01(p.builtIn),
        p.sortNumber, p.createdAt, p.updatedAt]);
  }

  async setEnabled(id: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_AI_PROMPT_PRESET} set enabled = ?, updatedAt = ? where id = ?`,
      [b01(enabled), Date.now(), id]);
  }

  /** 只允许删非内置预设 */
  async deleteCustom(id: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_AI_PROMPT_PRESET} where id = ? and builtIn = 0`, [id]);
  }
}

// ═══════════════════════════ 任务预设（摘要等） ═══════════════════════════

export class TaskPresetDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): AiTaskPreset {
    const t = new AiTaskPreset();
    t.id = str(rs, idx, 'id');
    t.taskType = str(rs, idx, 'taskType');
    t.name = str(rs, idx, 'name');
    t.modelProfileId = str(rs, idx, 'modelProfileId');
    t.promptTemplate = str(rs, idx, 'promptTemplate');
    t.paramsJson = str(rs, idx, 'paramsJson');
    t.chunkPolicyJson = str(rs, idx, 'chunkPolicyJson');
    t.enabled = boolOr(rs, idx, 'enabled', true);
    t.isDefault = boolOr(rs, idx, 'isDefault', false);
    t.sortNumber = num(rs, idx, 'sortNumber');
    t.createdAt = num(rs, idx, 'createdAt');
    t.updatedAt = num(rs, idx, 'updatedAt');
    return t;
  }

  async all(): Promise<AiTaskPreset[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_AI_TASK_PRESET} order by sortNumber asc, name asc`, []);
    const out: AiTaskPreset[] = [];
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

  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(*) from ${TABLE_AI_TASK_PRESET}`, []);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async upsert(t: AiTaskPreset): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_AI_TASK_PRESET}` +
      `(id, taskType, name, modelProfileId, promptTemplate, paramsJson, chunkPolicyJson, ` +
      `enabled, isDefault, sortNumber, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [t.id, t.taskType, t.name, t.modelProfileId, t.promptTemplate, t.paramsJson,
        t.chunkPolicyJson, b01(t.enabled), b01(t.isDefault), t.sortNumber,
        t.createdAt, t.updatedAt]);
  }

  async setEnabled(id: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_AI_TASK_PRESET} set enabled = ?, updatedAt = ? where id = ?`,
      [b01(enabled), Date.now(), id]);
  }

  /** 同一 taskType 只能有一条默认；把除 keepId 外的默认清掉 */
  async clearDefaultExcept(taskType: string, keepId: string): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_AI_TASK_PRESET} set isDefault = 0, updatedAt = ? ` +
      `where taskType = ? and id <> ? and isDefault = 1`,
      [Date.now(), taskType, keepId]);
  }

  async setDefault(id: string, taskType: string, isDefault: boolean): Promise<void> {
    if (isDefault) {
      await this.clearDefaultExcept(taskType, id);
    }
    await this.store.executeSql(
      `update ${TABLE_AI_TASK_PRESET} set isDefault = ?, updatedAt = ? where id = ?`,
      [b01(isDefault), Date.now(), id]);
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_AI_TASK_PRESET} where id = ?`, [id]);
  }
}
