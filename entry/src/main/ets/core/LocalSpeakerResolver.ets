/**
 * 本地人物档案 → 对话角色自动识别，移植自参考项目：
 *   app/src/main/java/io/legado/app/help/readaloud/resolve/LocalCharacterSpeakerResolver.kt
 *
 * 做什么：一本书已有 book_character_profiles（姓名 + 别名）时，不靠用户手工分配，
 * 直接根据成对引号前后的引导语把每句对话归给唯一说话人，例如：
 *   「林动说道：「...」」   → 引号前「林动说道：」命中林动
 *   「「来了。」林动答道」   → 引号后「林动答道」命中林动
 *
 * 保守策略（与上游一致）：
 *   · 只认**唯一**说话人，两个角色同时命中（例如「张三对李四说：」）就跳过，不瞎猜；
 *   · 别名按长度倒序匹配，避免「小明」抢先命中「小明明」；
 *   · 所有正则走 rule/SafeRegex 安全编译，高危/非法模式直接跳过；
 *   · 返回 ChapterRoleAssignment[]，由现有 injectRoleMarkers 注入标记，
 *     不改变正文、不落库，纯函数可在 Node 里完整断言。
 */

import { findQuoteSpans } from './CastMarkup';
import { ChapterRoleAssignment } from './ChapterRoleAssignment';
import { safeCompile } from '../rule/SafeRegex';

/** 开引号字符（用于排除「下一句对话的引导语」被误当成当前句的后置归属） */
const OPENING_QUOTE_CHARS: string[] = ['\u201C', '\u2018', '\u300C', '\u300E', '"', '\''];

/** 参与识别的人物（从 BookCharacterProfile 投影，本文件零 @kit 依赖） */
export class SpeakerCharacterSpec {
  id: string = '';
  name: string = '';
  aliases: string[] = [];
  /** 可选声音池标签（来自 CastCharacter.poolLabel，用于注入的角色标记） */
  poolLabel: string = '';

  constructor(id: string = '', name: string = '', aliases: string[] = [],
    poolLabel: string = '') {
    this.id = id;
    this.name = name;
    this.aliases = aliases;
    this.poolLabel = poolLabel;
  }
}

/** 一个归一化别名 → 唯一归属角色 */
class AliasCandidate {
  alias: string = '';
  owner: SpeakerCharacterSpec | null = null;
  escaped: string = '';

  constructor(alias: string, owner: SpeakerCharacterSpec) {
    this.alias = alias;
    this.owner = owner;
    this.escaped = LocalSpeakerResolver.escapeRegex(alias);
  }

  /** 引号前的引导语是否指向本角色（「X：」「X说道：」「X心想，」） */
  matchesBefore(context: string): boolean {
    if (this.owner === null || context.length === 0) {
      return false;
    }
    return this.testEnding(context, LocalSpeakerResolver.BEFORE_SPEECH_PATTERN)
      || this.testEnding(context, LocalSpeakerResolver.BEFORE_VERB_PATTERN);
  }

  /** 引号后的后置引导语是否指向本角色（「，X答道」） */
  matchesAfter(context: string): boolean {
    if (this.owner === null || context.length === 0) {
      return false;
    }
    const pattern: string = '^[，,。.!！?？\\s]*' + this.escaped + '\\s*(?:'
      + LocalSpeakerResolver.SPEECH_VERB + '|' + LocalSpeakerResolver.THOUGHT_VERB + ')';
    const re: RegExp | null = safeCompile(pattern);
    if (re === null) {
      return false;
    }
    const m: RegExpExecArray | null = re.exec(context);
    if (m === null) {
      return false;
    }
    const at: number = m.index + m[0].indexOf(this.alias);
    // 别名之前或紧随其后（含「X笑道：「」这类下一句引导语）出现开引号，
    // 说明这是**下一句对话的引导语**，不能归给当前句。
    const window: string = context.substring(0,
      Math.min(context.length, m.index + m[0].length + 2));
    for (let i: number = 0; i < OPENING_QUOTE_CHARS.length; i++) {
      if (window.indexOf(OPENING_QUOTE_CHARS[i]) >= 0) {
        return false;
      }
    }
    return LocalSpeakerResolver.hasWordBoundaryBefore(context, at)
      && this.calledObjectAt(context) < 0;
  }

  /**
   * 古典白话「叫/喚/問 + 人名 + 道：」里，本别名是**宾语**而非说话人。
   * 例如「忽被祖師看見，叫孫悟空道：「...」」说话人是祖师，不是孙悟空。
   * 命中时返回引导动词在 context 中的下标（供上层回溯前半句找主语），否则 -1。
   */
  calledObjectAt(context: string): number {
    if (context.length === 0) {
      return -1;
    }
    const pattern: string = LocalSpeakerResolver.CALL_VERBS + '\\s*'
      + this.escaped + '\\s*(?:' + LocalSpeakerResolver.SPEECH_VERB + ')?\\s*[：:，,]?\\s*$';
    const re: RegExp | null = safeCompile(pattern);
    if (re === null) {
      return -1;
    }
    const m: RegExpExecArray | null = re.exec(context);
    if (m === null) {
      return -1;
    }
    if (!LocalSpeakerResolver.hasWordBoundaryBefore(context, m.index)) {
      return -1;
    }
    const at: number = m.index + m[0].indexOf(this.alias);
    if (!LocalSpeakerResolver.hasWordBoundaryBefore(context, at)) {
      return -1;
    }
    let k: number = m[0].indexOf(this.alias) - 1;
    while (k >= 0 && '，,、 \t\u3000'.indexOf(m[0].charAt(k)) >= 0) {
      k--;
    }
    return m.index + k;
  }

  private testEnding(context: string, suffix: string): boolean {
    const re: RegExp | null = safeCompile(this.escaped + suffix);
    if (re === null) {
      return false;
    }
    const m: RegExpExecArray | null = re.exec(context);
    if (m === null || m.index + m[0].length !== context.length) {
      return false;
    }
    return LocalSpeakerResolver.hasWordBoundaryBefore(context, m.index);
  }
}

/** 静态工具门面 */
export class LocalSpeakerResolver {
  /** 与上游 LocalCharacterSpeakerResolver 同口径 */
  static readonly VERSION: string = 'local-character-resolver-v1';

  static readonly SPEECH_VERB: string =
    '(?:又说道|又說道|又问道|又問道|又答道|又笑道|又喝道|又喊道|又叫道|又道|又問|又问|又說|又说'
    + '|便道|遂道|乃道|即道|復道|复道|再道'
    + '|说道|說道|说|說|问道|問道|问|問|答道|答|喊道|喊|叫道|叫|喝道|喝|笑道|笑'
    + '|低声道|低聲道|沉声道|沉聲道|怒道|开口道|開口道|道)';
  static readonly THOUGHT_VERB: string = '(?:心想|心道|暗道|想道)';
  /** 「叫/喚/問 + 人名 + 道」里后接的是**宾语**，不是说话人 */
  static readonly CALL_VERBS: string =
    '(?:叫|喚|唤|喊|令|請|请|让|讓|使|指|怨|罵|骂|問|问)';
  /** 宾语结构回溯找主语时，主语后常见的谓语（「忽被祖師看見，叫孫悟空道」） */
  static readonly SUBJECT_VERB_PATTERN: string =
    '\\s*(?:看見|看见|見|见|聽見|听见|唤|喚|叫道|喊道|說道|说道|說|说|問道|问道|道)\\s*[，,、]?\\s*$';
  static readonly BEFORE_SPEECH_PATTERN: string =
    '\\s*(?:' + LocalSpeakerResolver.SPEECH_VERB + '|' + LocalSpeakerResolver.THOUGHT_VERB
    + ')?\\s*[：:]\\s*$';
  static readonly BEFORE_VERB_PATTERN: string =
    '\\s*(?:' + LocalSpeakerResolver.SPEECH_VERB + '|' + LocalSpeakerResolver.THOUGHT_VERB
    + ')\\s*[，,\\s]*$';

  /** 每个引号前后最多取多少字符做引导语上下文（与上游 CONTEXT_LENGTH 一致） */
  static readonly CONTEXT_LENGTH: number = 64;

  static escapeRegex(text: string): string {
    return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  }

  /** 别名左边界：前一个字符不是汉字/字母/数字/下划线（替代 lookbehind 与 \p{L}） */
  static readonly LEADER_CHARS: string =
    '叫喚唤令使指怨罵骂喊請请让讓被見见看聽听赶趕追拉扯帶带領领引';

  static hasWordBoundaryBefore(text: string, at: number): boolean {
    if (at <= 0 || at > text.length) {
      return true;
    }
    const code: number = text.charCodeAt(at - 1);
    if (!LocalSpeakerResolver.isWordCode(code)) {
      return true;
    }
    // 古典白话常见「叫悟空道」「皆怨悟空道」「被悟空问」：别名紧前是引导动词，
    // 不能因为同属汉字就把唯一说话人漏掉；同时保留「小明明」不被「小明」误命中的保护。
    return LocalSpeakerResolver.LEADER_CHARS.indexOf(text.charAt(at - 1)) >= 0;
  }

  static isWordCode(code: number): boolean {
    if (code >= 0x30 && code <= 0x39) {
      return true;
    }
    if ((code >= 0x41 && code <= 0x5a) || (code >= 0x61 && code <= 0x7a)) {
      return true;
    }
    if (code === 0x5f) {
      return true;
    }
    // 常用汉字与扩展 A，覆盖中文小说人名
    return (code >= 0x4e00 && code <= 0x9fff) || (code >= 0x3400 && code <= 0x4dbf);
  }

  /** 归一化别名：去空白与包裹标点（与上游 normalizeAlias 同口径） */
  static normalizeAlias(raw: string): string {
    const trimmed: string = raw.trim().replace(/[\s\u3000]+/g, '');
    const strip: string = '“”‘’"\'《》，,。：:';
    let start: number = 0;
    let end: number = trimmed.length;
    while (start < end && strip.indexOf(trimmed.charAt(start)) >= 0) {
      start++;
    }
    while (end > start && strip.indexOf(trimmed.charAt(end - 1)) >= 0) {
      end--;
    }
    return trimmed.substring(start, end);
  }

  /**
   * 自动为章节里的成对引号分配说话人。
   *
   * @param content    已做正文处理（去 HTML、繁简转换）的章节正文
   * @param characters 本书人物档案（姓名 + 别名）
   * @param before     上下文向前/向后各取多少字符，默认 64
   */
  static resolve(content: string, characters: SpeakerCharacterSpec[],
    before: number = LocalSpeakerResolver.CONTEXT_LENGTH): ChapterRoleAssignment[] {
    const out: ChapterRoleAssignment[] = [];
    if (content.length === 0 || characters.length === 0) {
      return out;
    }
    const candidates: AliasCandidate[] = LocalSpeakerResolver.buildCandidates(characters);
    if (candidates.length === 0) {
      return out;
    }
    const spans = findQuoteSpans(content);
    const windowChars: number = before > 0 ? before : LocalSpeakerResolver.CONTEXT_LENGTH;
    let prevEnd: number = 0;
    for (let i: number = 0; i < spans.length; i++) {
      const span = spans[i];
      const from: number = Math.max(prevEnd, span.start - windowChars);
      const beforeText: string = content.substring(from, span.start);
      const afterText: string = content.substring(span.end,
        Math.min(content.length, span.end + windowChars));
      prevEnd = span.end;
      const owners: Map<string, SpeakerCharacterSpec> = new Map<string, SpeakerCharacterSpec>();
      let objectCallAt: number = -1;
      for (let j: number = 0; j < candidates.length; j++) {
        const c: AliasCandidate = candidates[j];
        if (c.owner === null) {
          continue;
        }
        // 「叫X道：」里的 X 是被叫的人，不是说话人
        const calledAt: number = c.calledObjectAt(beforeText);
        if (calledAt >= 0) {
          objectCallAt = calledAt;
          continue;
        }
        if (c.matchesBefore(beforeText) || c.matchesAfter(afterText)) {
          owners.set(c.owner.id, c.owner);
          if (owners.size > 1) {
            break;
          }
        }
      }
      // 宾语被排除且没有其他说话人命中 → 回溯前半句找主语（「祖師看見，叫孫悟空道」）
      if (owners.size === 0 && objectCallAt >= 0) {
        const subject: SpeakerCharacterSpec | null = LocalSpeakerResolver.clauseSubjectOf(
          beforeText.substring(0, objectCallAt), candidates);
        if (subject !== null) {
          owners.set(subject.id, subject);
        }
      }
      if (owners.size !== 1) {
        continue;
      }
      let picked: SpeakerCharacterSpec | null = null;
      owners.forEach((v: SpeakerCharacterSpec): void => {
        picked = v;
      });
      if (picked === null) {
        continue;
      }
      const speaker: SpeakerCharacterSpec = picked as SpeakerCharacterSpec;
      const a: ChapterRoleAssignment = new ChapterRoleAssignment();
      a.quoteOrdinal = span.ordinal;
      a.characterId = speaker.id;
      a.characterName = speaker.name;
      a.voicePoolLabel = speaker.poolLabel;
      out.push(a);
    }
    return out;
  }

  /**
   * 「叫X道」结构里排除宾语后，回溯前半句找唯一主语。
   * 例如「忽被祖師看見，叫孫悟空道：」截断到「叫」之前是「忽被祖師看見，」，
   * 命中祖师；找不到或出现多个候选时保守返回 null（不瞎猜）。
   */
  static clauseSubjectOf(context: string,
    candidates: AliasCandidate[]): SpeakerCharacterSpec | null {
    if (context.length === 0) {
      return null;
    }
    const owners: Map<string, SpeakerCharacterSpec> = new Map<string, SpeakerCharacterSpec>();
    for (let i: number = 0; i < candidates.length; i++) {
      const c: AliasCandidate = candidates[i];
      if (c.owner === null) {
        continue;
      }
      const re: RegExp | null = safeCompile(c.escaped
        + LocalSpeakerResolver.SUBJECT_VERB_PATTERN);
      if (re === null) {
        continue;
      }
      const m: RegExpExecArray | null = re.exec(context);
      if (m === null || m.index + m[0].length !== context.length) {
        continue;
      }
      if (!LocalSpeakerResolver.hasWordBoundaryBefore(context, m.index)) {
        continue;
      }
      owners.set(c.owner.id, c.owner);
      if (owners.size > 1) {
        return null;
      }
    }
    let picked: SpeakerCharacterSpec | null = null;
    owners.forEach((v: SpeakerCharacterSpec): void => {
      picked = v;
    });
    return picked as SpeakerCharacterSpec | null;
  }

  /** 建候选别名表：同名/同别名被多人认领时整条丢弃，长的优先匹配 */
  static buildCandidates(characters: SpeakerCharacterSpec[]): AliasCandidate[] {
    const ownersByAlias: Map<string, SpeakerCharacterSpec[]> = new Map<
      string, SpeakerCharacterSpec[]>();
    for (let i: number = 0; i < characters.length; i++) {
      const c: SpeakerCharacterSpec = characters[i];
      const names: string[] = [c.name].concat(c.aliases);
      const seen: Set<string> = new Set<string>();
      for (let j: number = 0; j < names.length; j++) {
        const alias: string = LocalSpeakerResolver.normalizeAlias(names[j]);
        if (alias.length === 0 || seen.has(alias)) {
          continue;
        }
        seen.add(alias);
        const owners: SpeakerCharacterSpec[] = ownersByAlias.get(alias) ?? [];
        let exists: boolean = false;
        for (let k: number = 0; k < owners.length; k++) {
          if (owners[k].id === c.id) {
            exists = true;
            break;
          }
        }
        if (!exists) {
          owners.push(c);
        }
        ownersByAlias.set(alias, owners);
      }
    }
    const out: AliasCandidate[] = [];
    ownersByAlias.forEach((owners: SpeakerCharacterSpec[], alias: string): void => {
      if (owners.length === 1) {
        out.push(new AliasCandidate(alias, owners[0]));
      }
    });
    out.sort((a: AliasCandidate, b: AliasCandidate): number => b.alias.length - a.alias.length);
    return out;
  }
}

/** 便捷函数式入口（与 assignRolesByRules 对齐） */
export function resolveLocalSpeakers(content: string, characters: SpeakerCharacterSpec[],
  before: number = LocalSpeakerResolver.CONTEXT_LENGTH): ChapterRoleAssignment[] {
  return LocalSpeakerResolver.resolve(content, characters, before);
}
