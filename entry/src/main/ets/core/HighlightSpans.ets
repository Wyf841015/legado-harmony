/**
 * 正文高亮：把一段正文按高亮规则切成「带样式的片段」。
 *
 * 上游对应 ui/book/read/… 里把 HighlightRule 应用到正文的渲染链路。
 * 本工程此前只有 HighlightRule 实体与表结构，阅读器完全没有应用高亮规则
 * （grep `HighlightRule` 在 viewmodel/pages 里零命中）—— 本文件补上「切段」这块纯逻辑，
 * 由 ViewModel 调用、ReaderPage 用 Span 渲染。
 *
 * 规则（与上游一致的口径）：
 *   · **不重叠**：按文本位置从左到右扫描，命中处整段归该规则，越过它继续找；
 *     同一位置多条规则都能命中时，position 小的优先（规则列表本身就是这个顺序）
 *   · 匹配单元是**单个段落**，不会跨段匹配（跨段高亮在阅读器里没法正确渲染）
 *   · 正则非法 → 跳过该条（不抛错，不能让一条坏规则让整章不显示）
 *   · targetScope：标题规则只作用于标题行，正文规则只作用于正文行，ALL 都作用
 */
import { safeCompile } from '../rule/SafeRegex';
import {
  HighlightRule, HIGHLIGHT_TARGET_ALL, HIGHLIGHT_TARGET_TITLE, HIGHLIGHT_TARGET_BODY,
  HIGHLIGHT_UNDERLINE_NONE
} from './HighlightRule';

/** 一个渲染片段 */
export class HighlightSpan {
  /** 文字 */
  text: string = '';
  /** 命中的规则下标（-1 = 普通正文） */
  ruleIndex: number = -1;

  constructor(text: string = '', ruleIndex: number = -1) {
    this.text = text;
    this.ruleIndex = ruleIndex;
  }

  /** 是否是普通正文 */
  plain(): boolean {
    return this.ruleIndex < 0;
  }
}

/** 规则是否作用于这一行 */
export function ruleAppliesToLine(rule: HighlightRule, isTitleLine: boolean): boolean {
  if (!rule.enabled) {
    return false;
  }
  if (rule.targetScope === HIGHLIGHT_TARGET_TITLE) {
    return isTitleLine;
  }
  if (rule.targetScope === HIGHLIGHT_TARGET_BODY) {
    return !isTitleLine;
  }
  return rule.targetScope === HIGHLIGHT_TARGET_ALL;
}

/** 一次匹配：起点 + 长度 + 规则下标 */
class Hit {
  start: number = 0;
  length: number = 0;
  ruleIndex: number = -1;
}

/**
 * 把 `text` 切成片段。
 *
 * @param rules 规则列表（调用方已按 position 升序）
 * @param isTitleLine 这一行是不是标题行
 * @returns 片段列表；没有任何命中时返回单个 plain 片段（调用方可据此走快路径）
 */
export function splitByHighlightRules(text: string, rules: HighlightRule[],
  isTitleLine: boolean): HighlightSpan[] {
  const plain: HighlightSpan[] = [new HighlightSpan(text, -1)];
  if (text.length === 0 || rules.length === 0) {
    return plain;
  }

  const hits: Hit[] = [];
  for (let i = 0; i < rules.length; i++) {
    const rule: HighlightRule = rules[i];
    if (!ruleAppliesToLine(rule, isTitleLine)) {
      continue;
    }
    const pattern: string = rule.pattern;
    if (pattern.length === 0) {
      continue;
    }
    // P1: 用户高亮规则走安全编译（原 try/catch 只防语法错，不防灾难性回溯）
    const re: RegExp | null = safeCompile(pattern, 'g');
    if (re === null) {
      continue;
    }
    let guard: number = 0;
    let m: RegExpExecArray | null = re.exec(text);
    while (m !== null && guard < 200) {
      guard++;
      const len: number = m[0].length;
      if (len === 0) {
        // 零宽匹配会让 exec 原地打转，直接前进一位
        re.lastIndex = m.index + 1;
        m = re.exec(text);
        continue;
      }
      const hit: Hit = new Hit();
      hit.start = m.index;
      hit.length = len;
      hit.ruleIndex = i;
      hits.push(hit);
      m = re.exec(text);
    }
  }

  if (hits.length === 0) {
    return plain;
  }

  // 按起点排序；同起点时保持规则顺序（position 小的先命中者胜出）
  hits.sort((a: Hit, b: Hit): number => {
    if (a.start !== b.start) {
      return a.start - b.start;
    }
    return a.ruleIndex - b.ruleIndex;
  });

  // 从左到右取不重叠的命中
  const picked: Hit[] = [];
  let cursor: number = 0;
  for (let i = 0; i < hits.length; i++) {
    const h: Hit = hits[i];
    if (h.start < cursor) {
      continue;
    }
    picked.push(h);
    cursor = h.start + h.length;
  }

  const out: HighlightSpan[] = [];
  let at: number = 0;
  for (let i = 0; i < picked.length; i++) {
    const h: Hit = picked[i];
    if (h.start > at) {
      out.push(new HighlightSpan(text.substring(at, h.start), -1));
    }
    out.push(new HighlightSpan(text.substring(h.start, h.start + h.length), h.ruleIndex));
    at = h.start + h.length;
  }
  if (at < text.length) {
    out.push(new HighlightSpan(text.substring(at), -1));
  }
  return out;
}

/** 该行是否有任何命中（渲染前先判一下，省得白建 Span） */
export function hasHighlight(text: string, rules: HighlightRule[], isTitleLine: boolean): boolean {
  return splitByHighlightRules(text, rules, isTitleLine).length > 1;
}

/** 规则是否有可见装饰（用来过滤「什么都没设」的规则，避免建无用 Span） */
export function hasVisibleDecoration(rule: HighlightRule): boolean {
  return rule.textColor !== undefined || rule.bgColor !== undefined
    || rule.underlineMode !== HIGHLIGHT_UNDERLINE_NONE || rule.fontWeight >= 500
    || rule.isItalic || rule.fontSizeOffset !== 0;
}
