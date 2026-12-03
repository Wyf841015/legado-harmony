/**
 * 迁移自 legado 依赖的 jsoup 选择器：
 *   org.jsoup.select.QueryParser      → SelectorParser（本文件的选择器编译器，带缓存）
 *   org.jsoup.select.Evaluator        → SimpleSelector 家族（每个类对应一个 Evaluator）
 *   org.jsoup.select.StructuralEvaluator → Child / Parent / ImmediatePreviousSibling /
 *                                         PreviousSibling / Has / Not / Root
 *   org.jsoup.select.Collector        → CssSelector.select
 *   org.jsoup.select.Selector         → CssSelector（对外门面 + 编译缓存）
 * 调用点：model/analyzeRule/AnalyzeByJSoup.kt 的 element.select(rule) / elements.select("script")。
 *
 * 支持范围（以 AnalyzeByJSoup.kt 实际会喂进来的书源规则为准，不追求 100% CSS3）：
 *   标签 / `*` / `.class` / `#id`
 *   [a] [a=b] [a!=b] [a^=b] [a$=b] [a*=b] [a~=b]（jsoup 里 ~= 是**纯正则**：值按正则
 *   字面量原样保留、不做 CSS 转义，编译失败才退回整词匹配；属性值比较按 jsoup 的
 *   忽略大小写语义；`[a!=b]` 把缺失属性
 *   当 '' 参与比较，故不含该属性的元素也会命中 —— 与 jsoup AttributeWithValueNot 一致）
 *   后代（空格）/ 子（>）/ 相邻兄弟（+）/ 一般兄弟（~）/ 逗号分组（结果按组顺序去重合并）
 *   :nth-child(an+b) :nth-last-child(an+b) :first-child :last-child :only-child
 *   :nth-of-type(an+b) :nth-last-of-type(an+b) :first-of-type :last-of-type :only-of-type
 *   :empty :root
 *   :is(选择器列表)                                 ← jsoup 1.16+
 *   :containsWholeText / :containsWholeOwnText      ← 不折叠空白
 *   :matchesWholeText  / :matchesWholeOwnText
 *   :contains(text) :containsOwn(text) :matches(regex) :matchesOwn(regex)
 *   :containsData(text) :not(sel) :has(sel)
 *   :eq(n) :lt(n) :gt(n) —— jsoup 的 IndexEquals / IndexLessThan / IndexGreaterThan，
 *     语义是**元素兄弟下标**（elementSiblingIndex）比较，不是「结果集下标」。书源规则里
 *     `div.item:eq(0)` = 每个父节点下的第一个 item，必须按这个语义实现，否则与 legado 不一致。
 *   :first / :last / :even / :odd 作为便利别名（:first 等价 :eq(0)，:last 等价 :last-child）
 *
 * 不实现（书源规则不会用到，且实现成本高）：:has 之外的相对选择器、`:nth-child` 的 `of sel`
 * 语法、属性选择器的 ` i`/` s` 大小写标志、伪元素 ::before/::after、:hover 之类动态伪类。
 *
 * 差异：
 *   · jsoup 的 Evaluator 是对 (root, element) 双参求值；这里把祖先/兄弟回溯直接写在
 *     SelectorGroup.matchAt 里，等价且少一层抽象。`:has` 用 boundary 参数把回溯限制在
 *     宿主子树内（对应 jsoup 的 Has 语义）。
 *   · **编译缓存**：同一个 selector 字符串只 tokenize/编译一次（Map 缓存，上限 512 条，
 *     满了整体清空，避免书源数量多时无界增长）。
 *   · 只依赖 CssSelectableNode 接口，不 import HtmlNode —— 依赖方向单一（HtmlNode → 本文件），
 *     不会产生 ArkTS 循环 import。
 *   · 纯字符串处理，不碰任何 ohos API。
 */

/** 选择器引擎对 DOM 的最小契约（HtmlNode 实现它，本文件不反向依赖 HtmlNode） */
export interface CssSelectableNode {
  /** 元素名；文本/注释节点为空串 */
  readonly tagName: string;
  isElement(): boolean;
  /** 属性值；缺失返回 '' */
  attr(key: string): string;
  hasAttr(key: string): boolean;
  /** 子树文本（空白折叠） */
  text(): string;
  /** 仅直接子文本 */
  ownText(): string;
  /** 原始数据：script/style 文本、注释等（对应 jsoup 的 Element.data()） */
  data(): string;
  /** 未折叠的全文（对应 jsoup 的 Element.wholeText()） */
  wholeText(): string;
  /** 未折叠的自身直接文本（对应 jsoup 的 Element.wholeOwnText()） */
  wholeOwnText(): string;
  parentNode(): CssSelectableNode | null;
  childNodes(): CssSelectableNode[];
  /** 在元素兄弟中的下标（0 起） */
  elementSiblingIndex(): number;
  nextElementSibling(): CssSelectableNode | null;
  previousElementSibling(): CssSelectableNode | null;
}

/** 组合符 */
export enum SelectorCombinator {
  /** 后代：`A B` */
  DESCENDANT = 0,
  /** 子：`A > B` */
  CHILD = 1,
  /** 相邻兄弟：`A + B` */
  ADJACENT = 2,
  /** 一般兄弟：`A ~ B` */
  GENERAL = 3
}

/** 属性选择器的匹配方式 */
export enum AttributeMatchKind {
  EXISTS = 0,
  EQUALS = 1,
  NOT_EQUALS = 2,
  STARTS_WITH = 3,
  ENDS_WITH = 4,
  CONTAINS = 5,
  /** jsoup 的 `[attr~=regex]` */
  REGEX = 6
}

/** 结构伪类 */
export enum StructuralKind {
  FIRST_CHILD = 0,
  LAST_CHILD = 1,
  ONLY_CHILD = 2,
  NTH_CHILD = 3,
  NTH_LAST_CHILD = 4,
  FIRST_OF_TYPE = 5,
  LAST_OF_TYPE = 6,
  ONLY_OF_TYPE = 7,
  NTH_OF_TYPE = 8,
  EMPTY = 9,
  ROOT = 10,
  NTH_LAST_OF_TYPE = 11
}

/** 下标伪类（jsoup 的 IndexEvaluator 家族） */
export enum IndexKind {
  EQ = 0,
  LT = 1,
  GT = 2
}

/** an+b 表达式（:nth-child(2n+1) 之类） */
export interface NthExpression {
  a: number;
  b: number;
}

/** 单个简单选择器（对应一个 jsoup Evaluator） */
export interface SimpleSelector {
  matches(node: CssSelectableNode): boolean;
}

/** CSS 空白判定 */
function isCssSpaceCode(code: number): boolean {
  return code === 32 || code === 9 || code === 10 || code === 12 || code === 13;
}

/** 搜索用归一化：小写 + 空白折叠（对齐 jsoup ContainsText 的预处理） */
function normaliseForSearch(text: string): string {
  let out: string = '';
  let lastIsSpace: boolean = true;
  for (let i = 0; i < text.length; i++) {
    if (isCssSpaceCode(text.charCodeAt(i))) {
      if (!lastIsSpace) {
        out += ' ';
        lastIsSpace = true;
      }
    } else {
      out += text.charAt(i);
      lastIsSpace = false;
    }
  }
  return out.length > 0 && out.charCodeAt(out.length - 1) === 32 ? out.substring(0, out.length - 1) : out;
}

/** an+b 是否命中 1 起的位置 */
function matchesAnPlusB(position: number, expr: NthExpression): boolean {
  if (expr.a === 0) {
    return position === expr.b;
  }
  const diff: number = position - expr.b;
  if (diff % expr.a !== 0) {
    return false;
  }
  return diff / expr.a >= 0;
}

/** 元素节点的深度优先收集（含 root 自身，对齐 jsoup Collector 的行为） */
function collectElementCandidates(root: CssSelectableNode): CssSelectableNode[] {
  const out: CssSelectableNode[] = [];
  collectElementsInto(root, out, true);
  return out;
}

function collectElementsInto(node: CssSelectableNode, out: CssSelectableNode[], includeSelf: boolean): void {
  if (includeSelf && node.isElement()) {
    out.push(node);
  }
  for (const child of node.childNodes()) {
    if (child.isElement()) {
      collectElementsInto(child, out, true);
    }
  }
}

// ══════════════════════════ 简单选择器 ══════════════════════════

/** 标签名 / `*` */
export class TagSelector implements SimpleSelector {
  private readonly tag: string;

  constructor(tag: string) {
    this.tag = tag.toLowerCase();
  }

  matches(node: CssSelectableNode): boolean {
    if (this.tag === '*') {
      return true;
    }
    return node.tagName.toLowerCase() === this.tag;
  }
}

/** `#id` */
export class IdSelector implements SimpleSelector {
  private readonly id: string;

  constructor(id: string) {
    this.id = id;
  }

  matches(node: CssSelectableNode): boolean {
    return node.attr('id') === this.id;
  }
}

/** `.class`：按空白切词整词比较（jsoup Element.hasClass，大小写敏感） */
export class ClassSelector implements SimpleSelector {
  private readonly className: string;

  constructor(className: string) {
    this.className = className;
  }

  matches(node: CssSelectableNode): boolean {
    const raw: string = node.attr('class');
    if (raw.length === 0) {
      return false;
    }
    const len: number = raw.length;
    let i: number = 0;
    while (i < len) {
      while (i < len && isCssSpaceCode(raw.charCodeAt(i))) {
        i++;
      }
      let end: number = i;
      while (end < len && !isCssSpaceCode(raw.charCodeAt(end))) {
        end++;
      }
      if (end > i && raw.substring(i, end) === this.className) {
        return true;
      }
      i = end;
    }
    return false;
  }
}

/**
 * 属性选择器。
 * 值比较按 jsoup 的语义：忽略大小写（jsoup 的 AttributeWithValue 系列都用 equalsIgnoreCase /
 * toLowerCase().startsWith）。`[a~=v]` 在 jsoup 里是正则，这里「正则命中 OR 整词命中」取或，
 * 既兼容 jsoup 书源也兼容 CSS 写法。
 */
export class AttributeSelector implements SimpleSelector {
  private readonly key: string;
  private readonly value: string;
  private readonly lowerValue: string;
  private readonly kind: AttributeMatchKind;
  private readonly regex: RegExp | null;

  constructor(key: string, value: string, kind: AttributeMatchKind) {
    this.key = key.toLowerCase();
    this.value = value;
    this.lowerValue = value.toLowerCase();
    this.kind = kind;
    let compiled: RegExp | null = null;
    if (kind === AttributeMatchKind.REGEX && value.length > 0) {
      try {
        compiled = new RegExp(value);
      } catch (error) {
        compiled = null;
      }
    }
    this.regex = compiled;
  }

  matches(node: CssSelectableNode): boolean {
    if (this.kind === AttributeMatchKind.EXISTS) {
      return node.hasAttr(this.key);
    }
    const actual: string = node.attr(this.key);
    const lowerActual: string = actual.toLowerCase();
    if (this.kind === AttributeMatchKind.NOT_EQUALS) {
      return lowerActual !== this.lowerValue;
    }
    if (this.kind === AttributeMatchKind.EQUALS) {
      return lowerActual === this.lowerValue;
    }
    if (this.kind === AttributeMatchKind.STARTS_WITH) {
      return this.lowerValue.length > 0 && lowerActual.startsWith(this.lowerValue);
    }
    if (this.kind === AttributeMatchKind.ENDS_WITH) {
      return this.lowerValue.length > 0 && lowerActual.endsWith(this.lowerValue);
    }
    if (this.kind === AttributeMatchKind.CONTAINS) {
      return this.lowerValue.length > 0 && lowerActual.indexOf(this.lowerValue) >= 0;
    }
    // REGEX：先按 jsoup 的正则语义，再退回 CSS 的整词语义
    if (this.regex !== null && this.regex.test(actual)) {
      return true;
    }
    return this.matchesWord(actual);
  }

  private matchesWord(actual: string): boolean {
    if (this.value.length === 0) {
      return false;
    }
    const len: number = actual.length;
    let i: number = 0;
    while (i < len) {
      while (i < len && isCssSpaceCode(actual.charCodeAt(i))) {
        i++;
      }
      let end: number = i;
      while (end < len && !isCssSpaceCode(actual.charCodeAt(end))) {
        end++;
      }
      if (end > i && actual.substring(i, end) === this.value) {
        return true;
      }
      i = end;
    }
    return false;
  }
}

/** `:contains(text)` / `:containsOwn(text)`；忽略大小写（jsoup ContainsText 语义） */
export class ContainsTextSelector implements SimpleSelector {
  private readonly needle: string;
  private readonly own: boolean;

  constructor(needle: string, own: boolean) {
    this.needle = normaliseForSearch(needle).toLowerCase();
    this.own = own;
  }

  matches(node: CssSelectableNode): boolean {
    if (this.needle.length === 0) {
      return false;
    }
    const haystack: string = this.own ? node.ownText() : node.text();
    return normaliseForSearch(haystack).toLowerCase().indexOf(this.needle) >= 0;
  }
}

/** `:matches` / `:matchesOwn` / `:containsData` 三种伪类的匹配目标 */
export enum TextMatchTarget {
  /** element.text()：自身+子孙文本（jsoup :matches） */
  TEXT = 0,
  /** element.ownText()：仅直接文本（jsoup :matchesOwn） */
  OWN_TEXT = 1,
  /** element.data()：script/style 文本与注释（jsoup :containsData） */
  DATA = 2,
  /** element.wholeText()：不折叠空白的全文（jsoup :matchesWholeText / :containsWholeText） */
  WHOLE_TEXT = 3,
  /** element.wholeOwnText()：不折叠空白的自身直接文本（…WholeOwnText） */
  WHOLE_OWN_TEXT = 4
}

/**
 * jsoup 的三个文本伪类。
 *
 *   · `:matches(regex)`      → TEXT     + 正则 find（jsoup 里大小写敏感）
 *   · `:matchesOwn(regex)`   → OWN_TEXT + 正则 find
 *   · `:containsData(text)`  → DATA     + 字面量子串包含（忽略大小写，同 jsoup ContainsData）
 *
 * 非法正则不抛错：退化成字面量包含，宁可多匹配一点，也不让整条书源规则失效。
 */
export class TextMatchSelector implements SimpleSelector {
  private readonly target: TextMatchTarget;
  private readonly regex: RegExp | null;
  private readonly needle: string;
  /** Whole* 系列用：不折叠空白的原始 needle（只转小写） */
  private readonly rawNeedle: string;

  constructor(target: TextMatchTarget, arg: string, regexSource: boolean) {
    this.target = target;
    let compiled: RegExp | null = null;
    if (regexSource) {
      try {
        compiled = new RegExp(arg);
      } catch (error) {
        compiled = null;
      }
    }
    this.regex = compiled;
    this.needle = normaliseForSearch(arg).toLowerCase();
    this.rawNeedle = arg.toLowerCase();
  }

  matches(node: CssSelectableNode): boolean {
    let haystack: string = node.text();
    let folded: boolean = true;
    if (this.target === TextMatchTarget.OWN_TEXT) {
      haystack = node.ownText();
    } else if (this.target === TextMatchTarget.DATA) {
      haystack = node.data();
    } else if (this.target === TextMatchTarget.WHOLE_TEXT) {
      haystack = node.wholeText();
      // WholeText 语义就是「不折叠空白」，折叠了就跟 :contains 没区别
      folded = false;
    } else if (this.target === TextMatchTarget.WHOLE_OWN_TEXT) {
      haystack = node.wholeOwnText();
      folded = false;
    }
    if (this.regex !== null) {
      this.regex.lastIndex = 0;
      return this.regex.test(haystack);
    }
    if (this.needle.length === 0) {
      return false;
    }
    if (!folded) {
      return haystack.toLowerCase().indexOf(this.rawNeedle) >= 0;
    }
    return normaliseForSearch(haystack).toLowerCase().indexOf(this.needle) >= 0;
  }
}

/** `:nth-child` 系列与 `:first-child` / `:empty` / `:root` 等结构伪类 */
export class StructuralSelector implements SimpleSelector {
  private readonly kind: StructuralKind;
  private readonly expr: NthExpression;

  constructor(kind: StructuralKind, expr: NthExpression | null = null) {
    this.kind = kind;
    const value: NthExpression = expr === null ? { a: 0, b: 0 } : expr;
    this.expr = value;
  }

  matches(node: CssSelectableNode): boolean {
    switch (this.kind) {
      case StructuralKind.FIRST_CHILD:
        return node.elementSiblingIndex() === 0;
      case StructuralKind.LAST_CHILD:
        return node.nextElementSibling() === null;
      case StructuralKind.ONLY_CHILD:
        return node.elementSiblingIndex() === 0 && node.nextElementSibling() === null;
      case StructuralKind.NTH_CHILD:
        return matchesAnPlusB(node.elementSiblingIndex() + 1, this.expr);
      case StructuralKind.NTH_LAST_CHILD:
        return matchesAnPlusB(countElementSiblingsAfter(node) + 1, this.expr);
      case StructuralKind.FIRST_OF_TYPE:
        return typeIndexOf(node) === 1;
      case StructuralKind.LAST_OF_TYPE:
        return typeIndexOfFromEnd(node) === 1;
      case StructuralKind.ONLY_OF_TYPE:
        return typeIndexOf(node) === 1 && typeIndexOfFromEnd(node) === 1;
      case StructuralKind.NTH_OF_TYPE:
        return matchesAnPlusB(typeIndexOf(node), this.expr);
      case StructuralKind.NTH_LAST_OF_TYPE:
        return matchesAnPlusB(typeIndexOfFromEnd(node), this.expr);
      case StructuralKind.EMPTY:
        return isEmptyElement(node);
      default:
        return isRootNode(node);
    }
  }
}

/** `:eq` / `:lt` / `:gt`：元素兄弟下标比较（jsoup IndexEvaluator 语义） */
export class IndexSelector implements SimpleSelector {
  private readonly kind: IndexKind;
  private readonly index: number;

  constructor(kind: IndexKind, index: number) {
    this.kind = kind;
    this.index = index;
  }

  matches(node: CssSelectableNode): boolean {
    const siblingIndex: number = node.elementSiblingIndex();
    if (this.kind === IndexKind.EQ) {
      return siblingIndex === this.index;
    }
    if (this.kind === IndexKind.LT) {
      return siblingIndex < this.index;
    }
    return siblingIndex > this.index;
  }
}

/** `:not(...)` */
export class NotSelector implements SimpleSelector {
  private readonly groups: SelectorGroup[];

  constructor(groups: SelectorGroup[]) {
    this.groups = groups;
  }

  matches(node: CssSelectableNode): boolean {
    for (const group of this.groups) {
      if (group.matches(node, null)) {
        return false;
      }
    }
    return true;
  }
}

/** `:is(selector list)`：命中任意一个即可（jsoup 1.16+ 的 :is） */
export class IsSelector implements SimpleSelector {
  private readonly groups: SelectorGroup[];

  constructor(groups: SelectorGroup[]) {
    this.groups = groups;
  }

  matches(node: CssSelectableNode): boolean {
    for (const group of this.groups) {
      if (group.matches(node, null)) {
        return true;
      }
    }
    return false;
  }
}

/** `:has(...)`：以当前元素为根做相对查找，回溯限制在该子树内 */
export class HasSelector implements SimpleSelector {
  private readonly groups: SelectorGroup[];

  constructor(groups: SelectorGroup[]) {
    this.groups = groups;
  }

  matches(node: CssSelectableNode): boolean {
    for (const group of this.groups) {
      const candidates: CssSelectableNode[] = hasCandidates(node, group.leadingCombinator);
      for (const candidate of candidates) {
        if (group.matches(candidate, node)) {
          return true;
        }
      }
    }
    return false;
  }
}

/** `:has` 的候选集合，按前导组合符决定范围 */
function hasCandidates(node: CssSelectableNode, leading: SelectorCombinator): CssSelectableNode[] {
  const out: CssSelectableNode[] = [];
  if (leading === SelectorCombinator.CHILD) {
    for (const child of node.childNodes()) {
      if (child.isElement()) {
        out.push(child);
      }
    }
    return out;
  }
  if (leading === SelectorCombinator.ADJACENT) {
    const next: CssSelectableNode | null = node.nextElementSibling();
    if (next !== null) {
      out.push(next);
    }
    return out;
  }
  if (leading === SelectorCombinator.GENERAL) {
    let cursor: CssSelectableNode | null = node.nextElementSibling();
    while (cursor !== null) {
      out.push(cursor);
      cursor = cursor.nextElementSibling();
    }
    return out;
  }
  for (const child of node.childNodes()) {
    if (child.isElement()) {
      collectElementsInto(child, out, true);
    }
  }
  return out;
}

function countElementSiblingsAfter(node: CssSelectableNode): number {
  let count: number = 0;
  let cursor: CssSelectableNode | null = node.nextElementSibling();
  while (cursor !== null) {
    count++;
    cursor = cursor.nextElementSibling();
  }
  return count;
}

/** 同标签兄弟中的位置（1 起） */
function typeIndexOf(node: CssSelectableNode): number {
  const tag: string = node.tagName;
  let index: number = 1;
  let cursor: CssSelectableNode | null = node.previousElementSibling();
  while (cursor !== null) {
    if (cursor.tagName === tag) {
      index++;
    }
    cursor = cursor.previousElementSibling();
  }
  return index;
}

/** 同标签兄弟中倒数位置（1 起） */
function typeIndexOfFromEnd(node: CssSelectableNode): number {
  const tag: string = node.tagName;
  let index: number = 1;
  let cursor: CssSelectableNode | null = node.nextElementSibling();
  while (cursor !== null) {
    if (cursor.tagName === tag) {
      index++;
    }
    cursor = cursor.nextElementSibling();
  }
  return index;
}

/** jsoup IsEmpty：没有子元素且文本为空（空白/注释不算内容） */
function isEmptyElement(node: CssSelectableNode): boolean {
  for (const child of node.childNodes()) {
    if (child.isElement()) {
      return false;
    }
  }
  return node.text().length === 0;
}

function isRootNode(node: CssSelectableNode): boolean {
  const parent: CssSelectableNode | null = node.parentNode();
  return parent === null || !parent.isElement();
}

// ══════════════════════════ 组合结构 ══════════════════════════

/** 复合选择器：`div.item[data-x]:first-child` 这一串与的关系 */
export class CompoundSelector {
  private readonly selectors: SimpleSelector[] = [];

  add(selector: SimpleSelector): void {
    this.selectors.push(selector);
  }

  isEmpty(): boolean {
    return this.selectors.length === 0;
  }

  size(): number {
    return this.selectors.length;
  }

  matches(node: CssSelectableNode): boolean {
    for (const selector of this.selectors) {
      if (!selector.matches(node)) {
        return false;
      }
    }
    return true;
  }
}

/** 选择器链上的一段：组合符 + 复合选择器 */
export class SelectorPart {
  readonly combinator: SelectorCombinator;
  readonly compound: CompoundSelector;

  constructor(combinator: SelectorCombinator, compound: CompoundSelector) {
    this.combinator = combinator;
    this.compound = compound;
  }
}

/**
 * 一个选择器组（逗号分隔的其中一段），例如 `div.list > li a[href^=http]`。
 * parts 从左到右，最后一段是主体（subject）。
 */
export class SelectorGroup {
  readonly parts: SelectorPart[] = [];
  /** 组首的组合符：只有 `:has(> div)` 这类相对选择器会用到 */
  leadingCombinator: SelectorCombinator = SelectorCombinator.DESCENDANT;

  /**
   * 判断 node 是否命中本组。
   * @param boundary 祖先/兄弟回溯的上界（`:has` 传宿主元素，普通查询传 null）
   */
  matches(node: CssSelectableNode, boundary: CssSelectableNode | null): boolean {
    if (this.parts.length === 0) {
      return false;
    }
    return this.matchAt(this.parts.length - 1, node, boundary);
  }

  private matchAt(index: number, node: CssSelectableNode, boundary: CssSelectableNode | null): boolean {
    if (!this.parts[index].compound.matches(node)) {
      return false;
    }
    if (index === 0) {
      return true;
    }
    const combinator: SelectorCombinator = this.parts[index].combinator;
    if (combinator === SelectorCombinator.CHILD) {
      const parent: CssSelectableNode | null = node.parentNode();
      if (parent === null || parent === boundary) {
        return false;
      }
      return this.matchAt(index - 1, parent, boundary);
    }
    if (combinator === SelectorCombinator.DESCENDANT) {
      let ancestor: CssSelectableNode | null = node.parentNode();
      while (ancestor !== null && ancestor !== boundary) {
        if (this.matchAt(index - 1, ancestor, boundary)) {
          return true;
        }
        ancestor = ancestor.parentNode();
      }
      return false;
    }
    if (combinator === SelectorCombinator.ADJACENT) {
      const previous: CssSelectableNode | null = node.previousElementSibling();
      if (previous === null) {
        return false;
      }
      return this.matchAt(index - 1, previous, boundary);
    }
    let previous: CssSelectableNode | null = node.previousElementSibling();
    while (previous !== null) {
      if (this.matchAt(index - 1, previous, boundary)) {
        return true;
      }
      previous = previous.previousElementSibling();
    }
    return false;
  }
}

/** 编译产物：一个 query 对应的所有组 */
export class CompiledSelector {
  readonly query: string;
  readonly groups: SelectorGroup[];

  constructor(query: string, groups: SelectorGroup[]) {
    this.query = query;
    this.groups = groups;
  }

  matches(node: CssSelectableNode): boolean {
    for (const group of this.groups) {
      if (group.matches(node, null)) {
        return true;
      }
    }
    return false;
  }
}

// ══════════════════════════ 选择器编译器 ══════════════════════════

/**
 * 把 CSS 选择器字符串编译成组列表。
 * 递归解析 `:not()` / `:has()` 的参数时会新建解析器实例（各自独立的游标）。
 */
export class SelectorParser {
  private readonly query: string;
  private pos: number = 0;

  constructor(query: string) {
    this.query = query;
  }

  /** 编译整条 query（顶层逗号分组） */
  static compile(query: string): CompiledSelector {
    const parser = new SelectorParser(query);
    const groups: SelectorGroup[] = parser.parseGroups();
    if (groups.length === 0) {
      throw new Error('CSS 选择器为空或无法解析: "' + query + '"');
    }
    return new CompiledSelector(query, groups);
  }

  /** 顶层逗号分组解析 */
  parseGroups(): SelectorGroup[] {
    const groups: SelectorGroup[] = [];
    const source: string = this.query;
    if (source.length === 0) {
      return groups;
    }
    while (this.pos < source.length) {
      this.skipSpaces();
      if (this.pos >= source.length) {
        break;
      }
      if (source.charAt(this.pos) === ',') {
        // 空分组（`,,` 或结尾逗号）跳过，保持容错
        this.pos++;
        continue;
      }
      const group: SelectorGroup = this.parseGroup();
      if (group.parts.length > 0) {
        groups.push(group);
      }
      this.skipSpaces();
      if (this.pos < source.length && source.charAt(this.pos) === ',') {
        this.pos++;
      } else {
        break;
      }
    }
    return groups;
  }

  /** 解析一段组（到顶层 `,` 或结尾） */
  private parseGroup(): SelectorGroup {
    const group = new SelectorGroup();
    let combinator: SelectorCombinator = SelectorCombinator.DESCENDANT;
    this.skipSpaces();
    // 前导相对组合符：`:has(> div)` / `:has(+ p)` / `:has(~ span)`
    if (this.pos < this.query.length) {
      const ch: string = this.query.charAt(this.pos);
      if (ch === '>' || ch === '+' || ch === '~') {
        group.leadingCombinator = combinatorOf(ch);
        this.pos++;
        this.skipSpaces();
      }
    }
    while (this.pos < this.query.length) {
      const before: number = this.pos;
      this.skipSpaces();
      if (this.pos >= this.query.length) {
        break;
      }
      const ch: string = this.query.charAt(this.pos);
      if (ch === ',' || ch === ')') {
        break;
      }
      if (ch === '>' || ch === '+' || ch === '~') {
        combinator = combinatorOf(ch);
        this.pos++;
        continue;
      }
      const compound: CompoundSelector = this.parseCompound();
      group.parts.push(new SelectorPart(combinator, compound));
      combinator = SelectorCombinator.DESCENDANT;
      if (this.pos === before) {
        break;
      }
    }
    return group;
  }

  /** 解析一个复合选择器（标签/类/ID/属性/伪类连写） */
  private parseCompound(): CompoundSelector {
    const compound = new CompoundSelector();
    const source: string = this.query;
    while (this.pos < source.length) {
      const ch: string = source.charAt(this.pos);
      if (isCssSpaceCode(source.charCodeAt(this.pos))) {
        break;
      }
      if (ch === ',' || ch === ')' || ch === '>' || ch === '+' || ch === '~' || ch === '(') {
        break;
      }
      if (ch === '*') {
        compound.add(new TagSelector('*'));
        this.pos++;
        continue;
      }
      if (ch === '#') {
        this.pos++;
        const id: string = this.readIdent();
        if (id.length === 0) {
          throw new Error('CSS 选择器缺少 id 名: "' + source + '"');
        }
        compound.add(new IdSelector(id));
        continue;
      }
      if (ch === '.') {
        this.pos++;
        const className: string = this.readIdent();
        if (className.length === 0) {
          throw new Error('CSS 选择器缺少类名: "' + source + '"');
        }
        compound.add(new ClassSelector(className));
        continue;
      }
      if (ch === '[') {
        compound.add(this.parseAttribute());
        continue;
      }
      if (ch === ':') {
        compound.add(this.parsePseudo());
        continue;
      }
      const tag: string = this.readTagName();
      if (tag.length === 0) {
        throw new Error('CSS 选择器在 "' + source.substring(this.pos) + '" 处无法解析');
      }
      compound.add(new TagSelector(tag));
    }
    if (compound.isEmpty()) {
      throw new Error('CSS 选择器缺少主体: "' + source + '"');
    }
    return compound;
  }

  /** 读标识符（类名/ID），支持 `\\.` 这类转义 */
  private readIdent(): string {
    const source: string = this.query;
    let out: string = '';
    while (this.pos < source.length) {
      const ch: string = source.charAt(this.pos);
      if (ch === '\\') {
        this.pos++;
        if (this.pos < source.length) {
          out += source.charAt(this.pos);
          this.pos++;
        }
        continue;
      }
      if (isIdentStopChar(ch)) {
        break;
      }
      out += ch;
      this.pos++;
    }
    return out;
  }

  /** 读标签名：允许字母数字 / `-` / `_` / 非 ASCII；`ns|tag` 取 `|` 后的本地名 */
  private readTagName(): string {
    const source: string = this.query;
    let out: string = '';
    while (this.pos < source.length) {
      const ch: string = source.charAt(this.pos);
      if (ch === '\\') {
        this.pos++;
        if (this.pos < source.length) {
          out += source.charAt(this.pos);
          this.pos++;
        }
        continue;
      }
      const code: number = ch.charCodeAt(0);
      const ok: boolean = (code >= 48 && code <= 57) || (code >= 65 && code <= 90)
        || (code >= 97 && code <= 122) || code === 45 || code === 95 || code === 124 || code > 127;
      if (!ok) {
        break;
      }
      out += ch;
      this.pos++;
    }
    const bar: number = out.lastIndexOf('|');
    return bar >= 0 ? out.substring(bar + 1) : out;
  }

  /** 解析 `[...]` */
  private parseAttribute(): SimpleSelector {
    const source: string = this.query;
    this.pos++;
    const innerStart: number = this.pos;
    let depth: number = 1;
    let quote: string = '';
    while (this.pos < source.length) {
      const ch: string = source.charAt(this.pos);
      if (quote.length > 0) {
        if (ch === quote) {
          quote = '';
        }
        this.pos++;
        continue;
      }
      if (ch === '"' || ch === '\'') {
        quote = ch;
        this.pos++;
        continue;
      }
      if (ch === '[') {
        depth++;
      } else if (ch === ']') {
        depth--;
        if (depth === 0) {
          break;
        }
      }
      this.pos++;
    }
    if (this.pos >= source.length) {
      throw new Error('CSS 属性选择器未闭合: "' + source + '"');
    }
    const inner: string = source.substring(innerStart, this.pos);
    this.pos++;
    return buildAttributeSelector(inner, source);
  }

  /** 解析 `:pseudo` 或 `:pseudo(...)` */
  private parsePseudo(): SimpleSelector {
    const source: string = this.query;
    this.pos++;
    let name: string = '';
    while (this.pos < source.length) {
      const ch: string = source.charAt(this.pos);
      const code: number = ch.charCodeAt(0);
      const ok: boolean = (code >= 48 && code <= 57) || (code >= 65 && code <= 90)
        || (code >= 97 && code <= 122) || code === 45;
      if (!ok) {
        break;
      }
      name += ch;
      this.pos++;
    }
    if (name.length === 0) {
      throw new Error('CSS 伪类缺少名称: "' + source + '"');
    }
    let arg: string = '';
    let hasArg: boolean = false;
    if (this.pos < source.length && source.charAt(this.pos) === '(') {
      arg = this.readParenContent();
      hasArg = true;
    }
    return this.buildPseudo(name.toLowerCase(), arg, hasArg, source);
  }

  /** 读 `(...)` 的内容（支持引号与嵌套括号），游标停在 `)` 之后 */
  private readParenContent(): string {
    const source: string = this.query;
    this.pos++;
    const start: number = this.pos;
    let depth: number = 1;
    let quote: string = '';
    while (this.pos < source.length) {
      const ch: string = source.charAt(this.pos);
      if (quote.length > 0) {
        if (ch === quote) {
          quote = '';
        }
        this.pos++;
        continue;
      }
      if (ch === '"' || ch === '\'') {
        quote = ch;
        this.pos++;
        continue;
      }
      if (ch === '(') {
        depth++;
      } else if (ch === ')') {
        depth--;
        if (depth === 0) {
          break;
        }
      }
      this.pos++;
    }
    if (this.pos >= source.length) {
      throw new Error('CSS 伪类括号未闭合: "' + source + '"');
    }
    const inner: string = source.substring(start, this.pos);
    this.pos++;
    return inner;
  }

  private buildPseudo(name: string, arg: string, hasArg: boolean, source: string): SimpleSelector {
    const trimmedArg: string = arg.trim();
    switch (name) {
      case 'first-child':
        return new StructuralSelector(StructuralKind.FIRST_CHILD);
      case 'last-child':
        return new StructuralSelector(StructuralKind.LAST_CHILD);
      case 'only-child':
        return new StructuralSelector(StructuralKind.ONLY_CHILD);
      case 'first-of-type':
        return new StructuralSelector(StructuralKind.FIRST_OF_TYPE);
      case 'last-of-type':
        return new StructuralSelector(StructuralKind.LAST_OF_TYPE);
      case 'only-of-type':
        return new StructuralSelector(StructuralKind.ONLY_OF_TYPE);
      case 'empty':
        return new StructuralSelector(StructuralKind.EMPTY);
      case 'root':
        return new StructuralSelector(StructuralKind.ROOT);
      case 'first':
        return new IndexSelector(IndexKind.EQ, 0);
      case 'last':
        return new StructuralSelector(StructuralKind.LAST_CHILD);
      case 'even':
        return new StructuralSelector(StructuralKind.NTH_CHILD, { a: 2, b: 0 });
      case 'odd':
        return new StructuralSelector(StructuralKind.NTH_CHILD, { a: 2, b: 1 });
      case 'nth-child':
        return new StructuralSelector(StructuralKind.NTH_CHILD, parseNth(trimmedArg, source));
      case 'nth-last-child':
        return new StructuralSelector(StructuralKind.NTH_LAST_CHILD, parseNth(trimmedArg, source));
      case 'nth-of-type':
        return new StructuralSelector(StructuralKind.NTH_OF_TYPE, parseNth(trimmedArg, source));
      case 'eq':
        return new IndexSelector(IndexKind.EQ, parseIndexArg(trimmedArg, source));
      case 'lt':
        return new IndexSelector(IndexKind.LT, parseIndexArg(trimmedArg, source));
      case 'gt':
        return new IndexSelector(IndexKind.GT, parseIndexArg(trimmedArg, source));
      case 'contains':
        if (!hasArg) {
          throw new Error('CSS :contains 缺少参数: "' + source + '"');
        }
        return new ContainsTextSelector(unquote(trimmedArg), false);
      case 'containsown':
        if (!hasArg) {
          throw new Error('CSS :containsOwn 缺少参数: "' + source + '"');
        }
        return new ContainsTextSelector(unquote(trimmedArg), true);
      case 'matches':
        if (!hasArg) {
          throw new Error('CSS :matches 缺少参数: "' + source + '"');
        }
        return new TextMatchSelector(TextMatchTarget.TEXT, trimmedArg, true);
      case 'matchesown':
        if (!hasArg) {
          throw new Error('CSS :matchesOwn 缺少参数: "' + source + '"');
        }
        return new TextMatchSelector(TextMatchTarget.OWN_TEXT, trimmedArg, true);
      case 'containsdata':
        if (!hasArg) {
          throw new Error('CSS :containsData 缺少参数: "' + source + '"');
        }
        return new TextMatchSelector(TextMatchTarget.DATA, unquote(trimmedArg, true), false);
      case 'containswholetext':
        if (!hasArg) {
          throw new Error('CSS :containsWholeText 缺少参数: "' + source + '"');
        }
        return new TextMatchSelector(TextMatchTarget.WHOLE_TEXT, unquote(trimmedArg), false);
      case 'containswholeowntext':
        if (!hasArg) {
          throw new Error('CSS :containsWholeOwnText 缺少参数: "' + source + '"');
        }
        return new TextMatchSelector(TextMatchTarget.WHOLE_OWN_TEXT, unquote(trimmedArg), false);
      case 'matcheswholetext':
        if (!hasArg) {
          throw new Error('CSS :matchesWholeText 缺少参数: "' + source + '"');
        }
        return new TextMatchSelector(TextMatchTarget.WHOLE_TEXT, trimmedArg, true);
      case 'matcheswholeowntext':
        if (!hasArg) {
          throw new Error('CSS :matchesWholeOwnText 缺少参数: "' + source + '"');
        }
        return new TextMatchSelector(TextMatchTarget.WHOLE_OWN_TEXT, trimmedArg, true);
      case 'not':
        if (!hasArg) {
          throw new Error('CSS :not 缺少参数: "' + source + '"');
        }
        return new NotSelector(compileSubGroups(trimmedArg, source));
      case 'has':
        if (!hasArg) {
          throw new Error('CSS :has 缺少参数: "' + source + '"');
        }
        return new HasSelector(compileSubGroups(trimmedArg, source));
      case 'is':
        if (!hasArg) {
          throw new Error('CSS :is 缺少参数: "' + source + '"');
        }
        return new IsSelector(compileSubGroups(trimmedArg, source));
      case 'nth-last-of-type':
        return new StructuralSelector(StructuralKind.NTH_LAST_OF_TYPE, parseNth(trimmedArg, source));
      default:
        throw new Error('不支持的 CSS 伪类 ":' + name + '": "' + source + '"');
    }
  }

  private skipSpaces(): void {
    while (this.pos < this.query.length && isCssSpaceCode(this.query.charCodeAt(this.pos))) {
      this.pos++;
    }
  }
}

/** 递归编译 `:not()` / `:has()` 的参数 */
function compileSubGroups(source: string, whole: string): SelectorGroup[] {
  const parser = new SelectorParser(source);
  const groups: SelectorGroup[] = parser.parseGroups();
  if (groups.length === 0) {
    throw new Error('CSS 子选择器为空: "' + whole + '"');
  }
  return groups;
}

/** 组合符字符 → 枚举 */
function combinatorOf(ch: string): SelectorCombinator {
  if (ch === '>') {
    return SelectorCombinator.CHILD;
  }
  if (ch === '+') {
    return SelectorCombinator.ADJACENT;
  }
  return SelectorCombinator.GENERAL;
}

/** 标识符终止字符 */
function isIdentStopChar(ch: string): boolean {
  if (ch.length === 0) {
    return true;
  }
  const code: number = ch.charCodeAt(0);
  if (isCssSpaceCode(code)) {
    return true;
  }
  return ch === ',' || ch === ')' || ch === '>' || ch === '+' || ch === '~'
    || ch === '[' || ch === ']' || ch === ':' || ch === '.' || ch === '#'
    || ch === '*' || ch === '(' || ch === '=' || ch === '|';
}

/**
 * 去掉包裹的引号；`keepEscapes` 为 true 时**不反转义**。
 *
 * 为什么要这个开关：CSS 的 `[attr=it\w]` 里反斜杠是转义符，要解；
 * 但 jsoup 的 `[attr~=regex]` 值是**正则字面量**，反斜杠是正则语义（\w \d \.），
 * 解掉就变成 `itw` 了 —— 书源里 `[href~=/book/\d+]` 这类规则会静默失效。
 */
function unquote(text: string, keepEscapes: boolean = false): string {
  let value: string = text;
  if (value.length >= 2) {
    const first: string = value.charAt(0);
    const last: string = value.charAt(value.length - 1);
    if ((first === '"' && last === '"') || (first === '\'' && last === '\'')) {
      value = value.substring(1, value.length - 1);
    }
  }
  if (keepEscapes) {
    return value;
  }
  let out: string = '';
  for (let i = 0; i < value.length; i++) {
    const ch: string = value.charAt(i);
    if (ch === '\\' && i + 1 < value.length) {
      i++;
      out += value.charAt(i);
      continue;
    }
    out += ch;
  }
  return out;
}

/** 解析属性选择器内层表达式：`key`、`key=value`、`key~=value` 等 */
function buildAttributeSelector(inner: string, whole: string): SimpleSelector {
  const text: string = inner.trim();
  if (text.length === 0) {
    throw new Error('CSS 属性选择器为空: "' + whole + '"');
  }
  let opIndex: number = -1;
  let opLength: number = 1;
  let kind: AttributeMatchKind = AttributeMatchKind.EXISTS;
  let quoteState: string = '';
  for (let i = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (quoteState.length > 0) {
      if (ch === quoteState) {
        quoteState = '';
      }
      continue;
    }
    if (ch === '"' || ch === '\'') {
      quoteState = ch;
      continue;
    }
    if (ch === '=') {
      const prev: string = i > 0 ? text.charAt(i - 1) : '';
      if (prev === '~') {
        kind = AttributeMatchKind.REGEX;
        opIndex = i - 1;
        opLength = 2;
      } else if (prev === '^') {
        kind = AttributeMatchKind.STARTS_WITH;
        opIndex = i - 1;
        opLength = 2;
      } else if (prev === '$') {
        kind = AttributeMatchKind.ENDS_WITH;
        opIndex = i - 1;
        opLength = 2;
      } else if (prev === '*') {
        kind = AttributeMatchKind.CONTAINS;
        opIndex = i - 1;
        opLength = 2;
      } else if (prev === '!') {
        kind = AttributeMatchKind.NOT_EQUALS;
        opIndex = i - 1;
        opLength = 2;
      } else {
        kind = AttributeMatchKind.EQUALS;
        opIndex = i;
        opLength = 1;
      }
      break;
    }
  }
  if (opIndex < 0) {
    return new AttributeSelector(text, '', AttributeMatchKind.EXISTS);
  }
  const key: string = text.substring(0, opIndex).trim();
  const rawValue: string = text.substring(opIndex + opLength).trim();
  if (key.length === 0) {
    throw new Error('CSS 属性选择器缺少属性名: "' + whole + '"');
  }
  // REGEX 分支：值按正则字面量原样保留（不解 CSS 转义）；其余按 CSS 语义解转义
  const keepEscapes: boolean = kind === AttributeMatchKind.REGEX;
  return new AttributeSelector(key, unquote(rawValue, keepEscapes), kind);
}

/** 解析 `:eq(n)` / `:lt(n)` / `:gt(n)` 的下标（允许负数） */
function parseIndexArg(arg: string, whole: string): number {
  const value: number = Number.parseInt(arg, 10);
  if (Number.isNaN(value)) {
    throw new Error('CSS 下标伪类参数非法: "' + arg + '" in "' + whole + '"');
  }
  return value;
}

/** 解析 `an+b` */
function parseNth(arg: string, whole: string): NthExpression {
  const text: string = arg.trim().toLowerCase();
  if (text.length === 0) {
    throw new Error('CSS :nth-* 缺少参数: "' + whole + '"');
  }
  if (text === 'odd') {
    const odd: NthExpression = { a: 2, b: 1 };
    return odd;
  }
  if (text === 'even') {
    const even: NthExpression = { a: 2, b: 0 };
    return even;
  }
  const nIndex: number = text.indexOf('n');
  if (nIndex < 0) {
    const single: number = Number.parseInt(text, 10);
    if (Number.isNaN(single)) {
      throw new Error('CSS :nth-* 参数非法: "' + arg + '" in "' + whole + '"');
    }
    const expr: NthExpression = { a: 0, b: single };
    return expr;
  }
  const aPart: string = text.substring(0, nIndex).trim();
  let a: number = 0;
  if (aPart.length === 0) {
    a = 1;
  } else if (aPart === '-') {
    a = -1;
  } else if (aPart === '+') {
    a = 1;
  } else {
    a = Number.parseInt(aPart, 10);
    if (Number.isNaN(a)) {
      throw new Error('CSS :nth-* 系数非法: "' + arg + '" in "' + whole + '"');
    }
  }
  let bPart: string = text.substring(nIndex + 1).trim();
  if (bPart.startsWith('+')) {
    bPart = bPart.substring(1).trim();
  }
  let b: number = 0;
  if (bPart.length > 0) {
    b = Number.parseInt(bPart, 10);
    if (Number.isNaN(b)) {
      throw new Error('CSS :nth-* 偏移非法: "' + arg + '" in "' + whole + '"');
    }
  }
  const expr: NthExpression = { a: a, b: b };
  return expr;
}

// ══════════════════════════ 对外门面 ══════════════════════════

/**
 * CSS 选择器引擎门面（jsoup Selector 的等价物）。
 * 编译结果按 query 字符串缓存：书源规则每次解析都会重复用同一批选择器，缓存命中率极高。
 */
export class CssSelector {
  /** 编译缓存上限：超过就整体清空（书源数量有限，简单策略足够） */
  private static readonly CACHE_LIMIT: number = 512;
  private static cache: Map<string, CompiledSelector> = new Map<string, CompiledSelector>();

  /** 编译并缓存一条选择器；解析失败会抛错（不做静默降级，方便书源调试时定位） */
  static compile(query: string): CompiledSelector {
    const cached: CompiledSelector | undefined = CssSelector.cache.get(query);
    if (cached !== undefined) {
      return cached;
    }
    const compiled: CompiledSelector = SelectorParser.compile(query);
    if (CssSelector.cache.size >= CssSelector.CACHE_LIMIT) {
      CssSelector.cache.clear();
    }
    CssSelector.cache.set(query, compiled);
    return compiled;
  }

  /**
   * 在 root 子树里执行选择器（jsoup Element.select 等价）。
   * 候选包含 root 自身（jsoup 文档：matched elements may include this element）；
   * 逗号分组按组顺序合并并去重。
   */
  static select(root: CssSelectableNode, query: string): CssSelectableNode[] {
    const compiled: CompiledSelector = CssSelector.compile(query);
    const candidates: CssSelectableNode[] = collectElementCandidates(root);
    const out: CssSelectableNode[] = [];
    const seen = new Set<CssSelectableNode>();
    for (const group of compiled.groups) {
      for (const candidate of candidates) {
        if (seen.has(candidate)) {
          continue;
        }
        if (group.matches(candidate, null)) {
          seen.add(candidate);
          out.push(candidate);
        }
      }
    }
    return out;
  }

  /** 多个上下文根上执行选择器并去重（jsoup Elements.select 等价） */
  static selectFrom(roots: CssSelectableNode[], query: string): CssSelectableNode[] {
    const compiled: CompiledSelector = CssSelector.compile(query);
    const out: CssSelectableNode[] = [];
    const seen = new Set<CssSelectableNode>();
    for (const root of roots) {
      const candidates: CssSelectableNode[] = collectElementCandidates(root);
      for (const group of compiled.groups) {
        for (const candidate of candidates) {
          if (seen.has(candidate)) {
            continue;
          }
          if (group.matches(candidate, null)) {
            seen.add(candidate);
            out.push(candidate);
          }
        }
      }
    }
    return out;
  }

  /** 第一个命中（jsoup Element.selectFirst 等价） */
  static selectFirst(root: CssSelectableNode, query: string): CssSelectableNode | null {
    const hits: CssSelectableNode[] = CssSelector.select(root, query);
    return hits.length === 0 ? null : hits[0];
  }

  /** node 自身是否命中选择器（不做子树查找） */
  static matches(node: CssSelectableNode, query: string): boolean {
    return CssSelector.compile(query).matches(node);
  }

  /** 清空编译缓存（书源热更新 / 单元测试用） */
  static clearCache(): void {
    CssSelector.cache.clear();
  }

  /** 当前缓存条目数（诊断用） */
  static cacheSize(): number {
    return CssSelector.cache.size;
  }
}
