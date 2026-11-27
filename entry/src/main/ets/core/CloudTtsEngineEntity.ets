/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/CloudTtsEngineEntity.kt（962 字节）
 * 表：cloud_tts_engines（DDL 见 data/db/Schema.ets → SQL_CREATE_CLOUD_TTS_ENGINE）
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · 主键 id 上游就是 **String**（不是自增 number），这里保持 string（schema 里也是 TEXT）
 *   · Long → number；Boolean → boolean（SQLite 侧 INTEGER 0/1）；String 全部非空 + '' 默认值
 *   · provider 上游是任意字符串；本工程在 readaloud/TtsEngine.ets 里把它映射成
 *     CloudTtsProvider 枚举（不认识的一律走 GENERIC_JSON），所以这里保留 string 并给出
 *     CLOUD_TTS_PROVIDER_* 常量，取值与 CloudTtsProvider **逐字对齐**
 *   · optionsJson 是不定形的厂商私有参数（region/样式/采样率…），本层只承载不解析
 *
 * ⚠ 字段映射（装配成 readaloud/TtsEngine.ets 的 CloudTtsProfile 时按这张表抄）：
 *     name            → CloudTtsProfile.name
 *     getKey()        → CloudTtsProfile.engineKey（`cloud:<id>`，进缓存 key）
 *     provider        → CloudTtsProfile.provider（经 CLOUD_TTS_PROVIDER_* ⇄ CloudTtsProvider）
 *     baseUrl         → CloudTtsProfile.baseUrl
 *     apiKey          → CloudTtsProfile.apiKey
 *     model           → CloudTtsProfile.model
 *   secretKey / region / appId 是 AWS / 火山 / 阿里云那类「双密钥 + 区域 + 应用 id」的厂商要用的，
 *   CloudTtsProfile 没这几个字段：装配处把它们（连同 optionsJson）拼进 baseUrl/header 或
 *   厂商专属的 optionsJson，别默默丢掉 —— 丢了会表现为「鉴权失败」而不是「字段缺失」。
 *
 * 本文件零 import。
 */

/* ══════════════════════════ 厂商常量 ══════════════════════════ */

/** 取值与 readaloud/TtsEngine.ets 的 CloudTtsProvider 枚举逐字对齐（存量数据直接可用） */
export const CLOUD_TTS_PROVIDER_OPENAI_SPEECH: string = 'openai_speech';
export const CLOUD_TTS_PROVIDER_AZURE_SPEECH: string = 'azure_speech';
export const CLOUD_TTS_PROVIDER_GEMINI_TTS: string = 'gemini_tts';
export const CLOUD_TTS_PROVIDER_MIMO: string = 'mimo';
export const CLOUD_TTS_PROVIDER_VOLCENGINE: string = 'volcengine';
export const CLOUD_TTS_PROVIDER_ALIBABA_CLOUD: string = 'alibaba_cloud';
export const CLOUD_TTS_PROVIDER_AWS_POLLY: string = 'aws_polly';

/** 云端引擎标识前缀，对应 legado `cloud:<id>` 口径 */
export const CLOUD_TTS_KEY_PREFIX: string = 'cloud:';

/** optionsJson 的空值（Kotlin @ColumnInfo(defaultValue = "{}"） */
export const CLOUD_TTS_OPTIONS_EMPTY: string = '{}';

/** 全部已知厂商（设置页下拉用；顺序 = 常用程度） */
export function allCloudTtsProviders(): string[] {
  return [
    CLOUD_TTS_PROVIDER_OPENAI_SPEECH,
    CLOUD_TTS_PROVIDER_AZURE_SPEECH,
    CLOUD_TTS_PROVIDER_GEMINI_TTS,
    CLOUD_TTS_PROVIDER_MIMO,
    CLOUD_TTS_PROVIDER_VOLCENGINE,
    CLOUD_TTS_PROVIDER_ALIBABA_CLOUD,
    CLOUD_TTS_PROVIDER_AWS_POLLY
  ];
}

/** 是否本工程认识的厂商（false = 装配时按 GENERIC_JSON 处理） */
export function isKnownCloudTtsProvider(provider: string): boolean {
  const list: string[] = allCloudTtsProviders();
  for (let i: number = 0; i < list.length; i++) {
    if (list[i] === provider) {
      return true;
    }
  }
  return false;
}

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v: ESObject = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取数值字段（Long 毫秒）；缺失/类型不符 → def */
function readNum(o: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = o[key];
  return typeof v === 'number' ? v as number : def;
}

/** 取布尔字段；兼容 SQLite 的 0/1 与 "1"/"true" */
function readBool(o: Record<string, ESObject>, key: string, def: boolean): boolean {
  const v: ESObject = o[key];
  if (typeof v === 'boolean') {
    return v as boolean;
  }
  if (typeof v === 'number') {
    return (v as number) !== 0;
  }
  if (typeof v === 'string') {
    const s: string = (v as string).trim().toLowerCase();
    return s === 'true' || s === '1';
  }
  return def;
}

/* ══════════════════════════ 实体 ══════════════════════════ */

/**
 * 云端 TTS 引擎：一条记录 = 一个厂商账号下的一套配置（OpenAI / Azure / 火山 / 阿里云…）。
 *
 * 与 HttpTTS 的分工：httpTTS 是「用户贴一个 url 模板」，云端引擎是「选厂商 + 填 key」，
 * 请求长什么样由 readaloud/TtsEngine.ets 的 CloudTtsEngine.styleOf(provider) 决定。
 */
export class CloudTtsEngineEntity {
  /** 主键（上游 String，非自增）：一般用 `crypto.randomUUID()` 或时间戳串 */
  id: string = '';

  /** 引擎名（列表与报错文案里显示） */
  name: string = '';

  /** 厂商标识，取值见 CLOUD_TTS_PROVIDER_*（未知厂商走 GENERIC_JSON） */
  provider: string = CLOUD_TTS_PROVIDER_OPENAI_SPEECH;

  /** 服务前缀，如 `https://api.openai.com/v1`（CloudTtsEngine 会去掉结尾多余的 '/'） */
  baseUrl: string = '';

  /** API Key（OpenAI 类放 Authorization，Azure 放 Ocp-Apim-Subscription-Key） */
  apiKey: string = '';

  /** 第二密钥（火山/阿里云的 SecretKey / AccessKeySecret）；单密钥厂商留空 */
  secretKey: string = '';

  /** 区域（AWS Polly / Azure 需要，如 `us-east-1` / `eastasia`）；留空 = 厂商默认 */
  region: string = '';

  /** 应用 id（火山/讯飞的 AppId）；单密钥厂商留空 */
  appId: string = '';

  /** 模型名（OpenAI `tts-1` / Azure 语音名 / Gemini 模型名） */
  model: string = '';

  /** 厂商私有参数（JSON 对象串，默认 '{}'）：音色、语速、采样率、样式等，本层不解析 */
  optionsJson: string = CLOUD_TTS_OPTIONS_EMPTY;

  /** 是否启用（停用后不出现在朗读页的引擎下拉里） */
  enabled: boolean = true;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /* ── 取标识 / 判定 ── */

  /** 缓存 key 用的引擎标识（对应 legado 的 `cloud:<id>`），赋给 CloudTtsProfile.engineKey */
  getKey(): string {
    return `${CLOUD_TTS_KEY_PREFIX}${this.id}`;
  }

  /** 厂商是否本工程认识（未知 → 装配时按 GENERIC_JSON 发请求） */
  isKnownProvider(): boolean {
    return isKnownCloudTtsProvider(this.provider);
  }

  /** 有没有填鉴权凭证（apiKey 或 secretKey+appId 任一组合都算，具体看厂商） */
  hasCredential(): boolean {
    return this.apiKey.trim().length > 0 || (this.secretKey.trim().length > 0
      && this.appId.trim().length > 0);
  }

  /** 是否可用于朗读：启用 + 认识厂商 + 有 baseUrl + 有凭证 */
  isUsable(): boolean {
    return this.enabled && this.baseUrl.trim().length > 0 && this.hasCredential();
  }

  /** optionsJson 是否为空（'{}' / '' / 纯空白都算空） */
  hasOptions(): boolean {
    const text: string = this.optionsJson.trim();
    return text.length > 0 && text !== CLOUD_TTS_OPTIONS_EMPTY;
  }

  /**
   * 从 JSON 还原（导入 / 备份恢复）。
   * optionsJson 容错：存成对象时转成 JSON 串（手工编辑的备份里很常见）。
   */
  static fromJson(text: string): CloudTtsEngineEntity {
    const r: CloudTtsEngineEntity = new CloudTtsEngineEntity();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.id = readStr(o, 'id', r.id);
      r.name = readStr(o, 'name', r.name);
      r.provider = readStr(o, 'provider', r.provider);
      r.baseUrl = readStr(o, 'baseUrl', r.baseUrl);
      r.apiKey = readStr(o, 'apiKey', r.apiKey);
      r.secretKey = readStr(o, 'secretKey', r.secretKey);
      r.region = readStr(o, 'region', r.region);
      r.appId = readStr(o, 'appId', r.appId);
      r.model = readStr(o, 'model', r.model);
      r.optionsJson = CloudTtsEngineEntity.readOptions(o);
      r.enabled = readBool(o, 'enabled', r.enabled);
      r.createdAt = readNum(o, 'createdAt', r.createdAt);
      r.updatedAt = readNum(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new CloudTtsEngineEntity();
    }
    return r;
  }

  /** optionsJson 可能是字符串，也可能已经是对象（手工编辑的备份） */
  private static readOptions(o: Record<string, ESObject>): string {
    const v: ESObject = o['optionsJson'];
    if (typeof v === 'string') {
      const s: string = (v as string).trim();
      return s.length === 0 ? CLOUD_TTS_OPTIONS_EMPTY : s;
    }
    if (v !== null && v !== undefined && typeof v === 'object') {
      return JSON.stringify(v);
    }
    return CLOUD_TTS_OPTIONS_EMPTY;
  }

  /** 序列化（键顺序 = 字段声明顺序，全部原始值） */
  toJson(): string {
    return JSON.stringify(this);
  }
}
