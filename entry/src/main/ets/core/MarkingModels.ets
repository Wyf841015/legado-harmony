/**
 * 划线/高亮的 domain 模型与锚点定位（GAP-P0-03）
 *
 * 对照上游：
 *   · `domain/model/BookContentProcessModels.kt`  —— TextProcessAnchor / TextProcessStyle / MarkingEffect
 *   · `domain/model/BookContentProcessEngine.kt`  —— normalizeProcessText / findTargetRange
 *
 * ── 为什么单独一个文件 ──
 * 实体 `core/BookMarking.ets` 只管「一行数据长什么样」，且明确约定
 * 「anchorJson / styleJson 由 domain 层序列化，本层只承载不解析」。
 * 本文件就是那个 domain 层：定义锚点/样式模型、负责 JSON 编解码、负责定位。
 * 两者分开后，实体层保持零依赖，本文件仅依赖 theme/PresetPalettes 的纯色板常量
 * （不含 ArkUI/AppStorage），同样可在 Node 侧逐条断言，不必上真机试错。
 *
 * ── 为什么定位要在这里而不是页面里 ──
 * 同一段文字在章内可能出现多次、正文可能被替换规则改写、换行与全角空格不一致 ——
 * 这些都要靠「文本匹配 + 就近位置 + 去空白兜底」三级容错。放在纯逻辑层可以直接
 * 在 Node 里逐条断言，不必上真机试错。
 */
import { PresetPalettes } from '../theme/PresetPalettes';

/* ══════════════════════════════════════════════════════════════
   表名
   ══════════════════════════════════════════════════════════════ */

/** 表名（与上游 BookMarking @Entity(tableName = "book_marks") 一致） */
export const BOOK_MARKING_TABLE: string = 'book_marks';

/** 按书+章查标记的复合索引名 */
export const BOOK_MARKING_INDEX: string = 'index_book_marks_bookUrl_chapterIndex';

/* ══════════════════════════════════════════════════════════════
   划线效果（对齐上游 MarkingEffect 枚举）
   ══════════════════════════════════════════════════════════════ */

/** 单实线 */
export const MARK_SOLID: string = 'solid';
/** 波浪线 */
export const MARK_WAVE: string = 'wave';
/** 虚线 */
export const MARK_DASHED: string = 'dashed';
/** 删除线 */
export const MARK_STRIKE: string = 'strike';
/** 荧光笔（下划线模式 7） */
export const MARK_HIGHLIGHT: string = 'highlight';
/** 背景色块 */
export const MARK_BG: string = 'bg';
/** 字体变色 */
export const MARK_TEXT: string = 'text';

/** 全部效果，UI 按此顺序排色块（与上游枚举顺序一致） */
export const MARKING_EFFECTS: string[] = [
  MARK_SOLID, MARK_WAVE, MARK_DASHED, MARK_STRIKE, MARK_HIGHLIGHT, MARK_BG, MARK_TEXT,
];

/** 标记默认颜色：绿色（与 PresetPalettes / 上游 MarkingEffect.DEFAULT_COLOR 同源） */
export const MARKING_DEFAULT_COLOR: number = PresetPalettes.MARKING_DEFAULT;

/* 下划线模式（对齐 Android Paint / 上游 underlineMode 取值） */
export const UNDERLINE_NONE: number = 0;
export const UNDERLINE_SOLID: number = 1;
export const UNDERLINE_DASHED: number = 2;
export const UNDERLINE_WAVE: number = 3;
export const UNDERLINE_STRIKE: number = 6;
export const UNDERLINE_HIGHLIGHT: number = 7;

/** 背景色统一叠加的透明度（约 20%），与 PresetPalettes.markingBgAlphaMask() 同源 */
export const BG_ALPHA_MASK: number = PresetPalettes.MARKING_BG_ALPHA_MASK;

/* ══════════════════════════════════════════════════════════════
   样式
   ══════════════════════════════════════════════════════════════ */

/**
 * 文本样式。
 *
 * 颜色字段用 `number | undefined` 而不是哨兵值：Android 的 Int 颜色高 8 位是 alpha，
 * 0xFFFFFFFF（不透明白）转成有符号 32 位就是 -1，拿 -1 当「未设置」会误判。
 */
export class TextProcessStyle {
  /** 字体色；undefined = 不改字体色 */
  textColor: number | undefined = undefined;
  /** 背景色；undefined = 不画背景 */
  bgColor: number | undefined = undefined;
  /** 下划线模式，见 UNDERLINE_* */
  underlineMode: number = UNDERLINE_NONE;
  /** 下划线颜色；undefined = 不画线 */
  underlineColor: number | undefined = undefined;
  /** 线宽 */
  underlineWidth: number = 1;
  /** 线与文字的垂直间距 */
  underlineOffset: number = 2;
  /** 自定义 SVG 线型路径；空串 = 不用 */
  underlineSvgPath: string = '';
}

/** 效果 + 颜色 → 样式（对齐上游 MarkingEffect.toStyle） */
export function effectToStyle(effect: string, color: number): TextProcessStyle {
  const s: TextProcessStyle = new TextProcessStyle();
  if (effect === MARK_WAVE) {
    s.underlineMode = UNDERLINE_WAVE;
    s.underlineColor = color;
  } else if (effect === MARK_DASHED) {
    s.underlineMode = UNDERLINE_DASHED;
    s.underlineColor = color;
  } else if (effect === MARK_STRIKE) {
    s.underlineMode = UNDERLINE_STRIKE;
    s.underlineColor = color;
  } else if (effect === MARK_HIGHLIGHT) {
    s.underlineMode = UNDERLINE_HIGHLIGHT;
    s.underlineColor = color;
  } else if (effect === MARK_BG) {
    // 背景只保留 RGB，再统一叠 20% 透明
    s.bgColor = ((color & 0x00FFFFFF) | BG_ALPHA_MASK) >>> 0;
  } else if (effect === MARK_TEXT) {
    s.textColor = color;
  } else {
    // 未知效果回退单实线 —— 不能返回空样式，否则用户点了划线看不到任何变化
    s.underlineMode = UNDERLINE_SOLID;
    s.underlineColor = color;
  }
  return s;
}

/** 从样式反推效果（编辑已有标记时预填色块；未知下划线模式回退单实线） */
export function effectFromStyle(style: TextProcessStyle | undefined): string {
  if (style === undefined) {
    return MARK_SOLID;
  }
  const m: number = style.underlineMode;
  if (m === UNDERLINE_SOLID) {
    return MARK_SOLID;
  }
  if (m === UNDERLINE_WAVE) {
    return MARK_WAVE;
  }
  if (m === UNDERLINE_DASHED) {
    return MARK_DASHED;
  }
  if (m === UNDERLINE_STRIKE) {
    return MARK_STRIKE;
  }
  if (m === UNDERLINE_HIGHLIGHT) {
    return MARK_HIGHLIGHT;
  }
  if (style.bgColor !== undefined) {
    return MARK_BG;
  }
  if (style.textColor !== undefined) {
    return MARK_TEXT;
  }
  return MARK_SOLID;
}

/**
 * 取「展示色」：下划线取线色，背景剥掉 alpha 取底色，字体取字色。
 * 色块按钮的选中态填充、列表里的示例色都用它。
 */
export function styleDisplayColor(style: TextProcessStyle | undefined): number {
  if (style === undefined) {
    return MARKING_DEFAULT_COLOR;
  }
  if (style.underlineColor !== undefined) {
    return style.underlineColor >>> 0;
  }
  if (style.bgColor !== undefined) {
    return ((style.bgColor & 0x00FFFFFF) | 0xFF000000) >>> 0;
  }
  if (style.textColor !== undefined) {
    return style.textColor >>> 0;
  }
  return MARKING_DEFAULT_COLOR;
}

/**
 * 样式是否等价于「只划线不写笔记」的空样式。
 * 用于列表里区分「划线」与「笔记」两种条目。
 */
export function isEmptyStyle(style: TextProcessStyle | undefined): boolean {
  if (style === undefined) {
    return true;
  }
  return style.underlineMode === UNDERLINE_NONE &&
    style.textColor === undefined && style.bgColor === undefined &&
    style.underlineColor === undefined;
}

/* ══════════════════════════════════════════════════════════════
   锚点
   ══════════════════════════════════════════════════════════════ */

/**
 * 章节内定位锚点。
 *
 * 存「选了什么 + 大致在哪 + 前后文」而不是绝对偏移：
 * 正文被替换规则改写后绝对偏移会失效，靠文本匹配 + 就近位置更稳。
 */
export class TextProcessAnchor {
  /** 章节序号 */
  chapterIndex: number = 0;
  /** 章节内大致字符位置（多次出现时用来挑最近的一处） */
  chapterPosition: number = 0;
  /** 规范化后的选中文本 */
  selectedText: string = '';
  /** 前文片段（将来做更精确消歧用） */
  contextBefore: string = '';
  /** 后文片段 */
  contextAfter: string = '';
  /** 规范化文本的 MD5；上层算好传进来，本文件不引 crypto */
  normalizedTextHash: string = '';
}

/** 定位结果：原文里的字符区间 [start, end) */
export class AnchorRange {
  start: number = 0;
  end: number = 0;

  /** 区间长度 */
  length(): number {
    return this.end - this.start;
  }

  /** 从正文里切出这一段 */
  slice(content: string): string {
    return content.substring(this.start, this.end);
  }
}

/* ══════════════════════════════════════════════════════════════
   文本规范化
   ══════════════════════════════════════════════════════════════ */

/** 规范化时剥掉的字符：码点 <= 0x20 的控制符/空格，以及全角空格 */
function isTrimWhitespace(ch: string): boolean {
  return ch.charCodeAt(0) <= 0x20 || ch === '\u3000';
}

/** 匹配时视作等价的空白：半角空白族 + 全角空格 + 不间断空格 */
function isMatchingWhitespace(ch: string): boolean {
  return ch === '\u3000' || ch === ' ' || ch === '\t' || ch === '\n' ||
    ch === '\r' || ch === '\f' || ch === '\v' || ch === '\u00a0';
}

/** 只剥两端 */
function trimProcessWhitespace(s: string): string {
  let start: number = 0;
  let end: number = s.length;
  while (start < end && isTrimWhitespace(s.charAt(start))) {
    start++;
  }
  while (end > start && isTrimWhitespace(s.charAt(end - 1))) {
    end--;
  }
  return s.substring(start, end);
}

/**
 * 规范化选中文本：逐行剥两端空白（含全角空格），再整体剥两端。
 * 对齐 Kotlin `text.lines().joinToString("\n"){ it.trim{...} }.trim()`。
 */
export function normalizeProcessText(text: string): string {
  if (text.length === 0) {
    return '';
  }
  const lines: string[] = text.split(/\r\n|\n|\r/);
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    out.push(trimProcessWhitespace(lines[i]));
  }
  return trimProcessWhitespace(out.join('\n'));
}

/** 去空白后的文本 + 每个字符在原文里的下标 */
class NormalizedText {
  text: string = '';
  sourceIndices: number[] = [];
}

function normalizeForMatching(text: string): NormalizedText {
  const chars: string[] = [];
  const idx: number[] = [];
  for (let i = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (!isMatchingWhitespace(ch)) {
      chars.push(ch);
      idx.push(i);
    }
  }
  const n: NormalizedText = new NormalizedText();
  n.text = chars.join('');
  n.sourceIndices = idx;
  return n;
}

/* ══════════════════════════════════════════════════════════════
   定位
   ══════════════════════════════════════════════════════════════ */

/** 所有出现位置里取离 approximatePosition 最近的那个；找不到返回 -1 */
function findClosestOccurrence(
  content: string, selectedText: string, approximatePosition: number,
): number {
  if (selectedText.length === 0) {
    return -1;
  }
  let match: number = content.indexOf(selectedText);
  if (match < 0) {
    return -1;
  }
  let closest: number = match;
  let closestDistance: number = Math.abs(match - approximatePosition);
  while (match >= 0) {
    const distance: number = Math.abs(match - approximatePosition);
    if (distance < closestDistance) {
      closest = match;
      closestDistance = distance;
    }
    match = content.indexOf(selectedText, match + 1);
  }
  return closest;
}

/** 去空白匹配，命中后把下标映射回原文 */
function findClosestNormalizedOccurrence(
  normalizedContent: NormalizedText,
  normalizedSelectedText: string,
  approximatePosition: number,
): AnchorRange | null {
  if (normalizedSelectedText.length === 0) {
    return null;
  }
  let match: number = normalizedContent.text.indexOf(normalizedSelectedText);
  if (match < 0) {
    return null;
  }
  let closestStart: number = normalizedContent.sourceIndices[match];
  let closestEnd: number =
    normalizedContent.sourceIndices[match + normalizedSelectedText.length - 1] + 1;
  let closestDistance: number = Math.abs(closestStart - approximatePosition);
  while (match >= 0) {
    const sourceStart: number = normalizedContent.sourceIndices[match];
    const distance: number = Math.abs(sourceStart - approximatePosition);
    if (distance < closestDistance) {
      closestStart = sourceStart;
      closestEnd = normalizedContent.sourceIndices[match + normalizedSelectedText.length - 1] + 1;
      closestDistance = distance;
    }
    match = normalizedContent.text.indexOf(normalizedSelectedText, match + 1);
  }
  const r: AnchorRange = new AnchorRange();
  r.start = closestStart;
  r.end = closestEnd;
  return r;
}

/**
 * 锚点 → 正文里的字符区间。
 *
 * 三级容错（对齐上游 findTargetRange）：
 *   ① 原文精准匹配，多次出现时取离 chapterPosition 最近的一处
 *   ② 规范化（逐行 trim）后再匹配
 *   ③ 两边都去掉所有空白再匹配，命中后下标映射回原文
 *
 * 三级都失败返回 null。**调用方不得抛异常**：正文被替换规则改写后锚点失效属正常，
 * 不该让整章渲染失败；把它当作「这条标记暂时定位不到」跳过即可。
 */
export function resolveAnchorRange(content: string, anchor: TextProcessAnchor): AnchorRange | null {
  if (content.length === 0) {
    return null;
  }
  const approx: number = anchor.chapterPosition;

  // 候选：原文 / 规范化文本，各自 trim，去空去重
  const candidates: string[] = [];
  const c1: string = anchor.selectedText.trim();
  if (c1.length > 0) {
    candidates.push(c1);
  }
  const c2: string = normalizeProcessText(anchor.selectedText).trim();
  if (c2.length > 0 && candidates.indexOf(c2) < 0) {
    candidates.push(c2);
  }
  if (candidates.length === 0) {
    return null;
  }

  // ①② 精准（规范化后的候选也算精准）
  for (let i = 0; i < candidates.length; i++) {
    const pos: number = findClosestOccurrence(content, candidates[i], approx);
    if (pos >= 0) {
      const r: AnchorRange = new AnchorRange();
      r.start = pos;
      r.end = pos + candidates[i].length;
      return r;
    }
  }

  // ③ 去空白匹配
  const nc: NormalizedText = normalizeForMatching(content);
  for (let i = 0; i < candidates.length; i++) {
    const nsel: string = normalizeForMatching(candidates[i]).text;
    if (nsel.length === 0) {
      continue;
    }
    const r: AnchorRange | null = findClosestNormalizedOccurrence(nc, nsel, approx);
    if (r !== null) {
      return r;
    }
  }
  return null;
}

/**
 * 在整章里找出某个锚点选中的全部出现区间（按位置升序）。
 * 用于「同一句话被划了多处」时的高亮，以及调试面板展示。
 */
export function findAllAnchorRanges(content: string, selectedText: string): AnchorRange[] {
  const out: AnchorRange[] = [];
  const needle: string = normalizeProcessText(selectedText).trim();
  if (content.length === 0 || needle.length === 0) {
    return out;
  }
  let from: number = 0;
  while (from <= content.length - needle.length) {
    const pos: number = content.indexOf(needle, from);
    if (pos < 0) {
      break;
    }
    const r: AnchorRange = new AnchorRange();
    r.start = pos;
    r.end = pos + needle.length;
    out.push(r);
    from = pos + 1;
  }
  return out;
}

/* ══════════════════════════════════════════════════════════════
   JSON 编解码（GSON 的等价手写版）
   ══════════════════════════════════════════════════════════════ */

function numOr(v: ESObject, fallback: number): number {
  return typeof v === 'number' ? (v as number) : fallback;
}

function numOrUndef(v: ESObject): number | undefined {
  return typeof v === 'number' ? (v as number) : undefined;
}

function strOrEmpty(v: ESObject): string {
  return typeof v === 'string' ? (v as string) : '';
}

/** 锚点 → JSON */
export function serializeAnchor(a: TextProcessAnchor): string {
  const o: Record<string, ESObject> = {
    'chapterIndex': a.chapterIndex,
    'chapterPosition': a.chapterPosition,
    'selectedText': a.selectedText,
    'contextBefore': a.contextBefore,
    'contextAfter': a.contextAfter,
    'normalizedTextHash': a.normalizedTextHash,
  };
  return JSON.stringify(o);
}

/**
 * JSON → 锚点。
 * 脏数据一律降级成空锚点而不是抛异常：库里可能存着旧版本或手改坏的 JSON，
 * 一条坏数据不该让整本书的标记全部失效。
 */
export function parseAnchor(json: string): TextProcessAnchor {
  const a: TextProcessAnchor = new TextProcessAnchor();
  if (json === undefined || json === null || json.length === 0) {
    return a;
  }
  let raw: ESObject = undefined;
  try {
    raw = JSON.parse(json) as ESObject;
  } catch (e) {
    return a;
  }
  if (raw === undefined || raw === null) {
    return a;
  }
  a.chapterIndex = numOr(raw['chapterIndex'], 0);
  a.chapterPosition = numOr(raw['chapterPosition'], 0);
  a.selectedText = strOrEmpty(raw['selectedText']);
  a.contextBefore = strOrEmpty(raw['contextBefore']);
  a.contextAfter = strOrEmpty(raw['contextAfter']);
  a.normalizedTextHash = strOrEmpty(raw['normalizedTextHash']);
  return a;
}

/** 样式 → JSON（未设置的字段不写，避免 undefined 变 null） */
export function serializeStyle(s: TextProcessStyle): string {
  const o: Record<string, ESObject> = {
    'underlineMode': s.underlineMode,
    'underlineWidth': s.underlineWidth,
    'underlineOffset': s.underlineOffset,
  };
  if (s.textColor !== undefined) {
    o['textColor'] = s.textColor;
  }
  if (s.bgColor !== undefined) {
    o['bgColor'] = s.bgColor;
  }
  if (s.underlineColor !== undefined) {
    o['underlineColor'] = s.underlineColor;
  }
  if (s.underlineSvgPath.length > 0) {
    o['underlineSvgPath'] = s.underlineSvgPath;
  }
  return JSON.stringify(o);
}

/** JSON → 样式；空串/坏 JSON 返回 undefined（调用方回退默认样式） */
export function parseStyle(json: string): TextProcessStyle | undefined {
  if (json === undefined || json === null || json.length === 0) {
    return undefined;
  }
  let raw: ESObject = undefined;
  try {
    raw = JSON.parse(json) as ESObject;
  } catch (e) {
    return undefined;
  }
  if (raw === undefined || raw === null) {
    return undefined;
  }
  const s: TextProcessStyle = new TextProcessStyle();
  s.underlineMode = numOr(raw['underlineMode'], UNDERLINE_NONE);
  s.underlineWidth = numOr(raw['underlineWidth'], 1);
  s.underlineOffset = numOr(raw['underlineOffset'], 2);
  s.textColor = numOrUndef(raw['textColor']);
  s.bgColor = numOrUndef(raw['bgColor']);
  s.underlineColor = numOrUndef(raw['underlineColor']);
  s.underlineSvgPath = strOrEmpty(raw['underlineSvgPath']);
  return s;
}

/**
 * 一条标记在正文里解析出的可渲染区间。
 * 由 resolveMarkingSpans() 产出，渲染层直接按 start 升序叠加。
 */
export class MarkingSpan {
  /** 对应 BookMarking.id */
  markId: string = '';
  /** 区间起点（含） */
  start: number = 0;
  /** 区间终点（不含） */
  end: number = 0;
  /** 样式；undefined = 用默认下划线 */
  style: TextProcessStyle | undefined = undefined;
  /** 备注（渲染提示点用） */
  note: string = '';
  /** 是否带备注 */
  hasNote: boolean = false;
}

/** resolveMarkingSpans 的输入：只需要 id / 锚点 JSON / 样式 JSON / 备注 */
export class MarkingInput {
  markId: string = '';
  anchorJson: string = '';
  styleJson: string = '';
  note: string = '';
}

/**
 * 把一批标记解析成正文里的可渲染区间。
 *
 * 规则：
 *   · 锚点解析失败的条**直接跳过**（正文被替换规则改过是正常现象，不能整章失败）
 *   · 空区间跳过（start === end）
 *   · 结果按 start 升序，start 相同按 end 降序（外层先画，内层后画，视觉上是嵌套）
 *   · 允许重叠（同一句话被划了两种颜色时两段都要出现，渲染层自行决定图层）
 *
 * @returns resolved 成功的区间；resolvedCount / skippedCount 供 UI 提示
 */
export function resolveMarkingSpans(
  content: string, marks: MarkingInput[],
): MarkingSpan[] {
  const out: MarkingSpan[] = [];
  for (let i = 0; i < marks.length; i++) {
    const m: MarkingInput = marks[i];
    const anchor: TextProcessAnchor = parseAnchor(m.anchorJson);
    const range: AnchorRange | null = resolveAnchorRange(content, anchor);
    if (range === null || range.start >= range.end) {
      continue;
    }
    const sp: MarkingSpan = new MarkingSpan();
    sp.markId = m.markId;
    sp.start = range.start;
    sp.end = range.end;
    sp.style = parseStyle(m.styleJson);
    sp.note = m.note;
    sp.hasNote = m.note.trim().length > 0;
    out.push(sp);
  }
  out.sort((a: MarkingSpan, b: MarkingSpan): number => {
    if (a.start !== b.start) {
      return a.start - b.start;
    }
    return b.end - a.end;
  });
  return out;
}

/** 统计有多少条标记能在当前正文里定位到（UI 用来提示「N 条标记因正文变更已失效」） */
export function countResolvable(content: string, marks: MarkingInput[]): number {
  let n: number = 0;
  for (let i = 0; i < marks.length; i++) {
    const anchor: TextProcessAnchor = parseAnchor(marks[i].anchorJson);
    if (resolveAnchorRange(content, anchor) !== null) {
      n++;
    }
  }
  return n;
}

/**
 * 去重用的规范化：空白折叠。
 *
 * 与 `normalizeProcessText`（只逐行去两端，对齐上游）不同，这里把**连续的空白折成一个空格**。
 * 原因：用户两次框选同一段正文，第一次跨行、第二次在同一行多打了空格，
 * 逐行 trim 后文本不同 → 上游会插入两条重复标记。
 * 折叠后两者一致，配合 chapterPosition 就能正确判为同一处。
 *
 * 只折叠不删除：`第一行 第二行` 与 `第一行第二行` 仍然不同，
 * 避免把「有空格」和「没空格」两种真正不同的文本误并。
 */
export function normalizeForDedup(text: string): string {
  if (text.length === 0) {
    return '';
  }
  const lines: string[] = text.split(/\r\n|\n|\r/);
  const kept: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const t: string = trimProcessWhitespace(lines[i]);
    if (t.length > 0) {
      kept.push(t);
    }
  }
  let joined: string = kept.join(' ');
  // 段内多空格/制表符/全角空格也折叠成一个半角空格
  const parts: string[] = [];
  let inWs: boolean = false;
  for (let i = 0; i < joined.length; i++) {
    const ch: string = joined.charAt(i);
    if (isMatchingWhitespace(ch)) {
      if (!inWs) {
        parts.push(' ');
        inWs = true;
      }
    } else {
      parts.push(ch);
      inWs = false;
    }
  }
  return trimProcessWhitespace(parts.join(''));
}

/* ══════════════════════════════════════════════════════════════
   段落级切分（渲染桥）
   ══════════════════════════════════════════════════════════════ */

/** 渲染片段：一段文字 + 它命中的标记 */
export class MarkingFragment {
  /** 文字 */
  text: string = '';
  /** 命中的标记在入参 spans 里的下标；-1 = 普通正文 */
  spanIndex: number = -1;
  /** 命中标记的样式 */
  style: TextProcessStyle | undefined = undefined;
  /** 是否带备注 */
  hasNote: boolean = false;
  /** 备注内容 */
  note: string = '';
  /** 命中标记的 id */
  markId: string = '';

  /** 是否是普通正文（无标记） */
  plain(): boolean {
    return this.spanIndex < 0;
  }
}

/**
 * 把章内坐标的标记区间裁到某一段内，并换算成「段内相对坐标」。
 *
 * @param spans 章内坐标的标记区间（来自 resolveMarkingSpans）
 * @param paraStart 该段在章内的起始字符下标
 * @param paraLength 该段字符长度
 * @returns 新的 MarkingSpan（start/end 已减去 paraStart 并裁剪到 [0, paraLength]）；
 *          与该段无交集的条不会出现在结果里
 */
export function clipSpansToParagraph(
  spans: MarkingSpan[], paraStart: number, paraLength: number,
): MarkingSpan[] {
  const out: MarkingSpan[] = [];
  if (paraLength <= 0) {
    return out;
  }
  const paraEnd: number = paraStart + paraLength;
  for (let i = 0; i < spans.length; i++) {
    const sp: MarkingSpan = spans[i];
    const s: number = Math.max(sp.start, paraStart);
    const e: number = Math.min(sp.end, paraEnd);
    if (s >= e) {
      continue;
    }
    const c: MarkingSpan = new MarkingSpan();
    c.markId = sp.markId;
    c.start = s - paraStart;
    c.end = e - paraStart;
    c.style = sp.style;
    c.note = sp.note;
    c.hasNote = sp.hasNote;
    out.push(c);
  }
  return out;
}

/** 切分时用的一次命中 */
class MarkingHit {
  start: number = 0;
  end: number = 0;
  spanIndex: number = -1;
}

/**
 * 把一段文字按标记区间切成「带样式的片段」。
 *
 * 口径（与 `splitByHighlightRules` 保持一致）：
 *   · **不重叠**：从左到右扫描，命中处整段归该标记，越过它继续
 *   · 同一位置多条命中时取**更长的**那条（外层包内层，视觉上先画大的）
 *   · 区间越界自动裁剪到文本长度内（正文被改写后锚点可能偏出）
 *   · 没有任何命中时返回单个 plain 片段（调用方据此走纯 Text 快路径）
 *
 * @param text 段落文本
 * @param spans 该段内的标记（**段内相对坐标**，用 clipSpansToParagraph 得到）
 */
export function splitByMarkingSpans(text: string, spans: MarkingSpan[]): MarkingFragment[] {
  const plain: MarkingFragment[] = [];
  const whole: MarkingFragment = new MarkingFragment();
  whole.text = text;
  plain.push(whole);
  if (text.length === 0 || spans.length === 0) {
    return plain;
  }

  // 收集并裁剪命中
  const hits: MarkingHit[] = [];
  for (let i = 0; i < spans.length; i++) {
    const sp: MarkingSpan = spans[i];
    const s: number = Math.max(0, Math.min(sp.start, text.length));
    const e: number = Math.max(0, Math.min(sp.end, text.length));
    if (s >= e) {
      continue;
    }
    const h: MarkingHit = new MarkingHit();
    h.start = s;
    h.end = e;
    h.spanIndex = i;
    hits.push(h);
  }
  if (hits.length === 0) {
    return plain;
  }
  // 起点升序；同起点长的在前
  hits.sort((a: MarkingHit, b: MarkingHit): number => {
    if (a.start !== b.start) {
      return a.start - b.start;
    }
    return b.end - a.end;
  });

  const out: MarkingFragment[] = [];
  let cursor: number = 0;
  let i: number = 0;
  while (i < hits.length) {
    const h: MarkingHit = hits[i];
    if (h.start < cursor) {
      // 与已画区间重叠：跳过（先到先得，避免同一段被画两次）
      i++;
      continue;
    }
    if (h.start > cursor) {
      const gap: MarkingFragment = new MarkingFragment();
      gap.text = text.substring(cursor, h.start);
      out.push(gap);
    }
    const frag: MarkingFragment = new MarkingFragment();
    frag.text = text.substring(h.start, h.end);
    frag.spanIndex = h.spanIndex;
    const src: MarkingSpan = spans[h.spanIndex];
    frag.style = src.style;
    frag.hasNote = src.hasNote;
    frag.note = src.note;
    frag.markId = src.markId;
    out.push(frag);
    cursor = h.end;
    i++;
  }
  if (cursor < text.length) {
    const tail: MarkingFragment = new MarkingFragment();
    tail.text = text.substring(cursor);
    out.push(tail);
  }
  return out;
}

/* ══════════════════════════════════════════════════════════════
   去重键
   ══════════════════════════════════════════════════════════════ */

/**
 * 同一处划线重复保存应该更新而不是新增。
 *
 * 判定键对齐上游 `SaveMarkingUseCase.find`：书名 + 作者 + 章节 + 章内位置 + 规范化文本。
 * 分隔符用 `\u0001`：正文里不可能出现这个控制符，避免 `a|b` 与 `a+b` 撞键。
 */
export function markingDedupKey(
  bookName: string, bookAuthor: string,
  chapterIndex: number, chapterPosition: number, normalizedText: string,
): string {
  return [bookName, bookAuthor, `${chapterIndex}`, `${chapterPosition}`, normalizedText]
    .join('\u0001');
}

/**
 * 一条标记的去重键。
 * 文本部分走 `normalizeForDedup`（空白折叠），比上游的逐行 trim 更稳 ——
 * 跨行/多空格的两次框选会被正确判为同一处，而不是插入两条。
 */
export function anchorDedupKey(
  bookName: string, bookAuthor: string, chapterIndex: number, anchor: TextProcessAnchor,
): string {
  return markingDedupKey(
    bookName, bookAuthor, chapterIndex,
    anchor.chapterPosition, normalizeForDedup(anchor.selectedText));
}
