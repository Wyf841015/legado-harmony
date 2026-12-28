/**
 * AI 对话 DAO：会话 / 消息 / 服务商配置读取。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   · data/dao/AiChatConversationDao.kt / AiChatMessageDao.kt → ChatConversationDao / ChatMessageDao
 *   · data/dao/AiProviderProfileDao.kt                        → ProviderProfileDao
 *   对应路由 MainRouteAiChat（我的 → 其它 → AI 对话）
 *
 * 表名注意：本工程 AI 相关表用**下划线**风格（ai_chat_conversations / ai_chat_messages /
 * ai_provider_profiles），而书源/订阅类表用驼峰（book_sources / rssSources）。
 * 不要按实体类名猜表名 —— 一律用 data/db/Schema.ets 里的 TABLE_* 常量。
 *
 * 设计取舍与其它 DAO 相同：只发 SQL，不持有事务；store 由构造参数注入。
 */
import { relationalStore } from '@kit.ArkData';
import { AiChatConversation } from '../../core/AiChatConversation';
import { AiChatMessage } from '../../core/AiChatMessage';
import {
  AiProviderConfig, AiAuthType, AI_SERVICE_TYPE_IMAGE, AI_SERVICE_TYPE_TEXT
} from '../../ai/AiProvider';
import { AiModelProfile } from '../../core/AiModelProfile';
import { TABLE_AI_CHAT_CONVERSATION, TABLE_AI_CHAT_MESSAGE } from '../db/Schema';

/** ai_provider_profiles 表名（Schema 里有常量，这里备用一份避免漏 import 时崩） */
const TABLE_PROVIDER: string = 'ai_provider_profiles';
const TABLE_MODEL: string = 'ai_model_profiles';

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

function readBoolOr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string, def: boolean): boolean {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return def;
  }
  return rs.getLong(i) !== 0;
}

function boolValue(v: boolean): number {
  return v ? 1 : 0;
}

/** headersJson / customHeadersJson → Map；脏 JSON 不炸，按空处理（与 core/AiProviderProfile 同策略） */
function headerMap(json: string): Map<string, string> {
  const out = new Map<string, string>();
  if (json.trim().length === 0) {
    return out;
  }
  try {
    const obj = JSON.parse(json) as Record<string, ESObject>;
    if (obj !== null && obj !== undefined) {
      Object.keys(obj).forEach((key: string): void => {
        const value: ESObject = obj[key];
        if (typeof value === 'string') {
          out.set(key, value as string);
        } else if (typeof value === 'number' || typeof value === 'boolean') {
          out.set(key, String(value));
        }
      });
    }
  } catch (e) {
    // 宽松：脏头配置不阻断读取
  }
  return out;
}

function headerJson(map: Map<string, string>): string {
  if (map.size === 0) {
    return '';
  }
  const parts: string[] = [];
  map.forEach((value: string, key: string): void => {
    parts.push(JSON.stringify(key) + ':' + JSON.stringify(value));
  });
  return '{' + parts.join(',') + '}';
}

/** 协议列 → 服务类型（图像协议只做标记，调用侧会明确拒绝） */
function serviceTypeOf(protocol: string): string {
  return protocol.indexOf('image') >= 0 ? AI_SERVICE_TYPE_IMAGE : AI_SERVICE_TYPE_TEXT;
}

// ═══════════════════════════ 会话 ═══════════════════════════

export class ChatConversationDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private async selectList(sql: string, args: Array<relationalStore.ValueType>): Promise<AiChatConversation[]> {
    const rs = await this.store.querySql(sql, args);
    const out: AiChatConversation[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        const c = new AiChatConversation();
        c.id = readStr(rs, idx, 'id');
        c.title = readStr(rs, idx, 'title');
        c.reasoningLevel = readStr(rs, idx, 'reasoningLevel');
        c.modelProfileId = readStr(rs, idx, 'modelProfileId');
        c.createdAt = readNum(rs, idx, 'createdAt');
        c.updatedAt = readNum(rs, idx, 'updatedAt');
        out.push(c);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 全部会话，最近更新的在前 */
  async all(): Promise<AiChatConversation[]> {
    return await this.selectList(
      `select * from ${TABLE_AI_CHAT_CONVERSATION} order by updatedAt desc`, []);
  }

  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(*) from ${TABLE_AI_CHAT_CONVERSATION}`, []);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async insert(c: AiChatConversation): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_AI_CHAT_CONVERSATION}` +
      `(id, title, reasoningLevel, modelProfileId, createdAt, updatedAt) values(?, ?, ?, ?, ?, ?)`,
      [c.id, c.title, c.reasoningLevel, c.modelProfileId, c.createdAt, c.updatedAt]);
  }

  async updateTitle(id: string, title: string, updatedAt: number): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_AI_CHAT_CONVERSATION} set title = ?, updatedAt = ? where id = ?`,
      [title, updatedAt, id]);
  }

  async touch(id: string, updatedAt: number): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_AI_CHAT_CONVERSATION} set updatedAt = ? where id = ?`, [updatedAt, id]);
  }

  /** 删除会话，同时清掉它的消息 */
  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_AI_CHAT_MESSAGE} where conversationId = ?`, [id]);
    await this.store.executeSql(`delete from ${TABLE_AI_CHAT_CONVERSATION} where id = ?`, [id]);
  }

  async clearAll(): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_AI_CHAT_MESSAGE}`, []);
    await this.store.executeSql(`delete from ${TABLE_AI_CHAT_CONVERSATION}`, []);
  }
}

// ═══════════════════════════ 消息 ═══════════════════════════

export class ChatMessageDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): AiChatMessage {
    const m = new AiChatMessage();
    m.id = readStr(rs, idx, 'id');
    m.conversationId = readStr(rs, idx, 'conversationId');
    m.role = readStr(rs, idx, 'role');
    m.partsJson = readStr(rs, idx, 'partsJson');
    m.createdAt = readNum(rs, idx, 'createdAt');
    m.branchIndex = readNum(rs, idx, 'branchIndex');
    m.isSelected = readBoolOr(rs, idx, 'isSelected', true);
    m.parentMessageId = readStr(rs, idx, 'parentMessageId');
    m.thinkingDuration = readNum(rs, idx, 'thinkingDuration');
    return m;
  }

  /** 某会话的全部消息，按创建时间升序（对话顺序） */
  async byConversation(conversationId: string): Promise<AiChatMessage[]> {
    return await this.queryMessages(conversationId, false);
  }

  /** 只取当前选中的分支（上游 observeSelectedMessages 的等价） */
  async byConversationSelected(conversationId: string): Promise<AiChatMessage[]> {
    return await this.queryMessages(conversationId, true);
  }

  private async queryMessages(conversationId: string, selectedOnly: boolean): Promise<AiChatMessage[]> {
    const sql: string = selectedOnly
      ? `select * from ${TABLE_AI_CHAT_MESSAGE} where conversationId = ? and isSelected = 1 order by createdAt asc`
      : `select * from ${TABLE_AI_CHAT_MESSAGE} where conversationId = ? order by createdAt asc`;
    const rs = await this.store.querySql(sql, [conversationId]);
    const out: AiChatMessage[] = [];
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

  async insert(m: AiChatMessage): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_AI_CHAT_MESSAGE}` +
      `(id, conversationId, role, partsJson, createdAt, branchIndex, isSelected, parentMessageId, thinkingDuration) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [m.id, m.conversationId, m.role, m.partsJson, m.createdAt,
        m.branchIndex, boolValue(m.isSelected), m.parentMessageId, m.thinkingDuration]);
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_AI_CHAT_MESSAGE} where id = ?`, [id]);
  }

  /** 重新生成时把同一父消息下的旧分支取消选中（新分支落库前调用） */
  async unselectBranches(parentMessageId: string): Promise<void> {
    if (parentMessageId.length === 0) {
      return;
    }
    await this.store.executeSql(
      `update ${TABLE_AI_CHAT_MESSAGE} set isSelected = 0 where parentMessageId = ?`,
      [parentMessageId]);
  }

  async setSelected(id: string, selected: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_AI_CHAT_MESSAGE} set isSelected = ? where id = ?`,
      [boolValue(selected), id]);
  }
}

// ═══════════════════════════ 服务商配置 ═══════════════════════════

export class ProviderProfileDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  /**
   * 读第一个启用的服务商配置 → AiProviderConfig。
   * 没有配置返回 null（调用方据此提示用户去配置，不要静默失败）。
   */
  async firstEnabled(): Promise<AiProviderConfig | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_PROVIDER} where enabled = 1 order by createdAt asc limit 1`, []);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.readConfig(rs, buildColumnIndex(rs));
    } finally {
      rs.close();
    }
  }

  /** 全部服务商配置（列表展示用），按创建时间升序 */
  async all(): Promise<AiProviderConfig[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_PROVIDER} order by createdAt asc`, []);
    const out: AiProviderConfig[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.readConfig(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 行 → AiProviderConfig（firstEnabled 与 all 共用，避免两份映射） */
  private readConfig(rs: relationalStore.ResultSet, idx: Map<string, number>): AiProviderConfig {
    const cfg = new AiProviderConfig();
    cfg.id = readStr(rs, idx, 'id');
    cfg.enabled = readBoolOr(rs, idx, 'enabled', true);
    cfg.name = readStr(rs, idx, 'name');
    cfg.baseUrl = readStr(rs, idx, 'baseUrl');
    cfg.apiKey = readStr(rs, idx, 'apiKey');
    const protocol: string = readStr(rs, idx, 'protocol');
    if (protocol.length > 0) {
      cfg.protocol = protocol;
    }
    const chatPath: string = readStr(rs, idx, 'chatPath');
    if (chatPath.length > 0) {
      cfg.chatPath = chatPath;
    }
    const authType: string = readStr(rs, idx, 'authType');
    if (authType === 'none') {
      cfg.authType = AiAuthType.NONE;
    } else if (authType === 'header') {
      cfg.authType = AiAuthType.HEADER;
    } else {
      cfg.authType = AiAuthType.BEARER;
    }
    cfg.modelsUrl = readStr(rs, idx, 'modelsUrl');
    cfg.modelsPath = readStr(rs, idx, 'modelsPath').length > 0
      ? readStr(rs, idx, 'modelsPath') : cfg.modelsPath;
    cfg.serviceType = serviceTypeOf(cfg.protocol);
    const merged = headerMap(readStr(rs, idx, 'headersJson'));
    headerMap(readStr(rs, idx, 'customHeadersJson')).forEach((value: string, key: string): void => {
      merged.set(key, value);
    });
    merged.forEach((value: string, key: string): void => {
      cfg.extraHeaders.set(key, value);
    });
    return cfg;
  }

  async byId(id: string): Promise<AiProviderConfig | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_PROVIDER} where enabled = 1 and id = ?`, [id]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.readConfig(rs, buildColumnIndex(rs));
    } finally {
      rs.close();
    }
  }

  /**
   * 调用侧统一入口：按默认模型名找到模型档案（modelId / displayName 都认），
   * 用它的 providerId 选服务商，并把模型的 temperature/topP/maxTokens/推理档位盖进配置。
   * 找不到档案时退回第一个启用的服务商（旧行为），不让升级后出现「AI 对话突然不能用」。
   */
  async resolveForModel(modelName: string): Promise<AiProviderConfig | null> {
    let model: AiModelProfile | null = null;
    if (modelName.trim().length > 0) {
      const rs = await this.store.querySql(
        `select * from ${TABLE_MODEL} where enabled = 1 and (modelId = ? or displayName = ?) ` +
        `order by sortNumber asc limit 1`, [modelName.trim(), modelName.trim()]);
      try {
        if (rs.goToFirstRow()) {
          model = new AiModelProfile();
          const idx = buildColumnIndex(rs);
          model.id = readStr(rs, idx, 'id');
          model.providerId = readStr(rs, idx, 'providerId');
          model.displayName = readStr(rs, idx, 'displayName');
          model.modelId = readStr(rs, idx, 'modelId');
          model.contextWindow = readNum(rs, idx, 'contextWindow');
          model.maxOutputTokens = readNum(rs, idx, 'maxOutputTokens');
          model.capabilities = readStr(rs, idx, 'capabilities');
          model.defaultParamsJson = readStr(rs, idx, 'defaultParamsJson');
          model.enabled = readBoolOr(rs, idx, 'enabled', true);
          model.sortNumber = readNum(rs, idx, 'sortNumber');
        }
      } finally {
        rs.close();
      }
    }
    let cfg: AiProviderConfig | null = model !== null && model.providerId.length > 0
      ? await this.byId(model.providerId) : null;
    if (cfg === null) {
      cfg = await this.firstEnabled();
    }
    if (cfg !== null && model !== null) {
      model.applyTo(cfg);
    }
    return cfg;
  }

  /** 新增或覆盖一条服务商配置（id 为主键） */
  async insert(cfg: AiProviderConfig, enabled: boolean, nowMs: number): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_PROVIDER}` +
      `(id, name, protocol, baseUrl, modelsUrl, apiKey, authType, secretRef, headersJson, ` +
      `chatPath, responsesPath, messagesPath, modelsPath, customHeadersJson, enabled, createdAt, updatedAt) ` +
      `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [cfg.id, cfg.name, cfg.protocol, cfg.baseUrl, cfg.modelsUrl, cfg.apiKey, cfg.authType, '',
        headerJson(cfg.extraHeaders), cfg.chatPath, '', '', cfg.modelsPath, '',
        enabled ? 1 : 0, nowMs, nowMs]);
  }

  async update(cfg: AiProviderConfig, enabled: boolean, nowMs: number): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_PROVIDER} set name = ?, protocol = ?, baseUrl = ?, modelsUrl = ?, apiKey = ?, ` +
      `authType = ?, headersJson = ?, customHeadersJson = ?, chatPath = ?, modelsPath = ?, ` +
      `enabled = ?, updatedAt = ? where id = ?`,
      [cfg.name, cfg.protocol, cfg.baseUrl, cfg.modelsUrl, cfg.apiKey, cfg.authType,
        headerJson(cfg.extraHeaders), '', cfg.chatPath, cfg.modelsPath,
        enabled ? 1 : 0, nowMs, cfg.id]);
  }

  async setEnabled(id: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_PROVIDER} set enabled = ? where id = ?`, [enabled ? 1 : 0, id]);
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_PROVIDER} where id = ?`, [id]);
  }

  /** 服务商条数（用于判断是否需要提示去配置） */
  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(*) from ${TABLE_PROVIDER}`, []);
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
