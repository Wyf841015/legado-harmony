/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/domain/model/readaloud/ReadAloudContentSplit.kt
 *     → `ReadAloudContentSplitter.splitAtSymbols()` 的「标点切在单元末尾、不丢字」口径
 *   · app/src/main/java/io/legado/app/help/readaloud/（句级合成单元）
 *     → 「一句话一次合成」的粒度：音频以句为单位才能做到句级高亮与句级换音色
 *
 * 与 Kotlin 侧的差异（都是为了让切分结果**可验证**，不是功能省略）：
 *   1. Kotlin 侧只按「符号集合」硬切，不管括号、数字、缩写；这里补了 5 类**误切保护**：
 *      括号内不断、十进制小数点不断、英文缩写（Mr. / Dr. / etc. / 单字母缩写）不断、
 *      省略号（… / …… / ...）不拆、网址式「字母.字母」不断。
 *      原因：TTS 把句子切碎会让语调断在半句上，比「一句过长」难听得多。
 *   2. Kotlin 侧的单元只带 `chapterPosition`（起点）；这里额外给 `end`，因为高亮要一个区间，
 *      调用方自己累加 text.length 会在「trim 掉首尾空白」后漂移。
 *   3. 长句降级切分（先逗号/顿号，再硬切）是新增的：legado 侧靠「按符号」设置里勾逗号实现，
 *      勾了就会把正常的短句也切碎；这里只在**单句超过阈值**时才降级，正常句子保持整句。
 *   4. 段落（'\n'）永远是硬边界：朗读跨段连读会把两段语气粘在一起，也让高亮跨行。
 *
 * 不变式（本文件的对外契约，测试逐条断言）：
 *   · 对任意返回的段：`content.substring(seg.start, seg.end) === seg.text`
 *   · 段按出现顺序排列、区间互不重叠、`index` 从 0 连续递增
 *   · 相邻两段之间只可能隔着空白字符（不会丢正文，也不会吞标点）
 *   · 空正文 / 纯空白正文 → 返回空数组（不产生「念空白」的段）
 *
 * 本文件**零 import**：不碰 @kit.*、不碰 utils/、不碰 IO。它是纯函数集合，
 * 因此可以被 .compiler 做完整类型检查，也可以在 Node 里转译后直接跑断言。
 */

/* ══════════════════════════ 字符集合 ══════════════════════════ */

/**
 * 句末标点：命中即为**候选**切句位置。
 * 含全角 。！？；… 与半角 ! ? ; 以及 '．'（全角句点）。
 * 说明：'、' 是顿号（并列项分隔），放到次级断点而不是句末标点 —— 在顿号切句会把
 * 「苹果、香蕉、橘子。」切成三段，TTS 会念出三段句调。
 */
export const SPEECH_SENTENCE_END_CHARS: string = '。！？；…!?;．';

/** 半角/全角句点：单独判定（要排除小数、缩写、域名） */
export const SPEECH_DOT_CHARS: string = '.．';

/** 次级断点：单句超长时降级到这些标点切；切完标点留在**左段**末尾（停顿靠它） */
export const SPEECH_SECONDARY_BREAK_CHARS: string = '，、：,:—～';

/**
 * 收尾符号：句末标点后紧跟的这些字符属于**本句**。
 * `他说：“你好。”他走了。` → 第一段必须是 `他说：“你好。”`，不能是 `他说：“你好。`
 * （否则下一段以 `”他走了。` 开头，TTS 会把右引号念成停顿）。
 */
export const SPEECH_TRAILING_CLOSERS: string = '”’」』"\'）)】]》〉｝}';

/** 括号对（左, 右）：括号内部一律不断句 */
export const SPEECH_BRACKET_PAIRS: string[] = ['()', '（）', '[]', '［］', '【】', '《》', '〈〉', '{}', '｛｝'];

/** 括号字符快速预判（不是括号字符就跳过括号栈逻辑，省得每字符扫 9 个对） */
const BRACKET_CHARS: string = '()（）[]［］【】《》〈〉{}｛｝';

/**
 * 英文缩写表（小写比对）：这些词后面的 '.' 不是句末。
 * 只收公开点上高频的；未收录的缩写会退化成「按句末切」，最多多切一刀，不会丢字。
 */
export const SPEECH_ABBREVIATIONS: string[] = [
  'mr', 'mrs', 'ms', 'dr', 'prof', 'sr', 'jr', 'st', 'mt', 'vs', 'etc',
  'inc', 'ltd', 'co', 'dept', 'fig', 'no', 'vol', 'pp', 'al', 'approx',
  'jan', 'feb', 'mar', 'apr', 'jun', 'jul', 'aug', 'sep', 'sept', 'oct', 'nov', 'dec',
];

/* ══════════════════════════ 数据结构 ══════════════════════════ */

/**
 * 一个朗读段落（合成单元）。
 *
 * `start` / `end` 是**章内**字符偏移（UTF-16 码元），供阅读器做句级高亮：
 * 拿到区间就能 `content.substring(start, end)` 精确还原本段文字，不需要累加。
 */
export class SpeechSegment {
  /** 段文本，恒等于章节正文的 `substring(start, end)` */
  text: string = '';
  /** 章内起点（含） */
  start: number = 0;
  /** 章内终点（不含） */
  end: number = 0;
  /** 段序号，从 0 开始、按出现顺序连续递增 */
  index: number = 0;

  constructor(text: string = '', start: number = 0, end: number = 0, index: number = 0) {
    this.text = text;
    this.start = start;
    this.end = end;
    this.index = index;
  }

  /** 字数（UTF-16 码元数，与 start/end 同一套计数口径） */
  length(): number {
    return this.end - this.start;
  }

  /** 是否纯空白/纯符号（不该送去合成；与推送分段时的口径一致） */
  isBlank(): boolean {
    return !SpeechSplitter.hasSpeakableText(this.text);
  }

  /** 调试/日志用的一行摘要 */
  describe(): string {
    return `#${this.index} [${this.start},${this.end}) ${this.text}`;
  }
}

/**
 * 切分配置。字段全部给默认值，调用方只改关心的项。
 *
 * 两个阈值的分工：
 *   · `maxSegmentLength`：软上限。句子超过它才**降级**到次级标点切分（正常句子不切）。
 *   · `hardCutLength`：硬上限。连次级标点都找不到时按字数硬切，它决定单次硬切的长度。
 *     两者独立配置：硬切长度调小可以让「无标点长段」出更多短音，代价是语调更碎。
 */
export class SpeechSplitterConfig {
  /** 软上限（字数）；<= 0 表示不做长句降级，整句照出 */
  maxSegmentLength: number = 120;
  /** 硬上限（字数）；<= 0 时取 maxSegmentLength */
  hardCutLength: number = 120;

  clone(): SpeechSplitterConfig {
    const c: SpeechSplitterConfig = new SpeechSplitterConfig();
    c.maxSegmentLength = this.maxSegmentLength;
    c.hardCutLength = this.hardCutLength;
    return c;
  }

  /** 实际生效的硬切长度（hardCutLength <= 0 时回落到软上限） */
  effectiveHardCut(): number {
    const hard: number = this.hardCutLength > 0 ? this.hardCutLength : this.maxSegmentLength;
    return hard > 0 ? hard : 1;
  }
}

/* ══════════════════════════ 纯工具函数 ══════════════════════════ */

function isWhitespaceChar(ch: string): boolean {
  return ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r' || ch === '\u00a0'
    || ch === '\u3000' || ch === '\f' || ch === '\v';
}

function isAsciiDigit(ch: string): boolean {
  return ch.length === 1 && ch >= '0' && ch <= '9';
}

function isAsciiLetter(ch: string): boolean {
  if (ch.length !== 1) {
    return false;
  }
  return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z');
}

function isAsciiUpper(ch: string): boolean {
  return ch.length === 1 && ch >= 'A' && ch <= 'Z';
}

function isHighSurrogate(code: number): boolean {
  return code >= 0xd800 && code <= 0xdbff;
}

function isLowSurrogate(code: number): boolean {
  return code >= 0xdc00 && code <= 0xdfff;
}

/* ══════════════════════════ 切分器 ══════════════════════════ */

/**
 * 长文本切句器（纯逻辑，无状态）。
 *
 * 用法：
 * ```typescript
 * const segs: SpeechSegment[] = SpeechSplitter.split(chapterContent);
 * ```
 * 所有方法都是静态的：`SpeechSplitter` 不持有字段，避免把配置藏进单例
 * （单例配置会让「同一份正文在不同设置下切出不同结果」变得不可复现）。
 */
export class SpeechSplitter {

  /* ───────────────── 对外入口 ───────────────── */

  /**
   * 把章节正文切成朗读段。
   * @param content 章节语义正文（已去 HTML）
   * @param config 切分配置；undefined 用默认值
   */
  static split(content: string, config?: SpeechSplitterConfig): SpeechSegment[] {
    const cfg: SpeechSplitterConfig = config === undefined ? new SpeechSplitterConfig() : config;
    const out: SpeechSegment[] = [];
    if (content === undefined || content === null || content.length === 0) {
      return out;
    }
    const len: number = content.length;
    let paraStart: number = 0;
    let i: number = 0;
    while (i < len) {
      const ch: string = content.charAt(i);
      if (ch === '\n' || ch === '\r') {
        SpeechSplitter.splitParagraphInto(content, paraStart, i, cfg, out);
        paraStart = i + 1;
      }
      i++;
    }
    SpeechSplitter.splitParagraphInto(content, paraStart, len, cfg, out);
    for (let k: number = 0; k < out.length; k++) {
      out[k].index = k;
    }
    return out;
  }

  /**
   * 单段（不含换行）切分，结果追加到 `out`。
   * 供 `split()` 复用，也便于单测直接喂一段文本。
   */
  static splitParagraphInto(content: string, paraStart: number, paraEnd: number,
    config: SpeechSplitterConfig, out: SpeechSegment[]): void {
    if (paraEnd <= paraStart) {
      return;
    }
    const text: string = content.substring(paraStart, paraEnd);
    const n: number = text.length;
    // 括号栈存「期望的右括号」；句子扫描期间不改动 segStart 以外的东西
    const stack: string[] = [];
    let segStart: number = 0;
    let i: number = 0;
    while (i < n) {
      const ch: string = text.charAt(i);
      if (BRACKET_CHARS.indexOf(ch) >= 0) {
        const closer: string = SpeechSplitter.bracketCloserOf(ch);
        if (closer.length > 0) {
          stack.push(closer);
          i++;
          continue;
        }
        if (stack.length > 0 && stack[stack.length - 1] === ch) {
          stack.pop();
          i++;
          continue;
        }
        // 不配对的右括号 / 括号外的括号字符：当普通正文，继续扫
        i++;
        continue;
      }
      const end: number = SpeechSplitter.sentenceTerminatorEnd(text, i);
      if (end < 0) {
        i++;
        continue;
      }
      if (stack.length > 0) {
        // 括号内不断句：跳过这个标点，等它闭合后再说
        i++;
        continue;
      }
      const cut: number = SpeechSplitter.extendOverTrailingClosers(text, end);
      SpeechSplitter.emit(content, paraStart, text, segStart, cut, config, out);
      segStart = cut;
      i = cut;
    }
    if (segStart < n) {
      SpeechSplitter.emit(content, paraStart, text, segStart, n, config, out);
    }
  }

  /* ───────────────── 句末判定 ───────────────── */

  /**
   * 若 `text[i]` 是一处**合法的**句末，返回标点串结束位置（不含）；否则 -1。
   *
   * 判定顺序（先排除再认定）：
   *   1. 省略号：'…' 连续串、'.' 连续串（"..."），整串作为一个句末，不在串内切
   *   2. 句点：小数（3.14）、缩写（Mr. / etc. / J.）、域名式（a.b）不断句
   *   3. 半角 ! ? ：前后都是字母数字（网址查询串 `?a=1`）不断句
   *   4. 其他句末标点：与相邻同类标点合并成一串（`？！`、`……`、`！？`）
   */
  static sentenceTerminatorEnd(text: string, i: number): number {
    const n: number = text.length;
    if (i < 0 || i >= n) {
      return -1;
    }
    const ch: string = text.charAt(i);

    if (ch === '…') {
      let e: number = i + 1;
      while (e < n && text.charAt(e) === '…') {
        e++;
      }
      return SpeechSplitter.mergeAdjacentTerminators(text, e);
    }

    if (SPEECH_DOT_CHARS.indexOf(ch) >= 0) {
      // 省略号 "..." / "。。" 式连点：整串
      let e: number = i + 1;
      while (e < n && SPEECH_DOT_CHARS.indexOf(text.charAt(e)) >= 0) {
        e++;
      }
      const runLen: number = e - i;
      if (runLen >= 2) {
        // "..." / ".." / "。" 连写：视为省略号整体，其后可切
        return SpeechSplitter.mergeAdjacentTerminators(text, e);
      }
      if (SpeechSplitter.isDecimalPoint(text, i)) {
        return -1;
      }
      if (SpeechSplitter.isAbbreviationDot(text, i)) {
        return -1;
      }
      // `www.example.com` / `v1.2.3` / `a.b`：点后面紧跟字母数字，说明它在词内
      if (e < n && (isAsciiLetter(text.charAt(e)) || isAsciiDigit(text.charAt(e)))) {
        return -1;
      }
      return e;
    }

    if (SPEECH_SENTENCE_END_CHARS.indexOf(ch) >= 0) {
      if (ch === '!' || ch === '?') {
        const prev: string = i > 0 ? text.charAt(i - 1) : '';
        const next: string = i + 1 < n ? text.charAt(i + 1) : '';
        const prevWord: boolean = isAsciiLetter(prev) || isAsciiDigit(prev);
        const nextWord: boolean = isAsciiLetter(next) || isAsciiDigit(next);
        if (prevWord && nextWord) {
          // `?page=2` / `a!b`：网址式，不断句
          return -1;
        }
      }
      let e: number = i + 1;
      while (e < n && SpeechSplitter.isSentenceEndChar(text.charAt(e))) {
        e++;
      }
      return e;
    }

    return -1;
  }

  /** 该字符是否属于句末标点集合（含句点） */
  static isSentenceEndChar(ch: string): boolean {
    return SPEECH_SENTENCE_END_CHARS.indexOf(ch) >= 0 || SPEECH_DOT_CHARS.indexOf(ch) >= 0;
  }

  /** 该字符是否属于次级断点（逗号/顿号/冒号等） */
  static isSecondaryBreak(ch: string): boolean {
    return SPEECH_SECONDARY_BREAK_CHARS.indexOf(ch) >= 0;
  }

  /** 该字符是否是括号的左半；是则返回对应的右半，否则返回 '' */
  static bracketCloserOf(ch: string): string {
    for (let i: number = 0; i < SPEECH_BRACKET_PAIRS.length; i++) {
      const pair: string = SPEECH_BRACKET_PAIRS[i];
      if (pair.charAt(0) === ch) {
        return pair.charAt(1);
      }
    }
    return '';
  }

  /**
   * 把切点向后延伸，吃掉紧随其后的收尾符号（右引号 / 右括号）。
   * 只在句末标点之后立刻生效；中间夹空白就不延伸（空白属于句间，会被 trim）。
   */
  static extendOverTrailingClosers(text: string, from: number): number {
    const n: number = text.length;
    let e: number = from;
    while (e < n && SPEECH_TRAILING_CLOSERS.indexOf(text.charAt(e)) >= 0) {
      e++;
    }
    return e;
  }

  /**
   * 硬切终点：从 `from` 起最多 `limit` 个码元，且**不切断代理对**
   * （表情符号是 2 个码元，切开会变成两个半个字符，TTS 和日志里都是乱码）。
   */
  static hardCutEnd(text: string, from: number, limit: number): number {
    const n: number = text.length;
    let end: number = from + (limit > 0 ? limit : 1);
    if (end > n) {
      end = n;
    }
    if (end <= from) {
      end = from + 1 <= n ? from + 1 : n;
    }
    if (end < n) {
      const prevCode: number = end - 1 >= 0 ? text.charCodeAt(end - 1) : 0;
      const nextCode: number = text.charCodeAt(end);
      if (isHighSurrogate(prevCode) && isLowSurrogate(nextCode)) {
        end++;
      }
    }
    return end;
  }

  /* ───────────────── 内部实现 ───────────────── */

  /** 句末标点串后面又跟了别的句末标点时合并（`！？` / `……`） */
  private static mergeAdjacentTerminators(text: string, from: number): number {
    const n: number = text.length;
    let e: number = from;
    while (e < n && SpeechSplitter.isSentenceEndChar(text.charAt(e))) {
      e++;
    }
    return e;
  }

  /** `text[i]` 是句点且左右都是数字 → 小数点（3.14 / 1.2.3 的每个点都不切） */
  private static isDecimalPoint(text: string, i: number): boolean {
    if (i <= 0 || i + 1 >= text.length) {
      return false;
    }
    return isAsciiDigit(text.charAt(i - 1)) && isAsciiDigit(text.charAt(i + 1));
  }

  /**
   * `text[i]` 是句点且它前面是一个已知英文缩写（或单个大写字母）= 人名缩写。
   * 反查时只吃 ASCII 字母，遇到非字母立刻停（最多回看 12 个字符）。
   */
  private static isAbbreviationDot(text: string, i: number): boolean {
    let start: number = i;
    let steps: number = 0;
    while (start > 0 && steps < 12 && isAsciiLetter(text.charAt(start - 1))) {
      start--;
      steps++;
    }
    const word: string = text.substring(start, i);
    if (word.length === 0) {
      return false;
    }
    if (word.length === 1 && isAsciiUpper(word)) {
      // 单个大写字母：人名缩写 J. / K. / R.
      return true;
    }
    const lower: string = word.toLowerCase();
    for (let k: number = 0; k < SPEECH_ABBREVIATIONS.length; k++) {
      if (SPEECH_ABBREVIATIONS[k] === lower) {
        return true;
      }
    }
    return false;
  }

  /**
   * 产出一段：trim 首尾空白后按区间落库，超长则先降级再硬切。
   * 区间与 text 始终自洽（text === content.substring(start, end)）。
   */
  private static emit(content: string, baseOffset: number, paragraph: string,
    from: number, to: number, config: SpeechSplitterConfig, out: SpeechSegment[]): void {
    let s: number = from;
    let e: number = to;
    while (s < e && isWhitespaceChar(paragraph.charAt(s))) {
      s++;
    }
    while (e > s && isWhitespaceChar(paragraph.charAt(e - 1))) {
      e--;
    }
    if (e <= s) {
      return;
    }
    const limit: number = config.maxSegmentLength;
    if (limit > 0 && e - s > limit) {
      SpeechSplitter.splitLong(content, baseOffset, paragraph, s, e, config, out);
      return;
    }
    SpeechSplitter.push(content, baseOffset, paragraph, s, e, config, out);
  }

  /**
   * 单段落库（不做长度判定）。trim 后为空的段一律丢弃 —— 合成空白等于白烧一次请求。
   *
   * 纯符号 / 纯 emoji 段**保留**：这里只是切分，丢掉就等于丢正文，
   * 违背文件头「相邻两段之间只可能隔着空白字符」的契约。
   * 这类段送进系统 TTS 会合成失败、控制器落到 PAUSED —— 由朗读控制器
   * 按 `SpeechSegment.isBlank()` 跳过，不在切分层解决。
   */
  private static push(content: string, baseOffset: number, paragraph: string,
    from: number, to: number, config: SpeechSplitterConfig, out: SpeechSegment[]): void {
    if (to <= from) {
      return;
    }
    const text: string = paragraph.substring(from, to);
    out.push(new SpeechSegment(text, baseOffset + from, baseOffset + to, out.length));
  }

  /**
   * 是否有「能读出声」的字符。纯符号段（……、——、***、。！？ 之类）
   * 送进系统 TTS 会合成失败，控制器落到 PAUSED，用户点「下一段」也切不动。
   * 按「中日韩文字 / 字母 / 数字」判定，标点、空白、emoji 都不算可朗读内容。
   */
  static hasSpeakableText(text: string): boolean {
    return /[\u3040-\u30ff\u3400-\u9fff\uf900-\ufaffa-zA-Z0-9]/.test(text);
  }

  /**
   * 超长段降级切分：先在软上限内找**最后一个**次级断点（逗号/顿号/冒号），
   * 找不到就按硬上限硬切；循环直到剩余部分不超过软上限。
   *
   * 为什么取「最后一个」而不是「第一个」：取第一个会在第一个逗号处切断，
   * 结果是一堆三五字的碎段（`他说，` / `然后，`），语调全碎；取最后一个才能
   * 尽量让每段接近软上限、段数最少。
   */
  private static splitLong(content: string, baseOffset: number, paragraph: string,
    from: number, to: number, config: SpeechSplitterConfig, out: SpeechSegment[]): void {
    const limit: number = config.maxSegmentLength > 0 ? config.maxSegmentLength : (to - from);
    const hardLimit: number = config.effectiveHardCut();
    let subStart: number = from;
    let guard: number = 0;
    while (subStart < to && guard < 4096) {
      guard++;
      const remain: number = to - subStart;
      if (remain <= limit) {
        SpeechSplitter.push(content, baseOffset, paragraph, subStart, to, config, out);
        return;
      }
      const upper: number = subStart + limit;
      let lastBreak: number = -1;
      let i: number = subStart;
      while (i < upper && i < to) {
        if (SpeechSplitter.isSecondaryBreak(paragraph.charAt(i))) {
          let e: number = i + 1;
          while (e < to && SpeechSplitter.isSecondaryBreak(paragraph.charAt(e))) {
            e++;
          }
          lastBreak = SpeechSplitter.extendOverTrailingClosers(paragraph, e);
          if (lastBreak > to) {
            lastBreak = to;
          }
          i = e;
          continue;
        }
        i++;
      }
      let cut: number = lastBreak > subStart ? lastBreak : -1;
      if (cut < 0) {
        cut = SpeechSplitter.hardCutEnd(paragraph, subStart, hardLimit);
      }
      if (cut > to) {
        cut = to;
      }
      if (cut <= subStart) {
        cut = SpeechSplitter.hardCutEnd(paragraph, subStart, 1);
      }
      SpeechSplitter.push(content, baseOffset, paragraph, subStart, cut, config, out);
      subStart = cut;
      // 切点后的空白不算下一段的开头（push 会 trim，这里只是让循环推进更自然）
      while (subStart < to && isWhitespaceChar(paragraph.charAt(subStart))) {
        subStart++;
      }
    }
  }
}
