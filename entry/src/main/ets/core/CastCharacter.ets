/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/CastCharacter.kt（2716 字节）
 * 表：cast_characters（DDL 见 data/db/Schema.ets → SQL_CREATE_CAST_CHARACTER）
 *
 * 配音角色：多角色分配功能自己的角色档案。
 *
 * 身份 = (bookUrl, name, poolLabel) —— 同名不同声音池可以并存
 * （如「李星菲（女少女）」与「李星菲（女中年）」），voiceId 是该角色绑定的音色。
 * 与 book_character_profiles（AI 人物档案，按 (bookUrl, name) 唯一）区分：后者承载不了同名多版本；
 * 分配弹层的候选、回填与状态更新一律读本表。
 * chapter_role_assignments.characterId 指向本表的 id。
 *
 * 差异：
 *   · Kotlin data class + Room @Entity → 普通 class，无参构造 + 字段全默认值
 *   · 主键 id 上游是 String，schema 也是 TEXT → 保持 string
 *   · Long → number；Boolean → boolean；Int → number
 *   · 上游的 `bubbleRule()`（把 bubbleRuleJson 解成 HighlightRule）**不在这里实现**：
 *     core 层实体之间不互相 import，解析交给调用方（core/HighlightRule.ets 的 fromJson）。
 *     这里只提供 hasBubble() / bubbleRuleKeys() 两个不依赖类型的判定。
 *
 * 本文件零 import。
 */

/* ══════════════════════════ 常量 ══════════════════════════ */

/** sortOrder 的「没排过」取值：排过的行按它升序在前，没排过的（0）排在后面 */
export const CAST_SORT_ORDER_UNSET: number = 0;

/* ══════════════════════════ JSON 读写工具 ══════════════════════════ */

/** 取字符串字段；缺失/类型不符 → def */
function readStr(o: Record<string, ESObject>, key: string, def: string): string {
  const v: ESObject = o[key];
  return typeof v === 'string' ? v as string : def;
}

/** 取数值字段（Int / Long）；缺失/类型不符 → def */
function readNum(o: Record<string, ESObject>, key: string, def: number): number {
  const v: ESObject = o[key];
  return typeof v === 'number' ? Math.round(v as number) : def;
}

/* ══════════════════════════ 实体 ══════════════════════════ */

/** 一本书里的一个配音角色 */
export class CastCharacter {
  /** 主键（String）；chapter_role_assignments.characterId 指向它 */
  id: string = '';

  /** 书 URL（角色只属于一本书，不跟书源走） */
  bookUrl: string = '';

  /** 角色名（如「李星菲」） */
  name: string = '';

  /** 声音池标签（女少女/女中年/旁白…，见 core/VoicePoolEntities.ets 的 VoicePool.name） */
  poolLabel: string = '';

  /** 音色 id（ReadAloudSpeech.id）；'' = 未选，朗读时走池内随机或旁白音色 */
  voiceId: string = '';

  /** 变声器预设名（VoiceEffectPreset.name）；'' = 不变声；预设被删/停用也按不变声处理 */
  voiceEffect: string = '';

  /**
   * 「人物与角色配音」页的手动排序位（1 起，CAST_SORT_ORDER_UNSET(0) = 没排过）。
   * 排过的行按它升序在前；没排过的排后面，按男女主/男女配的档次默认置顶。
   */
  sortOrder: number = CAST_SORT_ORDER_UNSET;

  /**
   * 这个角色自己的对话气泡样式：一条**只填了气泡那几栏**的 HighlightRule JSON
   * （bgImage / bgImageFit / bgImageScale / np* / manualNineSlice /
   * bgLengthOffsetLeft / bgLengthOffsetRight / bgColor）。
   *
   * 存成高亮规则的形状是为了不复写一套样式换算 —— 正文那一份 toReaderStyle() 直接吃它。
   * 空串 = 不设气泡。哪一句归这个角色由 chapter_role_assignments 决定，
   * 所以 pattern / targetScope 不参与。解析见调用方（本层不 import HighlightRule）。
   */
  bubbleRuleJson: string = '';

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 更新时间（毫秒） */
  updatedAt: number = 0;

  /** 唯一索引对应的身份键 `bookUrl|name|poolLabel`（同名不同池可并存，靠它判重） */
  identityKey(): string {
    return `${this.bookUrl}|${this.name}|${this.poolLabel}`;
  }

  /** 是否绑了音色 */
  hasVoice(): boolean {
    return this.voiceId.trim().length > 0;
  }

  /** 是否配了变声器 */
  hasEffect(): boolean {
    return this.voiceEffect.trim().length > 0;
  }

  /** 是否设了气泡（只判空，不解析 JSON —— 脏 JSON 也算「设过」，由调用方兜底） */
  hasBubble(): boolean {
    const text: string = this.bubbleRuleJson.trim();
    return text.length > 0 && text !== '{}';
  }

  /** 气泡规则里出现了哪几栏（排序后的键名）；没设/脏 JSON → 空数组 */
  bubbleRuleKeys(): string[] {
    const out: string[] = [];
    if (!this.hasBubble()) {
      return out;
    }
    try {
      const o = JSON.parse(this.bubbleRuleJson) as Record<string, ESObject>;
      if (o === null || o === undefined || typeof o !== 'object') {
        return out;
      }
      const keys: string[] = Object.keys(o);
      for (let i: number = 0; i < keys.length; i++) {
        const v: ESObject = o[keys[i]];
        if (v !== null && v !== undefined && typeof v !== 'function') {
          out.push(keys[i]);
        }
      }
    } catch (e) {
      return out;
    }
    out.sort();
    return out;
  }

  /** 是否排过序（sortOrder > 0） */
  isManuallyOrdered(): boolean {
    return this.sortOrder > CAST_SORT_ORDER_UNSET;
  }

  /**
   * 排序比较器：排过的按 sortOrder 升序在前，没排过的排后面；都没排过时保持入参顺序（返回 0）。
   * 上游把这些写在页面里，这里收进实体，页面与导出共用同一口径。
   */
  static compareOrder(a: CastCharacter, b: CastCharacter): number {
    const aOrdered: boolean = a.isManuallyOrdered();
    const bOrdered: boolean = b.isManuallyOrdered();
    if (aOrdered && bOrdered) {
      return a.sortOrder - b.sortOrder;
    }
    if (aOrdered) {
      return -1;
    }
    if (bOrdered) {
      return 1;
    }
    return 0;
  }

  /** 从 JSON 还原；脏 JSON 返回默认实例 */
  static fromJson(text: string): CastCharacter {
    const r: CastCharacter = new CastCharacter();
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
      r.name = readStr(o, 'name', r.name);
      r.poolLabel = readStr(o, 'poolLabel', r.poolLabel);
      r.voiceId = readStr(o, 'voiceId', r.voiceId);
      r.voiceEffect = readStr(o, 'voiceEffect', r.voiceEffect);
      r.sortOrder = readNum(o, 'sortOrder', r.sortOrder);
      r.bubbleRuleJson = readStr(o, 'bubbleRuleJson', r.bubbleRuleJson);
      r.createdAt = readNum(o, 'createdAt', r.createdAt);
      r.updatedAt = readNum(o, 'updatedAt', r.updatedAt);
    } catch (e) {
      return new CastCharacter();
    }
    return r;
  }

  /** 序列化（键顺序 = 字段声明顺序，全部原始值） */
  toJson(): string {
    return JSON.stringify(this);
  }
}
