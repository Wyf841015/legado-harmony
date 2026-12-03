/**
 * 迁移自 legado 依赖的 jsoup:
 *   org.jsoup.nodes.Node / Element / TextNode / DataNode / CDataNode / Comment
 *   org.jsoup.nodes.Attributes
 *   org.jsoup.select.Elements
 *
 * 差异：
 *   · jsoup 的节点继承树（Node → Element；LeafNode → TextNode / DataNode / Comment / CDataNode；
 *     Document extends Element）在 ArkTS 里压平成**一个 HtmlNode 类 + HtmlNodeType 判别字段**。
 *     ArkTS 不做结构化鸭子赋值，类层次越深越难在 `for (const n of ...)` 里安全收窄，扁平类更稳。
 *   · Attributes（LinkedHashMap<String,String>）→ Map<string,string>：保留插入顺序，
 *     使 outerHtml() 的属性顺序与原文一致（jsoup 亦然）。
 *   · Elements（ArrayList<Element> 子类）→ HtmlElements：去掉泛型，元素固定 HtmlNode。
 *   · absUrl 只做本地字符串推导，不碰 URL/URI 系统 API —— rule 层要求纯字符串处理，可在任意
 *     ArkTS 环境（含 worker / 无 ohos 运行时）里跑。
 *   · text() / ownText() / wholeText() / data() 逐个对齐 jsoup 的空白折叠规则：
 *     text() 在块级元素与 <br> 前补一个空格；ownText() 只看直接子文本节点；
 *     data() 取原始字符（<script>/<style> 内容、注释），不做折叠。
 *   · 依赖方向：本文件 → CssSelector（select 转调），CssSelector 不反向依赖本文件
 *     （它只认 CssSelectableNode 接口），避免 ArkTS 的循环 import。
 */

import { CssSelector, CssSelectableNode } from './CssSelector';

/** 节点类型判别字段，逐一对应 jsoup 里的 Node 子类 */
export enum HtmlNodeType {
  /** 文档根，对应 jsoup Document */
  DOCUMENT = 0,
  /** 元素，对应 jsoup Element */
  ELEMENT = 1,
  /** 文本，对应 jsoup TextNode */
  TEXT = 2,
  /** 注释，对应 jsoup Comment */
  COMMENT = 3,
  /** script/style 的原始内容，不参与文本折叠，对应 jsoup DataNode */
  DATA = 4,
  /** CDATA 段，对应 jsoup CDataNode */
  CDATA = 5,
  /** <!DOCTYPE ...> / <?xml ...?>：content 存原文（含首尾符号），序列化时原样写回 */
  DECLARATION = 6
}

/** HTML 空元素：没有结束标签，也不吞后续兄弟节点（对齐 jsoup Tag 的 void 集合） */
export const HTML_VOID_TAGS: Set<string> = new Set<string>([
  'area', 'base', 'basefont', 'bgsound', 'br', 'col', 'command', 'embed', 'frame', 'hr',
  'img', 'input', 'keygen', 'link', 'meta', 'param', 'source', 'track', 'wbr'
]);

/** 块级元素：text() 拼接时在这类元素前补空格（对齐 jsoup Tag.isBlock） */
export const HTML_BLOCK_TAGS: Set<string> = new Set<string>([
  'html', 'head', 'body', 'frameset', 'script', 'noscript', 'style', 'meta', 'link', 'title',
  'frame', 'noframes', 'section', 'nav', 'aside', 'hgroup', 'header', 'footer', 'p', 'h1', 'h2',
  'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'pre', 'div', 'blockquote', 'hr', 'address', 'figure',
  'figcaption', 'form', 'fieldset', 'ins', 'del', 'dl', 'dt', 'dd', 'li', 'table', 'caption',
  'thead', 'tfoot', 'tbody', 'colgroup', 'col', 'tr', 'th', 'td', 'video', 'audio', 'canvas',
  'details', 'menu', 'plaintext', 'template', 'article', 'main', 'svg', 'math', 'center', 'dir',
  'applet', 'marquee', 'summary', 'listing', 'xmp'
]);

/** 原始文本元素：内容不解析标签、不解实体（对齐 jsoup Tag.isRawText） */
export const HTML_RAW_TEXT_TAGS: Set<string> = new Set<string>(['script', 'style']);

/** RCDATA 元素：内容不解析标签，但解实体（对齐 jsoup 的 title / textarea 处理） */
export const HTML_RCDATA_TAGS: Set<string> = new Set<string>(['title', 'textarea']);

/** HTML 空白：空格 / 制表 / 换行 / 换页 / 回车（不含 &nbsp; 那类不换行空格） */
export function isHtmlSpaceCode(code: number): boolean {
  return code === 32 || code === 9 || code === 10 || code === 12 || code === 13;
}

/** 去掉首尾 HTML 空白（不用 String.trim，避免把 \u00a0 之类也算进去） */
export function trimHtmlSpace(text: string): string {
  let start: number = 0;
  let end: number = text.length;
  while (start < end && isHtmlSpaceCode(text.charCodeAt(start))) {
    start++;
  }
  while (end > start && isHtmlSpaceCode(text.charCodeAt(end - 1))) {
    end--;
  }
  return (start === 0 && end === text.length) ? text : text.substring(start, end);
}

/**
 * 空白折叠累加器，对齐 jsoup StringUtil.appendNormalisedWhitespace：
 * 连续空白折叠成单个空格，且不会以空白开头（首字符的空白直接丢弃）。
 */
class NormalisedTextBuffer {
  private parts: string[] = [];
  private lastIsSpace: boolean = true;

  /** 折叠写入一段原始文本 */
  appendNormalised(raw: string): void {
    const len: number = raw.length;
    let i: number = 0;
    while (i < len) {
      if (isHtmlSpaceCode(raw.charCodeAt(i))) {
        if (!this.lastIsSpace) {
          this.parts.push(' ');
          this.lastIsSpace = true;
        }
        i++;
      } else {
        let j: number = i + 1;
        while (j < len && !isHtmlSpaceCode(raw.charCodeAt(j))) {
          j++;
        }
        this.parts.push(raw.substring(i, j));
        this.lastIsSpace = false;
        i = j;
      }
    }
  }

  /** 需要时补一个分隔空格（块级元素 / <br> 前） */
  appendSpace(): void {
    if (!this.lastIsSpace) {
      this.parts.push(' ');
      this.lastIsSpace = true;
    }
  }

  isEmpty(): boolean {
    return this.parts.length === 0;
  }

  value(): string {
    return trimHtmlSpace(this.parts.join(''));
  }
}

/**
 * HTML 转义，对齐 jsoup Entities.escape：
 * 文本里转 & < > 与 \u00a0；属性值里额外转 "。
 */
export function escapeHtml(text: string, attributeMode: boolean): string {
  let out: string = '';
  for (let i = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (ch === '&') {
      out += '&amp;';
    } else if (ch === '<') {
      out += '&lt;';
    } else if (ch === '>') {
      out += '&gt;';
    } else if (ch === '"' && attributeMode) {
      out += '&quot;';
    } else if (ch === '\u00a0') {
      out += '&nbsp;';
    } else {
      out += ch;
    }
  }
  return out;
}

/**
 * DOM 节点。一个类覆盖 jsoup 的全部节点子类，靠 type 判别。
 *
 * 不变量：
 *   · ELEMENT 节点 tagName 非空（HTML 模式下已小写）；其它类型 tagName 为 ''
 *   · TEXT / COMMENT / DATA / CDATA / DECLARATION 的载荷在 content 字段
 *   · childList 保持文档顺序；parent 与 childList 双向一致（由 appendChild / remove 维护）
 */
export class HtmlNode implements CssSelectableNode {
  type: HtmlNodeType = HtmlNodeType.ELEMENT;
  tagName: string = '';
  attrs: Map<string, string> = new Map<string, string>();
  childList: HtmlNode[] = [];
  parent: HtmlNode | null = null;
  /** 文本 / 注释 / 原始内容 / 声明的载荷 */
  content: string = '';
  /** 解析该文档时的基准 URL，供 absUrl 使用（子节点为空，向上找根） */
  baseUri: string = '';

  // ────────────────────────── 构造 ──────────────────────────

  /** 元素节点；tag 不强转大小写，由调用方（解析器）决定 */
  static createElement(tag: string, attrs: Map<string, string> | null = null): HtmlNode {
    const node = new HtmlNode();
    node.type = HtmlNodeType.ELEMENT;
    node.tagName = tag;
    if (attrs !== null) {
      node.attrs = attrs;
    }
    return node;
  }

  static createText(value: string): HtmlNode {
    const node = new HtmlNode();
    node.type = HtmlNodeType.TEXT;
    node.content = value;
    return node;
  }

  static createData(value: string): HtmlNode {
    const node = new HtmlNode();
    node.type = HtmlNodeType.DATA;
    node.content = value;
    return node;
  }

  static createCdata(value: string): HtmlNode {
    const node = new HtmlNode();
    node.type = HtmlNodeType.CDATA;
    node.content = value;
    return node;
  }

  static createComment(value: string): HtmlNode {
    const node = new HtmlNode();
    node.type = HtmlNodeType.COMMENT;
    node.content = value;
    return node;
  }

  /** raw 传原文（含 `<!` / `<?` 与收尾 `>`），序列化时原样输出 */
  static createDeclaration(raw: string): HtmlNode {
    const node = new HtmlNode();
    node.type = HtmlNodeType.DECLARATION;
    node.content = raw;
    return node;
  }

  static createDocument(): HtmlNode {
    const node = new HtmlNode();
    node.type = HtmlNodeType.DOCUMENT;
    node.tagName = '#document';
    return node;
  }

  // ────────────────────────── 基础判别 ──────────────────────────

  isElement(): boolean {
    return this.type === HtmlNodeType.ELEMENT;
  }

  isDocument(): boolean {
    return this.type === HtmlNodeType.DOCUMENT;
  }

  isText(): boolean {
    return this.type === HtmlNodeType.TEXT;
  }

  isBlock(): boolean {
    return HTML_BLOCK_TAGS.has(this.tagName);
  }

  // ────────────────────────── 属性 ──────────────────────────

  /** 属性表（jsoup attributes()） */
  attributes(): Map<string, string> {
    return this.attrs;
  }

  /** 不做 abs: 推导的原始属性值；缺失返回 '' */
  attrValue(key: string): string {
    const value: string | undefined = this.attrs.get(key.toLowerCase());
    return value === undefined ? '' : value;
  }

  /**
   * 对齐 jsoup Element.attr：
   *   · 属性名大小写不敏感（解析时已小写）
   *   · 缺失返回 ''（不返回 null，调用方少一层判空）
   *   · `abs:` 前缀返回按 baseUri 推导的绝对地址
   */
  attr(key: string): string {
    const lower: string = key.toLowerCase();
    if (lower.startsWith('abs:')) {
      return this.absUrl(key.substring(4));
    }
    return this.attrValue(lower);
  }

  hasAttr(key: string): boolean {
    return this.attrs.has(key.toLowerCase());
  }

  setAttr(key: string, value: string): HtmlNode {
    this.attrs.set(key.toLowerCase(), value);
    return this;
  }

  removeAttr(key: string): HtmlNode {
    this.attrs.delete(key.toLowerCase());
    return this;
  }

  /** class 属性按空白切分后的列表 */
  classNames(): string[] {
    const raw: string = this.attrValue('class');
    const out: string[] = [];
    if (raw.length === 0) {
      return out;
    }
    for (const token of raw.split(/\s+/)) {
      if (token.length > 0) {
        out.push(token);
      }
    }
    return out;
  }

  hasClass(className: string): boolean {
    if (className.length === 0) {
      return false;
    }
    for (const token of this.classNames()) {
      if (token === className) {
        return true;
      }
    }
    return false;
  }

  /** 自身 baseUri 为空时向上找根节点上的 baseUri */
  effectiveBaseUri(): string {
    if (this.baseUri.length > 0) {
      return this.baseUri;
    }
    let cursor: HtmlNode | null = this.parent;
    while (cursor !== null) {
      if (cursor.baseUri.length > 0) {
        return cursor.baseUri;
      }
      cursor = cursor.parent;
    }
    return '';
  }

  /** 按 baseUri 推导绝对地址（jsoup Element.absUrl 的常用子集） */
  absUrl(key: string): string {
    const raw: string = this.attrValue(key);
    if (raw.length === 0) {
      return '';
    }
    return HtmlNode.resolveUrl(this.effectiveBaseUri(), raw);
  }

  /**
   * 相对地址 → 绝对地址的纯字符串推导。
   * 覆盖书源里实际会出现的形状：带协议、协议相对 `//host/`、根相对 `/path`、目录相对 `a/b`、
   * 纯查询 `?x=1`、纯锚点 `#f`；`..` 段按 RFC 3986 消解；不做百分号编解码。
   */
  static resolveUrl(base: string, raw: string): string {
    if (raw.length === 0) {
      return '';
    }
    const schemeEnd: number = raw.indexOf(':');
    if (schemeEnd > 0 && /^[a-zA-Z][a-zA-Z0-9+.\-]*$/.test(raw.substring(0, schemeEnd))) {
      return raw;
    }
    if (raw.startsWith('//')) {
      const baseProto: string = base.indexOf('://') > 0 ? base.substring(0, base.indexOf('://') + 1) : 'https:';
      return baseProto + raw;
    }
    if (base.length === 0) {
      return raw;
    }
    const baseSchemeEnd: number = base.indexOf('://');
    const prefix: string = baseSchemeEnd > 0 ? base.substring(0, baseSchemeEnd + 3) : '';
    const rest: string = baseSchemeEnd > 0 ? base.substring(baseSchemeEnd + 3) : base;
    let authorityEnd: number = rest.length;
    for (let i = 0; i < rest.length; i++) {
      const ch: string = rest.charAt(i);
      if (ch === '/' || ch === '?' || ch === '#') {
        authorityEnd = i;
        break;
      }
    }
    const origin: string = prefix + rest.substring(0, authorityEnd);
    let basePath: string = rest.substring(authorityEnd);
    const hashIdx: number = basePath.indexOf('#');
    if (hashIdx >= 0) {
      basePath = basePath.substring(0, hashIdx);
    }
    const queryIdx: number = basePath.indexOf('?');
    if (queryIdx >= 0) {
      basePath = basePath.substring(0, queryIdx);
    }
    if (raw.startsWith('#')) {
      return origin + basePath + raw;
    }
    if (raw.startsWith('?')) {
      return origin + basePath + raw;
    }
    if (raw.startsWith('/')) {
      return origin + HtmlNode.normaliseDotSegments(raw);
    }
    const slash: number = basePath.lastIndexOf('/');
    const dir: string = slash >= 0 ? basePath.substring(0, slash + 1) : '/';
    return origin + HtmlNode.normaliseDotSegments(dir + raw);
  }

  /** 消解路径里的 `./` 与 `../`（保留前导 `/`） */
  private static normaliseDotSegments(path: string): string {
    const leading: boolean = path.startsWith('/');
    const segments: string[] = path.split('/');
    const stack: string[] = [];
    for (const seg of segments) {
      if (seg === '' || seg === '.') {
        continue;
      }
      if (seg === '..') {
        if (stack.length > 0) {
          stack.pop();
        }
        continue;
      }
      stack.push(seg);
    }
    const joined: string = stack.join('/');
    return leading ? '/' + joined : joined;
  }

  // ────────────────────────── 文本 ──────────────────────────

  /**
   * 对齐 jsoup Element.text：整棵子树的文本，空白折叠成单空格；
   * 进入块级元素或 <br> 前补一个空格；script/style 的 DATA 内容不计入。
   * 叶子节点（文本/注释/CDATA/data）按 jsoup 各子类的覆写返回自身内容 ——
   * legado 的 `@textNodes` 会对每个 TextNode 调 text()，这里必须支持。
   */
  text(): string {
    if (this.type !== HtmlNodeType.ELEMENT && this.type !== HtmlNodeType.DOCUMENT) {
      if (this.type === HtmlNodeType.DATA || this.type === HtmlNodeType.COMMENT
        || this.type === HtmlNodeType.DECLARATION) {
        return this.content;
      }
      const leaf = new NormalisedTextBuffer();
      leaf.appendNormalised(this.content);
      return leaf.value();
    }
    const buf = new NormalisedTextBuffer();
    HtmlNode.collectText(this.childList, buf);
    return buf.value();
  }

  private static collectText(nodes: HtmlNode[], buf: NormalisedTextBuffer): void {
    for (const node of nodes) {
      if (node.type === HtmlNodeType.TEXT) {
        buf.appendNormalised(node.content);
      } else if (node.type === HtmlNodeType.CDATA) {
        buf.appendNormalised(node.content);
      } else if (node.type === HtmlNodeType.ELEMENT) {
        if (node.tagName === 'br' || HTML_BLOCK_TAGS.has(node.tagName)) {
          buf.appendSpace();
        }
        HtmlNode.collectText(node.childList, buf);
      }
    }
  }

  /** 对齐 jsoup Element.ownText：只看直接子文本节点（<br> 补空格），不含后代元素文本 */
  ownText(): string {
    const buf = new NormalisedTextBuffer();
    for (const child of this.childList) {
      if (child.type === HtmlNodeType.TEXT || child.type === HtmlNodeType.CDATA) {
        buf.appendNormalised(child.content);
      } else if (child.type === HtmlNodeType.ELEMENT && child.tagName === 'br') {
        buf.appendSpace();
      }
    }
    return buf.value();
  }

  /**
   * 未折叠的自身直接文本（jsoup wholeOwnText()）。
   *
   * 与 ownText() 的差别就是「不折叠空白」：ownText 会把 `a   b` 压成 `a b`、
   * 把 `<br>` 变成一个空格；wholeOwnText 原样返回各文本节点的拼接。
   */
  wholeOwnText(): string {
    const out: string[] = [];
    for (const child of this.childList) {
      if (child.type === HtmlNodeType.TEXT || child.type === HtmlNodeType.CDATA) {
        out.push(child.content);
      }
    }
    return out.join('');
  }

  /** 直接子文本节点（jsoup textNodes()） */
  textNodes(): HtmlNode[] {
    const out: HtmlNode[] = [];
    for (const child of this.childList) {
      if (child.type === HtmlNodeType.TEXT) {
        out.push(child);
      }
    }
    return out;
  }

  /** 未折叠的全文（jsoup wholeText；叶子节点即自身内容） */
  wholeText(): string {
    if (this.type !== HtmlNodeType.ELEMENT && this.type !== HtmlNodeType.DOCUMENT) {
      return this.content;
    }
    const out: string[] = [];
    HtmlNode.collectWholeText(this.childList, out);
    return out.join('');
  }

  private static collectWholeText(nodes: HtmlNode[], out: string[]): void {
    for (const node of nodes) {
      if (node.type === HtmlNodeType.TEXT || node.type === HtmlNodeType.CDATA
        || node.type === HtmlNodeType.DATA) {
        out.push(node.content);
      } else if (node.type === HtmlNodeType.ELEMENT) {
        HtmlNode.collectWholeText(node.childList, out);
      }
    }
  }

  /**
   * 对齐 jsoup Element.data：子树的原始字符（含 script/style 内容与注释），不做折叠。
   * legado 的 `@text` 空规则时会退化成 data()，书源里多见于对 <script> 取 JSON。
   */
  data(): string {
    if (this.type !== HtmlNodeType.ELEMENT && this.type !== HtmlNodeType.DOCUMENT) {
      return this.content;
    }
    const out: string[] = [];
    HtmlNode.collectData(this.childList, out);
    return out.join('');
  }

  private static collectData(nodes: HtmlNode[], out: string[]): void {
    for (const node of nodes) {
      if (node.type === HtmlNodeType.TEXT || node.type === HtmlNodeType.CDATA
        || node.type === HtmlNodeType.DATA || node.type === HtmlNodeType.COMMENT) {
        out.push(node.content);
      } else if (node.type === HtmlNodeType.ELEMENT) {
        HtmlNode.collectData(node.childList, out);
      }
    }
  }

  // ────────────────────────── 树结构 ──────────────────────────

  /** 全部子节点（含文本 / 注释），与 jsoup childNodes() 同义 */
  childNodes(): HtmlNode[] {
    return this.childList;
  }

  childNodeSize(): number {
    return this.childList.length;
  }

  /** 只含元素子节点（jsoup children()） */
  children(): HtmlNode[] {
    const out: HtmlNode[] = [];
    for (const child of this.childList) {
      if (child.type === HtmlNodeType.ELEMENT) {
        out.push(child);
      }
    }
    return out;
  }

  childElementSize(): number {
    let count: number = 0;
    for (const child of this.childList) {
      if (child.type === HtmlNodeType.ELEMENT) {
        count++;
      }
    }
    return count;
  }

  parentNode(): HtmlNode | null {
    return this.parent;
  }

  appendChild(child: HtmlNode): HtmlNode {
    if (child.parent !== null) {
      child.remove();
    }
    child.parent = this;
    this.childList.push(child);
    return this;
  }

  prependChild(child: HtmlNode): HtmlNode {
    if (child.parent !== null) {
      child.remove();
    }
    child.parent = this;
    this.childList.unshift(child);
    return this;
  }

  removeChild(child: HtmlNode): HtmlNode {
    const index: number = this.childList.indexOf(child);
    if (index >= 0) {
      this.childList.splice(index, 1);
      child.parent = null;
    }
    return this;
  }

  /** 把自己从父节点上摘下（jsoup Node.remove） */
  remove(): HtmlNode {
    if (this.parent !== null) {
      this.parent.removeChild(this);
    }
    return this;
  }

  /** 自身在全部兄弟节点中的下标 */
  siblingIndex(): number {
    if (this.parent === null) {
      return 0;
    }
    const siblings: HtmlNode[] = this.parent.childList;
    for (let i = 0; i < siblings.length; i++) {
      if (siblings[i] === this) {
        return i;
      }
    }
    return -1;
  }

  /** 自身在元素兄弟中的下标（0 起，忽略文本/注释），对齐 jsoup elementSiblingIndex */
  elementSiblingIndex(): number {
    if (this.parent === null) {
      return 0;
    }
    let index: number = 0;
    for (const sibling of this.parent.childList) {
      if (sibling === this) {
        return index;
      }
      if (sibling.type === HtmlNodeType.ELEMENT) {
        index++;
      }
    }
    return -1;
  }

  nextSibling(): HtmlNode | null {
    if (this.parent === null) {
      return null;
    }
    const siblings: HtmlNode[] = this.parent.childList;
    const index: number = siblings.indexOf(this);
    if (index < 0 || index + 1 >= siblings.length) {
      return null;
    }
    return siblings[index + 1];
  }

  previousSibling(): HtmlNode | null {
    if (this.parent === null) {
      return null;
    }
    const siblings: HtmlNode[] = this.parent.childList;
    const index: number = siblings.indexOf(this);
    if (index <= 0) {
      return null;
    }
    return siblings[index - 1];
  }

  nextElementSibling(): HtmlNode | null {
    if (this.parent === null) {
      return null;
    }
    const siblings: HtmlNode[] = this.parent.childList;
    const index: number = siblings.indexOf(this);
    for (let i = index + 1; i < siblings.length; i++) {
      if (siblings[i].type === HtmlNodeType.ELEMENT) {
        return siblings[i];
      }
    }
    return null;
  }

  previousElementSibling(): HtmlNode | null {
    if (this.parent === null) {
      return null;
    }
    const siblings: HtmlNode[] = this.parent.childList;
    const index: number = siblings.indexOf(this);
    for (let i = index - 1; i >= 0; i--) {
      if (siblings[i].type === HtmlNodeType.ELEMENT) {
        return siblings[i];
      }
    }
    return null;
  }

  // ────────────────────────── 序列化 ──────────────────────────

  /** 内层 HTML（jsoup Element.html） */
  html(): string {
    const out: string[] = [];
    for (const child of this.childList) {
      child.writeHtmlTo(out);
    }
    return out.join('');
  }

  /** 外层 HTML（jsoup Element.outerHtml） */
  outerHtml(): string {
    const out: string[] = [];
    this.writeHtmlTo(out);
    return out.join('');
  }

  private writeHtmlTo(out: string[]): void {
    switch (this.type) {
      case HtmlNodeType.DOCUMENT:
        for (const child of this.childList) {
          child.writeHtmlTo(out);
        }
        break;
      case HtmlNodeType.TEXT:
        out.push(escapeHtml(this.content, false));
        break;
      case HtmlNodeType.DATA:
        // script/style 内容原样输出，不再转义（jsoup 同）
        out.push(this.content);
        break;
      case HtmlNodeType.CDATA:
        out.push('<![CDATA[' + this.content + ']]>');
        break;
      case HtmlNodeType.COMMENT:
        out.push('<!--' + this.content + '-->');
        break;
      case HtmlNodeType.DECLARATION:
        out.push(this.content);
        break;
      default: {
        let head: string = '<' + this.tagName;
        this.attrs.forEach((value: string, key: string) => {
          head += ' ' + key + '="' + escapeHtml(value, true) + '"';
        });
        head += '>';
        out.push(head);
        if (!HTML_VOID_TAGS.has(this.tagName)) {
          for (const child of this.childList) {
            child.writeHtmlTo(out);
          }
          out.push('</' + this.tagName + '>');
        }
        break;
      }
    }
  }

  // ────────────────────────── 查询 ──────────────────────────

  /** 自身 + 全部后代元素（jsoup getAllElements 含自身；文档节点自身不是元素，故不含） */
  getAllElements(): HtmlElements {
    const out = new HtmlElements();
    HtmlNode.walkElements(this, out);
    return out;
  }

  private static walkElements(node: HtmlNode, out: HtmlElements): void {
    if (node.type === HtmlNodeType.ELEMENT) {
      out.add(node);
    }
    for (const child of node.childList) {
      if (child.type === HtmlNodeType.ELEMENT) {
        HtmlNode.walkElements(child, out);
      }
    }
  }

  /** 按标签名找后代（含自身），大小写不敏感；'*' 表示全部元素 */
  getElementsByTag(tag: string): HtmlElements {
    const wanted: string = tag.toLowerCase();
    const out = new HtmlElements();
    for (const element of this.getAllElements().toArray()) {
      if (wanted === '*' || element.tagName === wanted) {
        out.add(element);
      }
    }
    return out;
  }

  /** 按 class 找后代（含自身）；className 含空格时要求全部命中 */
  getElementsByClass(className: string): HtmlElements {
    const wanted: string[] = [];
    for (const token of className.split(/\s+/)) {
      if (token.length > 0) {
        wanted.push(token);
      }
    }
    const out = new HtmlElements();
    if (wanted.length === 0) {
      return out;
    }
    for (const element of this.getAllElements().toArray()) {
      let all: boolean = true;
      for (const token of wanted) {
        if (!element.hasClass(token)) {
          all = false;
          break;
        }
      }
      if (all) {
        out.add(element);
      }
    }
    return out;
  }

  /** 按 id 找第一个后代（含自身）；id 大小写敏感 */
  getElementById(id: string): HtmlNode | null {
    for (const element of this.getAllElements().toArray()) {
      if (element.attrValue('id') === id) {
        return element;
      }
    }
    return null;
  }

  /** 直接文本里含指定子串的后代（jsoup getElementsContainingOwnText，忽略大小写） */
  getElementsContainingOwnText(searchText: string): HtmlElements {
    const needle: string = searchText.toLowerCase();
    const out = new HtmlElements();
    for (const element of this.getAllElements().toArray()) {
      if (element.ownText().toLowerCase().indexOf(needle) >= 0) {
        out.add(element);
      }
    }
    return out;
  }

  /** 整棵子树文本里含指定子串的后代（jsoup getElementsContainingText，忽略大小写） */
  getElementsContainingText(searchText: string): HtmlElements {
    const needle: string = searchText.toLowerCase();
    const out = new HtmlElements();
    for (const element of this.getAllElements().toArray()) {
      if (element.text().toLowerCase().indexOf(needle) >= 0) {
        out.add(element);
      }
    }
    return out;
  }

  /** CSS 选择器（jsoup Element.select）：转调 CssSelector，结果转回 HtmlElements */
  select(cssQuery: string): HtmlElements {
    return HtmlElements.fromSelectable(CssSelector.select(this, cssQuery));
  }

  /** 命中的第一个（jsoup Element.selectFirst） */
  selectFirst(cssQuery: string): HtmlNode | null {
    return HtmlElements.fromSelectable(CssSelector.select(this, cssQuery)).first();
  }
}

/**
 * 元素集合（jsoup Elements）。
 * 与 jsoup 一致：select 会对多个上下文根的结果去重；text() 用空格连接各元素文本；
 * outerHtml() 用换行连接。
 */
export class HtmlElements {
  private items: HtmlNode[] = [];

  constructor(items: HtmlNode[] | null = null) {
    if (items !== null) {
      this.items = items.slice();
    }
  }

  /** 把选择器引擎返回的接口列表收回 HtmlElements（丢弃非 HtmlNode 实现） */
  static fromSelectable(nodes: CssSelectableNode[]): HtmlElements {
    const out = new HtmlElements();
    for (const node of nodes) {
      if (node instanceof HtmlNode) {
        out.add(node);
      }
    }
    return out;
  }

  size(): number {
    return this.items.length;
  }

  isEmpty(): boolean {
    return this.items.length === 0;
  }

  isNotEmpty(): boolean {
    return this.items.length > 0;
  }

  get(index: number): HtmlNode | null {
    if (index < 0 || index >= this.items.length) {
      return null;
    }
    return this.items[index];
  }

  first(): HtmlNode | null {
    return this.items.length === 0 ? null : this.items[0];
  }

  last(): HtmlNode | null {
    return this.items.length === 0 ? null : this.items[this.items.length - 1];
  }

  toArray(): HtmlNode[] {
    return this.items.slice();
  }

  contains(node: HtmlNode): boolean {
    return this.items.indexOf(node) >= 0;
  }

  add(node: HtmlNode): HtmlElements {
    if (this.items.indexOf(node) < 0) {
      this.items.push(node);
    }
    return this;
  }

  addAll(other: HtmlElements): HtmlElements {
    for (const node of other.items) {
      this.add(node);
    }
    return this;
  }

  addNodes(nodes: HtmlNode[]): HtmlElements {
    for (const node of nodes) {
      this.add(node);
    }
    return this;
  }

  /** 按下标删除并返回被删元素（越界返回 null） */
  removeAt(index: number): HtmlNode | null {
    if (index < 0 || index >= this.items.length) {
      return null;
    }
    const removed: HtmlNode[] = this.items.splice(index, 1);
    return removed.length === 0 ? null : removed[0];
  }

  /** 把集合内元素全部从 DOM 上摘下（jsoup Elements.remove） */
  remove(): HtmlElements {
    for (const node of this.items) {
      node.remove();
    }
    return this;
  }

  /** 对每个元素执行选择器并合并去重（jsoup Elements.select） */
  select(cssQuery: string): HtmlElements {
    const out = new HtmlElements();
    for (const node of this.items) {
      const found: CssSelectableNode[] = CssSelector.select(node, cssQuery);
      for (const hit of found) {
        if (hit instanceof HtmlNode) {
          out.add(hit);
        }
      }
    }
    return out;
  }

  selectFirst(cssQuery: string): HtmlNode | null {
    return this.select(cssQuery).first();
  }

  /** 各元素文本用空格连接（jsoup Elements.text） */
  text(): string {
    const parts: string[] = [];
    for (const node of this.items) {
      parts.push(node.text());
    }
    return parts.join(' ');
  }

  /** 每个元素一段文本（jsoup Elements.eachText） */
  eachText(): string[] {
    const out: string[] = [];
    for (const node of this.items) {
      out.push(node.text());
    }
    return out;
  }

  hasText(): boolean {
    for (const node of this.items) {
      if (node.text().length > 0) {
        return true;
      }
    }
    return false;
  }

  /** 各元素外层 HTML 用换行连接（jsoup Elements.outerHtml） */
  outerHtml(): string {
    const parts: string[] = [];
    for (const node of this.items) {
      parts.push(node.outerHtml());
    }
    return parts.join('\n');
  }

  /** 各元素内层 HTML 用换行连接（jsoup Elements.html） */
  html(): string {
    const parts: string[] = [];
    for (const node of this.items) {
      parts.push(node.html());
    }
    return parts.join('\n');
  }

  /** 第一个元素上的属性值，缺失或空集合返回 ''（jsoup Elements.attr） */
  attr(key: string): string {
    const first: HtmlNode | null = this.first();
    return first === null ? '' : first.attr(key);
  }

  hasAttr(key: string): boolean {
    const first: HtmlNode | null = this.first();
    return first === null ? false : first.hasAttr(key);
  }
}
