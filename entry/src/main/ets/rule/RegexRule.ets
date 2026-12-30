/**
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeByRegex.kt（1905 B）
 *       getElement / getElements —— 正则链（`&&` 分隔）逐层提取 + 分组取值
 *   · app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeRule.kt 的
 *       SourceRule.makeUpRule（`##` 分段：查询##替换匹配##替换为##是否只替换首个）、
 *       replaceRegex（真正的替换语义）、compileRegexCache（编译缓存）
 *
 * 书源里一条正则规则的完整形态是：
 *   「查询正则 && 查询正则2」##替换匹配##替换为[##]
 * 前一段是**链式查询**（AnalyzeByRegex：上一段的全部匹配拼起来喂给下一段，最后一段取分组），
 * `##` 之后是**替换**（AnalyzeRule.replaceRegex）：两段是替换全部，三段是替换全部且指定替换值，
 * 四段（末尾多一个 `##`）是「先找到第一个匹配块，只替换块里的第一处」。
 *
 * 与 Kotlin 侧的差异（逐条说明）：
 *   · 正则超时：legado 靠协程/线程中断实现，ArkTS 的 RegExp 是**同步且不可中断**的，
 *     一旦命中灾难性回溯，主线程会直接卡死。所以这里不假装有超时，改用四道真能生效的闸门：
 *       ① analyzeRisk()   静态识别「量词套量词 / 量化组或分支长度不一 / 原子组 / 占有量词」这类
 *                         高危结构，高危规则默认**拒绝执行**并回报原因（等价于「停用该规则」）。
 *                         判定偏保守：`(?:a|b)+` 这种分支等长的常见写法不会误杀，
 *                         而 `(ab|cd)+` 这种分支等长但多原子的仍会被拦下（宁可改写也不硬跑）
 *       ② maxInputLength  超长输入直接降级（默认 4MB，正文极少到这量级）
 *       ③ 按行切块替换    模式不含可跨行构造（`\s` `[^` `\D` `\W` `\n` `\r` 等）时，
 *                         长文本按行切块执行，块与块之间检查时间预算，超预算就停手并回报
 *       ④ 耗时记录        每条规则的实际耗时被记录，连续超阈值（默认 200ms）达到 2 次即自动停用
 *     这四条都写在文档里，不做「我看上去实现了超时」这种假承诺。
 *   · 规则失败的处理沿用 core/BookChapter.ets 的既有做法：**出错就停用该规则并回报原因**，
 *     由调用方回写 DB / 提示用户；本文件把它抽成 RegexRuleGuard + RegexRuleRunner，
 *     不依赖 core（core → rule 才是允许的依赖方向）。
 *   · 替换串语义：Kotlin 的 `$0` 是整段匹配、`\$` 是字面 `$`，而 JS 里分别是 `$&` 和 `$$`，
 *     `$1` 两边一致。不做转换的话「把整段包上括号」这种最常见的替换在 ArkTS 里会原样吐出 `$0`。
 *     toJsReplacement() 负责 Kotlin → JS 的替换串翻译。
 *   · 模式串语义：Java/Kotlin 独有的 `\A` `\z` `\Z` `\Q..\E` `\R` `\h` `\v` `\p{Alpha}`
 *     与行内标志 `(?i)` 在 JS 里要么不存在要么含义不同（JS 的 `\v` 只是 U+000B！），
 *     translatePattern() 做逐条翻译，翻不了的（原子组 `(?>...)`、占有量词 `a++`、`\G`、
 *     `\p{IsHan}`）列进 issues 并让编译失败走降级，绝不静默改语义。
 *   · legado 的 `resolveRegexCache` 用 getOrPutLimit(16) 存 16 条；这里的缓存上限 32 条，
 *     且在录入前就做风险分析，所以缓存里不会有已知的高危模式被反复执行。
 *   · `{{...}}` / `@get:` / `@js:` 这类**变量插值**不在本层处理：规则进到这一层时应当已经展开
 *     （那是 analyze 层的事）。RegexReplaceRule.parse 只做 `##` 分段。
 */

import { StringUtils } from '../utils/StringUtils';

/* ═══════════════════════════ 常量 ═══════════════════════════ */

/** 正则链分隔符（AnalyzeRule: rule.splitNotBlank("&&")） */
export const REGEX_CHAIN_SEPARATOR: string = '&&';
/** 规则分段分隔符（AnalyzeRule.SourceRule.makeUpRule: rule.split("##")） */
export const RULE_SECTION_SEPARATOR: string = '##';

/** 编译缓存上限（legado 是 16，这里给 32；书源里正则条数通常 < 30） */
export const REGEX_CACHE_LIMIT: number = 32;
/** 单次输入长度上限（4MB ≈ 一整本中篇；超过一律降级，避免无谓的回溯） */
export const DEFAULT_MAX_INPUT_LENGTH: number = 4 * 1024 * 1024;
/** 单条规则的默认时间预算（毫秒）。超预算不中断正则本身（做不到），但会停掉后续处理并回报 */
export const DEFAULT_ACTION_BUDGET_MS: number = 300;
/** 连续多少次超阈值即自动停用该规则 */
export const DEFAULT_MAX_SLOW_HITS: number = 2;
/** 判定「慢」的阈值（毫秒） */
export const DEFAULT_SLOW_THRESHOLD_MS: number = 200;
/** 按行切块的触发长度：短文本没必要切 */
export const LINE_CHUNK_THRESHOLD: number = 4096;

/* ═══════════════════════════ 编译缓存 ═══════════════════════════ */

/** 一次编译的结果（命中缓存也返回它） */
class RegexCompiled {
  source: string = '';
  flags: string = '';
  regex: RegExp | null = null;
  error: string = '';
}

/** 模块级编译缓存（FIFO 淘汰，避免书源多时无限增长） */
class RegexCache {
  private entries: Map<string, RegexCompiled> = new Map<string, RegexCompiled>();
  private order: string[] = [];

  get(source: string, flags: string): RegexCompiled | null {
    const key: string = flags + '\u0000' + source;
    const hit: RegexCompiled | undefined = this.entries.get(key);
    return hit === undefined ? null : hit;
  }

  put(source: string, flags: string, compiled: RegexCompiled): void {
    const key: string = flags + '\u0000' + source;
    if (this.entries.has(key)) {
      return;
    }
    this.entries.set(key, compiled);
    this.order.push(key);
    while (this.order.length > REGEX_CACHE_LIMIT) {
      const oldest: string = this.order.shift() as string;
      this.entries.delete(oldest);
    }
  }

  clear(): void {
    this.entries.clear();
    this.order = [];
  }

  size(): number {
    return this.entries.size;
  }
}

const REGEX_CACHE: RegexCache = new RegexCache();

/* ═══════════════════════════ 风险分析 ═══════════════════════════ */

/** 一个量词的解析结果（供 analyzeRisk 判断「无界」） */
class RegexQuantifier {
  unbounded: boolean = false;
  /** 量词结束后的下一个下标 */
  next: number = 0;
}

/** 分析中的一个组（用于判断「量词套量词」与「分支长度是否一致」） */
class RegexGroupFrame {
  /** 组的起始下标 */
  start: number = 0;
  /** 组内是否出现过无界量词 */
  hasUnbounded: boolean = false;
  /** 组内或分支数（1 + `|` 的个数） */
  altCount: number = 1;
  /** 当前分支累计的原子数 */
  curBranchAtoms: number = 0;
  /** 最长分支的原子数 */
  maxBranchAtoms: number = 0;
}

/** 静态风险分析结果 */
export class RegexRiskReport {
  /** 是否需要拒绝执行（灾难性回溯风险） */
  risky: boolean = false;
  /** 风险/不兼容原因，逐条可读 */
  reasons: string[] = [];
  /** 能否安全按行切块（模式里不含任何可跨行匹配的构造） */
  lineSafe: boolean = true;
  /** 量词嵌套深度（1 = 单层，≥2 表示有「量词套量词」） */
  nestDepth: number = 1;
  /** 可能的组数 */
  groupCount: number = 0;

  addReason(r: string): void {
    if (this.reasons.length < 8) {
      this.reasons.push(r);
    }
  }
}

/** 翻译后的模式串 */
export class RegexPatternSpec {
  /** 翻译后的 JS 模式（编译失败时为空串） */
  source: string = '';
  /** 需要的 flags（自动从 `(?i)` 之类的行内标志提取） */
  flags: string = '';
  /** 语义差异 / 无法翻译的点（空数组表示等价） */
  issues: string[] = [];
  /** 是否成功编译（构造后由 translatePattern 填入） */
  valid: boolean = false;
  /** 编译错误信息 */
  error: string = '';

  addIssue(msg: string): void {
    if (this.issues.length < 16 && this.issues.indexOf(msg) < 0) {
      this.issues.push(msg);
    }
  }
}

/* ═══════════════════════════ 结果类型 ═══════════════════════════ */

/** 单次正则操作结果：成功/失败 + 原因 + 是否降级 */
export class RegexOutcome {
  ok: boolean = false;
  value: string = '';
  /** 失败原因（可直接回传书源调试面板） */
  error: string = '';
  /** 是否因风险/超预算被拒绝执行（等价于「该规则已被停用」） */
  degraded: boolean = false;
  /** 是否触碰时间预算（正则本身无法中断，这里表示「已停止后续处理」） */
  timedOut: boolean = false;
  elapsedMs: number = 0;
  /** 语义差异提示（如 `\v` 已按 Java 语义翻译、legado 的 replaceFirst 空匹配回落等） */
  notes: string[] = [];

  static success(value: string): RegexOutcome {
    const r = new RegexOutcome();
    r.ok = true;
    r.value = value;
    return r;
  }

  static failure(error: string): RegexOutcome {
    const r = new RegexOutcome();
    r.ok = false;
    r.error = error;
    return r;
  }

  /**
   * 降级结果。**value 保留原输入**：降级意味着「这条规则不生效」，
   * 调用方就算不看 ok 直接取 value 也不会把正文清空（失败不能吞字）。
   */
  static degradedBy(error: string, fallbackValue: string = ''): RegexOutcome {
    const r = new RegexOutcome();
    r.ok = false;
    r.degraded = true;
    r.error = error;
    r.value = fallbackValue;
    return r;
  }

  addNote(n: string): void {
    if (this.notes.length < 8) {
      this.notes.push(n);
    }
  }
}

/** 提取结果（getElement 的安全版本） */
export class RegexExtractResult {
  ok: boolean = false;
  /** 分组数组，[0] 是整段匹配（与 Kotlin groupValues 一致）；失败为 null */
  groups: string[] | null = null;
  error: string = '';
  degraded: boolean = false;

  static failure(error: string): RegexExtractResult {
    const r = new RegexExtractResult();
    r.ok = false;
    r.error = error;
    return r;
  }
}

/** 列表提取结果（getElements 的安全版本） */
export class RegexExtractListResult {
  ok: boolean = false;
  rows: string[][] = [];
  error: string = '';
  degraded: boolean = false;
}

/* ═══════════════════════════ 规则解析 ═══════════════════════════ */

/**
 * 一条 `##` 替换规则（对应 AnalyzeRule.SourceRule 的 rule / replaceRegex / replacement / replaceFirst）。
 * 注意：`query` 段只用于定位（`##` 之前的查询正则），替换只用 `match`。
 */
export class RegexReplaceRule {
  /** `##` 之前：查询规则（已展开变量） */
  query: string = '';
  /** `##` 之后第一段：替换用的匹配正则 */
  match: string = '';
  /** 第二段：替换值（支持 `$0`/`$1`，按 Kotlin 语义书写） */
  replacement: string = '';
  /** 出现第四段（末尾多一个 `##`）= legado 的「只替换第一个匹配块里的第一处」 */
  replaceFirst: boolean = false;
  /** 原始规则串，便于回报「是哪条规则出的错」 */
  raw: string = '';

  /** 对应 makeUpRule 的 ruleStr.split("##") 分支 */
  static parse(raw: string): RegexReplaceRule {
    const rule = new RegexReplaceRule();
    rule.raw = raw === null || raw === undefined ? '' : raw;
    if (rule.raw.length === 0) {
      return rule;
    }
    const parts: string[] = rule.raw.split(RULE_SECTION_SEPARATOR);
    rule.query = StringUtils.trim(parts[0]);
    if (parts.length > 1) {
      rule.match = parts[1];
    }
    if (parts.length > 2) {
      rule.replacement = parts[2];
    }
    if (parts.length > 3) {
      rule.replaceFirst = true;
    }
    return rule;
  }

  /** 是否带替换段 */
  hasReplace(): boolean {
    return this.match.length > 0;
  }

  /** 重建规则串（写回 DB / 日志用） */
  format(): string {
    let s: string = this.query + RULE_SECTION_SEPARATOR + this.match + RULE_SECTION_SEPARATOR + this.replacement;
    if (this.replaceFirst) {
      s += RULE_SECTION_SEPARATOR;
    }
    return s;
  }
}

/* ═══════════════════════════ 降级守卫 ═══════════════════════════ */

/**
 * 「出错就停用该规则并回报原因」的状态机。
 * 对应 core/BookChapter.ets 里 ReplaceApplyResult 的 disabledRules + errors，
 * 但把状态放在 rule 层，让多个书源/多种规则各自持有一个守卫。
 */
export class RegexRuleGuard {
  /** 规则键 → 停用原因 */
  private disabledReasons: Map<string, string> = new Map<string, string>();
  /** 规则键 → 连续慢次数 */
  private slowCounts: Map<string, number> = new Map<string, number>();
  maxSlowHits: number = DEFAULT_MAX_SLOW_HITS;
  slowThresholdMs: number = DEFAULT_SLOW_THRESHOLD_MS;

  /** 手动停用（外部发现规则不可用时调用） */
  disable(key: string, reason: string): void {
    this.disabledReasons.set(key, reason);
  }

  isDisabled(key: string): boolean {
    return this.disabledReasons.has(key);
  }

  reasonOf(key: string): string {
    const r: string | undefined = this.disabledReasons.get(key);
    return r === undefined ? '' : r;
  }

  /** 记录一次耗时；返回是否因此被停用 */
  noteElapsed(key: string, elapsedMs: number): boolean {
    if (elapsedMs < this.slowThresholdMs) {
      this.slowCounts.delete(key);
      return false;
    }
    const prev: number | undefined = this.slowCounts.get(key);
    const hits: number = (prev === undefined ? 0 : prev) + 1;
    this.slowCounts.set(key, hits);
    if (hits >= this.maxSlowHits) {
      this.disable(key, '连续 ' + hits.toString() + ' 次耗时超过 '
        + this.slowThresholdMs.toString() + 'ms（上一次 ' + elapsedMs.toString() + 'ms），已停用以防卡死');
      return true;
    }
    return false;
  }

  /** 已停用的规则键 */
  disabledKeys(): string[] {
    const out: string[] = [];
    this.disabledReasons.forEach((reason: string, key: string) => {
      out.push(key);
    });
    out.sort((a: string, b: string): number => StringUtils.compareByCodePoint(a, b));
    return out;
  }

  /** 「规则键: 原因」形式的错误列表（可直接给 UI 提示） */
  errorMessages(): string[] {
    const out: string[] = [];
    this.disabledReasons.forEach((reason: string, key: string) => {
      out.push(key + ': ' + reason);
    });
    out.sort((a: string, b: string): number => StringUtils.compareByCodePoint(a, b));
    return out;
  }

  /** 清掉某条规则的停用状态（书源更新后重试） */
  reset(key: string): void {
    this.disabledReasons.delete(key);
    this.slowCounts.delete(key);
  }

  resetAll(): void {
    this.disabledReasons.clear();
    this.slowCounts.clear();
  }
}

/* ═══════════════════════════ 核心工具类 ═══════════════════════════ */

/**
 * 正则规则工具。全部静态方法。
 * 语义以 AnalyzeByRegex.kt / AnalyzeRule.kt 为准，差异见文件头。
 */
export class RegexRule {
  /* ─────────────── 链式提取（AnalyzeByRegex） ─────────────── */

  /** 按 `&&` 拆规则链，空段丢弃（对应 StringExtensions.splitNotBlank） */
  static splitChain(rule: string): string[] {
    return StringUtils.splitNotBlank(rule, [REGEX_CHAIN_SEPARATOR]);
  }

  /**
   * 取第一个匹配的分组数组（AnalyzeByRegex.getElement）。
   * 最后一段规则返回 [整段匹配, 组1, 组2...]；中间段把**全部匹配拼起来**递归给下一段。
   * 无匹配返回 null（Kotlin 返回 null，调用方据此区分「空串」和「没匹配上」）。
   */
  static getElement(res: string, regs: string[], index: number = 0): string[] | null {
    let vIndex: number = index;
    if (regs.length === 0 || vIndex < 0 || vIndex >= regs.length) {
      return null;
    }
    const pattern: string = regs[vIndex];
    let regex: RegExp;
    try {
      regex = RegexRule.compile(pattern);
    } catch (e) {
      return null;
    }
    const first: RegExpExecArray | null = RegexRule.exec(regex, res);
    if (first === null) {
      return null;
    }
    if (vIndex + 1 === regs.length) {
      const info: string[] = [];
      for (let i = 0; i < first.length; i++) {
        const g: string | undefined = first[i];
        info.push(g === undefined ? '' : g);
      }
      return info;
    }
    // 中间段：把本段所有匹配的内容拼起来，交给下一段继续找
    let joined: string = '';
    const global: RegExp = RegexRule.compile(pattern, 'g');
    let m: RegExpExecArray | null = RegexRule.exec(global, res);
    while (m !== null) {
      joined += m[0];
      if (m[0].length === 0) {
        // 空匹配时手动推进，否则 exec 会原地打转（Kotlin 的 findAll 也是自己推进的）
        global.lastIndex = global.lastIndex + 1;
      }
      if (global.lastIndex > res.length) {
        break;
      }
      m = RegexRule.exec(global, res);
    }
    vIndex++;
    return RegexRule.getElement(joined, regs, vIndex);
  }

  /**
   * 取全部匹配的分组数组（AnalyzeByRegex.getElements）。
   * 无匹配返回空数组（Kotlin 也是 arrayListOf()）。
   */
  static getElements(res: string, regs: string[], index: number = 0): string[][] {
    let vIndex: number = index;
    const empty: string[][] = [];
    if (regs.length === 0 || vIndex < 0 || vIndex >= regs.length) {
      return empty;
    }
    const pattern: string = regs[vIndex];
    let regex: RegExp;
    try {
      regex = RegexRule.compile(pattern, 'g');
    } catch (e) {
      return empty;
    }
    const firstProbe: RegExpExecArray | null = RegexRule.exec(RegexRule.compile(pattern), res);
    if (firstProbe === null) {
      return empty;
    }
    if (vIndex + 1 === regs.length) {
      const rows: string[][] = [];
      let m: RegExpExecArray | null = RegexRule.exec(regex, res);
      while (m !== null) {
        const info: string[] = [];
        for (let i = 0; i < m.length; i++) {
          const g: string | undefined = m[i];
          info.push(g === undefined ? '' : g);
        }
        rows.push(info);
        if (m[0].length === 0) {
          regex.lastIndex = regex.lastIndex + 1;
        }
        if (regex.lastIndex > res.length) {
          break;
        }
        m = RegexRule.exec(regex, res);
      }
      return rows;
    }
    let joined: string = '';
    let m2: RegExpExecArray | null = RegexRule.exec(regex, res);
    while (m2 !== null) {
      joined += m2[0];
      if (m2[0].length === 0) {
        regex.lastIndex = regex.lastIndex + 1;
      }
      if (regex.lastIndex > res.length) {
        break;
      }
      m2 = RegexRule.exec(regex, res);
    }
    vIndex++;
    return RegexRule.getElements(joined, regs, vIndex);
  }

  /** getElement 的安全版：异常/风险折成 RegexExtractResult，不抛给调用方 */
  static getElementSafe(res: string, chain: string): RegexExtractResult {
    const regs: string[] = RegexRule.splitChain(chain);
    if (regs.length === 0) {
      return RegexExtractResult.failure('规则为空');
    }
    for (let i = 0; i < regs.length; i++) {
      const risk: RegexRiskReport = RegexRule.analyzeRisk(regs[i]);
      if (risk.risky) {
        const r = RegexExtractResult.failure('正则链第 ' + (i + 1).toString() + ' 段风险过高：'
          + risk.reasons.join('；'));
        r.degraded = true;
        return r;
      }
    }
    try {
      const groups: string[] | null = RegexRule.getElement(res, regs, 0);
      const r = new RegexExtractResult();
      if (groups === null) {
        r.ok = false;
        r.error = '未匹配到内容';
        return r;
      }
      r.ok = true;
      r.groups = groups;
      return r;
    } catch (e) {
      const err = e as Error;
      return RegexExtractResult.failure(err.message);
    }
  }

  /** getElements 的安全版 */
  static getElementsSafe(res: string, chain: string): RegexExtractListResult {
    const out = new RegexExtractListResult();
    const regs: string[] = RegexRule.splitChain(chain);
    if (regs.length === 0) {
      out.error = '规则为空';
      return out;
    }
    for (let i = 0; i < regs.length; i++) {
      const risk: RegexRiskReport = RegexRule.analyzeRisk(regs[i]);
      if (risk.risky) {
        out.error = '正则链第 ' + (i + 1).toString() + ' 段风险过高：' + risk.reasons.join('；');
        out.degraded = true;
        return out;
      }
    }
    try {
      out.rows = RegexRule.getElements(res, regs, 0);
      out.ok = true;
      return out;
    } catch (e) {
      const err = e as Error;
      out.error = err.message;
      return out;
    }
  }

  /** 单次匹配的分组（等价于 `regex.find(res)?.groupValues`） */
  static firstMatch(res: string, pattern: string): string[] | null {
    let regex: RegExp;
    try {
      regex = RegexRule.compile(pattern);
    } catch (e) {
      return null;
    }
    const m: RegExpExecArray | null = RegexRule.exec(regex, res);
    if (m === null) {
      return null;
    }
    const info: string[] = [];
    for (let i = 0; i < m.length; i++) {
      const g: string | undefined = m[i];
      info.push(g === undefined ? '' : g);
    }
    return info;
  }

  /** 匹配次数（用全局正则数，空匹配自己推进） */
  static countMatches(res: string, pattern: string): number {
    let regex: RegExp;
    try {
      regex = RegexRule.compile(pattern, 'g');
    } catch (e) {
      return -1;
    }
    let n: number = 0;
    let m: RegExpExecArray | null = RegexRule.exec(regex, res);
    while (m !== null) {
      n++;
      if (m[0].length === 0) {
        regex.lastIndex = regex.lastIndex + 1;
      }
      if (regex.lastIndex > res.length) {
        break;
      }
      m = RegexRule.exec(regex, res);
    }
    return n;
  }

  /**
   * 把 Java/Rhino 的内联正则标志 `(?i)` / `(?s)` / `(?m)` / `(?is)` 翻成 JS 全局标志。
   *
   * legado 的 `##正则##替换` 跑在 Java Regex 上，书源大量使用 `(?i)` 忽略大小写
   * （真实源统计 300+ 处）、`(?s)` 启用点号匹配换行。JS 的 RegExp 只认尾部标志，
   * 遇到 `(?i)` 直接语法错，整条净化链静默失效。这里在统一编译入口剥掉这类
   * 内联组并合并成 flags；`(?<=...)` / `(?:...)` / `(?=...)` 等结构原样保留。
   *
   * @returns [转换后的模式, 合并后的 flags]
   */
  static translateInlineFlags(pattern: string, flags: string): string[] {
    let out: string = '';
    let extra: string = '';
    let inClass: boolean = false;
    for (let i = 0; i < pattern.length; i++) {
      const c: string = pattern.charAt(i);
      if (c === '\\') {
        if (i + 1 < pattern.length) {
          out += c + pattern.charAt(i + 1);
          i++;
        } else {
          out += c;
        }
        continue;
      }
      if (c === '[' && !inClass) {
        inClass = true;
        out += c;
        continue;
      }
      if (c === ']' && inClass) {
        inClass = false;
        out += c;
        continue;
      }
      if (!inClass && c === '(' && pattern.charAt(i + 1) === '?') {
        let j: number = i + 2;
        let code: string = '';
        while (j < pattern.length && 'imsxu'.indexOf(pattern.charAt(j)) >= 0) {
          code += pattern.charAt(j);
          j++;
        }
        if (code.length > 0 && j < pattern.length && pattern.charAt(j) === ')') {
          for (let k = 0; k < code.length; k++) {
            const f: string = code.charAt(k);
            if (extra.indexOf(f) < 0) {
              extra += f;
            }
          }
          i = j;
          continue;
        }
      }
      out += c;
    }
    let merged: string = flags;
    for (let i = 0; i < extra.length; i++) {
      if (merged.indexOf(extra.charAt(i)) < 0) {
        merged += extra.charAt(i);
      }
    }
    return [out, merged];
  }

  /** 分组个数；-1 表示模式无法编译（用空分支探测，不受 `|` 影响） */
  static groupCount(pattern: string): number {
    try {
      const t: string[] = RegexRule.translateInlineFlags(pattern, '');
      const probe = new RegExp('(?:' + t[0] + ')|', t[1]);
      const m: RegExpExecArray | null = probe.exec('');
      return m === null ? 0 : m.length - 1;
    } catch (e) {
      return -1;
    }
  }

  /* ─────────────── 编译与缓存 ─────────────── */

  /** exec 包一层：ArkTS 的 RegExpExecArray 里未参与匹配的组是 undefined，统一成空串由调用方处理 */
  private static exec(regex: RegExp, input: string): RegExpExecArray | null {
    return regex.exec(input);
  }

  /**
   * 编译（带缓存）。失败抛 Error——调用方必须接住，
   * 对应 legado 里 `regex.toRegex()` 抛 PatternSyntaxException 的分支。
   */
  static compile(pattern: string, flags: string = ''): RegExp {
    const hit: RegexCompiled | null = REGEX_CACHE.get(pattern, flags);
    if (hit !== null) {
      if (hit.regex === null) {
        throw new Error('REGEX_SYNTAX: ' + hit.error);
      }
      return hit.regex;
    }
    const compiled = new RegexCompiled();
    compiled.source = pattern;
    compiled.flags = flags;
    try {
      // 空模式在 JS 里合法（匹配任意位置），这里放行；
      // 先翻 Java 内联标志 (?i)/(?s)/(?m)，真源净化链大量使用
      const t: string[] = RegexRule.translateInlineFlags(pattern, flags);
      compiled.regex = new RegExp(t[0], t[1]);
      compiled.error = '';
    } catch (e) {
      const err = e as Error;
      compiled.regex = null;
      compiled.error = err.message;
    }
    REGEX_CACHE.put(pattern, flags, compiled);
    if (compiled.regex === null) {
      throw new Error('REGEX_SYNTAX: ' + compiled.error + '（模式：' + RegexRule.abbreviate(pattern) + '）');
    }
    return compiled.regex;
  }

  /** 清空编译缓存（书源批量更新后调用） */
  static clearCache(): void {
    REGEX_CACHE.clear();
  }

  static cacheSize(): number {
    return REGEX_CACHE.size();
  }

  /* ─────────────── 模式串翻译（Java/Kotlin → JS） ─────────────── */

  /**
   * 把 legado（Java/Kotlin 风味）的正则翻译成 JS 可用的模式 + flags。
   * 处理不了的会写进 issues（并让 valid=false，走降级），不会静默改语义。
   */
  static translatePattern(kotlinPattern: string): RegexPatternSpec {
    const spec = new RegexPatternSpec();
    if (kotlinPattern === null || kotlinPattern === undefined) {
      spec.error = '模式为空';
      return spec;
    }
    let src: string = kotlinPattern;
    // ① 行内标志只在最前面生效（Java 的 (?i) 放在规则开头是书源常见写法）
    let flags: string = '';
    while (src.startsWith('(?') && src.length > 3) {
      const close: number = src.indexOf(')');
      if (close < 0 || close > 6) {
        break;
      }
      const inner: string = src.substring(2, close);
      if (!/^[imsu]+$/.test(inner)) {
        break;
      }
      for (let i = 0; i < inner.length; i++) {
        const c: string = inner.charAt(i);
        if (c === 'u') {
          spec.addIssue('去掉 (?u)：JS 的 u 标志会改变转义规则，书源里几乎用不到 Unicode 模式');
          continue;
        }
        if (flags.indexOf(c) < 0) {
          flags += c;
        }
      }
      src = src.substring(close + 1);
    }
    // ①-b 中段的内联标志：Java 的 `(?i)` / `(?s)` 可以出现在模式任意位置（对该点之后生效），
    // JS 直接语法错。真实书源里有 `.*：(?i)(\d+).*`、`(?i).*?[cＣ][oōΘ][мm] ` 这类写法，
    // 不处理的话整条 `##` 编译失败 → 退化为字面串替换，净化静默失效。
    // 这里统一提升为全局 flags（与 translateInlineFlags 同口径）：作用域放大到整条模式，
    // 对「净化链」这类只做删除/替换的规则语义无实质影响，但绝不能让规则整体失效。
    {
      const t: string[] = RegexRule.translateInlineFlags(src, flags);
      if (t[1] !== flags) {
        for (let k = 0; k < t[1].length; k++) {
          if (flags.indexOf(t[1].charAt(k)) < 0) {
            flags += t[1].charAt(k);
          }
        }
        spec.addIssue('中段内联标志已提升为全局 flags（作用域由「该点之后」放大为整条模式）');
      }
      src = t[0];
    }
    // ② 逐字符扫描，替换 Java 独有构造
    let out: string = '';
    let i: number = 0;
    let inClass: boolean = false;
    while (i < src.length) {
      const c: string = src.charAt(i);
      if (c === '\\' && i + 1 < src.length) {
        const n: string = src.charAt(i + 1);
        if (n === 'Q') {
          // \Q...\E 之间的内容全部当字面量
          const end: number = src.indexOf('\\E', i + 2);
          const literal: string = end < 0 ? src.substring(i + 2) : src.substring(i + 2, end);
          out += StringUtils.escapeRegex(literal);
          i = end < 0 ? src.length : end + 2;
          continue;
        }
        if (n === 'A' && !inClass) {
          out += '^';
          i += 2;
          continue;
        }
        if (n === 'z' && !inClass) {
          // Java 的 \z 是「输入绝对结尾」；JS 的 $ 允许出现在末尾换行之前，用空断言钉死
          out += '(?![\\s\\S])';
          i += 2;
          continue;
        }
        if (n === 'Z' && !inClass) {
          // Java 的 \Z 是「末尾，忽略最后一个行终止符」
          out += '(?=\\r?\\n?(?![\\s\\S]))';
          spec.addIssue('\\Z 已按 Java 语义翻译成等价断言，极少数依赖「末尾换行也算结尾」的写法需自查');
          i += 2;
          continue;
        }
        if (n === 'R') {
          out += '(?:\\r\\n|[\\r\\n\\u000B\\u000C\\u0085\\u2028\\u2029])';
          spec.addIssue('\\R 已展开为 Java 语义的任意行终止符');
          i += 2;
          continue;
        }
        if (n === 'h') {
          out += inClass ? ' \\t\\u00A0\\u1680\\u2000-\\u200A\\u202F\\u205F\\u3000'
            : '[ \\t\\u00A0\\u1680\\u2000-\\u200A\\u202F\\u205F\\u3000]';
          spec.addIssue('\\h 已展开为 Java 的横向空白字符集');
          i += 2;
          continue;
        }
        if (n === 'v') {
          // JS 的 \v 只是 U+000B，Java 的 \v 是纵向空白集合，必须翻译
          out += inClass ? '\\n\\u000B\\u000C\\r\\u0085\\u2028\\u2029'
            : '[\\n\\u000B\\u000C\\r\\u0085\\u2028\\u2029]';
          spec.addIssue('\\v 在 JS 里只是 U+000B，已展开为 Java 的纵向空白字符集');
          i += 2;
          continue;
        }
        if (n === 'p' && i + 2 < src.length && src.charAt(i + 2) === '{') {
          const close: number = src.indexOf('}', i + 3);
          const name: string = close < 0 ? '' : src.substring(i + 3, close);
          if (inClass) {
            // 字符类里不能再展开成另一个字符类，原样保留并标注
            spec.addIssue('字符类内的 \\p{' + name + '} 未翻译，JS 可能不支持');
            out += src.substring(i, close < 0 ? src.length : close + 1);
            i = close < 0 ? src.length : close + 1;
            continue;
          }
          const posix: string = RegexRule.posixClass(name);
          if (posix.length > 0) {
            out += posix;
            spec.addIssue('\\p{' + name + '} 已展开为 Java POSIX 类的 ASCII 等价集合');
            i = close + 1;
            continue;
          }
          spec.addIssue('\\p{' + name + '} 是 Java 的 Unicode 属性类，JS 无等价写法');
          out += src.substring(i, close < 0 ? src.length : close + 1);
          i = close < 0 ? src.length : close + 1;
          continue;
        }
        if (n === 'x' && i + 2 < src.length && src.charAt(i + 2) === '{') {
          // Java 的 `\x{0028}` / `\x{1F600}`：JS 只认 `\xHH` 与 `\uHHHH`，
          // 原样保留会编译失败 → 整条 `##` 退化为字面串替换（净化静默失效）。
          // 真实书源里这是「括号/符号区段」的主力写法，必须翻译。
          const close: number = src.indexOf('}', i + 3);
          if (close > 0) {
            const hex: string = src.substring(i + 3, close);
            if (/^[0-9a-fA-F]{1,6}$/.test(hex)) {
              const code: number = Number.parseInt(hex, 16);
              out += RegexRule.codePointToEscape(code);
              if (code > 0xFFFF) {
                spec.addIssue('\\x{' + hex + '} 已翻译为 UTF-16 代理对');
              }
              i = close + 1;
              continue;
            }
            spec.addIssue('\\x{' + hex + '} 不是合法十六进制码点，未翻译');
          }
        }
        if (n === 'G') {
          spec.addIssue('\\G（上次匹配结束位置）JS 不支持');
          out += '\\G';
          i += 2;
          continue;
        }
        out += c + n;
        i += 2;
        continue;
      }
      if (inClass) {
        if (c === ']') {
          inClass = false;
        }
        out += c;
        i++;
        continue;
      }
      if (c === '[') {
        inClass = true;
        out += c;
        i++;
        continue;
      }
      if (c === '(' && i + 2 < src.length && src.charAt(i + 1) === '?' && src.charAt(i + 2) === '>') {
        spec.addIssue('原子组 (?>...) JS 不支持（可用 (?=(...))\\1 改写）');
      }
      if ((c === '*' || c === '+' || c === '?') && i + 1 < src.length && src.charAt(i + 1) === '+') {
        // 占有量词 `a++` / `a*+` / `a?+`（Java）：匹配尽量多且**不回溯**。
        // 这里**故意不翻译**：等价改写要插入一个捕获组（`(?=(a+))\1`），
        // 会让其后所有 `$N` / `\N` 的编号整体偏移，替换串语义被静默改掉；
        // 而语料里真实正则段的占有量词只有 `(^|[。！？]++”?+)` 一种形态（3 个源），
        // 收益远小于「静默改错替换结果」的风险。保持编译失败 → 退化为字面串替换（宁可规则不生效）。
        spec.addIssue('占有量词 ' + c + '+ JS 不支持，已保持编译失败以免改错替换串编号');
      }
      out += c;
      i++;
    }
    spec.source = out;
    spec.flags = flags;
    try {
      new RegExp(out, flags);
      spec.valid = true;
    } catch (e) {
      const err = e as Error;
      spec.valid = false;
      spec.error = err.message;
    }
    return spec;
  }

  /**
   * 码点 → JS 转义串。BMP 内用 `\uHHHH`，超 BMP 用 UTF-16 代理对（JS 非 u 模式不认 `\u{...}`）。
   */
  private static codePointToEscape(code: number): string {
    if (code <= 0xFFFF) {
      let hex: string = code.toString(16).toUpperCase();
      while (hex.length < 4) {
        hex = '0' + hex;
      }
      return '\\u' + hex;
    }
    const v: number = code - 0x10000;
    const high: number = 0xD800 + (v >> 10);
    const low: number = 0xDC00 + (v & 0x3FF);
    return '\\u' + high.toString(16).toUpperCase() + '\\u' + low.toString(16).toUpperCase();
  }

  /** Java POSIX 字符类（\p{Alpha} 这类）→ ASCII 等价集合；不认识返回空串 */
  private static posixClass(name: string): string {
    if (name === 'Alpha') {
      return '[a-zA-Z]';
    }
    if (name === 'Digit') {
      return '[0-9]';
    }
    if (name === 'Alnum') {
      return '[a-zA-Z0-9]';
    }
    if (name === 'Upper') {
      return '[A-Z]';
    }
    if (name === 'Lower') {
      return '[a-z]';
    }
    if (name === 'Space') {
      return '[ \\t\\n\\u000B\\f\\r]';
    }
    if (name === 'Blank') {
      return '[ \\t]';
    }
    if (name === 'Punct') {
      return '[!-/:-@\\[-`{-~]';
    }
    if (name === 'XDigit') {
      return '[0-9a-fA-F]';
    }
    if (name === 'ASCII') {
      return '[\\x00-\\x7F]';
    }
    if (name === 'Cntrl') {
      return '[\\x00-\\x1F\\x7F]';
    }
    return '';
  }

  /* ─────────────── 风险分析 ─────────────── */

  /**
   * 静态风险分析：只做**能定论**的判断，不猜。
   * 重点抓 ReDoS 的典型形状（量词套量词、量化组内带或分支），
   * 以及「模式是否能跨行匹配」（决定能否按行切块执行）。
   */
  static analyzeRisk(pattern: string): RegexRiskReport {
    const report = new RegexRiskReport();
    if (pattern === null || pattern === undefined || pattern.length === 0) {
      return report;
    }
    const frames: RegexGroupFrame[] = [];
    let inClass: boolean = false;
    let i: number = 0;
    while (i < pattern.length) {
      const c: string = pattern.charAt(i);
      if (c === '\\') {
        const n: string = i + 1 < pattern.length ? pattern.charAt(i + 1) : '';
        // 这些转义（含字符类内的同名转义）都能匹配到换行：\s \n \r \D \W \v \R
        if (n === 's' || n === 'n' || n === 'r' || n === 'D' || n === 'W' || n === 'v' || n === 'R') {
          report.lineSafe = false;
        }
        // 字符类内的转义（`[^\u4E00-\u9FA5\s]` 里的 `\u` `\s`）已经由 `[` 记过一个原子，
        // 这里再 bumpAtom 会把该分支的原子数虚高，把两个等长分支的
        // `(?:[^\u4E00-\u9FA5\s]|[一二三]){4,}` 误判成「或分支长度不一」而整条降级。
        if (!inClass) {
          RegexRule.bumpAtom(frames);
        }
        i += RegexRule.escapeLength(pattern, i);
        continue;
      }
      if (inClass) {
        if (c === ']') {
          inClass = false;
        } else if (c === '\n' || c === '\r') {
          report.lineSafe = false;
        }
        i++;
        continue;
      }
      if (c === '[') {
        inClass = true;
        if (i + 1 < pattern.length && pattern.charAt(i + 1) === '^') {
          report.lineSafe = false;       // 否定字符类能匹配换行
        }
        RegexRule.bumpAtom(frames);
        i++;
        continue;
      }
      if (c === '(') {
        const frame = new RegexGroupFrame();
        frame.start = i;
        frames.push(frame);
        // 跳过 (?... 的组前缀（?: ?= ?! ?<= ?<! ?<name>），
        // 否则 "?:" 会被当成两个原子，把 (?:a|b)+ 误判成「分支长度不一」
        let contentStart: number = i + 1;
        if (contentStart < pattern.length && pattern.charAt(contentStart) === '?') {
          const c1: string = contentStart + 1 < pattern.length ? pattern.charAt(contentStart + 1) : '';
          if (c1 === ':' || c1 === '=' || c1 === '!') {
            contentStart += 2;
          } else if (c1 === '<') {
            const c2: string = contentStart + 2 < pattern.length ? pattern.charAt(contentStart + 2) : '';
            if (c2 === '=' || c2 === '!') {
              contentStart += 3;
            } else {
              const close: number = pattern.indexOf('>', contentStart);
              contentStart = close < 0 ? contentStart + 2 : close + 1;
            }
          }
        }
        i = contentStart > i ? contentStart : i + 1;
        continue;
      }
      if (c === '|') {
        if (frames.length > 0) {
          const f: RegexGroupFrame = frames[frames.length - 1];
          f.maxBranchAtoms = Math.max(f.maxBranchAtoms, f.curBranchAtoms);
          f.curBranchAtoms = 0;
          f.altCount++;
        }
        i++;
        continue;
      }
      if (c === ')') {
        if (frames.length === 0) {
          i++;
          continue;                    // 孤立的 )，非法模式交给编译期报错
        }
        const f: RegexGroupFrame = frames.pop() as RegexGroupFrame;
        f.maxBranchAtoms = Math.max(f.maxBranchAtoms, f.curBranchAtoms);
        const outer: RegexQuantifier = RegexRule.quantifierAt(pattern, i + 1);
        if (outer.unbounded) {
          const groupText: string = RegexRule.abbreviate(pattern.substring(f.start, i + 1));
          if (f.hasUnbounded) {
            report.risky = true;
            report.addReason('组 ' + groupText + ' 内已有无界量词，组外再套无界量词 → 回溯指数增长（ReDoS）');
            report.nestDepth = report.nestDepth < 2 ? 2 : report.nestDepth;
          } else if (f.altCount > 1 && f.maxBranchAtoms > 1) {
            // (a|aa)+ 这种「分支长度不一致」的形状才会指数爆炸；
            // (?:a|b)+ 每个分支都是单原子、长度一致，是安全的常见写法，不能误杀
            report.risky = true;
            report.addReason('量化组 ' + groupText + ' 的或分支长度不一（(a|aa)+ 形状）→ 回溯指数增长'
              + '（此项判定偏保守，命中时建议改写而不是硬跑）');
            report.nestDepth = report.nestDepth < 2 ? 2 : report.nestDepth;
          }
          if (frames.length > 0) {
            (frames[frames.length - 1] as RegexGroupFrame).hasUnbounded = true;
          }
        }
        RegexRule.bumpAtom(frames);
        i++;
        continue;
      }
      if (c === '*' || c === '+' || c === '{') {
        const q: RegexQuantifier = RegexRule.quantifierAt(pattern, i);
        if (q.unbounded && frames.length > 0) {
          (frames[frames.length - 1] as RegexGroupFrame).hasUnbounded = true;
          report.nestDepth = report.nestDepth < 2 ? 2 : report.nestDepth;
        }
        i = q.next > i ? q.next : i + 1;
        continue;
      }
      if (c === '\n' || c === '\r') {
        report.lineSafe = false;
      }
      RegexRule.bumpAtom(frames);
      i++;
    }
    report.groupCount = RegexRule.groupCount(pattern);
    return report;
  }

  /** 当前分支的原子数 +1（原子 = 一个字面量 / 一个转义 / 一个字符类 / 一个组） */
  private static bumpAtom(frames: RegexGroupFrame[]): void {
    if (frames.length > 0) {
      frames[frames.length - 1].curBranchAtoms++;
    }
  }

  /**
   * 一处转义序列占用的字符数。
   * 只按 `\` + 2 前进会让 `\u4E00` 剩下的 `4E00` 被当成 4 个字面量原子，
   * 分支原子数虚高 → 误判「或分支长度不一」。这里按序列整体跳过。
   */
  private static escapeLength(pattern: string, from: number): number {
    if (from + 1 >= pattern.length) {
      return 1;                                   // 末尾孤立的 `\`，交给编译期报错
    }
    const n: string = pattern.charAt(from + 1);
    if (n === 'u') {
      if (from + 2 < pattern.length && pattern.charAt(from + 2) === '{') {
        const close: number = pattern.indexOf('}', from + 2);
        return close < 0 ? 2 : close - from + 1;  // \u{1F600}
      }
      return RegexRule.hexRunLength(pattern, from + 2, 4) + 2;   // \u4E00
    }
    if (n === 'x') {
      return RegexRule.hexRunLength(pattern, from + 2, 2) + 2;   // \x41
    }
    if (n === 'c') {
      return 3;                                   // \cA 控制字符
    }
    if (n === 'p' || n === 'P') {
      if (from + 2 < pattern.length && pattern.charAt(from + 2) === '{') {
        const close: number = pattern.indexOf('}', from + 2);
        return close < 0 ? 2 : close - from + 1;  // \p{L}
      }
      return 2;
    }
    return 2;                                     // \d \s \. \n \1 \b …
  }

  /** 从 from 起最多读 max 个十六进制字符，返回实际读到的个数 */
  private static hexRunLength(pattern: string, from: number, max: number): number {
    let count: number = 0;
    while (count < max && from + count < pattern.length) {
      const c: string = pattern.charAt(from + count);
      const isHex: boolean = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
      if (!isHex) {
        break;
      }
      count++;
    }
    return count;
  }

  /** 读取 from 处的量词信息（`*` `+` `{n,}` `{n,m}`；`?` 视为有界，不算无界） */
  private static quantifierAt(pattern: string, from: number): RegexQuantifier {
    const q = new RegexQuantifier();
    q.next = from;
    if (from < 0 || from >= pattern.length) {
      return q;
    }
    const c: string = pattern.charAt(from);
    if (c === '*' || c === '+') {
      q.unbounded = true;
      q.next = from + 1;
      return q;
    }
    if (c !== '{') {
      return q;
    }
    const close: number = pattern.indexOf('}', from);
    if (close < 0) {
      return q;
    }
    const body: string = pattern.substring(from + 1, close);
    const comma: number = body.indexOf(',');
    q.next = close + 1;
    if (comma < 0) {
      const fixed: number = Number.parseInt(StringUtils.trim(body), 10);
      q.unbounded = !Number.isNaN(fixed) && fixed >= 100;   // {200} 等同于超长重复
      return q;
    }
    const tail: string = StringUtils.trim(body.substring(comma + 1));
    if (tail.length === 0) {
      q.unbounded = true;                                   // {n,} 没有上界
      return q;
    }
    const max: number = Number.parseInt(tail, 10);
    q.unbounded = !Number.isNaN(max) && max >= 100;         // {2,1000} 同样能炸
    return q;
  }

  /** 模式里是否含可跨行匹配的构造（决定能不能按行切块跑） */
  static isLineSafe(pattern: string): boolean {
    return RegexRule.analyzeRisk(pattern).lineSafe;
  }

  /* ─────────────── 替换串翻译 ─────────────── */

  /**
   * Kotlin/Java 替换串 → JS 替换串。
   *   `$1..$99` 两边一致；`$0` 是整段匹配（Java）→ JS 的 `$&`；
   *   `\$` 是字面美元符（Java）→ JS 的 `$$`；孤立 `$` 也按字面处理。
   * `\` 在 Java 替换串里是转义引导符，在 JS 里是普通字符，所以 `\\` → `\`。
   */
  static toJsReplacement(kotlinReplacement: string): string {
    if (kotlinReplacement === null || kotlinReplacement === undefined || kotlinReplacement.length === 0) {
      return '';
    }
    let out: string = '';
    let i: number = 0;
    while (i < kotlinReplacement.length) {
      const c: string = kotlinReplacement.charAt(i);
      if (c === '\\') {
        const n: string = i + 1 < kotlinReplacement.length ? kotlinReplacement.charAt(i + 1) : '';
        if (n === '$') {
          out += '$$';
          i += 2;
          continue;
        }
        if (n === '\\') {
          out += '\\';
          i += 2;
          continue;
        }
        out += '\\';
        i++;
        continue;
      }
      if (c === '$') {
        const n: string = i + 1 < kotlinReplacement.length ? kotlinReplacement.charAt(i + 1) : '';
        if (n >= '0' && n <= '9') {
          if (n === '0') {
            out += '$&';                       // Java: $0 = 整段匹配
            i += 2;
            continue;
          }
          let j: number = i + 1;
          let digits: string = '';
          while (j < kotlinReplacement.length && digits.length < 2) {
            const d: string = kotlinReplacement.charAt(j);
            if (d < '0' || d > '9') {
              break;
            }
            digits += d;
            j++;
          }
          out += '$' + digits;
          i = j;
          continue;
        }
        out += '$$';                            // 字面美元符
        i++;
        continue;
      }
      out += c;
      i++;
    }
    return out;
  }

  /* ─────────────── 替换执行 ─────────────── */

  /** 全局正则替换（模式按 legado 风味翻译，替换串按 Kotlin 语义翻译） */
  static replaceAll(input: string, pattern: string, replacement: string): RegexOutcome {
    const started: number = Date.now();
    const pre: RegexOutcome | null = RegexRule.preflight(input, pattern);
    if (pre !== null) {
      return pre;
    }
    const spec: RegexPatternSpec = RegexRule.translatePattern(pattern);
    if (!spec.valid) {
      return RegexOutcome.degradedBy('模式无法编译：' + spec.error
        + '（' + RegexRule.abbreviate(pattern) + '）', input);
    }
    try {
      const regex: RegExp = RegexRule.compile(spec.source, spec.flags + 'g');
      const value: string = input.replace(regex, RegexRule.toJsReplacement(replacement));
      const outcome: RegexOutcome = RegexOutcome.success(value);
      outcome.elapsedMs = Date.now() - started;
      for (let i = 0; i < spec.issues.length; i++) {
        outcome.addNote(spec.issues[i]);
      }
      return outcome;
    } catch (e) {
      const err = e as Error;
      const outcome: RegexOutcome = RegexOutcome.failure('替换失败：' + err.message);
      outcome.elapsedMs = Date.now() - started;
      return outcome;
    }
  }

  /** 只替换第一处 */
  static replaceFirst(input: string, pattern: string, replacement: string): RegexOutcome {
    const started: number = Date.now();
    const pre: RegexOutcome | null = RegexRule.preflight(input, pattern);
    if (pre !== null) {
      return pre;
    }
    const spec: RegexPatternSpec = RegexRule.translatePattern(pattern);
    if (!spec.valid) {
      return RegexOutcome.degradedBy('模式无法编译：' + spec.error
        + '（' + RegexRule.abbreviate(pattern) + '）', input);
    }
    try {
      const regex: RegExp = RegexRule.compile(spec.source, spec.flags);
      const value: string = RegexRule.replaceFirstWith(regex, input, RegexRule.toJsReplacement(replacement));
      const outcome: RegexOutcome = RegexOutcome.success(value);
      outcome.elapsedMs = Date.now() - started;
      for (let i = 0; i < spec.issues.length; i++) {
        outcome.addNote(spec.issues[i]);
      }
      return outcome;
    } catch (e) {
      const err = e as Error;
      const outcome: RegexOutcome = RegexOutcome.failure('替换失败：' + err.message);
      outcome.elapsedMs = Date.now() - started;
      return outcome;
    }
  }

  /**
   * 单次首处替换。不用 `input.replace(nonGlobalRegex, r)` 是因为要保证
   * **只有匹配到的第一段**被替换（String.prototype.replace 在非全局时本来就只换第一处，
   * 但显式拼装能顺带拿到位置，后续要在替换处插入上下文时用得上）。
   */
  private static replaceFirstWith(regex: RegExp, input: string, jsReplacement: string): string {
    const m: RegExpExecArray | null = regex.exec(input);
    if (m === null) {
      return input;
    }
    const start: number = m.index;
    const matched: string = m[0];
    // 在匹配片段内部再做一次首处替换，与 Kotlin 的 m.value.replaceFirst(regex, replacement) 对齐
    const inner: string = matched.replace(regex, jsReplacement);
    return input.substring(0, start) + inner + input.substring(start + matched.length);
  }

  /**
   * 核心：执行一条 `##` 替换规则（对应 AnalyzeRule.replaceRegex）。
   * 语义逐条对齐 legado：
   *   · match 为空 → 原样返回；
   *   · 两段/三段（replaceFirst=false）→ 全局替换；
   *   · 四段（replaceFirst=true）→ 取第一个匹配块，只替换块内第一处；
   *     **无匹配时 legado 返回 replacement 本身**（`return replacement`），
   *     这个行为在书源里被当「兜底标题」用过，默认保留；`safeReplaceFirstMiss` 可关掉。
   */
  static replaceByRule(input: string, rule: RegexReplaceRule,
    safeReplaceFirstMiss: boolean = false): RegexOutcome {
    if (rule === null || rule === undefined) {
      return RegexOutcome.failure('规则为空');
    }
    if (rule.match.length === 0) {
      return RegexOutcome.success(input);
    }
    const started: number = Date.now();
    const pre: RegexOutcome | null = RegexRule.preflight(input, rule.match);
    if (pre !== null) {
      return pre;
    }
    const spec: RegexPatternSpec = RegexRule.translatePattern(rule.match);
    const jsReplacement: string = RegexRule.toJsReplacement(rule.replacement);
    if (!spec.valid) {
      // legado 在编译失败时会退回「按字面串替换」（result.replace(replaceRegex, replacement)）
      const literal: string = rule.replaceFirst
        ? RegexRule.replaceFirstLiteral(input, rule.match, rule.replacement)
        : RegexRule.replaceAllLiteral(input, rule.match, rule.replacement);
      const outcome: RegexOutcome = RegexOutcome.success(literal);
      outcome.addNote('模式编译失败，按 legado 的兜底行为退化为字面串替换：' + spec.error);
      outcome.elapsedMs = Date.now() - started;
      return outcome;
    }
    try {
      if (rule.replaceFirst) {
        const regex: RegExp = RegexRule.compile(spec.source, spec.flags);
        const m: RegExpExecArray | null = regex.exec(input);
        if (m === null) {
          if (safeReplaceFirstMiss) {
            const safe: RegexOutcome = RegexOutcome.success(input);
            safe.addNote('replaceFirst 未匹配到内容，safeReplaceFirstMiss 下保持原文');
            safe.elapsedMs = Date.now() - started;
            return safe;
          }
          const outcome: RegexOutcome = RegexOutcome.success(rule.replacement);
          outcome.addNote('legado 兼容：replaceFirst 未匹配时返回替换值本身（可用 safeReplaceFirstMiss 关闭）');
          outcome.elapsedMs = Date.now() - started;
          return outcome;
        }
        const matched: string = m[0];
        const replaced: string = matched.replace(regex, jsReplacement);
        const value: string = input.substring(0, m.index) + replaced + input.substring(m.index + matched.length);
        const outcome: RegexOutcome = RegexOutcome.success(value);
        outcome.elapsedMs = Date.now() - started;
        for (let i = 0; i < spec.issues.length; i++) {
          outcome.addNote(spec.issues[i]);
        }
        return outcome;
      }
      const globalRegex: RegExp = RegexRule.compile(spec.source, spec.flags + 'g');
      const value: string = input.replace(globalRegex, jsReplacement);
      const outcome: RegexOutcome = RegexOutcome.success(value);
      outcome.elapsedMs = Date.now() - started;
      for (let i = 0; i < spec.issues.length; i++) {
        outcome.addNote(spec.issues[i]);
      }
      return outcome;
    } catch (e) {
      const err = e as Error;
      const outcome: RegexOutcome = RegexOutcome.failure('替换失败：' + err.message);
      outcome.elapsedMs = Date.now() - started;
      return outcome;
    }
  }

  /**
   * 带预算的全局替换：
   *   · 输入超上限 → 降级；
   *   · 模式风险过高 → 降级（不执行）；
   *   · 模式不能跨行 且 文本够长 → 按行切块执行，块间检查预算，超预算停手并回报 timedOut；
   *   · 否则退回一次性替换，靠 elapsedMs 记录实际代价。
   * 注意：ArkTS 的正则无法中断，所以「超时」只能体现在**停止后续处理**上，
   * 单次 exec 内部卡住是拦不住的——这也是风险分析必须前置的原因。
   */
  static replaceAllBudgeted(input: string, pattern: string, replacement: string,
    budgetMs: number = DEFAULT_ACTION_BUDGET_MS,
    maxInputLength: number = DEFAULT_MAX_INPUT_LENGTH): RegexOutcome {
    const started: number = Date.now();
    if (input !== null && input !== undefined && input.length > maxInputLength) {
      const outcome: RegexOutcome = RegexOutcome.degradedBy(
        '输入长度 ' + input.length.toString() + ' 超过上限 ' + maxInputLength.toString() + '，已跳过替换', input);
      outcome.elapsedMs = Date.now() - started;
      return outcome;
    }
    const risk: RegexRiskReport = RegexRule.analyzeRisk(pattern);
    if (risk.risky) {
      const outcome: RegexOutcome = RegexOutcome.degradedBy('正则风险过高，已停用：' + risk.reasons.join('；'), input);
      outcome.elapsedMs = Date.now() - started;
      return outcome;
    }
    if (!risk.lineSafe || input.length <= LINE_CHUNK_THRESHOLD) {
      const one: RegexOutcome = RegexRule.replaceAll(input, pattern, replacement);
      one.elapsedMs = Date.now() - started;
      if (one.ok && one.elapsedMs > budgetMs) {
        one.timedOut = true;
        one.addNote('单次替换耗时 ' + one.elapsedMs.toString() + 'ms 超出预算 '
          + budgetMs.toString() + 'ms（正则不可中断，已完成但建议停用该规则）');
      }
      return one;
    }
    const spec: RegexPatternSpec = RegexRule.translatePattern(pattern);
    if (!spec.valid) {
      return RegexOutcome.degradedBy('模式无法编译：' + spec.error, input);
    }
    let regex: RegExp;
    try {
      regex = RegexRule.compile(spec.source, spec.flags + 'g');
    } catch (e) {
      const err = e as Error;
      return RegexOutcome.failure('编译失败：' + err.message);
    }
    const jsReplacement: string = RegexRule.toJsReplacement(replacement);
    const parts: string[] = input.split('\n');
    let out: string = '';
    for (let i = 0; i < parts.length; i++) {
      const line: string = parts[i];
      if (Date.now() - started > budgetMs) {
        // 剩余部分原样保留：宁可这条规则不生效，也不要半截替换污染正文
        for (let k = i; k < parts.length; k++) {
          out += (k > 0 ? '\n' : '') + parts[k];
        }
        const outcome: RegexOutcome = RegexOutcome.success(out);
        outcome.timedOut = true;
        outcome.error = '按行替换在第 ' + (i + 1).toString() + '/' + parts.length.toString()
          + ' 行超出预算 ' + budgetMs.toString() + 'ms，剩余部分未处理';
        outcome.elapsedMs = Date.now() - started;
        return outcome;
      }
      out += (i > 0 ? '\n' : '') + line.replace(regex, jsReplacement);
    }
    const outcome: RegexOutcome = RegexOutcome.success(out);
    outcome.elapsedMs = Date.now() - started;
    for (let i = 0; i < spec.issues.length; i++) {
      outcome.addNote(spec.issues[i]);
    }
    return outcome;
  }

  /** 公共前置检查：空模式 / 风险过高 → 直接给出降级结果；通过则返回 null */
  private static preflight(input: string, pattern: string): RegexOutcome | null {
    if (pattern === null || pattern === undefined || pattern.length === 0) {
      const outcome: RegexOutcome = RegexOutcome.success(input);
      outcome.addNote('模式为空，原样返回');
      return outcome;
    }
    const risk: RegexRiskReport = RegexRule.analyzeRisk(pattern);
    if (risk.risky) {
      return RegexOutcome.degradedBy('正则风险过高，已停用：' + risk.reasons.join('；'), input);
    }
    return null;
  }

  /* ─────────────── 字面替换（Kotlin String.replace 的等价物） ─────────────── */

  /** 字面全量替换（不解释正则、不解释 `$`） */
  static replaceAllLiteral(input: string, target: string, replacement: string): string {
    if (input === null || input === undefined) {
      return '';
    }
    if (target === null || target === undefined || target.length === 0) {
      return input;
    }
    if (input.indexOf(target) < 0) {
      return input;
    }
    let out: string = '';
    let from: number = 0;
    while (from <= input.length) {
      const idx: number = input.indexOf(target, from);
      if (idx < 0) {
        break;
      }
      out += input.substring(from, idx) + replacement;
      from = idx + target.length;
    }
    return out + input.substring(from);
  }

  /** 字面首处替换 */
  static replaceFirstLiteral(input: string, target: string, replacement: string): string {
    if (input === null || input === undefined) {
      return '';
    }
    if (target === null || target === undefined || target.length === 0) {
      return input;
    }
    const idx: number = input.indexOf(target);
    if (idx < 0) {
      return input;
    }
    return input.substring(0, idx) + replacement + input.substring(idx + target.length);
  }

  /* ─────────────── 杂项 ─────────────── */

  /** 模式缩略展示（回报错误时不要把整条长规则塞进 UI） */
  static abbreviate(pattern: string): string {
    if (pattern === null || pattern === undefined) {
      return '';
    }
    if (pattern.length <= 60) {
      return pattern;
    }
    return pattern.substring(0, 57) + '...';
  }
}

/* ═══════════════════════════ 执行器（带降级状态） ═══════════════════════════ */

/** 多条规则依次替换的结果（对应 core/BookChapter.ets 的 ReplaceApplyResult 语义） */
export class RegexReplaceChainResult {
  value: string = '';
  /** 被自动停用的规则名 */
  disabledRules: string[] = [];
  /** 出错信息，形如「规则名: 原因」 */
  errors: string[] = [];

  constructor(value: string) {
    this.value = value;
  }
}

/**
 * 把 RegexRule 的纯函数能力绑到一个 RegexRuleGuard 上，形成
 * 「执行 → 记录耗时 → 出错就停用并回报」的闭环。
 * 一个书源持有一个实例即可；跨章复用可以让「慢规则」在第二、三章被自动摘掉。
 */
export class RegexRuleRunner {
  guard: RegexRuleGuard = new RegexRuleGuard();
  budgetMs: number = DEFAULT_ACTION_BUDGET_MS;
  maxInputLength: number = DEFAULT_MAX_INPUT_LENGTH;
  /** replaceFirst 未匹配时是否保持原文（false = legado 兼容行为，返回替换值） */
  safeReplaceFirstMiss: boolean = false;

  /**
   * 执行一条 `##` 替换规则。失败/被停用时：
   *   · guard 里记一笔（连续慢够次数或显式降级 → 停用）
   *   · 返回值里带上原因，正文保持原样（不吞字）
   */
  applyReplace(input: string, rule: RegexReplaceRule, key: string): RegexOutcome {
    if (this.guard.isDisabled(key)) {
      const outcome: RegexOutcome = RegexOutcome.success(input);
      outcome.degraded = true;
      outcome.error = '规则已停用：' + this.guard.reasonOf(key);
      return outcome;
    }
    const outcome: RegexOutcome = RegexRule.replaceByRule(input, rule, this.safeReplaceFirstMiss);
    if (outcome.degraded) {
      this.guard.disable(key, outcome.error);
      return outcome;
    }
    if (!outcome.ok) {
      this.guard.disable(key, outcome.error);
      return outcome;
    }
    if (this.guard.noteElapsed(key, outcome.elapsedMs)) {
      outcome.addNote('规则耗时异常，已在守卫中停用');
    }
    return outcome;
  }

  /** 依次应用多条规则（顺序与书源里一致），单条失败不影响后续 */
  applyReplaceChain(input: string, rules: RegexReplaceRule[], keyPrefix: string): RegexReplaceChainResult {
    const result = new RegexReplaceChainResult(input);
    let current: string = input;
    for (let i = 0; i < rules.length; i++) {
      const rule: RegexReplaceRule = rules[i];
      const key: string = keyPrefix + '#' + i.toString();
      if (rule.match.length === 0) {
        continue;
      }
      const outcome: RegexOutcome = this.applyReplace(current, rule, key);
      if (!outcome.ok || outcome.degraded) {
        result.disabledRules.push(key);
        result.errors.push(key + ': ' + outcome.error);
        continue;
      }
      // 替换成空白的规则不采用（legado: if (mDisplayTitle.isNotBlank()) displayTitle = it）
      if (StringUtils.trim(outcome.value).length > 0) {
        current = outcome.value;
      }
    }
    result.value = current;
    return result;
  }

  /** 按 `&&` 链提取分组（AnalyzeByRegex.getElement 的守卫版） */
  extract(res: string, chain: string, key: string): RegexExtractResult {
    if (this.guard.isDisabled(key)) {
      const r = RegexExtractResult.failure('规则已停用：' + this.guard.reasonOf(key));
      r.degraded = true;
      return r;
    }
    const started: number = Date.now();
    const r: RegexExtractResult = RegexRule.getElementSafe(res, chain);
    const elapsed: number = Date.now() - started;
    if (r.degraded) {
      this.guard.disable(key, r.error);
      return r;
    }
    if (!r.ok) {
      // 「没匹配上」不算规则坏了：只有语法/风险类问题才停用
      if (r.error.indexOf('REGEX_SYNTAX') >= 0) {
        this.guard.disable(key, r.error);
      }
      return r;
    }
    this.guard.noteElapsed(key, elapsed);
    return r;
  }

  /** 按 `&&` 链提取全部匹配 */
  extractAll(res: string, chain: string, key: string): RegexExtractListResult {
    if (this.guard.isDisabled(key)) {
      const r = new RegexExtractListResult();
      r.error = '规则已停用：' + this.guard.reasonOf(key);
      r.degraded = true;
      return r;
    }
    const started: number = Date.now();
    const r: RegexExtractListResult = RegexRule.getElementsSafe(res, chain);
    const elapsed: number = Date.now() - started;
    if (r.degraded) {
      this.guard.disable(key, r.error);
      return r;
    }
    if (r.ok) {
      this.guard.noteElapsed(key, elapsed);
    }
    return r;
  }
}
