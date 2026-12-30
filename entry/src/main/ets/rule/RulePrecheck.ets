/**
 * 书源规则预检（编辑页「规则预检」用）。
 *
 * 为什么需要：书源规则写错时**不会报错**，只会静默失效 ——
 *   · `##` 里的正则编译失败 → 引擎按 legado 兜底退化成「字面串替换」，规则等于不生效；
 *   · 正则被风险分析判高 → 守卫停用，正文保持原样（用户看到的是"正文有乱码"）；
 *   · 选择器编译失败 → 该字段取不到值，后面整条链路断掉；
 *   · JS 段语法错 → 求值降级为空串。
 * 这些都要等到**正文出现乱码**才暴露，而从书源 JSON 里完全看不出问题。
 * 预检把这些提前到**编辑期**：把规则喂给本工程真实引擎（与运行时同一套分段与编译），
 * 直接告诉用户「这条规则会怎么失效」。
 *
 * 口径铁律（踩过的坑，见 test/local_source_triad_audit.js 的同源实现）：
 *   1. 分段必须用引擎自己的 `AnalyzeRule.splitSourceRule`（它会先抽走 @put / <js> / @js），
 *      自己按 `@` 切会产生大量假失败；
 *   2. 编译判定必须用引擎自己的 `RegexRule.translatePattern`（Java 语法会先翻译），
 *      只翻内联标志会把 `\x{0028}` / `\Q..\E` / `\R` / `\h` / `\v` / `\p{Alpha}` 判成失败；
 *   3. 选择器按 `sr.mode` 选编译器 —— 引擎的 initRule 已经把 `@XPath:` / `@Json:` 前缀剥掉了，
 *      再按前缀猜会把 `div[2]/div/h3/a/@title` 当 CSS 编译而误报；
 *   4. JS 段检查前必须剥掉 `{{...}}` / `@get:` / `$N` 参数（引擎会先替换再求值），
 *      否则 4771 个真实 JS 段里会多出 141 条假失败。
 *
 * 预检**不阻塞保存**：只提示。规则作者可能故意写「会失效」的规则（调试期占位等）。
 */
import { AnalyzeRule, SourceRule, RuleMode } from './engine/AnalyzeRule';
import { RegexRule } from './RegexRule';
import { CssSelector } from './html/CssSelector';
import { XPath } from './xpath/XPath';
import { JsonPath } from './jsonpath/JsonPath';
import { JsParser } from './js/interp/JsParser';

/** 预检结论级别 */
export enum PrecheckLevel {
  /** 规则必然取不到值：选择器编译失败 / 规则无法分段 */
  Error = 0,
  /** 会静默降级：正则编译失败退化为字面替换、风险过高被守卫停用、JS 语法错降级空串、必填字段缺失 */
  Warn = 1,
  /** 语义差异或可优化项：Java→JS 翻译有副作用、`##` 后为空等 */
  Info = 2
}

/**
 * 字段值类别 —— 决定这条规则按什么口径审。
 *
 * 为什么需要：审计里被 `NON_SELECTOR` 整体跳过的那些字段，值本身**不是选择器**
 *（纯正则链 / 裸 JS / 配置串 / 关键词文本）。当选择器审会 100% 假阳性 ——
 * 实测 4367 源里这类假阳性有 49 条（`.*\.(mp3|m4a).*` 被报「CSS 选择器缺少类名」）。
 * 但整体跳过又会漏掉真问题（`sourceRegex` 里的正则照样会静默失效），所以按类别分流。
 */
export enum RuleFieldKind {
  /** 默认：按引擎分段，head 走选择器编译、`##` 段走正则编译 */
  Selector = 0,
  /** 整条就是正则链（`&&` 分段），不当选择器 */
  RawRegex = 1,
  /** 整条就是裸 JS（未被 `<js>` / `@js:` 包住） */
  RawJs = 2,
  /** 不是规则：关键词文本 / 样式串 / 开关值，不审 */
  Literal = 3
}

/**
 * 字段键 → 类别。
 *
 * 只列**实测确认**的：字段名跨段不复用（`init` 只在详情、`preUpdateJs` 只在目录、
 * `sourceRegex`/`replaceRegex`/`imageStyle`/`webJs` 只在正文、`checkKeyWord` 只在搜索、
 * `canReName` 只在详情），所以按字段名分流是安全的。
 * 未列出的字段（`init` / `isVolume` / `isVip` / `isPay` / `updateTime` / `nextTocUrl` 等）
 * 一律走默认 Selector —— 它们是**混合**形态（`init` 348 条是 `$.data` / `@put:{...}`，
 * 130 条是 `<js>` 前缀），交给引擎分段最准。
 */
const FIELD_KINDS: Map<string, RuleFieldKind> = new Map<string, RuleFieldKind>([
  // 正文：正则取源 / 正则替换（911/978 与 14/21 是纯正则，其余是 <js> / @css: 形态 → 混合，回退默认）
  ['sourceRegex', RuleFieldKind.RawRegex],
  ['replaceRegex', RuleFieldKind.RawRegex],
  // 裸 JS（未被 <js> 包住，引擎按 Default 处理必然求值为空）
  ['preUpdateJs', RuleFieldKind.RawJs],
  ['formatJs', RuleFieldKind.RawJs],
  ['imageDecode', RuleFieldKind.RawJs],
  ['payAction', RuleFieldKind.RawJs],
  ['callBackJs', RuleFieldKind.RawJs],
  ['webJs', RuleFieldKind.RawJs],
  // 不是规则：关键词文本 / CSS 样式串 / 开关值
  ['checkKeyWord', RuleFieldKind.Literal],
  ['imageStyle', RuleFieldKind.Literal],
  ['canReName', RuleFieldKind.Literal]
]);

/** 字段类别查询（未登记的字段 = 默认 Selector） */
export function fieldKindOf(field: string): RuleFieldKind {
  const k: RuleFieldKind | undefined = FIELD_KINDS.get(field);
  return k === undefined ? RuleFieldKind.Selector : k;
}

/**
 * 值里是否带引擎自己的分段标记（`<js>` / `@js:` / `<webJs>` / `@webJs:` / 规则前缀）。
 *
 * 带标记的值必须交给引擎 `splitSourceRule` 分段 —— `replaceRegex` 字段实测 978 条里有 65 条
 * 是 `<js>…</js>` 形态、`sourceRegex` 里有 `@css:…`，整条按正则链 / 裸 JS 审会 100% 假阳性
 *（实测 45 条「正则编译失败」全部属于这一类）。RawRegex / RawJs 只在**没有**这些标记时生效。
 */
function hasEngineSegments(text: string): boolean {
  if (new RegExp('<\\s*(js|webJs)\\b|@(js|webJs)\\s*:', 'i').test(text)) {
    return true;
  }
  return new RegExp('^\\s*@(css|xpath|json|JSon)\\s*:', 'i').test(text);
}

/** 一条预检结论 */
export class PrecheckIssue {
  level: PrecheckLevel = PrecheckLevel.Info;
  /** 所属段：搜索 / 详情 / 目录 / 正文 */
  section: string = '';
  /** 规则键（ruleSearch.bookList 的 bookList） */
  field: string = '';
  /** 字段中文标签 */
  fieldLabel: string = '';
  /** 一句话结论（给用户看） */
  message: string = '';
  /** 引擎原始报错 / 风险原因（给会看规则的人看） */
  detail: string = '';
  /** 出问题的规则片段（截断） */
  segment: string = '';

  constructor(level: PrecheckLevel, section: string, field: string, fieldLabel: string,
    message: string, detail: string, segment: string) {
    this.level = level;
    this.section = section;
    this.field = field;
    this.fieldLabel = fieldLabel;
    this.message = message;
    this.detail = detail;
    this.segment = segment;
  }
}

/** 一段规则（搜索 / 详情 / 目录 / 正文）的预检入参 */
export class RuleSectionInput {
  /** 段名（展示用） */
  title: string = '';
  /** 规则键 → 规则串 */
  map: Map<string, string> = new Map<string, string>();
  /** 必填字段键（缺了整条链路取不到内容） */
  required: string[] = [];
  /** 规则键 → 中文标签 */
  labels: Map<string, string> = new Map<string, string>();

  constructor(title: string) {
    this.title = title;
  }
}

/** 预检汇总 */
export class RulePrecheckReport {
  issues: PrecheckIssue[] = [];
  errorCount: number = 0;
  warnCount: number = 0;
  infoCount: number = 0;

  /** 是否有「必然取不到值」的问题 */
  hasError(): boolean {
    return this.errorCount > 0;
  }

  /** 是否有需要提醒的问题（error 或 warn） */
  hasProblem(): boolean {
    return this.errorCount > 0 || this.warnCount > 0;
  }
}

/* ═══════════════════════ 通用小工具 ═══════════════════════ */

/** 截断展示（换行压成空格，避免撑爆列表） */
function clip(s: string, n: number): string {
  const t: string = (s === null || s === undefined ? '' : s).replace(/[\r\n]+/g, ' ').trim();
  return t.length > n ? t.substring(0, n) + '…' : t;
}

/** 字段访问链尾词（legado 的 `@text` / `@href` 之类，不是选择器） */
const TAIL_FIELDS: string[] = [
  'text', 'owntext', 'html', 'all', 'content', 'textnodes', 'owntextnodes',
  'href', 'src', 'value', 'title', 'alt', 'data', 'ownhtml'
];

function isTailField(bare: string): boolean {
  const low: string = bare.toLowerCase();
  for (let i = 0; i < TAIL_FIELDS.length; i++) {
    if (TAIL_FIELDS[i] === low) {
      return true;
    }
  }
  return false;
}

/**
 * 剥掉引擎会先替换掉的参数：`{{...}}` / `@get:{...}` / `@get:key` / `$N`。
 *
 * 引擎求值前会跑 makeUpRule 把这些换成实际值，检查前必须同样剥掉，
 * 否则 `java.put('cid', Math.floor({{$.Id}}/1000)+1)` 这类完全合法的脚本会被判语法错。
 * 实测：4771 个真实 JS 段，不剥会多出 141 条假失败。
 */
export function maskRuleParams(code: string): string {
  // ① {{ ... }}（允许嵌套一层）
  let res: string = '';
  let i: number = 0;
  while (i < code.length) {
    if (code.charAt(i) === '{' && code.charAt(i + 1) === '{') {
      let depth: number = 0;
      let j: number = i;
      while (j < code.length - 1) {
        if (code.charAt(j) === '{' && code.charAt(j + 1) === '{') {
          depth += 1;
          j += 2;
          continue;
        }
        if (code.charAt(j) === '}' && code.charAt(j + 1) === '}') {
          depth -= 1;
          j += 2;
          if (depth === 0) {
            break;
          }
          continue;
        }
        j += 1;
      }
      res += '0';
      i = j;
      continue;
    }
    res += code.charAt(i);
    i += 1;
  }
  // ② @get:{...} / @get:key
  let out: string = res.replace(new RegExp('@get:\\{[^{}]*\\}', 'g'), '0');
  out = out.replace(new RegExp('@get:[A-Za-z_$][\\w$]*', 'g'), '0');
  // ③ $N 分组引用（正则模式 head 里是「上一段结果的第 N 组」，不是模式的一部分）
  out = out.replace(new RegExp('\\$\\d+', 'g'), '0');
  return out;
}

/* ═══════════════════════ 组合符切分 ═══════════════════════ */

/**
 * 按顶层 `&&` / `||` / `%%` 拆开（括号 / 方括号 / 引号内不切）。
 * 与审计脚本 `splitTop` 同源。
 */
function splitTop(seg: string): string[] {
  const out: string[] = [];
  let buf: string = '';
  let depth: number = 0;
  let quote: string = '';
  for (let i = 0; i < seg.length; i++) {
    const c: string = seg.charAt(i);
    if (quote !== '') {
      buf += c;
      if (c === quote && seg.charAt(i - 1) !== '\\') {
        quote = '';
      }
      continue;
    }
    if (c === '"' || c === "'") {
      quote = c;
      buf += c;
      continue;
    }
    if (c === '[' || c === '(' || c === '{') {
      depth += 1;
    } else if (c === ']' || c === ')' || c === '}') {
      depth -= 1;
    }
    if (depth === 0 && (seg.substring(i, i + 2) === '&&' || seg.substring(i, i + 2) === '||'
      || seg.substring(i, i + 2) === '%%')) {
      out.push(buf);
      buf = '';
      i += 1;
      continue;
    }
    buf += c;
  }
  out.push(buf);
  const kept: string[] = [];
  for (let i = 0; i < out.length; i++) {
    if (out[i].trim().length > 0) {
      kept.push(out[i]);
    }
  }
  return kept;
}

/** 第一个「顶层 @」的下标（字段访问链起点）；没有返回 -1 */
function firstAt(sel: string): number {
  let depth: number = 0;
  let quote: string = '';
  for (let i = 0; i < sel.length; i++) {
    const c: string = sel.charAt(i);
    if (quote !== '') {
      if (c === quote) {
        quote = '';
      }
      continue;
    }
    if (c === '"' || c === "'") {
      quote = c;
      continue;
    }
    if (c === '[' || c === '(') {
      depth += 1;
    } else if (c === ']' || c === ')') {
      depth -= 1;
    } else if (c === '@' && depth === 0) {
      return i;
    }
  }
  return -1;
}

/**
 * 是否「形态上只能是 JSONPath」：含 CSS 不合法的递归/通配记号（`..` / `[*]` / `.*`），
 * 且不含任何 CSS 专有记号（伪类冒号、id 井号、组合符、后代空格、选择器分组逗号）。
 *
 * 引擎侧口径：`SourceRule.initRule` 对无 `$.` 前缀的规则，只有**内容是 JSON** 时才走 Json 模式，
 * 所以不能一律按 CSS 判失败 —— 那会把 JSON 源上实测正常的规则报成假失败。
 * 形态判定要排除 CSS 专有记号，否则 `div:nth-child(` 这类真错误会被 JsonPath 的宽松吞掉。
 */
function looksLikeJsonPath(sel: string): boolean {
  if (!new RegExp('\\.\\.|\\[\\*\\]|\\.\\*').test(sel)) {
    return false;
  }
  if (new RegExp('[:#>~+,\\s]').test(sel)) {
    return false;
  }
  const tokens: string[] = sel.split('.');
  let valid: number = 0;
  for (let i = 0; i < tokens.length; i++) {
    const t: string = tokens[i];
    if (t === '') {
      continue;
    }
    if (new RegExp('^[A-Za-z_$][\\w$]*$').test(t)) {
      valid += 1;
      continue;
    }
    if (t === '*') {
      valid += 1;
      continue;
    }
    if (new RegExp('^\\[[\\w$*\\d\'"-]+\\]$').test(t)) {
      valid += 1;
      continue;
    }
    return false;
  }
  return valid > 0;
}

/* ═══════════════════════ 选择器编译 ═══════════════════════ */

/** 编译结果：null = 通过（或不是选择器，跳过）；否则是失败原因 */
class SelectorVerdict {
  /** 用的哪个编译器（css / xpath / json） */
  engine: string = '';
  /** 失败原因；空串表示通过 */
  error: string = '';

  constructor(engine: string, error: string) {
    this.engine = engine;
    this.error = error;
  }
}

/**
 * 编译一个选择器段。`mode` 是引擎 splitSourceRule 判定的 RuleMode
 * （0=Default/CSS 1=XPath 2=Json 3=Js 4=Regex 5=WebJs 6=Get）——
 * **以它为准**，因为引擎的 initRule 已经把 `@XPath:` / `@Json:` 前缀剥掉了。
 *
 * 返回 null 表示「这段不是选择器，不用审」（字段访问链 / 模板串 / 裸 JS / 宿主调用等）。
 */
function compileSelector(raw: string, mode: RuleMode): SelectorVerdict | null {
  let seg: string = raw.trim();
  if (seg.length === 0 || seg === '\u0001') {
    return null;
  }
  // 与 rule_corpus_audit.js 一致的成熟口径：这些都不是选择器
  if (new RegExp('^,\\s*\\{').test(seg) || new RegExp('^https?::?//', 'i').test(seg)
    || new RegExp('^\\{').test(seg)) {
    return null;
  }
  if (new RegExp('^(put|get)\\s*:').test(seg) || new RegExp('@get\\s*:').test(seg)
    || new RegExp('^\\{\\{').test(seg)) {
    return null;
  }
  if (new RegExp('^java\\.').test(seg)) {
    return null;
  }
  // 裸 JS 片段（未被 <js>/@js: 包住，引擎按 Default 处理但求值必然为空）：
  // `var time = Math.round(...)` / `<<js>` 这类不是选择器，不该当 CSS 编译
  if (new RegExp('^(var|const|let|function|if|for|while|return)\\s').test(seg)) {
    return null;
  }
  if (new RegExp('^<+\\s*(js|webJs)\\b', 'i').test(seg)) {
    return null;
  }
  if (seg === '+' || seg === '-') {
    return null;
  }
  // 上游列表前导 `-` / `+` 控制符（引擎已剥，这里兜底）
  if (seg.length > 1 && (seg.charAt(0) === '-' || seg.charAt(0) === '+')) {
    const rest: string = seg.substring(1).trimStart();
    if (rest.length > 0) {
      seg = rest;
    }
  }
  const low: string = seg.toLowerCase();
  let engine: string = 'css';
  let body: string = seg;
  // 引擎已判定的 mode 优先：前缀已被剥掉，只能靠 mode 知道该用哪个编译器
  if (mode === RuleMode.XPath) {
    engine = 'xpath';
  } else if (mode === RuleMode.Json) {
    engine = 'json';
  } else if (mode === RuleMode.Get) {
    return null;
  } else if (low.startsWith('@css:') || low.startsWith('css:')) {
    body = seg.replace(new RegExp('^@?css:', 'i'), '');
  } else if (low.startsWith('@xpath:') || low.startsWith('xpath:')) {
    engine = 'xpath';
    body = seg.replace(new RegExp('^@?xpath:', 'i'), '');
  } else if (low.startsWith('@json:') || low.startsWith('json:')) {
    engine = 'json';
    body = seg.replace(new RegExp('^@?json:', 'i'), '');
  } else if (low.startsWith('/') || low.startsWith('(/') || low.startsWith('./')) {
    engine = 'xpath';
  } else if (low.startsWith('$.') || low.startsWith('$[') || low.startsWith('$..')
    || low.startsWith('.[')) {
    engine = 'json';
  } else if (new RegExp('^\\$[A-Za-z_$][\\w$]*$').test(seg)) {
    // `$durl` 这类「$ + 标识符」是 JSON 顶层键访问
    engine = 'json';
  } else if (low.startsWith(':')) {
    return null;
  }
  if (engine === 'css') {
    const bare: string = body.replace(new RegExp('^@'), '')
      .replace(new RegExp('##[\\s\\S]*$'), '').trim();
    if (isTailField(bare)) {
      return null;
    }
    if (body === '+' || body === '-') {
      return null;
    }
    if (new RegExp('\\{\\{|\\{[\\$.]').test(body)) {
      return null;
    }
    // 引擎 ElementStep.collect 原生处理 class./tag./id./text. 简写（含 Tailwind 冒号类名），
    // 不经 CssSelector.compile。点后允许空格：Tailwind 编译产物常写成
    // "class. Gap_size-4s__F67Nf Gap_direction-x__RsHk8"，引擎实测能正常取值。
    if (new RegExp('^(class|tag|id|text)\\.\\s*\\S').test(bare)) {
      return null;
    }
  }
  let sel: string = body;
  const hash: number = sel.indexOf('##');
  if (hash > 0) {
    sel = sel.substring(0, hash);
  }
  // `@` 只有在 CSS/JSON 口径下才是「字段访问链」；XPath 里 `@title` / `@href` 是属性轴，
  // 截断会把 `div[2]/div/h3/a/@title` 砍成 `div[2]/div/h3/a/` 而误报编译失败
  if (engine !== 'xpath') {
    const at: number = firstAt(sel);
    if (at === 0) {
      return null;
    }
    if (at > 0) {
      sel = sel.substring(0, at);
    }
  }
  sel = sel.trim();
  if (sel.length === 0 || sel.indexOf('\u0001') >= 0) {
    return null;
  }
  if (engine !== 'xpath') {
    sel = sel.replace(new RegExp('(!|\\.)(-?\\d+(:-?\\d+)*(:-?\\d+)?|\\[-?\\d*(:-?\\d+)*(:-?\\d+)?(,.*)?\\])$'), '');
  }
  if (sel.length === 0) {
    return null;
  }
  try {
    if (engine === 'css') {
      CssSelector.compile(sel);
    } else if (engine === 'xpath') {
      XPath.compile(sel);
    } else {
      JsonPath.compile(sel);
    }
    return new SelectorVerdict(engine, '');
  } catch (e) {
    const err: Error = e as Error;
    // 无 `$.` 前缀的 JSONPath 在 JSON 内容上引擎实测正常，CSS 口径必然失败 —— 按形态改判 JSON 再审一次
    if (engine === 'css' && looksLikeJsonPath(sel)) {
      try {
        JsonPath.compile(sel);
        return new SelectorVerdict('json', '');
      } catch (e2) {
        const err2: Error = e2 as Error;
        return new SelectorVerdict('json', err2.message);
      }
    }
    return new SelectorVerdict(engine, err.message);
  }
}

/* ═══════════════════════ 单条规则预检 ═══════════════════════ */

/** 分段器（纯解析用，不需要 JS 桥；splitSourceRule 不碰 jsBridge） */
let sharedSplitter: AnalyzeRule | null = null;

function splitter(): AnalyzeRule {
  if (sharedSplitter === null) {
    sharedSplitter = new AnalyzeRule(null);
  }
  return sharedSplitter;
}

/** 审一段正则（`##` 替换段 / 正则模式 head），把结论塞进 out */
function checkRegex(pattern: string, out: PrecheckIssue[], section: string, field: string,
  fieldLabel: string, segment: string, isReplaceSection: boolean): void {
  if (pattern.length === 0) {
    if (isReplaceSection) {
      // `id.c@html##` —— 引擎按「匹配串为空」直接原样返回，这条替换规则等于没写
      out.push(new PrecheckIssue(PrecheckLevel.Info, section, field, fieldLabel,
        '`##` 后面是空的，这条替换不会生效',
        '引擎对空匹配串直接原样返回输入（RegexRule.replaceByRule）', segment));
    }
    return;
  }
  const spec = RegexRule.translatePattern(pattern);
  if (!spec.valid) {
    out.push(new PrecheckIssue(PrecheckLevel.Warn, section, field, fieldLabel,
      isReplaceSection ? '正则编译失败，会退化成「按字面串替换」，规则等于不生效'
        : '正则编译失败，取不到内容',
      spec.error, segment));
    // 编译都失败了就不必再判风险（反正不执行）
    return;
  }
  const risk = RegexRule.analyzeRisk(pattern);
  if (risk.risky) {
    out.push(new PrecheckIssue(PrecheckLevel.Warn, section, field, fieldLabel,
      '正则被判回溯风险过高，运行时会「整条停用」并保持原文（表现为正文有乱码）',
      risk.reasons.join('；'), segment));
  }
  for (let i = 0; i < spec.issues.length; i++) {
    out.push(new PrecheckIssue(PrecheckLevel.Info, section, field, fieldLabel,
      '正则被翻译成 JS 语法时语义有变化', spec.issues[i], segment));
  }
}

/**
 * 审一段 JS 的语法。
 *
 * 定级 warn 而非 error：真实语料 4771 个 JS 段里有 151 条解析失败，其中 11 条是
 * **本工程解释器能力缺口**（let/const/模板串/箭头函数参数解构等），设备上无法用
 * 标准 JS 引擎交叉验证，标成「必然错误」会误伤合法书源。
 */
function checkJsSyntax(code: string, out: PrecheckIssue[], section: string, field: string,
  fieldLabel: string, segment: string, isWebJs: boolean): void {
  const masked: string = maskRuleParams(code);
  if (masked.trim().length === 0) {
    return;
  }
  try {
    JsParser.parse(masked);
  } catch (e) {
    const err: Error = e as Error;
    out.push(new PrecheckIssue(PrecheckLevel.Warn, section, field, fieldLabel,
      isWebJs ? 'WebJS 段语法检查未通过（该段在本端不求值）'
        : 'JS 段语法检查未通过，运行时会降级为空串',
      err.message, segment));
  }
}

/**
 * 预检一条规则串。
 *
 * @param ruleStr    规则原文（空串返回空数组）
 * @param section    段名（搜索 / 详情 / 目录 / 正文）
 * @param field      规则键
 * @param fieldLabel 字段中文标签
 */
export function precheckRule(ruleStr: string, section: string, field: string,
  fieldLabel: string): PrecheckIssue[] {
  const out: PrecheckIssue[] = [];
  if (ruleStr === null || ruleStr === undefined || ruleStr.trim().length === 0) {
    return out;
  }
  const kind: RuleFieldKind = fieldKindOf(field);
  if (kind === RuleFieldKind.Literal) {
    // 关键词文本 / 样式串 / 开关值：不是规则，无从审起
    return out;
  }
  const shown: string = clip(ruleStr, 80);
  // 带引擎分段标记（<js> / @js: / @css: …）的值一律交给引擎分段，别按字段类别硬审
  if (kind === RuleFieldKind.RawRegex && !hasEngineSegments(ruleStr)) {
    // 整条就是正则链：按 `&&` 拆段逐段审（`sourceRegex` / `replaceRegex`）
    const chain: string[] = RegexRule.splitChain(ruleStr);
    for (let i = 0; i < chain.length; i++) {
      checkRegex(chain[i], out, section, field, fieldLabel, shown, false);
    }
    return out;
  }
  if (kind === RuleFieldKind.RawJs && !hasEngineSegments(ruleStr)) {
    checkJsSyntax(ruleStr, out, section, field, fieldLabel, shown, false);
    return out;
  }
  let segs: SourceRule[] = [];
  try {
    segs = splitter().splitSourceRule(ruleStr, false);
  } catch (e) {
    const err: Error = e as Error;
    out.push(new PrecheckIssue(PrecheckLevel.Error, section, field, fieldLabel,
      '规则无法分段，整条规则不会生效', err.message, shown));
    return out;
  }
  for (let i = 0; i < segs.length; i++) {
    const sr: SourceRule = segs[i];
    const seg: string = (sr.rule === undefined || sr.rule === null) ? '' : sr.rule.trim();
    if (seg.length === 0) {
      continue;
    }
    if (sr.mode === RuleMode.Js || sr.mode === RuleMode.WebJs) {
      checkJsSyntax(seg, out, section, field, fieldLabel, shown, sr.mode === RuleMode.WebJs);
      continue;
    }
    const parts: string[] = seg.split('##');
    // `##` 段：奇数下标是替换正则
    for (let k = 1; k < parts.length; k += 2) {
      checkRegex(parts[k], out, section, field, fieldLabel, shown, true);
    }
    if (sr.mode === RuleMode.Regex) {
      // 正则模式（`:开头`）head 本身就是要编译的模式
      checkRegex(maskRuleParams(parts[0]), out, section, field, fieldLabel, shown, false);
      continue;
    }
    if (sr.mode === RuleMode.Get) {
      continue;
    }
    // 选择器：按引擎判定的 mode 逐个组合符编译
    const head: string = parts[0];
    const tops: string[] = splitTop(head);
    for (let k = 0; k < tops.length; k++) {
      const verdict: SelectorVerdict | null = compileSelector(tops[k], sr.mode);
      if (verdict !== null && verdict.error.length > 0) {
        out.push(new PrecheckIssue(PrecheckLevel.Error, section, field, fieldLabel,
          verdict.engine === 'css' ? 'CSS 选择器编译失败，这个字段取不到值'
            : (verdict.engine === 'xpath' ? 'XPath 编译失败，这个字段取不到值'
              : 'JSONPath 编译失败，这个字段取不到值'),
          verdict.error, clip(tops[k], 80)));
      }
    }
  }
  return out;
}

/* ═══════════════════════ 整源预检 ═══════════════════════ */

/** 预检一个书源的全部规则段 */
export function precheckSource(sections: RuleSectionInput[]): RulePrecheckReport {
  const report: RulePrecheckReport = new RulePrecheckReport();
  for (let i = 0; i < sections.length; i++) {
    const sec: RuleSectionInput = sections[i];
    // ① 必填字段
    for (let k = 0; k < sec.required.length; k++) {
      const key: string = sec.required[k];
      const v: string | undefined = sec.map.get(key);
      if (v === undefined || v.trim().length === 0) {
        const label: string | undefined = sec.labels.get(key);
        report.issues.push(new PrecheckIssue(PrecheckLevel.Warn, sec.title, key,
          label === undefined ? key : label,
          '必填字段没填，这一环取不到内容', '缺字段：' + key, ''));
      }
    }
    // ② 逐条规则
    sec.map.forEach((value: string, key: string): void => {
      if (value === null || value === undefined || value.trim().length === 0) {
        return;
      }
      const label: string | undefined = sec.labels.get(key);
      const found: PrecheckIssue[] = precheckRule(value, sec.title, key,
        label === undefined ? key : label);
      for (let n = 0; n < found.length; n++) {
        report.issues.push(found[n]);
      }
    });
  }
  for (let i = 0; i < report.issues.length; i++) {
    const lv: PrecheckLevel = report.issues[i].level;
    if (lv === PrecheckLevel.Error) {
      report.errorCount += 1;
    } else if (lv === PrecheckLevel.Warn) {
      report.warnCount += 1;
    } else {
      report.infoCount += 1;
    }
  }
  return report;
}

/** 级别 → 展示文案 */
export function levelLabel(level: PrecheckLevel): string {
  if (level === PrecheckLevel.Error) {
    return '失效';
  }
  if (level === PrecheckLevel.Warn) {
    return '降级';
  }
  return '提示';
}
