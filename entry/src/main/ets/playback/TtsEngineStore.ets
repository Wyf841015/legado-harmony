/**
 * TTS 引擎配置的「装配 + 持久化 + 脱敏」层（页面与 readaloud/ 之间的那一层胶水）。
 *
 * 为什么需要这一层：
 *   · `readaloud/TtsEngine.ets` 只认 `HttpTtsProfile` / `CloudTtsProfile` 两个**纯数据**入参，
 *     不碰文件、不碰设置页；`core/` 里目前**没有**朗读实体（见 docs/P6-readaloud-handoff.md §5），
 *     所以「用户配了哪些引擎、选的是哪一个」得有个地方存 —— 就是这里。
 *   · 这一层**不重新实现任何合成逻辑**：拼请求/解码响应/错误分类全在 TtsEngine.ets，
 *     这里只做「配置 ←→ JSON 文件」「配置 → 引擎实例」「异常 → 脱敏人话」三件事。
 *   · 所有方法都是普通类方法（不在 build() 里），因此能被 .compiler 完整类型检查；
 *     只有 `readaloud/` 的 169 条断言覆盖不到的「存取与组装」这一段由本文件负责。
 *
 * 脱敏口径（为什么不是直接把 message 丢给 UI）：
 *   · 引擎错误里可能带 requestUrl（`{{speakText}}` 会把整段正文拼进 url 查询串），
 *     也可能带 base64 音频片段；apiKey 会出现在 header 里、某些源还会回显。
 *     朗读出错时用户截图反馈问题，不能把正文/密钥一起带出去 ——
 *     所以 `sanitize()` 统一做三件事：抹掉已知密钥、砍掉 url 查询串、超长截断。
 *
 * 落盘格式（`<filesDir>/tts_engines.json`，UTF-8）：
 * ```json
 * { "version": 1, "selected": "httpTts:1", "engines": [ { ... }, { ... } ] }
 * ```
 * 用 JSON 而不是 DB 表：`data/db/Schema.ets` 的表结构归主会话管（本任务禁改），
 * 而引擎配置量级是「几条」，JSON 足够；将来建了 tts_engine 表，
 * 只需换掉 `TtsEngineStoreIo` 的实现，页面一行不用动。
 */

import { FileUtils } from '../utils/FileUtils';
import { JsonUtils } from '../utils/JsonUtils';
import {
  CloudTtsEngine,
  CloudTtsProfile,
  CloudTtsProvider,
  HttpTtsEngine,
  HttpTtsProfile,
  TtsEngine,
  TtsEngineError,
  TtsEngineKind,
  TtsResponseFormat,
  TtsTemplate,
  TTS_PLACEHOLDER_SPEED,
  TTS_PLACEHOLDER_SPEED_INVERSE,
  TTS_PLACEHOLDER_SPEED_TIMES,
  TTS_PLACEHOLDER_TEXT,
  TTS_PLACEHOLDER_TEXT_ENCODED,
  TTS_PLACEHOLDER_TEXT_DOUBLE_ENCODED,
  TTS_PLACEHOLDER_VOICE,
  TTS_SOURCE_SPEED_DEFAULT,
  TTS_SOURCE_SPEED_MAX,
  TTS_SOURCE_SPEED_MIN,
} from '../readaloud/TtsEngine';
import { createTtsTransport } from '../readaloud/HttpTtsTransport';
import { HttpTTS, HTTP_TTS_KEY_PREFIX } from '../core/HttpTTS';
import { CloudTtsEngineEntity, CLOUD_TTS_KEY_PREFIX } from '../core/CloudTtsEngineEntity';

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 配置文件（相对 filesDir） */
export const TTS_ENGINE_STORE_FILE: string = 'tts_engines.json';

/** 落盘格式版本（字段含义变化时加一，旧数据仍可读） */
export const TTS_ENGINE_STORE_VERSION: number = 1;

/** 测试合成用的短句（不念书里的正文，避免「测试=泄露用户内容」） */
export const TTS_TEST_SENTENCE: string = '这是一段测试语音。';

/** 语速倍速的合法区间（页面上滑块的范围，与 OpenAI 的 0.25..4.0 取交集） */
export const SPEED_MULTIPLIER_MIN: number = 0.5;
export const SPEED_MULTIPLIER_MAX: number = 3.0;

/** 错误文案截断长度（够定位问题，又不至于把整段 JSON 贴到 UI 上） */
export const TTS_ERROR_MAX_CHARS: number = 180;

/** 括号内「响应片段」超过这个长度就整段省略（见 shortenDetail） */
export const TTS_ERROR_DETAIL_MAX_CHARS: number = 80;

/** 已知密钥被识别的最短长度（太短的不当密钥，避免误伤正常词） */
const SECRET_MIN_LENGTH: number = 6;

/** 疑似密钥/长串 token 的最小长度（base64 音频片段也在这个范围里被抹掉） */
const TOKEN_MIN_LENGTH: number = 32;

/** 各引擎种类的展示名 */
export function engineKindLabel(kind: TtsEngineKind): string {
  if (kind === TtsEngineKind.CLOUD) {
    return '云端引擎';
  }
  if (kind === TtsEngineKind.SYSTEM) {
    return '系统 TTS';
  }
  return 'HTTP 源';
}

/** 云端厂商的展示名 */
export function cloudProviderLabel(provider: CloudTtsProvider): string {
  if (provider === CloudTtsProvider.AZURE_SPEECH) {
    return 'Azure Speech';
  }
  if (provider === CloudTtsProvider.GEMINI_TTS) {
    return 'Gemini TTS';
  }
  if (provider === CloudTtsProvider.MIMO) {
    return 'MiMo';
  }
  if (provider === CloudTtsProvider.VOLCENGINE) {
    return '火山引擎';
  }
  if (provider === CloudTtsProvider.ALIBABA_CLOUD) {
    return '阿里云';
  }
  if (provider === CloudTtsProvider.AWS_POLLY) {
    return 'AWS Polly';
  }
  return 'OpenAI 兼容';
}

/** 云端厂商候选（下拉/芯片渲染用，顺序影响 UI，不影响逻辑） */
export function allCloudProviders(): CloudTtsProvider[] {
  return [
    CloudTtsProvider.OPENAI_SPEECH,
    CloudTtsProvider.AZURE_SPEECH,
    CloudTtsProvider.GEMINI_TTS,
    CloudTtsProvider.MIMO,
    CloudTtsProvider.VOLCENGINE,
    CloudTtsProvider.ALIBABA_CLOUD,
    CloudTtsProvider.AWS_POLLY,
  ];
}

/** 响应格式候选 */
export function allResponseFormats(): TtsResponseFormat[] {
  return [TtsResponseFormat.AUTO, TtsResponseFormat.RAW, TtsResponseFormat.BASE64_JSON];
}

/** 响应格式展示名 */
export function responseFormatLabel(format: TtsResponseFormat): string {
  if (format === TtsResponseFormat.RAW) {
    return '裸音频';
  }
  if (format === TtsResponseFormat.BASE64_JSON) {
    return 'JSON+base64';
  }
  return '自动判断';
}

/** 模板占位符说明（设置页要原样展示给用户） */
export class PlaceholderHint {
  placeholder: string = '';
  meaning: string = '';

  constructor(placeholder: string = '', meaning: string = '') {
    this.placeholder = placeholder;
    this.meaning = meaning;
  }
}

/** 全部可用占位符（含 {{speakSpeedTimes}}，它容易被漏掉但很有用） */
export function allPlaceholders(): PlaceholderHint[] {
  return [
    new PlaceholderHint(TTS_PLACEHOLDER_TEXT, '要朗读的文本（GET 的 url 模板里会自动做 URL 编码，POST body 里原样）'),
    new PlaceholderHint(TTS_PLACEHOLDER_TEXT_ENCODED, '单次 URL 编码的文本（POST body 里需要自己编码时用）'),
    new PlaceholderHint(TTS_PLACEHOLDER_TEXT_DOUBLE_ENCODED, '双重 URL 编码的文本（Android 版 java.encodeURI(java.encodeURI(speakText)) 等价）'),
    new PlaceholderHint(TTS_PLACEHOLDER_SPEED, '语速，0..80 的整数（5 = 原速，legado 口径）'),
    new PlaceholderHint(TTS_PLACEHOLDER_SPEED_TIMES, '倍速，形如 1.0 / 1.5（只认浮点倍速的源用这个）'),
    new PlaceholderHint(TTS_PLACEHOLDER_SPEED_INVERSE, '倍速倒数，0.5x→2.00 / 1.5x→0.67（speed 表示时长倍率、越大越慢的源用）'),
    new PlaceholderHint(TTS_PLACEHOLDER_VOICE, '音色标识（云端一般是 voice name）'),
  ];
}

/* ══════════════════════════ 配置模型 ══════════════════════════ */

/**
 * 一条引擎配置。
 *
 * HTTP 与云端共用同一个类（`kind` 决定哪些字段有意义），原因：
 *   · 设置页的列表要把两类引擎排在一起，两个类就得写两套列表/两套对话框；
 *   · 两者真正重合的字段很多（名称、key、语音列表、语速范围、启用开关）。
 * 交给引擎时再转成 `HttpTtsProfile` / `CloudTtsProfile`（见 toHttpProfile / toCloudProfile）。
 */
export class TtsEngineConfig {
  /** 引擎标识（进缓存 key；`httpTts:1` / `cloud:2`） */
  engineKey: string = '';
  /** 展示名 */
  name: string = '';
  /** 种类 */
  kind: TtsEngineKind = TtsEngineKind.HTTP;
  /** 是否启用（停用后不出现在朗读页的引擎下拉里） */
  enabled: boolean = true;

  /* ── HTTP 源字段 ── */
  /** url 模板，必须含 {{speakText}}（或 body 模板里含） */
  urlTemplate: string = '';
  /** 请求方法 GET / POST / PUT / DELETE */
  method: string = 'GET';
  /** header 配置：JSON 对象或多行 `key: value`（两种写法引擎都认） */
  headerText: string = '';
  /** POST body 模板，可为空 */
  bodyTemplate: string = '';
  /** 源声明的返回类型（audio/mpeg 等），留空按响应推断 */
  contentType: string = '';
  /** 响应格式 */
  responseFormat: TtsResponseFormat = TtsResponseFormat.AUTO;
  /** JSON+base64 时音频字段路径（如 data / data.audio） */
  audioJsonField: string = 'data';
  /** 源级语速 0..80（legado HttpTTS.speed；5 = 原速） */
  sourceSpeed: number = TTS_SOURCE_SPEED_DEFAULT;

  /* ── 云端字段 ── */
  /** 厂商 */
  provider: CloudTtsProvider = CloudTtsProvider.OPENAI_SPEECH;
  /** 服务前缀 */
  baseUrl: string = '';
  /** API Key（只在本地文件里；UI 里以密码框编辑，日志/错误文案里必须脱敏） */
  apiKey: string = '';
  /** Secret Key（双密钥厂商；同 apiKey 口径保存/脱敏） */
  secretKey: string = '';
  /** 区域（Azure/AWS 等） */
  region: string = '';
  /** App ID（火山/阿里云等） */
  appId: string = '';
  /** 模型名 */
  model: string = '';
  /** 音频格式 */
  audioFormat: string = 'mp3';
  /** 语言（SSML 的 xml:lang） */
  language: string = 'zh-CN';

  /* ── 两类共用 ── */
  /** 可选音色（空数组 = 用引擎默认音色） */
  voices: string[] = [];
  /** 用户可在朗读页调的倍速下限 */
  speedMin: number = 0.8;
  /** 倍速上限 */
  speedMax: number = 2.0;

  /**
   * 系统朗读音色编号（仅 kind=SYSTEM 用得上；对应 @hms.ai.textToSpeech 的 person）。
   * 13 = 聆小珊（女声，内置）；21 = 聆飞哲（男声，需下载）；8 = Laura（英文）。
   */
  person: number = 13;

  /** 新建一个 HTTP 源（带一份能直接用的最小配置） */
  static createHttp(name: string = '新建 HTTP 源', engineKey: string = ''): TtsEngineConfig {
    const config: TtsEngineConfig = new TtsEngineConfig();
    config.kind = TtsEngineKind.HTTP;
    config.name = name;
    config.engineKey = engineKey;
    config.method = 'GET';
    config.responseFormat = TtsResponseFormat.AUTO;
    config.audioFormat = 'mp3';
    config.urlTemplate = '';
    return config;
  }

  /** 新建一个云端引擎 */
  static createCloud(name: string = '新建云端引擎', engineKey: string = ''): TtsEngineConfig {
    const config: TtsEngineConfig = new TtsEngineConfig();
    config.kind = TtsEngineKind.CLOUD;
    config.name = name;
    config.engineKey = engineKey;
    config.provider = CloudTtsProvider.OPENAI_SPEECH;
    config.audioFormat = 'mp3';
    config.language = 'zh-CN';
    return config;
  }

  /**
   * 内置系统朗读引擎（鸿蒙 CoreSpeechKit）。
   * 不需要 url / key / 音色池：音色用 person 编号，由系统提供。
   */
  static createSystem(): TtsEngineConfig {
    const config: TtsEngineConfig = new TtsEngineConfig();
    config.kind = TtsEngineKind.SYSTEM;
    config.name = '系统朗读（鸿蒙）';
    config.engineKey = 'system:builtin';
    config.enabled = true;
    config.language = 'zh-CN';
    config.person = 13;
    config.audioFormat = 'wav';
    config.speedMin = 0.5;
    config.speedMax = 2.0;
    return config;
  }

  /** 深拷贝（设置页编辑用草稿，取消时原配置不受影响） */
  copy(): TtsEngineConfig {
    const c: TtsEngineConfig = new TtsEngineConfig();
    c.engineKey = this.engineKey;
    c.name = this.name;
    c.kind = this.kind;
    c.enabled = this.enabled;
    c.urlTemplate = this.urlTemplate;
    c.method = this.method;
    c.headerText = this.headerText;
    c.bodyTemplate = this.bodyTemplate;
    c.contentType = this.contentType;
    c.responseFormat = this.responseFormat;
    c.audioJsonField = this.audioJsonField;
    c.sourceSpeed = this.sourceSpeed;
    c.provider = this.provider;
    c.baseUrl = this.baseUrl;
    c.apiKey = this.apiKey;
    c.secretKey = this.secretKey;
    c.region = this.region;
    c.appId = this.appId;
    c.model = this.model;
    c.audioFormat = this.audioFormat;
    c.language = this.language;
    const voices: string[] = [];
    for (let i: number = 0; i < this.voices.length; i++) {
      voices.push(this.voices[i]);
    }
    c.voices = voices;
    c.speedMin = this.speedMin;
    c.speedMax = this.speedMax;
    c.person = this.person;
    return c;
  }

  /**
   * 从 `core/HttpTTS` 实体装配（字段映射照 core/HttpTTS.ets 文件头那张表）：
   *   url → urlTemplate、header → headerText、speed → sourceSpeed、getKey() → engineKey。
   * 设置页/朗读页都用不到这个方法（它们直接编辑本类），
   * 它的用途是「DB 表落地后从 DAO 读出来转成配置」——见文件头的落盘格式说明。
   */
  static fromHttpTts(entity: HttpTTS): TtsEngineConfig {
    const config: TtsEngineConfig = TtsEngineConfig.createHttp(entity.name, entity.getKey());
    config.urlTemplate = entity.url;
    config.headerText = entity.header;
    config.contentType = entity.contentType;
    config.sourceSpeed = entity.resolvedSpeed();
    config.enabled = true;
    return config;
  }

  /** 从 `core/CloudTtsEngineEntity` 装配（`cloud:<id>` → engineKey） */
  static fromCloudEntity(entity: CloudTtsEngineEntity): TtsEngineConfig {
    const config: TtsEngineConfig = TtsEngineConfig.createCloud(entity.name, entity.getKey());
    config.provider = TtsEngineStore.providerOf(entity.provider);
    config.baseUrl = entity.baseUrl;
    config.apiKey = entity.apiKey;
    config.secretKey = entity.secretKey;
    config.region = entity.region;
    config.appId = entity.appId;
    config.model = entity.model;
    config.enabled = entity.enabled;
    return config;
  }

  /**
   * → `core/HttpTTS` 实体（id 由调用方给：本层不建 DB 记录）。
   * 反向映射同样照那张表：urlTemplate → url、headerText → header、sourceSpeed → speed。
   */
  toHttpTts(id: number): HttpTTS {
    const entity: HttpTTS = new HttpTTS();
    entity.id = id;
    entity.name = this.name;
    entity.url = this.urlTemplate;
    entity.header = this.headerText;
    entity.contentType = this.contentType;
    entity.speed = this.sourceSpeed;
    return entity;
  }

  /**
   * → `core/CloudTtsEngineEntity`。
   * 语音列表与语速范围**不进这个实体**（它没有对应字段）：音色将来走
   * `core/VoicePoolEntities` 的音色池，语速范围属于 UI 偏好；
   * 现阶段两者存在 `<filesDir>/tts_engines.json` 里，字段不会丢。
   */
  toCloudEntity(): CloudTtsEngineEntity {
    const entity: CloudTtsEngineEntity = new CloudTtsEngineEntity();
    entity.id = TtsEngineStore.textIdOf(this.engineKey, CLOUD_TTS_KEY_PREFIX);
    entity.name = this.name;
    entity.provider = this.provider;
    entity.baseUrl = this.baseUrl;
    entity.apiKey = this.apiKey;
    entity.model = this.model;
    entity.enabled = this.enabled;
    return entity;
  }

  /** 是否云端引擎 */
  isCloud(): boolean {
    return this.kind === TtsEngineKind.CLOUD;
  }

  /** 种类展示名 */
  kindLabel(): string {
    return engineKindLabel(this.kind);
  }

  /** 语速范围文案（`0.8x ~ 2.0x`） */
  speedRangeText(): string {
    return TtsEngineStore.formatSpeed(this.speedMin) + 'x ~ ' + TtsEngineStore.formatSpeed(this.speedMax) + 'x';
  }

  /** 默认音色（没配音色时为空串，交给引擎默认） */
  defaultVoice(): string {
    return this.voices.length > 0 ? this.voices[0] : '';
  }

  /** 一行摘要（列表第二行） */
  summaryText(): string {
    if (this.isCloud()) {
      const base: string = this.baseUrl.length > 0 ? this.baseUrl : '（未填 baseUrl）';
      return this.kindLabel() + ' · ' + cloudProviderLabel(this.provider) + ' · ' + base;
    }
    const url: string = this.urlTemplate.length > 0 ? this.urlTemplate : '（未填 url 模板）';
    return this.kindLabel() + ' · ' + this.method + ' · ' + url;
  }

  /** → HTTP 引擎配置（字段与 readaloud/TtsEngine.ets 的 HttpTtsProfile 一一对应） */
  toHttpProfile(): HttpTtsProfile {
    const profile: HttpTtsProfile = new HttpTtsProfile();
    profile.engineKey = this.engineKey;
    profile.name = this.name;
    profile.urlTemplate = this.urlTemplate;
    profile.method = this.method;
    profile.headerText = this.headerText;
    profile.bodyTemplate = this.bodyTemplate;
    profile.contentType = this.contentType;
    profile.sourceSpeed = this.sourceSpeed;
    profile.responseFormat = this.responseFormat;
    profile.audioJsonField = this.audioJsonField;
    return profile;
  }

  /** → 云端引擎配置 */
  toCloudProfile(): CloudTtsProfile {
    const profile: CloudTtsProfile = new CloudTtsProfile();
    profile.engineKey = this.engineKey;
    profile.name = this.name;
    profile.provider = this.provider;
    profile.baseUrl = this.baseUrl;
    profile.apiKey = this.apiKey;
    profile.secretKey = this.secretKey;
    profile.region = this.region;
    profile.appId = this.appId;
    profile.model = this.model;
    profile.audioFormat = this.audioFormat;
    profile.language = this.language;
    return profile;
  }
}

/* ══════════════════════════ 测试结果 ══════════════════════════ */

/** 引擎可用性自检结果（设置页「测试」按钮的产出） */
export class TtsEngineTestResult {
  ok: boolean = false;
  /** 给用户看的一句话（已脱敏） */
  message: string = '';
  /** 合成出来的音频字节数（0 = 没合成出来） */
  bytes: number = 0;
  /** 耗时（ms） */
  elapsedMs: number = 0;

  static success(bytes: number, elapsedMs: number): TtsEngineTestResult {
    const r: TtsEngineTestResult = new TtsEngineTestResult();
    r.ok = true;
    r.bytes = bytes;
    r.elapsedMs = elapsedMs;
    r.message = '配置可用：合成返回 ' + `${bytes}` + ' 字节音频，耗时 ' + `${elapsedMs}` + 'ms';
    return r;
  }

  static failure(message: string, elapsedMs: number): TtsEngineTestResult {
    const r: TtsEngineTestResult = new TtsEngineTestResult();
    r.ok = false;
    r.bytes = 0;
    r.elapsedMs = elapsedMs;
    r.message = message;
    return r;
  }
}

/* ══════════════════════════ 存取后端 ══════════════════════════ */

/** 配置文件的读写接口（换 DB 表时只实现这个） */
export interface TtsEngineStoreIo {
  read(): Promise<string>;
  write(text: string): Promise<void>;
}

/** 文件后端：`<filesDir>/tts_engines.json`，原子写 */
export class FileTtsEngineStoreIo implements TtsEngineStoreIo {
  private path: string;

  constructor(path: string = '') {
    this.path = path;
  }

  /** 实际路径（filesDir 未注入时为空串，read/write 会返回「没数据」） */
  filePath(): string {
    if (this.path.length > 0) {
      return this.path;
    }
    const dir: string = FileUtils.filesDir();
    if (dir.length === 0) {
      return '';
    }
    return FileUtils.getPath(dir, [TTS_ENGINE_STORE_FILE]);
  }

  async read(): Promise<string> {
    const path: string = this.filePath();
    if (path.length === 0) {
      return '';
    }
    try {
      const exists: boolean = await FileUtils.exist(path);
      if (!exists) {
        return '';
      }
      return await FileUtils.readTextAuto(path);
    } catch (raw) {
      return '';
    }
  }

  async write(text: string): Promise<void> {
    const path: string = this.filePath();
    if (path.length === 0) {
      throw new Error('设置目录不可用（FileUtils 未初始化）');
    }
    const ok: boolean = await FileUtils.writeTextAtomic(path, text, 'utf-8');
    if (!ok) {
      throw new Error('写入引擎配置失败：' + path);
    }
  }
}

/** 内存后端（预览 / 单测用） */
export class MemoryTtsEngineStoreIo implements TtsEngineStoreIo {
  private text: string = '';

  async read(): Promise<string> {
    return this.text;
  }

  async write(text: string): Promise<void> {
    this.text = text;
  }
}

/* ══════════════════════════ 存储 / 装配 ══════════════════════════ */

/**
 * 引擎配置仓库（进程内单例）。
 *
 * 两个页面共用它：朗读页读「有哪些可用引擎」，设置页增删改后写回同一份内存 + 文件，
 * 朗读页 `onPageShow` 时重新 `load()` 就能看到变化。
 */
export class TtsEngineStore {
  private static instance: TtsEngineStore | null = null;

  private io: TtsEngineStoreIo;
  private engines: TtsEngineConfig[] = [];
  private selectedEngineKey: string = '';
  private loaded: boolean = false;
  private lastErrorText: string = '';

  constructor(io?: TtsEngineStoreIo) {
    this.io = io === undefined ? new FileTtsEngineStoreIo() : io;
  }

  /** 进程内单例（页面用这个，保证两页看到同一份配置） */
  static shared(): TtsEngineStore {
    if (TtsEngineStore.instance === null) {
      TtsEngineStore.instance = new TtsEngineStore();
    }
    return TtsEngineStore.instance;
  }

  /** 换后端（单测 / 预览） */
  useIo(io: TtsEngineStoreIo): void {
    this.io = io;
    this.loaded = false;
  }

  /* ── 读 ── */

  /**
   * 从后端加载（幂等：已加载过直接返回）。
   * 文件不存在 / JSON 坏掉都**不抛**：当作「还没有配置」，设置页显示空态即可。
   */
  async load(): Promise<void> {
    if (this.loaded) {
      return;
    }
    let text: string = '';
    try {
      text = await this.io.read();
    } catch (raw) {
      this.lastErrorText = '读取引擎配置失败：' + TtsEngineStore.reasonOf(raw);
      text = '';
    }
    this.applyText(text);
    this.loaded = true;
  }

  /** 强制重读（设置页保存后、朗读页 onPageShow 时用） */
  async reload(): Promise<void> {
    this.loaded = false;
    await this.load();
  }

  /** 解析落盘文本 → 内存（纯字符串处理，可断言） */
  applyText(text: string): void {
    this.engines = [];
    this.selectedEngineKey = '';
    const trimmed: string = text === null || text === undefined ? '' : text.trim();
    if (trimmed.length === 0) {
      return;
    }
    const root: Record<string, ESObject> | null = JsonUtils.parseObject(trimmed);
    if (root === null) {
      this.lastErrorText = '引擎配置不是合法 JSON，已按「未配置」处理';
      return;
    }
    this.selectedEngineKey = JsonUtils.getString(root, 'selected', '');
    const list: ESObject[] = JsonUtils.getArray(root, 'engines') === null
      ? [] : JsonUtils.getArray(root, 'engines') as ESObject[];
    for (let i: number = 0; i < list.length; i++) {
      const record: Record<string, ESObject> | null = list[i] === null || list[i] === undefined
        ? null : list[i] as Record<string, ESObject>;
      if (record === null) {
        continue;
      }
      const config: TtsEngineConfig = TtsEngineStore.configFromRecord(record);
      if (config.engineKey.length === 0) {
        continue;
      }
      this.engines.push(config);
    }
  }

  /** 全部引擎（副本，页面随便改不影响仓库） */
  list(): TtsEngineConfig[] {
    const out: TtsEngineConfig[] = [];
    for (let i: number = 0; i < this.engines.length; i++) {
      out.push(this.engines[i].copy());
    }
    return out;
  }

  /** 只取启用的引擎（朗读页的下拉列表来源） */
  listEnabled(): TtsEngineConfig[] {
    const out: TtsEngineConfig[] = [];
    for (let i: number = 0; i < this.engines.length; i++) {
      if (this.engines[i].enabled) {
        out.push(this.engines[i].copy());
      }
    }
    return out;
  }

  /** 按种类取（设置页分两栏） */
  listByKind(kind: TtsEngineKind): TtsEngineConfig[] {
    const out: TtsEngineConfig[] = [];
    for (let i: number = 0; i < this.engines.length; i++) {
      if (this.engines[i].kind === kind) {
        out.push(this.engines[i].copy());
      }
    }
    return out;
  }

  /** 按 key 找（找不到返回 null） */
  find(engineKey: string): TtsEngineConfig | null {
    for (let i: number = 0; i < this.engines.length; i++) {
      if (this.engines[i].engineKey === engineKey) {
        return this.engines[i].copy();
      }
    }
    return null;
  }

  /** 当前选中的引擎 key */
  selectedKey(): string {
    return this.selectedEngineKey;
  }

  /**
   * 当前选中的引擎：优先用记住的那个；它被删/被停用就退到第一个启用项。
   * 返回 null = 一个可用引擎都没有（朗读页显示「先去配置」的空态）。
   */
  selected(): TtsEngineConfig | null {
    const remembered: TtsEngineConfig | null = this.find(this.selectedEngineKey);
    if (remembered !== null && remembered.enabled) {
      return remembered;
    }
    for (let i: number = 0; i < this.engines.length; i++) {
      if (this.engines[i].enabled) {
        return this.engines[i].copy();
      }
    }
    return null;
  }

  /** 记住选中的引擎（不落盘，随下次 save 一起写；只影响下拉框默认值） */
  select(engineKey: string): void {
    this.selectedEngineKey = engineKey;
  }

  /**
   * 记住选中的引擎并落盘（引擎设置页「使用」按钮调用）。
   * select() 只改内存，必须走这里才能在退出设置页、重新进入朗读页后仍然生效。
   */
  async choose(engineKey: string): Promise<boolean> {
    const target: TtsEngineConfig | null = this.find(engineKey);
    if (target === null || !target.enabled) {
      this.lastErrorText = '所选引擎不存在或已停用';
      return false;
    }
    this.select(engineKey);
    return await this.persist();
  }

  /** 最近一次错误（空串 = 正常） */
  lastError(): string {
    return this.lastErrorText;
  }

  /* ── 写 ── */

  /**
   * 新增或更新一条配置并落盘。
   * @returns 落盘成功与否（内存里一定已经更新，失败只影响下次启动）
   */
  async save(config: TtsEngineConfig): Promise<boolean> {
    const normalized: TtsEngineConfig = config.copy();
    TtsEngineStore.normalize(normalized);
    if (normalized.engineKey.length === 0) {
      normalized.engineKey = TtsEngineStore.nextEngineKey(normalized.kind, this.engines);
    }
    let replaced: boolean = false;
    for (let i: number = 0; i < this.engines.length; i++) {
      if (this.engines[i].engineKey === normalized.engineKey) {
        this.engines[i] = normalized;
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      this.engines.push(normalized);
    }
    if (!replaced || this.selectedEngineKey.length === 0) {
      // 新建引擎直接切为当前：否则内置系统引擎一直占着选中位，用户配好新引擎却用不上
      this.selectedEngineKey = normalized.engineKey;
    }
    // 配置改了 → 丢掉旧实例，下次按新配置重建（否则改 URL/音色不生效）
    this.invalidateEngine(normalized.engineKey);
    this.loaded = true;
    return await this.persist();
  }

  /** 删除一条并落盘 */
  async remove(engineKey: string): Promise<boolean> {
    const kept: TtsEngineConfig[] = [];
    for (let i: number = 0; i < this.engines.length; i++) {
      if (this.engines[i].engineKey !== engineKey) {
        kept.push(this.engines[i]);
      }
    }
    this.engines = kept;
    this.invalidateEngine(engineKey);
    if (this.selectedEngineKey === engineKey) {
      this.selectedEngineKey = '';
    }
    return await this.persist();
  }

  /**
   * 把 DB 里启用的云引擎同步成 TtsEngineStore 里的 `cloud:*` 配置。
   * 朗读页只读 store，不同步的话 CloudTtsEnginesPage 里配的引擎永远不会出现在可选列表。
   */
  async applyCloudEntities(entities: CloudTtsEngineEntity[],
    voicesByEngineId?: Map<string, string[]>): Promise<void> {
    const kept: TtsEngineConfig[] = [];
    for (let i: number = 0; i < this.engines.length; i++) {
      if (this.engines[i].kind !== TtsEngineKind.CLOUD) {
        kept.push(this.engines[i]);
      }
    }
    const nextCloud: TtsEngineConfig[] = [];
    for (let i: number = 0; i < entities.length; i++) {
      const entity: CloudTtsEngineEntity = entities[i];
      const config: TtsEngineConfig = TtsEngineConfig.fromCloudEntity(entity);
      if (voicesByEngineId !== undefined) {
        const vs: string[] | undefined = voicesByEngineId.get(entity.id);
        if (vs !== undefined && vs.length > 0) {
          config.voices = vs;
        }
      }
      nextCloud.push(config);
    }
    const next: TtsEngineConfig[] = kept.concat(nextCloud);
    let changed: boolean = next.length !== this.engines.length;
    if (!changed) {
      for (let i: number = 0; i < next.length; i++) {
        if (TtsEngineStore.configToJson(next[i]) !== TtsEngineStore.configToJson(this.engines[i])) {
          changed = true;
          break;
        }
      }
    }
    if (!changed) {
      return;
    }
    this.engines = next;
    let selectedValid: boolean = false;
    for (let i: number = 0; i < this.engines.length; i++) {
      if (this.engines[i].engineKey === this.selectedEngineKey && this.engines[i].enabled) {
        selectedValid = true;
        break;
      }
    }
    if (!selectedValid) {
      this.selectedEngineKey = '';
      for (let i: number = 0; i < this.engines.length; i++) {
        if (this.engines[i].enabled) {
          this.selectedEngineKey = this.engines[i].engineKey;
          break;
        }
      }
    }
    await this.persist();
  }

  /** 整表覆盖（导入/恢复用） */
  async replaceAll(engines: TtsEngineConfig[]): Promise<boolean> {
    this.engines = [];
    for (let i: number = 0; i < engines.length; i++) {
      const one: TtsEngineConfig = engines[i].copy();
      TtsEngineStore.normalize(one);
      if (one.engineKey.length > 0) {
        this.engines.push(one);
      }
    }
    this.loaded = true;
    return await this.persist();
  }

  /** 落盘；失败记 lastError 并返回 false（页面提示「只存在内存里」） */
  private async persist(): Promise<boolean> {
    const text: string = TtsEngineStore.toJsonText(this.engines, this.selectedEngineKey);
    try {
      await this.io.write(text);
      this.lastErrorText = '';
      return true;
    } catch (raw) {
      this.lastErrorText = '保存引擎配置失败：' + TtsEngineStore.reasonOf(raw);
      return false;
    }
  }

  /* ── 装配 ── */

  /**
   * 系统朗读引擎工厂（由 playback/ReadAloudWiring 在启动时注入）。
   *
   * 为什么用注入而不是直接 new SystemTtsEngine：
   *   本文件要能被 Node 转译跑断言（test/readaloud_store_test.js），
   *   而 SystemTtsEngine 依赖 @kit.CoreSpeechKit，Node 侧没有这个模块。
   *   把「创建」这一步挪到注入点，纯逻辑与平台依赖就分开了。
   */
  static systemEngineFactory: (() => TtsEngine) | null = null;

  /**
   * 确保内置的系统朗读引擎存在（首次启动 / 老用户升级后补齐）。
   *
   * 不放在 load() 里：load 是纯读盘，掺杂写入会让「加载失败」的语义变模糊。
   * 由 UI（朗读页 / 引擎设置页）在打开时调用一次，幂等。
   */
  async ensureSystemEngine(): Promise<TtsEngineConfig> {
    const existing: TtsEngineConfig | null = this.find(TtsEngineStore.SYSTEM_ENGINE_KEY);
    if (existing !== null) {
      return existing;
    }
    const config: TtsEngineConfig = TtsEngineConfig.createSystem();
    this.engines = this.engines.concat([config]);
    // 没有任何选中引擎时，系统引擎天然是最合适的默认值（不需要用户填任何东西）
    if (this.selectedEngineKey.length === 0) {
      this.selectedEngineKey = config.engineKey;
    }
    await this.persist();
    return config;
  }

  /** 内置系统引擎的固定 key（与 readaloud/SystemTtsEngine 的常量保持一致） */
  static readonly SYSTEM_ENGINE_KEY: string = 'system:builtin';

  /**
   * 引擎实例复用表（key = engineKey）。
   *
   * 为什么必须复用：每次 `createEngine` 都会在**系统侧**新起一个 TTS 实例，
   * 每个实例占 ArkTS worker。之前每次进播放页都新建会话 → 新引擎，
   * 旧会话又因为后台播放不释放，实例只增不减 —— 真机日志里 TTS 服务报
   * `Cannot attach current thread, reached the limit of EAWorkers`，
   * 之后就一路「系统 TTS 合成失败」。
   *
   * 全局同时只有一个活跃朗读会话，复用同一个引擎实例是安全的。
   */
  private engineCache: Map<string, TtsEngine> = new Map<string, TtsEngine>();

  /** 配置改了就把对应引擎实例丢掉，下次按新配置重建 */
  invalidateEngine(engineKey: string): void {
    this.engineCache.delete(engineKey);
  }

  /** 配置 → TtsEngine 实例（传输层按响应格式选，见 transportFormatFor） */
  createEngine(config: TtsEngineConfig): TtsEngine {
    const cached: TtsEngine | undefined = this.engineCache.get(config.engineKey);
    if (cached !== undefined) {
      return cached;
    }
    const created: TtsEngine = this.buildEngine(config);
    this.engineCache.set(config.engineKey, created);
    return created;
  }

  /** 真正 new 一个引擎（createEngine 的缓存未命中路径） */
  private buildEngine(config: TtsEngineConfig): TtsEngine {
    if (config.kind === TtsEngineKind.SYSTEM) {
      const factory: (() => TtsEngine) | null = TtsEngineStore.systemEngineFactory;
      if (factory === null) {
        throw new TtsEngineError('系统朗读', '系统引擎未初始化（未注入工厂）', 0, '', '');
      }
      return factory();
    }
    const format: TtsResponseFormat = TtsEngineStore.transportFormatFor(config);
    if (config.isCloud()) {
      return new CloudTtsEngine(config.toCloudProfile(), createTtsTransport(format));
    }
    return new HttpTtsEngine(config.toHttpProfile(), createTtsTransport(format));
  }

  /**
   * 传输层选择：决定「响应按字节读」还是「按文本读」。
   *
   *   · HTTP 源：AUTO / RAW 走 BinaryTtsTransport（AUTO 需要拿到字节与 contentType 才能判），
   *     BASE64_JSON 走 TextTtsTransport。
   *   · 云端：OpenAI / Azure 回裸音频（按字节读）；其余厂商把音频塞在 JSON 的 base64 里
   *     （按文本读）。读错方向会得到一堆乱码字节 —— 这是实测会坏的地方，
   *     也是 `HttpTtsTransport.ets` 文件头强调「两个 transport」的原因。
   */
  static transportFormatFor(config: TtsEngineConfig): TtsResponseFormat {
    if (!config.isCloud()) {
      return config.responseFormat;
    }
    const rawAudio: boolean = config.provider === CloudTtsProvider.OPENAI_SPEECH
      || config.provider === CloudTtsProvider.AZURE_SPEECH;
    return rawAudio ? TtsResponseFormat.RAW : TtsResponseFormat.BASE64_JSON;
  }

  /**
   * 用一条短句试合成，验证配置是否真的能用。
   *
   * 注意：这里**不写缓存**（缓存要 bookUrl/章节/句序，测试合成不属于任何书），
   * 也不改控制器状态 —— 只是「发一次请求看看能不能拿到音频」。
   */
  async testConfig(config: TtsEngineConfig): Promise<TtsEngineTestResult> {
    const problems: string[] = TtsEngineStore.validate(config);
    if (problems.length > 0) {
      return TtsEngineTestResult.failure(problems[0], 0);
    }
    const startedAt: number = Date.now();
    const engine: TtsEngine = this.createEngine(config);
    const voice: string = config.voices.length > 0 ? config.voices[0] : '';
    const speed: number = TtsEngineStore.midSpeed(config);
    try {
      const audio: ArrayBuffer = await engine.synthesize(TTS_TEST_SENTENCE, voice, speed);
      const elapsed: number = Date.now() - startedAt;
      if (audio.byteLength === 0) {
        return TtsEngineTestResult.failure('配置可用但返回了空音频（引擎没有报错，值得可疑）', elapsed);
      }
      return TtsEngineTestResult.success(audio.byteLength, elapsed);
    } catch (raw) {
      const elapsed: number = Date.now() - startedAt;
      return TtsEngineTestResult.failure(TtsEngineStore.describeError(raw, config), elapsed);
    }
  }

  /* ── 校验 ── */

  /**
   * 校验配置，返回问题列表（空数组 = 可用）。
   * 与 `HttpTtsEngine.prepareRequest` 的前置检查保持一致 —— 提前在设置页拦下来，
   * 用户就不用「保存成功 → 朗读时才报错」。
   */
  static validate(config: TtsEngineConfig): string[] {
    const problems: string[] = [];
    if (config.name.trim().length === 0) {
      problems.push('名称不能为空');
    }
    if (config.kind === TtsEngineKind.SYSTEM) {
      // 系统朗读引擎不需要 url / key；音色编号非法时给个提示即可
      if (config.person <= 0) {
        problems.push('系统音色编号必须是正整数');
      }
    } else if (config.isCloud()) {
      if (config.baseUrl.trim().length === 0) {
        problems.push('baseUrl 不能为空（例：https://api.openai.com/v1）');
      }
      if (config.apiKey.trim().length === 0) {
        problems.push('API Key 不能为空');
      }
    } else {
      if (config.urlTemplate.trim().length === 0) {
        problems.push('url 模板不能为空');
      } else if (!TtsTemplate.containsTextPlaceholder(config.urlTemplate)
        && !TtsTemplate.containsTextPlaceholder(config.bodyTemplate)) {
        problems.push('url 或 body 模板里必须有一个 ' + TTS_PLACEHOLDER_TEXT
          + '（或 ' + TTS_PLACEHOLDER_TEXT_ENCODED + ' / '
          + TTS_PLACEHOLDER_TEXT_DOUBLE_ENCODED + '）占位符');
      }
      if (!TtsEngineStore.isKnownMethod(config.method)) {
        problems.push('请求方法只能是 GET / POST / PUT / DELETE');
      }
      if (config.headerText.trim().length > 0) {
        try {
          TtsTemplate.parseHeader(config.headerText, config.name);
        } catch (raw) {
          problems.push('header 解析失败：' + TtsEngineStore.describeError(raw, config));
        }
      }
    }
    if (config.speedMin <= 0 || config.speedMax <= 0) {
      problems.push('语速范围必须是正数（倍速）');
    } else if (config.speedMin >= config.speedMax) {
      problems.push('语速范围下限必须小于上限');
    }
    const voices: string[] = TtsEngineStore.parseVoices(TtsEngineStore.voicesToText(config.voices));
    if (voices.length !== config.voices.length) {
      problems.push('语音列表里有空项');
    }
    return problems;
  }

  /** 就地把配置清洗成可存盘的形态（trim / 去空项 / 夹取语速） */
  static normalize(config: TtsEngineConfig): void {
    config.name = config.name.trim();
    config.engineKey = config.engineKey.trim();
    config.urlTemplate = config.urlTemplate.trim();
    config.method = TtsEngineStore.normalizeMethod(config.method);
    config.baseUrl = config.baseUrl.trim();
    config.apiKey = config.apiKey.trim();
    config.model = config.model.trim();
    config.audioFormat = config.audioFormat.trim().length > 0 ? config.audioFormat.trim() : 'mp3';
    config.language = config.language.trim().length > 0 ? config.language.trim() : 'zh-CN';
    config.contentType = config.contentType.trim();
    config.audioJsonField = config.audioJsonField.trim().length > 0 ? config.audioJsonField.trim() : 'data';
    config.sourceSpeed = TtsTemplate.clamp(Math.round(config.sourceSpeed),
      TTS_SOURCE_SPEED_MIN, TTS_SOURCE_SPEED_MAX);
    const voices: string[] = TtsEngineStore.parseVoices(TtsEngineStore.voicesToText(config.voices));
    config.voices = voices;
    config.speedMin = TtsTemplate.clamp(config.speedMin, SPEED_MULTIPLIER_MIN, SPEED_MULTIPLIER_MAX);
    config.speedMax = TtsTemplate.clamp(config.speedMax, SPEED_MULTIPLIER_MIN, SPEED_MULTIPLIER_MAX);
    if (config.speedMin >= config.speedMax) {
      const mid: number = TtsEngineStore.midSpeed(config);
      config.speedMin = TtsTemplate.clamp(mid - 0.2, SPEED_MULTIPLIER_MIN, SPEED_MULTIPLIER_MAX);
      config.speedMax = TtsTemplate.clamp(mid + 0.2, SPEED_MULTIPLIER_MIN, SPEED_MULTIPLIER_MAX);
      if (config.speedMin >= config.speedMax) {
        config.speedMin = SPEED_MULTIPLIER_MIN;
        config.speedMax = SPEED_MULTIPLIER_MAX;
      }
    }
  }

  /** 请求方法归一（未知一律 GET） */
  static normalizeMethod(method: string): string {
    const upper: string = method.trim().toUpperCase();
    return TtsEngineStore.isKnownMethod(upper) ? upper : 'GET';
  }

  /** 是否是引擎层认识的方法（与 HttpTtsTransport.toHttpMethod 的覆盖范围一致） */
  static isKnownMethod(method: string): boolean {
    const upper: string = method.trim().toUpperCase();
    return upper === 'GET' || upper === 'POST' || upper === 'PUT' || upper === 'DELETE';
  }

  /** 语速范围中点（测试合成用，也用于兜底修正） */
  static midSpeed(config: TtsEngineConfig): number {
    const min: number = config.speedMin > 0 ? config.speedMin : SPEED_MULTIPLIER_MIN;
    const max: number = config.speedMax > min ? config.speedMax : min + 0.4;
    return Math.round((min + max) / 2 * 10) / 10;
  }

  /** 倍速 → 一位小数文本（`0.8` / `1.5`） */
  static formatSpeed(speed: number): string {
    return TtsTemplate.formatMultiplier(speed);
  }

  /**
   * 语音列表文本 → 数组。
   * 分隔符认逗号（中英文）、分号、换行 —— 用户从文档里抄语音名时格式很随意。
   */
  static parseVoices(text: string): string[] {
    const out: string[] = [];
    if (text === null || text === undefined || text.trim().length === 0) {
      return out;
    }
    let current: string = '';
    for (let i: number = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      const isSeparator: boolean = ch === ',' || ch === '，' || ch === ';' || ch === '；'
        || ch === '\n' || ch === '\r' || ch === '\t';
      if (isSeparator) {
        const piece: string = current.trim();
        if (piece.length > 0) {
          out.push(piece);
        }
        current = '';
        continue;
      }
      current += ch;
    }
    const last: string = current.trim();
    if (last.length > 0) {
      out.push(last);
    }
    return out;
  }

  /** 数组 → 逗号文本（编辑框回显） */
  static voicesToText(voices: string[]): string {
    let out: string = '';
    for (let i: number = 0; i < voices.length; i++) {
      const one: string = voices[i].trim();
      if (one.length === 0) {
        continue;
      }
      out += (out.length > 0 ? ', ' : '') + one;
    }
    return out;
  }

  /**
   * 生成一个新的引擎 key（`httpTts:3` / `cloud:1`），保证不与现有冲突。
   * 前缀直接取 `core/HttpTTS.ets` / `core/CloudTtsEngineEntity.ets` 的常量，
   * 免得两处各写一份字面量后悄悄漂移（key 进朗读缓存，漂移会让缓存永远命中不到）。
   */
  static nextEngineKey(kind: TtsEngineKind, existing: TtsEngineConfig[]): string {
    const prefix: string = kind === TtsEngineKind.CLOUD ? CLOUD_TTS_KEY_PREFIX : HTTP_TTS_KEY_PREFIX;
    let max: number = 0;
    for (let i: number = 0; i < existing.length; i++) {
      const key: string = existing[i].engineKey;
      if (key.indexOf(prefix) !== 0) {
        continue;
      }
      const tail: string = key.substring(prefix.length);
      const value: number = Number.parseInt(tail, 10);
      if (!Number.isNaN(value) && value > max) {
        max = value;
      }
    }
    return prefix + `${max + 1}`;
  }

  /** `httpTts:12` → 12（HttpTTS.id 是 number；解析不出时返回 0 = 未入库） */
  static numericIdOf(engineKey: string, prefix: string): number {
    if (engineKey.indexOf(prefix) !== 0) {
      return 0;
    }
    const parsed: number = Number.parseInt(engineKey.substring(prefix.length), 10);
    return Number.isNaN(parsed) ? 0 : parsed;
  }

  /** `cloud:abc` → 'abc'（CloudTtsEngineEntity.id 是 string） */
  static textIdOf(engineKey: string, prefix: string): string {
    if (engineKey.indexOf(prefix) !== 0) {
      return engineKey;
    }
    return engineKey.substring(prefix.length);
  }

  /* ── 序列化 ── */

  /** 内存 → 落盘 JSON（字段顺序固定，便于 diff 与断言） */
  static toJsonText(engines: TtsEngineConfig[], selectedKey: string): string {
    let out: string = '{"version":' + `${TTS_ENGINE_STORE_VERSION}`;
    out += ',"selected":' + TtsTemplate.jsonString(selectedKey);
    out += ',"engines":[';
    for (let i: number = 0; i < engines.length; i++) {
      if (i > 0) {
        out += ',';
      }
      out += TtsEngineStore.configToJson(engines[i]);
    }
    out += ']}';
    return out;
  }

  /** 单条配置 → JSON 片段 */
  static configToJson(config: TtsEngineConfig): string {
    let out: string = '{';
    out += '"engineKey":' + TtsTemplate.jsonString(config.engineKey);
    out += ',"name":' + TtsTemplate.jsonString(config.name);
    out += ',"kind":' + TtsTemplate.jsonString(config.kind);
    out += ',"enabled":' + (config.enabled ? 'true' : 'false');
    out += ',"urlTemplate":' + TtsTemplate.jsonString(config.urlTemplate);
    out += ',"method":' + TtsTemplate.jsonString(config.method);
    out += ',"headerText":' + TtsTemplate.jsonString(config.headerText);
    out += ',"bodyTemplate":' + TtsTemplate.jsonString(config.bodyTemplate);
    out += ',"contentType":' + TtsTemplate.jsonString(config.contentType);
    out += ',"responseFormat":' + TtsTemplate.jsonString(config.responseFormat);
    out += ',"audioJsonField":' + TtsTemplate.jsonString(config.audioJsonField);
    out += ',"sourceSpeed":' + `${config.sourceSpeed}`;
    out += ',"provider":' + TtsTemplate.jsonString(config.provider);
    out += ',"baseUrl":' + TtsTemplate.jsonString(config.baseUrl);
    out += ',"apiKey":' + TtsTemplate.jsonString(config.apiKey);
    out += ',"secretKey":' + TtsTemplate.jsonString(config.secretKey);
    out += ',"region":' + TtsTemplate.jsonString(config.region);
    out += ',"appId":' + TtsTemplate.jsonString(config.appId);
    out += ',"model":' + TtsTemplate.jsonString(config.model);
    out += ',"audioFormat":' + TtsTemplate.jsonString(config.audioFormat);
    out += ',"language":' + TtsTemplate.jsonString(config.language);
    out += ',"voices":[';
    for (let i: number = 0; i < config.voices.length; i++) {
      if (i > 0) {
        out += ',';
      }
      out += TtsTemplate.jsonString(config.voices[i]);
    }
    out += ']';
    out += ',"speedMin":' + TtsEngineStore.formatSpeed(config.speedMin);
    out += ',"speedMax":' + TtsEngineStore.formatSpeed(config.speedMax);
    out += ',"person":' + `${config.person}`;
    out += '}';
    return out;
  }

  /** JSON 记录 → 配置（缺字段一律用默认值，坏数据不能让设置页打不开） */
  static configFromRecord(record: Record<string, ESObject>): TtsEngineConfig {
    const config: TtsEngineConfig = new TtsEngineConfig();
    config.engineKey = JsonUtils.getString(record, 'engineKey', '');
    config.name = JsonUtils.getString(record, 'name', '未命名引擎');
    config.kind = TtsEngineStore.kindOf(JsonUtils.getString(record, 'kind', TtsEngineKind.HTTP));
    config.enabled = JsonUtils.getBoolean(record, 'enabled', true);
    config.urlTemplate = JsonUtils.getString(record, 'urlTemplate', '');
    config.method = TtsEngineStore.normalizeMethod(JsonUtils.getString(record, 'method', 'GET'));
    config.headerText = JsonUtils.getString(record, 'headerText', '');
    config.bodyTemplate = JsonUtils.getString(record, 'bodyTemplate', '');
    config.contentType = JsonUtils.getString(record, 'contentType', '');
    config.responseFormat = TtsEngineStore.responseFormatOf(
      JsonUtils.getString(record, 'responseFormat', TtsResponseFormat.AUTO));
    config.audioJsonField = JsonUtils.getString(record, 'audioJsonField', 'data');
    config.sourceSpeed = JsonUtils.getInt(record, 'sourceSpeed', TTS_SOURCE_SPEED_DEFAULT);
    config.provider = TtsEngineStore.providerOf(
      JsonUtils.getString(record, 'provider', CloudTtsProvider.OPENAI_SPEECH));
    config.baseUrl = JsonUtils.getString(record, 'baseUrl', '');
    config.apiKey = JsonUtils.getString(record, 'apiKey', '');
    config.secretKey = JsonUtils.getString(record, 'secretKey', '');
    config.region = JsonUtils.getString(record, 'region', '');
    config.appId = JsonUtils.getString(record, 'appId', '');
    config.model = JsonUtils.getString(record, 'model', '');
    config.audioFormat = JsonUtils.getString(record, 'audioFormat', 'mp3');
    config.language = JsonUtils.getString(record, 'language', 'zh-CN');
    config.voices = JsonUtils.getStringListAt(record, 'voices');
    config.speedMin = JsonUtils.getFloat(record, 'speedMin', 0.8);
    config.speedMax = JsonUtils.getFloat(record, 'speedMax', 2.0);
    config.person = JsonUtils.getInt(record, 'person', 13);
    return config;
  }

  /** 字符串 → 引擎种类（未知按 HTTP） */
  static kindOf(text: string): TtsEngineKind {
    if (text === TtsEngineKind.CLOUD) {
      return TtsEngineKind.CLOUD;
    }
    if (text === TtsEngineKind.SYSTEM) {
      return TtsEngineKind.SYSTEM;
    }
    return TtsEngineKind.HTTP;
  }

  /** 字符串 → 响应格式（未知按 AUTO） */
  static responseFormatOf(text: string): TtsResponseFormat {
    if (text === TtsResponseFormat.RAW) {
      return TtsResponseFormat.RAW;
    }
    if (text === TtsResponseFormat.BASE64_JSON) {
      return TtsResponseFormat.BASE64_JSON;
    }
    return TtsResponseFormat.AUTO;
  }

  /** 字符串 → 云端厂商（未知按 OpenAI 兼容） */
  static providerOf(text: string): CloudTtsProvider {
    const providers: CloudTtsProvider[] = allCloudProviders();
    for (let i: number = 0; i < providers.length; i++) {
      if (providers[i] === text) {
        return providers[i];
      }
    }
    return CloudTtsProvider.OPENAI_SPEECH;
  }

  /* ── 错误文案 / 脱敏 ── */

  /**
   * 引擎异常 → 可直接展示的一句话（带引擎名 + 状态码，正文与密钥已抹掉）。
   * 与 `ReadAloudController.describeError` 的口径一致，但多做一步 sanitize。
   */
  static describeError(raw: ESObject, config: TtsEngineConfig | null): string {
    let message: string = '';
    if (raw === null || raw === undefined) {
      return '未知错误';
    }
    const engineError: TtsEngineError = raw as TtsEngineError;
    if (engineError.engineName !== undefined && engineError.engineName.length > 0
      && engineError.statusCode !== undefined) {
      const detail: string = engineError.detail !== undefined && engineError.detail.length > 0
        ? '（' + engineError.detail + '）' : '';
      message = engineError.engineName + ' 合成失败：HTTP ' + `${engineError.statusCode}` + detail;
      if (engineError.statusCode === 0) {
        message = engineError.engineName + ' 合成失败：' + engineError.message + detail;
      }
    } else {
      message = TtsEngineStore.reasonOf(raw);
    }
    return TtsEngineStore.sanitize(message, config);
  }

  /**
   * 脱敏：抹密钥 → 砍 url 查询串 → 折叠空白 → 超长截断。
   * 顺序有讲究：先抹密钥（它可能出现在 url 里），再砍查询串，最后才截断。
   */
  static sanitize(text: string, config: TtsEngineConfig | null): string {
    let out: string = text === null || text === undefined ? '' : text;
    if (config !== null) {
      out = TtsEngineStore.maskSecret(out, config.apiKey);
    }
    out = TtsEngineStore.stripUrlQueries(out);
    out = TtsEngineStore.maskLongTokens(out);
    out = TtsEngineStore.shortenDetail(out);
    out = TtsEngineStore.collapseWhitespace(out);
    if (out.length > TTS_ERROR_MAX_CHARS) {
      out = out.substring(0, TTS_ERROR_MAX_CHARS) + '…';
    }
    return out;
  }

  /**
   * 括号里的「响应片段」过长就整段省略。
   *
   * 为什么单独一条规则：`TtsEngineError.detail` 里放的是响应正文的前 120 字符 ——
   * 短的时候它恰好是最有用的信息（`invalid api key` / `quota exceeded`），
   * 长的时候它往往是**回显的用户正文或 base64**，不该出现在界面上让人截图带出去。
   * 阈值取 80：够放一句英文错误，放不下整段正文。
   */
  static shortenDetail(text: string): string {
    let out: string = '';
    let i: number = 0;
    while (i < text.length) {
      const open: number = text.indexOf('（', i);
      if (open < 0) {
        out += text.substring(i);
        break;
      }
      const close: number = text.indexOf('）', open + 1);
      if (close < 0) {
        out += text.substring(i);
        break;
      }
      out += text.substring(i, open);
      const inner: string = text.substring(open + 1, close);
      out += inner.length > TTS_ERROR_DETAIL_MAX_CHARS ? '（响应片段已省略）' : '（' + inner + '）';
      i = close + 1;
    }
    return out;
  }

  /** 把已知密钥替换成 \*\*\*（太短的不当密钥，避免把正常词抹掉） */
  static maskSecret(text: string, secret: string): string {
    const key: string = secret === null || secret === undefined ? '' : secret.trim();
    if (key.length < SECRET_MIN_LENGTH) {
      return text;
    }
    return TtsTemplate.replaceAll(text, key, '***');
  }

  /**
   * 砍掉 url 的查询串：`{{speakText}}` 会把整段正文拼进 url，
   * 错误信息里带出来等于把用户正文泄到日志/截图里。
   * 只保留 `scheme://host/path`，后面接 `?…` 的部分整段丢掉。
   */
  static stripUrlQueries(text: string): string {
    let out: string = '';
    let i: number = 0;
    while (i < text.length) {
      const schemeAt: number = text.indexOf('://', i);
      if (schemeAt < 0) {
        out += text.substring(i);
        break;
      }
      // scheme 起点回退到最近的空白之前
      let start: number = schemeAt;
      while (start > i && !TtsEngineStore.isSpace(text.charAt(start - 1))) {
        start--;
      }
      out += text.substring(i, start);
      // 找 url 的终点：空白 或 问号
      let end: number = schemeAt + 3;
      let queryAt: number = -1;
      while (end < text.length && !TtsEngineStore.isSpace(text.charAt(end))) {
        if (queryAt < 0 && text.charAt(end) === '?') {
          queryAt = end;
        }
        end++;
      }
      if (queryAt >= 0) {
        out += text.substring(start, queryAt) + '?…';
      } else {
        out += text.substring(start, end);
      }
      i = end;
    }
    return out;
  }

  /** 连续 32+ 个 token 字符（base64 音频、JWT、长密钥）一律抹掉 */
  static maskLongTokens(text: string): string {
    let out: string = '';
    let run: number = 0;
    for (let i: number = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if (TtsEngineStore.isTokenChar(ch)) {
        run++;
        continue;
      }
      if (run >= TOKEN_MIN_LENGTH) {
        out += '***';
      } else if (run > 0) {
        out += text.substring(i - run, i);
      }
      run = 0;
      out += ch;
    }
    // 收尾：文本以 token 字符结束时没有「下一个非 token 字符」来触发上面那一段
    if (run >= TOKEN_MIN_LENGTH) {
      out += '***';
    } else if (run > 0) {
      out += text.substring(text.length - run);
    }
    return out;
  }

  /** 是否 token 字符（base64 字母表 + url 安全变体 + . 与 ~） */
  static isTokenChar(ch: string): boolean {
    if (ch.length !== 1) {
      return false;
    }
    const code: number = ch.charCodeAt(0);
    const digit: boolean = code >= 0x30 && code <= 0x39;
    const upper: boolean = code >= 0x41 && code <= 0x5a;
    const lower: boolean = code >= 0x61 && code <= 0x7a;
    return digit || upper || lower || ch === '+' || ch === '/' || ch === '=' || ch === '_'
      || ch === '-' || ch === '.';
  }

  /** 空白折叠（换行 → 空格，连续空白压成一个） */
  static collapseWhitespace(text: string): string {
    let out: string = '';
    let lastSpace: boolean = false;
    for (let i: number = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      const space: boolean = TtsEngineStore.isSpace(ch);
      if (space) {
        if (!lastSpace && out.length > 0) {
          out += ' ';
        }
        lastSpace = true;
        continue;
      }
      out += ch;
      lastSpace = false;
    }
    return out.trim();
  }

  /** 空白判定（含全角空格） */
  static isSpace(ch: string): boolean {
    return ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r' || ch === '\u3000';
  }

  /** 异常 → 原始 message（未脱敏；对外一律走 describeError） */
  static reasonOf(raw: ESObject): string {
    if (raw === null || raw === undefined) {
      return '未知错误';
    }
    const err: Error = raw as Error;
    if (err !== undefined && err !== null && err.message !== undefined && err.message.length > 0) {
      return err.message;
    }
    return `${raw}`;
  }
}
