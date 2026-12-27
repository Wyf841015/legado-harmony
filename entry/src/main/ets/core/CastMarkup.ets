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
import { safeCompile } from '../rule/SafeRegex';

/** 一对引号 */
export class QuotePair {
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
export const QUOTE_PAIRS: QuotePair[] = [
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

/* ══════════════════════════ 正则规则 → 分配 ══════════════════════════ */

/**
 * 规则的输入形状（不直接依赖 core/RegexCastRule，便于纯函数测试）。
 * 语义对齐 RegexCastRule：pattern 匹配对话附近文本 → 目的地是「角色 + 声音池」。
 */
export class CastRuleSpec {
  /** 角色名（写进分配的 characterName；空则本条不产生角色分配） */
  name: string = '';
  /** 匹配片段 */
  pattern: string = '';
  /** 是否按正则解释 pattern */
  useRegex: boolean = true;
  /** 声音池展示名（写进 voicePoolLabel；空 = 只按角色名走） */
  poolLabel: string = '';
  /** 变声器预设名 */
  voiceEffect: string = '';
  /** 是否启用 */
  enabled: boolean = true;
  /** 顺序（小的先匹配） */
  order: number = 0;
  /** 限定书（书名或源地址子串；空 = 不限） */
  scope: string = '';
  /** 排除书（空 = 不排除） */
  excludeScope: string = '';
}

/** 规则是否适用于这本书（与上游 scope/excludeScope 同语义：子串匹配） */
export function ruleAppliesTo(rule: CastRuleSpec, bookScope: string): boolean {
  if (rule.excludeScope.length > 0 && bookScope.indexOf(rule.excludeScope) >= 0) {
    return false;
  }
  if (rule.scope.length > 0 && bookScope.indexOf(rule.scope) < 0) {
    return false;
  }
  return true;
}

/**
 * 规则命中的上下文：**上一段引号结束之后**到本引号结束之间，最多往前 `before` 字符。
 *
 * ⚠ 必须从上一段引号之后开始截：否则「张三说：“来了。”李四答：“走了。”」的第二句
 * 上下文会把张三也带进来，张三的规则会重复命中（实测踩过，3 句全归张三）。
 * 说话人只看紧邻本句的引导语才符合实际语感。
 */
function matchContextOf(content: string, span: QuoteSpan, guideFrom: number, before: number): string {
  const from: number = Math.max(guideFrom, span.start - before);
  return content.substring(from, span.end);
}

/** 一条规则在给定上下文里是否命中 */
function ruleHits(rule: CastRuleSpec, context: string): boolean {
  const pattern: string = rule.pattern;
  if (pattern.length === 0) {
    return false;
  }
  if (!rule.useRegex) {
    return context.indexOf(pattern) >= 0;
  }
  try {
    // P1-5: 用户角色规则走统一安全编译，高危正则跳过（原来直接 new RegExp 会卡 UI）
    const re: RegExp | null = safeCompile(pattern);
    if (re === null) {
      return false;
    }
    return re.test(context);
  } catch (e) {
    // 非法正则当作字面串处理（保守：至少不会让整章报废）
    return context.indexOf(pattern) >= 0;
  }
}

/**
 * 按规则为整章生成角色分配（不落库，纯计算）。
 *
 * 每个开引号取**第一条命中**的启用规则（order 小的优先，同 order 按传入顺序），
 * 与上游「正则规则自上而下首个命中」一致。
 *
 * @param before 上下文向前取多少字符（默认 60，够覆盖「某某说道：」这类引导语）
 */
export function assignRolesByRules(content: string, rules: CastRuleSpec[], bookScope: string,
  before: number = 60): ChapterRoleAssignment[] {
  const out: ChapterRoleAssignment[] = [];
  if (content.length === 0 || rules.length === 0) {
    return out;
  }
  const usable: CastRuleSpec[] = [];
  for (let i = 0; i < rules.length; i++) {
    const r: CastRuleSpec = rules[i];
    if (r.enabled && r.name.trim().length > 0 && ruleAppliesTo(r, bookScope)) {
      usable.push(r);
    }
  }
  if (usable.length === 0) {
    return out;
  }
  usable.sort((a: CastRuleSpec, b: CastRuleSpec): number => a.order - b.order);

  const spans: QuoteSpan[] = findQuoteSpans(content);
  let prevEnd: number = 0;
  for (let i = 0; i < spans.length; i++) {
    const span: QuoteSpan = spans[i];
    const context: string = matchContextOf(content, span, prevEnd, before);
    prevEnd = span.end;
    for (let j = 0; j < usable.length; j++) {
      const rule: CastRuleSpec = usable[j];
      if (!ruleHits(rule, context)) {
        continue;
      }
      const a: ChapterRoleAssignment = new ChapterRoleAssignment();
      a.quoteOrdinal = span.ordinal;
      a.characterName = rule.name.trim();
      a.voicePoolLabel = rule.poolLabel.trim();
      a.voiceEffect = rule.voiceEffect;
      out.push(a);
      break;
    }
  }
  return out;
}
