/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/ReadAloudSpeech.kt（4012 字节）
 *
 * 上游这一个文件里定义了 **4 张表**，本文件 1:1 复刻（一个文件 = 一组同源实体，
 * 拆成 4 个 .ets 反而让「章节切分要同时查 analysis + segment」的调用方多 import 两次）：
 *   1. ReadAloudSpeech        → read_aloud_voices          音色目录（DDL: SQL_CREATE_READ_ALOUD_VOICE）
 *   2. BookVoiceBinding       → book_voice_bindings        书/角色 → 音色 的绑定（SQL_CREATE_BOOK_VOICE_BINDING）
 *   3. ChapterSpeechAnalysis  → chapter_speech_analysis    一章的切分任务与状态（SQL_CREATE_CHAPTER_SPEECH_ANALYSIS）
 *   4. ChapterSpeechSegment   → chapter_speech_segments    切分出来的朗读单元（SQL_CREATE_CHAPTER_SPEECH_SEGMENT）
 * 主类命名：上游类名叫 ReadAloudVoiceEntity，本工程按文件名交付，主类用 ReadAloudSpeech。
 *
 * 差异（4 个类共同遵守）：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · 主键 id 上游是 **String**（不是自增 number），这里保持 string（schema 里也是 TEXT）
 *   · Long → number（毫秒时间戳在 double 安全整数范围内）；Float → number
 *   · Boolean → boolean（SQLite 侧 INTEGER 0/1，fromJson 两种都认）
 *   · `characterId: String? = null` → string（'' = null，未归到具体角色）
 *   · traitsJson / emotionCatalogJson 是 JSON **数组串**（默认 '[]'）：本层承载 + 提供
 *     `traits()` / `emotions()` 两个只读解析，解析失败返回空数组（脏数据不该让朗读崩）
 *   · 上游 ENGINE_* / MANAGED_BY_* / SUBJECT_* / SOURCE_* 常量全部搬成导出常量，
 *     取值逐字对齐（engineType 与 readaloud/TtsEngine.ets 的 TtsEngineKind 同值）
 *
 * 与 readaloud/ 层的关系：
 *   · SpeechCache 的 key = 书 + 章 + 段 + **引擎 + 音色 + 倍速** + 正文签名，
 *     其中「音色」就是本表 ReadAloudSpeech.id；换音色即换 key，不会命中旧音频。
 *   · ReadAloudController.setConfig() 要的是 bookUrl / engineKey / voice / speed，
 *     前两个来自 Book / HttpTTS / CloudTtsEngineEntity，voice 来自本表的 id。
 *
 * 本文件零 import。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/** 音色的引擎种类；与 readaloud/TtsEngine.ets 的 TtsEngineKind 取值逐字一致（存量数据直接对齐） */
export const READ_ALOUD_ENGINE_SYSTEM: string = 'system';
export const READ_ALOUD_ENGINE_HTTP: string = 'http';
export const READ_ALOUD_ENGINE_CLOUD: string = 'cloud_tts';

/** 音色由谁管理：用户手工加 / 已配置引擎同步 / httpTTS 源自带目录 */
export const READ_ALOUD_MANAGED_BY_USER: string = 'user';
export const READ_ALOUD_MANAGED_BY_CONFIGURED_TTS: string = 'configured_tts';
/**
 * 源自带目录（从 httpTTS 源的 speakersJson / emotionsJson 导入）。
 * 单独一个取值是为了不和 configured_tts 混在同一次回收里 ——
 * 后者每次同步都以「当前引擎列表」为全集，会把源目录行整批删掉。
 */
export const READ_ALOUD_MANAGED_BY_HTTP_SOURCE_CATALOG: string = 'http_source_catalog';

/** 绑定对象种类（BookVoiceBinding.subjectType） */
export const VOICE_SUBJECT_CHARACTER: string = 'character';
export const VOICE_SUBJECT_NARRATOR: string = 'narrator';
export const VOICE_SUBJECT_UNKNOWN_MALE: string = 'unknown_male';
export const VOICE_SUBJECT_UNKNOWN_FEMALE: string = 'unknown_female';
export const VOICE_SUBJECT_MALE_LEAD: string = 'male_lead';
export const VOICE_SUBJECT_FEMALE_LEAD: string = 'female_lead';
export const VOICE_SUBJECT_MALE_SUPPORTING: string = 'male_supporting';
export const VOICE_SUBJECT_FEMALE_SUPPORTING: string = 'female_supporting';
export const VOICE_SUBJECT_UNKNOWN: string = 'unknown';

/** 绑定的来源（BookVoiceBinding.source） */
export const VOICE_BINDING_SOURCE_USER: string = 'user';
export const VOICE_BINDING_SOURCE_AUTO: string = 'auto';
export const VOICE_BINDING_SOURCE_IMPORT: string = 'import';

/** 切分任务状态（ChapterSpeechAnalysis.status） */
export const SPEECH_ANALYSIS_STATUS_PENDING: string = 'pending';
export const SPEECH_ANALYSIS_STATUS_RUNNING: string = 'running';
export const SPEECH_ANALYSIS_STATUS_DONE: string = 'done';
export const SPEECH_ANALYSIS_STATUS_ERROR: string = 'error';

/** 朗读单元的文本来源（ChapterSpeechSegment.source） */
export const SPEECH_SEGMENT_SOURCE_DIALOGUE: string = 'dialogue';
export const SPEECH_SEGMENT_SOURCE_NARRATION: string = 'narration';
export const SPEECH_SEGMENT_SOURCE_REGEX_CAST: string = 'regex_cast';

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v: ESObject = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取数值字段（Int / Long）；缺失/类型不符 → def（整数字段四舍五入，避免 3.999 → 3 的段错位） */
function readInt(o: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = o[key];
  return typeof v === 'number' ? Math.round(v as number) : def;
}

/** 取浮点字段（Float）；缺失/类型不符 → def */
function readFloat(o: Record<string, ESObject>, key: string, def: number): number {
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

/** JSON 字符串数组 → string[]；空串/脏 JSON/非数组一律空数组 */
function readJsonStringArray(text: string): string[] {
  const out: string[] = [];
  if (text.trim().length === 0) {
    return out;
  }
  try {
    const parsed: ESObject = JSON.parse(text) as ESObject;
    if (!Array.isArray(parsed)) {
      return out;
    }
    const items: ESObject[] = parsed as ESObject[];
    for (let i: number = 0; i < items.length; i++) {
      const item: ESObject = items[i];
      if (typeof item === 'string') {
        out.push(item as string);
      }
    }
  } catch (e) {
    return out;
  }
  return out;
}

/* ══════════════════════════ 1. 音色目录 ══════════════════════════ */

/**
 * 一个可朗读的音色（read_aloud_voices 行）。
 *
 * 身份三元组 (engineType, engineId, speakerId) 在 schema 里是唯一索引：同一个引擎的同一个
 * speaker 只能有一行。displayName 给用户看，speakerId 给引擎用（云端就是 voice name）。
 */
export class ReadAloudSpeech {
  /** 主键（上游 String）：分配角色、绑定表都按它引用 */
  id: string = '';

  /**
   * 引擎种类，取值见 READ_ALOUD_ENGINE_*（与 TtsEngineKind 同值，进缓存 key 的引擎段）。
   * 默认 http（最常见的源）；写入时必须按实际引擎赋值 —— 默认值只是让无参构造可用，
   * 它会让「系统 TTS 音色」被误记成 http 源音色。
   */
  engineType: string = READ_ALOUD_ENGINE_HTTP;

  /** 引擎 id：httpTTS 源用 HttpTTS.id，云端引擎用 CloudTtsEngineEntity.id，系统 TTS 留空 */
  engineId: string = '';

  /** 引擎侧的音色标识（speaker / voice name）；系统 TTS 留空表示用默认音色 */
  speakerId: string = '';

  /** 展示名（列表里给人看的那一行） */
  displayName: string = '';

  /** 音色特征（JSON 数组串，默认 '[]'）：音高/年龄/性别等标签，只用于筛选与展示 */
  traitsJson: string = '[]';

  /** 情绪目录（JSON 数组串，默认 '[]'）：引擎支持的情绪/风格标识，SSML 的 style 取值来源 */
  emotionCatalogJson: string = '[]';

  /** 由谁维护，取值见 READ_ALOUD_MANAGED_BY_*（决定同步时能不能删这一行） */
  managedBy: string = READ_ALOUD_MANAGED_BY_USER;

  /** 是否启用（停用 = 不进候选清单，行保留） */
  enabled: boolean = true;

  /** 引擎是否报告可用（false = 引擎列表里已经没有这个音色，只保留历史引用） */
  available: boolean = true;

  /**
   * 用户主动排除：源自带的目录里不想用的那些音色。
   *
   * 不是删除 —— 行必须留着，否则下次导入同一个源，同步逻辑会把它当新音色重新插回来。
   */
  excluded: boolean = false;

  /** 目录版本号（源自带目录同步时自增，缓存/切分据此判断要不要重算） */
  revision: number = 0;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 能不能被选来朗读：启用 + 引擎报告可用 + 用户没排除 */
  isUsable(): boolean {
    return this.enabled && this.available && !this.excluded;
  }

  /** 唯一索引对应的身份键 `engineType|engineId|speakerId`（导入去重用） */
  identityKey(): string {
    return `${this.engineType}|${this.engineId}|${this.speakerId}`;
  }

  /** 音色特征标签；脏 JSON → 空数组 */
  traits(): string[] {
    return readJsonStringArray(this.traitsJson);
  }

  /** 情绪目录；脏 JSON → 空数组（此时按「不支持情绪」处理，正文照样念） */
  emotions(): string[] {
    return readJsonStringArray(this.emotionCatalogJson);
  }

  /** 该音色是否支持某个情绪（情绪目录为空时恒 false） */
  supportsEmotion(emotion: string): boolean {
    const list: string[] = this.emotions();
    for (let i: number = 0; i < list.length; i++) {
      if (list[i] === emotion) {
        return true;
      }
    }
    return false;
  }

  /** 内容变了就 bump：revision+1 并刷新 updatedAt（同步/编辑后都要调，否则缓存看不出变化） */
  bumpRevision(now: number): void {
    this.revision += 1;
    this.updatedAt = now;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): ReadAloudSpeech {
    const r: ReadAloudSpeech = new ReadAloudSpeech();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.id = readStr(o, 'id', r.id);
      r.engineType = readStr(o, 'engineType', r.engineType);
      r.engineId = readStr(o, 'engineId', r.engineId);
      r.speakerId = readStr(o, 'speakerId', r.speakerId);
      r.displayName = readStr(o, 'displayName', r.displayName);
      r.traitsJson = readStr(o, 'traitsJson', r.traitsJson);
      r.emotionCatalogJson = readStr(o, 'emotionCatalogJson', r.emotionCatalogJson);
      r.managedBy = readStr(o, 'managedBy', r.managedBy);
      r.enabled = readBool(o, 'enabled', r.enabled);
      r.available = readBool(o, 'available', r.available);
      r.excluded = readBool(o, 'excluded', r.excluded);
      r.revision = readInt(o, 'revision', r.revision);
      r.createdAt = readInt(o, 'createdAt', r.createdAt);
      r.updatedAt = readInt(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new ReadAloudSpeech();
    }
    return r;
  }

  /** 序列化（键顺序 = 字段声明顺序，全部原始值） */
  toJson(): string {
    return JSON.stringify(this);
  }
}

/* ══════════════════════════ 2. 书/角色 → 音色 绑定 ══════════════════════════ */

/**
 * 一本书里「谁用哪个音色」的绑定（book_voice_bindings 行）。
 *
 * 主键三元组 (bookUrl, subjectType, subjectId)：subjectType = character 时 subjectId 是角色 id，
 * narrator/unknown_* 这类全局角色 subjectId 用固定串。locked = 用户手动定过，AI 不许覆盖。
 */
export class BookVoiceBinding {
  /** 书 URL */
  bookUrl: string = '';

  /** 绑定对象种类，取值见 VOICE_SUBJECT_* */
  subjectType: string = VOICE_SUBJECT_NARRATOR;

  /** 对象 id（角色 id / 固定串） */
  subjectId: string = '';

  /** 音色 id（ReadAloudSpeech.id），'' = 未绑定 */
  voiceId: string = '';

  /** 用户手工锁定：锁定后自动分配不许改这一条 */
  locked: boolean = false;

  /** 绑定来源，取值见 VOICE_BINDING_SOURCE_* */
  source: string = VOICE_BINDING_SOURCE_USER;

  /** 置信度 0..1（自动分配时的打分，用户手动填的一律 1） */
  confidence: number = 1;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 主键键串 `bookUrl|subjectType|subjectId`（日志/去重用） */
  identityKey(): string {
    return `${this.bookUrl}|${this.subjectType}|${this.subjectId}`;
  }

  /** 是否可以绑定音色（未绑定 + 非用户锁定 → 自动分配可以填；已锁定的要用户解） */
  isAutoAssignable(): boolean {
    return !this.locked && this.voiceId.trim().length === 0;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): BookVoiceBinding {
    const r: BookVoiceBinding = new BookVoiceBinding();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.bookUrl = readStr(o, 'bookUrl', r.bookUrl);
      r.subjectType = readStr(o, 'subjectType', r.subjectType);
      r.subjectId = readStr(o, 'subjectId', r.subjectId);
      r.voiceId = readStr(o, 'voiceId', r.voiceId);
      r.locked = readBool(o, 'locked', r.locked);
      r.source = readStr(o, 'source', r.source);
      r.confidence = readFloat(o, 'confidence', r.confidence);
      r.createdAt = readInt(o, 'createdAt', r.createdAt);
      r.updatedAt = readInt(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new BookVoiceBinding();
    }
    return r;
  }

  /** 序列化 */
  toJson(): string {
    return JSON.stringify(this);
  }
}

/* ══════════════════════════ 3. 一章的切分任务 ══════════════════════════ */

/**
 * 一章的「切分任务」（chapter_speech_analysis 行）：正文 → 朗读单元 的一次计算记录。
 *
 * 唯一索引 (bookUrl, chapterIndex, contentHash, resolverVersion)：正文变了或切分器版本变了
 * 就是一条新记录，旧的留着（userLocked 的段还得从旧记录里捞），所以这里不是原地更新。
 */
export class ChapterSpeechAnalysis {
  /** 主键（String） */
  id: string = '';

  /** 书 URL */
  bookUrl: string = '';

  /** 章节序号（0 起，与 books 的章节列表一致） */
  chapterIndex: number = 0;

  /** 正文内容签名（正文改了这条记录就作废） */
  contentHash: string = '';

  /** 切分器版本（算法改了要重算，版本号进唯一索引） */
  resolverVersion: string = '';

  /** 角色档案版本（角色改了要重算，'无角色' 时空串） */
  characterRevision: string = '';

  /** 状态，取值见 SPEECH_ANALYSIS_STATUS_* */
  status: string = SPEECH_ANALYSIS_STATUS_PENDING;

  /** 失败原因（status = error 时有值） */
  error: string = '';

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否算完了（status = done） */
  isDone(): boolean {
    return this.status === SPEECH_ANALYSIS_STATUS_DONE;
  }

  /** 是否还需要跑（pending / running 都算未完成） */
  isPending(): boolean {
    return this.status === SPEECH_ANALYSIS_STATUS_PENDING
      || this.status === SPEECH_ANALYSIS_STATUS_RUNNING;
  }

  /** 唯一索引对应的键串 `bookUrl|chapterIndex|contentHash|resolverVersion` */
  identityKey(): string {
    return `${this.bookUrl}|${this.chapterIndex}|${this.contentHash}|${this.resolverVersion}`;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): ChapterSpeechAnalysis {
    const r: ChapterSpeechAnalysis = new ChapterSpeechAnalysis();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.id = readStr(o, 'id', r.id);
      r.bookUrl = readStr(o, 'bookUrl', r.bookUrl);
      r.chapterIndex = readInt(o, 'chapterIndex', r.chapterIndex);
      r.contentHash = readStr(o, 'contentHash', r.contentHash);
      r.resolverVersion = readStr(o, 'resolverVersion', r.resolverVersion);
      r.characterRevision = readStr(o, 'characterRevision', r.characterRevision);
      r.status = readStr(o, 'status', r.status);
      r.error = readStr(o, 'error', r.error);
      r.createdAt = readInt(o, 'createdAt', r.createdAt);
      r.updatedAt = readInt(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new ChapterSpeechAnalysis();
    }
    return r;
  }

  /** 序列化 */
  toJson(): string {
    return JSON.stringify(this);
  }
}

/* ══════════════════════════ 4. 朗读单元 ══════════════════════════ */

/**
 * 一段朗读单元（chapter_speech_segments 行）：切分结果的最小颗粒，一段 = 一次合成 = 一条缓存。
 *
 * 位置用「章内序号」（start/end 是段在正文里的字符偏移，chapterPosition 是朗读顺序），
 * 不用字符偏移做唯一索引：偏移会随正文修订整体漂移，序号不会。
 */
export class ChapterSpeechSegment {
  /** 主键（String） */
  id: string = '';

  /** 所属切分任务（ChapterSpeechAnalysis.id） */
  analysisId: string = '';

  /** 书 URL（冗余存一份：按书+章查段不用 join） */
  bookUrl: string = '';

  /** 章节序号 */
  chapterIndex: number = 0;

  /** 段所在正文段落序号（0 起，空行不算） */
  paragraphIndex: number = 0;

  /** 段在正文里的起始偏移（含） */
  start: number = 0;

  /** 段在正文里的结束偏移（不含） */
  end: number = 0;

  /** 朗读顺序（章内从 0 开始；正则角色再切刀后它会重排） */
  chapterPosition: number = 0;

  /** 要念的文本（已去掉引号/旁白标记） */
  text: string = '';

  /** 角色类型（dialogue 台词 / narration 旁白，取值见 SPEECH_SEGMENT_SOURCE_* 同款词表） */
  roleType: string = SPEECH_SEGMENT_SOURCE_NARRATION;

  /** 归到哪个角色（CastCharacter.id）；'' = 没归到具体角色（上游 null） */
  characterId: string = '';

  /** 角色展示名（角色被删了也能在胶囊上显示名字） */
  characterName: string = '';

  /** 情绪（引擎支持时随 voice 一起下发） */
  emotion: string = '';

  /** 归属置信度 0..1（0 = 规则直判，>0 = 自动分配的打分） */
  confidence: number = 0;

  /** 这一段的来源，取值见 SPEECH_SEGMENT_SOURCE_* */
  source: string = SPEECH_SEGMENT_SOURCE_NARRATION;

  /** 用户手工改过：重新切分时不许覆盖这一段 */
  userLocked: boolean = false;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 段文本是否为空（空段不该去合成，直接跳过） */
  isBlank(): boolean {
    return this.text.trim().length === 0;
  }

  /** 是否已经归到某个角色（'' = 没归，读的时候走旁白音色） */
  hasCharacter(): boolean {
    return this.characterId.trim().length > 0;
  }

  /** 是否正文台词（相对旁白） */
  isDialogue(): boolean {
    return this.roleType === SPEECH_SEGMENT_SOURCE_DIALOGUE;
  }

  /** 唯一索引对应的键串 `analysisId|paragraphIndex|start|end` */
  identityKey(): string {
    return `${this.analysisId}|${this.paragraphIndex}|${this.start}|${this.end}`;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): ChapterSpeechSegment {
    const r: ChapterSpeechSegment = new ChapterSpeechSegment();
    if (text.trim().length === 0) {
      return r;
    }
    try {
      const o = JSON.parse(text) as Record<string, ESObject>;
      if (o === null || o === undefined) {
        return r;
      }
      r.id = readStr(o, 'id', r.id);
      r.analysisId = readStr(o, 'analysisId', r.analysisId);
      r.bookUrl = readStr(o, 'bookUrl', r.bookUrl);
      r.chapterIndex = readInt(o, 'chapterIndex', r.chapterIndex);
      r.paragraphIndex = readInt(o, 'paragraphIndex', r.paragraphIndex);
      r.start = readInt(o, 'start', r.start);
      r.end = readInt(o, 'end', r.end);
      r.chapterPosition = readInt(o, 'chapterPosition', r.chapterPosition);
      r.text = readStr(o, 'text', r.text);
      r.roleType = readStr(o, 'roleType', r.roleType);
      r.characterId = readStr(o, 'characterId', r.characterId);
      r.characterName = readStr(o, 'characterName', r.characterName);
      r.emotion = readStr(o, 'emotion', r.emotion);
      r.confidence = readFloat(o, 'confidence', r.confidence);
      r.source = readStr(o, 'source', r.source);
      r.userLocked = readBool(o, 'userLocked', r.userLocked);
      r.createdAt = readInt(o, 'createdAt', r.createdAt);
      r.updatedAt = readInt(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new ChapterSpeechSegment();
    }
    return r;
  }

  /** 序列化 */
  toJson(): string {
    return JSON.stringify(this);
  }
}
