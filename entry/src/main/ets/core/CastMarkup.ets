/**
 * 多角色朗读的两块纯逻辑：**标记注入** 与 **按角色取音色**。
 *
 * 上游对应：
 *   · 注入           → feature/reader/core/cast/CastMarkerInjector（把 chapter_role_assignments
 *                      变成正文里的 `<<角色名（声音池）>>` 标记）
 *   · 取音色         → help/readaloud/cast/CastVoiceResolver + book_voice_bindings
 *
 * 都做成纯函数：输入是「分配行 / 角色行」，不碰数据库、不碰 prefs，
 * 这样注入的边界条件（越界序号、半截引号、开引号不配对）可以在本机全测。
 */
import { CastSyntaxConfig, markerTextOf, parseMarkerOf } from './CastSyntax';
import { ChapterRoleAssignment, CHAPTER_ROLE_QUOTE_CHARS } from './ChapterRoleAssignment';

/** 一对引号 */
class QuotePair {
  /** 开引号字符 */
  open: string = '';
  /** 对应的闭引号字符 */
  close: string = '';

  constructor(open: string, close: string) {
    this.open = open;
    this.close = close;
  }
}

/**
 * 引号配对表（与上游 ContentProcessor 的计数口径一致）。
 * 弯引号/直角引号/直引号各一对；单引号 `'` 也计入（与上游同一份字符集合）。
 */
const QUOTE_PAIRS: QuotePair[] = [
  new QuotePair('\u201C', '\u201D'),  // “ ”
  new QuotePair('\u2018', '\u2019'),  // ‘ ’
  new QuotePair('\u300C', '\u300D'),  // 「 」
  new QuotePair('\u300E', '\u300F'),  // 『 』
  new QuotePair('"', '"'),
  new QuotePair('\'', '\'')
];

/** 一段被引号包起来的对话 */
export class QuoteSpan {
  /** 开引号在正文里的下标（含） */
  start: number = 0;
  /** 闭引号之后一位（不含） */
  end: number = 0;
  /** 第几个开引号（1 起，与 chapter_role_assignments.quoteOrdinal 同口径） */
  ordinal: number = 0;
}

/**
 * 扫出正文里所有成对引号的区间。
 * 不成对的（只有开引号没有闭引号）**不计数**，直接跳过 —— 与上游 `quoteOrdinal`
 * 只在配对成功时才自增保持一致，否则一个残缺引号会让后面所有分配错位。
 */
export function findQuoteSpans(content: string): QuoteSpan[] {
  const out: QuoteSpan[] = [];
  let ordinal: number = 0;
  let i: number = 0;
  while (i < content.length) {
    const ch: string = content.charAt(i);
    const pair: QuotePair | null = QUOTE_PAIRS.find((p: QuotePair): boolean => p.open === ch) ?? null;
    if (pair === null) {
      i++;
      continue;
    }
    const closeAt: number = content.indexOf(pair.close, i + 1);
    if (closeAt < 0) {
      // 不配对：不计入序号
      i++;
      continue;
    }
    ordinal++;
    const span: QuoteSpan = new QuoteSpan();
    span.start = i;
    span.end = closeAt + pair.close.length;
    span.ordinal = ordinal;
    out.push(span);
    i = closeAt + pair.close.length;
  }
  return out;
}

/** 注入结果 */
export class CastInjectResult {
  /** 注入后的正文 */
  text: string = '';
  /** 实际注入了几处 */
  injected: number = 0;
  /** 因序号越界/名字非法而跳过的分配数 */
  skipped: number = 0;
}

/**
 * 把角色分配注入正文：在第 N 个开引号**之前**插入 `<<角色名（声音池）>>`。
 *
 * 为什么插在引号前而不是包住整句：朗读链路按「标记 → 其后的句子」理解角色，
 * 这样切句点（句号/引号）不用改，正文原有结构全部保留。
 *
 * 幂等性：如果该位置前面已经有本配置的起始符，就跳过（重复调用不会叠标记）。
 */
export function injectRoleMarkers(content: string, assignments: ChapterRoleAssignment[],
  config: CastSyntaxConfig): CastInjectResult {
  const result: CastInjectResult = new CastInjectResult();
  result.text = content;
  if (content.length === 0 || assignments.length === 0) {
    return result;
  }
  const spans: QuoteSpan[] = findQuoteSpans(content);
  if (spans.length === 0) {
    result.skipped = assignments.length;
    return result;
  }
  const byOrdinal: Map<number, QuoteSpan> = new Map<number, QuoteSpan>();
  for (let i = 0; i < spans.length; i++) {
    byOrdinal.set(spans[i].ordinal, spans[i]);
  }

  // 先按插入位置排序，再从后往前插（避免前面的插入影响后面的下标）
  const inserts: Map<number, string> = new Map<number, string>();
  for (let i = 0; i < assignments.length; i++) {
    const a: ChapterRoleAssignment = assignments[i];
    const span: QuoteSpan | undefined = byOrdinal.get(a.quoteOrdinal);
    if (span === undefined) {
      result.skipped++;
      continue;
    }
    const marker: string = markerTextOf(config, a.characterName, a.voicePoolLabel);
    if (marker.length === 0) {
      result.skipped++;
      continue;
    }
    // 同一位置重复分配：后者覆盖（同一句只能有一个角色）
    inserts.set(span.start, marker);
  }
  if (inserts.size === 0) {
    return result;
  }

  const positions: number[] = [];
  inserts.forEach((marker: string, at: number) => {
    positions.push(at);
  });
  positions.sort((a: number, b: number): number => b - a);

  let text: string = content;
  for (let i = 0; i < positions.length; i++) {
    const at: number = positions[i];
    const marker: string | undefined = inserts.get(at);
    if (marker === undefined) {
      continue;
    }
    // 幂等：紧邻前面若已经是一个**完整标记**（…markEnd 收尾）就跳过。
    // ⚠ 不能只看「前面是不是 markStart」：标记插在引号前，再跑一次时紧邻引号的
    //   是收尾符 `>>` 而不是起始符 `<<`，那样会叠成 `<<甲>><<甲>>`。（实测踩过）
    if (CastMarkup.hasMarkerEndingAt(text, at, config)) {
      continue;
    }
    text = text.substring(0, at) + marker + text.substring(at);
    result.injected++;
  }
  result.text = text;
  return result;
}

/* ══════════════════════════ 按角色取音色 ══════════════════════════ */

/** 一条「角色 → 音色」绑定（来自 cast_characters） */
export class CastVoiceBinding {
  name: string = '';
  poolLabel: string = '';
  voiceId: string = '';
  voiceEffect: string = '';

  constructor(name: string = '', poolLabel: string = '', voiceId: string = '',
    voiceEffect: string = '') {
    this.name = name;
    this.poolLabel = poolLabel;
    this.voiceId = voiceId;
    this.voiceEffect = voiceEffect;
  }
}

/** 匹配强度 */
export enum CastVoiceMatch {
  /** 名字 + 声音池都对上 */
  EXACT = 0,
  /** 只有名字对上（池不同） */
  NAME = 1,
  /** 用旁白/默认音色（没角色或没绑音色） */
  NONE = 2
}

/** 取音色结果 */
export class CastVoicePick {
  voiceId: string = '';
  voiceEffect: string = '';
  match: CastVoiceMatch = CastVoiceMatch.NONE;
}

/**
 * 按 (角色名, 声音池) 取音色。
 *
 * 顺序：完整身份 → 同名任意池 → 默认音色。
 * 只认**已绑音色**的行（voiceId 为空的行等于没配，跳到下一级），
 * 这样用户建了角色却没选音色时不会把朗读变成静音。
 */
export function resolveCastVoice(bindings: CastVoiceBinding[], role: string, pool: string,
  fallbackVoice: string): CastVoicePick {
  const pick: CastVoicePick = new CastVoicePick();
  pick.voiceId = fallbackVoice;
  pick.match = CastVoiceMatch.NONE;
  const name: string = role.trim();
  if (name.length === 0) {
    return pick;
  }
  const poolLabel: string = pool.trim();
  // ① 完整身份
  for (let i = 0; i < bindings.length; i++) {
    const b: CastVoiceBinding = bindings[i];
    if (b.name.trim() === name && b.poolLabel.trim() === poolLabel
      && b.voiceId.trim().length > 0) {
      pick.voiceId = b.voiceId;
      pick.voiceEffect = b.voiceEffect;
      pick.match = CastVoiceMatch.EXACT;
      return pick;
    }
  }
  // ② 同名任意池（有多个时取排在前面的）
  for (let i = 0; i < bindings.length; i++) {
    const b: CastVoiceBinding = bindings[i];
    if (b.name.trim() === name && b.voiceId.trim().length > 0) {
      pick.voiceId = b.voiceId;
      pick.voiceEffect = b.voiceEffect;
      pick.match = CastVoiceMatch.NAME;
      return pick;
    }
  }
  return pick;
}

/** 内部小工具（放在类里便于复用，避免模块级函数散落） */
export class CastMarkup {
  /**
   * 判断 `text[0..at)` 的末尾是不是一个完整的角色标记。
   * 用于注入的幂等判断：紧邻插入点之前是收尾符，且能往前找到配对的起始符。
   */
  static hasMarkerEndingAt(text: string, at: number, config: CastSyntaxConfig): boolean {
    if (at <= 0 || at > text.length) {
      return false;
    }
    const end: string = config.markEnd;
    const start: string = config.markStart;
    if (end.length === 0 || start.length === 0) {
      return false;
    }
    if (!text.substring(at - end.length, at).endsWith(end)) {
      return false;
    }
    const markerEnd: number = at;
    const startAt: number = text.lastIndexOf(start, markerEnd - end.length);
    if (startAt < 0) {
      return false;
    }
    // 起止之间不能跨越另一个收尾符（否则那个标记已经闭合，不是紧邻的这一个）
    const between: string = text.substring(startAt + start.length, markerEnd - end.length);
    if (between.indexOf(end) >= 0) {
      return false;
    }
    // 能解析成合法标记才算「已注入」
    return parseMarkerOf(config, text.substring(startAt, markerEnd)) !== null;
  }
}
