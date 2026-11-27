/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookKnowledge.kt（6229 字节）
 *
 * 上游这一个文件里塞了 **5 个 @Entity**（书籍知识库 = 人物 / 人物事件 / 人物关系 / 知识条目 / 大纲节点），
 * 本文件同样一对一带出 5 个 class，表结构与 data/db/Schema.ets 逐列对应：
 *
 *   BookCharacterProfile  → book_character_profiles   （主键 id，UNIQUE(bookUrl,name)）
 *   BookCharacterEvent    → book_character_events     （主键 id）
 *   BookCharacterRelation → book_character_relations  （主键 id，UNIQUE(bookUrl,from,to)）
 *   BookKnowledgeEntry    → book_knowledge_entries    （主键 id）
 *   BookOutlineNode       → book_outline_nodes        （主键 id）
 *
 * 差异（逐条对照 Kotlin）：
 *   · Room @Entity + data class → 普通 class，无参构造 + 字段全默认值（relationalStore 反序列化需要）
 *   · 主键 `id: String = Uuid.random().toString()` → 本文件内 randomUuid()（不在实体层 import @kit.ArkTS，
 *     id 只作行标识，不参与安全判定；装配层要真 UUID 可覆写该字段）
 *   · 可空 TEXT 列（avatarUri / sourceTextHash / parentId）→ `string`，'' ≡ Kotlin null
 *     （与 Book.ets / BookChapter.ets / HighlightRule.ets 同一口径）
 *   · 可空 INTEGER 列（chapterIndex / scopeStartChapter / scopeEndChapter /
 *     startChapterIndex / endChapterIndex）→ **可选字段 `?: number`**，undefined ≡ Kotlin null
 *     （不用 -1 之类哨兵：chapterIndex 从 0 起，哨兵会和合法值撞车）
 *   · Float → number；Long（毫秒）→ number
 *   · 数组列一律存 JSON 字符串（aliasesJson / tagsJson / keywordsJson），对外给出
 *     `xxx(): string[]` 读方法 + `setXxx(string[])` 写方法，脏 JSON 一律退化成空数组；
 *     evidenceJson 是**任意结构**的证据片段（上游同样是 String 透传），只作原样字符串，不解析
 *   · Kotlin companion 的 STATUS_* / SOURCE_* / ROLE_* / VOICE_* / TYPE_* 常量 → 导出常量
 *     （Kotlin 里 BookCharacterEvent / Relation / KnowledgeEntry / OutlineNode 用的是
 *      `BookCharacterProfile.SOURCE_USER` 之类的跨类引用，本文件为免循环引用一律摊平为独立常量）
 *   · `xxxToJson()` + `static xxxFromJson()`：跨页传参 / 备份 JSON。解析失败返回 null，
 *     字段缺失保留默认值（旧版本写坏的 JSON 不要让调用方崩）
 *
 * 本文件零 import（不引用其他实体，防循环依赖）。
 */

// ═══════════════════════ 状态（status 列） ═══════════════════════

/** 草稿：AI 抽取出来还没确认 */
export const BOOK_CHARACTER_STATUS_DRAFT: number = 0;
/** 生效 */
export const BOOK_CHARACTER_STATUS_ACTIVE: number = 1;
/** 用户手动停用（保留数据，不参与注入） */
export const BOOK_CHARACTER_STATUS_DISABLED: number = 2;
/** 软删除：保留行以便同步/撤销，查询层一律过滤 */
export const BOOK_CHARACTER_STATUS_DELETED: number = 3;

// ═══════════════════════ 来源（source 列） ═══════════════════════

/** 用户手工录入 */
export const BOOK_CHARACTER_SOURCE_USER: string = 'user';
/** AI 抽取 */
export const BOOK_CHARACTER_SOURCE_AI: string = 'ai';
/** 导入（书源/备份文件） */
export const BOOK_CHARACTER_SOURCE_IMPORT: string = 'import';

// ═══════════════════════ 角色定位（role 列） ═══════════════════════

export const BOOK_CHARACTER_ROLE_MALE_LEAD: string = 'male_lead';
export const BOOK_CHARACTER_ROLE_FEMALE_LEAD: string = 'female_lead';
export const BOOK_CHARACTER_ROLE_MALE_SUPPORTING: string = 'male_supporting';
export const BOOK_CHARACTER_ROLE_FEMALE_SUPPORTING: string = 'female_supporting';

/** 全部合法 role（UI 下拉与校验共用，顺序即展示顺序） */
export const BOOK_CHARACTER_ALL_ROLES: string[] = [
  BOOK_CHARACTER_ROLE_MALE_LEAD,
  BOOK_CHARACTER_ROLE_FEMALE_LEAD,
  BOOK_CHARACTER_ROLE_MALE_SUPPORTING,
  BOOK_CHARACTER_ROLE_FEMALE_SUPPORTING
];

// ═══════════════════════ 配音性别 / 年龄段（朗读用） ═══════════════════════

export const BOOK_CHARACTER_VOICE_GENDER_MALE: string = 'male';
export const BOOK_CHARACTER_VOICE_GENDER_FEMALE: string = 'female';
export const BOOK_CHARACTER_VOICE_GENDER_UNKNOWN: string = 'unknown';

export const BOOK_CHARACTER_ALL_VOICE_GENDERS: string[] = [
  BOOK_CHARACTER_VOICE_GENDER_MALE,
  BOOK_CHARACTER_VOICE_GENDER_FEMALE,
  BOOK_CHARACTER_VOICE_GENDER_UNKNOWN
];

export const BOOK_CHARACTER_VOICE_AGE_CHILD: string = 'child';
export const BOOK_CHARACTER_VOICE_AGE_TEEN: string = 'teen';
export const BOOK_CHARACTER_VOICE_AGE_YOUNG_ADULT: string = 'young_adult';
export const BOOK_CHARACTER_VOICE_AGE_ADULT: string = 'adult';
export const BOOK_CHARACTER_VOICE_AGE_ELDERLY: string = 'elderly';
export const BOOK_CHARACTER_VOICE_AGE_UNKNOWN: string = 'unknown';

export const BOOK_CHARACTER_ALL_VOICE_AGE_BANDS: string[] = [
  BOOK_CHARACTER_VOICE_AGE_CHILD,
  BOOK_CHARACTER_VOICE_AGE_TEEN,
  BOOK_CHARACTER_VOICE_AGE_YOUNG_ADULT,
  BOOK_CHARACTER_VOICE_AGE_ADULT,
  BOOK_CHARACTER_VOICE_AGE_ELDERLY,
  BOOK_CHARACTER_VOICE_AGE_UNKNOWN
];

// ═══════════════════════ 知识条目类型（book_knowledge_entries.type 列） ═══════════════════════

/** 世界规则 / 设定限制 */
export const BOOK_KNOWLEDGE_TYPE_WORLD_RULE: string = 'world_rule';
/** 地点 */
export const BOOK_KNOWLEDGE_TYPE_LOCATION: string = 'location';
/** 势力 / 门派 */
export const BOOK_KNOWLEDGE_TYPE_FACTION: string = 'faction';
/** 关键物件 / 法宝 */
export const BOOK_KNOWLEDGE_TYPE_OBJECT: string = 'object';
/** 术语 / 译名表 */
export const BOOK_KNOWLEDGE_TYPE_TERMINOLOGY: string = 'terminology';
/** 时间线 */
export const BOOK_KNOWLEDGE_TYPE_TIMELINE: string = 'timeline';
/** 文风约束 */
export const BOOK_KNOWLEDGE_TYPE_STYLE: string = 'style';
/** 主题 / 母题 */
export const BOOK_KNOWLEDGE_TYPE_THEME: string = 'theme';

// ═══════════════════════ 大纲节点类型（book_outline_nodes.nodeType 列） ═══════════════════════

/** 整本书 */
export const BOOK_OUTLINE_TYPE_BOOK: string = 'book';
/** 卷 */
export const BOOK_OUTLINE_TYPE_VOLUME: string = 'volume';
/** 剧情弧 */
export const BOOK_OUTLINE_TYPE_ARC: string = 'arc';
/** 章 */
export const BOOK_OUTLINE_TYPE_CHAPTER: string = 'chapter';
/** 场景 */
export const BOOK_OUTLINE_TYPE_SCENE: string = 'scene';

// ═══════════════════════ 派生视图类型（非表列） ═══════════════════════

/** 人物唯一键：表内 UNIQUE(bookUrl, name)，同书同名只允许一行 */
export interface BookCharacterKey {
  bookUrl: string;
  name: string;
}

/** 关系唯一键：表内 UNIQUE(bookUrl, fromCharacterId, toCharacterId)，同向同类型只允许一行 */
export interface BookCharacterRelationKey {
  bookUrl: string;
  fromCharacterId: string;
  toCharacterId: string;
}

// ═══════════════════════ JSON 读写工具 ═══════════════════════

/** 从 JSON 对象里取字符串；缺失/类型不符返回 '' */
function readStr(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  return typeof v === 'string' ? v as string : '';
}

/** 取数值（INTEGER / REAL 列）；缺失/类型不符返回 def */
function readNum(obj: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = obj[key];
  return typeof v === 'number' ? v as number : def;
}

/** 取可空数值列；缺失/类型不符返回 undefined（≡ Kotlin null） */
function readOptNum(obj: Record<string, ESObject>, key: string): number | undefined {
  const v: ESObject = obj[key];
  return typeof v === 'number' ? v as number : undefined;
}

/** JSON 字符串数组列 → string[]；空串/脏 JSON/非数组一律空数组 */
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

/** string[] → JSON 字符串列（空数组写 '[]'，与上游默认值一致） */
function writeJsonStringArray(items: string[]): string {
  const clean: string[] = [];
  for (let i: number = 0; i < items.length; i++) {
    const s: string = items[i];
    if (s.length > 0) {
      clean.push(s);
    }
  }
  return JSON.stringify(clean);
}

/**
 * 生成 v4 形状的 uuid 字符串。
 * 用 Math.random 而非 util.generateRandomUUID：实体层保持零 SDK 依赖，
 * id 只作行标识；要抗碰撞由装配层换成真 UUID 覆写。
 */
export function randomUuid(): string {
  const hex: string = '0123456789abcdef';
  let out: string = '';
  for (let i: number = 0; i < 36; i++) {
    if (i === 8 || i === 13 || i === 18 || i === 23) {
      out += '-';
    } else if (i === 14) {
      out += '4';
    } else if (i === 19) {
      out += hex.charAt(8 + Math.floor(Math.random() * 4));
    } else {
      out += hex.charAt(Math.floor(Math.random() * 16));
    }
  }
  return out;
}

// ═══════════════════════ 1. 人物档案（book_character_profiles） ═══════════════════════

/**
 * 书籍人物档案。朗读链路用它挑音色（voiceGender + voiceAgeBand），
 * 阅读器用它做人物卡；AI 抽取结果先进 STATUS_DRAFT，用户确认才转 ACTIVE。
 */
export class BookCharacterProfile {
  /** 主键（uuid 字符串） */
  id: string = '';

  /** 所属书（Book.bookUrl） */
  bookUrl: string = '';

  /** 人物名（本书内唯一，与 bookUrl 组成 UNIQUE 索引） */
  name: string = '';

  /** 别名 JSON 数组字符串，如 ["小炎子","炎帝"] */
  aliasesJson: string = '[]';

  /** 头像本地路径/URI；'' = 没有头像（≡ Kotlin null） */
  avatarUri: string = '';

  /** 标签 JSON 数组字符串，如 ["主角","火系"] */
  tagsJson: string = '[]';

  /** 角色定位，见 BOOK_CHARACTER_ROLE_* */
  role: string = '';

  /** 配音性别，见 BOOK_CHARACTER_VOICE_GENDER_*（列默认值 'unknown'） */
  voiceGender: string = BOOK_CHARACTER_VOICE_GENDER_UNKNOWN;

  /** 配音年龄段，见 BOOK_CHARACTER_VOICE_AGE_*（列默认值 'unknown'） */
  voiceAgeBand: string = BOOK_CHARACTER_VOICE_AGE_UNKNOWN;

  /** 性格描述（自由文本，喂给 AI 做台词语气） */
  personality: string = '';

  /** 人物简介（自由文本，注入提示词） */
  summary: string = '';

  /** 状态，见 BOOK_CHARACTER_STATUS_* */
  status: number = BOOK_CHARACTER_STATUS_ACTIVE;

  /** 来源，见 BOOK_CHARACTER_SOURCE_* */
  source: string = BOOK_CHARACTER_SOURCE_USER;

  /** 置信度 0..1（AI 抽取给分，用户手填恒 1） */
  confidence: number = 1;

  /** 数据版本，供后续迁移脚本识别老行 */
  schemaVersion: number = 1;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  // ── 数组列访问 ──

  /** 别名列表；脏 JSON → 空数组 */
  aliases(): string[] {
    return readJsonStringArray(this.aliasesJson);
  }

  setAliases(items: string[]): void {
    this.aliasesJson = writeJsonStringArray(items);
  }

  /** 标签列表；脏 JSON → 空数组 */
  tags(): string[] {
    return readJsonStringArray(this.tagsJson);
  }

  setTags(items: string[]): void {
    this.tagsJson = writeJsonStringArray(items);
  }

  /** 是否带某个别名（用于正文匹配） */
  hasAlias(alias: string): boolean {
    const list: string[] = this.aliases();
    for (let i: number = 0; i < list.length; i++) {
      if (list[i] === alias) {
        return true;
      }
    }
    return false;
  }

  // ── 判定 ──

  /** 是否头像可用 */
  hasAvatar(): boolean {
    return this.avatarUri.length > 0;
  }

  /** 是否可参与正文注入 / 朗读分配（ACTIVE 才算，草稿与停用都不算） */
  isActive(): boolean {
    return this.status === BOOK_CHARACTER_STATUS_ACTIVE;
  }

  /** 唯一索引比较：同书同名视为同一行 */
  key(): BookCharacterKey {
    const k: BookCharacterKey = { bookUrl: this.bookUrl, name: this.name };
    return k;
  }

  hasSameKey(other: BookCharacterProfile): boolean {
    return this.bookUrl === other.bookUrl && this.name === other.name;
  }

  /** 序列化成本实体的 JSON */
  bookCharacterProfileToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static bookCharacterProfileFromJson(json: string): BookCharacterProfile | null {
    if (json.length === 0) {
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
    const p = new BookCharacterProfile();
    p.id = readStr(obj, 'id');
    p.bookUrl = readStr(obj, 'bookUrl');
    p.name = readStr(obj, 'name');
    p.aliasesJson = readStr(obj, 'aliasesJson');
    p.avatarUri = readStr(obj, 'avatarUri');
    p.tagsJson = readStr(obj, 'tagsJson');
    p.role = readStr(obj, 'role');
    p.voiceGender = readStr(obj, 'voiceGender');
    p.voiceAgeBand = readStr(obj, 'voiceAgeBand');
    p.personality = readStr(obj, 'personality');
    p.summary = readStr(obj, 'summary');
    p.status = readNum(obj, 'status', BOOK_CHARACTER_STATUS_ACTIVE);
    p.source = readStr(obj, 'source');
    p.confidence = readNum(obj, 'confidence', 1);
    p.schemaVersion = readNum(obj, 'schemaVersion', 1);
    p.createdAt = readNum(obj, 'createdAt', 0);
    p.updatedAt = readNum(obj, 'updatedAt', 0);
    return p;
  }
}

// ═══════════════════════ 2. 人物事件（book_character_events） ═══════════════════════

/** 人物在某一章的作为：人物卡时间线的数据源，也是 AI 续写/问答的检索片段 */
export class BookCharacterEvent {
  /** 主键（uuid 字符串） */
  id: string = '';

  /** 所属书（Book.bookUrl） */
  bookUrl: string = '';

  /** 关联人物（BookCharacterProfile.id） */
  characterId: string = '';

  /** 章序号；undefined = 跨章/无锚点（≡ Kotlin null） */
  chapterIndex?: number;

  /** 章标题（冗余，正文重拉后仍能显示） */
  chapterTitle: string = '';

  /** 故事内时间描述，如「三日后」 */
  eventTimeText: string = '';

  /** 事件内容（自由文本） */
  content: string = '';

  /** 重要度，越大越靠前（0 = 未评级） */
  importance: number = 0;

  /** 抽取时的源文本哈希，用于判断正文变了没；'' = 未记录（≡ Kotlin null） */
  sourceTextHash: string = '';

  /** 证据片段（任意结构 JSON 数组字符串，原样透传，不解析） */
  evidenceJson: string = '[]';

  /** 来源，见 BOOK_CHARACTER_SOURCE_* */
  source: string = BOOK_CHARACTER_SOURCE_USER;

  /** 置信度 0..1 */
  confidence: number = 1;

  /** 数据版本 */
  schemaVersion: number = 1;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否挂在具体章上 */
  hasChapter(): boolean {
    return this.chapterIndex !== undefined;
  }

  /** 序列化成本实体的 JSON */
  bookCharacterEventToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static bookCharacterEventFromJson(json: string): BookCharacterEvent | null {
    if (json.length === 0) {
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
    const e = new BookCharacterEvent();
    e.id = readStr(obj, 'id');
    e.bookUrl = readStr(obj, 'bookUrl');
    e.characterId = readStr(obj, 'characterId');
    e.chapterIndex = readOptNum(obj, 'chapterIndex');
    e.chapterTitle = readStr(obj, 'chapterTitle');
    e.eventTimeText = readStr(obj, 'eventTimeText');
    e.content = readStr(obj, 'content');
    e.importance = readNum(obj, 'importance', 0);
    e.sourceTextHash = readStr(obj, 'sourceTextHash');
    e.evidenceJson = readStr(obj, 'evidenceJson');
    e.source = readStr(obj, 'source');
    e.confidence = readNum(obj, 'confidence', 1);
    e.schemaVersion = readNum(obj, 'schemaVersion', 1);
    e.createdAt = readNum(obj, 'createdAt', 0);
    e.updatedAt = readNum(obj, 'updatedAt', 0);
    return e;
  }
}

// ═══════════════════════ 3. 人物关系（book_character_relations） ═══════════════════════

/**
 * 有向人物关系。**方向有意义**（甲对乙 vs 乙对甲可以不同），
 * 两张表都靠 (bookUrl, from, to) 唯一；双向展示由查询层取两条再合并。
 */
export class BookCharacterRelation {
  /** 主键（uuid 字符串） */
  id: string = '';

  /** 所属书（Book.bookUrl） */
  bookUrl: string = '';

  /** 起点人物（BookCharacterProfile.id） */
  fromCharacterId: string = '';

  /** 终点人物（BookCharacterProfile.id） */
  toCharacterId: string = '';

  /** 关系类型（自由文本：师徒/父子/仇敌…） */
  relationType: string = '';

  /** 关系概述 */
  summary: string = '';

  /** 态度（用于 AI 生成台词的语气提示） */
  attitude: string = '';

  /** 证据片段（任意结构 JSON 数组字符串，原样透传） */
  evidenceJson: string = '[]';

  /** 关系确立章序号；undefined = 未知（≡ Kotlin null） */
  chapterIndex?: number;

  /** 状态，见 BOOK_CHARACTER_STATUS_* */
  status: number = BOOK_CHARACTER_STATUS_ACTIVE;

  /** 来源，见 BOOK_CHARACTER_SOURCE_* */
  source: string = BOOK_CHARACTER_SOURCE_USER;

  /** 置信度 0..1 */
  confidence: number = 1;

  /** 数据版本 */
  schemaVersion: number = 1;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 可参与展示/注入（ACTIVE 才算） */
  isActive(): boolean {
    return this.status === BOOK_CHARACTER_STATUS_ACTIVE;
  }

  /** 唯一索引比较 */
  key(): BookCharacterRelationKey {
    const k: BookCharacterRelationKey = {
      bookUrl: this.bookUrl,
      fromCharacterId: this.fromCharacterId,
      toCharacterId: this.toCharacterId
    };
    return k;
  }

  hasSameKey(other: BookCharacterRelation): boolean {
    return this.bookUrl === other.bookUrl
      && this.fromCharacterId === other.fromCharacterId
      && this.toCharacterId === other.toCharacterId;
  }

  /** 序列化成本实体的 JSON */
  bookCharacterRelationToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static bookCharacterRelationFromJson(json: string): BookCharacterRelation | null {
    if (json.length === 0) {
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
    const r = new BookCharacterRelation();
    r.id = readStr(obj, 'id');
    r.bookUrl = readStr(obj, 'bookUrl');
    r.fromCharacterId = readStr(obj, 'fromCharacterId');
    r.toCharacterId = readStr(obj, 'toCharacterId');
    r.relationType = readStr(obj, 'relationType');
    r.summary = readStr(obj, 'summary');
    r.attitude = readStr(obj, 'attitude');
    r.evidenceJson = readStr(obj, 'evidenceJson');
    r.chapterIndex = readOptNum(obj, 'chapterIndex');
    r.status = readNum(obj, 'status', BOOK_CHARACTER_STATUS_ACTIVE);
    r.source = readStr(obj, 'source');
    r.confidence = readNum(obj, 'confidence', 1);
    r.schemaVersion = readNum(obj, 'schemaVersion', 1);
    r.createdAt = readNum(obj, 'createdAt', 0);
    r.updatedAt = readNum(obj, 'updatedAt', 0);
    return r;
  }
}

// ═══════════════════════ 4. 知识条目（book_knowledge_entries） ═══════════════════════

/**
 * 书籍「设定集」里的一条：世界规则、地点、势力、术语……
 * keywordsJson 供正文命中检索，priority 决定同章注入多条时的取舍顺序。
 */
export class BookKnowledgeEntry {
  /** 主键（uuid 字符串） */
  id: string = '';

  /** 所属书（Book.bookUrl） */
  bookUrl: string = '';

  /** 类型，见 BOOK_KNOWLEDGE_TYPE_* */
  type: string = '';

  /** 标题（本书内用于检索展示） */
  title: string = '';

  /** 关键词 JSON 数组字符串，正文命中这些词即认为本条相关 */
  keywordsJson: string = '[]';

  /** 条目正文（注入提示词的实际内容） */
  content: string = '';

  /** 作用域起始章；undefined = 从本书开头生效（≡ Kotlin null） */
  scopeStartChapter?: number;

  /** 作用域结束章；undefined = 到本书结尾生效（≡ Kotlin null） */
  scopeEndChapter?: number;

  /** 优先级，越大越先注入（0 = 普通） */
  priority: number = 0;

  /** 来源，见 BOOK_CHARACTER_SOURCE_* */
  source: string = BOOK_CHARACTER_SOURCE_USER;

  /** 置信度 0..1 */
  confidence: number = 1;

  /** 证据片段（任意结构 JSON 数组字符串，原样透传） */
  evidenceJson: string = '[]';

  /** 数据版本 */
  schemaVersion: number = 1;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 关键词列表；脏 JSON → 空数组 */
  keywords(): string[] {
    return readJsonStringArray(this.keywordsJson);
  }

  setKeywords(items: string[]): void {
    this.keywordsJson = writeJsonStringArray(items);
  }

  /**
   * 本章是否落在作用域内。
   * 两端都是闭区间；未设置的端视为无界。
   */
  coversChapter(chapterIndex: number): boolean {
    if (this.scopeStartChapter !== undefined && chapterIndex < this.scopeStartChapter) {
      return false;
    }
    if (this.scopeEndChapter !== undefined && chapterIndex > this.scopeEndChapter) {
      return false;
    }
    return true;
  }

  /** 正文里是否命中任一关键词（keywords 为空恒 false） */
  matchText(text: string): boolean {
    const list: string[] = this.keywords();
    for (let i: number = 0; i < list.length; i++) {
      if (text.includes(list[i])) {
        return true;
      }
    }
    return false;
  }

  /** 序列化成本实体的 JSON */
  bookKnowledgeEntryToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static bookKnowledgeEntryFromJson(json: string): BookKnowledgeEntry | null {
    if (json.length === 0) {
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
    const k = new BookKnowledgeEntry();
    k.id = readStr(obj, 'id');
    k.bookUrl = readStr(obj, 'bookUrl');
    k.type = readStr(obj, 'type');
    k.title = readStr(obj, 'title');
    k.keywordsJson = readStr(obj, 'keywordsJson');
    k.content = readStr(obj, 'content');
    k.scopeStartChapter = readOptNum(obj, 'scopeStartChapter');
    k.scopeEndChapter = readOptNum(obj, 'scopeEndChapter');
    k.priority = readNum(obj, 'priority', 0);
    k.source = readStr(obj, 'source');
    k.confidence = readNum(obj, 'confidence', 1);
    k.evidenceJson = readStr(obj, 'evidenceJson');
    k.schemaVersion = readNum(obj, 'schemaVersion', 1);
    k.createdAt = readNum(obj, 'createdAt', 0);
    k.updatedAt = readNum(obj, 'updatedAt', 0);
    return k;
  }
}

// ═══════════════════════ 5. 大纲节点（book_outline_nodes） ═══════════════════════

/**
 * 书籍大纲树的一个节点（书 > 卷 > 弧 > 章 > 场景）。
 * parentId 为空串即根层；order 是同父节点内的排序位。
 */
export class BookOutlineNode {
  /** 主键（uuid 字符串） */
  id: string = '';

  /** 所属书（Book.bookUrl） */
  bookUrl: string = '';

  /** 父节点 id；'' = 根节点（≡ Kotlin null） */
  parentId: string = '';

  /** 节点类型，见 BOOK_OUTLINE_TYPE_* */
  nodeType: string = '';

  /** 节点标题 */
  title: string = '';

  /** 节点摘要（卷/弧的内容概述） */
  summary: string = '';

  /** 覆盖起始章序号；undefined = 未绑定（≡ Kotlin null） */
  startChapterIndex?: number;

  /** 覆盖结束章序号；undefined = 未绑定（≡ Kotlin null） */
  endChapterIndex?: number;

  /** 同父节点内排序位（列名是 SQLite 关键字 order，建表已加反引号） */
  order: number = 0;

  /** 来源，见 BOOK_CHARACTER_SOURCE_* */
  source: string = BOOK_CHARACTER_SOURCE_USER;

  /** 置信度 0..1 */
  confidence: number = 1;

  /** 数据版本 */
  schemaVersion: number = 1;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 是否根节点 */
  isRoot(): boolean {
    return this.parentId.length === 0;
  }

  /** 是否覆盖某章（两端闭区间，未设置的端无界） */
  coversChapter(chapterIndex: number): boolean {
    if (this.startChapterIndex !== undefined && chapterIndex < this.startChapterIndex) {
      return false;
    }
    if (this.endChapterIndex !== undefined && chapterIndex > this.endChapterIndex) {
      return false;
    }
    return true;
  }

  /** 序列化成本实体的 JSON */
  bookOutlineNodeToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static bookOutlineNodeFromJson(json: string): BookOutlineNode | null {
    if (json.length === 0) {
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
    const n = new BookOutlineNode();
    n.id = readStr(obj, 'id');
    n.bookUrl = readStr(obj, 'bookUrl');
    n.parentId = readStr(obj, 'parentId');
    n.nodeType = readStr(obj, 'nodeType');
    n.title = readStr(obj, 'title');
    n.summary = readStr(obj, 'summary');
    n.startChapterIndex = readOptNum(obj, 'startChapterIndex');
    n.endChapterIndex = readOptNum(obj, 'endChapterIndex');
    n.order = readNum(obj, 'order', 0);
    n.source = readStr(obj, 'source');
    n.confidence = readNum(obj, 'confidence', 1);
    n.schemaVersion = readNum(obj, 'schemaVersion', 1);
    n.createdAt = readNum(obj, 'createdAt', 0);
    n.updatedAt = readNum(obj, 'updatedAt', 0);
    return n;
  }
}
