/**
 * 多角色朗读：角色标记在「同一引号内多个朗读段」之间的延续。
 *
 * 背景：
 *   `injectRoleMarkers()` 只在每个分配锚点的开引号前插一次 `<<角色（声音池）>>`；
 *   而 `SpeechSplitter` 会按句末标点把引号内的长对白继续切成多个朗读段
 *   （例如「祖師道：「那山喚名爛桃山。你既吃七次，想是七年了。」」）。
 *   只有第一段带标记，后面的段在 `speakPlanOf()` 里解析不到角色，会回落到旁白音色。
 *
 * 参考项目 `RuleBasedSpeechSegmenter` 把一整段引语作为一个角色段，所以天然不会丢；
 * 这里保留本地的细粒度切句（句级高亮/进度/缓存），改为在切句结果上把**当前引号的
 * 角色标记补到段首**，使每段都能独立路由到同一角色音色。标记在合成前照常由
 * `speakTextOf()` 剥离，不改变实际朗读文本、不改变缓存 key（按去标记文本计算）。
 *
 * 本文件零 @kit 依赖，纯逻辑，可在 Node 中转译后直接断言。
 */
import { CastSyntaxConfig, parseMarkerOf } from '../core/CastSyntax';
import { QUOTE_PAIRS, QuotePair } from '../core/CastMarkup';
import { SpeechSegment, SpeechSplitter, SpeechSplitterConfig } from './SpeechSplitter';

/** 延续结果 */
export class RolePropagationResult {
  /** 补标记后的章节正文 */
  text: string = '';
  /** 补了几处段首标记 */
  inserted: number = 0;
}

/** 只当闭符号、从不作开符号的引号（与上游 CastMarkers.CloseOnlyQuotes 同口径） */
const CLOSE_ONLY_QUOTES: string = '”’」』';

/** 一个未闭合的引号帧 */
class QuoteFrame {
  close: string = '';
  /** 本引号对应的角色标记（整串 `<<角色（池）>>`；空 = 未分配角色） */
  marker: string = '';

  constructor(close: string, marker: string) {
    this.close = close;
    this.marker = marker;
  }
}

/** 扫描到的一个合法标记区间 */
class MarkerSpan {
  from: number = 0;
  to: number = 0;
  raw: string = '';

  constructor(from: number, to: number, raw: string) {
    this.from = from;
    this.to = to;
    this.raw = raw;
  }
}

/** 找给定开引号字符对应的配对 */
function quotePairOf(ch: string): QuotePair | null {
  for (let i: number = 0; i < QUOTE_PAIRS.length; i++) {
    if (QUOTE_PAIRS[i].open === ch) {
      return QUOTE_PAIRS[i];
    }
  }
  return null;
}

/** 段首是否已经是合法角色标记；是则返回标记长度，否则 0（幂等判断） */
function leadingMarkerLength(config: CastSyntaxConfig, text: string): number {
  const start: string = config.markStart;
  const end: string = config.markEnd;
  if (start.length === 0 || end.length === 0 || !text.startsWith(start)) {
    return 0;
  }
  const to: number = text.indexOf(end, start.length);
  if (to < 0) {
    return 0;
  }
  const raw: string = text.substring(0, to + end.length);
  return parseMarkerOf(config, raw) !== null ? raw.length : 0;
}

/**
 * 扫出正文里所有合法角色标记（与 `speakPlanOf` 同一套起止符与合法性判定）。
 * 标记优先于引号：即使角色名里含引号字符，也不会把标记内部的引号误认成锚点。
 */
function markerSpansOf(content: string, config: CastSyntaxConfig): MarkerSpan[] {
  const out: MarkerSpan[] = [];
  const start: string = config.markStart;
  const end: string = config.markEnd;
  if (start.length === 0 || end.length === 0) {
    return out;
  }
  let cursor: number = 0;
  while (cursor < content.length) {
    const from: number = content.indexOf(start, cursor);
    if (from < 0) {
      break;
    }
    const toRel: number = content.indexOf(end, from + start.length);
    if (toRel < 0) {
      break;
    }
    const to: number = toRel + end.length;
    const raw: string = content.substring(from, to);
    if (parseMarkerOf(config, raw) !== null) {
      out.push(new MarkerSpan(from, to, raw));
    }
    cursor = to;
  }
  return out;
}

/**
 * 把角色标记延续到同一引号内的后续朗读段。
 *
 * 规则：
 *   · 用 `SpeechSplitter.split(content, splitterConfig)` 得到与播放/下载完全一致的段边界；
 *   · 顺序扫描正文维护引号帧栈，遇到合法标记时：
 *       - 已在引号内：补到当前帧（兼容「标记插在开引号之后」的注入方式）；
 *       - 不在引号内：作为待认领标记，供下一个外层开引号使用（当前注入方式）；
 *   · 内层嵌套引号继承外层帧的角色（同一句台词里的『引用』仍是同一说话人）；
 *   · 每个段首若处于带角色的引号帧内、且段首尚无合法标记，则补插该标记；
 *   · 从后往前插入，避免前面的插入影响后面的下标；重复调用幂等。
 */
export function propagateRoleMarkers(content: string, config: CastSyntaxConfig,
  splitterConfig?: SpeechSplitterConfig): RolePropagationResult {
  const out: RolePropagationResult = new RolePropagationResult();
  out.text = content;
  if (content.length === 0 || config.markStart.length === 0 || config.markEnd.length === 0) {
    return out;
  }
  const segments: SpeechSegment[] = SpeechSplitter.split(content, splitterConfig);
  if (segments.length === 0) {
    return out;
  }
  const spans: MarkerSpan[] = markerSpansOf(content, config);
  if (spans.length === 0) {
    return out;
  }

  const inserts: Map<number, string> = new Map<number, string>();
  const stack: QuoteFrame[] = [];
  let pending: string = '';
  let spanPtr: number = 0;
  let segPtr: number = 0;

  /** 处理所有起点小于 limit 的段（此时 stack 正是这些段首的引号状态） */
  const flushSegmentsBefore = (limit: number): void => {
    while (segPtr < segments.length && segments[segPtr].start < limit) {
      const seg: SpeechSegment = segments[segPtr++];
      const active: string = stack.length > 0 ? stack[stack.length - 1].marker : '';
      if (active.length > 0 && leadingMarkerLength(config, seg.text) === 0) {
        inserts.set(seg.start, active);
      }
    }
  };

  let i: number = 0;
  while (i < content.length) {
    flushSegmentsBefore(i);
    // 标记整体跳过，避免把标记里的括号/引号当正文处理
    if (spanPtr < spans.length && i === spans[spanPtr].from) {
      const span: MarkerSpan = spans[spanPtr++];
      if (stack.length > 0) {
        if (stack[stack.length - 1].marker.length === 0) {
          stack[stack.length - 1].marker = span.raw;
        }
      } else {
        pending = span.raw;
      }
      i = span.to;
      continue;
    }
    const ch: string = content.charAt(i);
    if (stack.length > 0 && ch === stack[stack.length - 1].close) {
      stack.pop();
      i++;
      continue;
    }
    if (CLOSE_ONLY_QUOTES.indexOf(ch) >= 0) {
      // 内层引号缺闭符号时，允许跨层弹到真正等它的那一层（与上游 CastQuoteTracker 同口径）
      for (let k: number = stack.length - 1; k >= 0; k--) {
        if (stack[k].close === ch) {
          while (stack.length > k) {
            stack.pop();
          }
          break;
        }
      }
      i++;
      continue;
    }
    const pair: QuotePair | null = quotePairOf(ch);
    if (pair !== null) {
      const isOuter: boolean = stack.length === 0;
      const marker: string = isOuter ? pending
        : stack[stack.length - 1].marker;
      stack.push(new QuoteFrame(pair.close, marker));
      if (isOuter) {
        pending = '';
      }
    }
    i++;
  }
  flushSegmentsBefore(content.length);

  if (inserts.size === 0) {
    return out;
  }
  const positions: number[] = [];
  inserts.forEach((_marker: string, at: number): void => {
    positions.push(at);
  });
  positions.sort((a: number, b: number): number => b - a);
  let text: string = content;
  for (let k: number = 0; k < positions.length; k++) {
    const at: number = positions[k];
    const marker: string | undefined = inserts.get(at);
    if (marker === undefined) {
      continue;
    }
    text = text.substring(0, at) + marker + text.substring(at);
    out.inserted++;
  }
  out.text = text;
  return out;
}
