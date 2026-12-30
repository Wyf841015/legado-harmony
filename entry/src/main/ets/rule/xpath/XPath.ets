/**
 * 迁移自 legado 依赖的 jsoup-xpath：
 *   org.seimicrawler.xpath.JXDocument / JXNode / JXNodeSet
 *   org.seimicrawler.xpath.core.*（NodeTest / Axis / Function）
 *   W3C XPath 1.0 的位置步求值模型（NodeSet / position() / last() / 谓词）。
 * 调用点：model/analyzeRule/AnalyzeByXPath.kt 的 getElements / getStringList / getString。
 *
 * 支持范围（按书源实际喂进来的规则子集，不追求 XPath 1.0 全覆盖）：
 *   · 路径：`/html/body/div`、`//div`、`./span`、`.`、`..`、`@href`
 *   · 轴：child（默认）/ descendant（`//`）/ descendant-or-self / self（`.`）/ parent（`..`）/
 *         ancestor / ancestor-or-self / following-sibling / preceding-sibling /
 *         following / preceding / attribute（`@`）；也认 `following-sibling::td` 显式写法
 *   · 节点测试：`*` / 名字 / `node()` / `text()` / `comment()`
 *   · 谓词：`[1]` `[last()]` `[position()<3]` `[@class]` `[@href='x']` `[contains(@class,'a')]`
 *           `[starts-with(@href,'/')]` `[text()='x']` `[.='x']` `[contains(text(),'x')]`，
 *           可串联；位次按「每个上下文节点分别编号」—— `//div[1]` 是每个父元素下的第一个
 *           div，与 XPath 1.0 / JsoupXpath 一致，书源规则依赖这个语义
 *   · 运算符：`=` `!=` `<` `<=` `>` `>=` `and` `or` `|` `+` `-` `*` `div` `mod`、一元 `-`
 *   · 函数：text / normalize-space / string-length / concat / count / last / position /
 *           contains / starts-with / ends-with / not / string / number / boolean /
 *           name / local-name / substring / substring-before / substring-after / translate /
 *           sum / floor / ceiling / round / matches / lower-case / upper-case / true / false
 *   · 多路径：`//div | //span`（按文档序合并去重）
 *   · 属性取值：`//a/@href` → 节点集里放「属性引用」，取字符串时得到属性值
 *
 * 差异：
 *   · JXDocument / JXNode 的双层包装合并成「直接以 HtmlNode 为根求值」：
 *     XPath.select* 吃 HtmlNode 根，不再需要 JXDocument 中间对象。
 *   · 属性节点没有独立的 HtmlNode 载体，用 XPathNode(node, attrName) 轻量引用表达；
 *     只读快照，不回写 DOM。
 *   · 节点字符串值取 HtmlNode.text()（空白折叠），对齐 JXNode.asString() 期望的
 *     「给人看的文本」，不按 XPath 1.0 的原始文本拼接（书源要的就是折叠后的串）。
 *   · **编译缓存**：同一 selector 字符串只解析一次（上限 512 条，满了整体清空）。
 *   · 解析失败不抛异常：编译产物里带 error 文案，XPath.validate(path) 可取；求值返回空结果。
 *   · 纯字符串 + 树遍历，不碰任何 ohos API，也不 import 第三方库。
 */

import { HtmlNode, HtmlNodeType } from '../html/HtmlNode';
import { SettingsBridge, KEY_XPATH_CACHE } from '../../utils/SettingsBridge';
import { safeCompile } from '../SafeRegex';

/** `*` 通配节点测试的名字占位 */
export const XPATH_WILDCARD: string = '*';

// ══════════════════════════ 枚举 ══════════════════════════

/** 轴（XPath 1.0 axes 里书源会用到的那些） */
export enum XPathAxis {
  /** 子节点（默认轴） */
  CHILD = 0,
  /** 全部后代（`//`） */
  DESCENDANT = 1,
  /** 自身 + 全部后代（`//` 展开成的隐式步） */
  DESCENDANT_OR_SELF = 2,
  /** 父节点（`..`） */
  PARENT = 3,
  /** 祖先（由近及远） */
  ANCESTOR = 4,
  /** 自身 + 祖先（由近及远） */
  ANCESTOR_OR_SELF = 5,
  /** 自身（`.`） */
  SELF = 6,
  /** 后续兄弟（文档序） */
  FOLLOWING_SIBLING = 7,
  /** 前序兄弟（逆文档序，`[1]` 是最近的那个） */
  PRECEDING_SIBLING = 8,
  /** 后续全部节点（不含后代） */
  FOLLOWING = 9,
  /** 前序全部节点（不含祖先，逆文档序） */
  PRECEDING = 10,
  /** 属性（`@href`） */
  ATTRIBUTE = 11
}

/** 节点测试种类 */
export enum XPathNodeTestKind {
  /** 名字；名字为 `*` 时是通配 */
  NAME = 0,
  /** `node()`：任意节点 */
  NODE = 1,
  /** `text()`：文本 / CDATA / script 原始内容节点 */
  TEXT = 2,
  /** `comment()`：注释 */
  COMMENT = 3
}

/** 求值结果的四类值（XPath 1.0 的 node-set / string / number / boolean） */
export enum XPathValueKind {
  NODESET = 0,
  STRING = 1,
  NUMBER = 2,
  BOOLEAN = 3
}

/** 路径起点 */
export enum XPathStartKind {
  /** 相对：从上下文节点出发 */
  CONTEXT = 0,
  /** 绝对：从文档根出发（`/`） */
  ROOT = 1,
  /** 从另一个表达式的节点集出发（`(//a|//b)/@href`） */
  EXPR = 2
}

/** 运算符 */
export enum XPathOp {
  OR = 0,
  AND = 1,
  EQUAL = 2,
  NOT_EQUAL = 3,
  LESS = 4,
  LESS_OR_EQUAL = 5,
  GREATER = 6,
  GREATER_OR_EQUAL = 7,
  ADD = 8,
  SUBTRACT = 9,
  MULTIPLY = 10,
  DIVIDE = 11,
  MODULO = 12,
  UNION = 13
}

// ══════════════════════════ 基础工具 ══════════════════════════

/** XPath 空白（不含不换行空格） */
function isXPathSpace(code: number): boolean {
  return code === 32 || code === 9 || code === 10 || code === 12 || code === 13;
}

function isDigitCode(code: number): boolean {
  return code >= 48 && code <= 57;
}

/** 名字字符：字母 / 数字 / `_` / `-` / `:` / 非 ASCII（`.` 故意排除，避免吃掉 `.` `..` 步） */
function isNameCode(code: number): boolean {
  if (isDigitCode(code)) {
    return true;
  }
  if ((code >= 65 && code <= 90) || (code >= 97 && code <= 122)) {
    return true;
  }
  return code === 95 || code === 45 || code === 58 || code > 127;
}

/** 去首尾 XPath 空白 */
function trimXPathSpace(text: string): string {
  let start: number = 0;
  let end: number = text.length;
  while (start < end && isXPathSpace(text.charCodeAt(start))) {
    start++;
  }
  while (end > start && isXPathSpace(text.charCodeAt(end - 1))) {
    end--;
  }
  return (start === 0 && end === text.length) ? text : text.substring(start, end);
}

/** 空白折叠 + 去首尾（normalize-space 的语义） */
function normalizeSpaces(text: string): string {
  let out: string = '';
  let lastIsSpace: boolean = true;
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (isXPathSpace(code)) {
      if (!lastIsSpace) {
        out += ' ';
        lastIsSpace = true;
      }
    } else {
      out += text.charAt(i);
      lastIsSpace = false;
    }
  }
  if (out.length > 0 && out.charCodeAt(out.length - 1) === 32) {
    return out.substring(0, out.length - 1);
  }
  return out;
}

/** 字符串 → XPath number：空串与非数字都返回 NaN（不用 parseFloat 的宽松前缀解析） */
function toXPathNumber(text: string): number {
  const trimmed: string = trimXPathSpace(text);
  if (trimmed.length === 0) {
    return Number.NaN;
  }
  const value: number = Number(trimmed);
  return Number.isNaN(value) ? Number.NaN : value;
}

/** number → XPath string */
function numberToXPathString(value: number): string {
  if (Number.isNaN(value)) {
    return 'NaN';
  }
  if (!Number.isFinite(value)) {
    return value > 0 ? 'Infinity' : '-Infinity';
  }
  if (value === 0 && 1 / value < 0) {
    return '0';
  }
  return `${value}`;
}

/** 从任意节点向上找到文档根 */
function documentRootOf(node: HtmlNode): HtmlNode {
  let cursor: HtmlNode = node;
  while (true) {
    const parent: HtmlNode | null = cursor.parent;
    if (parent === null) {
      return cursor;
    }
    cursor = parent;
  }
}

/** 子节点递归的最大深度：畸形/恶意深层 HTML 不该把调用栈打爆（P2） */
const XPATH_MAX_RECURSION_DEPTH: number = 512;

/** 深度优先收集整棵子树的全部节点（含文本/注释） */
function collectAllNodes(node: HtmlNode, out: HtmlNode[], depth: number = 0): void {
  if (depth > XPATH_MAX_RECURSION_DEPTH) {
    console.warn('[XPath] 节点树深度超过 ' + XPATH_MAX_RECURSION_DEPTH + '，已截断');
    return;
  }
  out.push(node);
  for (const child of node.childList) {
    collectAllNodes(child, out, depth + 1);
  }
}

/** 深度优先收集后代节点 */
function collectDescendants(node: HtmlNode, out: XPathNode[], includeSelf: boolean,
  depth: number = 0): void {
  if (depth > XPATH_MAX_RECURSION_DEPTH) {
    console.warn('[XPath] 后代节点深度超过 ' + XPATH_MAX_RECURSION_DEPTH + '，已截断');
    return;
  }
  if (includeSelf) {
    out.push(new XPathNode(node));
  }
  for (const child of node.childList) {
    out.push(new XPathNode(child));
    collectDescendants(child, out, false, depth + 1);
  }
}

// ══════════════════════════ 节点与节点集 ══════════════════════════

/**
 * 节点集里的一个元素：要么是 HtmlNode 本身，要么是它上面的一个属性。
 * 属性没有独立节点对象，用 (宿主节点, 属性名) 引用表达，求值时不会改动 DOM。
 */
export class XPathNode {
  readonly node: HtmlNode;
  /** '' 表示节点自身；非空表示该节点上的属性 */
  readonly attrName: string;

  constructor(node: HtmlNode, attrName: string = '') {
    this.node = node;
    this.attrName = attrName;
  }

  isAttribute(): boolean {
    return this.attrName.length > 0;
  }

  isElement(): boolean {
    return this.attrName.length === 0 && this.node.type === HtmlNodeType.ELEMENT;
  }

  /** 节点名：元素取 tagName，属性取属性名，其余给 `#text` 之类的伪名 */
  nodeName(): string {
    if (this.attrName.length > 0) {
      return this.attrName;
    }
    switch (this.node.type) {
      case HtmlNodeType.ELEMENT:
        return this.node.tagName;
      case HtmlNodeType.DOCUMENT:
        return '#document';
      case HtmlNodeType.TEXT:
        return '#text';
      case HtmlNodeType.CDATA:
        return '#cdata-section';
      case HtmlNodeType.DATA:
        return '#data';
      case HtmlNodeType.COMMENT:
        return '#comment';
      default:
        return '#declaration';
    }
  }

  /** 字符串值：属性取属性值，元素取折叠后的全文（对齐 JXNode.asString） */
  textValue(): string {
    if (this.attrName.length > 0) {
      return this.node.attrValue(this.attrName);
    }
    return this.node.text();
  }

  /** 宿主节点（属性引用返回其所属元素） */
  ownerNode(): HtmlNode {
    return this.node;
  }
}

/**
 * 节点集：保持插入顺序（路径求值即文档序），按 (节点, 属性名) 去重。
 * elementSeen / attrSeen 分开存，避免给元素引用和属性引用做字符串 key。
 */
export class XPathNodeSet {
  private items: XPathNode[] = [];
  private elementSeen: Set<HtmlNode> = new Set<HtmlNode>();
  private attrSeen: Map<HtmlNode, Set<string>> = new Map<HtmlNode, Set<string>>();

  /** 加入一个节点；已存在返回 false */
  add(item: XPathNode): boolean {
    if (item.attrName.length === 0) {
      if (this.elementSeen.has(item.node)) {
        return false;
      }
      this.elementSeen.add(item.node);
      this.items.push(item);
      return true;
    }
    let names: Set<string> | undefined = this.attrSeen.get(item.node);
    if (names === undefined) {
      names = new Set<string>();
      this.attrSeen.set(item.node, names);
    }
    if (names.has(item.attrName)) {
      return false;
    }
    names.add(item.attrName);
    this.items.push(item);
    return true;
  }

  addAll(items: XPathNode[]): void {
    for (const item of items) {
      this.add(item);
    }
  }

  size(): number {
    return this.items.length;
  }

  isEmpty(): boolean {
    return this.items.length === 0;
  }

  first(): XPathNode | null {
    return this.items.length === 0 ? null : this.items[0];
  }

  toArray(): XPathNode[] {
    return this.items.slice();
  }
}

/**
 * 求值结果。node-set / string / number / boolean 四选一，由 kind 判别。
 */
export class XPathValue {
  kind: XPathValueKind = XPathValueKind.NODESET;
  nodes: XPathNodeSet = new XPathNodeSet();
  text: string = '';
  num: number = 0;
  flag: boolean = false;

  static ofNodes(set: XPathNodeSet): XPathValue {
    const value = new XPathValue();
    value.kind = XPathValueKind.NODESET;
    value.nodes = set;
    return value;
  }

  /** 用节点数组装一个节点集（顺带按 (节点, 属性) 去重） */
  static ofList(items: XPathNode[]): XPathValue {
    const set = new XPathNodeSet();
    set.addAll(items);
    return XPathValue.ofNodes(set);
  }

  static ofSingle(item: XPathNode): XPathValue {
    const set = new XPathNodeSet();
    set.add(item);
    return XPathValue.ofNodes(set);
  }

  static ofString(value: string): XPathValue {
    const out = new XPathValue();
    out.kind = XPathValueKind.STRING;
    out.text = value;
    return out;
  }

  static ofNumber(value: number): XPathValue {
    const out = new XPathValue();
    out.kind = XPathValueKind.NUMBER;
    out.num = value;
    return out;
  }

  static ofBoolean(value: boolean): XPathValue {
    const out = new XPathValue();
    out.kind = XPathValueKind.BOOLEAN;
    out.flag = value;
    return out;
  }

  /** XPath 的 string() 转换：节点集取首个节点的字符串值 */
  asString(): string {
    if (this.kind === XPathValueKind.STRING) {
      return this.text;
    }
    if (this.kind === XPathValueKind.NUMBER) {
      return numberToXPathString(this.num);
    }
    if (this.kind === XPathValueKind.BOOLEAN) {
      return this.flag ? 'true' : 'false';
    }
    const first: XPathNode | null = this.nodes.first();
    return first === null ? '' : first.textValue();
  }

  asNumber(): number {
    if (this.kind === XPathValueKind.NUMBER) {
      return this.num;
    }
    if (this.kind === XPathValueKind.BOOLEAN) {
      return this.flag ? 1 : 0;
    }
    return toXPathNumber(this.asString());
  }

  asBoolean(): boolean {
    if (this.kind === XPathValueKind.BOOLEAN) {
      return this.flag;
    }
    if (this.kind === XPathValueKind.NUMBER) {
      return this.num !== 0 && !Number.isNaN(this.num);
    }
    if (this.kind === XPathValueKind.STRING) {
      return this.text.length > 0;
    }
    return !this.nodes.isEmpty();
  }

  asNodeList(): XPathNode[] {
    if (this.kind !== XPathValueKind.NODESET) {
      return [];
    }
    return this.nodes.toArray();
  }

  nodeCount(): number {
    return this.kind === XPathValueKind.NODESET ? this.nodes.size() : 0;
  }
}

/** 求值上下文：当前节点 + 它在当前候选列表里的位置（1 起）/ 列表长度 */
export class XPathContext {
  readonly node: XPathNode;
  readonly position: number;
  readonly size: number;

  constructor(node: XPathNode, position: number = 1, size: number = 1) {
    this.node = node;
    this.position = position;
    this.size = size;
  }
}

/** 表达式节点（编译产物） */
export interface XPathExpr {
  evaluate(ctx: XPathContext): XPathValue;
}

// ══════════════════════════ 比较语义 ══════════════════════════

function isEqualityOp(op: XPathOp): boolean {
  return op === XPathOp.EQUAL || op === XPathOp.NOT_EQUAL;
}

function compareStrings(op: XPathOp, left: string, right: string): boolean {
  switch (op) {
    case XPathOp.EQUAL:
      return left === right;
    case XPathOp.NOT_EQUAL:
      return left !== right;
    case XPathOp.LESS:
      return left < right;
    case XPathOp.LESS_OR_EQUAL:
      return left <= right;
    case XPathOp.GREATER:
      return left > right;
    case XPathOp.GREATER_OR_EQUAL:
      return left >= right;
    default:
      return false;
  }
}

function compareNumbers(op: XPathOp, left: number, right: number): boolean {
  switch (op) {
    case XPathOp.EQUAL:
      return left === right;
    case XPathOp.NOT_EQUAL:
      return left !== right;
    case XPathOp.LESS:
      return left < right;
    case XPathOp.LESS_OR_EQUAL:
      return left <= right;
    case XPathOp.GREATER:
      return left > right;
    case XPathOp.GREATER_OR_EQUAL:
      return left >= right;
    default:
      return false;
  }
}

function compareBooleans(op: XPathOp, left: boolean, right: boolean): boolean {
  return compareNumbers(op, left ? 1 : 0, right ? 1 : 0);
}

/**
 * XPath 1.0 的比较规则：
 *   · 两侧都是节点集：存在一对节点满足比较即为真（`!=` 也是「存在不同」而不是取反）
 *   · 一侧是节点集：逐个节点与另一侧比较，任一命中即真
 *   · 都不是节点集：关系运算按数值比；`=`/`!=` 先布尔、再数值、最后字符串
 */
function compareValues(op: XPathOp, left: XPathValue, right: XPathValue): boolean {
  const leftIsSet: boolean = left.kind === XPathValueKind.NODESET;
  const rightIsSet: boolean = right.kind === XPathValueKind.NODESET;
  if (leftIsSet && rightIsSet) {
    const leftItems: XPathNode[] = left.asNodeList();
    const rightItems: XPathNode[] = right.asNodeList();
    for (const a of leftItems) {
      for (const b of rightItems) {
        if (isEqualityOp(op)) {
          if (compareStrings(op, a.textValue(), b.textValue())) {
            return true;
          }
        } else if (compareNumbers(op, toXPathNumber(a.textValue()), toXPathNumber(b.textValue()))) {
          return true;
        }
      }
    }
    return false;
  }
  if (leftIsSet !== rightIsSet) {
    const setSide: XPathValue = leftIsSet ? left : right;
    const other: XPathValue = leftIsSet ? right : left;
    const items: XPathNode[] = setSide.asNodeList();
    if (other.kind === XPathValueKind.BOOLEAN) {
      const otherBool: boolean = other.asBoolean();
      if (isEqualityOp(op)) {
        return compareBooleans(op, setSide.asBoolean(), otherBool);
      }
      const otherNum: number = otherBool ? 1 : 0;
      return leftIsSet
        ? compareNumbers(op, left.asBoolean() ? 1 : 0, otherNum)
        : compareNumbers(op, otherNum, right.asBoolean() ? 1 : 0);
    }
    for (const item of items) {
      const itemText: string = item.textValue();
      let hit: boolean = false;
      if (other.kind === XPathValueKind.NUMBER) {
        const itemNum: number = toXPathNumber(itemText);
        hit = leftIsSet
          ? compareNumbers(op, itemNum, other.num)
          : compareNumbers(op, other.num, itemNum);
      } else if (isEqualityOp(op)) {
        hit = leftIsSet
          ? compareStrings(op, itemText, other.asString())
          : compareStrings(op, other.asString(), itemText);
      } else {
        const itemNum: number = toXPathNumber(itemText);
        const otherNum: number = toXPathNumber(other.asString());
        hit = leftIsSet
          ? compareNumbers(op, itemNum, otherNum)
          : compareNumbers(op, otherNum, itemNum);
      }
      if (hit) {
        return true;
      }
    }
    return false;
  }
  if (!isEqualityOp(op)) {
    return compareNumbers(op, left.asNumber(), right.asNumber());
  }
  if (left.kind === XPathValueKind.BOOLEAN || right.kind === XPathValueKind.BOOLEAN) {
    return compareBooleans(op, left.asBoolean(), right.asBoolean());
  }
  if (left.kind === XPathValueKind.NUMBER || right.kind === XPathValueKind.NUMBER) {
    return compareNumbers(op, left.asNumber(), right.asNumber());
  }
  return compareStrings(op, left.asString(), right.asString());
}

/** 谓词是否放行：数值型按 position() 相等判断，其余按布尔值判断 */
function predicateHolds(value: XPathValue, position: number): boolean {
  if (value.kind === XPathValueKind.NUMBER) {
    return value.num === position;
  }
  return value.asBoolean();
}

/** 依次套用谓词；每一轮都按当前剩余列表重新编号（position() / last() 语义） */
function filterByPredicates(items: XPathNode[], predicates: XPathExpr[]): XPathNode[] {
  let current: XPathNode[] = items;
  for (const predicate of predicates) {
    if (current.length === 0) {
      return current;
    }
    const size: number = current.length;
    const kept: XPathNode[] = [];
    for (let i = 0; i < size; i++) {
      const ctx = new XPathContext(current[i], i + 1, size);
      const value: XPathValue = predicate.evaluate(ctx);
      if (predicateHolds(value, i + 1)) {
        kept.push(current[i]);
      }
    }
    current = kept;
  }
  return current;
}

/** 按文档序排序（union 用）；属性引用紧跟在宿主元素之后 */
class OrderedEntry {
  item: XPathNode;
  key: number;

  constructor(item: XPathNode, key: number) {
    this.item = item;
    this.key = key;
  }
}

function orderByDocument(items: XPathNode[]): XPathNode[] {
  if (items.length < 2) {
    return items;
  }
  const root: HtmlNode = documentRootOf(items[0].node);
  const index: Map<HtmlNode, number> = new Map<HtmlNode, number>();
  const allNodes: HtmlNode[] = [];
  collectAllNodes(root, allNodes);
  for (let i = 0; i < allNodes.length; i++) {
    index.set(allNodes[i], i);
  }
  const entries: OrderedEntry[] = [];
  for (const item of items) {
    const base: number | undefined = index.get(item.node);
    const order: number = base === undefined ? 0 : base;
    entries.push(new OrderedEntry(item, item.attrName.length > 0 ? order + 0.5 : order));
  }
  entries.sort((a: OrderedEntry, b: OrderedEntry): number => a.key - b.key);
  const out: XPathNode[] = [];
  for (const entry of entries) {
    out.push(entry.item);
  }
  return out;
}

// ══════════════════════════ 步（轴 + 节点测试 + 谓词） ══════════════════════════

/** 节点测试 */
export class XPathNodeTest {
  readonly kind: XPathNodeTestKind;
  readonly name: string;

  constructor(kind: XPathNodeTestKind, name: string = '') {
    this.kind = kind;
    this.name = name;
  }
}

/**
 * 位置步。candidates() 产出「某上下文节点沿该轴可达且通过节点测试」的有序节点列表，
 * 谓词在 XPathPathExpr 里按该列表编号求值。
 */
export class XPathStep {
  readonly axis: XPathAxis;
  readonly testKind: XPathNodeTestKind;
  /** 已小写；`*` 表示通配 */
  readonly testName: string;
  readonly predicates: XPathExpr[];

  constructor(axis: XPathAxis, testKind: XPathNodeTestKind, testName: string = '',
    predicates: XPathExpr[] = []) {
    this.axis = axis;
    this.testKind = testKind;
    this.testName = testName;
    this.predicates = predicates;
  }

  /** `//` 展开出来的隐式步：descendant-or-self::node() */
  static descendantOrSelf(): XPathStep {
    return new XPathStep(XPathAxis.DESCENDANT_OR_SELF, XPathNodeTestKind.NODE);
  }

  /** 该节点是否通过节点测试 */
  matches(node: XPathNode): boolean {
    if (node.attrName.length > 0) {
      if (this.testKind === XPathNodeTestKind.NODE) {
        return true;
      }
      if (this.testKind !== XPathNodeTestKind.NAME) {
        return false;
      }
      return this.testName === XPATH_WILDCARD || node.attrName.toLowerCase() === this.testName;
    }
    if (this.testKind === XPathNodeTestKind.NODE) {
      return true;
    }
    if (this.testKind === XPathNodeTestKind.TEXT) {
      return node.node.type === HtmlNodeType.TEXT || node.node.type === HtmlNodeType.CDATA
        || node.node.type === HtmlNodeType.DATA;
    }
    if (this.testKind === XPathNodeTestKind.COMMENT) {
      return node.node.type === HtmlNodeType.COMMENT;
    }
    if (node.node.type !== HtmlNodeType.ELEMENT) {
      return false;
    }
    if (this.testName === XPATH_WILDCARD) {
      return true;
    }
    return node.node.tagName.toLowerCase() === this.testName;
  }

  /** 沿轴取候选并按节点测试过滤 */
  candidates(ctxNode: XPathNode): XPathNode[] {
    const raw: XPathNode[] = [];
    this.collectAxis(ctxNode, raw);
    if (raw.length === 0) {
      return raw;
    }
    const out: XPathNode[] = [];
    for (const node of raw) {
      if (this.matches(node)) {
        out.push(node);
      }
    }
    return out;
  }

  private collectAxis(ctxNode: XPathNode, out: XPathNode[]): void {
    const isAttr: boolean = ctxNode.attrName.length > 0;
    const owner: HtmlNode = ctxNode.node;
    switch (this.axis) {
      case XPathAxis.SELF:
        out.push(ctxNode);
        return;
      case XPathAxis.PARENT: {
        const parent: HtmlNode | null = owner.parent;
        if (parent !== null) {
          out.push(new XPathNode(parent));
        }
        return;
      }
      case XPathAxis.CHILD:
        if (isAttr) {
          return;
        }
        for (const child of owner.childList) {
          out.push(new XPathNode(child));
        }
        return;
      case XPathAxis.DESCENDANT_OR_SELF:
        if (isAttr) {
          out.push(ctxNode);
          return;
        }
        collectDescendants(owner, out, true);
        return;
      case XPathAxis.DESCENDANT:
        if (isAttr) {
          return;
        }
        collectDescendants(owner, out, false);
        return;
      case XPathAxis.ANCESTOR:
      case XPathAxis.ANCESTOR_OR_SELF: {
        if (this.axis === XPathAxis.ANCESTOR_OR_SELF) {
          out.push(ctxNode);
        }
        let cursor: HtmlNode | null = owner.parent;
        while (cursor !== null) {
          out.push(new XPathNode(cursor));
          cursor = cursor.parent;
        }
        return;
      }
      case XPathAxis.FOLLOWING_SIBLING:
      case XPathAxis.PRECEDING_SIBLING: {
        if (isAttr) {
          return;
        }
        const parent: HtmlNode | null = owner.parent;
        if (parent === null) {
          return;
        }
        const siblings: HtmlNode[] = parent.childList;
        const index: number = siblings.indexOf(owner);
        if (index < 0) {
          return;
        }
        if (this.axis === XPathAxis.FOLLOWING_SIBLING) {
          for (let i = index + 1; i < siblings.length; i++) {
            out.push(new XPathNode(siblings[i]));
          }
        } else {
          for (let i = index - 1; i >= 0; i--) {
            out.push(new XPathNode(siblings[i]));
          }
        }
        return;
      }
      case XPathAxis.FOLLOWING:
      case XPathAxis.PRECEDING: {
        if (isAttr) {
          return;
        }
        const allNodes: HtmlNode[] = [];
        collectAllNodes(documentRootOf(owner), allNodes);
        const position: number = allNodes.indexOf(owner);
        if (position < 0) {
          return;
        }
        if (this.axis === XPathAxis.FOLLOWING) {
          for (let i = position + 1; i < allNodes.length; i++) {
            if (!isDescendantOf(allNodes[i], owner)) {
              out.push(new XPathNode(allNodes[i]));
            }
          }
        } else {
          for (let i = position - 1; i >= 0; i--) {
            if (!isDescendantOf(owner, allNodes[i])) {
              out.push(new XPathNode(allNodes[i]));
            }
          }
        }
        return;
      }
      case XPathAxis.ATTRIBUTE: {
        if (isAttr || owner.type !== HtmlNodeType.ELEMENT) {
          return;
        }
        owner.attrs.forEach((value: string, key: string) => {
          out.push(new XPathNode(owner, key));
        });
        return;
      }
      default:
        return;
    }
  }
}

/** candidate 是否是 ancestor 的后代（不含自身） */
function isDescendantOf(candidate: HtmlNode, ancestor: HtmlNode): boolean {
  let cursor: HtmlNode | null = candidate.parent;
  while (cursor !== null) {
    if (cursor === ancestor) {
      return true;
    }
    cursor = cursor.parent;
  }
  return false;
}

// ══════════════════════════ 表达式 ══════════════════════════

/** 字符串字面量 */
export class XPathLiteralExpr implements XPathExpr {
  private readonly value: string;

  constructor(value: string) {
    this.value = value;
  }

  evaluate(ctx: XPathContext): XPathValue {
    return XPathValue.ofString(this.value);
  }
}

/** 数字字面量 */
export class XPathNumberExpr implements XPathExpr {
  private readonly value: number;

  constructor(value: number) {
    this.value = value;
  }

  evaluate(ctx: XPathContext): XPathValue {
    return XPathValue.ofNumber(this.value);
  }
}

/** 一元负号 */
export class XPathUnaryExpr implements XPathExpr {
  private readonly operand: XPathExpr;

  constructor(operand: XPathExpr) {
    this.operand = operand;
  }

  evaluate(ctx: XPathContext): XPathValue {
    return XPathValue.ofNumber(-this.operand.evaluate(ctx).asNumber());
  }
}

/** 二元运算（含 `|` 并集） */
export class XPathBinaryExpr implements XPathExpr {
  private readonly op: XPathOp;
  private readonly left: XPathExpr;
  private readonly right: XPathExpr;

  constructor(op: XPathOp, left: XPathExpr, right: XPathExpr) {
    this.op = op;
    this.left = left;
    this.right = right;
  }

  evaluate(ctx: XPathContext): XPathValue {
    if (this.op === XPathOp.UNION) {
      const leftItems: XPathNode[] = this.left.evaluate(ctx).asNodeList();
      const rightItems: XPathNode[] = this.right.evaluate(ctx).asNodeList();
      const set = new XPathNodeSet();
      set.addAll(leftItems);
      set.addAll(rightItems);
      return XPathValue.ofList(orderByDocument(set.toArray()));
    }
    if (this.op === XPathOp.AND) {
      if (!this.left.evaluate(ctx).asBoolean()) {
        return XPathValue.ofBoolean(false);
      }
      return XPathValue.ofBoolean(this.right.evaluate(ctx).asBoolean());
    }
    if (this.op === XPathOp.OR) {
      if (this.left.evaluate(ctx).asBoolean()) {
        return XPathValue.ofBoolean(true);
      }
      return XPathValue.ofBoolean(this.right.evaluate(ctx).asBoolean());
    }
    const leftValue: XPathValue = this.left.evaluate(ctx);
    const rightValue: XPathValue = this.right.evaluate(ctx);
    if (this.op === XPathOp.ADD) {
      return XPathValue.ofNumber(leftValue.asNumber() + rightValue.asNumber());
    }
    if (this.op === XPathOp.SUBTRACT) {
      return XPathValue.ofNumber(leftValue.asNumber() - rightValue.asNumber());
    }
    if (this.op === XPathOp.MULTIPLY) {
      return XPathValue.ofNumber(leftValue.asNumber() * rightValue.asNumber());
    }
    if (this.op === XPathOp.DIVIDE) {
      return XPathValue.ofNumber(leftValue.asNumber() / rightValue.asNumber());
    }
    if (this.op === XPathOp.MODULO) {
      return XPathValue.ofNumber(leftValue.asNumber() % rightValue.asNumber());
    }
    return XPathValue.ofBoolean(compareValues(this.op, leftValue, rightValue));
  }
}

/** 主表达式 + 谓词（`(//div)[1]`） */
export class XPathFilterExpr implements XPathExpr {
  private readonly base: XPathExpr;
  private readonly predicates: XPathExpr[];

  constructor(base: XPathExpr, predicates: XPathExpr[]) {
    this.base = base;
    this.predicates = predicates;
  }

  evaluate(ctx: XPathContext): XPathValue {
    const items: XPathNode[] = this.base.evaluate(ctx).asNodeList();
    return XPathValue.ofList(filterByPredicates(items, this.predicates));
  }
}

/** 位置路径：起点 + 一串步 */
export class XPathPathExpr implements XPathExpr {
  private readonly startKind: XPathStartKind;
  private readonly startExpr: XPathExpr | null;
  private readonly steps: XPathStep[];

  constructor(startKind: XPathStartKind, startExpr: XPathExpr | null, steps: XPathStep[]) {
    this.startKind = startKind;
    this.startExpr = startExpr;
    this.steps = steps;
  }

  stepCount(): number {
    return this.steps.length;
  }

  evaluate(ctx: XPathContext): XPathValue {
    let current: XPathNode[] = this.initialNodes(ctx);
    for (const step of this.steps) {
      if (current.length === 0) {
        break;
      }
      const next = new XPathNodeSet();
      for (const ctxNode of current) {
        let candidates: XPathNode[] = step.candidates(ctxNode);
        if (candidates.length === 0) {
          continue;
        }
        if (step.predicates.length > 0) {
          candidates = filterByPredicates(candidates, step.predicates);
        }
        for (const candidate of candidates) {
          next.add(candidate);
        }
      }
      current = next.toArray();
    }
    return XPathValue.ofList(current);
  }

  private initialNodes(ctx: XPathContext): XPathNode[] {
    if (this.startKind === XPathStartKind.ROOT) {
      const root: HtmlNode = documentRootOf(ctx.node.node);
      return [new XPathNode(root)];
    }
    if (this.startKind === XPathStartKind.EXPR) {
      if (this.startExpr === null) {
        return [];
      }
      return this.startExpr.evaluate(ctx).asNodeList();
    }
    return [ctx.node];
  }
}

// ══════════════════════════ 函数 ══════════════════════════

/** 已实现的函数名（其余在编译期直接报错，便于书源调试时定位） */
const XPATH_FUNCTIONS: Set<string> = new Set<string>([
  'text', 'last', 'position', 'count',
  'normalize-space', 'string-length', 'concat', 'contains', 'starts-with', 'ends-with',
  'substring', 'substring-before', 'substring-after', 'translate',
  'string', 'number', 'boolean', 'not', 'true', 'false',
  'name', 'local-name', 'sum', 'floor', 'ceiling', 'round', 'matches',
  'lower-case', 'upper-case'
]);

function argString(args: XPathExpr[], index: number, ctx: XPathContext): string {
  if (index >= args.length) {
    return ctx.node.textValue();
  }
  return args[index].evaluate(ctx).asString();
}

function argNumber(args: XPathExpr[], index: number, ctx: XPathContext): number {
  if (index >= args.length) {
    return toXPathNumber(ctx.node.textValue());
  }
  return args[index].evaluate(ctx).asNumber();
}

function argNodes(args: XPathExpr[], index: number, ctx: XPathContext): XPathNode[] {
  if (index >= args.length) {
    return [];
  }
  return args[index].evaluate(ctx).asNodeList();
}

/** 函数调用 */
export class XPathFunctionExpr implements XPathExpr {
  private readonly name: string;
  private readonly args: XPathExpr[];

  constructor(name: string, args: XPathExpr[]) {
    this.name = name.toLowerCase();
    this.args = args;
  }

  /** 参数个数是否在允许区间内（编译期校验用） */
  static isKnown(name: string): boolean {
    return XPATH_FUNCTIONS.has(name.toLowerCase());
  }

  evaluate(ctx: XPathContext): XPathValue {
    if (this.name === 'last') {
      return XPathValue.ofNumber(ctx.size);
    }
    if (this.name === 'position') {
      return XPathValue.ofNumber(ctx.position);
    }
    if (this.name === 'count') {
      return XPathValue.ofNumber(argNodes(this.args, 0, ctx).length);
    }
    if (this.name === 'text') {
      return XPathValue.ofString(ctx.node.textValue());
    }
    if (this.name === 'normalize-space') {
      return XPathValue.ofString(normalizeSpaces(argString(this.args, 0, ctx)));
    }
    if (this.name === 'string-length') {
      return XPathValue.ofNumber(argString(this.args, 0, ctx).length);
    }
    if (this.name === 'concat') {
      let out: string = '';
      for (const arg of this.args) {
        out += arg.evaluate(ctx).asString();
      }
      return XPathValue.ofString(out);
    }
    if (this.name === 'contains') {
      const haystack: string = argString(this.args, 0, ctx);
      const needle: string = argString(this.args, 1, ctx);
      return XPathValue.ofBoolean(haystack.indexOf(needle) >= 0);
    }
    if (this.name === 'starts-with') {
      const haystack: string = argString(this.args, 0, ctx);
      const prefix: string = argString(this.args, 1, ctx);
      return XPathValue.ofBoolean(haystack.startsWith(prefix));
    }
    if (this.name === 'ends-with') {
      const haystack: string = argString(this.args, 0, ctx);
      const suffix: string = argString(this.args, 1, ctx);
      return XPathValue.ofBoolean(suffix.length === 0 || haystack.endsWith(suffix));
    }
    if (this.name === 'not') {
      if (this.args.length === 0) {
        return XPathValue.ofBoolean(true);
      }
      return XPathValue.ofBoolean(!this.args[0].evaluate(ctx).asBoolean());
    }
    if (this.name === 'true') {
      return XPathValue.ofBoolean(true);
    }
    if (this.name === 'false') {
      return XPathValue.ofBoolean(false);
    }
    if (this.name === 'string') {
      return XPathValue.ofString(argString(this.args, 0, ctx));
    }
    if (this.name === 'number') {
      return XPathValue.ofNumber(argNumber(this.args, 0, ctx));
    }
    if (this.name === 'boolean') {
      if (this.args.length === 0) {
        return XPathValue.ofBoolean(true);
      }
      return XPathValue.ofBoolean(this.args[0].evaluate(ctx).asBoolean());
    }
    if (this.name === 'name' || this.name === 'local-name') {
      if (this.args.length === 0) {
        return XPathValue.ofString(ctx.node.nodeName());
      }
      const nodes: XPathNode[] = argNodes(this.args, 0, ctx);
      if (nodes.length === 0) {
        return XPathValue.ofString('');
      }
      return XPathValue.ofString(nodes[0].nodeName());
    }
    if (this.name === 'substring') {
      return XPathValue.ofString(this.substringValue(ctx));
    }
    if (this.name === 'substring-before') {
      const source: string = argString(this.args, 0, ctx);
      const marker: string = argString(this.args, 1, ctx);
      const index: number = source.indexOf(marker);
      return XPathValue.ofString(index <= 0 ? '' : source.substring(0, index));
    }
    if (this.name === 'substring-after') {
      const source: string = argString(this.args, 0, ctx);
      const marker: string = argString(this.args, 1, ctx);
      const index: number = source.indexOf(marker);
      if (index < 0) {
        return XPathValue.ofString('');
      }
      return XPathValue.ofString(source.substring(index + marker.length));
    }
    if (this.name === 'translate') {
      return XPathValue.ofString(this.translateValue(ctx));
    }
    if (this.name === 'sum') {
      let total: number = 0;
      for (const item of argNodes(this.args, 0, ctx)) {
        total += toXPathNumber(item.textValue());
      }
      return XPathValue.ofNumber(total);
    }
    if (this.name === 'floor') {
      return XPathValue.ofNumber(Math.floor(argNumber(this.args, 0, ctx)));
    }
    if (this.name === 'ceiling') {
      return XPathValue.ofNumber(Math.ceil(argNumber(this.args, 0, ctx)));
    }
    if (this.name === 'round') {
      return XPathValue.ofNumber(Math.round(argNumber(this.args, 0, ctx)));
    }
    if (this.name === 'matches') {
      const source: string = argString(this.args, 0, ctx);
      const pattern: string = argString(this.args, 1, ctx);
      let hit: boolean = false;
      try {
        const re: RegExp | null = safeCompile(pattern);
        hit = re !== null && re.test(source);
      } catch (error) {
        hit = false;
      }
      return XPathValue.ofBoolean(hit);
    }
    if (this.name === 'lower-case') {
      return XPathValue.ofString(argString(this.args, 0, ctx).toLowerCase());
    }
    if (this.name === 'upper-case') {
      return XPathValue.ofString(argString(this.args, 0, ctx).toUpperCase());
    }
    return XPathValue.ofString('');
  }

  private substringValue(ctx: XPathContext): string {
    const source: string = argString(this.args, 0, ctx);
    const startRaw: number = argNumber(this.args, 1, ctx);
    if (Number.isNaN(startRaw)) {
      return '';
    }
    const begin: number = Math.max(0, Math.round(startRaw) - 1);
    let end: number = source.length;
    if (this.args.length > 2) {
      const lengthRaw: number = argNumber(this.args, 2, ctx);
      if (!Number.isNaN(lengthRaw)) {
        end = Math.min(source.length, begin + Math.max(0, Math.round(lengthRaw)));
      }
    }
    if (end <= begin || begin >= source.length) {
      return '';
    }
    return source.substring(begin, end);
  }

  private translateValue(ctx: XPathContext): string {
    const source: string = argString(this.args, 0, ctx);
    const from: string = argString(this.args, 1, ctx);
    const to: string = argString(this.args, 2, ctx);
    let out: string = '';
    for (let i = 0; i < source.length; i++) {
      const ch: string = source.charAt(i);
      const index: number = from.indexOf(ch);
      if (index < 0) {
        out += ch;
      } else if (index < to.length) {
        out += to.charAt(index);
      }
    }
    return out;
  }
}

// ══════════════════════════ 解析器 ══════════════════════════

/** 轴名 → 轴枚举；不认识的返回 null */
function axisOfName(name: string): XPathAxis | null {
  switch (name.toLowerCase()) {
    case 'child':
      return XPathAxis.CHILD;
    case 'descendant':
      return XPathAxis.DESCENDANT;
    case 'descendant-or-self':
      return XPathAxis.DESCENDANT_OR_SELF;
    case 'parent':
      return XPathAxis.PARENT;
    case 'ancestor':
      return XPathAxis.ANCESTOR;
    case 'ancestor-or-self':
      return XPathAxis.ANCESTOR_OR_SELF;
    case 'self':
      return XPathAxis.SELF;
    case 'following-sibling':
      return XPathAxis.FOLLOWING_SIBLING;
    case 'preceding-sibling':
      return XPathAxis.PRECEDING_SIBLING;
    case 'following':
      return XPathAxis.FOLLOWING;
    case 'preceding':
      return XPathAxis.PRECEDING;
    case 'attribute':
      return XPathAxis.ATTRIBUTE;
    default:
      return null;
  }
}

/**
 * 递归下降解析器。**不抛异常**：出错时把原因写进 error 并让调用链返回 null，
 * 顶层 parse() 因此可以安全地被缓存层反复调用。
 */
export class XPathParser {
  private readonly src: string;
  private pos: number = 0;
  /** 解析失败原因；'' 表示一切正常 */
  error: string = '';

  constructor(src: string) {
    this.src = src;
  }

  /** 解析整条表达式；失败返回 null 并置 error */
  parse(): XPathExpr | null {
    this.skipSpace();
    if (this.pos >= this.src.length) {
      this.error = 'XPath 表达式为空';
      return null;
    }
    const expr: XPathExpr | null = this.parseOr();
    if (this.error.length > 0 || expr === null) {
      return null;
    }
    this.skipSpace();
    if (this.pos < this.src.length) {
      this.error = 'XPath 表达式在 "' + this.src.substring(this.pos) + '" 处无法解析';
      return null;
    }
    return expr;
  }

  // ────────────────────────── 优先级链 ──────────────────────────

  private parseOr(): XPathExpr | null {
    let left: XPathExpr | null = this.parseAnd();
    while (left !== null && this.error.length === 0) {
      this.skipSpace();
      if (!this.matchWord('or')) {
        break;
      }
      this.pos += 2;
      const right: XPathExpr | null = this.parseAnd();
      if (right === null) {
        return null;
      }
      left = new XPathBinaryExpr(XPathOp.OR, left, right);
    }
    return left;
  }

  private parseAnd(): XPathExpr | null {
    let left: XPathExpr | null = this.parseEquality();
    while (left !== null && this.error.length === 0) {
      this.skipSpace();
      if (!this.matchWord('and')) {
        break;
      }
      this.pos += 3;
      const right: XPathExpr | null = this.parseEquality();
      if (right === null) {
        return null;
      }
      left = new XPathBinaryExpr(XPathOp.AND, left, right);
    }
    return left;
  }

  private parseEquality(): XPathExpr | null {
    let left: XPathExpr | null = this.parseRelational();
    while (left !== null && this.error.length === 0) {
      this.skipSpace();
      const ch: string = this.peek();
      if (ch === '=') {
        this.pos++;
        const right: XPathExpr | null = this.parseRelational();
        if (right === null) {
          return null;
        }
        left = new XPathBinaryExpr(XPathOp.EQUAL, left, right);
        continue;
      }
      if (ch === '!' && this.peekAt(1) === '=') {
        this.pos += 2;
        const right: XPathExpr | null = this.parseRelational();
        if (right === null) {
          return null;
        }
        left = new XPathBinaryExpr(XPathOp.NOT_EQUAL, left, right);
        continue;
      }
      break;
    }
    return left;
  }

  private parseRelational(): XPathExpr | null {
    let left: XPathExpr | null = this.parseAdditive();
    while (left !== null && this.error.length === 0) {
      this.skipSpace();
      const ch: string = this.peek();
      let op: XPathOp | null = null;
      let width: number = 1;
      if (ch === '<') {
        if (this.peekAt(1) === '=') {
          op = XPathOp.LESS_OR_EQUAL;
          width = 2;
        } else {
          op = XPathOp.LESS;
        }
      } else if (ch === '>') {
        if (this.peekAt(1) === '=') {
          op = XPathOp.GREATER_OR_EQUAL;
          width = 2;
        } else {
          op = XPathOp.GREATER;
        }
      }
      if (op === null) {
        break;
      }
      this.pos += width;
      const right: XPathExpr | null = this.parseAdditive();
      if (right === null) {
        return null;
      }
      left = new XPathBinaryExpr(op, left, right);
    }
    return left;
  }

  private parseAdditive(): XPathExpr | null {
    let left: XPathExpr | null = this.parseMultiplicative();
    while (left !== null && this.error.length === 0) {
      this.skipSpace();
      const ch: string = this.peek();
      let op: XPathOp;
      if (ch === '+') {
        op = XPathOp.ADD;
      } else if (ch === '-') {
        op = XPathOp.SUBTRACT;
      } else {
        break;
      }
      this.pos++;
      const right: XPathExpr | null = this.parseMultiplicative();
      if (right === null) {
        return null;
      }
      left = new XPathBinaryExpr(op, left, right);
    }
    return left;
  }

  private parseMultiplicative(): XPathExpr | null {
    let left: XPathExpr | null = this.parseUnary();
    while (left !== null && this.error.length === 0) {
      this.skipSpace();
      const ch: string = this.peek();
      let op: XPathOp | null = null;
      let width: number = 1;
      if (ch === '*') {
        op = XPathOp.MULTIPLY;
      } else if (this.matchWord('div')) {
        op = XPathOp.DIVIDE;
        width = 3;
      } else if (this.matchWord('mod')) {
        op = XPathOp.MODULO;
        width = 3;
      }
      if (op === null) {
        break;
      }
      this.pos += width;
      const right: XPathExpr | null = this.parseUnary();
      if (right === null) {
        return null;
      }
      left = new XPathBinaryExpr(op, left, right);
    }
    return left;
  }

  private parseUnary(): XPathExpr | null {
    this.skipSpace();
    if (this.peek() === '-') {
      this.pos++;
      const operand: XPathExpr | null = this.parseUnary();
      if (operand === null) {
        return null;
      }
      return new XPathUnaryExpr(operand);
    }
    return this.parseUnion();
  }

  private parseUnion(): XPathExpr | null {
    let left: XPathExpr | null = this.parsePath();
    while (left !== null && this.error.length === 0) {
      this.skipSpace();
      if (this.peek() !== '|') {
        break;
      }
      this.pos++;
      const right: XPathExpr | null = this.parsePath();
      if (right === null) {
        return null;
      }
      left = new XPathBinaryExpr(XPathOp.UNION, left, right);
    }
    return left;
  }

  // ────────────────────────── 路径 / 步 ──────────────────────────

  private parsePath(): XPathExpr | null {
    this.skipSpace();
    if (this.error.length > 0) {
      return null;
    }
    const ch: string = this.peek();
    if (ch.length === 0) {
      this.error = 'XPath 表达式不完整';
      return null;
    }
    if (ch === '(' || ch === '\'' || ch === '"') {
      return this.parseFilterOrPrimary();
    }
    if (isDigitCode(ch.charCodeAt(0))) {
      return this.parseFilterOrPrimary();
    }
    if (ch === '.') {
      if (isDigitCode(this.peekAt(1).charCodeAt(0))) {
        return this.parseFilterOrPrimary();
      }
      return this.parseLocationPath();
    }
    if (ch === '$') {
      this.error = '不支持 XPath 变量引用 "$"';
      return null;
    }
    if (ch === '*' || ch === '@' || ch === '/') {
      return this.parseLocationPath();
    }
    const save: number = this.pos;
    const name: string = this.readName();
    this.skipSpace();
    const isFunction: boolean = name.length > 0 && this.peek() === '(';
    this.pos = save;
    if (isFunction) {
      return this.parseFilterOrPrimary();
    }
    return this.parseLocationPath();
  }

  /** 主表达式（可带谓词/后续步）：函数调用、字面量、括号表达式 */
  private parseFilterOrPrimary(): XPathExpr | null {
    const primary: XPathExpr | null = this.parsePrimary();
    if (primary === null) {
      return null;
    }
    const predicates: XPathExpr[] = [];
    while (this.error.length === 0) {
      this.skipSpace();
      if (this.peek() !== '[') {
        break;
      }
      const predicate: XPathExpr | null = this.parsePredicate();
      if (predicate === null) {
        return null;
      }
      predicates.push(predicate);
    }
    let expr: XPathExpr = primary;
    if (predicates.length > 0) {
      expr = new XPathFilterExpr(primary, predicates);
    }
    this.skipSpace();
    if (this.peek() !== '/') {
      return expr;
    }
    const steps: XPathStep[] = [];
    while (this.error.length === 0) {
      this.skipSpace();
      if (this.peek() !== '/') {
        break;
      }
      this.pos++;
      if (this.peek() === '/') {
        this.pos++;
        steps.push(XPathStep.descendantOrSelf());
      }
      const step: XPathStep | null = this.parseStep();
      if (step === null) {
        if (this.error.length === 0) {
          this.error = 'XPath 路径在 "' + this.src.substring(this.pos) + '" 处缺少节点';
        }
        return null;
      }
      steps.push(step);
    }
    return new XPathPathExpr(XPathStartKind.EXPR, expr, steps);
  }

  private parsePrimary(): XPathExpr | null {
    this.skipSpace();
    const ch: string = this.peek();
    if (ch.length === 0) {
      this.error = 'XPath 表达式不完整';
      return null;
    }
    if (ch === '(') {
      this.pos++;
      const inner: XPathExpr | null = this.parseOr();
      if (inner === null) {
        return null;
      }
      this.skipSpace();
      if (this.peek() !== ')') {
        this.error = 'XPath 缺少右括号: "' + this.src + '"';
        return null;
      }
      this.pos++;
      return inner;
    }
    if (ch === '\'' || ch === '"') {
      return new XPathLiteralExpr(this.readStringLiteral());
    }
    if (isDigitCode(ch.charCodeAt(0)) || ch === '.') {
      return new XPathNumberExpr(this.readNumberValue());
    }
    const name: string = this.readName();
    if (name.length === 0) {
      this.error = 'XPath 在 "' + this.src.substring(this.pos) + '" 处缺少操作数';
      return null;
    }
    this.skipSpace();
    if (this.peek() !== '(') {
      this.error = 'XPath 在 "' + this.src.substring(this.pos) + '" 处缺少 "("';
      return null;
    }
    const functionName: string = localNameOf(name).toLowerCase();
    if (!XPathFunctionExpr.isKnown(functionName)) {
      this.error = '不支持的 XPath 函数 "' + name + '()"';
      return null;
    }
    this.pos++;
    const args: XPathExpr[] = [];
    this.skipSpace();
    if (this.peek() === ')') {
      this.pos++;
      return new XPathFunctionExpr(functionName, args);
    }
    while (this.error.length === 0) {
      const arg: XPathExpr | null = this.parseOr();
      if (arg === null) {
        return null;
      }
      args.push(arg);
      this.skipSpace();
      if (this.peek() === ',') {
        this.pos++;
        continue;
      }
      break;
    }
    this.skipSpace();
    if (this.peek() !== ')') {
      this.error = 'XPath 函数 "' + name + '()" 缺少右括号';
      return null;
    }
    this.pos++;
    return new XPathFunctionExpr(functionName, args);
  }

  /** 绝对/相对位置路径 */
  private parseLocationPath(): XPathExpr | null {
    this.skipSpace();
    const steps: XPathStep[] = [];
    let startKind: XPathStartKind = XPathStartKind.CONTEXT;
    if (this.peek() === '/') {
      this.pos++;
      startKind = XPathStartKind.ROOT;
      if (this.peek() === '/') {
        this.pos++;
        steps.push(XPathStep.descendantOrSelf());
        const first: XPathStep | null = this.parseStep();
        if (first === null) {
          if (this.error.length === 0) {
            this.error = 'XPath 的 "//" 后缺少节点测试';
          }
          return null;
        }
        steps.push(first);
        return this.parseStepTail(startKind, steps);
      }
    }
    const first: XPathStep | null = this.parseStep();
    if (first === null) {
      if (startKind === XPathStartKind.ROOT && this.error.length === 0) {
        // 只有 "/"：选中文档根
        return new XPathPathExpr(startKind, null, steps);
      }
      if (this.error.length === 0) {
        this.error = 'XPath 在 "' + this.src.substring(this.pos) + '" 处缺少节点测试';
      }
      return null;
    }
    steps.push(first);
    return this.parseStepTail(startKind, steps);
  }

  /** 连续的 `/step` 与 `//step` */
  private parseStepTail(startKind: XPathStartKind, steps: XPathStep[]): XPathExpr | null {
    while (this.error.length === 0) {
      this.skipSpace();
      if (this.peek() !== '/') {
        break;
      }
      this.pos++;
      if (this.peek() === '/') {
        this.pos++;
        steps.push(XPathStep.descendantOrSelf());
      }
      const step: XPathStep | null = this.parseStep();
      if (step === null) {
        if (this.error.length === 0) {
          this.error = 'XPath 路径在 "' + this.src.substring(this.pos) + '" 处缺少节点';
        }
        return null;
      }
      steps.push(step);
    }
    if (this.error.length > 0) {
      return null;
    }
    return new XPathPathExpr(startKind, null, steps);
  }

  /** 单个位置步 */
  private parseStep(): XPathStep | null {
    this.skipSpace();
    const ch: string = this.peek();
    if (ch.length === 0) {
      return null;
    }
    let axis: XPathAxis = XPathAxis.CHILD;
    let testKind: XPathNodeTestKind = XPathNodeTestKind.NODE;
    let testName: string = '';
    if (ch === '.') {
      if (this.peekAt(1) === '.') {
        this.pos += 2;
        axis = XPathAxis.PARENT;
        testKind = XPathNodeTestKind.NODE;
      } else {
        this.pos++;
        axis = XPathAxis.SELF;
        testKind = XPathNodeTestKind.NODE;
      }
    } else {
      if (ch === '@') {
        this.pos++;
        axis = XPathAxis.ATTRIBUTE;
      } else {
        const save: number = this.pos;
        const name: string = this.readName();
        this.skipSpace();
        if (name.length > 0 && this.peek() === ':' && this.peekAt(1) === ':') {
          const parsedAxis: XPathAxis | null = axisOfName(name);
          if (parsedAxis === null) {
            this.error = '不支持的 XPath 轴 "' + name + '::"';
            return null;
          }
          axis = parsedAxis;
          this.pos += 2;
        } else {
          this.pos = save;
        }
      }
      const test: XPathNodeTest | null = this.parseNodeTest();
      if (test === null) {
        return null;
      }
      testKind = test.kind;
      testName = test.name;
    }
    const predicates: XPathExpr[] = [];
    while (this.error.length === 0) {
      this.skipSpace();
      if (this.peek() !== '[') {
        break;
      }
      const predicate: XPathExpr | null = this.parsePredicate();
      if (predicate === null) {
        return null;
      }
      predicates.push(predicate);
    }
    if (this.error.length > 0) {
      return null;
    }
    return new XPathStep(axis, testKind, testName, predicates);
  }

  /** 节点测试：`*` / 名字 / `node()` / `text()` / `comment()` */
  private parseNodeTest(): XPathNodeTest | null {
    this.skipSpace();
    const ch: string = this.peek();
    if (ch === '*') {
      this.pos++;
      return new XPathNodeTest(XPathNodeTestKind.NAME, XPATH_WILDCARD);
    }
    const name: string = this.readName();
    if (name.length === 0) {
      this.error = 'XPath 在 "' + this.src.substring(this.pos) + '" 处缺少节点测试';
      return null;
    }
    if (this.peek() === '(') {
      this.pos++;
      this.skipSpace();
      if (this.peek() !== ')') {
        this.error = '不支持的节点测试 "' + name + '(...)"';
        return null;
      }
      this.pos++;
      const lower: string = localNameOf(name).toLowerCase();
      if (lower === 'node') {
        return new XPathNodeTest(XPathNodeTestKind.NODE);
      }
      if (lower === 'text') {
        return new XPathNodeTest(XPathNodeTestKind.TEXT);
      }
      if (lower === 'comment') {
        return new XPathNodeTest(XPathNodeTestKind.COMMENT);
      }
      this.error = '不支持的节点测试 "' + name + '()"';
      return null;
    }
    return new XPathNodeTest(XPathNodeTestKind.NAME, localNameOf(name).toLowerCase());
  }

  /** `[expr]` */
  private parsePredicate(): XPathExpr | null {
    this.skipSpace();
    if (this.peek() !== '[') {
      this.error = 'XPath 谓词缺少 "["';
      return null;
    }
    this.pos++;
    const inner: XPathExpr | null = this.parseOr();
    if (inner === null) {
      return null;
    }
    this.skipSpace();
    if (this.peek() !== ']') {
      this.error = 'XPath 谓词缺少 "]": "' + this.src + '"';
      return null;
    }
    this.pos++;
    return inner;
  }

  // ────────────────────────── 词法 ──────────────────────────

  private peek(): string {
    return this.pos < this.src.length ? this.src.charAt(this.pos) : '';
  }

  private peekAt(offset: number): string {
    const index: number = this.pos + offset;
    return index < this.src.length ? this.src.charAt(index) : '';
  }

  private skipSpace(): void {
    while (this.pos < this.src.length && isXPathSpace(this.src.charCodeAt(this.pos))) {
      this.pos++;
    }
  }

  /** 读名字；`::` 是轴分隔符，不属于名字（否则 `following-sibling::li` 会被整段吃掉） */
  private readName(): string {
    const start: number = this.pos;
    while (this.pos < this.src.length) {
      const code: number = this.src.charCodeAt(this.pos);
      if (code === 58 && this.pos + 1 < this.src.length
        && this.src.charCodeAt(this.pos + 1) === 58) {
        break;
      }
      if (!isNameCode(code)) {
        break;
      }
      this.pos++;
    }
    return this.src.substring(start, this.pos);
  }

  /** 关键字匹配（带右边界，避免 `div` 撞上 `divx`） */
  private matchWord(word: string): boolean {
    const end: number = this.pos + word.length;
    if (end > this.src.length) {
      return false;
    }
    if (this.src.substring(this.pos, end).toLowerCase() !== word) {
      return false;
    }
    if (end < this.src.length && isNameCode(this.src.charCodeAt(end))) {
      return false;
    }
    return true;
  }

  private readStringLiteral(): string {
    const quote: string = this.peek();
    this.pos++;
    let out: string = '';
    while (this.pos < this.src.length) {
      const ch: string = this.src.charAt(this.pos);
      if (ch === quote) {
        this.pos++;
        return out;
      }
      out += ch;
      this.pos++;
    }
    this.error = 'XPath 字符串字面量未闭合: "' + this.src + '"';
    return out;
  }

  private readNumberValue(): number {
    const start: number = this.pos;
    while (this.pos < this.src.length && isDigitCode(this.src.charCodeAt(this.pos))) {
      this.pos++;
    }
    if (this.peek() === '.') {
      this.pos++;
      while (this.pos < this.src.length && isDigitCode(this.src.charCodeAt(this.pos))) {
        this.pos++;
      }
    }
    const text: string = this.src.substring(start, this.pos);
    const value: number = Number(text);
    return Number.isNaN(value) ? 0 : value;
  }
}

/** 去掉命名空间前缀：`xhtml:div` → `div` */
function localNameOf(name: string): string {
  const colon: number = name.lastIndexOf(':');
  return colon >= 0 ? name.substring(colon + 1) : name;
}

// ══════════════════════════ 编译产物与门面 ══════════════════════════

/** 一条 selector 的编译结果；expr 为 null 时 error 里是失败原因 */
export class CompiledXPath {
  readonly source: string;
  readonly expr: XPathExpr | null;
  readonly error: string;

  constructor(source: string, expr: XPathExpr | null, error: string) {
    this.source = source;
    this.expr = expr;
    this.error = error;
  }

  isOk(): boolean {
    return this.expr !== null && this.error.length === 0;
  }

  /** 以 root 为上下文求值；编译失败返回空节点集 */
  evaluate(root: HtmlNode): XPathValue {
    if (this.expr === null) {
      return XPathValue.ofList([]);
    }
    const ctx = new XPathContext(new XPathNode(root), 1, 1);
    return this.expr.evaluate(ctx);
  }
}

/**
 * XPath 引擎门面（JsoupXpath 的 JXDocument.sel / selN 的等价物）。
 * 编译结果按 selector 字符串缓存 —— 书源同一章里会反复求值同一批规则，命中率很高。
 */
export class XPath {
  /** 编译缓存上限：超过就整体清空（书源数量有限，简单策略足够） */
  private static readonly CACHE_LIMIT: number = 512;
  private static cache: Map<string, CompiledXPath> = new Map<string, CompiledXPath>();

  // ────────────────────────── 编译与校验 ──────────────────────────

  /** 编译并缓存；**不抛异常**，失败信息在返回值的 error 上 */
  static compile(path: string): CompiledXPath {
    const key: string = path === null || path === undefined ? '' : trimXPathSpace(path);
    // 「XPath 缓存」开关关闭时跳过缓存读写：每次重新编译（调试规则变更时用）
    const useCache: boolean = SettingsBridge.bool(KEY_XPATH_CACHE, true);
    if (useCache) {
      const cached: CompiledXPath | undefined = XPath.cache.get(key);
      if (cached !== undefined) {
        return cached;
      }
    }
    let compiled: CompiledXPath;
    if (key.length === 0) {
      compiled = new CompiledXPath(key, null, 'XPath 表达式为空');
    } else {
      const parser = new XPathParser(key);
      const expr: XPathExpr | null = parser.parse();
      const error: string = expr === null
        ? (parser.error.length > 0 ? parser.error : 'XPath 表达式无法解析')
        : '';
      compiled = new CompiledXPath(key, expr, error);
    }
    if (useCache) {
      if (XPath.cache.size >= XPath.CACHE_LIMIT) {
        XPath.cache.clear();
      }
      XPath.cache.set(key, compiled);
    }
    return compiled;
  }

  /** 合法性检查：'' = 合法，否则是错误原因（书源编辑面板可直接展示） */
  static validate(path: string): string {
    return XPath.compile(path).error;
  }

  /** selector 是否可编译 */
  static isValid(path: string): boolean {
    return XPath.compile(path).isOk();
  }

  // ────────────────────────── 求值 ──────────────────────────

  /** 完整求值，返回四类值之一（数字/布尔/字符串/节点集） */
  static evaluate(root: HtmlNode, path: string): XPathValue {
    return XPath.compile(path).evaluate(root);
  }

  /** 节点集结果（含属性引用与文本节点引用） */
  static selectNodeSet(root: HtmlNode, path: string): XPathNode[] {
    return XPath.evaluate(root, path).asNodeList();
  }

  /**
   * 节点结果 → HtmlNode 列表（对应 AnalyzeByXPath.getElements）。
   * 属性引用（`//a/@href`）返回其宿主元素，属性值请走 selectStrings。
   */
  static selectNodes(root: HtmlNode, path: string): HtmlNode[] {
    const items: XPathNode[] = XPath.selectNodeSet(root, path);
    const out: HtmlNode[] = [];
    for (const item of items) {
      out.push(item.node);
    }
    return out;
  }

  /** 首个命中的节点（对应 JXDocument.selNOne） */
  static selectFirst(root: HtmlNode, path: string): HtmlNode | null {
    const items: XPathNode[] = XPath.selectNodeSet(root, path);
    return items.length === 0 ? null : items[0].node;
  }

  /** 字符串列表（对应 AnalyzeByXPath.getStringList：逐节点 asString） */
  static selectStrings(root: HtmlNode, path: string): string[] {
    const items: XPathNode[] = XPath.selectNodeSet(root, path);
    const out: string[] = [];
    for (const item of items) {
      out.push(item.textValue());
    }
    return out;
  }

  /**
   * 字符串结果（对应 AnalyzeByXPath.getString：多个节点用 separator 连接）。
   * 表达式本身求值成标量（`count(...)` / `normalize-space(...)`）时直接返回该标量。
   */
  static selectString(root: HtmlNode, path: string, separator: string = '\n'): string {
    const value: XPathValue = XPath.evaluate(root, path);
    if (value.kind !== XPathValueKind.NODESET) {
      return value.asString();
    }
    const items: XPathNode[] = value.asNodeList();
    const parts: string[] = [];
    for (const item of items) {
      parts.push(item.textValue());
    }
    return parts.join(separator);
  }

  /** 数值结果（`count(//div)` / `sum(...)`）；非数值回 def */
  static selectNumber(root: HtmlNode, path: string, def: number): number {
    const value: XPathValue = XPath.evaluate(root, path);
    if (value.kind !== XPathValueKind.NODESET && value.kind !== XPathValueKind.STRING) {
      return value.asNumber();
    }
    if (value.kind === XPathValueKind.NODESET) {
      // 节点集的数值语义是「首个节点的字符串值转数字」
      const num: number = value.asNumber();
      return Number.isNaN(num) ? def : num;
    }
    const num: number = value.asNumber();
    return Number.isNaN(num) ? def : num;
  }

  /** 匹配数量（比 selectNodes(...).length 省一次数组拷贝） */
  static count(root: HtmlNode, path: string): number {
    return XPath.evaluate(root, path).nodeCount();
  }

  /** 是否有命中 */
  static exists(root: HtmlNode, path: string): boolean {
    return XPath.count(root, path) > 0;
  }

  // ────────────────────────── 缓存维护 ──────────────────────────

  /** 清空编译缓存（书源热更新 / 单元测试用） */
  static clearCache(): void {
    XPath.cache.clear();
  }

  /** 当前缓存条目数（诊断用） */
  static cacheSize(): number {
    return XPath.cache.size;
  }
}
