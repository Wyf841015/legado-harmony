/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/AiProviderProfile.kt（961 B）
 * 差异：
 *   · Room @Entity(tableName = "ai_provider_profiles") → relationalStore 表 ai_provider_profiles，
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_AI_PROVIDER_PROFILE：**16 个列逐列对应**，
 *     驼峰字段 ↔ 下划线列由 relationalStore 的值映射层负责（列名就是字段名本身，无别名）。
 *   · Kotlin 可空字段（modelsUrl / secretRef / headersJson / chatPath / responsesPath /
 *     messagesPath / modelsPath / customHeadersJson）→ string，**'' 等价于上游 null**
 *     （本项目统一约定，见 core/Book.ets 的 seriesId 等）。
 *   · companion object 的 AUTH_TYPE_* → 顶层导出常量 AI_AUTH_TYPE_*（ArkTS 无 companion）。
 *   · apiKey 明文入库（上游同样是明文列，secretRef 只是「去密钥库取」的占位位）：
 *     本实体只提供 maskedApiKey() / safeDescribe()，任何日志/异常一律走这两个，
 *     maskSecret 与脱敏规则复用 ai/AiProvider（同一份实现，不各写一套）。
 *   · Kotlin Parcelable → aiProviderProfileToJson() / aiProviderProfileFromJson()，
 *     跨页/AppStorage 传 JSON 字符串，不传对象引用（同 core/BookProgress.ets 的做法）。
 *   · **不 import 任何其它 core 实体**（防循环依赖）。只 import ai/ 层：
 *     core → ai 是单向依赖（ai/ 不 import core/），不成环。
 *
 * 与 ai/ 层的对应关系（toProviderConfig 逐字段映射，字段名保持一致）：
 *   id                    → AiProviderConfig.id
 *   name                  → AiProviderConfig.name
 *   protocol              → AiProviderConfig.protocol（缺省补 AI_PROTOCOL_OPENAI_CHAT）
 *   baseUrl               → AiProviderConfig.baseUrl
 *   chatPath              → AiProviderConfig.chatPath（缺省补 DEFAULT_CHAT_PATH）
 *   modelsPath            → AiProviderConfig.modelsPath（缺省补 DEFAULT_MODELS_PATH）
 *   apiKey                → AiProviderConfig.apiKey
 *   authType              → AiProviderConfig.authType（字符串 → AiAuthType 枚举）
 *   headersJson ∪ customHeadersJson → AiProviderConfig.extraHeaders（Map<string,string>）
 *   其中的「密钥头」名字   → AiProviderConfig.apiKeyHeaderName
 *   ─ 模型相关（model / temperature / maxTokens / contextWindow）不在本表，
 *     由 AiModelProfile.applyTo(config) 填；所以标准用法是：
 *       const cfg = profile.toProviderConfig();
 *       model.applyTo(cfg);
 *   ─ responsesPath / messagesPath / modelsUrl / secretRef 本层（只落 OpenAI Chat 一套协议）
 *     不使用，保留列以兼容上游数据，读了也不会静默丢（见 unsupportedFields()）。
 */
import {
  AiProviderConfig, AiAuthType, authTypeFrom,
  AI_PROTOCOL_OPENAI_CHAT, DEFAULT_CHAT_PATH, DEFAULT_MODELS_PATH,
  DEFAULT_AI_TIMEOUT_MS, SECRET_REF_PREFIX, maskSecret
} from '../ai/AiProvider';

/** 表名。与 legado Room @Entity(tableName = "ai_provider_profiles") 一致 */
export const AI_PROVIDER_PROFILE_TABLE: string = 'ai_provider_profiles';

/** 认证方式列取值，对齐上游 AiProviderProfile.AUTH_TYPE_* 与 ai/AiAuthType */
export const AI_AUTH_TYPE_NONE: string = 'none';
export const AI_AUTH_TYPE_BEARER: string = 'bearer';
export const AI_AUTH_TYPE_HEADER: string = 'header';

/** HEADER 认证时密钥头的缺省名字（与 AiProviderConfig.apiKeyHeaderName 默认值一致） */
export const DEFAULT_API_KEY_HEADER_NAME: string = 'api-key';

/**
 * headersJson / customHeadersJson 里「这个头的值由 apiKey 列填」的占位值。
 * 命中后该头不进 extraHeaders，而是被提升为 apiKeyHeaderName ——
 * 这样 Azure（api-key: xxx）和 OpenRouter（Authorization 之外的 X-Title 之类）
 * 两种形态用同一套列就能表达，不需要再开一列。
 */
export const API_KEY_HEADER_PLACEHOLDER: string = '{{apiKey}}';

/** 只接受这三种 authType，其余按 bearer 兜底（与 authTypeFrom 的宽松策略一致） */
export function normalizeAuthType(value: string): string {
  const lower: string = value.trim().toLowerCase();
  if (lower === AI_AUTH_TYPE_NONE) {
    return AI_AUTH_TYPE_NONE;
  }
  if (lower === AI_AUTH_TYPE_HEADER) {
    return AI_AUTH_TYPE_HEADER;
  }
  return AI_AUTH_TYPE_BEARER;
}

/** headersJson → 键值表；空串/脏 JSON/非对象 → 空表（对应上游 GSON 的宽松解析） */
export function aiHeaderJsonToMap(json: string): Map<string, string> {
  const map = new Map<string, string>();
  if (json === null || json === undefined || json.trim().length === 0) {
    return map;
  }
  try {
    const obj = JSON.parse(json) as Record<string, ESObject>;
    if (obj === null || obj === undefined) {
      return map;
    }
    const keys: string[] = Object.keys(obj);
    for (let i = 0; i < keys.length; i++) {
      const key: string = keys[i];
      const value: ESObject = obj[key];
      if (typeof value === 'string') {
        map.set(key, value as string);
      } else if (typeof value === 'number') {
        map.set(key, (value as number).toString());
      } else if (typeof value === 'boolean') {
        map.set(key, (value as boolean) ? 'true' : 'false');
      }
    }
  } catch (e) {
    return map;
  }
  return map;
}

/** 键值表 → JSON 对象串；空表返回 ''（等价于上游 null 列） */
export function aiHeaderMapToJson(map: Map<string, string>): string {
  if (map.size === 0) {
    return '';
  }
  let out: string = '{';
  let first: boolean = true;
  map.forEach((value: string, key: string) => {
    if (!first) {
      out += ',';
    }
    first = false;
    out += JSON.stringify(key) + ':' + JSON.stringify(value);
  });
  out += '}';
  return out;
}

/** AI 提供方配置（一条 provider 记录，对应一个 baseUrl + 一套认证） */
export class AiProviderProfile {
  /** **主键**：提供方 id（上游用字符串主键，不是自增 id） */
  id: string = '';

  /** 展示名，同时做错误上下文的 provider 名 */
  name: string = '';

  /** 协议标识，见 AI_PROTOCOL_OPENAI_CHAT */
  protocol: string = AI_PROTOCOL_OPENAI_CHAT;

  /** 根地址，如 https://api.deepseek.com/v1 */
  baseUrl: string = '';

  /** 模型列表的完整地址（列可为空；本层不拉模型列表，保留列位） */
  modelsUrl: string = '';

  /** 密钥明文；只在内存里流转，绝不进日志 */
  apiKey: string = '';

  /** 认证方式列，取值见 AI_AUTH_TYPE_* */
  authType: string = AI_AUTH_TYPE_BEARER;

  /** 密钥引用（secret://xxx）；本层不支持解析，遇到就明确报错，不静默当空串 */
  secretRef: string = '';

  /** 附加入库头（JSON 对象串，'' 表示没有） */
  headersJson: string = '';

  /** 聊天补全路径；'' → 用 DEFAULT_CHAT_PATH */
  chatPath: string = '';

  /** Responses API 路径（本层不实现，保留列位） */
  responsesPath: string = '';

  /** Messages API 路径（本层不实现，保留列位） */
  messagesPath: string = '';

  /** 模型列表路径；'' → 用 DEFAULT_MODELS_PATH */
  modelsPath: string = '';

  /** 用户自定义头（JSON 对象串）；与 headersJson 合并，同名以本列为准 */
  customHeadersJson: string = '';

  /** 是否启用 */
  enabled: boolean = true;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 最后修改时间（毫秒） */
  updatedAt: number = 0;

  // ─────────────────── 派生访问（不含密钥） ───────────────────

  /** 是否有可用密钥 */
  hasApiKey(): boolean {
    return this.apiKey.trim().length > 0;
  }

  /** 打码后的密钥，可安全写日志（长度 ≤8 时整体打码，空串返回空串） */
  maskedApiKey(): string {
    return maskSecret(this.apiKey);
  }

  /** 可安全写日志的摘要（**不含密钥**，只含打码结果） */
  safeDescribe(): string {
    const who: string = this.name.length > 0 ? this.name : this.id;
    const key: string = this.hasApiKey() ? this.maskedApiKey() : '（未配置）';
    return 'provider=' + who + ' protocol=' + this.protocol + ' baseUrl=' + this.baseUrl +
      ' authType=' + this.authType + ' key=' + key;
  }

  /** 认证方式枚举（宽松解析，认不出按 bearer） */
  authTypeEnum(): AiAuthType {
    return authTypeFrom(this.authType);
  }

  /** headersJson 与 customHeadersJson 合并后的头（customHeadersJson 覆盖同名） */
  mergedHeaders(): Map<string, string> {
    const out: Map<string, string> = aiHeaderJsonToMap(this.headersJson);
    const custom: Map<string, string> = aiHeaderJsonToMap(this.customHeadersJson);
    custom.forEach((value: string, key: string) => {
      out.set(key, value);
    });
    return out;
  }

  /**
   * 密钥头名字：合并后的头里值为 API_KEY_HEADER_PLACEHOLDER（或空串）的那个头，
   * 没有就用 DEFAULT_API_KEY_HEADER_NAME。只在 authType = header 时有意义。
   */
  apiKeyHeaderName(): string {
    const merged: Map<string, string> = this.mergedHeaders();
    const keys: string[] = Array.from(merged.keys());
    for (let i = 0; i < keys.length; i++) {
      const value: string = merged.get(keys[i]) ?? '';
      const trimmed: string = value.trim();
      if (trimmed === API_KEY_HEADER_PLACEHOLDER || trimmed.length === 0) {
        return keys[i];
      }
    }
    return DEFAULT_API_KEY_HEADER_NAME;
  }

  /** 真正要发的额外头：剔除用于定位密钥头的占位项，其余原样（含 customHeadersJson） */
  extraHeaders(): Map<string, string> {
    const merged: Map<string, string> = this.mergedHeaders();
    const name: string = this.apiKeyHeaderName();
    merged.forEach((value: string, key: string) => {
      const trimmed: string = value.trim();
      if (key === name && (trimmed === API_KEY_HEADER_PLACEHOLDER || trimmed.length === 0)) {
        merged.delete(key);
      }
    });
    return merged;
  }

  /**
   * 本层用不到但上游有值的列 —— 供 UI 提示「这些配置不会生效」，
   * 而不是让用户以为配了 Responses 路径就换了协议。
   */
  unsupportedFields(): string[] {
    const out: string[] = [];
    if (this.modelsUrl.length > 0) {
      out.push('modelsUrl（本层不拉模型列表）');
    }
    if (this.responsesPath.length > 0) {
      out.push('responsesPath（只落 OpenAI Chat 一套协议）');
    }
    if (this.messagesPath.length > 0) {
      out.push('messagesPath（只落 OpenAI Chat 一套协议）');
    }
    if (this.secretRef.length > 0) {
      out.push('secretRef（不支持密钥库引用，请填明文 apiKey）');
    }
    return out;
  }

  /** 落库前的基础校验：'' = 可用，否则中文原因（**不含密钥**） */
  validate(): string {
    if (this.id.trim().length === 0) {
      return 'id 未配置';
    }
    if (this.baseUrl.trim().length === 0) {
      return 'baseUrl 未配置';
    }
    if (!AiProviderConfig.isHttpUrl(this.baseUrl)) {
      return 'baseUrl 必须以 http:// 或 https:// 开头';
    }
    if (this.authTypeEnum() !== AiAuthType.NONE && !this.hasApiKey()) {
      if (this.secretRef.startsWith(SECRET_REF_PREFIX)) {
        return 'apiKey 只有密钥引用（' + SECRET_REF_PREFIX + '），本层不支持解析，请填明文';
      }
      return 'apiKey 未配置（认证方式=' + normalizeAuthType(this.authType) + '）';
    }
    return '';
  }

  /** 是否可参与「当前使用中」的候选（启用 + 校验通过） */
  isUsable(): boolean {
    return this.enabled && this.validate().length === 0;
  }

  /** 是一次合法的配置文件（备份导入时用宽校验，不要求 apiKey 已填） */
  isWellFormed(): boolean {
    return this.id.trim().length > 0 && this.baseUrl.trim().length > 0;
  }

  /** 写回修改时间 */
  markUpdated(now: number): void {
    this.updatedAt = now > 0 ? now : Date.now();
    if (this.createdAt <= 0) {
      this.createdAt = this.updatedAt;
    }
  }

  /** 拷贝（全字段都是基本类型/不可变字符串，逐字段复制即为深拷） */
  clone(): AiProviderProfile {
    const out = new AiProviderProfile();
    out.id = this.id;
    out.name = this.name;
    out.protocol = this.protocol;
    out.baseUrl = this.baseUrl;
    out.modelsUrl = this.modelsUrl;
    out.apiKey = this.apiKey;
    out.authType = this.authType;
    out.secretRef = this.secretRef;
    out.headersJson = this.headersJson;
    out.chatPath = this.chatPath;
    out.responsesPath = this.responsesPath;
    out.messagesPath = this.messagesPath;
    out.modelsPath = this.modelsPath;
    out.customHeadersJson = this.customHeadersJson;
    out.enabled = this.enabled;
    out.createdAt = this.createdAt;
    out.updatedAt = this.updatedAt;
    return out;
  }

  // ─────────────────── → ai/ 层 ───────────────────

  /**
   * 转成 ai/AiProvider 的配置（直接喂 AiProviderFactory.create）。
   * 只带 provider 级字段；模型级字段（model / temperature / maxTokens / contextWindow）
   * 由 AiModelProfile.applyTo() 补上 —— 一个 provider 下挂多个模型时，
   * 每个模型都从同一份 profile.toProviderConfig() 起手，不互相污染。
   */
  toProviderConfig(): AiProviderConfig {
    const out = new AiProviderConfig();
    out.id = this.id;
    out.name = this.name.length > 0 ? this.name : this.id;
    out.protocol = this.protocol.length > 0 ? this.protocol : AI_PROTOCOL_OPENAI_CHAT;
    out.baseUrl = this.baseUrl;
    out.chatPath = this.chatPath.length > 0 ? this.chatPath : DEFAULT_CHAT_PATH;
    out.modelsPath = this.modelsPath.length > 0 ? this.modelsPath : DEFAULT_MODELS_PATH;
    out.apiKey = this.apiKey;
    out.authType = this.authTypeEnum();
    out.apiKeyHeaderName = this.apiKeyHeaderName();
    out.timeoutMs = DEFAULT_AI_TIMEOUT_MS;
    out.retry = 0;
    const headers: Map<string, string> = this.extraHeaders();
    headers.forEach((value: string, key: string) => {
      out.extraHeaders.set(key, value);
    });
    return out;
  }

  // ─────────────────── JSON ───────────────────

  /** 序列化成本实体的 JSON（跨页传参 / AppStorage / 备份导出） */
  aiProviderProfileToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null（旧备份里可能是损坏/半截 JSON，不该让整个导入失败） */
  static aiProviderProfileFromJson(json: string): AiProviderProfile | null {
    if (json === null || json === undefined || json.length === 0) {
      return null;
    }
    let obj: Record<string, ESObject>;
    try {
      obj = JSON.parse(json) as Record<string, ESObject>;
    } catch (e) {
      return null;
    }
    if (obj === null || obj === undefined) {
      return null;
    }
    const out = new AiProviderProfile();
    if (typeof obj.id === 'string') {
      out.id = obj.id as string;
    }
    if (typeof obj.name === 'string') {
      out.name = obj.name as string;
    }
    if (typeof obj.protocol === 'string') {
      out.protocol = obj.protocol as string;
    }
    if (typeof obj.baseUrl === 'string') {
      out.baseUrl = obj.baseUrl as string;
    }
    if (typeof obj.modelsUrl === 'string') {
      out.modelsUrl = obj.modelsUrl as string;
    }
    if (typeof obj.apiKey === 'string') {
      out.apiKey = obj.apiKey as string;
    }
    if (typeof obj.authType === 'string') {
      out.authType = normalizeAuthType(obj.authType as string);
    }
    if (typeof obj.secretRef === 'string') {
      out.secretRef = obj.secretRef as string;
    }
    if (typeof obj.headersJson === 'string') {
      out.headersJson = obj.headersJson as string;
    }
    if (typeof obj.chatPath === 'string') {
      out.chatPath = obj.chatPath as string;
    }
    if (typeof obj.responsesPath === 'string') {
      out.responsesPath = obj.responsesPath as string;
    }
    if (typeof obj.messagesPath === 'string') {
      out.messagesPath = obj.messagesPath as string;
    }
    if (typeof obj.modelsPath === 'string') {
      out.modelsPath = obj.modelsPath as string;
    }
    if (typeof obj.customHeadersJson === 'string') {
      out.customHeadersJson = obj.customHeadersJson as string;
    }
    if (typeof obj.enabled === 'boolean') {
      out.enabled = obj.enabled as boolean;
    } else if (typeof obj.enabled === 'number') {
      out.enabled = (obj.enabled as number) !== 0;
    }
    if (typeof obj.createdAt === 'number') {
      out.createdAt = obj.createdAt as number;
    }
    if (typeof obj.updatedAt === 'number') {
      out.updatedAt = obj.updatedAt as number;
    }
    return out;
  }
}
