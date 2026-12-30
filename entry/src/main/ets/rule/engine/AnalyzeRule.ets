/**
 * 迁移自 legado:
 *   app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeRule.kt (35163 B) ← 主参考
 *   app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeByJSoup.kt (17916 B)
 *   app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeByXPath.kt (4918 B)
 *   app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeByJSonPath.kt (5982 B)
 *   app/src/main/java/io/legado/app/model/analyzeRule/RuleData.kt (628 B)
 *
 * 职责：书源规则的**主控/调度层**。它自己不做词法和求值，只负责把三件事串起来：
 *   ① 复合规则拆段   `:regex$1` / `@css:.a@text` / `@js:...` / `@put:{...}` / `@get:{x}` / `{{...}}` / `##替换`
 *   ② 前缀路由       `@CSS:` `@XPath:` `@Json:` `@@` `@get:` `$.` `$[` `/`
 *   ③ 分段求值+组合   交给 CssSelector / XPath / JsonPath / RegexRule，再按 && || %% 合并
 *
 * 依赖（全部已落地、可单独编译）：
 *   ./RuleAnalyzer       词法层：顶层切分（splitRule）、内嵌规则（innerRule）、平衡括号
 *   ../html/CssSelector  选择器编译 + 求值
 *   ../html/HtmlNode     DOM + HtmlElements
 *   ../html/HtmlParser   容错 HTML/XML 解析
 *   ../xpath/XPath       XPath 1.0 求值
 *   ../jsonpath/JsonPath JSONPath 求值
 *   ../RegexRule         正则链提取 + `##` 替换
 *
 * 设计约束（都是刻意的）：
 *   · **JS 求值靠注入**（`JsBridgeLike`），本文件不 import rule/js/JsEngine.ets。
 *     JsEngine 在并行演进，且鸿蒙侧只有纯计算能力；没注入时 JS 段一律跳过并记 warning（不抛、不崩）。
 *   · 方法名不用 `build`：ArkTS 检查器会把 `build()` 的方法体当成 ArkUI UI 树清空。
 *   · `mContent` 用 `ESObject`（书源内容天然动态），但每次进分支前先做类型守卫
 *     （`typeof` / `Array.isArray` / `instanceof HtmlNode`），不裸用动态成员。
 *
 * ── 与 Kotlin 侧的差异（有意为之，逐条可查）──────────────────────────────────────
 * 1. **不做的事**（依赖 Android 运行时或上层的，全部不在此实现，也不留假实现）：
 *      · `reGetBook()` / `refreshTocUrl()` / `setChapter()` / `setNextChapterUrl()`
 *        —— 依赖书籍上下文 + 网络 + 详情页重取，属 data/ 层的 Repository
 *      · `setRedirectUrl(URL)` / `ajax()` / `getWebJsResult()` / `cookie` / `cache` 绑定
 *        —— 需要 OkHttp / WebView / 全局 Cookie 存储；URL 请求请走 rule/engine/AnalyzeUrl.ets
 *      · `book` / `chapter` / `source` / `rssArticle` 等对象绑定：ArkTS 侧 JS 绑定只有
 *        `Map<string, string>`，对象无法过桥。需要的值请先用 `put()` 塞进变量表，
 *        JS 里按普通全局变量取。
 * 2. **`@@` 的语义**（源码 AnalyzeRule.kt:617-621）：`@@` 剥掉两个字符并**强制 Mode.Default**，
 *    也就是「即使内容是 JSON 也按 HTML/CSS 解析」。这是 JSON 内容里用 CSS 的唯一入口。
 * 3. **`@get:` 支持两种写法**，二者互斥且都保留：
 *      · `@get:{key}` —— legado 的**参数**写法（evalPattern），可以出现在规则中段，
 *        例：`@get:{a}+@get:{b}`，或 `前缀@get:{name}后缀`
 *      · `@get:key`   —— 本移植新增的**前缀**写法，只吃整条规则（`@get:key` 等价于变量表取值）；
 *        判定条件是 `@get:` 后面不带 `{`，所以不会与参数写法抢规则
 * 4. **`##` 替换**在 `makeUpRule` 里做，与 legado 一致；替换逻辑复用 RegexRuleRunner
 *    （带耗时守卫：正则爆炸时降级为原文，不卡死解析）。
 * 5. **返回空集合而非 null**：legado 的 `getStringList` 失败返回 null，这里统一返回空数组，
 *    调用方不需要判空（Java 的 null 传染到 ArkTS 只会更啰嗦）。
 * 6. **`@CSS:` 没写 `@字段`**（如 `@CSS:.title`）：上游会因 `lastIndexOf('@') == -1` 抛越界，
 *    这里当作 `@text` 处理。书源写错不该崩引擎。
 * 7. **索引写法**（AnalyzeByJSoup.ElementsSingle）：支持 `tag.x` / `class.x` / `id.x` / `text.x` /
 *    `children`、`.N` / `!N` / `.N:M:S` 老写法和 `[N,M:K:S]` / `[!N,...]` 新写法；
 *    同一索引集合内的**顺序按规则里出现的顺序**（上游用 Set 会按逆序插入，属实现细节）。
 * 8. **Regex 模式分两种情况**（上游只有一种，且会把 `String[]` 直接 toString 成
 *    `[Ljava.lang.String;@xxx`）：
 *      · `$N` 已成功替换（`makeUpRule` 里上一次结果是数组）→ rule 就是要的文本，直接返回
 *        （与上游 `else -> rule` 等价）
 *      · `$N` 没能替换（上一次结果是字符串）→ 兜底跑一次正则链，取**首个非空捕获组**
 * 9. **`:` 开头的正则规则对所有入口生效**：上游只在 `getElements/getElement` 的 allInOne 路径
 *    才把首字符 `:` 当 AllInOne 标记，`getString(':正文(.*?)</div>')` 会被当 CSS 而取空。
 *    这里对 getString/getStringList 同样识别（合法 CSS / JSONPath / XPath 都不以 `:` 开头），
 *    并顺手剥掉正则链首段的 `:`。
 * 10. **正则模式下的 `&&` 是管道不是并联**（AnalyzeByRegex：`rule.splitNotBlank("&&")`）：
 *    `:a(.*)&&b` 表示"先用 a 提取，再在结果里用 b 提取"。写并联请用 `||` / 分两条规则。
 * 11. **额外提供**：`getStringAsUrl()`（对应上游 `getString(isUrl = true)`）、
 *    `getAbsoluteUrl()`、`getHtmlNodes()`（只要 HtmlNode 的入口）、`getVariables()`、
 *    `getWarnings()`（诊断收集，书源编辑器可直接展示）。
 */

import {
  RuleAnalyzer,
  RuleCombiner,
  RuleEvaluator,
  RuleSplitResult,
  RuleSplitter
} from './RuleAnalyzer';
import { CssSelector } from '../html/CssSelector';
import { HtmlElements, HtmlNode } from '../html/HtmlNode';
import { HtmlParser, decodeHtmlEntities } from '../html/HtmlParser';
import { XPath } from '../xpath/XPath';
import { XPathNode } from '../xpath/XPath';
import { JsonPath } from '../jsonpath/JsonPath';
import { RuleHost } from '../js/interp/RuleHost';
import { BrowserLauncher } from '../js/BrowserLauncher';
import { isAsyncPending, JsAsyncCache, JsAsyncOp, JsAsyncPendingError } from '../js/interp/JsAsyncOp';
import { AsyncOpRegistry, AsyncOpResolver } from '../js/AsyncOpHost';
import { RegexReplaceRule, RegexOutcome, RegexRule, RegexRuleRunner } from '../RegexRule';
import { SourceVariableStore } from './SourceVariableStore';
import { SourceCacheStore } from './SourceCacheStore';
import { clearExploreKindsCache } from '../../core/BaseSource';
import { CookieStore } from '../../net/CookieStore';

// ───────────────────────── 常量 ─────────────────────────

/** `<js>…</js>` / `@js:…`（AppPattern.JS_PATTERN；group1 = <js> 内容，group2 = @js: 之后全部） */
const JS_PATTERN_SRC: string = '<js>([\\w\\W]*?)</js>|@js:([\\w\\W]*)';

/** `<webJs>…</webJs>` / `@webJs:…`（AppPattern.WebJS_PATTERN） */
const WEB_JS_PATTERN_SRC: string = '<webJs>([\\w\\W]*?)</webJs>|@webJs:([\\w\\W]*)';

/** `@put:{"k":"v"}`（AnalyzeRule.putPattern，注意不能跨 `}`） */
const PUT_PATTERN_SRC: string = '@put:(\\{[^}]+?\\})';

/** `@get:{k}` 或 `{{表达式}}`（AnalyzeRule.evalPattern） */
const EVAL_PATTERN_SRC: string = '@get:\\{[^}]+?\\}|\\{\\{[\\w\\W]*?\\}\\}';

/** `$1` … `$99` 分组引用（AnalyzeRule.regexPattern） */
const REGEX_GROUP_PATTERN_SRC: string = '\\$\\d{1,2}';

/** 规则分段分隔符（AnalyzeRule.SourceRule.makeUpRule：`rule.split("##")`） */
const RULE_SECTION_SEP: string = '##';
/** 前缀（大小写不敏感，与上游 `startsWith(..., true)` 一致） */
const PREFIX_CSS: string = '@CSS:';
const PREFIX_XPATH: string = '@XPath:';
const PREFIX_JSON: string = '@Json:';
const PREFIX_GET: string = '@get:';

/**
 * `@html` 结果里剔除 script / style 用。
 *
 * 用非贪婪 + 允许标签带属性：`<script type="application/ld+json">…</script>`。
 * 为什么不用 DOM 的 remove()：那会改到活文档，后面的字段就读不到了（见 resultLast 注释）。
 */
const HTML_SCRIPT_BLOCK: RegExp = /<script\b[^>]*>[\s\S]*?<\/script\s*>/gi;
const HTML_STYLE_BLOCK: RegExp = /<style\b[^>]*>[\s\S]*?<\/style\s*>/gi;

/** warning 上限：病态书源不该把内存吃满 */
const MAX_WARNINGS: number = 48;

/** warning / 日志里规则串的截断长度 */
const WARN_CLIP: number = 96;

/** 规则缓存上限（对应上游 stringRuleCache.getOrPutLimit(..., 16) 的思路） */
const RULE_CACHE_LIMIT: number = 256;

/** 索引展开的迭代上限（防病态规则死循环） */
const INDEX_ITER_LIMIT: number = 100000;

/** typeof 结果常量（ArkTS 里不能用 any，统一走字符串比较） */
const TYPE_STRING: string = 'string';
const TYPE_OBJECT: string = 'object';

// ───────────────────────── 小工具（模块级，不导出） ─────────────────────────

/** 动态值 → 字符串（对齐 Kotlin 的 `result.toString()`，null/undefined → ''） */
function esText(value: ESObject): string {
  if (value === null || value === undefined) {
    return '';
  }
  const kind: string = typeof value;
  if (kind === TYPE_STRING) {
    return value as string;
  }
  if (kind === 'number') {
    const n: number = value as number;
    return Number.isFinite(n) ? n.toString() : '';
  }
  if (kind === 'boolean') {
    return (value as boolean) ? 'true' : 'false';
  }
  if (value instanceof HtmlNode) {
    const node: HtmlNode = value as HtmlNode;
    return node.text();
  }
  try {
    const text: string = JSON.stringify(value);
    return text === undefined || text === null ? '' : text;
  } catch (e) {
    return '';
  }
}

/** 是否是「普通对象」（JSON 对象 / JS 对象）；数组与 DOM 节点都不算 */
function isPlainObjectValue(value: ESObject): boolean {
  if (value === null || value === undefined) {
    return false;
  }
  if (typeof value !== TYPE_OBJECT) {
    return false;
  }
  if (Array.isArray(value)) {
    return false;
  }
  return !(value instanceof HtmlNode);
}

/** 是不是 JSON 文本（NetworkUtils.isJson 的等价实现） */
function isJsonText(text: string): boolean {
  const src: string = text.trim();
  if (src.length < 2) {
    return false;
  }
  const head: string = src.charAt(0);
  const tail: string = src.charAt(src.length - 1);
  return (head === '{' && tail === '}') || (head === '[' && tail === ']');
}

/** 大小写不敏感的前缀判定（上游 `startsWith(x, true)`） */
function startsWithIgnoreCase(text: string, prefix: string): boolean {
  if (text.length < prefix.length) {
    return false;
  }
  return text.substring(0, prefix.length).toLowerCase() === prefix.toLowerCase();
}

/** 日志/提示里用的截断 */
function clipText(text: string): string {
  const oneLine: string = text.replace(/[\r\n\t]+/g, ' ');
  if (oneLine.length <= WARN_CLIP) {
    return oneLine;
  }
  return oneLine.substring(0, WARN_CLIP) + '…';
}

/** string[] → ESObject[]（ArkTS 不让 string[] 直接当 ESObject 数组用，显式转换） */
function toEsList(list: string[]): ESObject[] {
  const out: ESObject[] = [];
  for (let i = 0; i < list.length; i++) {
    out.push(list[i]);
  }
  return out;
}

/** ESObject[] → string[]（逐项 toString，null 记空串） */
function toTextList(list: ESObject[]): string[] {
  const out: string[] = [];
  for (let i = 0; i < list.length; i++) {
    out.push(esText(list[i]));
  }
  return out;
}

// ───────────────────────── 对外接口 ─────────────────────────

/** 规则模式（对应 AnalyzeRule.Mode，多了本移植自用的 Get） */
export enum RuleMode {
  /** 默认：HTML/CSS 元素规则（AnalyzeByJSoup） */
  Default = 0,
  /** XPath（AnalyzeByXPath） */
  XPath = 1,
  /** JSONPath（AnalyzeByJSonPath） */
  Json = 2,
  /** JS 求值（注入的 JsBridgeLike） */
  Js = 3,
  /** 正则链（AnalyzeByRegex；`:开头` 或规则里出现 `$N`） */
  Regex = 4,
  /** 后台 WebView 里的 JS —— 鸿蒙侧无对应能力，解析保留但求值跳过 */
  WebJs = 5,
  /** 取变量（`@get:key` / `@get:{key}`） */
  Get = 6
}

/**
 * JS 求值器（对应 legado 的 RhinoScriptEngine + buildScriptBindings）。
 *
 * **必须注入**：本文件不 import rule/js/JsEngine.ets（它并行开发，且 J2 未完成）。
 * 结构与 core/BaseSource.ets 的 `SourceJsRuntime` 一致，上层可以直接传同一个对象。
 */
export interface JsBridgeLike {
  /**
   * 结构化求值：数组/对象结果以 JSON 文本返回。
   *
   * 取「元素列表」时必须用它 —— `<js>...Json</js>` 这类规则返回的是对象数组，
   * 走普通 evalJs 会被按 JS 语义压成 "[object Object]"，元素全丢。
   * 实现方拿不到结构时可以退化成调用 evalJs（但不推荐，等于放弃这类书源）。
   */
  evalJsStructured?(script: string, bindings: Map<string, string>,
    host?: RuleHost | null, sharedVars?: Map<string, string> | null): string;

  /**
   * 同步求值；返回值当作字符串参与规则拼接。异常由本文件捕获并降级。
   *
   * @param host 本实例（规则引擎自己）。@js 里的 java.getString / java.put /
   *             java.setContent 需要回到当前解析上下文，所以要把 this 传下去。
   */
  evalJs(script: string, bindings: Map<string, string>, host?: RuleHost | null,
    sharedVars?: Map<string, string> | null): string;

  /**
   * 设置"重放缓存"（异步解释器用）。
   *
   * 规则求值是同步的，而 `java.webView` / `startBrowserAwait` 这类必须等异步能力。
   * 做法：同步求值跑到这类调用时抛"需要异步"信号 → `getStringAsync` 真正执行后
   * 带着缓存**从头重放**整段规则（详见 `rule/js/interp/JsAsyncOp.ets` 的说明）。
   * 没实现这个方法 = 该桥不支持异步规则（`getStringAsync` 会退回同步语义）。
   */
  setReplayCache?(cache: ESObject | null): void;
}

/**
 * 变量后端（对应 RuleDataInterface 的 putVariable / getVariable）。
 *
 * legado 的取值链是 chapter → book → ruleData → source；ArkTS 侧用**一个**注入口，
 * 上层可以把「章节优先、书籍兜底、书源最后」的链自己实现成一个 store 传进来。
 * 不注入时只用自己的内存表。
 */
export interface RuleVariableStore {
  putVariable(key: string, value: string): boolean;
  getVariable(key: string): string;
}

/**
 * SourceRule 回调宿主：`{{...}}` / `@get:{...}` 的替换要回调主控类，
 * 而 SourceRule 又要能被单独构造/测试，所以用接口注入而不是内部类。
 */
export interface SourceRuleHost {
  getString(rule: string, mContent: ESObject | null): string;
  evalJS(jsStr: string, result: ESObject | null): string;
  get(key: string): string;
}

// ───────────────────────── SourceRule：一条拆好的规则段 ─────────────────────────

/**
 * 一条「拆好的规则段」（对应 AnalyzeRule.SourceRule）。
 *
 * 解析顺序与上游完全一致，任何一步的顺序换掉都会让书源规则变形：
 *   ① 前缀路由：`@CSS:` / `@@` / `@XPath:` / `@Json:` / `@get:` / `$.` / `$[` / `/`
 *   ② 抽 `@put:{...}` 到 putMap，并从规则串里删掉
 *   ③ 扫 `@get:{...}` 与 `{{...}}` → ruleParam（类型 -2 / -1）
 *   ④ 扫 `$N` 分组引用 → ruleParam（类型 = N），并据此把模式定为 Regex
 *   ⑤ 求值前调 makeUpRule(result)：把 ruleParam 按类型换成值，再切 `##` 得到替换规则
 */
export class SourceRule {
  /** 当前生效的规则串（makeUpRule 之后 = 替换过变量/分组的最终串） */
  rule: string = '';
  /** 解析模式 */
  mode: RuleMode = RuleMode.Default;
  /** `##` 之后第一段：替换用的匹配正则 */
  replaceRegex: string = '';
  /** `##` 之后第二段：替换值 */
  replacement: string = '';
  /** 出现第四段：只替换首个匹配 */
  replaceFirst: boolean = false;
  /** `@put:{...}` 抽出来的待写变量 */
  putMap: Map<string, string> = new Map<string, string>();

  /** 参数段（字面串 / `$N` / `{{...}}` / `@get:{...}`），顺序即出现顺序 */
  private ruleParam: string[] = [];
  /** 与 ruleParam 一一对应的类型：>0 分组下标，-1 = `{{js}}`，-2 = `@get:`，0 = 字面串 */
  private ruleType: number[] = [];
  /** 回调宿主（可为 null：纯解析模式，不做任何替换） */
  private host: SourceRuleHost | null = null;
  /** 原始规则串（诊断用） */
  private readonly rawRule: string = '';
  /** makeUpRule 是否真的替换过参数（`$N` / `{{}}` / `@get`）；用于区分"已定型的字面串"与"仍是正则" */
  private substituted: boolean = false;

  private static readonly GET_RULE_TYPE: number = -2;
  private static readonly JS_RULE_TYPE: number = -1;
  private static readonly DEFAULT_RULE_TYPE: number = 0;

  /**
   * @param ruleStr      一段规则（已按 `@js:` / `<js>` 切过）
   * @param mode         外层推断出的初始模式
   * @param isJsonContent 当前内容是不是 JSON（决定无前缀规则默认走 Json 还是 CSS）
   * @param host         替换回调宿主；null = 只解析不求值
   */
  constructor(ruleStr: string, mode: RuleMode = RuleMode.Default,
              isJsonContent: boolean = false, host: SourceRuleHost | null = null) {
    this.rawRule = (ruleStr === null || ruleStr === undefined) ? '' : ruleStr;
    this.mode = mode;
    this.host = host;
    this.initRule(isJsonContent);
  }

  /** 原始规则串 */
  getRawRule(): string {
    return this.rawRule;
  }

  /** 参数段个数（`> 1` 表示规则里含 `{{}}` / `@get:` / `$N`） */
  getParamSize(): number {
    return this.ruleParam.length;
  }

  /**
   * 规则参数是否已被替换成实际值。
   * true 表示 `rule` 现在是一段「定型文本」（Regex 模式下就是提取结果），不需要再跑正则。
   */
  isSubstituted(): boolean {
    return this.substituted;
  }

  /** 供调试面板展示 */
  describe(): string {
    return '[mode=' + RuleMode[this.mode] + '] ' + clipText(this.rule)
      + (this.replaceRegex.length > 0 ? '  ##' + clipText(this.replaceRegex) : '');
  }

  // ── ① ~ ④ 解析 ──

  private initRule(isJsonContent: boolean): void {
    const src: string = this.rawRule;
    if (this.mode === RuleMode.Js || this.mode === RuleMode.Regex) {
      this.rule = src;
    } else if (startsWithIgnoreCase(src, PREFIX_CSS)) {
      // @CSS: 强制 CSS；前缀保留，由 HTML 层剥（HtmlRule）
      this.mode = RuleMode.Default;
      this.rule = src;
    } else if (src.startsWith('@@')) {
      // @@ 剥掉两字符并强制 CSS —— 内容虽是 JSON 也要按 HTML 解析的唯一入口
      this.mode = RuleMode.Default;
      this.rule = src.substring(2);
    } else if (startsWithIgnoreCase(src, PREFIX_XPATH)) {
      this.mode = RuleMode.XPath;
      this.rule = src.substring(PREFIX_XPATH.length);
    } else if (startsWithIgnoreCase(src, PREFIX_JSON)) {
      this.mode = RuleMode.Json;
      this.rule = src.substring(PREFIX_JSON.length);
    } else if (SourceRule.isGetPrefix(src)) {
      // 本移植扩展：整条规则形如 @get:key。
      // `@get:{key}` 不走这里 —— 它是「参数写法」，可以出现在规则中段（`@get:{a}+@get:{b}`），
      // 由 splitEval 当参数处理；把它当前缀会把后面的花括号吞成字面量。
      this.mode = RuleMode.Get;
      this.rule = src.substring(PREFIX_GET.length);
    } else if (isJsonContent || src.startsWith('$.') || src.startsWith('$[')) {
      this.mode = RuleMode.Json;
      this.rule = src;
    } else if (src.startsWith('/')) {
      // XPath 特征明显，不需要单独标头
      this.mode = RuleMode.XPath;
      this.rule = src;
    } else {
      this.rule = src;
    }
    // ② 抽 @put
    this.rule = SourceRule.splitPutRule(this.rule, this.putMap);
    // ③ ④ 抽 @get / {{}} / $N
    this.splitEval(this.rule);
  }

  /** 抽 `@put:{...}`（AnalyzeRule.splitPutRule）：从规则里删掉并把键值放进 putMap */
  static splitPutRule(ruleStr: string, putMap: Map<string, string>): string {
    let text: string = ruleStr;
    const re: RegExp = new RegExp(PUT_PATTERN_SRC, 'gi');
    const matches: string[] = [];
    let m: RegExpExecArray | null = re.exec(text);
    while (m !== null) {
      matches.push(m[0]);
      if (m[0].length === 0) {
        re.lastIndex = re.lastIndex + 1;
      }
      m = re.exec(text);
    }
    for (let i = 0; i < matches.length; i++) {
      const whole: string = matches[i];
      text = text.split(whole).join('');
      const jsonStr: string = whole.substring('@put:'.length);
      const parsed: Map<string, string> = SourceRule.parseStringMap(jsonStr);
      parsed.forEach((value: string, key: string) => {
        putMap.set(key, value);
      });
    }
    return text;
  }

  /**
   * `{"k":"v"}` → Map。
   *
   * 两级解析，对齐 legado（`AnalyzeRule.splitPutRule`）：
   *   ① 严格 JSON
   *   ② 严格失败 → **宽松解析**（GSON 宽松模式），能吃下 `{k:"v"}` 这种 key 不带引号的写法。
   *      真实书源就在用：`@put:{bookid:"div@data-novel-id"}`（NovelBin / Scribblehub）。
   *      只做严格解析的话这些 @put 会**静默失效**，规则不报错但变量永远是空。
   */
  private static parseStringMap(json: string): Map<string, string> {
    const out: Map<string, string> = new Map<string, string>();
    try {
      const value: ESObject = JSON.parse(json);
      if (!isPlainObjectValue(value)) {
        return out;
      }
      const rec: Record<string, ESObject> = value as Record<string, ESObject>;
      const keys: string[] = Object.keys(rec);
      for (let i = 0; i < keys.length; i++) {
        out.set(keys[i], esText(rec[keys[i]]));
      }
      return out;
    } catch (e) {
      // 落到宽松解析
    }
    SourceRule.parseLenientMap(json, out);
    return out;
  }

  /**
   * 宽松解析 `{k:"v", k2:'v2', k3:v3}`：key 可以不带引号，值支持单/双引号或裸串。
   * 只处理一层对象（legado 的 put 也都是扁平映射）。
   */
  private static parseLenientMap(json: string, out: Map<string, string>): void {
    let text: string = json.trim();
    if (text.startsWith('{')) {
      text = text.substring(1);
    }
    if (text.endsWith('}')) {
      text = text.substring(0, text.length - 1);
    }
    let i: number = 0;
    const len: number = text.length;
    while (i < len) {
      // ① key：引号包起来或裸串，到 ':' 为止
      while (i < len && (text.charAt(i) === ' ' || text.charAt(i) === ',' || text.charAt(i) === '\n')) {
        i++;
      }
      if (i >= len) {
        break;
      }
      let key: string = '';
      const q: string = text.charAt(i);
      if (q === '"' || q === '\'') {
        i++;
        while (i < len && text.charAt(i) !== q) {
          if (text.charAt(i) === '\\' && i + 1 < len) {
            key += text.charAt(i + 1);
            i += 2;
            continue;
          }
          key += text.charAt(i);
          i++;
        }
        i++;
      } else {
        while (i < len && text.charAt(i) !== ':') {
          key += text.charAt(i);
          i++;
        }
        key = key.trim();
      }
      while (i < len && (text.charAt(i) === ' ' || text.charAt(i) === ':')) {
        i++;
      }
      // ② value：引号串或到下一个顶层 ',' 为止
      let value: string = '';
      if (i < len) {
        const vq: string = text.charAt(i);
        if (vq === '"' || vq === '\'') {
          i++;
          while (i < len && text.charAt(i) !== vq) {
            if (text.charAt(i) === '\\' && i + 1 < len) {
              value += text.charAt(i + 1);
              i += 2;
              continue;
            }
            value += text.charAt(i);
            i++;
          }
          i++;
        } else {
          while (i < len && text.charAt(i) !== ',') {
            value += text.charAt(i);
            i++;
          }
          value = value.trim();
        }
      }
      if (key.length > 0) {
        out.set(key, value);
      }
      while (i < len && text.charAt(i) !== ',') {
        i++;
      }
      if (i < len) {
        i++;
      }
    }
  }

  /** 扫 `@get:{...}` 与 `{{...}}`，间隙交给 splitRegexGroup */
  private splitEval(text: string): void {
    const first: RegExpExecArray | null = new RegExp(EVAL_PATTERN_SRC, 'i').exec(text);
    if (first !== null) {
      const before: string = text.substring(0, first.index);
      // 规则里出现 {{}} 时降级为正则模式（`##` 在它前面则说明是替换段，不降级）
      if (this.mode !== RuleMode.Js && this.mode !== RuleMode.Regex
        && (first.index === 0 || before.indexOf(RULE_SECTION_SEP) < 0)) {
        this.mode = RuleMode.Regex;
      }
    }
    const re: RegExp = new RegExp(EVAL_PATTERN_SRC, 'gi');
    let start: number = 0;
    let m: RegExpExecArray | null = re.exec(text);
    while (m !== null) {
      if (m.index > start) {
        this.splitRegexGroup(text.substring(start, m.index));
      }
      const piece: string = m[0];
      if (startsWithIgnoreCase(piece, PREFIX_GET)) {
        this.ruleType.push(SourceRule.GET_RULE_TYPE);
        // "@get:{key}" → "key"
        this.ruleParam.push(piece.substring(PREFIX_GET.length + 1, piece.length - 1));
      } else if (piece.startsWith('{{')) {
        this.ruleType.push(SourceRule.JS_RULE_TYPE);
        this.ruleParam.push(piece.substring(2, piece.length - 2));
      } else {
        this.splitRegexGroup(piece);
      }
      start = m.index + piece.length;
      m = re.exec(text);
    }
    if (text.length > start) {
      this.splitRegexGroup(text.substring(start));
    }
  }

  /**
   * 拆 `$N` 分组引用（AnalyzeRule.splitRegex）。
   *
   * 注意上游这里有个「看起来像 bug」的细节：匹配只看 `##` 之前那段（ruleStrArray[0]），
   * 但截取尾巴用的是**整串** substring(start) —— 于是 `##替换段` 会被尾巴带上，
   * 留到 makeUpRule 再切。这个行为是 `##` 替换能活下来的原因，别"修正"。
   */
  private splitRegexGroup(text: string): void {
    const parts: string[] = text.split(RULE_SECTION_SEP);
    const head: string = parts[0];
    if (new RegExp(REGEX_GROUP_PATTERN_SRC).test(head)
      && this.mode !== RuleMode.Js && this.mode !== RuleMode.Regex) {
      this.mode = RuleMode.Regex;
    }
    const re: RegExp = new RegExp(REGEX_GROUP_PATTERN_SRC, 'g');
    let start: number = 0;
    let m: RegExpExecArray | null = re.exec(head);
    while (m !== null) {
      if (m.index > start) {
        this.ruleType.push(SourceRule.DEFAULT_RULE_TYPE);
        this.ruleParam.push(text.substring(start, m.index));
      }
      const index: number = parseInt(m[0].substring(1), 10);
      this.ruleType.push(Number.isNaN(index) ? SourceRule.DEFAULT_RULE_TYPE : index);
      this.ruleParam.push(m[0]);
      start = m.index + m[0].length;
      m = re.exec(head);
    }
    if (text.length > start) {
      this.ruleType.push(SourceRule.DEFAULT_RULE_TYPE);
      this.ruleParam.push(text.substring(start));
    }
  }

  // ── ⑤ 求值前替换 ──

  /**
   * 替换 `@get` / `{{ }}` / `$N`，再分离 `##` 正则替换段（AnalyzeRule.SourceRule.makeUpRule）。
   * 幂等：每次都从 ruleParam 重建 rule，所以同一份缓存的 SourceRule 可以反复用。
   */
  makeUpRule(result: ESObject): void {
    if (this.ruleParam.length > 0) {
      const groups: string[] | null = SourceRule.asStringGroups(result);
      let text: string = '';
      this.substituted = false;
      // 逆序拼接到头部 = 正序结果（对应上游 StringBuilder.insert(0, …)）
      for (let i = this.ruleParam.length - 1; i >= 0; i--) {
        const kind: number = this.ruleType[i];
        const param: string = this.ruleParam[i];
        if (kind > SourceRule.DEFAULT_RULE_TYPE) {
          // $N：取上一次结果的第 N 组；结果不是数组就保留字面串（上游同样回退）
          if (groups !== null && groups.length > kind) {
            text = groups[kind] + text;
            this.substituted = true;
          } else {
            text = param + text;
          }
        } else if (kind === SourceRule.JS_RULE_TYPE) {
          text = this.evalJsParam(param, result) + text;
          this.substituted = true;
        } else if (kind === SourceRule.GET_RULE_TYPE) {
          const host: SourceRuleHost | null = this.host;
          text = (host === null ? '' : host.get(param)) + text;
          this.substituted = true;
        } else {
          text = param + text;
        }
      }
      this.rule = text;
    }
    const sections: string[] = this.rule.split(RULE_SECTION_SEP);
    this.rule = sections[0].trim();
    if (sections.length > 1) {
      this.replaceRegex = sections[1];
    }
    if (sections.length > 2) {
      this.replacement = sections[2];
    }
    if (sections.length > 3) {
      this.replaceFirst = true;
    }
  }

  /** `{{...}}` 求值：像规则的按规则求，否则当 JS（对应上游 isRule 分支） */
  private evalJsParam(param: string, result: ESObject): string {
    const host: SourceRuleHost | null = this.host;
    if (host === null) {
      return '';
    }
    if (SourceRule.isRuleText(param)) {
      // ⚠ 必须把当前元素 result 作为上下文传下去，不能用 null。
      // `{{$.serialID}}` 这类内嵌规则是相对于「当前章节元素」求值的（legado 上游
      // AnalyzeByJSonPath.getString(rule, result)）：目录规则 chapterUrl 写成
      // `url,{"body":{"ChapterSeqNo":[{{$.serialID}}]}}` 时，若这里传 null，
      // getString 会退回整份文档根，根上没有 serialID → 求值为空 → `[]`，
      // 正文接口拿到空 seq 返回 data:{}，用户只看到标题 + <p></p>（真机复现）。
      return host.getString(param, result);
    }
    return host.evalJS(param, result);
  }

  /** `@get:key` 前缀判定：`@get:{` 属于参数写法，不算前缀 */
  private static isGetPrefix(text: string): boolean {
    if (!startsWithIgnoreCase(text, PREFIX_GET)) {
      return false;
    }
    return !text.substring(PREFIX_GET.length).trim().startsWith('{');
  }

  /** 「长得像规则」的判定（js 首个字符不可能是 @，所以 @ 开头一律当规则） */
  private static isRuleText(text: string): boolean {
    return text.startsWith('@') || text.startsWith('$.')
      || text.startsWith('$[') || text.startsWith('//');
  }

  /** 上一次结果 → 分组数组（供 `$N` 用）；不是数组返回 null */
  private static asStringGroups(result: ESObject): string[] | null {
    if (result === null || result === undefined) {
      return null;
    }
    if (!Array.isArray(result)) {
      return null;
    }
    return toTextList(result as ESObject[]);
  }
}

// ───────────────────────── HtmlRule：`@CSS:` 前缀剥离 ─────────────────────────

/** 对应 AnalyzeByJSoup.SourceRule：`@CSS:` 之后是**纯选择器**（不按 `@` 链式串联） */
export class HtmlRule {
  isCss: boolean = false;
  elementsRule: string = '';

  constructor(ruleStr: string) {
    if (startsWithIgnoreCase(ruleStr, PREFIX_CSS)) {
      this.isCss = true;
      this.elementsRule = ruleStr.substring(PREFIX_CSS.length).trim();
    } else {
      this.elementsRule = ruleStr;
    }
  }
}

// ───────────────────────── 索引规格（ElementsSingle 的数据部分） ─────────────────────────

/** 一个索引项：单个下标，或 `start:end:step` 区间 */
class IndexSpec {
  single: boolean = true;
  from: number = 0;
  /** 区间右端；-1 与「省略右端」等价（上游 `endX ?: len - 1`） */
  to: number = -1;
  step: number = 1;
}

/** 一条元素规则的解析结果：前置选择器 + 索引选择方式 + 索引项 */
class ElementPlan {
  /** '.' 选择 / '!' 排除 */
  splitChar: string = '.';
  beforeRule: string = '';
  indexes: IndexSpec[] = [];
}

/**
 * 一步元素选择（对应 AnalyzeByJSoup.ElementsSingle）。
 *
 * 两条语法并存：
 *   老写法  `tag.div.0` / `class.item!1` / `tag.a.0:2`（索引为单个或多个下标，不是区间）
 *   新写法  `tag.div[0,-1,1:5:2]` / `div[!0,2]`（`[!…]` = 排除）
 * 前置规则为空时等价 children（书源里 `[0]` 这种直接取子元素的写法很常见）。
 */
export class ElementStep {
  /** 对单个根应用一条规则，返回命中的元素（顺序按文档序 / 索引出现顺序） */
  static apply(root: HtmlNode, rule: string): HtmlNode[] {
    const plan: ElementPlan = new ElementPlan();
    ElementStep.parsePlan(rule, plan);
    const elements: HtmlNode[] = ElementStep.collect(root, plan.beforeRule);
    if (plan.indexes.length === 0) {
      return elements;
    }
    return ElementStep.filterByIndex(elements, plan);
  }

  /** 前置规则 → 元素列表 */
  private static collect(root: HtmlNode, beforeRule: string): HtmlNode[] {
    const text: string = beforeRule.trim();
    if (text.length === 0) {
      return root.children();
    }
    const parts: string[] = text.split('.');
    const head: string = parts[0];
    const arg: string = parts.length > 1 ? parts[1] : '';
    if (head === 'children' && arg.length === 0) {
      return root.children();
    }
    if (arg.length > 0) {
      if (head === 'class') {
        return root.getElementsByClass(arg).toArray();
      }
      if (head === 'tag') {
        return root.getElementsByTag(arg).toArray();
      }
      if (head === 'id') {
        const one: HtmlNode | null = root.getElementById(arg);
        const out: HtmlNode[] = [];
        if (one !== null) {
          out.push(one);
        }
        return out;
      }
      if (head === 'text') {
        return root.getElementsContainingOwnText(arg).toArray();
      }
    }
    try {
      const selected = CssSelector.select(root, text);
      return HtmlElements.fromSelectable(selected).toArray();
    } catch (e) {
      // 选择器写错不该崩解析：交给上层按"没取到"处理
      return [];
    }
  }

  /** 解析索引写法；解析不出索引时整串当前置规则 */
  private static parsePlan(rule: string, plan: ElementPlan): void {
    const text: string = rule.trim();
    if (text.length === 0) {
      plan.beforeRule = '';
      return;
    }
    // ① 新写法：以 ']' 结尾
    if (text.charAt(text.length - 1) === ']') {
      const open: number = text.lastIndexOf('[');
      if (open >= 0) {
        const body: string = text.substring(open + 1, text.length - 1);
        if (ElementStep.parseIndexList(body, plan)) {
          plan.beforeRule = text.substring(0, open).trim();
          return;
        }
      }
    }
    // ② 老写法：最后一个 '.' / '!' 之后全是「数字 / 冒号 / 负号」
    for (let i = text.length - 1; i >= 0; i--) {
      const ch: string = text.charAt(i);
      if (ch !== '.' && ch !== '!') {
        continue;
      }
      const tail: string = text.substring(i + 1);
      const numbers: number[] = ElementStep.parseNumberTail(tail);
      if (numbers.length > 0) {
        plan.splitChar = ch;
        for (let k = 0; k < numbers.length; k++) {
          const spec: IndexSpec = new IndexSpec();
          spec.single = true;
          spec.from = numbers[k];
          plan.indexes.push(spec);
        }
        plan.beforeRule = text.substring(0, i).trim();
        return;
      }
      break;
    }
    plan.beforeRule = text;
  }

  /** `1,3:5:2,-1` → 索引项列表；解析失败返回 false */
  private static parseIndexList(body: string, plan: ElementPlan): boolean {
    let text: string = body.trim();
    if (text.length === 0) {
      return false;
    }
    if (text.startsWith('!')) {
      plan.splitChar = '!';
      text = text.substring(1).trim();
    }
    if (text.length === 0) {
      return false;
    }
    const items: string[] = text.split(',');
    const specs: IndexSpec[] = [];
    for (let i = 0; i < items.length; i++) {
      const item: string = items[i].trim();
      if (item.length === 0) {
        continue;
      }
      const spec: IndexSpec | null = ElementStep.parseRangeItem(item);
      if (spec === null) {
        return false;
      }
      specs.push(spec);
    }
    if (specs.length === 0) {
      return false;
    }
    plan.indexes = specs;
    return true;
  }

  /** `N` 或 `a:b` 或 `a:b:s`；空段表示「该端省略」 */
  private static parseRangeItem(item: string): IndexSpec | null {
    if (item.indexOf(':') < 0) {
      const n: number = ElementStep.toInt(item, Number.NaN);
      if (Number.isNaN(n)) {
        return null;
      }
      const spec: IndexSpec = new IndexSpec();
      spec.single = true;
      spec.from = n;
      return spec;
    }
    const parts: string[] = item.split(':');
    if (parts.length > 3) {
      return null;
    }
    const spec: IndexSpec = new IndexSpec();
    spec.single = false;
    // 左端省略 = 0（上游 startX ?: 0）
    const startText: string = parts[0].trim();
    spec.from = startText.length === 0 ? 0 : ElementStep.toInt(startText, Number.NaN);
    if (Number.isNaN(spec.from)) {
      return null;
    }
    // 右端省略 = -1（上游 endX ?: len - 1，与 -1 + len 等价）
    const endText: string = parts[1].trim();
    spec.to = endText.length === 0 ? -1 : ElementStep.toInt(endText, Number.NaN);
    if (Number.isNaN(spec.to)) {
      return null;
    }
    spec.step = 1;
    if (parts.length > 2) {
      const stepText: string = parts[2].trim();
      if (stepText.length > 0) {
        const step: number = ElementStep.toInt(stepText, Number.NaN);
        if (Number.isNaN(step)) {
          return null;
        }
        spec.step = step;
      }
    }
    return spec;
  }

  /** 老写法的尾巴：`0` / `0:2` / `-1` → 下标数组（不是区间，每个数字都是一个下标） */
  private static parseNumberTail(tail: string): number[] {
    const out: number[] = [];
    const text: string = tail.trim();
    if (text.length === 0) {
      return out;
    }
    const parts: string[] = text.split(':');
    for (let i = 0; i < parts.length; i++) {
      const n: number = ElementStep.toInt(parts[i].trim(), Number.NaN);
      if (Number.isNaN(n)) {
        return [];
      }
      out.push(n);
    }
    return out;
  }

  private static toInt(text: string, def: number): number {
    const src: string = text.trim();
    if (src.length === 0) {
      return def;
    }
    const n: number = parseInt(src, 10);
    return Number.isNaN(n) ? def : n;
  }

  /** 按索引项过滤：负索引转正、越界丢弃、排除语义取反 */
  private static filterByIndex(elements: HtmlNode[], plan: ElementPlan): HtmlNode[] {
    const len: number = elements.length;
    if (len === 0) {
      return elements;
    }
    const picked: number[] = [];
    for (let i = 0; i < plan.indexes.length; i++) {
      ElementStep.expandSpec(plan.indexes[i], len, picked);
    }
    if (picked.length === 0) {
      return plan.splitChar === '!' ? elements : [];
    }
    if (plan.splitChar === '!') {
      const keep: HtmlNode[] = [];
      for (let i = 0; i < len; i++) {
        if (picked.indexOf(i) < 0) {
          keep.push(elements[i]);
        }
      }
      return keep;
    }
    const out: HtmlNode[] = [];
    for (let i = 0; i < picked.length; i++) {
      const idx: number = picked[i];
      if (idx >= 0 && idx < len && out.indexOf(elements[idx]) < 0) {
        out.push(elements[idx]);
      }
    }
    return out;
  }

  /** 展开一个索引项（区间要按 len 换算负端，所以放在过滤阶段做） */
  private static expandSpec(spec: IndexSpec, len: number, out: number[]): void {
    if (spec.single) {
      const idx: number = spec.from < 0 ? spec.from + len : spec.from;
      if (idx >= 0 && idx < len) {
        out.push(idx);
      }
      return;
    }
    let start: number = spec.from < 0 ? spec.from + len : spec.from;
    let end: number = spec.to < 0 ? spec.to + len : spec.to;
    if ((start < 0 && end < 0) || (start >= len && end >= len)) {
      // 两端同侧越界：无效区间（上游同样 continue）
      return;
    }
    if (start < 0) {
      start = 0;
    } else if (start >= len) {
      start = len - 1;
    }
    if (end < 0) {
      end = 0;
    } else if (end >= len) {
      end = len - 1;
    }
    let step: number = spec.step;
    if (step === 0) {
      // 上游把 0 当"间隔过大"处理成只剩首位
      out.push(start);
      return;
    }
    if (step < 0) {
      step = (-step < len) ? step + len : 1;
    }
    if (step <= 0 || step >= len || start === end) {
      out.push(start);
      return;
    }
    const forward: boolean = end > start;
    const dir: number = forward ? step : -step;
    let pos: number = start;
    let guard: number = 0;
    while (guard < INDEX_ITER_LIMIT) {
      if (forward ? pos > end : pos < end) {
        break;
      }
      out.push(pos);
      pos += dir;
      guard++;
    }
  }
}

// ───────────────────────── AnalyzeRule：主控 ─────────────────────────

/**
 * 书源规则主控（对应 AnalyzeRule.kt）。
 *
 * 典型用法：
 * ```
 * const rule = new AnalyzeRule(bridge);          // bridge: JsBridgeLike（可后注入）
 * rule.setVariableStore(store);                  // 可选：书籍/章节变量后端
 * rule.setContent(resp.body, resp.finalUrl);     // 内容 + 基准 URL
 * const name = rule.getString('@css:.book-name@text');
 * const list = rule.getStringList('class.chapter@tag.li@text');
 * const links = rule.getHtmlNodes('@css:.list a');
 * ```
 *
 * 线程：全部同步。网络、IO、JS 求值都在注入的两侧完成，本类只做纯 CPU 调度。
 */
export class AnalyzeRule implements SourceRuleHost, RuleHost {
  /**
   * 单段规则里按「字段」处理的裸词（legado `getResultLast` 的 when 分支名）。
   * 其余裸词走 `element.attr(名字)`，同样按字段处理 —— 见 isBareFieldToken。
   */
  private static readonly BARE_FIELD_NAMES: string[] = [
    'text', 'ownText', 'textNodes', 'ownTextNodes', 'html', 'all', 'outerHtml',
  ];

  // ── 内容与 URL ──
  private content: ESObject = null;
  private baseUrl: string = '';
  private redirectUrl: string = '';
  /** 当前内容是否是 JSON（决定无前缀规则的默认模式） */
  private isJsonContent: boolean = false;
  /** 当前内容是否已进入「正则模式」（上游 isRegex，一旦置位就粘住） */
  private isRegexMode: boolean = false;
  /** 当前已解析的 HTML 根（同一串内容只解析一次） */
  private htmlRootKey: string = '';
  private htmlRoot: HtmlNode | null = null;
  /** 当前已解析的 JSON 根 */
  private jsonRootKey: string = '';
  private jsonRoot: ESObject = null;

  // ── 注入 ──
  private jsBridge: JsBridgeLike | null = null;
  private variableStore: RuleVariableStore | null = null;
  /**
   * 可选正文解码钩子（字体反爬等后处理）。null = 关闭，主链零影响。
   * 由调用方构造好 FontAntiCrawler.makeDecoder() 返回的闭包后注入；
   * AnalyzeRule 自身不 import FontAntiCrawler，依赖方向保持单向。
   */
  textDecoder: ((text: string) => string) | null = null;

  // ── 变量表与诊断 ──
  private variables: Map<string, string> = new Map<string, string>();
  /** 当前书源 Cookie（java.getCookie/clearCookie/removeCookie 用） */
  private sourceCookie: string = '';
  /** 当前书源请求头（java.getHeaderMap 用） */
  private sourceHeaders: Map<string, string> = new Map<string, string>();
  /** 设备标识（java.deviceID 用） */
  private deviceId: string = '';
  /** cookie 清理回调（清 storage 用） */
  private cookieClearCallback: (() => void) | null = null;
  /** java.refreshXxx 记录下来的刷新请求，由上层消费 */
  private pendingRefreshes: string[] = [];
  private warnings: string[] = [];
  private ruleName: string = '';

  // ── 规则缓存与替换执行器 ──
  private ruleCache: Map<string, SourceRule[]> = new Map<string, SourceRule[]>();
  /**
   * `@put:{key:rule}` 攒下的待写变量。
   *
   * 这里必须在 **AnalyzeRule** 上有一份：`@put` 往往写在规则中段
   * （`.item@put:{k:.item@data-id}@text`），要在按 `@` 分段之前就抽走，
   * 否则会被切成 `put:{...}` 碎片。抽完的规则在求值前统一跑一遍写入变量。
   */
  private putMap: Map<string, string> = new Map<string, string>();
  /** applyPutRules 的递归保护：put 的规则里可能又带 @get，避免自激 */
  private putRunning: boolean = false;
  private replaceRunner: RegexRuleRunner = new RegexRuleRunner();

  constructor(jsBridge: JsBridgeLike | null = null) {
    this.jsBridge = jsBridge;
  }

  // ═════════════ 1) 内容 / URL ═════════════

  /**
   * 设置内容。字符串会顺便判定是否 JSON；DOM 节点与对象直接按对应模式处理。
   * @param baseUrl 相对 URL 的基准（搜索页 URL），空串表示不覆盖已有值
   */
  /**
   * 注入书源级上下文：Cookie / 请求头 / 设备 ID / cookie 清理回调。
   *
   * 供 @js 里的 java.getCookie()、java.getHeaderMap()、java.removeCookie() 使用。
   * 阅读链路本来就要拼这些头发请求，顺手传下来即可，不需要额外查库。
   */
  setSourceContext(cookie: string, headers: Map<string, string>, deviceId: string,
    onClearCookie: (() => void) | null = null): AnalyzeRule {
    this.sourceCookie = cookie;
    this.sourceHeaders = headers;
    this.deviceId = deviceId;
    this.cookieClearCallback = onClearCookie;
    return this;
  }

  /** 取出被 java.refreshXxx 记录下来的刷新请求（取走即清空） */
  takePendingRefreshes(): string[] {
    const out: string[] = this.pendingRefreshes;
    this.pendingRefreshes = [];
    return out;
  }

  setContent(content: ESObject, baseUrl: string = ''): AnalyzeRule {
    if (content === null || content === undefined) {
      // 上游是 AssertionError；这里抛普通 Error，调用方能直接看到书源名 + 规则名
      throw new Error('内容不可空（Content cannot be null）'
        + (this.ruleName.length > 0 ? '，规则：' + this.ruleName : ''));
    }
    this.content = content;
    if (content instanceof HtmlNode) {
      this.isJsonContent = false;
    } else {
      this.isJsonContent = isJsonText(esText(content));
    }
    this.resetContentCaches();
    this.setBaseUrl(baseUrl);
    return this;
  }

  /** 当前内容（未 setContent 时为 null） */
  getContent(): ESObject {
    return this.content;
  }

  /** 设置基准 URL；空串不覆盖（对齐上游 `baseUrl?.let { }`） */
  setBaseUrl(baseUrl: string): AnalyzeRule {
    if (baseUrl !== null && baseUrl !== undefined && baseUrl.length > 0) {
      this.baseUrl = baseUrl;
    }
    return this;
  }

  getBaseUrl(): string {
    return this.baseUrl;
  }

  /**
   * 设置「重定向后的 URL」，相对链接按它补全（对齐上游 setRedirectUrl）。
   * @return 生效的 redirectUrl（data: 开头的地址会被忽略）
   */
  setRedirectUrl(url: string): string {
    if (url === null || url === undefined || url.length === 0) {
      return this.redirectUrl;
    }
    if (url.startsWith('data:')) {
      return this.redirectUrl;
    }
    this.redirectUrl = url;
    return this.redirectUrl;
  }

  getRedirectUrl(): string {
    return this.redirectUrl;
  }

  /**
   * 相对 URL → 绝对 URL（NetworkUtils.getAbsoluteURL）。
   * 基准优先用 redirectUrl，没有则用 baseUrl；都空则原样返回。
   */
  getAbsoluteUrl(raw: string): string {
    const text: string = raw === null || raw === undefined ? '' : raw.trim();
    if (text.length === 0) {
      return '';
    }
    const base: string = this.redirectUrl.length > 0 ? this.redirectUrl : this.baseUrl;
    if (base.length === 0) {
      return text;
    }
    return HtmlNode.resolveUrl(base, text);
  }

  // ═════════════ 2) 注入 ═════════════

  /** 注入 JS 求值器（可随时替换；null = 关闭 JS 段） */
  setJsBridge(bridge: JsBridgeLike | null): void {
    this.jsBridge = bridge;
  }

  getJsBridge(): JsBridgeLike | null {
    return this.jsBridge;
  }

  /** 注入变量后端（书籍 / 章节 / 书源的 putVariable/getVariable） */
  setVariableStore(store: RuleVariableStore | null): void {
    this.variableStore = store;
  }

  /** 规则名（诊断信息里带出来，便于定位是哪条规则出错） */
  setRuleName(name: string): void {
    if (name !== null && name !== undefined && name.trim().length > 0) {
      this.ruleName = name.trim();
    }
  }

  getRuleName(): string {
    return this.ruleName;
  }

  // ═════════════ 3) 变量表 ═════════════

  /**
   * 写变量（对应 AnalyzeRule.put）。
   * 同时写本地表和后端：本地表保证同一次解析里立刻可读，后端负责跨规则持久化。
   * @return 写入的值（上游返回 value，方便链式写 JS）
   */
  put(key: string, value: string): string {
    if (key === null || key === undefined || key.length === 0) {
      return value;
    }
    this.variables.set(key, value);
    const store: RuleVariableStore | null = this.variableStore;
    if (store !== null) {
      try {
        store.putVariable(key, value);
      } catch (e) {
        this.warn('变量后端写入失败：' + key);
      }
    }
    return value;
  }

  /**
   * 读变量（对应 AnalyzeRule.get）。本地表优先，空值再问后端。
   * legado 里 `bookName` / `title` 由 book/chapter 对象直供 —— 那属于上层上下文，
   * 这里约定由上层在 setContent 前后 `put('bookName', …)` 塞进来。
   */
  // ═════════════ RuleHost 实现：把规则引擎能力暴露给 @js 解释器 ═════════════
  // 上游是 bindings["java"] = this，JS 里 java.getString/java.put 直接调 AnalyzeRule 的方法。
  // ArkTS 里不能反向 import，所以走 RuleHost 接口；这里做薄代理。

  /** 对应 java.getString(rule[, content]) */
  hostGetString(ruleStr: string, mContent: string): string {
    const content: ESObject | null = mContent.length > 0 ? mContent : null;
    return this.getString(ruleStr, content);
  }

  /** 对应 java.getElements(rule) / java.getStringList(rule) */
  hostGetElements(ruleStr: string): string[] {
    return this.getStringList(ruleStr);
  }

  /** 对应 java.setContent(content[, baseUrl]) */
  hostSetContent(content: string, baseUrl: string): void {
    this.setContent(content, baseUrl);
  }

  /** 对应 java.put(key, value)，返回 value */
  /**
   * 对应 java.put(key, value)。
   *
   * 同时写本实例变量表和书源共享表：本实例表管同一次解析内的 @put/@get，
   * 共享表管「searchUrl 段 put → bookList 段 get」这类跨实例的值。
   */
  hostPut(key: string, value: string): string {
    const result: string = this.put(key, value);
    if (this.sourceVarKey.length > 0) {
      SourceVariableStore.of(this.sourceVarKey).set(key, value);
    }
    return result;
  }

  /**
   * 对应 java.get(key)。
   *
   * 先查本实例（同一次解析里 put 的值优先），查不到再查书源共享表 ——
   * 只查本实例的话，searchUrl 段 put 的值在 bookList 段永远取不到。
   */
  hostGet(key: string): string {
    const local: string = this.get(key);
    if (local.length > 0) {
      return local;
    }
    if (this.sourceVarKey.length > 0) {
      const shared: string | undefined = SourceVariableStore.of(this.sourceVarKey).get(key);
      if (shared !== undefined) {
        return shared;
      }
    }
    return local;
  }

  // ── 其余 java.* 的宿主实现 ──

  /**
   * 书源配置的请求头 + 运行时 Cookie。
   *
   * 上游 java.getCookie() 返回的是当前书源的 cookie 串。这里的 cookie 来源由
   * 上层通过 setSourceContext 注入（阅读链路本来就要拼 header 发请求，顺手传下来）。
   */
  hostGetCookie(): string {
    return this.sourceCookie;
  }

  hostClearCookie(): void {
    this.sourceCookie = '';
    const cb: (() => void) | null = this.cookieClearCallback;
    if (cb !== null) {
      cb();
    }
  }

  hostRemoveCookie(name: string): void {
    const target: string = name.trim();
    if (target.length === 0) {
      return;
    }
    const kept: string[] = [];
    const items: string[] = this.sourceCookie.split(';');
    for (let i: number = 0; i < items.length; i++) {
      const item: string = items[i].trim();
      if (item.length === 0) {
        continue;
      }
      const eq: number = item.indexOf('=');
      const key: string = eq >= 0 ? item.substring(0, eq).trim() : item;
      if (key !== target) {
        kept.push(item);
      }
    }
    this.sourceCookie = kept.join('; ');
  }

  hostDeviceId(): string {
    return this.deviceId;
  }

  hostUserAgent(): string {
    const ua: string | undefined = this.sourceHeaders.get('User-Agent');
    if (ua !== undefined && ua.length > 0) {
      return ua;
    }
    const uaLower: string | undefined = this.sourceHeaders.get('user-agent');
    return uaLower !== undefined ? uaLower : '';
  }

  hostGetHeaderMap(): string[] {
    const out: string[] = [];
    this.sourceHeaders.forEach((v: string, k: string): void => {
      out.push(`${k}: ${v}`);
    });
    return out;
  }

  // ═══════════ 宿主对象：source.getLoginHeaderMap / cookie.* / cache.* ═══════════

  /**
   * 登录后请求头（上游 `source.getLoginHeaderMap()`）。
   *
   * 上游从 `CacheManager.get("loginHeader_<key>")` 取 JSON 再反序列化成 Map。
   * 本工程还没有源头登录流程，所以通常是空 —— 但**必须返回可 .get() 的 Map**，
   * 书源写 `source.getLoginHeaderMap().get("x-csrftoken")` 才不会炸。
   */
  hostGetLoginHeaderMap(): string[] {
    const raw: string = SourceCacheStore.getRaw(SourceCacheStore.loginHeaderKey(this.sourceVarKey));
    return AnalyzeRule.jsonMapToRows(raw);
  }

  /** 登录信息（上游 `source.getLoginInfoMap()`） */
  hostGetLoginInfoMap(): string[] {
    const raw: string = SourceCacheStore.getRaw(SourceCacheStore.loginInfoKey(this.sourceVarKey));
    return AnalyzeRule.jsonMapToRows(raw);
  }

  /**
   * 写登录后请求头（`source.putLoginHeader(json)`）。
   * 上游还会把里面的 Cookie 灌进 CookieStore，这里照做 —— 否则登录完第一个请求就带不上 cookie。
   */
  hostPutLoginHeader(json: string): void {
    const text: string = json.trim();
    if (text.length === 0) {
      return;
    }
    SourceCacheStore.putRaw(SourceCacheStore.loginHeaderKey(this.sourceVarKey), text);
    const rows: string[] = AnalyzeRule.jsonMapToRows(text);
    for (let i: number = 0; i < rows.length; i++) {
      const row: string = rows[i];
      const sep: number = row.indexOf(':');
      if (sep <= 0) {
        continue;
      }
      const name: string = row.substring(0, sep).trim().toLowerCase();
      if (name === 'cookie') {
        const value: string = row.substring(sep + 1).trim();
        if (value.length > 0 && this.baseUrl.length > 0) {
          this.hostCookieSet(this.baseUrl, value);
        }
      }
    }
  }

  /** 写登录信息（`source.putLoginInfo(json)`） */
  hostPutLoginInfo(json: string): void {
    const text: string = json.trim();
    if (text.length === 0) {
      return;
    }
    SourceCacheStore.putRaw(SourceCacheStore.loginInfoKey(this.sourceVarKey), text);
  }

  /** 把 `{"k":"v"}` 形态的 JSON 转成 "k: v" 行；畸形/空串返回空数组 */
  private static jsonMapToRows(raw: string): string[] {
    const out: string[] = [];
    const text: string = raw.trim();
    if (text.length === 0 || text.charAt(0) !== '{') {
      return out;
    }
    try {
      const obj: ESObject = JSON.parse(text) as ESObject;
      const rec: Record<string, ESObject> = obj as Record<string, ESObject>;
      for (const k of Object.keys(rec)) {
        const v: ESObject = rec[k];
        out.push(`${k}: ${v === null || v === undefined ? '' : String(v)}`);
      }
    } catch (e) {
      // 畸形 JSON 当没有
    }
    return out;
  }

  /** `cookie.getKey(url, name)`：取指定域名下的单个 cookie 值 */
  hostCookieGetKey(url: string, name: string): string {
    const target: string = name.trim();
    if (url.trim().length === 0 || target.length === 0) {
      return '';
    }
    try {
      const map: Map<string, string> = CookieStore.cookieToMap(CookieStore.getCookieSync(url));
      const v: string | undefined = map.get(target);
      return v === undefined ? '' : v;
    } catch (e) {
      return '';
    }
  }

  /** `cookie.setCookie(url, value)` */
  hostCookieSet(url: string, value: string): void {
    if (url.trim().length === 0 || value.trim().length === 0) {
      return;
    }
    try {
      CookieStore.setSessionCookie(url, value);
    } catch (e) {
      // Cookie 存储未初始化（如单元测试环境）：静默降级
    }
  }

  /** `cookie.removeCookie(url, name)`：读改写，从当前 cookie 串里摘掉这一项 */
  hostCookieRemove(url: string, name: string): void {
    const target: string = name.trim();
    if (url.trim().length === 0 || target.length === 0) {
      return;
    }
    try {
      const map: Map<string, string> = CookieStore.cookieToMap(CookieStore.getCookieSync(url));
      if (!map.has(target)) {
        return;
      }
      map.delete(target);
      CookieStore.setSessionCookie(url, CookieStore.mapToCookie(map));
    } catch (e) {
      // 同上
    }
  }

  hostCacheGet(key: string): string {
    return SourceCacheStore.get(this.sourceVarKey, key);
  }

  hostCachePut(key: string, value: string): void {
    SourceCacheStore.put(this.sourceVarKey, key, value);
  }

  hostCacheDelete(key: string): void {
    SourceCacheStore.delete(this.sourceVarKey, key);
  }

  /** `cache.getFile(key)`：二进制缓存按 base64 存同一张表 */
  hostCacheGetFile(key: string): string {
    return SourceCacheStore.get(this.sourceVarKey, key);
  }

  hostCachePutFile(key: string, base64: string): void {
    SourceCacheStore.put(this.sourceVarKey, key, base64);
  }

  hostInitUrl(url: string): void {
    const target: string = url.trim();
    if (target.length > 0) {
      this.baseUrl = target;
    }
  }

  /**
   * 打开前台浏览器让用户登录（`java.startBrowser`）。
   *
   * 走 `BrowserLauncher` 注入而不是直接 import router —— 规则层不能依赖 ArkUI
   * （否则一批只测规则解析的单测会因为 `Cannot find module '@kit.ArkUI'` 全红，
   * 后台任务里也没法加载规则引擎）。UI 层在应用启动时注册实现。
   */
  hostOpenBrowser(url: string, title: string): void {
    if (url === null || url === undefined || url.length === 0) {
      return;
    }
    const title2: string = (title === null || title === undefined) ? '' : title;
    if (!BrowserLauncher.open(url, title2)) {
      this.warn('书源要打开登录页，但当前没有注册浏览器入口（BrowserLauncher 未初始化）');
    }
  }

  /**
   * 刷新请求：同步 JS 里没法真的弹 UI，这里记录下来交给上层在下一次渲染时处理。
   * 不抛错 —— 上游这些方法在无 UI 上下文时也只是无操作。
   */
  hostRequestRefresh(kind: string): string {
    if (this.pendingRefreshes.indexOf(kind) < 0) {
      this.pendingRefreshes.push(kind);
    }
    // `java.refreshExplore()` 在上游是**立即生效**的：清掉该源的发现分类缓存，
    // 使下一次进发现页重新跑 exploreUrl（上游 BaseSource.clearExploreKindsCache）。
    // 它不需要上层配合，所以不放进 pendingRefreshes 等消费。
    if (kind === 'explore' && this.sourceVarKey.length > 0) {
      try {
        clearExploreKindsCache(this.sourceVarKey);
      } catch (e) {
        // 缓存清理失败不影响脚本
      }
    }
    return '';
  }

  get(key: string): string {
    if (key === null || key === undefined || key.length === 0) {
      return '';
    }
    const local: string | undefined = this.variables.get(key);
    if (local !== undefined && local.length > 0) {
      return local;
    }
    const store: RuleVariableStore | null = this.variableStore;
    if (store !== null) {
      try {
        const value: string = store.getVariable(key);
        if (value !== null && value !== undefined && value.length > 0) {
          return value;
        }
      } catch (e) {
        this.warn('变量后端读取失败：' + key);
      }
    }
    return '';
  }

  /** 删变量（本地表） */
  removeVariable(key: string): boolean {
    return this.variables.delete(key);
  }

  /** 变量表快照（调试面板 / JS 绑定用） */
  getVariables(): Map<string, string> {
    const out: Map<string, string> = new Map<string, string>();
    this.variables.forEach((value: string, key: string) => {
      out.set(key, value);
    });
    return out;
  }

  variableCount(): number {
    return this.variables.size;
  }

  // ═════════════ 4) 诊断 ═════════════

  /** 解析过程中攒下的 warning（未注入 JS、规则写错、正则降级……） */
  getWarnings(): string[] {
    const out: string[] = [];
    for (let i = 0; i < this.warnings.length; i++) {
      out.push(this.warnings[i]);
    }
    return out;
  }

  clearWarnings(): void {
    this.warnings = [];
  }

  private warn(message: string): void {
    if (this.warnings.length >= MAX_WARNINGS) {
      return;
    }
    this.warnings.push(this.ruleName.length > 0 ? this.ruleName + ': ' + message : message);
  }

  // ═════════════ 5) JS 求值（注入转发） ═════════════

  /**
   * 执行一段 JS（对应 AnalyzeRule.evalJS）。
   *
   * 绑定表按 Map<string,string> 过桥，固定带：result / baseUrl / title / ruleName，
   * 其余来自变量表。legado 里的 java / cookie / cache / source / book / chapter 是
   * Android 对象，ArkTS 侧无法这样过桥 —— 需要的能力请在上层桥对象里实现。
   *
   * @param jsStr  JS 源码
   * @param result 上一段结果，绑成 JS 的 result（对象会被序列化成 JSON 串）
   * @return 求值结果；未注入 / 抛错一律返回 ''（并记 warning）
   */
  evalJS(jsStr: string, result: ESObject | null = null): string {
    const script: string = (jsStr === null || jsStr === undefined) ? '' : jsStr.trim();
    if (script.length === 0) {
      return '';
    }
    const bridge: JsBridgeLike | null = this.jsBridge;
    if (bridge === null) {
      this.warn('未注入 JsBridgeLike，JS 段已跳过：' + clipText(script));
      return '';
    }
    try {
      const store: Map<string, string> = SourceVariableStore.of(this.sourceVarKey);
      const value: string = bridge.evalJs(script, this.buildJsBindings(result), this, store);
      return (value === null || value === undefined) ? '' : value;
    } catch (e) {
      if (isAsyncPending(e)) {
        throw e as Error;   // 交给重放驱动，不能被降级吞掉
      }
      const err: Error = e as Error;
      this.warn('JS 求值异常（' + err.message + '）：' + clipText(script));
      return '';
    }
  }

  /**
   * 带临时变量的 JS 求值：额外绑定只对这一次调用有效，不写进书源变量表。
   *
   * 为什么需要它：`ruleToc.formatJs`（逐章格式化标题）这类规则要用 `index` / `title` /
   * `gInt` 这些**每章都变**的绑定（上游是每次 new 一份 ScriptBindings）。
   * 用 `put()` 走变量表有两个问题：① 每章都写、每章都落盘 ② 会污染书源变量
   * （书源真有个叫 index 的变量就被覆盖了）。
   *
   * @param extra 额外绑定（会覆盖同名的变量表项）
   */
  evalJSWithVars(jsStr: string, extra: Map<string, string>, result: ESObject | null = null): string {
    const script: string = (jsStr === null || jsStr === undefined) ? '' : jsStr.trim();
    if (script.length === 0) {
      return '';
    }
    const bridge: JsBridgeLike | null = this.jsBridge;
    if (bridge === null) {
      return '';
    }
    try {
      const bindings: Map<string, string> = this.buildJsBindings(result);
      extra.forEach((value: string, key: string): void => {
        bindings.set(key, value);
      });
      const store: Map<string, string> = SourceVariableStore.of(this.sourceVarKey);
      const value: string = bridge.evalJs(script, bindings, this, store);
      return (value === null || value === undefined) ? '' : value;
    } catch (e) {
      const err: Error = e as Error;
      this.warn('JS 求值异常（' + err.message + '）：' + clipText(script));
      return '';
    }
  }

  /**
   * 结构化求值包装：桥接层支持时返回 JSON 文本，不支持返回 null（调用方退回普通求值）。
   */
  private evalJSStructured(jsStr: string, result: ESObject | null): string | null {
    const script: string = (jsStr === null || jsStr === undefined) ? '' : jsStr.trim();
    if (script.length === 0) {
      return null;
    }
    const bridge: JsBridgeLike | null = this.jsBridge;
    if (bridge === null || bridge.evalJsStructured === undefined) {
      return null;
    }
    try {
      const store: Map<string, string> = SourceVariableStore.of(this.sourceVarKey);
      const value: string = bridge.evalJsStructured(script, this.buildJsBindings(result), this, store);
      return (value === null || value === undefined) ? null : value;
    } catch (e) {
      const err: Error = e as Error;
      this.warn('JS 结构化求值异常（' + err.message + '）：' + clipText(script));
      return null;
    }
  }

  /** 书源地址（作共享变量表的 key），由 injectSourceContext 设置 */
  private sourceVarKey: string = '';

  /**
   * JS 作用域里的对象绑定（上游是 Kotlin 对象，这里用 JSON 文本承载）。
   * 缺省给空对象 —— 书源写 `book.kind` 时至少不会因 book 未定义而整段抛错。
   */
  private jsSourceJson: string = '{}';
  /**
   * `@webJs` 的**预取结果**（snippet 原文 → WebView 求值结果）。
   *
   * 规则求值是同步的，而 `@webJs` 必须等后台 WebView 跑完，所以由调用方（各解析流程）
   * 在解析前用 `WebJsPrefetch` 预取好塞进来；这里只做查表。
   * 没有预取到的脚本退回同步求值（DOM-free 脚本仍然能跑），依赖 document/window 的会返回空并告警。
   */
  private webJsResults: Map<string, string> = new Map<string, string>();
  private jsBookJson: string = '{}';
  private jsChapterJson: string = '{}';

  /** 由业务层或自检注入书源/书籍/章节上下文 */
  setJsObjects(sourceJson: string, bookJson: string, chapterJson: string): void {
    this.jsSourceJson = (sourceJson === null || sourceJson === undefined || sourceJson.length === 0)
      ? '{}' : sourceJson;
    this.jsBookJson = (bookJson === null || bookJson === undefined || bookJson.length === 0)
      ? '{}' : bookJson;
    this.jsChapterJson = (chapterJson === null || chapterJson === undefined || chapterJson.length === 0)
      ? '{}' : chapterJson;
    // source.getKey() 靠这个取书源地址
    if (this.sourceVarKey.length > 0) {
      SourceVariableStore.of(this.sourceVarKey).set('@sourceKey', this.sourceVarKey);
    }
  }

  /**
   * 设置 `@webJs` 预取结果（见 `WebJsPrefetch`）。
   * 传空 Map 等价于"没预取"，`@webJs` 会退回同步求值。
   */
  setWebJsResults(results: Map<string, string>): void {
    this.webJsResults = results === null || results === undefined ? new Map<string, string>() : results;
  }

  /** 已预取到的 `@webJs` 结果（只读视图，测试/诊断用） */
  getWebJsResults(): Map<string, string> {
    return this.webJsResults;
  }

  /**
   * 登记书源地址 —— 共享变量表按它分组。
   *
   * 必须和 AnalyzeUrl 用同一个 key：书源常在 searchUrl 段 put、在 bookList 段 get，
   * 两段分别由 AnalyzeUrl / AnalyzeRule 执行，key 不一致就永远取不到。
   */
  setSourceVarKey(url: string): void {
    this.sourceVarKey = (url === null || url === undefined) ? '' : url.trim();
  }

  /** JS 绑定：变量先放，固定名后放（固定名优先），与 AnalyzeUrl.buildBindings 同序 */
  private buildJsBindings(result: ESObject | null): Map<string, string> {
    const bindings: Map<string, string> = new Map<string, string>();
    this.variables.forEach((value: string, key: string) => {
      bindings.set(key, value);
    });
    bindings.set('baseUrl', this.baseUrl);
    bindings.set('ruleName', this.ruleName);
    bindings.set('result', esText(result));
    bindings.set('src', esText(this.content));
    // 上游 evalJS 的 bindings 里 source/book/chapter 是对象，
    // 书源直接写 source.bookSourceName / book.kind / chapter.title
    bindings.set('source', this.jsSourceJson);
    bindings.set('book', this.jsBookJson);
    bindings.set('chapter', this.jsChapterJson);
    return bindings;
  }

  // ═════════════ 6) splitSourceRule：复合规则 → SourceRule 列表 ═════════════

  /**
   * 剥掉规则最前面的 `-` / `+` 控制符。
   *
   * 上游约定：目录列表规则以 `-` 开头表示倒序、`+` 表示正序，前缀本身不属于规则
   * （由 BookChapterList 剥掉）。但书源工具/作者常把这个控制符直接写在任意规则字段
   * 前面 —— `+@css:.bookbox`、`-$.data.comic_chapter.*`、`-@JSon:$.data.bookList`、
   * `-@js:...`、`+//ul[@class=...]` 都真实存在。这些前缀对 CSS / XPath / JSONPath /
   * JS / 正则来说都不是合法开头，留着会让整条规则求值为空；而搜索、换源、体检等
   * 入口未必各自剥过。统一在分段入口剥一个字符：倒序语义仍由调用方按原文判断，
   * 这里只负责让规则本身可解析。
   *
   * 安全性：合法的 CSS/XPath/JSONPath/JS/正则规则都不会以 `+` 或 `-` 开头
   * （CSS 的 `+` 是相邻兄弟组合符，不能出现在最左端；`-` 只能出现在标识符内部），
   * 所以不会误伤正常规则。
   */
  private static stripOrderPrefix(ruleStr: string): string {
    if (ruleStr.length < 2) {
      return ruleStr;
    }
    const first: string = ruleStr.charAt(0);
    if (first !== '-' && first !== '+') {
      return ruleStr;
    }
    const rest: string = ruleStr.substring(1).trimStart();
    return rest.length > 0 ? rest : ruleStr;
  }

  /**
   * 把一条复合规则拆成规则列表（对应 AnalyzeRule.splitSourceRule）。
   *
   * 拆的是「求值顺序」而不是「选择器」：
   *   `@css:.a@text@js:result.trim()` → [SourceRule(Default), SourceRule(Js)]
   *   `:正文(.*?)</div>$1`            → [SourceRule(Regex)]（mode 由 allInOne 置位）
   *
   * @param allInOne true 时 `:` 开头视为「整条当正则」（上游 allInOne 语义）
   */
  /** 抽走规则里的 `@put:{...}`，返回去掉这些片段的规则串 */
  private absorbPutRules(ruleStr: string): string {
    if (ruleStr.indexOf('@put:') < 0) {
      return ruleStr;
    }
    const stripped: string = SourceRule.splitPutRule(ruleStr, this.putMap);
    // 抽完可能留下多余的分隔符（`.a@put:{k:r}@text` → `.a@text`）
    return stripped.split('@@').join('@');
  }

  /**
   * 把攒下的 `@put` 规则按**当前内容**求值，写进变量表。
   * 三条流水线开头各调一次；没有 @put 时零开销。
   */
  private applyPutRules(): void {
    if (this.putMap.size === 0 || this.putRunning) {
      return;
    }
    this.putRunning = true;
    try {
      this.putRule(this.putMap);
    } finally {
      this.putRunning = false;
    }
  }

  splitSourceRule(ruleStr: string, allInOne: boolean = false): SourceRule[] {
    if (ruleStr === null || ruleStr === undefined || ruleStr.length === 0) {
      return [];
    }
    // 列表/字段规则前导的 `-` / `+` 控制符不属于规则本体（见 stripOrderPrefix）
    ruleStr = AnalyzeRule.stripOrderPrefix(ruleStr);
    // `@put:{...}` 必须在按 `@` 分段**之前**抽走（见 putMap 字段注释）
    ruleStr = this.absorbPutRules(ruleStr);
    const cacheKey: string = (allInOne ? 'A|' : 'N|') + ruleStr;
    const cached: SourceRule[] | undefined = this.ruleCache.get(cacheKey);
    if (cached !== undefined) {
      return cached;
    }
    const ruleList: SourceRule[] = [];
    let mode: RuleMode = RuleMode.Default;
    let start: number = 0;
    // 首字符为 ':' = AllInOne 正则规则（上游只在 getElements/getElement 的 allInOne 路径这么判）。
    // 这里对所有入口统一判：`:正文(.*?)` 这种写法在 getString 场景同样常见，
    // 而合法的 CSS / JSONPath / XPath 都不会以 ':' 开头，所以不会误伤。
    if (ruleStr.startsWith(':')) {
      mode = RuleMode.Regex;
      start = 1;
      if (allInOne) {
        // 上游的 isRegex 是实例级粘性标记：一旦走 allInOne 的正则路径，后续拆分都按 Regex
        this.isRegexMode = true;
      }
    } else if (this.isRegexMode) {
      mode = RuleMode.Regex;
    }
    // ① <js> / @js: 段
    const jsRe: RegExp = new RegExp(JS_PATTERN_SRC, 'gi');
    let m: RegExpExecArray | null = jsRe.exec(ruleStr);
    while (m !== null) {
      if (m.index > start) {
        const head: string = ruleStr.substring(start, m.index).trim();
        if (head.length > 0) {
          ruleList.push(new SourceRule(head, mode, this.isJsonContent, this));
        }
      }
      const fromJsTag: string = m[1] === undefined ? '' : m[1];
      const fromJsPrefix: string = m[2] === undefined ? '' : m[2];
      const script: string = fromJsPrefix.length > 0 ? fromJsPrefix : fromJsTag;
      ruleList.push(new SourceRule(script, RuleMode.Js, this.isJsonContent, this));
      start = m.index + m[0].length;
      if (m[0].length === 0) {
        jsRe.lastIndex = jsRe.lastIndex + 1;
      }
      m = jsRe.exec(ruleStr);
    }
    // ② <webJs> / @webJs: 段（保留解析结果，求值时跳过）
    const webRe: RegExp = new RegExp(WEB_JS_PATTERN_SRC, 'gi');
    m = webRe.exec(ruleStr);
    while (m !== null) {
      if (m.index > start) {
        const head: string = ruleStr.substring(start, m.index).trim();
        if (head.length > 0) {
          ruleList.push(new SourceRule(head, mode, this.isJsonContent, this));
        }
      }
      const fromTag: string = m[1] === undefined ? '' : m[1];
      const fromPrefix: string = m[2] === undefined ? '' : m[2];
      const script: string = fromPrefix.length > 0 ? fromPrefix : fromTag;
      ruleList.push(new SourceRule(script, RuleMode.WebJs, this.isJsonContent, this));
      start = m.index + m[0].length;
      if (m[0].length === 0) {
        webRe.lastIndex = webRe.lastIndex + 1;
      }
      m = webRe.exec(ruleStr);
    }
    // ③ 尾巴
    if (ruleStr.length > start) {
      const tail: string = ruleStr.substring(start).trim();
      if (tail.length > 0) {
        ruleList.push(new SourceRule(tail, mode, this.isJsonContent, this));
      }
    }
    if (this.ruleCache.size >= RULE_CACHE_LIMIT) {
      this.ruleCache.clear();
    }
    this.ruleCache.set(cacheKey, ruleList);
    return ruleList;
  }

  /** 清空规则缓存（书源热更新后调用） */
  clearRuleCache(): void {
    this.ruleCache.clear();
  }

  /** 内容变了就要把「跟内容绑定」的缓存全清掉 */
  private resetContentCaches(): void {
    this.htmlRootKey = '';
    this.htmlRoot = null;
    this.jsonRootKey = '';
    this.jsonRoot = null;
    this.isRegexMode = false;
    this.ruleCache.clear();
  }

  // ═════════════ 7) getString / getStringList ═════════════

  /**
   * 取单值（对应 AnalyzeRule.getString(rule, mContent)）。
   * 含 `&` 时自动反转义（与上游 `unescape = true` 一致）。
   */
  /**
   * 异步求值入口：支持 `java.webView` / `startBrowserAwait` 这类"求值中途要等"的规则。
   *
   * 实现是**重放**（不是把解释器改成生成器，理由见 `rule/js/interp/JsAsyncOp.ets`）：
   *   round 1：同步求值 → 碰到 webView 抛 `JsAsyncPendingError` → 驱动层 await 真正执行
   *            → 结果进缓存 → **整段规则从头再来**
   *   round 2：同样的调用命中缓存直接返回，继续往下……
   * 最多重放 `maxRounds` 轮；超了说明规则自己有问题（同一调用反复产生新 key），
   * 报错而不是死循环。规则里没有异步调用时，行为与 `getString` 完全一致。
   */
  async getStringAsync(rule: string, mContent: ESObject | null = null): Promise<string> {
    return this.withAsyncReplay<string>((): string => this.getString(rule, mContent));
  }

  /** 异步版 `getStringList`（列表型规则里也可能带 webView） */
  async getStringListAsync(rule: string, mContent: ESObject | null = null): Promise<string[]> {
    return this.withAsyncReplay<string[]>((): string[] => this.getStringList(rule, mContent));
  }

  /**
   * 重放驱动：反复同步求值，直到没有"需要异步"的信号为止。
   * 桥不支持重放（没实现 setReplayCache）时退回同步语义。
   */
  private async withAsyncReplay<T>(run: () => T, maxRounds: number = 8): Promise<T> {
    const bridge: JsBridgeLike | null = this.jsBridge;
    if (bridge === null || bridge.setReplayCache === undefined) {
      return run();
    }
    const cache: JsAsyncCache = new JsAsyncCache();
    for (let round: number = 0; round < maxRounds; round++) {
      bridge.setReplayCache(cache);
      try {
        return run();
      } catch (raw) {
        if (!isAsyncPending(raw)) {
          throw raw as Error;
        }
        const pending: JsAsyncPendingError = raw as JsAsyncPendingError;
        const value: string = await AnalyzeRule.resolveAsyncOp(pending.op, this);
        // 解析失败也写缓存（空串），否则同一个操作会被无限重放
        cache.put(pending.op.key, value);
      } finally {
        bridge.setReplayCache(null);
      }
    }
    this.warn(`规则里有超过 ${maxRounds} 个异步调用，已放弃（可能存在死循环）`);
    return run();
  }

  /**
   * 真正执行一个异步操作：委托给应用层注册的解析器
   * （规则层不 import WebView，见 `AsyncOpHost` 的说明）。
   */
  private static async resolveAsyncOp(op: JsAsyncOp, rule: AnalyzeRule): Promise<string> {
    const resolver: AsyncOpResolver | null = AsyncOpRegistry.get();
    if (resolver === null) {
      rule.warn(`规则需要 ${op.kind}，但没有注册异步解析器（AsyncOpRegistry 未初始化）`);
      return '';
    }
    try {
      return await resolver.resolve(op);
    } catch (raw) {
      rule.warn(`${op.kind} 执行失败：` + `${raw}`);
      return '';
    }
  }

  getString(rule: string, mContent: ESObject | null = null): string {
    return this.applyTextDecoder(this.runString(this.splitSourceRule(rule), mContent, true));
  }

  /** 取单值但不反转义（对应上游 `getString(rule, unescape = false)`；ArkTS 不能重载） */
  getStringUnescaped(rule: string, mContent: ESObject | null = null): string {
    return this.applyTextDecoder(this.runString(this.splitSourceRule(rule), mContent, false));
  }

  /** 可选正文解码钩子；未注入/null 时零开销，钩子抛错时原样返回（降级不中断主链） */
  private applyTextDecoder(text: string): string {
    const decoder: ((text: string) => string) | null = this.textDecoder;
    if (decoder === null || text.length === 0) {
      return text;
    }
    try {
      return decoder(text);
    } catch (e) {
      return text;
    }
  }

  /**
   * 取单值并补全成绝对 URL（对应上游 `getString(rule, isUrl = true)`）。
   * 规则没取到值时不返回空串，而是回退到 baseUrl（书源里"没写就沿用当前页"的惯例）。
   */
  getStringAsUrl(rule: string, mContent: ESObject | null = null): string {
    const text: string = this.getString(rule, mContent).trim();
    if (text.length === 0) {
      return this.baseUrl;
    }
    return this.getAbsoluteUrl(text);
  }

  /**
   * 取多值（对应 AnalyzeRule.getStringList）。
   * 结果若是单个字符串则按 `\n` 拆行（上游 `result.split("\n")`）。
   */
  getStringList(rule: string, mContent: ESObject | null = null): string[] {
    const result: ESObject = this.runList(this.splitSourceRule(rule), mContent);
    const texts: string[] = AnalyzeRule.listToText(result);
    const decoder: ((text: string) => string) | null = this.textDecoder;
    if (decoder === null) {
      return texts;
    }
    // 与 getString 同一钩子；逐项 try/catch，单项失败不影响其他项
    for (let i = 0; i < texts.length; i++) {
      texts[i] = this.applyTextDecoder(texts[i]);
    }
    return texts;
  }

  /**
   * 取节点集（对应 AnalyzeRule.getElements）。
   * 元素类型随模式而变：CSS/XPath → HtmlNode，Json → 对象，Regex → string[]，Js → 求值结果。
   * 需要 HtmlNode 时用 getHtmlNodes() 过滤。
   */
  getElements(rule: string, mContent: ESObject | null = null): ESObject[] {
    const result: ESObject = this.runNodes(this.splitSourceRule(rule, true), mContent);
    return AnalyzeRule.listToEs(result);
  }

  /** 取单个节点（对应 AnalyzeRule.getElement）：节点集里的第一个，或 JSON 单对象 */
  getElement(rule: string, mContent: ESObject | null = null): ESObject {
    const nodes: ESObject[] = this.getElements(rule, mContent);
    if (nodes.length === 0) {
      return null;
    }
    return nodes[0];
  }

  /** 只要 HtmlNode 的便捷入口（CSS / XPath 规则用；其他类型自动过滤掉） */
  getHtmlNodes(rule: string, mContent: ESObject | null = null): HtmlNode[] {
    const list: ESObject[] = this.getElements(rule, mContent);
    const out: HtmlNode[] = [];
    for (let i = 0; i < list.length; i++) {
      const item: ESObject = list[i];
      if (item instanceof HtmlNode) {
        out.push(item as HtmlNode);
      }
    }
    return out;
  }

  // ═════════════ 8) 三条求值流水线 ═════════════

  /** 单值流水线 */
  private runString(ruleList: SourceRule[], mContent: ESObject | null, unescape: boolean): string {
    this.applyPutRules();
    let result: ESObject = (mContent === null || mContent === undefined) ? this.content : mContent;
    if (result === null || result === undefined || ruleList.length === 0) {
      return '';
    }
    // ① 内容是「纯对象」（JS 产出的对象 / JSON 单对象）**且只有一段规则**：按键值直取。
    // ⚠ 多段规则绝不能在这里短路：搜索源的 bookUrl 常用
    //   `$.bid\n<js>1100000000+parseInt(result)</js>\nhttps://x.com/intro?bookid={{result}}`
    //   这种「JSON 取值 → JS 变换 → URL 模板」链。旧实现只要是纯对象就只跑首段直接
    //   return，导致 bookUrl 只剩 bid（如 "468914"）被 getAbsoluteUrl 拼成搜索页域名下的
    //   相对地址——正是「搜得到、详情 502」的根因（松鹤阅读源真机复现）。
    //   多段必须落到下面 ② 的逐段流水线，让上一段 result 传给下一段。
    if (isPlainObjectValue(result) && ruleList.length === 1) {
      const first: SourceRule = ruleList[0];
      this.putRule(first.putMap);
      first.makeUpRule(result);
      if (first.mode === RuleMode.Js) {
        result = this.evalJS(first.rule, result);
      } else if (first.mode === RuleMode.Json) {
        result = this.jsonString(result, first.rule);
      } else if (first.getParamSize() > 1) {
        // 规则里带 {{}} / @get:
        result = first.rule;
      } else if (first.mode === RuleMode.Get) {
        result = this.get(first.rule);
      } else {
        // 键值直接访问（对应上游 `result[sourceRule.rule]?.toString()`）
        result = this.directKey(result, first.rule);
      }
      if (first.replaceRegex.length > 0 && result !== null && result !== undefined) {
        result = this.applyReplace(esText(result), first);
      }
      return this.finishString(result, unescape);
    }
    // ② 通用路径：逐段求值
    for (let i = 0; i < ruleList.length; i++) {
      const sr: SourceRule = ruleList[i];
      this.putRule(sr.putMap);
      sr.makeUpRule(result);
      if (result === null || result === undefined) {
        break;
      }
      if (sr.rule.length > 0 || sr.replaceRegex.length === 0) {
        result = this.evalString(sr.mode, sr.rule, result, sr.isSubstituted());
      }
      if (sr.replaceRegex.length > 0 && result !== null && result !== undefined) {
        result = this.applyReplace(esText(result), sr);
      }
    }
    return this.finishString(result, unescape);
  }

  /** 多值流水线 */
  private runList(ruleList: SourceRule[], mContent: ESObject | null): ESObject {
    this.applyPutRules();
    let result: ESObject = (mContent === null || mContent === undefined) ? this.content : mContent;
    if (result === null || result === undefined || ruleList.length === 0) {
      return null;
    }
    if (isPlainObjectValue(result)) {
      const first: SourceRule = ruleList[0];
      this.putRule(first.putMap);
      first.makeUpRule(result);
      if (first.mode === RuleMode.Js) {
        result = this.evalJS(first.rule, result);
      } else if (first.mode === RuleMode.Json) {
        result = toEsList(this.jsonStringList(result, first.rule));
      } else if (first.getParamSize() > 1) {
        result = first.rule;
      } else if (first.mode === RuleMode.Get) {
        result = this.get(first.rule);
      } else {
        result = this.directKey(result, first.rule);
      }
      if (first.replaceRegex.length > 0 && result !== null && result !== undefined) {
        result = this.applyReplaceToList(result, first);
      }
      return result;
    }
    for (let i = 0; i < ruleList.length; i++) {
      const sr: SourceRule = ruleList[i];
      this.putRule(sr.putMap);
      sr.makeUpRule(result);
      if (result === null || result === undefined) {
        break;
      }
      if (sr.rule.length > 0) {
        result = toEsList(this.evalStringList(sr.mode, sr.rule, result, sr.isSubstituted()));
      }
      if (sr.replaceRegex.length > 0 && result !== null && result !== undefined) {
        result = this.applyReplaceToList(result, sr);
      }
    }
    return result;
  }

  /** 节点集流水线 */
  private runNodes(ruleList: SourceRule[], mContent: ESObject | null): ESObject {
    this.applyPutRules();
    let result: ESObject = (mContent === null || mContent === undefined) ? this.content : mContent;
    if (result === null || result === undefined || ruleList.length === 0) {
      return null;
    }
    for (let i = 0; i < ruleList.length; i++) {
      const sr: SourceRule = ruleList[i];
      this.putRule(sr.putMap);
      sr.makeUpRule(result);
      if (result === null || result === undefined) {
        break;
      }
      result = this.evalNodeList(sr.mode, sr.rule, result);
      if (sr.replaceRegex.length > 0 && result !== null && result !== undefined) {
        result = this.applyReplaceToList(result, sr);
      }
    }
    return result;
  }

  /** 收尾：转字符串 + 可选反转义 */
  private finishString(result: ESObject, unescape: boolean): string {
    const text: string = esText(result);
    if (unescape && text.indexOf('&') >= 0) {
      return decodeHtmlEntities(text);
    }
    return text;
  }

  /** 对象键值直接访问 */
  private directKey(obj: ESObject, key: string): ESObject {
    const name: string = key.trim();
    if (name.length === 0) {
      return null;
    }
    const rec: Record<string, ESObject> = obj as Record<string, ESObject>;
    const value: ESObject = rec[name];
    return value === undefined ? null : value;
  }

  /** `@put` 里攒的变量：键 → 按规则求值后的值（对应上游 putRule） */
  private putRule(putMap: Map<string, string>): void {
    if (putMap.size === 0) {
      return;
    }
    putMap.forEach((rule: string, key: string) => {
      this.put(key, this.getString(rule, null));
    });
  }

  // ── 8.1 按模式求值：单值 ──

  private evalString(mode: RuleMode, rule: string, content: ESObject,
                     substituted: boolean = false): ESObject {
    if (mode === RuleMode.Js) {
      return this.evalJS(rule, content);
    }
    if (mode === RuleMode.Json) {
      return this.jsonString(content, rule);
    }
    if (mode === RuleMode.XPath) {
      return this.xpathString(content, rule);
    }
    if (mode === RuleMode.Get) {
      return this.get(rule);
    }
    if (mode === RuleMode.WebJs) {
      return this.evalWebJsString(rule, content);
    }
    if (mode === RuleMode.Regex) {
      if (substituted) {
        // `:规则$1` 的常态：makeUpRule 已把分组换进规则，此时的 rule 就是结果文本
        return rule;
      }
      // 分组没替换成功（上一次结果不是数组）：兜底跑一次正则链，取首个非空分组
      const groups: string[] | null = RegexRule.getElement(esText(content),
        RegexRule.splitChain(AnalyzeRule.stripAllInOne(rule)), 0);
      if (groups === null) {
        return '';
      }
      for (let i = 1; i < groups.length; i++) {
        if (groups[i].length > 0) {
          return groups[i];
        }
      }
      return groups.length > 0 ? groups[0] : '';
    }
    return this.evalCssString(rule, content);
  }

  /**
   * CSS（Default 模式）单值求值：先按 `&&` / `||` / `%%` 分段。
   *
   * 为什么分段放在这一层：上游 `SourceRule.elementsRule` 是**每段**各自解析的，所以
   * `@css:.a@text||@css:.b@text` 这种「每段都带前缀」的写法（工具生成的书源普遍如此）
   * 上游能跑。本工程原先只在 CSS 引擎内部切 `||`，第二段带着 `@css:` 前缀被当选择器，
   * 整条规则直接空。放到这里后每段递归走完整管线，前缀 / `@js:` / `##` 替换都按段处理。
   *
   * 只对 Default 模式分段：`@js:` 里的 `&&` / `||` 是 JS 运算符，绝不能切。
   */
  private evalCssString(rule: string, content: ESObject): string {
    const split: RuleSplitResult = RuleSplitter.splitElements(rule);
    if (split.size() <= 1) {
      return this.cssString(content, rule);
    }
    const combiner: RuleCombiner = split.combiner();
    const parts: string[] = [];
    for (let i = 0; i < split.rules.length; i++) {
      const seg: string = split.rules[i].trim();
      if (seg.length === 0) {
        continue;
      }
      const temp: string = this.getString(seg, content);
      if (temp.length > 0) {
        parts.push(temp);
        if (combiner === RuleCombiner.OR) {
          break;
        }
      }
    }
    return parts.join('\n');
  }

  /**
   * `@webJs` 的尽力求值。
   *
   * 上游把 webJs 脚本丢进 BackstageWebView：真 WebView 载入 baseUrl + 页面 HTML，
   * 后台线程 runBlocking 跑脚本，result 以 JSON 变量传进去
   * （AnalyzeRule.getWebJsResult → BackstageWebView）。鸿蒙这边 AnalyzeRule 是**同步**
   * 调用链，接不了异步 WebView，所以不能照搬。
   *
   * 但相当一部分 @webJs 脚本根本不碰 DOM —— 书源作者只是借这个槽位跑 JS、
   * 用 java.* 助手或者纯字符串处理（`result.match(...)`、`result.split(...)`）。
   * 这类在同步解释器里能跑出**和上游一致**的结果，白捡。
   *
   * 用到 document / window 的脚本会在解释器里抛错，evalJS 内部已 catch 并记 warning，
   * 这里返回空值 —— 与改动前行为相同，只是原因写得更准确。
   *
   * 刻意不伪造 DOM：假 document 返回的值会让书源"看起来成功"却抓到错内容，
   * 那比空值更难排查。
   */
  private evalWebJsString(rule: string, content: ESObject): string {
    const text: string = (rule === null || rule === undefined) ? '' : `${rule}`.trim();
    if (text.length === 0) {
      return '';
    }
    // ① 预取结果优先：解析前由 WebJsPrefetch 用后台 WebView 跑过
    const prefetched: string | undefined = this.webJsResults.get(text);
    if (prefetched !== undefined) {
      return prefetched;
    }
    // ② 没预取：退回同步求值 —— DOM-free 的脚本（纯字符串/正则处理）照样能跑
    const out: string = this.evalJS(text, content);
    if (out.length === 0) {
      this.warn('@webJs 没有预取结果，同步解释器也跑不出值（脚本依赖 document/window）：'
        + clipText(text));
    }
    return out;
  }

  /**
   * `@webJs` 的多值版本。
   *
   * 上游对 webJs 的列表结果是 `GSON.fromJsonArray<String>(...)` 再取，
   * 也就是说脚本应当返回 JSON 数组文本；不是 JSON 数组时按行拆（与 @js 同款兜底）。
   */
  private evalWebJsStringList(rule: string, content: ESObject): string[] {
    const raw: string = this.evalWebJsString(rule, content);
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      return [];
    }
    if (trimmed.startsWith('[')) {
      try {
        const parsed: ESObject = JSON.parse(trimmed);
        if (Array.isArray(parsed)) {
          const out: string[] = [];
          const list: ESObject[] = parsed as ESObject[];
          for (let i = 0; i < list.length; i++) {
            const item: ESObject = list[i];
            if (item === null || item === undefined) {
              continue;
            }
            out.push(`${item}`);
          }
          return out;
        }
      } catch (e) {
        // 不是合法 JSON 数组：当普通文本按行拆（下面统一处理）
      }
    }
    return AnalyzeRule.splitLines(raw);
  }

  // ── 8.2 按模式求值：多值 ──

  private evalStringList(mode: RuleMode, rule: string, content: ESObject,
                         substituted: boolean = false): string[] {
    if (mode === RuleMode.Js) {
      return AnalyzeRule.splitLines(this.evalJS(rule, content));
    }
    if (mode === RuleMode.Json) {
      return this.jsonStringList(content, rule);
    }
    if (mode === RuleMode.XPath) {
      return this.xpathStringList(content, rule);
    }
    if (mode === RuleMode.Get) {
      const value: string = this.get(rule);
      const out: string[] = [];
      if (value.length > 0) {
        out.push(value);
      }
      return out;
    }
    if (mode === RuleMode.WebJs) {
      return this.evalWebJsStringList(rule, content);
    }
    if (mode === RuleMode.Regex) {
      if (substituted) {
        // 分组已换进规则：规则文本本身就是结果（上游 `else -> rule` 之后按行拆）
        return AnalyzeRule.splitLines(rule);
      }
      const rows: string[][] = RegexRule.getElements(esText(content),
        RegexRule.splitChain(AnalyzeRule.stripAllInOne(rule)), 0);
      const out: string[] = [];
      for (let i = 0; i < rows.length; i++) {
        const row: string[] = rows[i];
        let picked: string = '';
        for (let g = 1; g < row.length; g++) {
          if (row[g].length > 0) {
            picked = row[g];
            break;
          }
        }
        if (picked.length === 0 && row.length > 0) {
          picked = row[0];
        }
        if (picked.length > 0) {
          out.push(picked);
        }
      }
      return out;
    }
    return this.evalCssStringList(rule, content);
  }

  /**
   * CSS 多值求值：与 evalCssString 同一套 `&&` / `||` / `%%` 分段规则。
   * `||` 取首个非空组、`%%` 逐下标交错、`&&` 顺序拼接（对齐上游 RuleSplitResult.combine）。
   */
  private evalCssStringList(rule: string, content: ESObject): string[] {
    const split: RuleSplitResult = RuleSplitter.splitElements(rule);
    if (split.size() <= 1) {
      return this.cssStringList(content, rule);
    }
    const groups: string[][] = [];
    for (let i = 0; i < split.rules.length; i++) {
      const seg: string = split.rules[i].trim();
      if (seg.length === 0) {
        continue;
      }
      const temp: string[] = this.getStringList(seg, content);
      if (temp.length > 0) {
        groups.push(temp);
      }
    }
    return AnalyzeRule.combineStringGroups(split.combiner(), groups);
  }

  /** 字符串组按组合语义合并（OR 取首组 / MERGE 逐下标交错 / AND 顺序拼接） */
  private static combineStringGroups(combiner: RuleCombiner, groups: string[][]): string[] {
    const out: string[] = [];
    if (groups.length === 0) {
      return out;
    }
    if (combiner === RuleCombiner.OR) {
      AnalyzeRule.appendAll(out, groups[0]);
      return out;
    }
    if (combiner === RuleCombiner.MERGE) {
      for (let i = 0; i < groups[0].length; i++) {
        for (let g = 0; g < groups.length; g++) {
          if (i < groups[g].length) {
            out.push(groups[g][i]);
          }
        }
      }
      return out;
    }
    for (let g = 0; g < groups.length; g++) {
      AnalyzeRule.appendAll(out, groups[g]);
    }
    return out;
  }

  // ── 8.3 按模式求值：节点集 ──

  private evalNodeList(mode: RuleMode, rule: string, content: ESObject): ESObject {
    if (mode === RuleMode.Regex) {
      const rows: string[][] = RegexRule.getElements(esText(content),
        RegexRule.splitChain(AnalyzeRule.stripAllInOne(rule)), 0);
      const out: ESObject[] = [];
      for (let i = 0; i < rows.length; i++) {
        out.push(toEsList(rows[i]));
      }
      return out;
    }
    if (mode === RuleMode.Js) {
      // 优先走结构化通道：<js> 块常把列表重组成对象数组返回，
      // 普通求值会按 JS 语义变成 "[object Object],[object Object]"（数据全丢）。
      const structured: string | null = this.evalJSStructured(rule, content);
      if (structured !== null) {
        const trimmed: string = structured.trim();
        if (trimmed.length > 1 && trimmed.charAt(0) === '[') {
          try {
            const parsed: ESObject = JSON.parse(trimmed);
            if (Array.isArray(parsed)) {
              const arr: ESObject[] = parsed as ESObject[];
              const out: ESObject[] = [];
              for (let i = 0; i < arr.length; i++) {
                out.push(arr[i]);
              }
              return out;
            }
          } catch (e) {
            // 不是 JSON 数组，落到下面的行切分
          }
        }
        return toEsList(AnalyzeRule.splitLines(structured));
      }
      const value: string = this.evalJS(rule, content);
      return toEsList(AnalyzeRule.splitLines(value));
    }
    if (mode === RuleMode.Json) {
      return this.jsonList(content, rule);
    }
    if (mode === RuleMode.XPath) {
      return this.xpathNodes(content, rule);
    }
    if (mode === RuleMode.Get) {
      const value: string = this.get(rule);
      const out: ESObject[] = [];
      if (value.length > 0) {
        out.push(value);
      }
      return out;
    }
    if (mode === RuleMode.WebJs) {
      // 这里上游拿到的是 JSON 对象再转成节点树，鸿蒙侧没有 WebView 也就没有真实节点，
      // 用 JSON 硬造 HtmlNode 会让后续 @css/@xpath 在假节点上跑出静默错值 —— 宁可空。
      this.warn('@webJs 的节点模式需要后台 WebView（本工程未实现），已跳过：' + clipText(rule));
      return [];
    }
    return AnalyzeRule.nodesToEs(this.cssNodeList(content, rule));
  }

  // ═════════════ 9) 正则替换（`##` 语义） ═════════════

  /** 单值替换：复用 RegexRuleRunner（带耗时守卫，正则爆炸时降级为原文） */
  private applyReplace(text: string, sr: SourceRule): string {
    if (text.length === 0 || sr.replaceRegex.length === 0) {
      return text;
    }
    const rule: RegexReplaceRule = new RegexReplaceRule();
    rule.query = sr.rule;
    rule.match = sr.replaceRegex;
    rule.replacement = sr.replacement;
    rule.replaceFirst = sr.replaceFirst;
    rule.raw = sr.rule + RULE_SECTION_SEP + sr.replaceRegex + RULE_SECTION_SEP + sr.replacement;
    // 守卫键必须覆盖整条 `##` 规则，而不是只有 `##` 之前的查询串：
    // 同一查询串下常有多条不同的 `##` 替换（`id.c@html##<br>` / `id.c@html##风险正则`），
    // 共用键会让一条被判高风险/失败的规则把同查询串的其它正常替换连带停用。
    const guardKey: string = 'analyze:' + sr.rule + RULE_SECTION_SEP + sr.replaceRegex
      + RULE_SECTION_SEP + sr.replacement + (sr.replaceFirst ? RULE_SECTION_SEP + 'first' : '');
    try {
      const outcome: RegexOutcome = this.replaceRunner.applyReplace(text, rule, guardKey);
      if (outcome.ok) {
        return outcome.value;
      }
      if (outcome.degraded) {
        this.warn('正则替换已降级（保留原文）：' + clipText(sr.replaceRegex) + ' / ' + outcome.error);
      }
      return text;
    } catch (e) {
      const err: Error = e as Error;
      this.warn('正则替换失败（保留原文）：' + err.message);
      return text;
    }
  }

  /** 多值替换：列表逐项替换，单值按单值处理 */
  private applyReplaceToList(result: ESObject, sr: SourceRule): ESObject {
    if (!Array.isArray(result)) {
      return this.applyReplace(esText(result), sr);
    }
    const arr: ESObject[] = result as ESObject[];
    const out: ESObject[] = [];
    for (let i = 0; i < arr.length; i++) {
      out.push(this.applyReplace(esText(arr[i]), sr));
    }
    return out;
  }

  // ═════════════ 10) HTML / CSS 层（AnalyzeByJSoup） ═════════════

  /** 内容 → HTML 根列表（字符串按当前 baseUrl 解析；数组逐个解析） */
  private asHtmlRoots(content: ESObject): HtmlNode[] {
    const out: HtmlNode[] = [];
    if (content === null || content === undefined) {
      return out;
    }
    if (content instanceof HtmlNode) {
      out.push(content as HtmlNode);
      return out;
    }
    if (Array.isArray(content)) {
      const arr: ESObject[] = content as ESObject[];
      for (let i = 0; i < arr.length; i++) {
        const item: ESObject = arr[i];
        if (item instanceof HtmlNode) {
          out.push(item as HtmlNode);
        }
      }
      return out;
    }
    const text: string = esText(content);
    if (text.length === 0) {
      return out;
    }
    if (this.htmlRoot !== null && this.htmlRootKey === text) {
      out.push(this.htmlRoot);
      return out;
    }
    const parsed: HtmlNode = HtmlParser.parseAuto(text, this.baseUrl);
    this.htmlRootKey = text;
    this.htmlRoot = parsed;
    out.push(parsed);
    return out;
  }

  /** 内容 → CSS 单值（AnalyzeByJSoup.getString：多值用 `\n` 连接） */
  private cssString(content: ESObject, ruleStr: string): string {
    const list: string[] = this.cssStringList(content, ruleStr);
    if (list.length === 0) {
      return '';
    }
    if (list.length === 1) {
      return list[0];
    }
    return list.join('\n');
  }

  /** CSS 多值（AnalyzeByJSoup.getStringList） */
  private cssStringList(content: ESObject, ruleStr: string): string[] {
    const out: string[] = [];
    if (ruleStr.length === 0) {
      return out;
    }
    const roots: HtmlNode[] = this.asHtmlRoots(content);
    if (roots.length === 0) {
      return out;
    }
    const htmlRule: HtmlRule = new HtmlRule(ruleStr);
    if (htmlRule.elementsRule.length === 0) {
      // 没有规则段 → 整篇文本（上游 `textS.add(element.data() ?: "")`）
      for (let i = 0; i < roots.length; i++) {
        out.push(roots[i].data());
      }
      return out;
    }
    const split: RuleSplitResult = RuleSplitter.splitElements(htmlRule.elementsRule);
    const perRule: string[][] = [];
    for (let i = 0; i < split.rules.length; i++) {
      const seg: string = split.rules[i].trim();
      const group: string[] = [];
      if (seg.length > 0) {
        for (let r = 0; r < roots.length; r++) {
          if (htmlRule.isCss) {
            // `@CSS:`：整段是选择器，末尾 `@字段` 只切"取什么"
            const at: number = seg.lastIndexOf('@');
            const query: string = at < 0 ? seg : seg.substring(0, at);
            // 没写 @字段 时按 @text 处理（上游此处会越界，见文件头差异 6）
            const lastRule: string = at < 0 ? 'text' : seg.substring(at + 1);
            const nodes: HtmlNode[] = this.selectCss(roots[r], query);
            AnalyzeRule.appendAll(group, this.resultLast(nodes, lastRule));
          } else {
            AnalyzeRule.appendAll(group, this.cssChainString(roots[r], seg));
          }
        }
      }
      perRule.push(group);
    }
    return split.combine(perRule);
  }

  /**
   * 单段规则里的「裸词」判定：命中则按**字段/属性**处理（对齐 legado 的
   * `getResultList` 单段语义），否则仍按选择器处理。
   *
   * 裸词 = 已知字段名，或者不含任何选择器语法字符的纯标识符
   * （`href` / `src` / `onclick` / `data-original` 这类属性名都落在这里）。
   */
  private static isBareFieldToken(seg: string): boolean {
    if (seg.length === 0) {
      return false;
    }
    if (AnalyzeRule.BARE_FIELD_NAMES.indexOf(seg) >= 0) {
      return true;
    }
    // 含选择器语法字符 → 是选择器
    const selChars: string = '.#[:>~+,()=*^$|';
    for (let i = 0; i < selChars.length; i++) {
      if (seg.indexOf(selChars.charAt(i)) >= 0) {
        return false;
      }
    }
    if (seg.indexOf(' ') >= 0 || seg.indexOf('\t') >= 0 || seg.indexOf('\n') >= 0) {
      return false;
    }
    // 元素集合前缀（`children` 等）不是属性名
    if (seg.startsWith('children')) {
      return false;
    }
    // 纯标识符（字母/下划线开头，允许 - _ 数字）→ 属性名
    return new RegExp('^[A-Za-z_][A-Za-z0-9_-]*$').test(seg);
  }

  /** CSS 节点集（AnalyzeByJSoup.getElements） */
  private cssNodeList(content: ESObject, ruleStr: string): HtmlNode[] {
    const out: HtmlNode[] = [];
    if (ruleStr.length === 0) {
      return out;
    }
    const roots: HtmlNode[] = this.asHtmlRoots(content);
    if (roots.length === 0) {
      return out;
    }
    const htmlRule: HtmlRule = new HtmlRule(ruleStr);
    if (htmlRule.elementsRule.length === 0) {
      return roots;
    }
    const split: RuleSplitResult = RuleSplitter.splitElements(htmlRule.elementsRule);
    const groups: HtmlNode[][] = [];
    for (let i = 0; i < split.rules.length; i++) {
      const seg: string = split.rules[i].trim();
      const group: HtmlNode[] = [];
      if (seg.length > 0) {
        for (let r = 0; r < roots.length; r++) {
          if (htmlRule.isCss) {
            AnalyzeRule.appendNodes(group, this.selectCss(roots[r], seg));
          } else {
            AnalyzeRule.appendNodes(group, this.cssChainNodes(roots[r], seg));
          }
        }
      }
      groups.push(group);
    }
    return AnalyzeRule.combineNodes(split.combiner(), groups);
  }

  /**
   * 按 `@` 切一条元素路径（上游 `RuleAnalyzer(rule).trim(); splitRule("@")`）。
   * 括号没闭合时 RuleAnalyzer 会抛"未平衡"——这种书源错误不该把整本书的解析打断，
   * 这里降级成"这一条规则没取到"，并记 warning 给编辑器面板看。
   */
  private splitPathRule(seg: string): string[] {
    const cursor: RuleAnalyzer = new RuleAnalyzer(seg);
    try {
      cursor.trim();
      return cursor.splitRule(['@']);
    } catch (e) {
      const err: Error = e as Error;
      this.warn('规则括号未闭合（已跳过）：' + clipText(seg) + ' / ' + err.message);
      return [];
    }
  }

  /** `@` 链式串联后取文本（AnalyzeByJSoup.getResultList） */
  private cssChainString(root: HtmlNode, seg: string): string[] {
    const rules: string[] = this.splitPathRule(seg);
    if (rules.length === 0) {
      return [];
    }
    if (rules.length === 1) {
      const only: string = rules[0].trim();
      // 单段规则：**裸词当字段/属性**，不是选择器。
      //
      // legado 的 AnalyzeByJSoup.getResultList 里 `for (i in 0 until last)` ——
      // 只有一段时循环一次都不跑，elements 保持 `[当前元素]`，
      // 然后把这一段交给 getResultLast()：命中 text/textNodes/html/all 走字段分支，
      // 其余走 `element.attr(它)`。所以 `chapterName: text` / `chapterUrl: href`
      // 在 legado 里是「取当前元素的文本 / href」。
      //
      // 我们原来把单段一律当选择器 → 裸 `text` 去选 <text> 标签 → 恒空。
      // 真实语料里这种写法有 2899 处 / 906 个书源（占 23%），
      // 表现为「目录有 1300 章但每章名字都是空的」。
      //
      // 带选择器特征（`.` `#` `[` `:` `>` 空格等）的仍按选择器处理 ——
      // 这比 legado 宽松（legado 会当 attr 取不到），属于超集，不破坏既有书源。
      if (AnalyzeRule.isBareFieldToken(only)) {
        return this.resultLast([root], only);
      }
      // 没有 `@`：整段当"选择器 + 隐含 text"
      return this.resultLast(ElementStep.apply(root, only), 'text');
    }
    const last: number = rules.length - 1;
    let elements: HtmlNode[] = [root];
    for (let i = 0; i < last; i++) {
      const stepRule: string = rules[i].trim();
      const next: HtmlNode[] = [];
      for (let e = 0; e < elements.length; e++) {
        AnalyzeRule.appendNodes(next, ElementStep.apply(elements[e], stepRule));
      }
      elements = next;
      if (elements.length === 0) {
        return [];
      }
    }
    return this.resultLast(elements, rules[last].trim());
  }

  /** `@` 链式串联后取节点 */
  private cssChainNodes(root: HtmlNode, seg: string): HtmlNode[] {
    const rules: string[] = this.splitPathRule(seg);
    let elements: HtmlNode[] = [root];
    for (let i = 0; i < rules.length; i++) {
      const stepRule: string = rules[i].trim();
      if (stepRule.length === 0) {
        continue;
      }
      const next: HtmlNode[] = [];
      for (let e = 0; e < elements.length; e++) {
        AnalyzeRule.appendNodes(next, ElementStep.apply(elements[e], stepRule));
      }
      elements = next;
      if (elements.length === 0) {
        return [];
      }
    }
    return elements;
  }

  /** 选择器求值（异常吞掉并记 warning，书源写错不该崩） */
  private selectCss(root: HtmlNode, query: string): HtmlNode[] {
    const text: string = query.trim();
    if (text.length === 0) {
      return [];
    }
    try {
      const selected = CssSelector.select(root, text);
      return HtmlElements.fromSelectable(selected).toArray();
    } catch (e) {
      const err: Error = e as Error;
      this.warn('CSS 选择器求值失败（' + err.message + '）：' + clipText(text));
      return [];
    }
  }

  /** 一条规则的「最后一个 @ 段」（AnalyzeByJSoup.getResultLast） */
  private resultLast(nodes: HtmlNode[], lastRule: string): string[] {
    const out: string[] = [];
    if (nodes.length === 0) {
      return out;
    }
    const rule: string = lastRule.trim();
    if (rule === 'text') {
      for (let i = 0; i < nodes.length; i++) {
        const text: string = nodes[i].text();
        if (text.length > 0) {
          out.push(text);
        }
      }
      return out;
    }
    if (rule === 'textNodes') {
      for (let i = 0; i < nodes.length; i++) {
        const textNodes: HtmlNode[] = nodes[i].textNodes();
        const parts: string[] = [];
        for (let t = 0; t < textNodes.length; t++) {
          const text: string = textNodes[t].text().trim();
          if (text.length > 0) {
            parts.push(text);
          }
        }
        if (parts.length > 0) {
          out.push(parts.join('\n'));
        }
      }
      return out;
    }
    if (rule === 'ownText') {
      for (let i = 0; i < nodes.length; i++) {
        const text: string = nodes[i].ownText();
        if (text.length > 0) {
          out.push(text);
        }
      }
      return out;
    }
    if (rule === 'html') {
      /**
       * 对齐上游：取 outerHtml 前先剔掉 script / style。
       *
       * **与上游的两处关键差异：**
       *
       * ① **不原地改文档。** 上游写的是 `elements.select("script").remove()` ——
       *    删的是**活文档里的节点**，于是同一次解析里后面的字段就再也读不到
       *    script/style 里的内容（书源常见：简介用 `@html`，封面地址在 script 的
       *    JSON 里 → 封面永远空）。这里改成「先序列化、再按标签文本剔除」，
       *    同一份文档反复取不同字段互不影响。
       *
       * ② **节点自身是 script/style 时整段保留。** 书源读页面里嵌的 JSON
       *    （`<script type="application/ld+json">{...}</script>`）的标准写法就是
       *    `@css:script.xxx@html@js:result.replace(/<[^>]+>/g,'')`：
       *    先拿到整段带标签的原文、再用 @js 去标签。若把自身内容也剔掉，
       *    这条链永远得到空串 —— 那类书源会整页读不出数据。
       *    「剔除」只针对**后代**里的 script/style（上游语义真正想清掉的是页面脚本）。
       */
      const parts: string[] = [];
      for (let i = 0; i < nodes.length; i++) {
        const raw: string = nodes[i].outerHtml();
        // 用序列化结果的前缀判断节点自身是不是 script/style（不碰 tagName 字段）
        const head8: string = raw.slice(0, 8).toLowerCase();
        const keepRaw: boolean = head8.startsWith('<script') || head8.startsWith('<style');
        const html: string = keepRaw
          ? raw
          : raw.replace(HTML_SCRIPT_BLOCK, '').replace(HTML_STYLE_BLOCK, '');
        if (html.length > 0) {
          parts.push(html);
        }
      }
      if (parts.length > 0) {
        out.push(parts.join('\n'));
      }
      return out;
    }
    if (rule === 'all' || rule.length === 0) {
      const parts: string[] = [];
      for (let i = 0; i < nodes.length; i++) {
        parts.push(nodes[i].outerHtml());
      }
      const joined: string = parts.join('\n');
      if (joined.length > 0) {
        out.push(joined);
      }
      return out;
    }
    // 其他一律当属性名（上游同款）；空值 / 重复值跳过
    for (let i = 0; i < nodes.length; i++) {
      const value: string = nodes[i].attr(rule);
      if (value === null || value === undefined || value.trim().length === 0) {
        continue;
      }
      if (out.indexOf(value) >= 0) {
        continue;
      }
      out.push(value);
    }
    return out;
  }

  // ═════════════ 11) XPath 层（AnalyzeByXPath） ═════════════

  /** 内容 → XPath 根（补 `<tr>` / `<table>` 包裹，与上游 strToJXDocument 一致） */
  private asXPathRoots(content: ESObject): HtmlNode[] {
    const out: HtmlNode[] = [];
    if (content === null || content === undefined) {
      return out;
    }
    if (content instanceof HtmlNode || Array.isArray(content)) {
      return this.asHtmlRoots(content);
    }
    let text: string = esText(content);
    if (text.length === 0) {
      return out;
    }
    if (text.endsWith('</td>')) {
      text = '<tr>' + text + '</tr>';
    }
    if (text.endsWith('</tr>') || text.endsWith('</tbody>')) {
      text = '<table>' + text + '</table>';
    }
    const key: string = '$xpath$' + text;
    if (this.htmlRoot !== null && this.htmlRootKey === key) {
      out.push(this.htmlRoot);
      return out;
    }
    const parsed: HtmlNode = HtmlParser.parseAuto(text, this.baseUrl);
    this.htmlRootKey = key;
    this.htmlRoot = parsed;
    out.push(parsed);
    return out;
  }

  /** XPath 单值（多个节点用 `\n` 连接；标量表达式直接取值） */
  private xpathString(content: ESObject, rule: string): string {
    const parts: string[] = this.xpathStringList(content, rule);
    return parts.join('\n');
  }

  /** XPath 多值 */
  private xpathStringList(content: ESObject, rule: string): string[] {
    const out: string[] = [];
    const roots: HtmlNode[] = this.asXPathRoots(content);
    if (roots.length === 0 || rule.length === 0) {
      return out;
    }
    const split: RuleSplitResult = RuleSplitter.splitElements(rule);
    const perRule: string[][] = [];
    for (let i = 0; i < split.rules.length; i++) {
      const seg: string = split.rules[i].trim();
      const group: string[] = [];
      if (seg.length > 0) {
        for (let r = 0; r < roots.length; r++) {
          try {
            AnalyzeRule.appendAll(group, XPath.selectStrings(roots[r], seg));
          } catch (e) {
            const err: Error = e as Error;
            this.warn('XPath 求值失败（' + err.message + '）：' + clipText(seg));
          }
        }
      }
      perRule.push(group);
    }
    return split.combine(perRule);
  }

  /** XPath 节点集（属性引用回退到宿主元素，见 XPath.selectNodes 注释） */
  private xpathNodes(content: ESObject, rule: string): ESObject[] {
    const out: ESObject[] = [];
    const roots: HtmlNode[] = this.asXPathRoots(content);
    if (roots.length === 0 || rule.length === 0) {
      return out;
    }
    const split: RuleSplitResult = RuleSplitter.splitElements(rule);
    const groups: ESObject[][] = [];
    for (let i = 0; i < split.rules.length; i++) {
      const seg: string = split.rules[i].trim();
      const group: ESObject[] = [];
      if (seg.length > 0) {
        for (let r = 0; r < roots.length; r++) {
          try {
            const items: XPathNode[] = XPath.selectNodeSet(roots[r], seg);
            for (let k = 0; k < items.length; k++) {
              group.push(items[k].node);
            }
          } catch (e) {
            const err: Error = e as Error;
            this.warn('XPath 求值失败（' + err.message + '）：' + clipText(seg));
          }
        }
      }
      groups.push(group);
    }
    return AnalyzeRule.combineNodes(split.combiner(), groups);
  }

  // ═════════════ 12) JSON 层（AnalyzeByJSonPath） ═════════════

  /** 内容 → JSON 根（字符串解析一次后缓存；解析失败返回 null） */
  private asJsonRoot(content: ESObject): ESObject {
    if (content === null || content === undefined) {
      return null;
    }
    if (isPlainObjectValue(content) || Array.isArray(content)) {
      return content;
    }
    const text: string = esText(content);
    if (text.length === 0) {
      return null;
    }
    if (this.jsonRootKey === text) {
      return this.jsonRoot;
    }
    let parsed: ESObject = null;
    try {
      parsed = JsonPath.parse(text);
    } catch (e) {
      const err: Error = e as Error;
      this.warn('JSON 解析失败（' + err.message + '）：' + clipText(text));
      parsed = null;
    }
    this.jsonRootKey = text;
    this.jsonRoot = parsed;
    return parsed;
  }

  /** JSON 单值（AnalyzeByJSonPath.getString：`&&` / `||` 分段，段内先替换 `{$.x}`） */
  private jsonString(content: ESObject, rule: string): string {
    if (rule.length === 0) {
      return '';
    }
    const root: ESObject = this.asJsonRoot(content);
    if (root === null) {
      return '';
    }
    const split: RuleSplitResult = RuleSplitter.splitJsonPathOr(rule);
    if (split.size() === 1) {
      const seg: string = split.rules[0].trim();
      if (seg.length === 0) {
        return '';
      }
      // 内嵌 `{$.x}` 先替换；替换成功就不再当路径读
      const inner: string = this.replaceInnerJson(seg, root);
      if (inner.length > 0) {
        return inner;
      }
      const value: string | null = JsonPath.readString(root, seg);
      return (value === null || value === undefined) ? '' : value;
    }
    const parts: string[] = [];
    const combiner: RuleCombiner = split.combiner();
    for (let i = 0; i < split.rules.length; i++) {
      const temp: string = this.jsonString(root, split.rules[i].trim());
      if (temp.length > 0) {
        parts.push(temp);
        if (combiner === RuleCombiner.OR) {
          break;
        }
      }
    }
    return parts.join('\n');
  }

  /** JSON 多值（AnalyzeByJSonPath.getStringList） */
  private jsonStringList(content: ESObject, rule: string): string[] {
    const out: string[] = [];
    if (rule.length === 0) {
      return out;
    }
    const root: ESObject = this.asJsonRoot(content);
    if (root === null) {
      return out;
    }
    const split: RuleSplitResult = RuleSplitter.splitJsonPath(rule);
    if (split.size() === 1) {
      const seg: string = split.rules[0].trim();
      if (seg.length === 0) {
        return out;
      }
      const inner: string = this.replaceInnerJson(seg, root);
      if (inner.length > 0) {
        out.push(inner);
        return out;
      }
      AnalyzeRule.appendAll(out, JsonPath.readStringList(root, seg));
      return out;
    }
    const perRule: string[][] = [];
    for (let i = 0; i < split.rules.length; i++) {
      perRule.push(this.jsonStringList(root, split.rules[i].trim()));
    }
    const groups: string[][] = [];
    for (let i = 0; i < perRule.length; i++) {
      if (perRule[i].length > 0) {
        groups.push(perRule[i]);
      }
    }
    const combiner: RuleCombiner = split.combiner();
    if (groups.length === 0) {
      return out;
    }
    if (combiner === RuleCombiner.OR) {
      AnalyzeRule.appendAll(out, groups[0]);
      return out;
    }
    if (combiner === RuleCombiner.MERGE) {
      for (let i = 0; i < groups[0].length; i++) {
        for (let g = 0; g < groups.length; g++) {
          if (i < groups[g].length) {
            out.push(groups[g][i]);
          }
        }
      }
      return out;
    }
    for (let g = 0; g < groups.length; g++) {
      AnalyzeRule.appendAll(out, groups[g]);
    }
    return out;
  }

  /** JSON 节点集（AnalyzeByJSonPath.getList / getObject） */
  private jsonList(content: ESObject, rule: string): ESObject[] {
    const out: ESObject[] = [];
    if (rule.length === 0) {
      return out;
    }
    const root: ESObject = this.asJsonRoot(content);
    if (root === null) {
      return out;
    }
    const split: RuleSplitResult = RuleSplitter.splitJsonPath(rule);
    if (split.size() === 1) {
      const seg: string = split.rules[0].trim();
      if (seg.length === 0) {
        return out;
      }
      const values: ESObject[] = JsonPath.readList(root, seg);
      for (let i = 0; i < values.length; i++) {
        out.push(values[i]);
      }
      return out;
    }
    const groups: ESObject[][] = [];
    for (let i = 0; i < split.rules.length; i++) {
      const group: ESObject[] = this.jsonList(root, split.rules[i].trim());
      if (group.length > 0) {
        groups.push(group);
      }
    }
    return AnalyzeRule.combineNodes(split.combiner(), groups);
  }

  /**
   * 替换 JSON 规则里的内嵌 `{$.x}`（AnalyzeByJSonPath 的 `innerRule("{$.")`）。
   * @return 替换后的串；一个都没替换成功返回 ''（上游用 isEmpty 区分这两种情况）
   */
  private replaceInnerJson(rule: string, root: ESObject): string {
    if (rule.indexOf('{$.') < 0) {
      return '';
    }
    const evaluator: InnerRuleEvaluator = new InnerRuleEvaluator(this, root, true);
    const cursor: RuleAnalyzer = new RuleAnalyzer(rule, true, evaluator);
    try {
      const replaced: string = cursor.innerRule('{$.');
      return replaced === null || replaced === undefined ? '' : replaced;
    } catch (e) {
      const err: Error = e as Error;
      this.warn('JSON 内嵌规则替换失败（' + err.message + '）：' + clipText(rule));
      return '';
    }
  }

  // ═════════════ 13) 小工具（静态） ═════════════

  /** 字符串按 `\n` 拆行（JS 结果转列表用） */
  private static splitLines(text: string): string[] {
    if (text.length === 0) {
      return [];
    }
    return text.split('\n');
  }

  /**
   * 剥掉正则链首段的 `:`（上游只在 allInOne 路径剥，其余路径会把 `:` 当正则的一部分）。
   * 书源里 `:正文(.*?)</div>` 这种写法在 getString / getElements 都可能出现，统一剥更稳。
   */
  private static stripAllInOne(rule: string): string {
    if (rule.startsWith(':')) {
      return rule.substring(1);
    }
    return rule;
  }

  /** 链式结果 → 文本列表 */
  private static listToText(result: ESObject): string[] {
    const out: string[] = [];
    if (result === null || result === undefined) {
      return out;
    }
    if (typeof result === TYPE_STRING) {
      return AnalyzeRule.splitLines(result as string);
    }
    if (Array.isArray(result)) {
      return toTextList(result as ESObject[]);
    }
    out.push(esText(result));
    return out;
  }

  /** 链式结果 → 动态列表（节点集出口） */
  private static listToEs(result: ESObject): ESObject[] {
    const out: ESObject[] = [];
    if (result === null || result === undefined) {
      return out;
    }
    if (Array.isArray(result)) {
      const arr: ESObject[] = result as ESObject[];
      for (let i = 0; i < arr.length; i++) {
        out.push(arr[i]);
      }
      return out;
    }
    out.push(result);
    return out;
  }

  private static nodesToEs(nodes: HtmlNode[]): ESObject[] {
    const out: ESObject[] = [];
    for (let i = 0; i < nodes.length; i++) {
      out.push(nodes[i]);
    }
    return out;
  }

  private static appendAll(target: string[], items: string[]): void {
    for (let i = 0; i < items.length; i++) {
      target.push(items[i]);
    }
  }

  private static appendNodes(target: HtmlNode[], items: HtmlNode[]): void {
    for (let i = 0; i < items.length; i++) {
      target.push(items[i]);
    }
  }

  /** 节点分组按 && / || / %% 合并（与 RuleSplitResult.combine 同语义，类型换成节点） */
  private static combineNodes<T>(combiner: RuleCombiner, groups: T[][]): T[] {
    const out: T[] = [];
    const nonEmpty: T[][] = [];
    for (let i = 0; i < groups.length; i++) {
      if (groups[i].length > 0) {
        nonEmpty.push(groups[i]);
      }
    }
    if (nonEmpty.length === 0) {
      return out;
    }
    if (combiner === RuleCombiner.OR) {
      const first: T[] = nonEmpty[0];
      for (let i = 0; i < first.length; i++) {
        out.push(first[i]);
      }
      return out;
    }
    if (combiner === RuleCombiner.MERGE) {
      for (let i = 0; i < nonEmpty[0].length; i++) {
        for (let g = 0; g < nonEmpty.length; g++) {
          if (i < nonEmpty[g].length) {
            out.push(nonEmpty[g][i]);
          }
        }
      }
      return out;
    }
    for (let g = 0; g < nonEmpty.length; g++) {
      const group: T[] = nonEmpty[g];
      for (let i = 0; i < group.length; i++) {
        out.push(group[i]);
      }
    }
    return out;
  }
}

// ───────────────────────── RuleEvaluator 实现（嵌套子规则求值） ─────────────────────────

/**
 * 注入给 RuleAnalyzer.innerRule 的求值器：`{$.a.b}` / `{{rule}}` 里的子规则回调主控类。
 *
 * RuleAnalyzer 把「求值」这件事留给了调用方（它自己是纯词法层），这就是那个回调。
 */
export class InnerRuleEvaluator implements RuleEvaluator {
  private owner: AnalyzeRule;
  private context: ESObject = null;
  /** true = JSON 场景：子路径 `{$.name}` 取出 `.name`，要补 `$` 才能当绝对路径读 */
  private jsonMode: boolean = false;

  constructor(owner: AnalyzeRule, context: ESObject, jsonMode: boolean = false) {
    this.owner = owner;
    this.context = context;
    this.jsonMode = jsonMode;
  }

  /**
   * @param rule    去掉标记后的子规则
   * @param content RuleAnalyzer 传进来的上下文（为 null 时用构造时给的）
   * @return 求值结果；null / 空串表示"没取到"（RuleAnalyzer 会保留原串）
   */
  evalInner(rule: string, content: ESObject): ESObject {
    const ctx: ESObject = (content === null || content === undefined) ? this.context : content;
    let text: string = rule === null || rule === undefined ? '' : rule.trim();
    if (text.length === 0) {
      return '';
    }
    if (this.jsonMode && text.startsWith('.')) {
      text = '$' + text;
    }
    const value: string = this.owner.getString(text, ctx);
    return value;
  }
}
