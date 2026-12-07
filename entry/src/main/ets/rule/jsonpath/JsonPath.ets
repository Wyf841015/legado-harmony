/**
 * 迁移自 legado: app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeByJSonPath.kt
 *
 * 上游靠 com.jayway.jsonpath 的 ReadContext 读写 JSON；鸿蒙侧没有等价库（也不允许引第三方），
 * 所以这里用纯 ArkTS 重写书源实际用到的 JSONPath 子集，并保留上游三个取值语义：
 *   · getString(rule)     → readString(path)      多值按 "\n" 连接（对应 joinToString("\n")）
 *   · getStringList(rule) → readStringList(path)  单数组逐项、标量单值
 *   · getList/getObject   → readList/readObject   单数组自动展开（对应 ctx.read<List>）
 *
 * 支持的语法（以书源里真实出现过的写法为准）：
 *   根 $ / 当前 @                        $.data            @.name
 *   子节点 .name  ['name']  ["name"]      $.data.list       $['data']["list"]
 *   数组下标 [0] [-1]                    $.list[0]         $.list[-1]
 *   通配 .* / [*]                        $.list[*].name
 *   递归下降 ..name / ..*                $..name           $..*
 *   切片 [start:end] / [start:end:step]  $.list[1:5]       $.list[::-1]
 *   多选 [0,2] / ['a','b']               $.list[0,2].name
 *   过滤器 [?(...)]                      $.list[?(@.price > 10)]
 *       比较：==  !=  >  >=  <  <=  =~  in
 *       逻辑：&&  ||  !   （也认 and / or），括号分组
 *       存在性：[?(@.isbn)]
 *       字面量：数字 / '字符串' / "字符串" / true / false / null / /正则/i / [a,b]
 *   尾部函数 .length() .size() .keys() .first() .last() .min() .max() .sum() .avg()
 *   脚本下标 [(@.length-1)] / [(@.任意表达式)] —— 交给 @js 解释器求值，`@` 代表当前容器
 *
 * 明确不支持（返回空结果，不猜）：
 *   · jsonpath 的写操作（set/put/delete/add）与 Configuration（JsonProvider/indent/选项）
 *   · 写操作相关的脚本（只读求值，表达式里不能改 JSON）
 *   · 上游 AnalyzeByJSonPath 里的 RuleAnalyzer 拆分（&& / || / %% 与 {$..} 内嵌规则）——
 *     那是 AnalyzeRule 的职责，本文件只负责"一条 JSONPath → 值"；过滤器内部的 && / || 例外
 *
 * 与 Kotlin 侧的差异：
 *   · 取不到时不再抛异常（上游靠 catch 兜），统一返回 null / 空数组，书源调试面板少一层 try
 *   · 标量的 toString：Kotlin 里对象走 LinkedTreeMap.toString（`{a=1}`），这里走 JSON.stringify
 *     （`{"a":1}`）；两者都只用于拼展示文本，不影响取值
 *   · 过滤器 =~ 用 RegExp.test（子串匹配），jayway 是整串匹配；书源里写 /正则/ 的意图基本都是
 *     "含这段"，子串匹配更宽容，且写 .*x.* 的老规则在两种实现下结果一致
 *
 * ArkTS 约束：JSON 结构用 Record<string, ESObject> / ESObject[] 承载（CONVENTIONS §1 允许的
 * 唯一动态例外），公开 API 签名里不出现 any；所有取值前都做 typeof / Array.isArray 类型守卫。
 */

import { safeCompile } from '../SafeRegex';
import { JsonUtils } from '../../utils/JsonUtils';
import { evalJsSync } from '../js/interp/JsInterp';

/** 路径步骤种类 */
export enum JPKind {
  /** .name / ['name'] / [0] / [0,2] / ['a','b'] */
  CHILD = 0,
  /** .* / [*] */
  WILDCARD = 1,
  /** ..name / ..* */
  RECURSIVE = 2,
  /** [start:end:step] */
  SLICE = 3,
  /** [?( ... )] */
  FILTER = 4,
  /** .length() 等尾部函数 */
  FUNCTION = 5,
  /** [(@.length-1)] —— 快路径：只算倒数第几个，不跑 JS */
  LAST_INDEX = 6,
  /** [(@.任意表达式)] —— 通用脚本下标，交给 @js 解释器算 */
  SCRIPT_INDEX = 7
}

/** 过滤器表达式节点种类 */
export enum JPExprKind {
  AND = 0,
  OR = 1,
  NOT = 2,
  COMPARE = 3,
  TRUTHY = 4
}

/** 递归/遍历深度上限：畸形 JSON 不该把调用栈打穿 */
const MAX_DEPTH: number = 256;
/** 路径解析缓存条数上限（书源规则重复率极高，缓存收益明显） */
const SEGMENT_CACHE_LIMIT: number = 256;

/**
 * CHILD 步骤里的一个选择键。
 * `[0, 'a']` 这种混选会生成两个键，顺序即路径书写顺序。
 */
export class JPKey {
  /** true = 数组下标（用 index），false = 字段名（用 name） */
  isIndex: boolean = false;
  index: number = 0;
  name: string = '';

  constructor(isIndex: boolean, index: number, name: string) {
    this.isIndex = isIndex;
    this.index = index;
    this.name = name;
  }
}

/** 过滤器里的一个操作数：@ 相对路径 / $ 绝对路径 / 字面量 / 正则 / 数组字面量 */
export class JPOperand {
  /** true = 路径，false = 字面量 */
  isPath: boolean = false;
  /** 路径是否以 $ 开头（绝对路径，从根算） */
  absolute: boolean = false;
  /** 路径步骤（isPath 时有效） */
  path: JPSegment[] = [];
  /** 字面量值（字符串 / 数字 / 布尔 / null） */
  value: ESObject = null;
  /** 是否正则字面量 /body/flags */
  isRegex: boolean = false;
  /** 正则正文 */
  regexBody: string = '';
  /** 正则 flags */
  regexFlags: string = '';
  /** 是否数组字面量（in 运算符用） */
  isArray: boolean = false;
  /** 数组字面量元素 */
  arrayValue: ESObject[] = [];
}

/** 过滤器表达式树 */
export class JPExpr {
  kind: JPExprKind = JPExprKind.TRUTHY;
  /** 比较运算符：== != > >= < <= =~ in */
  op: string = '';
  /** 比较左值 */
  left: JPOperand | null = null;
  /** 比较右值 */
  right: JPOperand | null = null;
  /** 一元 / 逻辑左子式 */
  a: JPExpr | null = null;
  /** 逻辑右子式 */
  b: JPExpr | null = null;
}

/** 一个路径步骤 */
export class JPSegment {
  kind: JPKind = JPKind.CHILD;
  /** CHILD：选择键列表 */
  keys: JPKey[] = [];
  /** RECURSIVE：目标字段名；FUNCTION：函数名（小写） */
  name: string = '';
  /** RECURSIVE：true 表示 ..* */
  wildcard: boolean = false;
  /** SLICE：起点 */
  start: number = 0;
  /** SLICE：终点（不含） */
  end: number = 0;
  /** SLICE：步长（默认 1，0 视为 1） */
  stepSize: number = 1;
  /** SLICE：是否写了起点 */
  hasStart: boolean = false;
  /** SLICE：是否写了终点 */
  hasEnd: boolean = false;
  /** FILTER：过滤表达式 */
  filter: JPExpr | null = null;
  /** LAST_INDEX：倒数第几个（0 = 最后一个） */
  lastOffset: number = 0;
  /** SCRIPT_INDEX：括号内的脚本表达式（`@` 代表当前数组/对象） */
  script: string = '';
}

/** 操作数求值结果：exists=false 表示"路径取不到"，与"值恰好是 null"区分开 */
class JPValue {
  exists: boolean = false;
  value: ESObject = null;

  constructor(exists: boolean, value: ESObject) {
    this.exists = exists;
    this.value = value;
  }
}

/** 路径字符串 → 步骤数组 的解析缓存 */
const SEGMENT_CACHE: Map<string, JPSegment[]> = new Map<string, JPSegment[]>();

/**
 * JSONPath 解析器：一条字符串 → JPSegment[]。
 * 手写扫描，不用正则切分路径（`['a.b']`、`[?(@.x['y'] == ']')]` 这类嵌套正则切不干净）。
 * 解析失败不抛异常，把原因记到 error，由 JsonPath.validate() 展示。
 */
export class JsonPathParser {
  private src: string = '';
  private pos: number = 0;
  /** 解析过程中发现的问题；空串表示没发现问题 */
  error: string = '';

  constructor(src: string) {
    this.src = src === null || src === undefined ? '' : src;
    this.pos = 0;
  }

  // ────────────────────────── 对外入口 ──────────────────────────

  /** 解析整条路径（`$` / `@` 前缀可省略） */
  parsePath(): JPSegment[] {
    return this.parseSteps(false);
  }

  /** 解析过滤器主体（`?` 之后、外层括号已剥掉的部分） */
  parseFilterBody(): JPExpr | null {
    const expr: JPExpr | null = this.parseOr();
    this.skipSpaces();
    if (this.pos < this.src.length && this.error.length === 0) {
      this.error = '过滤器尾部残留: ' + this.src.substring(this.pos);
    }
    return expr;
  }

  // ────────────────────────── 步骤扫描 ──────────────────────────

  /**
   * 扫描步骤序列。
   * inFilter=true 时用于过滤器里的操作数路径：过滤器里的路径不含空格，遇空格/运算符即结束，
   * 这样 `@.a == 1` 的 `@.a` 不会被当成 `@.a==1` 拼接后的怪字段。
   */
  private parseSteps(inFilter: boolean): JPSegment[] {
    const steps: JPSegment[] = [];
    while (this.pos < this.src.length) {
      const beforeSpace: number = this.pos;
      this.skipSpaces();
      const sawSpace: boolean = this.pos > beforeSpace;
      if (this.pos >= this.src.length) {
        break;
      }
      if (inFilter && sawSpace) {
        break;
      }
      const ch: string = this.src.charAt(this.pos);
      if (ch === '$' || ch === '@') {
        this.pos++;
        continue;
      }
      if (ch === '.') {
        this.pushDotStep(steps);
        continue;
      }
      if (ch === '[') {
        const seg: JPSegment | null = this.parseBracket();
        if (seg !== null) {
          steps.push(seg);
        }
        continue;
      }
      if (ch === '*') {
        this.pos++;
        const seg: JPSegment = new JPSegment();
        seg.kind = JPKind.WILDCARD;
        steps.push(seg);
        continue;
      }
      if (JsonPathParser.isNameStop(ch)) {
        if (inFilter) {
          break;
        }
        this.error = '无法识别的字符: ' + ch;
        break;
      }
      // 裸字段名（`data.list` 这种不带 $ 的写法，书源里很常见）
      const name: string = this.readName();
      if (name.length === 0) {
        this.error = '缺少字段名';
        break;
      }
      this.pushNameStep(steps, name);
    }
    return steps;
  }

  /** 处理 `.` / `..` 开头的一步 */
  private pushDotStep(steps: JPSegment[]): void {
    // 递归下降 `..`
    if (this.pos + 1 < this.src.length && this.src.charAt(this.pos + 1) === '.') {
      this.pos += 2;
      this.skipSpaces();
      if (this.pos < this.src.length && this.src.charAt(this.pos) === '*') {
        this.pos++;
        const seg: JPSegment = new JPSegment();
        seg.kind = JPKind.RECURSIVE;
        seg.wildcard = true;
        steps.push(seg);
        return;
      }
      if (this.pos < this.src.length && this.src.charAt(this.pos) === '[') {
        // `$..[0]`：先递归通配到底下所有节点，下一轮再按方括号步骤取
        const seg: JPSegment = new JPSegment();
        seg.kind = JPKind.RECURSIVE;
        seg.wildcard = true;
        steps.push(seg);
        return;
      }
      const name: string = this.readName();
      if (name.length === 0) {
        this.error = '递归下降缺少字段名';
        return;
      }
      const seg: JPSegment = new JPSegment();
      seg.kind = JPKind.RECURSIVE;
      seg.name = name;
      seg.wildcard = false;
      steps.push(seg);
      return;
    }
    this.pos++;
    this.skipSpaces();
    if (this.pos >= this.src.length) {
      // 结尾多一个点，忽略
      return;
    }
    const ch: string = this.src.charAt(this.pos);
    if (ch === '*') {
      this.pos++;
      const seg: JPSegment = new JPSegment();
      seg.kind = JPKind.WILDCARD;
      steps.push(seg);
      return;
    }
    if (ch === '[') {
      // `$.a.[0]` 这类写法，交给下一轮
      return;
    }
    const name: string = this.readName();
    if (name.length === 0) {
      this.error = '点号后缺少字段名';
      return;
    }
    this.pushNameStep(steps, name);
  }

  /** 字段名 / 函数 一步 */
  private pushNameStep(steps: JPSegment[], name: string): void {
    const func: JPSegment | null = this.tryReadFunctionTail(name);
    if (func !== null) {
      steps.push(func);
      return;
    }
    const seg: JPSegment = new JPSegment();
    seg.kind = JPKind.CHILD;
    seg.keys.push(JsonPathParser.makeNameKey(name));
    steps.push(seg);
  }

  /** 名字后面紧跟 `(` 就按尾部函数处理（.length() / .first() 等） */
  private tryReadFunctionTail(name: string): JPSegment | null {
    let p: number = this.pos;
    while (p < this.src.length) {
      const c: string = this.src.charAt(p);
      if (c === ' ' || c === '\t') {
        p++;
        continue;
      }
      break;
    }
    if (p >= this.src.length || this.src.charAt(p) !== '(') {
      return null;
    }
    let depth: number = 0;
    let q: number = p;
    let closed: boolean = false;
    while (q < this.src.length) {
      const c: string = this.src.charAt(q);
      if (c === '(') {
        depth++;
      } else if (c === ')') {
        depth--;
        if (depth === 0) {
          q++;
          closed = true;
          break;
        }
      }
      q++;
    }
    if (!closed) {
      this.error = '函数缺少右括号: ' + name;
      this.pos = this.src.length;
      return null;
    }
    this.pos = q;
    const seg: JPSegment = new JPSegment();
    seg.kind = JPKind.FUNCTION;
    seg.name = name.toLowerCase();
    return seg;
  }

  // ────────────────────────── 方括号 ──────────────────────────

  /** 解析 `[...]`：通配 / 过滤器 / 脚本下标 / 切片 / 多选 */
  private parseBracket(): JPSegment | null {
    const close: number = this.findBracketEnd(this.pos);
    if (close < 0) {
      this.error = '方括号未闭合';
      this.pos = this.src.length;
      return null;
    }
    const inner: string = this.src.substring(this.pos + 1, close).trim();
    this.pos = close + 1;
    if (inner.length === 0) {
      this.error = '方括号内容为空';
      return null;
    }
    if (inner === '*') {
      const seg: JPSegment = new JPSegment();
      seg.kind = JPKind.WILDCARD;
      return seg;
    }
    if (inner.charAt(0) === '?') {
      return this.parseFilterBracket(inner);
    }
    const scriptOffset: number = JsonPathParser.parseScriptIndex(inner);
    if (scriptOffset >= 0) {
      const seg: JPSegment = new JPSegment();
      seg.kind = JPKind.LAST_INDEX;
      seg.lastOffset = scriptOffset;
      return seg;
    }
    // 通用脚本下标：`[(任意表达式)]`。快路径没命中才走这里，
    // 所以最常见的 `[(@.length-1)]` 仍然零开销。
    const body: string = JsonPathParser.scriptIndexBody(inner);
    if (body.length > 0) {
      const seg: JPSegment = new JPSegment();
      seg.kind = JPKind.SCRIPT_INDEX;
      seg.script = body;
      return seg;
    }
    if (inner.indexOf(':') >= 0 && JsonPathParser.isSliceBody(inner)) {
      return JsonPathParser.parseSlice(inner);
    }
    return JsonPathParser.parseSelection(inner);
  }

  /** `[?(...)]` */
  private parseFilterBracket(inner: string): JPSegment | null {
    let body: string = inner.substring(1).trim();
    if (body.length >= 2 && body.charAt(0) === '(' && body.charAt(body.length - 1) === ')' &&
      JsonPathParser.isBalancedParens(body)) {
      body = body.substring(1, body.length - 1).trim();
    }
    if (body.length === 0) {
      this.error = '过滤器内容为空';
      return null;
    }
    const sub: JsonPathParser = new JsonPathParser(body);
    const expr: JPExpr | null = sub.parseFilterBody();
    if (sub.error.length > 0 && this.error.length === 0) {
      this.error = '过滤器: ' + sub.error;
    }
    if (expr === null) {
      return null;
    }
    const seg: JPSegment = new JPSegment();
    seg.kind = JPKind.FILTER;
    seg.filter = expr;
    return seg;
  }

  /** 找到与 openIdx 处 `[` 配对的 `]`；跳过引号 / 嵌套括号 */
  private findBracketEnd(openIdx: number): number {
    let depth: number = 0;
    let i: number = openIdx + 1;
    while (i < this.src.length) {
      const c: string = this.src.charAt(i);
      if (c === '\'' || c === '"') {
        i = JsonPathParser.skipQuoted(this.src, i);
        continue;
      }
      if (c === '/' && JsonPathParser.isRegexStart(this.src, i)) {
        i = JsonPathParser.skipRegex(this.src, i);
        continue;
      }
      if (c === '[' || c === '(') {
        depth++;
      } else if (c === ')' || c === ']') {
        if (c === ']' && depth === 0) {
          return i;
        }
        if (depth > 0) {
          depth--;
        }
      }
      i++;
    }
    return -1;
  }

  // ────────────────────────── 过滤器表达式 ──────────────────────────

  private parseOr(): JPExpr {
    let left: JPExpr = this.parseAnd();
    while (true) {
      this.skipSpaces();
      let matched: boolean = false;
      if (this.matchToken('||')) {
        matched = true;
      } else if (this.matchWordIgnoreCase('or')) {
        matched = true;
      }
      if (!matched) {
        break;
      }
      const right: JPExpr = this.parseAnd();
      const node: JPExpr = new JPExpr();
      node.kind = JPExprKind.OR;
      node.a = left;
      node.b = right;
      left = node;
    }
    return left;
  }

  private parseAnd(): JPExpr {
    let left: JPExpr = this.parseUnary();
    while (true) {
      this.skipSpaces();
      let matched: boolean = false;
      if (this.matchToken('&&')) {
        matched = true;
      } else if (this.matchWordIgnoreCase('and')) {
        matched = true;
      }
      if (!matched) {
        break;
      }
      const right: JPExpr = this.parseUnary();
      const node: JPExpr = new JPExpr();
      node.kind = JPExprKind.AND;
      node.a = left;
      node.b = right;
      left = node;
    }
    return left;
  }

  private parseUnary(): JPExpr {
    this.skipSpaces();
    if (this.pos < this.src.length) {
      const ch: string = this.src.charAt(this.pos);
      if (ch === '!') {
        this.pos++;
        const inner: JPExpr = this.parseUnary();
        const node: JPExpr = new JPExpr();
        node.kind = JPExprKind.NOT;
        node.a = inner;
        return node;
      }
      if (ch === '(') {
        this.pos++;
        const inner: JPExpr = this.parseOr();
        this.skipSpaces();
        if (this.pos < this.src.length && this.src.charAt(this.pos) === ')') {
          this.pos++;
        } else {
          this.error = '过滤器括号未闭合';
        }
        return inner;
      }
    }
    return this.parseComparison();
  }

  private parseComparison(): JPExpr {
    const left: JPOperand | null = this.parseOperand();
    if (left === null) {
      this.error = '过滤器缺少操作数';
      const empty: JPExpr = new JPExpr();
      empty.kind = JPExprKind.TRUTHY;
      return empty;
    }
    this.skipSpaces();
    const op: string = this.readCompareOp();
    const node: JPExpr = new JPExpr();
    if (op.length === 0) {
      node.kind = JPExprKind.TRUTHY;
      node.left = left;
      return node;
    }
    this.skipSpaces();
    const right: JPOperand | null = this.parseOperand();
    if (right === null) {
      this.error = '运算符 ' + op + ' 缺少右值';
      node.kind = JPExprKind.TRUTHY;
      node.left = left;
      return node;
    }
    node.kind = JPExprKind.COMPARE;
    node.op = op;
    node.left = left;
    node.right = right;
    return node;
  }

  private readCompareOp(): string {
    if (this.matchToken('=~')) {
      return '=~';
    }
    if (this.matchToken('==')) {
      return '==';
    }
    if (this.matchToken('!=')) {
      return '!=';
    }
    if (this.matchToken('>=')) {
      return '>=';
    }
    if (this.matchToken('<=')) {
      return '<=';
    }
    if (this.matchToken('>')) {
      return '>';
    }
    if (this.matchToken('<')) {
      return '<';
    }
    if (this.matchToken('=')) {
      // 宽容：书源里漏写一个 = 的规则不少
      return '==';
    }
    if (this.matchWordIgnoreCase('in')) {
      return 'in';
    }
    return '';
  }

  private parseOperand(): JPOperand | null {
    this.skipSpaces();
    if (this.pos >= this.src.length) {
      return null;
    }
    const ch: string = this.src.charAt(this.pos);
    if (ch === '@' || ch === '$') {
      const op: JPOperand = new JPOperand();
      op.isPath = true;
      op.absolute = ch === '$';
      this.pos++;
      op.path = this.parseSteps(true);
      return op;
    }
    if (ch === '\'' || ch === '"') {
      const op: JPOperand = new JPOperand();
      op.value = this.readQuoted();
      return op;
    }
    if (ch === '/') {
      const op: JPOperand = new JPOperand();
      op.isRegex = true;
      const parsed: string[] = this.readRegexLiteral();
      op.regexBody = parsed[0];
      op.regexFlags = parsed[1];
      return op;
    }
    if (ch === '[') {
      return this.readArrayLiteral();
    }
    if (JsonPathParser.isDigit(ch) ||
      ((ch === '-' || ch === '+') && JsonPathParser.isDigit(this.charAtOrEmpty(this.pos + 1)))) {
      const op: JPOperand = new JPOperand();
      op.value = this.readNumberLiteral();
      return op;
    }
    const token: string = this.readBareToken();
    if (token.length === 0) {
      return null;
    }
    const op: JPOperand = new JPOperand();
    const lower: string = token.toLowerCase();
    if (lower === 'true') {
      op.value = true;
    } else if (lower === 'false') {
      op.value = false;
    } else if (lower === 'null') {
      op.value = null;
    } else {
      op.value = token;
    }
    return op;
  }

  /** `['a','b']` / `[1,2]` 数组字面量（in 运算符右侧） */
  private readArrayLiteral(): JPOperand | null {
    const close: number = this.findBracketEnd(this.pos);
    if (close < 0) {
      this.error = '数组字面量未闭合';
      this.pos = this.src.length;
      return null;
    }
    const inner: string = this.src.substring(this.pos + 1, close);
    this.pos = close + 1;
    const op: JPOperand = new JPOperand();
    op.isArray = true;
    const parts: string[] = JsonPathParser.splitTopLevel(inner, ',');
    for (const raw of parts) {
      const t: string = raw.trim();
      if (t.length === 0) {
        continue;
      }
      const c: string = t.charAt(0);
      if (c === '\'' || c === '"') {
        op.arrayValue.push(JsonPathParser.unquote(t));
      } else if (JsonPathParser.isIntegerToken(t) || JsonPathParser.isNumberToken(t)) {
        op.arrayValue.push(Number.parseFloat(t));
      } else {
        const lower: string = t.toLowerCase();
        if (lower === 'true') {
          op.arrayValue.push(true);
        } else if (lower === 'false') {
          op.arrayValue.push(false);
        } else if (lower === 'null') {
          op.arrayValue.push(null);
        } else {
          op.arrayValue.push(t);
        }
      }
    }
    return op;
  }

  // ────────────────────────── 扫描原语 ──────────────────────────

  private skipSpaces(): void {
    while (this.pos < this.src.length) {
      const c: number = this.src.charCodeAt(this.pos);
      if (c === 32 || c === 9 || c === 10 || c === 13) {
        this.pos++;
        continue;
      }
      break;
    }
  }

  private matchToken(token: string): boolean {
    if (this.pos + token.length > this.src.length) {
      return false;
    }
    if (!this.src.startsWith(token, this.pos)) {
      return false;
    }
    this.pos += token.length;
    return true;
  }

  private matchWordIgnoreCase(word: string): boolean {
    this.skipSpaces();
    const end: number = this.pos + word.length;
    if (end > this.src.length) {
      return false;
    }
    if (this.src.substring(this.pos, end).toLowerCase() !== word) {
      return false;
    }
    if (end < this.src.length && !JsonPathParser.isNameStop(this.src.charAt(end))) {
      return false;
    }
    this.pos = end;
    return true;
  }

  private charAtOrEmpty(i: number): string {
    if (i < 0 || i >= this.src.length) {
      return '';
    }
    return this.src.charAt(i);
  }

  /** 读字段名；遇停止字符即止 */
  private readName(): string {
    const start: number = this.pos;
    while (this.pos < this.src.length) {
      const c: string = this.src.charAt(this.pos);
      if (JsonPathParser.isNameStop(c)) {
        break;
      }
      this.pos++;
    }
    return this.src.substring(start, this.pos);
  }

  /** 读不带引号的裸 token（true/false/null/未加引号的字符串） */
  private readBareToken(): string {
    const start: number = this.pos;
    while (this.pos < this.src.length) {
      const c: string = this.src.charAt(this.pos);
      if (JsonPathParser.isNameStop(c)) {
        break;
      }
      this.pos++;
    }
    return this.src.substring(start, this.pos);
  }

  /** 读引号字符串（去引号、处理反斜杠转义） */
  private readQuoted(): string {
    const quote: string = this.src.charAt(this.pos);
    this.pos++;
    const start: number = this.pos;
    while (this.pos < this.src.length) {
      const c: string = this.src.charAt(this.pos);
      if (c === '\\') {
        this.pos += 2;
        continue;
      }
      if (c === quote) {
        break;
      }
      this.pos++;
    }
    const raw: string = this.src.substring(start, this.pos);
    if (this.pos < this.src.length) {
      this.pos++; // 跳过闭引号
    }
    return JsonPathParser.unescape(raw);
  }

  /** 读正则字面量 /body/flags → [body, flags] */
  private readRegexLiteral(): string[] {
    this.pos++; // 跳过开头的 /
    let body: string = '';
    while (this.pos < this.src.length) {
      const c: string = this.src.charAt(this.pos);
      if (c === '\\' && this.pos + 1 < this.src.length) {
        body += c + this.src.charAt(this.pos + 1);
        this.pos += 2;
        continue;
      }
      if (c === '/') {
        this.pos++;
        break;
      }
      body += c;
      this.pos++;
    }
    let flags: string = '';
    while (this.pos < this.src.length) {
      const c: string = this.src.charAt(this.pos);
      if (c.length === 1 && 'gimsuy'.indexOf(c.toLowerCase()) >= 0) {
        flags += c;
        this.pos++;
        continue;
      }
      break;
    }
    return [body, flags];
  }

  private readNumberLiteral(): ESObject {
    const start: number = this.pos;
    if (this.src.charAt(this.pos) === '-' || this.src.charAt(this.pos) === '+') {
      this.pos++;
    }
    while (this.pos < this.src.length) {
      const c: string = this.src.charAt(this.pos);
      if (JsonPathParser.isDigit(c) || c === '.' || c === 'e' || c === 'E' ||
        c === '-' || c === '+') {
        this.pos++;
        continue;
      }
      break;
    }
    const text: string = this.src.substring(start, this.pos);
    const n: number = Number.parseFloat(text);
    return Number.isNaN(n) ? 0 : n;
  }

  // ────────────────────────── 静态小工具 ──────────────────────────

  static isDigit(c: string): boolean {
    return c.length === 1 && c >= '0' && c <= '9';
  }

  /** 字段名/数字的停止字符：路径分隔符、运算符、括号、引号、空白 */
  static isNameStop(c: string): boolean {
    if (c.length === 0) {
      return true;
    }
    if (c === '.' || c === '[' || c === ']' || c === '(' || c === ')' || c === ',') {
      return true;
    }
    if (c === '=' || c === '!' || c === '<' || c === '>' || c === '&' || c === '|') {
      return true;
    }
    if (c === '*' || c === ':' || c === '?' || c === '\'' || c === '"' || c === '/') {
      return true;
    }
    const code: number = c.charCodeAt(0);
    return code === 32 || code === 9 || code === 10 || code === 13;
  }

  /** 纯整数 token（可带负号） */
  static isIntegerToken(token: string): boolean {
    if (token.length === 0) {
      return false;
    }
    let i: number = 0;
    if (token.charAt(0) === '-' || token.charAt(0) === '+') {
      i = 1;
      if (token.length === 1) {
        return false;
      }
    }
    while (i < token.length) {
      if (!JsonPathParser.isDigit(token.charAt(i))) {
        return false;
      }
      i++;
    }
    return true;
  }

  /** 数字 token（含小数） */
  static isNumberToken(token: string): boolean {
    if (token.length === 0) {
      return false;
    }
    let dots: number = 0;
    let i: number = 0;
    if (token.charAt(0) === '-' || token.charAt(0) === '+') {
      i = 1;
      if (token.length === 1) {
        return false;
      }
    }
    while (i < token.length) {
      const c: string = token.charAt(i);
      if (c === '.') {
        dots++;
        if (dots > 1) {
          return false;
        }
      } else if (!JsonPathParser.isDigit(c)) {
        return false;
      }
      i++;
    }
    return true;
  }

  /** 字段名 → 选择键（纯整数当数组下标，其余当字段名） */
  static makeNameKey(name: string): JPKey {
    if (JsonPathParser.isIntegerToken(name)) {
      const n: number = Number.parseInt(name, 10);
      if (!Number.isNaN(n)) {
        return new JPKey(true, n, '');
      }
    }
    return new JPKey(false, 0, name);
  }

  /** 切片体判定：只允许数字、负号、正号、冒号、空白 */
  static isSliceBody(inner: string): boolean {
    for (let i = 0; i < inner.length; i++) {
      const c: string = inner.charAt(i);
      if (JsonPathParser.isDigit(c) || c === '-' || c === '+' || c === ':' || c === ' ') {
        continue;
      }
      return false;
    }
    return true;
  }

  /** `[1:5:2]` → SLICE 步骤 */
  static parseSlice(inner: string): JPSegment {
    const seg: JPSegment = new JPSegment();
    seg.kind = JPKind.SLICE;
    seg.stepSize = 1;
    const parts: string[] = inner.split(':');
    if (parts.length > 0) {
      const a: string = parts[0].trim();
      if (a.length > 0) {
        const v: number = Number.parseInt(a, 10);
        if (!Number.isNaN(v)) {
          seg.hasStart = true;
          seg.start = v;
        }
      }
    }
    if (parts.length > 1) {
      const b: string = parts[1].trim();
      if (b.length > 0) {
        const v: number = Number.parseInt(b, 10);
        if (!Number.isNaN(v)) {
          seg.hasEnd = true;
          seg.end = v;
        }
      }
    }
    if (parts.length > 2) {
      const c: string = parts[2].trim();
      if (c.length > 0) {
        const v: number = Number.parseInt(c, 10);
        if (!Number.isNaN(v) && v !== 0) {
          seg.stepSize = v;
        }
      }
    }
    return seg;
  }

  /** `[0,2]` / `['a','b']` → 多选 CHILD 步骤 */
  static parseSelection(inner: string): JPSegment {
    const seg: JPSegment = new JPSegment();
    seg.kind = JPKind.CHILD;
    const parts: string[] = JsonPathParser.splitTopLevel(inner, ',');
    for (const raw of parts) {
      const t: string = raw.trim();
      if (t.length === 0) {
        continue;
      }
      const c: string = t.charAt(0);
      if (c === '\'' || c === '"') {
        // 引号包裹的一律按字段名（`['0']` 在 collectKeys 里仍可回退成下标）
        seg.keys.push(new JPKey(false, 0, JsonPathParser.unquote(t)));
        continue;
      }
      if (JsonPathParser.isIntegerToken(t)) {
        const n: number = Number.parseInt(t, 10);
        if (!Number.isNaN(n)) {
          seg.keys.push(new JPKey(true, n, ''));
          continue;
        }
      }
      seg.keys.push(new JPKey(false, 0, t));
    }
    return seg;
  }

  /**
   * `(@.length-1)` → 0（lastOffset 从 0 起，0 表示最后一个）；不是这种形式返回 -1。
   * 也就是说 `length-N` 的 N 直接对应"倒数第 N 个"，返回 N-1。
   */
  static parseScriptIndex(inner: string): number {
    const s: string = inner.trim();
    if (s.length < 4 || s.charAt(0) !== '(' || s.charAt(s.length - 1) !== ')') {
      return -1;
    }
    const body: string = s.substring(1, s.length - 1).replace(' ', '');
    const head: string = '@.length-';
    if (!body.startsWith(head)) {
      return -1;
    }
    const tail: string = body.substring(head.length);
    if (!JsonPathParser.isIntegerToken(tail)) {
      return -1;
    }
    const n: number = Number.parseInt(tail, 10);
    if (Number.isNaN(n) || n < 1) {
      // `(@.length-0)` 等于取数组末尾之后，恒为空，按不支持处理
      return -1;
    }
    return n - 1;
  }

  /**
   * 剥出 `[(...)]` 里的表达式文本；不是脚本下标返回 ''。
   *
   * 判据与 parseScriptIndex 的前置一致：整段被一对圆括号包住。
   * 注意排除 `[?(@.x)]`（过滤器）—— 那种以 `?` 开头，上面已经先处理掉了。
   */
  static scriptIndexBody(inner: string): string {
    const s: string = inner.trim();
    if (s.length < 3 || s.charAt(0) !== '(' || s.charAt(s.length - 1) !== ')') {
      return '';
    }
    const body: string = s.substring(1, s.length - 1).trim();
    if (body.length === 0) {
      return '';
    }
    return body;
  }

  /** 引号是否成对（用于剥掉过滤器最外层括号的误判） */
  static isBalancedParens(s: string): boolean {
    let depth: number = 0;
    let i: number = 0;
    while (i < s.length) {
      const c: string = s.charAt(i);
      if (c === '\'' || c === '"') {
        i = JsonPathParser.skipQuoted(s, i);
        continue;
      }
      if (c === '(') {
        depth++;
      } else if (c === ')') {
        depth--;
        if (depth === 0) {
          return i === s.length - 1;
        }
      }
      i++;
    }
    return depth === 0;
  }

  /** 从引号处跳到闭合引号之后 */
  static skipQuoted(s: string, i: number): number {
    const quote: string = s.charAt(i);
    let j: number = i + 1;
    while (j < s.length) {
      const c: string = s.charAt(j);
      if (c === '\\') {
        j += 2;
        continue;
      }
      if (c === quote) {
        return j + 1;
      }
      j++;
    }
    return j;
  }

  /** 该位置的 `/` 是正则开头吗（前一个非空白字符是运算符/括号/逗号） */
  static isRegexStart(s: string, i: number): boolean {
    let j: number = i - 1;
    while (j >= 0) {
      const c: string = s.charAt(j);
      if (c === ' ' || c === '\t') {
        j--;
        continue;
      }
      return c === '(' || c === ',' || c === '=' || c === '!' || c === '~' || c === '&' ||
        c === '|' || c === '[' || c === '<' || c === '>';
    }
    return true;
  }

  /** 从正则字面量开头跳到 flags 之后 */
  static skipRegex(s: string, i: number): number {
    let j: number = i + 1;
    while (j < s.length) {
      const c: string = s.charAt(j);
      if (c === '\\') {
        j += 2;
        continue;
      }
      if (c === '/') {
        j++;
        while (j < s.length && 'gimsuy'.indexOf(s.charAt(j).toLowerCase()) >= 0) {
          j++;
        }
        return j;
      }
      j++;
    }
    return j;
  }

  /** 去引号（同时还原引号内的转义） */
  static unquote(t: string): string {
    if (t.length < 2) {
      return t;
    }
    const first: string = t.charAt(0);
    const last: string = t.charAt(t.length - 1);
    if ((first === '\'' && last === '\'') || (first === '"' && last === '"')) {
      return JsonPathParser.unescape(t.substring(1, t.length - 1));
    }
    return t;
  }

  /**
   * 还原引号内的转义：只处理 \\ \' \" \/ \n \t \r，
   * 其余（正则里的 \. \d 这类）原样保留反斜杠 —— 否则 `=~ '\d+'` 会被吃掉一层。
   */
  static unescape(text: string): string {
    if (text.indexOf('\\') < 0) {
      return text;
    }
    let out: string = '';
    let i: number = 0;
    while (i < text.length) {
      const c: string = text.charAt(i);
      if (c !== '\\' || i + 1 >= text.length) {
        out += c;
        i++;
        continue;
      }
      const n: string = text.charAt(i + 1);
      if (n === '\\' || n === '\'' || n === '"' || n === '/') {
        out += n;
        i += 2;
        continue;
      }
      if (n === 'n') {
        out += '\n';
        i += 2;
        continue;
      }
      if (n === 't') {
        out += '\t';
        i += 2;
        continue;
      }
      if (n === 'r') {
        out += '\r';
        i += 2;
        continue;
      }
      out += c;
      i++;
    }
    return out;
  }

  /** 按分隔符切分，跳过引号与括号内部（`['a,b']` 不能切开） */
  static splitTopLevel(s: string, sep: string): string[] {
    const out: string[] = [];
    let depth: number = 0;
    let buf: string = '';
    let i: number = 0;
    while (i < s.length) {
      const c: string = s.charAt(i);
      if (c === '\'' || c === '"') {
        const end: number = JsonPathParser.skipQuoted(s, i);
        buf += s.substring(i, end);
        i = end;
        continue;
      }
      if (c === '[' || c === '(') {
        depth++;
        buf += c;
        i++;
        continue;
      }
      if (c === ']' || c === ')') {
        if (depth > 0) {
          depth--;
        }
        buf += c;
        i++;
        continue;
      }
      if (c === sep && depth === 0) {
        out.push(buf);
        buf = '';
        i++;
        continue;
      }
      buf += c;
      i++;
    }
    out.push(buf);
    return out;
  }
}

/**
 * 纯 ArkTS 的 JSONPath 引擎。
 * 全部静态方法，无状态；解析结果按路径字符串缓存（书源规则在同一章里会被反复求值）。
 */
export class JsonPath {
  // ────────────────────────── 主入口 ──────────────────────────

  /** JSON 文本 → 动态结构（失败返回 null，对应上游 JsonPath.parse 前的解析） */
  static parse(json: string): ESObject {
    return JsonUtils.parseValue(json);
  }

  /** 路径 → 全部匹配节点（扁平列表，顺序即求值顺序；无匹配返回空数组） */
  static select(root: ESObject, path: string): ESObject[] {
    if (root === null || root === undefined) {
      return [];
    }
    if (path === null || path === undefined) {
      return [];
    }
    const src: string = path.trim();
    if (src.length === 0) {
      return [];
    }
    const steps: JPSegment[] = JsonPath.compile(src);
    if (steps.length === 0) {
      if (src === '$' || src === '@' || src === '$.' || src === '@.') {
        return [root];
      }
      return [];
    }
    return JsonPath.applySteps([root], steps, root);
  }

  /** 路径 → 第一个匹配（对应"函数式取第一项"的用法：$.list[*].name 拿首项） */
  static read(root: ESObject, path: string): ESObject {
    const hits: ESObject[] = JsonPath.select(root, path);
    return hits.length === 0 ? null : hits[0];
  }

  /** 对应 ctx.read(rule) 里"结果是对象"的分支；不是对象返回 null */
  static readObject(root: ESObject, path: string): ESObject {
    const v: ESObject = JsonPath.read(root, path);
    return JsonUtils.isPlainObject(v) ? v : null;
  }

  /**
   * 对应 getList(rule)：结果本身是数组时展开返回该数组，否则把匹配节点装成数组。
   * 无匹配返回空数组（上游返回空 ArrayList）。
   */
  static readList(root: ESObject, path: string): ESObject[] {
    const hits: ESObject[] = JsonPath.select(root, path);
    if (hits.length === 0) {
      return [];
    }
    if (hits.length === 1 && Array.isArray(hits[0])) {
      return hits[0] as ESObject[];
    }
    return hits;
  }

  /**
   * 对应 getString(rule)：单值是数组时逐项用 "\n" 连接；多匹配同样用 "\n" 连接。
   * 无匹配返回 null（上游返回 null）。
   */
  static readString(root: ESObject, path: string): string | null {
    const hits: ESObject[] = JsonPath.select(root, path);
    if (hits.length === 0) {
      return null;
    }
    if (hits.length === 1 && Array.isArray(hits[0])) {
      const arr: ESObject[] = hits[0] as ESObject[];
      const parts: string[] = [];
      for (let i = 0; i < arr.length; i++) {
        parts.push(JsonPath.stringifyNode(arr[i]));
      }
      return parts.join('\n');
    }
    const parts: string[] = [];
    for (let i = 0; i < hits.length; i++) {
      parts.push(JsonPath.stringifyNode(hits[i]));
    }
    return parts.join('\n');
  }

  /** readString 的默认值版本（书源 debug 面板里少判空） */
  static readStringOr(root: ESObject, path: string, def: string): string {
    const v: string | null = JsonPath.readString(root, path);
    return v === null ? def : v;
  }

  /**
   * 对应 getStringList(rule)：单数组逐项、标量单值。
   * 无匹配返回空数组（上游返回空 ArrayList）。
   */
  static readStringList(root: ESObject, path: string): string[] {
    const hits: ESObject[] = JsonPath.select(root, path);
    const out: string[] = [];
    if (hits.length === 0) {
      return out;
    }
    if (hits.length === 1 && Array.isArray(hits[0])) {
      const arr: ESObject[] = hits[0] as ESObject[];
      for (let i = 0; i < arr.length; i++) {
        out.push(JsonPath.stringifyNode(arr[i]));
      }
      return out;
    }
    for (let i = 0; i < hits.length; i++) {
      out.push(JsonPath.stringifyNode(hits[i]));
    }
    return out;
  }

  /** 数字取值（章节数、价格这类）；非数字回 def */
  static readNumber(root: ESObject, path: string, def: number): number {
    return JsonUtils.toFloatValue(JsonPath.read(root, path), def);
  }

  /** 布尔取值；"true"/"1" 也认（复用 JsonUtils 的宽松语义） */
  static readBoolean(root: ESObject, path: string, def: boolean): boolean {
    return JsonUtils.toBooleanValue(JsonPath.read(root, path), def);
  }

  /** 路径是否能取到值（值本身是 null 也算取到） */
  static exists(root: ESObject, path: string): boolean {
    return JsonPath.select(root, path).length > 0;
  }

  /** 路径合法性检查：'' = 合法，否则是错误原因（书源编辑面板可直接展示） */
  static validate(path: string): string {
    if (path === null || path === undefined) {
      return '路径为 null';
    }
    const src: string = path.trim();
    if (src.length === 0) {
      return '路径为空';
    }
    const parser: JsonPathParser = new JsonPathParser(src);
    const steps: JPSegment[] = parser.parsePath();
    if (parser.error.length > 0) {
      return parser.error;
    }
    if (steps.length === 0 && src !== '$' && src !== '@' && src !== '$.' && src !== '@.') {
      return '路径未解析出任何节点';
    }
    return '';
  }

  /** 路径 → 步骤数组（带缓存；引擎/调试面板可复用，避免重复解析） */
  static compile(path: string): JPSegment[] {
    const cached: JPSegment[] | undefined = SEGMENT_CACHE.get(path);
    if (cached !== undefined) {
      return cached;
    }
    const parser: JsonPathParser = new JsonPathParser(path);
    const steps: JPSegment[] = parser.parsePath();
    if (SEGMENT_CACHE.size >= SEGMENT_CACHE_LIMIT) {
      SEGMENT_CACHE.clear();
    }
    SEGMENT_CACHE.set(path, steps);
    return steps;
  }

  /** 动态值 → 展示字符串（标量走 JsonUtils，对象/数组走 JSON） */
  static stringifyNode(value: ESObject): string {
    if (value === null || value === undefined) {
      return 'null';
    }
    const kind: string = typeof value;
    if (kind === 'string') {
      return value as string;
    }
    if (kind === 'object') {
      return JsonUtils.stringify(value);
    }
    return JsonUtils.toStringValue(value, '');
  }

  // ────────────────────────── 求值 ──────────────────────────

  /** 依次套用步骤；每一步的输入输出都是节点列表 */
  private static applySteps(nodes: ESObject[], steps: JPSegment[], root: ESObject): ESObject[] {
    let cur: ESObject[] = nodes;
    for (let i = 0; i < steps.length; i++) {
      cur = JsonPath.applyStep(cur, steps[i], root);
      if (cur.length === 0) {
        // 后续步骤只可能产出空集（FILTER/FUNCTION 在此之后也没有输入了）
        break;
      }
    }
    return cur;
  }

  private static applyStep(nodes: ESObject[], seg: JPSegment, root: ESObject): ESObject[] {
    if (seg.kind === JPKind.CHILD) {
      return JsonPath.collectKeys(nodes, seg);
    }
    if (seg.kind === JPKind.WILDCARD) {
      return JsonPath.collectWildcard(nodes);
    }
    if (seg.kind === JPKind.RECURSIVE) {
      return JsonPath.collectRecursive(nodes, seg);
    }
    if (seg.kind === JPKind.SLICE) {
      return JsonPath.collectSlice(nodes, seg);
    }
    if (seg.kind === JPKind.FILTER) {
      return JsonPath.collectFilter(nodes, seg, root);
    }
    if (seg.kind === JPKind.LAST_INDEX) {
      return JsonPath.collectLastIndex(nodes, seg);
    }
    if (seg.kind === JPKind.SCRIPT_INDEX) {
      return JsonPath.collectScriptIndex(nodes, seg);
    }
    if (seg.kind === JPKind.FUNCTION) {
      return JsonPath.applyFunction(nodes, seg);
    }
    return [];
  }

  /** `.name` / `[0]` / `[0,2]` / `['a','b']` */
  private static collectKeys(nodes: ESObject[], seg: JPSegment): ESObject[] {
    const out: ESObject[] = [];
    for (let n = 0; n < nodes.length; n++) {
      const node: ESObject = nodes[n];
      if (Array.isArray(node)) {
        const arr: ESObject[] = node as ESObject[];
        for (let k = 0; k < seg.keys.length; k++) {
          const key: JPKey = seg.keys[k];
          let idx: number = 0;
          if (key.isIndex) {
            idx = key.index;
          } else {
            const parsed: number = JsonPath.asArrayIndex(key.name);
            if (parsed === -2147483648) {
              continue;
            }
            idx = parsed;
          }
          if (idx < 0) {
            idx = arr.length + idx;
          }
          if (idx >= 0 && idx < arr.length) {
            out.push(arr[idx]);
          }
        }
        continue;
      }
      if (!JsonUtils.isPlainObject(node)) {
        continue;
      }
      const rec: Record<string, ESObject> = node as Record<string, ESObject>;
      for (let k = 0; k < seg.keys.length; k++) {
        const key: JPKey = seg.keys[k];
        const name: string = key.isIndex ? key.index.toString() : key.name;
        if (Object.keys(rec).indexOf(name) >= 0) {
          out.push(rec[name]);
        }
      }
    }
    return out;
  }

  /** `.*` / `[*]`：对象取所有值，数组取所有元素 */
  private static collectWildcard(nodes: ESObject[]): ESObject[] {
    const out: ESObject[] = [];
    for (let n = 0; n < nodes.length; n++) {
      const node: ESObject = nodes[n];
      if (Array.isArray(node)) {
        const arr: ESObject[] = node as ESObject[];
        for (let i = 0; i < arr.length; i++) {
          out.push(arr[i]);
        }
        continue;
      }
      if (!JsonUtils.isPlainObject(node)) {
        continue;
      }
      const rec: Record<string, ESObject> = node as Record<string, ESObject>;
      const keys: string[] = Object.keys(rec);
      for (let i = 0; i < keys.length; i++) {
        out.push(rec[keys[i]]);
      }
    }
    return out;
  }

  /** `..name` / `..*`：先取自身与全部后代，再对每个节点套一次子选择 */
  private static collectRecursive(nodes: ESObject[], seg: JPSegment): ESObject[] {
    const out: ESObject[] = [];
    for (let n = 0; n < nodes.length; n++) {
      const all: ESObject[] = [];
      JsonPath.collectSelfAndDescendants(nodes[n], all, 0);
      for (let i = 0; i < all.length; i++) {
        const node: ESObject = all[i];
        if (seg.wildcard) {
          const children: ESObject[] = JsonPath.collectWildcard([node]);
          for (let c = 0; c < children.length; c++) {
            out.push(children[c]);
          }
          continue;
        }
        if (!JsonUtils.isPlainObject(node)) {
          continue;
        }
        const rec: Record<string, ESObject> = node as Record<string, ESObject>;
        if (Object.keys(rec).indexOf(seg.name) >= 0) {
          out.push(rec[seg.name]);
        }
      }
    }
    return out;
  }

  /** 自身 + 全部后代（先序）；depth 上限防畸形数据打穿栈 */
  private static collectSelfAndDescendants(node: ESObject, out: ESObject[], depth: number): void {
    if (node === null || node === undefined || depth > MAX_DEPTH) {
      return;
    }
    out.push(node);
    if (Array.isArray(node)) {
      const arr: ESObject[] = node as ESObject[];
      for (let i = 0; i < arr.length; i++) {
        JsonPath.collectSelfAndDescendants(arr[i], out, depth + 1);
      }
      return;
    }
    if (!JsonUtils.isPlainObject(node)) {
      return;
    }
    const rec: Record<string, ESObject> = node as Record<string, ESObject>;
    const keys: string[] = Object.keys(rec);
    for (let i = 0; i < keys.length; i++) {
      JsonPath.collectSelfAndDescendants(rec[keys[i]], out, depth + 1);
    }
  }

  /** `[start:end:step]`，语义同 Python 切片（负下标从尾部数） */
  private static collectSlice(nodes: ESObject[], seg: JPSegment): ESObject[] {
    const out: ESObject[] = [];
    const stride: number = seg.stepSize === 0 ? 1 : seg.stepSize;
    for (let n = 0; n < nodes.length; n++) {
      const node: ESObject = nodes[n];
      if (!Array.isArray(node)) {
        continue;
      }
      const arr: ESObject[] = node as ESObject[];
      const len: number = arr.length;
      let start: number = 0;
      let end: number = 0;
      if (seg.hasStart) {
        start = seg.start;
        if (start < 0) {
          start += len;
        }
      } else {
        start = stride > 0 ? 0 : len - 1;
      }
      if (seg.hasEnd) {
        end = seg.end;
        if (end < 0) {
          end += len;
        }
      } else {
        // 反向切片的默认终点是"数组头之前"，负一层归一化不能碰它
        end = stride > 0 ? len : -1;
      }
      if (stride > 0) {
        if (start < 0) {
          start = 0;
        }
        if (end > len) {
          end = len;
        }
        for (let i = start; i < end; i += stride) {
          if (i >= 0 && i < len) {
            out.push(arr[i]);
          }
        }
        continue;
      }
      if (start > len - 1) {
        start = len - 1;
      }
      if (end < -1) {
        end = -1;
      }
      for (let i = start; i > end; i += stride) {
        if (i >= 0 && i < len) {
          out.push(arr[i]);
        }
      }
    }
    return out;
  }

  /**
   * `[(@.表达式)]`：脚本下标。
   *
   * 语义对齐 jayway 的 `evalScriptIndex`：对每个当前容器求值一次表达式，
   * 结果当数组下标用；负数从末尾算（-1 = 最后一个）。
   * 表达式里 `@` 代表**当前容器自身**（不是父级），这是 jayway 的约定。
   *
   * 求值交给 @js 解释器：`@` → `__jp_cur`，容器以 JSON 文本注入。
   * 拿不到数字 / 越界 / 表达式非法 → 跳过该容器（不抛错，与其它取值失败一致）。
   */
  private static collectScriptIndex(nodes: ESObject[], seg: JPSegment): ESObject[] {
    const out: ESObject[] = [];
    for (let n = 0; n < nodes.length; n++) {
      const node: ESObject = nodes[n];
      if (!Array.isArray(node)) {
        continue;
      }
      const arr: ESObject[] = node as ESObject[];
      const idx: number = JsonPath.evalScriptIndexExpr(seg.script, arr);
      if (idx === Number.MIN_SAFE_INTEGER) {
        continue;
      }
      const real: number = idx < 0 ? arr.length + idx : idx;
      if (real >= 0 && real < arr.length) {
        out.push(arr[real]);
      }
    }
    return out;
  }

  /** 跑一条脚本下标表达式，返回整数下标；失败返回 MIN_SAFE_INTEGER 作哨兵 */
  private static evalScriptIndexExpr(script: string, current: ESObject[]): number {
    const replaced: string = script.split('@').join('__jp_cur');
    const code: string = 'var __jp_cur = JSON.parse(__jp_json);\n'
      + 'var __jp_v = (' + replaced + ');\n'
      + 'String(__jp_v);';
    let text: string = '';
    try {
      const bindings: Map<string, string> = new Map<string, string>();
      bindings.set('__jp_json', JSON.stringify(current));
      text = evalJsSync(code, bindings);
    } catch (raw) {
      // 表达式非法（书源里可能是拼错）：当作取不到，不影响整条规则
      return Number.MIN_SAFE_INTEGER;
    }
    const num: number = Number.parseInt(text.trim(), 10);
    if (Number.isNaN(num)) {
      return Number.MIN_SAFE_INTEGER;
    }
    return Math.trunc(num);
  }

  /** `[(@.length-1)]`：倒数第 N 个 */
  private static collectLastIndex(nodes: ESObject[], seg: JPSegment): ESObject[] {
    const out: ESObject[] = [];
    for (let n = 0; n < nodes.length; n++) {
      const node: ESObject = nodes[n];
      if (!Array.isArray(node)) {
        continue;
      }
      const arr: ESObject[] = node as ESObject[];
      const idx: number = arr.length - 1 - seg.lastOffset;
      if (idx >= 0 && idx < arr.length) {
        out.push(arr[idx]);
      }
    }
    return out;
  }

  /** `[?(...)]`：对数组元素 / 对象各字段值求值，保留通过的 */
  private static collectFilter(nodes: ESObject[], seg: JPSegment, root: ESObject): ESObject[] {
    const out: ESObject[] = [];
    for (let n = 0; n < nodes.length; n++) {
      const node: ESObject = nodes[n];
      if (Array.isArray(node)) {
        const arr: ESObject[] = node as ESObject[];
        for (let i = 0; i < arr.length; i++) {
          if (JsonPath.evalExpr(seg.filter, arr[i], root)) {
            out.push(arr[i]);
          }
        }
        continue;
      }
      if (!JsonUtils.isPlainObject(node)) {
        continue;
      }
      const rec: Record<string, ESObject> = node as Record<string, ESObject>;
      const keys: string[] = Object.keys(rec);
      for (let i = 0; i < keys.length; i++) {
        const v: ESObject = rec[keys[i]];
        if (JsonPath.evalExpr(seg.filter, v, root)) {
          out.push(v);
        }
      }
    }
    return out;
  }

  /** 尾部函数：length/size/keys/first/last/min/max/sum/avg */
  private static applyFunction(nodes: ESObject[], seg: JPSegment): ESObject[] {
    const out: ESObject[] = [];
    const name: string = seg.name;
    if (name === 'length' || name === 'size') {
      if (nodes.length === 1) {
        const only: ESObject = nodes[0];
        if (Array.isArray(only)) {
          out.push((only as ESObject[]).length);
        } else if (JsonUtils.isPlainObject(only)) {
          out.push(Object.keys(only as Record<string, ESObject>).length);
        } else {
          out.push(nodes.length);
        }
      } else {
        out.push(nodes.length);
      }
      return out;
    }
    if (name === 'keys') {
      if (nodes.length === 1 && JsonUtils.isPlainObject(nodes[0])) {
        const keys: string[] = Object.keys(nodes[0] as Record<string, ESObject>);
        const arr: ESObject[] = [];
        for (let i = 0; i < keys.length; i++) {
          arr.push(keys[i]);
        }
        out.push(arr);
      }
      return out;
    }
    if (name === 'first' || name === 'last') {
      if (nodes.length === 1 && Array.isArray(nodes[0])) {
        const arr: ESObject[] = nodes[0] as ESObject[];
        if (arr.length > 0) {
          out.push(name === 'first' ? arr[0] : arr[arr.length - 1]);
        }
        return out;
      }
      if (nodes.length > 0) {
        out.push(name === 'first' ? nodes[0] : nodes[nodes.length - 1]);
      }
      return out;
    }
    const numbers: number[] = [];
    JsonPath.collectNumbers(nodes, numbers, 0);
    if (numbers.length === 0) {
      return out;
    }
    let acc: number = numbers[0];
    if (name === 'min' || name === 'max') {
      for (let i = 1; i < numbers.length; i++) {
        acc = name === 'min' ? Math.min(acc, numbers[i]) : Math.max(acc, numbers[i]);
      }
      out.push(acc);
      return out;
    }
    if (name === 'sum' || name === 'avg') {
      let sum: number = numbers[0];
      for (let i = 1; i < numbers.length; i++) {
        sum += numbers[i];
      }
      out.push(name === 'sum' ? sum : sum / numbers.length);
      return out;
    }
    // 不认识的函数：不猜，返回空集
    return [];
  }

  /** 收集数字（数组展开一层，深层不递归，够用且不会误吞结构） */
  private static collectNumbers(nodes: ESObject[], out: number[], depth: number): void {
    if (depth > MAX_DEPTH) {
      return;
    }
    for (let i = 0; i < nodes.length; i++) {
      const v: ESObject = nodes[i];
      if (typeof v === 'number') {
        const n: number = v as number;
        if (Number.isFinite(n)) {
          out.push(n);
        }
        continue;
      }
      if (Array.isArray(v)) {
        JsonPath.collectNumbers(v as ESObject[], out, depth + 1);
        continue;
      }
      if (JsonUtils.isPlainObject(v)) {
        JsonPath.collectNumbers(JsonPath.collectWildcard([v]), out, depth + 1);
      }
    }
  }

  // ────────────────────────── 过滤器求值 ──────────────────────────

  private static evalExpr(expr: JPExpr | null, current: ESObject, root: ESObject): boolean {
    if (expr === null) {
      return true;
    }
    if (expr.kind === JPExprKind.AND) {
      return JsonPath.evalExpr(expr.a, current, root) && JsonPath.evalExpr(expr.b, current, root);
    }
    if (expr.kind === JPExprKind.OR) {
      return JsonPath.evalExpr(expr.a, current, root) || JsonPath.evalExpr(expr.b, current, root);
    }
    if (expr.kind === JPExprKind.NOT) {
      return !JsonPath.evalExpr(expr.a, current, root);
    }
    if (expr.kind === JPExprKind.TRUTHY) {
      const l: JPValue = JsonPath.resolveOperand(expr.left, current, root);
      if (!l.exists) {
        return false;
      }
      return JsonPath.isTruthy(l.value);
    }
    if (expr.kind === JPExprKind.COMPARE) {
      return JsonPath.evalCompare(expr, current, root);
    }
    return false;
  }

  private static evalCompare(expr: JPExpr, current: ESObject, root: ESObject): boolean {
    const op: string = expr.op;
    const left: JPValue = JsonPath.resolveOperand(expr.left, current, root);
    const right: JPValue = JsonPath.resolveOperand(expr.right, current, root);
    const rightOp: JPOperand | null = expr.right;

    if (op === 'in') {
      if (rightOp !== null && rightOp.isArray) {
        for (let i = 0; i < rightOp.arrayValue.length; i++) {
          if (JsonPath.looseEquals(left.value, rightOp.arrayValue[i])) {
            return true;
          }
        }
        return false;
      }
      return JsonPath.looseEquals(left.value, right.value);
    }
    if (op === '=~') {
      if (!left.exists) {
        return false;
      }
      const text: string = JsonPath.stringifyNode(left.value);
      if (rightOp !== null && rightOp.isRegex) {
        return JsonPath.matchRegex(text, rightOp.regexBody, rightOp.regexFlags);
      }
      if (!right.exists) {
        return false;
      }
      return JsonPath.matchRegex(text, JsonPath.stringifyNode(right.value), '');
    }
    if (!left.exists) {
      // 缺值：只有 != 成立（对应 jayway 里 null != x 为真），其余比较都不成立
      if (op === '!=') {
        return right.value !== null && right.value !== undefined;
      }
      return false;
    }
    if (!right.exists) {
      return false;
    }
    if (op === '==') {
      return JsonPath.looseEquals(left.value, right.value);
    }
    if (op === '!=') {
      return !JsonPath.looseEquals(left.value, right.value);
    }
    const ln: number = JsonPath.toNumberOrNaN(left.value);
    const rn: number = JsonPath.toNumberOrNaN(right.value);
    if (!Number.isNaN(ln) && !Number.isNaN(rn)) {
      if (op === '>') {
        return ln > rn;
      }
      if (op === '>=') {
        return ln >= rn;
      }
      if (op === '<') {
        return ln < rn;
      }
      if (op === '<=') {
        return ln <= rn;
      }
      return false;
    }
    // 非数字：按字符串比较（版本号、日期这类书源里也常见）
    const ls: string = JsonPath.stringifyNode(left.value);
    const rs: string = JsonPath.stringifyNode(right.value);
    if (op === '>') {
      return ls > rs;
    }
    if (op === '>=') {
      return ls >= rs;
    }
    if (op === '<') {
      return ls < rs;
    }
    if (op === '<=') {
      return ls <= rs;
    }
    return false;
  }

  /** 操作数求值：路径从 current（或 root）出发，字面量原样 */
  private static resolveOperand(op: JPOperand | null, current: ESObject, root: ESObject): JPValue {
    if (op === null) {
      return new JPValue(false, null);
    }
    if (op.isArray) {
      const arr: ESObject[] = [];
      for (let i = 0; i < op.arrayValue.length; i++) {
        arr.push(op.arrayValue[i]);
      }
      return new JPValue(true, arr);
    }
    if (!op.isPath) {
      return new JPValue(true, op.value);
    }
    const base: ESObject = op.absolute ? root : current;
    const hits: ESObject[] = JsonPath.applySteps([base], op.path, root);
    if (hits.length === 0) {
      return new JPValue(false, null);
    }
    return new JPValue(true, hits[0]);
  }

  /** 宽松相等：数字/数字字符串按数值比，布尔按真假词比，其余按字符串比 */
  private static looseEquals(a: ESObject, b: ESObject): boolean {
    const aNull: boolean = a === null || a === undefined;
    const bNull: boolean = b === null || b === undefined;
    if (aNull && bNull) {
      return true;
    }
    if (aNull || bNull) {
      return false;
    }
    if (typeof a === 'object' || typeof b === 'object') {
      return JsonUtils.stringify(a) === JsonUtils.stringify(b);
    }
    const an: number = JsonPath.toNumberOrNaN(a);
    const bn: number = JsonPath.toNumberOrNaN(b);
    if (!Number.isNaN(an) && !Number.isNaN(bn)) {
      return an === bn;
    }
    return JsonPath.stringifyNode(a) === JsonPath.stringifyNode(b);
  }

  /** 数字或数字字符串 → number；其余 NaN */
  private static toNumberOrNaN(v: ESObject): number {
    if (v === null || v === undefined) {
      return Number.NaN;
    }
    const kind: string = typeof v;
    if (kind === 'number') {
      const n: number = v as number;
      return Number.isFinite(n) ? n : Number.NaN;
    }
    if (kind === 'string') {
      const s: string = (v as string).trim();
      if (s.length === 0) {
        return Number.NaN;
      }
      const n: number = Number(s);
      return Number.isNaN(n) ? Number.NaN : n;
    }
    return Number.NaN;
  }

  /** 存在性判定的"真"：非 null / 非 false，其余（含 0 与空串）都算有值 */
  private static isTruthy(v: ESObject): boolean {
    if (v === null || v === undefined) {
      return false;
    }
    if (typeof v === 'boolean') {
      return v as boolean;
    }
    return true;
  }

  private static matchRegex(text: string, pattern: string, flags: string): boolean {
    // P1: 书源手写的正则走安全编译，拒绝灾难性回溯结构
    const re: RegExp | null = safeCompile(pattern, flags);
    return re !== null && re.test(text);
  }

  // ────────────────────────── 小工具 ──────────────────────────

  /** 纯数字字段名 → 数组下标；非数字返回 Array 下界的哨兵值 -2147483648 */
  private static asArrayIndex(name: string): number {
    if (!JsonPathParser.isIntegerToken(name)) {
      return -2147483648;
    }
    const n: number = Number.parseInt(name, 10);
    return Number.isNaN(n) ? -2147483648 : n;
  }
}

/**
 * 对应上游的 ReadContext：解析一次、多次取值。
 * 书源规则里同一条 JSON 会反复套不同规则，缓存解析结果能省掉重复 JSON.parse。
 */
export class JsonPathContext {
  private root: ESObject = null;
  private parsed: boolean = false;

  /** JSON 文本 → 上下文；文本非法时上下文为空（read 全返回 null，不抛） */
  static fromText(json: string): JsonPathContext {
    const ctx: JsonPathContext = new JsonPathContext();
    ctx.root = JsonUtils.parseValue(json);
    ctx.parsed = ctx.root !== null && ctx.root !== undefined;
    return ctx;
  }

  /** 已解析的动态值 → 上下文 */
  static fromValue(value: ESObject): JsonPathContext {
    const ctx: JsonPathContext = new JsonPathContext();
    ctx.root = value;
    ctx.parsed = value !== null && value !== undefined;
    return ctx;
  }

  /** 当前根值（可能是 null） */
  getRoot(): ESObject {
    return this.root;
  }

  /** 解析是否成功（对应上游 JsonPath.parse 抛不抛） */
  isValid(): boolean {
    return this.parsed;
  }

  select(path: string): ESObject[] {
    return JsonPath.select(this.root, path);
  }

  read(path: string): ESObject {
    return JsonPath.read(this.root, path);
  }

  readObject(path: string): ESObject {
    return JsonPath.readObject(this.root, path);
  }

  readList(path: string): ESObject[] {
    return JsonPath.readList(this.root, path);
  }

  readString(path: string): string | null {
    return JsonPath.readString(this.root, path);
  }

  readStringOr(path: string, def: string): string {
    return JsonPath.readStringOr(this.root, path, def);
  }

  readStringList(path: string): string[] {
    return JsonPath.readStringList(this.root, path);
  }

  readNumber(path: string, def: number): number {
    return JsonPath.readNumber(this.root, path, def);
  }

  readBoolean(path: string, def: boolean): boolean {
    return JsonPath.readBoolean(this.root, path, def);
  }

  exists(path: string): boolean {
    return JsonPath.exists(this.root, path);
  }
}
