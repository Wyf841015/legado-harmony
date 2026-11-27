/**
 * 迁移自 legado: app/src/main/java/io/legado/app/model/analyzeRule/RuleAnalyzer.kt
 * 调用点（上游）：
 *   AnalyzeByJSoup.kt   getElements/getStringList  → splitRule("&&", "||", "%%")、splitRule("@")、trim()
 *   AnalyzeByXPath.kt   同上
 *   AnalyzeByJSonPath.kt getString/getStringList/getList → RuleAnalyzer(rule, true) + splitRule(...) + innerRule("{$.")
 *   AnalyzeUrl.kt       innerRule("{{", "}}")      → URL 里的 {{表达式}} 替换
 *
 * 这是书源规则引擎的**词法层**：把一条规则串按"顶层"分隔符切开，跳过 JS 代码块 / 嵌套规则 /
 * 筛选器里的括号，并把嵌套子规则交给调用方求值。上游是手写的流式游标（不是正则），这里逐方法移植，
 * 保持同一套 pos / start / startX / step / elementsType 状态机 —— 换成正则或 String.split 会
 * 在 `[?(@.a && @.b)]`、`[title="a||b"]`、`@js:(x=>{...&&...})()` 这些写法上切错。
 *
 * 本文件**零依赖**：不 import rule/js、rule/html、rule/xpath、rule/jsonpath、utils 里的任何东西，
 * 纯字符串处理 + 纯逻辑，可以单独编译、单独测。求值靠构造函数注入的 RuleEvaluator。
 *
 * ── 移植要点 ────────────────────────────────────────────────────────────────────
 * 1. 流式游标
 *      pos     当前处理位置
 *      start   当前字段开始（consumeTo 成功/失败都会重置为搜索起点 —— 与 Kotlin 一致，别"修正"它）
 *      startX  当前规则开始（innerRule 替换后前移）
 *      step    当前分隔符长度
 *      elementsType  当前生效的分隔符（"&&" / "||" / "%%" / "@" ...），调用方据此实现语义
 *    方法：trim()（跳空白与 '@'）/ reSetPos() / consumeTo(seq) / consumeToAny(seqs) /
 *          findToAny(chars) / remaining() / currentRule() / currentChar()
 *
 * 2. 平衡括号跳过（关键：不能用 indexOf 代替）
 *      chompCodeBalanced(open, close)  JS 代码块 {…} (…) […]
 *          · 识别单/双引号字面量、反斜杠转义 → 字符串里的括号不计数
 *          · `[…]` 单独占一层 depth：`[` 优先左结合，先闭 `]` 才轮到 open/close 计数
 *            （与 Kotlin 的 depth / otherDepth 双计数器一致，`$.book[?(@.a)]` 才能正确闭合）
 *          · 扩展：注释里的括号同样不计数（`// …`、`/＊ … ＊/`），见"差异"
 *      chompRuleBalanced(open, close)  嵌套规则
 *          · 引号内转义无效（legado 注释：xpath/jsoup 里引号内转义字符无效）
 *          · open/close 支持**多字符序列**，因此 chompRuleBalanced('{{', '}}') 能把
 *            `{{a{{b}}c}}` 当一个嵌套结构跳过，不会把 `{{` 拆成两个单花括号
 *
 * 3. splitRule(splits) 顶层切分
 *      · 首段：consumeToAny 找到第一个顶层分隔符
 *      · 二段（splitRuleNext）：先扫 `[` / `(` 找筛选器，用 chompBalanced 整段跳过；
 *        只有"不在筛选器里"的分隔符才切 —— 这样 jsonPath 的 `[?(@.a&&@.b)]`、正则里的 `&&`、
 *        属性值里的 `||` 都不会被切开
 *      · 结果写回 this.rules，分隔符写回 this.elementsType（整条规则用同一个分隔符）
 *
 * 4. 语义提供给调用方：RuleSplitResult.combine()
 *      &&  → 全取（各组结果顺序拼接）
 *      ||  → 首个非空（上游 evaluate 循环遇非空即 break，等价于取第一个非空组）
 *      %%  → 逐下标交错拼接（外层按第一个非空组的下标，`if (i < temp.size)` 跳过短组）
 *      @   → 不是合并语义，是"逐级串联"的管道，combine 只做朴素拼接，串联由调用方按序求值
 *
 * ── 与 Kotlin 侧的差异（都是明确的、有意的）──────────────────────────────────────
 *   · vararg → 显式数组参数：splitRule(splits: string[])、consumeToAny(seqs: string[])；
 *     findToAny(chars) 收字符集合串（`findToAny('[') `= Kotlin 的 findToAny('[')）。
 *     ArkTS 不支持函数重载，所以 Kotlin 的一对 innerRule 拆成两个名字：
 *     innerRule()（{…} 平衡版，对应 innerRule("{$.") 那种调用）
 *     innerRuleBetween()（startStr/endStr 版，对应 innerRule("{{", "}}")）
 *   · 越界防护：Kotlin 的 trim() / chomp* 直接下标访问，串尾会抛越界；这里全部走
 *     `pos >= length` 判断后退出，返回 false / 不动游标，不抛。（书源规则写错时不该崩引擎）
 *   · 空分隔符保护：seq 为空串时 consumeTo 直接返回 false（Kotlin 的 indexOf("") 恒命中，
 *     会死循环）。
 *   · chompCodeBalanced 额外识别注释：`//` 行注释（要求 `//` 前面不是 ':'，避免把 `http://`
 *     当注释）与 `/* *\/` 块注释里的括号不计数。已知边界：正则字面量 `/}/`、未加引号的 URL
 *     里出现 `//` 仍会误判成注释（legado 连注释都不认，这里是纯增量）。
 *   · innerRule 求值结果统一转字符串：Kotlin 里 null 会拼成 "null"，这里按空串处理
 *     （即"求值失败"），与 `!frv.isNullOrEmpty()` 的判空语义一致。
 *   · 未注入 RuleEvaluator 时 innerRule 原样返回源串（不动游标），便于纯词法测试。
 */

/** 转义字符（对应 Kotlin companion object 里的 ESC） */
const ESC_CHAR: string = '\\';

/** 元素级规则的分隔符集合（AnalyzeByJSoup / AnalyzeByXPath） */
export const SPLIT_SEQ_ELEMENTS: string[] = ['&&', '||', '%%'];

/** 只要 && / || 的分隔符集合（AnalyzeByJSonPath.getString） */
export const SPLIT_SEQ_OR: string[] = ['&&', '||'];

/** 元素路径逐级串联的分隔符（AnalyzeByJSoup.getResultList / getElements） */
export const SPLIT_SEQ_PATH: string[] = ['@'];

/** 顶层切分缓存上限（超了整体清空，避免书源多时无界增长） */
export const SPLIT_CACHE_LIMIT: number = 512;

/** typeof 结果常量（ArkTS 里不能用 any，统一走 string 比较） */
const TYPE_STRING: string = 'string';
const TYPE_NUMBER: string = 'number';
const TYPE_BOOLEAN: string = 'boolean';
const TYPE_OBJECT: string = 'object';
const TYPE_FUNCTION: string = 'function';

/** 缓存键里的分隔符 / 分隔符集合分隔标记（不会出现在正常规则串里） */
const KEY_SEQ_SEP: string = '\u0001';
const KEY_RULE_SEP: string = '\u0002';
/** 缓存键前缀：C = 代码平衡，R = 规则平衡；后缀 T = 先 trim 再切 */
const KEY_CODE_ON: string = 'C:';
const KEY_CODE_OFF: string = 'R:';
const KEY_TRIM: string = '|T';

/** 组合语义（调用方按 elementsType 决定怎么合并各组求值结果） */
export enum RuleCombiner {
  /** 没有组合符（单段规则，或 '@' 这种逐级串联） */
  NONE = 0,
  /** `&&`：全部生效，结果顺序拼接 */
  AND = 1,
  /** `||`：取首个非空 */
  OR = 2,
  /** `%%`：逐下标交错拼接 */
  MERGE = 3
}

/**
 * 嵌套子规则求值回调。
 * legado 侧是 `(String) -> String?` 的高阶函数；ArkTS 不支持函数式字段的惯用法，
 * 改成显式接口注入（实现方通常是"JSONPath / JS / 正则"那一层）。
 */
export interface RuleEvaluator {
  /**
   * @param rule    去掉嵌套标记后的规则串，如 `$.data.name`、`java.url` 或一段 JS
   * @param content 求值上下文（HTML 元素 / JSON 根 / 上一次结果），可为 null
   * @return 求值结果；返回 null / 空串表示"这条子规则没取到值"（原串保留，不替换）
   */
  evalInner(rule: string, content: ESObject): ESObject;
}

/** 动态值 → 字符串（只用于 innerRule 的结果拼接，语义对齐 Kotlin 的字符串模板） */
function esValueToString(value: ESObject): string {
  if (value === null || value === undefined) {
    return '';
  }
  const kind: string = typeof value;
  if (kind === TYPE_STRING) {
    return value as string;
  }
  if (kind === TYPE_NUMBER) {
    const n: number = value as number;
    return Number.isFinite(n) ? n.toString() : '';
  }
  if (kind === TYPE_BOOLEAN) {
    return (value as boolean) ? 'true' : 'false';
  }
  if (kind === TYPE_OBJECT || kind === TYPE_FUNCTION) {
    try {
      const text: string = JSON.stringify(value);
      return text === undefined || text === null ? '' : text;
    } catch (error) {
      // 循环引用 / BigInt 之类会让 stringify 抛 TypeError
      return '';
    }
  }
  return '';
}

/**
 * 一次顶层切分的结果：切出来的规则段 + 生效的分隔符 + 组合语义。
 * 求值后在调用方把每段的结果喂给 combine()，就能得到 legado 的 && / || / %% 语义。
 */
export class RuleSplitResult {
  /** 切出的规则段（顺序与原文一致；未 trim，需要的话用 trimmed()） */
  readonly rules: string[];
  /** 生效的分隔符：''（没切）/ '&&' / '||' / '%%' / '@' ... */
  readonly elementsType: string;

  constructor(rules: string[], elementsType: string) {
    this.rules = rules;
    this.elementsType = elementsType;
  }

  /** 段数 */
  size(): number {
    return this.rules.length;
  }

  /** 是否没切出任何段 */
  isEmpty(): boolean {
    return this.rules.length === 0;
  }

  /** elementsType → 组合语义 */
  combiner(): RuleCombiner {
    if (this.elementsType === '&&') {
      return RuleCombiner.AND;
    }
    if (this.elementsType === '||') {
      return RuleCombiner.OR;
    }
    if (this.elementsType === '%%') {
      return RuleCombiner.MERGE;
    }
    return RuleCombiner.NONE;
  }

  /** 每段去掉前导空白与 '@'（对应上游 `RuleAnalyzer(ruleStr).trim()`），返回新数组 */
  trimmed(): string[] {
    const out: string[] = [];
    for (let i = 0; i < this.rules.length; i++) {
      out.push(RuleAnalyzer.stripLead(this.rules[i]));
    }
    return out;
  }

  /**
   * 按 elementsType 合并各组求值结果（对齐 AnalyzeByJSoup.getStringList / getElements 的合并段）。
   * @param perRule 与 rules 一一对应的求值结果；空数组表示该段没取到值
   */
  combine(perRule: string[][]): string[] {
    const groups: string[][] = [];
    for (let i = 0; i < perRule.length; i++) {
      const group: string[] = perRule[i];
      if (group !== null && group !== undefined && group.length > 0) {
        groups.push(group);
      }
    }
    const out: string[] = [];
    if (groups.length === 0) {
      return out;
    }
    const mode: RuleCombiner = this.combiner();
    if (mode === RuleCombiner.OR) {
      // 上游：`if (!temp.isNullOrEmpty()) { results.add(temp); if (elementsType == "||") break }`
      const first: string[] = groups[0];
      for (let i = 0; i < first.length; i++) {
        out.push(first[i]);
      }
      return out;
    }
    if (mode === RuleCombiner.MERGE) {
      // 上游 %%：外层按第一个非空组的下标走，内层各组同下标依次取，短组跳过
      const outer: number = groups[0].length;
      for (let i = 0; i < outer; i++) {
        for (let g = 0; g < groups.length; g++) {
          if (i < groups[g].length) {
            out.push(groups[g][i]);
          }
        }
      }
      return out;
    }
    // && 与 NONE：顺序拼接全部非空组
    for (let g = 0; g < groups.length; g++) {
      const group: string[] = groups[g];
      for (let i = 0; i < group.length; i++) {
        out.push(group[i]);
      }
    }
    return out;
  }
}

/**
 * 规则串流式游标 + 顶层切分（Kotlin: class RuleAnalyzer(data: String, code: Boolean = false)）。
 *
 * 用法（对齐上游 getElements 的写法）：
 * ```
 * const cursor = new RuleAnalyzer(ruleStr)          // code = false：规则模式，平衡组用 chompRuleBalanced
 * cursor.trim()                                     // 去掉前导空白与 '@'
 * const segments = cursor.splitRule(SPLIT_SEQ_PATH) // 按 '@' 切分
 * ```
 * 同一个实例只该切一次；确实要复用请先 resetAll()。
 */
export class RuleAnalyzer {
  /** 被处理的字符串 */
  private readonly queue: string;
  /** 当前处理到的位置 */
  private pos: number = 0;
  /** 当前处理字段的开始（consumeTo 会重置它，即使没找到分隔符） */
  private start: number = 0;
  /** 当前规则的开始（innerRule 替换后前移） */
  private startX: number = 0;
  /** 已切出的规则段 */
  private rules: string[] = [];
  /** 当前分隔符长度 */
  private step: number = 0;
  /** 当前分割字符串：'' 表示还没切过 */
  elementsType: string = '';
  /** true = 平衡组按 JS 代码处理（chompCodeBalanced），false = 按规则处理（chompRuleBalanced） */
  private readonly code: boolean;
  /** 内嵌子规则求值器；null 表示不注入，innerRule 原样返回源串 */
  private readonly evaluator: RuleEvaluator | null;
  /** 传给 evaluator.evalInner 的上下文 */
  private content: ESObject = null;

  constructor(data: string, code: boolean = false, evaluator: RuleEvaluator | null = null) {
    this.queue = data;
    this.code = code;
    this.evaluator = evaluator;
  }

  // ────────────────────────── 游标读写 ──────────────────────────

  /** 源串 */
  queueText(): string {
    return this.queue;
  }

  /** 源串长度 */
  totalLength(): number {
    return this.queue.length;
  }

  /** 当前处理位置 */
  getPos(): number {
    return this.pos;
  }

  /** 设置当前处理位置（越界自动夹到 [0, length]） */
  setPos(value: number): void {
    let p: number = value;
    if (p < 0) {
      p = 0;
    }
    if (p > this.queue.length) {
      p = this.queue.length;
    }
    this.pos = p;
  }

  /** 当前字段开始位置 */
  getStart(): number {
    return this.start;
  }

  /** 当前规则开始位置 */
  getStartX(): number {
    return this.startX;
  }

  /** 当前分隔符长度 */
  getStep(): number {
    return this.step;
  }

  /** 游标是否已到末尾 */
  atEnd(): boolean {
    return this.pos >= this.queue.length;
  }

  /** 当前位置的字符；已到末尾返回 ''（Kotlin 侧会抛越界，这里不抛） */
  currentChar(): string {
    return this.pos < this.queue.length ? this.queue.charAt(this.pos) : '';
  }

  /** 从 startX 到 pos 的片段（"当前规则"的半成品） */
  currentRule(): string {
    return this.queue.substring(this.startX, this.pos);
  }

  /** 剩余串（pos 之后的部分，对应 Kotlin 的 queue.substring(pos)） */
  remaining(): string {
    return this.queue.substring(this.pos);
  }

  /** 设置嵌套子规则的求值上下文 */
  setContent(content: ESObject): void {
    this.content = content;
  }

  /** 当前求值上下文 */
  getContent(): ESObject {
    return this.content;
  }

  /**
   * 修剪当前规则之前的 '@' 或空白符（Kotlin trim()）。
   * 命中后 pos / start / startX 一起前移；没命中则什么都不动。
   */
  trim(): void {
    const len: number = this.queue.length;
    if (this.pos >= len) {
      return;
    }
    const first: string = this.queue.charAt(this.pos);
    if (first !== '@' && first.charCodeAt(0) >= 33) {
      return;
    }
    this.pos++;
    while (this.pos < len) {
      const c: string = this.queue.charAt(this.pos);
      if (c !== '@' && c.charCodeAt(0) >= 33) {
        break;
      }
      this.pos++;
    }
    this.start = this.pos;
    this.startX = this.pos;
  }

  /** 将 pos / startX 复位到 0，方便复用（Kotlin reSetPos：不动 start，这里保持一致） */
  reSetPos(): void {
    this.pos = 0;
    this.startX = 0;
  }

  /**
   * 全量复位（本文件新增）：游标、已切结果、分隔符一起清空。
   * Kotlin 没有这个方法 —— 上游都是"一个 rule 一个实例"，重复调用 splitRule 会往 old 结果里追加。
   */
  resetAll(): void {
    this.pos = 0;
    this.start = 0;
    this.startX = 0;
    this.step = 0;
    this.rules = [];
    this.elementsType = '';
  }

  // ────────────────────────── 拉取原语 ──────────────────────────

  /**
   * 从剩余串中拉到（不含）匹配序列之前，position 停在序列起点。
   * 注意：**无论是否找到，start 都会被重置为搜索起点**（Kotlin 原样行为，调用方依赖它）。
   * @param seq 区分大小写的字面序列；空串直接返回 false（防死循环）
   */
  consumeTo(seq: string): boolean {
    this.start = this.pos;
    if (seq.length === 0) {
      return false;
    }
    const offset: number = this.queue.indexOf(seq, this.pos);
    if (offset === -1) {
      return false;
    }
    this.pos = offset;
    return true;
  }

  /**
   * 从剩余串中拉到任一匹配序列之前：命中就同步 pos 与 step 并返回 true。
   * 未命中时 **pos 不变**（Kotlin 也一样），直接返回 false。
   * @param seqs 候选序列列表
   */
  consumeToAny(seqs: string[]): boolean {
    let scan: number = this.pos;
    const len: number = this.queue.length;
    while (scan < len) {
      for (let i = 0; i < seqs.length; i++) {
        const seq: string = seqs[i];
        if (seq.length > 0 && this.matchesAt(scan, seq)) {
          this.step = seq.length;
          this.pos = scan;
          return true;
        }
      }
      scan++;
    }
    return false;
  }

  /**
   * 从剩余串中找任一字符的位置（不移动游标）。
   * @param chars 字符集合串，如 '[' + '(' 表示 `[` 或 `(`
   * @return 命中位置；-1 = 没找到
   */
  findToAny(chars: string): number {
    let scan: number = this.pos;
    const len: number = this.queue.length;
    while (scan < len) {
      if (chars.indexOf(this.queue.charAt(scan)) >= 0) {
        return scan;
      }
      scan++;
    }
    return -1;
  }

  // ────────────────────────── 平衡组 ──────────────────────────

  /**
   * 拉出一个非内嵌**代码**平衡组（Kotlin chompCodeBalanced）。
   * 从 pos 起跳过一个 open…close 平衡段，成功后 pos 停在 close 之后。
   *
   * 计数规则：
   *   · 引号字面量（'' / ""）里的任何字符都不计数；反斜杠把下一个字符一起吞掉
   *   · '[' / ']' 单独占一层 depth（先闭方括号，才轮到 open/close）
   *   · 注释（// 与 /＊ ＊/）里的括号不计数
   * @return true = 找到平衡段并同步游标；false = 到串尾仍不平衡，游标不动
   */
  chompCodeBalanced(open: string, close: string): boolean {
    const len: number = this.queue.length;
    let scan: number = this.pos;
    let depth: number = 0;
    let otherDepth: number = 0;
    let inSingleQuote: boolean = false;
    let inDoubleQuote: boolean = false;

    do {
      if (scan >= len) {
        break;
      }
      const c: string = this.queue.charAt(scan);
      if (c === ESC_CHAR) {
        // 转义：连同下一个字符一起跳过（Kotlin 的 `else pos++`）
        scan += 2;
        continue;
      }
      scan++;
      if (c === '\'' && !inDoubleQuote) {
        inSingleQuote = !inSingleQuote;
      } else if (c === '"' && !inSingleQuote) {
        inDoubleQuote = !inDoubleQuote;
      }
      if (inSingleQuote || inDoubleQuote) {
        continue;
      }
      // 注释：括号不参与平衡（较 Kotlin 的增量，见文件头差异）
      if (c === '/' && scan < len) {
        const next: string = this.queue.charAt(scan);
        if (next === '/' && !this.isAfterColon(scan - 2)) {
          scan++;
          while (scan < len && this.queue.charAt(scan) !== '\n') {
            scan++;
          }
          continue;
        }
        if (next === '*') {
          scan++;
          while (scan < len) {
            if (this.queue.charAt(scan) === '*' && scan + 1 < len && this.queue.charAt(scan + 1) === '/') {
              scan += 2;
              break;
            }
            scan++;
          }
          continue;
        }
      }
      if (c === '[') {
        depth++;
      } else if (c === ']') {
        depth--;
      } else if (depth === 0) {
        // 默认嵌套全部闭合后，此字符才计入 open/close
        if (c === open) {
          otherDepth++;
        } else if (c === close) {
          otherDepth--;
        }
      }
    } while (depth > 0 || otherDepth > 0);

    if (depth > 0 || otherDepth > 0) {
      return false;
    }
    this.pos = scan;
    return true;
  }

  /**
   * 拉出一个**规则**平衡组（Kotlin chompRuleBalanced）。
   * 与 chompCodeBalanced 的差别：引号内反斜杠**不**转义（legado 注释：xpath/jsoup 里引号内
   * 转义字符无效），引号外反斜杠才吞掉下一个字符；不认 '[' 层级、不认注释。
   *
   * open / close 允许是**多字符串**：chompRuleBalanced('{{', '}}') 会把 `{{a{{b}}c}}`
   * 当一个嵌套结构整体跳过，不会把 `{{` 误当成两个单花括号（Kotlin 只有单字符版本）。
   * @return true = 找到平衡段并同步游标；false = 到串尾仍不平衡，游标不动
   */
  chompRuleBalanced(open: string, close: string): boolean {
    if (open.length === 0 || close.length === 0) {
      return false;
    }
    const len: number = this.queue.length;
    const openMulti: boolean = open.length > 1;
    const closeMulti: boolean = close.length > 1;
    let scan: number = this.pos;
    let depth: number = 0;
    let inSingleQuote: boolean = false;
    let inDoubleQuote: boolean = false;

    do {
      if (scan >= len) {
        break;
      }
      const c: string = this.queue.charAt(scan);
      if (c === '\'' && !inDoubleQuote) {
        inSingleQuote = !inSingleQuote;
        scan++;
        continue;
      }
      if (c === '"' && !inSingleQuote) {
        inDoubleQuote = !inDoubleQuote;
        scan++;
        continue;
      }
      if (inSingleQuote || inDoubleQuote) {
        scan++;
        continue;
      }
      if (c === ESC_CHAR) {
        // 引号外的转义字符才把下个字符转义（与 Kotlin 一致：引号内不处理反斜杠）
        scan += 2;
        continue;
      }
      if (openMulti) {
        if (this.matchesAt(scan, open)) {
          depth++;
          scan += open.length;
          continue;
        }
      } else if (c === open) {
        depth++;
        scan++;
        continue;
      }
      if (closeMulti) {
        if (this.matchesAt(scan, close)) {
          depth--;
          scan += close.length;
          continue;
        }
      } else if (c === close) {
        depth--;
        scan++;
        continue;
      }
      scan++;
    } while (depth > 0);

    if (depth > 0) {
      return false;
    }
    this.pos = scan;
    return true;
  }

  /**
   * 按构造参数选择平衡算法（Kotlin 的 `val chompBalanced = if (code) ::chompCodeBalanced else ::chompRuleBalanced`）。
   * code = true（JSONPath / JS 规则）走 chompCodeBalanced，否则走 chompRuleBalanced。
   */
  chompBalanced(open: string, close: string): boolean {
    return this.code ? this.chompCodeBalanced(open, close) : this.chompRuleBalanced(open, close);
  }

  // ────────────────────────── 顶层切分 ──────────────────────────

  /**
   * 按顶层分隔符切分规则（Kotlin splitRule(vararg split)）。
   *
   * 结果追加进内部 rules 并返回同一数组；生效分隔符写入 this.elementsType。
   * 分隔符在筛选器（`[...]` / `(...)`）里、字符串里、平衡组里都不会被切开。
   *
   * @param splits 候选分隔符；长度 1 时走"单分隔符"快路径（与 Kotlin 的 if/else 一致）
   * @throws Error 平衡组未闭合（对应 Kotlin 的 `throw Error(... + "后未平衡")`）
   */
  splitRule(splits: string[]): string[] {
    if (splits === null || splits === undefined || splits.length === 0) {
      this.rules.push(this.queue.substring(this.startX));
      return this.rules;
    }
    if (splits.length === 1) {
      // 首段匹配单分隔符：elementsType 先落定，后续都按它扫
      this.elementsType = splits[0];
      if (!this.consumeTo(this.elementsType)) {
        this.rules.push(this.queue.substring(this.startX));
        return this.rules;
      }
      this.step = this.elementsType.length;
      return this.splitRuleNext();
    }
    if (!this.consumeToAny(splits)) {
      // 没有分隔符：整条就是一段
      this.rules.push(this.queue.substring(this.startX));
      return this.rules;
    }
    // 二段匹配：从 pos=start 重新扫，跳过筛选器里的分隔符
    const end: number = this.pos;
    this.pos = this.start;
    do {
      const st: number = this.findToAny('[' + '(');
      if (st === -1) {
        // 后面没有筛选器了：直接按 elementsType 切到底
        this.rules = [this.queue.substring(this.startX, end)];
        this.elementsType = this.queue.substring(end, end + this.step);
        this.pos = end + this.step;
        while (this.consumeTo(this.elementsType)) {
          this.rules.push(this.queue.substring(this.start, this.pos));
          this.pos += this.step;
        }
        this.rules.push(this.queue.substring(this.pos));
        return this.rules;
      }
      if (st > end) {
        // 分隔符在筛选器之前 → 先把这之前的段切出来
        this.rules = [this.queue.substring(this.startX, end)];
        this.elementsType = this.queue.substring(end, end + this.step);
        this.pos = end + this.step;
        while (this.consumeTo(this.elementsType) && this.pos < st) {
          this.rules.push(this.queue.substring(this.start, this.pos));
          this.pos += this.step;
        }
        if (this.pos > st) {
          // 这一段还没结束（分隔符落在筛选器之后），交给二段匹配接着切
          this.startX = this.start;
          return this.splitRuleNext();
        }
        // 再没有分隔符了
        this.rules.push(this.queue.substring(this.pos));
        return this.rules;
      }
      // 分隔符落在筛选器内：整段跳过
      this.pos = st;
      const open: string = this.queue.charAt(this.pos);
      const close: string = open === '[' ? ']' : ')';
      if (!this.chompBalanced(open, close)) {
        throw new Error(this.queue.substring(0, this.start) + ' 后未平衡');
      }
    } while (end > this.pos);

    this.start = this.pos;
    return this.splitRule(splits);
  }

  /**
   * 二段匹配（Kotlin 的 @JvmName("splitRuleNext") private splitRule()）。
   * elementsType 已确定，直接按它找下一个分隔符，比首段快。
   */
  private splitRuleNext(): string[] {
    const end: number = this.pos;
    this.pos = this.start;
    do {
      const st: number = this.findToAny('[' + '(');
      if (st === -1) {
        this.rules.push(this.queue.substring(this.startX, end));
        this.pos = end + this.step;
        while (this.consumeTo(this.elementsType)) {
          this.rules.push(this.queue.substring(this.start, this.pos));
          this.pos += this.step;
        }
        this.rules.push(this.queue.substring(this.pos));
        return this.rules;
      }
      if (st > end) {
        this.rules.push(this.queue.substring(this.startX, end));
        this.pos = end + this.step;
        while (this.consumeTo(this.elementsType) && this.pos < st) {
          this.rules.push(this.queue.substring(this.start, this.pos));
          this.pos += this.step;
        }
        if (this.pos > st) {
          this.startX = this.start;
          return this.splitRuleNext();
        }
        this.rules.push(this.queue.substring(this.pos));
        return this.rules;
      }
      this.pos = st;
      const open: string = this.queue.charAt(this.pos);
      const close: string = open === '[' ? ']' : ')';
      if (!this.chompBalanced(open, close)) {
        throw new Error(this.queue.substring(0, this.start) + ' 后未平衡');
      }
    } while (end > this.pos);

    this.start = this.pos;
    if (!this.consumeTo(this.elementsType)) {
      this.rules.push(this.queue.substring(this.startX));
      return this.rules;
    }
    return this.splitRuleNext();
  }

  /** 便捷入口：单个分隔符切分 */
  splitRuleBy(seq: string): string[] {
    return this.splitRule([seq]);
  }

  /** 已切出的规则段 */
  getRules(): string[] {
    return this.rules;
  }

  // ────────────────────────── 内嵌规则 ──────────────────────────

  /**
   * 替换内嵌规则（Kotlin innerRule(inner, startStep = 1, endStep = 1, fr)）。
   *
   * 典型调用：`innerRule('{$.')` 处理 JSONPath 的 `{$.bookName}`；`innerRule('{{', 2, 2)`
   * 处理嵌套规则 `{{$.a}}`（startStep/endStep 是标记自身的长度）。
   *
   * @param inner     内嵌规则的起始标记（如 `{$.`、`{{`）
   * @param startStep 不属于规则部分的前置字符数（`{$.` 里 `{` 算 1）
   * @param endStep   不属于规则部分的后置字符数
   * @return 替换后的整串；未注入求值器时**原样返回源串**；一条都没替换成功时返回 ''（Kotlin 行为）
   */
  innerRule(inner: string, startStep: number = 1, endStep: number = 1): string {
    if (this.evaluator === null || inner.length === 0) {
      return this.queue;
    }
    const parts: string[] = [];
    while (this.consumeTo(inner)) {
      const posPre: number = this.pos;
      if (this.chompCodeBalanced('{', '}')) {
        let from: number = posPre + startStep;
        let to: number = this.pos - endStep;
        if (from < 0) {
          from = 0;
        }
        if (to > this.queue.length) {
          to = this.queue.length;
        }
        const ruleText: string = from <= to ? this.queue.substring(from, to) : '';
        const replaced: string = this.evalInner(ruleText);
        if (replaced.length > 0) {
          parts.push(this.queue.substring(this.startX, posPre) + replaced);
          this.startX = this.pos;
          continue;
        }
      }
      // 平衡不成立或求值没结果：inner 只是普通字串，跳过它继续找
      this.pos += inner.length;
    }
    if (this.startX === 0) {
      return '';
    }
    parts.push(this.queue.substring(this.startX));
    return parts.join('');
  }

  /**
   * 替换内嵌规则（Kotlin innerRule(startStr, endStr, fr)）—— 不做括号平衡，按字面标记配对。
   * AnalyzeUrl 用它处理 URL 里的 `{{表达式}}`；这里同样用例：`innerRuleBetween('{{', '}}')`。
   *
   * 注意两种"没结果"的差别（都是 legado 行为，别当 bug）：
   *   · 整串里一个标记都没有 → 返回源串（`startX == 0` 分支）
   *   · 标记命中但求值没结果 → 标记照样被删掉、替换成空串（Kotlin 侧是字符串模板拼 "null"）
   * @return 替换后的整串；未注入求值器时原样返回源串
   */
  innerRuleBetween(startStr: string, endStr: string): string {
    if (this.evaluator === null || startStr.length === 0 || endStr.length === 0) {
      return this.queue;
    }
    const parts: string[] = [];
    while (this.consumeTo(startStr)) {
      this.pos += startStr.length;
      const posPre: number = this.pos;
      if (this.consumeTo(endStr)) {
        const ruleText: string = this.queue.substring(posPre, this.pos);
        const replaced: string = this.evalInner(ruleText);
        parts.push(this.queue.substring(this.startX, posPre - startStr.length) + replaced);
        this.pos += endStr.length;
        this.startX = this.pos;
      }
    }
    if (this.startX === 0) {
      return this.queue;
    }
    parts.push(this.queue.substring(this.startX));
    return parts.join('');
  }

  /** 便捷入口：`{{…}}` 嵌套规则（startStep = endStep = 2） */
  innerRuleBraces(): string {
    return this.innerRule('{{', 2, 2);
  }

  /** 求值一条内嵌规则；失败（null / 空）统一返回 '' */
  private evalInner(ruleText: string): string {
    if (this.evaluator === null) {
      return '';
    }
    let value: ESObject = null;
    try {
      value = this.evaluator.evalInner(ruleText, this.content);
    } catch (error) {
      // 求值方自己吞异常；这里再兜一层，保证词法层不会因为下游抛错而中断
      return '';
    }
    return esValueToString(value);
  }

  // ────────────────────────── 小工具 ──────────────────────────

  /** pos 处是否以 seq 开头（不做越界读取） */
  private matchesAt(at: number, seq: string): boolean {
    if (seq.length === 0 || at < 0 || at + seq.length > this.queue.length) {
      return false;
    }
    return this.queue.substring(at, at + seq.length) === seq;
  }

  /** at 处是否是 ':'（用于排除 `scheme://` 被当行注释） */
  private isAfterColon(at: number): boolean {
    return at >= 0 && at < this.queue.length && this.queue.charAt(at) === ':';
  }

  /** 去掉前导空白与 '@'（等价于对一段新规则先 trim() 再看） */
  static stripLead(text: string): string {
    let i: number = 0;
    while (i < text.length) {
      const c: string = text.charAt(i);
      if (c !== '@' && c.charCodeAt(0) >= 33) {
        break;
      }
      i++;
    }
    return i === 0 ? text : text.substring(i);
  }

  /** 一段规则的"合法性"快检：返回 '' 表示括号平衡，否则是错误原因（书源编辑面板可直接展示） */
  static validate(rule: string, code: boolean = false): string {
    const cursor: RuleAnalyzer = new RuleAnalyzer(rule, code);
    let pos: number = 0;
    const len: number = rule.length;
    while (pos < len) {
      const c: string = rule.charAt(pos);
      if (c === '\'' || c === '"') {
        // 引号段整体跳过（引号内不参与平衡）
        pos++;
        while (pos < len) {
          const q: string = rule.charAt(pos);
          if (code && q === ESC_CHAR) {
            pos += 2;
            continue;
          }
          pos++;
          if (q === c) {
            break;
          }
        }
        continue;
      }
      if (c === '[' || c === '(' || c === '{') {
        cursor.setPos(pos);
        const close: string = c === '[' ? ']' : (c === '(' ? ')' : '}');
        if (!cursor.chompBalanced(c, close)) {
          return '第 ' + pos + ' 个字符开始的分组未闭合: ' + rule.substring(pos);
        }
        pos = cursor.getPos();
        continue;
      }
      pos++;
    }
    return '';
  }
}

/**
 * 顶层切分的静态门面 + 编译缓存（写法对齐 CssSelector.compile 的缓存）：
 * 同一个书源每次解析都拿同一批规则串，切分结果对所有实例都是纯函数，缓存命中率很高。
 * 只缓存**成功**的切分；抛错（未平衡）不缓存，方便书源改完立刻重试。
 */
export class RuleSplitter {
  private static cache: Map<string, RuleSplitResult> = new Map<string, RuleSplitResult>();

  /**
   * 切分并缓存（code = true 走 JS 代码平衡，对应 RuleAnalyzer(rule, true)）。
   * @param trimFirst 先做一次 trim()（跳过前导空白与 '@'）再切 —— 上游 getResultList / getElements
   *        都是 "RuleAnalyzer(rule).trim(); splitRule('@')" 这个顺序，按 '@' 切时必须带上，
   *        否则 `@css:.a@text` 会切出个空的首段
   */
  static split(rule: string, splits: string[], code: boolean = false, trimFirst: boolean = false): RuleSplitResult {
    const key: string = (code ? KEY_CODE_ON : KEY_CODE_OFF) + (trimFirst ? KEY_TRIM : '')
      + splits.join(KEY_SEQ_SEP) + KEY_RULE_SEP + rule;
    const cached: RuleSplitResult | undefined = RuleSplitter.cache.get(key);
    if (cached !== undefined) {
      return cached;
    }
    const cursor: RuleAnalyzer = new RuleAnalyzer(rule, code);
    if (trimFirst) {
      cursor.trim();
    }
    const rules: string[] = cursor.splitRule(splits);
    const result: RuleSplitResult = new RuleSplitResult(rules, cursor.elementsType);
    if (RuleSplitter.cache.size >= SPLIT_CACHE_LIMIT) {
      RuleSplitter.cache.clear();
    }
    RuleSplitter.cache.set(key, result);
    return result;
  }

  /** 元素级规则：`&&` / `||` / `%%`（AnalyzeByJSoup、AnalyzeByXPath） */
  static splitElements(rule: string): RuleSplitResult {
    return RuleSplitter.split(rule, SPLIT_SEQ_ELEMENTS, false);
  }

  /** JSONPath 取值规则：`&&` / `||` / `%%`，代码平衡（AnalyzeByJSonPath.getList / getStringList） */
  static splitJsonPath(rule: string): RuleSplitResult {
    return RuleSplitter.split(rule, SPLIT_SEQ_ELEMENTS, true);
  }

  /** JSONPath 单值规则：只要 `&&` / `||`，代码平衡（AnalyzeByJSonPath.getString） */
  static splitJsonPathOr(rule: string): RuleSplitResult {
    return RuleSplitter.split(rule, SPLIT_SEQ_OR, true);
  }

  /**
   * 元素路径逐级串联：按 `@` 切（getResultList / getElements）。
   * 上游是 "trim() 之后 splitRule('@')"，所以这里 trimFirst = true —— `@css:.a@text` 切出
   * ['css:.a', 'text']，不会多一个空首段。
   */
  static splitPath(rule: string): RuleSplitResult {
    return RuleSplitter.split(rule, SPLIT_SEQ_PATH, false, true);
  }

  /** 清空缓存（书源热更新 / 单测用） */
  static clearCache(): void {
    RuleSplitter.cache.clear();
  }

  /** 当前缓存条目数（诊断用） */
  static cacheSize(): number {
    return RuleSplitter.cache.size;
  }
}
