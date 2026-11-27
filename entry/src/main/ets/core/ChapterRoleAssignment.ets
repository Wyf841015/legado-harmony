/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/ChapterRoleAssignment.kt（2082 字节）
 * 表：chapter_role_assignments（见 data/db/Schema.ets 的 SQL_CREATE_CHAPTER_ROLE_ASSIGNMENT）
 * 主键：**(bookUrl, chapterIndex, quoteOrdinal) 三列联合**（上游 @Entity(primaryKeys = [...])）
 * 索引：bookUrl/chapterIndex、characterId
 *
 * 用途：多角色朗读 —— 把「章节里第 N 个开引号引导的那句对话」绑定到某个角色。
 * 权威存储就是本表；构建章节内容时注入 `<<角色名（声音池）>>` 标记，
 * 阅读器把标记渲染成胶囊，朗读链路直接读到标记文本。
 * **分配音色本身不在这里**（走 book_voice_bindings，subjectType=character），
 * 本表只记「哪句话归谁」。
 *
 * 差异（逐条对照 Kotlin）：
 *   · 联合主键不是自增 id —— 本类**没有** id 字段（CONVENTIONS §3 的「主键统一 id」不适用：
 *     上游是业务联合主键，硬加 id 会与唯一语义打架）。判等/定位一律用 hasSameKey() / compositeKey()
 *   · 锚点是**章内开引号序号**（对内容处理后的文本计数）：重新从源站拉正文后，
 *     只要段落引号结构不变，分配就仍然有效；构建时越界的序号自动忽略
 *   · Room @ColumnInfo(defaultValue = "''") 的 voiceEffect → 普通 string 默认 ''（'' = 不变声）
 *   · Long（毫秒）→ number；全字段基本类型，无数组/Map 列
 *   · `xxxToJson()` + `static xxxFromJson()`：跨页传参 / 朗读任务快照
 *
 * 本文件零 import。
 */

/** 计入锚点的开引号字符集合（与上游 ContentProcessor 同一口径：弯引号 + 直角引号 + 直引号） */
export const CHAPTER_ROLE_QUOTE_CHARS: string[] = ['\u201C', '\u2018', '\u300C', '\u300E', '"', '\''];

/** 联合主键视图（非表列）：同一条分配的身份 */
export interface ChapterRoleAssignmentKey {
  bookUrl: string;
  chapterIndex: number;
  quoteOrdinal: number;
}

/** 从 JSON 对象里取字符串；缺失/类型不符返回 '' */
function readStr(obj: Record<string, ESObject>, key: string): string {
  const v: ESObject = obj[key];
  return typeof v === 'string' ? v as string : '';
}

/** 取数值；缺失/类型不符返回 def */
function readNum(obj: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = obj[key];
  return typeof v === 'number' ? v as number : def;
}

/**
 * 一句话 → 角色的绑定（章内开引号序号为锚点）。
 */
export class ChapterRoleAssignment {
  /** 所属书（Book.bookUrl）—— 主键第 1 列 */
  bookUrl: string = '';

  /** 章序号（从 0 起）—— 主键第 2 列 */
  chapterIndex: number = 0;

  /** 章内开引号序号，从 0 起 —— 主键第 3 列；注入发生在内容处理之后 */
  quoteOrdinal: number = 0;

  /** 角色 id（CastCharacter.id 或 book_voice_bindings 的 subjectId） */
  characterId: string = '';

  /** 冗余显示名：角色被删除后，胶囊与标记仍能显示（列默认 ''） */
  characterName: string = '';

  /** 冗余声音池标签（如「女青年」），同上 */
  voicePoolLabel: string = '';

  /**
   * **只作用于这一句**的变声器预设名，'' = 不变声。
   * 与角色级的 CastCharacter.voiceEffect 分开存：那一列是全书/角色级全局值，
   * 这里记的是用户对着这一句话点的；朗读取值顺序「段级 → 角色全局」。
   */
  voiceEffect: string = '';

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 联合主键视图 */
  key(): ChapterRoleAssignmentKey {
    const k: ChapterRoleAssignmentKey = {
      bookUrl: this.bookUrl,
      chapterIndex: this.chapterIndex,
      quoteOrdinal: this.quoteOrdinal
    };
    return k;
  }

  /** 三列联合主键判等 */
  hasSameKey(other: ChapterRoleAssignment): boolean {
    return this.bookUrl === other.bookUrl
      && this.chapterIndex === other.chapterIndex
      && this.quoteOrdinal === other.quoteOrdinal;
  }

  /**
   * 可直接用作 Map 键的复合串。用 \u0001 分隔，
   * 避免 bookUrl 里本来就含 ':' 或 '/' 时和分隔符撞车。
   */
  compositeKey(): string {
    return `${this.bookUrl}\u0001${this.chapterIndex}\u0001${this.quoteOrdinal}`;
  }

  /** 是否指定了角色（浏览器里可能只留空行的脏数据） */
  hasCharacter(): boolean {
    return this.characterId.length > 0;
  }

  /** 这一句是否需要变声 */
  hasVoiceEffect(): boolean {
    return this.voiceEffect.length > 0;
  }

  /**
   * 展示用角色名：优先冗余的 characterName，
   * 为空时退回 characterId（角色已被删除时不至于显示空白胶囊）。
   */
  displayName(): string {
    return this.characterName.length > 0 ? this.characterName : this.characterId;
  }

  /** 序列化成本实体的 JSON */
  chapterRoleAssignmentToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；缺失字段保留默认值 */
  static chapterRoleAssignmentFromJson(json: string): ChapterRoleAssignment | null {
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
    const a = new ChapterRoleAssignment();
    a.bookUrl = readStr(obj, 'bookUrl');
    a.chapterIndex = readNum(obj, 'chapterIndex', 0);
    a.quoteOrdinal = readNum(obj, 'quoteOrdinal', 0);
    a.characterId = readStr(obj, 'characterId');
    a.characterName = readStr(obj, 'characterName');
    a.voicePoolLabel = readStr(obj, 'voicePoolLabel');
    a.voiceEffect = readStr(obj, 'voiceEffect');
    a.createdAt = readNum(obj, 'createdAt', 0);
    a.updatedAt = readNum(obj, 'updatedAt', 0);
    return a;
  }

  /** 批量解析（JSON 数组字符串 → 列表；脏元素跳过，整体脏则空数组） */
  static chapterRoleAssignmentListFromJson(json: string): ChapterRoleAssignment[] {
    const out: ChapterRoleAssignment[] = [];
    if (json.trim().length === 0) {
      return out;
    }
    try {
      const parsed: ESObject = JSON.parse(json) as ESObject;
      if (!Array.isArray(parsed)) {
        return out;
      }
      const items: ESObject[] = parsed as ESObject[];
      for (let i: number = 0; i < items.length; i++) {
        const one: ChapterRoleAssignment | null = ChapterRoleAssignment.chapterRoleAssignmentFromJson(
          JSON.stringify(items[i] as Record<string, ESObject>)
        );
        if (one !== null) {
          out.push(one);
        }
      }
    } catch (e) {
      return out;
    }
    return out;
  }
}
